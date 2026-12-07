import Foundation

/// One dictation's attempt, so work for a cancelled one is dropped.
public struct RecordingAttempt: Equatable, Sendable {
    public let recording: UUID
    private let generation = UUID()

    public init(recording: UUID) { self.recording = recording }
}

/// A dictation's recording folder. Media paths are derived from a UUID, never
/// shared across dictations. A failed transcription is kept with a manifest
/// (its action and screenshot) until it is pruned.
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

    /// Deletes recordings saved before `cutoff`, and recording folders whose
    /// audio is gone, with any screenshot left in them.
    public static func prune(in root: URL, before cutoff: Date) {
        guard let entries = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        else { return }
        let kept = Set(((try? recover(in: root)) ?? []).filter { $0.createdAt >= cutoff }.map(\.id))
        for directory in entries {
            guard let id = UUID(uuidString: directory.lastPathComponent), !kept.contains(id) else { continue }
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Creates `url` as a directory only you can open, or checks an existing
    /// one: it must be a real directory, not a link, owned by you. Its
    /// permissions are then set to 0700, whatever they were.
    public static func preparePrivateDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: url.path])
        }
        if info.st_mode & 0o777 != 0o700 { chmod(url.path, 0o700) }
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
