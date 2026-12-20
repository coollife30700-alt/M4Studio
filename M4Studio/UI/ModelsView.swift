import SwiftUI

struct ModelsView: View {
    var orchestrator: MemoryOrchestrator

    @State private var loadingID: String? = nil
    @State private var progress: Double = 0
    @State private var statusBanner: String? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GroupBox("실시간 기기 & 8GB RAM 상태") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            statCell("기기 물리 RAM", String(format: "%.1f GB", orchestrator.snapshot.physicalGB))
                            statCell("앱 가용 여유", String(format: "%.2f GB", orchestrator.snapshot.availableGB))
                            statCell("MLX GPU 활성", String(format: "%.2f GB", orchestrator.snapshot.mlxActiveGB))
                            statCell("MLX 캐시", String(format: "%.2f GB", orchestrator.snapshot.mlxCacheGB))
                        }

                        HStack {
                            Text("상주 엔진: \(orchestrator.activeState.label)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("모든 모델 언로드 & 캐시 비우기") {
                                Task { await orchestrator.purgeAll() }
                            }
                            .buttonStyle(.bordered)
                            .disabled(orchestrator.isBusy)
                        }

                        if let statusBanner {
                            Text(statusBanner)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                GroupBox("로컬 LLM 프리셋 (MLX Swift · 4-bit)") {
                    VStack(spacing: 10) {
                        ForEach(ModelCatalog.llmPresets) { preset in
                            HStack(alignment: .center, spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(preset.displayName)
                                            .font(.subheadline.weight(.semibold))
                                        Text(preset.memoryTier.rawValue)
                                            .font(.caption2)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(tierColor(preset.memoryTier).opacity(0.16), in: Capsule())
                                            .foregroundStyle(tierColor(preset.memoryTier))
                                    }
                                    Text("\(preset.repoID) · 약 \(String(format: "%.1f", preset.estimatedRAMGB)) GB")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                    Text(preset.summary)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if loadingID == preset.id {
                                    ProgressView(value: progress)
                                        .frame(width: 80)
                                } else {
                                    Button(orchestrator.llmEngine.loadedPreset?.id == preset.id ? "로드됨" : "다운로드 / 로드") {
                                        preloadLLM(preset)
                                    }
                                    .buttonStyle(.bordered)
                                    .disabled(orchestrator.isBusy || orchestrator.llmEngine.loadedPreset?.id == preset.id)
                                }
                            }
                            if preset.id != ModelCatalog.llmPresets.last?.id {
                                Divider()
                            }
                        }
                    }
                }

                GroupBox("로컬 이미지 생성 프리셋 (MLX Stable Diffusion · 4-bit)") {
                    VStack(spacing: 10) {
                        ForEach(DiffusionPresetKind.allCases) { kind in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(kind.displayName)
                                            .font(.subheadline.weight(.semibold))
                                        Text(kind.memoryTier.rawValue)
                                            .font(.caption2)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(tierColor(kind.memoryTier).opacity(0.16), in: Capsule())
                                            .foregroundStyle(tierColor(kind.memoryTier))
                                    }
                                    Text("약 \(String(format: "%.1f", kind.estimatedRAMGB)) GB · 기본 \(kind.defaultSteps) steps (최대 \(kind.maxSteps8GB) steps)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                    Text(kind.summary)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("생성 시 자동 로드/해제")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            if kind != DiffusionPresetKind.allCases.last {
                                Divider()
                            }
                        }
                    }
                }
            }
            .padding()
        }
        .navigationTitle("모델 & 8GB 관리")
    }

    private func statCell(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.monospacedDigit().weight(.semibold))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func tierColor(_ tier: MemoryTier) -> Color {
        switch tier {
        case .optimal, .light: return .green
        case .tight: return .orange
        }
    }

    private func preloadLLM(_ preset: LLMModelPreset) {
        loadingID = preset.id
        progress = 0
        statusBanner = "\(preset.displayName) 준비 중..."
        Task {
            do {
                try await orchestrator.prepareForLLM(preset) { frac in
                    Task { @MainActor in self.progress = frac }
                }
                statusBanner = "\(preset.displayName) 로드 완료!"
            } catch {
                statusBanner = "로드 실패: \(error.localizedDescription)"
            }
            loadingID = nil
        }
    }
}
