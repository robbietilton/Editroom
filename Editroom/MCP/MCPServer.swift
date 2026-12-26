import Foundation
import Network

/// Lets AI agents (Claude, ChatGPT's Codex) edit in Editroom using the Model Context Protocol.
///
/// A small HTTP server on this Mac only (127.0.0.1), speaking MCP's Streamable HTTP transport with
/// plain JSON replies. Claude Code connects to it directly; Claude Desktop and Codex start
/// `Editroom --mcp`, which passes their messages through (see MCPBridge).
///
/// The network side runs off the main thread, so an agent always gets an answer: if the window is too
/// busy to take a request in time, the hello is answered without it and a tool call is turned away as busy
/// (nothing done), rather than the agent waiting in silence until it gives up.
@MainActor
final class MCPServer: ObservableObject {
    static let shared = MCPServer()
    nonisolated static let port: UInt16 = 47920
    nonisolated static var endpoint: String { "http://127.0.0.1:\(port)/mcp" }

    struct Client: Identifiable {
        let id: String
        var name: String
        var lastSeen: Date
    }

    @Published private(set) var running = false
    @Published private(set) var problem: String?
    /// The project each agent is working in, by session: tools work on the tab in front, which the person can change.
    fileprivate var places: [String: MCPPlace] = [:]
    @Published private(set) var clients: [String: Client] = [:]
    @Published var enabled = UserDefaults.standard.object(forKey: "agentsEnabled") as? Bool ?? true {
        didSet {
            Self.enabledNow.value = enabled
            UserDefaults.standard.set(enabled, forKey: "agentsEnabled")
            enabled ? start() : stop()
        }
    }

    /// Where connections are read and answered: never the main thread.
    nonisolated static let queue = DispatchQueue(label: "Editroom.MCPServer")
    /// `enabled`, for the network side.
    nonisolated static let enabledNow = MCPLocked(UserDefaults.standard.object(forKey: "agentsEnabled") as? Bool ?? true)
    /// The handshake's instructions and tool list, for answering a hello while the window is busy.
    nonisolated static let handshakeParts = MCPLocked<(instructions: String, tools: [[String: Any]])?>(nil)
    /// How long the window has to take a request before it's answered without it: the hello and other
    /// questions quickly; a tool call is given longer, since a moment's busy is normal.
    nonisolated static let handshakeWait: Double = 3
    nonisolated static let toolWait: Double = 15
    nonisolated static let claudeOffMessage = "Editroom is disconnected from Claude. To use it again, connect Claude in Editroom > Settings > Magic."

    private var listener: NWListener?
    private(set) weak var model: EditorModel?
    /// The port this copy is listening on: the usual one, or (when another copy of Editroom has it)
    /// any free one, for this copy's own Magic runs.
    private(set) var listeningPort: UInt16?
    /// Where this copy's own Magic runs reach it.
    var localEndpoint: String? { listeningPort.map { "http://127.0.0.1:\($0)/mcp" } }

    func attach(_ model: EditorModel) {
        self.model = model
        if enabled { start() }
    }

    func start() {
        Self.handshakeParts.value = (MCPTools.instructions, MCPTools.definitions)
        listen(on: Self.port)
    }

    private func listen(on number: UInt16) {
        guard listener == nil, let port = number == 0 ? NWEndpoint.Port.any : NWEndpoint.Port(rawValue: number) else { return }
        let params = NWParameters.tcp
        // This Mac only: never reachable from the network.
        params.requiredInterfaceType = .loopback
        params.allowLocalEndpointReuse = true
        do {
            let l = try NWListener(using: params, on: port)
            l.newConnectionHandler = { conn in MCPServer.accept(conn) }
            l.stateUpdateHandler = { state in
                Task { @MainActor in
                    switch state {
                    case .ready:
                        let s = MCPServer.shared
                        s.running = true
                        s.listeningPort = s.listener?.port?.rawValue
                        s.problem = number == 0 ? "Another copy of Editroom is answering AI apps; this one only runs its own Magic." : nil
                    case .failed(let e):
                        let s = MCPServer.shared
                        s.running = false
                        s.listener?.cancel()
                        s.listener = nil
                        s.listeningPort = nil
                        if number != 0, case .posix(let code) = e, code == .EADDRINUSE {
                            // Someone else (another copy of Editroom) has the usual port.
                            s.listen(on: 0)
                        } else {
                            s.problem = "Couldn't listen on port \(Self.port): \(e.localizedDescription)"
                        }
                    case .cancelled:
                        MCPServer.shared.running = false
                    default: break
                    }
                }
            }
            l.start(queue: Self.queue)
            listener = l
        } catch {
            problem = error.localizedDescription
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        listeningPort = nil
        running = false
    }

    // MARK: HTTP (on `queue`)

    nonisolated private static func accept(_ conn: NWConnection) {
        conn.start(queue: queue)
        receive(conn, buffer: Data())
    }

    nonisolated private static func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, complete, error in
            var buf = buffer
            if let data { buf.append(data) }
            if let request = HTTPRequest(buf) {
                route(conn, request)
            } else if complete || error != nil || buf.count > 32 << 20 {
                conn.cancel()
            } else {
                receive(conn, buffer: buf)
            }
        }
    }

    nonisolated static func send(_ conn: NWConnection, _ status: String, _ body: Data = Data(), headers: [String: String] = [:]) {
        var head = "HTTP/1.1 \(status)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        for (k, v) in headers { head += "\(k): \(v)\r\n" }
        head += "\r\n"
        conn.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in conn.cancel() })
    }

    nonisolated static func sendJSON(_ conn: NWConnection, _ reply: [String: Any], session: String?) {
        let body = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data()
        var headers = ["Content-Type": "application/json"]
        if let session { headers["Mcp-Session-Id"] = session }
        send(conn, "200 OK", body, headers: headers)
    }

    /// Checks what can be checked here, then hands the request to the window, answering it here instead
    /// if the window doesn't take it in time.
    nonisolated private static func route(_ conn: NWConnection, _ req: HTTPRequest) {
        // Only local callers by name, and no web pages: a page in a browser can't reach in.
        let host = req.headers["host"] ?? ""
        let hostName = host.split(separator: ":").first.map(String.init) ?? ""
        guard ["127.0.0.1", "localhost", "[::1]"].contains(hostName) else { return send(conn, "403 Forbidden") }
        if let origin = req.headers["origin"], !origin.isEmpty {
            guard let u = URL(string: origin), ["127.0.0.1", "localhost"].contains(u.host ?? "") else { return send(conn, "403 Forbidden") }
        }
        guard req.path.hasPrefix("/mcp") else { return send(conn, "404 Not Found") }
        // A Magic run's agent works on a hidden draft, named in its address.
        let draftToken = URLComponents(string: req.path)?.queryItems?.first { $0.name == "draft" }?.value
        // With AI Agents off, the connection is only open for this copy's own Magic runs (checked again in the window).
        guard enabledNow.value || draftToken != nil else { return send(conn, "403 Forbidden") }
        switch req.method {
        case "POST": break
        case "DELETE":
            if let s = req.headers["mcp-session-id"] { Task { @MainActor in MCPServer.shared.clients[s] = nil; MCPServer.shared.places[s] = nil } }
            return send(conn, "200 OK")
        default:
            return send(conn, "405 Method Not Allowed", headers: ["Allow": "POST, DELETE"])
        }
        guard let json = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any] else {
            let err = error(nil, -32700, "Parse error")
            return send(conn, "400 Bad Request", (try? JSONSerialization.data(withJSONObject: err)) ?? Data(), headers: ["Content-Type": "application/json"])
        }
        let method = json["method"] as? String ?? ""
        let session = method == "initialize" ? UUID().uuidString : req.headers["mcp-session-id"]
        let turn = MCPTurn()
        Task { @MainActor in
            let answer = turn.take()
            await MCPServer.shared.respond(conn, req, json: json, session: session, draft: draftToken, answer: answer)
        }
        queue.asyncAfter(deadline: .now() + (method == "tools/call" ? toolWait : handshakeWait)) {
            guard turn.giveUp() else { return }
            answerBusy(conn, req, json: json, session: session)
        }
    }

    /// The window didn't take a request in time: the hello and other questions are answered as it would,
    /// and a tool call is turned away (it won't run later), so the agent can wait and try again.
    nonisolated private static func answerBusy(_ conn: NWConnection, _ req: HTTPRequest, json: [String: Any], session: String?) {
        let method = json["method"] as? String ?? ""
        if req.headers["x-editroom-from"] == "claude-app", UserDefaults.standard.bool(forKey: "claudeAppDisconnected") {
            guard let id = json["id"] else { return send(conn, "202 Accepted") }
            return sendJSON(conn, error(id, -32001, claudeOffMessage), session: nil)
        }
        guard let id = json["id"] else { return send(conn, "202 Accepted") }
        NSLog("Editroom MCP: the window didn't take \(method) in time; answered without it")
        let reply: [String: Any]
        if method == "tools/call" {
            let name = (json["params"] as? [String: Any])?["name"] as? String ?? "the tool"
            let text = "Editroom is busy: its window hasn't responded for \(Int(toolWait)) seconds, so \(name) wasn't run and nothing changed. "
                + "Wait a little and try again. If it stays busy, ask the person to check Editroom."
            reply = ["jsonrpc": "2.0", "id": id, "result": ["content": [["type": "text", "text": text]], "isError": true]]
        } else if let parts = handshakeParts.value,
                  let r = MCPHandler.reply(to: json, instructions: parts.instructions, tools: parts.tools) {
            reply = r
        } else {
            reply = error(id, -32000, "Editroom is busy: its window isn't responding. Try again in a moment.")
        }
        sendJSON(conn, reply, session: session)
    }

    /// In the window: the checks that need it, keeping track of agents, and running the request. With
    /// `answer` false the request was already answered as busy, so it's only noted, not run.
    private func respond(_ conn: NWConnection, _ req: HTTPRequest, json: [String: Any], session: String?, draft draftToken: String?, answer: Bool) async {
        func send(_ status: String, _ body: Data = Data(), headers: [String: String] = [:]) {
            if answer { Self.send(conn, status, body, headers: headers) }
        }
        guard enabled || draftToken.map({ MCPDraft.find($0) != nil }) == true else {
            return send("403 Forbidden")
        }
        // The Claude app, disconnected in Editroom's Settings: say so instead of working.
        if req.headers["x-editroom-from"] == "claude-app", AgentConnect.shared.claudeAppOff {
            guard json["id"] != nil else { return send("202 Accepted") }
            let err = Self.error(json["id"], -32001, Self.claudeOffMessage)
            return send("200 OK", (try? JSONSerialization.data(withJSONObject: err)) ?? Data(), headers: ["Content-Type": "application/json"])
        }
        let method = json["method"] as? String ?? ""
        if method == "initialize", let session {
            let info = (json["params"] as? [String: Any])?["clientInfo"] as? [String: Any]
            // Magic's own agent isn't listed as a connected app.
            if draftToken == nil {
                clients[session] = Client(id: session, name: req.headers["x-editroom-from"] == "antigravity" ? "Antigravity"
                                                     : Self.displayName(info?["name"] as? String ?? "Agent"), lastSeen: Date())
            }
        } else if draftToken == nil, let s = session {
            if clients[s] == nil { clients[s] = Client(id: s, name: "Agent", lastSeen: Date()) }
            clients[s]?.lastSeen = Date()
        }
        // Notifications get no reply.
        guard answer else { return }
        guard json["id"] != nil else { return send("202 Accepted") }
        let reply = await MCPHandler.handle(json, client: session.flatMap { clients[$0] }, draft: draftToken)
        Self.sendJSON(conn, reply, session: session)
    }

    /// What to call an agent on its cursor.
    static func displayName(_ raw: String) -> String {
        let s = raw.lowercased()
        if s.contains("claude") { return "Claude" }
        if s.contains("codex") { return "Codex" }
        if s.contains("chatgpt") || s.contains("openai") { return "ChatGPT" }
        let words = raw.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    nonisolated static func error(_ id: Any?, _ code: Int, _ message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": message]]
    }
}

/// A value shared between the window and the server's own thread.
final class MCPLocked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

/// One request: taken by the window, or given up on and answered as busy, never both.
final class MCPTurn: @unchecked Sendable {
    private let lock = NSLock()
    private var state = 0 // 0 waiting, 1 taken, 2 given up
    func take() -> Bool { claim(1) }
    func giveUp() -> Bool { claim(2) }
    private func claim(_ to: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard state == 0 else { return false }
        state = to
        return true
    }
}

/// Just enough HTTP/1.1 to read one request with a body.
struct HTTPRequest {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data

    /// Nil until the whole request (headers and body) has arrived.
    init?(_ data: Data) {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        guard let head = String(data: data[data.startIndex..<end.lowerBound], encoding: .utf8) else { return nil }
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ") ?? []
        guard parts.count >= 2 else { return nil }
        var h: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            h[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(h["content-length"] ?? "0") ?? 0
        let bodyStart = end.upperBound
        guard data.count - (bodyStart - data.startIndex) >= length else { return nil }
        method = String(parts[0])
        path = String(parts[1])
        headers = h
        body = data[bodyStart..<(bodyStart + length)]
    }
}

/// Which project an agent is working in: a tab, and the project it held then.
@MainActor
struct MCPPlace {
    /// Tools that choose the project to work in, by opening one or by looking at the one in front.
    static let settles: Set<String> = ["get_project", "new_project", "open_project"]
    static let opens: Set<String> = ["new_project", "open_project"]
    /// Tools that do no harm whichever project is in front.
    static let anywhere = settles.union(["list_looks"])

    private(set) weak var model: EditorModel?
    private let loaded: Int
    let title: String
    private let path: String?

    init(_ model: EditorModel) {
        self.model = model
        loaded = model.projectsLoaded
        title = model.title
        path = model.openPath
    }

    func isFront(_ front: EditorModel) -> Bool { front === model && front.projectsLoaded == loaded }

    func refusal(of tool: String, front: String) -> String {
        let back = (model?.openPath ?? path).map { "open_project with \($0) goes back to “\(title)”" }
            ?? "to go back to “\(title)”, which isn't saved, the person has to pick its tab"
        return "“\(front)” is in front in Editroom now, not “\(title)”, the project you were working in, so \(tool) wasn't run and nothing changed. "
            + "Ask the person before switching projects, since they may be using this one. Then: \(back), or get_project to work on “\(front)” instead."
    }
}

/// JSON-RPC methods: the MCP handshake, listing tools and calling them.
@MainActor
enum MCPHandler {
    nonisolated static let versions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    /// The handshake, ping and the tool list: needing nothing from the editor, so the bridge answers them
    /// the same way while Editroom is closed (and doesn't open it just for an agent saying hello).
    static func handshake(_ req: [String: Any]) -> [String: Any]? {
        reply(to: req, instructions: MCPTools.instructions, tools: MCPTools.definitions)
    }

    /// The handshake's answers, from what it says about Editroom (also used off the main thread).
    nonisolated static func reply(to req: [String: Any], instructions: String, tools: [[String: Any]]) -> [String: Any]? {
        let id = req["id"]
        let params = req["params"] as? [String: Any] ?? [:]
        func ok(_ result: [String: Any]) -> [String: Any] { ["jsonrpc": "2.0", "id": id ?? NSNull(), "result": result] }
        switch req["method"] as? String ?? "" {
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? versions[0]
            return ok([
                "protocolVersion": versions.contains(asked) ? asked : versions[0],
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "editroom", "title": "Editroom", "version": "1.0"],
                "instructions": instructions,
            ])
        case "ping":
            return ok([:])
        case "tools/list":
            return ok(["tools": tools])
        // Asked by some agents as they start (Codex): Editroom has neither, and saying so mustn't open it.
        case "resources/list":
            return ok(["resources": [Any]()])
        case "resources/templates/list":
            return ok(["resourceTemplates": [Any]()])
        case "prompts/list":
            return ok(["prompts": [Any]()])
        default:
            return nil
        }
    }

    /// Whether a request needs Editroom itself, and opens it when it's closed: only using a tool does. Everything
    /// else an agent sends (its hello, pings, asking what there is, as it starts up or now and then) is answered
    /// without it, so an AI app starting or idling never opens Editroom.
    nonisolated static func opensEditroom(_ method: String) -> Bool { method == "tools/call" }

    static func handle(_ req: [String: Any], client: MCPServer.Client?, draft token: String? = nil) async -> [String: Any] {
        if let reply = handshake(req) { return reply }
        let id = req["id"]
        let params = req["params"] as? [String: Any] ?? [:]
        func ok(_ result: [String: Any]) -> [String: Any] { ["jsonrpc": "2.0", "id": id ?? NSNull(), "result": result] }
        switch req["method"] as? String ?? "" {
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            if CommandLine.arguments.contains("--magic-ai") {
                FileHandle.standardError.write("MCP CALL \(name) \(token == nil ? "live" : "draft") from \(client?.name ?? "?")\n".data(using: .utf8)!)
            }
            var draft: MCPDraft?
            if let token {
                draft = MCPDraft.find(token)
                guard draft != nil else { return ok(MCPTools.failure("This Magic edit was stopped or has finished. Stop now.")) }
            }
            guard var model = draft?.model ?? MCPServer.shared.model else {
                return ok(MCPTools.failure("Editroom isn't ready yet."))
            }
            // The person has changed tabs since this agent's last call: its edits don't go to the wrong project.
            let place = draft == nil ? client.flatMap { MCPServer.shared.places[$0.id] } : nil
            let moved = place.map { !$0.isFront(model) } ?? false
            if let place, moved {
                if name == "export_status", let own = place.model {
                    // How its own export is going, wherever the person is now.
                    model = own
                } else if !MCPPlace.anywhere.contains(name) {
                    return ok(MCPTools.failure(place.refusal(of: name, front: model.title)))
                }
            }
            // A Magic run's tool calls drive its thinking show.
            if let draft, let show = MagicThinking.current {
                switch name {
                case "look_at_media", "analyze_media":
                    if let id = (args["asset_id"] as? String).flatMap(UUID.init(uuidString:)) { show.focus(asset: id) }
                case "list_media", "get_project", "list_looks": show.look()
                case "get_frame": show.think()
                default: _ = draft
                }
            }
            let activity = draft != nil && MagicThinking.current != nil
                ? MagicState.shared.begin(activity: describe(name, args, in: model.project)) : nil
            defer {
                if let activity { MagicState.shared.finish(activity: activity) }
                let edits: Set<String> = ["add_clip", "add_title", "move_clip", "trim_clip", "split_clip", "delete_clips", "remove_range", "insert_gap", "set_speed", "set_speed_ramp", "set_captions",
                                          "set_grade", "set_audio", "set_source_audio_tracks", "set_transition", "set_sequence", "add_track", "history", "download_media",
                                          "set_marker", "delete_markers", "set_in_out", "set_transform", "set_title_style", "freeze_frame",
                                          "reverse_clip", "detach_audio", "duplicate_clip", "set_track", "add_solid", "set_solid_color"]
                if let draft, edits.contains(name) { MagicThinking.current?.plan(draft.project) }
            }
            do {
                var content = try await MCPTools.call(name, args, model: model, client: client, draft: draft)
                if draft == nil, let client, !moved || MCPPlace.settles.contains(name) {
                    // new_project and open_project have put another tab in front; anything else worked on `model`.
                    let now = MCPPlace.opens.contains(name) ? MCPServer.shared.model ?? model : model
                    if !now.needsRestore { MCPServer.shared.places[client.id] = MCPPlace(now) }
                }
                if let place, moved, name == "get_project" {
                    content.append(["type": "text", "text": "Note: this isn't the project you were working in (“\(place.title)”). “\(model.title)” is in front now. Unless the person has said to work on this one, check with them before changing it."])
                }
                return ok(["content": content, "isError": false])
            } catch {
                return ok(MCPTools.failure((error as? MCPToolError)?.message ?? error.localizedDescription))
            }
        default:
            return MCPServer.error(id, -32601, "Method not found")
        }
    }

    /// What a Magic run's tool call is doing, as the button says it after "Claude is" (nil keeps the
    /// stage word).
    static func describe(_ name: String, _ args: [String: Any], in p: Project) -> String? {
        func short(_ s: String) -> String {
            let base = (s as NSString).deletingPathExtension
            return base.count > 24 ? String(base.prefix(23)) + "…" : base
        }
        func asset(_ key: String = "asset_id") -> String? {
            guard let id = (args[key] as? String).flatMap(UUID.init(uuidString:)),
                  let a = p.assets.first(where: { $0.id == id }) else { return nil }
            return short(a.name)
        }
        func clip() -> String? {
            guard let id = (args["clip_id"] as? String).flatMap(UUID.init(uuidString:)),
                  let c = p.clips.first(where: { $0.id == id }) else { return nil }
            return short(p.name(of: c))
        }
        func quoted(_ key: String) -> String? {
            guard let t = (args[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            return "“" + (t.count > 22 ? String(t.prefix(21)) + "…" : t) + "”"
        }
        func on(_ verb: String, _ what: String?) -> String { what.map { "\(verb) \($0)" } ?? verb }
        switch name {
        case "list_media": return "going through the media"
        case "get_project": return "reading the timeline"
        case "list_looks": return "browsing looks"
        case "look_at_media": return on("looking at", asset())
        case "note_media": return on("taking notes on", asset())
        case "analyze_media": return on("studying", asset())
        case "get_transcript": return on("reading what’s said in", asset())
        case "get_frame": return asset().map { "checking a frame of \($0)" } ?? "checking a frame"
        case "search_media":
            if let q = quoted("said") { return "searching for \(q)" }
            return on("searching for", quoted("shows") ?? "a shot")
        case "add_clip": return on("placing", asset())
        case "add_title": return on("adding the title", quoted("text"))
        case "add_solid": return "adding a solid"
        case "move_clip": return on("moving", clip())
        case "trim_clip": return on("trimming", clip())
        case "split_clip": return on("splitting", clip())
        case "delete_clips": return "removing clips"
        case "remove_range": return "taking out a stretch"
        case "insert_gap": return "making room"
        case "duplicate_clip": return on("duplicating", clip())
        case "set_speed", "set_speed_ramp": return on("changing the speed of", clip())
        case "reverse_clip": return on("reversing", clip())
        case "freeze_frame": return on("freezing a frame of", clip())
        case "set_grade": return on("grading", clip())
        case "set_audio", "set_source_audio_tracks": return on("mixing", clip())
        case "detach_audio": return on("detaching the sound of", clip())
        case "set_transition": return "adding a transition"
        case "set_transform": return on("framing", clip())
        case "set_title_style": return (args["clip_ids"] as? [String]).map { Set($0).count > 1 } == true ? "styling titles" : "styling the title"
        case "set_sequence": return "setting up the sequence"
        case "add_track", "set_track": return "arranging tracks"
        case "set_marker", "delete_markers": return "marking moments"
        case "set_in_out": return "setting the in and out"
        case "download_media": return on("downloading", quoted("name"))
        case "history": return "undoing a step"
        default: return nil
        }
    }
}
