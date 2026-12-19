import Foundation
import VibeCore

/// The errands' durable state (the errands design's slice 1, round 4: "The keep as a state machine"): what the keep holds,
/// as a value. `Errands.committed` is the one the last landed write holds; a change (`Change`) is applied to a copy, and
/// the copy is what the next write carries. Nothing here is seen, delivered or acknowledged: `Errands` does that from a
/// ledger that landed.
struct ErrandLedger: Equatable {
    /// A card in the keep: `open`, or `settled` (closed, with the act that settled it) until its effects are done.
    struct Entry: Equatable {
        var card: ErrandCard
        var act: String?
    }

    /// A card whose ending's effects are all done, kept a day for its act's retry.
    struct Done: Equatable {
        var id: String
        var act: String
        var state: ErrandCard.State
        var at: Date
    }

    /// One durable transition (the design's T1 to T5).
    enum Change: Equatable {
        /// T1: admitted open, its count debited, its request filed.
        case admit(ErrandCard)
        /// T2: closed as `card` says, by act `act`.
        case settle(ErrandCard, act: String)
        /// T3: its effects all done.
        case done(String, at: Date)
        /// T4: the session muted until the later of its committed end and `until`, by the user's act `act` at `at`.
        case mute(String, until: Date, act: String, at: Date)
        /// T5: counts, mutes and `done` entries past their time forgotten.
        case prune(Date)
    }

    var generation = 0
    var cards: [String: Entry] = [:]
    var done: [String: Done] = [:]
    /// The user's mutes' act ids, each with when it was taken, for a day: with the `settled` and `done` entries' acts,
    /// every user act the keep holds, so an act id is never taken twice (another kind under it is refused) and a mute's
    /// retry is told it was done.
    var muteActs: [String: Date] = [:]
    var admission = ErrandAdmission()
    var mutes: [String: Date] = [:]
    var filed: Set<String> = []

    /// How long a `done` entry is kept (a retry of the act that ended its card is told so for that long).
    static let doneKept: TimeInterval = 24 * 3600

    var open: [ErrandCard] { cards.values.map(\.card).filter(\.isOpen) }
    var settled: [Entry] { cards.values.filter { !$0.card.isOpen } }

    /// `change` applied.
    mutating func apply(_ change: Change) {
        switch change {
        case .admit(let card):
            admission.debit(session: card.asker.session, project: card.asker.project, at: card.admittedAt)
            filed.insert(card.request)
            cards[card.id] = Entry(card: card, act: nil)
        case .settle(let card, let act):
            var closed = card
            closed.draft = nil
            closed.draftRevision = 0
            cards[card.id] = Entry(card: closed, act: act)
        case .done(let id, let at):
            guard let entry = cards[id], !entry.card.isOpen else { return }
            cards[id] = nil
            done[id] = Done(id: id, act: entry.act ?? "", state: entry.card.state, at: at)
        case .mute(let session, let until, let act, let at):
            mutes[session] = max(mutes[session] ?? until, until)
            muteActs[act] = at
        case .prune(let now):
            admission.prune(now: now)
            mutes = mutes.filter { $0.value > now }
            done = done.filter { now.timeIntervalSince($0.value.at) < Self.doneKept }
            muteActs = muteActs.filter { now.timeIntervalSince($0.value) < Self.doneKept }
        }
    }

    func applying(_ changes: [Change]) -> ErrandLedger {
        var next = self
        for change in changes { next.apply(change) }
        return next
    }

    /// Whether user act `act` is one this ledger holds (an ending's or a mute's).
    func holds(act: String) -> Bool {
        muteActs[act] != nil || cards.values.contains { $0.act == act } || done.values.contains { $0.act == act }
    }

    /// Whether a prune at `now` would change anything.
    func prunable(now: Date) -> Bool { applying([.prune(now)]) != self }

    // MARK: The keep's file

    /// The ledger as the keep writes it (`ErrandKeep.File`, format 2), oldest card first.
    var file: ErrandKeep.File {
        let entries = cards.values.sorted { ($0.card.admittedAt, $0.card.id) < ($1.card.admittedAt, $1.card.id) }
        return ErrandKeep.File(generation: generation,
                               cards: entries.map { ErrandKeep.kept($0.card, act: $0.act) },
                               done: done.values.sorted { ($0.at, $0.id) < ($1.at, $1.id) }.map { .init(id: $0.id, act: $0.act, state: $0.state.rawValue, at: $0.at) },
                               admitted: admission.admitted.map { .init(at: $0.at, session: $0.session, project: $0.project) },
                               mutes: mutes, muteActs: muteActs, filed: filed.sorted())
    }

    var encoded: Data { ErrandKeep.encoded(file) }

    /// The ledger a keep's file holds; nil when an entry doesn't read back (the keep is then not taken back).
    init?(file: ErrandKeep.File) {
        generation = file.generation
        for kept in file.cards {
            guard let card = ErrandKeep.card(kept), cards[card.id] == nil else { return nil }
            cards[card.id] = Entry(card: card, act: kept.outcome?.act)
        }
        for entry in file.done {
            guard let state = ErrandCard.State(rawValue: entry.state) else { return nil }
            done[entry.id] = Done(id: entry.id, act: entry.act, state: state, at: entry.at)
        }
        admission = ErrandAdmission(admitted: file.admitted.map { .init(at: $0.at, session: $0.session, project: $0.project) })
        mutes = file.mutes
        muteActs = file.muteActs
        filed = Set(file.filed)
    }

    init() {}

    // MARK: Room (the design read's A5)

    /// What an open card may still add when it settles: its answer at its limit, escaped (JSON writes a control
    /// character as six bytes), the outcome's fields and the act id, then its `done` entry.
    static let settleReserve = ErrandAsk.textBytes * 6 + 2048

    /// The bytes this ledger needs, with room for every open card to settle.
    var bytesNeeded: Int { encoded.count + open.count * Self.settleReserve }

    /// Whether this ledger fits the keep with that room.
    var fits: Bool { bytesNeeded <= ErrandKeep.bytesAtMost }
}
