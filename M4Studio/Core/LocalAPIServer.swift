import Foundation
import Network
import Observation

struct APILogEntry: Identifiable, Sendable {
    let id = UUID()
    let timestamp: Date
    let method: String
    let path: String
    let status: Int
    let detail: String
}

@Observable
@MainActor
final class LocalAPIServer {
    private(set) var isRunning = false
    private(set) var port: UInt16 = 11434
    private(set) var logs: [APILogEntry] = []
    private(set) var lastError: String? = nil

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.m4studio.localapi", qos: .userInitiated)
    private weak var orchestrator: MemoryOrchestrator?

    init(orchestrator: MemoryOrchestrator) {
        self.orchestrator = orchestrator
    }

    func start(port: UInt16 = 11434) {
        stop()
        self.port = port
        self.lastError = nil

        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.requiredLocalEndpoint = NWEndpoint.hostPort(
                host: NWEndpoint.Host("127.0.0.1"),
                port: NWEndpoint.Port(rawValue: port)!
            )
            let newListener = try NWListener(using: params)

            newListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.isRunning = true
                        self.appendLog(method: "SYS", path: "127.0.0.1:\(port)", status: 200, detail: "NWListener ready")
                    case .failed(let error):
                        self.isRunning = false
                        self.lastError = error.localizedDescription
                        self.appendLog(method: "SYS", path: "127.0.0.1:\(port)", status: 500, detail: error.localizedDescription)
                    case .cancelled:
                        self.isRunning = false
                    default:
                        break
                    }
                }
            }

            newListener.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }

            newListener.start(queue: queue)
            self.listener = newListener
        } catch {
            self.lastError = error.localizedDescription
            self.isRunning = false
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        if isRunning {
            isRunning = false
            appendLog(method: "SYS", path: "127.0.0.1:\(port)", status: 0, detail: "Server stopped")
        }
    }

    func clearLogs() {
        logs.removeAll()
    }

    private func appendLog(method: String, path: String, status: Int, detail: String) {
        logs.insert(
            APILogEntry(timestamp: Date(), method: method, path: path, status: status, detail: detail),
            at: 0
        )
        if logs.count > 100 {
            logs.removeLast(logs.count - 100)
        }
    }

    nonisolated private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveHTTPRequest(on: connection, buffer: Data())
    }

    nonisolated private func receiveHTTPRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if error != nil {
                connection.cancel()
                return
            }

            var accumulated = buffer
            if let data {
                accumulated.append(data)
            }

            if let parsed = Self.tryParseHTTPRequest(accumulated) {
                Task { @MainActor in
                    await self.dispatch(parsed, on: connection)
                }
            } else if isComplete || accumulated.count > 2_000_000 {
                Self.sendJSON(
                    on: connection,
                    status: 400,
                    statusText: "Bad Request",
                    body: ["error": "Malformed or oversized HTTP request"]
                )
            } else {
                self.receiveHTTPRequest(on: connection, buffer: accumulated)
            }
        }
    }

    private struct ParsedHTTPRequest: Sendable {
        let method: String
        let path: String
        let body: Data
    }

    nonisolated private static func tryParseHTTPRequest(_ data: Data) -> ParsedHTTPRequest? {
        let separator = Data("\r\n\r\n".utf8)
        guard let headerRange = data.range(of: separator) else { return nil }

        let headerData = data[..<headerRange.lowerBound]
        guard let headerString = String(data: headerData, encoding: .utf8) else { return nil }

        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }

        let method = String(parts[0])
        let fullPath = String(parts[1])
        let path = fullPath.split(separator: "?").first.map(String.init) ?? fullPath

        var contentLength = 0
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                if key == "content-length" {
                    let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    contentLength = Int(val) ?? 0
                }
            }
        }

        let bodyStart = headerRange.upperBound
        let availableBodyCount = data.count - bodyStart
        guard availableBodyCount >= contentLength else { return nil }

        let body = data[bodyStart ..< (bodyStart + contentLength)]
        return ParsedHTTPRequest(method: method, path: path, body: Data(body))
    }

    private func dispatch(_ req: ParsedHTTPRequest, on connection: NWConnection) async {
        guard let orchestrator else {
            Self.sendJSON(on: connection, status: 503, statusText: "Service Unavailable", body: ["error": "Orchestrator unavailable"])
            return
        }

        if req.method == "OPTIONS" {
            Self.sendEmptyCORS(on: connection)
            return
        }

        switch (req.method, req.path) {
        case ("GET", "/health"):
            orchestrator.refreshMemorySnapshot()
            let snap = orchestrator.snapshot
            let payload: [String: Any] = [
                "status": "ok",
                "app": "M4 Studio",
                "active_engine": orchestrator.activeState.label,
                "available_memory_gb": Double(round(snap.availableGB * 100) / 100),
                "mlx_active_gb": Double(round(snap.mlxActiveGB * 100) / 100),
                "physical_memory_gb": Double(round(snap.physicalGB * 100) / 100),
            ]
            appendLog(method: req.method, path: req.path, status: 200, detail: "free=\(String(format: "%.2f", snap.availableGB))GB")
            Self.sendJSON(on: connection, status: 200, statusText: "OK", body: payload)

        case ("GET", "/v1/models"):
            let llmEntries: [[String: Any]] = ModelCatalog.llmPresets.map {
                ["id": $0.id, "object": "model", "owned_by": "m4-studio-mlx", "repo": $0.repoID]
            }
            let imgEntries: [[String: Any]] = DiffusionPresetKind.allCases.map {
                ["id": $0.id, "object": "model", "owned_by": "m4-studio-diffusion"]
            }
            appendLog(method: req.method, path: req.path, status: 200, detail: "\(llmEntries.count + imgEntries.count) models")
            Self.sendJSON(on: connection, status: 200, statusText: "OK", body: [
                "object": "list",
                "data": llmEntries + imgEntries,
            ])

        case ("POST", "/v1/chat/completions"):
            do {
                guard let json = try JSONSerialization.jsonObject(with: req.body) as? [String: Any],
                      let rawMessages = json["messages"] as? [[String: Any]]
                else {
                    appendLog(method: req.method, path: req.path, status: 400, detail: "Missing messages array")
                    Self.sendJSON(on: connection, status: 400, statusText: "Bad Request", body: ["error": "Invalid JSON body: expected messages[]"])
                    return
                }
                let modelID = json["model"] as? String
                let parsedMessages = rawMessages.compactMap { msg -> (String, String)? in
                    guard let role = msg["role"] as? String, let content = msg["content"] as? String else { return nil }
                    return (role, content)
                }

                let result = try await orchestrator.completeChatForAPI(messages: parsedMessages, modelID: modelID)
                let response: [String: Any] = [
                    "id": "chatcmpl-\(UUID().uuidString.prefix(12))",
                    "object": "chat.completion",
                    "created": Int(Date().timeIntervalSince1970),
                    "model": result.model,
                    "choices": [
                        [
                            "index": 0,
                            "message": ["role": "assistant", "content": result.text],
                            "finish_reason": "stop",
                        ]
                    ],
                ]
                appendLog(method: req.method, path: req.path, status: 200, detail: "model=\(result.model), chars=\(result.text.count)")
                Self.sendJSON(on: connection, status: 200, statusText: "OK", body: response)
            } catch {
                appendLog(method: req.method, path: req.path, status: 500, detail: error.localizedDescription)
                Self.sendJSON(on: connection, status: 500, statusText: "Internal Server Error", body: ["error": error.localizedDescription])
            }

        case ("POST", "/v1/images/generations"):
            do {
                guard let json = try JSONSerialization.jsonObject(with: req.body) as? [String: Any],
                      let prompt = json["prompt"] as? String, !prompt.isEmpty
                else {
                    appendLog(method: req.method, path: req.path, status: 400, detail: "Missing prompt")
                    Self.sendJSON(on: connection, status: 400, statusText: "Bad Request", body: ["error": "Invalid JSON body: expected prompt"])
                    return
                }
                let modelID = json["model"] as? String
                let steps = json["steps"] as? Int
                let enhance = (json["enhance_with_llm"] as? Bool) ?? false

                let result = try await orchestrator.generateImageForAPI(
                    prompt: prompt,
                    modelID: modelID,
                    steps: steps,
                    enhanceWithLLM: enhance
                )
                let response: [String: Any] = [
                    "created": Int(Date().timeIntervalSince1970),
                    "data": [
                        [
                            "b64_json": result.pngData.base64EncodedString(),
                            "revised_prompt": result.revisedPrompt,
                        ]
                    ],
                ]
                appendLog(method: req.method, path: req.path, status: 200, detail: String(format: "%.1fs PNG (%d KB)", result.elapsedSeconds, result.pngData.count / 1024))
                Self.sendJSON(on: connection, status: 200, statusText: "OK", body: response)
            } catch {
                appendLog(method: req.method, path: req.path, status: 500, detail: error.localizedDescription)
                Self.sendJSON(on: connection, status: 500, statusText: "Internal Server Error", body: ["error": error.localizedDescription])
            }

        default:
            appendLog(method: req.method, path: req.path, status: 404, detail: "Not found")
            Self.sendJSON(on: connection, status: 404, statusText: "Not Found", body: ["error": "Unknown route \(req.method) \(req.path)"])
        }
    }

    nonisolated private static func sendEmptyCORS(on connection: NWConnection) {
        let resp = """
        HTTP/1.1 204 No Content\r
        Access-Control-Allow-Origin: *\r
        Access-Control-Allow-Methods: GET, POST, OPTIONS\r
        Access-Control-Allow-Headers: Content-Type, Authorization\r
        Content-Length: 0\r
        Connection: close\r
        \r

        """
        connection.send(content: Data(resp.utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    nonisolated private static func sendJSON(on connection: NWConnection, status: Int, statusText: String, body: [String: Any]) {
        let bodyData = (try? JSONSerialization.data(withJSONObject: body, options: [.prettyPrinted])) ?? Data("{}".utf8)
        let header = """
        HTTP/1.1 \(status) \(statusText)\r
        Content-Type: application/json; charset=utf-8\r
        Access-Control-Allow-Origin: *\r
        Content-Length: \(bodyData.count)\r
        Connection: close\r
        \r

        """
        var packet = Data(header.utf8)
        packet.append(bodyData)
        connection.send(content: packet, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
