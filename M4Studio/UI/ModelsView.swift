import SwiftUI

struct ModelsView: View {
    var orchestrator: MemoryOrchestrator

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GroupBox("실시간 기기 & iRAM+ (Increased Memory Limit) 상태") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            statCell("기기 물리 RAM", String(format: "%.1f GB", orchestrator.snapshot.physicalGB))
                            statCell("앱 가용 여유", String(format: "%.2f GB", orchestrator.snapshot.availableGB))
                            statCell("관측 최대 여유", String(format: "%.2f GB", orchestrator.peakAvailableGB))
                            statCell("MLX GPU 활성", String(format: "%.2f GB", orchestrator.snapshot.mlxActiveGB))
                        }

                        HStack(spacing: 8) {
                            Image(systemName: orchestrator.isIRAMPlusActive ? "bolt.shield.fill" : "shield")
                                .foregroundStyle(orchestrator.isIRAMPlusActive ? .green : .orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(orchestrator.isIRAMPlusActive
                                     ? "iRAM+ 활성됨 — Increased Memory Limit이 작동 중입니다!"
                                     : "표준 메모리 모드 — iRAM+ / GetMoreRam 서명 시 가용 RAM이 확장됩니다.")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(orchestrator.isIRAMPlusActive ? .green : .primary)
                                Text("M4Studio.ipa에는 increased-memory-limit + extended-virtual-addressing 권한이 내장되어 있습니다. SideStore + GetMoreRam / 유료 인증서로 서명하면 Q6_K(6-bit)와 8B LLM 여유가 크게 늘어납니다.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            (orchestrator.isIRAMPlusActive ? Color.green : Color.orange).opacity(0.10),
                            in: RoundedRectangle(cornerRadius: 10)
                        )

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

                GroupBox("Z-Image-Turbo / Qwen-Image-2.1 (GGUF · Mirage Metal) & Real-ESRGAN 캐시") {
                    VStack(spacing: 12) {
                        let sharedGB = orchestrator.zImageSharedAssetsGB()
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("공용 컴포넌트 (Qwen3 인코더 + Flux/Qwen2.1 VAE + TAE + Real-ESRGAN)")
                                    .font(.caption.weight(.semibold))
                                Text(sharedGB > 0.01 ? String(format: "로컬 캐시: %.2f GB", sharedGB) : "아직 미다운로드 (첫 이미지 생성 시 자동 다운로드)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if sharedGB > 0.01 {
                                Button("이미지 캐시 전체 삭제", role: .destructive) {
                                    orchestrator.deleteAllZImageCache()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(orchestrator.isBusy)
                            }
                        }

                        Divider()

                        let mirageModels = DiffusionPresetKind.allCases.filter(\.usesMirageEngine)
                        ForEach(mirageModels) { kind in
                            let cachedGB = orchestrator.zImageCachedGB(for: kind)
                            let isInstalled = cachedGB >= 0.05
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
                                        if isInstalled {
                                            Text(String(format: "✓ 설치됨 (%.2f GB)", cachedGB))
                                                .font(.caption2.weight(.medium))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.green.opacity(0.16), in: Capsule())
                                                .foregroundStyle(.green)
                                        }
                                    }
                                    Text(kind.summary)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if isInstalled {
                                    Button(role: .destructive) {
                                        orchestrator.deleteZImageCache(for: kind)
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.bordered)
                                    .disabled(orchestrator.isBusy)
                                } else {
                                    Text("생성 시 자동 다운로드")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            if kind != mirageModels.last {
                                Divider()
                            }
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
        case .iramPlus: return .purple
        }
    }
}
