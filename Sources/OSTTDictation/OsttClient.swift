import DictateCore
import Foundation

/// Runs the bundled CLI. The login shell's PATH is still used for optional agents.
@MainActor
final class OsttClient {
    static let shared = OsttClient()

    private(set) var environment = ProcessInfo.processInfo.environment
    private(set) var executable: String?
    private var prepared = false

    private let helperDirectory: String? = Bundle.main.bundleURL.pathExtension == "app"
        ? Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers").path : nil

    var isBundled: Bool { helperDirectory != nil }

    /// Reads the login shell's PATH once, with bundled tools first.
    func prepare() async {
        if !prepared {
            prepared = true
            environment["PATH"] = await Self.loginPath(environment)
            if let helperDirectory {
                environment["PATH"] = helperDirectory + ":" + (environment["PATH"] ?? "")
            }
        }
        locate()
    }

    /// A damaged app must not silently use a different engine from Homebrew.
    func locate() {
        executable = Runtime.executable(helperDirectory: helperDirectory, path: environment["PATH"] ?? "")
    }

    func run(_ arguments: [String], timeout: TimeInterval = 10, configHome: String? = nil) async -> CommandResult {
        guard let executable else {
            return CommandResult(status: 127, stdout: "", stderr: "Error: OSTT is not installed.")
        }
        var environment = environment
        if let configHome { environment["XDG_CONFIG_HOME"] = configHome }
        return await Subprocess.run(executable, arguments, environment: environment, timeout: timeout)
    }

    func launch(_ arguments: [String]) throws -> Subprocess {
        guard let executable else { throw OsttMissing() }
        return try Subprocess.launch(executable, arguments, environment: environment)
    }

    func version() async -> Version? {
        let result = await run(["--version"], timeout: 5)
        return result.status == 0 ? Version(result.stdout) : nil
    }

    func currentModel() async throws -> String? {
        let result = await run(["model", "current"], timeout: 5)
        guard result.status == 0 else {
            throw Failure(osttErrorMessage(result.stderr, fallback: "Could not read the transcription model."))
        }
        return selectedModelID(result.stdout)
    }

    func actions() async throws -> [ProcessAction] {
        let result = await run(["process", "list", "--format", "json"], timeout: 5)
        guard result.status == 0 else {
            throw Failure(osttErrorMessage(result.stderr, fallback: "Could not list OSTT's processing actions."))
        }
        return try JSONDecoder().decode([ProcessAction].self, from: Data(result.stdout.utf8))
    }

    func agents() async throws -> [Agent] {
        let result = await run(["agent", "list", "--format", "json"], timeout: 10)
        guard result.status == 0 else {
            throw Failure(osttErrorMessage(result.stderr, fallback: "OSTT could not list its agents."))
        }
        return try JSONDecoder().decode([Agent].self, from: Data(result.stdout.utf8))
    }

    /// The models OSTT lists for an agent; empty for one it cannot list.
    func models(_ agent: String) async throws -> [String] {
        // Longer than OSTT gives the agent, so its own error comes through.
        let result = await run(["agent", "models", agent], timeout: 20)
        guard result.status == 0 else {
            throw Failure(osttErrorMessage(result.stderr, fallback: "OSTT could not list the agent's models."))
        }
        return result.stdout.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    /// The login shell's PATH, with the usual install locations added, as an
    /// interactive login shell is where version managers set it up.
    private static func loginPath(_ environment: [String: String]) async -> String {
        let home = NSHomeDirectory()
        var directories: [String] = []
        let shell = environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        let marker = "__OSTT_DICTATE_PATH__"
        let result = await Subprocess.run(shell, ["-ilc", "printf '\(marker)%s\(marker)' \"$PATH\""],
                                          environment: environment, timeout: 5)
        let parts = result.stdout.components(separatedBy: marker)
        if parts.count >= 3 {
            directories += parts[1].split(separator: ":").map(String.init)
        }
        directories += (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        directories += ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "\(home)/.cargo/bin",
                        "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        var seen = Set<String>()
        return directories.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ":")
    }
}

struct OsttMissing: LocalizedError {
    var errorDescription: String? { "OSTT is not installed." }
}

struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
