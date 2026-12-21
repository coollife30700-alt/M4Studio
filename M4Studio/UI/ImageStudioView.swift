import Photos
import SwiftUI
import UIKit

struct ImageStudioView: View {
    var orchestrator: MemoryOrchestrator

    @State private var prompt = "A photorealistic rainy Seoul Euljiro narrow alleyway at night, glowing neon Korean signs reflecting on wet asphalt, cinematic moody lighting, 35mm film lens, sharp focus"
    @State private var negativePrompt = "blurry, low quality, distorted, watermark"
    @State private var selectedPreset: DiffusionPresetKind = .zImageQ4KM
    @State private var resolution: ZImageResolutionPreset = .px768
    @State private var steps: Double = 9
    @State private var enhanceWithLLM = false
    @State private var useFullVAE = true
    @State private var useMetalTurbo = true
    @State private var enableLivePreview = false
    @State private var enableUpscale2x = true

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
                    controlsColumn.frame(maxWidth: 400)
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
            if !newValue.usesMirageEngine {
                enableUpscale2x = false
            } else {
                enableUpscale2x = true
            }
            if newValue.isQwenImage21 && resolution == .px1024 {
                resolution = .px768
            }
        }
    }

    private var controlsColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox("프롬프트") {
                VStack(alignment: .leading, spacing: 10) {
                    TextEditor(text: $prompt)
                        .frame(minHeight: 88)
                        .padding(6)
                        .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 8))

                    Toggle(isOn: $enhanceWithLLM) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("MLX 4B LLM으로 프롬프트 먼저 강화")
                                .font(.subheadline.weight(.medium))
                            Text(selectedPreset.usesMirageEngine
                                 ? "Z-Image / Qwen-Image-2.1은 자체 Qwen3 인코더를 내장해 끄고 써도 한국어/영어 이해력이 뛰어납니다."
                                 : "한국어 아이디어를 4B LLM이 영문으로 변환한 뒤 RAM을 비우고 이미지를 생성합니다.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if selectedPreset == .sd21Base || selectedPreset.usesMirageEngine {
                        TextField("네거티브 프롬프트 (선택)", text: $negativePrompt)
                            .textFieldStyle(.roundedBorder)
                            .font(.caption)
                    }
                }
            }

            GroupBox("모델 & 8GB / iRAM+ 최적화") {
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

                    if (selectedPreset == .zImageQ6K || selectedPreset.isQwenImage21) && !orchestrator.isIRAMPlusActive {
                        Label("현재 표준 8GB 메모리 모드입니다. \(selectedPreset.displayName)는 iRAM+가 켜져 있어야 안정적입니다.", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }

                    if selectedPreset.usesMirageEngine {
                        Picker("기본 해상도", selection: $resolution) {
                            ForEach(ZImageResolutionPreset.allCases) { res in
                                Text(res.label).tag(res)
                            }
                        }
                        .pickerStyle(.menu)

                        if selectedPreset.isZImage {
                            Toggle(isOn: $useFullVAE) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("풀 Flux VAE 디코딩 (최고 화질)")
                                        .font(.subheadline.weight(.medium))
                                    Text("10MB 경량 근사(taef1) 대신 335MB 풀 VAE로 피부·눈·질감을 선명하게 디코딩합니다.")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                        Toggle(isOn: $useMetalTurbo) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(selectedPreset.isQwenImage21 ? "M4 Metal 가속 (8B 인코더 안전 오프로드)" : "M4 Metal 풀가속 (속도 대폭 향상)")
                                    .font(.subheadline.weight(.medium))
                                Text(selectedPreset.isQwenImage21
                                     ? "DiT와 0.63GB VAE를 M4 GPU로 실행하고, 8B 인코더는 디스크 오프로드로 메모리 튕김을 방지합니다."
                                     : "Qwen3-4B 인코더 + VAE까지 M4 GPU로 실행하고 n_cb=2로 최적화합니다.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if selectedPreset.isZImage {
                            Toggle(isOn: $enableLivePreview) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("실시간 스텝 프리뷰 (끄면 더 빠름)")
                                        .font(.subheadline.weight(.medium))
                                    Text("켜면 2스텝마다 중간 그림을 보여줍니다. 꺼도 상단 스텝 진행률은 표시됩니다.")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                        Toggle(isOn: $enableUpscale2x) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Real-ESRGAN 2배 업스케일 (후처리)")
                                    .font(.subheadline.weight(.medium))
                                Text("생성 본체 언로드 후 67MB 초경량 업스케일러로 \(resolution.rawValue * 2)×\(resolution.rawValue * 2) 선명하게 확대합니다.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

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

            GroupBox("단계별 메모리 스왑 상태") {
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

                    if let revisedPrompt, enhanceWithLLM {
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
        GroupBox("생성 결과 (M4 Metal GPU · 실시간 스텝 프리뷰)") {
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
                            Text("Z-Image-Turbo / SDXL 생성 결과가 여기에 표시됩니다")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text("첫 실행 시 GGUF 모델 + Qwen3-4B 인코더 + VAE를 자동 다운로드합니다.")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .multilineTextAlignment(.center)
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
        let res = resolution.rawValue
        let stepCount = Int(steps)
        let useLLM = enhanceWithLLM
        let fullVAE = useFullVAE
        let turbo = useMetalTurbo
        let livePrev = enableLivePreview
        let useUpscale = enableUpscale2x && preset.usesMirageEngine

        Task {
            do {
                let result = try await orchestrator.runImagePipeline(
                    prompt: userPrompt,
                    negativePrompt: neg,
                    diffusionPreset: preset,
                    resolution: res,
                    steps: stepCount,
                    enhanceWithLLM: useLLM,
                    useFullVAE: fullVAE,
                    useMetalTurbo: turbo,
                    enableLivePreview: livePrev,
                    enableUpscale2x: useUpscale,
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
                if result.timingBreakdown.isEmpty {
                    self.elapsedText = String(format: "완료 · %d×%d · %.1f초", result.width, result.height, result.elapsedSeconds)
                } else {
                    self.elapsedText = String(format: "완료 · %d×%d · 총 %.1f초 (%@)", result.width, result.height, result.elapsedSeconds, result.timingBreakdown)
                }
            } catch {
                self.errorMessage = "생성 실패: \(MemoryOrchestrator.formatError(error))"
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
