import Foundation
import HuggingFace
import MLX
import MLXHuggingFace
import MLXLLM
import MLXLMCommon
import Tokenizers

struct DownloadProgressInfo: Sendable {
    let fraction: Double
    let completedUnitCount: Int64
    let totalUnitCount: Int64
    let detail: String
}

@MainActor
final class LLMEngine {
    private var container: MLXLMCommon.ModelContainer?
    private var session: ChatSession?
    private(set) var loadedPreset: LLMModelPreset?

    private let hubClient: HubClient
    let cacheRootURL: URL

    var isLoaded: Bool { container != nil }

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let modelsDir = appSupport.appendingPathComponent("M4Studio/Models", isDirectory: true)
        try? FileManager.default.createDirectory(at: modelsDir, withIntermediateDirectories: true)
        self.cacheRootURL = modelsDir

        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 7200
        let urlSession = URLSession(configuration: config)
        self.hubClient = HubClient(session: urlSession, cache: HubCache(cacheDirectory: modelsDir))
    }

    func repoCacheDirectory(for repoID: String) -> URL {
        let folderName = "models--" + repoID.replacingOccurrences(of: "/", with: "--")
        return cacheRootURL.appendingPathComponent(folderName, isDirectory: true)
    }

    func cachedSizeBytes(for repoID: String) -> UInt64 {
        let dir = repoCacheDirectory(for: repoID)
        guard FileManager.default.fileExists(atPath: dir.path) else { return 0 }
        guard let enumerator = FileManager.default.enumerator(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: UInt64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true,
                  let size = values.fileSize
            else { continue }
            total += UInt64(size)
        }
        return total
    }

    func deleteCache(for repoID: String) throws {
        if loadedPreset?.repoID == repoID {
            self.session = nil
            self.container = nil
            self.loadedPreset = nil
            Memory.clearCache()
        }
        let dir = repoCacheDirectory(for: repoID)
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
    }

    func load(
        preset: LLMModelPreset,
        progress: @escaping @Sendable (DownloadProgressInfo) -> Void = { _ in }
    ) async throws {
        if loadedPreset?.id == preset.id, container != nil {
            return
        }

        // Release any previous LLM before loading a new one (8GB RAM guard)
        await unload()

        let configuration = ModelConfiguration(id: preset.repoID)
        let client = self.hubClient
        let loaded = try await LLMModelFactory.shared.loadContainer(
            from: #hubDownloader(client),
            using: #huggingFaceTokenizerLoader(),
            configuration: configuration,
            progressHandler: { downloadProgress in
                let rawDetail: String? = downloadProgress.localizedAdditionalDescription
                let fallbackDetail: String? = downloadProgress.localizedDescription
                let detail = rawDetail ?? fallbackDetail ?? ""
                progress(
                    DownloadProgressInfo(
                        fraction: downloadProgress.fractionCompleted,
                        completedUnitCount: downloadProgress.completedUnitCount,
                        totalUnitCount: downloadProgress.totalUnitCount,
                        detail: detail
                    )
                )
            }
        )

        self.container = loaded
        self.loadedPreset = preset
        self.session = nil
    }

    func resetConversation() {
        self.session = nil
    }

    func streamRespond(
        prompt: String,
        systemPrompt: String,
        onToken: @escaping @MainActor (String) -> Void
    ) async throws -> String {
        guard let container else {
            throw NSError(
                domain: "M4Studio.LLMEngine",
                code: 400,
                userInfo: [NSLocalizedDescriptionKey: "LLM 모델이 로드되지 않았습니다."]
            )
        }

        let activeSession: ChatSession
        if let existing = session {
            activeSession = existing
        } else {
            let newSession = ChatSession(container, instructions: systemPrompt)
            self.session = newSession
            activeSession = newSession
        }

        var fullOutput = ""
        for try await chunk in activeSession.streamResponse(to: prompt) {
            fullOutput += chunk
            onToken(chunk)
        }
        return fullOutput
    }

    func generateSingleShot(prompt: String, systemPrompt: String) async throws -> String {
        guard let container else {
            throw NSError(
                domain: "M4Studio.LLMEngine",
                code: 400,
                userInfo: [NSLocalizedDescriptionKey: "LLM 모델이 로드되지 않았습니다."]
            )
        }
        let oneShotSession = ChatSession(container, instructions: systemPrompt)
        return try await oneShotSession.respond(to: prompt)
    }

    func unload() async {
        if let session {
            await session.clear()
        }
        self.session = nil
        self.container = nil
        self.loadedPreset = nil
        Memory.clearCache()
    }
}
