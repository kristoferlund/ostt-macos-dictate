import Foundation

/// What dictation does in one app: the processing action its words go
/// through, and whether a screenshot of its window goes along.
public struct AppSetting: Codable, Equatable {
    public var action: String
    public var screenshot: Bool

    public init(action: String, screenshot: Bool = false) {
        self.action = action
        self.screenshot = screenshot
    }
}

/// A key with modifiers, in the terms Carbon's RegisterEventHotKey takes.
public struct Shortcut: Codable, Equatable {
    public var keyCode: UInt32
    public var modifiers: UInt32

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    // Carbon's cmdKey, shiftKey, optionKey and controlKey.
    public static let command: UInt32 = 1 << 8
    public static let shift: UInt32 = 1 << 9
    public static let option: UInt32 = 1 << 11
    public static let control: UInt32 = 1 << 12
    public static let optionSpace = Shortcut(keyCode: 49, modifiers: option)

    /// The modifiers as macOS menus show them, in their order.
    public var modifierSymbols: String {
        var symbols = ""
        if modifiers & Self.control != 0 { symbols += "⌃" }
        if modifiers & Self.option != 0 { symbols += "⌥" }
        if modifiers & Self.shift != 0 { symbols += "⇧" }
        if modifiers & Self.command != 0 { symbols += "⌘" }
        return symbols
    }
}

/// Keep an existing hold-only setup on upgrade. An OS grant alone never
/// opts a fresh install (or someone who switched back to copying) into typing.
public struct DictationControls {
    public let automaticPaste: Bool
    public let shortcut: Shortcut?
    public let holdKey: HoldKey

    public init(setupSeen: Bool, fullAccess: Bool, automaticPaste: Bool?,
                shortcut: Shortcut?, holdKey: HoldKey?) {
        let upgrading = setupSeen && automaticPaste == nil && fullAccess
        self.automaticPaste = automaticPaste ?? upgrading
        self.holdKey = holdKey ?? (upgrading ? .rightOption : .off)
        let canHold = self.automaticPaste && fullAccess && self.holdKey != .off
        self.shortcut = shortcut ?? (canHold ? nil : .optionSpace)
    }
}

/// A finished dictation's text as it goes into the app: ostt ends its output
/// with a newline, which would otherwise press Return in chat apps.
public func pastedText(_ output: String) -> String {
    var text = output
    // By scalar: "\r\n" is one Character, equal to neither "\r" nor "\n".
    while let last = text.unicodeScalars.last, last == "\n" || last == "\r" {
        text.unicodeScalars.removeLast()
    }
    return text
}
