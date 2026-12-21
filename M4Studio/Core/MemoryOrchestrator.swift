import CoreGraphics
import Darwin
import Foundation
import MLX
import Observation
import UIKit
import os

enum ActiveEngineState: Equatable, Sendable {
    case idle
    case loadingLLM(String)
    case llmLoaded(String)
    case purging
    case loadingDiffusion(String)
    case diffusionRunning(String)
    case upscaling

    var label: String {
        switch self {
        case .idle: return "Idle (대기 중)"
        case .loadingLLM(let name): return "LLM 로딩: \(name)"
        case .llmLoaded(let name): return "MLXLLM (\(name))"
        case .purging: return "메모리 비우는 중..."
        case .loadingDiffusion(let name): return "이미지 로딩: \(name)"
        case .diffusionRunning(let name): return "추론 중: \(name)"
        case .upscaling: return "Real-ESRGAN 2x 업스케일"
        }
    }
}

struct MemorySnapshot: Sendable {
    let physicalMemoryBytes: UInt64
    let availableProcMemoryBytes: UInt64
    let mlxActiveBytes: Int
    let mlxCacheBytes: Int

    var availableGB: Double { Double(availableProcMemoryBytes) / 1_073_741_824.0 }
    var physicalGB: Double { Double(physicalMemoryBytes) / 1_073_741_824.0 }
    var mlxActiveGB: Double { Double(mlxActiveBytes) / 1_073_741_824.0 }
    var mlxCacheGB: Double { Double(mlxCacheBytes) / 1_073_741_824.0 }
}

struct ImagePipelineResult: Sendable {
    let pngData: Data
    let revisedPrompt: String
    let width: Int
    let height: Int
    let elapsedSeconds: Double
    let timingBreakdown: String
}

enum PipelineStage: Int, CaseIterable, Sendable {
    case enhancePrompt = 0
    case purgeLLM = 1
    case generateImage = 2
    case upscaleAndFinalize = 3

    var title: String {
        switch self {
        case .enhancePrompt: return "1. 프롬프트 준비 (선택적 LLM 강화)"
        case .purgeLLM: return "2. 이전 모델 언로드 & GPU 캐시 회수 (8GB 가드)"
        case .generateImage: return "3. Z-Image-Turbo / Diffusion Metal 생성"
        case .upscaleAndFinalize: return "4. 본체 언로드 → Real-ESRGAN 2배 업스케일 & 완료"
        }
    }
}

@Observable
@MainActor
final class MemoryOrchestrator {
    let llmEngine = LLMEngine()
    let diffusionEngine = DiffusionEngine()
    let zImageEngine = ZImageEngine()

    private(set) var activeState: ActiveEngineState = .idle
    private(set) var snapshot = MemorySnapshot(
        physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
        availableProcMemoryBytes: UInt64(os_proc_available_memory()),
        mlxActiveBytes: 0,
        mlxCacheBytes: 0
    )
    private(set) var peakAvailableGB: Double = Double(os_proc_available_memory()) / 1_073_741_824.0

    var isIRAMPlusActive: Bool {
        // On 8GB iPads, standard jetsam ceiling is ~4.5-4.9GB; increased-memory-limit pushes it above 5.0GB
        peakAvailableGB >= 5.05
    }

    private(set) var isBusy = false
    private(set) var currentPipelineStage: PipelineStage? = nil
    private(set) var lastStatusMessage: String? = nil

    // Global Download & Error HUD state (persists across tab switches!)
    private(set) var activeDownloadModelID: String? = nil
    private(set) var activeDownloadTitle: String? = nil
    private(set) var downloadFraction: Double = 0
    private(set) var downloadDetail: String = ""
    private(set) var lastError: String? = nil
    private(set) var cacheVersion: Int = 0

    private var activeTask: Task<Void, Never>?
    private var telemetryTask: Task<Void, Never>?

    init() {
        applySafeDefaultMemoryLimits()
        startTelemetry()
    }

    func applySafeDefaultMemoryLimits() {
        let physicalGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
        if physicalGB <= 9.0 {
            Memory.cacheLimit = isIRAMPlusActive ? (128 * 1024 * 1024) : (64 * 1024 * 1024)
        } else {
            Memory.cacheLimit = 256 * 1024 * 1024
        }
    }

    private func startTelemetry() {
        telemetryTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.refreshMemorySnapshot()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func refreshMemorySnapshot() {
        let snap = MemorySnapshot(
            physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
            availableProcMemoryBytes: UInt64(os_proc_available_memory()),
            mlxActiveBytes: Memory.activeMemory,
            mlxCacheBytes: Memory.cacheMemory
        )
        snapshot = snap
        if snap.availableGB > peakAvailableGB {
            peakAvailableGB = snap.availableGB
        }
    }

    func clearError() {
        lastError = nil
    }

    func cancelActiveDownload() {
        activeTask?.cancel()
        activeTask = nil
        activeDownloadModelID = nil
        activeDownloadTitle = nil
        downloadFraction = 0
        downloadDetail = ""
        isBusy = false
        activeState = .idle
        lastStatusMessage = "작업이 취소되었습니다."
    }

    func cachedSizeGB(for preset: LLMModelPreset) -> Double {
        let _ = cacheVersion
        return Double(llmEngine.cachedSizeBytes(for: preset.repoID)) / 1_073_741_824.0
    }

    func zImageCachedGB(for preset: DiffusionPresetKind) -> Double {
        let _ = cacheVersion
        return Double(zImageEngine.cachedSizeBytes(for: preset)) / 1_073_741_824.0
    }

    func zImageSharedAssetsGB() -> Double {
        let _ = cacheVersion
        return Double(zImageEngine.sharedAssetsSizeBytes()) / 1_073_741_824.0
    }

    func deleteCache(for preset: LLMModelPreset) {
        do {
            try llmEngine.deleteCache(for: preset.repoID)
            cacheVersion += 1
            if activeState == .llmLoaded(preset.displayName) {
                activeState = .idle
            }
            refreshMemorySnapshot()
            lastStatusMessage = "\(preset.displayName) 캐시를 삭제했습니다."
        } catch {
            lastError = "캐시 삭제 실패: \(error.localizedDescription)"
        }
    }

    func deleteZImageCache(for preset: DiffusionPresetKind) {
        do {
            try zImageEngine.deleteCachedPreset(preset)
            cacheVersion += 1
            lastStatusMessage = "\(preset.displayName) GGUF를 삭제했습니다."
        } catch {
            lastError = "삭제 실패: \(error.localizedDescription)"
        }
    }

    func deleteAllZImageCache() {
        do {
            try zImageEngine.deleteAllCache()
            cacheVersion += 1
            lastStatusMessage = "Z-Image / 업스케일러 캐시를 모두 삭제했습니다."
        } catch {
            lastError = "삭제 실패: \(error.localizedDescription)"
        }
    }

    func purgeAll() async {
        activeState = .purging
        await llmEngine.unload()
        await diffusionEngine.unload()
        Memory.clearCache()
        try? await Task.sleep(for: .milliseconds(250))
        refreshMemorySnapshot()
        activeState = .idle
        lastStatusMessage = "모든 모델과 GPU 캐시를 비웠습니다."
    }

    func startPreloadLLM(_ preset: LLMModelPreset) {
        guard !isBusy else {
            lastError = "이미 다른 작업(\(activeState.label))이 진행 중입니다."
            return
        }
        lastError = nil
        activeTask = Task { [weak self] in
            guard let self else { return }
            self.isBusy = true
            defer {
                self.isBusy = false
                self.activeDownloadModelID = nil
                self.activeDownloadTitle = nil
                self.cacheVersion += 1
                self.refreshMemorySnapshot()
            }
            do {
                try await self.prepareForLLM(preset)
                self.lastStatusMessage = "\(preset.displayName) 다운로드 및 로드 완료!"
            } catch is CancellationError {
                self.activeState = .idle
                self.lastStatusMessage = "다운로드가 취소되었습니다."
            } catch {
                self.activeState = .idle
                self.lastError = "[\(preset.displayName)] 다운로드/로드 실패: \(Self.formatError(error))"
            }
        }
    }

    func prepareForLLM(
        _ preset: LLMModelPreset,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws {
        if diffusionEngine.isLoaded {
            activeState = .purging
            await diffusionEngine.unload()
            Memory.clearCache()
            try? await Task.sleep(for: .milliseconds(250))
        }
        applySafeDefaultMemoryLimits()
        activeState = .loadingLLM(preset.displayName)
        activeDownloadModelID = preset.id
        activeDownloadTitle = preset.displayName
        downloadFraction = 0
        downloadDetail = "Hugging Face 연결 중... (\(preset.repoID))"

        do {
            try await llmEngine.load(preset: preset) { info in
                progress(info.fraction)
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.downloadFraction = info.fraction
                    if info.totalUnitCount > 1024 * 1024 {
                        let doneMB = Double(info.completedUnitCount) / 1_048_576.0
                        let totalMB = Double(info.totalUnitCount) / 1_048_576.0
                        self.downloadDetail = String(format: "%.0f / %.0f MB (%.0f%%)", doneMB, totalMB, info.fraction * 100)
                    } else if !info.detail.isEmpty {
                        self.downloadDetail = "\(info.detail) (\(Int(info.fraction * 100))%)"
                    } else {
                        self.downloadDetail = "다운로드/로딩 중... \(Int(info.fraction * 100))%"
                    }
                }
            }
            activeDownloadModelID = nil
            activeDownloadTitle = nil
            downloadFraction = 1.0
            downloadDetail = ""
            cacheVersion += 1
            activeState = .llmLoaded(preset.displayName)
            refreshMemorySnapshot()
        } catch {
            activeDownloadModelID = nil
            activeDownloadTitle = nil
            downloadFraction = 0
            downloadDetail = ""
            activeState = .idle
            throw error
        }
    }

    func streamChat(
        prompt: String,
        preset: LLMModelPreset,
        systemPrompt: String = "You are M4 Studio, a helpful local AI assistant running natively on an Apple M4 iPad Pro. Answer concisely in the user's language.",
        onDownloadProgress: @escaping @Sendable (Double) -> Void = { _ in },
        onToken: @escaping @MainActor (String) -> Void
    ) async throws -> String {
        guard !isBusy else {
            throw NSError(domain: "M4Studio", code: 409, userInfo: [NSLocalizedDescriptionKey: "다른 AI 작업이 진행 중입니다."])
        }
        isBusy = true
        lastError = nil
        defer {
            isBusy = false
            refreshMemorySnapshot()
        }

        do {
            try await prepareForLLM(preset, progress: onDownloadProgress)
            let fullText = try await llmEngine.streamRespond(
                prompt: prompt,
                systemPrompt: systemPrompt,
                onToken: onToken
            )
            return fullText
        } catch {
            lastError = "[\(preset.displayName)] 오류: \(error.localizedDescription)"
            throw error
        }
    }

    func completeChatForAPI(messages: [(role: String, content: String)], modelID: String?) async throws -> (text: String, model: String) {
        let preset = ModelCatalog.llmPresets.first { $0.id == modelID || $0.repoID == modelID } ?? ModelCatalog.defaultLLM
        let system = messages.first(where: { $0.role == "system" })?.content
            ?? "You are M4 Studio, a local AI assistant running natively on Apple M4."
        let combinedUserPrompt = messages
            .filter { $0.role != "system" }
            .map { "\($0.role): \($0.content)" }
            .joined(separator: "\n")

        let text = try await streamChat(
            prompt: combinedUserPrompt.isEmpty ? "Hello" : combinedUserPrompt,
            preset: preset,
            systemPrompt: system,
            onToken: { _ in }
        )
        return (text, preset.id)
    }

    func runImagePipeline(
        prompt: String,
        negativePrompt: String,
        diffusionPreset: DiffusionPresetKind,
        resolution: Int = 768,
        steps: Int,
        enhanceWithLLM: Bool,
        useFullVAE: Bool = true,
        useMetalTurbo: Bool = true,
        enableLivePreview: Bool = false,
        enableUpscale2x: Bool = true,
        enhancerPreset: LLMModelPreset = ModelCatalog.defaultLLM,
        onStatus: @escaping @MainActor (String) -> Void,
        onProgress: @escaping @MainActor (Double) -> Void,
        onPreviewImage: @escaping @MainActor (CGImage) -> Void
    ) async throws -> ImagePipelineResult {
        guard !isBusy else {
            throw NSError(domain: "M4Studio", code: 409, userInfo: [NSLocalizedDescriptionKey: "다른 AI 작업이 진행 중입니다."])
        }
        isBusy = true
        lastError = nil
        defer {
            isBusy = false
            currentPipelineStage = nil
            activeDownloadModelID = nil
            activeDownloadTitle = nil
            cacheVersion += 1
            refreshMemorySnapshot()
        }

        do {
            let startTime = Date()
            var finalPrompt = prompt

            if enhanceWithLLM {
                currentPipelineStage = .enhancePrompt
                onStatus("1/4 MLX LLM 로드 & 영문 프롬프트 강화 중...")
                try await prepareForLLM(enhancerPreset) { frac in
                    Task { @MainActor in onProgress(frac * 0.15) }
                }
                let enhancerInstruction = """
                Rewrite the user's image idea into a single vivid, high-detail English image generation prompt (under 70 words). Output ONLY the prompt text without quotes or explanation.
                """
                let enhanced = try await llmEngine.generateSingleShot(
                    prompt: prompt,
                    systemPrompt: enhancerInstruction
                ).trimmingCharacters(in: .whitespacesAndNewlines)
                if !enhanced.isEmpty {
                    finalPrompt = enhanced
                }
            }

            // Critical 8GB RAM Guard: unload any resident MLX LLM/Diffusion models before loading image engine
            currentPipelineStage = .purgeLLM
            activeState = .purging
            onStatus("2/4 이전 모델 언로드 & GPU 메모리 회수 중...")
            await llmEngine.unload()
            await diffusionEngine.unload()
            Memory.clearCache()
            try? await Task.sleep(for: .milliseconds(300))
            refreshMemorySnapshot()

            currentPipelineStage = .generateImage
            activeState = .loadingDiffusion(diffusionPreset.displayName)
            activeDownloadTitle = diffusionPreset.displayName
            downloadFraction = 0
            downloadDetail = "모델 준비/다운로드 중..."

            let cgImage: CGImage
            var timingText = ""
            if diffusionPreset.usesMirageEngine {
                let zOut = try await zImageEngine.generate(
                    preset: diffusionPreset,
                    prompt: finalPrompt,
                    negativePrompt: negativePrompt,
                    resolution: resolution,
                    steps: steps,
                    useFullVAE: useFullVAE,
                    useMetalTurbo: useMetalTurbo,
                    enableLivePreview: enableLivePreview,
                    enableUpscale2x: enableUpscale2x,
                    onStatus: { status in
                        Task { @MainActor in
                            if status.contains("업스케일") {
                                self.currentPipelineStage = .upscaleAndFinalize
                                self.activeState = .upscaling
                            } else {
                                self.activeState = .diffusionRunning(diffusionPreset.displayName)
                            }
                            self.downloadDetail = status
                            onStatus(status)
                        }
                    },
                    onProgress: { frac, detail in
                        Task { @MainActor in
                            self.downloadFraction = frac
                            self.downloadDetail = detail
                            onProgress(0.2 + frac * 0.8)
                        }
                    },
                    onPreviewImage: { img in
                        Task { @MainActor in onPreviewImage(img) }
                    }
                )
                cgImage = zOut.image
                if zOut.upscaleSeconds > 0 {
                    timingText = String(format: "로드 %.1fs · 생성 %.1fs · 업스케일 %.1fs", zOut.loadSeconds, zOut.generateSeconds, zOut.upscaleSeconds)
                } else {
                    timingText = String(format: "로드 %.1fs · 생성 %.1fs", zOut.loadSeconds, zOut.generateSeconds)
                }
            } else {
                Memory.cacheLimit = 1 * 1024 * 1024
                cgImage = try await diffusionEngine.generate(
                    preset: diffusionPreset,
                    prompt: finalPrompt,
                    negativePrompt: negativePrompt,
                    steps: steps,
                    conserveMemory: true,
                    onStatus: { status in
                        Task { @MainActor in
                            self.activeState = .diffusionRunning(diffusionPreset.displayName)
                            self.downloadDetail = status
                            onStatus(status)
                        }
                    },
                    onProgress: { frac in
                        Task { @MainActor in
                            self.downloadFraction = frac
                            onProgress(0.2 + frac * 0.8)
                        }
                    },
                    onIntermediateImage: { img in
                        Task { @MainActor in onPreviewImage(img) }
                    }
                )
                await diffusionEngine.unload()
                Memory.clearCache()
            }

            applySafeDefaultMemoryLimits()
            activeState = .idle
            currentPipelineStage = .upscaleAndFinalize
            onStatus("완료 (\(cgImage.width)×\(cgImage.height))")
            onProgress(1.0)
            onPreviewImage(cgImage)

            let uiImage = UIImage(cgImage: cgImage)
            guard let pngData = uiImage.pngData() else {
                throw NSError(domain: "M4Studio", code: 500, userInfo: [NSLocalizedDescriptionKey: "PNG 인코딩 실패"])
            }

            return ImagePipelineResult(
                pngData: pngData,
                revisedPrompt: finalPrompt,
                width: cgImage.width,
                height: cgImage.height,
                elapsedSeconds: Date().timeIntervalSince(startTime),
                timingBreakdown: timingText
            )
        } catch {
            activeState = .idle
            let detail = Self.formatError(error)
            lastError = "이미지 파이프라인 오류: \(detail)"
            throw error
        }
    }

    static func formatError(_ error: Error) -> String {
        if let localized = error as? LocalizedError, let desc = localized.errorDescription, !desc.isEmpty {
            return desc
        }
        if let custom = error as? CustomStringConvertible {
            return custom.description
        }
        return error.localizedDescription
    }

    func generateImageForAPI(
        prompt: String,
        modelID: String?,
        steps: Int?,
        enhanceWithLLM: Bool
    ) async throws -> ImagePipelineResult {
        let preset = DiffusionPresetKind(rawValue: modelID ?? "") ?? ModelCatalog.defaultDiffusion
        let safeSteps = min(max(steps ?? preset.defaultSteps, 1), preset.maxSteps8GB)
        return try await runImagePipeline(
            prompt: prompt,
            negativePrompt: "",
            diffusionPreset: preset,
            resolution: 512,
            steps: safeSteps,
            enhanceWithLLM: enhanceWithLLM,
            enableUpscale2x: preset.usesMirageEngine,
            onStatus: { _ in },
            onProgress: { _ in },
            onPreviewImage: { _ in }
        )
    }
}
