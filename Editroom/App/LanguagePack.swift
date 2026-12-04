import Foundation

/// Language packs contain only display text. User-installed packs live outside the signed application.
enum L10n {
    struct Pack: Codable {
        let language: String
        let name: String
        let strings: [String: String]
    }

    static let preference = "editorLanguage"
    static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Editroom/Language Packs", isDirectory: true)

    private static func read(_ url: URL) throws -> Pack {
        let pack = try JSONDecoder().decode(Pack.self, from: Data(contentsOf: url))
        guard pack.language.range(of: #"\A[a-z]{2,3}(?:-[A-Za-z0-9]{2,8})*\z"#, options: .regularExpression) != nil,
              pack.language != "en", !pack.name.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        return pack
    }

    static func packs() -> [String: Pack] {
        var result: [String: Pack] = [:]
        var urls = Bundle.main.urls(forResourcesWithExtension: "json", subdirectory: nil)?
            .filter { $0.lastPathComponent.hasPrefix("Editroom-") } ?? []
        urls += ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        for url in urls {
            guard let pack = try? read(url) else { continue }
            let strings = (result[pack.language]?.strings ?? [:]).merging(pack.strings) { _, installed in installed }
            result[pack.language] = Pack(language: pack.language, name: pack.name, strings: strings)
        }
        return result
    }

    static func install(_ url: URL) throws -> String {
        let pack = try read(url)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(pack).write(to: folder.appendingPathComponent(pack.language + ".json"), options: .atomic)
        return pack.language
    }

    private static let strings: [String: String] = {
        let available = packs()
        let preferred = UserDefaults.standard.string(forKey: preference) ?? ""
        let language = preferred.isEmpty
            ? Bundle.preferredLocalizations(from: ["en"] + available.keys.sorted(), forPreferences: Locale.preferredLanguages).first
            : preferred
        return language.flatMap { available[$0]?.strings } ?? [:]
    }()

    static func text(_ source: String, _ arguments: [String] = []) -> String {
        let format = strings[source] ?? source
        guard !arguments.isEmpty else { return format }
        // Replace placeholders in the template once; braces in filenames or user input stay literal.
        return format.replacing(#/\{([0-9]+)\}/#) { match in
            guard let i = Int(match.1), arguments.indices.contains(i) else { return String(match.0) }
            return arguments[i]
        }
    }
}
