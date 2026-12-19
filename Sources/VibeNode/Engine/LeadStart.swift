import Foundation
import VibeCore

/// A start asked for before the host said which sessions run (`LeadEngine.pendingStarts`).
struct PendingStart {
    var goal: String?
    var takeHead: Bool
    var replace: Bool
    /// Reopen the lead a host restart ended, in its same conversation (`RestartResume.swift`).
    var resume = false
    /// The node's own reopen after a host restart (`reopenEndedLeads`), not the user's: its first message says so.
    var automatic = false
    /// The node's own fresh start of a lead the restart ended whose conversation couldn't be reopened: it takes what
    /// waited in the old lead's inbox, under the checks a reopen's take has (`reopenedLead`).
    var inherit = false
    /// The caller's pin (`startLead`'s `stillMade`): asked again, off the engine's queue, when a start that waited is
    /// taken up (`startPending`) and just before the launch (`prepare`), so a start held for the host's welcome goes
    /// nowhere else. Asked with the repository's top.
    var stillMade: ((_ root: String?) -> String?)?

    /// The starts that waited for one root, as they're taken up after the welcome: one with every flag asked, the first
    /// goal (a new lead's first prompt says it) and every waiting start's pin (any that no longer holds refuses it, and
    /// with it what joined it); each other goal a start of its own, with its own pin, which joins that one and then is
    /// held for the lead it leaves (`finish`). In the order asked.
    static func taken(_ waited: [PendingStart]) -> [PendingStart] {
        let pins = waited.compactMap(\.stillMade)
        let goals = waited.filter { $0.goal != nil }
        let first = PendingStart(goal: goals.first?.goal, takeHead: waited.contains { $0.takeHead }, replace: waited.contains { $0.replace },
                                 resume: waited.contains { $0.resume }, automatic: waited.allSatisfy { $0.automatic },
                                 inherit: waited.contains { $0.inherit } && !waited.contains { $0.resume },
                                 stillMade: pins.isEmpty ? nil : { root in pins.lazy.compactMap { $0(root) }.first })
        return [first] + goals.dropFirst().map { PendingStart(goal: $0.goal, takeHead: false, replace: false, stillMade: $0.stillMade) }
    }
}

/// A request waiting on a start under way (`LeadEngine.starting`): what it asked, the program found for it, and who
/// hears what became of it.
struct JoinedStart {
    var start: PendingStart
    var program: String
    var completion: (LeadEngine.StartOutcome) -> Void
}

/// Starting a project's lead (the engine plan's E4; the app's `LeadController.startLead` and its neighbours,
/// `LeadController.swift` 801-1116, without their dialogs): what the app asks in a modal dialog is a flag here.
/// `takeHead` (`askToTakeHead`): without it a moved base stays checked, and merges stay refused until `base accept`.
/// `replace` (`askToReplace`): without it a running lead without its role is shown, not replaced, and the reply says how
/// to replace it. A folder with no commit (the app's first-commit offer) and an older host (the app's restart offer)
/// are refusals. The lead's program is `claude` as `NodePreflight` finds it (EN-D13), its tool server
/// `<node-root>/bin/vibeswitcher-mcp` (S9); no review floor is seeded (EN-D7: `config accept` records it).
extension LeadEngine {
    /// What a start does with the lead that may be running already (the app's `StartPlan`, copied).
    public enum StartPlan: Equatable, Sendable {
        /// The host hasn't said yet which sessions run (the link isn't welcomed): decided once it has.
        case wait
        /// No lead runs for the project.
        case start
        /// The lead runs (and holds its role, or nothing here may replace it): shown, never replaced.
        case show(UUID)
        /// The lead runs without its role (the vault binds it to no session, or another): replaced only when asked.
        case askToReplace(UUID)
    }

    /// `running`: the project's live lead session, if any; `holdsRole`: whether the vault binds the lead's role to it
    /// (nil: the vault couldn't be asked); `fromUser`: the user asked (the app's `plan(hostState:…)`, copied, on the
    /// link's state).
    public static func plan(hostState: HostLink.State, running: UUID?, holdsRole: Bool?, fromUser: Bool) -> StartPlan {
        if hostState == .connecting { return .wait }
        guard let running else { return .start }
        return holdsRole == false && fromUser ? .askToReplace(running) : .show(running)
    }

    /// What the lead's start prompt says of the goal it was given (the app's `commandLineNote`, for this node).
    public static let goalNote = "typed by the user at this node's command line (vibeswitcher lead, confirmed with a typed code): "
        + "the user's voice, a guard rail before signed approvals"
    /// What a refused start that had a goal adds: it's kept for the next start.
    static let goalKept = "; your goal is kept: the lead's next start here takes it (a start with a goal of its own takes that one instead)"

    /// Who a goal for a running lead is held as from.
    static let goalSender = SteerMessage.Sender.system("vibeswitcher lead on this node's command line; \(goalNote)")

    /// Starts the project lead for the repository holding `folder`, or shows the one already running; `completion`
    /// (on `queue`) hears what it did. A `goal` goes into a new lead's first prompt, or is held for the running one (E5
    /// delivers it). `resume`: reopen the lead a host restart ended, in its same conversation (`RestartResume.swift`).
    /// `initialized`: `lead --init` made the repository at `folder` just now (`LeadInit`): before any git of the guard's
    /// runs there, its hooks baseline is recorded empty (`GitGuard.accept(only: [])`), so a hook a session put in its
    /// `.git` between the install and this start is listed, never run, until the lead accepts it.
    /// `stillMade`: why `folder` is no longer what its caller made (nil: it is), asked before the baseline is recorded (with
    /// no root) and again once the repository is found (with its top), off the engine's queue: `project.new`'s pin
    /// (`ProjectMaker.stillMade`), so a folder swapped after the make sends the start nowhere else. From any thread.
    public func startLead(folder: String, goal: String?, takeHead: Bool, replace: Bool, resume: Bool = false, automatic: Bool = false,
                          inherit: Bool = false, initialized: Bool = false,
                          stillMade: ((_ root: String?) -> String?)? = nil, completion: @escaping (StartOutcome) -> Void) {
        let (preflight, looked) = (self.preflight, preflightLooked)
        // git can be slow: the repository is found off the engine's queue, and first what's missing (without git, git
        // below would only say the folder isn't a repository).
        work.async { [weak self] in
            if let why = stillMade?(nil) {
                self?.queue.async { completion(.refused(why)) }
                return
            }
            if initialized {
                do { _ = try GitGuard.accept(root: folder, only: [], baseline: true) } catch {
                    self?.queue.async { completion(.refused("the new repository's hooks baseline couldn't be recorded (\(error)): the lead wasn't started")) }
                    return
                }
            }
            var found = Self.repository(folder, preflight: preflight, looked: looked)
            if let root = found.root, let why = stillMade?(root) { found = (nil, nil, why) }
            guard let self else { return }
            self.queue.async {
                guard let root = found.root, let program = found.program else {
                    let why = found.why ?? "the lead wasn't started"
                    self.note("lead: not started in \(ConfigSeal.inert(folder, limit: 200)): \(why)")
                    return completion(.refused(why))
                }
                self.begin(root: root, program: program,
                           start: PendingStart(goal: goal, takeHead: takeHead, replace: replace, resume: resume, automatic: automatic,
                                               inherit: inherit && !resume, stillMade: stillMade),
                           completion: completion)
            }
        }
    }

    /// The program the lead runs and the top of the repository holding `folder`, or why there's none: what's missing
    /// first, then a folder in no repository, then one with no commit (workers branch from one).
    static func repository(_ folder: String, preflight: NodePreflight, looked: () -> Void = {}) -> (root: String?, program: String?, why: String?) {
        let program: String
        looked()
        switch preflight.check() {
        case .failure(let refusal): return (nil, nil, refusal.description)
        case .success(let path): program = path
        }
        let top = Git.run(["rev-parse", "--show-toplevel"], in: folder)
        guard top.ok, !top.output.isEmpty else {
            return (nil, nil, "\(folder) isn't in a git repository: a lead needs one (git init, and a first commit; `vibeswitcher lead \(ShellWord.quote(folder)) --init` makes them)")
        }
        let root = (top.output as NSString).standardizingPath
        guard Git.run(["rev-parse", "--verify", "--quiet", "HEAD"], in: root).ok else {
            return (nil, nil, "\(root) has no commits yet: workers branch from a commit; make one (git add, git commit), then start the lead")
        }
        return (root, program, nil)
    }

    /// The start for `root`, on `queue`: joined to one under way (and taken up, as asked, once that one is over);
    /// held until the host's welcome; else the running lead read (off the queue) and the plan made.
    func begin(root: String, program: String, start: PendingStart, completion: @escaping (StartOutcome) -> Void) {
        guard !stopping else { return completion(.refused(Self.stoppingRefusal)) }
        if case .gone(let why) = link.state { return completion(.refused("the session host is gone (\(why))")) }
        if start.resume, start.goal != nil { return completion(.refused("--resume takes no goal: give it once the lead is reopened")) }
        // One start per root at a time: a second ask waits for the first, then goes on with what it asked (`finish`).
        if starting[root] != nil {
            starting[root]?.append(JoinedStart(start: start, program: program, completion: completion))
            note("lead: a start of \(LeadMail.project(of: root)) waits for the one under way")
            return
        }
        // Before the welcome the host's sessions aren't known: no sign no lead runs. Held until then (the app's
        // pendingStarts), each as asked; the request hears it waits.
        if link.state == .connecting {
            pendingStarts[root, default: (program, [])].starts.append(start)
            leads.lead(root: root) { $0.lastStart = "waiting for the host's welcome"; $0.lastStartAt = Date() }
            note("lead: the start of \(LeadMail.project(of: root)) waits for the host's welcome")
            return completion(.waiting)
        }
        // Only now: the welcome is what says the host restarted (`restartLook`), so a reopen asked before it is decided
        // on the restart it brought.
        if start.resume, let refusal = reopenRefusal(root: root) { return completion(.refused(refusal)) }
        starting[root] = [JoinedStart(start: start, program: program, completion: completion)]
        leads.lead(root: root) { $0.starting = true }
        // Which lead runs for the root, the board read on the reads queue (even its stat waited seconds on a busy disk).
        // On the Mac, with none of this node's, also whether another VibeSwitcher's team works on the project (the app's,
        // beside the node: `LeadBeside`), from the process table's command lines and parents, never the board; refused
        // too when that can't be told.
        // Then, with none running, the project's lead claim taken (`LeadClaims`, held while the lead runs): another
        // VibeSwitcher holding it refuses the start, as does a claim that can't be taken.
        let sessions = link.sessions
        let beside = options.beside ?? .live
        let claims = self.claims
        reads.async({ files -> (running: HostSession?, named: String?, refusal: String?) in
            let named = files.names.board(root).leadSession
            let running = LeadStore.leadSessions(sessions) { $0 == root ? named : files.names.board($0).leadSession }[root]
            guard running == nil else { return (running, named, nil) }
            if let why = claims?.take(root) { return (running, named, why) }
            let other = beside.enabled
                ? LeadBeside.find(root: root, own: sessions, look: beside)
                : .nobody
            return (running, named, LeadBeside.refusal(project: LeadMail.project(of: root), other))
        }) { [weak self] found in
            guard let self else { return }
            if let refusal = found.refusal {
                return self.finish(root: root, .refused(refusal))
            }
            self.holders[root] = found.named.flatMap(UUID.init(uuidString:))
            self.leads.lead(root: root) { $0.named = found.named }
            self.decide(root: root, program: program, start: start, running: found.running)
        }
    }

    /// The starts that waited for the host's sessions, decided now that they're known. On `queue`.
    func startPending() {
        guard link.state == .connected, !pendingStarts.isEmpty else { return }
        let pending = pendingStarts
        pendingStarts = [:]
        for (root, waited) in pending {
            // In the order asked, here on the queue (`PendingStart.taken`).
            let starts = PendingStart.taken(waited.starts)
            let beginAll: () -> Void = { [weak self] in
                guard let self else { return }
                for start in starts {
                    let begun: @Sendable () -> Void = { [weak self] in
                        self?.begin(root: root, program: waited.program, start: start) { [weak self] outcome in
                            self?.note("lead: the start of \(LeadMail.project(of: root)) that waited for the welcome: \(Self.word(outcome))")
                        }
                    }
                    // A reopen is decided on the restart this welcome brings (`welcomed` looks for it after this): next on
                    // the queue, after the welcome.
                    if start.resume { self.queue.async { begun() } } else { begun() }
                }
            }
            // A pinned start (`project.new`'s) is asked its pin again first, off the queue (it runs git): the folder may
            // have been swapped while it waited. The first start carries every pin.
            guard let pin = starts.first?.stillMade else {
                beginAll()
                continue
            }
            work.async { [weak self] in
                let why = pin(root)
                self?.queue.async {
                    guard let self else { return }
                    guard let why else { return beginAll() }
                    let outcome = StartOutcome.refused(why)
                    self.note("lead: the start of \(LeadMail.project(of: root)) that waited for the welcome: \(Self.word(outcome))")
                    self.leads.lead(root: root) {
                        $0.lastStart = Self.word(outcome)
                        $0.lastStartAt = Date()
                    }
                }
            }
        }
    }

    /// The link dropped while the start of `root` went on: it waits for the next welcome again, ahead of what joined
    /// it, and the request hears it waits. On `queue`.
    private func waitAgain(root: String, program: String, start: PendingStart) {
        pendingStarts[root, default: (program, [])].starts.insert(start, at: 0)
        finish(root: root, .waiting)
    }

    /// `running`: the project's live lead session. Whether it holds its role, the vault says (off the queue: a call to
    /// the host); held, it's bound to its session again, as at a server start.
    private func decide(root: String, program: String, start asked: PendingStart, running: HostSession?) {
        // A goal a start the first look refused was given (`owedGoals`): this start carries it, unless it has its own.
        var start = asked
        // Kept until a start takes it (started with it, or a running lead given it): a start refused for another
        // reason leaves it for the next.
        if start.goal == nil, !start.resume, let kept = owedGoals[root] { start.goal = kept }
        guard let running else {
            return prepare(root: root, program: program, start: start, running: nil)
        }
        let vault = link.vault
        work.async { [weak self] in
            let holds: Bool?
            do { holds = try vault.rebindLead(root: root, session: running.id.uuidString) != nil } catch { holds = nil }
            guard let self else { return }
            self.queue.async {
                self.leads.lead(root: root) { $0.bound = holds == true ? running.id.uuidString : $0.bound }
                switch Self.plan(hostState: self.link.state, running: running.id, holdsRole: holds, fromUser: true) {
                case .wait:
                    self.waitAgain(root: root, program: program, start: start)
                case .start:
                    self.prepare(root: root, program: program, start: start, running: running)
                case .show(let id):
                    var notes: [String] = []
                    if let goal = start.goal {
                        self.owedGoals[root] = nil
                        self.leads.hold(.init(text: "New goal: \(goal)", from: Self.goalSender), root: root)
                        notes.append("the goal is held for the running lead until it can be delivered")
                    }
                    if start.resume { notes.append("a lead runs there already: nothing was reopened") }
                    if start.takeHead {
                        notes.append("--take-head takes the base branch as it is only when a lead starts: the running lead's stays as recorded "
                            + "(`vibeswitcher base accept` takes it)")
                    }
                    self.finish(root: root, .shown(session: id, notes: notes))
                case .askToReplace(let id):
                    guard start.replace else {
                        var notes = [
                            "the lead of \(LeadMail.project(of: root)) runs (session \(id.uuidString.prefix(8))) without its role, so its tools are off: "
                                + "nothing was started; `vibeswitcher lead \(ShellWord.quote(root)) --replace` starts a new lead, which takes the role, reads its last "
                                + "turns and gets what waited for it",
                        ]
                        if start.goal != nil { notes.append("the goal wasn't held: a lead without its role gets nothing; give it again with --replace") }
                        return self.finish(root: root, .shown(session: id, notes: notes))
                    }
                    self.prepare(root: root, program: program, start: start, running: running)
                }
            }
        }
    }

    /// Prepares the lead (off the queue: git, the board's folder, the vault) and spawns it. `running`: the lead this
    /// start may replace.
    private func prepare(root: String, program: String, start: PendingStart, running: HostSession?) {
        // The welcome's capabilities are known only while the link is welcomed: one that dropped since the request
        // was taken waits for the next welcome (its capabilities are empty meanwhile), one that's gone is refused.
        switch link.state {
        case .gone(let why): return finish(root: root, .refused("the session host is gone (\(why))"))
        case .connecting: return waitAgain(root: root, program: program, start: start)
        case .connected: break
        }
        // The lead's vault lives in the session host: one too old to hold it is a build switch away (host and server
        // are one build on Linux).
        guard link.capabilities.contains(HostProtocol.Capability.leadVault) else {
            return finish(root: root, .refused("the session host is an older build than its server (it doesn't keep the lead's vault): switch builds"))
        }
        // A running lead whose claim couldn't be taken again (`holdClaims`): no new grant until it's taken or it ends.
        if let why = claims?.grantRefusal(root) { return finish(root: root, .refused(why)) }
        guard let server = toolServer else {
            return finish(root: root, .refused("the server has no --node-root, so the lead's tool server isn't known"))
        }
        let project = (root as NSString).lastPathComponent
        let vault = link.vault
        let (firstLook, nodeRoot, temporary, home) = (options.firstLook, self.root, temporaryRoot, self.home)
        // Where the conversation of the lead this start may replace is: the new lead reads its last turns. Only a
        // session the host started in this root (its own cwd, not the agent's): another project's conversation never
        // goes into this lead's first prompt.
        let transcripts = Dictionary((sessions?.sessions ?? []).compactMap { session in
            session.startFolder.map { ($0 as NSString).standardizingPath } == root
                ? session.hostID.flatMap { id in session.transcriptPath.map { (id.uuidString, $0) } } : nil
        }, uniquingKeysWith: { $1 })
        let hosted = link.sessions
        // A fresh start the node made for a lead the restart ended (`inherit`) reads the same record for its inbox.
        let record = start.resume || start.inherit ? reopen[root] : nil
        let records = reopen
        // A record kept for this project: a fresh start that leaves the old lead's messages says how to take them.
        let reopenable = !start.resume && reopen[root] != nil
        work.async { [weak self] in
            var issued: String?
            var waiting: [SteerMessage] = []
            var replaced: UUID?
            var notes: [String] = []
            var resumed: (conversation: String, transcript: String)?
            var carried = false
            let prepared = Result<(grant: String, launch: LeadLaunch.Prepared, run: LeadLaunch.Run), Error> {
                // The caller's pin, once more before anything is written in the root or launched there (N-r2).
                if let why = start.stillMade?(root) { throw Refused(why) }
                let boardStore = BoardStore(root: root)
                let workflowPath = try boardStore.prepare()
                var workflow = LeadWorkflow.load(from: workflowPath)
                workflow.baseBranch = workflow.baseBranch ?? boardStore.load().baseBranch
                let branch = workflow.baseBranch ?? Worktrees.mainBranch(root: root)
                // S7: a fresh vault takes nothing from disk as its baseline: the lead starts once the user accepted the
                // config held and recorded the base's head.
                if firstLook, let owed = try Self.firstLookOwed(vault: vault, root: root, branch: branch) { throw owed }
                // A reopen after a host restart: the conversation its record names, only once it checks out.
                if start.resume {
                    resumed = try Self.resumable(record, root: root, home: home).get()
                    notes.append("reopened in its same conversation (\(resumed?.conversation ?? "")), told which workers ended with the restart")
                }
                // Merges check nothing else moved the branch since the lead last left it; the start takes the branch
                // as it is only with --take-head.
                if !start.takeHead, let moved = vault.headMoved(root: root, branch: branch) {
                    notes.append("\(branch) moved since the lead last left it (\(moved.recorded.prefix(8)) to \(moved.now.prefix(8))), not through "
                        + "its merges: kept checked, so merges stay refused until `vibeswitcher base accept`; `--take-head` takes it as it is")
                }
                // A hold already open on the launch folders refuses the start here, before the role, the board or the
                // old lead's inbox moves: on Linux too, where a prompt too long to inline still places a folder.
                let early = try vault.leadLaunchLook(root: root)
                if !early.quietEdits.isEmpty {
                    try? boardStore.appendProgress("Agents' config changed while no worker or verifier ran (the user's), sealed as they are: "
                                                   + ConfigSeal.list(early.quietEdits))
                }
                // The session the vault binds this root's lead role to until the new lead's is bound: a lead that ended
                // is the one replaced only when it's that one (`replacedLead`).
                let bound = vault.current(.lead, root: root, task: nil)?.session
                // EN-D7: no floor: on Linux `config accept` records the one workflow.md proposes.
                let grant = try vault.startLead(root: root, branch: branch, takeHead: start.takeHead)
                issued = grant
                // The role is the new session's from now on: the lead it replaces gets nothing more, and what waited
                // for it goes to the new one (`LeadHandover`). The board is the repository's, which any process of the
                // user's can write: the lead it named is the one replaced only when the host runs (or ran) it as this
                // root's lead on that terminal (`replacedLead`), else its inbox and its turns stay where they are, said.
                let named = try boardStore.update { LeadHandover.release(&$0) }
                let verified = Self.replacedLead(named, root: root, hosted: hosted, bound: bound)
                // The user's own `lead --resume` after a restart they made (stop, start: the fresh vault binds no one,
                // the host lists no old session): the lead it reopens in its same conversation takes what waited for
                // the session the board names, when that is the session the node's reopen record names, whose
                // conversation this start just checked (`resumable`).
                let reopenedFrom = verified == nil
                    ? Self.reopenedLead(named, record: record, resumed: resumed != nil || start.inherit, hosted: hosted, records: records, root: root) : nil
                if let verified {
                    waiting = LeadHandover.takeWaiting(for: verified, root: nodeRoot)
                } else if let reopenedFrom {
                    // All of it, here, before the new lead runs (its terminal and agent may be the old one's numbers
                    // again after a reboot): held for it, they go to it one after another in the order sent, as every
                    // held message does, never in its first prompt (`holdCarried`).
                    let (taken, left) = Self.takeWaiting(for: reopenedFrom, root: nodeRoot)
                    waiting = taken
                    carried = true
                    if !taken.isEmpty || left > 0 {
                        notes.append("took the \(taken.count) message(s) waiting for the lead \(resumed == nil ? "the restart ended" : "it reopens") (session "
                            + "\(ConfigSeal.inert(reopenedFrom.session ?? "", limit: 40))\(resumed == nil ? ", whose conversation couldn't be reopened" : ", its same conversation"))"
                            + ", to go to it in the order sent"
                            + (left == 0 ? "" : "; \(left) more stay in its inbox, past the \(Self.reopenTakesMost) messages or "
                                + "\(Self.reopenTakesBytes >> 20) MiB a reopen carries, or not withdrawn (the inbox busy): "
                                + "\(nodeRoot.appendingPathComponent("steer/\(reopenedFrom.tty).jsonl").path) holds them, one JSON line each, "
                                + "to read, never to run"))
                    }
                }
                if verified == nil, reopenedFrom == nil, let named, let left = Self.leftWaiting(named, root: nodeRoot) {
                    notes.append("the board named session \(ConfigSeal.inert(named.session ?? "none", limit: 40)) on "
                        + "\(ConfigSeal.inert(named.tty, limit: 40)) as the lead, which isn't known to be this project's lead (not live here, nor the "
                        + "ended session the vault binds the role to): the \(left) message(s) waiting in its inbox stay there"
                        + (reopenable ? " (`vibeswitcher lead \(ShellWord.quote(root)) --resume` reopens that lead in its same conversation and takes them)" : ""))
                }
                let name = "lead-\(Slug.make(project, taken: []))"
                var handed: (tty: String, turnsFile: String)?
                let old = verified.flatMap { $0.session.flatMap(UUID.init(uuidString:)) } ?? running?.id
                if let old, let tty = verified?.tty ?? running?.tty {
                    replaced = old
                    // A reopened lead carries on its own conversation: no turns handed over.
                    if resumed == nil {
                        let transcript = transcripts[old.uuidString]
                            ?? running.flatMap { TranscriptLocator.claude(cwd: root, name: name, startedAt: $0.startedAt, home: home) }
                        let turns = transcript.flatMap { LastTurns.read(transcript: $0, tty: tty, home: home) }
                        if let file = try LeadLaunch.writeTurns(turns, root: root) { handed = (tty, file) }
                    }
                }
                let policy = WorkingPolicy.load(from: nodeRoot.appendingPathComponent("policy.md"))
                let limits = MacLimits.load(from: nodeRoot.appendingPathComponent(MacLimits.fileName))
                // lead_model (Fable unless set), Opus while Fable is held back; lead_advisor only on Opus.
                let base = RecentProjects.shellQuote(program)
                let run = Self.leadRun(workflow, base: base, nodeRoot: nodeRoot, home: home)
                // In a launch folder of its own, reserved and placed whole, then looked at by the lead's rule
                // (`LeadVault.placeLeadLaunch`): never over an earlier start's files.
                let folder = LeadVault.newLaunchName()
                let launch = try LeadLaunch.prepare(
                    role: .lead, root: root, task: nil, base: base,
                    prompt: LeadPrompts.lead(project: project, root: root, workflow: workflow, policy: policy, limits: limits),
                    start: resumed == nil ? LeadPrompts.leadStart(root: root, goal: start.goal, note: Self.goalNote, replaced: handed)
                        : Self.notice(board: boardStore.load(), root: root, automatic: start.automatic),
                    server: server, name: name, model: run.model, advisor: run.advisor,
                    folder: vault.runFolder(root: root, name: folder), cwd: root, temporary: temporary, resume: resumed?.conversation,
                    write: false)
                if let check = try vault.placeLeadLaunch(launch, root: root, name: folder), !check.quietEdits.isEmpty {
                    try? boardStore.appendProgress("Agents' config changed while no worker or verifier ran (the user's), sealed as they are: "
                                                   + ConfigSeal.list(check.quietEdits))
                }
                return (grant, launch, run)
            }
            if case .failure = prepared, let issued { try? vault.revoke(issued, root: root) }
            guard let self else { return }
            let (taken, replacedLead, said, reopened, carry) = (waiting, replaced, notes, resumed, carried)
            self.queue.async {
                if carry {
                    self.holdCarried(root: root, taken)
                } else {
                    for message in taken { self.leads.hold(.init(text: message.text, from: message.from), root: root) }
                }
                self.withdrewFromInbox(taken.map(\.id))
                switch prepared {
                case .failure(let owed as FirstLookOwed):
                    // Its goal kept for the start that follows the accepts (the v2 node, 2026-12-03: `lead --init --goal`
                    // met the first look, the start after the accepts carried no goal, and the lead never had it).
                    if let goal = start.goal { self.owedGoals[root] = goal }
                    // Refused once its cards are drawn, so a page's start is told what its cards let it do (`pageWords`).
                    self.drawFirstLook(root: root, owed: owed) { pageAccepts in
                        var owed = owed
                        owed.pageAccepts = pageAccepts
                        self.firstLooksOwed[root] = owed
                        self.finish(root: root, .refused(owed.description + (start.goal == nil ? "" : Self.goalKept)))
                    }
                case .failure(let error):
                    self.finish(root: root, .refused("\(error)"))
                case .success(let (grant, launch, run)):
                    // Its first prompt has the goal, the kept one or its own.
                    self.owedGoals[root] = nil
                    // The board names no lead now (`LeadHandover.release`); one replaced is so from now, no board read waited for.
                    self.holders[root] = nil
                    self.leads.lead(root: root) { $0.named = nil }
                    if let replacedLead { self.leads.replacing(replacedLead, root: root) }
                    self.spawn(root: root, project: project, program: program, grant: grant, launch: launch, notes: said, run: run, resumed: reopened)
                }
            }
        }
    }

    /// The lead the board named (`named`, as `LeadHandover.release` took it off) as the lead a start of `root` replaces:
    /// only a session the host lists (`hosted`), labelled as a lead, started in `root`, on the terminal the board names,
    /// and either live or, ended (a crash, the close-out review), the session the vault binds this root's lead role to
    /// (`bound`), its terminal taken by no live session since (whose messages its inbox would hold). A board naming
    /// another project's session, or this one's on another terminal, replaces nothing: its inbox isn't emptied into this
    /// lead and its conversation isn't read into this lead's first prompt.
    static func replacedLead(_ named: LeadAgent?, root: String, hosted: [HostSession], bound: String?) -> LeadAgent? {
        guard let named, let id = named.session.flatMap(UUID.init(uuidString:)),
              let session = hosted.first(where: { $0.id == id }), LeadTeams.role(label: session.label) == .lead,
              (session.cwd as NSString).standardizingPath == root, session.tty == named.tty else { return nil }
        if !session.isLive {
            guard bound?.lowercased() == id.uuidString.lowercased(), !hosted.contains(where: { $0.isLive && $0.tty == session.tty }) else { return nil }
        }
        return LeadAgent(pid: named.pid, tty: session.tty, session: session.id.uuidString)
    }

    /// The lead a `lead --resume` reopens (`resumed`: its conversation checked out), from the node's own reopen record
    /// (`record`, which `noteReopen` writes from its scan: the session, its terminal and its agent's pid), never from the
    /// board, which any session can write: what waited in that terminal's inbox for that agent is the reopened lead's.
    /// Nil, so nothing is taken, unless the board names the same session, terminal and pid; no live hosted session holds
    /// that terminal; the pid is no live process (it would be another session's now); and no other root's record names
    /// that terminal (a pid alive now counts only when the process started when the record says its agent did,
    /// `oldAgentRuns`). The vault can't vouch for the old session after the restart (it binds no one): the user's voice
    /// named the project and the resume, and what is taken is checked by its seal or marked not vouched for.
    static func reopenedLead(_ named: LeadAgent?, record: EngineState.Reopen?, resumed: Bool, hosted: [HostSession],
                             records: [String: EngineState.Reopen], root: String, alive: ((Int32) -> Bool)? = nil) -> LeadAgent? {
        guard resumed, let named, let record, let tty = record.tty, let pid = record.pid,
              named.session?.lowercased() == record.session.lowercased(), named.tty == tty, named.pid == pid,
              !hosted.contains(where: { $0.isLive && $0.tty == tty }),
              !(alive ?? { Self.oldAgentRuns($0, startedAt: record.pidStartedAt) })(pid),
              !records.contains(where: { $0.key != root && $0.value.tty == tty }) else { return nil }
        return LeadAgent(pid: pid, tty: tty, session: record.session)
    }

    /// The most messages, and bytes of their text, a reopen carries from the old lead's inbox: a bound on a planted
    /// flood, far above a real inbox (the owner's 123 of 2026-12-10); the rest stay, said.
    static let reopenTakesMost = 1_000
    static let reopenTakesBytes = 4 << 20

    /// What waited for `lead` in its inbox, in the order sent, up to `most` messages or `bytes` of text (at least one):
    /// it goes to the new lead as held messages, one after another, never into its first prompt (`holdCarried`). Each
    /// verified by its seal or marked not vouched for; and how many were left (past the bound, or not withdrawn).
    static func takeWaiting(for lead: LeadAgent, root: URL, most: Int = reopenTakesMost, bytes: Int = reopenTakesBytes) -> (taken: [SteerMessage], left: Int) {
        let pending = SteerInbox.pending(tty: lead.tty, root: root).filter { $0.agentPid == lead.pid }
        var chosen: [SteerMessage] = []
        var size = 0
        for message in pending {
            let length = message.text.utf8.count
            guard chosen.count < most, size + length <= bytes else { break }
            chosen.append(message)
            size += length
        }
        let taken = chosen.compactMap { SteerInbox.withdraw(id: $0.id, tty: lead.tty, root: root) }
        guard !taken.isEmpty else { return ([], pending.count) }
        let valid = SteerSeal.for(root).verify(taken).flatMap { $0.count == taken.count ? $0 : nil } ?? taken.map { _ in false }
        let checked = zip(taken, valid).map { message, valid in
            valid ? message : SteerInbox.unverified(message, user: "a message for the lead this one reopened, marked as the user's but not vouched for")
        }
        return (checked, pending.count - taken.count)
    }

    /// How many messages wait for the lead the board named in its inbox (`named`'s terminal, for its agent), when the
    /// start leaves them there: said, never read out.
    static func leftWaiting(_ named: LeadAgent, root: URL) -> Int? {
        let waiting = SteerInbox.pending(tty: named.tty, root: root).filter { $0.agentPid == named.pid }
        return waiting.isEmpty ? nil : waiting.count
    }

    /// What a vault that holds its first look of `root` still owes before its lead starts (S7): config held from it, or no
    /// head recorded for `branch`; nil once both are done. The look is made here first, as `config held` makes it (a card
    /// that showed nothing, `shown: [:]`), so nothing is sealed and the first look stays held whatever the look finds
    /// (the security follow-ups' item 20: the vault ends it only for a `shown` with something in it, an accept's hashes
    /// with `ConfigHoldStore.acceptMark`, never for a look, even with nothing held, a home already accepted for another
    /// root and a project with nothing watched). The vault holds what it has nothing recorded for only once something
    /// looked, so a config never looked at isn't taken as accepted; and an app's look with no card
    /// (`checkConfig(root:)`) would seal everything held that didn't move since (the E6 review), a change a look held
    /// after the first accept among it. Throws when the vault can't be asked.
    static func firstLookOwed(vault: LeadVault, root: String, branch: String) throws -> FirstLookOwed? {
        let check = try vault.checkConfig(root: root, shown: [:])
        var held = ConfigSeal.held(in: try vault.guardedRecord(root: root))
        for name in check.held where !held.contains(name) { held.append(name) }
        let head = try vault.head(root: root, branch: branch)
        guard !held.isEmpty || head == nil else { return nil }
        return FirstLookOwed(project: LeadMail.project(of: root), root: root, branch: branch, held: held.count, headOwed: head == nil)
    }

    /// The vault's first look of a project, owed before its lead starts (`firstLookOwed`): thrown by the start's
    /// preparation, so the engine draws its cards (`drawFirstLook`) and the start is refused in plain words, the commands
    /// last, each card on the project's page with its own command and Copy (F3 of 2026-11-29: five lines of red command
    /// text while the page said nothing in the project needed the user).
    struct FirstLookOwed: Error, CustomStringConvertible, Equatable {
        let project: String
        let root: String
        let branch: String
        let held: Int
        let headOwed: Bool
        /// Whether a page may accept every held-config card its first look drew (`drawFirstLook`): only then is a page's
        /// start told that its Accept and start does it all.
        var pageAccepts = false

        var description: String { words(onPage: false) }

        /// The refusal as said where the start was asked: a terminal's names the commands; a page's points at the page's
        /// own Accept (2026-12-06: a page's start was told to go to a terminal while its Accept was lower on the same
        /// page), naming a terminal only for what no page accepts (a first head, `base show`).
        func words(onPage: Bool, pageAccepts: Bool = true) -> String {
            var waits: [String] = []
            if held > 0 { waits.append("\(held) thing\(held == 1 ? "" : "s") its config holds") }
            if headOwed { waits.append("where \(branch) starts") }
            if onPage {
                var said = "\(project)'s first look waits on you (\(waits.joined(separator: " and "))): "
                if held > 0 {
                    said += pageAccepts
                        ? "its cards are on this page, and Accept and start there accepts them and starts the lead in one click"
                        : "its cards are on this page, each with its Accept, or its terminal line where this page can't accept it; start the lead again once they are accepted"
                }
                if headOwed {
                    said += (held > 0 ? "; " : "") + "where \(branch) starts is accepted in a terminal (`vibeswitcher base show \(ShellWord.quote(root))`), "
                        + "and the lead then starts from here"
                }
                return said
            }
            var commands: [String] = []
            if held > 0 { commands.append("`vibeswitcher config held \(ShellWord.quote(root)) --long`") }
            if headOwed { commands.append("`vibeswitcher base show \(ShellWord.quote(root))`") }
            return "\(project)'s first look waits on you (\(waits.joined(separator: " and "))): its cards are on the project's page; accept them in "
                + "a terminal (\(commands.joined(separator: ", then "))), then start the lead again"
        }
    }

    /// A start's outcome as a page is told it: a first look's refusal in the page's words (`FirstLookOwed.words(onPage:)`),
    /// anything else as it is. Called on `queue`, with the outcome the start finished with.
    func pageWords(_ outcome: StartOutcome) -> StartOutcome {
        guard case .refused(let text) = outcome,
              let owed = firstLooksOwed.values.first(where: { text.hasPrefix($0.description) }) else { return outcome }
        return .refused(owed.words(onPage: true, pageAccepts: owed.pageAccepts && !owed.headOwed) + text.dropFirst(owed.description.count))
    }

    /// A start that met the vault's first look of `root`: its cards drawn, as `config held` and `base show` draw them (the
    /// project's held config, the home's when it holds the project's home things, and the base's first head), so the
    /// page shows what waits, each with its terminal command. Nothing is accepted or kept to go on. On `queue`; `then`
    /// once the config cards are drawn, with whether a page may accept every one that holds something (`pageMayAccept`:
    /// the project's, and the home's it leaves things to; a card of nothing but what it leaves to the home's is that
    /// card's), false when one may not or none could be drawn.
    func drawFirstLook(root: String, owed: FirstLookOwed, then: @escaping (Bool) -> Void = { _ in }) {
        if owed.headOwed { baseShow(root: root, from: nil) { _ in } }
        guard owed.held > 0 else { return then(true) }
        func pageMay(_ card: NodeWire.Value?) -> Bool? {
            guard let config = card?["config"] else { return nil }
            let leftOnly = config["sharedHome"] != nil && (config["items"]?.array ?? []).isEmpty
            return leftOnly ? nil : config["pageMayAccept"]?.bool == true
        }
        configHeld(root: root, diff: nil) { [weak self] drawn in
            guard case .success(let result) = drawn, result.card != nil else { return then(false) }
            let own = pageMay(result.card)
            // The home's things the project's card leaves to the home's card: that card drawn too.
            guard let folder = result.card?["config"]?["sharedHome"]?["folder"]?.string, folder != root, let self else { return then(own ?? false) }
            self.configHeld(root: folder, diff: nil) { home in
                guard case .success(let shared) = home, let homeMay = pageMay(shared.card) else { return then(false) }
                then((own ?? true) && homeMay)
            }
        }
    }

    /// The lead's environment: the launch's, the program it was started by (`VIBESWITCHER_CLAUDE`, for its tool
    /// server's workers and verifiers: EN-D13), no Codex workers on Linux (the security document's decision 15; on the Mac they start as v1's do), and on a
    /// scratch node its root (`VIBESWITCHER_HOME`, so its tool server and hook use it) and its own test and build
    /// slots (`TestLock.directoryVariable`: `temporaryRoot`, where the user's node's are too). A scratch node's merges
    /// and audits never wait on the account's slots nor show in them: a suite that runs under `vs-heavy` holds one of
    /// those itself, and on a machine with a single slot (under 12 cores) its scratch lead's merge waited for it until
    /// the suite ended (the `v2 linux` run of 2026-11-17, a 4-core runner).
    /// What a lead starts on, by the app's rule (`LeadController.leadRun`, `LeadLaunch.leadRun`): `base`'s model (else
    /// Claude's settings in `home`) is what no `--model` would run, and the account's usage kept under the node's root
    /// (where its leads' tool servers keep it, `AccountUsageStore` at `VibePaths.root`) says whether Fable is held back.
    static func leadRun(_ workflow: LeadWorkflow, base: String, nodeRoot: URL, home: String) -> LeadLaunch.Run {
        let usage = AccountUsageStore(file: nodeRoot.appendingPathComponent("account-usage.json"), home: home)
        return LeadLaunch.leadRun(workflow, defaultModel: LeadWorkflow.claudeModel(command: base, home: home),
                                  fableHeldBack: usage.load().fableHeldBack() != nil)
    }

    func environment(_ launch: LeadLaunch.Prepared, program: String) -> [String: String] {
        Self.leadEnvironment(launch.environment, program: program, sessionRoot: sessionRoot, slots: isScratch ? temporaryRoot.path : nil)
    }

    /// `environment(_:program:)`'s rule: `base` (the launch's), the program (`RoleProgram.variable`), the off switch for
    /// Codex workers only where Codex's sandbox is unmeasured (`codexSandboxMeasured`: Linux, decision 15; on the Mac
    /// they start as v1's do, with v1's protections, which the tool server's code holds alike), the node's session
    /// root, and a scratch node's own test and build slots.
    static func leadEnvironment(_ base: [String: String], program: String, sessionRoot: String?, slots: String?,
                                codexSandboxMeasured: Bool = Platform.Tools.codexSandboxMeasured) -> [String: String] {
        var environment = base
        environment[RoleProgram.variable] = program
        if codexSandboxMeasured { environment.removeValue(forKey: LeadLaunch.codexWorkersVariable) }
        else { environment[LeadLaunch.codexWorkersVariable] = "0" }
        if let sessionRoot { environment[VibePaths.rootVariable] = sessionRoot }
        if let slots { environment[TestLock.directoryVariable] = slots }
        return environment
    }

    /// Whether a lead this node starts can start Codex workers, for `status` and `settings` (2026-12-03: retiring v1
    /// confirms Codex on the Mac without a real codex task): the launcher's switch (`LeadLaunch.codexWorkersUsable`) on
    /// the environment `leadEnvironment` makes of `base` (the node's own), and the reason start_worker refuses one
    /// while it's off (`LeadLaunch.codexUnusable`).
    public static func codexWorkers(base: [String: String] = ProcessInfo.processInfo.environment,
                                    codexSandboxMeasured: Bool = Platform.Tools.codexSandboxMeasured) -> WireKinds.Status.CodexWorkers {
        let lead = leadEnvironment(base, program: "", sessionRoot: nil, slots: nil, codexSandboxMeasured: codexSandboxMeasured)
        let on = LeadLaunch.codexWorkersUsable(environment: lead, measured: codexSandboxMeasured)
        return .init(on: on, why: on ? nil : LeadLaunch.codexUnusable(measured: codexSandboxMeasured))
    }

    /// `vibeswitcher status`'s and `settings`' line for `codexWorkers` (nil: a node before it).
    public static func codexWorkersLine(_ workers: WireKinds.Status.CodexWorkers?) -> String {
        guard let workers else { return "codex workers: not known (an older server)" }
        return workers.on ? "codex workers: on" : "codex workers: off (\(ConfigSeal.inert(workers.why ?? "no reason given", limit: 300)))"
    }

    /// The Claude Code each running lead started with, by root: `status` and the page say when the node's link names
    /// another now, so the lead and its workers run an older one than installed until it starts again (on the server a
    /// worker's first turn died: "Claude Code 2.1.183 does not support this model; version 2.1.280 or newer is
    /// required", the link naming 2.1.332). Workers run the program the lead's start resolved, whose file the seal
    /// checked: never the link as it is later (the independent review of 2026-11-29, round 2).
    func leadProgramNotices() -> [String] {
        let now = NodePreflight.resolve(preflight.claudeLink).path
        return leadPrograms.sorted { $0.key < $1.key }.compactMap { root, program in
            guard let now, leads.leads[NodeIds.project(root: root)]?.session != nil else { return nil }
            return Self.olderProgramNotice(project: LeadMail.project(of: root), program: program, link: preflight.claudeLink, now: now)
        }
    }

    /// What `leadProgramNotices` says of `project`'s lead started on `program` while `link` names `now`; nil when the same.
    static func olderProgramNotice(project: String, program: String, link: String, now: String) -> String? {
        guard now != program else { return nil }
        let version = { (path: String) in (path as NSString).lastPathComponent }
        return "the lead of \(project) and its workers run Claude Code \(version(program)), older than the installed one (\(link) names \(version(now))): "
            + "start the lead again to move them to it"
    }

    private func spawn(root: String, project: String, program: String, grant: String, launch: LeadLaunch.Prepared, notes: [String],
                       run: LeadLaunch.Run, resumed: (conversation: String, transcript: String)?) {
        leadPrograms[root] = program
        let vault = link.vault
        guard !stopping else {
            work.async { try? vault.revoke(grant, root: root) }
            leads.notReplacing(root: root)
            return finish(root: root, .refused(Self.stoppingRefusal))
        }
        let request = SpawnRequest(cwd: root, command: launch.command, env: environment(launch, program: program), cols: 120, rows: 40,
                                   keepShell: false, label: "Lead · \(project)", agent: "claude")
        spawning(request)
        link.spawn(request) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let session):
                // Started on this server's build (`BuildRotation.swift`): not restarted after a switch to it.
                self.startedOnThisBuild(session.id)
                // Bound before the reply: the lead's tool server asks for its role as it starts (and waits a moment).
                self.work.async {
                    var said = notes
                    do { try vault.bind(grant, root: root, session: session.id.uuidString) } catch {
                        said.append("its role wasn't bound to its session: \(error)")
                    }
                    let notes = said
                    // The board names it (`LeadHandover.started`, until its tool server names it itself) before the reply
                    // says it started: written on the reads queue, in order with the boards' reads.
                    self.reads.async({ _ in try? BoardStore(root: root).update { LeadHandover.started(session.id.uuidString, on: &$0) } }) { _ in
                        if self.options.answersTrust { self.answerTrust(session.id, folder: root) }
                        self.holders[root] = session.id
                        self.leads.lead(root: root) {
                            $0.bound = session.id.uuidString
                            $0.named = session.id.uuidString
                        }
                        self.leads.update(sessions: self.link.sessions, holders: self.holders)
                        self.noteStarted(root: root, session: session.id, run: run, resumed: resumed)
                        if resumed == nil { self.policyPrompted(session.id) }
                        self.finish(root: root, .started(session: session.id, program: program, notes: notes))
                    }
                }
            case .failure(let error):
                self.work.async { try? vault.revoke(grant, root: root) }
                self.leads.notReplacing(root: root)
                self.finish(root: root, .refused("the session host didn't start the lead: \(error.message)"))
            }
        }
    }

    /// Answers Claude's trust question about `folder` in the new session, carefully (`TrustPrompt.answer`): the screen
    /// read and the keys typed as units through the link, off the engine's queue.
    func answerTrust(_ id: UUID, folder: String) {
        let link = self.link
        work.async {
            TrustPrompt.answer(folder: folder, readScreen: {
                let read = DispatchSemaphore(value: 0)
                let screen = Locked<String?>(nil)
                link.screen(id) { text in
                    screen.set(text)
                    read.signal()
                }
                _ = read.wait(timeout: .now() + 5)
                return screen.get()
            }, send: { writes in
                link.type(writes, into: id)
            })
        }
    }

    /// The start of `root` is over: the request that made it hears what it did, and the store says so. Each request
    /// that joined it is taken up now with what it asked (so its goal is held for the lead this start left, its
    /// `--replace` applies to a lead still without its role): the first of them starts again and the rest join it. A
    /// refusal is theirs too. On `queue`.
    func finish(root: String, _ outcome: StartOutcome) {
        var waiting = starting.removeValue(forKey: root) ?? []
        // A start that left no lead lets the project's claim go (a running lead's own is kept: `holdClaims`).
        switch outcome {
        case .started(let session, _, _), .shown(let session, _): claims?.assign(root, to: session)
        case .refused: if LeadStore.leadSessions(link.sessions, named: { _ in nil })[root] == nil { claims?.release(root) }
        case .waiting: break
        }
        note("lead: \(LeadMail.project(of: root)): \(Self.word(outcome))")
        leads.lead(root: root) {
            $0.starting = false
            $0.lastStart = Self.word(outcome)
            $0.lastStartAt = Date()
        }
        // A lead runs there again: a host restart's notice for the project is over (E8).
        if case .started = outcome { teamStarted(root: root) }
        guard !waiting.isEmpty else { return }
        waiting.removeFirst().completion(outcome)
        for joined in waiting {
            if case .refused = outcome {
                joined.completion(outcome)
            } else {
                begin(root: root, program: joined.program, start: joined.start, completion: joined.completion)
            }
        }
    }

    /// What a start did, in a word or a line (the log and `status`).
    static func word(_ outcome: StartOutcome) -> String {
        switch outcome {
        case .started(let session, _, _): return "started (session \(session.uuidString.prefix(8)))"
        case .shown(let session, _): return "shown (session \(session.uuidString.prefix(8)))"
        case .waiting: return "waiting for the host's welcome"
        case .refused(let why): return "refused: " + why
        }
    }

    /// A refusal the start makes itself.
    struct Refused: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}
