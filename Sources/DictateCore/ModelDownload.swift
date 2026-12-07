import Foundation

/// OSTT rewrites its percentage on stderr with CR, and ends diagnostics with LF.
/// A pipe read can split either kind of line at any byte.
public struct ModelDownloadOutput {
    private var pending = Data()
    public private(set) var percent: Int?
    public private(set) var diagnostics = ""

    public init() {}

    public mutating func read(_ chunk: Data) {
        pending.append(chunk)
        while let end = pending.firstIndex(where: { $0 == 13 || $0 == 10 }) {
            let line = String(decoding: pending[..<end], as: UTF8.self)
                .trimmingCharacters(in: .whitespaces)
            pending.removeSubrange(...end)
            if let sign = line.firstIndex(of: "%"), let value = Double(line[..<sign]), (0...100).contains(value) {
                percent = Int(value)
            } else if !line.isEmpty && !line.contains(" downloaded  ") {
                diagnostics += line + "\n"
            }
        }
    }
}
