import Foundation
import Testing
@testable import DictateCore

@Suite struct SavedRecordingTests {
    @Test func anOldRetryIsNotRevivedByRetryingTheSameRecordingAgain() {
        let recording = UUID()
        let cancelled = RecordingAttempt(recording: recording)
        let retried = RecordingAttempt(recording: recording)
        #expect(cancelled.recording == retried.recording)
        #expect(cancelled != retried)
    }

    @Test func retriesSurviveRestartAndDiscardDoesNotDeleteAnotherSession() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = SavedRecording(createdAt: Date(timeIntervalSince1970: 1), action: "clean", hasScreenshot: true)
        let second = SavedRecording(createdAt: Date(timeIntervalSince1970: 2))
        for recording in [first, second] {
            try recording.prepare(in: root)
            try Data([1, 2, 3]).write(to: recording.audio(in: root))
            try recording.save(in: root)
        }
        #expect(first.audio(in: root) != second.audio(in: root))
        #expect(first.screenshot(in: root) != second.screenshot(in: root))
        #expect(try SavedRecording.recover(in: root) == [first, second])
        try first.discard(in: root)
        try first.discard(in: root) // Already removed in Finder is also discarded.
        #expect(try SavedRecording.recover(in: root) == [second])
    }

    @Test func missingOrDamagedMetadataRecoversAudioWithoutGuessingContext() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let recording = SavedRecording(action: "ghostwriter", hasScreenshot: true)
        try recording.prepare(in: root)
        try Data([1]).write(to: recording.audio(in: root))
        try Data("broken".utf8).write(to: recording.directory(in: root).appendingPathComponent("retry.json"))
        let recovered = try #require(SavedRecording.recover(in: root).first)
        #expect(recovered.id == recording.id)
        #expect(recovered.action == nil)
        #expect(!recovered.hasScreenshot)
    }
}
