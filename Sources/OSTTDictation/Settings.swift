import DictateCore
import Foundation
import ServiceManagement

/// The app's settings, kept in its user defaults
/// (`defaults read io.github.kristoferlund.ostt-dictate`).
@MainActor
final class Settings: ObservableObject {
    private let defaults = UserDefaults.standard

    /// Apps by bundle identifier. Apps not listed get plain transcription.
    @Published var apps: [String: AppSetting] {
        didSet { save(apps, "apps") }
    }

    @Published var holdKey: HoldKey {
        didSet { defaults.set(holdKey.rawValue, forKey: "holdKey") }
    }

    /// A tap of the hold key starts dictation and the next tap stops it;
    /// holding still records until release. Off: hold only.
    @Published var tapToggles: Bool {
        didSet { defaults.set(tapToggles, forKey: "tapToggles") }
    }

    @Published var toggleShortcut: Shortcut? {
        didSet { save(toggleShortcut, "toggleShortcut") }
    }

    @Published var shortcutRegistered = false
    @Published var automaticPaste: Bool {
        didSet { defaults.set(automaticPaste, forKey: "automaticPaste") }
    }

    var canPaste: Bool { automaticPaste && Permission.accessibility.granted }
    var activeHoldKey: HoldKey { canPaste ? holdKey : .off }
    var hasTrigger: Bool { shortcutRegistered || activeHoldKey != .off }

    /// Whether streaming models type committed words live into the focused
    /// window as you speak (paused on window switch, catches up on return).
    @Published var liveTyping: Bool {
        didSet { defaults.set(liveTyping, forKey: "liveTyping") }
    }

    /// Whether music and videos that are playing pause while you record.
    @Published var pauseMedia: Bool {
        didSet { defaults.set(pauseMedia, forKey: "pauseMedia") }
    }

    /// The setup window has been shown once; afterwards it opens only while
    /// something dictation needs is missing.
    var setupSeen: Bool {
        get { defaults.bool(forKey: "setupSeen") }
        set { defaults.set(newValue, forKey: "setupSeen") }
    }

    init() {
        apps = Self.load([String: AppSetting].self, "apps", defaults) ?? [:]
        let controls = DictationControls(
            setupSeen: defaults.bool(forKey: "setupSeen"), fullAccess: Permission.accessibility.granted,
            automaticPaste: defaults.object(forKey: "automaticPaste") as? Bool,
            shortcut: Self.load(Shortcut.self, "toggleShortcut", defaults),
            holdKey: defaults.string(forKey: "holdKey").flatMap(HoldKey.init(rawValue:))
        )
        holdKey = controls.holdKey
        toggleShortcut = controls.shortcut
        automaticPaste = controls.automaticPaste
        tapToggles = defaults.bool(forKey: "tapToggles")
        // Off unless turned on: typing goes to whichever window has focus.
        // A choice made before this default changed is kept.
        liveTyping = defaults.object(forKey: "liveTyping") as? Bool ?? false
        pauseMedia = defaults.object(forKey: "pauseMedia") as? Bool ?? true
        // Initial assignments don't run didSet. Save the one-time migration.
        defaults.set(automaticPaste, forKey: "automaticPaste")
        defaults.set(holdKey.rawValue, forKey: "holdKey")
        save(toggleShortcut, "toggleShortcut")
    }

    var openAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                Notifier.send("Open at login was not changed", error.localizedDescription)
            }
        }
    }

    private func save<T: Encodable>(_ value: T?, _ key: String) {
        if let value, let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    private static func load<T: Decodable>(_ type: T.Type, _ key: String, _ defaults: UserDefaults) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
}
