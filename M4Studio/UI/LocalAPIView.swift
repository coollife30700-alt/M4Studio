import SwiftUI
import UIKit

struct LocalAPIView: View {
    var orchestrator: MemoryOrchestrator
    var apiServer: LocalAPIServer

    @State private var copiedHint = false

    private var curlExample: String {
        """
        curl http://127.0.0.1:\(apiServer.port)/v1/chat/completions \\
          -H "Content-Type: application/json" \\
          -d '{
            "model": "qwen3-4b",
            "messages": [{"role": "user", "content": "Hello from iPad M4!"}]
          }'
        """
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GroupBox("OpenAI 호환 로컬 서버 (Network.framework)") {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle(isOn: Binding(
                            get: { apiServer.isRunning },
                            set: { enabled in
                                if enabled {
                                    apiServer.start(port: apiServer.port)
                                } else {
                                    apiServer.stop()
                                }
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(apiServer.isRunning ? "실행 중: http://127.0.0.1:\(apiServer.port)" : "서버 중지됨")
                                    .font(.headline.monospaced())
                                Text("아이패드 내 단축어(Shortcuts), Safari, UTM Linux 에이전트에서 M4 GPU를 호출할 수 있습니다.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if let err = apiServer.lastError {
                            Text("오류: \(err)")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                }

                GroupBox("지원 엔드포인트") {
                    VStack(alignment: .leading, spacing: 8) {
                        endpointRow("GET", "/health", "앱 여유 RAM, MLX GPU 사용량, 현재 상주 엔진 상태")
                        Divider()
                        endpointRow("GET", "/v1/models", "사용 가능한 LLM 및 이미지 모델 목록")
                        Divider()
                        endpointRow("POST", "/v1/chat/completions", "OpenAI 호환 로컬 LLM 텍스트 생성")
                        Divider()
                        endpointRow("POST", "/v1/images/generations", "로컬 이미지 생성 (b64_json PNG, enhance_with_llm 지원)")
                    }
                }

                GroupBox("호출 예시 (curl)") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(curlExample)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 8))

                        HStack {
                            Button {
                                UIPasteboard.general.string = curlExample
                                copiedHint = true
                            } label: {
                                Label(copiedHint ? "복사됨!" : "curl 복사", systemImage: "doc.on.doc")
                            }
                            .buttonStyle(.bordered)
                            Spacer()
                        }
                    }
                }

                GroupBox("실시간 요청 로그") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("최근 \(apiServer.logs.count)건")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("로그 비우기") { apiServer.clearLogs() }
                                .font(.caption)
                        }

                        if apiServer.logs.isEmpty {
                            Text("아직 수신된 요청이 없습니다.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 8)
                        } else {
                            ForEach(apiServer.logs.prefix(25)) { log in
                                HStack(alignment: .top, spacing: 8) {
                                    Text(log.timestamp.formatted(date: .omitted, time: .standard))
                                        .foregroundStyle(.secondary)
                                    Text(log.method)
                                        .fontWeight(.semibold)
                                    Text(log.path)
                                    Spacer()
                                    Text("\(log.status)")
                                        .foregroundStyle(log.status >= 400 ? .red : .green)
                                    Text(log.detail)
                                        .foregroundStyle(.secondary)
                                }
                                .font(.caption2.monospaced())
                            }
                        }
                    }
                }
            }
            .padding()
        }
        .navigationTitle("Local API 서버")
    }

    private func endpointRow(_ method: String, _ path: String, _ desc: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(method)
                .font(.caption2.monospaced().weight(.bold))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 2) {
                Text(path)
                    .font(.caption.monospaced().weight(.semibold))
                Text(desc)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
