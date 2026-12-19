import Foundation
import VibeCore

/// After a switch of builds, each lead started on an older build is restarted on this one by the node itself
/// (2026-12-06: on build 7 an unattended pending switch told every lead to ask the user to restart it, as a to-do, before
/// it started a worker, so after each switch every project waited on the user). A lead launches its workers with the tool
/// server it was started with, the old build's way, which the new build's seal may hold, and a hold stops every
/// project's launches. So the server records the build each lead session it starts runs (`startedOnThisBuild`,
/// `engine.json`'s `leadBuilds`), and once it runs another build (`Options.build`: a switch, pending or typed, a rollback,
/// an update) each live lead whose record names another build, or none (started before builds were recorded), is behind:
///
/// - its worker and verifier launches are refused by the vault from the first sighting (`holdLeadLaunches`, with
///   `BuildRotation.held`: the node restarts it first), before any of its files is placed: the guarantee isn't only told;
/// - it is told once, from VibeSwitcher, that the node restarts it at its next quiet moment and that it starts no worker
///   or verifier until then (`BuildRotation.told`), at the first look that doesn't fall back at once (so a lead with
///   `lead_rotation: never` reads only the fallback);
/// - at its next quiet moment the lead's rotation (`IdleHandover.swift`) hands it over with this as its reason, whatever
///   `lead_rotation:`'s schedule or the idle rule say: its handover note asked for while its cache is warm (VibeSwitcher's
///   own note when cold, or once an ask went unanswered: `BuildRotation.note`), its last turns, what waited in its inbox,
///   the board with its open questions and the cards as they are (each is the project's, not the session's), and the
///   fresh lead started by this server, so recorded on this build. A question the lead asked on the board doesn't hold
///   it back: the board carries it. The user reads one line in the project's feed (`BuildRotation.feed`, decisions.md's,
///   which the page shows as an update, nothing that needs them) and one in progress.md; nothing is asked of them;
/// - a lead that can't be rotated keeps the to-do as before, saying why (`BuildRotation.fallback`): `lead_rotation:
///   never` at once, or `behindPatience` after it was first seen behind without a rotation (no quiet moment: its turn
///   running, its own question dialog open in its terminal, which a fresh session can't carry, messages to it still
///   being delivered, the user just typing to it; or a merge or audit holding the rotation gate, its transcript
///   unreadable, the board or the vault naming another lead, a rotation that didn't go on). Its launches are no longer
///   refused, and the node leaves it alone, across a restart of the server on that build too (`leadsKeptToDo`).
///
/// The record is a hint, as `OpenSessions` is: a worker of the user's uid can write `engine.json` (read at the server's
/// start). A planted build leaves a lead unrotated (the hold as before this) or rotates one at a quiet moment, its records
/// carried; meanwhile its launches are refused, for at most `behindPatience`, then it falls back. On `queue`.
extension LeadEngine {
    /// A lead found started on another build than this server's: which (nil: none recorded), since when this server knows,
    /// why the last look didn't rotate it, how many notes were asked of it, whether it was told, and whether it fell back
    /// to the to-do.
    struct Behind: Equatable {
        var started: String?
        var since: Date
        var why: String?
        var asks = 0
        /// Told that the node restarts it (or, fallen back, that it can't).
        var told = false
        /// Its launches held in the vault, as far as this server knows (a hold that failed, or that a lost rotation's
        /// restore undid, is asked again at the next look).
        var held = false
        var fellBack = false
    }

    /// How long a lead behind may go without a quiet moment before it falls back to the to-do.
    static let behindPatience: TimeInterval = 30 * 60

    /// `session` was spawned as a lead by this server: started on its build. On `queue`.
    func startedOnThisBuild(_ session: UUID) {
        guard let build = options.build, leadBuilds[session] != build else { return }
        leadBuilds[session] = build
        saveState()
    }

    /// Why `root`'s live lead `session` is restarted on this server's build, when it was started on another and hasn't
    /// fallen back to the to-do; nil otherwise. Its first sighting holds its launches (`behindTold` tells it). On `queue`.
    func behindReason(root: String, session: UUID) -> String? {
        guard let build = options.build else { return nil }
        let started = leadBuilds[session]
        guard started != build else {
            rotation.behind[session] = nil
            // Back on the build it was started on (a rollback or a switch back before its rotation): a hold another
            // build's server set goes, else its launches stay refused for a restart nobody makes.
            liftLaunches(root: root, session: session)
            return nil
        }
        if rotation.behind[session] == nil {
            // One that kept the to-do on this build, before a restart of this server: left alone, as it was.
            let kept = leadsKeptToDo[session] == build
            rotation.behind[session] = Behind(started: started, since: rotation.now(), told: kept, fellBack: kept)
            if !kept {
                note("lead: \(LeadMail.project(of: root)): its lead was started on \(BuildRotation.build(started)), and the node runs build "
                     + "\(build.prefix(12)): it is restarted on it at its next quiet moment, its worker launches refused until then")
            }
        }
        // One that kept the to-do: its launches aren't refused (lifted until the vault said so, across a restart too).
        guard let behind = rotation.behind[session], !behind.fellBack else {
            liftLaunches(root: root, session: session)
            return nil
        }
        if !behind.held {
            rotation.behind[session]?.held = true
            holdLaunches(root: root, session: session, BuildRotation.held(running: build, started: behind.started)) { [weak self] held in
                guard let self else { return }
                if held {
                    self.note("lead: \(LeadMail.project(of: root)): its worker and verifier launches are refused until the node restarts it on build \(build.prefix(12))")
                } else if self.rotation.behind[session]?.fellBack == false {
                    self.rotation.behind[session]?.held = false
                }
            }
        }
        return BuildRotation.reason(running: build, started: behind.started)
    }

    /// `root`'s lead `session`, behind, is told once that the node restarts it (`BuildRotation.told`). On `queue`.
    func behindTold(root: String, session: UUID) {
        guard let build = options.build, let behind = rotation.behind[session], !behind.told, !behind.fellBack else { return }
        rotation.behind[session]?.told = true
        tellLead(root: root, BuildRotation.told(running: build, started: behind.started))
    }

    /// A look at `root`'s lead `session`, behind, that didn't rotate it: why. Past `behindPatience` (or at once when
    /// `final`), it falls back to the to-do (true); otherwise, `tells`, it's told it waits for a quiet moment: not from a
    /// look that stopped before workflow.md was read, which may yet say it never rotates (`lead_rotation: never`, read
    /// only the fallback). On `queue`.
    @discardableResult
    func behindBlocked(root: String, session: UUID, why: String, final: Bool = false, tells: Bool = true) -> Bool {
        guard var behind = rotation.behind[session], !behind.fellBack else { return false }
        behind.why = why
        rotation.behind[session] = behind
        if final || rotation.now().timeIntervalSince(behind.since) >= Self.behindPatience {
            fallBack(root: root, session: session, why: why)
            return true
        }
        if tells { behindTold(root: root, session: session) }
        return false
    }

    /// Whether `session`'s wait for a quiet moment is past `behindPatience`: it falls back, with the last look's why.
    /// On `queue`.
    func behindOverdue(root: String, session: UUID) -> Bool {
        guard let behind = rotation.behind[session], !behind.fellBack,
              rotation.now().timeIntervalSince(behind.since) >= Self.behindPatience else { return false }
        fallBack(root: root, session: session, why: behind.why ?? "it had no quiet moment")
        return true
    }

    /// The lead keeps the to-do: its launches are no longer refused, it is told to ask the user to restart it, saying
    /// why, and the node leaves it alone (`leadsKeptToDo`, across a restart of this server). On `queue`.
    private func fallBack(root: String, session: UUID, why: String) {
        rotation.behind[session]?.fellBack = true
        rotation.behind[session]?.told = true
        let build = options.build ?? ""
        leadsKeptToDo[session] = build
        saveState()
        rotation.lifted.remove(session)
        liftLaunches(root: root, session: session)
        tellLead(root: root, BuildRotation.fallback(running: build, why: why))
        note("lead: \(LeadMail.project(of: root)): its lead wasn't restarted on build \(build.prefix(12)) (\(why)): it asks the user to restart it")
        reads.async({ _ in
            try? BoardStore(root: root).appendProgress("The lead couldn't be restarted on build \(build.prefix(12)) by the node (\(why)): it asks the user to restart it once")
        }) { _ in }
        rotation.event("fell back")
    }

    /// Holds (`reason`) or lifts (nil) `root`'s lead `session`'s worker and verifier launches in the vault, on `reads`
    /// (in order with the look that follows; a test's `rotation.hold` catches it), then `done` on `queue`: whether the
    /// vault took it. A vault that can't (an older host, or one that didn't answer) leaves them as they were.
    func holdLaunches(root: String, session: UUID, _ reason: String?, done: @escaping (Bool) -> Void = { _ in }) {
        if let hold = rotation.hold {
            hold(root, session, reason)
            return done(true)
        }
        let vault = link.vault
        reads.async({ _ in
            (try? vault.holdLeadLaunches(root: root, session: session.uuidString, reason: reason)) != nil
        }) { held in done(held) }
    }

    /// Lifts `root`'s lead `session`'s hold, once the vault took it per server start (`rotation.lifted`): asked again at
    /// the next look when it didn't (the review's nit 2: a lift lost at the fallback left the to-do's lead held). On `queue`.
    func liftLaunches(root: String, session: UUID) {
        guard rotation.lifted.insert(session).inserted else { return }
        holdLaunches(root: root, session: session, nil) { [weak self] lifted in
            if !lifted { self?.rotation.lifted.remove(session) }
        }
    }

    /// Says `text` to `root`'s lead from VibeSwitcher (a test's `rotation.tell` catches it).
    func tellLead(root: String, _ text: String) {
        if let tell = rotation.tell { return tell(root, text) }
        deliver(built: { text }, from: .system("build switch"), root: root, action: nil)
    }

    /// The rotation of a lead behind went through (`commitHandover`): the feed's line, once. On `queue`.
    func behindRotated(root: String, old: UUID) {
        // One that kept the to-do and was rotated on schedule since: no line that says nothing is asked.
        guard let behind = rotation.behind.removeValue(forKey: old), !behind.fellBack, let build = options.build else { return }
        let feed = BuildRotation.feed(running: build, started: behind.started)
        reads.async({ _ in try? BoardStore(root: root).appendDecision(feed.line, why: feed.why) }) { _ in }
    }

    /// The records of sessions that ended go: listed by the host as ended, or no longer listed once the host has listed
    /// its sessions (never before: a lead of this build unrecorded would be taken for one behind). On `queue`.
    func pruneLeadBuilds() {
        guard welcomedOnce, !link.sessions.isEmpty else { return }
        let live = Set(link.sessions.filter(\.isLive).map(\.id))
        let gone = leadBuilds.keys.filter { !live.contains($0) } + leadsKeptToDo.keys.filter { !live.contains($0) && leadBuilds[$0] == nil }
        rotation.behind = rotation.behind.filter { live.contains($0.key) }
        guard !gone.isEmpty else { return }
        for id in gone { leadBuilds[id] = nil }
        leadsKeptToDo = leadsKeptToDo.filter { live.contains($0.key) }
        saveState()
    }
}

/// What a lead behind is told, and what the user reads (`LeadEngine.behindReason`).
enum BuildRotation {
    /// "build 0123456789ab", or what stands for no record.
    static func build(_ commit: String?) -> String {
        commit.map { "build \($0.prefix(12))" } ?? "an earlier build (before builds were recorded)"
    }

    /// The rotation's reason, as progress.md and the lead's line say it.
    static func reason(running: String, started: String?) -> String {
        "the node switched to build \(running.prefix(12)), and the last lead had been started on \(build(started)), so it launched workers the old build's way"
    }

    /// What the lead is told at the first sighting.
    static func told(running: String, started: String?) -> String {
        "The node runs build \(running.prefix(12)) now, and you were started on \(build(started)): until you are restarted you launch workers "
            + "and verifiers the old build's way, which the new build's seal may hold, and a hold stops every project's launches. The node "
            + "restarts you itself at your next quiet moment (a fresh session with your handover note and last turns; the board, its open "
            + "questions and the cards stay as they are): start no worker or verifier until then (the node refuses them). Nothing is asked of the user."
    }

    /// Why a lead isn't between turns, for a look that waited on it.
    static func notQuiet(_ activity: LeadActivity, queued: Bool) -> String {
        switch activity {
        case .working: return "its turn was still running"
        case .needsInput: return "it waited on a prompt in its terminal"
        case .apiError: return "its last turn ended on an API error"
        case .usageLimit: return "it waited on a usage limit"
        case .unknown: return "its hooks didn't say it was between turns"
        case .idle(let background): return background != nil ? "its own background work was still running" : queued ? "a message waited in its inbox" : "the user had just typed to it"
        }
    }

    /// The vault's refusal of a lead behind's worker or verifier launch (`LeadVault.Request.holdLeadLaunches`).
    static func held(running: String, started: String?) -> String {
        "Not started: the node restarts you on build \(running.prefix(12)) first. You were started on \(build(started)), so you launch workers "
            + "and verifiers the old build's way, which this build's seal may hold, and a hold stops every project's launches. The node "
            + "restarts you itself at your next quiet moment, with nothing asked of the user, or tells you within minutes if it can't: "
            + "end your turn, and the fresh lead starts it."
    }

    /// What a lead the node couldn't restart is told: the to-do, and why.
    static func fallback(running: String, why: String) -> String {
        "The node couldn't restart you on build \(running.prefix(12)) itself: \(why). " + PendingSwitches.restartBeforeWorkers
    }

    /// The handover note VibeSwitcher writes for a lead behind whose cache was cold, or that didn't write its own in the
    /// minute it was asked.
    static func note(running: String, started: String?, tail: LeadRotation.Tail?, now: Date) -> String {
        let idle = tail.map { " It had been idle \(Int(now.timeIntervalSince($0.lastResponse) / 60)) minutes with \($0.contextTokens / 1000)k tokens of context." } ?? ""
        return "VibeSwitcher wrote this note: the node switched to build \(running.prefix(12)) and restarted the lead on it (the last one was started on "
            + "\(build(started)))." + idle + " Continue from the board (its tasks and open questions), decisions.md and the last turns with the user: "
            + "nothing there was changed by the restart."
    }

    /// The feed's line for the user (decisions.md's: the page shows it as an update, nothing that needs them) and its why.
    static func feed(running: String, started: String?) -> (line: String, why: String) {
        ("The node switched to build \(running.prefix(12)): this lead was restarted on it. Nothing is asked of you.",
         "VibeSwitcher restarted it at its first quiet moment: a lead started on \(build(started)) launches workers the old build's way, which "
            + "the new build's seal may hold. Its handover note and last turns went to the fresh session; the board, its open questions and the cards stayed.")
    }
}
