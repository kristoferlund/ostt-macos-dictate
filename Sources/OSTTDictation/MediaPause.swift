import DictateCore
import Foundation

/// Pauses the now playing app (Music, Spotify, a browser…) while you record and
/// plays it again when you stop or cancel, like the Omarchy plugin does with
/// MPRIS players. Only what it paused is played again.
///
/// macOS has no public API for this. MediaRemote, which has one, only answers
/// entitled processes since macOS 15.4, so the bundled mediaremote-adapter
/// framework is loaded into /usr/bin/perl, which is entitled. If a later macOS
/// closes that path, pausing silently stops working and dictation is unaffected.
@MainActor
final class MediaPause {
    private var paused = false
    /// Pause and play run one after another, so a quick stop waits for its pause.
    private var pending: Task<Void, Never>?

    private static let adapter: (script: String, framework: String)? = {
        let contents = Bundle.main.bundleURL.appendingPathComponent("Contents")
        let script = contents.appendingPathComponent("Resources/mediaremote-adapter.pl").path
        let framework = contents.appendingPathComponent("Frameworks/MediaRemoteAdapter.framework").path
        guard FileManager.default.fileExists(atPath: script), FileManager.default.fileExists(atPath: framework)
        else { return nil }
        return (script, framework)
    }()

    func pause() {
        guard let adapter = Self.adapter else { return }
        let previous = pending
        pending = Task {
            await previous?.value
            let state = await Self.run(adapter, ["get"])
            guard state.status == 0, NowPlaying.isPlaying(state.stdout) else { return }
            let sent = await Self.run(adapter, ["send", String(NowPlaying.pause)])
            if sent.status == 0 { self.paused = true }
        }
    }

    func resume() {
        guard let adapter = Self.adapter else { return }
        let previous = pending
        pending = Task {
            await previous?.value
            guard self.paused else { return }
            self.paused = false
            _ = await Self.run(adapter, ["send", String(NowPlaying.play)])
        }
    }

    private static func run(_ adapter: (script: String, framework: String), _ command: [String]) async -> CommandResult {
        await Subprocess.run("/usr/bin/perl", [adapter.script, adapter.framework] + command,
                             environment: ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory()], timeout: 3)
    }
}
