import XCTest
@testable import DictateCore

final class HoldGestureTests: XCTestCase {
    func testHoldingRecordsAndReleasingPastes() {
        var gesture = HoldGesture()
        XCTAssertEqual(gesture.press(at: 10, recording: false), .start)
        XCTAssertEqual(gesture.release(at: 12), .stop)
    }

    // Right Option is also how characters such as é and @ are typed; that must
    // never paste a recording of the keyboard.
    func testTypingWithTheKeyHeldCancelsAndTheReleaseDoesNothing() {
        var gesture = HoldGesture()
        XCTAssertEqual(gesture.press(at: 10, recording: false), .start)
        XCTAssertEqual(gesture.otherKey(), .cancel)
        XCTAssertNil(gesture.otherKey())
        XCTAssertNil(gesture.release(at: 12))
    }

    func testATapCancelsInsteadOfTranscribingSilence() {
        var gesture = HoldGesture()
        XCTAssertEqual(gesture.press(at: 10, recording: false), .start)
        XCTAssertEqual(gesture.release(at: 10.1), .cancel)
    }

    // Started with the shortcut, a recording is stopped by press and release
    // of the hold key, however short.
    func testPressingDuringARecordingStartedElsewhereStopsIt() {
        var gesture = HoldGesture()
        XCTAssertNil(gesture.press(at: 10, recording: true))
        XCTAssertEqual(gesture.release(at: 10.05), .stop)
    }

    func testTypingDuringARecordingStartedElsewhereLeavesItAlone() {
        var gesture = HoldGesture()
        XCTAssertNil(gesture.press(at: 10, recording: true))
        XCTAssertNil(gesture.otherKey())
        XCTAssertNil(gesture.release(at: 11))
    }

    func testRepeatedPressEventsAreIgnored() {
        var gesture = HoldGesture()
        XCTAssertEqual(gesture.press(at: 10, recording: false), .start)
        XCTAssertNil(gesture.press(at: 10.5, recording: true))
        XCTAssertEqual(gesture.release(at: 12), .stop)
        XCTAssertNil(gesture.release(at: 12.1))
    }

    func testOnlyTheRightHandKeyCounts() {
        // Left Option sets the device mask 0x20, right Option 0x40.
        XCTAssertFalse(HoldKey.rightOption.isDown(flags: 0x80000 | 0x20))
        XCTAssertTrue(HoldKey.rightOption.isDown(flags: 0x80000 | 0x40))
        XCTAssertFalse(HoldKey.off.isDown(flags: UInt.max))
    }
}

final class OsttOutputTests: XCTestCase {
    func testErrorsLoseAnyhowLayout() {
        let stderr = """
        Error: Transcription failed

        Caused by:
            0: The model could not be loaded
            1: No such file
        """
        XCTAssertEqual(osttErrorMessage(stderr), "Transcription failed\nThe model could not be loaded\nNo such file")
    }

    func testUsageErrorsAndFallback() {
        XCTAssertEqual(osttErrorMessage("error: unexpected argument '--x' found\n\nUsage: ostt"), "unexpected argument '--x' found")
        XCTAssertEqual(osttErrorMessage("", fallback: "Transcription failed."), "Transcription failed.")
        XCTAssertEqual(osttErrorMessage("warning\nlast words\n\n"), "last words")
    }

    func testVersionDecidesWhetherOsttCanBeUsed() {
        XCTAssertGreaterThanOrEqual(Version("ostt 0.0.32")!, Version.required)
        XCTAssertGreaterThanOrEqual(Version("ostt 0.1.0")!, Version.required)
        XCTAssertLessThan(Version("ostt 0.0.31")!, Version.required)
        XCTAssertNil(Version("ostt"))
    }

    // Agents that take the prompt as an argument expose dictation to other
    // local users, so they are not offered; nor are ones OSTT reports broken.
    func testOnlyStdinAgentsAreOffered() throws {
        let json = """
        [{"id":"claude-code","name":"Claude Code","installed":true,"images":true,"path":"/bin/claude","prompt_in_args":false},
         {"id":"copilot","name":"GitHub Copilot","installed":true,"images":true,"path":"/bin/copilot","prompt_in_args":true},
         {"id":"codex-cli","name":"Codex","installed":false,"images":true,"prompt_in_args":false},
         {"id":"mine","error":"invalid agent"}]
        """
        let agents = try JSONDecoder().decode([Agent].self, from: Data(json.utf8))
        XCTAssertEqual(agents.filter(\.offered).map(\.id), ["claude-code"])
    }

    func testPastedTextDropsOnlyTheFinalNewlines() {
        XCTAssertEqual(pastedText("Hello\nthere\r\n"), "Hello\nthere")
        XCTAssertEqual(pastedText("  indented\n\n"), "  indented")
    }
}

final class ActionTemplateTests: XCTestCase {
    func testFilledActionsAreTomlThatNamesTheAgent() {
        let action = ActionTemplate.fill("clean", tool: "claude-code", model: "haiku", binary: #"/Users/a "b"/c\d"#)!
        XCTAssertTrue(action.contains(#"tool = "claude-code""#))
        XCTAssertTrue(action.contains(#"model = "haiku""#))
        XCTAssertTrue(action.contains(#"tool_binary = "/Users/a \"b\"/c\\d""#))
        XCTAssertFalse(action.contains("@"))
        XCTAssertNil(ActionTemplate.fill("other", tool: "x", model: "y", binary: "z"))
    }

    func testModelNamesThatCouldBreakTheConfigAreRefused() {
        XCTAssertTrue(ActionTemplate.isValidModel("anthropic/claude-haiku-4.5"))
        XCTAssertFalse(ActionTemplate.isValidModel("haiku\"\nevil = 1"))
        XCTAssertFalse(ActionTemplate.isValidModel(""))
    }

    // The user's config is kept as written; the actions only follow it.
    func testAppendingKeepsTheConfig() {
        let config = "[model]\nid = \"x\"" // no final newline
        let result = ActionTemplate.appending(["A", "B"], to: config)
        XCTAssertEqual(result, "[model]\nid = \"x\"\n\nA\n\nB\n")
        XCTAssertTrue(result.hasPrefix(config))
    }
}
