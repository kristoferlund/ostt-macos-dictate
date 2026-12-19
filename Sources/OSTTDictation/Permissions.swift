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

    var guidance: String {
        switch self {
        case .microphone:
            return AVCaptureDevice.authorizationStatus(for: .audio) == .denied
                ? "Microphone access is off. Open Settings and turn on OSTT Dictation."
                : purpose
        case .accessibility:
            if #available(macOS 27.3, *) {
                return "For hold-to-talk and pasting. In Settings, click + to add OSTT Dictation from Applications. If it’s already listed, quit and reopen OSTT Dictation."
            }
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
