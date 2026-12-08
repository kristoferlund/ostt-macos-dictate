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

/// Turns presses of the dictation key into dictation commands. A tap starts
/// dictation, and the next tap stops it. Holding the key past `minimumHold`
/// records until it is released. The key is a modifier, also used in
/// shortcuts and to type characters (Option+2 types @ in some layouts), so
/// another key pressed before the hold starts leaves dictation alone, and one
/// pressed while a hold records cancels it.
///
/// The hold starts only after `minimumHold`, so a tap or a character never
/// flashes the recording pill or pauses music. The caller calls
/// `holdElapsed()` that long after a press.
public struct HoldGesture {
    public enum Command: Equatable { case start, stop, cancel, toggle }

    /// Longer than a tap, shorter than waiting to speak.
    public static let minimumHold: TimeInterval = 0.3

    private var pressedAt: TimeInterval?
    /// Dictation was recording when the key went down.
    private var wasRecording = false
    /// The key has been down for `minimumHold`.
    private var holding = false
    /// Another key went down with it: a shortcut or a character.
    private var spoiled = false

    public init() {}

    /// The key went down. Returns nothing; the hold, if any, starts in
    /// `holdElapsed()`.
    public mutating func press(at time: TimeInterval, recording: Bool) -> Command? {
        // Repeated flagsChanged events for a key already down.
        guard pressedAt == nil else { return nil }
        pressedAt = time
        wasRecording = recording
        holding = false
        spoiled = false
        return nil
    }

    /// `minimumHold` has passed since the press.
    public mutating func holdElapsed() -> Command? {
        guard pressedAt != nil, !holding, !spoiled else { return nil }
        holding = true
        // A hold during a recording started elsewhere stops it on release.
        return wasRecording ? nil : .start
    }

    /// Another key went down.
    public mutating func otherKey() -> Command? {
        guard pressedAt != nil, !spoiled else { return nil }
        spoiled = true
        // Typing while a hold records must never paste the keyboard.
        return holding && !wasRecording ? .cancel : nil
    }

    public mutating func release(at time: TimeInterval) -> Command? {
        guard let pressed = pressedAt else { return nil }
        pressedAt = nil
        if spoiled { return nil }
        if holding { return .stop }
        // The hold timer had not fired yet; too long for a tap.
        return time - pressed < Self.minimumHold ? .toggle : nil
    }
}
