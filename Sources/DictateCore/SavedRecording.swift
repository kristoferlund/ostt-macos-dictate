import Foundation

/// Retrying the same persisted audio must not revive a cancelled operation.
public struct RecordingAttempt: Equatable, Sendable {
    public let recording: UUID
    private let generation = UUID()

    public init(recording: UUID) { self.recording = recording }
}

/// Media paths are derived from a UUID, never shared across dictations. The
/// optional manifest remembers how to retry a failed transcription after restart.
public struct SavedRecording: Codable, Identifiable, Equatable {
    public let id: UUID
    public let createdAt: Date
    public var action: String?
    public var hasScreenshot: Bool

    public init(id: UUID = UUID(), createdAt: Date = Date(), action: String? = nil, hasScreenshot: Bool = false) {
        self.id = id
        self.createdAt = createdAt
        self.action = action
        self.hasScreenshot = hasScreenshot
    }

    public func directory(in root: URL) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    public func audio(in root: URL) -> URL { directory(in: root).appendingPathComponent("recording.wav") }
    public func screenshot(in root: URL) -> URL { directory(in: root).appendingPathComponent("context.jpg") }

    public func prepare(in root: URL) throws {
        try FileManager.default.createDirectory(at: directory(in: root), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    public func save(in root: URL) throws {
        let path = directory(in: root).appendingPathComponent("retry.json")
        try JSONEncoder().encode(self).write(to: path, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
    }

    public func discard(in root: URL) throws {
        let directory = directory(in: root)
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileManager.default.removeItem(at: directory)
    }

    public static func recover(in root: URL) throws -> [SavedRecording] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])
            .compactMap { directory -> SavedRecording? in
                guard let id = UUID(uuidString: directory.lastPathComponent) else { return nil }
                let fallback = SavedRecording(id: id, createdAt: (try? directory.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date())
                guard FileManager.default.fileExists(atPath: fallback.audio(in: root).path) else { return nil }
                if let data = try? Data(contentsOf: directory.appendingPathComponent("retry.json")),
                   let saved = try? JSONDecoder().decode(SavedRecording.self, from: data), saved.id == id {
                    return saved
                }
                // Interrupted or damaged manifests recover audio only. Never
                // guess which screenshot or processing action should be sent.
                return fallback
            }
            .sorted { $0.createdAt < $1.createdAt }
    }
}
