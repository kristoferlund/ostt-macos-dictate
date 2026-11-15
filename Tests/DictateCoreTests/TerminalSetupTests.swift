import Foundation
import Testing
@testable import DictateCore

@Suite struct TerminalSetupTests {
    @Test func anUnconfiguredCliIsNotMistakenForAReadyModel() {
        #expect(selectedModelID("No model selected.\n") == nil)
        #expect(selectedModelID("") == nil)
        #expect(selectedModelID("whisper/") == nil)
        #expect(selectedModelID("/turbo") == nil)
        #expect(selectedModelID("openai/one\nopenai/two") == nil)
        #expect(selectedModelID("whisper/turbo\n") == "whisper/turbo")
        #expect(selectedModelID("berget/KBLab/kb-whisper-large\n") == "berget/KBLab/kb-whisper-large")
    }

    @Test func thePickerClosesItsOwnWindowOnSuccessButKeepsErrorsVisible() throws {
        let profile = TerminalSetup.profile(script: URL(fileURLWithPath: "/Users/a b/choose-model.command"))
        #expect(profile["shellExitAction"] as? Int == 1)
        #expect(profile["RunCommandAsShell"] as? Bool == true)
        #expect(profile["CommandString"] as? String == "/bin/zsh -f '/Users/a b/choose-model.command'")
        #expect(profile["ShouldRestoreContent"] as? Bool == false)
        #expect(PropertyListSerialization.propertyList(profile, isValidFor: .xml))
    }

    @Test(arguments: [0, 1, 130])
    func launcherReportsTheActualOutcomeWithoutLeakingSecrets(status: Int) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let completion = directory.appendingPathComponent("result ' quoted")
        let source = TerminalSetup.script(executable: "/bin/zsh", arguments: ["-f", "-c", "exit \(status)"],
                                          environment: ["PATH": "/usr/bin:/bin", "API_KEY": "must-not-be-written"],
                                          completion: completion)
        #expect(!source.contains("must-not-be-written"))
        #expect(source.contains("unset XDG_CONFIG_HOME"))
        let script = directory.appendingPathComponent("launcher")
        try source.write(to: script, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-f", script.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == Int32(status))
        #expect(try String(contentsOf: completion, encoding: .utf8) == "\(status)\n")
    }
}
