import Foundation
import Testing
@testable import DictateCore

@Suite struct HoldGestureTests {
    @Test func holdingRecordsAndReleasingPastes() {
        var gesture = HoldGesture()
        #expect(gesture.press(at: 10, recording: false) == .start)
        #expect(gesture.release(at: 12) == .stop)
    }

    // Right Option is also how characters such as é and @ are typed; that must
    // never paste a recording of the keyboard.
    @Test func typingWithTheKeyHeldCancelsAndTheReleaseDoesNothing() {
        var gesture = HoldGesture()
        #expect(gesture.press(at: 10, recording: false) == .start)
        #expect(gesture.otherKey() == .cancel)
        #expect(gesture.otherKey() == nil)
        #expect(gesture.release(at: 12) == nil)
    }

    @Test func aTapCancelsInsteadOfTranscribingSilence() {
        var gesture = HoldGesture()
        #expect(gesture.press(at: 10, recording: false) == .start)
        #expect(gesture.release(at: 10.1) == .cancel)
    }

    // Started with the shortcut, a recording is stopped by press and release
    // of the hold key, however short.
    @Test func pressingDuringARecordingStartedElsewhereStopsIt() {
        var gesture = HoldGesture()
        #expect(gesture.press(at: 10, recording: true) == nil)
        #expect(gesture.release(at: 10.05) == .stop)
    }

    @Test func typingDuringARecordingStartedElsewhereLeavesItAlone() {
        var gesture = HoldGesture()
        #expect(gesture.press(at: 10, recording: true) == nil)
        #expect(gesture.otherKey() == nil)
        #expect(gesture.release(at: 11) == nil)
    }

    @Test func repeatedPressEventsAreIgnored() {
        var gesture = HoldGesture()
        #expect(gesture.press(at: 10, recording: false) == .start)
        #expect(gesture.press(at: 10.5, recording: true) == nil)
        #expect(gesture.release(at: 12) == .stop)
        #expect(gesture.release(at: 12.1) == nil)
    }

    @Test func onlyTheRightHandKeyCounts() {
        // Left Option sets the device mask 0x20, right Option 0x40.
        #expect(!HoldKey.rightOption.isDown(flags: 0x80000 | 0x20))
        #expect(HoldKey.rightOption.isDown(flags: 0x80000 | 0x40))
        #expect(!HoldKey.off.isDown(flags: UInt.max))
    }
}

@Suite struct OsttOutputTests {
    @Test func errorsLoseAnyhowLayout() {
        let stderr = """
        Error: Transcription failed

        Caused by:
            0: The model could not be loaded
            1: No such file
        """
        #expect(osttErrorMessage(stderr) == "Transcription failed\nThe model could not be loaded\nNo such file")
    }

    @Test func usageErrorsAndFallback() {
        #expect(osttErrorMessage("error: unexpected argument '--x' found\n\nUsage: ostt") == "unexpected argument '--x' found")
        #expect(osttErrorMessage("", fallback: "Transcription failed.") == "Transcription failed.")
        #expect(osttErrorMessage("warning\nlast words\n\n") == "last words")
    }

    @Test func versionDecidesWhetherOsttCanBeUsed() throws {
        #expect(try #require(Version("ostt 0.0.32")) >= Version.required)
        #expect(try #require(Version("ostt 0.1.0")) >= Version.required)
        #expect(try #require(Version("ostt 0.0.31")) < Version.required)
        #expect(Version("ostt") == nil)
    }

    // Agents that take the prompt as an argument expose dictation to other
    // local users, so they are not offered; nor are ones OSTT reports broken.
    @Test func onlyStdinAgentsAreOffered() throws {
        let json = """
        [{"id":"claude-code","name":"Claude Code","installed":true,"images":true,"path":"/bin/claude","prompt_in_args":false},
         {"id":"copilot","name":"GitHub Copilot","installed":true,"images":true,"path":"/bin/copilot","prompt_in_args":true},
         {"id":"codex-cli","name":"Codex","installed":false,"images":true,"prompt_in_args":false},
         {"id":"mine","error":"invalid agent"}]
        """
        let agents = try JSONDecoder().decode([Agent].self, from: Data(json.utf8))
        #expect(agents.filter(\.offered).map(\.id) == ["claude-code"])
    }

    @Test func pastedTextDropsOnlyTheFinalNewlines() {
        #expect(pastedText("Hello\nthere\r\n") == "Hello\nthere")
        #expect(pastedText("  indented\n\n") == "  indented")
    }
}

@Suite struct ActionTemplateTests {
    @Test func filledActionsAreTomlThatNamesTheAgent() throws {
        let action = try #require(ActionTemplate.fill("clean", tool: "claude-code", model: "haiku", binary: #"/Users/a "b"/c\d"#))
        #expect(action.contains(#"tool = "claude-code""#))
        #expect(action.contains(#"model = "haiku""#))
        #expect(action.contains(#"tool_binary = "/Users/a \"b\"/c\\d""#))
        #expect(!action.contains("@"))
        #expect(ActionTemplate.fill("other", tool: "x", model: "y", binary: "z") == nil)
    }

    @Test func modelNamesThatCouldBreakTheConfigAreRefused() {
        #expect(ActionTemplate.isValidModel("anthropic/claude-haiku-4.5"))
        #expect(!ActionTemplate.isValidModel("haiku\"\nevil = 1"))
        #expect(!ActionTemplate.isValidModel(""))
    }

    // The setup shows which agent and model its actions use, read back from
    // ostt.toml, so values with quotes and backslashes must survive.
    @Test func actionsTheSetupWroteAreFoundWithTheirAgent() throws {
        let block = try #require(ActionTemplate.fill("ghostwriter", tool: "opencode", model: "openai/gpt-5.5",
                                                     binary: #"/Users/a "b"/c\d"#))
        let config = "[model]\nid = \"x\"\n\n\(block)\n"
        let written = try #require(ActionTemplate.written("ghostwriter", in: config))
        #expect(written.tool == "opencode")
        #expect(written.model == "openai/gpt-5.5")
        #expect(written.binary == #"/Users/a "b"/c\d"#)
        #expect(ActionTemplate.written("clean", in: config) == nil)
    }

    // Changing the agent rewrites only the setup's own actions, in place, and
    // never an action the user has edited: their changes would be lost.
    @Test func changingTheAgentReplacesOnlyUntouchedActions() throws {
        let ghostwriter = try #require(ActionTemplate.fill("ghostwriter", tool: "claude-code", model: "haiku", binary: "/c"))
        let clean = try #require(ActionTemplate.fill("clean", tool: "claude-code", model: "haiku", binary: "/c"))
        let edited = clean.replacingOccurrences(of: "drop filler words", with: "keep filler words")
        let config = "[model]\nid = \"x\"\n\n\(ghostwriter)\n\n# mine\n\n\(edited)\n"

        let result = ActionTemplate.applying(["ghostwriter"], to: config, tool: "opencode", model: "o/m", binary: "/o")
        #expect(ActionTemplate.written("ghostwriter", in: result)?.tool == "opencode")
        #expect(result.hasPrefix("[model]\nid = \"x\"\n\n"))
        #expect(result.hasSuffix("\n\n# mine\n\n\(edited)\n"))
        #expect(ActionTemplate.written("clean", in: result) == nil)
    }

    @Test func missingActionsAreAppended() {
        let result = ActionTemplate.applying(ActionTemplate.ids, to: "[model]\n", tool: "pi", model: "m", binary: "/p")
        #expect(ActionTemplate.ids.allSatisfy { ActionTemplate.written($0, in: result)?.model == "m" })
    }

    // The user's config is kept as written; the actions only follow it.
    @Test func appendingKeepsTheConfig() {
        let config = "[model]\nid = \"x\"" // no final newline
        let result = ActionTemplate.appending(["A", "B"], to: config)
        #expect(result == "[model]\nid = \"x\"\n\nA\n\nB\n")
        #expect(result.hasPrefix(config))
    }
}
