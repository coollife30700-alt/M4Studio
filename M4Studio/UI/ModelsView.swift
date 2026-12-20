import SwiftUI

struct ModelsView: View {
    var orchestrator: MemoryOrchestrator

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

                        if let msg = orchestrator.lastStatusMessage {
                            Text(msg)
                                .font(.caption)
                                .foregroundStyle(.green)
                        }
                    }
                }

                GroupBox("로컬 LLM 프리셋 (MLX Swift · 4-bit)") {
                    VStack(spacing: 12) {
                        ForEach(ModelCatalog.llmPresets) { preset in
                            let cachedGB = orchestrator.cachedSizeGB(for: preset)
                            let isInstalled = cachedGB >= 0.05
                            let isLoaded = orchestrator.llmEngine.loadedPreset?.id == preset.id
                            let isDownloadingThis = orchestrator.activeDownloadModelID == preset.id

                            HStack(alignment: .center, spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(preset.displayName)
                                            .font(.subheadline.weight(.semibold))
                                        Text(preset.memoryTier.rawValue)
                                            .font(.caption2)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(tierColor(preset.memoryTier).opacity(0.16), in: Capsule())
                                            .foregroundStyle(tierColor(preset.memoryTier))
                                        if isInstalled {
                                            Text(String(format: "✓ 설치됨 (%.2f GB)", cachedGB))
                                                .font(.caption2.weight(.medium))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.green.opacity(0.16), in: Capsule())
                                                .foregroundStyle(.green)
                                        }
                                    }
                                    Text("\(preset.repoID) · 필요 약 \(String(format: "%.1f", preset.estimatedRAMGB)) GB")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                    Text(preset.summary)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                if isDownloadingThis {
                                    VStack(alignment: .trailing, spacing: 4) {
                                        HStack(spacing: 6) {
                                            ProgressView().controlSize(.small)
                                            Text("\(Int(orchestrator.downloadFraction * 100))%")
                                                .font(.caption.monospacedDigit().weight(.bold))
                                        }
                                        ProgressView(value: orchestrator.downloadFraction)
                                            .frame(width: 110)
                                    }
                                } else {
                                    HStack(spacing: 8) {
                                        if isInstalled {
                                            Button(role: .destructive) {
                                                orchestrator.deleteCache(for: preset)
                                            } label: {
                                                Image(systemName: "trash")
                                            }
                                            .buttonStyle(.bordered)
                                            .disabled(orchestrator.isBusy)
                                        }

                                        Button(isLoaded ? "메모리 로드됨" : (isInstalled ? "메모리 로드" : "다운로드 / 로드")) {
                                            orchestrator.startPreloadLLM(preset)
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .disabled(orchestrator.isBusy || isLoaded)
                                    }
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
}
