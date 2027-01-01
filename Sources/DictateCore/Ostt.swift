import Foundation

/// `ostt model current` exits successfully even when nothing is selected on older CLI versions.
/// A model ID has a provider and a nonempty model, which may itself contain '/'.
public func selectedModelID(_ output: String) -> String? {
    let id = output.trimmingCharacters(in: .whitespacesAndNewlines)
    let parts = id.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty }),
          !id.contains(where: \.isWhitespace) else { return nil }
    return id
}

/// Information about the currently selected OSTT model, from `ostt model current --format json`
/// (with legacy fallback to plain `ostt model current` for OSTT 0.0.35).
public struct CurrentModel: Decodable, Equatable, Sendable {
    public static let localProviders: Set<String> = [
        "whisper", "parakeet", "moonshine", "voxtral", "sensevoice", "local",
    ]

    public let model: String
    public let provider: String
    public let modelId: String
    public let local: Bool
    public let streaming: Bool

    enum CodingKeys: String, CodingKey {
        case model, provider, local, streaming
        case modelId = "model_id"
    }

    public init(model: String, provider: String, modelId: String, local: Bool, streaming: Bool) {
        self.model = model
        self.provider = provider
        self.modelId = modelId
        self.local = local
        self.streaming = streaming
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let model = try c.decode(String.self, forKey: .model)
        guard selectedModelID(model) != nil else {
            throw DecodingError.dataCorruptedError(forKey: .model, in: c, debugDescription: "Invalid model ID")
        }
        let parts = model.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        let inferredProvider = String(parts[0])
        let inferredModelId = String(parts[1])
        self.model = model
        self.provider = try c.decodeIfPresent(String.self, forKey: .provider) ?? inferredProvider
        self.modelId = try c.decodeIfPresent(String.self, forKey: .modelId) ?? inferredModelId
        self.local = try c.decodeIfPresent(Bool.self, forKey: .local) ?? Self.localProviders.contains(self.provider)
        self.streaming = try c.decodeIfPresent(Bool.self, forKey: .streaming) ?? false
    }

    /// Parses plain `ostt model current` output (e.g. `whisper/turbo`) from older OSTT releases.
    public static func fromLegacyOutput(_ output: String) -> CurrentModel? {
        guard let id = selectedModelID(output) else { return nil }
        let parts = id.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        let provider = String(parts[0])
        let modelId = String(parts[1])
        return CurrentModel(
            model: id,
            provider: provider,
            modelId: modelId,
            local: localProviders.contains(provider),
            streaming: false
        )
    }

    /// Parses either JSON (`ostt model current --format json`) or legacy plain output.
    public static func parse(_ output: String) -> CurrentModel? {
        if let data = output.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(CurrentModel.self, from: data) {
            return decoded
        }
        return fromLegacyOutput(output)
    }
}

/// An agent from `ostt agent list --format json`. Entries OSTT cannot use
/// carry an `error` and may lack the other fields.
public struct Agent: Decodable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let installed: Bool
    public let images: Bool
    public let path: String?
    /// The agent takes the prompt as a command-line argument, which other
    /// local users can read while it runs.
    public let promptInArgs: Bool
    public let error: String?

    enum CodingKeys: String, CodingKey {
        case id, name, installed, images, path, error
        case promptInArgs = "prompt_in_args"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        installed = try c.decodeIfPresent(Bool.self, forKey: .installed) ?? false
        images = try c.decodeIfPresent(Bool.self, forKey: .images) ?? false
        path = try c.decodeIfPresent(String.self, forKey: .path)
        promptInArgs = try c.decodeIfPresent(Bool.self, forKey: .promptInArgs) ?? false
        error = try c.decodeIfPresent(String.self, forKey: .error)
    }

    /// Agents dictation may use: installed, usable, and reading the prompt
    /// from stdin, where other users on the computer cannot see it.
    public var offered: Bool { installed && error == nil && !promptInArgs }
}

/// A processing action from `ostt process list --format json`.
public struct ProcessAction: Decodable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let description: String?
    /// The action can use a screenshot.
    public let images: Bool
    /// The action's agent takes the prompt as a command-line argument, exposing
    /// dictated text to other local users.
    public let promptInArgs: Bool
    public let error: String?

    enum CodingKeys: String, CodingKey {
        case id, name, description, images, error
        case promptInArgs = "prompt_in_args"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        description = try c.decodeIfPresent(String.self, forKey: .description)
        images = try c.decodeIfPresent(Bool.self, forKey: .images) ?? false
        promptInArgs = try c.decodeIfPresent(Bool.self, forKey: .promptInArgs) ?? false
        error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

/// Processing status attached to a structured JSON transcription result.
public struct ProcessOutcome: Decodable, Equatable, Sendable {
    public let action: String
    public let status: String
    public let error: String?

    public init(action: String, status: String, error: String? = nil) {
        self.action = action
        self.status = status
        self.error = error
    }

    public var failed: Bool { status == "failed" }
}

/// The options this OSTT's `ostt transcribe` has, from its `--help`.
public struct TranscribeCapabilities: Equatable, Sendable {
    public let streaming: Bool
    public let json: Bool
    /// Keeps the audio for `ostt retry` and `ostt replay`.
    public let saveRecording: Bool

    public init(help: String = "") {
        streaming = help.contains("--stream")
        json = help.contains("--format")
        saveRecording = help.contains("--save-recording")
    }

    /// The command that transcribes the file `audio`, or a stream on stdin if `nil`.
    public func arguments(audio: String?, action: String?, attachment: String?) -> [String] {
        var arguments = ["transcribe"]
        if audio == nil {
            arguments += ["-", "--stream", "--format", "jsonl"]
        } else if json {
            arguments += ["--format", "json"]
        }
        if saveRecording { arguments.append("--save-recording") }
        if let action { arguments.append("--process=\(action)") }
        if let attachment { arguments.append("--attach=\(attachment)") }
        if let audio { arguments += ["--", audio] }
        return arguments
    }
}

/// Structured output from `ostt transcribe --format json` or the `final` event
/// of `ostt transcribe - --stream --format jsonl`.
public struct TranscriptionOutput: Decodable, Equatable, Sendable {
    public let text: String
    public let rawText: String?
    public let process: ProcessOutcome?

    enum CodingKeys: String, CodingKey {
        case text, process
        case rawText = "raw_text"
    }

    public init(text: String, rawText: String? = nil, process: ProcessOutcome? = nil) {
        self.text = text
        self.rawText = rawText
        self.process = process
    }
}

/// One JSONL event emitted on stdout by `ostt transcribe - --stream --format jsonl`.
public enum StreamEvent: Equatable, Sendable {
    case partial(committed: String, tentative: String)
    case final(TranscriptionOutput)

    private struct RawEvent: Decodable {
        let event: String
        let committed: String?
        let tentative: String?
        let text: String?
        let rawText: String?
        let process: ProcessOutcome?

        enum CodingKeys: String, CodingKey {
            case event, committed, tentative, text, process
            case rawText = "raw_text"
        }
    }

    public static func parse(line: String) -> StreamEvent? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8),
              let raw = try? JSONDecoder().decode(RawEvent.self, from: data) else {
            return nil
        }
        switch raw.event {
        case "partial":
            return .partial(committed: raw.committed ?? "", tentative: raw.tentative ?? "")
        case "final":
            guard let text = raw.text else { return nil }
            return .final(TranscriptionOutput(text: text, rawText: raw.rawText, process: raw.process))
        default:
            return nil
        }
    }
}

/// Stable error categories from OSTT's structured JSON error envelopes.
public enum OsttErrorKind: String, Equatable, Sendable {
    case noModelSelected = "no_model_selected"
    case modelNotFound = "model_not_found"
    case modelNotDownloaded = "model_not_downloaded"
    case missingApiKey = "missing_api_key"
    case audioFileNotFound = "audio_file_not_found"
    case audioDevice = "audio_device"
    case providerError = "provider_error"
    case processFailed = "process_failed"
    case streamingNotSupported = "streaming_not_supported"
    case invalidArguments = "invalid_arguments"
    case other = "other"
}

/// Parsed error from OSTT stderr (either structured JSON or legacy text).
public struct OsttError: Equatable, Sendable {
    public let kind: OsttErrorKind?
    public let message: String
    public let causes: [String]

    public init(kind: OsttErrorKind?, message: String, causes: [String] = []) {
        self.kind = kind
        self.message = message
        self.causes = causes
    }

    /// Full multi-line error string matching `osttErrorMessage` formatting.
    public var fullMessage: String {
        if message == "Transcription failed", let first = causes.first, !first.isEmpty {
            let firstLine = first.components(separatedBy: "\n").first ?? first
            let lines = ["Transcription failed: \(firstLine)"] + causes.dropFirst()
            return truncateError(lines.joined(separator: "\n"))
        }
        let lines = ([message] + causes).filter { !$0.isEmpty }
        return truncateError(lines.joined(separator: "\n"))
    }
}

private struct ErrorEnvelope: Decodable {
    struct Body: Decodable {
        let kind: String?
        let message: String
        let causes: [String]?
    }
    let error: Body
}

/// Parses OSTT's structured JSON error envelope when present on stderr,
/// otherwise falls back to parsing human-readable stderr output.
public func parseOsttError(_ stderr: String, fallback: String = "") -> OsttError {
    if let envelope = decodeErrorEnvelope(stderr) {
        let kind = envelope.error.kind.map { OsttErrorKind(rawValue: $0) ?? .other }
        let causes = (envelope.error.causes ?? []).filter { !$0.isEmpty }
        return OsttError(kind: kind, message: envelope.error.message, causes: causes)
    }
    let plain = legacyOsttErrorMessage(stderr, fallback: fallback)
    // OSTT 0.0.36 accepts `model current --format json`, but reports an
    // unconfigured engine as a plain-text error rather than a JSON envelope.
    if plain == "No model selected. Run 'ostt model' to choose one." {
        return OsttError(kind: .noModelSelected, message: plain, causes: [])
    }
    return OsttError(kind: nil, message: plain, causes: [])
}

private func decodeErrorEnvelope(_ stderr: String) -> ErrorEnvelope? {
    let decoder = JSONDecoder()
    if let data = stderr.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
       let envelope = try? decoder.decode(ErrorEnvelope.self, from: data) {
        return envelope
    }
    for line in stderr.components(separatedBy: "\n").reversed() {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
              let envelope = try? decoder.decode(ErrorEnvelope.self, from: data) else {
            continue
        }
        return envelope
    }
    return nil
}

/// Parsed output of `ostt daemon status`.
public struct DaemonStatus: Equatable, Sendable {
    public let running: Bool
    public let model: String?
    public let mismatch: Bool
    public let serviceInstalled: Bool

    public init(running: Bool, model: String?, mismatch: Bool, serviceInstalled: Bool) {
        self.running = running
        self.model = model
        self.mismatch = mismatch
        self.serviceInstalled = serviceInstalled
    }

    public static func parse(_ output: String) -> DaemonStatus {
        var running = false
        var model: String?
        var mismatch = false
        var serviceInstalled = false
        for raw in output.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Status:") {
                running = line.dropFirst("Status:".count).trimmingCharacters(in: .whitespaces) == "running"
            } else if line.hasPrefix("Model:") {
                let value = line.dropFirst("Model:".count).trimmingCharacters(in: .whitespaces)
                if value.contains("(active:") {
                    mismatch = true
                    model = value.components(separatedBy: " (active:").first?.trimmingCharacters(in: .whitespaces)
                } else if value != "(none)" && !value.isEmpty {
                    model = value
                }
            } else if line.hasPrefix("Service:") {
                let value = line.dropFirst("Service:".count).trimmingCharacters(in: .whitespaces)
                serviceInstalled = value.hasPrefix("installed")
            }
        }
        return DaemonStatus(running: running, model: model, mismatch: mismatch, serviceInstalled: serviceInstalled)
    }
}

/// The version in `ostt --version` output, such as "ostt 0.0.32".
public struct Version: Comparable, CustomStringConvertible, Sendable {
    public let parts: [Int]

    public init?(_ text: String) {
        guard let match = text.range(of: #"[0-9]+(\.[0-9]+)+"#, options: .regularExpression) else { return nil }
        parts = text[match].split(separator: ".").compactMap { Int($0) }
    }

    public static func < (a: Version, b: Version) -> Bool {
        for i in 0..<max(a.parts.count, b.parts.count) {
            let x = i < a.parts.count ? a.parts[i] : 0
            let y = i < b.parts.count ? b.parts[i] : 0
            if x != y { return x < y }
        }
        return false
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }

    /// The first OSTT that says which agents take the prompt as an argument.
    public static let required = Version("0.0.32")!
}

/// The error in ostt's stderr: structured JSON error envelopes when present;
/// otherwise from its "Error: " line on, without the prefix and the "Caused by:"
/// layout; for invalid arguments, the "error: " line; its last line if there is
/// neither; or `fallback`.
public func osttErrorMessage(_ stderr: String, fallback: String = "") -> String {
    let full = parseOsttError(stderr, fallback: fallback).fullMessage
    return full.isEmpty ? fallback : full
}

/// Extracts the outer cause behind a processing failure (exit code 3), dropping
/// any leading "Processing failed..." wrapper and never concatenating multi-line
/// agent/command stderr into notifications.
public func osttProcessingCause(_ stderr: String, fallback: String = "") -> String {
    let full = osttErrorMessage(stderr, fallback: "")
    let lines = full.components(separatedBy: "\n").filter { !$0.isEmpty }
    let causeLine: String
    if let first = lines.first, first.hasPrefix("Processing failed"), lines.count > 1 {
        causeLine = lines[1]
    } else if let first = lines.first {
        causeLine = first
    } else {
        return notificationSafeError(fallback, fallback: "Text actions failed.")
    }
    let cleaned = causeLine.hasSuffix(":")
        ? String(causeLine.dropLast()) + ". See ostt logs for details."
        : causeLine
    return notificationSafeError(cleaned, fallback: "Text actions failed.")
}

/// Sanitizes an error message before displaying it in a notification or tooltip:
/// keeps only the first line, redacts URLs, and strips raw remote/agent payloads.
public func notificationSafeError(_ text: String, fallback: String = "Transcription failed.") -> String {
    let firstLine = text
        .components(separatedBy: CharacterSet.newlines)
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .first { !$0.isEmpty } ?? ""
    guard !firstLine.isEmpty else { return fallback }

    var line = firstLine.replacingOccurrences(
        of: #"(https?|wss?)://[^\s\)\"']+"#,
        with: "[url redacted]",
        options: .regularExpression
    )
    // API keys and tokens that an error may quote.
    for (pattern, replacement) in [
        (#"\bsk-[A-Za-z0-9_-]{8,}"#, "[key redacted]"),
        (#"(?i)\bbearer\s+\S+"#, "Bearer [redacted]"),
        (#"(?i)\b(api[_-]?key|access[_-]?token|token|secret|password)(\s*[=:]\s*)\S+"#, "$1$2[redacted]"),
    ] {
        line = line.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
    }

    // Skip past an outer "Transcription failed: " wrapper so informative causes
    // like "Transcription failed: Model not downloaded" are preserved while any
    // inner provider/agent raw payload is still stripped.
    let searchStart: String.Index
    if line.hasPrefix("Transcription failed: ") {
        searchStart = line.index(line.startIndex, offsetBy: "Transcription failed: ".count)
    } else {
        searchStart = line.startIndex
    }

    let payloadPrefixes = [
        "API validation error: ",
        "API error (status ",
        "HTTP transcription failed with status ",
        "external command failed with status ",
        "failed (exit code ",
        "Command exited with status ",
        "transcription failed: ",
        " failed: ",
    ]
    for marker in payloadPrefixes {
        if let markerRange = line.range(of: marker, range: searchStart..<line.endIndex),
           let colon = line.range(of: ": ", range: markerRange.lowerBound..<line.endIndex) {
            line = String(line[..<colon.lowerBound]) + ". See ostt logs for details."
            break
        }
    }

    if line.count > 240 {
        line = String(line.prefix(240)) + "…"
    }
    return line
}

/// Parses OSTT stderr and returns a single-line, notification-safe summary.
/// Stderr without OSTT's JSON error or its "Error: " / "error: " line can be
/// anything a provider or agent printed, so it gives `fallback` instead.
public func osttNotificationMessage(_ stderr: String, fallback: String = "Transcription failed.") -> String {
    let fromOstt = decodeErrorEnvelope(stderr) != nil || stderr.components(separatedBy: "\n").contains {
        $0.hasPrefix("Error: ") || $0.hasPrefix("error: ")
    }
    guard fromOstt else { return fallback }
    return notificationSafeError(osttErrorMessage(stderr, fallback: fallback), fallback: fallback)
}

private func legacyOsttErrorMessage(_ stderr: String, fallback: String) -> String {
    let lines = stderr.components(separatedBy: "\n")
    var message = ""
    if let start = lines.firstIndex(where: { $0.hasPrefix("Error: ") }) {
        var kept: [String] = []
        for (offset, original) in lines[start...].enumerated() {
            var line = offset == 0 ? String(original.dropFirst("Error: ".count)) : original
            if line == "Caused by:" || line.isEmpty { continue }
            if line.hasPrefix("    ") {
                line = String(line.dropFirst(4))
                if let number = line.range(of: #"^[0-9]+: "#, options: .regularExpression) {
                    line.removeSubrange(number)
                }
            }
            kept.append(line)
        }
        message = kept.joined(separator: "\n")
    }
    if message.isEmpty, let line = lines.first(where: { $0.hasPrefix("error: ") }) {
        message = String(line.dropFirst("error: ".count))
    }
    if message.isEmpty, let line = lines.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
        message = line
    }
    if message.isEmpty { message = fallback }
    return truncateError(message)
}

private func truncateError(_ message: String) -> String {
    message.count > 400 ? String(message.prefix(400)) + "…" : message
}
