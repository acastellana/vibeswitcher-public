import Foundation

/// The pairing's prompt in the terminal (`vibeswitcher web`), what it does with each line (F5 of 2026-11-29: a blank
/// line at the words' prompt cancelled silently, words typed before the prompt were consumed, and nothing said why it
/// stopped; the user asked "why so many times?" after about ten pairing rounds in a day).
public enum PairingPrompt {
    /// How many blank lines it takes before it stops.
    public static let tries = 3

    public enum Decision: Equatable, Sendable {
        /// The words typed, as the node compares them (lowercased, one space between).
        case take(String)
        /// Nothing typed: asked again, saying so.
        case again(String)
        /// Stopped, saying why; the page reads and drafts only.
        case stop(String)
    }

    /// What `typed` (nil: no terminal, or it closed) at try `tries` does.
    public static func decide(_ typed: String?, tries: Int) -> Decision {
        guard let typed else { return .stop("Not confirmed: the terminal closed before the words were typed, or what was typed before the question couldn't be set aside, so the page reads and drafts only.") }
        let words = typed.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard words.isEmpty else { return .take(words) }
        guard tries < Self.tries else {
            return .stop("Not confirmed: nothing was typed \(Self.tries) times, so the page reads and drafts only. Run `vibeswitcher web` again when you have its words.")
        }
        return .again("Nothing was typed: the page that opened the address shows three words under its title; type them, then Enter.")
    }

    /// What was typed before a prompt set aside (`flush`: `tcflush`'s, giving 0 or the errno it failed with), again
    /// when a signal interrupted it: false when it failed otherwise, and then the prompt asks nothing (the independent
    /// review of 2026-11-29: a failed flush went on to read the type-ahead as the answer).
    public static func flushTypedAhead(_ flush: () -> Int32) -> Bool {
        while true {
            let failed = flush()
            if failed == 0 { return true }
            guard failed == EINTR else { return false }
        }
    }
}
