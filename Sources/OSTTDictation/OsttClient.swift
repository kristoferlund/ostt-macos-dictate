import DictateCore
import Foundation

/// Runs the user's installed CLI, including when launched from Finder.
@MainActor
final class OsttClient {
    static let shared = OsttClient()

    private(set) var environment = ProcessInfo.processInfo.environment
    private(set) var executable: String?
    private var loginPathTask: Task<String, Never>?
    private var cachedCapabilitiesFor: String?
    private var cachedModificationDate: Date?
    private var cachedSupportsStreaming = false
    private var cachedSupportsJsonTranscribe = false

    // Serialized, coalesced daemon sync state (never cancels an in-flight start).
    private var daemonStartedByApp = false
    private var daemonStartInFlight = false
    private var daemonSyncRunning = false
    private var pendingDaemonModel: CurrentModel??
    private var lastSyncedDaemonModel: CurrentModel??

    /// Read the login PATH once, but look for the CLI on every setup refresh.
    func prepare() async {
        if loginPathTask == nil {
            loginPathTask = Task { [environment] in await Self.loginPath(environment) }
        }
        environment["PATH"] = await loginPathTask?.value
        locate()
    }

    func locate() {
        let previous = executable
        executable = Runtime.executable(home: NSHomeDirectory(), path: environment["PATH"] ?? "")
        if executable != previous {
            cachedCapabilitiesFor = nil
            cachedSupportsStreaming = false
            cachedSupportsJsonTranscribe = false
        }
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

    func launchStreaming(_ arguments: [String]) throws -> StreamingSubprocess {
        guard let executable else { throw OsttMissing() }
        return try StreamingSubprocess.launch(executable, arguments, environment: environment)
    }

    func version() async -> Version? {
        let result = await run(["--version"], timeout: 5)
        return result.status == 0 ? Version(result.stdout) : nil
    }

    /// Queries the currently selected model, preferring `ostt model current --format json`
    /// so we also learn whether it is local and supports streaming in one call,
    /// with fallback to plain `ostt model current` for older OSTT releases (0.0.35).
    func currentModelInfo() async throws -> CurrentModel? {
        let jsonResult = await run(["model", "current", "--format", "json"], timeout: 5)
        if jsonResult.status == 0 {
            return CurrentModel.parse(jsonResult.stdout)
        }
        if jsonResult.status == 2 {
            let legacy = await run(["model", "current"], timeout: 5)
            guard legacy.status == 0 else {
                throw Failure(osttNotificationMessage(legacy.stderr, fallback: "Could not read the transcription model."))
            }
            return CurrentModel.fromLegacyOutput(legacy.stdout)
        }
        let parsed = parseOsttError(jsonResult.stderr, fallback: "Could not read the transcription model.")
        if parsed.kind == .noModelSelected {
            return nil
        }
        throw Failure(notificationSafeError(parsed.fullMessage, fallback: "Could not read the transcription model."))
    }

    func currentModel() async throws -> String? {
        try await currentModelInfo()?.model
    }

    /// Probes `ostt transcribe --help` once per executable to detect `--stream`
    /// and `--format` support while remaining compatible with OSTT 0.0.35.
    /// Transient probe failures are not cached.
    func transcribeCapabilities() async -> (streaming: Bool, json: Bool) {
        guard let executable else { return (false, false) }
        // Homebrew and the installer can replace the CLI while the menu-bar
        // app is running. Re-probe when that happens, even at the same path.
        let binary = URL(fileURLWithPath: executable).resolvingSymlinksInPath()
        let modified = try? binary.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if cachedCapabilitiesFor == executable, let modified, modified == cachedModificationDate {
            return (cachedSupportsStreaming, cachedSupportsJsonTranscribe)
        }
        let help = await run(["transcribe", "--help"], timeout: 3)
        guard help.status == 0 else { return (false, false) }
        let supportsStream = help.stdout.contains("--stream")
        let supportsJson = help.stdout.contains("--format")
        cachedCapabilitiesFor = executable
        cachedModificationDate = modified
        cachedSupportsStreaming = supportsStream
        cachedSupportsJsonTranscribe = supportsJson
        return (supportsStream, supportsJson)
    }

    func actions() async throws -> [ProcessAction] {
        let result = await run(["process", "list", "--format", "json"], timeout: 5)
        guard result.status == 0 else {
            throw Failure(osttNotificationMessage(result.stderr, fallback: "Could not list OSTT's processing actions."))
        }
        return try JSONDecoder().decode([ProcessAction].self, from: Data(result.stdout.utf8))
    }

    func agents() async throws -> [Agent] {
        let result = await run(["agent", "list", "--format", "json"], timeout: 10)
        guard result.status == 0 else {
            throw Failure(osttNotificationMessage(result.stderr, fallback: "OSTT could not list its agents."))
        }
        return try JSONDecoder().decode([Agent].self, from: Data(result.stdout.utf8))
    }

    /// The models OSTT lists for an agent; empty for one it cannot list.
    func models(_ agent: String) async throws -> [String] {
        // Longer than OSTT gives the agent, so its own error comes through.
        let result = await run(["agent", "models", "--", agent], timeout: 20)
        guard result.status == 0 else {
            throw Failure(osttNotificationMessage(result.stderr, fallback: "OSTT could not list the agent's models."))
        }
        return result.stdout.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    /// Keeps the local model daemon warm when a local model is selected and no
    /// user-installed launchd service is managing it, so streaming and local
    /// dictation start in < 1 ms instead of reloading model weights per press.
    /// Coalesces rapid calls (e.g. Setup polling) without cancelling in-flight starts.
    func syncDaemon(for model: CurrentModel?) {
        if let lastSynced = lastSyncedDaemonModel, lastSynced == model, !daemonSyncRunning {
            return
        }
        pendingDaemonModel = .some(model)
        guard !daemonSyncRunning else { return }
        daemonSyncRunning = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.daemonSyncRunning = false }
            while let desired = self.pendingDaemonModel {
                self.pendingDaemonModel = nil
                await self.applyDaemonSync(for: desired)
            }
        }
    }

    private func applyDaemonSync(for model: CurrentModel?) async {
        let statusResult = await run(["daemon", "status"], timeout: 5)
        guard statusResult.status == 0 else { return }
        let status = DaemonStatus.parse(statusResult.stdout)
        if status.serviceInstalled {
            // Respect the user's own launchd service; `ostt model` reloads it.
            daemonStartedByApp = false
            lastSyncedDaemonModel = .some(model)
            return
        }
        if let model, model.local {
            if !status.running || (daemonStartedByApp && status.mismatch) {
                daemonStartInFlight = true
                let started = await run(["daemon", "start"], timeout: 25)
                daemonStartInFlight = false
                if started.status == 0 {
                    daemonStartedByApp = true
                    lastSyncedDaemonModel = .some(model)
                }
            } else {
                lastSyncedDaemonModel = .some(model)
            }
        } else {
            if daemonStartedByApp {
                _ = await run(["daemon", "stop"], timeout: 5)
                daemonStartedByApp = false
            }
            lastSyncedDaemonModel = .some(model)
        }
    }

    /// Stops a daemon started (or being started) by this app on quit so removing
    /// the app leaves no background processes or orphaned LaunchAgents behind.
    func stopManagedDaemonSync() {
        pendingDaemonModel = nil
        guard daemonStartedByApp || daemonStartInFlight, let executable else { return }
        daemonStartedByApp = false
        daemonStartInFlight = false
        // Do not stop if the user installed their own launchd service since last check.
        let launchAgent = NSHomeDirectory() + "/Library/LaunchAgents/com.ostt.daemon.plist"
        guard !FileManager.default.fileExists(atPath: launchAgent) else { return }
        Subprocess.runSyncQuiet(executable, ["daemon", "stop"], environment: environment, timeout: 2.0)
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
