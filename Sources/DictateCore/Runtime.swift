import Foundation

/// A packaged app always uses its own engine. PATH lookup is only for `swift run`.
public enum Runtime {
    public static func executable(helperDirectory: String?, path: String,
                                  isExecutable: (String) -> Bool = FileManager.default.isExecutableFile(atPath:)) -> String? {
        if let helperDirectory {
            let binary = helperDirectory + "/ostt"
            return isExecutable(binary) ? binary : nil
        }
        return path.split(separator: ":").map { "\($0)/ostt" }.first(where: isExecutable)
    }

    /// Paths can contain spaces, quotes and shell metacharacters.
    public static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
