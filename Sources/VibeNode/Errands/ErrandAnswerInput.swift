import Foundation
import VibeCore

/// What `vibeswitcher errand answer ID` sends (the errands design's slice 1): the draft the user left on a page (no
/// input), the text on standard input, or an option's index (`--choice N`, no secret). Never the reply as an argument:
/// every process of the user's can read another's command line in the process list. The command line calls this, and
/// `ErrandAnswerTests` holds it without running the binary.
public enum ErrandAnswerInput: Equatable, Sendable {
    case draft(card: String)
    case text(card: String, text: String)
    case choice(card: String, index: Int)

    public struct Refusal: Error, Equatable, CustomStringConvertible {
        public var description: String
        init(_ description: String) { self.description = description }
    }

    public static let usage = "usage: vibeswitcher errand answer ID [--choice N]  (no --choice: the reply on standard input, or the draft you left on a page; never the reply as an argument)"

    /// The request's form from `arguments` (after `errand answer`) and what standard input held (nil: a terminal, not
    /// read). Any word but the id and `--choice N` is refused, whatever it is.
    public static func args(_ arguments: [String], standardInput: Data?) throws -> ErrandAnswerInput {
        guard let card = arguments.first, !card.hasPrefix("-") else { throw Refusal(usage) }
        let rest = Array(arguments.dropFirst())
        if rest.isEmpty {
            if let standardInput {
                let text = String(decoding: standardInput, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { return .text(card: card, text: text) }
            }
            return .draft(card: card)
        }
        guard rest.count == 2, rest[0] == "--choice", let index = Int(rest[1]), index >= 0 else {
            throw Refusal("the reply is never an argument (any process can read the command line): pipe it on standard input, or draft it on a page. " + usage)
        }
        return .choice(card: card, index: index)
    }

    public var card: String {
        switch self {
        case .draft(let card), .text(let card, _), .choice(let card, _): return card
        }
    }

    /// The reply's arguments for `errand.answer` (with the card, its code and version added by the caller).
    public var replyArgs: [String: NodeWire.Value] {
        switch self {
        case .draft: return ["draft": .bool(true)]
        case .text(_, let text): return ["text": .string(text)]
        case .choice(_, let index): return ["choice": .int(index)]
        }
    }
}
