import Foundation
import HuggingFace
import MLX
import MLXHuggingFace
import MLXLLM
import MLXLMCommon
import Tokenizers

@MainActor
final class LLMEngine {
    private var container: MLXLMCommon.ModelContainer?
    private var session: ChatSession?
    private(set) var loadedPreset: LLMModelPreset?

    var isLoaded: Bool { container != nil }

    func load(
        preset: LLMModelPreset,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws {
        if loadedPreset?.id == preset.id, container != nil {
            return
        }

        // Release any previous LLM before loading a new one (8GB RAM guard)
        await unload()

        let configuration = ModelConfiguration(id: preset.repoID)
        let loaded = try await LLMModelFactory.shared.loadContainer(
            from: #hubDownloader(),
            using: #huggingFaceTokenizerLoader(),
            configuration: configuration,
            progressHandler: { downloadProgress in
                progress(downloadProgress.fractionCompleted)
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
