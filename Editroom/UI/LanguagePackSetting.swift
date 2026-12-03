import SwiftUI
import UniformTypeIdentifiers

struct LanguagePackSetting: View {
    @AppStorage(L10n.preference) private var language = ""
    @State private var packs = L10n.packs()
    @State private var importError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker(L10n.text("Language"), selection: $language) {
                    Text(L10n.text("System Default")).tag("")
                    Text("English").tag("en")
                    ForEach(packs.keys.sorted(), id: \.self) { id in
                        Text(packs[id]?.name ?? id).tag(id)
                    }
                }
                Button(L10n.text("Import Language Pack…")) {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.json]
                    panel.prompt = L10n.text("Import")
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    do {
                        let id = try L10n.install(url)
                        packs = L10n.packs()
                        language = id
                        importError = nil
                    } catch {
                        importError = L10n.text("The language pack could not be imported.")
                    }
                }
            }
            Text(importError ?? L10n.text("Changes take effect when Editroom reopens."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
