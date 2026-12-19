import Foundation
import VibeCore

/// A running lead the vault gives no role (`LeadEngine.roleless`): its session, and what `status` says of it.
public struct Roleless: Equatable, Sendable {
    public var session: UUID
    public var text: String
}

/// The engine across restarts (the engine plan's E8; the app's `keepRunningLeads` and `keepRunning`,
/// `LeadController.swift` 960-993, and the rebind of `startLead(root:running:)`, 915-950, which `LeadStart` keeps).
///
/// **At every server start** the engine reads `engine.json` (`restoreState`): the held messages (a `.user` one the
/// user's only when the vault's record of the user's actions holds its action, EN-D9), the witness's told keys and
/// auto_advance's first sightings (so nothing is told or nudged twice), the last host start it saw and the roots with a
/// lead under that host. At its first welcome each live lead session the vault binds the role to is bound to it again
/// (`keepRunningLeads`); one it doesn't bind is left as it is and `status` says so. The open cards come back from
/// `cards.json` while the vault vouches for its bytes (`CardKeep`); when they couldn't be taken back, each running lead
/// is told so, naming no question (`tellCardsDropped`): it asks again, from its own conversation, what it still needs.
/// Answers and holds are taken only from the user at the command line (E6): nothing at rest is.
///
/// **After a host restart** (the welcome's start time isn't the one `engine.json` holds) every project's lead and team
/// ended with the old host, and its vault started over: `status` says the team is gone, project by project, until a lead
/// starts there again, and gives the restart for the command line to show with how the host ended and whether a
/// `vibeswitcher start` explains it (the journal's, EN-D15). What the user then runs (`config held`, `config accept`,
/// `base show`, `base accept`) is E6's, with the snapshot of the last accept (`AcceptedSnapshot`) as a diff aid.
extension LeadEngine {
    /// Takes back what `engine.json` holds (at the engine's start, before anything is asked of it).
    func restoreState() {
        let loaded = EngineState.load(root: root)
        if let problem = loaded.problem { note("engine state: \(problem)") }
        let state = loaded.state
        restoreHeld(state.held)
        told = Set(state.told ?? [])
        advanceSeen = (state.firstSightings ?? [:]).mapValues { Date(timeIntervalSince1970: $0) }
        lastHostStart = state.hostStartedAt
        knownLeads = Set(state.leads ?? [])
        hostRestart = state.restart
        reopen = state.reopen ?? [:]
        reopens.carried = state.carried ?? [:]
        openSessionsWatch.restore(open: state.open, ended: state.ended ?? [])
        leadBuilds = Dictionary((state.leadBuilds ?? [:]).compactMap { key, build in UUID(uuidString: key).map { ($0, build) } }, uniquingKeysWith: { first, _ in first })
        leadsKeptToDo = Dictionary((state.leadsKeptToDo ?? [:]).compactMap { key, build in UUID(uuidString: key).map { ($0, build) } }, uniquingKeysWith: { first, _ in first })
        countFormerLeadWaits()
        listGoneProjects()
    }

    /// `formerLeadWaits` counted again for the projects a host restart ended a lead of, each from its reopen record's
    /// terminal and agent pid (the node's own record, never the board), read off the queue. On `queue`.
    func countFormerLeadWaits() {
        let records = (hostRestart?.gone ?? []).compactMap { root in reopen[root].flatMap { record in
            record.tty.flatMap { tty in record.pid.map { (root, tty, $0) } } } }
        let node = root
        reads.async({ _ in
            Dictionary(records.map { root, tty, pid in (root, SteerInbox.pending(tty: tty, root: node).filter { $0.agentPid == pid }.count) },
                       uniquingKeysWith: { first, _ in first })
        }) { [weak self] counts in
            self?.formerLeadWaits = counts.filter { $0.value > 0 }
        }
    }

    /// Everything `engine.json` keeps, as it is now. On `queue`.
    func stateAtRest() -> EngineState {
        var state = EngineState(held: heldAtRest(), told: told.sorted(), firstSightings: advanceSeen.mapValues(\.timeIntervalSince1970),
                    hostStartedAt: lastHostStart, leads: knownLeads.sorted(), restart: hostRestart,
                    reopen: reopen.isEmpty ? nil : reopen, open: openSessions,
                    ended: endedSessions.isEmpty ? nil : endedSessions,
                    leadBuilds: leadBuilds.isEmpty ? nil : Dictionary(uniqueKeysWithValues: leadBuilds.map { ($0.key.uuidString, $0.value) }),
                    leadsKeptToDo: leadsKeptToDo.isEmpty ? nil : Dictionary(uniqueKeysWithValues: leadsKeptToDo.map { ($0.key.uuidString, $0.value) }))
        state.carried = carriedAtRest
        return state
    }

    /// `engine.json` written on `reads` (in order with every other write there). On `queue`.
    func saveState() {
        let (state, root) = (stateAtRest(), self.root)
        reads.async({ _ in Result { try state.save(root: root) } }) { [weak self] saved in
            if case .failure(let error) = saved { self?.note("engine state: \(EngineState.url(root: root).path) not written: \(error)") }
        }
    }

    /// The roots with a lead running now join those `engine.json` keeps (a host restart ends them). On `queue`.
    func noteKnownLeads() {
        noteReopen()
        noteOpenSessions()
        let running = Set(leads.leads.values.filter { $0.session != nil }.map(\.root))
        guard !running.isSubset(of: knownLeads) else { return }
        knownLeads.formUnion(running)
        saveState()
    }

    /// At each welcome (`welcomed`): a host start other than the one `engine.json` holds is a host restart; this engine's
    /// first welcome is the server's start, where the running leads are bound again and, when the same host welcomed
    /// the server before it, told which questions the user no longer sees. On `queue`.
    func restartLook() {
        let first = !welcomedOnce
        welcomedOnce = true
        var tell = false
        if let started = link.hostStartedAt?.timeIntervalSince1970 {
            if let last = lastHostStart, abs(last - started) > 0.001 {
                hostRestarted(at: started, before: last)
            } else if first, lastHostStart != nil {
                tell = true
            }
            if lastHostStart.map({ abs($0 - started) > 0.001 }) ?? true {
                lastHostStart = started
                saveState()
            }
        }
        if first || rebindAgain { keepRunningLeads() }
        // The cards the server before this one kept (`CardKeep`), taken back first: the leads are told only when they
        // couldn't be. A restore the vault couldn't be asked for at an earlier welcome asks again at this one.
        if first {
            restoreCards { [weak self] in if tell, self?.cardKeep.dropped == true { self?.tellCardsDropped() } }
        } else {
            askKeptCards()
        }
    }

    /// The host that welcomed the engine isn't the one before (`at`, `before`): every project's lead and team ended with
    /// the old one, and its vault started over. Said in the log and, project by project, in `status`. What was held for
    /// a lead that ended with it is dropped, project by project in the log: a lead started later never gets the old
    /// team's news or an answer to a question it didn't ask. On `queue`.
    func hostRestarted(at: Double, before: Double) {
        let ended = knownLeads, waiting = Set(hostRestart?.reopening ?? [])
        let gone = knownLeads.union(hostRestart?.gone ?? []).union(heldAtRest().map(\.root))
        hostRestart = EngineState.Restart(at: at, before: before, gone: gone.sorted(), sessions: endedSessions(before: before))
        // The leads that ran under the host that ended, reopened by the node itself (`RestartResume.swift`).
        armReopen(ended: ended, waiting: waiting)
        listGoneProjects()
        openSessions = nil
        knownLeads = Set(leads.leads.values.filter { $0.session != nil }.map(\.root))
        for root in gone.sorted() {
            let taken = leads.takeHeld(project: NodeIds.project(root: root))
            // What was carried from an ended lead's inbox is held on for the lead that follows (`holdCarried`).
            let carried = Set(reopens.carried[root] ?? [])
            let kept = taken.filter { carried.contains($0.id) }
            if !kept.isEmpty { leads.replaceHeld(root: root, with: kept) }
            let dropped = taken.filter { !carried.contains($0.id) }
            guard !dropped.isEmpty else { continue }
            note("the session host restarted: dropped \(dropped.count) message(s) held for the lead of \(LeadMail.project(of: root)), "
                 + "which ended with it")
        }
        note("the session host restarted (it started at \(NodeWire.dateText(Date(timeIntervalSince1970: at))), the one before at "
             + "\(NodeWire.dateText(Date(timeIntervalSince1970: before)))): "
             + (gone.isEmpty ? "no lead ran under the old one" : "the leads and teams of \(gone.sorted().map { LeadMail.project(of: $0) }.joined(separator: ", ")) ended with it")
             + "; its vault started over")
        saveState()
        countFormerLeadWaits()
        reopenEndedLeads()
    }

    /// A lead started in `root`: a host restart's notice for it is over, and so is a notice of a lead without its role
    /// there. On `queue`.
    /// Each project whose lead a host restart ended, kept in the `leads` collection with when (F22 of 2026-11-29: after
    /// the restart the page said "Nothing on this node yet" though the project was on disk; only a notice under This node
    /// named it). The page lists it as a project whose lead isn't running, with Resume and Start fresh. On `queue`.
    func listGoneProjects() {
        guard let restart = hostRestart else { return }
        let at = Date(timeIntervalSince1970: restart.at)
        for root in restart.gone {
            // Kept as `reopenRefusal` judges it, so the page's offer and the start's answer can't disagree.
            let resumable = reopenRefusal(root: root) == nil
            let lead = leads.leads[NodeIds.project(root: root)]
            guard lead?.endedByRestart != at || lead?.resumable != resumable else { continue }
            leads.lead(root: root) {
                $0.endedByRestart = at
                $0.resumable = resumable
            }
        }
    }

    func teamStarted(root: String) {
        roleless[root] = nil
        firstLooksOwed[root] = nil
        if leads.leads[NodeIds.project(root: root)]?.endedByRestart != nil {
            leads.lead(root: root) {
                $0.endedByRestart = nil
                $0.resumable = false
            }
        }
        guard var restart = hostRestart, restart.gone.contains(root) else { return }
        restart.gone.removeAll { $0 == root }
        hostRestart = restart
        formerLeadWaits[root] = nil
        saveState()
    }

    /// What `status` says of a host restart, one notice per project whose team it ended, until a lead starts there.
    var restartNotices: [String] {
        guard let restart = hostRestart else { return [] }
        return leadRestartNotices + reopenByItselfNotices + sessionsNotice(restart, at: NodeWire.dateText(Date(timeIntervalSince1970: restart.at)))
    }

    /// `restartNotices` less the user's own sessions' (the page shows that one as its card, `reopenOfferValue`).
    var leadRestartNotices: [String] {
        guard let restart = hostRestart else { return [] }
        let at = NodeWire.dateText(Date(timeIntervalSince1970: restart.at))
        return restart.gone.map { root in
            if restart.reopening?.contains(root) == true {
                return "the node restarted at \(at): the lead and team of \(LeadMail.project(of: root)) (\(root)) ended with it, and the node "
                    + "reopens its lead by itself (restart_reopens_leads)"
                    + (firstLooksOwed[root] != nil ? " once you confirm the project's rules and base: `vibeswitcher config held \(ShellWord.quote(root)) --long`, "
                        + "then `vibeswitcher base show \(ShellWord.quote(root))`" : "")
            }
            return "the node restarted at \(at): the lead and team of \(LeadMail.project(of: root)) (\(root)) ended with it, and the node asks you "
                + "to confirm the project's rules and base once: `vibeswitcher config held \(ShellWord.quote(root)) --long`, then `vibeswitcher base show \(ShellWord.quote(root))`, "
                + "reading the values, then " + reopenStep(root: root)
                + (formerLeadWaits[root].map { ". \($0) message(s) wait in the inbox of the lead that ended: `vibeswitcher lead \(ShellWord.quote(root)) --resume` takes them" } ?? "")
        }
    }

    /// What a host restart resets (the security document's S7).
    public static let resetByRestart = "the team's roles and grants, verdicts, audits, approvals, the recorded heads, the guard rails' hashes, "
        + "the review floor, the config seal and the user's sealing key, and the feature plugins turned on or off (each back at its "
        + "default: `vibeswitcher plugin list`)"

    /// `status`'s `restart`: the last host restart, while a project's notice stands; `acknowledged` once the user
    /// acknowledged this very restart at the Mac's dialog (`acknowledgeRestart`), when `status` no longer shows its line.
    /// On `queue`.
    var restartValue: NodeWire.Value {
        guard let restart = hostRestart else { return .null }
        return .object(["at": .date(Date(timeIntervalSince1970: restart.at)), "before": .date(Date(timeIntervalSince1970: restart.before)),
                        "gone": .array(restart.gone.map(NodeWire.Value.string)), "reset": .string(Self.resetByRestart),
                        "sessions": .int(restart.sessions?.count ?? 0), "acknowledged": .bool(restart.acknowledged == restart.at)])
    }

    /// A `journal.ack` approved at the Mac's dialog (`Requests.journalAck`): the host restart standing now is marked
    /// acknowledged (its time kept, `EngineState.Restart.acknowledged`) and saved, so `status` no longer shows its line;
    /// each project's notice stays until a lead starts there. The restart's time, or nil when none stands. On `queue`.
    @discardableResult
    func acknowledgeRestart() -> Double? {
        guard var restart = hostRestart else { return nil }
        restart.acknowledged = restart.at
        hostRestart = restart
        saveState()
        return restart.at
    }

    // MARK: The server's start

    /// Each live lead session the vault binds its project's lead role to, bound to it again (the app's
    /// `keepRunningLeads`, `LeadController` 960-993): which lead holds each root is read from its board on `reads`, the
    /// vault asked off the engine's queue. One the vault gives no role (it binds the role to no session, or another) is
    /// left as it is: `status` says so while it runs. Each session once; one the vault couldn't be asked about, or a
    /// pass the link dropped under (before its board read or after it), is tried again at the next refresh or welcome.
    /// On `queue`.
    func keepRunningLeads() {
        guard !keepingRunning else { return }
        guard link.state == .connected else {
            rebindAgain = true
            return
        }
        keepingRunning = true
        rebindAgain = false
        let sessions = link.sessions
        reads.async({ files in LeadStore.leadSessions(sessions) { files.names.board($0).leadSession } }) { [weak self] running in
            guard let self else { return }
            self.keepingRunning = false
            guard self.link.state == .connected else {
                self.rebindAgain = true
                return
            }
            self.keepRunning(running)
        }
    }

    private func keepRunning(_ running: [String: HostSession]) {
        let vault = link.vault
        for (root, session) in running.sorted(by: { $0.key < $1.key }) where adopting.insert(session.id).inserted {
            let project = LeadMail.project(of: root)
            work.async { [weak self] in
                let kept: Result<LeadVault.Member?, Error> = Result { try vault.rebindLead(root: root, session: session.id.uuidString) }
                guard let self else { return }
                self.queue.async {
                    switch kept {
                    case .failure(let error):
                        self.note("lead: couldn't bind the running lead of \(project) again: \(error)")
                        self.adopting.remove(session.id)
                        self.rebindAgain = true
                    case .success(.some):
                        self.note("lead: kept the running lead of \(project) (session \(session.id.uuidString.prefix(8)))")
                        self.roleless[root] = nil
                        self.leads.lead(root: root) { $0.bound = session.id.uuidString }
                    case .success(.none):
                        self.note("lead: the running lead of \(project) (session \(session.id.uuidString.prefix(8))) holds no role in the vault; left as it is")
                        self.roleless[root] = Roleless(session: session.id, text:
                            "the lead of \(project) runs (session \(session.id.uuidString.prefix(8))) but the vault binds its role to no session or "
                            + "another, so its tools are off and nothing is sent to it: `vibeswitcher lead \(ShellWord.quote(root)) --replace` starts a lead that takes the role")
                    }
                }
            }
        }
    }

    /// `status`'s notices for the running leads without their role, while each runs. On `queue`.
    var rolelessNotices: [String] {
        let live = Set(link.sessions.filter(\.isLive).map(\.id))
        return roleless.sorted { $0.key < $1.key }.filter { live.contains($0.value.session) }.map(\.value.text)
    }

    /// The server restarted under the same host and the cards the one before it kept couldn't be taken back (`CardKeep`:
    /// the vault didn't vouch for `cards.json`'s bytes, or the file was gone though the vault kept a digest): each
    /// running lead is told so, once, in words that name no question and quote nothing from a file. Not its board's open
    /// questions: `board.json` is any session's to write, and a question a worker put there, told to the lead as
    /// VibeSwitcher's to ask again, would come back as the lead's sealed card (T38, what S3 stops; the blind check of the
    /// question post, 2026-12-05). The lead asks again what it knows it asked. On `queue`.
    func tellCardsDropped() {
        for root in leadRoots.sorted() {
            note("lead: told \(LeadMail.project(of: root))'s lead that its question cards didn't survive the server's restart")
            deliver(built: { Self.droppedText }, from: .system("vibeswitcher"), root: root, action: nil)
        }
    }

    /// What a lead is told when the server restarted and its kept cards couldn't be taken back: nothing of a file.
    static let droppedText = "This node's server restarted, and the cards it kept for the user to answer couldn't be taken back (the "
        + "server's log says why): a question you asked with ask_user before the restart, an approval included, may no longer be "
        + "on a card, and no answer can come to it. Ask again with ask_user, from your own conversation, what you still need "
        + "answered, and withdraw the earlier one with withdraw_question. Don't take questions to ask from board.json: any "
        + "session can write it."
}
