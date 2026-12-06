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

    func show() {
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 600),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "OSTT Dictation"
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
    @Published var terminalTask: String?
    @Published var terminalLaunching = false
    @Published var terminalError: String?
    @Published var screenRecordingRequested = false

    private let onChange: () -> Void
    private var timer: Timer?
    private var tick = 0
    private var refreshing = false
    private var terminalSession: TerminalSetupSession?
    private var terminalGeneration = UUID()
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
        set(.ready(version.description))
        do {
            modelInfo = try await client.currentModelInfo()
            modelError = nil
            client.syncDaemon(for: modelInfo)
        } catch {
            modelInfo = nil
            modelError = error.localizedDescription
        }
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

    func openPicker(command: String = "model") {
        guard terminalTask == nil else { return }
        terminalTask = command
        terminalLaunching = true
        terminalError = nil
        let generation = UUID()
        terminalGeneration = generation
        Task {
            do {
                let session = try await TerminalSetupSession.open(arguments: [command])
                guard terminalGeneration == generation else { return }
                terminalSession = session
                terminalLaunching = false
            } catch {
                guard terminalGeneration == generation else { return }
                terminalTask = nil
                terminalLaunching = false
                terminalError = "Could not open the picker: \(error.localizedDescription) Try again."
            }
        }
    }

    func returnToPicker() {
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        NSWorkspace.shared.openApplication(at: terminal, configuration: NSWorkspace.OpenConfiguration())
    }

    /// The user explicitly confirms closing a window that never started, or a
    /// Terminal session killed before it could write its completion receipt.
    func resetPicker() {
        guard !terminalLaunching else { return }
        terminalGeneration = UUID()
        terminalSession?.removeReceipt()
        terminalSession = nil
        terminalTask = nil
        terminalError = nil
    }

    private func checkTerminalCompletion() {
        guard let session = terminalSession, let status = session.status else { return }
        session.removeReceipt()
        terminalSession = nil
        terminalTask = nil
        if status != 0 && ![129, 130, 143].contains(status) {
            terminalError = "Setup did not finish. The error is shown in the Terminal window. Choose Try Again to retry; your previous settings are kept."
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

                    DisclosureGroup("More options", isExpanded: $model.advancedExpanded) {
                        VStack(spacing: 0) {
                            actionsRow
                            Divider()
                            Row(done: model.permissions[.screenRecording] == true, optional: true,
                                title: Permission.screenRecording.title, detail: Permission.screenRecording.purpose) {
                                if model.permissions[.screenRecording] != true {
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
                    .onChange(of: model.advancedExpanded) { _, expanded in
                        if expanded { Task { await model.refreshOstt() } }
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
            engineError("The app is incomplete. Download OSTT Dictation again and replace the copy in Applications.")
        case .old(let version):
            engineError("This app includes OSTT \(version), but needs \(Version.required) or later. Download a newer OSTT Dictation app.")
        case .broken(let message):
            engineError(message)
        case .ready: EmptyView()
        }
    }

    private func engineError(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            HStack {
                Button("Check Again") { Task { await model.refreshOstt() } }
                Link("Download OSTT Dictation", destination: URL(string: "https://github.com/kristoferlund/ostt-macos-dictate/releases")!)
            }
        }.padding(.vertical, 10)
    }

    @ViewBuilder private var modelRow: some View {
        if case .ready = model.ostt {
            VStack(alignment: .leading, spacing: 6) {
                Row(done: model.model != nil, title: "Transcription model",
                    detail: model.modelInfo.map { $0.streaming ? "\($0.model) (streaming)" : $0.model }
                        ?? "Choose a local model to run on this Mac, or add an API key for a cloud provider.") {
                    if model.terminalTask != nil {
                        Button("Open Terminal") { model.returnToPicker() }
                    } else {
                        Button(model.terminalError != nil ? "Try Again" : model.model == nil ? "Choose Model…" : "Change…") {
                            model.openPicker()
                        }
                    }
                }
                if let error = model.modelError {
                    Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled)
                    Button("Show Configuration") { model.revealConfiguration() }
                }
                if let error = model.terminalError {
                    Text(error).font(.callout).foregroundStyle(.red)
                }
                if model.terminalTask != nil {
                    Button("Already closed the picker? Reset") { model.resetPicker() }
                        .buttonStyle(.link).font(.caption)
                        .disabled(model.terminalLaunching)
                }
                Text("In the picker, use ↑ ↓ to browse, Enter to activate, and Esc to return here. The window closes when you leave the picker.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Add Cloud API Key…") { model.openPicker(command: "auth") }
                    .buttonStyle(.link)
                    .disabled(model.terminalTask != nil)
            }
            .padding(.bottom, 10)
        } else {
            EmptyView()
        }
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
