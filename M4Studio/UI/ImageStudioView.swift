import Photos
import SwiftUI
import UIKit

struct ImageStudioView: View {
    var orchestrator: MemoryOrchestrator

    @State private var prompt = "비 오는 밤 서울 을지로 골목, 젖은 아스팔트에 반사되는 네온사인, 영화 같은 시네마틱 조명"
    @State private var negativePrompt = "blurry, low quality, distorted"
    @State private var selectedPreset: DiffusionPresetKind = ModelCatalog.defaultDiffusion
    @State private var steps: Double = 2
    @State private var enhanceWithLLM = true

    @State private var statusText = "대기 중"
    @State private var progress: Double = 0
    @State private var generatedImage: CGImage? = nil
    @State private var revisedPrompt: String? = nil
    @State private var elapsedText: String? = nil
    @State private var errorMessage: String? = nil
    @State private var saveBanner: String? = nil

    var body: some View {
        ScrollView {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 20) {
                    controlsColumn.frame(maxWidth: 380)
                    previewColumn.frame(maxWidth: .infinity)
                }
                VStack(spacing: 16) {
                    controlsColumn
                    previewColumn
                }
            }
            .padding()
        }
        .navigationTitle("이미지 스튜디오")
        .onChange(of: selectedPreset) { _, newValue in
            steps = Double(newValue.defaultSteps)
        }
    }

    private var controlsColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox("프롬프트") {
                VStack(alignment: .leading, spacing: 10) {
                    TextEditor(text: $prompt)
                        .frame(minHeight: 84)
                        .padding(6)
                        .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 8))

                    Toggle(isOn: $enhanceWithLLM) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("LLM 프롬프트 강화 + 자동 메모리 스왑")
                                .font(.subheadline.weight(.medium))
                            Text("한국어 아이디어를 4B LLM이 영문으로 변환한 뒤 RAM을 비우고 이미지를 생성합니다.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if selectedPreset == .sd21Base {
                        TextField("네거티브 프롬프트", text: $negativePrompt)
                            .textFieldStyle(.roundedBorder)
                            .font(.caption)
                    }
                }
            }

            GroupBox("생성 설정 (8GB M4 최적화)") {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("모델", selection: $selectedPreset) {
                        ForEach(DiffusionPresetKind.allCases) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                    .pickerStyle(.menu)

                    Text(selectedPreset.summary)
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("스텝 (Steps)")
                                .font(.caption)
                            Spacer()
                            Text("\(Int(steps)) steps")
                                .font(.caption.monospacedDigit())
                        }
                        Slider(
                            value: $steps,
                            in: 1...Double(selectedPreset.maxSteps8GB),
                            step: 1
                        )
                    }

                    Button {
                        startGeneration()
                    } label: {
                        HStack {
                            if orchestrator.isBusy {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "sparkles")
                            }
                            Text(orchestrator.isBusy ? "생성 중..." : "로컬 이미지 생성 시작")
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(orchestrator.isBusy || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            GroupBox("8GB 파이프라인 진행 상태") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(PipelineStage.allCases, id: \.rawValue) { stage in
                        HStack(spacing: 8) {
                            Image(systemName: iconForStage(stage))
                                .foregroundStyle(colorForStage(stage))
                            Text(stage.title)
                                .font(.caption)
                                .foregroundStyle(colorForStage(stage))
                        }
                    }

                    if orchestrator.isBusy {
                        ProgressView(value: progress)
                            .padding(.top, 4)
                    }

                    Text(statusText)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)

                    if let revisedPrompt {
                        Text("적용된 프롬프트: \(revisedPrompt)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
        }
    }

    private var previewColumn: some View {
        GroupBox("생성 결과 (M4 Metal GPU)") {
            VStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14)
                        .fill(Color(.tertiarySystemBackground))
                        .aspectRatio(1, contentMode: .fit)

                    if let generatedImage {
                        Image(decorative: generatedImage, scale: 1.0)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: "photo.on.rectangle.angled")
                                .font(.largeTitle)
                                .foregroundStyle(.secondary)
                            Text("생성된 이미지가 여기에 표시됩니다")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text("첫 실행 시 Hugging Face에서 모델을 다운로드합니다.")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .padding()
                    }
                }

                HStack {
                    if let elapsedText {
                        Text(elapsedText)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let saveBanner {
                        Text(saveBanner)
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                    if let generatedImage {
                        Button {
                            saveToPhotos(generatedImage)
                        } label: {
                            Label("사진첩 저장", systemImage: "square.and.arrow.down")
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
        }
    }

    private func iconForStage(_ stage: PipelineStage) -> String {
        guard let current = orchestrator.currentPipelineStage else {
            return generatedImage != nil ? "checkmark.circle.fill" : "circle"
        }
        if stage.rawValue < current.rawValue { return "checkmark.circle.fill" }
        if stage.rawValue == current.rawValue { return "record.circle" }
        return "circle"
    }

    private func colorForStage(_ stage: PipelineStage) -> Color {
        guard let current = orchestrator.currentPipelineStage else {
            return generatedImage != nil ? .green : .secondary
        }
        if stage.rawValue < current.rawValue { return .green }
        if stage.rawValue == current.rawValue { return .accentColor }
        return .secondary
    }

    private func startGeneration() {
        errorMessage = nil
        saveBanner = nil
        revisedPrompt = nil
        elapsedText = nil
        progress = 0

        let userPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let neg = negativePrompt
        let preset = selectedPreset
        let stepCount = Int(steps)
        let useLLM = enhanceWithLLM

        Task {
            do {
                let result = try await orchestrator.runImagePipeline(
                    prompt: userPrompt,
                    negativePrompt: neg,
                    diffusionPreset: preset,
                    steps: stepCount,
                    enhanceWithLLM: useLLM,
                    onStatus: { text in
                        self.statusText = text
                    },
                    onProgress: { frac in
                        self.progress = frac
                    },
                    onPreviewImage: { img in
                        self.generatedImage = img
                    }
                )
                self.revisedPrompt = result.revisedPrompt
                self.elapsedText = String(format: "완료 · %.1f초", result.elapsedSeconds)
            } catch {
                self.errorMessage = "생성 실패: \(error.localizedDescription)"
                self.statusText = "오류 발생"
            }
        }
    }

    private func saveToPhotos(_ cgImage: CGImage) {
        let uiImage = UIImage(cgImage: cgImage)
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in
                    saveBanner = "사진첩 권한이 필요합니다."
                }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAsset(from: uiImage)
            }) { success, _ in
                Task { @MainActor in
                    saveBanner = success ? "사진첩에 저장됨!" : "저장 실패"
                }
            }
        }
    }
}
