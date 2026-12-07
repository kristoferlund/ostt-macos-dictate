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

    @Test func pruneDropsOldRecordingsAndFoldersWithoutAudio() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let old = SavedRecording(createdAt: Date(timeIntervalSince1970: 1), hasScreenshot: true)
        let recent = SavedRecording(createdAt: Date())
        for recording in [old, recent] {
            try recording.prepare(in: root)
            try Data([1]).write(to: recording.audio(in: root))
            try Data([2]).write(to: recording.screenshot(in: root))
            try recording.save(in: root)
        }
        let orphan = SavedRecording()
        try orphan.prepare(in: root)
        try Data([3]).write(to: orphan.screenshot(in: root))
        let unrelated = root.appendingPathComponent("notes.txt")
        try Data([4]).write(to: unrelated)

        SavedRecording.prune(in: root, before: Date().addingTimeInterval(-60))

        #expect(try SavedRecording.recover(in: root) == [recent])
        #expect(!FileManager.default.fileExists(atPath: old.directory(in: root).path))
        #expect(!FileManager.default.fileExists(atPath: orphan.directory(in: root).path))
        #expect(FileManager.default.fileExists(atPath: unrelated.path))
    }

    @Test func privateDirectoryIsTightenedAndLinksAreRefused() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let loose = root.appendingPathComponent("loose")
        try FileManager.default.createDirectory(at: loose, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        try SavedRecording.preparePrivateDirectory(loose)
        let mode = try FileManager.default.attributesOfItem(atPath: loose.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o700)

        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: loose)
        #expect(throws: (any Error).self) { try SavedRecording.preparePrivateDirectory(link) }
    }

}
