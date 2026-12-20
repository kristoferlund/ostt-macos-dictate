import AppKit
import Carbon.HIToolbox
import DictateCore

/// Turns the hold-to-talk key and the shortcuts into dictation commands.
///
/// The hold key is a modifier, which Carbon hotkeys cannot register on its
/// own, so it is watched with an event monitor; that needs Accessibility.
/// The start/stop shortcut, and Esc while dictating, are Carbon hotkeys,
/// which need no permission and keep the key from reaching the app.
@MainActor
final class Hotkeys {
    private let dictation: Dictation
    private let settings: Settings
    private var gesture = HoldGesture()
    /// With tap to start and stop, fires `minimumHold` after the key went down.
    private var holdTimer: Timer?
    /// The hold key went down while dictation could not start. Only a
    /// deliberate hold reports why: the key is also used for typing.
    private var heldWhileUnready = false
    private var monitors: [Any] = []
    private var monitoredKey = HoldKey.off

    init(dictation: Dictation, settings: Settings) {
        self.dictation = dictation
        self.settings = settings
    }

    func install() {
        CarbonHotkeys.shared.onToggleRegistration = { [weak self] registered in
            self?.settings.shortcutRegistered = registered
        }
        refreshMonitors()
        registerShortcut()
        // Grants can change in System Settings while the app is running.
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            MainActor.assumeIsolated { self.refreshMonitors() }
        }
    }

    func registerShortcut() {
        CarbonHotkeys.shared.set(.toggle, settings.toggleShortcut) { [weak self] in self?.dictation.toggle() }
    }

    /// Esc cancels while dictating, and goes to the app otherwise.
    func escapeCancels(_ enabled: Bool) {
        let escape = Shortcut(keyCode: UInt32(kVK_Escape), modifiers: 0)
        CarbonHotkeys.shared.set(.escape, enabled ? escape : nil) { [weak self] in self?.dictation.cancel() }
    }

    func refreshMonitors() {
        let key = settings.activeHoldKey
        guard key != monitoredKey else { return }
        monitoredKey = key
        holdTimer?.invalidate()
        holdTimer = nil
        gesture = HoldGesture()
        heldWhileUnready = false
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        guard key != .off else {
            if settings.toggleShortcut == nil {
                settings.toggleShortcut = .optionSpace
                registerShortcut()
            }
            return
        }
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { event in
            MainActor.assumeIsolated { self.handle(event) }
        }) {
            monitors.append(global)
        }
        // Events for this app's own windows, such as the menu bar card.
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { event in
            MainActor.assumeIsolated { self.handle(event) }
            return event
        }) {
            monitors.append(local)
        }
    }

    private func handle(_ event: NSEvent) {
        let key = monitoredKey
        let command: HoldGesture.Command?
        switch event.type {
        case .flagsChanged where event.keyCode == key.keyCode:
            if key.isDown(flags: event.modifierFlags.rawValue) {
                command = gesture.press(at: event.timestamp, recording: dictation.phase == .recording,
                                        tapToggles: settings.tapToggles)
                if settings.tapToggles && holdTimer == nil {
                    holdTimer = Timer.scheduledTimer(withTimeInterval: HoldGesture.minimumHold, repeats: false) { _ in
                        MainActor.assumeIsolated {
                            self.holdTimer = nil
                            self.run(self.gesture.holdElapsed())
                        }
                    }
                }
            } else {
                holdTimer?.invalidate()
                holdTimer = nil
                command = gesture.release(at: event.timestamp)
            }
        case .keyDown:
            if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == Paster.syntheticEventTag {
                return
            }
            command = gesture.otherKey()
        default:
            command = nil
        }
        run(command)
    }

    private func run(_ command: HoldGesture.Command?) {
        switch command {
        case .start:
            if !dictation.canStart {
                heldWhileUnready = true
            } else if dictation.phase != .transcribing {
                dictation.start()
            }
        case .stop:
            if heldWhileUnready {
                heldWhileUnready = false
                // Fails, saying what is missing.
                dictation.start()
            } else {
                dictation.stop()
            }
        case .toggle:
            // When dictation cannot start, this fails saying what is missing.
            dictation.toggle()
        case .cancel:
            heldWhileUnready = false
            // Only the recording this key started; never a transcription.
            if dictation.phase == .recording { dictation.cancel() }
        case nil: break
        }
    }
}

/// Global hotkeys through Carbon's RegisterEventHotKey.
@MainActor
final class CarbonHotkeys {
    enum Slot: UInt32 { case toggle = 1, escape = 2 }

    static let shared = CarbonHotkeys()
    var onToggleRegistration: ((Bool) -> Void)?

    private var refs: [Slot: EventHotKeyRef] = [:]
    private var actions: [Slot: () -> Void] = [:]
    private var suspended = false

    private init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            MainActor.assumeIsolated {
                if let slot = Slot(rawValue: id.id) { CarbonHotkeys.shared.actions[slot]?() }
            }
            return noErr
        }, 1, &spec, nil, nil)
    }

    private var shortcuts: [Slot: Shortcut] = [:]

    /// Registers `shortcut` for `slot`, replacing what it had; nil clears it.
    func set(_ slot: Slot, _ shortcut: Shortcut?, action: @escaping () -> Void) {
        shortcuts[slot] = shortcut
        actions[slot] = action
        apply(slot)
    }

    /// While a shortcut is being recorded, its keys must reach the recorder.
    func suspend(_ suspended: Bool) {
        self.suspended = suspended
        for slot in [Slot.toggle, .escape] { apply(slot) }
    }

    private func apply(_ slot: Slot) {
        if let ref = refs.removeValue(forKey: slot) { UnregisterEventHotKey(ref) }
        guard !suspended else { return }
        defer { if slot == .toggle { onToggleRegistration?(refs[slot] != nil) } }
        guard let shortcut = shortcuts[slot] else { return }
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: OSType(0x4F53_5454), id: slot.rawValue) // 'OSTT'
        if RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, id, GetApplicationEventTarget(), 0, &ref) == noErr,
           let ref {
            refs[slot] = ref
        }
    }
}

enum KeyNames {
    /// The shortcut as menus show it, such as ⌃⌥D.
    static func describe(_ shortcut: Shortcut) -> String {
        shortcut.modifierSymbols + name(UInt16(shortcut.keyCode))
    }

    static func name(_ keyCode: UInt16) -> String {
        let special: [Int: String] = [
            kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
            kVK_Escape: "⎋", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
            kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
            kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
            kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18",
            kVK_F19: "F19", kVK_F20: "F20",
        ]
        if let name = special[Int(keyCode)] { return name }
        return character(keyCode) ?? "Key \(keyCode)"
    }

    static func isFunctionKey(_ keyCode: UInt16) -> Bool {
        name(keyCode).range(of: #"^F[0-9]+$"#, options: .regularExpression) != nil
    }

    /// What the key types in the current keyboard layout.
    private static func character(_ keyCode: UInt16) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { raw -> OSStatus in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return -1 }
            return UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, characters.count,
                                  &length, &characters)
        }
        guard status == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: characters, count: length).uppercased()
    }
}
