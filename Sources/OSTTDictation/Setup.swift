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

    init(settings: Settings, onChange: @escaping () -> Void) {
        model = SetupModel(onChange: onChange)
        self.settings = settings
        super.init()
        model.onPickerReturn = { [weak self] in
            guard let window = self?.window, window.isVisible else { return }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }

    var ready: Bool { model.ready }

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
            let controller = NSHostingController(rootView: SetupView(model: model, settings: settings) { [weak window] in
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

    /// SwiftUI's TextEditor is backed by an NSTextView. Single-line configuration
    /// fields use the window's shared field editor and are not dictation tests.
    static var focusedTestEditor: NSTextView? {
        guard NSApp.isActive, let window = NSApp.keyWindow, window.identifier == windowID,
              let editor = window.firstResponder as? NSTextView, editor.isEditable, !editor.isFieldEditor
        else { return nil }
        return editor
    }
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
    @Published var permissions: [Permission: Bool] = [:]
    @Published var actions: [ProcessAction] = []
    @Published var agents: [Agent] = []
    @Published var agentsError: String?
    @Published var agent: String = ""
    @Published var models: [String] = []
    @Published var modelsLoading = false
    @Published var modelsError: String?
    @Published var chosenModel: String = ""
    /// The setup's actions in ostt.toml, as it wrote them, by id.
    @Published var written: [String: ActionTemplate.Written] = [:]
    @Published var editing = false
    @Published var saving = false
    @Published var saveResult: String?
    @Published var advancedExpanded = false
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
            return Permission.allCases.filter(\.required).allSatisfy { permissions[$0] == true }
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
        var current: [Permission: Bool] = [:]
        for permission in Permission.allCases { current[permission] = permission.granted }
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
        guard advancedExpanded else { return }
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
        let text = (try? String(contentsOf: ContextSetup.config, encoding: .utf8)) ?? ""
        var found: [String: ActionTemplate.Written] = [:]
        for id in ActionTemplate.ids { found[id] = ActionTemplate.written(id, in: text) }
        if found != written { written = found }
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

    /// Writes the actions to ostt.toml for the chosen agent and model.
    func save() async {
        guard let agent = offeredAgents.first(where: { $0.id == agent }), let binary = agent.path else {
            saveResult = "Choose an installed agent."
            return
        }
        let adding = !missingActions.isEmpty
        saving = true
        defer { saving = false }
        do {
            try await ContextSetup.write(managedActions, agent: agent.id, model: chosenModel, binary: binary)
            await readActions()
            editing = false
            saveResult = adding
                ? "Added. Choose the apps that use them from the microphone in the menu bar."
                : "Saved."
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
        NSWorkspace.shared.activateFileViewerSelecting([ContextSetup.config])
    }
}

struct SetupView: View {
    @ObservedObject var model: SetupModel
    @ObservedObject var settings: Settings
    @State private var testText = ""
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Set up OSTT Dictation").font(.title2.weight(.semibold))
                    Text("Hold a key, speak, and the text is pasted into the app you are using.")
                        .foregroundStyle(.secondary)
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(spacing: 0) {
                        engineProblem
                        modelRow
                        ForEach(Permission.allCases.filter(\.required)) { permission in
                            Divider()
                            Row(done: model.permissions[permission] == true, optional: !permission.required,
                                title: permission.title, detail: permission.guidance) {
                                if model.permissions[permission] != true {
                                    Button(permission.actionTitle) { permission.request() }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .background(RoundedRectangle(cornerRadius: 8).fill(.primary.opacity(0.04)))

                    if model.ready {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Try dictation").font(.headline)
                            Text(testInstructions).font(.callout).foregroundStyle(.secondary)
                            TextEditor(text: $testText)
                                .font(.body)
                                .frame(height: 64)
                                .padding(4)
                                .background(.background, in: RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                                .accessibilityLabel("Try dictation here")
                        }
                    }

                    Button {
                        model.advancedExpanded.toggle()
                        if model.advancedExpanded { Task { await model.refreshOstt() } }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: model.advancedExpanded ? "chevron.down" : "chevron.right")
                                .frame(width: 12)
                            Text("More options")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(model.advancedExpanded ? "Expanded" : "Collapsed")
                    if model.advancedExpanded {
                        VStack(spacing: 0) {
                            actionsRow
                            Divider()
                            Row(done: model.permissions[.screenRecording] == true, optional: true,
                                title: Permission.screenRecording.title, detail: Permission.screenRecording.purpose) {
                                if model.permissions[.screenRecording] == true {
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
                            }
                        }
                        .padding(.horizontal, 12)
                    }
                }
            }

            HStack {
                Text("OSTT Dictation keeps running in the menu bar.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Done") {
                    model.stop()
                    close()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!model.ready)
            }
        }
        .padding(20)
        .frame(width: 520, height: 620)
    }

    private var testInstructions: String {
        if settings.holdKey != .off {
            return "Click in the box, hold \(settings.holdKey.title), speak, then release. Your words should appear here."
        }
        if let shortcut = settings.toggleShortcut {
            return "Click in the box and press \(KeyNames.describe(shortcut)) to start and stop dictation."
        }
        return "Choose a hold-to-talk key or shortcut from the menu bar to try dictation here."
    }

    @ViewBuilder private var engineProblem: some View {
        switch model.ostt {
        case .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Getting ready…").foregroundStyle(.secondary)
            }.padding(.vertical, 10)
        case .missing:
            installerRow("OSTT Dictation uses the OSTT command-line app. Install it in Terminal to continue.", button: "Install OSTT…")
        case .old(let version):
            installerRow("OSTT \(version) is installed. Dictation needs version \(Version.required) or later.", button: "Update OSTT…")
        case .broken(let message):
            installerRow(message, button: "Reinstall OSTT…")
        case .ready: EmptyView()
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
            EmptyView()
        }
    }

    private var modelDetail: String {
        if let name = model.installing { return "Installing \(name)…" }
        if let current = model.modelInfo {
            let label = current.streaming ? "\(current.model) (streaming)" : current.model
            return "\(label)\nRun ostt model in Terminal to choose or configure a model."
        }
        return "Choose a local model, or select Other Model to open ostt model in Terminal."
    }

    private func preset(_ name: String, _ id: String, _ detail: String) -> some View {
        Button("\(name) — \(detail)") { Task { await model.install(id, name: name) } }
    }

    @ViewBuilder private var actionsRow: some View {
        let missing = model.missingActions
        if case .ready = model.ostt, model.model != nil {
            Row(done: missing.isEmpty, optional: true, title: "Context-aware dictation", detail: actionsDetail) {
                if missing.isEmpty && !model.managedActions.isEmpty && !model.editing {
                    Button("Change…") { Task { await model.edit() } }
                }
            }
            if !missing.isEmpty || model.editing {
                agentForm
            } else if let result = model.saveResult {
                Text(result)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 34)
                    .padding(.bottom, 10)
            }
        } else {
            Row(done: false, optional: true, title: "Context-aware dictation", detail: "Choose a transcription model first. Plain dictation works without these options.") {
                EmptyView()
            }
        }
    }

    private var actionsDetail: String {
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

private struct Row<Accessory: View>: View {
    let done: Bool
    var optional = false
    let title: String
    let detail: String
    @ViewBuilder let accessory: () -> Accessory

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(done ? Color.green : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(optional ? "\(title) (optional)" : title).font(.body.weight(.medium))
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            accessory()
        }
        .padding(.vertical, 10)
    }
}
