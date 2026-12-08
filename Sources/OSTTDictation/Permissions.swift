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
        case .accessibility: return "Accessibility"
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
        switch self {
        case .microphone:
            return AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined ? "Allow…" : "Open Settings…"
        case .accessibility, .screenRecording:
            return Self.prompted.contains(self) ? "Open Settings…" : "Allow…"
        }
    }

    var guidance: String {
        switch self {
        case .microphone:
            return AVCaptureDevice.authorizationStatus(for: .audio) == .denied
                ? "Microphone access is off. Open Settings and turn on OSTT Dictation."
                : purpose
        case .accessibility:
            return "To use the dictation key and paste text. In Privacy & Security, turn on OSTT Dictation; macOS may ask for your Mac password or Touch ID."
        case .screenRecording: return purpose
        }
    }

    var granted: Bool {
        switch self {
        case .microphone: return AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        case .accessibility: return AXIsProcessTrusted()
        case .screenRecording: return CGPreflightScreenCaptureAccess()
        }
    }

    @MainActor private static var prompted: Set<Permission> = []

    /// Asks macOS: the first time, its own prompt, which also lists the app in
    /// System Settings and offers to open it; after that, the settings pane.
    @MainActor
    func request() {
        switch self {
        case .microphone:
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { _ in }
                return
            }
        case .accessibility:
            if Self.prompted.insert(self).inserted {
                let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(options)
                return
            }
        case .screenRecording:
            if Self.prompted.insert(self).inserted {
                _ = CGRequestScreenCaptureAccess()
                return
            }
        }
        openSettings()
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
