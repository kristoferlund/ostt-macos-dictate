import AppKit
import DictateCore

/// One dictation at a time: record, transcribe with OSTT (streaming live when
/// supported, or batch; through the app's processing action, if it has one),
/// and deliver text with fail-closed focus verification.
@MainActor
final class Dictation: ObservableObject {
    enum Phase: Equatable {
        case idle, recording, transcribing, copied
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
    private let media = MediaPause()
    private var recorder: Recorder?
    private var worker: Subprocess?
    private var streamWorker: StreamingSubprocess?
    private var pcmBridge: PCMStreamBridge?
    private var streamTask: Task<StreamRunOutcome, Never>?
    private var activeLiveTyper: StreamLiveTyper?
    /// The action, screenshot, and streaming capability for this dictation,
    /// decided while recording is already underway.
    private var plan: Task<Plan?, Never>?
    /// The specific app + window focused when dictation began (fail-closed guard).
    private var activeTarget: FocusTarget?
    // Enabling automation during a recording must not redirect clipboard text.
    private var startedWithPaste = false
    private var startedAt: TimeInterval = 0
    private var canPaste: Bool { startedWithPaste && settings.canPaste }
    /// Changes with every dictation, so work for a cancelled one is dropped.
    private var attempt = RecordingAttempt(recording: UUID())
    private var session: UUID { attempt.recording }

    private struct Plan {
        var action: String?
        var attachment: URL?
        var useStreaming: Bool = false
    }

    private enum StreamRunOutcome {
        case completed(CommandResult)
        case launchFailed(String)
    }

    private let directory: URL

    init(settings: Settings) {
        self.settings = settings
        directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/OSTT Dictation/Recordings", isDirectory: true)
        do {
            try SavedRecording.preparePrivateDirectory(directory)
            pruneRecordings()
        } catch {
            phase = .failed("Could not open saved recordings: \(error.localizedDescription)")
        }
    }

    /// Failed recordings are kept a week, then deleted with their screenshots.
    private func pruneRecordings() {
        SavedRecording.prune(in: directory, before: Date().addingTimeInterval(-7 * 24 * 60 * 60))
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
        case .idle, .copied, .failed: break
        }
        guard Permission.microphone.granted else {
            fail("OSTT Dictation is not allowed to use the microphone.")
            needsSetup?()
            return
        }
        OsttClient.shared.locate()
        guard OsttClient.shared.executable != nil else {
            fail("OSTT is not installed. Open Setup to install the command-line app.")
            needsSetup?()
            return
        }
        // Capture the focused window BEFORE anything of this app shows, and
        // leave ourselves out of per-app context actions and screenshots.
        let contextApp = NSWorkspace.shared.frontmostApplication.flatMap {
            $0.bundleIdentifier == Bundle.main.bundleIdentifier ? nil : $0
        }
        startedWithPaste = settings.canPaste
        let wantsScreenshot = contextApp?.bundleIdentifier.flatMap { settings.apps[$0]?.screenshot } == true
        let focusTarget = startedWithPaste || wantsScreenshot ? Screenshot.captureFocusTarget() : nil

        // Before this dictation has a folder: one without a manifest goes too.
        pruneRecordings()
        let recording = SavedRecording()
        let recorder = Recorder()
        let bridge = PCMStreamBridge()
        recorder.onLevel = { [weak self] level in self?.add(level) }
        recorder.onPCMChunk = { data in bridge.send(data) }
        do {
            try recording.prepare(in: directory)
            try recorder.start(writingTo: recording.audio(in: directory))
        } catch {
            bridge.cancel()
            try? recording.discard(in: directory)
            fail(error.localizedDescription)
            return
        }
        self.recorder = recorder
        self.pcmBridge = bridge
        self.activeTarget = focusTarget
        self.streamWorker = nil
        self.streamTask = nil
        self.activeLiveTyper = nil
        attempt = RecordingAttempt(recording: recording.id)
        levels = []
        startedAt = ProcessInfo.processInfo.systemUptime
        set(.recording)
        if settings.pauseMedia { media.pause() }
        pill.show()
        let currentAttempt = attempt
        plan = Task {
            await self.prepareSession(for: contextApp, target: focusTarget, bridge: bridge, attempt: currentAttempt)
        }
    }

    func stop() {
        guard phase == .recording else { return }
        if HoldGesture.isTap(ProcessInfo.processInfo.systemUptime - startedAt) {
            cancel()
        } else {
            endRecording()
        }
    }

    /// Ends the recording and delivers it, or says what went wrong.
    private func endRecording() {
        guard phase == .recording, let recorder else { return }
        let error = recorder.stop()
        media.resume()
        self.recorder = nil
        let bridge = pcmBridge
        if let error {
            plan?.cancel()
            bridge?.cancel()
            pcmBridge = nil
            streamWorker?.terminate()
            streamWorker = nil
            streamTask = nil
            activeLiveTyper = nil
            // Keep any partial audio rather than claiming transcription worked.
            saveForRetry(Plan(), session: session, message: "Recording failed: \(error.localizedDescription)")
            return
        }
        // Close stdin (or mark EOF for a stream that is still launching) so
        // `ostt transcribe - --stream` finalizes immediately.
        bridge?.finish()
        set(.transcribing)
        let currentAttempt = attempt
        let pendingPlan = plan
        let target = activeTarget
        Task {
            guard let plan = await pendingPlan?.value, currentAttempt == self.attempt else { return }
            if plan.useStreaming, let streamTask = self.streamTask {
                await self.finishStreaming(plan, streamTask: streamTask, target: target, attempt: currentAttempt)
            } else {
                bridge?.cancel()
                self.pcmBridge = nil
                await self.transcribeBatch(plan, target: target, attempt: currentAttempt)
            }
        }
    }

    func cancel() {
        switch phase {
        case .recording:
            recorder?.stop()
            recorder = nil
            media.resume()
        case .transcribing:
            worker?.terminate()
            worker = nil
        case .idle, .copied, .failed:
            return
        }
        let cancelled = SavedRecording(id: session)
        plan?.cancel()
        pcmBridge?.cancel()
        pcmBridge = nil
        streamWorker?.terminate()
        streamWorker = nil
        streamTask?.cancel()
        streamTask = nil
        activeLiveTyper = nil
        activeTarget = nil
        attempt = RecordingAttempt(recording: UUID())
        try? cancelled.discard(in: directory)
        set(.idle)
    }

    /// Checks OSTT is ready, resolves any per-app processing action and
    /// screenshot, and starts live streaming immediately when the selected
    /// model and CLI support it.
    private func prepareSession(
        for app: NSRunningApplication?,
        target: FocusTarget?,
        bridge: PCMStreamBridge,
        attempt: RecordingAttempt
    ) async -> Plan? {
        let session = attempt.recording
        let modelInfo: CurrentModel
        do {
            guard let info = try await OsttClient.shared.currentModelInfo() else {
                throw Failure("Choose a transcription model in Setup before dictating.")
            }
            modelInfo = info
        } catch {
            guard !Task.isCancelled else { return nil }
            if attempt == self.attempt {
                recorder?.stop()
                recorder = nil
                media.resume()
                bridge.cancel()
                pcmBridge = nil
                saveForRetry(Plan(), session: session, message: notificationSafeError(error.localizedDescription))
                needsSetup?()
            }
            return nil
        }
        guard !Task.isCancelled, attempt == self.attempt else { return nil }

        let capabilities = await OsttClient.shared.transcribeCapabilities()
        guard !Task.isCancelled, attempt == self.attempt else { return nil }
        let useStreaming = modelInfo.streaming && capabilities.streaming

        var plan = Plan(action: nil, attachment: nil, useStreaming: useStreaming)
        if let app, let bundle = app.bundleIdentifier, let setting = settings.apps[bundle] {
            let resolved = await resolveAction(setting: setting, target: target, session: session, attempt: attempt)
            guard !Task.isCancelled, attempt == self.attempt else { return nil }
            plan.action = resolved.action
            plan.attachment = resolved.attachment
        }

        if plan.useStreaming {
            launchStreamingWorker(plan: plan, capabilities: capabilities, target: target, bridge: bridge, attempt: attempt)
        } else {
            // Batch mode uses the WAV file on stop; drop the PCM buffer immediately.
            bridge.cancel()
        }
        return plan
    }

    private func resolveAction(
        setting: AppSetting,
        target: FocusTarget?,
        session: UUID,
        attempt: RecordingAttempt
    ) async -> (action: String?, attachment: URL?) {
        let actions: [ProcessAction]
        do {
            actions = try await OsttClient.shared.actions()
        } catch {
            guard !Task.isCancelled, attempt == self.attempt else { return (nil, nil) }
            Notifier.send("Dictating without context", notificationSafeError(error.localizedDescription))
            return (nil, nil)
        }
        guard !Task.isCancelled, attempt == self.attempt else { return (nil, nil) }
        guard let action = actions.first(where: { $0.id == setting.action }) else {
            Notifier.send("Dictating without context",
                          "This app is set to '\(setting.action)', which is not a processing action in ostt.toml.")
            return (nil, nil)
        }
        if let error = action.error {
            Notifier.send("Dictating without context", notificationSafeError(error))
            return (nil, nil)
        }
        if action.promptInArgs {
            Notifier.send("Dictating without context",
                          "'\(action.id)' passes dictated words in command-line arguments, so it is skipped for privacy.")
            return (nil, nil)
        }
        guard setting.screenshot else { return (action.id, nil) }
        guard action.images else {
            Notifier.send("Dictating without a screenshot", "'\(action.id)' runs on an agent that takes no images.")
            return (action.id, nil)
        }
        guard let target else {
            Notifier.send("Dictating without a screenshot", "Could not verify the active window.")
            return (action.id, nil)
        }
        do {
            let context = SavedRecording(id: session).screenshot(in: directory)
            try await Screenshot.captureFrontWindow(of: target, to: context)
            guard !Task.isCancelled, attempt == self.attempt else {
                try? FileManager.default.removeItem(at: context)
                return (nil, nil)
            }
            return (action.id, context)
        } catch {
            guard !Task.isCancelled, attempt == self.attempt else { return (nil, nil) }
            Notifier.send("Dictating without a screenshot",
                          notificationSafeError("Could not take a screenshot of the window: \(error.localizedDescription)"))
            return (action.id, nil)
        }
    }

    private func launchStreamingWorker(
        plan: Plan,
        capabilities: TranscribeCapabilities,
        target: FocusTarget?,
        bridge: PCMStreamBridge,
        attempt: RecordingAttempt
    ) {
        let arguments = capabilities.arguments(audio: nil, action: plan.action, attachment: plan.attachment?.path)

        let canLive = settings.liveTyping && canPaste
        activeLiveTyper = StreamLiveTyper(liveTyping: canLive, hasAction: plan.action != nil)

        let process: StreamingSubprocess
        do {
            process = try OsttClient.shared.launchStreaming(arguments)
        } catch {
            let message = notificationSafeError(error.localizedDescription, fallback: "Could not start streaming transcription.")
            bridge.cancel()
            streamTask = Task { .launchFailed(message) }
            return
        }
        streamWorker = process
        bridge.attach(process)

        let (events, eventContinuation) = AsyncStream<StreamEvent>.makeStream()
        streamTask = Task { [weak self] in
            let waitTask = Task.detached {
                let result = await process.wait { line in
                    if let event = StreamEvent.parse(line: line) {
                        eventContinuation.yield(event)
                    }
                }
                eventContinuation.finish()
                return result
            }
            for await event in events {
                self?.handleStreamEvent(event, target: target, attempt: attempt)
            }
            let result = await waitTask.value
            self?.streamEnded(result, attempt: attempt)
            return .completed(result)
        }
    }

    /// OSTT only ends a stream before the recording if something went wrong.
    /// Stop then, so nobody keeps talking to a dictation that has failed,
    /// unless the recording can still be transcribed in one go at the end.
    private func streamEnded(_ result: CommandResult, attempt: RecordingAttempt) {
        guard attempt == self.attempt, phase == .recording,
              activeLiveTyper?.canTranscribeInstead(status: result.status, stderr: result.stderr) != true else { return }
        endRecording()
    }

    private func handleStreamEvent(_ event: StreamEvent, target: FocusTarget?, attempt: RecordingAttempt) {
        guard attempt == self.attempt, var typer = activeLiveTyper else { return }
        typer.handle(
            event,
            focusMatches: {
                guard canPaste, settings.liveTyping, !Paster.secureInputActive() else { return false }
                return FocusGuard.verify(target: target, current: Screenshot.captureFocusTarget()) == .matched
            },
            typeDelta: { delta in
                Paster.typeText(delta)
            }
        )
        activeLiveTyper = typer
    }

    private func finishStreaming(
        _ plan: Plan,
        streamTask: Task<StreamRunOutcome, Never>,
        target: FocusTarget?,
        attempt: RecordingAttempt
    ) async {
        let outcome = await streamTask.value
        guard attempt == self.attempt else { return }

        streamWorker = nil
        self.streamTask = nil
        pcmBridge = nil
        let typer = activeLiveTyper ?? StreamLiveTyper(liveTyping: false, hasAction: plan.action != nil)
        activeLiveTyper = nil

        let session = attempt.recording
        let recording = SavedRecording(id: session)

        switch outcome {
        case .launchFailed:
            // Fall back cleanly to batch transcription on the already-recorded WAV.
            await transcribeBatch(plan, target: target, attempt: attempt)
            return

        case .completed(let result):
            switch result.status {
            case 0:
                guard !typer.finalText.isEmpty else {
                    saveForRetry(plan, session: session, message: "No words were returned. Check the microphone or choose another model, then try again.")
                    return
                }
                deliverStreamResult(typer: typer, target: target, processNote: nil)
                cleanupSucceededRecording(recording)

            case 3:
                let cause = osttProcessingCause(result.stderr, fallback: typer.processError ?? "Text actions failed.")
                if !typer.finalText.isEmpty {
                    deliverStreamResult(typer: typer, target: target, processNote: cause)
                } else {
                    set(.idle)
                    Notifier.send("Processing failed", cause)
                }
                saveForRetry(plan, session: session, message: "Text actions failed. \(cause)", notify: false)

            default:
                if typer.canTranscribeInstead(status: result.status, stderr: result.stderr) {
                    await transcribeBatch(plan, target: target, attempt: attempt)
                    return
                }
                saveForRetry(plan, session: session,
                             message: osttNotificationMessage(result.stderr, fallback: "Transcription failed."))
            }
        }
    }

    private func deliverStreamResult(typer: StreamLiveTyper, target: FocusTarget?, processNote: String?) {
        guard canPaste else {
            deliverText(typer.finalText, target: target, processNote: processNote)
            return
        }
        var focusState = FocusGuard.verify(target: target, current: Screenshot.captureFocusTarget())
        // Never type into a password field; deliverText then copies instead.
        if focusState == .matched && Paster.secureInputActive() { focusState = .unverified }
        let delivery = typer.finalize(focusState: focusState)
        switch delivery {
        case .done:
            set(.idle)
            if let processNote, !processNote.isEmpty {
                Notifier.send("Processing failed", processNote)
            }

        case .deliver(let text, _):
            deliverText(text, target: target, processNote: processNote)

        case .typeSuffix(let suffix):
            set(.idle)
            if canPaste && settings.liveTyping && Paster.typeText(suffix) {
                if let processNote, !processNote.isEmpty {
                    Notifier.send("Processing failed, typed as heard", processNote)
                }
            } else {
                deliverText(suffix, target: target, processNote: processNote,
                            clipboardFallbackText: typer.finalText)
            }

        case .pasteSuffix(let suffix):
            deliverText(suffix, target: target, processNote: processNote,
                        clipboardFallbackText: typer.finalText)

        case .clipboardFocusChanged(let fullText):
            set(.idle)
            copyAfterFocusCheck(.changed, fullText, processNote: processNote)

        case .clipboardUnverifiedWindow(let fullText):
            set(.idle)
            copyAfterFocusCheck(.unverified, fullText, processNote: processNote)
        }
    }

    private func transcribeBatch(
        _ plan: Plan,
        target: FocusTarget?,
        attempt: RecordingAttempt
    ) async {
        guard attempt == self.attempt else { return }
        let session = attempt.recording
        let recording = SavedRecording(id: session)
        let capabilities = await OsttClient.shared.transcribeCapabilities()
        guard attempt == self.attempt else { return }

        let useJson = capabilities.json
        let arguments = capabilities.arguments(audio: recording.audio(in: directory).path, action: plan.action,
                                               attachment: plan.attachment?.path)

        let process: Subprocess
        do {
            process = try OsttClient.shared.launch(arguments)
        } catch {
            saveForRetry(plan, session: session, message: notificationSafeError(error.localizedDescription))
            return
        }
        worker = process
        let result = await process.wait()
        guard attempt == self.attempt else { return }
        worker = nil

        let extractedText: String
        let structuredProcessError: String?
        if useJson, let data = result.stdout.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(TranscriptionOutput.self, from: data) {
            extractedText = pastedText(decoded.text)
            structuredProcessError = decoded.process?.failed == true ? decoded.process?.error : nil
        } else {
            extractedText = pastedText(result.stdout)
            structuredProcessError = nil
        }

        switch result.status {
        case 0:
            guard !extractedText.isEmpty else {
                saveForRetry(plan, session: session, message: "No words were returned. Check the microphone or choose another model, then try again.")
                return
            }
            deliverText(extractedText, target: target, processNote: nil)
            cleanupSucceededRecording(recording)

        case 3:
            let cause = osttProcessingCause(result.stderr, fallback: structuredProcessError ?? "Text actions failed.")
            if !extractedText.isEmpty {
                deliverText(extractedText, target: target, processNote: cause)
            } else {
                set(.idle)
                Notifier.send("Processing failed", cause)
            }
            saveForRetry(plan, session: session, message: "Text actions failed. \(cause)", notify: false)

        default:
            let error = osttNotificationMessage(result.stderr, fallback: "Transcription failed.")
            saveForRetry(plan, session: session, message: error)
        }
    }

    private func cleanupSucceededRecording(_ recording: SavedRecording) {
        do {
            try recording.discard(in: directory)
        } catch {
            fail("Transcription finished, but the saved audio could not be removed: \(error.localizedDescription) It is deleted from ~/Library/Application Support/OSTT Dictation/Recordings after a week.")
        }
    }

    private func saveForRetry(_ plan: Plan, session: UUID, message: String, notify: Bool = true) {
        let saved = SavedRecording(id: session, action: plan.action, hasScreenshot: plan.attachment != nil)
        var details = message + " Your recording is saved in ~/Library/Application Support/OSTT Dictation/Recordings."
        do { try saved.save(in: directory) } catch {
            details += " Could not save retry details: \(error.localizedDescription)"
        }
        if notify {
            fail(details)
        } else {
            set(.failed(details))
            scheduleErrorClear(for: details)
        }
    }

    /// Delivers `text` with fail-closed focus verification: only pastes
    /// automatically when Accessibility is granted AND the active window
    /// positively matches `target`; otherwise copies `clipboardFallbackText ?? text`
    /// to clipboard and notifies.
    private func deliverText(
        _ text: String,
        target: FocusTarget?,
        processNote: String?,
        clipboardFallbackText: String? = nil
    ) {
        guard !text.isEmpty else { set(.idle); return }
        let fallbackText = clipboardFallbackText ?? text

        guard canPaste else {
            if processNote != nil {
                set(.idle)
                copyWithNotification(fallbackText, title: "Transcription copied", detail: "Paste with ⌘V.", processNote: processNote)
            } else if Paster.copy(fallbackText) {
                set(.copied)
                let current = attempt
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(2))
                    if self?.attempt == current, self?.phase == .copied { self?.set(.idle) }
                }
            } else {
                fail("Could not copy the transcription to the clipboard.")
            }
            return
        }

        set(.idle)
        if Paster.secureInputActive() {
            copyWithNotification(
                fallbackText,
                title: "Password field — copied to clipboard",
                detail: "OSTT Dictation does not paste into password fields. Paste with ⌘V if you meant to.",
                processNote: processNote
            )
            return
        }

        let focusState = FocusGuard.verify(target: target, current: Screenshot.captureFocusTarget())
        switch focusState {
        case .matched:
            if Paster.paste(text) {
                if let processNote, !processNote.isEmpty {
                    Notifier.send("Processing failed, pasted as heard", notificationSafeError(processNote))
                }
            } else {
                copyWithNotification(
                    fallbackText,
                    title: "Could not paste — copied to clipboard",
                    detail: "Paste with ⌘V.",
                    processNote: processNote
                )
            }

        case .changed, .unverified:
            copyAfterFocusCheck(focusState, fallbackText, processNote: processNote)
        }
    }

    private func copyAfterFocusCheck(_ state: FocusCheckResult, _ text: String, processNote: String?) {
        if state == .changed {
            copyWithNotification(text, title: "Window changed — copied to clipboard",
                                 detail: "Switch back and paste with ⌘V.", processNote: processNote)
        } else {
            copyWithNotification(text, title: "Could not verify active window — copied to clipboard",
                                 detail: "Paste with ⌘V.", processNote: processNote)
        }
    }

    /// Copies `text` and says why it was not pasted. With a `processNote`, the
    /// title says processing failed instead.
    private func copyWithNotification(_ text: String, title: String, detail: String, processNote: String?) {
        guard Paster.copy(text) else {
            Notifier.send("Dictation failed", "Could not copy the transcription to the clipboard.")
            return
        }
        let title = processNote == nil ? title : "Processing failed, copied to clipboard"
        if let processNote, !processNote.isEmpty {
            Notifier.send(title, "\(detail)\n\(notificationSafeError(processNote))")
        } else {
            Notifier.send(title, detail)
        }
    }

    private func fail(_ message: String) {
        let safe = notificationSafeError(message)
        set(.failed(safe))
        Notifier.send("Dictation failed", safe)
        scheduleErrorClear(for: safe)
    }

    private func scheduleErrorClear(for message: String) {
        // Shown for a while, then the icon calms down.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            if self?.phase == .failed(message) { self?.set(.idle) }
        }
    }

    private func set(_ phase: Phase) {
        self.phase = phase
        if phase != .recording && phase != .transcribing && phase != .copied { pill.hide() }
        onPhaseChange?(phase)
    }

    private func add(_ level: Float) {
        guard phase == .recording else { return }
        levels.append(level)
        if levels.count > Self.meterBars { levels.removeFirst(levels.count - Self.meterBars) }
    }
}

/// Thread-safe FIFO bridge forwarding PCM chunks from `Recorder`'s audio queue
/// to `StreamingSubprocess`, buffering early chunks while preflight resolves so
/// the start of speech is never clipped.
private final class PCMStreamBridge: @unchecked Sendable {
    private enum State {
        case buffering([Data], Int)
        case streaming(StreamingSubprocess)
        case closed
    }

    /// Cap preflight PCM buffer (~160 seconds at 16 kHz s16le) to bound memory.
    private static let maxBufferedBytes = 5 * 1024 * 1024

    private let queue = DispatchQueue(label: "ostt-dictate.pcm-bridge")
    private var state: State = .buffering([], 0)
    private var finishRequested = false

    func send(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        queue.async {
            switch self.state {
            case .buffering(var chunks, let total):
                if total + chunk.count <= Self.maxBufferedBytes {
                    chunks.append(chunk)
                    self.state = .buffering(chunks, total + chunk.count)
                }
            case .streaming(let process):
                if !process.writeStdin(chunk) {
                    self.state = .closed
                }
            case .closed:
                break
            }
        }
    }

    func attach(_ process: StreamingSubprocess) {
        queue.async {
            guard case .buffering(let buffered, _) = self.state else {
                process.closeStdin()
                return
            }
            for chunk in buffered {
                if !process.writeStdin(chunk) {
                    self.state = .closed
                    return
                }
            }
            if self.finishRequested {
                self.state = .closed
                process.closeStdin()
            } else {
                self.state = .streaming(process)
            }
        }
    }

    func finish() {
        queue.async {
            self.finishRequested = true
            if case .streaming(let process) = self.state {
                self.state = .closed
                process.closeStdin()
            }
        }
    }

    func cancel() {
        queue.async {
            let active: StreamingSubprocess?
            if case .streaming(let process) = self.state {
                active = process
            } else {
                active = nil
            }
            self.state = .closed
            active?.terminate()
        }
    }
}
