import Foundation

/// `ostt model current` exits successfully even when nothing is selected.
/// A model ID has a provider and a nonempty model, which may itself contain '/'.
public func selectedModelID(_ output: String) -> String? {
    let id = output.trimmingCharacters(in: .whitespacesAndNewlines)
    let parts = id.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty }),
          !id.contains(where: \.isWhitespace) else { return nil }
    return id
}

/// An agent from `ostt agent list --format json`. Entries OSTT cannot use
/// carry an `error` and may lack the other fields.
public struct Agent: Decodable, Equatable, Identifiable {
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
public struct ProcessAction: Decodable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let description: String?
    /// The action can use a screenshot.
    public let images: Bool
    public let error: String?

    enum CodingKeys: String, CodingKey { case id, name, description, images, error }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        description = try c.decodeIfPresent(String.self, forKey: .description)
        images = try c.decodeIfPresent(Bool.self, forKey: .images) ?? false
        error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

/// The version in `ostt --version` output, such as "ostt 0.0.32".
public struct Version: Comparable, CustomStringConvertible {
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

/// The error in ostt's stderr: from its "Error: " line on, without the prefix
/// and the "Caused by:" layout (causes indented by four spaces, and numbered
/// when there are several); for invalid arguments, the "error: " line; its
/// last line if there is neither; or `fallback`.
public func osttErrorMessage(_ stderr: String, fallback: String = "") -> String {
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
    if message.count > 400 { message = String(message.prefix(400)) + "…" }
    return message
}
