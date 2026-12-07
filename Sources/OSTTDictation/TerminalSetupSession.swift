import AppKit
import DictateCore

/// Open an executable .command document in Terminal, using its normal profile.
@MainActor
struct TerminalSetupSession {
    enum Action { case install, model }

    let action: Action
    let directory: URL
    let completion: URL

    var status: Int? {
        guard let text = try? String(contentsOf: completion, encoding: .utf8) else { return nil }
        return Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func open(_ action: Action) async throws -> TerminalSetupSession {
        let client = OsttClient.shared
        await client.prepare()
        let executable: String
        let arguments: [String]
        switch action {
        case .install:
            executable = "/bin/bash"
            arguments = ["-o", "pipefail", "-c", TerminalSetup.installCommand]
        case .model:
            guard let ostt = client.executable else { throw OsttMissing() }
            executable = ostt
            arguments = ["model"]
        }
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
            // later launch. Each request owns immutable launcher files.
            let script = directory.appendingPathComponent(action == .install ? "install-ostt.command" : "choose-model.command")
            let completion = directory.appendingPathComponent("completion-\(UUID().uuidString)")
            // Let the installer see the real shell PATH so its PATH setup works.
            try TerminalSetup.script(executable: executable, arguments: arguments,
                                     environment: action == .install ? nil : client.environment, completion: completion)
                .write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)

            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                NSWorkspace.shared.open([script], withApplicationAt: terminal, configuration: configuration) { _, error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
            }
            return TerminalSetupSession(action: action, directory: directory, completion: completion)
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
