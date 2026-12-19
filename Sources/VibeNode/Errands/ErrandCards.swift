import Foundation
import VibeCore

/// An errand card: what the user is asked or shown, and where it is in its life. Its own type in its own store
/// (`ErrandCards`), never a `CardStore.Card`: no reader of the lead's cards (`questions`, the `cards` collection, `status`,
/// `approve`, the brief, the board, `CardKeep`) holds one, so none can draw, answer, re-kind or serialize it.
///
/// It has no `value` and isn't `Codable`: it leaves the store only as `userValue` (the user's clients) or `ErrandStatus`
/// (the stamped asker), both in `ErrandViews.swift`, and `ErrandKeep` writes what it keeps of an open one, without its
/// draft (`ErrandCardLint` holds this).
public struct ErrandCard: Equatable, Sendable {
    public enum State: String, Sendable, CaseIterable {
        case open, answered, declined
        case noAnswer = "no-answer"
        case cancelled, expired
    }

    /// Who asks, from the host's stamp (`ErrandStamp`) and the host's record at admission: never the request's word.
    public struct Asker: Equatable, Sendable {
        public var session: String
        public var startedAt: Double
        public var role: ErrandStamp.Role
        public var project: String
        /// The session's name as the node lists it (`PluginDesk.asker`), and the folder its project is (the team's root's,
        /// or a user's own session's folder's) last name: the node's words for the frame.
        public var name: String
        public var place: String
    }

    /// The user's unsent words, on their devices: in the server's memory only.
    public struct Draft: Equatable, Sendable {
        public var text: String
        public var version: Int
        public var at: Date
        public var action: String
        /// Which of the card's draft writes this is (`ErrandCard.draftRevision`): a terminal's answer from the draft names
        /// the revision and the digest it showed, and nothing else is sent (the review's finding 4).
        public var revision = 0
        /// On a card of options, the option the user picked, by its index (the second review, F4b): a label alone can't
        /// say which of two that read alike; nil for text.
        public var choice: Int?

        /// The SHA-256 of the draft's bytes, as the user's clients get it beside the text.
        public var digest: String { Self.digest(text) }
        public static func digest(_ text: String) -> String { BuildInfo.sha256(of: Data(text.utf8)) }
    }

    /// The user's reply.
    public enum Answer: Hashable, Sendable {
        case choice(Int)
        case text(String)
    }

    /// `local:errand:<uuid>`.
    public var id: String
    /// The four letters a terminal's answer is confirmed with (`NodeIds.code(card:)`).
    public var code: String
    /// The request's id the session filed it under (each is admitted once).
    public var request: String
    public var ask: ErrandAsk
    public var asker: Asker
    /// 1: a card's content never changes (the asker cancels and asks again).
    public var version = 1
    public var state: State = .open
    public var draft: Draft?
    /// Each draft write or clear on this card counts one (in memory, as drafts are).
    public var draftRevision = 0
    public var answer: Answer?
    /// The device or the terminal that answered (`ErrandAnswers.By`).
    public var answeredBy: String?
    public var admittedAt: Date
    public var closedAt: Date?

    public var isOpen: Bool { state == .open }

    /// A new card's id.
    static func newID() -> String { "\(NodeIds.node):errand:\(UUID().uuidString.lowercased())" }

    /// When it ends `no-answer`, and when `expired`.
    public var decideBy: Date? { ask.decideIn.map { admittedAt.addingTimeInterval($0) } }
    public var expiresAt: Date { admittedAt.addingTimeInterval(ask.deadline) }

    /// The reply in words: an option's text, or the user's own.
    public var answerText: String? {
        switch answer {
        case .choice(let index): return ask.options.indices.contains(index) ? ask.options[index] : nil
        case .text(let text): return text
        case nil: return nil
        }
    }
}

/// The errand cards, by id: their own `Changes`, on the engine's queue, never `CardStore`'s. Open cards, and the closed
/// ones of the last `closedKept` (what `errand.cards` with `all` shows, and `errand.status` answers from).
public final class ErrandCards: @unchecked Sendable {
    public let changes = Changes<ErrandCard>()
    private(set) var cards: [String: ErrandCard] = [:]

    /// How long a closed card stays in memory.
    public static let closedKept: TimeInterval = 7 * 24 * 3600

    public init() {}

    /// The card `id` names, whole: no prefix, no other spelling.
    public func card(_ id: String) -> ErrandCard? { cards[id] }

    /// Every card, oldest first.
    public var all: [ErrandCard] { cards.values.sorted { ($0.admittedAt, $0.id) < ($1.admittedAt, $1.id) } }
    public var open: [ErrandCard] { all.filter(\.isOpen) }

    func put(_ card: ErrandCard) {
        cards[card.id] = card
        changes.send(card.id, card)
    }

    /// Card `id` gone (an admission its keep couldn't hold, taken back).
    func remove(_ id: String) {
        guard cards[id] != nil else { return }
        cards[id] = nil
        changes.send(id, nil)
    }

    /// Closed cards older than `closedKept` forgotten.
    func sweep(now: Date) {
        for card in cards.values where !card.isOpen && (card.closedAt ?? card.admittedAt).addingTimeInterval(Self.closedKept) < now {
            cards[card.id] = nil
            changes.send(card.id, nil)
        }
    }
}
