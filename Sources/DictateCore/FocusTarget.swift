import Foundation

/// The specific application window that was focused when dictation started.
/// Comparing PID, bundle identifier, and window ID prevents pasting or typing a
/// private transcript into the wrong app, wrong window, or a reused PID.
public struct FocusTarget: Equatable, Sendable {
    public let pid: Int32
    public let bundleIdentifier: String
    public let windowID: UInt32

    public init(pid: Int32, bundleIdentifier: String, windowID: UInt32) {
        self.pid = pid
        self.bundleIdentifier = bundleIdentifier
        self.windowID = windowID
    }
}

/// Outcome of comparing the currently focused window against the dictation's
/// original target. Fail-closed: `.unverified` never allows automatic paste or
/// live typing.
public enum FocusCheckResult: Equatable, Sendable {
    case matched
    case changed
    case unverified
}

public enum FocusGuard {
    public static func verify(target: FocusTarget?, current: FocusTarget?) -> FocusCheckResult {
        guard let target, let current else { return .unverified }
        return target == current ? .matched : .changed
    }
}
