import Foundation
import Testing
@testable import DictateCore

@Suite struct StreamSessionTests {
    @Test func liveTypingTypesCommittedDeltasAndFinalSuffix() {
        var typer = StreamLiveTyper(liveTyping: true, hasAction: false)
        var typedChunks: [String] = []

        typer.handle(.partial(committed: "Hello", tentative: " wor"), focusMatches: { true }) { delta in
            typedChunks.append(delta)
            return true
        }
        typer.handle(.partial(committed: "Hello world", tentative: ""), focusMatches: { true }) { delta in
            typedChunks.append(delta)
            return true
        }
        typer.handle(.final(TranscriptionOutput(text: "Hello world.\n")), focusMatches: { true }) { _ in true }

        #expect(typedChunks == ["Hello", " world"])
        #expect(typer.finalize(focusState: .matched) == .typeSuffix(text: "."))
    }

    /// Anything else has to stop the recording at once, or you keep talking to
    /// a dictation that has failed.
    @Test func onlyARefusedStreamWithNothingTypedIsTranscribedInstead() {
        let refused = #"{"error":{"kind":"streaming_not_supported","message":"No streaming.","causes":[]}}"#
        let failed = #"{"error":{"kind":"transcription_failed","message":"The model failed.","causes":[]}}"#
        var typer = StreamLiveTyper(liveTyping: true, hasAction: false)
        #expect(typer.canTranscribeInstead(status: 1, stderr: refused))
        #expect(!typer.canTranscribeInstead(status: 1, stderr: failed))
        #expect(!typer.canTranscribeInstead(status: 137, stderr: ""))
        #expect(!typer.canTranscribeInstead(status: 0, stderr: ""))
        typer.handle(.partial(committed: "Hello", tentative: ""), focusMatches: { true }) { _ in true }
        #expect(!typer.canTranscribeInstead(status: 1, stderr: refused))
    }

    @Test func trailingWhitespaceOnPartialDoesNotFreezePunctuation() {
        var typer = StreamLiveTyper(liveTyping: true, hasAction: false)
        var typedChunks: [String] = []

        typer.handle(.partial(committed: "Hello ", tentative: ""), focusMatches: { true }) { delta in
            typedChunks.append(delta)
            return true
        }
        typer.handle(.partial(committed: "Hello, world ", tentative: ""), focusMatches: { true }) { delta in
            typedChunks.append(delta)
            return true
        }
        typer.handle(.final(TranscriptionOutput(text: "Hello, world!")), focusMatches: { true }) { _ in true }

        #expect(typedChunks == ["Hello", ", world"])
        #expect(typer.finalize(focusState: .matched) == .typeSuffix(text: "!"))
    }

    @Test func unicodeCasefoldLengthChangeSlicesSuffixAccurately() {
        #expect(StreamLiveTyper.remainingSuffix(finalText: "İstanbul world", typed: "i\u{0307}stanbul") == " world")
        #expect(StreamLiveTyper.remainingSuffix(finalText: "  Hello, world!", typed: "hello") == ", world!")
    }

    @Test func divergedFinalTextNeverDuplicatesAlreadyTypedWords() {
        #expect(StreamLiveTyper.remainingSuffix(finalText: "Completely rewritten", typed: "Hello world") == "")
    }

    @Test func focusLeaveAndReturnMidStreamPausesThenCatchesUpLive() {
        var typer = StreamLiveTyper(liveTyping: true, hasAction: false)
        var typedChunks: [String] = []
        var focused = true

        typer.handle(.partial(committed: "First", tentative: ""), focusMatches: { focused }) { delta in
            typedChunks.append(delta)
            return true
        }
        focused = false
        typer.handle(.partial(committed: "First second", tentative: ""), focusMatches: { focused }) { delta in
            typedChunks.append(delta)
            return true
        }
        focused = true
        typer.handle(.partial(committed: "First second third", tentative: ""), focusMatches: { focused }) { delta in
            typedChunks.append(delta)
            return true
        }
        typer.handle(.final(TranscriptionOutput(text: "First second third.")), focusMatches: { focused }) { _ in true }

        #expect(typedChunks == ["First", " second third"])
        #expect(typer.finalize(focusState: .matched) == .typeSuffix(text: "."))
    }

    @Test func focusLeaveBeforeFirstChunkAndReturnMidStreamCatchesUp() {
        var typer = StreamLiveTyper(liveTyping: true, hasAction: false)
        var typedChunks: [String] = []
        var focused = false

        typer.handle(.partial(committed: "First", tentative: ""), focusMatches: { focused }) { delta in
            typedChunks.append(delta)
            return true
        }
        focused = true
        typer.handle(.partial(committed: "First second", tentative: ""), focusMatches: { focused }) { delta in
            typedChunks.append(delta)
            return true
        }
        typer.handle(.final(TranscriptionOutput(text: "First second")), focusMatches: { focused }) { _ in true }

        #expect(typedChunks == ["First second"])
        #expect(typer.finalize(focusState: .matched) == .done)
    }

    @Test func focusLeaveAndReturnBeforeStopTypesRemainingSuffix() {
        var typer = StreamLiveTyper(liveTyping: true, hasAction: false)
        var typedChunks: [String] = []

        typer.handle(.partial(committed: "First", tentative: ""), focusMatches: { true }) { delta in
            typedChunks.append(delta)
            return true
        }
        typer.handle(.partial(committed: "First second", tentative: ""), focusMatches: { false }) { delta in
            typedChunks.append(delta)
            return true
        }
        typer.handle(.final(TranscriptionOutput(text: "First second third")), focusMatches: { true }) { _ in true }

        #expect(typedChunks == ["First"])
        #expect(typer.finalize(focusState: .matched) == .typeSuffix(text: " second third"))
    }

    @Test func focusChangeBeforeFinalSuffixCopiesFullText() {
        var typer = StreamLiveTyper(liveTyping: true, hasAction: false)
        typer.handle(.partial(committed: "First", tentative: ""), focusMatches: { true }) { _ in true }
        typer.handle(.final(TranscriptionOutput(text: "First second")), focusMatches: { false }) { _ in true }

        #expect(typer.finalize(focusState: .changed) == .clipboardFocusChanged(text: "First second"))
    }

    @Test func unverifiedFocusAtFinalCopiesInsteadOfTypingSuffix() {
        var typer = StreamLiveTyper(liveTyping: true, hasAction: false)
        typer.handle(.partial(committed: "First", tentative: ""), focusMatches: { true }) { _ in true }
        typer.handle(.final(TranscriptionOutput(text: "First second")), focusMatches: { false }) { _ in true }

        #expect(typer.finalize(focusState: .unverified) == .clipboardUnverifiedWindow(text: "First second"))
    }

    @Test func processingActionDisablesLiveTypingEvenWhenEnabled() {
        var typer = StreamLiveTyper(liveTyping: true, hasAction: true)
        var typedAny = false
        typer.handle(.partial(committed: "raw words", tentative: ""), focusMatches: { true }) { _ in
            typedAny = true
            return true
        }
        typer.handle(.final(TranscriptionOutput(text: "Cleaned words.")), focusMatches: { true }) { _ in true }

        #expect(!typedAny)
        #expect(typer.finalize(focusState: .matched) == .deliver(text: "Cleaned words.", processError: nil))
    }

    @Test func backgroundStreamingSkipsLiveTypingAndDeliversFullText() {
        var typer = StreamLiveTyper(liveTyping: false, hasAction: false)
        var typedAny = false
        typer.handle(.partial(committed: "Hello", tentative: ""), focusMatches: { true }) { _ in
            typedAny = true
            return true
        }
        typer.handle(.final(TranscriptionOutput(text: "Hello world")), focusMatches: { true }) { _ in true }

        #expect(!typedAny)
        #expect(typer.finalize(focusState: .matched) == .deliver(text: "Hello world", processError: nil))
    }

    @Test func typingFailureOnFirstChunkFallsBackToDeliveringFullText() {
        var typer = StreamLiveTyper(liveTyping: true, hasAction: false)
        typer.handle(.partial(committed: "Hello", tentative: ""), focusMatches: { true }) { _ in false }
        typer.handle(.final(TranscriptionOutput(text: "Hello world")), focusMatches: { true }) { _ in true }

        #expect(typer.typed.isEmpty)
        #expect(typer.typingFailed)
        #expect(typer.finalize(focusState: .matched) == .deliver(text: "Hello world", processError: nil))
    }

    @Test func typingFailureMidStreamPastesOnlyUntypedSuffix() {
        var typer = StreamLiveTyper(liveTyping: true, hasAction: false)
        var calls = 0
        typer.handle(.partial(committed: "Hello", tentative: ""), focusMatches: { true }) { _ in
            calls += 1
            return true
        }
        typer.handle(.partial(committed: "Hello world", tentative: ""), focusMatches: { true }) { _ in
            calls += 1
            return false
        }
        typer.handle(.final(TranscriptionOutput(text: "Hello world!")), focusMatches: { true }) { _ in true }

        #expect(calls == 2)
        #expect(typer.finalize(focusState: .matched) == .pasteSuffix(text: " world!"))
        #expect(typer.finalize(focusState: .changed) == .clipboardFocusChanged(text: "Hello world!"))
    }

    @Test func emptyOrMissingFinalIsDone() {
        var missing = StreamLiveTyper(liveTyping: true, hasAction: false)
        missing.handle(.partial(committed: "Hello", tentative: ""), focusMatches: { true }) { _ in true }
        #expect(missing.finalize(focusState: .matched) == .done)

        var empty = StreamLiveTyper(liveTyping: true, hasAction: false)
        empty.handle(.final(TranscriptionOutput(text: "\n")), focusMatches: { true }) { _ in true }
        #expect(empty.finalize(focusState: .matched) == .done)
    }
}

@Suite struct FocusGuardTests {
    @Test func requiresPositiveMatchOnPidBundleAndWindowID() {
        let target = FocusTarget(pid: 100, bundleIdentifier: "com.apple.Notes", windowID: 42)
        let same = FocusTarget(pid: 100, bundleIdentifier: "com.apple.Notes", windowID: 42)
        let otherWindow = FocusTarget(pid: 100, bundleIdentifier: "com.apple.Notes", windowID: 43)
        let otherApp = FocusTarget(pid: 200, bundleIdentifier: "com.tinyspeck.slackmacgap", windowID: 42)

        #expect(FocusGuard.verify(target: target, current: same) == .matched)
        #expect(FocusGuard.verify(target: target, current: otherWindow) == .changed)
        #expect(FocusGuard.verify(target: target, current: otherApp) == .changed)
        #expect(FocusGuard.verify(target: nil, current: same) == .unverified)
        #expect(FocusGuard.verify(target: target, current: nil) == .unverified)
        #expect(FocusGuard.verify(target: nil, current: nil) == .unverified)
    }
}
