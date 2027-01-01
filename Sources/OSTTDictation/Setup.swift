import AppKit
import DictateCore
import SwiftUI

/// The setup window: what dictation needs, each with a way to get it, ticked
/// off as it is granted. It opens on first launch, and later whenever
/// something required is missing.
@MainActor
final class SetupWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let model: SetupModel
    private let settings: Settings
    private let hotkeys: Hotkeys

    init(settings: Settings, hotkeys: Hotkeys, onChange: @escaping () -> Void) {
        model = SetupModel(onChange: onChange)
        self.settings = settings
        self.hotkeys = hotkeys
        super.init()
        model.onPickerReturn = { [weak self] in
            guard let window = self?.window, window.isVisible else { return }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }

    var ready: Bool { model.ready && settings.hasTrigger }

    func refresh() async { await model.refreshOstt() }
    func cancelDownload() { model.cancelDownload() }

    func show() {
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 600),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "OSTT Dictation"
            window.identifier = Self.windowID
            window.isReleasedWhenClosed = false
            window.delegate = self
            let controller = NSHostingController(rootView: SetupView(model: model, settings: settings, hotkeys: hotkeys) { [weak window] in
                window?.close()
            })
            window.contentViewController = controller
            window.setContentSize(controller.view.fittingSize)
            window.center()
            self.window = window
        }
        model.start()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { model.stop() }
    static let windowID = NSUserInterfaceItemIdentifier("OSTTSetup")
}

@MainActor
final class SetupModel: ObservableObject {
    enum OsttState: Equatable {
        case checking, missing
        case old(String)
        case broken(String)
        case ready(String)
    }

    @Published var ostt: OsttState = .checking
    @Published var modelInfo: CurrentModel?
    var model: String? { modelInfo?.model }
    @Published var modelError: String?
    @Published var permissions: [Permission: Permission.Access] = [:]
    @Published var actions: [ProcessAction] = []
    @Published var agents: [Agent] = []
    @Published var agentsError: String?
    @Published var agent: String = ""
    @Published var models: [String] = []
    @Published var modelsLoading = false
    @Published var modelsError: String?
    @Published var chosenModel: String = ""
    /// The setup's actions in OSTT, as it wrote them, by id.
    @Published var written: [String: ActionTemplate.Written] = [:]
    /// OSTT is too old for the setup to add or change actions.
    @Published var actionsOutdated = false
    @Published var editing = false
    @Published var saving = false
    @Published var saveResult: String?
    @Published var installing: String?
    @Published var downloadPercent: Int?
    @Published var terminalLaunching = false
    @Published var installerError: String?
    @Published var modelSelectionError: String?
    @Published var screenRecordingRequested = false

    private let onChange: () -> Void
    private var timer: Timer?
    private var tick = 0
    private var refreshing = false
    private var terminalSession: TerminalSetupSession?
    private var downloadProcess: Subprocess?
    var onPickerReturn: (() -> Void)?

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
        readPermissions()
    }

    var ready: Bool {
        if case .ready = ostt, model != nil {
            return Permission.allCases.filter(\.required).allSatisfy { permissions[$0] == .granted }
        }
        return false
    }

    var missingActions: [String] {
        ActionTemplate.ids.filter { id in !actions.contains { $0.id == id } }
    }

    var offeredAgents: [Agent] { agents.filter(\.offered) }

    /// The actions the agent form writes: the missing ones, and the ones the
    /// setup wrote before. Ones the user edited are left to them.
    var managedActions: [String] {
        ActionTemplate.ids.filter { missingActions.contains($0) || written[$0] != nil }
    }

    /// The agent and model the setup's actions run on.
    var current: ActionTemplate.Written? {
        ActionTemplate.ids.lazy.compactMap { self.written[$0] }.first
    }

    func agentName(_ id: String) -> String {
        agents.first { $0.id == id }?.name ?? id
    }

    /// Re-checks permissions and model changes while Settings is open.
    func start() {
        timer?.invalidate()
        readPermissions()
        Task { await refreshOstt() }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.readPermissions()
                self.checkTerminalCompletion()
                self.tick += 1
                if self.tick % 4 == 0 { Task { await self.refreshOstt() } }
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func readPermissions() {
        var current: [Permission: Permission.Access] = [:]
        for permission in Permission.allCases { current[permission] = permission.access }
        if current != permissions {
            permissions = current
            onChange()
        }
    }

    func refreshOstt() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        checkTerminalCompletion()
        let client = OsttClient.shared
        await client.prepare()
        guard client.executable != nil else {
            set(.missing)
            return
        }
        let result = await client.run(["--version"], timeout: 5)
        guard result.status == 0, let version = Version(result.stdout) else {
            set(.broken(osttErrorMessage(result.stderr, fallback: "The transcription engine could not start.")))
            return
        }
        guard version >= Version.required else {
            set(.old(version.description))
            return
        }
        do {
            modelInfo = try await client.currentModelInfo()
            modelError = nil
            client.syncDaemon(for: modelInfo)
        } catch {
            modelInfo = nil
            modelError = error.localizedDescription
        }
        set(.ready(version.description))
        onChange()
        await readActions()
        if agents.isEmpty {
            do {
                agents = try await client.agents()
                agentsError = nil
                if agent.isEmpty && !missingActions.isEmpty, let first = offeredAgents.first {
                    await choose(agent: first.id)
                }
            } catch {
                agentsError = error.localizedDescription
            }
        }
        onChange()
    }

    private func readActions() async {
        actions = (try? await OsttClient.shared.actions()) ?? []
        var found: [String: ActionTemplate.Written] = [:]
        var outdated = false
        // Asked about one that is missing as well, to know if OSTT is too old.
        for id in ActionTemplate.ids {
            do { found[id] = try await ContextSetup.written(id) } catch { outdated = true }
        }
        if found != written { written = found }
        if outdated != actionsOutdated { actionsOutdated = outdated }
    }

    private func set(_ state: OsttState) {
        if ostt != state { ostt = state }
        if case .ready = state { return }
        modelInfo = nil
    }

    /// Picks the agent and lists its models, preferring `model`.
    func choose(agent id: String, model: String? = nil) async {
        agent = id
        models = []
        modelsError = nil
        chosenModel = model ?? ""
        modelsLoading = true
        defer { modelsLoading = false }
        do {
            let listed = try await OsttClient.shared.models(id)
            // Another agent was picked meanwhile.
            guard agent == id else { return }
            models = listed
        } catch {
            guard agent == id else { return }
            modelsError = error.localizedDescription
        }
        if !models.isEmpty && !models.contains(chosenModel) { chosenModel = models[0] }
    }

    /// Opens the agent form on the agent and model the actions use now.
    func edit() async {
        editing = true
        saveResult = nil
        if let current {
            await choose(agent: current.tool, model: current.model)
        } else if let first = offeredAgents.first {
            await choose(agent: first.id)
        }
    }

    /// Adds the actions to OSTT, or changes them, for the chosen agent and model.
    func save() async {
        guard let agent = offeredAgents.first(where: { $0.id == agent }), let binary = agent.path else {
            saveResult = "Choose an installed agent."
            return
        }
        saving = true
        defer { saving = false }
        // An action edited a moment ago is the user's now.
        await readActions()
        let adding = !missingActions.isEmpty
        do {
            for id in managedActions {
                try await ContextSetup.write(id, agent: agent.id, model: chosenModel, binary: binary,
                                             replace: written[id] != nil)
            }
            await readActions()
            editing = false
            saveResult = adding
                ? "Added. Choose the apps that use them from the OSTT waveform in the menu bar."
                : nil
        } catch {
            saveResult = error.localizedDescription
        }
    }

    func install(_ id: String, name: String) async {
        guard installing == nil, !terminalLaunching else { return }
        installing = name
        modelSelectionError = nil
        downloadPercent = nil
        defer {
            installing = nil
            downloadProcess = nil
        }
        let client = OsttClient.shared
        do {
            let process = try client.launch(["model", "local", "download", id])
            downloadProcess = process
            let download = await process.wait { [weak self] percent in
                Task { @MainActor in
                    guard let self, self.downloadProcess === process else { return }
                    self.downloadPercent = max(self.downloadPercent ?? 0, percent)
                }
            }
            guard download.status == 0 else {
                throw Failure(osttNotificationMessage(download.stderr, fallback: "Could not download \(name)."))
            }
            let selection = await client.run(["model", "select", id], timeout: 60)
            guard selection.status == 0 else {
                throw Failure(osttNotificationMessage(selection.stderr, fallback: "Could not select \(name)."))
            }
            await refreshOstt()
        } catch {
            modelSelectionError = error.localizedDescription
        }
    }

    func cancelDownload() { downloadProcess?.terminate() }

    func openTerminal(_ action: TerminalSetupSession.Action) {
        guard !terminalLaunching, installing == nil else { return }
        terminalLaunching = true
        modelSelectionError = nil
        installerError = nil
        Task {
            defer { terminalLaunching = false }
            do {
                terminalSession = try await TerminalSetupSession.open(action)
            } catch {
                let message = "Could not open Terminal: \(error.localizedDescription)"
                if action == .install { installerError = message } else { modelSelectionError = message }
            }
        }
    }

    private func checkTerminalCompletion() {
        guard let session = terminalSession, let status = session.status else { return }
        session.removeReceipt()
        terminalSession = nil
        if status != 0 && ![129, 130, 143].contains(status) {
            if session.action == .install {
                installerError = "Installation did not finish. See Terminal for details, then try again."
            } else {
                modelSelectionError = "Model selection did not finish. See Terminal for details."
            }
        }
        if status == 0 && NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.Terminal" {
            onPickerReturn?()
        }
        Task { await refreshOstt() }
    }

    func revealConfiguration() {
        Task {
            let result = await OsttClient.shared.run(["config", "path"], timeout: 5)
            let path = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            guard result.status == 0, !path.isEmpty else { return }
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        }
    }
}

struct SetupView: View {
    @ObservedObject var model: SetupModel
    @ObservedObject var settings: Settings
    let hotkeys: Hotkeys
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Set up OSTT Dictation").font(.title2.weight(.semibold))
                    Text(instructions)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    section("Get started") {
                        cliRow
                        Divider()
                        modelRow
                        ForEach(Permission.allCases.filter(\.required)) { permission in
                            let access = model.permissions[permission] ?? .missing
                            Divider()
                            Row(done: access == .granted, title: permission.title,
                                detail: permission.guidance(for: access)) {
                                if access != .granted {
                                    Button(permission.actionTitle) { permission.request() }
                                }
                            }
                        }
                    }

                    section("Dictation shortcut") {
                        Row(done: nil, title: "Start/stop", detail: shortcutDetail) {
                            ShortcutRecorder(shortcut: Binding(get: { settings.toggleShortcut }, set: {
                                settings.toggleShortcut = $0
                                hotkeys.registerShortcut()
                            }), width: KeysSection.controlWidth, canClear: settings.activeHoldKey != .off)
                        }
                    }

                    automaticSection

                    section("Recording") {
                        SettingToggle(title: "Pause music and videos",
                                      detail: "Pauses what is playing, such as Music, Spotify or a video in the browser, while you record, and plays it again when you stop.",
                                      isOn: $settings.pauseMedia)
                    }

                    section("Context-aware dictation") {
                        actionsRow
                        Divider()
                        Row(done: nil, title: Permission.screenRecording.title, detail: Permission.screenRecording.purpose) {
                            if model.permissions[.screenRecording] == .granted {
                                Button("Open Settings…") { Permission.screenRecording.openSettings() }
                            } else {
                                Button(Permission.screenRecording.actionTitle) {
                                    model.screenRecordingRequested = true
                                    Permission.screenRecording.request()
                                }
                            }
                        }
                        if model.screenRecordingRequested {
                            Text("After allowing Screen Recording, quit and reopen OSTT Dictation if macOS asks you to.")
                                .font(.caption).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.bottom, 10)
                        }
                    }

                    section("General") {
                        SettingToggle(title: "Start at login",
                                      detail: "Start OSTT Dictation in the menu bar when you sign in to your Mac.",
                                      isOn: Binding(get: { settings.openAtLogin }, set: { settings.openAtLogin = $0 }))
                    }
                }
                .padding(.trailing, 4)
            }

            HStack {
                Spacer()
                Button("Done") {
                    model.stop()
                    close()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!model.ready || !settings.hasTrigger)
            }
        }
        .padding(20)
        .frame(width: 540, height: 680)
        .onChange(of: settings.automaticPaste) { hotkeys.refreshMonitors() }
        .onChange(of: settings.holdKey) { hotkeys.refreshMonitors() }
        .onChange(of: model.permissions[.accessibility]) { hotkeys.refreshMonitors() }
    }

    private var instructions: String {
        if settings.shortcutRegistered, let shortcut = settings.toggleShortcut {
            let key = KeyNames.describe(shortcut)
            return settings.canPaste ? "Press \(key) to start. Press again to stop and paste."
                : "Press \(key) to start and again to stop. When you see “Copied”, paste with ⌘V."
        }
        if settings.activeHoldKey != .off { return "Hold \(settings.holdKey.title) to speak. Release to paste." }
        return "Choose an available shortcut to start and stop dictation."
    }

    private var shortcutDetail: String {
        if !settings.shortcutRegistered, settings.toggleShortcut != nil {
            return "Shortcut unavailable. Click it and press a different combination."
        }
        return settings.canPaste ? "Click to change the shortcut."
            : "Dictation replaces the clipboard. Only microphone access is needed."
    }

    private var automaticSection: some View {
        let permission = Permission.accessibility
        let access = model.permissions[permission] ?? .missing
        return section("Optional controls") {
            SettingToggle(title: "Automatic paste",
                          detail: "Paste into the original window and unlock hold-to-talk and live typing. Requires full access under \(permission.title).",
                          isOn: $settings.automaticPaste)
            Link("What access does OSTT need?", destination: URL(string: "https://ostt.ai/guide/plugins/macos#permissions")!)
                .font(.callout)
                .padding(.bottom, 10)
            if settings.automaticPaste {
                Divider()
                if access == .granted {
                    KeysSection(settings: settings).padding(.vertical, 12)
                    Divider()
                    SettingToggle(title: "Live typing",
                                  detail: "Type words as you speak with a streaming model. Pauses when you switch windows. Plain dictation only.",
                                  isOn: $settings.liveTyping)
                } else {
                    Row(done: nil, title: permission.title, detail: permission.guidance(for: access)) {
                        Button(permission.actionTitle) { permission.request() }
                    }
                }
            }
        }
    }

    /// A titled card of rows.
    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline).padding(.top, 8)
            VStack(alignment: .leading, spacing: 0) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .background(RoundedRectangle(cornerRadius: 8).fill(.primary.opacity(0.04)))
        }
    }

    @ViewBuilder private var cliRow: some View {
        switch model.ostt {
        case .checking:
            Row(done: false, title: "OSTT command-line app", detail: "Checking…") {
                ProgressView().controlSize(.small)
            }
        case .missing:
            installerRow("OSTT Dictation uses the OSTT command-line app. Install it in Terminal to continue.", button: "Install OSTT…")
        case .old(let version):
            installerRow("OSTT \(version) is installed. Dictation needs version \(Version.required) or later.", button: "Update OSTT…")
        case .broken(let message):
            installerRow(message, button: "Reinstall OSTT…")
        case .ready(let version):
            Row(done: true, title: "OSTT command-line app", detail: "OSTT \(version) is installed.") { EmptyView() }
        }
    }

    private func installerRow(_ message: String, button: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Row(done: false, title: "OSTT command-line app", detail: message) {
                Button(button) { model.openTerminal(.install) }
                    .disabled(model.terminalLaunching)
            }
            if let error = model.installerError {
                Text(error).font(.callout).foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder private var modelRow: some View {
        if case .ready = model.ostt {
            VStack(alignment: .leading, spacing: 6) {
                Row(done: model.model != nil, title: "Transcription model", detail: modelDetail) {
                    if model.installing == nil {
                        if model.model == nil && model.modelError == nil {
                            Menu("Choose Model…") {
                                preset("Parakeet Ultra", "parakeet/parakeet-ultra", "707 MB · Recommended")
                                preset("Whisper Small", "whisper/small", "466 MB · Multilingual")
                                preset("Whisper Base", "whisper/base", "142 MB · Smallest")
                                Divider()
                                Button("Other Model…") { model.openTerminal(.model) }
                            }
                            .fixedSize()
                            .disabled(model.terminalLaunching)
                        } else {
                            Button("Select Model…") { model.openTerminal(.model) }
                                .disabled(model.terminalLaunching)
                        }
                    }
                }
                if model.installing != nil {
                    ProgressView(value: model.downloadPercent.map { Double($0) }, total: 100)
                        .progressViewStyle(.linear)
                        .accessibilityLabel("Model download")
                }
                if let error = model.modelError {
                    Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled)
                    Button("Show Configuration") { model.revealConfiguration() }
                }
                if let error = model.modelSelectionError {
                    Text(error).font(.callout).foregroundStyle(.red)
                }
            }
            .padding(.bottom, 10)
        } else {
            Row(done: false, title: "Transcription model", detail: "Install the OSTT command-line app first.") { EmptyView() }
        }
    }

    private var modelDetail: String {
        if let name = model.installing { return "Installing \(name)…" }
        if let current = model.modelInfo {
            return current.streaming ? "\(current.model) (streaming)" : current.model
        }
        return "Select a transcription model to get started."
    }

    private func preset(_ name: String, _ id: String, _ detail: String) -> some View {
        Button("\(name) — \(detail)") { Task { await model.install(id, name: name) } }
    }

    @ViewBuilder private var actionsRow: some View {
        let missing = model.missingActions
        if case .ready = model.ostt, model.model != nil {
            Row(done: nil, title: "Text actions", detail: actionsDetail) {
                if missing.isEmpty && !model.managedActions.isEmpty && !model.editing {
                    Button("Change…") { Task { await model.edit() } }
                }
            }
            if model.actionsOutdated {
                EmptyView()
            } else if !missing.isEmpty || model.editing {
                agentForm
            } else if let result = model.saveResult {
                Text(result)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 34)
                    .padding(.bottom, 10)
            }
        } else {
            Row(done: nil, title: "Text actions", detail: "Choose a transcription model first. Plain dictation works without these options.") {
                EmptyView()
            }
        }
    }

    private var actionsDetail: String {
        if model.actionsOutdated {
            return model.missingActions.isEmpty
                ? "Ghostwriter and Text cleanup are set up. Update OSTT to 0.0.41 or later to change their agent here. Choose the apps that use them from the menu bar."
                : "Update OSTT to 0.0.41 or later to let an AI agent tidy up your words in the apps you choose. Plain dictation works without it."
        }
        guard model.missingActions.isEmpty else {
            return "An AI agent you already use tidies up your words in the apps you choose (Text cleanup), or also carries out spoken instructions such as \"reply saying I can't make it\" (Ghostwriter)."
        }
        if let current = model.current {
            let agent = model.agentName(current.tool)
            if model.managedActions.count < ActionTemplate.ids.count {
                return "Runs on \(agent) with \(current.model). An action you edited in ostt.toml keeps its own agent. Choose the apps from the menu bar."
            }
            return "Ghostwriter and Text cleanup run on \(agent) with \(current.model). Choose the apps that use them from the menu bar."
        }
        return "Ghostwriter and Text cleanup are in ostt.toml, where you edited them; change their agent and model there. Choose the apps that use them from the menu bar."
    }

    @ViewBuilder private var agentForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = model.agentsError {
                Text(error).font(.caption).foregroundStyle(.red)
            } else if model.offeredAgents.isEmpty {
                Text("No supported AI agent is installed. Plain dictation works without one. To use text actions, install and sign in to an agent such as \(model.agents.filter { $0.error == nil && !$0.promptInArgs }.prefix(3).map(\.name).joined(separator: ", ")).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Picker("Agent", selection: Binding(get: { model.agent }, set: { id in Task { await model.choose(agent: id) } })) {
                    ForEach(model.offeredAgents) { agent in
                        Text(agent.images ? agent.name : "\(agent.name) (no screenshots)").tag(agent.id)
                    }
                }
                if model.modelsLoading {
                    LabeledContent("Model") {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Listing \(model.agentName(model.agent))'s models…").foregroundStyle(.secondary)
                        }
                    }
                } else if model.models.isEmpty {
                    TextField("Model", text: $model.chosenModel, prompt: Text("Model name, as the agent takes it"))
                    if let error = model.modelsError {
                        Text("Could not list the models: \(error)").font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Picker("Model", selection: $model.chosenModel) {
                        ForEach(model.models, id: \.self) { Text($0).tag($0) }
                    }
                }
                HStack {
                    if let result = model.saveResult {
                        Text(result).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if model.editing && model.missingActions.isEmpty {
                        Button("Cancel") {
                            model.editing = false
                            model.saveResult = nil
                        }
                    }
                    Button(model.missingActions.isEmpty ? "Save" : "Enable Text Actions") { Task { await model.save() } }
                        .disabled(model.saving || model.modelsLoading || !ActionTemplate.isValidModel(model.chosenModel))
                }
            }
        }
        .padding(.leading, 34)
        .padding(.bottom, 10)
    }
}

/// A step with a check mark when `done` is set, or a setting without one.
private struct Row<Accessory: View>: View {
    let done: Bool?
    let title: String
    let detail: String
    @ViewBuilder let accessory: () -> Accessory

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if let done {
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(done ? Color.green : Color.secondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            accessory()
        }
        .padding(.vertical, 10)
    }
}

/// A setting that is on or off, with what it does underneath.
private struct SettingToggle: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: $isOn).toggleStyle(.switch).labelsHidden()
        }
        .padding(.vertical, 10)
    }
}
