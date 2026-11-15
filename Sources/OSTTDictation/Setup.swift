import AppKit
import DictateCore
import SwiftUI

/// The setup window: what dictation needs, each with a way to get it, ticked
/// off as it is granted. It opens on first launch, and later whenever
/// something required is missing.
@MainActor
final class SetupWindow {
    private var window: NSWindow?
    private let model: SetupModel

    init(onChange: @escaping () -> Void) {
        model = SetupModel(onChange: onChange)
    }

    var ready: Bool { model.ready }

    func refresh() async { await model.refreshOstt() }

    func show() {
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 600),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "OSTT Dictation"
            window.isReleasedWhenClosed = false
            let controller = NSHostingController(rootView: SetupView(model: model) { [weak window] in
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
    @Published var model: String?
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

    private let onChange: () -> Void
    private var timer: Timer?
    private var tick = 0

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

    /// Re-checks while the window is open: permissions every second, OSTT,
    /// which the user may be installing in Terminal, every few.
    func start() {
        timer?.invalidate()
        Task { await refreshOstt() }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.readPermissions()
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
        let current = await client.run(["model", "current"], timeout: 5)
        if current.status == 0 {
            model = current.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            modelError = nil
        } else {
            model = nil
            modelError = osttErrorMessage(current.stderr, fallback: "No transcription model is selected.")
        }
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
        model = nil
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

    /// Runs `command` in a new Terminal window, for OSTT's own interactive
    /// steps such as choosing a model.
    func runInTerminal(_ command: String) {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("ostt-dictate-setup.command")
        let path = Runtime.shellQuote(OsttClient.shared.environment["PATH"] ?? "/usr/bin:/bin")
        let text = "#!/bin/zsh -l\nexport PATH=\(path)\n\(command)\nsetup_status=$?\necho\nif [ $setup_status -eq 0 ]; then\n  echo 'Done. You can close this window.'\nelse\n  echo 'Setup failed. Review the error above and try again.'\nfi\n"
        do {
            try text.write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            NSWorkspace.shared.open(script)
        } catch {
            Notifier.send("Could not open Terminal", error.localizedDescription)
        }
    }
}

struct SetupView: View {
    @ObservedObject var model: SetupModel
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

            VStack(spacing: 0) {
                osttRow
                Divider()
                modelRow
                ForEach(Permission.allCases) { permission in
                    Divider()
                    Row(done: model.permissions[permission] == true, optional: !permission.required,
                        title: permission.title, detail: permission.purpose) {
                        if model.permissions[permission] != true {
                            Button("Allow…") { permission.request() }
                        }
                    }
                }
                if permissionNote {
                    Text("After allowing Screen Recording, macOS may ask you to quit and reopen OSTT Dictation.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 34)
                        .padding(.bottom, 8)
                }
                Divider()
                actionsRow
            }
            .padding(.horizontal, 12)
            .background(RoundedRectangle(cornerRadius: 8).fill(.primary.opacity(0.04)))

            Spacer(minLength: 0)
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
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var permissionNote: Bool {
        model.permissions[.screenRecording] != true
    }

    @ViewBuilder private var osttRow: some View {
        switch model.ostt {
        case .checking:
            Row(done: false, title: "OSTT", detail: "Looking for OSTT…") { ProgressView().controlSize(.small) }
        case .missing:
            if OsttClient.shared.isBundled {
                Row(done: false, title: "Transcription engine", detail: "The app is incomplete. Download OSTT Dictation again and replace the copy in Applications.") { EmptyView() }
            } else {
                Row(done: false, title: "OSTT", detail: "The speech-to-text program dictation runs. Installed with Homebrew.") {
                    Button("Install…") {
                        model.runInTerminal("""
                        if command -v brew >/dev/null; then
                          brew tap kristoferlund/ostt && brew install ostt
                        else
                          echo 'OSTT is installed with Homebrew, which is not installed. Install it from https://brew.sh, then click Install… again.'
                        fi
                        """)
                    }
                }
            }
        case .old(let version):
            if OsttClient.shared.isBundled {
                Row(done: false, title: "Transcription engine", detail: "This app includes OSTT \(version), but needs \(Version.required) or later. Download a newer OSTT Dictation app.") { EmptyView() }
            } else {
                Row(done: false, title: "OSTT", detail: "OSTT \(version) is installed; dictation needs \(Version.required) or later.") {
                    Button("Update…") { model.runInTerminal("brew update && brew upgrade ostt") }
                }
            }
        case .broken(let message):
            Row(done: false, title: "Transcription engine", detail: message) { EmptyView() }
        case .ready(let version):
            Row(done: true, title: "OSTT", detail: OsttClient.shared.isBundled ? "Included with this app · \(version)" : "OSTT \(version)") { EmptyView() }
        }
    }

    @ViewBuilder private var modelRow: some View {
        if case .ready = model.ostt {
            Row(done: model.model != nil, title: "Transcription model",
                detail: model.model ?? "Local models run offline on this Mac; cloud models need an API key.") {
                Button(model.model == nil ? "Choose…" : "Change…") {
                    if let executable = OsttClient.shared.executable {
                        model.runInTerminal(Runtime.shellQuote(executable) + " model")
                    }
                }
            }
        } else {
            Row(done: false, title: "Transcription model", detail: "Chosen after OSTT is installed.") { EmptyView() }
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
            Row(done: false, optional: true, title: "Context-aware dictation", detail: "Set up after OSTT and a model.") {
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
                Text("No agent is installed. Install and sign in to one, such as \(model.agents.filter { $0.error == nil && !$0.promptInArgs }.prefix(3).map(\.name).joined(separator: ", ")).")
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
                    Button(model.missingActions.isEmpty ? "Save" : "Add to ostt.toml") { Task { await model.save() } }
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
