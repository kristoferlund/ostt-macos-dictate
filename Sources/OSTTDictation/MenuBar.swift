import AppKit
import Carbon.HIToolbox
import Combine
import DictateCore
import SwiftUI

/// The OSTT waveform in the menu bar. It shows the dictation's state; clicking it
/// opens the card with the per-app settings and the keys.
@MainActor
final class MenuBar: NSObject, NSPopoverDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()
    private let card: CardModel
    /// Closes the card on a click in another app or on the desktop, which a
    /// transient popover in a menu bar app does not always notice.
    private var outsideClickMonitor: Any?
    private var update: AvailableUpdate?
    private var updateWatch: AnyCancellable?

    init(dictation: Dictation, settings: Settings, updater: Updater, showSetup: @escaping () -> Void) {
        card = CardModel(dictation: dictation, settings: settings, updater: updater, showSetup: showSetup)
        super.init()
        updateWatch = updater.$available.sink { [weak self] update in
            guard let self else { return }
            self.update = update
            self.show(self.card.dictation.phase)
        }
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: CardView(model: card))
        item.button?.target = self
        item.button?.action = #selector(click)
        show(dictation.phase)
    }

    func show(_ phase: Dictation.Phase) {
        guard let button = item.button else { return }
        let image: NSImage?
        switch phase {
        case .idle:
            button.toolTip = update.map { "OSTT Dictation · version \($0.version) is available" } ?? "OSTT Dictation"
            image = Self.waveform(recording: false, update: update != nil)
        case .recording:
            button.toolTip = "Recording"
            image = Self.waveform(recording: true, update: false)
        case .transcribing:
            button.toolTip = "Transcribing"
            image = NSImage(systemSymbolName: "hourglass", accessibilityDescription: button.toolTip)
        case .failed(let message):
            button.toolTip = message
            image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: message)
        }
        image?.accessibilityDescription = button.toolTip
        button.image = image
        if case .failed = phase {
            button.contentTintColor = .systemOrange
        } else {
            button.contentTintColor = nil
        }
    }

    /// The five bars from AppIcon.svg, without the tile, aligned to menu-bar pixels.
    private static func waveform(recording: Bool, update: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            (recording ? NSColor.systemRed : NSColor.black).setFill()
            for (index, height) in [6, 12, 16, 12, 6].enumerated() {
                let bar = NSRect(x: CGFloat(index * 4), y: rect.midY - CGFloat(height) / 2,
                                 width: 2, height: CGFloat(height))
                NSBezierPath(roundedRect: bar, xRadius: 1, yRadius: 1).fill()
            }
            if update {
                NSBezierPath(ovalIn: NSRect(x: 14, y: 14, width: 4, height: 4)).fill()
            }
            return true
        }
        image.isTemplate = !recording
        return image
    }

    @objc private func click() {
        guard let button = item.button else { return }
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        card.reload()
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        if outsideClickMonitor == nil {
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.popover.performClose(nil) }
            }
        }
    }

    func popoverDidClose(_ notification: Notification) {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }
}

/// An app in the card: one that is running, or one with a setting.
struct AppRow: Identifiable {
    let id: String
    let name: String
    let icon: NSImage?
}

@MainActor
final class CardModel: ObservableObject {
    let dictation: Dictation
    let settings: Settings
    let updater: Updater
    let showSetup: () -> Void

    @Published var apps: [AppRow] = []
    @Published var actions: [ProcessAction] = []
    @Published var actionsError: String?
    @Published var expanded: String?
    @Published var actionsLoaded = false
    @Published var selectedModel: String?
    private var forwarding: [AnyCancellable] = []

    init(dictation: Dictation, settings: Settings, updater: Updater, showSetup: @escaping () -> Void) {
        self.dictation = dictation
        self.settings = settings
        self.updater = updater
        self.showSetup = showSetup
        // The card redraws when the settings or the dictation's phase change,
        // not on every input level while recording.
        forwarding = [
            settings.objectWillChange.sink { [weak self] in self?.objectWillChange.send() },
            dictation.$phase.sink { [weak self] _ in self?.objectWillChange.send() },
            updater.objectWillChange.sink { [weak self] in self?.objectWillChange.send() },
        ]
    }

    var ready: Bool {
        OsttClient.shared.executable != nil && selectedModel != nil
            && Permission.allCases.filter(\.required).allSatisfy(\.granted)
    }

    var hasDictationActions: Bool {
        ActionTemplate.ids.allSatisfy { id in actions.contains { $0.id == id } }
    }

    func reload() {
        let running = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.bundleIdentifier != nil && $0.bundleIdentifier != Bundle.main.bundleIdentifier
        }
        var rows: [String: AppRow] = [:]
        for app in running {
            guard let id = app.bundleIdentifier else { continue }
            rows[id] = AppRow(id: id, name: app.localizedName ?? id, icon: app.icon)
        }
        for id in settings.apps.keys where rows[id] == nil {
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
            let name = url.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? id
            rows[id] = AppRow(id: id, name: name, icon: url.map { NSWorkspace.shared.icon(forFile: $0.path) })
        }
        // Apps with a setting first, then by name.
        apps = rows.values.sorted {
            let a = settings.apps[$0.id] != nil, b = settings.apps[$1.id] != nil
            return a != b ? a : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        Task {
            await OsttClient.shared.prepare()
            do {
                let info = try await OsttClient.shared.currentModelInfo()
                selectedModel = info?.model
                OsttClient.shared.syncDaemon(for: info)
            } catch {
                // Keep the current daemon running on transient lookup errors.
                selectedModel = nil
            }
            do {
                actions = try await OsttClient.shared.actions()
                actionsError = nil
            } catch {
                actions = []
                actionsError = error.localizedDescription
            }
            actionsLoaded = true
        }
    }

    func setting(_ app: String) -> AppSetting? { settings.apps[app] }

    func actionName(_ app: String) -> String {
        guard let setting = settings.apps[app] else { return "Plain transcription" }
        let name = actions.first { $0.id == setting.action }?.name ?? setting.action
        return setting.screenshot ? "\(name), with screenshot" : name
    }

    func choose(_ action: String?, for app: String) {
        if let action {
            // Refuse selecting actions that are broken or pass dictated words in argv.
            if let found = actions.first(where: { $0.id == action }),
               found.error != nil || found.promptInArgs {
                return
            }
            let screenshot = settings.apps[app]?.screenshot ?? false
            settings.apps[app] = AppSetting(action: action, screenshot: screenshot)
        } else {
            settings.apps[app] = nil
        }
    }

    func setScreenshot(_ on: Bool, for app: String) {
        guard var setting = settings.apps[app] else { return }
        setting.screenshot = on
        settings.apps[app] = setting
        if on && !Permission.screenRecording.granted { Permission.screenRecording.request() }
    }
}

struct CardView: View {
    @ObservedObject var model: CardModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if !model.ready {
                Button { model.showSetup() } label: {
                    Label("Finish the setup to start dictating", systemImage: "exclamationmark.triangle.fill")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.orange)
                .padding(12)
                Divider()
            }
            if let update = model.updater.available {
                HStack {
                    Label("Version \(update.version) is available", systemImage: "arrow.down.circle")
                    Spacer()
                    Button("Download…") { model.updater.openReleasePage() }
                }
                .padding(12)
                Divider()
            }
            appsSection
            Divider()
            footer
        }
        .frame(width: 340)
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("OSTT Dictation").font(.headline)
                Text(status).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            if model.dictation.phase == .recording || model.dictation.phase == .transcribing {
                Button("Cancel") { model.dictation.cancel() }
            }
        }
        .padding(12)
    }

    private var status: String {
        switch model.dictation.phase {
        case .idle:
            let key = model.settings.holdKey
            let shortcut = model.settings.toggleShortcut.map(KeyNames.describe)
            if key != .off, let shortcut { return "Hold \(key.title) to talk, or press \(shortcut)." }
            if key != .off { return "Hold \(key.title) to talk." }
            if let shortcut { return "Press \(shortcut) to start and stop." }
            return "Choose a key below to dictate with."
        case .recording: return "Recording"
        case .transcribing: return "Transcribing"
        case .failed(let message): return message
        }
    }

    private var appsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Apps").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.top, 12)
            if let error = model.actionsError {
                Text(error).font(.subheadline).foregroundStyle(.red).padding(.horizontal, 12)
            } else if model.actionsLoaded && !model.hasDictationActions {
                Button("Add Ghostwriter and Text cleanup…") { model.showSetup() }
                    .buttonStyle(.link)
                    .font(.subheadline)
                    .padding(.horizontal, 12)
            }
            if model.apps.isEmpty {
                Text("Open an app to choose its dictation settings here.")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(model.apps) { app in AppRowView(model: model, app: app) }
                    }
                }
                // NSPopover measures its hosting view at its ideal size. A
                // ScrollView with just a maximum height can collapse to zero.
                .frame(height: model.expanded == nil ? min(220, CGFloat(model.apps.count) * 46) : 220)
            }
        }
        .padding(.bottom, 8)
    }

    private var footer: some View {
        HStack {
            Spacer()
            footerButton("questionmark.circle", "Help: open the OSTT docs in your browser") {
                NSWorkspace.shared.open(URL(string: "https://ostt.ai/guide/getting-started")!)
            }
            footerButton("gearshape", "Setup and settings") { model.showSetup() }
            footerButton("power", "Quit OSTT Dictation") { NSApp.terminate(nil) }
        }
        .padding(12)
    }

    private func footerButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15)).frame(width: 24, height: 24)
        }
        .buttonStyle(.borderless)
        .help(label)
        .accessibilityLabel(label)
    }
}

private struct AppRowView: View {
    @ObservedObject var model: CardModel
    let app: AppRow

    private var expanded: Bool { model.expanded == app.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { model.expanded = expanded ? nil : app.id }
            } label: {
                HStack(spacing: 8) {
                    Image(nsImage: app.icon ?? NSImage()).resizable().frame(width: 20, height: 20)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(app.name).lineLimit(1)
                        Text(model.actionName(app.id)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded { options.padding(.leading, 28) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(expanded ? Color.primary.opacity(0.05) : .clear)
    }

    private var options: some View {
        let setting = model.setting(app.id)
        let current = model.actions.first { $0.id == setting?.action }
        let usableActions = model.actions.filter { $0.error == nil && !$0.promptInArgs }
        let currentUnusable = current.flatMap { ($0.error != nil || $0.promptInArgs) ? $0 : nil }
        return VStack(alignment: .leading, spacing: 4) {
            Picker("", selection: Binding(get: { setting?.action ?? "" },
                                          set: { model.choose($0.isEmpty ? nil : $0, for: app.id) })) {
                Text("Plain transcription").tag("")
                ForEach(usableActions) { action in
                    Text(action.name).tag(action.id)
                }
                if let currentUnusable {
                    Text("\(currentUnusable.name) (not usable)").tag(currentUnusable.id)
                }
                // A setting for an action that is no longer in ostt.toml.
                if let setting, current == nil {
                    Text("\(setting.action) (missing)").tag(setting.action)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()

            if let setting, let current, currentUnusable == nil {
                Toggle("Send a screenshot of the window", isOn: Binding(get: { setting.screenshot },
                                                                       set: { model.setScreenshot($0, for: app.id) }))
                    .toggleStyle(.checkbox)
                    .disabled(!current.images)
                if !current.images {
                    Text("This action's agent takes no images.").font(.subheadline).foregroundStyle(.secondary)
                } else if setting.screenshot && !Permission.screenRecording.granted {
                    Text("Allow Screen Recording in Setup, then quit and reopen OSTT Dictation.")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                } else if let description = current.description {
                    Text(description).font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.bottom, 4)
    }
}

/// The hold-to-talk key and the start/stop shortcut.
struct KeysSection: View {
    @ObservedObject var settings: Settings
    let hotkeys: Hotkeys

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
            GridRow {
                Text("Hold to talk")
                Picker("", selection: $settings.holdKey) {
                    ForEach(HoldKey.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .frame(width: Self.controlWidth)
            }
            if settings.holdKey != .off {
                GridRow {
                    Text("")
                    Toggle("Tap to start and stop", isOn: $settings.tapToggles)
                        .help("A quick tap starts dictation and the next tap stops it. Holding still records until you release. The key keeps working for shortcuts and characters.")
                }
            }
            GridRow {
                Text("Start/stop")
                ShortcutRecorder(shortcut: Binding(get: { settings.toggleShortcut }, set: {
                    settings.toggleShortcut = $0
                    hotkeys.registerShortcut()
                }), width: Self.controlWidth)
            }
            if settings.holdKey == .fn {
                Text("Set Keyboard > Press 🌐 key to \"Do Nothing\" in System Settings, or Fn also opens the emoji picker.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .gridCellColumns(2)
            }
        }
    }

    /// Both keys' controls, so they line up.
    static let controlWidth: CGFloat = 170
}

/// Click, then press the shortcut. Esc stops recording one, Delete clears it.
struct ShortcutRecorder: View {
    @Binding var shortcut: Shortcut?
    let width: CGFloat
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            Button {
                recording ? stop() : start()
            } label: {
                Text(recording ? "Press a shortcut…" : shortcut.map(KeyNames.describe) ?? "Record shortcut")
                    .frame(maxWidth: .infinity)
            }
            .frame(width: width)
            if shortcut != nil && !recording {
                Button { shortcut = nil } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Clear")
            }
        }
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        CarbonHotkeys.shared.suspend(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            switch Int(event.keyCode) {
            case kVK_Escape where flags.isEmpty:
                stop()
            case kVK_Delete where flags.isEmpty, kVK_ForwardDelete where flags.isEmpty:
                shortcut = nil
                stop()
            default:
                var modifiers: UInt32 = 0
                if flags.contains(.command) { modifiers |= Shortcut.command }
                if flags.contains(.option) { modifiers |= Shortcut.option }
                if flags.contains(.control) { modifiers |= Shortcut.control }
                if flags.contains(.shift) { modifiers |= Shortcut.shift }
                // Without ⌘, ⌃ or ⌥ a shortcut would take a key used for typing.
                guard modifiers & ~Shortcut.shift != 0 || KeyNames.isFunctionKey(event.keyCode) else {
                    NSSound.beep()
                    return nil
                }
                shortcut = Shortcut(keyCode: UInt32(event.keyCode), modifiers: modifiers)
                stop()
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording {
            recording = false
            CarbonHotkeys.shared.suspend(false)
        }
    }
}
