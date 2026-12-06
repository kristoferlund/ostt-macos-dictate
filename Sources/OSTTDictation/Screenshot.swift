import AppKit
import DictateCore
import ScreenCaptureKit

enum Screenshot {
    /// Captures the currently focused application and its frontmost visible
    /// normal window. Returns `nil` unless the screen is unlocked, the app and
    /// window are positively identified, and Accessibility (when granted)
    /// confirms keyboard focus belongs to that same app (failing closed on
    /// Spotlight/launchers, password prompts, and lock screen).
    @MainActor
    static func captureFocusTarget() -> FocusTarget? {
        if let session = CGSessionCopyCurrentDictionary() as? [String: Any],
            (session["CGSSessionScreenIsLocked"] as? Bool) == true {
            return nil
        }
        // For our own accessory app AppKit knows the actual key window and
        // responder. A system-wide AX lookup can fail for the calling process.
        if NSApp.isActive, NSApp.keyWindow?.identifier == SetupWindow.windowID {
            guard let window = SetupWindow.focusedTestEditor?.window,
                  let id = CGWindowID(exactly: window.windowNumber),
                  let bundle = Bundle.main.bundleIdentifier else { return nil }
            return FocusTarget(pid: ProcessInfo.processInfo.processIdentifier, bundleIdentifier: bundle, windowID: id)
        }
        guard let app = NSWorkspace.shared.frontmostApplication,
              let bundle = app.bundleIdentifier else {
            return nil
        }
        let pid = app.processIdentifier
        if AXIsProcessTrusted() {
            guard focusedApplicationPID() == pid else { return nil }
        }
        guard let windowID = frontWindowID(of: pid) else { return nil }
        return FocusTarget(pid: pid, bundleIdentifier: bundle, windowID: windowID)
    }

    /// Saves `target`'s window as a JPEG at 60%, which keeps small text legible
    /// at a fraction of the PNG size. Verifies that `target` is still focused
    /// before capturing and matches PID + bundle ID on the captured window.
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
        guard let window = content.windows.first(where: {
            $0.windowID == target.windowID
                && $0.owningApplication?.processID == target.pid
                && $0.owningApplication?.bundleIdentifier == target.bundleIdentifier
        }) else {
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

    private static func focusedApplicationPID() -> pid_t? {
        let systemWide = AXUIElementCreateSystemWide()
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(systemWide, kAXFocusedApplicationAttribute as CFString, &value)
        guard status == .success, let element = value, CFGetTypeID(element) == AXUIElementGetTypeID() else {
            return nil
        }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element as! AXUIElement, &pid) == .success, pid > 0 else { return nil }
        return pid
    }

    /// The app's frontmost visible normal window (skipping invisible/0x0 helper
    /// windows common in Electron/Chromium); the window list is front-to-back.
    private static func frontWindowID(of pid: pid_t) -> CGWindowID? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        for entry in windows {
            guard (entry[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (entry[kCGWindowLayer as String] as? Int) == 0,
                  let alpha = entry[kCGWindowAlpha as String] as? Double, alpha > 0,
                  let bounds = entry[kCGWindowBounds as String] as? [String: Any],
                  let width = bounds["Width"] as? Double, width > 1,
                  let height = bounds["Height"] as? Double, height > 1,
                  let number = entry[kCGWindowNumber as String] as? CGWindowID else {
                continue
            }
            return number
        }
        return nil
    }
}
