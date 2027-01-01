import Foundation

/// Final delivery decision after a streaming transcription session finishes.
public enum StreamDeliveryOutcome: Equatable, Sendable {
    /// Nothing left to deliver (empty transcript or already completely live-typed).
    case done
    /// Deliver full text through the standard fail-closed focus check (batch,
    /// processing action, live typing disabled, or nothing live-typed yet).
    case deliver(text: String, processError: String?)
    /// Some text was live-typed and the original window is positively focused:
    /// type the remaining untyped suffix live (falling back to paste/copy if typing fails).
    case typeSuffix(text: String)
    /// Some text was live-typed, earlier live typing failed, and the original window
    /// is positively focused: paste only the remaining untyped suffix.
    case pasteSuffix(text: String)
    /// Some text was live-typed, and the user finished in a different window:
    /// copy the full final transcript to the clipboard and notify.
    case clipboardFocusChanged(text: String)
    /// Some text was live-typed, and active window focus could not be verified:
    /// fail closed, copy the full final transcript to the clipboard, and notify.
    case clipboardUnverifiedWindow(text: String)
}

/// Pure state machine driving streaming live-typing with pause-on-focus-loss
/// and live catch-up on returning to the original window.
public struct StreamLiveTyper: Sendable {
    public let canLiveType: Bool
    public let hasAction: Bool
    public private(set) var typed: String = ""
    public private(set) var typingFailed: Bool = false
    public private(set) var finalText: String = ""
    public private(set) var processError: String?

    public init(liveTyping: Bool, hasAction: Bool) {
        self.hasAction = hasAction
        self.canLiveType = liveTyping && !hasAction
    }

    /// A stream OSTT refused, as the model turned out not to stream, can be
    /// transcribed from the recording instead, if none of it has been typed.
    public func canTranscribeInstead(status: Int32, stderr: String) -> Bool {
        status != 0 && typed.isEmpty && parseOsttError(stderr).kind == .streamingNotSupported
    }

    /// Computes the untyped suffix of `finalText` after `typed`, without ever
    /// emitting backspaces or duplicating already-typed text.
    public static func remainingSuffix(finalText: String, typed: String) -> String {
        guard !finalText.isEmpty else { return "" }
        guard !typed.isEmpty else { return finalText }
        let typedClean = trailingWhitespaceTrimmed(typed)
        guard !typedClean.isEmpty else { return finalText }

        let leadingTrimmed = leadingWhitespaceTrimmed(finalText)
        let candidates = leadingTrimmed == finalText ? [finalText] : [finalText, leadingTrimmed]
        for candidate in candidates {
            if candidate.hasPrefix(typedClean) {
                return String(candidate.dropFirst(typedClean.count))
            }
            if let range = candidate.range(of: typedClean, options: [.anchored, .caseInsensitive]) {
                return String(candidate[range.upperBound...])
            }
        }
        return ""
    }

    /// Processes a single JSONL event from `ostt transcribe - --stream --format jsonl`.
    public mutating func handle(
        _ event: StreamEvent,
        focusMatches: () -> Bool,
        typeDelta: (String) -> Bool
    ) {
        switch event {
        case .partial(let committedRaw, _):
            guard canLiveType && !typingFailed else { return }
            // Hold back trailing whitespace until followed by a non-space
            // character so punctuation inserted before a space still extends
            // cleanly without stalling live typing.
            let committed = committedRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !committed.isEmpty,
                  committed.hasPrefix(typed),
                  committed.count > typed.count else { return }
            // Pause typing while another window has focus, and catch up
            // automatically if focus returns to the original window.
            guard focusMatches() else { return }
            let delta = String(committed.dropFirst(typed.count))
            if typeDelta(delta) {
                typed = committed
            } else {
                typingFailed = true
            }

        case .final(let output):
            finalText = pastedText(output.text)
            if let process = output.process, process.failed {
                processError = process.error
            }
        }
    }

    /// Decides final delivery once the streaming subprocess finishes.
    public func finalize(focusState: FocusCheckResult) -> StreamDeliveryOutcome {
        guard !finalText.isEmpty else { return .done }

        // Processing actions always run on the full final transcript.
        if hasAction {
            return .deliver(text: finalText, processError: processError)
        }

        // Nothing was live-typed yet (live typing off, typing failed on first
        // chunk, another window stayed focused during partials, or short
        // utterance arrived only in `final`).
        if typed.isEmpty {
            return .deliver(text: finalText, processError: processError)
        }

        // Some text was already live-typed. Require a positive window match
        // before injecting the remaining suffix; otherwise copy the full text.
        switch focusState {
        case .unverified:
            return .clipboardUnverifiedWindow(text: finalText)
        case .changed:
            return .clipboardFocusChanged(text: finalText)
        case .matched:
            let suffix = Self.remainingSuffix(finalText: finalText, typed: typed)
            guard !suffix.isEmpty else { return .done }
            return typingFailed ? .pasteSuffix(text: suffix) : .typeSuffix(text: suffix)
        }
    }

    private static func trailingWhitespaceTrimmed(_ text: String) -> String {
        var result = text
        while let last = result.unicodeScalars.last, CharacterSet.whitespacesAndNewlines.contains(last) {
            result.unicodeScalars.removeLast()
        }
        return result
    }

    private static func leadingWhitespaceTrimmed(_ text: String) -> String {
        var index = text.unicodeScalars.startIndex
        while index < text.unicodeScalars.endIndex,
              CharacterSet.whitespacesAndNewlines.contains(text.unicodeScalars[index]) {
            index = text.unicodeScalars.index(after: index)
        }
        return String(text.unicodeScalars[index...])
    }
}
