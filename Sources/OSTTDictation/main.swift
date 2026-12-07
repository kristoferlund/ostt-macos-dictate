import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings = Settings()
    private lazy var dictation = Dictation(settings: settings)
    private lazy var hotkeys = Hotkeys(dictation: dictation, settings: settings)
    private let updater = Updater()
    private lazy var setup = SetupWindow(settings: settings, hotkeys: hotkeys) { [weak self] in self?.menuBar?.show(self?.dictation.phase ?? .idle) }
    private var menuBar: MenuBar?

    func applicationDidFinishLaunching(_ notification: Notification) {
        TerminalSetupSession.cleanupStaleSessions()
        menuBar = MenuBar(dictation: dictation, settings: settings, updater: updater) { [weak self] in
            self?.setup.show()
        }
        dictation.onPhaseChange = { [weak self] phase in
            self?.menuBar?.show(phase)
            self?.hotkeys.escapeCancels(phase == .recording || phase == .transcribing)
        }
        dictation.needsSetup = { [weak self] in self?.setup.show() }
        hotkeys.install()
        updater.start()
        Task {
            await setup.refresh()
            if !settings.setupSeen || !setup.ready {
                settings.setupSeen = true
                setup.show()
            }
        }
    }

    /// Opening the app again, from the Finder or Spotlight, shows the setup.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        setup.show()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        setup.cancelDownload()
        dictation.cancel()
        OsttClient.shared.stopManagedDaemonSync()
    }
}

MainActor.assumeIsolated {
    let delegate = AppDelegate()
    NSApplication.shared.delegate = delegate
    NSApplication.shared.run()
}
