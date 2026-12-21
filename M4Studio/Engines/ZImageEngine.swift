import CoreGraphics
import Darwin
import Foundation
import Mirage

private final class NativeLogCapture: @unchecked Sendable {
    static let shared = NativeLogCapture()

    private let lock = NSLock()
    private var lines: [String] = []
    private var started = false
    private var originalStderr: Int32 = -1

    func startIfNeeded() {
        lock.lock()
        defer { lock.unlock() }
        guard !started else { return }
        started = true

        setenv("MIRAGE_DEBUG_LOG", "1", 1)

        var pipeFDs: [Int32] = [0, 0]
        guard pipe(&pipeFDs) == 0 else { return }
        originalStderr = dup(STDERR_FILENO)
        dup2(pipeFDs[1], STDERR_FILENO)
        close(pipeFDs[1])

        let readFD = pipeFDs[0]
        let origFD = originalStderr
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var buffer = [UInt8](repeating: 0, count: 4096)
            var remainder = ""
            while true {
                let count = read(readFD, &buffer, buffer.count)
                if count <= 0 { break }
                if origFD >= 0 {
                    _ = write(origFD, &buffer, count)
                }
                if let chunk = String(bytes: buffer[0..<count], encoding: .utf8) {
                    remainder += chunk
                    let parts = remainder.components(separatedBy: "\n")
                    remainder = parts.last ?? ""
                    let completed = parts.dropLast().map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                    if !completed.isEmpty {
                        self?.append(completed)
                    }
                }
            }
            close(readFD)
        }
    }

    func clear() {
        lock.lock()
        lines.removeAll()
        lock.unlock()
    }

    private func append(_ newLines: [String]) {
        lock.lock()
        lines.append(contentsOf: newLines)
        if lines.count > 60 {
            lines.removeFirst(lines.count - 60)
        }
        lock.unlock()
    }

    func recentSummary(maxLines: Int = 12) -> String {
        lock.lock()
        let snapshot = lines
        lock.unlock()
        let important = snapshot.filter {
            $0.contains("ERR") || $0.contains("WARN") || $0.contains("fail") || $0.contains("error") || $0.contains("OOM") || $0.contains("metal") || $0.contains("alloc") || $0.contains("sd_ctx")
        }
        let chosen = important.isEmpty ? Array(snapshot.suffix(maxLines)) : Array(important.suffix(maxLines))
        return chosen.joined(separator: "\n")
    }
}

private final class FileStreamDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private var continuation: CheckedContinuation<URL, Error>?
    private var progressCallback: (@Sendable (Int64, Int64) -> Void)?
    private var destinationURL: URL?

    func download(
        from remoteURL: URL,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> URL {
        self.destinationURL = destinationURL
        self.progressCallback = onProgress

        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 7200

        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                self.continuation = cont
                let task = session.downloadTask(with: remoteURL)
                task.resume()
            }
        } onCancel: {
            session.invalidateAndCancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        progressCallback?(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let dest = destinationURL else {
            continuation?.resume(throwing: URLError(.cannotCreateFile))
            continuation = nil
            return
        }
        do {
            if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw NSError(
                    domain: "M4Studio.Download",
                    code: http.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode) 다운로드 실패: \(dest.lastPathComponent)"]
                )
            }
            let fm = FileManager.default
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: dest.path) {
                try fm.removeItem(at: dest)
            }
            try fm.moveItem(at: location, to: dest)
            continuation?.resume(returning: dest)
            continuation = nil
        } catch {
            continuation?.resume(throwing: error)
            continuation = nil
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            continuation?.resume(throwing: error)
            continuation = nil
        }
    }
}

struct ZImageGenerationOutput: Sendable {
    let image: CGImage
    let loadSeconds: Double
    let generateSeconds: Double
    let upscaleSeconds: Double
}

@MainActor
final class ZImageEngine {
    static let textEncoderFilename = "Qwen3-4B-Instruct-2507-Q4_K_M.gguf"
    static let textEncoderURL = URL(string: "https://huggingface.co/jc-builds/Z-Image-Turbo-iOS/resolve/main/Qwen3-4B-Instruct-2507-Q4_K_M.gguf")!

    static let vaeFilename = "ae.safetensors"
    static let vaeURL = URL(string: "https://huggingface.co/jc-builds/Z-Image-Turbo-iOS/resolve/main/ae.safetensors")!

    static let taePreviewFilename = "taef1.safetensors"
    static let taePreviewURL = URL(string: "https://huggingface.co/jc-builds/Z-Image-Turbo-iOS/resolve/main/taef1.safetensors")!

    // Qwen-Image-2.1 dedicated assets (Qwen3-VL-8B Q3_K + dedicated BF16 VAE 0.63GB)
    static let qwen21TextEncoderFilename = "Qwen-Image-2.1-Turbo-Uncensored-AD-Q3_K.gguf"
    static let qwen21TextEncoderURL = URL(string: "https://huggingface.co/AtomicChat/Qwen-Image-2.1-Turbo-Uncensored-GGUF/resolve/main/Qwen-Image-2.1-Turbo-Uncensored-AD-Q3_K.gguf")!

    static let qwen21VAEFilename = "qwen_image_2.1_vae_bf16.safetensors"
    static let qwen21VAEURL = URL(string: "https://huggingface.co/Comfy-Org/Qwen-Image-2.1/resolve/main/vae/qwen_image_2.1_vae_bf16.safetensors")!

    static let upscalerFilename = "RealESRGAN_x4plus.pth"
    static let upscalerURL = URL(string: "https://github.com/xinntao/Real-ESRGAN/releases/download/v0.1.0/RealESRGAN_x4plus.pth")!

    let storageRoot: URL

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("M4Studio/ZImage", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.storageRoot = dir
    }

    func fileURL(for filename: String) -> URL {
        storageRoot.appendingPathComponent(filename)
    }

    func isInstalled(filename: String) -> Bool {
        let url = fileURL(for: filename)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? UInt64
        else { return false }
        return size > 1_000_000
    }

    func cachedSizeBytes(for preset: DiffusionPresetKind) -> UInt64 {
        guard let gguf = preset.zImageGGUFFilename else { return 0 }
        let url = fileURL(for: gguf)
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? UInt64) ?? 0
    }

    func sharedAssetsSizeBytes() -> UInt64 {
        let shared = [
            Self.textEncoderFilename,
            Self.vaeFilename,
            Self.taePreviewFilename,
            Self.qwen21TextEncoderFilename,
            Self.qwen21VAEFilename,
            Self.upscalerFilename,
        ]
        return shared.reduce(0) { acc, name in
            let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL(for: name).path)
            return acc + ((attrs?[.size] as? UInt64) ?? 0)
        }
    }

    func deleteCachedPreset(_ preset: DiffusionPresetKind) throws {
        guard let gguf = preset.zImageGGUFFilename else { return }
        let url = fileURL(for: gguf)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    func deleteAllCache() throws {
        if FileManager.default.fileExists(atPath: storageRoot.path) {
            try FileManager.default.removeItem(at: storageRoot)
            try FileManager.default.createDirectory(at: storageRoot, withIntermediateDirectories: true)
        }
    }

    private func ensureFile(
        remoteURL: URL,
        filename: String,
        label: String,
        onStatus: @escaping @Sendable (String) -> Void,
        onDownloadProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws -> URL {
        let localURL = fileURL(for: filename)
        if isInstalled(filename: filename) {
            return localURL
        }

        onStatus("다운로드 중: \(label)")
        let downloader = FileStreamDownloader()
        return try await downloader.download(from: remoteURL, to: localURL) { done, total in
            let doneMB = Double(done) / 1_048_576.0
            if total > 0 {
                let totalMB = Double(total) / 1_048_576.0
                let frac = min(1.0, max(0.0, Double(done) / Double(total)))
                onDownloadProgress(frac, String(format: "%@ · %.0f / %.0f MB (%.0f%%)", label, doneMB, totalMB, frac * 100))
            } else {
                onDownloadProgress(0, String(format: "%@ · %.0f MB 다운로드 중...", label, doneMB))
            }
        }
    }

    func generate(
        preset: DiffusionPresetKind,
        prompt: String,
        negativePrompt: String,
        resolution: Int,
        steps: Int,
        useFullVAE: Bool,
        useMetalTurbo: Bool,
        enableLivePreview: Bool,
        enableUpscale2x: Bool,
        onStatus: @escaping @Sendable (String) -> Void,
        onProgress: @escaping @Sendable (Double, String) -> Void,
        onPreviewImage: @escaping @Sendable (CGImage) -> Void
    ) async throws -> ZImageGenerationOutput {
        guard let ggufName = preset.zImageGGUFFilename,
              let ggufURL = preset.zImageGGUFDownloadURL
        else {
            throw NSError(
                domain: "M4Studio.ZImageEngine",
                code: 400,
                userInfo: [NSLocalizedDescriptionKey: "Z-Image GGUF 프리셋이 아닙니다."]
            )
        }

        // 1. Ensure required GGUF + matching text encoder + VAE files
        let diffusionURL = try await ensureFile(
            remoteURL: ggufURL,
            filename: ggufName,
            label: preset.displayName,
            onStatus: onStatus,
            onDownloadProgress: onProgress
        )

        let textEncoderURL: URL
        let vaeURL: URL
        let previewURL: URL?

        if preset.isQwenImage21 {
            textEncoderURL = try await ensureFile(
                remoteURL: Self.qwen21TextEncoderURL,
                filename: Self.qwen21TextEncoderFilename,
                label: "Qwen3-VL-8B 인코더 (Q3_K · 3.90GB)",
                onStatus: onStatus,
                onDownloadProgress: onProgress
            )
            vaeURL = try await ensureFile(
                remoteURL: Self.qwen21VAEURL,
                filename: Self.qwen21VAEFilename,
                label: "Qwen-Image-2.1 전용 VAE (0.63GB)",
                onStatus: onStatus,
                onDownloadProgress: onProgress
            )
            // Flux taef1 is NOT compatible with Qwen-Image-2.1
            previewURL = nil
        } else {
            textEncoderURL = try await ensureFile(
                remoteURL: Self.textEncoderURL,
                filename: Self.textEncoderFilename,
                label: "Qwen3-4B 텍스트 인코더",
                onStatus: onStatus,
                onDownloadProgress: onProgress
            )
            vaeURL = try await ensureFile(
                remoteURL: Self.vaeURL,
                filename: Self.vaeFilename,
                label: "Flux 풀 VAE (ae.safetensors)",
                onStatus: onStatus,
                onDownloadProgress: onProgress
            )
            previewURL = (!useFullVAE || enableLivePreview)
                ? try await ensureFile(
                    remoteURL: Self.taePreviewURL,
                    filename: Self.taePreviewFilename,
                    label: "TAE 디코더/프리뷰 (taef1)",
                    onStatus: onStatus,
                    onDownloadProgress: onProgress
                )
                : nil
        }

        var upscalerModelURL: URL? = nil
        if enableUpscale2x {
            upscalerModelURL = try await ensureFile(
                remoteURL: Self.upscalerURL,
                filename: Self.upscalerFilename,
                label: "Real-ESRGAN 2x 업스케일러 (67MB)",
                onStatus: onStatus,
                onDownloadProgress: onProgress
            )
        }

        // 2. Configure Metal performance knobs BEFORE creating Mirage.Engine
        //    MirageC.cpp uses setenv("GGML_METAL_N_CB", "32", 0), so setting it to "2" first
        //    removes the >2 command buffer Metal slowdown.
        NativeLogCapture.shared.startIfNeeded()
        NativeLogCapture.shared.clear()

        if preset.isQwenImage21 {
            // Qwen-Image-2.1 uses an 8B text encoder (3.9GB): keep TE on CPU/disk so 8GB iPads don't OOM,
            // while running the DiT transformer (and optionally 0.63GB BF16 VAE) on Metal GPU!
            setenv("GGML_METAL_N_CB", useMetalTurbo ? "2" : "4", 1)
            if useMetalTurbo {
                setenv("MIRAGE_BACKEND", "te=cpu,controlnet=cpu", 1)
            } else {
                unsetenv("MIRAGE_BACKEND")
            }
        } else if useMetalTurbo {
            setenv("GGML_METAL_N_CB", "2", 1)
            // Runs Qwen3-4B text encoder + Full Flux VAE on Apple M4 10-core Metal GPU
            setenv("MIRAGE_BACKEND", "controlnet=cpu", 1)
        } else {
            setenv("GGML_METAL_N_CB", "4", 1)
            unsetenv("MIRAGE_BACKEND")
        }

        var loadSec: Double = 0
        var genSec: Double = 0
        var upscaleSec: Double = 0

        let effectiveFullVAE = preset.isQwenImage21 ? true : useFullVAE
        let effectiveLivePreview = preset.isQwenImage21 ? false : enableLivePreview
        let effectiveSteps = preset.customSigmas != nil ? (preset.customSigmas!.count - 1) : max(1, min(steps, preset.maxSteps8GB))
        let cfg = preset.defaultCFGScale

        let baseImage: CGImage = try await {
            var files = ModelFiles(
                diffusionModel: diffusionURL,
                vae: vaeURL,
                textEncoder: textEncoderURL,
                taeDecoder: effectiveFullVAE ? nil : previewURL
            )
            if effectiveFullVAE && effectiveLivePreview {
                files.previewDecoder = previewURL
            }

            let modeDesc = useMetalTurbo ? (preset.isQwenImage21 ? "M4 Metal (8B 인코더 안전 오프로드)" : "M4 Metal 풀가속") : "저메모리 CPU 보조"
            let vaeDesc = preset.isQwenImage21 ? "Qwen-2.1 BF16 VAE" : (effectiveFullVAE ? "풀 Flux VAE" : "경량 TAE")
            onStatus("\(preset.displayName) 로드 중 (\(modeDesc) · \(vaeDesc))...")
            onProgress(0.05, "엔진 초기화 중 (\(modeDesc))...")

            Mirage.setProgressCallback { step, total, stepTime in
                let denom = max(1, total > 0 ? total : effectiveSteps)
                let frac = min(0.92, 0.08 + 0.84 * (Double(step) / Double(denom)))
                onProgress(frac, String(format: "M4 추론 스텝 %d/%d (%.1f초/스텝 · %dx%d)", step, denom, stepTime, resolution, resolution))
            }
            defer { Mirage.setProgressCallback(nil) }

            do {
                let tLoadStart = Date()
                let engine = try await Task.detached(priority: .userInitiated) {
                    try Engine(models: files, decodeOnMetal: useMetalTurbo)
                }.value
                loadSec = Date().timeIntervalSince(tLoadStart)

                try Task.checkCancellation()

                let randomSeed = Int64.random(in: 1...2_147_483_646)
                let req = GenerationRequest(
                    prompt: prompt,
                    negativePrompt: (cfg > 1.0 && !negativePrompt.isEmpty) ? negativePrompt : nil,
                    width: resolution,
                    height: resolution,
                    steps: effectiveSteps,
                    cfgScale: cfg,
                    seed: randomSeed,
                    customSigmas: preset.customSigmas
                )

                onStatus("\(preset.displayName) 추론 중 (\(resolution)×\(resolution), \(effectiveSteps) steps, CFG \(cfg))...")
                let tGenStart = Date()
                let generated: CGImage
                if effectiveLivePreview {
                    generated = try await engine.generate(req, previewEvery: 2) { _, previewCG in
                        onPreviewImage(previewCG)
                    }
                } else {
                    generated = try await engine.generate(req)
                }
                genSec = Date().timeIntervalSince(tGenStart)
                return generated
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let baseDesc = (error as? CustomStringConvertible)?.description ?? error.localizedDescription
                let nativeLog = NativeLogCapture.shared.recentSummary()
                let fullMsg = nativeLog.isEmpty ? baseDesc : "\(baseDesc)\n--- Native sd.cpp log ---\n\(nativeLog)"
                throw NSError(
                    domain: "M4Studio.Mirage",
                    code: 500,
                    userInfo: [NSLocalizedDescriptionKey: fullMsg]
                )
            }
        }()

        onPreviewImage(baseImage)

        // 3. Optional post-processing 2x Real-ESRGAN upscale AFTER Z-Image-Turbo is fully unloaded!
        guard enableUpscale2x, let upscalerModelURL else {
            onProgress(1.0, "생성 완료 (\(baseImage.width)×\(baseImage.height))")
            return ZImageGenerationOutput(
                image: baseImage,
                loadSeconds: loadSec,
                generateSeconds: genSec,
                upscaleSeconds: 0
            )
        }

        onStatus("Z-Image 메모리 해제 완료 → Real-ESRGAN 2배 업스케일 중...")
        onProgress(0.94, "Real-ESRGAN 2x 업스케일 (\(baseImage.width)×\(baseImage.height) → \(baseImage.width * 2)×\(baseImage.height * 2))")
        try? await Task.sleep(for: .milliseconds(250))

        do {
            let tUpStart = Date()
            let upscaled: CGImage = try await Task.detached(priority: .userInitiated) {
                let upscaler = try Upscaler(modelURL: upscalerModelURL, tileSize: 256)
                return try upscaler.upscale(baseImage, factor: 2)
            }.value
            upscaleSec = Date().timeIntervalSince(tUpStart)
            onProgress(1.0, "2배 업스케일 완료 (\(upscaled.width)×\(upscaled.height))")
            return ZImageGenerationOutput(
                image: upscaled,
                loadSeconds: loadSec,
                generateSeconds: genSec,
                upscaleSeconds: upscaleSec
            )
        } catch {
            let msg = (error as? CustomStringConvertible)?.description ?? error.localizedDescription
            onStatus("업스케일 건너뜀 (원본 유지): \(msg)")
            onProgress(1.0, "원본 생성 완료 (\(baseImage.width)×\(baseImage.height))")
            return ZImageGenerationOutput(
                image: baseImage,
                loadSeconds: loadSec,
                generateSeconds: genSec,
                upscaleSeconds: 0
            )
        }
    }
}
