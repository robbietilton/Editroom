import Foundation
import Security

/// Keychain storage for the OpenRouter API key (never stored in UserDefaults).
enum OpenRouterKeychain {
    enum KeychainError: LocalizedError {
        case unexpectedData
        case osStatus(OSStatus)

        var errorDescription: String? {
            switch self {
            case .unexpectedData:
                return "Couldn't encode the OpenRouter API key."
            case .osStatus(let status):
                if let msg = SecCopyErrorMessageString(status, nil) as String? {
                    return msg
                }
                return "Keychain error (\(status))."
            }
        }
    }

    private static var service: String {
        Bundle.main.bundleIdentifier ?? "com.wonderassembly.Editroom"
    }

    private static let account = "openrouter-api-key"

    static func load() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else {
            return nil
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func save(_ raw: String) throws {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            try delete()
            return
        }
        guard let data = trimmed.data(using: .utf8) else {
            throw KeychainError.unexpectedData
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return }
        if updateStatus != errSecItemNotFound {
            throw KeychainError.osStatus(updateStatus)
        }
        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainError.osStatus(addStatus)
        }
    }

    static func delete() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.osStatus(status)
        }
    }
}

/// Settings for the built-in OpenRouter provider (Keychain key status, web search, spend cap, custom model).
@MainActor
final class OpenRouterConfig: ObservableObject {
    static let shared = OpenRouterConfig()

    private static let webSearchKey = "openRouterWebSearch"
    private static let budgetCapKey = "openRouterBudgetCap"
    private static let customModelKey = "openRouterCustomModel"

    /// Curated budget cap options (USD). 0 means no cap.
    static let budgetOptions: [(Double, String)] = [
        (0.25, "$0.25"),
        (0.50, "$0.50"),
        (1.00, "$1.00"),
        (2.00, "$2.00"),
        (5.00, "$5.00"),
        (10.00, "$10.00"),
        (0.0, "Unlimited"),
    ]

    @Published private(set) var hasAPIKey: Bool
    @Published var webSearchEnabled: Bool {
        didSet { UserDefaults.standard.set(webSearchEnabled, forKey: Self.webSearchKey) }
    }
    /// Maximum OpenRouter `usage.cost` (USD) per Magic run; 0 disables the cap.
    @Published var budgetCap: Double {
        didSet { UserDefaults.standard.set(budgetCap, forKey: Self.budgetCapKey) }
    }
    /// Optional custom OpenRouter model slug (e.g. "openrouter/auto").
    @Published var customModel: String {
        didSet { UserDefaults.standard.set(customModel.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.customModelKey) }
    }

    private init() {
        hasAPIKey = OpenRouterKeychain.load() != nil
        webSearchEnabled = UserDefaults.standard.object(forKey: Self.webSearchKey) as? Bool ?? true
        budgetCap = UserDefaults.standard.object(forKey: Self.budgetCapKey) as? Double ?? 1.0
        customModel = UserDefaults.standard.string(forKey: Self.customModelKey) ?? ""
    }

    func refreshKeyStatus() {
        hasAPIKey = OpenRouterKeychain.load() != nil
    }

    func saveAPIKey(_ raw: String) throws {
        try OpenRouterKeychain.save(raw)
        hasAPIKey = OpenRouterKeychain.load() != nil
    }

    func clearAPIKey() throws {
        try OpenRouterKeychain.delete()
        hasAPIKey = false
    }

    var planSummary: String {
        if budgetCap > 0 {
            return String(format: "Uses your OpenRouter key · $%.2f cap", budgetCap)
        }
        return "Uses your OpenRouter key"
    }
}

/// Direct OpenRouter Chat Completions provider for Magic.
///
/// Streams responses via SSE (`stream: true`) for live status updates, executes Editroom's local
/// MCP tools directly against the hidden `MCPDraft`, optionally enables OpenRouter's web search
/// plugin (`plugins: [{ "id": "web" }]`), and tracks `usage.cost` across turns against a budget cap.
enum OpenRouterClient {
    static let endpoint = URL(string: "https://openrouter.ai/api/v1/chat/completions")!
    static let referer = "https://robbietilton.com/editroom"
    static let appTitle = "Editroom"
    static let maxTurns = 60

    static let disallowedTools: Set<String> = [
        "auto_edit",
        "import_media",
        "save_project",
        "export",
    ]

    enum ClientError: LocalizedError {
        case missingAPIKey
        case invalidRequest
        case api(statusCode: Int, message: String)

        var errorDescription: String? {
            switch self {
            case .missingAPIKey:
                return "Add an OpenRouter API key in Settings > Magic."
            case .invalidRequest:
                return "Couldn't build the OpenRouter request."
            case .api(let code, let message):
                return message.isEmpty ? "OpenRouter returned HTTP \(code)." : message
            }
        }
    }

    struct StreamedToolCall: Sendable {
        var id: String
        var name: String
        var arguments: String
    }

    struct TurnResponse: Sendable {
        let text: String
        let toolCalls: [StreamedToolCall]
        let cost: Double
        let finishReason: String?
    }

    struct RunResult: Sendable {
        let finalMessage: String
        let totalCost: Double
        let turns: Int
        let budgetReached: Bool
        let error: String?
    }

    private struct ToolImage {
        let mimeType: String
        let base64: String
    }

    /// Converts Editroom's MCP tool definitions into OpenAI/OpenRouter function tool schemas.
    @MainActor
    static func toolDefinitions() -> [[String: Any]] {
        MCPTools.definitions.compactMap { def -> [String: Any]? in
            guard let name = def["name"] as? String, !disallowedTools.contains(name) else { return nil }
            let description = def["description"] as? String ?? ""
            let parameters = def["inputSchema"] as? [String: Any] ?? ["type": "object", "properties": [String: Any]()]
            return [
                "type": "function",
                "function": [
                    "name": name,
                    "description": description,
                    "parameters": parameters,
                ] as [String: Any],
            ]
        }
    }

    /// Runs the full multi-turn tool-calling loop against `draft`.
    @MainActor
    static func run(
        brief: String,
        modelID: String,
        effort: String,
        apiKey: String,
        webSearch: Bool,
        budgetCap: Double,
        draft: MCPDraft,
        onStatus: @escaping @Sendable (String) -> Void,
        onTool: @escaping @Sendable (String) -> Void
    ) async -> RunResult {
        let tools = toolDefinitions()
        let client = MCPServer.Client(id: "openrouter-\(draft.token)", name: "OpenRouter", lastSeen: Date())
        var messages: [[String: Any]] = [
            ["role": "system", "content": MCPTools.instructions],
            ["role": "user", "content": brief],
        ]

        var totalCost = 0.0
        var lastMessage = ""
        var turns = 0
        var budgetReached = false

        do {
            while turns < maxTurns {
                try Task.checkCancellation()
                turns += 1

                var body: [String: Any] = [
                    "model": modelID,
                    "messages": messages,
                    "tools": tools,
                    "tool_choice": "auto",
                    "stream": true,
                    "stream_options": ["include_usage": true],
                    "usage": ["include": true],
                ]
                if !effort.isEmpty, effort != "none" {
                    body["reasoning"] = ["effort": effort]
                }
                if webSearch {
                    body["plugins"] = [["id": "web"]]
                }

                guard let requestData = try? JSONSerialization.data(withJSONObject: body) else {
                    throw ClientError.invalidRequest
                }

                let turn = try await streamTurn(
                    requestBody: requestData,
                    apiKey: apiKey,
                    onStatus: onStatus,
                    onTool: onTool
                )

                totalCost += turn.cost
                budgetReached = budgetCap > 0 && totalCost >= budgetCap
                let trimmed = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    lastMessage = trimmed
                }

                if turn.toolCalls.isEmpty {
                    break
                }

                let assistantMessage: [String: Any] = [
                    "role": "assistant",
                    "content": turn.text.isEmpty ? NSNull() : turn.text,
                    "tool_calls": turn.toolCalls.map { tc -> [String: Any] in
                        [
                            "id": tc.id,
                            "type": "function",
                            "function": [
                                "name": tc.name,
                                "arguments": tc.arguments.isEmpty ? "{}" : tc.arguments,
                            ],
                        ]
                    },
                ]
                messages.append(assistantMessage)

                var turnImages: [ToolImage] = []
                for tc in turn.toolCalls {
                    try Task.checkCancellation()
                    onTool(tc.name)

                    let parsedArgs: [String: Any]
                    let rawArgs = tc.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
                    if rawArgs.isEmpty {
                        parsedArgs = [:]
                    } else if let data = rawArgs.data(using: .utf8),
                              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        parsedArgs = obj
                    } else {
                        messages.append([
                            "role": "tool",
                            "tool_call_id": tc.id,
                            "content": "Invalid JSON arguments for \(tc.name).",
                        ])
                        continue
                    }

                    let rpc: [String: Any] = [
                        "jsonrpc": "2.0",
                        "id": "or-\(turns)-\(tc.id)",
                        "method": "tools/call",
                        "params": [
                            "name": tc.name,
                            "arguments": parsedArgs,
                        ],
                    ]
                    let reply = await MCPHandler.handle(rpc, client: client, draft: draft.token)
                    let (toolText, images) = extractToolContent(from: reply)
                    messages.append([
                        "role": "tool",
                        "tool_call_id": tc.id,
                        "content": toolText,
                    ])
                    turnImages.append(contentsOf: images)
                }

                // Pass multimodal tool outputs (contact sheets, rendered frames) as a user message
                // so Claude, GPT, and Gemini models on OpenRouter all accept them consistently.
                if !turnImages.isEmpty {
                    var parts: [[String: Any]] = [
                        ["type": "text", "text": "Images returned by the tool calls above:"],
                    ]
                    for img in turnImages {
                        parts.append([
                            "type": "image_url",
                            "image_url": ["url": "data:\(img.mimeType);base64,\(img.base64)"],
                        ])
                    }
                    messages.append([
                        "role": "user",
                        "content": parts,
                    ])
                }

                if budgetReached { break }
            }

            return RunResult(
                finalMessage: lastMessage,
                totalCost: totalCost,
                turns: turns,
                budgetReached: budgetReached,
                error: nil
            )
        } catch is CancellationError {
            return RunResult(
                finalMessage: lastMessage,
                totalCost: totalCost,
                turns: turns,
                budgetReached: budgetReached,
                error: nil
            )
        } catch {
            return RunResult(
                finalMessage: lastMessage,
                totalCost: totalCost,
                turns: turns,
                budgetReached: budgetReached,
                error: error.localizedDescription
            )
        }
    }

    /// Streams one Chat Completions turn via SSE (`URLSession.bytes(for:)`).
    static func streamTurn(
        requestBody: Data,
        apiKey: String,
        onStatus: @escaping @Sendable (String) -> Void,
        onTool: @escaping @Sendable (String) -> Void
    ) async throws -> TurnResponse {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(referer, forHTTPHeaderField: "HTTP-Referer")
        request.setValue(appTitle, forHTTPHeaderField: "X-OpenRouter-Title")
        request.httpBody = requestBody

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ClientError.api(statusCode: 0, message: "Invalid response from OpenRouter.")
        }

        guard (200...299).contains(http.statusCode) else {
            var errorData = Data()
            for try await byte in bytes {
                errorData.append(byte)
                if errorData.count >= 16_384 { break }
            }
            let message = extractErrorMessage(from: errorData) ?? "OpenRouter returned HTTP \(http.statusCode)."
            throw ClientError.api(statusCode: http.statusCode, message: message)
        }

        var text = ""
        var toolCallsByIndex: [Int: StreamedToolCall] = [:]
        var announcedToolIndices: Set<Int> = []
        var turnCost = 0.0
        var finishReason: String?
        var emittedThinking = false
        var emittedWriting = false

        for try await rawLine in bytes.lines {
            try Task.checkCancellation()
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload.isEmpty { continue }
            if payload == "[DONE]" { break }

            guard let data = payload.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }

            if let errorObj = json["error"] as? [String: Any] {
                let msg = errorObj["message"] as? String ?? "OpenRouter stream error."
                throw ClientError.api(statusCode: http.statusCode, message: msg)
            }

            if let usage = json["usage"] as? [String: Any],
               let cost = (usage["cost"] as? Double) ?? (usage["cost"] as? NSNumber)?.doubleValue {
                turnCost = cost
            }

            guard let choices = json["choices"] as? [[String: Any]],
                  let choice = choices.first else {
                continue
            }

            if let reason = choice["finish_reason"] as? String, !reason.isEmpty {
                finishReason = reason
            }

            guard let delta = choice["delta"] as? [String: Any] else { continue }

            if let content = delta["content"] as? String, !content.isEmpty {
                text += content
                if !emittedWriting && toolCallsByIndex.isEmpty {
                    emittedWriting = true
                    onStatus("writing")
                }
            } else if let reasoning = delta["reasoning"] as? String, !reasoning.isEmpty {
                if !emittedThinking && toolCallsByIndex.isEmpty {
                    emittedThinking = true
                    onStatus("thinking")
                }
            }

            if let tcDeltas = delta["tool_calls"] as? [[String: Any]] {
                for tc in tcDeltas {
                    let idx = tc["index"] as? Int ?? 0
                    var entry = toolCallsByIndex[idx] ?? StreamedToolCall(id: "", name: "", arguments: "")
                    if let id = tc["id"] as? String, !id.isEmpty {
                        entry.id = id
                    }
                    if let fn = tc["function"] as? [String: Any] {
                        if let name = fn["name"] as? String, !name.isEmpty {
                            entry.name += name
                            if announcedToolIndices.insert(idx).inserted {
                                onTool(entry.name)
                            }
                        }
                        if let args = fn["arguments"] as? String, !args.isEmpty {
                            entry.arguments += args
                        }
                    }
                    toolCallsByIndex[idx] = entry
                }
            }
        }

        let orderedToolCalls = toolCallsByIndex.keys.sorted().enumerated().compactMap { offset, key -> StreamedToolCall? in
            guard var tc = toolCallsByIndex[key], !tc.name.isEmpty else { return nil }
            if tc.id.isEmpty { tc.id = "call_\(offset)" }
            return tc
        }

        return TurnResponse(
            text: text,
            toolCalls: orderedToolCalls,
            cost: turnCost,
            finishReason: finishReason
        )
    }

    private static func extractToolContent(from reply: [String: Any]) -> (String, [ToolImage]) {
        if let err = reply["error"] as? [String: Any],
           let msg = err["message"] as? String {
            return ("Error: \(msg)", [])
        }
        guard let result = reply["result"] as? [String: Any],
              let content = result["content"] as? [[String: Any]] else {
            return ("OK", [])
        }
        var texts: [String] = []
        var images: [ToolImage] = []
        for item in content {
            switch item["type"] as? String {
            case "text":
                if let t = item["text"] as? String, !t.isEmpty {
                    texts.append(t)
                }
            case "image":
                if let data = item["data"] as? String, !data.isEmpty {
                    let mime = item["mimeType"] as? String ?? "image/jpeg"
                    images.append(ToolImage(mimeType: mime, base64: data))
                }
            default:
                break
            }
        }
        if texts.isEmpty {
            return (images.isEmpty ? "OK" : "Image attached below.", images)
        }
        return (texts.joined(separator: "\n"), images)
    }

    private static func extractErrorMessage(from data: Data) -> String? {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let err = json["error"] as? [String: Any], let msg = err["message"] as? String, !msg.isEmpty {
                return msg
            }
            if let msg = json["message"] as? String, !msg.isEmpty {
                return msg
            }
        }
        let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw?.isEmpty == false ? raw : nil
    }
}
