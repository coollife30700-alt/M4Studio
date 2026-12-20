import SwiftUI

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
        case .image: return "Metal"
        case .chat: return "MLX"
        case .api: return "11434"
        case .models: return "8GB"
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
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    HStack(spacing: 8) {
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
                Text("8GB RAM 가드")
                    .font(.caption.weight(.semibold))
                Spacer()
                Text(String(format: "MLX %.2f GB", orchestrator.snapshot.mlxActiveGB))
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
