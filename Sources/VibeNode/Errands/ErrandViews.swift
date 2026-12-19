import Foundation
import VibeCore

// The only two ways an errand card leaves its store (the errands design's slice 1, "What each principal reads"):
// `ErrandCard.userValue` for the user's clients (a page whose token reads, the terminal), and `ErrandStatus` for the
// stamped asker. `ErrandStatus` is built from the card, not cut from `userValue`: it can hold nothing it doesn't name.

extension ErrandCard {
    /// The node's first line, in its own words: who asks, from the host's record (never the session's).
    public var frame: String {
        let verb = ask.kind == .askUser ? "asks" : "shows you this"
        switch asker.role {
        case .user: return "Session \(asker.name), a user's own session (in \(asker.place)), on this node, \(verb)"
        case .lead: return "Session \(asker.name), the lead of project \(asker.place), on this node, \(verb)"
        case .worker, .verifier: return "Session \(asker.name), a \(asker.role.rawValue) of project \(asker.place), on this node, \(verb)"
        }
    }

    /// Beside the answer field, always: where the answer goes and what it can't be.
    public var recipient: String {
        "Your answer goes to session \(asker.name) as data. It approves nothing. No node ever asks for a password or a code here."
    }

    /// Above the answer controls, always (the slice's review, finding 3, the lead's ruling): where an answer ends up. It is
    /// delivered into the asking session, so it is in that session's conversation, which every page that reads the
    /// session's chat can read (and export): the card says so before the user answers.
    public var conversation: String {
        "Your answer becomes part of session \(asker.name)'s conversation, which pages that can read its chat can read."
    }

    /// What stands in a too-large card's place in a snapshot in parts (`LiveStream.Oversized`): its id, kind, state and
    /// frame, none of the session's words, and the command that shows it whole.
    public static func tooLargeStub(_ value: NodeWire.Value, bytes: Int) -> NodeWire.Value? {
        var stub: [String: NodeWire.Value] = [:]
        for key in ["id", "kind", "version", "state", "open", "frame", "session", "place", "role", "admittedAt"] { stub[key] = value[key] ?? .null }
        let command = value["id"]?.string.map { "vibeswitcher errands \($0)" } ?? "vibeswitcher errands"
        stub["tooLarge"] = .object(["bytes": .int(bytes), "command": .string(command)])
        return .object(stub)
    }

    /// The card as the user's clients get it: everything, the draft included (the user's own words, on their devices).
    /// What the session wrote is under `words`, which every client shows marked as the session's, inert.
    public var userValue: NodeWire.Value {
        func text(_ value: String?) -> NodeWire.Value { value.map(NodeWire.Value.string) ?? .null }
        var words: [String: NodeWire.Value] = [
            "question": .string(ask.question),
            "options": .array(ask.options.map(NodeWire.Value.string)),
            "whyNow": text(ask.whyNow),
            "proposal": text(ask.proposalText),
            "blocks": .array(ask.blocks.map { .object(["text": .string($0.text), "caption": text($0.caption)]) }),
        ]
        if case .option(let index) = ask.proposal { words["proposalOption"] = .int(index) }
        var fields: [String: NodeWire.Value] = [
            "id": .string(id),
            "code": .string(code),
            "kind": .string(ask.kind.rawValue),
            "version": .int(version),
            "state": .string(state.rawValue),
            "open": .bool(isOpen),
            "frame": .string(frame),
            "recipient": .string(recipient),
            "conversation": .string(conversation),
            "session": .string(asker.name),
            "place": .string(asker.place),
            "role": .string(asker.role.rawValue),
            "priority": .string(ask.priority.rawValue),
            "answerForm": .string(ask.answer.rawValue),
            "textBytes": .int(ErrandAsk.textBytes),
            "words": .object(words),
            "after": text(ask.after),
            "admittedAt": .date(admittedAt),
            "decideBy": decideBy.map(NodeWire.Value.date) ?? .null,
            "expiresAt": .date(expiresAt),
            "closedAt": closedAt.map(NodeWire.Value.date) ?? .null,
            "answeredBy": text(answeredBy),
            "draft": draft.map { .object(["text": .string($0.text), "version": .int($0.version), "at": .date($0.at), "action": .string($0.action),
                                          "revision": .int($0.revision), "digest": .string($0.digest),
                                          "choice": $0.choice.map(NodeWire.Value.int) ?? .null]) } ?? .null,
        ]
        switch answer {
        case .choice(let index): fields["answer"] = .object(["choice": .int(index), "text": text(answerText)])
        case .text(let reply): fields["answer"] = .object(["text": .string(reply)])
        case nil: fields["answer"] = .null
        }
        return .object(fields)
    }
}

/// What the stamped asker may learn of its own errand: `pending`, then the user's deliberate reply or a fixed ending.
/// Never a draft, a viewer, a read receipt, a device, or whether a notice went out: it is built from the card's state
/// and answer alone, the same whoever is watching.
public struct ErrandStatus: Equatable, Sendable {
    public var id: String
    /// `pending` while open; then `answered`, `declined`, `no-answer`, `cancelled` or `expired`.
    public var state: String
    /// The reply, only when `answered`.
    public var answer: ErrandCard.Answer?
    public var answerText: String?
    /// The session's own proposal, echoed only on `no-answer`.
    public var proposal: String?

    public init(_ card: ErrandCard) {
        id = card.id
        state = card.isOpen ? "pending" : card.state.rawValue
        if card.state == .answered {
            answer = card.answer
            answerText = card.answerText
        }
        if card.state == .noAnswer { proposal = card.ask.proposalText }
    }

    public var value: NodeWire.Value {
        var fields: [String: NodeWire.Value] = ["id": .string(id), "state": .string(state)]
        switch answer {
        case .choice(let index): fields["answer"] = .object(["choice": .int(index), "text": answerText.map(NodeWire.Value.string) ?? .null])
        case .text(let reply): fields["answer"] = .object(["text": .string(reply)])
        case nil: break
        }
        if let proposal { fields["proposal"] = .string(proposal) }
        return .object(fields)
    }
}

/// An errand card as the terminal prints it (`vibeswitcher errands`, and before `vibeswitcher errand answer` takes its
/// code): the node's line, then the session's words, quoted and inert. Each option is printed as
/// `ErrandFiling.terminalOption` renders it, the rendering filing compares options in (the third review's F4b), and a
/// choice draft names the option's index beside its words, so the user confirming it sees which listed option goes.
public enum ErrandTerminal {
    public static func lines(_ card: NodeWire.Value) -> [String] {
        func inert(_ value: NodeWire.Value?, _ limit: Int = 2_000) -> String { ConfigSeal.inert(value?.string ?? "", limit: limit) }
        var lines = ["\(inert(card["id"], 80)) [\(inert(card["state"], 20))] code \(inert(card["code"], 8))", inert(card["frame"], 400) + ":"]
        if let tooLarge = card["tooLarge"] {
            lines.append("  too large to list with the rest: `\(inert(tooLarge["command"], 120))` shows it")
            return lines
        }
        let words = card["words"]
        lines.append("  the session's words: \u{201C}\(inert(words?["question"]))\u{201D}")
        for (index, option) in (words?["options"]?.array ?? []).enumerated() {
            lines.append("    \(index). \u{201C}\(ErrandFiling.terminalOption(option.string ?? ""))\u{201D}")
        }
        if let why = words?["whyNow"]?.string { lines.append("    why now: \u{201C}\(ConfigSeal.inert(why, limit: 500))\u{201D}") }
        if let proposal = words?["proposal"]?.string { lines.append("    its proposal: \u{201C}\(ConfigSeal.inert(proposal, limit: 500))\u{201D}") }
        for block in words?["blocks"]?.array ?? [] {
            lines.append("    shown" + (block["caption"]?.string.map { " (\u{201C}\(ConfigSeal.inert($0, limit: 200))\u{201D})" } ?? "") + ":")
            lines += ConfigSeal.inert(block["text"]?.string ?? "", limit: 16 * 1024).split(separator: "\n", omittingEmptySubsequences: false).map { "      > " + $0 }
        }
        if let draft = card["draft"]?["text"]?.string {
            if let choice = card["draft"]?["choice"]?.int {
                lines.append("  your draft: option \(choice), \u{201C}\(ErrandFiling.terminalOption(draft))\u{201D}")
            } else {
                lines.append("  your draft: \(ConfigSeal.inert(draft, limit: 4_096))")
            }
        }
        if card["open"]?.bool == true, let conversation = card["conversation"]?.string { lines.append("  " + ConfigSeal.inert(conversation, limit: 300)) }
        lines.append("  " + inert(card["recipient"], 300))
        return lines
    }
}
