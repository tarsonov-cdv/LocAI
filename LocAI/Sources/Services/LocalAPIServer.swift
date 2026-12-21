#if os(macOS)
import Foundation
import Network
import Observation

@MainActor
@Observable
final class LocalAPIServer {
    private(set) var isRunning = false
    private(set) var port: UInt16 = 1234
    private(set) var token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    private(set) var errorMessage: String?
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private let queue = DispatchQueue(label: "LocAI.LocalAPIServer")

    func start(appState: AppState, settings: AppSettings, port: UInt16 = 1234) {
        guard listener == nil else { return }
        guard let portValue = NWEndpoint.Port(rawValue: port) else {
            errorMessage = "Invalid port."
            return
        }
        do {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: portValue)
            let newListener = try NWListener(using: parameters, on: portValue)
            self.port = port
            errorMessage = nil
            newListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.isRunning = true
                    case .failed(let error):
                        self.errorMessage = error.localizedDescription
                        self.stop()
                    case .cancelled:
                        self.isRunning = false
                    default:
                        break
                    }
                }
            }
            newListener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                Task { @MainActor [weak self] in
                    guard let self else { connection.cancel(); return }
                    self.accept(connection, appState: appState, settings: settings)
                }
            }
            listener = newListener
            newListener.start(queue: queue)
        } catch {
            errorMessage = error.localizedDescription
            listener = nil
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
    }

    private func accept(_ connection: NWConnection, appState: AppState, settings: AppSettings) {
        connection.start(queue: queue)
        Self.receiveRequest(connection, data: Data()) { [weak self] request in
            guard let self else { connection.cancel(); return }
            Task { @MainActor in
                await self.respond(to: request, on: connection, appState: appState, settings: settings)
            }
        }
    }

    nonisolated private static func receiveRequest(_ connection: NWConnection, data: Data, completion: @escaping (Data) -> Void) {
        guard data.count <= 2_500_000 else {
            send(status: 413, body: #"{"error":{"message":"Request too large"}}"#, on: connection)
            return
        }
        if let headerEnd = data.range(of: Data("\r\n\r\n".utf8)) {
            let headers = String(decoding: data[..<headerEnd.lowerBound], as: UTF8.self)
            let contentLength = headers.components(separatedBy: "\r\n").dropFirst()
                .first(where: { $0.lowercased().hasPrefix("content-length:") })
                .flatMap { Int($0.split(separator: ":", maxSplits: 1).last?.trimmingCharacters(in: .whitespaces) ?? "") } ?? 0
            let expected = headerEnd.upperBound + max(0, contentLength)
            if data.count >= expected {
                completion(Data(data.prefix(expected)))
                return
            }
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { bytes, _, complete, error in
            if let bytes {
                receiveRequest(connection, data: data + bytes, completion: completion)
            } else if complete || error != nil {
                connection.cancel()
            }
        }
    }

    private func respond(to data: Data, on connection: NWConnection, appState: AppState, settings: AppSettings) async {
        let raw = String(decoding: data, as: UTF8.self)
        guard let split = raw.range(of: "\r\n\r\n") else {
            Self.send(status: 400, body: #"{"error":{"message":"Malformed request"}}"#, on: connection)
            return
        }
        let headerText = String(raw[..<split.lowerBound])
        let firstLine = headerText.components(separatedBy: "\r\n").first ?? ""
        let parts = firstLine.split(separator: " ")
        let method = parts.first.map(String.init) ?? ""
        let path = parts.dropFirst().first.map(String.init) ?? ""
        let headers = Dictionary(headerText.components(separatedBy: "\r\n").dropFirst().compactMap { line -> (String, String)? in
            guard let colon = line.firstIndex(of: ":") else { return nil }
            return (String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased(),
                    String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces))
        }, uniquingKeysWith: { _, latest in latest })

        guard headers["authorization"] == "Bearer \(token)" else {
            Self.send(status: 401, body: #"{"error":{"message":"Invalid API key"}}"#, on: connection)
            return
        }
        if method == "GET", path == "/v1/models" {
            let modelID = appState.loadedModelLabel.isEmpty ? "locai-local" : appState.loadedModelLabel
            let body = (try? JSONSerialization.data(withJSONObject: ["object": "list", "data": [["id": modelID, "object": "model", "owned_by": "local"]]]))
                .flatMap { String(data: $0, encoding: .utf8) } ?? #"{"object":"list","data":[]}"#
            Self.send(status: 200, body: body, on: connection)
            return
        }
        guard method == "POST", path == "/v1/chat/completions" else {
            Self.send(status: 404, body: #"{"error":{"message":"Not found"}}"#, on: connection)
            return
        }
        let bodyData = Data(raw[split.upperBound...].utf8)
        guard let json = (try? JSONSerialization.jsonObject(with: bodyData)) as? [String: Any],
              let rawMessages = json["messages"] as? [[String: Any]], !rawMessages.isEmpty else {
            Self.send(status: 400, body: #"{"error":{"message":"Expected a messages array"}}"#, on: connection)
            return
        }
        guard appState.backend != nil, !appState.isGenerating else {
            Self.send(status: 503, body: #"{"error":{"message":"Load a model and wait for other generation to finish"}}"#, on: connection)
            return
        }
        var messages: [ChatMessage] = []
        let tools = json["tools"] as? [[String: Any]] ?? []
        let toolInstruction = Self.toolInstruction(tools)
        for item in rawMessages {
            guard let role = item["role"] as? String else { continue }
            let content = (item["content"] as? String) ?? ""
            let chatRole: ChatRole
            switch role {
            case "system": chatRole = .system
            case "assistant": chatRole = .assistant
            case "user", "tool": chatRole = .user
            default: continue
            }
            messages.append(ChatMessage(role: chatRole, content: role == "tool" ? "Tool result: \(content)" : content))
        }
        if !toolInstruction.isEmpty {
            if let first = messages.first, first.role == .system {
                messages[0].content += "\n\n" + toolInstruction
            } else {
                messages.insert(ChatMessage(role: .system, content: toolInstruction), at: 0)
            }
        }
        let maxTokens = min(8192, max(1, json["max_tokens"] as? Int ?? 1024))
        let temperature = Float((json["temperature"] as? Double) ?? settings.temperature)
        let topP = Float((json["top_p"] as? Double) ?? settings.topP)
        let started = Date()
        var output = ""
        do {
            output = try await appState.generateAPICall(
                messages: messages,
                settings: settings,
                maxTokens: maxTokens,
                temperature: temperature,
                topP: topP
            )
        } catch {
            Self.send(status: 500, body: Self.errorJSON(error.localizedDescription), on: connection)
            return
        }
        let toolCall = Self.parseToolCall(output, availableTools: tools)
        let assistantMessage: [String: Any]
        let finishReason: String
        if let toolCall {
            assistantMessage = [
                "role": "assistant", "content": NSNull(),
                "tool_calls": [[
                    "id": "call_\(UUID().uuidString.lowercased())",
                    "type": "function",
                    "function": ["name": toolCall.name, "arguments": toolCall.arguments]
                ]]
            ]
            finishReason = "tool_calls"
        } else {
            assistantMessage = ["role": "assistant", "content": output]
            finishReason = "stop"
        }
        let response: [String: Any] = [
            "id": "chatcmpl-\(UUID().uuidString.lowercased())",
            "object": "chat.completion",
            "created": Int(started.timeIntervalSince1970),
            "model": appState.loadedModelLabel.isEmpty ? "locai-local" : appState.loadedModelLabel,
            "choices": [["index": 0, "message": assistantMessage, "finish_reason": finishReason]],
            "usage": ["prompt_tokens": 0, "completion_tokens": 0, "total_tokens": 0]
        ]
        let encoded = (try? JSONSerialization.data(withJSONObject: response, options: [.fragmentsAllowed]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        if json["stream"] as? Bool == true {
            let identifier = response["id"] as? String ?? "chatcmpl-locai"
            let model = response["model"] as? String ?? "locai-local"
            var events: [String] = []
            let delta: [String: Any]
            if let toolCall {
                delta = ["tool_calls": [[
                    "index": 0,
                    "id": "call_\(UUID().uuidString.lowercased())",
                    "type": "function",
                    "function": ["name": toolCall.name, "arguments": toolCall.arguments]
                ]]]
            } else {
                delta = ["content": output]
            }
            let firstChunk: [String: Any] = [
                "id": identifier, "object": "chat.completion.chunk",
                "created": Int(started.timeIntervalSince1970), "model": model,
                "choices": [["index": 0, "delta": delta, "finish_reason": NSNull()]]
            ]
            let finalChunk: [String: Any] = [
                "id": identifier, "object": "chat.completion.chunk",
                "created": Int(started.timeIntervalSince1970), "model": model,
                "choices": [["index": 0, "delta": [String: Any](), "finish_reason": finishReason]]
            ]
            for chunk in [firstChunk, finalChunk] {
                if let data = try? JSONSerialization.data(withJSONObject: chunk),
                   let text = String(data: data, encoding: .utf8) {
                    events.append("data: \(text)\n\n")
                }
            }
            events.append("data: [DONE]\n\n")
            Self.send(status: 200, body: events.joined(), contentType: "text/event-stream", on: connection)
        } else {
            Self.send(status: 200, body: encoded, on: connection)
        }
    }

    private static func toolInstruction(_ tools: [[String: Any]]) -> String {
        guard !tools.isEmpty else { return "" }
        let specs = tools.compactMap { $0["function"] as? [String: Any] }
        let schemas = specs.compactMap { item -> String? in
            guard let data = try? JSONSerialization.data(withJSONObject: item, options: [.sortedKeys]),
                  let text = String(data: data, encoding: .utf8) else { return nil }
            return text
        }.joined(separator: "\n")
        return """
        You may call a tool when it helps answer the user. If no tool is needed, answer normally.
        Never say that a tool ran; the client will execute requested calls. When calling a tool, return only this XML shape:
        <function name="FUNCTION_NAME"><param name="PARAMETER">VALUE</param></function>
        For values containing markup characters or newlines, use <![CDATA[...]]> inside the param element.
        Tool definitions:
        <tools>
        \(schemas)
        </tools>
        """
    }

    private static func parseToolCall(_ text: String, availableTools: [[String: Any]]) -> (name: String, arguments: String)? {
        let names = Set(availableTools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String })
        if let range = text.range(of: #"<function\s+name="([^"]+)"[^>]*>(.*?)</function>"#, options: .regularExpression) {
            let block = String(text[range])
            guard let nameRange = block.range(of: #"name="([^"]+)""#, options: .regularExpression) else { return nil }
            let quoted = String(block[nameRange]).dropFirst(6).dropLast()
            let name = String(quoted)
            guard names.contains(name) else { return nil }
            var arguments: [String: String] = [:]
            if let regex = try? NSRegularExpression(pattern: #"<param\s+name="([^"]+)"[^>]*>(.*?)</param>"#, options: [.dotMatchesLineSeparators]) {
                let ns = block as NSString
                for match in regex.matches(in: block, range: NSRange(location: 0, length: ns.length)) where match.numberOfRanges == 3 {
                    let rawValue = ns.substring(with: match.range(at: 2))
                    arguments[ns.substring(with: match.range(at: 1))] = Self.decodeXMLValue(rawValue)
                }
            }
            guard let data = try? JSONSerialization.data(withJSONObject: arguments),
                  let encoded = String(data: data, encoding: .utf8) else { return nil }
            return (name, encoded)
        }
        if let start = text.range(of: "<tool_call>"), let end = text.range(of: "</tool_call>", range: start.upperBound..<text.endIndex),
           let data = String(text[start.upperBound..<end.lowerBound]).data(using: .utf8),
           let call = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let name = call["name"] as? String, names.contains(name),
           let args = call["arguments"], let encoded = try? JSONSerialization.data(withJSONObject: args),
           let argumentText = String(data: encoded, encoding: .utf8) {
            return (name, argumentText)
        }
        return nil
    }

    private static func decodeXMLValue(_ source: String) -> String {
        var value = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("<![CDATA["), value.hasSuffix("]]>") {
            value = String(value.dropFirst(9).dropLast(3))
        } else {
            value = value
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&apos;", with: "'")
                .replacingOccurrences(of: "&amp;", with: "&")
        }
        return value
    }

    private static func errorJSON(_ message: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: ["error": ["message": message]]))
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? #"{"error":{"message":"Generation failed"}}"#
    }

    nonisolated private static func send(status: Int, body: String, contentType: String = "application/json", on connection: NWConnection) {
        let phrase = status == 200 ? "OK" : (status == 401 ? "Unauthorized" : (status == 404 ? "Not Found" : (status == 413 ? "Payload Too Large" : (status == 503 ? "Service Unavailable" : (status == 500 ? "Internal Server Error" : "Bad Request")))))
        let bytes = Data(body.utf8)
        let header = "HTTP/1.1 \(status) \(phrase)\r\nContent-Type: \(contentType); charset=utf-8\r\nContent-Length: \(bytes.count)\r\nConnection: close\r\nAccess-Control-Allow-Origin: *\r\n\r\n"
        connection.send(content: Data(header.utf8) + bytes, completion: .contentProcessed { _ in connection.cancel() })
    }
}
#endif
