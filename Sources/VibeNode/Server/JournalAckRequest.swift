import Foundation
import VibeCore

/// The journal's acknowledgment as a kind (`journal.ack`, the no-terminal inventory's C9, decision N6; group G3 of
/// v2-remaining): the user's voice, the typed code, then the vault's record of the action (`Requests.voiced`, before the
/// act), which is the acknowledgment's record: N6's "recorded in the vault as the user's". The act writes nothing more.
///
/// **On the Mac, approved at its dialog, it clears the host restart's line** (the owner's report of 2026-12-08: `status
/// --ack` was refused there, "journal.ack has no dialog the Mac can show", and nothing could clear the line). The Mac's
/// node has no journal, so the restart line (`status`'s `restart`) is the one mark its `status` shows; a `journal.ack`
/// approved at the Mac's dialog, Touch ID for that one request, a biometric of its own (`approvalJudgment` keeps, by
/// the action id it approved, the restart the dialog named: `approvedAcks`), marks that restart acknowledged
/// (`LeadEngine.acknowledgeRestart`, kept in `engine.json`), and `status` no longer shows it; a later restart shows
/// again, and one that came while the dialog was open isn't marked (the reply says to ack again). A typed code, a page or any other rule's request records only the vault's record,
/// as below. Its dialog names the restart it acknowledges, by its time (`ApprovalCard`'s `journalAckParts`).
///
/// **It writes no journal entry, and doesn't clear the journal's marks, by design** (the blind check of G3, 2026-11-27). An
/// acknowledgment in the journal counts only when journald stamps it with a terminal scope's cgroup
/// (`NodeJournal.passes`, `acknowledged`): any process of the user's can write an entry, and only journald's own fields
/// say who sent it. An entry the server wrote would come from the node's unit, so it would never count, and
/// `NodeJournal.marks` would say on every `status` that an entry of the command line's came from a cgroup not a
/// terminal's (the forged-entry alarm of the 2026-11-17 review), a line no ack clears. So the server never writes one.
/// What makes this record count is the device keys track's slices 14 and 15: the reader (`NodeJournal.acknowledged`,
/// `status`) taking the vault's record of a `journal.ack` made under the device's key with a biometric of its own, with
/// its security review. Until then `vibeswitcher status --ack` in a terminal clears the marks, and the reply says so.
///
/// **A guarded change, not a page's yet** (`KindSpec`: `.terminalOnly`): it clears marks that say a start or a request
/// nobody explained.
extension WireKinds {
    public enum JournalAck: WireChangeKind {
        public static let kind = "journal.ack"
        public typealias Args = WireNoArgs
        /// `recorded`: where the acknowledgment is kept (`vault`); `counts`: whether `status` counts it (true only for one
        /// approved at the Mac's dialog, above; false elsewhere until slices 14–15); `said`: that, in words.
        public struct Result: Codable, Sendable, Equatable {
            public var recorded: String?
            public var counts: Bool?
            public var said: String?
            public init(recorded: String, counts: Bool, said: String) {
                self.recorded = recorded
                self.counts = counts
                self.said = said
            }
        }
    }
}

/// The acknowledgment's entry, the command line's and the server's alike.
public enum JournalAck {
    /// A `journal.ack` approved at the Mac's dialog: the restart that dialog named (its time; nil: none stood), so the
    /// act marks that restart and no other (a host restart while the dialog was open isn't the one approved).
    public struct Approved: Equatable, Sendable {
        public var restartAt: Double?
        public init(restartAt: Double?) { self.restartAt = restartAt }
    }

    /// What the server's reply says when the restart standing at the act isn't the one the dialog named.
    public static let restartChangedSaid = "recorded in the vault as yours, but the node restarted again while the dialog was open, so nothing "
        + "was marked: run `vibeswitcher status --ack` again to acknowledge the restart `vibeswitcher status` shows now"

    /// The journal entry of an acknowledgment under `action`: ids only (`NodeJournal.entry`).
    public static func entry(action: String) -> [(name: String, value: String)] { NodeJournal.entry(event: "ack", action: action) }

    /// What the typed code acknowledges.
    public static let what = "This acknowledges the starts, stops and restarts the journal shows."

    /// Where `status --ack` records an acknowledgment.
    public enum Route: Equatable, Sendable {
        /// The journal, by the command line's own entry (Linux's user's node; a scratch node with its test's stand-in).
        case journal
        /// The node's server (`journal.ack`: the user's voice, then the vault's record): a system with no journal.
        case server
        /// Nowhere: why.
        case none(String)
    }

    /// The route for a node: a scratch node with its test's journal stand-in (`standIn`) writes there; on a system with
    /// no journal (`systemJournal` false: the Mac, whose node runs under launchd; no `/run/systemd/journal/socket`
    /// there, so the entry "couldn't be written") the acknowledgment goes to the node's server, the user's node's and a
    /// scratch node's alike; a scratch node without a stand-in on a system that has a journal never writes the user's.
    public static func route(scratch: Bool, standIn: Bool, systemJournal: Bool) -> Route {
        if scratch, standIn { return .journal }
        if !systemJournal { return .server }
        return scratch ? .none(NoJournal.noStandIn) : .journal
    }

    /// What the approval shows for an acknowledgment recorded by the node's server.
    public static let whatOnServer = "This records in the node's vault that you have seen the starts, stops and restarts `vibeswitcher status` shows."

    /// What the command line says once the server recorded it (`route`'s `server`), in place of the server's own words
    /// (`serverSaid` names a journal's marks and a terminal's `status --ack`, which is this very command here).
    public static let recordedOnServer = "acknowledged: recorded in the node's vault as yours. This system has no journal, so `vibeswitcher status` "
        + "has no journal marks to clear; a restart it shows stays until its notice is settled"

    /// What the server's reply says for an acknowledgment approved at the Mac's dialog: the restart it marked seen, by
    /// its time (`at`), or that none stood.
    public static func clearedSaid(restartAt at: Date?) -> String {
        guard let at else { return "recorded in the vault as yours; no node restart stood, so `vibeswitcher status` had no restart line to clear" }
        return "recorded in the vault as yours; `vibeswitcher status` no longer shows the node's restart at \(NodeWire.dateText(at)) "
            + "(the notice of each project it ended stays until a lead starts there)"
    }

    /// What the server's reply says.
    public static let serverSaid = "recorded in the vault as yours; `vibeswitcher status` doesn't count it yet (the device keys track's slices 14 and 15 "
        + "change its reader), so the marks stay until `vibeswitcher status --ack` in a terminal (on the Mac, approved at its Touch ID dialog, "
        + "it clears the node's restart line)"
}

/// Writes an entry to the journal and stays until the journal holds it (`NodeJournal.awaitEntry`): journald stamps
/// `_SYSTEMD_CGROUP` as it takes the datagram, and a writer gone by then leaves an entry that never counts. The entry
/// carries a nonce (`NodeJournal.entryField`) and is looked for again every `pause`, up to `patience`. The command
/// line's (`NodeContext.writeJournal`, `status --ack` among its entries); never the server's (`journal.ack` above).
public struct JournalWriter: Sendable {
    /// Sends one datagram of `fields`: true when it went.
    public var send: @Sendable ([(name: String, value: String)]) -> Bool
    /// The journal's entries that carry the nonce, as it holds them now; nil when it can't be read this time.
    public var read: @Sendable (String) -> [JournalEntry]?
    public var patience: TimeInterval
    public var pause: TimeInterval

    public init(send: @escaping @Sendable ([(name: String, value: String)]) -> Bool, read: @escaping @Sendable (String) -> [JournalEntry]?,
                patience: TimeInterval, pause: TimeInterval) {
        self.send = send
        self.read = read
        self.patience = patience
        self.pause = pause
    }

    /// What became of `fields` once sent; nil when the datagram didn't go.
    public func write(_ fields: [(name: String, value: String)]) -> NodeJournal.Written? {
        let nonce = UUID().uuidString.lowercased()
        guard send(fields + [(NodeJournal.entryField, nonce)]) else { return nil }
        return NodeJournal.awaitEntry(nonce: nonce, patience: patience, pause: pause, awake: MacTime.real.awake,
                                      sleep: { usleep(useconds_t($0 * 1_000_000)) }, read: { read(nonce) })
    }
}

extension Requests {
    /// `journal.ack`: its record, the vault's, made already (`voiced`). Approved at the Mac's dialog (`approvedAck`), the
    /// restart that dialog named is marked acknowledged, if it still stands, and the reply says `status` counts it; else
    /// it says `status` doesn't count it yet, or that the restart changed while the dialog was open. No journal entry is written (the type's comment). On `queue`.
    func journalAck(_ request: NodeWire.Request, reply: @escaping (NodeWire.Reply) -> Void) {
        guard let approved = approvedAck(request), let engine else {
            return reply(.init(re: request.id, typed: WireKinds.JournalAck.Result(recorded: "vault", counts: false, said: JournalAck.serverSaid)))
        }
        // Only the restart the dialog named: one that came while it was open (or none left) is marked by nothing here.
        guard engine.hostRestart?.at == approved.restartAt else {
            note("journal.ack (action \(request.action ?? "none")) approved at the Mac's dialog for another restart than stands now: nothing marked")
            return reply(.init(re: request.id, typed: WireKinds.JournalAck.Result(recorded: "vault", counts: false, said: JournalAck.restartChangedSaid)))
        }
        let at = engine.acknowledgeRestart().map { Date(timeIntervalSince1970: $0) }
        note("journal.ack (action \(request.action ?? "none")) approved at the Mac's dialog: " + (at.map { "the restart at \(NodeWire.dateText($0)) acknowledged" } ?? "no restart stood"))
        reply(.init(re: request.id, typed: WireKinds.JournalAck.Result(recorded: "vault", counts: true, said: JournalAck.clearedSaid(restartAt: at))))
    }

    /// What the Mac's dialog approved for `request`, taken (once): the restart it named, recorded by `approvalJudgment`
    /// for this action id once Touch ID approved it (`approvedAcks`), under the Mac's rule, from no page (`pageMarks`).
    /// Nil for a typed code (any other rule), a page's act, or an action no dialog approved. On `queue`.
    func approvedAck(_ request: NodeWire.Request) -> JournalAck.Approved? {
        guard let action = request.action?.lowercased(), let approved = approvedAcks.removeValue(forKey: action) else { return nil }
        guard rule.mode == .approval, approval != nil, pageMarks[action] == nil else { return nil }
        return approved
    }
}
