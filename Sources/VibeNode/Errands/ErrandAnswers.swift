import Foundation
import VibeCore

/// The one way an errand card closes (the errands design's slice 1): `settle(id:version:outcome:by:act:)`, on the engine's
/// queue. It checks the whole id, the version, the card open, an answer against the errand's shape, and takes the ending
/// (the design's T2); once its write has landed the card closes, is recorded and is delivered to the stamped asker
/// (`ErrandDelivery`, owed until final). The first of answer, decline, cancel, no-answer and expiry wins; every later one
/// is `changed` while the first is being written, then `gone`. A closed card takes no answer (no late answers).
///
/// It calls nothing of the lead's: no `LeadEngine.answer`, no approval or audit grant, no board, no `tellAsUser`. So an
/// option the lead's handler would read as an approval approves nothing here.
public struct ErrandAnswers {
    public enum Outcome: Hashable, Sendable {
        case answer(ErrandCard.Answer)
        case decline
        /// The asker's own.
        case cancel
        /// `decideIn` reached: nobody answered.
        case noAnswer
        /// The deadline reached.
        case expire
    }

    public enum Refusal: Error, Equatable, CustomStringConvertible {
        case gone(String)
        case changed(String)
        case badArgs(String)
        /// Its keep couldn't be written: nothing happened.
        case notKept(String)
        /// Whether its keep landed isn't known yet (`ErrandFiling.unknownWords`).
        case unknown(String)
        /// No change is taken now: held, not restored yet, or a write's result unknown.
        case paused(String)

        public var description: String {
            switch self {
            case .gone(let why), .changed(let why), .badArgs(let why), .notKept(let why), .unknown(let why), .paused(let why): return why
            }
        }

        var code: NodeWire.Code {
            switch self {
            case .gone: return .gone
            case .changed: return .changed
            case .badArgs: return .badArgs
            case .notKept, .unknown: return .internal
            case .paused: return .busy
            }
        }
    }

    unowned let errands: Errands

    /// Why `answer` doesn't fit `card`'s shape, or nil.
    public static func shapeRefusal(_ answer: ErrandCard.Answer, card: ErrandCard) -> String? {
        switch (answer, card.ask.answer) {
        case (.choice(let index), .choice):
            return card.ask.options.indices.contains(index) ? nil : "the reply names no option of card \(card.id)"
        case (.text(let text), .text):
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "the reply is empty" }
            return text.utf8.count <= ErrandAsk.textBytes ? nil : "the reply is \(ErrandAsk.textBytes / 1024) KiB at most"
        case (.choice, .text): return "card \(card.id) takes text, not an option"
        case (.text, .choice): return "card \(card.id) takes one of its options, not text"
        }
    }

    /// Settles card `id` (its whole id) at `version` with `outcome`, by `by` (the device or terminal that answered;
    /// `nobody` for a timeout), as act `act` (the user's request's action id, `cancel:<nonce>`, `sweep:<card>`), which its
    /// `settled` and `done` entries name; `then` on the engine's queue with the closed card, or why not. On the engine's
    /// queue.
    ///
    /// The design's T2: taken against `tentative` (another ending taken and not yet landed is `changed`), written, and
    /// only once that write has landed is the card closed to what pages and the asker see, recorded, delivered and
    /// acknowledged. A write the vault refused leaves the card open and the act refused; one whose result isn't known is
    /// told so, and its retry is told the ending if it landed (`Errands.ledgerAck`).
    public func settle(id: String, version: Int, outcome: Outcome, by: String, act: String,
                       then: @escaping (Result<ErrandCard, Refusal>) -> Void = { _ in }) {
        dispatchPrecondition(condition: .onQueue(errands.queue))
        guard var card = errands.cards.card(id) else { return then(.failure(.gone("no errand card \(ConfigSeal.inert(id, limit: 80))"))) }
        guard card.version == version else {
            return then(.failure(.changed("errand card \(card.id) is at version \(card.version), not \(version): read it again")))
        }
        guard card.isOpen else { return then(.failure(.gone("errand card \(card.id) is closed (\(card.state.rawValue)): it takes nothing more"))) }
        guard !errands.reserved.contains(card.id) else {
            return then(.failure(.changed("errand card \(card.id) is being settled: read it again")))
        }
        if let refusal = errands.notTaking { return then(.failure(refusal)) }
        switch outcome {
        case .answer(let answer):
            if let why = Self.shapeRefusal(answer, card: card) { return then(.failure(.badArgs(why))) }
            card.state = .answered
            card.answer = answer
            card.answeredBy = by
        case .decline:
            card.state = .declined
            card.answeredBy = by
        case .cancel: card.state = .cancelled
        case .noAnswer: card.state = .noAnswer
        case .expire: card.state = .expired
        }
        card.draft = nil
        card.draftRevision = 0
        card.closedAt = errands.now()
        let closed = card
        let act = act.lowercased()
        let errands = errands
        errands.reserved.insert(closed.id)
        errands.take(.settle(closed, act: act)) { result in
            switch result {
            case .landed: then(.success(errands.cards.card(closed.id) ?? closed))
            case .failed: then(.failure(.notKept("errand card \(closed.id)'s ending couldn't be kept on this node, so it isn't settled")))
            case .unknown: then(.failure(.unknown(ErrandFiling.unknownWords)))
            case .paused: then(.failure(.paused(Errands.pausedWords)))
            }
        }
    }
}
