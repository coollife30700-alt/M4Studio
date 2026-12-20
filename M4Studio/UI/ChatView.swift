import SwiftUI

struct ChatMessageItem: Identifiable {
    let id = UUID()
    let isUser: Bool
    var text: String
    var meta: String?
}

struct ChatView: View {
    var orchestrator: MemoryOrchestrator

    @State private var selectedPreset: LLMModelPreset = ModelCatalog.defaultLLM
    @State private var inputText = ""
    @State private var messages: [ChatMessageItem] = [
        ChatMessageItem(
            isUser: false,
            text: "안녕하세요! iPad Pro M4에서 100% 오프라인으로 동작하는 로컬 LLM입니다. 첫 실행 시 Hugging Face에서 4-bit 모델을 자동으로 받아 캐시합니다.",
            meta: "MLX Metal · Ready"
        )
    ]
    @State private var downloadProgress: Double? = nil
    @State private var errorMessage: String? = nil

    var body: some View {
        VStack(spacing: 0) {
            // Top bar
            HStack(spacing: 12) {
                Picker("모델", selection: $selectedPreset) {
                    ForEach(ModelCatalog.llmPresets) { preset in
                        Text("\(preset.displayName) · \(preset.memoryTier.rawValue)")
                            .tag(preset)
                    }
                }
                .pickerStyle(.menu)
                .disabled(orchestrator.isBusy)

                Spacer()

                Button("대화 초기화") {
                    orchestrator.llmEngine.resetConversation()
                    messages = [
                        ChatMessageItem(isUser: false, text: "새 대화를 시작했습니다.", meta: selectedPreset.displayName)
                    ]
                }
                .buttonStyle(.bordered)
                .disabled(orchestrator.isBusy)
            }
            .padding()
            .background(.bar)

            if let downloadProgress, downloadProgress < 0.99 {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: downloadProgress)
                    Text("모델 다운로드 중... \(Int(downloadProgress * 100))%")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal)
                .padding(.vertical, 6)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal)
                    .padding(.top, 6)
            }

            // Messages
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(messages) { item in
                            HStack {
                                if item.isUser { Spacer(minLength: 60) }
                                VStack(alignment: .leading, spacing: 4) {
                                    if let meta = item.meta {
                                        Text(meta)
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(item.text)
                                        .textSelection(.enabled)
                                        .font(.body)
                                }
                                .padding(12)
                                .background(
                                    item.isUser ? Color.accentColor.opacity(0.18) : Color(.secondarySystemBackground),
                                    in: RoundedRectangle(cornerRadius: 14)
                                )
                                if !item.isUser { Spacer(minLength: 60) }
                            }
                            .id(item.id)
                        }
                    }
                    .padding()
                }
                .onChange(of: messages.last?.text) {
                    if let lastID = messages.last?.id {
                        proxy.scrollTo(lastID, anchor: .bottom)
                    }
                }
            }

            // Input bar
            HStack(spacing: 10) {
                TextField("오프라인 로컬 LLM에게 질문하기...", text: $inputText, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { sendMessage() }

                Button {
                    sendMessage()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                }
                .disabled(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || orchestrator.isBusy)
            }
            .padding()
            .background(.bar)
        }
        .navigationTitle("로컬 LLM 채팅")
    }

    private func sendMessage() {
        let prompt = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        inputText = ""
        errorMessage = nil

        messages.append(ChatMessageItem(isUser: true, text: prompt, meta: nil))
        let botItem = ChatMessageItem(isUser: false, text: "", meta: "\(selectedPreset.displayName) · 생성 중...")
        messages.append(botItem)
        let botIndex = messages.count - 1

        let preset = selectedPreset
        let startTime = Date()
        var chunkCount = 0

        Task {
            do {
                _ = try await orchestrator.streamChat(
                    prompt: prompt,
                    preset: preset,
                    onDownloadProgress: { frac in
                        Task { @MainActor in
                            self.downloadProgress = frac < 0.99 ? frac : nil
                        }
                    },
                    onToken: { chunk in
                        chunkCount += 1
                        messages[botIndex].text += chunk
                    }
                )
                downloadProgress = nil
                let elapsed = max(Date().timeIntervalSince(startTime), 0.1)
                let rate = Double(chunkCount) / elapsed
                messages[botIndex].meta = String(format: "%@ · %.1f chunks/s · %.1fs", preset.displayName, rate, elapsed)
            } catch {
                downloadProgress = nil
                errorMessage = "오류: \(error.localizedDescription)"
                if messages[botIndex].text.isEmpty {
                    messages[botIndex].text = "생성에 실패했습니다."
                }
            }
        }
    }
}
