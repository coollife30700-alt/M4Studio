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

@MainActor
final class ZImageEngine {
    static let textEncoderFilename = "Qwen3-4B-Instruct-2507-Q4_K_M.gguf"
    static let textEncoderURL = URL(string: "https://huggingface.co/jc-builds/Z-Image-Turbo-iOS/resolve/main/Qwen3-4B-Instruct-2507-Q4_K_M.gguf")!

    static let vaeFilename = "ae.safetensors"
    static let vaeURL = URL(string: "https://huggingface.co/jc-builds/Z-Image-Turbo-iOS/resolve/main/ae.safetensors")!

    static let taePreviewFilename = "taef1.safetensors"
    static let taePreviewURL = URL(string: "https://huggingface.co/jc-builds/Z-Image-Turbo-iOS/resolve/main/taef1.safetensors")!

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
        let shared = [Self.textEncoderFilename, Self.vaeFilename, Self.taePreviewFilename, Self.upscalerFilename]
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
        enableUpscale2x: Bool,
        onStatus: @escaping @Sendable (String) -> Void,
        onProgress: @escaping @Sendable (Double, String) -> Void,
        onPreviewImage: @escaping @Sendable (CGImage) -> Void
    ) async throws -> CGImage {
        guard let ggufName = preset.zImageGGUFFilename,
              let ggufURL = preset.zImageGGUFDownloadURL
        else {
            throw NSError(
                domain: "M4Studio.ZImageEngine",
                code: 400,
                userInfo: [NSLocalizedDescriptionKey: "Z-Image GGUF 프리셋이 아닙니다."]
            )
        }

        // 1. Ensure required Z-Image-Turbo GGUF + Qwen3-4B text encoder + Flux VAE + TAE preview files
        let diffusionURL = try await ensureFile(
            remoteURL: ggufURL,
            filename: ggufName,
            label: preset.displayName,
            onStatus: onStatus,
            onDownloadProgress: onProgress
        )
        let textEncoderURL = try await ensureFile(
            remoteURL: Self.textEncoderURL,
            filename: Self.textEncoderFilename,
            label: "Qwen3-4B 텍스트 인코더",
            onStatus: onStatus,
            onDownloadProgress: onProgress
        )
        let vaeURL = try await ensureFile(
            remoteURL: Self.vaeURL,
            filename: Self.vaeFilename,
            label: "Flux VAE (ae.safetensors)",
            onStatus: onStatus,
            onDownloadProgress: onProgress
        )
        let previewURL = try await ensureFile(
            remoteURL: Self.taePreviewURL,
            filename: Self.taePreviewFilename,
            label: "실시간 프리뷰 디코더 (taef1)",
            onStatus: onStatus,
            onDownloadProgress: onProgress
        )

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

        // 2. Run Z-Image-Turbo inside an isolated scope so Mirage.Engine frees all GB of RAM
        //    immediately upon returning (before running optional Real-ESRGAN 2x upscaler!)
        NativeLogCapture.shared.startIfNeeded()
        NativeLogCapture.shared.clear()

        let baseImage: CGImage = try await {
            // Official Mirage iOS Quick Start: pass taef1 as taeDecoder (23MB vs 1.4GB VAE decode)
            let files = ModelFiles(
                diffusionModel: diffusionURL,
                vae: vaeURL,
                textEncoder: textEncoderURL,
                taeDecoder: previewURL
            )

            onStatus("Z-Image-Turbo 엔진 로드 중 (Mirage Metal + disk offload)...")
            onProgress(0.05, "GGUF + Metal 초기화 중...")

            do {
                // decodeOnMetal: false keeps VAE/TAE decode memory-safe on 8GB iPadOS
                let engine = try await Task.detached(priority: .userInitiated) {
                    try Engine(models: files, decodeOnMetal: false)
                }.value

                try Task.checkCancellation()

                let clampedSteps = max(1, min(steps, preset.maxSteps8GB))
                let randomSeed = Int64.random(in: 1...2_147_483_646)
                // Z-Image-Turbo distills CFG=1.0; pass negativePrompt: nil just like MirageTests
                let req = GenerationRequest(
                    prompt: prompt,
                    negativePrompt: nil,
                    width: resolution,
                    height: resolution,
                    steps: clampedSteps,
                    cfgScale: 1.0,
                    seed: randomSeed
                )

                onStatus("Z-Image-Turbo Metal 추론 중 (\(resolution)×\(resolution), \(clampedSteps) steps)...")
                let generated = try await engine.generate(req, previewEvery: 1) { step, previewCG in
                    let frac = min(0.92, Double(step) / Double(clampedSteps))
                    onProgress(frac, "Z-Image-Turbo 스텝 \(step)/\(clampedSteps) (\(resolution)×\(resolution))")
                    onPreviewImage(previewCG)
                }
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
            return baseImage
        }

        onStatus("Z-Image 메모리 해제 완료 → Real-ESRGAN 2배 업스케일 중...")
        onProgress(0.94, "Real-ESRGAN 2x 업스케일 (\(baseImage.width)×\(baseImage.height) → \(baseImage.width * 2)×\(baseImage.height * 2))")
        try? await Task.sleep(for: .milliseconds(250))

        do {
            let upscaled: CGImage = try await Task.detached(priority: .userInitiated) {
                let upscaler = try Upscaler(modelURL: upscalerModelURL, tileSize: 256)
                return try upscaler.upscale(baseImage, factor: 2)
            }.value
            onProgress(1.0, "2배 업스케일 완료 (\(upscaled.width)×\(upscaled.height))")
            return upscaled
        } catch {
            let msg = (error as? CustomStringConvertible)?.description ?? error.localizedDescription
            onStatus("업스케일 건너뜀 (원본 유지): \(msg)")
            onProgress(1.0, "원본 생성 완료 (\(baseImage.width)×\(baseImage.height))")
            return baseImage
        }
    }
}
