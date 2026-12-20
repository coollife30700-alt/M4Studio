import SwiftUI
import UIKit

enum WorkspaceTab: String, CaseIterable, Identifiable {
    case image = "이미지 스튜디오"
    case chat = "로컬 LLM 채팅"
    case api = "Local API 서버"
    case models = "모델 & 8GB 관리"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .image: return "wand.and.stars"
        case .chat: return "bubble.left.and.bubble.right"
        case .api: return "network"
        case .models: return "cpu"
        }
    }

    var badge: String {
        switch self {
        case .image: return "Z-Img"
        case .chat: return "MLX"
        case .api: return "11434"
        case .models: return "iRAM+"
        }
    }
}

struct ContentView: View {
    var orchestrator: MemoryOrchestrator
    var apiServer: LocalAPIServer

    @State private var selectedTab: WorkspaceTab? = .image

    var body: some View {
        NavigationSplitView {
            List(WorkspaceTab.allCases, selection: $selectedTab) { tab in
                NavigationLink(value: tab) {
                    HStack {
                        Label(tab.rawValue, systemImage: tab.icon)
                        Spacer()
                        Text(tab.badge)
                            .font(.caption2.monospaced())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                    }
                }
            }
            .navigationTitle("M4 Studio")
            .safeAreaInset(edge: .bottom) {
                sidebarMemoryCard
            }
        } detail: {
            VStack(spacing: 0) {
                // Global Download / Inference HUD (visible across ALL tabs!)
                if let dlTitle = orchestrator.activeDownloadTitle {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("진행 중: \(dlTitle)")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("\(Int(orchestrator.downloadFraction * 100))%")
                                .font(.caption.monospacedDigit().weight(.bold))
                            Button("취소") {
                                orchestrator.cancelActiveDownload()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        ProgressView(value: orchestrator.downloadFraction)
                        Text(orchestrator.downloadDetail)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    .padding(12)
                    .background(Color.accentColor.opacity(0.12))
                    Divider()
                }

                // Global Error Banner (bright red, copyable exact error!)
                if let err = orchestrator.lastError {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("복사") {
                            UIPasteboard.general.string = err
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        Button {
                            orchestrator.clearError()
                        } label: {
                            Image(systemName: "xmark")
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(12)
                    .background(Color.red.opacity(0.12))
                    Divider()
                }

                Group {
                    switch selectedTab ?? .image {
                    case .image:
                        ImageStudioView(orchestrator: orchestrator)
                    case .chat:
                        ChatView(orchestrator: orchestrator)
                    case .api:
                        LocalAPIView(orchestrator: orchestrator, apiServer: apiServer)
                    case .models:
                        ModelsView(orchestrator: orchestrator)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    HStack(spacing: 8) {
                        Text(orchestrator.isIRAMPlusActive ? "iRAM+ ON" : "표준 RAM")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                (orchestrator.isIRAMPlusActive ? Color.green : Color.secondary).opacity(0.18),
                                in: Capsule()
                            )
                            .foregroundStyle(orchestrator.isIRAMPlusActive ? .green : .secondary)

                        Circle()
                            .fill(memoryStatusColor)
                            .frame(width: 8, height: 8)
                        Text("여유 \(String(format: "%.1f", orchestrator.snapshot.availableGB)) GB")
                            .font(.caption.monospacedDigit())
                        Text("·")
                            .foregroundStyle(.secondary)
                        Text(orchestrator.activeState.label)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.thinMaterial, in: Capsule())

                    Button {
                        Task { await orchestrator.purgeAll() }
                    } label: {
                        Label("메모리 비우기", systemImage: "trash.slash")
                    }
                    .disabled(orchestrator.isBusy)
                }
            }
        }
    }

    private var memoryStatusColor: Color {
        let free = orchestrator.snapshot.availableGB
        if free < 1.2 { return .red }
        if free < 2.2 { return .orange }
        return .green
    }

    private var sidebarMemoryCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(orchestrator.isIRAMPlusActive ? "iRAM+ 활성" : "8GB RAM 가드")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(orchestrator.isIRAMPlusActive ? .green : .primary)
                Spacer()
                Text(String(format: "최대 %.1f GB", orchestrator.peakAvailableGB))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("앱 가용 여유")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "%.2f GB", orchestrator.snapshot.availableGB))
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(memoryStatusColor)
            }
            HStack {
                Text("Local API")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(apiServer.isRunning ? "ON :\(apiServer.port)" : "OFF")
                    .font(.caption2.monospaced())
                    .foregroundStyle(apiServer.isRunning ? .green : .secondary)
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }
}
