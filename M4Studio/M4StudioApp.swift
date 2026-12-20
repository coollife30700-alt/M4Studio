import SwiftUI

@main
struct M4StudioApp: App {
    @State private var orchestrator: MemoryOrchestrator
    @State private var apiServer: LocalAPIServer

    init() {
        let orch = MemoryOrchestrator()
        let server = LocalAPIServer(orchestrator: orch)
        _orchestrator = State(initialValue: orch)
        _apiServer = State(initialValue: server)
    }

    var body: some Scene {
        WindowGroup {
            ContentView(orchestrator: orchestrator, apiServer: apiServer)
                .onAppear {
                    if !apiServer.isRunning {
                        apiServer.start(port: 11434)
                    }
                }
        }
    }
}
