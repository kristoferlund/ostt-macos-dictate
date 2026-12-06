import AppKit
import DictateCore

/// Only this app's dedicated window is configured to close; existing Terminal
/// windows and the user's default Terminal settings are never closed or changed.
@MainActor
struct TerminalSetupSession {
    let directory: URL
    let completion: URL

    var status: Int? {
        guard let text = try? String(contentsOf: completion, encoding: .utf8) else { return nil }
        return Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func open(arguments: [String]) async throws -> TerminalSetupSession {
        let client = OsttClient.shared
        await client.prepare()
        guard let executable = client.executable else { throw OsttMissing() }
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            throw Failure("Terminal could not be found. Open Terminal from Applications > Utilities, then try again.")
        }
        let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: true)
            .appendingPathComponent("OSTT Dictation/Model Picker/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        do {
            // A pending Terminal request must never read a script overwritten by a
            // later model/auth launch. Each request owns immutable launcher files.
            let script = directory.appendingPathComponent("choose-model.command")
            let profile = directory.appendingPathComponent("OSTT Dictation.terminal")
            let completion = directory.appendingPathComponent("completion-\(UUID().uuidString)")
            try TerminalSetup.script(executable: executable, arguments: arguments,
                                     environment: client.environment, completion: completion)
                .write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)

            var settings = TerminalSetup.profile(script: script, title: arguments.first == "auth"
                ? "OSTT Dictation — Add a Cloud Provider" : "OSTT Dictation — Choose a Model")
            settings["Font"] = try NSKeyedArchiver.archivedData(
                withRootObject: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular), requiringSecureCoding: false)
            for (name, color) in [
                ("BackgroundColor", NSColor(calibratedWhite: 0.08, alpha: 1)),
                ("TextColor", NSColor(calibratedWhite: 0.94, alpha: 1)),
                ("TextBoldColor", NSColor.white),
                ("CursorColor", NSColor.white),
            ] {
                settings[name] = try NSKeyedArchiver.archivedData(withRootObject: color, requiringSecureCoding: false)
            }
            let data = try PropertyListSerialization.data(fromPropertyList: settings, format: .xml, options: 0)
            try data.write(to: profile, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: profile.path)
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                NSWorkspace.shared.open([profile], withApplicationAt: terminal, configuration: configuration) { _, error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
            }
            return TerminalSetupSession(directory: directory, completion: completion)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    func removeReceipt() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Removes leftover picker directories from previous runs older than 6 hours.
    static func cleanupStaleSessions() {
        guard let root = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: false)
            .appendingPathComponent("OSTT Dictation/Model Picker", isDirectory: true),
              let entries = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [.contentModificationDateKey]
              ) else { return }
        let cutoff = Date().addingTimeInterval(-6 * 3600)
        for entry in entries {
            let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, modified < cutoff {
                try? FileManager.default.removeItem(at: entry)
            }
        }
    }
}
