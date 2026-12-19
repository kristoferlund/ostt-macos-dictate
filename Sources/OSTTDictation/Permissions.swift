import AppKit
import AVFoundation
import UserNotifications

/// The macOS permissions dictation needs, and where System Settings grants them.
enum Permission: CaseIterable, Identifiable {
    case microphone, accessibility, screenRecording

    var id: Self { self }

    var title: String {
        switch self {
        case .microphone: return "Microphone"
        case .accessibility:
            if #available(macOS 27.3, *) { return "System & App Protection Override" }
            if #available(macOS 27, *) { return "Device Control and Data Access" }
            return "Accessibility"
        case .screenRecording: return "Screen Recording"
        }
    }

    var purpose: String {
        switch self {
        case .microphone: return "To hear you."
        case .accessibility: return "To notice the hold-to-talk key and paste into the focused app."
        case .screenRecording: return "To send a screenshot of the window in the apps you choose."
        }
    }

    var required: Bool { self != .screenRecording }

    @MainActor var actionTitle: String {
        shouldPrompt ? "Allow…" : "Open Settings…"
    }

    @MainActor private var shouldPrompt: Bool {
        switch self {
        case .microphone:
            return AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined
        case .accessibility:
            // From 27.3, users add the app in Settings. The AX prompt can silently do nothing.
            if #available(macOS 27.3, *) { return false }
            return !Self.prompted.contains(self)
        case .screenRecording:
            return !Self.prompted.contains(self)
        }
    }

    func guidance(for access: Access) -> String {
        if access == .granted { return purpose }
        switch self {
        case .microphone:
            return AVCaptureDevice.authorizationStatus(for: .audio) == .denied
                ? "Microphone access is off. Open Settings and turn on OSTT Dictation."
                : purpose
        case .accessibility:
            if #available(macOS 27.3, *) {
                if access == .limited {
                    return "Only selected apps are allowed. Hold-to-talk and automatic pasting use system-wide keyboard events. Use the Start/stop shortcut and paste with ⌘V instead."
                }
                return "For hold-to-talk and pasting, use + to add OSTT Dictation from Applications. Still unchecked after restarting? Remove its old entry with − and add it again."
            }
            return "To use the dictation key and paste text. In Privacy & Security, turn on OSTT Dictation; macOS may ask for your Mac password or Touch ID."
        case .screenRecording: return purpose
        }
    }

    enum Access { case missing, limited, granted }

    // The release SDK predates these public AX constants. Resolve them on
    // the running Mac so older versions don't need to link against them.
    private static let allAppsOptions: CFDictionary? = {
        guard #available(macOS 27.3, *),
              let services = CFBundleGetBundleWithIdentifier("com.apple.ApplicationServices" as CFString),
              let key = CFBundleGetDataPointerForName(services, "kAXTrustedCheckOptionTargetBundleIdentifier" as CFString),
              let target = CFBundleGetDataPointerForName(services, "kAXTrustedCheckTargetAllApplications" as CFString)
        else { return nil }
        return [key.load(as: CFString.self) as String: target.load(as: CFString.self)] as CFDictionary
    }()

    var granted: Bool { access == .granted }

    var access: Access {
        switch self {
        case .microphone:
            return AVCaptureDevice.authorizationStatus(for: .audio) == .authorized ? .granted : .missing
        case .accessibility:
            if let allApps = Self.allAppsOptions {
                // A generic check can succeed for just one app. Our keyboard events are global.
                if AXIsProcessTrustedWithOptions(allApps) { return .granted }
                return AXIsProcessTrusted() ? .limited : .missing
            }
            return AXIsProcessTrusted() ? .granted : .missing
        case .screenRecording:
            return CGPreflightScreenCaptureAccess() ? .granted : .missing
        }
    }

    @MainActor private static var prompted: Set<Permission> = []

    @MainActor
    func request() {
        guard shouldPrompt else {
            openSettings()
            return
        }
        Self.prompted.insert(self)
        switch self {
        case .microphone:
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
        case .accessibility:
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        case .screenRecording:
            _ = CGRequestScreenCaptureAccess()
        }
    }

    @MainActor
    func openSettings() {
        let pane: String
        switch self {
        case .microphone: pane = "Privacy_Microphone"
        case .accessibility: pane = "Privacy_Accessibility"
        case .screenRecording: pane = "Privacy_ScreenCapture"
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}

enum Notifier {
    static func send(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        let center = UNUserNotificationCenter.current()
        // Notifications are optional: don't add a third permission prompt to
        // first launch before the user has even tried dictation.
        center.getNotificationSettings { settings in
            if settings.authorizationStatus == .notDetermined {
                center.requestAuthorization(options: [.alert, .sound]) { allowed, _ in
                    if allowed { center.add(request) }
                }
            } else {
                center.add(request)
            }
        }
    }
}
