import Darwin
import Foundation

struct CommandResult: Sendable {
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

    /// Synchronously waits up to `timeout` seconds for exit, closing pipes and
    /// force-killing on timeout. Used for bounded teardown during app quit.
    func waitSync(timeout: TimeInterval) {
        Darwin.close(stdoutFD)
        Darwin.close(stderrFD)
        let deadline = Date().addingTimeInterval(timeout)
        var raw: Int32 = 0
        while Date() < deadline {
            let waited = waitpid(pid, &raw, WNOHANG)
            if waited == pid || waited == -1 { return }
            Thread.sleep(forTimeInterval: 0.05)
        }
        kill(-pid, SIGKILL)
        while waitpid(pid, &raw, 0) == -1 && errno == EINTR {}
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

/// A full-duplex subprocess for streaming audio on stdin and receiving
/// newline-delimited JSONL events on stdout in real time.
final class StreamingSubprocess: @unchecked Sendable {
    let pid: pid_t
    private let stdinLock = NSLock()
    private var stdinFD: Int32
    private let stdoutFD: Int32
    private let stderrFD: Int32

    private init(pid: pid_t, stdinFD: Int32, stdoutFD: Int32, stderrFD: Int32) {
        self.pid = pid
        self.stdinFD = stdinFD
        self.stdoutFD = stdoutFD
        self.stderrFD = stderrFD
    }

    deinit {
        closeStdin()
    }

    static func launch(_ path: String, _ arguments: [String], environment: [String: String]) throws -> StreamingSubprocess {
        var inp: [Int32] = [0, 0]
        var out: [Int32] = [0, 0]
        var err: [Int32] = [0, 0]
        guard pipe(&inp) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard pipe(&out) == 0 else {
            close(inp[0]); close(inp[1])
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard pipe(&err) == 0 else {
            close(inp[0]); close(inp[1])
            close(out[0]); close(out[1])
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        // Prevent SIGPIPE from terminating the app if ostt exits while audio is still streaming.
        _ = fcntl(inp[1], F_SETNOSIGPIPE, 1)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, inp[0], 0)
        posix_spawn_file_actions_adddup2(&actions, out[1], 1)
        posix_spawn_file_actions_adddup2(&actions, err[1], 2)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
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
        close(inp[0])
        close(out[1])
        close(err[1])
        guard status == 0 else {
            close(inp[1])
            close(out[0])
            close(err[0])
            throw POSIXError(POSIXErrorCode(rawValue: status) ?? .ENOEXEC)
        }
        return StreamingSubprocess(pid: pid, stdinFD: inp[1], stdoutFD: out[0], stderrFD: err[0])
    }

    /// Writes raw PCM bytes to stdin. Returns `false` if the pipe is closed or broken.
    @discardableResult
    func writeStdin(_ data: Data) -> Bool {
        guard !data.isEmpty else { return true }
        stdinLock.lock()
        defer { stdinLock.unlock() }
        guard stdinFD >= 0 else { return false }
        return data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return true }
            var written = 0
            while written < rawBuffer.count {
                let n = Darwin.write(stdinFD, base.advanced(by: written), rawBuffer.count - written)
                if n > 0 {
                    written += n
                } else if n == -1 && errno == EINTR {
                    continue
                } else {
                    Darwin.close(stdinFD)
                    stdinFD = -1
                    return false
                }
            }
            return true
        }
    }

    /// Signals EOF on stdin so `ostt transcribe - --stream` finalizes the transcript.
    func closeStdin() {
        stdinLock.lock()
        let fd = stdinFD
        stdinFD = -1
        stdinLock.unlock()
        if fd >= 0 { Darwin.close(fd) }
    }

    /// Streams newline-delimited stdout lines to `onLine` as they arrive and
    /// returns the exit status and collected stderr once the process exits.
    func wait(onLine: @escaping @Sendable (String) -> Void) async -> CommandResult {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                let done = DispatchSemaphore(value: 0)
                let reader = Thread {
                    Self.readLines(fd: self.stdoutFD, onLine: onLine)
                    Darwin.close(self.stdoutFD)
                    done.signal()
                }
                reader.start()
                let errors = FileHandle(fileDescriptor: self.stderrFD, closeOnDealloc: true).readDataToEndOfFile()
                done.wait()
                self.closeStdin()
                var raw: Int32 = 0
                while waitpid(self.pid, &raw, 0) == -1 && errno == EINTR {}
                let signal = raw & 0x7f
                let status = signal == 0 ? (raw >> 8) & 0xff : 128 + signal
                continuation.resume(returning: CommandResult(
                    status: status,
                    stdout: "",
                    stderr: String(decoding: errors, as: UTF8.self)))
            }
        }
    }

    /// Stops the process group immediately.
    func terminate() {
        closeStdin()
        kill(-pid, SIGTERM)
    }

    private static func readLines(fd: Int32, onLine: @Sendable (String) -> Void) {
        var pending = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n > 0 {
                pending.append(contentsOf: chunk[0..<n])
                while let newline = pending.firstIndex(of: 0x0A) {
                    let lineData = pending[pending.startIndex..<newline]
                    let line = String(decoding: lineData, as: UTF8.self)
                    pending.removeSubrange(pending.startIndex...newline)
                    onLine(line)
                }
            } else if n == -1 && errno == EINTR {
                continue
            } else {
                break
            }
        }
        if !pending.isEmpty {
            onLine(String(decoding: pending, as: UTF8.self))
        }
    }
}

private final class Collected: @unchecked Sendable {
    var data = Data()
    let done = DispatchSemaphore(value: 0)
}
