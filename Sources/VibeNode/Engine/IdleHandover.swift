import Foundation
import VibeCore

/// Lead rotation (the app's `LeadController.rotateIfDue` and `launchRotation`, `LeadController.swift` at main's
/// `26923f7c` 2214-2410, and Settings' `leadRotation`): at each refresh, for the live lead the board names and the vault
/// binds, once its hooks and transcript say it is between turns with nothing waiting in its inbox and no question to
/// the user open (`LeadRotation.quiet`, `LeadRotation.conversationOpen`), the lead goes to a fresh session
/// - on schedule, by workflow.md's `lead_rotation:` (the node's stand-in for the Mac's Settings: `daily`, the session over
///   24 hours old; `context`, the default as on the Mac, Claude's status line saying its context is over 60% full,
///   `LeadContextStore`; `never`, no rotation at all, the idle handover included, as on the Mac);
/// - or idle past `handover_idle_min` with at least `handover_tokens` of context (main's `26923f7c`, `LeadRotation.idle`).
/// The old lead is asked for its own handover note first (`LeadRotation.request`, with a marker its reply starts with,
/// delivered from VibeSwitcher), and its reply within one minute is the note; no reply by then cancels, and the next
/// look is 5 minutes on. An idle lead past its prompt cache's lifetime isn't asked (`LeadRotation.cold`: asking would
/// re-send its whole context): the engine writes the note itself (`LeadRotation.coldNote`). Then a fresh lead is spawned
/// with the old one's last turns and the note, and only after the spawn the board and the vault's role move to it
/// (`LeadVault.rotateLead`, which checks the old lead still holds the role), both put back when either step fails. What
/// waited in the old lead's inbox is held for the new one, the old session is marked a replaced lead
/// (`LeadStore.replacing`) and ended with its tool server at a refresh once the fresh lead holds the role
/// (`ReplacedLeads.swift`; on the Mac it ran on), and progress.md says why.
///
/// The user's typing into the lead with `vibeswitcher send` (or steering it, `--now`) is its input (`noteUserInput`, the
/// app's `noteLeadInput`): the two-minute quiet counts from it (from the engine's start before any), and it drops a note
/// asked for. **Not here, as on the Mac:** keys typed straight into the lead's terminal (the node sees only `send`'s),
/// its input held during the commit, and its count of deliveries that cancels an ask; an idle stretch's tries (`LeadRotation.maxIdleAttempts`) count until the lead
/// answers anything but the engine's own ask (where the Mac counts until the user types), and the commit's last check
/// (between turns, nothing in its inbox) is what keeps a turn that began meanwhile.
extension LeadEngine {
    /// What a look's reading found: nothing that rotates the lead, what does, or (a lead behind, `BuildRotation.swift`)
    /// why it doesn't now, and whether that is final.
    enum BehindLook {
        case none
        case reading(IdleReading)
        case blocked(String, final: Bool = false)

        var reading: IdleReading? {
            if case .reading(let reading) = self { return reading }
            return nil
        }
    }

    /// What a look found that rotates the lead: its transcript and log, its tail, why, whether the idle rule found it
    /// (and the cache cold), the old lead's agent and the rotation gate held.
    struct IdleReading {
        var path: String
        var log: ChatLog
        var tail: LeadRotation.Tail?
        var reason: String
        var idle: Bool
        var cold: Bool
        var agent: LeadAgent
        var gate: FileLock
    }

    /// The idle stretch a lead's handover tries count in: the lead's last response when the first try came, how many
    /// tries, and until when a response is the reply to the engine's own ask (which doesn't start a new stretch).
    struct IdleTries {
        var since: Date
        var count: Int
        var ownUntil: Date?

        /// Whether a lead whose last response is `last` is still in this stretch.
        func holds(_ last: Date?) -> Bool {
            guard let last else { return true }
            return last == since || (ownUntil.map { last <= $0 } ?? false)
        }
    }

    /// workflow.md's `lead_rotation:` (`daily`, `context`, `never`): the Mac's Settings mode, `context` when empty or
    /// not one of the three (the Mac's default).
    static func rotationMode(_ workflow: LeadWorkflow) -> LeadRotationMode {
        LeadRotationMode(rawValue: (workflow.settings["lead_rotation"] ?? "").lowercased()) ?? .context
    }

    /// Rotates `root`'s live lead when it's due. On `queue`, from the refresh.
    func rotateIfDue(root: String) {
        let project = NodeIds.project(root: root)
        guard let id = leads.leads[project]?.session, let session = link.sessions.first(where: { $0.id == id && $0.isLive }) else {
            if !rotation.handingOver.contains(root) { rotation.asked[root] = nil }
            return
        }
        let now = rotation.now()
        // A lead started on another build than this server's is restarted on it at its next quiet moment (`BuildRotation.swift`).
        let behind = behindReason(root: root, session: session.id)
        if behind != nil, !rotation.handingOver.contains(root), rotation.asked[root] == nil, behindOverdue(root: root, session: session.id) { return }
        if !rotation.handingOver.contains(root), let asked = rotation.asked[root] {
            if asked.session != session.id { rotation.asked[root] = nil }
            // The note's minute is up: the running lead stays, and the next look is 5 minutes on.
            else if now.timeIntervalSince(asked.at) > 60 { return cancelAsk(root, now: now) }
        }
        guard !stopping, starting[root] == nil, !rotation.handingOver.contains(root), now >= (rotation.retry[root] ?? .distantPast),
              leads.held[project]?.isEmpty != false, !sendingHeld.contains(root), !posting.contains(root) else {
            if behind != nil, leads.held[project]?.isEmpty == false || sendingHeld.contains(root) || posting.contains(root) {
                behindBlocked(root: root, session: session.id, why: "messages to it were still being delivered", tells: false)
            }
            return
        }
        // The user's last `send` into the lead, else the engine's start.
        let lastInput = max(rotation.started, rotation.userInput[session.id] ?? .distantPast)
        guard now.timeIntervalSince(lastInput) >= 120 else {
            if behind != nil, behindBlocked(root: root, session: session.id, why: "the user had just typed to it, or the server had just started", tells: false) { return }
            return rotation.event("quiet")
        }
        rotation.handingOver.insert(root)
        let (observer, inbox, vault, tries, asked) = (observer, self.root, link.vault, rotation.attempts[session.id], rotation.asked[root])
        let behindAsks = rotation.behind[session.id]?.asks ?? 0
        let context = LeadContextStore(root: self.root, home: home)
        reads.async({ _ -> BehindLook in
            let store = BoardStore(root: root), board = store.load()
            let workflow = LeadWorkflow.load(from: store.folder + "/workflow.md")
            let mode = Self.rotationMode(workflow)
            guard mode != .never else {
                return behind == nil ? .none : .blocked("workflow.md's lead_rotation is never, which turns every rotation off", final: true)
            }
            guard board.leadSession == session.id.uuidString,
                  vault.current(.lead, root: root, task: nil)?.session == session.id.uuidString,
                  let agent = LeadHandover.named(board), agent.tty == session.tty else {
                return behind == nil ? .none : .blocked("the board or the vault didn't name it as the project's lead, so nothing could move its role")
            }
            guard let path = observer.transcript(session, hook: observer.hook(session, agentPid: agent.pid)),
                  let log = try? LeadRotation.reading(path: path) else {
                return behind == nil ? .none : .blocked("its transcript couldn't be read, so its last turns couldn't go to a fresh session")
            }
            let activity = observer.reading(session, agentPid: agent.pid).activity
            let queued = !SteerInbox.pending(tty: agent.tty, root: inbox).filter { $0.agentPid == agent.pid }.isEmpty
            guard LeadRotation.quiet(activity: activity, queued: queued, lastInput: lastInput, now: now) else {
                return behind == nil ? .none : .blocked(BuildRotation.notQuiet(activity, queued: queued))
            }
            // The user's conversation is never cut mid-exchange: a question just asked waits for its answer. After a switch
            // the board's questions don't hold the lead (the board carries them); its own question dialog does.
            if behind != nil, log.pendingQuestions != nil {
                return .blocked("its own question to the user is open in its terminal, which a fresh session can't carry")
            }
            guard behind != nil || !LeadRotation.conversationOpen(openQuestionsAskedAt: board.openQuestions.map(\.askedAt),
                                                                 asking: log.pendingQuestions != nil, now: now) else { return .none }
            let tail = LeadRotation.tail(path: path)
            // Once the note is asked for, the reason stands: the note's own reply ends the idle the rule measured.
            let scheduled = (asked?.session == session.id ? asked?.reason : nil) ?? behind
                ?? LeadRotation.reason(mode: mode, started: session.startedAt,
                                       percent: context.percent(transcript: path, started: session.startedAt), now: now)
            // At most `maxIdleAttempts` tries in one idle stretch: a response other than the reply to an ask starts another.
            let spent = tries.map { $0.count >= LeadRotation.maxIdleAttempts && $0.holds(tail?.lastResponse) } ?? false
            let idle = scheduled == nil && !spent
                ? LeadRotation.idle(tail: tail, idleMinutes: workflow.handoverIdleMinutes, tokens: workflow.handoverTokens, now: now) : nil
            guard let reason = scheduled ?? idle else { return .none }
            guard let gate = FileLock.attempt(LeadRotation.gate(root)) else {
                return behind == nil ? .none : .blocked("a merge or audit held the rotation gate")
            }
            // An idle handover past the cache's lifetime writes its own note: asking would re-send the whole old context.
            // The scheduled rotations ask, as on the Mac; after a switch, once: then VibeSwitcher writes it.
            let cold = (idle != nil || behind != nil) && LeadRotation.cold(tail: tail, now: now)
            return .reading(IdleReading(path: path, log: log, tail: tail, reason: reason, idle: idle != nil,
                                        cold: cold || (behind != nil && behindAsks > 0), agent: agent, gate: gate))
        }) { [weak self] look in
            guard let self else { look.reading?.gate.release(); return }
            guard let reading = look.reading else {
                self.rotation.handingOver.remove(root)
                // A lead behind that falls back to the to-do here says so (`fell back`) instead.
                if case .blocked(let why, let final) = look, self.behindBlocked(root: root, session: session.id, why: why, final: final) { return }
                if let asked, now.timeIntervalSince(asked.at) >= 60 { return self.cancelAsk(root, now: now) }
                return self.rotation.event("checked")
            }
            guard !self.stopping, self.starting[root] == nil, self.leads.held[project]?.isEmpty != false,
                  asked == nil || self.rotation.asked[root]?.marker == asked?.marker else {
                reading.gate.release(); self.rotation.handingOver.remove(root); self.rotation.event("checked"); return
            }
            if asked == nil, reading.idle {
                let last = reading.tail?.lastResponse ?? now
                if var kept = self.rotation.attempts[session.id], kept.holds(last) { kept.count += 1; self.rotation.attempts[session.id] = kept }
                else { self.rotation.attempts[session.id] = IdleTries(since: last, count: 1) }
            }
            if asked == nil, reading.cold, let behind, let build = self.options.build {
                // Restarted at once: nothing to tell the session that ends (its inbox would go to the fresh one).
                self.rotation.behind[session.id]?.told = true
                let note = BuildRotation.note(running: build, started: self.rotation.behind[session.id]?.started, tail: reading.tail, now: now)
                return self.handOver(root: root, old: session, reading: reading, note: note, reason: behind + "; VibeSwitcher wrote the note")
            }
            if asked == nil, reading.cold {
                return self.handOver(root: root, old: session, reading: reading, note: LeadRotation.coldNote(reading.tail, now: now),
                                     reason: reading.reason + "; its prompt cache had expired, so VibeSwitcher wrote the note")
            }
            guard let asked, asked.session == session.id else {
                reading.gate.release()
                self.rotation.handingOver.remove(root)
                if behind != nil {
                    self.behindTold(root: root, session: session.id)
                    self.rotation.behind[session.id]?.asks += 1
                }
                self.ask(root: root, session: session.id, reason: reading.reason, idle: reading.idle, now: now)
                return
            }
            // A fresh completed reply is the note. An old reply, a timeout, an API error or a tool still running leaves
            // the running lead alone. The one minute is a deadline, never a fixed sleep in tests.
            let note = reading.log.entries.reversed().compactMap { entry -> String? in
                guard let at = entry.at, at >= asked.at, at <= asked.at.addingTimeInterval(60),
                      case .reply(let text) = entry.kind, text.contains(asked.marker) else { return nil }
                return text.replacingOccurrences(of: asked.marker, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            }.first
            guard let note, !note.isEmpty else {
                reading.gate.release()
                self.rotation.handingOver.remove(root)
                if now.timeIntervalSince(asked.at) >= 60 { return self.cancelAsk(root, now: now) }
                return self.rotation.event("checked")
            }
            self.rotation.asked[root] = nil
            self.handOver(root: root, old: session, reading: reading, note: note, reason: asked.reason)
        }
    }

    /// Asks `root`'s lead for its handover note (`LeadRotation.request`, with a marker its reply starts with), from
    /// VibeSwitcher; a message that doesn't reach its inbox cancels the ask. On `queue`.
    private func ask(root: String, session: UUID, reason: String, idle: Bool, now: Date) {
        let marker = "VIBESWITCHER_HANDOVER_" + UUID().uuidString
        rotation.asked[root] = (session, now, reason, marker)
        // The reply to this ask doesn't start a new idle stretch.
        if idle { rotation.attempts[session]?.ownUntil = now.addingTimeInterval(120) }
        let message = LeadRotation.request + " Start your reply with this line:\n" + marker + "\nThen write the handover note."
        let done: (Bool) -> Void = { [weak self] sent in
            guard let self, !sent, self.rotation.asked[root]?.marker == marker else { return }
            self.cancelAsk(root, now: self.rotation.now())
        }
        note("lead: \(LeadMail.project(of: root)): asked the lead for its handover note (\(reason))")
        if let request = rotation.request { request(message, root, done) }
        else { deliver(built: { message }, from: .system("scheduled rotation"), root: root, action: nil, then: done) }
        rotation.event("asked")
    }

    /// The ask for `root`'s note is over without a note: the lead stays, and the next look is 5 minutes on. On `queue`.
    private func cancelAsk(_ root: String, now: Date) {
        rotation.asked[root] = nil
        rotation.retry[root] = now.addingTimeInterval(300)
        rotation.event("cancelled")
    }

    /// Spawns the fresh lead, then moves the board and the role to it. On `queue`; `rotation.handingOver` holds `root` until done.
    private func handOver(root: String, old: HostSession, reading: IdleReading, note handoverNote: String, reason: String) {
        let project = (root as NSString).lastPathComponent
        let vault = link.vault
        let (preflight, nodeRoot, temporary, home, inbox) = (self.preflight, self.root, temporaryRoot, self.home, self.root)
        let gate = reading.gate
        let giveUp: (String) -> Void = { [weak self] why in
            guard let self else { gate.release(); return }
            self.note("lead: the rotation of \(LeadMail.project(of: root))'s lead didn't go on: \(why)")
            self.cancelHandover(root)
            gate.release()
            self.behindBlocked(root: root, session: old.id, why: "its rotation didn't go on: \(why)")
            self.rotation.event("cancelled")
        }
        if let why = claims?.grantRefusal(root) { return giveUp(why) }
        guard let server = toolServer else { return giveUp("the server has no --node-root, so the lead's tool server isn't known") }
        work.async { [weak self] in
            let prepared = Result<(program: String, launch: LeadLaunch.Prepared), Error> {
                let program: String
                switch preflight.check() {
                case .failure(let refusal): throw Refused(refusal.description)
                case .success(let path): program = path
                }
                let store = BoardStore(root: root)
                let turns = LastTurns.read(transcript: reading.path, tty: old.tty, home: home, hadRole: true)
                    ?? "No user turns were recorded. Continue from the board and the scheduled handover note."
                guard let file = try LeadLaunch.writeTurns(turns, root: root) else { throw Refused("the last turns weren't written") }
                let noteFile = store.folder + "/scheduled-lead-handover.md"
                try VibePaths.writePrivate(Data(handoverNote.utf8), to: URL(fileURLWithPath: noteFile))
                var workflow = LeadWorkflow.load(from: store.folder + "/workflow.md")
                workflow.baseBranch = workflow.baseBranch ?? store.load().baseBranch
                let policy = WorkingPolicy.load(from: nodeRoot.appendingPathComponent("policy.md"))
                let limits = MacLimits.load(from: nodeRoot.appendingPathComponent(MacLimits.fileName))
                let name = "lead-\(Slug.make(project, taken: []))"
                let base = RecentProjects.shellQuote(program)
                let run = Self.leadRun(workflow, base: base, nodeRoot: nodeRoot, home: home)
                // As a start's (`LeadStart`): a launch folder of its own, reserved and placed whole, then looked at by
                // the lead's rule; the launch folders held, the rotation doesn't go on.
                // Held already: no folder is placed under the hold (the review of bundle 1, N2: each retry added one).
                let early = try vault.leadLaunchLook(root: root)
                if !early.quietEdits.isEmpty {
                    try? store.appendProgress("Agents' config changed while no worker or verifier ran (the user's), sealed as they are: "
                                              + ConfigSeal.list(early.quietEdits))
                }
                let folder = LeadVault.newLaunchName()
                let launch = try LeadLaunch.prepare(
                    role: .lead, root: root, task: nil, base: base,
                    prompt: LeadPrompts.lead(project: project, root: root, workflow: workflow, policy: policy, limits: limits),
                    start: LeadPrompts.leadStart(root: root, goal: nil, note: Self.goalNote, replaced: (old.tty, file), scheduledNote: noteFile),
                    server: server, name: name, model: run.model, advisor: run.advisor,
                    folder: vault.runFolder(root: root, name: folder), cwd: root, temporary: temporary, write: false)
                if let check = try vault.placeLeadLaunch(launch, root: root, name: folder), !check.quietEdits.isEmpty {
                    try? store.appendProgress("Agents' config changed while no worker or verifier ran (the user's), sealed as they are: "
                                              + ConfigSeal.list(check.quietEdits))
                }
                return (program, launch)
            }
            guard let self else { gate.release(); return }
            self.queue.async {
                let program: String, launch: LeadLaunch.Prepared
                switch prepared {
                case .failure(let error): return giveUp("\(error)")
                case .success(let ready): (program, launch) = ready
                }
                guard !self.stopping, self.starting[root] == nil else { return giveUp("a start of the lead came first") }
                let request = SpawnRequest(cwd: root, command: launch.command, env: self.environment(launch, program: program), cols: 120, rows: 40,
                                           keepShell: false, label: "Lead · \(project)", agent: "claude")
                self.spawning(request)
                self.link.spawn(request) { result in
                    guard case .success(let fresh) = result else { return giveUp("the session host didn't start the fresh lead") }
                    self.startedOnThisBuild(fresh.id)
                    self.commitHandover(root: root, old: old, fresh: fresh, agent: reading.agent, reason: reason, gate: gate, inbox: inbox)
                }
            }
        }
    }

    /// The fresh lead runs: the board and the vault's role move to it, only while the old lead still holds both, is
    /// idle, and nothing waits in its inbox; a step that fails puts back what moved. On `queue`.
    private func commitHandover(root: String, old: HostSession, fresh: HostSession, agent: LeadAgent, reason: String, gate: FileLock, inbox: URL) {
        let (vault, observer) = (link.vault, observer)
        reads.async({ _ -> (committed: Bool, waiting: [SteerMessage], endFresh: Bool) in
            let store = BoardStore(root: root)
            let before = store.load()
            let original = vault.current(.lead, root: root, task: nil)
            do {
                guard let original, original.session == old.id.uuidString, LeadHandover.named(before) == agent,
                      observer.reading(old, agentPid: agent.pid).activity == .idle(background: nil),
                      SteerInbox.pending(tty: agent.tty, root: inbox).filter({ $0.agentPid == agent.pid }).isEmpty
                else { throw HandoverChanged() }
                try store.update { board in
                    guard board.leadSession == old.id.uuidString else { throw HandoverChanged() }
                    board.leadSession = fresh.id.uuidString
                    board.leadPid = nil; board.leadTTY = nil
                }
                do { try vault.rotateLead(root: root, expected: old.id.uuidString, session: fresh.id.uuidString) } catch {
                    // A lost reply may follow a transfer that went through: the old session's role goes back too.
                    if vault.current(.lead, root: root, task: nil)?.session == fresh.id.uuidString {
                        try? vault.rotateLead(root: root, expected: fresh.id.uuidString, session: old.id.uuidString, restoring: original)
                    }
                    try store.update { board in
                        board.leadSession = before.leadSession; board.leadPid = before.leadPid; board.leadTTY = before.leadTTY
                    }
                    throw error
                }
                let waiting = LeadHandover.takeWaiting(for: agent, root: inbox)
                try? store.appendProgress("Handed the lead over to a fresh session: \(reason)")
                return (true, waiting, false)
            } catch {
                let restored = vault.current(.lead, root: root, task: nil)?.session == old.id.uuidString
                if !restored {
                    let text = "The lead rotation could not confirm the old lead \(old.id.uuidString) holds its role again. "
                        + "The fresh session \(fresh.id.uuidString) was kept running because it may hold the role. "
                        + "The board and the vault need reconciling before another handover. Error: \(error)"
                    try? store.update { board in board.reports = (board.reports ?? []) + [LeadReport(about: "lead rotation", text: text)] }
                }
                return (false, [], restored)
            }
        }) { [weak self] committed, waiting, endFresh in
            guard let self else { gate.release(); return }
            self.cancelHandover(root)
            defer { gate.release() }
            guard committed else {
                if endFresh { self.link.kill(fresh.id) }
                // A rotation whose reply was lost may have gone through and been undone: the hold went with it, so it's asked again.
                self.rotation.behind[old.id]?.held = false
                self.behindBlocked(root: root, session: old.id, why: "the lead changed while it was being restarted")
                self.note("lead: the rotation of \(LeadMail.project(of: root))'s lead was cancelled: the lead changed meanwhile"
                    + (endFresh ? "" : "; the fresh session was kept, see the board's reports"))
                self.rotation.event(endFresh ? "cancelled" : "retained")
                return
            }
            for message in waiting { self.leads.hold(.init(text: message.text, from: message.from), root: root) }
            self.withdrewFromInbox(waiting.map(\.id))
            self.leads.replacing(old.id, root: root)
            self.behindRotated(root: root, old: old.id)
            self.holders[root] = fresh.id
            let notice = LeadRotation.notice(reason: reason, at: self.rotation.now())
            self.leads.lead(root: root) {
                $0.bound = fresh.id.uuidString
                $0.named = fresh.id.uuidString
                $0.lastStart = notice
                $0.lastStartAt = Date()
            }
            self.leads.update(sessions: self.link.sessions, holders: self.holders)
            self.note("lead: \(LeadMail.project(of: root)): \(notice)")
            if self.options.answersTrust { self.answerTrust(fresh.id, folder: root) }
            self.rotation.event("handed over")
        }
    }

    /// The handover of `root` is over, done or not: the next look waits 5 minutes. On `queue`.
    private func cancelHandover(_ root: String) {
        rotation.handingOver.remove(root)
        rotation.retry[root] = rotation.now().addingTimeInterval(300)
    }

    private struct HandoverChanged: Error, CustomStringConvertible {
        var description: String { "the running lead changed" }
    }
}

extension LeadEngine {
    /// The user typed into `session` with `vibeswitcher send` (or steered it), on `queue`: a lead's quiet counts from
    /// now and a note asked of it is dropped (the app's `noteLeadInput`). What was typed is never a voucher for a base
    /// move (`BaseMoveStore`'s doc says why): only the time is kept.
    func noteUserInput(_ session: HostSession) {
        let now = rotation.now()
        rotation.userInput = rotation.userInput.filter { now.timeIntervalSince($0.value) < 86_400 }
        rotation.userInput[session.id] = now
        rotation.asked = rotation.asked.filter { $0.value.session != session.id }
    }
}

/// The lead's rotation and idle handover's bookkeeping, out of the engine (the architecture review's row 8, batch 2): the
/// clock, the engine's start, the user's last input per session, the roots under way and when each may be looked at
/// again, the tries per idle stretch, the notes asked for, and the hooks tests catch the ask and each look's end by. On
/// the engine's queue; the logic is still the engine's (this file's extension, which reaches it as `rotation`).
final class RotationState {
    /// The time the rotation judges by (now; a test's later).
    var now: () -> Date = Date.init
    /// When this engine started: a lead's quiet counts from here until the user types into it (`userInput`).
    let started = Date()
    /// When the user last typed into each session with `vibeswitcher send` (`noteUserInput`, the app's
    /// `noteLeadInput`): a lead's two-minute quiet counts from it.
    var userInput: [UUID: Date] = [:]
    /// Roots whose idle look or handover is under way, and when each may be looked at again after a handover ended.
    var handingOver: Set<String> = []
    var retry: [String: Date] = [:]
    /// Handovers tried per lead session in its current idle stretch.
    var attempts: [UUID: LeadEngine.IdleTries] = [:]
    /// The handover note asked of each root's lead: of which session, when, why, and the marker its reply starts with.
    var asked: [String: (session: UUID, at: Date, reason: String, marker: String)] = [:]
    /// Sends the ask for a note (the text, the root) and says whether it reached the lead; nil: delivered to the lead
    /// from VibeSwitcher. Set by tests.
    var request: ((String, String, @escaping (Bool) -> Void) -> Void)?
    /// Each rotation look's or handover's end ("checked", "asked", "cancelled", "retained", "handed over", "fell back"), on
    /// `queue` (for tests).
    var event: (String) -> Void = { _ in }
    /// The leads found started on another build than this server's, by session (`BuildRotation.swift`).
    var behind: [UUID: LeadEngine.Behind] = [:]
    /// Says a line to a root's lead from VibeSwitcher (the root, the text); nil: delivered to the lead. Set by tests.
    var tell: ((String, String) -> Void)?
    /// Holds (a reason) or lifts (nil) a root's lead session's worker and verifier launches in the vault (the root, the
    /// session, the reason); nil: the vault's `holdLeadLaunches`, on `reads`. Set by tests.
    var hold: ((String, UUID, String?) -> Void)?
    /// The leads on this server's build whose hold was lifted since it started (`behindReason`), once each.
    var lifted: Set<UUID> = []
}
