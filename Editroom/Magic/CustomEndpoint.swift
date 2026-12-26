import Foundation

/// An optional OpenAI-compatible endpoint — llama.cpp, Ollama, LM Studio, vLLM, or a relay — that
/// reads Magic's Local prompts into recipe settings instead of Apple's on-device model. Set in
/// Settings › Magic; when an address is saved there, Local's prompts go to it. Only the request and
/// the media file names go to the endpoint, and the key stays on this Mac.
struct CustomEndpointSettings: Codable, Equatable {
    var baseURL: String
    var apiKey: String
    var model: String
}

enum CustomEndpoint {
    static let settingsKey = "magicCustomEndpoint"

    /// The saved endpoint, or nil when none is set or the saved data can't be read.
    static var settings: CustomEndpointSettings? {
        get {
            guard let data = UserDefaults.standard.data(forKey: settingsKey) else { return nil }
            return try? JSONDecoder().decode(CustomEndpointSettings.self, from: data)
        }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: settingsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: settingsKey)
            }
        }
    }

    /// The seven settings a brain returns for a request — the fields RecipeOut carries for Apple's
    /// model. Lenient about anything unreadable: it falls back to "unchanged", like an empty answer.
    struct Fields: Decodable, Equatable {
        var seconds = 0
        var pace = "unchanged"
        var look = "unchanged"
        var music = "unchanged"
        var frame = "unchanged"
        var cannotDo = ""
        var mediaAction = "unchanged"

        init(seconds: Int = 0, pace: String = "unchanged", look: String = "unchanged", music: String = "unchanged",
             frame: String = "unchanged", cannotDo: String = "", mediaAction: String = "unchanged") {
            self.seconds = seconds
            self.pace = pace
            self.look = look
            self.music = music
            self.frame = frame
            self.cannotDo = cannotDo
            self.mediaAction = mediaAction
        }

        enum CodingKeys: String, CodingKey { case seconds, pace, look, music, frame, cannotDo, mediaAction }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let i = try? c.decode(Int.self, forKey: .seconds) { seconds = i }
            else if let d = try? c.decode(Double.self, forKey: .seconds) { seconds = Int(d) }
            else { seconds = 0 }
            pace = (try? c.decode(String.self, forKey: .pace)) ?? "unchanged"
            look = (try? c.decode(String.self, forKey: .look)) ?? "unchanged"
            music = (try? c.decode(String.self, forKey: .music)) ?? "unchanged"
            frame = (try? c.decode(String.self, forKey: .frame)) ?? "unchanged"
            cannotDo = (try? c.decode(String.self, forKey: .cannotDo)) ?? ""
            mediaAction = (try? c.decode(String.self, forKey: .mediaAction)) ?? "unchanged"
        }
    }

    /// The base with trailing slashes gone and "/v1" on the end — the shape every OpenAI-shaped
    /// server expects before /chat/completions.
    static func normalizedBase(_ raw: String) -> String {
        var b = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while b.hasSuffix("/") { b = String(b.dropLast()) }
        return b.hasSuffix("/v1") ? b : b + "/v1"
    }

    private static func urlRequest(_ s: CustomEndpointSettings, _ path: String, body: Data? = nil, timeout: TimeInterval) -> URLRequest? {
        guard let url = URL(string: normalizedBase(s.baseURL) + path) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = body == nil ? "GET" : "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let key = s.apiKey.trimmingCharacters(in: .whitespaces)
        if !key.isEmpty {
            // Both shapes: OpenAI-shaped servers read the bearer token; Strata and other
            // gateways only read x-api-key. Sending both keeps one settings card working everywhere.
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            req.setValue(key, forHTTPHeaderField: "x-api-key")
        }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
        }
        return req
    }

    /// The models the endpoint serves, by id — for the Test & Save button.
    static func models(_ s: CustomEndpointSettings) async throws -> [String] {
        guard let req = urlRequest(s, "/models", timeout: 10) else {
            throw LocalBrain.Failure(message: "That address isn't a valid URL.")
        }
        let payload: Data
        let response: URLResponse
        do {
            (payload, response) = try await URLSession.shared.data(for: req)
        } catch {
            throw LocalBrain.Failure(message: "Couldn't reach the endpoint: \(error.localizedDescription)")
        }
        guard let http = response as? HTTPURLResponse else {
            throw LocalBrain.Failure(message: "The endpoint didn't answer like a server.")
        }
        guard http.statusCode == 200 else {
            throw LocalBrain.Failure(message: "The endpoint answered HTTP \(http.statusCode). Check that the server is running and the address is right (it usually ends in /v1). \(snippet(payload))")
        }
        let obj = try? JSONSerialization.jsonObject(with: payload)
        guard let json = obj as? [String: Any], let list = json["data"] as? [[String: Any]] else {
            throw LocalBrain.Failure(message: "The endpoint answered, but not in the OpenAI shape (/models should list data). \(snippet(payload))")
        }
        let ids = list.compactMap { $0["id"] as? String }
        guard !ids.isEmpty else {
            throw LocalBrain.Failure(message: "The endpoint is up but lists no models.")
        }
        return ids
    }

    /// The JSON answer the endpoint must give: the seven settings, nothing else.
    private static let schemaNote = """

    Answer with ONLY one JSON object, no other text, with exactly these fields:
    - "seconds": number — the video length they asked for, in seconds; 0 when they said none (0 to 900)
    - "pace": "unchanged", "calm" or "fast"
    - "look": "unchanged", "none", or one of: Warm film, Golden hour, Film print, Teal and orange, Pastel, Bleach bypass, Mono, Cool night, Faded
    - "music": "unchanged", "off" or "add"
    - "frame": "unchanged", "vertical", "horizontal" or "square"
    - "cannotDo": what they asked for that those settings can't do, in a few plain words; "" when nothing
    - "mediaAction": "unchanged", "only" or "remove"
    """

    /// Reads the request into settings through the endpoint. An answer in prose instead of JSON gets
    /// one more chance with a reminder; a server that won't answer isn't retried.
    static func fields(for request: String, endpoint s: CustomEndpointSettings, instructions: String) async throws -> Fields {
        var system = instructions + schemaNote
        for _ in 0...1 {
            let body: [String: Any] = [
                "model": s.model.trimmingCharacters(in: .whitespaces).isEmpty ? "default" : s.model,
                "temperature": 0,
                "max_tokens": 2000,
                "messages": [
                    ["role": "system", "content": system],
                    ["role": "user", "content": request],
                ],
                "response_format": ["type": "json_object"],
            ]
            guard let data = try? JSONSerialization.data(withJSONObject: body),
                  let req = urlRequest(s, "/chat/completions", body: data, timeout: 120) else {
                throw LocalBrain.Failure(message: "That address isn't a valid URL.")
            }
            let payload: Data
            let response: URLResponse
            do {
                (payload, response) = try await URLSession.shared.data(for: req)
            } catch {
                throw LocalBrain.Failure(message: "Couldn't reach the endpoint: \(error.localizedDescription)")
            }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                throw LocalBrain.Failure(message: "The endpoint answered HTTP \(code). \(snippet(payload))")
            }
            let obj = try? JSONSerialization.jsonObject(with: payload)
            let choices = (obj as? [String: Any])?["choices"] as? [[String: Any]]
            let message = choices?.first?["message"] as? [String: Any]
            guard let text = message?["content"] as? String else {
                throw LocalBrain.Failure(message: "The endpoint's answer wasn't in the OpenAI shape. \(snippet(payload))")
            }
            // Models sometimes fence the JSON or wrap it in prose; the first {…} block is taken.
            if let fields = firstJSONObject(text) { return fields }
            system += "\nYour last answer wasn't the JSON object asked for. Answer with ONLY the JSON object."
        }
        throw LocalBrain.Failure(message: "The endpoint couldn't answer in the JSON shape this needs.")
    }

    /// The first {...} block in the answer, decoded; nil when there isn't one or it doesn't fit.
    private static func firstJSONObject(_ text: String) -> Fields? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), end > start,
              let data = String(text[start...end]).data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(Fields.self, from: data)
    }

    /// The first lines of an error answer, for the message shown under the Magic button.
    private static func snippet(_ data: Data) -> String {
        guard !data.isEmpty, let text = String(data: data.prefix(300), encoding: .utf8) else { return "" }
        let first = text.split(separator: "\n", omittingEmptySubsequences: true).prefix(2).joined(separator: " ")
        return first.isEmpty ? "" : "It said: \(first)"
    }
}