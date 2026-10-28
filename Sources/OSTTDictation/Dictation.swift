import AppKit
import DictateCore

/// One dictation at a time: record, transcribe with OSTT (through the app's
/// processing action, if it has one), paste.
@MainActor
final class Dictation: ObservableObject {
    enum Phase: Equatable {
        case idle, recording, transcribing
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    /// Input levels from 0 to 1, oldest first.
    @Published private(set) var levels: [Float] = []
    static let meterBars = 22

    var onPhaseChange: ((Phase) -> Void)?
    var needsSetup: (() -> Void)?

    private let settings: Settings
    private lazy var pill = Pill(dictation: self)
    private var recorder: Recorder?
    private var worker: Subprocess?
    /// The action and screenshot for this dictation, decided while recording.
    private var plan: Task<Plan?, Never>?
    /// Changes with every dictation, so work for a cancelled one is dropped.
    private var session = UUID()

    private struct Plan {
        var action: String?
        var attachment: URL?
    }

    private let directory: URL
    private var audio: URL { directory.appendingPathComponent("recording.wav") }
    private var context: URL { directory.appendingPathComponent("context.jpg") }

    init(settings: Settings) {
        self.settings = settings
        // The per-user temporary folder, which only this user can read.
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ostt-dictate", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
    }

    /// Permissions and OSTT are in place, so start() can record.
    var canStart: Bool {
        Permission.microphone.granted && OsttClient.shared.executable != nil
    }

    func toggle() {
        if phase == .recording { stop() } else { start() }
    }

    func start() {
        switch phase {
        case .recording: return
        case .transcribing:
            Notifier.send("Dictation is busy", "Still transcribing the previous dictation.")
            return
        case .idle, .failed: break
        }
        guard Permission.microphone.granted else {
            fail("OSTT Dictation is not allowed to use the microphone.")
            needsSetup?()
            return
        }
        guard OsttClient.shared.executable != nil else {
            fail("OSTT is not installed.")
            needsSetup?()
            return
        }
        // The app being dictated into, before anything of this app shows.
        let app = NSWorkspace.shared.frontmostApplication.flatMap {
            $0.bundleIdentifier == Bundle.main.bundleIdentifier ? nil : $0
        }

        try? FileManager.default.removeItem(at: audio)
        try? FileManager.default.removeItem(at: context)
        let recorder = Recorder()
        recorder.onLevel = { [weak self] level in self?.add(level) }
        do {
            try recorder.start(writingTo: audio)
        } catch {
            fail(error.localizedDescription)
            return
        }
        self.recorder = recorder
        session = UUID()
        levels = []
        set(.recording)
        pill.show()
        let session = session
        plan = Task { await self.makePlan(for: app, session: session) }
    }

    func stop() {
        guard phase == .recording, let recorder else { return }
        recorder.stop()
        self.recorder = nil
        set(.transcribing)
        let session = session
        Task {
            guard let plan = await self.plan?.value, session == self.session else { return }
            await self.transcribe(plan, session: session)
        }
    }

    func cancel() {
        switch phase {
        case .recording:
            recorder?.stop()
            recorder = nil
        case .transcribing:
            worker?.terminate()
            worker = nil
        case .idle, .failed:
            return
        }
        session = UUID()
        try? FileManager.default.removeItem(at: audio)
        try? FileManager.default.removeItem(at: context)
        set(.idle)
    }

    /// Checks OSTT is ready, then picks the processing action for `app`, and
    /// takes its screenshot if it asks for one. Problems with the app's
    /// action are reported and fall back to plain transcription, and with
    /// the screenshot to the action without one; a missing model ends the
    /// dictation now rather than after speaking.
    private func makePlan(for app: NSRunningApplication?, session: UUID) async -> Plan? {
        let model = await OsttClient.shared.run(["model", "current"], timeout: 5)
        guard model.status == 0 else {
            // Recording, or already waiting for this plan to transcribe.
            if session == self.session {
                recorder?.stop()
                recorder = nil
                fail(osttErrorMessage(model.stderr, fallback: "No transcription model is selected. Run 'ostt model'."))
            }
            return nil
        }
        guard let app, let bundle = app.bundleIdentifier, let setting = settings.apps[bundle] else { return Plan() }
        let name = app.localizedName ?? bundle

        let actions: [ProcessAction]
        do {
            actions = try await OsttClient.shared.actions()
        } catch {
            Notifier.send("Dictating without context", error.localizedDescription)
            return Plan()
        }
        guard let action = actions.first(where: { $0.id == setting.action }) else {
            Notifier.send("Dictating without context",
                          "\(name) is set to '\(setting.action)', which is not a processing action in ostt.toml.")
            return Plan()
        }
        if let error = action.error {
            Notifier.send("Dictating without context", error)
            return Plan()
        }
        guard setting.screenshot else { return Plan(action: action.id) }
        guard action.images else {
            Notifier.send("Dictating without a screenshot", "'\(action.id)' runs on an agent that takes no images.")
            return Plan(action: action.id)
        }
        do {
            try await Screenshot.captureFrontWindow(of: app.processIdentifier, to: context)
            return Plan(action: action.id, attachment: context)
        } catch {
            Notifier.send("Dictating without a screenshot", "Could not take a screenshot of \(name): \(error.localizedDescription)")
            return Plan(action: action.id)
        }
    }

    private func transcribe(_ plan: Plan, session: UUID) async {
        var arguments = ["transcribe", audio.path]
        if let action = plan.action { arguments += ["--process", action] }
        if let attachment = plan.attachment { arguments += ["--attach", attachment.path] }
        let process: Subprocess
        do {
            process = try OsttClient.shared.launch(arguments)
        } catch {
            fail(error.localizedDescription)
            return
        }
        worker = process
        let result = await process.wait()
        guard session == self.session else { return }
        worker = nil

        switch result.status {
        case 0:
            try? FileManager.default.removeItem(at: audio)
            try? FileManager.default.removeItem(at: context)
            finish(result.stdout)
        case 3:
            // The action failed and ostt output the words as heard; they are
            // in its history, so processing can be retried from there, with
            // the screenshot, which is kept until the next dictation.
            try? FileManager.default.removeItem(at: audio)
            finish(result.stdout)
            let causes = osttErrorMessage(result.stderr).split(separator: "\n").dropFirst().joined(separator: "\n")
            var again = "ostt process 1 \(plan.action ?? "")"
            if let attachment = plan.attachment { again += " --attach \(attachment.path)" }
            Notifier.send("Processing failed, pasted as heard", "\(causes)\nTo process again: \(again)")
        default:
            // The recording stays for a retry.
            let error = osttErrorMessage(result.stderr, fallback: "Transcription failed.")
            fail(error, retry: "ostt " + arguments.joined(separator: " "))
        }
    }

    private func finish(_ output: String) {
        set(.idle)
        let text = pastedText(output)
        guard !text.isEmpty else { return }
        guard Permission.accessibility.granted else {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            Notifier.send("Copied instead of pasted", "OSTT Dictation needs Accessibility to paste. The text is on the clipboard.")
            return
        }
        Paster.paste(text)
    }

    private func fail(_ message: String, retry: String? = nil) {
        set(.failed(message))
        Notifier.send("Dictation failed", retry.map { "\(message)\nRetry with: \($0)" } ?? message)
        // Shown for a while, then the icon calms down.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            if self?.phase == .failed(message) { self?.set(.idle) }
        }
    }

    private func set(_ phase: Phase) {
        self.phase = phase
        if phase != .recording && phase != .transcribing { pill.hide() }
        onPhaseChange?(phase)
    }

    private func add(_ level: Float) {
        guard phase == .recording else { return }
        levels.append(level)
        if levels.count > Self.meterBars { levels.removeFirst(levels.count - Self.meterBars) }
    }
}
