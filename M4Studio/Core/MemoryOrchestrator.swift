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

    var label: String {
        switch self {
        case .idle: return "Idle (대기 중)"
        case .loadingLLM(let name): return "LLM 로딩: \(name)"
        case .llmLoaded(let name): return "MLXLLM (\(name))"
        case .purging: return "메모리 비우는 중..."
        case .loadingDiffusion(let name): return "이미지 엔진 로딩: \(name)"
        case .diffusionRunning(let name): return "Diffusion (\(name))"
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
    let elapsedSeconds: Double
}

enum PipelineStage: Int, CaseIterable, Sendable {
    case enhancePrompt = 0
    case purgeLLM = 1
    case generateImage = 2
    case finalize = 3

    var title: String {
        switch self {
        case .enhancePrompt: return "1. MLX LLM 프롬프트 영문 강화"
        case .purgeLLM: return "2. LLM 언로드 & GPU 캐시 비우기 (8GB 가드)"
        case .generateImage: return "3. MLX Metal 이미지 생성 (4-bit 양자화)"
        case .finalize: return "4. 결과 렌더링 완료"
        }
    }
}

@Observable
@MainActor
final class MemoryOrchestrator {
    let llmEngine = LLMEngine()
    let diffusionEngine = DiffusionEngine()

    private(set) var activeState: ActiveEngineState = .idle
    private(set) var snapshot = MemorySnapshot(
        physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
        availableProcMemoryBytes: UInt64(os_proc_available_memory()),
        mlxActiveBytes: 0,
        mlxCacheBytes: 0
    )

    private(set) var isBusy = false
    private(set) var currentPipelineStage: PipelineStage? = nil
    private(set) var lastStatusMessage: String? = nil

    private var telemetryTask: Task<Void, Never>?

    init() {
        applySafeDefaultMemoryLimits()
        startTelemetry()
    }

    func applySafeDefaultMemoryLimits() {
        let physicalGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
        if physicalGB <= 9.0 {
            // 8GB iPad Pro M4 conservative defaults so iPadOS Jetsam doesn't kill the app
            Memory.cacheLimit = 64 * 1024 * 1024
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
        snapshot = MemorySnapshot(
            physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
            availableProcMemoryBytes: UInt64(os_proc_available_memory()),
            mlxActiveBytes: Memory.activeMemory,
            mlxCacheBytes: Memory.cacheMemory
        )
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

    func prepareForLLM(_ preset: LLMModelPreset, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        if diffusionEngine.isLoaded {
            activeState = .purging
            await diffusionEngine.unload()
            Memory.clearCache()
            try? await Task.sleep(for: .milliseconds(250))
        }
        applySafeDefaultMemoryLimits()
        activeState = .loadingLLM(preset.displayName)
        try await llmEngine.load(preset: preset, progress: progress)
        activeState = .llmLoaded(preset.displayName)
        refreshMemorySnapshot()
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
        defer {
            isBusy = false
            refreshMemorySnapshot()
        }

        try await prepareForLLM(preset, progress: onDownloadProgress)
        let fullText = try await llmEngine.streamRespond(
            prompt: prompt,
            systemPrompt: systemPrompt,
            onToken: onToken
        )
        return fullText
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

    /// 8GB Smart Swap Pipeline:
    /// 1) Optionally enhance prompt via lightweight 4B LLM
    /// 2) Unload LLM + MLX.Memory.clearCache() so Jetsam won't kill the app
    /// 3) Load quantized MLX Stable Diffusion (conserveMemory: true) and generate image
    func runImagePipeline(
        prompt: String,
        negativePrompt: String,
        diffusionPreset: DiffusionPresetKind,
        steps: Int,
        enhanceWithLLM: Bool,
        enhancerPreset: LLMModelPreset = ModelCatalog.defaultLLM,
        onStatus: @escaping @MainActor (String) -> Void,
        onProgress: @escaping @MainActor (Double) -> Void,
        onPreviewImage: @escaping @MainActor (CGImage) -> Void
    ) async throws -> ImagePipelineResult {
        guard !isBusy else {
            throw NSError(domain: "M4Studio", code: 409, userInfo: [NSLocalizedDescriptionKey: "다른 AI 작업이 진행 중입니다."])
        }
        isBusy = true
        defer {
            isBusy = false
            currentPipelineStage = nil
            refreshMemorySnapshot()
        }

        let startTime = Date()
        var finalPrompt = prompt

        if enhanceWithLLM {
            currentPipelineStage = .enhancePrompt
            onStatus("1/4 MLX LLM으로 영문 프롬프트 강화 중...")
            try await prepareForLLM(enhancerPreset) { frac in
                Task { @MainActor in onProgress(frac * 0.2) }
            }
            let enhancerInstruction = """
            Rewrite the user's image idea into a single vivid, high-detail English Stable Diffusion prompt (under 60 words). Output ONLY the prompt text without quotes or explanation.
            """
            let enhanced = try await llmEngine.generateSingleShot(
                prompt: prompt,
                systemPrompt: enhancerInstruction
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            if !enhanced.isEmpty {
                finalPrompt = enhanced
            }
        }

        // Critical 8GB RAM Guard: always unload LLM and flush Metal cache before loading Diffusion
        currentPipelineStage = .purgeLLM
        activeState = .purging
        onStatus("2/4 LLM 언로드 & GPU 메모리 회수 중...")
        await llmEngine.unload()
        Memory.clearCache()
        try? await Task.sleep(for: .milliseconds(300))
        refreshMemorySnapshot()

        // Configure tight cache limit for 8GB Diffusion run
        currentPipelineStage = .generateImage
        activeState = .loadingDiffusion(diffusionPreset.displayName)
        onStatus("3/4 \(diffusionPreset.displayName) 로드 및 생성 중...")
        Memory.cacheLimit = 1 * 1024 * 1024

        let cgImage = try await diffusionEngine.generate(
            preset: diffusionPreset,
            prompt: finalPrompt,
            negativePrompt: negativePrompt,
            steps: steps,
            conserveMemory: true,
            onStatus: { status in
                Task { @MainActor in
                    self.activeState = .diffusionRunning(diffusionPreset.displayName)
                    onStatus(status)
                }
            },
            onProgress: { frac in
                Task { @MainActor in onProgress(0.25 + frac * 0.75) }
            },
            onIntermediateImage: { img in
                Task { @MainActor in onPreviewImage(img) }
            }
        )

        // Release diffusion memory immediately on 8GB devices
        await diffusionEngine.unload()
        Memory.clearCache()
        applySafeDefaultMemoryLimits()
        activeState = .idle

        currentPipelineStage = .finalize
        onStatus("4/4 완료")
        onProgress(1.0)
        onPreviewImage(cgImage)

        let uiImage = UIImage(cgImage: cgImage)
        guard let pngData = uiImage.pngData() else {
            throw NSError(domain: "M4Studio", code: 500, userInfo: [NSLocalizedDescriptionKey: "PNG 인코딩 실패"])
        }

        return ImagePipelineResult(
            pngData: pngData,
            revisedPrompt: finalPrompt,
            elapsedSeconds: Date().timeIntervalSince(startTime)
        )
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
            steps: safeSteps,
            enhanceWithLLM: enhanceWithLLM,
            onStatus: { _ in },
            onProgress: { _ in },
            onPreviewImage: { _ in }
        )
    }
}
