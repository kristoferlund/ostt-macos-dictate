import DictateCore
import Foundation

/// Adds the Ghostwriter and Text cleanup actions to OSTT, which keeps them in
/// its own config.
@MainActor
enum ContextSetup {
    struct Outdated: LocalizedError {
        var errorDescription: String? { "Text actions need OSTT 0.0.41 or later. Update OSTT, then try again." }
    }

    /// The action `id`, if it is as the setup wrote it.
    static func written(_ id: String) async throws -> ActionTemplate.Written? {
        let result = await OsttClient.shared.run(["process", "show", id], timeout: 5)
        if isOutdated(result) { throw Outdated() }
        return result.status == 0 ? ActionTemplate.written(id, definition: result.stdout) : nil
    }

    /// Adds the action `id` for the agent and model, or with `replace` changes
    /// the one there is.
    static func write(_ id: String, agent: String, model: String, binary: String, replace: Bool) async throws {
        guard ActionTemplate.isValidModel(model),
              let action = ActionTemplate.fill(id, tool: agent, model: model, binary: binary) else {
            throw Failure("That is not a valid model name.")
        }
        let arguments = ["process", "add", id] + (replace ? ["--replace"] : [])
        let result = await OsttClient.shared.run(arguments, input: Data(action.utf8))
        if isOutdated(result) { throw Outdated() }
        guard result.status == 0 else {
            throw Failure(osttErrorMessage(result.stderr, fallback: "OSTT could not add the '\(id)' action."))
        }
    }

    /// OSTT before 0.0.41 takes `add` and `show` for the name of an action.
    private static func isOutdated(_ result: CommandResult) -> Bool {
        result.status != 0 && result.stderr.contains("Invalid process arguments")
    }
}
