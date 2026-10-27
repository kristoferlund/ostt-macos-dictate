import Darwin
import Foundation

struct CommandResult {
    let status: Int32
    let stdout: String
    let stderr: String
}

/// A program run in its own process group, so stopping it also stops what it
/// started, such as the agent of a processing action.
final class Subprocess: @unchecked Sendable {
    let pid: pid_t
    private let stdoutFD: Int32
    private let stderrFD: Int32

    private init(pid: pid_t, stdoutFD: Int32, stderrFD: Int32) {
        self.pid = pid
        self.stdoutFD = stdoutFD
        self.stderrFD = stderrFD
    }

    static func launch(_ path: String, _ arguments: [String], environment: [String: String]) throws -> Subprocess {
        var out: [Int32] = [0, 0]
        var err: [Int32] = [0, 0]
        guard pipe(&out) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard pipe(&err) == 0 else {
            close(out[0]); close(out[1])
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, out[1], 1)
        posix_spawn_file_actions_adddup2(&actions, err[1], 2)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // A new process group, and no other descriptors of this app.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attributes, 0)

        let argv = ([path] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }

        var pid: pid_t = 0
        let status = posix_spawn(&pid, path, &actions, &attributes, argv, envp)
        close(out[1])
        close(err[1])
        guard status == 0 else {
            close(out[0])
            close(err[0])
            throw POSIXError(POSIXErrorCode(rawValue: status) ?? .ENOEXEC)
        }
        return Subprocess(pid: pid, stdoutFD: out[0], stderrFD: err[0])
    }

    /// Waits for it to exit. A program killed by a signal reports 128 + signal.
    func wait() async -> CommandResult {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                let output = Collected()
                let reader = Thread {
                    output.data = FileHandle(fileDescriptor: self.stdoutFD, closeOnDealloc: true).readDataToEndOfFile()
                    output.done.signal()
                }
                reader.start()
                let errors = FileHandle(fileDescriptor: self.stderrFD, closeOnDealloc: true).readDataToEndOfFile()
                output.done.wait()
                var raw: Int32 = 0
                while waitpid(self.pid, &raw, 0) == -1 && errno == EINTR {}
                let signal = raw & 0x7f
                let status = signal == 0 ? (raw >> 8) & 0xff : 128 + signal
                continuation.resume(returning: CommandResult(
                    status: status,
                    stdout: String(decoding: output.data, as: UTF8.self),
                    stderr: String(decoding: errors, as: UTF8.self)))
            }
        }
    }

    /// Stops it and everything it started.
    func terminate() {
        kill(-pid, SIGTERM)
    }

    /// Runs a program to completion, killing it after `timeout` seconds.
    static func run(_ path: String, _ arguments: [String], environment: [String: String],
                    timeout: TimeInterval) async -> CommandResult {
        let process: Subprocess
        do {
            process = try launch(path, arguments, environment: environment)
        } catch {
            return CommandResult(status: 127, stdout: "", stderr: "Could not run \(path): \(error.localizedDescription)")
        }
        let deadline = DispatchWorkItem { kill(-process.pid, SIGKILL) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        let result = await process.wait()
        deadline.cancel()
        if result.status == 128 + SIGKILL {
            let name = ([path] + arguments).map { ($0 as NSString).lastPathComponent }.prefix(3).joined(separator: " ")
            return CommandResult(status: result.status, stdout: result.stdout,
                                 stderr: "\(name) did not finish within \(Int(timeout)) seconds.")
        }
        return result
    }
}

private final class Collected: @unchecked Sendable {
    var data = Data()
    let done = DispatchSemaphore(value: 0)
}
