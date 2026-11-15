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
    @Published private(set) var savedRecordings: [SavedRecording] = []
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
    private var attempt = RecordingAttempt(recording: UUID())
    private var session: UUID { attempt.recording }

    private struct Plan {
        var action: String?
        var attachment: URL?
    }

    private let directory: URL

    init(settings: Settings) {
        self.settings = settings
        directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/OSTT Dictation/Recordings", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            savedRecordings = try SavedRecording.recover(in: directory)
        } catch {
            phase = .failed("Could not open saved recordings: \(error.localizedDescription)")
        }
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
            fail("The app's transcription engine is missing. Open Setup and download OSTT Dictation again.")
            needsSetup?()
            return
        }
        // The app being dictated into, before anything of this app shows.
        let app = NSWorkspace.shared.frontmostApplication.flatMap {
            $0.bundleIdentifier == Bundle.main.bundleIdentifier ? nil : $0
        }

        let recording = SavedRecording()
        let recorder = Recorder()
        recorder.onLevel = { [weak self] level in self?.add(level) }
        do {
            try recording.prepare(in: directory)
            try recorder.start(writingTo: recording.audio(in: directory))
        } catch {
            try? recording.discard(in: directory)
            fail(error.localizedDescription)
            return
        }
        self.recorder = recorder
        attempt = RecordingAttempt(recording: recording.id)
        levels = []
        set(.recording)
        pill.show()
        let attempt = attempt
        plan = Task { await self.makePlan(for: app, attempt: attempt) }
    }

    func stop() {
        guard phase == .recording, let recorder else { return }
        let error = recorder.stop()
        self.recorder = nil
        if let error {
            plan?.cancel()
            // Keep any partial audio rather than claiming transcription worked.
            saveForRetry(Plan(), session: session, message: "Recording failed: \(error.localizedDescription)")
            return
        }
        set(.transcribing)
        let attempt = attempt
        let pendingPlan = plan
        Task {
            guard let plan = await pendingPlan?.value, attempt == self.attempt else { return }
            await self.transcribe(plan, attempt: attempt)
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
        let cancelled = SavedRecording(id: session)
        plan?.cancel()
        attempt = RecordingAttempt(recording: UUID())
        // Cancelling a retry keeps the original available for another attempt.
        if !savedRecordings.contains(where: { $0.id == cancelled.id }) {
            try? cancelled.discard(in: directory)
        }
        set(.idle)
    }

    /// Retrying from the menu copies instead of pasting into an unexpected app.
    func retrySavedRecording() {
        guard phase != .recording && phase != .transcribing, let saved = savedRecordings.first else { return }
        guard FileManager.default.fileExists(atPath: saved.audio(in: directory).path) else {
            savedRecordings.removeFirst()
            fail("This recording was removed outside OSTT Dictation and cannot be retried. Other saved recordings are still available in the microphone menu.")
            return
        }
        let attempt = RecordingAttempt(recording: saved.id)
        self.attempt = attempt
        let attachment = saved.hasScreenshot ? saved.screenshot(in: directory) : nil
        let available = attachment.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        if attachment != nil && available == nil {
            Notifier.send("Retrying without a screenshot", "The saved screenshot is no longer available. Your recording is still being transcribed.")
        }
        let plan = Plan(action: saved.action, attachment: available)
        set(.transcribing)
        Task { await transcribe(plan, attempt: attempt, copyOnly: true) }
    }

    func discardSavedRecording() {
        guard phase != .recording && phase != .transcribing, let saved = savedRecordings.first else { return }
        do {
            try saved.discard(in: directory)
            savedRecordings.removeFirst()
            set(.idle)
        } catch {
            fail("Could not discard the saved recording: \(error.localizedDescription)")
        }
    }

    func showSavedRecordings() { NSWorkspace.shared.open(directory) }

    /// Checks OSTT is ready, then picks the processing action for `app`, and
    /// takes its screenshot if it asks for one. Problems with the app's
    /// action are reported and fall back to plain transcription, and with
    /// the screenshot to the action without one; a missing model ends the
    /// dictation now rather than after speaking.
    private func makePlan(for app: NSRunningApplication?, attempt: RecordingAttempt) async -> Plan? {
        let session = attempt.recording
        do {
            guard try await OsttClient.shared.currentModel() != nil else {
                throw Failure("Choose a transcription model in Setup before dictating.")
            }
        } catch {
            guard !Task.isCancelled else { return nil }
            if attempt == self.attempt {
                recorder?.stop()
                recorder = nil
                saveForRetry(Plan(), session: session, message: error.localizedDescription)
                needsSetup?()
            }
            return nil
        }
        guard !Task.isCancelled, attempt == self.attempt else { return nil }
        guard let app, let bundle = app.bundleIdentifier, let setting = settings.apps[bundle] else { return Plan() }
        let name = app.localizedName ?? bundle

        let actions: [ProcessAction]
        do {
            actions = try await OsttClient.shared.actions()
        } catch {
            guard !Task.isCancelled, attempt == self.attempt else { return nil }
            Notifier.send("Dictating without context", error.localizedDescription)
            return Plan()
        }
        guard !Task.isCancelled, attempt == self.attempt else { return nil }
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
            let context = SavedRecording(id: session).screenshot(in: directory)
            try await Screenshot.captureFrontWindow(of: app.processIdentifier, to: context)
            guard !Task.isCancelled, attempt == self.attempt else {
                try? FileManager.default.removeItem(at: context)
                return nil
            }
            return Plan(action: action.id, attachment: context)
        } catch {
            guard !Task.isCancelled, attempt == self.attempt else { return nil }
            Notifier.send("Dictating without a screenshot", "Could not take a screenshot of \(name): \(error.localizedDescription)")
            return Plan(action: action.id)
        }
    }

    private func transcribe(_ plan: Plan, attempt: RecordingAttempt, copyOnly: Bool = false) async {
        guard attempt == self.attempt else { return }
        let session = attempt.recording
        let recording = SavedRecording(id: session)
        var arguments = ["transcribe", recording.audio(in: directory).path]
        if let action = plan.action { arguments += ["--process", action] }
        if let attachment = plan.attachment { arguments += ["--attach", attachment.path] }
        let process: Subprocess
        do {
            process = try OsttClient.shared.launch(arguments)
        } catch {
            saveForRetry(plan, session: session, message: error.localizedDescription)
            return
        }
        worker = process
        let result = await process.wait()
        guard attempt == self.attempt else { return }
        worker = nil

        switch result.status {
        case 0:
            guard !pastedText(result.stdout).isEmpty else {
                saveForRetry(plan, session: session, message: "No words were returned. Check the microphone or choose another model, then retry the saved recording.")
                return
            }
            finish(result.stdout, copyOnly: copyOnly)
            do {
                try recording.discard(in: directory)
                savedRecordings.removeAll { $0.id == session }
            } catch {
                if !savedRecordings.contains(where: { $0.id == session }) { savedRecordings.append(recording) }
                fail("Transcription finished, but the saved audio could not be removed: \(error.localizedDescription) Use Discard in the microphone menu or Show Saved Recordings to remove it.")
            }
        case 3:
            finish(result.stdout, copyOnly: copyOnly)
            let causes = osttErrorMessage(result.stderr).split(separator: "\n").dropFirst().joined(separator: "\n")
            saveForRetry(plan, session: session, message: "Text actions failed. Your words were \(copyOnly ? "copied" : "pasted") as heard. \(causes)")
        default:
            let error = osttErrorMessage(result.stderr, fallback: "Transcription failed.")
            saveForRetry(plan, session: session, message: error)
        }
    }

    private func saveForRetry(_ plan: Plan, session: UUID, message: String) {
        let previous = savedRecordings.first { $0.id == session }
        let saved = SavedRecording(id: session, createdAt: previous?.createdAt ?? Date(),
                                   action: plan.action, hasScreenshot: plan.attachment != nil)
        var details = message + " Your recording is saved. Open the microphone menu to retry it."
        do { try saved.save(in: directory) } catch {
            details += " Could not save retry details: \(error.localizedDescription)"
        }
        if let index = savedRecordings.firstIndex(where: { $0.id == session }) {
            savedRecordings[index] = saved
        } else {
            savedRecordings.append(saved)
        }
        fail(details)
    }

    private func finish(_ output: String, copyOnly: Bool = false) {
        set(.idle)
        let text = pastedText(output)
        guard !text.isEmpty else { return }
        if copyOnly || !Permission.accessibility.granted {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            Notifier.send("Transcription copied", copyOnly
                          ? "Your saved dictation is on the clipboard. Paste it where you want it."
                          : "OSTT Dictation needs Accessibility to paste. The text is on the clipboard.")
            return
        }
        Paster.paste(text)
    }

    private func fail(_ message: String) {
        set(.failed(message))
        Notifier.send("Dictation failed", message)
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
