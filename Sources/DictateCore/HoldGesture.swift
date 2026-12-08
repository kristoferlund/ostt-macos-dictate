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

/// Turns presses of the hold key into dictation commands. Holding records and
/// releasing pastes. A modifier is also used in shortcuts and to type
/// characters (Option+E), so another key while it is held, or a tap shorter
/// than a dictation, cancels instead of pasting.
public struct HoldGesture {
    public enum Command: Equatable { case start, stop, cancel }

    /// Shorter than anyone can say something, longer than a modifier tap.
    public static let minimumHold: TimeInterval = 0.3

    private var pressedAt: TimeInterval?
    /// This press started the recording, as opposed to joining one started
    /// with the shortcut.
    private var started = false
    private var spoiled = false

    public init() {}

    public mutating func press(at time: TimeInterval, recording: Bool) -> Command? {
        // Repeated flagsChanged events for a key already down.
        guard pressedAt == nil else { return nil }
        pressedAt = time
        spoiled = false
        started = !recording
        return started ? .start : nil
    }

    /// Another key went down.
    public mutating func otherKey() -> Command? {
        guard pressedAt != nil, !spoiled else { return nil }
        spoiled = true
        return started ? .cancel : nil
    }

    public mutating func release(at time: TimeInterval) -> Command? {
        guard let pressed = pressedAt else { return nil }
        pressedAt = nil
        if spoiled { return nil }
        if started && time - pressed < Self.minimumHold { return .cancel }
        return .stop
    }
}
