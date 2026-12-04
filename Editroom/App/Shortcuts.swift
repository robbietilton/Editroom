import AppKit
import SwiftUI

/// A key and its modifiers, like ⌘⇧S or Space.
struct KeyCombo: Codable, Hashable {
    /// A lowercased character ("s", "=", "\\") or a named key ("space", "delete", "left"…).
    var key: String
    var command = false
    var shift = false
    var option = false
    var control = false

    init(_ key: String, command: Bool = false, shift: Bool = false, option: Bool = false, control: Bool = false) {
        self.key = key
        self.command = command
        self.shift = shift
        self.option = option
        self.control = control
    }

    static func cmd(_ key: String, shift: Bool = false, option: Bool = false) -> KeyCombo {
        KeyCombo(key, command: true, shift: shift, option: option)
    }

    private static let named: [UInt16: String] = [
        49: "space", 51: "delete", 117: "forwardDelete", 123: "left", 124: "right", 125: "down", 126: "up",
        115: "home", 119: "end", 36: "return", 48: "tab", 116: "pageUp", 121: "pageDown",
    ]

    /// The combo a key press makes (nil for Escape, which always cancels).
    init?(event e: NSEvent) {
        if e.keyCode == 53 { return nil }
        let f = e.modifierFlags
        if let name = Self.named[e.keyCode] {
            key = name
        } else if let c = e.charactersIgnoringModifiers?.lowercased(), !c.isEmpty {
            key = c
        } else {
            return nil
        }
        command = f.contains(.command)
        shift = f.contains(.shift)
        option = f.contains(.option)
        control = f.contains(.control)
    }

    /// Plain keys and ⌥/⇧ ones are typing in a text field; ⌘ and ⌃ ones never are.
    var typesText: Bool { !command && !control }

    var display: String {
        var s = ""
        if control { s += "⌃" }
        if option { s += "⌥" }
        if shift { s += "⇧" }
        if command { s += "⌘" }
        switch key {
        case "space": s += "Space"
        case "delete": s += "⌫"
        case "forwardDelete": s += "⌦"
        case "left": s += "←"
        case "right": s += "→"
        case "up": s += "↑"
        case "down": s += "↓"
        case "home": s += "Home"
        case "end": s += "End"
        case "return": s += "↩"
        case "tab": s += "⇥"
        case "pageUp": s += "Page Up"
        case "pageDown": s += "Page Down"
        default: s += key.uppercased()
        }
        return s
    }

    /// For a menu item.
    var keyboardShortcut: KeyboardShortcut? {
        let k: KeyEquivalent
        switch key {
        case "space": k = .space
        case "delete": k = .delete
        case "forwardDelete": k = .deleteForward
        case "left": k = .leftArrow
        case "right": k = .rightArrow
        case "up": k = .upArrow
        case "down": k = .downArrow
        case "home": k = .home
        case "end": k = .end
        case "return": k = .return
        case "tab": k = .tab
        case "pageUp": k = .pageUp
        case "pageDown": k = .pageDown
        default:
            guard key.count == 1, let c = key.first else { return nil }
            k = KeyEquivalent(c)
        }
        var m: EventModifiers = []
        if command { m.insert(.command) }
        if shift { m.insert(.shift) }
        if option { m.insert(.option) }
        if control { m.insert(.control) }
        return KeyboardShortcut(k, modifiers: m)
    }
}

/// Everything that has a keyboard shortcut.
enum ShortcutAction: String, CaseIterable, Identifiable, Codable {
    case new, open, save, saveAs, importMedia, export
    case closeTab, previousTab, nextTab
    case undo, redo
    case playPause, stepBack, stepForward, previousEdit, nextEdit, goToStart, goToEnd, loop, fullScreenViewer
    case selectTool, cutTool
    case split, addDissolve, detachAudio, duplicate, freezeFrame, reverse, copyProperties, pasteProperties, copyGrade, pasteGrade, delete, rippleDelete, rippleTrimStart, rippleTrimEnd, addText, revealInMedia
    case addMarker, setIn, setOut, clearInOut
    case zoomIn, zoomOut, zoomToFit, snapping, sticky, skimming, audioScrubbing

    var id: String { rawValue }

    var title: String {
        switch self {
        case .new: L10n.text("New")
        case .open: L10n.text("Open…")
        case .save: L10n.text("Save")
        case .saveAs: L10n.text("Save As…")
        case .importMedia: L10n.text("Import Media…")
        case .export: L10n.text("Export…")
        case .closeTab: "Close"
        case .previousTab: L10n.text("Show Previous Tab")
        case .nextTab: L10n.text("Show Next Tab")
        case .undo: L10n.text("Undo")
        case .redo: L10n.text("Redo")
        case .playPause: L10n.text("Play / Pause")
        case .stepBack: L10n.text("Back One Frame")
        case .stepForward: L10n.text("Forward One Frame")
        case .previousEdit: L10n.text("Previous Edit")
        case .nextEdit: L10n.text("Next Edit")
        case .goToStart: L10n.text("Go to Start")
        case .goToEnd: L10n.text("Go to End")
        case .loop: L10n.text("Loop Playback")
        case .fullScreenViewer: L10n.text("Full Screen Viewer")
        case .selectTool: L10n.text("Select Tool")
        case .cutTool: L10n.text("Cut Tool")
        case .split: L10n.text("Split at Playhead")
        case .addDissolve: L10n.text("Add Dissolve")
        case .detachAudio: L10n.text("Detach Audio")
        case .duplicate: L10n.text("Duplicate")
        case .freezeFrame: L10n.text("Freeze Frame")
        case .reverse: L10n.text("Reverse")
        case .copyProperties: L10n.text("Copy Properties")
        case .pasteProperties: L10n.text("Paste Properties")
        case .copyGrade: L10n.text("Copy Grade")
        case .pasteGrade: L10n.text("Paste Grade")
        case .delete: L10n.text("Delete")
        case .rippleDelete: L10n.text("Ripple Delete")
        case .rippleTrimStart: L10n.text("Ripple Trim Start to Playhead")
        case .rippleTrimEnd: L10n.text("Ripple Trim End to Playhead")
        case .revealInMedia: L10n.text("Reveal in Media")
        case .addText: L10n.text("Add Text")
        case .addMarker: L10n.text("Add Marker")
        case .setIn: L10n.text("Set In")
        case .setOut: L10n.text("Set Out")
        case .clearInOut: L10n.text("Clear In and Out")
        case .zoomIn: L10n.text("Zoom In")
        case .zoomOut: L10n.text("Zoom Out")
        case .zoomToFit: L10n.text("Zoom to Fit")
        case .snapping: L10n.text("Snapping")
        case .sticky: L10n.text("Sticky Edges")
        case .skimming: L10n.text("Skimming")
        case .audioScrubbing: L10n.text("Audio Scrubbing")
        }
    }

    enum Group: String, CaseIterable {
        case file = "File", tabs = "Tabs", edit = "Edit", playback = "Playback", tools = "Tools", clip = "Clip", mark = "Mark", view = "View"
    }

    var group: Group {
        switch self {
        case .new, .open, .save, .saveAs, .importMedia, .export: .file
        case .closeTab, .previousTab, .nextTab: .tabs
        case .undo, .redo: .edit
        case .playPause, .stepBack, .stepForward, .previousEdit, .nextEdit, .goToStart, .goToEnd, .loop, .fullScreenViewer: .playback
        case .selectTool, .cutTool: .tools
        case .split, .addDissolve, .detachAudio, .duplicate, .freezeFrame, .reverse, .copyProperties, .pasteProperties, .copyGrade, .pasteGrade, .delete, .rippleDelete, .rippleTrimStart, .rippleTrimEnd, .addText, .revealInMedia: .clip
        case .addMarker, .setIn, .setOut, .clearInOut: .mark
        case .zoomIn, .zoomOut, .zoomToFit, .snapping, .sticky, .skimming, .audioScrubbing: .view
        }
    }

    /// Shown in a menu (which shows the first of its shortcuts).
    var inMenu: Bool {
        switch self {
        case .playPause, .stepBack, .stepForward, .previousEdit, .nextEdit, .goToStart, .goToEnd, .loop, .fullScreenViewer,
             .selectTool, .cutTool: false
        default: true
        }
    }

    var defaults: [KeyCombo] {
        switch self {
        // A new project opens in a tab of its own: ⌘T too, as for a new tab in Safari.
        case .new: [.cmd("n"), .cmd("t")]
        case .open: [.cmd("o")]
        case .save: [.cmd("s")]
        case .saveAs: [.cmd("s", shift: true)]
        case .importMedia: [.cmd("i")]
        case .export: [.cmd("e")]
        case .closeTab: [.cmd("w")]
        case .previousTab: [.cmd("[", shift: true)]
        case .nextTab: [.cmd("]", shift: true)]
        case .undo: [.cmd("z")]
        case .redo: [.cmd("z", shift: true)]
        case .playPause: [KeyCombo("space")]
        case .stepBack: [KeyCombo("left")]
        case .stepForward: [KeyCombo("right")]
        case .previousEdit: [KeyCombo("up"), KeyCombo("left", shift: true)]
        case .nextEdit: [KeyCombo("down"), KeyCombo("right", shift: true)]
        case .goToStart: [KeyCombo("home")]
        case .goToEnd: [KeyCombo("end")]
        case .loop: [KeyCombo("l")]
        case .fullScreenViewer: [KeyCombo("f")]
        case .selectTool: [KeyCombo("v"), KeyCombo("a")]
        case .cutTool: [KeyCombo("c")]
        case .split: [.cmd("k")]
        case .addDissolve: [.cmd("d")]
        case .detachAudio: [.cmd("l", shift: true)]
        case .duplicate: [.cmd("d", shift: true)]
        case .freezeFrame: [KeyCombo("f", option: true)]
        case .reverse: [KeyCombo("r", option: true)]
        // As in Final Cut (Paste Attributes); Copy and Paste Grade have no shortcut unless one's set.
        case .copyProperties: [.cmd("c", option: true)]
        case .pasteProperties: [.cmd("v", option: true)]
        case .copyGrade: [.cmd("c", shift: true)]
        case .pasteGrade: [.cmd("v", shift: true)]
        case .delete: [KeyCombo("delete"), KeyCombo("forwardDelete")]
        case .rippleDelete: [KeyCombo("delete", shift: true), KeyCombo("forwardDelete", shift: true)]
        case .rippleTrimStart: [KeyCombo("q")]
        case .rippleTrimEnd: [KeyCombo("w")]
        // As in Final Cut Pro (Reveal in Browser).
        case .revealInMedia: [KeyCombo("f", shift: true)]
        // ⌃T, as in Final Cut Pro (⌘T is New).
        case .addText: [KeyCombo("t", control: true)]
        case .addMarker: [KeyCombo("m")]
        case .setIn: [KeyCombo("i")]
        case .setOut: [KeyCombo("o")]
        case .clearInOut: [KeyCombo("x", shift: true)]
        case .zoomIn: [.cmd("="), KeyCombo("="), KeyCombo("+", shift: true)]
        case .zoomOut: [.cmd("-"), KeyCombo("-")]
        case .zoomToFit: [.cmd("0"), KeyCombo("z", shift: true), KeyCombo("\\")]
        case .snapping: [KeyCombo("s")]
        case .sticky: [KeyCombo("r")]
        case .skimming: [KeyCombo("k")]
        case .audioScrubbing: [KeyCombo("s", shift: true)]
        }
    }
}

/// The shortcuts in use: the defaults, with the person's changes (kept in UserDefaults).
@MainActor
final class ShortcutStore: ObservableObject {
    static let shared = ShortcutStore()
    private static let key = "shortcuts"

    @Published private(set) var changed: [ShortcutAction: [KeyCombo]] = [:]
    /// While Settings is recording a shortcut, no shortcut does anything.
    @Published var recording: ShortcutAction?

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([String: [KeyCombo]].self, from: data) {
            for (k, v) in saved { if let a = ShortcutAction(rawValue: k) { changed[a] = v } }
        }
    }

    func combos(_ a: ShortcutAction) -> [KeyCombo] { changed[a] ?? a.defaults }
    func isChanged(_ a: ShortcutAction) -> Bool { changed[a] != nil }

    /// For the action's menu item: its first shortcut.
    func menu(_ a: ShortcutAction) -> KeyboardShortcut? {
        guard let c = combos(a).first else { return nil }
        // Space, arrows and the like stay with the editor window (KeyCommands). Delete and Ripple Delete show theirs (⌫,
        // ⇧⌫), so people can find them: typed in a text field, or in Settings or a sheet, those go to it, not the menu
        // (ContentView's key handling), so they never delete clips from there.
        if !c.command, !c.control, !c.option, c.key.count > 1, a != .delete, a != .rippleDelete { return nil }
        return c.keyboardShortcut
    }

    /// The action a combo runs, if any.
    func action(for combo: KeyCombo) -> ShortcutAction? {
        ShortcutAction.allCases.first { combos($0).contains(combo) }
    }

    /// Menu shortcuts a text field would lose to the menu (plain keys like S): these are typed instead.
    func isTypedMenuKey(_ combo: KeyCombo) -> Bool {
        combo.typesText && ShortcutAction.allCases.contains { $0.inMenu && combos($0).first == combo }
    }

    /// Gives an action one shortcut. Another action using it loses it; returns that action.
    @discardableResult
    func set(_ a: ShortcutAction, to combo: KeyCombo) -> ShortcutAction? {
        var taken: ShortcutAction?
        for other in ShortcutAction.allCases where other != a && combos(other).contains(combo) {
            changed[other] = combos(other).filter { $0 != combo }
            taken = other
        }
        changed[a] = [combo]
        save()
        return taken
    }

    func clear(_ a: ShortcutAction) {
        changed[a] = []
        save()
    }

    func reset(_ a: ShortcutAction) {
        changed[a] = nil
        save()
    }

    func resetAll() {
        changed = [:]
        save()
    }

    private func save() {
        var out: [String: [KeyCombo]] = [:]
        for (k, v) in changed { out[k.rawValue] = v }
        if out.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.key)
        } else if let data = try? JSONEncoder().encode(out) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}
