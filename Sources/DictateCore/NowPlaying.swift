import Foundation

/// Reading mediaremote-adapter's `get` output.
public enum NowPlaying {
    /// MediaRemote commands, as `send` takes them.
    public static let play = 0
    public static let pause = 1

    /// Whether the now playing app is playing. `get` prints `null` when no
    /// app is reporting, otherwise a JSON object with a `playing` flag.
    public static func isPlaying(_ output: String) -> Bool {
        guard let data = output.data(using: .utf8),
              let info = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as? [String: Any]
        else { return false }
        return info["playing"] as? Bool ?? false
    }
}
