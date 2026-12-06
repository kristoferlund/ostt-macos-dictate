import AppKit
import DictateCore
import ScreenCaptureKit

enum Screenshot {
    /// Captures the currently focused application and its frontmost normal
    /// window. Returns `nil` unless both the app and window are positively
    /// identified (fail-closed).
    @MainActor
    static func captureFocusTarget() -> FocusTarget? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              let bundle = app.bundleIdentifier,
              let windowID = frontWindowID(of: app.processIdentifier) else {
            return nil
        }
        return FocusTarget(pid: app.processIdentifier, bundleIdentifier: bundle, windowID: windowID)
    }

    /// Saves `target`'s window as a JPEG at 60%, which keeps small text legible
    /// at a fraction of the PNG size. Verifies that `target` is still focused
    /// before capturing so a quick app switch cannot capture a different window.
    static func captureFrontWindow(of target: FocusTarget, to url: URL) async throws {
        guard CGPreflightScreenCaptureAccess() else {
            // macOS applies a Screen Recording grant when the app next starts.
            throw Failure("OSTT Dictation is not allowed to record the screen. Allow it in Setup, then quit and reopen OSTT Dictation.")
        }
        let current = await MainActor.run { captureFocusTarget() }
        guard current == target else {
            throw Failure("Window changed before the screenshot could be taken.")
        }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == target.windowID }) else {
            throw Failure("The window could not be found.")
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        configuration.width = Int(filter.contentRect.width * scale)
        configuration.height = Int(filter.contentRect.height * scale)
        configuration.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.6]) else {
            throw Failure("The screenshot could not be saved.")
        }
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// The app's frontmost normal window; the window list is in front-to-back order.
    private static func frontWindowID(of pid: pid_t) -> CGWindowID? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let window = windows.first {
            ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
        }
        return window?[kCGWindowNumber as String] as? CGWindowID
    }
}
