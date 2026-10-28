import DictateCore
import Foundation

/// Writes the Ghostwriter and Text cleanup actions to ostt.toml.
@MainActor
enum ContextSetup {
    static var config: URL {
        let configHome = OsttClient.shared.environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : $0 }
            ?? NSHomeDirectory() + "/.config"
        return URL(fileURLWithPath: configHome).appendingPathComponent("ostt/ostt.toml")
    }

    /// Adds the actions `ids` for the agent and model, or replaces the ones
    /// the setup wrote before.
    static func write(_ ids: [String], agent: String, model: String, binary: String) async throws {
        guard ActionTemplate.isValidModel(model) else { throw Failure("That is not a valid model name.") }
        let client = OsttClient.shared
        let config = config
        guard let text = try? String(contentsOf: config, encoding: .utf8) else {
            throw Failure("Could not read \(config.path). Choose a transcription model first, which creates it.")
        }
        let result = ActionTemplate.applying(ids, to: text, tool: agent, model: model, binary: binary)

        // Let OSTT load the result from a copy before replacing the real file,
        // so a config this cannot extend is left untouched.
        let candidate = FileManager.default.temporaryDirectory
            .appendingPathComponent("ostt-dictate-config-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: candidate) }
        try FileManager.default.createDirectory(at: candidate.appendingPathComponent("ostt"),
                                                withIntermediateDirectories: true)
        try result.write(to: candidate.appendingPathComponent("ostt/ostt.toml"), atomically: true, encoding: .utf8)
        let check = await client.run(["process", "list", "--format", "json"], timeout: 10, configHome: candidate.path)
        let added = (try? JSONDecoder().decode([ProcessAction].self, from: Data(check.stdout.utf8)))?.map(\.id) ?? []
        guard check.status == 0, ids.allSatisfy(added.contains) else {
            throw Failure("Could not write the actions to \(config.path), so it was left unchanged. If it still uses [[process.actions]], move those actions to [process.actions.<id>] tables and try again.")
        }

        // Replace the file the config resolves to in one rename, so it is
        // never half written and a symlinked config (dotfiles) stays a symlink.
        let target = config.resolvingSymlinksInPath()
        let temporary = target.appendingPathExtension("new")
        try result.write(to: temporary, atomically: false, encoding: .utf8)
        if let mode = try? FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] {
            try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: temporary.path)
        }
        guard rename(temporary.path, target.path) == 0 else {
            try? FileManager.default.removeItem(at: temporary)
            throw Failure("Could not write \(target.path).")
        }
    }
}
