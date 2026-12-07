import Foundation

public enum Runtime {
    /// Prefer the official installer's destination, then the user's PATH.
    public static func executable(home: String, path: String,
                                  isExecutable: (String) -> Bool = FileManager.default.isExecutableFile(atPath:)) -> String? {
        let directories = [home + "/.local/bin"] + path.components(separatedBy: ":")
        return directories.filter { $0.hasPrefix("/") }.map { $0 + "/ostt" }.first(where: isExecutable)
    }

    /// Paths can contain spaces, quotes and shell metacharacters.
    public static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
