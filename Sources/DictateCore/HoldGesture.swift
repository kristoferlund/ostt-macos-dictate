import Foundation

/// The keys that can be held to talk. Each is a modifier, so holding it alone
/// types nothing.
public enum HoldKey: String, CaseIterable, Codable, Identifiable {
    case rightOption, rightCommand, rightControl, fn, off

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .rightOption: return "Right Option"
        case .rightCommand: return "Right Command"
        case .rightControl: return "Right Control"
        case .fn: return "Fn (Globe)"
        case .off: return "Off"
        }
    }

    /// The virtual key code of its flagsChanged events.
    public var keyCode: UInt16? {
        switch self {
        case .rightOption: return 61
        case .rightCommand: return 54
        case .rightControl: return 62
        case .fn: return 63
        case .off: return nil
        }
    }

    /// The bit of an event's modifier flags that is set while this key, and
    /// not its left-hand twin, is down (NX_DEVICER*KEYMASK, or the Fn flag).
    var mask: UInt {
        switch self {
        case .rightOption: return 0x40
        case .rightCommand: return 0x10
        case .rightControl: return 0x2000
        case .fn: return 0x800000
        case .off: return 0
        }
    }

    public func isDown(flags: UInt) -> Bool { flags & mask != 0 }
}

/// Turns presses of the hold key into dictation commands.
///
/// By default holding records and releasing pastes. A modifier is also used
/// in shortcuts and to type characters (Option+2 types @ in some layouts), so
/// another key while it is held, or a tap shorter than a dictation, cancels
/// instead of pasting. The key itself always reaches the app.
///
/// With `tapToggles`, a tap starts dictation and the next tap stops it, and
/// holding past `minimumHold` records until release. The hold starts only
/// after `minimumHold`, so a character typed with the key never starts,
/// stops or cancels anything; the caller calls `holdElapsed()` that long
/// after a press.
public struct HoldGesture {
    public enum Command: Equatable { case start, stop, cancel, toggle }

    /// Shorter than anyone can say something, longer than a modifier tap.
    public static let minimumHold: TimeInterval = 0.3

    /// A dictation this long is an accidental tap.
    public static func isTap(_ duration: TimeInterval) -> Bool { duration < minimumHold }

    private var pressedAt: TimeInterval?
    private var tapToggles = false
    /// Dictation was recording when the key went down.
    private var wasRecording = false
    /// This press started the recording (hold mode), or has been down for
    /// `minimumHold` (tap mode).
    private var holding = false
    /// Another key went down with it: a shortcut or a character.
    private var spoiled = false

    public init() {}

    public mutating func press(at time: TimeInterval, recording: Bool, tapToggles: Bool = false) -> Command? {
        // Repeated flagsChanged events for a key already down.
        guard pressedAt == nil else { return nil }
        pressedAt = time
        self.tapToggles = tapToggles
        wasRecording = recording
        spoiled = false
        if tapToggles {
            holding = false
            return nil
        }
        holding = !recording
        return holding ? .start : nil
    }

    /// `minimumHold` has passed since the press. Only tap mode uses it.
    public mutating func holdElapsed() -> Command? {
        guard tapToggles, pressedAt != nil, !holding, !spoiled else { return nil }
        holding = true
        // A hold during a recording started elsewhere stops it on release.
        return wasRecording ? nil : .start
    }

    /// Another key went down.
    public mutating func otherKey() -> Command? {
        guard pressedAt != nil, !spoiled else { return nil }
        spoiled = true
        // Typing while this key records must never paste the keyboard.
        return holding && !wasRecording ? .cancel : nil
    }

    public mutating func release(at time: TimeInterval) -> Command? {
        guard let pressed = pressedAt else { return nil }
        pressedAt = nil
        if spoiled { return nil }
        let tap = Self.isTap(time - pressed)
        if tapToggles {
            if holding { return .stop }
            // A press whose timer had not fired yet is too long for a tap.
            return tap ? .toggle : nil
        }
        if holding && tap { return .cancel }
        return .stop
    }
}
