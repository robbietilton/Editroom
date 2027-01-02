import Foundation

extension String {
    /// This text in the app's language, or as it is when there's no translation. For text that reaches a view through a
    /// `String` (SwiftUI only looks up literals by itself). Translations: `<language>.lproj/Localizable.strings`.
    var loc: String { Bundle.main.localizedString(forKey: self, value: self, table: nil) }
}
