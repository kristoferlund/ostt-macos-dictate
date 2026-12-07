import AppKit
import Carbon.HIToolbox

/// Delivers dictated text into the focused app: either via clipboard + Command-V
/// (restoring the previous clipboard) or via live Unicode CGEvent typing without
/// touching the clipboard.
@MainActor
enum Paster {
    /// Tag written to `eventSourceUserData` on synthetic key events so our own
    /// hold-to-talk key monitor ignores live-typed characters.
    static let syntheticEventTag: Int64 = 0x4F53_5454_4C54 // "OSTTLT"

    /// Copies `text` to the general pasteboard. Returns `true` on success.
    @discardableResult
    static func copy(_ text: String) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    /// Pastes `text` into the focused app: puts it on the clipboard, presses
    /// Command-V, and then restores what the clipboard held.
    @discardableResult
    static func paste(_ text: String) -> Bool {
        if insertIntoTestEditor(text) { return true }
        let pasteboard = NSPasteboard.general
        let saved = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }

        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        // Clipboard managers leave transient items out of their history and
        // do not show concealed ones.
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        guard pasteboard.writeObjects([item]) else { return false }
        let ours = pasteboard.changeCount

        guard let source = CGEventSource(stateID: .hidSystemState) else { return false }
        let v: CGKeyCode = CGKeyCode(kVK_ANSI_V)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: down) else {
                return false
            }
            event.flags = .maskCommand
            event.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
            event.post(tap: .cghidEventTap)
        }

        // Late enough for the app to have read it; skipped if something else
        // was copied in the meantime. An empty clipboard is left empty, not
        // holding the transcript.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            guard pasteboard.changeCount == ours else { return }
            pasteboard.clearContents()
            guard !saved.isEmpty else { return }
            pasteboard.writeObjects(saved.map { entries in
                let item = NSPasteboardItem()
                for (type, data) in entries { item.setData(data, forType: type) }
                return item
            })
        }
        return true
    }

    /// Types `text` directly into the focused app via Unicode CGEvents without
    /// modifying the user's clipboard. Uses a private event source with cleared
    /// modifier flags so a held hold-to-talk modifier key does not turn typed
    /// text into shortcuts.
    static func typeText(_ text: String) -> Bool {
        guard !text.isEmpty else { return true }
        if insertIntoTestEditor(text) { return true }
        guard let source = CGEventSource(stateID: .privateState) else { return false }

        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        // CGEvent.keyboardSetUnicodeString accepts at most 20 UTF-16 code units
        // per event; batch on Character boundaries up to 16 UTF-16 code units.
        var chunk: [UniChar] = []
        chunk.reserveCapacity(16)

        func flushChunk() -> Bool {
            guard !chunk.isEmpty else { return true }
            let ok = postUnicode(chunk, source: source)
            chunk.removeAll(keepingCapacity: true)
            return ok
        }

        for character in normalized {
            if character == "\n" {
                guard flushChunk(), postKey(CGKeyCode(kVK_Return), source: source) else { return false }
                continue
            }
            if character == "\t" {
                guard flushChunk(), postKey(CGKeyCode(kVK_Tab), source: source) else { return false }
                continue
            }
            let units = Array(String(character).utf16)
            if units.count > 16 {
                guard flushChunk() else { return false }
                var start = 0
                while start < units.count {
                    var end = min(start + 16, units.count)
                    // Never split a UTF-16 surrogate pair across two CGEvents.
                    if end < units.count && UTF16.isLeadSurrogate(units[end - 1]) {
                        end -= 1
                    }
                    guard end > start else { return false }
                    guard postUnicode(Array(units[start..<end]), source: source) else { return false }
                    start = end
                }
                continue
            }
            if chunk.count + units.count > 16 {
                guard flushChunk() else { return false }
            }
            chunk.append(contentsOf: units)
        }
        return flushChunk()
    }

    /// True when keystrokes are going to a password field: an app has turned on
    /// secure input, or the focused element is a secure text field.
    static func secureInputActive() -> Bool {
        if IsSecureEventInputEnabled() { return true }
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return false }
        var subrole: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXSubroleAttribute as CFString, &subrole) == .success
        else { return false }
        return (subrole as? String) == kAXSecureTextFieldSubrole
    }

    private static func insertIntoTestEditor(_ text: String) -> Bool {
        guard let editor = SetupWindow.focusedTestEditor else { return false }
        editor.insertText(text, replacementRange: editor.selectedRange())
        return true
    }

    private static func postUnicode(_ units: [UniChar], source: CGEventSource) -> Bool {
        var buffer = units
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else {
                return false
            }
            event.flags = []
            event.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
            event.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: &buffer)
            event.post(tap: .cgSessionEventTap)
        }
        return true
    }

    private static func postKey(_ keyCode: CGKeyCode, source: CGEventSource) -> Bool {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down) else {
                return false
            }
            event.flags = []
            event.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
            event.post(tap: .cgSessionEventTap)
        }
        return true
    }
}
