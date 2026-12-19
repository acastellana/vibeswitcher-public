import Foundation

/// An agent process (to steer messages into it).
public struct LeadAgent: Equatable, Sendable {
    public var pid: Int32
    public var tty: String
    /// Its window session's id, when it runs in the window.
    public var session: String?
    /// Which agent it is, when known: a message reaches each a different way while it works (see `LeadDelivery`).
    public var agent: Agent?

    public init(pid: Int32, tty: String, session: String?, agent: Agent? = nil) {
        self.pid = pid
        self.tty = tty
        self.session = session
        self.agent = agent
    }

    /// The agent running on `tty`, from a process table: its oldest agent process (the session's own, not a tool it
    /// runs), with which agent it is, so a message reaches it the way it takes one (see `LeadDelivery.deliver`).
    public static func running(on tty: String, session: String?, in processes: [Int32: ProcInfo]) -> LeadAgent? {
        guard let found = processes.values.filter({ $0.tty == tty && $0.agent != nil }).min(by: { $0.startTime < $1.startTime }),
              let agent = found.agent else { return nil }
        return LeadAgent(pid: found.pid, tty: tty, session: session, agent: agent)
    }
}

public enum LeadTarget: Equatable, Sendable {
    case session(String)
    case agent(LeadAgent)
}

public struct LeadSessionInfo: Equatable, Sendable {
    public var id: String
    public var cwd: String
    public var label: String
    public var live: Bool
    /// What its hooks say ("working", "needs input", "done"…), when known.
    public var status: String?
    public var tty: String?
    /// Its program's process (the agent), when the host says.
    public var pid: Int32?
    /// The prompt it waits on (a permission, a question), in full, and since when; nil when it waits on none.
    public var waiting: PendingPrompt?
    /// Its turn ended on the account's usage limit, by its transcript (`LeadActivity.usageLimit`): which limit, as
    /// Claude said it. The lead's tools keep it as the account's usage (see `AccountUsage.fromRefusal`).
    public var usageLimit: UsageLimit?
    /// Its turn ended on this other API error (`LeadActivity.apiError`): Claude's model error for a model this login
    /// can't use among them (`AccountUsage.refusedModel`).
    public var apiError: String?

    public init(id: String, cwd: String, label: String, live: Bool, status: String?, tty: String?, pid: Int32? = nil,
                waiting: PendingPrompt? = nil, usageLimit: UsageLimit? = nil, apiError: String? = nil) {
        self.id = id
        self.cwd = cwd
        self.label = label
        self.live = live
        self.status = status
        self.tty = tty
        self.pid = pid
        self.waiting = waiting
        self.usageLimit = usageLimit
        self.apiError = apiError
    }

    /// What it's doing, in a few words, for sessions and status: "waiting for input (6 min): “Run: ls …”" while it
    /// waits on a prompt (read_session has the prompt in full), its status otherwise.
    public func state(now: Date = Date(), prompt limit: Int = 80) -> String {
        guard live else { return "ended" }
        guard let waiting else { return status ?? "running" }
        return waiting.marker(now: now) + ": “\(waiting.line(limit))”"
    }
}

/// What the lead's tools need from the outside world (the session host, steering, transcripts). Faked in tests.
public protocol LeadRuntime: AnyObject {
    /// The `vibeswitcher-mcp` binary the roles are started with.
    var server: String { get }
    /// The project's Claude command (from its launch presets), flags included.
    func claudeCommand(root: String) -> String
    /// The project's Codex command (its Codex launch preset), flags included: what a Codex task's worker starts with
    /// (see `LeadLaunch.prepareCodex`).
    func codexCommand(root: String) -> String
    /// Starts a window session, `env` added to its environment.
    func spawn(cwd: String, command: String, env: [String: String], label: String, agent: String) throws -> String
    /// Answers Claude's trust question for `folder` in the session, if it asks (see `TrustPrompt.answer`): after the
    /// session's role is bound, since that can take seconds and its tool server may ask who it is before.
    func answerTrust(session: String, folder: String)
    /// Asks the host to end a session; throws what the host answered when it refused (or couldn't be asked).
    func kill(_ session: String) throws
    /// Has the host drop an ended session's record (it leaves the session list).
    func forget(_ session: String)
    /// Delivers a message (see `LeadDelivery`): steered in, typed as its prompt, or queued; `clearDraft` clears a
    /// draft left in an idle agent's input box first.
    func steer(_ target: LeadTarget, from sender: SteerMessage.Sender, text: String, clearDraft: Bool) throws -> LeadDelivery.Delivered
    /// Window sessions, each live one with what its agent is doing (see `LeadActivity`); throws when the session
    /// host can't be read (never "no sessions" then).
    func sessions() throws -> [LeadSessionInfo]
    /// The error on an exited verifier's last turn, looked up by the verifier's launch rather than its tty.
    func exitedModelError(_ session: String) -> String?
    /// Every project's live team sessions, counted (see `HostRequest.census`): `sessions` lists only what this caller
    /// may reach, its own team. Nil when the host doesn't count them (older than that); throws when it can't be read.
    func census() throws -> [HostCensus]?
    /// Its transcript, found with or without its hooks (see `LeadObserver`); throws when the host can't be read.
    func transcript(of session: String) throws -> String?
    /// The agent this tool server belongs to (its parent process).
    func currentAgent() -> LeadAgent?
    /// That agent process is still the one running on its terminal.
    func isRunning(_ agent: LeadAgent) -> Bool
    /// The Mac's 1- and 5-minute load averages (see `MacLoad.averages`); nil when they can't be read.
    func loadAverages() -> MacLoad.Averages?
    /// The Mac's memory pressure and swapping (see `MacMemory.read`); nil when not read (the tests' runtimes).
    func memoryReading() -> MacMemory?
    /// The model the project's workers run on, as `claude --model` names it (nil: Claude's default, not known).
    func workerModel(root: String) -> String?
    /// How a session's agent ended, in the witness's words (see `LeadWitness.verifierEnding`): its session's ending
    /// ("killed by SIGTERM"), or that its agent quit and left the session's shell open; nil while its agent runs, or
    /// when that can't be told.
    func agentEnding(_ session: LeadSessionInfo) -> String?
    /// What this Mac lacks to start a session with `command` (the agent's CLI, git, the Command Line Tools, the tool
    /// server): see `LaunchPreflight`. Blocks while the login shell answers.
    func preflight(command: String) -> LaunchPreflight.Problem?
    /// The ids of the user's Claude Code plugins as `command`'s own `claude plugin list --json` lists them, run in a
    /// folder of VibeSwitcher's own, never a worktree (by name only; see `LeadLaunch.listedPlugins`); nil when not
    /// listed. Blocks while it runs.
    func pluginIDs(command: String) -> [String]?
}

public extension LeadRuntime {
    func exitedModelError(_ session: String) -> String? { nil }

    /// None: the Mac-wide limits count the sessions `sessions` lists.
    func census() throws -> [HostCensus]? { nil }

    /// Not read: only the real tool server reads the Mac's memory, and a test injects its own.
    func memoryReading() -> MacMemory? { nil }

    /// Codex as the login shell finds it.
    func codexCommand(root: String) -> String { "codex" }

    /// Nothing looked at: a runtime that starts no real agent (the tests') lacks nothing.
    func preflight(command: String) -> LaunchPreflight.Problem? { nil }

    /// Nothing listed: a runtime that starts no real agent (the tests') runs no Claude Code (see `HostRuntime`).
    func pluginIDs(command: String) -> [String]? { nil }

    /// From the Claude command's own --model only; the app's runtime also reads Claude's settings (see `HostRuntime`).
    func workerModel(root: String) -> String? { LeadWorkflow.claudeModel(command: claudeCommand(root: root)) }

    /// From the session host's record and the process table, as the app's witness tells it: quit when its agent's
    /// process has exited a minute after it started (`LeadWitness.agentQuitEnding`), by a table read whole.
    func agentEnding(_ session: LeadSessionInfo) -> String? {
        let hosted = (try? HostCall.sessions())?.first { $0.id.uuidString == session.id }
        guard session.live, hosted?.isLive ?? true else { return hosted?.exit?.cause ?? "its session ended" }
        guard let hosted, hosted.agentQuit(now: Date()) else { return nil }
        return LeadWitness.agentQuitEnding(hosted, table: ProcessTable.trySnapshot())
    }
}

/// The project lead's tools, and the few that workers and verifiers get, over the board and the runtime.
///
/// Who may use which tools comes from the session host (see `LeadVault`), never from the server's arguments or the
/// board: the host tells which session this server's process runs in, and which role and task that session holds.
/// Every call asks again. A server in no such session has no tools.
public final class LeadToolset: MCPToolset {
    /// The session's role; nil when it holds none (then nothing is served and `refusal` says why).
    let role: LeadLaunch.Role?
    /// The session host answered that the session holds no role (yet): VibeSwitcher or the lead may still be binding
    /// it, so the tool server asks again for a while (see vibeswitcher-mcp).
    public let awaitsRole: Bool
    let root: String
    let taskID: String?
    let runtime: LeadRuntime
    let store: BoardStore
    let vault: LeadVault
    /// The decision and progress logs, committed to the base branch (the lead's server only; see `keepRecords`).
    public let records: LeadRecords
    /// The grant the session held when the server started: a newer session for the role withdraws it.
    private let grant: String?
    let refusal: String?
    private var introduced = false
    private let introducing = NSLock()
    /// How long cleanup and stop_worker wait for a session's process to be gone (the host hangs up, then kills
    /// after 5 s).
    var stopWait: TimeInterval = 10
    /// A session's processes cleanup may end itself when the host didn't: the user's carrying its
    /// `VIBESWITCHER_SESSION` id (decision 2026-10-23 02:44; see `SessionStrays.carrying`), never the app. Faked in tests.
    var sessionProcesses: (String) -> [SessionStrays.Found] = { id in
        UUID(uuidString: id).map { SessionStrays.carrying(session: $0, keeping: SessionStrays.appBesideThisProgram) } ?? []
    }
    /// The bytes free on the volume holding a path (see `DiskSpace.free`), and where Claude Code keeps its sessions'
    /// temporary folders (see `ClaudeScratch`). Faked in tests.
    var freeSpace: (String) -> Int64? = DiskSpace.free(at:)
    /// Task folders (`LeadTaskFolders.swift`): the clock a folder's quiet time and its measurements go by, what a
    /// folder takes, the processes working from one (each said: its pid and command), what was last measured, when a
    /// kept task's folder was last found not removable, and a test's seam into an archive between its writing and
    /// its verifying (`TaskArchive.write`).
    var folderClock: () -> Date = { Date() }
    var folderSize: @Sendable (String) -> Int64 = { DiskSpace.size(of: $0) }
    var workingInside: (String) -> [String] = { LeadToolset.working(inside: $0) }
    /// Tests' seams into a kept task's removal: after its folder was settled (read, archived, read again), and once
    /// it was moved aside and read there (the holding place's path).
    var folderSettled: (() -> Void)?
    var folderAside: ((String) -> Void)?
    let folderSizes = TaskFolderSizes()
    let keptLooks = KeptLooks()
    var archiveWritten: ((URL) -> Void)?
    var scratchRoot = ClaudeScratch.root
    /// Where its workers' and verifiers' TMPDIRs are made (see `SessionTemp`).
    var sessionTempRoot = SessionTemp.root
    /// The Mac's power source as the app last read it (see `PowerState.load`). Faked in tests.
    var power: () -> PowerState? = { PowerState.load() }
    /// What the Mac's sleep paused, by project and day (the app keeps it, see `SleepCost`). Faked in tests.
    var sleepCost: () -> SleepCost = { SleepCost.load() }
    /// The home whose `.claude/projects` holds its workers' and verifiers' transcripts, read for receipts (see
    /// `LeadReceipts`). A scratch one in tests.
    var claudeHome = VibePaths.home
    /// Where the account's usage is kept (see `AccountUsage`): start_worker and audit back off near a limit. The Mac's
    /// (`AccountUsageStore.standardFile`) only for the session host's vault (`LeadVault.standard`); with any other
    /// vault (tests' scratch ones), a file in its folder, so no test reads or writes the Mac's.
    public var usageStore: AccountUsageStore
    /// How auto_advance arms its look again at a held limit's reset (see `LeadAdvance.usageHeld`): `body` run at
    /// `date`, by the wall clock (a Mac asleep past it runs it on waking). Faked in tests.
    var usageWake: (Date, @escaping @Sendable () -> Void) -> Void = { date, body in
        DispatchQueue.global().asyncAfter(wallDeadline: .now() + max(0, date.timeIntervalSinceNow), execute: body)
    }
    /// The clock the accounts' usage is read by: a limit holds until its reset by it (see `accountUsage`). Faked in tests.
    var usageClock: () -> Date = { Date() }
    /// A provider check outside the audited session. Installed by the tool server.
    public var confirmModelRefusal: ((String) -> Bool)?
    let auditEvidence = AuditProviderEvidence()
    public var confirmAuditQuota: ((String, Bool) -> Bool)?
    public var probeModelAccess: ((String) -> LeadModelLaunches.Access)?
    /// The model this lead's session was started on, from its environment (`LeadLaunch.leadModelVariable`).
    var leadLaunchedModel: () -> String? = {
        ProcessInfo.processInfo.environment[LeadLaunch.leadModelVariable].flatMap { $0.isEmpty ? nil : $0 }
    }
    /// Codex workers can be started (see `LeadLaunch.codexWorkersUsable`); tests of the Codex launch set it.
    var codexWorkers = LeadLaunch.codexWorkersUsable
    /// Where the Codex account's usage is read (see `CodexUsage`), for auto tasks' routing: the Mac's Codex home
    /// (`$CODEX_HOME`, else `~/.codex`, read only) only for the session host's vault; with any other vault (tests'),
    /// a folder in its own, so no test reads the Mac's.
    public var codexUsage: CodexUsageReader
    /// How often merge reads the load again while it waits for it to drop below load_threshold.
    var loadPoll: TimeInterval = 15
    /// The clocks merge's wait for the load counts on (`waitForLoad`). Faked in tests.
    var macTime: MacTime = .real
    /// The Mac-wide limits in force (see `MacLimits`): Settings', raised while the app says Boost mode is on
    /// (`MacLimits.current`), read at each call. Faked in tests.
    var macLimits: () -> MacLimits = { MacLimits.current() }
    /// VIBESWITCHER_HEAVY_SLOTS as this process has it (`TestLock.slotsSet`), read at each call. Faked in tests.
    var slotsSet: () -> Int? = { TestLock.slotsSet() }
    /// Where a call refused for the Mac's room or load is kept, so the app's witness wakes this lead once there's room.
    var roomWaits = LeadWitness.RoomWaits()
    /// How long a worker's or verifier's start waits for its tool server to ask the session host who it is (its
    /// tools connected; see `LeadVault.RosterEntry.toolsAt`) before it's ended and the call fails: one that never
    /// gets its tools can't report. 0 (tests that don't fake a tool server): not waited for. The tool server sets 45 s.
    public var toolsWait: TimeInterval = 0
    /// How often that wait reads the roster.
    var toolsPoll: TimeInterval = 0.25
    /// Moves finished work on by itself (see `LeadAdvance`), once `startAdvancing` is called (the lead's server).
    /// Written in the same start-worker lock that serializes the lead's explicit starts.
    private var lastManualStart: Double = 0
    var advancing: LeadAdvance?
    /// Pinned-remote fetches, started with the lead server's background record lifecycle.
    var remotePolling: LeadRemotePoller?
    /// Who pushed the remote's commits, for fetch_remote's and merge_remote's lists (`GitHubPushers`): the user's gh;
    /// tests inject theirs.
    var pushers: GitHubPushers.Lookup = GitHubPushers.shared
    /// The risk check's model pass (see `LeadRisk`): a prompt in, the answer out, or nil (no Claude, an error, out of
    /// time). The lead's tool server sets headless Claude (`ClaudeHeadless.risk`); nil (tests that don't fake it):
    /// the deterministic triggers only.
    public var riskModel: ((String) -> String?)?
    /// The random source of auto_advance's audit sample (see `LeadAuditSample`): a seed, from which the draw follows.
    /// Tests inject theirs; set before `startAdvancing`.
    public var auditSampleSeed: () -> Int = LeadAuditSample.randomSeed
    /// The model pass's answers by task and commit (nil: keep, an error or a timeout), so a merge after auto_advance's
    /// look, or a pass after another, doesn't ask again.
    private var riskAnswers: [String: String?] = [:]
    private let riskLock = NSLock()
    /// What Claude Code's plugin list gave at the last worker's or verifier's start (`listPlugins`): its ids, or nil
    /// when it failed; nil before any start. Status and configure say it (`teamPluginsText`) without listing again.
    var pluginListing: [String]??
    let pluginListingLock = NSLock()
    /// Status said once that workflow.md's Mac-wide keys are ignored.
    var toldIgnoredKeys = false
    let tellingIgnoredKeys = NSLock()
    /// Status said once that decisions.md is past the size to archive (`LeadRecords.archiveNudge`).
    var toldArchive = false
    /// Status said once that progress.md is past the size to read in full (`LeadRecords.progressNudge`).
    var toldProgress = false
    /// When this server last moved finished tasks to the board's archive (`archiveFinished`), and its clock (faked in
    /// tests).
    var archivedAt: Double?
    private let archiving = NSLock()
    var archiveClock: () -> Double = { Date().timeIntervalSince1970 }
    /// The slots merge's and an audit's test runs take one of (see `TestLock`; the workflow's heavy_slots sets how
    /// many): the tool server sets the Mac-wide ones, every project's merges sharing them with `vs-heavy`; nil (tests
    /// that don't give scratch ones): none.
    public var testLock: TestLock?
    /// The audits this tool server is starting now, their build and test run before their verifier is on the board, and
    /// the ones auto_advance last held for the project's audit cap, in board order (see `LeadAuditCap.swift`).
    let auditStarts = NSLock()
    var startingAudits: Set<String> = []
    var heldAudits: [String] = []
    /// The pre-done check's time limit in place of done_check_min (tests); nil: done_check_min's.
    var doneCheckLimit: TimeInterval?
    /// Whether this tool server runs in a sandbox already (`LeadDoneCheck.inSandbox`; faked in tests).
    var alreadySandboxed: () -> Bool = { LeadDoneCheck.inSandbox() }
    /// The slots of `testLock` not set by the workflow are Settings' (`MacLimits.heavySlots`), read at each call, as
    /// for `vs-heavy`; false (tests' scratch locks): the lock's own count. The tool server sets it with the Mac-wide lock.
    public var slotsFromSettings = false
    /// Whether Boost mode is on now (merge_batching boost batches only then); nil: whether `macLimits` is boosted.
    /// Faked in tests.
    var boosting: (() -> Bool)?
    /// What the app last said about Boost mode, on or off (`BoostState.load`); faked in tests.
    var boostState: (Date) -> BoostState? = { BoostState.load(now: $0) }
    /// Boost mode is on now (see `boosting`).
    var isBoosting: Bool { boosting?() ?? (macLimits().boost != nil) }
    /// merge_batching's wait (see `LeadAdvance.mergeReady`): how long a task ready to merge waits for others to batch
    /// with, at most (a suite takes ~200 s calm, 240–500 s loaded), how many make a batch at once, and the clock the
    /// wait is read by (faked in tests).
    var batchWindow: TimeInterval = 180
    var batchSize = 4
    var batchClock: () -> Date = { Date() }
    /// The pipeline watch's clock (`LeadPipeline`): a test's stand-in.
    var pipelineClock: () -> Date = { Date() }
    /// The awake clock the watch counts by (`PipelineSleep`, read with `macTime`).
    let pipelineSleep = PipelineSleep()
    /// The lints this repository carries that read the lead's records (`RecordLint.carried`), read once; a test's
    /// stand-in.
    lazy var recordLints: () -> RecordLint.Lints = { [root] in
        let carried = RecordLint.carried(root: root)
        return { carried }
    }()
    /// Whether lead mail (tell_lead) is on: the tool server reads the app's Mac-wide setting (`LeadMail.isOn`) at each
    /// call; on unless set (tests set it off to see the refusal). The clock its records and rate limit go by.
    public var leadMailOn: () -> Bool = { true }
    var mailClock: () -> Double = { Date().timeIntervalSince1970 }
    /// Where merge appends its line of the Mac's merge stats (`MergeSample`, merges-<day>.jsonl); nil: none.
    public var mergeStats: () -> URL? = { VibePaths.statsDir }
    /// Successful runs held for the config seal: process-local, never loaded from a receipt on disk.
    let mergePassLock = NSLock()
    var mergePasses: [String: KeptMerge] = [:]
    /// The build of the tool server running now (`ServerBuild.running`): each merge's receipt and progress line name
    /// it, and status says when the base holds merge-gate code it lacks (`gateLag`). Faked in tests.
    var runningBuild: () -> ServerBuild? = { ServerBuild.running }

    /// `testLock` with the slots in force (`MacLimits.heavySlotsInForce`): the workflow's heavy_slots when set, else
    /// (with `slotsFromSettings`) VIBESWITCHER_HEAVY_SLOTS or Settings', else the lock's own; raised to boost's while
    /// Boost mode is on. The same count `vs-heavy` takes in this project's sessions (they get its heavy_slots as
    /// VIBESWITCHER_HEAVY_SLOTS), read at each call.
    func heavyLock(_ workflow: LeadWorkflow) -> TestLock? {
        testLock.map { lock in
            let own = workflow.heavySlots ?? (slotsFromSettings ? slotsSet() : lock.slots)
            let limits = macLimits()
            let slots = limits.heavySlotsInForce(own)
            var held = slots == lock.slots ? lock : lock.with(slots: slots)
            // A run that makes no progress for stall_min (the Mac under load_threshold) is stopped then, not at
            // test_timeout_min; one the caller set up already (tests) is kept.
            if held.watch == nil, let stall = workflow.stall {
                held.watch = StallWatch(after: stall, every: min(30, stall / 10), loadLimit: limits.loadLimit)
            }
            return held
        }
    }

    /// max_workers in force: workflow.md's, raised to boost's while Boost mode is on (see `MacLimits.maxWorkers`).
    func maxWorkers(_ workflow: LeadWorkflow, _ limits: MacLimits? = nil) -> Int {
        (limits ?? macLimits()).maxWorkers(workflow.maxWorkers)
    }

    /// "max_workers is 7 while boosted (5 in workflow.md)", or "max_workers is 5 in workflow.md".
    func maxWorkersText(_ workflow: LeadWorkflow) -> String {
        let limit = maxWorkers(workflow)
        return limit == workflow.maxWorkers ? "max_workers is \(limit) in workflow.md" : "max_workers is \(limit) while boosted (\(workflow.maxWorkers) in workflow.md)"
    }

    /// "2 (not set: VIBESWITCHER_HEAVY_SLOTS, else Settings' Mac-wide count)", as merge and audits take them; "3 while
    /// boosted (…)" while Boost mode raises it.
    func heavySlotsText(_ workflow: LeadWorkflow) -> String {
        let count = heavyLock(workflow)?.slots ?? macLimits().heavySlotsInForce(workflow.heavySlots ?? slotsSet())
        let boosted = macLimits().boost != nil && count != (workflow.heavySlots ?? count) ? " while boosted (\(workflow.heavySlots ?? 0) in workflow.md)" : ""
        return workflow.heavySlots == nil ? "\(count) (not set: VIBESWITCHER_HEAVY_SLOTS, else Settings' Mac-wide count\(macLimits().boost != nil ? ", raised while boosted" : ""))" : "\(count)\(boosted)"
    }

    /// Status's word on a test and build slot held over `TestLock.longAfter`, or whose holder has been idle over
    /// `TestLock.idleAfter`: "; a test and build slot held long: TGE (pytest -q) for 38 min, idle 35 min". Only said.
    func longHolderText() -> String {
        guard let lock = heavyLock(workflow) else { return "" }
        let now = Date()
        let long = lock.holders().filter { $0.isLong(now: now) || $0.isIdle(now: now) }
        guard !long.isEmpty else { return "" }
        let how = long.allSatisfy { $0.isLong(now: now) } ? "held long" : "held long or idle"
        return "; \(long.count == 1 ? "a test and build slot" : "\(long.count) test and build slots") \(how): " + long.map { $0.short(now: now) }.joined(separator: ", ")
    }

    /// Status's line on the Mac-wide test and build lock while a slot is held or a running task's worker waits for one:
    /// who holds each, and each such worker's wait ("the-y: waiting for the Mac-wide test lock (held by vibeswitcher/x
    /// for 12 min), 2nd in line"), which isn't a stall (see `LeadStall`). Nil otherwise.
    func heavyLockLine(_ board: LeadBoard, now: Date = Date()) -> String? {
        guard let lock = heavyLock(workflow) else { return nil }
        let running = board.tasks.filter { $0.status == .running }.map { ($0.slug, Worktrees.path(root: root, slug: $0.slug)) }
        let waits = lock.waits(for: Dictionary(running, uniquingKeysWith: { first, _ in first }))
        let holders = lock.holders()
        guard !holders.isEmpty || !waits.isEmpty else { return nil }
        var line = "Mac-wide test and build lock: " + (holders.isEmpty ? "a slot just freed" : "held by " + holders.map { $0.whoFor(now: now) }.joined(separator: ", "))
        let waiting = waits.sorted { $0.value.waiter.number < $1.value.waiter.number }.map { "\($0.key): \($0.value.text(now: now))" }
        if !waiting.isEmpty { line += "; " + waiting.joined(separator: "; ") + " (not stalled)" }
        return Self.clip(line + ".", 400)
    }

    /// The server for the session it runs in. `expected` and `expectedTask` are what it was started as (`--role`,
    /// `--task`): when they don't match the session's role, it serves nothing. `wait`: how long to wait for the
    /// session's role while VibeSwitcher is still binding it (the session can start first).
    public init(root: String, runtime: LeadRuntime, vault: LeadVault = .standard,
                expected: LeadLaunch.Role? = nil, expectedTask: String? = nil, unknownRole: String? = nil, wait: TimeInterval = 0) {
        self.root = root
        self.runtime = runtime
        self.vault = vault
        usageStore = vault.folder.standardizedFileURL == LeadVault.standard.folder.standardizedFileURL
            ? AccountUsageStore() : AccountUsageStore(file: vault.folder.appendingPathComponent("account-usage.json"))
        codexUsage = vault.folder.standardizedFileURL == LeadVault.standard.folder.standardizedFileURL
            ? CodexUsageReader() : CodexUsageReader(home: vault.folder.appendingPathComponent("codex-home"))
        store = BoardStore(root: root)
        records = LeadRecords(store: store, vault: vault)
        var member: LeadVault.Member?
        var problem: String?
        let deadline = Date().addingTimeInterval(wait)
        repeat {
            do {
                member = try vault.whoami(root: root)
                problem = nil
            } catch {
                problem = "\(error)"
            }
            if member != nil || Date() >= deadline { break }
            Thread.sleep(forTimeInterval: 0.1)
        } while true
        var refusal: String?
        // Started as the lead in a session the role has gone from to another, bound one (a rotation, a replacing start):
        // it is a replaced lead, told so at once and where the lead is, never left waiting for a role (v2, 2026-11-22).
        let leadElsewhere = member == nil && problem == nil && expected == .lead
            ? vault.current(.lead, root: root, task: nil).flatMap { holder in holder.session.map { (holder, $0) } } : nil
        if let unknownRole {
            refusal = "There's no role \"\(unknownRole)\": the roles are lead, worker and verifier. Refused."
        } else if let problem, member == nil {
            refusal = "This tool server couldn't ask the session host which role its session holds: \(problem) Its tools are off."
        } else if let (holder, session) = leadElsewhere {
            refusal = "This session holds no role here: the lead's role is session \(session.prefix(8))'s (VibeSwitcher started that lead at "
                + "\(LeadBoard.clock(holder.issuedAt))). Its tools are off here, and reconnecting them won't bring them back. If this session was the "
                + "project's lead, it was replaced: tell the user to continue in that session."
        } else if member == nil {
            refusal = "This tool server doesn't run in a session VibeSwitcher started for a project lead's team (or its role went to a newer session), so it has no role, whatever --role says. Its tools are off."
        } else if let expected, expected != member?.role {
            refusal = "This tool server was started as the \(expected.rawValue), but its session is the \(member?.role.rawValue ?? "")'s. Refused."
        } else if let expectedTask, expectedTask != member?.task {
            refusal = "This tool server was started for task \(expectedTask), but its session is for \(member?.task ?? "no task"). Refused."
        }
        self.refusal = refusal
        awaitsRole = unknownRole == nil && problem == nil && member == nil && leadElsewhere == nil
        grant = refusal == nil ? member?.id : nil
        role = refusal == nil ? member?.role : nil
        taskID = refusal == nil ? member?.task : nil
        if role == .lead, (try? authenticate()) != nil {
            clearOrphanedMergePassRefs()
            introduceLead()
            // An existing project's board is moved over the first time a server with the archive starts on it.
            archiveFinished(force: true)
        }
    }

    /// Moves the board's finished tasks a day old to its archive (`BoardStore.archive`): on the lead's server's start
    /// (`force`), and after merges at most every `BoardStore.archiveEvery`. Never in the app.
    func archiveFinished(force: Bool) {
        archiving.lock()
        defer { archiving.unlock() }
        let now = archiveClock()
        if !force, let last = archivedAt, now - last < BoardStore.archiveEvery { return }
        archivedAt = now
        _ = try? store.archive(now: now)
        removeArchivedLogs()
    }

    /// The scratch folder for names `vault.scratch` puts directly under a project's.
    private var scratchTop: URL { vault.scratch(root: root, "x").deletingLastPathComponent() }

    /// Folders under scratch the sweep never takes: they're not left by a task.
    private static let keptScratch: Set<String> = ["remote-git", "remote-poll"]

    /// The merge logs (`saveMergeLog`, `<slug>/`) of tasks that are in the archive now and not on the board: they go
    /// when the task does, unless the folder is in use under that name (`freeScratch`: a slug that starts `merge-`
    /// names a log folder and another task's scratch alike).
    private func removeArchivedLogs() {
        let top = scratchTop
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: top.path), !names.isEmpty else { return }
        let board = store.load()
        let onBoard = Set(board.tasks.map(\.slug)), live = liveSlugs(board)
        let archived = Set(store.archived().map(\.slug))
        let leaving = names.filter { archived.contains($0) && !onBoard.contains($0) && !Self.keptScratch.contains($0) }
        guard !leaving.isEmpty else { return }
        let locks = mergeLocks(names, in: top)
        defer { locks.forEach { $0?.release() } }
        for name in leaving {
            guard let held = freeScratch(name, live: live, mergesFree: !locks.contains { $0 == nil }) else { continue }
            defer { held.forEach { $0.release() } }
            _ = removeFolder(top.appendingPathComponent(name).path)
        }
    }

    /// The tasks that aren't finished: their scratch folders stay, whatever locks say.
    private func liveSlugs(_ board: LeadBoard) -> Set<String> {
        let finished: [LeadTask.Status] = [.done, .folded, .abandoned, .reverted]
        return Set(board.tasks.filter { !finished.contains($0.status) }.map(\.slug))
    }

    /// Every base's merge lock, taken if free (nil for one a merge or revert holds).
    private func mergeLocks(_ names: [String], in top: URL) -> [FileLock?] {
        names.filter { $0.hasPrefix("merge-into-") && $0.hasSuffix(".lock") }.map { FileLock.attempt(top.appendingPathComponent($0).path) }
    }

    /// The prefixes of the folders merges, reverts and audits make under a project's scratch.
    private static let scratchPrefixes = ["merge-", "revert-", "audit-"]

    /// The locks to hold while folder `name` goes, none needed for a name no merge or audit makes; nil when it's in
    /// use: a task that isn't finished owns it, or a live lock holds it (an audit's `run/audit-<slug>.lock`, or a
    /// merge's, when `mergesFree` is false).
    private func freeScratch(_ name: String, live: Set<String>, mergesFree: Bool) -> [FileLock]? {
        guard let prefix = Self.scratchPrefixes.first(where: name.hasPrefix) else { return [] }
        let rest = String(name.dropFirst(prefix.count))
        // The folder's task, or a slug that itself ends in -home: both looked at.
        let slugs = rest.hasSuffix("-home") ? [String(rest.dropLast("-home".count)), rest] : [rest]
        guard Set(slugs).isDisjoint(with: live) else { return nil }
        guard prefix == "audit-" else { return mergesFree ? [] : nil }
        let taken = slugs.map { FileLock.attempt((store.folder as NSString).appendingPathComponent("run/audit-\($0).lock")) }
        guard !taken.contains(where: { $0 == nil }) else {
            taken.forEach { $0?.release() }
            return nil
        }
        return taken.compactMap { $0 }
    }

    /// Removes what merges and audits cut short left under this project's scratch folder (`merge-*`, `revert-*`,
    /// `audit-*`, each with its `-home`): at the lead's tool server's start, off the first call. Never a folder in use
    /// (`freeScratch`), nor one named as a task on the board is: a slug that starts `merge-` keeps its merge log there
    /// until the task is archived. Each was a scratch worktree: git forgets it. Returns the names removed.
    @discardableResult
    func sweepScratch() -> [String] {
        let top = scratchTop
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: top.path), !names.isEmpty else { return [] }
        let board = store.load()
        let onBoard = Set(board.tasks.map(\.slug)), live = liveSlugs(board)
        // Every base's lock held while merges' folders go, or none of them if one is busy.
        let locks = mergeLocks(names, in: top)
        let mergesFree = !locks.contains { $0 == nil }
        defer { locks.forEach { $0?.release() } }
        var removed: [String] = []
        for name in names where !name.hasPrefix("merge-into-") && !Self.keptScratch.contains(name) && !onBoard.contains(name)
            && Self.scratchPrefixes.contains(where: name.hasPrefix) {
            guard let held = freeScratch(name, live: live, mergesFree: mergesFree) else { continue }
            defer { held.forEach { $0.release() } }
            let path = top.appendingPathComponent(name).path
            Git.run(["worktree", "remove", "--force", path], in: root)
            _ = removeFolder(path)
            if !FileManager.default.fileExists(atPath: path) { removed.append(name) }
        }
        if !removed.isEmpty { Git.run(["worktree", "prune"], in: root) }
        return removed
    }

    /// The server as `vibeswitcher-mcp` starts it: `--root <repo>` (plus `--role`/`--task` as it was started).
    public convenience init(arguments: [String], runtime: LeadRuntime, vault: LeadVault = .standard, wait: TimeInterval = 0) {
        var root = FileManager.default.currentDirectoryPath
        var expected: LeadLaunch.Role?
        var task: String?
        var unknown: String?
        var iterator = arguments.makeIterator()
        while let argument = iterator.next() {
            switch argument {
            case "--role":
                let value = iterator.next() ?? ""
                expected = LeadLaunch.Role(rawValue: value)
                if expected == nil { unknown = value }
            case "--root": root = iterator.next() ?? root
            case "--task": task = iterator.next()
            default: break
            }
        }
        self.init(root: root, runtime: runtime, vault: vault, expected: expected, expectedTask: task, unknownRole: unknown, wait: wait)
    }

    /// The caller is still the session holding the role it started with: the session host tells (from this server's
    /// process, not from anything it says).
    @discardableResult
    func authenticate() throws -> LeadVault.Member {
        guard let grant, role != nil else { throw Problem(text: refusal ?? "This tool server has no role.") }
        let member: LeadVault.Member?
        do { member = try vault.whoami(root: root) } catch { throw Problem(text: "\(error)") }
        guard let member, member.id == grant else { throw Problem(text: withdrawn()) }
        return member
    }

    /// Why this session's role is gone, and where to go on: the session that holds it now, by name, or that none
    /// does. Reconnecting this server wouldn't bring the tools back (it'd ask the same host), so it isn't suggested.
    func withdrawn() -> String {
        let whose = role == .lead ? "the lead's role" : "task \(taskID ?? "?")'s \(role?.rawValue ?? "") role"
        let off = "Its tools are off here, and reconnecting them won't bring them back."
        guard let role, let holder = vault.current(role, root: root, task: taskID) else {
            return "This session no longer holds \(whose), and no other session does: the session host doesn't know it any more "
                + "(it began with an empty vault, after an install whose host couldn't carry it over, say). \(off) "
                + (role == .lead ? "Tell the user: to give this project a working lead, start one from VibeSwitcher (Project Lead); "
                    + "until then, say what you'd do with the tools." : "Tell the lead.")
        }
        let starter = role == .lead ? "VibeSwitcher started a new lead" : "The lead started another \(role.rawValue)"
        guard let session = holder.session else {
            return "This session no longer holds \(whose): \(starter) at \(LeadBoard.clock(holder.issuedAt)), still starting. \(off)"
        }
        let label = ((try? listed()) ?? []).first { $0.id == session }?.label
        let named = "session \(session.prefix(8))" + (label.map { " (‘\($0)’)" } ?? "")
        return "This session no longer holds \(whose): \(starter) at \(LeadBoard.clock(holder.issuedAt)), in \(named). \(off) "
            + (role == .lead ? "Tell the user to continue in that session. Messages typed into this session go to that lead now: "
                + "VibeSwitcher sends them on as the user's, and that lead read your last turns with the user as it started."
                : "Stop here: that session carries on with the task.")
    }

    /// The workflow notes, with the lead's branch resolved and the review rules' floor the user set (`LeadReviewFloor`,
    /// from the vault: none when it can't be read, the rules as the file says, as before).
    var workflow: LeadWorkflow {
        var workflow = workflowNotes
        workflow.floor = floorRead()
        return workflow
    }

    /// The workflow notes with the lead's branch resolved, and no floor: read without a round trip to the host, for
    /// what never needs it (the remote poll's schedule, read at each tick).
    var workflowNotes: LeadWorkflow {
        var workflow = LeadWorkflow.load(from: workflowPath)
        workflow.baseBranch = workflow.baseBranch ?? store.load().baseBranch ?? Worktrees.mainBranch(root: root)
        return workflow
    }

    /// The floor as the vault has it, read at most once every `floorFresh` seconds (one tool call reads `workflow`
    /// many times: each read is a round trip to the host); when the vault can't be read this once (a timeout), the
    /// floor last read, so a rule doesn't fall back to the file's looser value for that call. nil: none recorded (or
    /// never read). configure's own check reads the vault afresh (`checkFloor`).
    func floorRead() -> LeadReviewFloor? {
        floorLock.lock()
        defer { floorLock.unlock() }
        let now = floorClock()
        if let readAt = floorReadAt, now >= readAt, now - readAt < Self.floorFresh { return lastFloor }
        // A failed read stands as long too: a host that timed out isn't waited on again at every access.
        floorReadAt = now
        do { lastFloor = try vault.reviewFloor(root: root) } catch {}
        return lastFloor
    }
    /// How long a floor read stands for: a floor the user raised in Settings is in force here this long after at most.
    static let floorFresh: TimeInterval = 2
    /// Seconds, monotonic; the tests' own clock.
    var floorClock: @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    private let floorLock = NSLock()
    private var lastFloor: LeadReviewFloor?
    private var floorReadAt: TimeInterval?

    var workflowPath: String { (store.folder as NSString).appendingPathComponent("workflow.md") }

    /// The branch workers start from and verified work is merged into.
    public var base: String { workflow.base }

    /// The project as the vault names it (`LeadMail.project`: the folder a symlinked root leads to), so the lead's lines
    /// carry a name the vault seals as its own (`Book.leadNames`).
    var project: String { LeadMail.project(of: root) }

    /// The lead records where it runs, so answers and worker events reach it; it also sets up the folder, and the
    /// head of its branch when VibeSwitcher has none yet (merges check that nothing else moves it).
    private func introduceLead() {
        introducing.lock()
        defer { introducing.unlock() }
        guard !introduced, let me = runtime.currentAgent() else { return }
        introduced = true
        try? store.prepare()
        // Another agent than the one the board names (or none): a handover, or a new lead. A restarted tool server of
        // the same agent (an install) is none.
        let handedOver = (try? store.update { board -> Bool in
            let other = board.leadPid != me.pid
            board.leadPid = me.pid
            board.leadTTY = me.tty
            board.leadSession = me.session ?? board.leadSession
            return other
        }) ?? false
        noteLeadModel()
        let base = self.base
        if vault.noHeadRecorded(root: root, branch: base), let head = branchHead(base) { try? vault.setHead(head, root: root, branch: base) }
        // At a handover the records the leads before wrote go in as one commit (`LeadRecords`); one that waits or
        // fails shows in status and goes with the next.
        if handedOver { records.flush(base: base, inventory: false) }
    }

    /// Notes on the board the model this lead's session was started on (`leadLaunchedModel`): a refusal its session
    /// stops at is kept for that model (`sessionModel`).
    func noteLeadModel() {
        let model = leadLaunchedModel()
        try? store.update { board in board.leadModel = model }
    }

    /// The lead's server keeps the decision and progress logs while it holds the role (`LeadRecords`: their timer rolls
    /// progress.md over and retries a redaction's commit; the records are committed only when something needs them in
    /// git), and polls its already-pinned remote (`LeadRemotePoller`).
    public func keepRecords(run: @escaping (@escaping () -> Void) -> Bool = { $0(); return true }) {
        guard role == .lead else { return }
        if remotePolling == nil {
            let poller = LeadRemotePoller(lead: self)
            remotePolling = poller
            poller.start(run: run)
        }
        // What merges and audits cut short left behind, off this call: a full disk's worth is minutes of deleting.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            _ = run { self?.sweepScratch() }
        }
        records.start(run: run) { [weak self] in
            guard let self, (try? self.authenticate()) != nil else { return nil }
            return self.base
        }
    }

    func branchHead(_ branch: String) -> String? {
        let head = Git.run(["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)"], in: root)
        return head.ok && !head.output.isEmpty ? head.output : nil
    }

    // MARK: Tools

    public var tools: [MCPToolInfo] {
        typealias P = MCPToolInfo.Property
        let task = P(type: "string", description: "The task's slug (or id) from the board")
        switch role {
        case nil:
            return []
        case .worker?:
            return workerTools([
                MCPToolInfo(name: "report", description: "Tell the lead you're done (everything committed, checks passing), blocked (say what you need), or over_budget (once VibeSwitcher says your task's time budget is reached: commit what works first). A verifier then checks a done branch. Done needs evidence for every acceptance check and your blind check's outcome: a done without them is refused, naming what's missing.",
                            properties: ["status": P(type: "string", description: "done, blocked, or over_budget", options: ["done", "blocked", Self.overBudgetStatus]),
                                         "summary": P(type: "string", description: "What changed and how you checked it, or what blocks you; for over_budget: what works (with evidence), what's missing, and your proposal (finish in N more minutes, cut scope, or another approach)"),
                                         "evidence": P(type: "array", description: Self.evidenceShape, items: "object"),
                                         "blind_check": P(type: "string", description: Self.blindCheckShape),
                                         "introduced_by": P(type: "string", description: Self.introducedByShape)],
                            required: ["status", "summary"]),
                MCPToolInfo(name: "ask_lead", description: "Ask the project lead something without stopping your work; the answer arrives as a message.",
                            properties: ["question": P(type: "string", description: "The question")], required: ["question"]),
                MCPToolInfo(name: "progress", description: "Note a milestone in one line (a part working, checks passing, what's next). It shows on your task's lane in the lead's Team view; it doesn't message the lead. Call it at each milestone.",
                            properties: ["text": P(type: "string", description: "One line: what's done or under way"),
                                         "likely_min": Self.likelyProperty, "worst_min": Self.worstProperty], required: ["text"]),
                MCPToolInfo(name: "answer_findings", description: "Answer your task's open audit findings by id: fixed (commit the fix first) or disagree, with a reason. The lead sees the answers, and the re-audit judges them: it checks each fix, and closes a finding whose disagreement it accepts.",
                            properties: ["answers": P(type: "array", description: Self.answersShape, items: "object")], required: ["answers"]),
            ])
        case .verifier?:
            return [MCPToolInfo(name: "submit_audit", description: "Your verdict on the worker's branch, with evidence and your findings. Only this moves a task to done; an open Important finding holds its merge back.",
                                properties: ["completion": P(type: "string", description: "Does the branch do what the contract asks?", options: ["complete", "incomplete", "blocked"]),
                                             "integrity": P(type: "string", description: "clean; suspect (not sure); violation (edits outside the boundaries, weakened or deleted tests, faked results)",
                                                            options: ["clean", "suspect", "violation"]),
                                             "summary": P(type: "string", description: "The evidence: what you ran and what you saw"),
                                             "tests": P(type: "string", description: "How the tests went when you ran them: passed, failed, or not_run (you didn't run them)",
                                                        options: LeadVault.TestRun.allCases.map(\.rawValue)),
                                             "findings": P(type: "array", description: Self.findingsShape, items: "object"),
                                             "contract_version": P(type: "integer", description: "The version of the task's contract you judged: your brief's, or the newest the lead sent you while you audited"),
                                             "outside_boundaries": P(type: "array", description: "Only with integrity suspect, when your sole integrity concern is edits outside the contract's boundaries that no lead's note accepts: those files, each its path from the repository's root, and nothing else. Leave it out for any other concern: then the verdict is handled as usual", items: "string"),
                                             "rules": P(type: "array", description: Self.rulesShape, items: "string")],
                                required: ["completion", "integrity", "summary"])]
        case .lead?:
            return [
                MCPToolInfo(name: "status", description: "The board at a glance: tasks by state, workers and what they're doing, open questions, and each report that came in since you last asked, in one line (board(task) or read_session has the full text)."),
                MCPToolInfo(name: "board", description: "The board in one line per task, with the open questions and the latest updates; with task, that task in full: its contract, evidence, setback, reports, questions, updates naming it, checkpoints and merge. Not a task: the updates whose title holds it.",
                            properties: ["task": P(type: "string", description: "A task's slug (or id): that task in full, with its wall for a team task")]),
                MCPToolInfo(name: "add_task", description: "Put a task on the board with its contract (title, goal and acceptance), or make one of an audit's finding (from_finding: the contract comes from it, anything you pass replaces that part, and the finding is closed as moved to the new task).",
                            properties: ["title": P(type: "string", description: "Short title"),
                                         "goal": P(type: "string", description: "What must be true when it's done"),
                                         "acceptance": P(type: "array", description: "Checks that can be run or seen. " + LeadPrompts.Policy.leadContracts, items: "string"),
                                         "boundaries": P(type: "array", description: "Files or areas it may touch; what it must not do", items: "string"),
                                         "context": P(type: "string", description: "What a fresh worker needs to know"),
                                         "from_finding": P(type: "string", description: "A finding as status and board name it, <task>:<id> (e.g. add-b:F2)"),
                                         "review": Self.reviewProperty, "audit_reason": Self.auditReasonProperty, "after": Self.afterProperty, "auto_advance": Self.autoAdvanceProperty,
                                         "budget_min": Self.budgetProperty, "model": Self.modelProperty, "agent": Self.agentProperty, "done_check": Self.doneCheckProperty,
                                         "advisor": Self.advisorProperty, "effort": Self.effortProperty,
                                         "origin": Self.originProperty, "team": Self.teamProperty, "goal_id": Self.goalIDProperty,
                                         "likely_min": Self.likelyProperty, "worst_min": Self.worstProperty]),
                MCPToolInfo(name: "add_goal", description: "Add a goal: an outcome in one sentence with what done means; the roadmap is drawn from them. Every task belongs to one (goal_id on add_task and update_task). Keep 3 to 6 active; at most \(LeadGoalsFile.mostOpen).",
                            properties: ["title": P(type: "string", description: "The outcome, in one sentence"),
                                         "done": P(type: "string", description: "What done means for it, one line"),
                                         "state": P(type: "string", description: "active (default) or next", options: ["active", "next"]),
                                         "next": P(type: "string", description: "What is being done for it now and what is in the way, one line")],
                            required: ["title", "done"]),
                MCPToolInfo(name: "update_goal", description: "Change a goal: revise its outcome, done or next line; mark it reached the moment done holds (with evidence: a link or a number), make it active or next, hold or drop it (with a reason). Every change is kept in its history.",
                            properties: ["goal": P(type: "string", description: "The goal's id, as status and board show it"),
                                         "title": P(type: "string", description: "The outcome, revised"), "done": P(type: "string", description: "New line on what done means"),
                                         "state": P(type: "string", description: "active, next, reached, hold or dropped", options: ["active", "next", "reached", "hold", "dropped"]),
                                         "reason": P(type: "string", description: "Why it is on hold or dropped, one line"),
                                         "evidence": P(type: "string", description: "What shows it reached: a link, a number"),
                                         "next": P(type: "string", description: "What is being done for it now and what is in the way, one line")],
                            required: ["goal"]),
                MCPToolInfo(name: "order_goals", description: "Put the active and next goals in the order the roadmap shows them: each one's id once.",
                            properties: ["goals": P(type: "array", description: "The active and next goals' ids, in order", items: "string")],
                            required: ["goals"]),
                MCPToolInfo(name: "split_goal", description: "Split a goal that has become a bin: a new goal after it, with the tasks named moved to it. A goal should hold about a dozen open tasks at most.",
                            properties: ["goal": P(type: "string", description: "The goal split"), "title": P(type: "string", description: "The new goal's outcome, in one sentence"),
                                         "done": P(type: "string", description: "What done means for the new goal"),
                                         "tasks": P(type: "array", description: "The tasks that move to the new goal", items: "string"),
                                         "next": P(type: "string", description: "The new goal's next line")],
                            required: ["goal", "title", "done"]),
                MCPToolInfo(name: "measure", description: "Record a measure, a goal's (goal) or the project's (no goal): its current value, and its target and unit (e.g. credited results 1 of 3, points 640). The roadmap shows them as numbers; one of the same name is replaced.",
                            properties: ["name": P(type: "string", description: "What it counts"), "value": P(type: "integer", description: "Its value now, a whole number"),
                                         "target": P(type: "integer", description: "The value done means"), "unit": P(type: "string", description: "Its unit, if any"),
                                         "goal": P(type: "string", description: "The goal's id; none for the project's")],
                            required: ["name", "value"]),
                MCPToolInfo(name: "set_project_goal", description: "Set the project's goal in one line, shown over its goals and measures on the roadmap (empty clears it).",
                            properties: ["line": P(type: "string", description: "The project's goal, one line")],
                            required: ["line"]),
                MCPToolInfo(name: "dismiss_finding", description: "Close one of a task's open audit findings with a reason (it isn't a problem, it's out of scope, the user accepted it): it no longer holds the merge back, and no verifier raises it again. An Important finding's reason must cite something that can be checked, or it's refused: a file and line (path/File.swift:123), a decision's timestamp as decisions.md has it (2026-11-07 20:08:15), or the question id of the user's answer (its full id, or question 1A2B3C4D). If the only evidence is your memory, record_decision first and cite it, or ask_user. A Nit or Pre-existing finding takes any reason.",
                            properties: ["task": task, "id": P(type: "string", description: "The finding's id (F2), or <task>:<id>"),
                                         "reason": P(type: "string", description: "Why, in one line (it's kept with the finding); for an Important finding, with its citation")],
                            required: ["task", "id", "reason"]),
                MCPToolInfo(name: "update_task", description: "Change a task: its contract, or its state. planned, blocked (waits on something: reason says on what), held (put aside on purpose: reason says why, and the user sees “On hold by the lead: <reason>”), failed (tried and didn't pass); kept: deliberately not merged, which merge then refuses; folded into another task that carries its work (overtaken or batched); abandoned with a reason when nothing will carry it; folded and abandoned tasks are finished, never counted as failed, and cleanup removes their worktree and branch. removed: only for a record made by mistake that never ran (no worker, branch or merge); it leaves the board.",
                            properties: ["task": task, "title": P(type: "string", description: "New title"), "goal": P(type: "string", description: "New goal"),
                                         "acceptance": P(type: "array", description: "New checks (replaces them all)", items: "string"),
                                         "boundaries": P(type: "array", description: "New boundaries (replaces them all)", items: "string"),
                                         "context": P(type: "string", description: "Replaces the whole context; to add to it, use append_context"),
                                         "append_context": P(type: "string", description: "Added at the end of the context, which keeps what it had"),
                                         "status": P(type: "string", description: "New state", options: Self.settableStates.map(\.rawValue) + [Self.heldState, Self.removedState]),
                                         "reason": P(type: "string", description: "With status held: why it's put aside, in the user's words (required). With blocked: what it waits on. With status kept: what holds it back (a decision, the user's word); merge names it when it refuses. With abandoned: why nothing will carry it. With removed: why it was a mistake (optional). With keep_folder true: why its folder stays"),
                                         "keep_folder": P(type: "boolean", description: "In a call of its own, with reason: true holds the task's folder (cleanup and auto_advance refuse to remove it, naming the reason: the user works from it, a runbook clone), false clears that"),
                                         "into": P(type: "string", description: "With status folded: the task (its slug) that carries this one's work"),
                                         "review": Self.reviewProperty, "audit_reason": Self.auditReasonProperty, "after": Self.afterProperty, "auto_advance": Self.autoAdvanceProperty,
                                         "budget_min": Self.budgetProperty, "model": Self.modelProperty, "agent": Self.agentProperty, "done_check": Self.doneCheckProperty,
                                         "advisor": Self.advisorProperty, "effort": Self.effortProperty, "team": Self.teamProperty,
                                         "goal_id": Self.goalIDProperty, "likely_min": Self.likelyProperty, "worst_min": Self.worstProperty,
                                         "overrun": P(type: "string", description: "Why it runs past its worst case: waiting on the user, a hold, a merge or audit slot, another task or a limit; bigger than thought (scope), harder (stuck), rework, or the estimate was wrong. With overrun_why", options: LeadOverrun.Cause.allCases.map(\.rawValue)),
                                         "overrun_why": P(type: "string", description: "With overrun: one line of what is in the way"),
                                         "reroll": P(type: "boolean", description: "Re-roll it after audit rounds that didn't land: its worker and verifier stop, its branch is kept as archive/<slug>-<n>, its worktree goes, and a fresh worker starts from the base on a new agent/<slug>, its context given a summary of the findings and the worker's answers so far. Contract changes in the same call apply first; not with status"),
                                         "exception": P(type: "object", description: "A deviation from the contract you accept, recorded as your sealed note, an object of scope (files or a glob, as in .gitignore, from the repository's root; a string or a list), reason and evidence, each required. An audit's verifier sees the exceptions recorded before that audit started, in your notes; one recorded later isn't presented as covering an audit under way, and the result says so. It decides nothing about review: no floor, sensitive path or audit goes by it"),
                                         "accept_verdict": P(type: "boolean", description: "With exception: settle the task's verdict on its head, when it's suspect with no Important finding and its only concern is an edit outside the boundaries: the task goes on to merge with no new audit, and the record shows the verdict and who accepted what. The exception's scope must cover every file the verdict names, and it covers only those; a sensitive path isn't accepted this way (audit again, with the exception recorded). Refused for any other verdict, which is handled as ever"),
                                         "hold_audit": P(type: "boolean", description: "true: no audit of this task starts, by auto_advance or audit, and auto_advance doesn't merge it unaudited, until an exception is recorded (which lets go) or hold_audit: false. For a note that must be in before its audit: set it before the worker reports done")],
                            required: ["task"]),
                MCPToolInfo(name: "start_worker", description: "Start a worker on a task: a fresh Claude session in its own worktree on branch agent/<slug>, given the contract. A worktree stopped partway through a rebase or merge is described, not started; recover aborts it first. One left on another branch or a detached HEAD is put back on agent/<slug>, its uncommitted files carried along.",
                            properties: ["task": task,
                                         "recover": P(type: "boolean", description: "When its worktree stopped partway through a rebase or merge: abort it (back on agent/<slug> at the same commit, the branch's commits kept; what's staged in the middle of it is dropped), then start"),
                                         "override_usage": Self.overrideUsageProperty],
                            required: ["task"]),
                MCPToolInfo(name: "stop_worker", description: "End a task's worker (the worktree stays).", properties: ["task": task], required: ["task"]),
                MCPToolInfo(name: "message", description: "Tell a task's worker something: while it works (or waits on a prompt) it gets it at its next step without stopping; between turns it's typed in as its next prompt.",
                            properties: ["task": task, "text": P(type: "string", description: "The message"),
                                         "member": P(type: "string", description: "A team task: the member it's for, by name (else its integrator); it gets it as yours"),
                                         "clear_draft": P(type: "boolean", description: "If its input box holds a leftover draft, clear it first (the draft is lost)"),
                                         "findings": P(type: "array", description: "Its audit's findings to send with the text, by id (F1, or <task>:F1): each goes whole, its evidence and failure scenario, never the board's one-line cut", items: "string")],
                            required: ["task", "text"]),
                MCPToolInfo(name: "tell_lead", description: "Tell another project's lead on this Mac something: a question, a report, or an answer to one it asked. It reaches that lead at once (at its next step while it works, else VibeSwitcher wakes it), marked as from you, this project's lead; the user sees every message in VibeSwitcher. Use it, not SendMessage, for other projects' leads. No credentials, at most \(LeadMail.maxCharacters) characters, \(LeadMail.perHour) an hour to one lead; it can't approve or grant anything.",
                            properties: ["project": P(type: "string", description: "The project whose lead it's for, as VibeSwitcher names it (its folder's name), or its path"),
                                         "kind": P(type: "string", description: "question, report, or answer", options: LeadMail.Kind.allCases.map(\.rawValue)),
                                         "text": P(type: "string", description: "The message")],
                            required: ["project", "kind", "text"]),
                MCPToolInfo(name: "read_session", description: "A worker's or verifier's conversation, condensed (prompts, replies, tool runs, failures).",
                            properties: ["task": task, "who": P(type: "string", description: "worker (default) or verifier", options: ["worker", "verifier"])],
                            required: ["task"]),
                MCPToolInfo(name: "audit", description: "Start the read-only verifier on a task's branch. Its report, not the worker's, decides. A worktree left on another branch or a detached HEAD is put back on agent/<slug> first (refused, and its worker told what to run, when it holds uncommitted files or commits the branch lacks). A verifier already auditing the branch's head is left alone (the reply says since when and on which commit); a new commit, or a verifier that has ended, starts a new one in its place.",
                            properties: ["task": task, "restart": P(type: "boolean", description: "End the verifier already auditing the branch's head and start a new one on the same commit (its work is thrown away)"),
                                         "override_usage": Self.overrideUsageProperty,
                                         "retry_refused_models": P(type: "boolean", description: "Forget the models kept off audits because a verifier started on one ended at launch with Claude's model error (status's account usage line lists them, kept a day), so this audit may run on them again, a sensitive audit on security_audit_model first"),
                                         "override_heavy_slots": P(type: "boolean", description: "Start even though heavy_slots of this project's audits are under way already (each builds and runs the tests; the rest wait in board order, and auto_advance starts them as one ends): only when this audit can't wait")],
                            required: ["task"]),
                MCPToolInfo(name: "merge", description: "Merge a task: rebase onto the lead's branch (squashed into one commit titled as the task when the worker merged that branch in; landed whole, as a merge commit, when the task's branch merged other branches), run the test command, fast-forward that branch. An audit task (or one whose branch touches sensitive_paths) needs its passing audit; a review none task needs only its worker's done report on the branch's head and the test command passing.",
                            properties: ["task": task,
                                         "tasks": P(type: "array", description: "Instead of task: two or more tasks to merge as one batch (at most \(Self.batchLimit)), each checked as merge checks it alone: their branches stacked on the base in this order, one test run on the stack, the base fast-forwarded to it when it passes (each task's merge recorded on its own). A failure is rerun as ever, then split to find the task that breaks it, which is set failed with its output; the rest merge. A task that doesn't apply on the stack is left out, failed, to merge the base",
                                                    items: "string"),
                                         "accept_stale_verdict": P(type: "string", description: "With task: merge on a passing verdict that judged an older version of its contract than it has now (merge refuses one otherwise, and audit judges what changed since). Why that verdict covers the current version; it goes into the progress log"),
                                         "dry_run": P(type: "boolean", description: "With task: a dry run. The merge's own rebase and test command (same gate, load wait and Mac-wide test slot) on a scratch worktree that's removed after; nothing is fast-forwarded or committed, and the task's state, branch and worktree stay as they were. Its pass or failure and the time go on the task (merge-ready, for an experiment's arm kept unmerged: update_task(status: kept) then keeps it on its receipt). Refused while a merge of the task runs. auto_advance never starts one")]),
                MCPToolInfo(name: "revert", description: "Undo a merged task in one step: one commit on top of the lead's branch reverts the commits its merge put there (or the one merge commit it landed as, back to its first parent), the test command runs on it, and the branch fast-forwards to it; the task reads reverted. It only adds a commit (nothing is reset or rewritten): the branches a merge commit joined stay in the history, so merging them again later needs the revert reverted. Refused, with the branch untouched, when the tests fail or when later commits conflict with the revert (it names the files and the tasks that touched them: plan a fix-forward task instead), or when what it landed as holds any other merge commit.",
                            properties: ["task": task, "reason": P(type: "string", description: "What the merge broke, in one line: it goes into the revert commit's message and the task's record")],
                            required: ["task", "reason"]),
                MCPToolInfo(name: "fetch_remote", description: "Fetch the project's remote (workflow.md's remote, origin unless set): only the base branch, into its remote-tracking ref (origin/main); nothing else moves. Says how far the base is ahead and behind, the incoming commits, and whether merge_remote would fast-forward, merge cleanly (the lead's records by union) or stop on a conflict. It takes no arguments: the remote and branch come from workflow.md, never a URL or refspec."),
                MCPToolInfo(name: "merge_remote", description: "Merge the remote-tracking branch fetch_remote fetched into the base: in a scratch worktree, a fast-forward when the base has nothing of its own, else a true merge commit (so the remote's tip stays an ancestor and a later push is a fast-forward); the lead's records merge by union. The test command runs on the result, and the base fast-forwards to it only when it passes and the base hasn't moved; the main checkout's uncommitted files stay as they are. A conflict outside the records stops it with the files named; it never picks a side. The remote's commits count as the user's work."),
                MCPToolInfo(name: "push_remote", description: "Ask the user to push the base branch to the project's remote (workflow.md's remote): it records a push request of the base's head now, with the commits it's ahead of what fetch_remote fetched, and pushes nothing. Only the user pushes it (their click on Push in VibeSwitcher, or `vibeswitcher push` on a Linux node; Decline doesn't): that very commit, as a fast-forward of the remote's branch, never forced, even if the base moves on meanwhile. It never waits: the outcome (pushed, rejected, an auth or network error) comes as a VibeSwitcher message. Refused before fetch_remote, when the remote has commits the base lacks (merge_remote first), or when nothing is ahead. A newer request replaces an open one. It takes no arguments: the remote, its URL and the branch come from workflow.md and the URL fetch_remote took, never from the call."),
                MCPToolInfo(name: "cleanup", description: "End a task's sessions and remove its worktree and branch (after merging, or force to abandon it). A merged task whose branch has commits that didn't merge is refused, and keeps them; force drops them. A kept task needs no force and loses nothing: its folder goes only once every commit in it (its branch, each nested clone's branches) is in a target branch or in a verified git bundle, and every uncommitted file in a tar, under .vibeswitcher/task-archive/<task>/; the reply says what was archived, and restore_task brings it back. Refused, naming it, while someone works from the folder or runs a program from it, while its folder is held (update_task's keep_folder), and when it holds what this doesn't archive (a file staged and edited since, one marked skip-worktree, a clone with worktrees or LFS objects of its own).",
                            properties: ["task": task, "force": P(type: "boolean", description: "Also discard unmerged work (never a kept task's: that is archived whatever this says)"),
                                         "target": P(type: "string", description: "For a kept task: a branch of this repository where its work landed, beside the base and workflow.md's archive_targets; with every commit in one and nothing uncommitted, nothing is archived"),
                                         "reason": P(type: "string", description: "With force, on a task whose post-merge Claude re-audit is pending and can't be audited (its branch is gone, its verifier keeps ending, a verdict with nothing left to dismiss): your decision to close it, citing something that can be checked, as dismiss_finding's reason does")], required: ["task"]),
                MCPToolInfo(name: "restore_task", description: "Put a kept task's folder back from its latest archive (what cleanup wrote under .vibeswitcher/task-archive/<task>/): its branch at the same commit, its worktree, each nested clone with its branches, and its uncommitted files. Refused, nothing changed, when its folder is there or its branch is at another commit.",
                            properties: ["task": task], required: ["task"]),
                MCPToolInfo(name: "accept_git_hooks", description: "Let the tool server's git (merges, cleanups, start_worker, auto_advance) run the repository's git hooks as they are now. It runs only hooks you accepted, from a copy, never the hooks folder a worker can write: status, merge and the rest tell you when that folder isn't as you accepted it. Read each hook first; accept only the user's own.",
                            properties: ["hooks": P(type: "array", description: "The hooks to run, by name (e.g. commit-msg); empty or left out: all that are there now", items: "string")]),
                MCPToolInfo(name: "ask_user", description: "Ask the user something. It doesn't block: keep working; the answer arrives as a message. Your open questions are a queue the user answers in any order: revise one when you learn something (revise_question), withdraw one that no longer applies (withdraw_question). For a reversible choice, prefer proposing your answer with a timer (proposal, decide_in): the user can pick another option or hold it, and if no answer comes in time you get a message to go ahead with your proposal, recorded as your decision. Never a timer on a blocking question, on merging a sensitive path, on deleting or discarding work, or on anything outward-facing (publishing, pushing, sending): those are refused.",
                            properties: ["question": P(type: "string", description: "One clear question"),
                                         "options": P(type: "array", description: "Suggested answers (the user can also write their own)", items: "string"),
                                         "priority": P(type: "string", description: "blocking (work waits on it; it badges the Dock), important (the default), or whenever",
                                                       options: LeadQuestion.Priority.allCases.map(\.rawValue)),
                                         "why_now": P(type: "string", description: "One line: why you need it now (shown with the question)"),
                                         "proposal": P(type: "string", description: "Your proposed answer, one of the options: it starts a timer, and silence means you go ahead with it (reversible choices only)"),
                                         "decide_in": P(type: "integer", description: "Minutes until you go ahead with the proposal (default \(LeadQuestion.defaultDecideIn))"),
                                         "task": P(type: "string", description: "The task it's about (its slug), when it's about one: its wait on the user counts on that task's score")],
                            required: ["question"]),
                MCPToolInfo(name: "revise_question", description: "Reword an open question when you've learned something: it keeps its place and id, the user sees what changed and why, and an answer to the earlier wording says so.",
                            properties: ["id": P(type: "string", description: "The question's id (its first 8 characters will do)"),
                                         "text": P(type: "string", description: "The new wording"),
                                         "options": P(type: "array", description: "New suggested answers (an empty list removes them)", items: "string"),
                                         "note": P(type: "string", description: "What changed and why, in one line (shown on the card)")],
                            required: ["id", "note"]),
                MCPToolInfo(name: "withdraw_question", description: "Withdraw an open question that no longer applies (settled another way, overtaken): it stops waiting on the user.",
                            properties: ["id": P(type: "string", description: "The question's id (its first 8 characters will do)"),
                                         "reason": P(type: "string", description: "Why, in one line (the user sees it)")],
                            required: ["id", "reason"]),
                MCPToolInfo(name: "ask_user_to_do", description: "Hand the user something only they can do: a command to run in their terminal, a push, a signature, a login. Use this for actions; a result that needs user action must carry blocked_on_user. It's a to-do, not a question: no options, no timer. It's counted in Needs you and shown first, with the command and a Copy button, and it stays until the user marks it done (you get a message, with whatever they pasted back) or you withdraw it (withdraw_question with its id). It doesn't block: keep working. A command that needs a real terminal of its own (a password, an interactive program) is still the user's: put it here.",
                            properties: ["what": P(type: "string", description: "One line: what the user should do (\"Run the submit command for the 1.2 release\")"),
                                         "command": P(type: "string", description: "The exact command or text to run or type, when there is one: shown whole, as text, with Copy; nothing runs it but the user"),
                                         "why": P(type: "string", description: "One line: what waits on it (shown on the card)"),
                                         "priority": P(type: "string", description: "blocking (work waits on it), important (the default), or whenever",
                                                       options: LeadQuestion.Priority.allCases.map(\.rawValue)),
                                         "task": P(type: "string", description: "The task waiting on it (its slug), when one is: the task then shows it waits on this")],
                            required: ["what"]),
                MCPToolInfo(name: "questions", description: "Your questions to the user: open ones (most important first), answered and withdrawn ones, each with its earlier wordings."),
                MCPToolInfo(name: "reply_user", description: "Answer a message from the user: on a node, they read it on the project's page, under their message (up to 200 lines). Use it for every message from the user; what you write in your own turn reaches them only in your chat.",
                            properties: ["text": P(type: "string", description: "Your answer, in plain words (at most 16,000 bytes)")],
                            required: ["text"]),
                MCPToolInfo(name: "post_update", description: "Show the user a result: what changed, how it was checked, screenshots. When progress requires the user or product to act, give blocked_on_user to post a blocking to-do. Withdraw it with withdraw_question when resolved.",
                            properties: ["title": P(type: "string", description: "One line"), "body": P(type: "string", description: "Markdown"),
                                         "blocked_on_user": P(type: "string", description: "One line: what must be done before you can go on (omit for a plain result)"),
                                         "images": P(type: "array", description: "Absolute paths of screenshots (image files; a copy is kept, so they stay viewable after cleanup)", items: "string")],
                            required: ["title", "body"]),
                MCPToolInfo(name: "record_decision", description: "Write a decision and its reason to decisions.md.",
                            properties: ["decision": P(type: "string", description: "The decision"), "why": P(type: "string", description: "The reason")],
                            required: ["decision", "why"]),
                MCPToolInfo(name: "archive_decisions", description: "Move decisions that no longer hold from decisions.md to decisions-archive.md, unchanged and with their dates (superseded, obsolete, or now enforced by a check): every lead start reads decisions.md, not the archive. decisions.md keeps the rest in order and one line pointing to the archive; nothing is deleted. An entry that's unknown, or a name that fits several, refuses the call with nothing moved.",
                            properties: ["entries": P(type: "array", description: "The entries to move, each by its heading (without ##) or its start, e.g. its stamp \"2026-10-17 12:15\" (to the minute or the second)", items: "string"),
                                         "reason": P(type: "string", description: "Why they go, in one line (it heads this batch in the archive)")],
                            required: ["entries", "reason"]),
                MCPToolInfo(name: "redact_record", description: "Replace one line of your records (records_dir: progress.md, decisions.md, incidents.md or an archive) that a repository lint fails on (it names one of the user's other projects: PrivateNamesLint; or holds a credential's shape: SecretShapeLint) with corrected text. Only to clear a lint: records otherwise only grow, and the records commit refuses any other change to an existing line. The next records commit carries it, before the next merge, and its message names the redaction. When the user already fixed the line by hand, pass the corrected line as it is now: the commit then carries their fix.",
                            properties: ["file": P(type: "string", description: "The record: progress.md, decisions.md, incidents.md, decisions-archive.md or progress-archive.md"),
                                         "line": P(type: "string", description: "The line to replace: all of it, or a part no other line of that file has"),
                                         "text": P(type: "string", description: "The corrected line, whole (it must pass the lints)")],
                            required: ["file", "line", "text"]),
                MCPToolInfo(name: "move_records", description: "Once, before the records leave the project (records_dir outside it): copy the in-tree records (docs/lead by default), with their history, into a folder outside the project, committed in that folder's own git repository (git init on first use). Run again, it adds only what was written since; it changes nothing in the project: docs/lead and workflow.md stay until you change them at the cutover. Refused, nothing written, for a folder in this project or in another repository holding more than records, a symlink out of the home, or one not writable.",
                            properties: ["to": P(type: "string", description: "The folder outside the project: an absolute path or ~/…"),
                                         "from": P(type: "string", description: "The in-tree folder to move (default docs/lead)")],
                            required: ["to"]),
                MCPToolInfo(name: "record_incident", description: "Record an incident (something broke the user's work: a hang, a lost message, a reverted merge) in incidents.md, and plan a task that turns it into a check that runs before merge (a test, or a case in regression_command's corpus), so a merge that brings it back is refused. That task doesn't start by itself until update_task changes its contract, or auto_advance: true or start_worker sets it going.",
                            properties: ["what": P(type: "string", description: "What happened, in one line"),
                                         "evidence": P(type: "string", description: "How it showed: the transcript, log, commit or steps that reproduce it"),
                                         "task": P(type: "string", description: "The task it happened in or came from (its slug), if any")],
                            required: ["what", "evidence"]),
                MCPToolInfo(name: "sessions", description: "This project's window sessions, live or ended."),
                MCPToolInfo(name: "configure", description: "The project's workflow settings (workflow.md's front matter): without arguments, shows them with suggestions from the repository; with some, sets those (an empty string clears one) and keeps the rest of the file as it is.",
                            properties: ["test_command": P(type: "string", description: "The project's checks; merge runs it on each rebased branch and merges only when it passes"),
                                         "regression_command": P(type: "string", description: "The checks incidents became (e.g. a bench corpus run); merge runs it after test_command and merges only when it passes too"),
                                         "init_command": P(type: "string", description: "What a fresh worktree needs before work starts (install, build)"),
                                         "done_check_command": P(type: "string", description: "What a worker's done report runs first, in its worktree, holding a test and build slot: a failure refuses the report with its output, so the worker fixes it. off: nothing. Empty: test_command filtered to the lint tests and the suites of the files the branch changes, when the project has lint tests (Tests/*LintTests.swift); a task's own done_check comes first"),
                                         "done_check_min": P(type: "number", description: "Minutes that check may run; past it, or when it can't start, the report goes through, saying so (default 5)"),
                                         "base_branch": P(type: "string", description: "The branch workers start from and verified work is merged into (an existing local branch)"),
                                         "codex_verifier": P(type: "string", description: "fallback (default): audits use Codex while Claude is held at a usage limit; off: wait for Claude", options: ["fallback", "off"]),
                                         "remote": P(type: "string", description: "The git remote, by its name, that fetch_remote fetches the base branch from and merge_remote merges it in from (empty: origin)"),
                                         "verifier_model": P(type: "string", description: "The verifier's model (e.g. fable, opus). Empty: audits run on another model than the workers', at least as capable (fable; opus when the workers run fable)"),
                                         "security_audit_model": P(type: "string", description: "The model the important reviews run on: the audit of a branch that touches sensitive_paths or is flagged for security, whatever verifier_model says, where the review floor allows it (mythos, fable, opus, or a claude-… id; empty: mythos, the most capable). A guard rail: a change to it in the file that isn't configure's holds audits, merges and new workers"),
                                         "lead_model": P(type: "string", description: "The lead's own model, from its next start (empty: fable, the model best at deciding what to do and judging what comes back; Opus in its place while Fable is held back)"),
                                         "lead_advisor": P(type: "string", description: "The lead's advisor while it runs on Opus: fable (the default), opus, or none"),
                                         "worker_advisor": P(type: "string", description: "Every worker's advisor when its task sets none: none (the default), fable or opus. Mark hard tasks with add_task's advisor: fable instead of setting it for all"),
                                         "team_plugins": P(type: "string", description: "The user's Claude Code plugins that workers and verifiers load, comma-separated: plugin@marketplace, or a plugin's name alone (empty, the default: none). Every other plugin is off in their sessions only, from each one's next start; the lead and the user's own sessions keep theirs, and nothing in ~/.claude changes"),
                                         "max_workers": P(type: "integer", description: "How many workers may run at once (at least 1)"),
                                         "disk_warning_gb": P(type: "number", description: "Free space (GB) on the worktrees' volume below which you're told, once, what takes the space (default 10)"),
                                         "disk_floor_gb": P(type: "number", description: "Free space (GB) below which start_worker refuses (default 3)"),
                                         "disk_headroom_gb": P(type: "number", description: "Free space (GB) kept above scripts/test-under-load.sh's floor for the tasks in flight: below the two, start_worker and auto_advance hold new workers (default 6)"),
                                         "finished_folders_gb": P(type: "number", description: "What finished tasks' folders may hold (GB) before status warns (default 5)"),
                                         "archive_targets": P(type: "string", description: "Branches of this repository, beside the base, that count as where a kept task's work landed, comma-separated: a kept task whose every commit is in one, with nothing uncommitted, loses its folder with nothing archived"),
                                         "test_timeout_min": P(type: "number", description: "Minutes merge lets init_command and test_command run before it takes them as hung and stops them (default 45)"),
                                         "stall_min": P(type: "number", description: "Minutes merge and audits let init_command and test_command (and workers' vs-heavy runs) go with no new output and almost no CPU, the Mac under load_threshold, before they take them as hung and stop them (default 10; 0: only test_timeout_min)"),
                                         "task_budget_min": P(type: "integer", description: "A task's time budget when it sets none (add_task budget_min), in minutes of its worker's working time: at it the worker is told to stop and report over_budget, and you decide (default 120; 0: no budget)"),
                                         "heavy_slots": P(type: "integer", description: "How many builds and full test runs (vs-heavy's, merges', audits') may run at once across all projects on this Mac (empty: VibeSwitcher's Settings value, the cores ÷ 6 unset; raised while Boost mode is on)"),
                                         "audit_finders": P(type: "integer", description: "How many finders an audit runs: 1 (one verifier, the default), 2 or 3 (different focuses on one shared build and test run, and a vote keeps what most of them found; each counts against mac_max_sessions)"),
                                         "audit_nit_cap": P(type: "integer", description: "How many new Nit findings one audit's vote keeps (default 5)"),
                                         "merge_policy": P(type: "string", description: "How merges are handled, as the owner chose once: auto (work merges once its review passes: its audit, or for review none its worker's done report and the merge's test run; the user gets an update afterwards), ask_sensitive (a commit touching sensitive_paths waits for the user's approval of that exact commit), ask_all (every merge waits)",
                                                           options: LeadWorkflow.MergePolicy.allCases.map(\.rawValue)),
                                         "sensitive_paths": P(type: "string", description: "The globs ask_sensitive holds back, comma-separated, as in .gitignore (empty: Claude's settings and instructions, .github, .env files, entitlements, keys)"),
                                         "strict_paths": P(type: "string", description: "Globs, comma-separated, as in .gitignore (e.g. src/signing/**): on a branch touching one, every Important finding holds merge and auto_advance, an unconfirmed one too, until you dismiss_finding it, add_task(from_finding:) it, or a re-audit closes it (empty: none)"),
                                         "auto_advance": P(type: "boolean", description: "Whether VibeSwitcher moves finished work on by itself (default true): a task reported done is merged (review none) or audited, a clean audit merged, open Important findings sent back to its worker, a merged task cleaned up, and a planned task started once its after tasks are done; you get one report of what it did. false: you do each"),
                                         "merge_batching": P(type: "string", description: "Whether auto_advance tests the tasks ready to merge together (default off): their branches stacked on the base in order, one test run for the batch, the base fast-forwarded to the stack when it passes (each task's merge recorded on its own); a failure is rerun as ever, then split to find the task that breaks it, which goes back to its worker, and the rest merge. boost: only while Boost mode is on; always",
                                                              options: LeadWorkflow.MergeBatching.allCases.map(\.rawValue)),
                                         "risk_lines": P(type: "integer", description: "The risk check's size trigger: a review none task whose branch changes more lines than this (added and removed) is audited instead of merged when it reports done (default 400; 0: no size trigger)"),
                                         "risk_model": P(type: "boolean", description: "Whether the risk check also asks headless Claude, from the diff's stat, the contract and the base branch's REVIEW.md (no code), to raise a review none task to audit (default true); it only raises, and a timeout or error leaves the deterministic triggers' result"),
                                         "audit_sample_percent": P(type: "integer", description: "The share of review none tasks, in percent (0 to 100), that auto_advance audits anyway when their worker reports done (default 10; 0: off): a seeded random draw, recorded on the task, so the unaudited path's escape rate is known, not assumed zero"),
                                         "small_task_min": P(type: "integer", description: "A review audit task whose worker reports done on its first round with fewer minutes of counted work than this, touching no sensitive_paths or strict_paths, not flagged by the risk check, not Codex's and not filed with an audit_reason, merges as review none that round: its tests, the risk check and the audit sample are its checks (default 30; 0: off)"),
                                         "handover_idle_min": P(type: "integer", description: "You hand over to a fresh lead (a handover note, the board, decisions and your last turns) once you've been idle this many minutes with a context of at least handover_tokens, so your next wake doesn't carry or re-send the old context; never while your turn runs or a question to the user is under 10 minutes old (default 50, while your 1-hour prompt cache is warm; 0: off; else at least \(LeadRotation.minimumIdleMinutes))"),
                                         "handover_tokens": P(type: "integer", description: "The context, in tokens, from which an idle lead hands over (default 150000; 0: off; else at least \(LeadRotation.minimumTokens), above a fresh lead's start)"),
                                         "watch_app_logs": P(type: "boolean", description: "Whether you get VibeSwitcher's own health digests (default false; only for the project that builds VibeSwitcher): its freezes, crashes and error lines as it logs them, and a daily trend, each as a witness report to turn into tasks where it's a real bug")]),
                Self.leadPostTool,
            ]
        }
    }

    public func call(_ name: String, _ arguments: [String: Any]) -> MCPToolResult {
        let result = callTool(name, arguments)
        // The lead's next step after a task was left without a goal, or with none set on a busy project (`LeadGoals`).
        // And a task at work past its worst case (`LeadForecast.overdueLine`), once a task an estimate.
        guard role == .lead, !result.isError else { return result }
        let notices = [goalsNotice(after: name), overdueNotice()].compactMap { $0 }
        guard !notices.isEmpty else { return result }
        return MCPToolResult(text: result.text + "\n\n" + notices.joined(separator: "\n"), isError: result.isError)
    }

    private func callTool(_ name: String, _ arguments: [String: Any]) -> MCPToolResult {
        guard let role else { return fail(refusal ?? "This tool server has no role.") }
        guard tools.contains(where: { $0.name == name }) else { return fail("No tool \(name) for the \(role.rawValue).") }
        do {
            // Hold across authentication and the complete call: rotation never overlaps a merge or audit.
            let rotationGate: FileLock?
            if role == .lead && ["merge", "audit", "revert", "merge_remote"].contains(name) {
                guard let gate = FileLock.attempt(LeadRotation.gate(root), shared: true) else {
                    return fail("A scheduled lead rotation is starting; try again on the fresh lead.")
                }
                rotationGate = gate
            } else { rotationGate = nil }
            defer { rotationGate?.release() }
            let member = try authenticate()
            if role == .lead { introduceLead() }
            // Text bound for the lead's records passes the repository's lints that read them first (`RecordLint`).
            if RecordLint.recordingTools.contains(name), let refusal = RecordLint.refusal(tool: name, arguments: arguments, lints: recordLints()) {
                return fail(refusal)
            }
            switch name {
            case "status": return withGitNotice(MCPToolResult(text: status()))
            case "board": return try MCPToolResult(text: boardText(task: arguments["task"] as? String))
            case "add_task": return try addTask(arguments)
            case "dismiss_finding": return try dismissFinding(arguments)
            case "update_task": return try updateTask(arguments)
            case "add_goal": return try addGoal(arguments)
            case "update_goal": return try updateGoal(arguments)
            case "order_goals": return try orderGoals(arguments)
            case "split_goal": return try splitGoal(arguments)
            case "measure": return try measureGoal(arguments)
            case "set_project_goal": return try setProjectGoal(arguments)
            case "start_worker": return withGitNotice(try startWorker(try taskSlug(arguments), recover: arguments["recover"] as? Bool ?? false,
                                                                      overrideUsage: arguments["override_usage"] as? Bool ?? false))
            case "stop_worker": return try stopWorker(try taskSlug(arguments))
            case "message": return try message(try taskSlug(arguments), arguments)
            case "tell_lead": return try tellLead(arguments, by: member)
            case "read_session": return try readSession(try taskSlug(arguments), who: arguments["who"] as? String ?? "worker")
            case "audit":
                if arguments["retry_refused_models"] as? Bool == true {
                    auditEvidence.forgetChecks()
                    let forgotten = usageStore.clearUnavailable(now: usageClock())
                    try? store.appendProgress("Models refused at launch forgotten (\(forgotten)): audits may run on them again (audit's retry_refused_models).")
                }
                return try audit(try taskSlug(arguments), restart: arguments["restart"] as? Bool ?? false,
                                           overrideUsage: arguments["override_usage"] as? Bool ?? false,
                                           overrideSlots: arguments["override_heavy_slots"] as? Bool ?? false)
            case "merge":
                // A dry run: merge's rebase and test run, no fast-forward, and nothing committed (`dryRunMerge`).
                if try Self.flagArgument(arguments, "dry_run") == true {
                    guard (arguments["tasks"] as? [String] ?? []).isEmpty else {
                        throw Problem(text: "dry_run goes with task, one at a time, not tasks. Nothing was run.")
                    }
                    return withGitNotice(try dryRunMerge(try taskSlug(arguments), acceptStale: Self.staleReason(arguments)))
                }
                if let batch = arguments["tasks"] as? [String], !batch.isEmpty {
                    let merged = try mergeTool(batch: batch)
                    records.commitInventory(base: base)
                    return withGitNotice(merged)
                }
                let merged = try merge(try taskSlug(arguments), acceptStale: Self.staleReason(arguments))
                records.commitInventory(base: base)
                return withGitNotice(merged)
            case "revert":
                let reverted = try revert(try taskSlug(arguments), reason: arguments["reason"] as? String ?? "")
                records.commitInventory(base: base)
                return withGitNotice(reverted)
            case "fetch_remote": return withGitNotice(try fetchRemote())
            case "merge_remote":
                let merged = try mergeRemote()
                records.commitInventory(base: base)
                return withGitNotice(merged)
            case "push_remote": return withGitNotice(try pushRemote())
            case "cleanup": return withGitNotice(try cleanup(try taskSlug(arguments), force: arguments["force"] as? Bool ?? false,
                                                             reason: (arguments["reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                                                             target: (arguments["target"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)))
            case "restore_task": return withGitNotice(try restoreTask(try taskSlug(arguments)))
            case "accept_git_hooks": return try acceptGitHooks(arguments)
            case "ask_user": return try askUser(arguments)
            case "revise_question": return try reviseQuestion(arguments)
            case "withdraw_question": return try withdrawQuestion(arguments)
            case "ask_user_to_do": return try askUserToDo(arguments)
            case "questions": return MCPToolResult(text: questionsText())
            case "reply_user": return try replyUser(arguments)
            case "post_update": return try postUpdate(arguments)
            case "record_decision": return try recordDecision(arguments)
            case "archive_decisions": return try archiveDecisions(arguments)
            case "record_incident": return try recordIncident(arguments)
            case "redact_record": return try redactRecord(arguments)
            case "move_records": return try moveRecords(arguments)
            case "sessions": return MCPToolResult(text: sessionsText())
            case "configure": return try configure(arguments)
            case "report": return try reporting(arguments)
            case "ask_lead": return try askLead(arguments)
            case "progress": return try progress(arguments)
            case "answer_findings": return try answerFindings(arguments)
            case "split": return try split()
            case "take_part": return try takePart(arguments)
            case "post": return try post(arguments)
            case "wall": return try wall(arguments)
            case "submit_audit": return try submitAudit(arguments, by: member)
            default: return fail("No tool \(name).")
            }
        } catch let error as Problem {
            return fail(error.text)
        } catch {
            return fail("\(error)")
        }
    }

    /// `hold`: the kind of hold it is, when it refuses every merge before its tests (`checkMergeHolds`).
    struct Problem: Error { var text: String; var sealHeld = false; var hold: LeadPipeline.MergeHold? }

    /// `result`, and what the tool server's git doesn't run in this repository (`GitGuard.notice`) when there's any.
    private func withGitNotice(_ result: MCPToolResult) -> MCPToolResult {
        guard let notice = GitGuard.notice(root: root) else { return result }
        return MCPToolResult(text: result.text + "\n\n" + notice, isError: result.isError)
    }

    /// The repository's hooks, as they are now, for the tool server's git to run (`GitGuard.accept`); in the progress log.
    private func acceptGitHooks(_ arguments: [String: Any]) throws -> MCPToolResult {
        let named = (arguments["hooks"] as? [String])?.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } ?? []
        let accepted: String
        do { accepted = try GitGuard.accept(root: root, only: named.isEmpty ? nil : named) } catch let refused as GitGuard.Refused {
            throw Problem(text: refused.description)
        }
        try? store.appendProgress("Git hooks accepted: \(accepted)")
        return MCPToolResult(text: accepted)
    }

    private func fail(_ text: String) -> MCPToolResult { MCPToolResult(text: text, isError: true) }

    func taskSlug(_ arguments: [String: Any]) throws -> String {
        // A worker or verifier acts on its own task only, whatever it passes: its session's, by slug, not
        // whatever the board (which anyone can edit) says that slug is.
        if role != .lead {
            guard let taskID else { throw Problem(text: "Your task isn't on the board any more.") }
            let board = try store.read()
            if board.taskIndex(taskID) != nil { return taskID }
            // A team task's member: its grant is for <slug>--<name> (`LeadTeam.seat`).
            guard let seat = LeadTeam.seat(taskID, in: board) else { throw Problem(text: "Your task isn't on the board any more.") }
            return seat.task.slug
        }
        guard let wanted = arguments["task"] as? String, let task = try store.read().task(wanted) ?? store.archived().first(where: { $0.id == wanted || $0.slug == wanted }) else {
            throw Problem(text: "No such task on the board. Use status to see the tasks.")
        }
        return task.slug
    }

    func strings(_ value: Any?) -> [String] {
        if let list = value as? [String] { return list }
        if let text = value as? String { return text.isEmpty ? [] : [text] }
        return []
    }

    /// The names callers often give a tool's text under instead of the one it asks for (workers sent progress and
    /// report as `message` and lost it).
    static let textAliases = ["text", "message", "summary", "content", "note"]

    /// The text a tool takes as `key`, else under one of `textAliases`; a list is joined into lines. Without any,
    /// the refusal names `key` and what was passed instead.
    func text(_ arguments: [String: Any], _ key: String, missing: String) throws -> String {
        for name in [key] + Self.textAliases where arguments[name] != nil {
            let value = strings(arguments[name]).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { return value }
        }
        let others = arguments.keys.filter { !["task", "status", "clear_draft"].contains($0) }.sorted()
        throw Problem(text: "\(missing) Pass it as `\(key)`" + (others.isEmpty ? "." : " (this call had \(others.joined(separator: ", ")) and no \(key))."))
    }

    /// The states update_task sets (the rest come from the tools that do the work: start_worker, audit, merge).
    static let settableStates: [LeadTask.Status] = [.planned, .blocked, .failed, .kept, .folded, .abandoned]
    /// update_task's status that takes a record off the board (`removeTask`), not a state of a task.
    static let removedState = "removed"
    /// update_task's status that puts a task aside (2026-12-05): stored as blocked with a `LeadHold` (who, why, since),
    /// shown to the user as "On hold by the lead: <reason>", never as Blocked. Blocked keeps meaning it waits on something.
    static let heldState = "held"
    /// add_task's and update_task's review level.
    static var reviewProperty: MCPToolInfo.Property {
        MCPToolInfo.Property(type: "string", description: "Who checks it before merge: none (the default: its worker owns it through completion, and merge takes it on the worker's done report and its own full test run) or audit (a verifier's passing verdict: for security, irreversible operations or complex changes). A branch that touches sensitive_paths is audited whatever this says. An audit task done on its first round in under small_task_min minutes of work merges as review none unless you give audit_reason (security or irreversible).",
                             options: LeadTask.Review.allCases.map(\.rawValue))
    }
    static var auditReasonProperty: MCPToolInfo.Property {
        MCPToolInfo.Property(type: "string", description: "Why it's audit, when it's security or irreversible: its review is audit, and small_task_min never drops it to none however small it is. update_task: empty clears it (its review stays audit until you set none)",
                             options: LeadTask.AuditReason.allCases.map(\.rawValue))
    }
    /// add_task's and update_task's prerequisites.
    static var afterProperty: MCPToolInfo.Property {
        MCPToolInfo.Property(type: "array", description: "The tasks (their slugs) that must be done first: with auto_advance on, a planned task starts by itself once every one of them is done (none: as soon as a worker slot and the Mac have room). An empty list clears it",
                             items: "string")
    }
    /// add_task's and update_task's per-task opt-out of auto_advance.
    static var budgetProperty: MCPToolInfo.Property {
        MCPToolInfo.Property(type: "integer", description: "Its time budget, in minutes of its worker's working time (waiting on you or the user, and audits, don't count): at it the worker is told to stop and report over_budget. 0: none. Not given: workflow.md's task_budget_min. Changing it clears an over-budget state, and the next stop comes at the new budget")
    }

    /// add_task's and update_task's model for the task's worker.
    static var doneCheckProperty: MCPToolInfo.Property {
        MCPToolInfo.Property(type: "string", description: "The command its worker's done report runs first, in the worktree (a focused test run, say); a failure refuses the report with its output. off: none for this task. Not given: workflow.md's done_check_command, else the default (the lint tests and the changed files' suites). Empty (update_task): back to that")
    }

    static var modelProperty: MCPToolInfo.Property {
        MCPToolInfo.Property(type: "string", description: "The model its worker runs on, as claude --model takes it (sonnet for a mechanical task, say; fable, opus). Not given: the project's Claude command's, as for every task. Empty (update_task): back to that")
    }

    /// add_task's and update_task's advisor for the task's worker: fable marks it hard.
    static var advisorProperty: MCPToolInfo.Property {
        MCPToolInfo.Property(type: "string", description: "The advisor its Claude worker consults at decision points (before it commits to an approach, when an error recurs, before it declares done): fable marks the task hard (concurrency, root-cause debugging, many parts at once, architecture choices), which also gives it effort high and, with agent auto, Claude over Codex while Claude's usage allows; opus; or none (no advisor, whatever worker_advisor says). Not given: workflow.md's worker_advisor (none unless set). Dropped while Fable is held back, and for Codex. Empty (update_task): back to that",
                             options: LeadLaunch.advisorChoices)
    }

    /// add_task's and update_task's reasoning effort for the task's worker.
    static var effortProperty: MCPToolInfo.Property {
        MCPToolInfo.Property(type: "string", description: "Its worker's reasoning effort: Claude's --effort, Codex's model_reasoning_effort. Not given: high for a hard task (advisor fable), else the CLI's default. Empty (update_task): back to that",
                             options: LeadLaunch.effortLevels)
    }

    /// add_task's and update_task's agent for the task's worker.
    static var agentProperty: MCPToolInfo.Property {
        MCPToolInfo.Property(type: "string", description: "Who runs its worker: claude, codex or auto (not given: workflow.md's agent_default, claude unless set). Codex only for a bounded, mechanical task with a tight contract (it spreads usage to the Codex account when Claude's limits run low); its work is always audited (normally by Claude, by Codex as a quota fallback; review audit can't be lowered while it's Codex's), and Codex audits only as a fallback while Claude is held at a usage limit. auto: each start picks Codex when Claude's usage is tight (a limit at \(Int(UsageRouting.claudeTightPercent))% or more, or a weekly one more than \(Int(UsageRouting.claudeWeeklyAheadPoints)) points ahead of pace) and Codex has room, else Claude (unknown usage: Claude); a start that lands on Codex is audited by a Claude verifier (by Codex only as the quota fallback), and its model, Claude's, isn't passed to Codex. Pin design-heavy or security work to claude. From its next worker" + (LeadLaunch.codexWorkersUsable ? "" : ". " + LeadLaunch.codexUnusable + " start_worker refuses a codex task until then (an auto one starts on Claude)"),
                             options: LeadTask.WorkerAgent.allCases.map(\.rawValue))
    }

    /// The `agent` passed to add_task or update_task; nil when none was.
    private func agentArgument(_ arguments: [String: Any]) throws -> LeadTask.WorkerAgent? {
        guard let given = arguments["agent"], !(given is NSNull), !((given as? String)?.isEmpty ?? false) else { return nil }
        guard let text = given as? String, let agent = LeadTask.WorkerAgent(text: text) else {
            throw Problem(text: "agent is claude, codex or auto, not \(given). Nothing was changed.")
        }
        return agent
    }

    /// start_worker's and audit's way past the account's usage back-off.
    static var overrideUsageProperty: MCPToolInfo.Property {
        MCPToolInfo.Property(type: "boolean", description: "Start even though the account's usage is at \(Int(AccountUsage.threshold))% or more of a limit on its model (status shows it): only when the user wants the rest of that limit spent; a session that reaches the limit stops mid-task until it resets")
    }

    /// The `model` passed to add_task or update_task: nil when none was, "" to clear it. One word of letters, digits
    /// and `.-_[]:` (it goes on the worker's command line), at most 100 characters.
    private func modelArgument(_ arguments: [String: Any], key: String = "model") throws -> String? {
        guard let given = arguments["model"], !(given is NSNull) else { return nil }
        guard let text = (given as? String)?.trimmingCharacters(in: .whitespaces) else {
            throw Problem(text: "\(key) is a model's name as claude --model takes it (sonnet, opus, fable, claude-sonnet-5-5), not \(given). Nothing was changed.")
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_[]:"))
        guard text.count <= 100, text.unicodeScalars.allSatisfy({ $0.isASCII && allowed.contains($0) }) else {
            throw Problem(text: "\(key) is one word, a model's name as claude --model takes it (sonnet, opus, fable, claude-sonnet-5-5), not “\(Self.clip(text, 60))”. Nothing was changed.")
        }
        // Under a floor that keeps audits off the workers' model, a name it can't tell the model of (an alias such as
        // default or best, a custom id) would put a worker on a model the rule can't keep its audit off.
        if !text.isEmpty, workflow.floor?.verifierDifferent == true, !WorkerLaunch.namesOne(text) {
            throw Problem(text: "\(key) \(Self.clip(text, 60)) doesn't say which model it is, and the review floor keeps audits off the workers' model: name a model: fable, opus, sonnet, haiku or mythos, or its claude-… id. Nothing was changed.")
        }
        return text
    }

    /// The `advisor` passed to add_task or update_task (or an advisor key to configure): fable, opus or none; nil when none
    /// was given, "" to clear it (update_task: back to worker_advisor).
    private func advisorArgument(_ arguments: [String: Any], key: String = "advisor") throws -> String? {
        guard let given = arguments[key], !(given is NSNull) else { return nil }
        let text = (given as? String)?.trimmingCharacters(in: .whitespaces).lowercased()
        guard let text, text.isEmpty || LeadLaunch.advisorChoices.contains(text) else {
            throw Problem(text: "\(key) is \(LeadLaunch.advisorChoices.joined(separator: ", ")), not \(given). Nothing was changed.")
        }
        return text
    }

    /// The `effort` passed to add_task or update_task: low, medium, high or xhigh; nil when none was given, "" to clear it.
    private func effortArgument(_ arguments: [String: Any]) throws -> String? {
        guard let given = arguments["effort"], !(given is NSNull) else { return nil }
        let text = (given as? String)?.trimmingCharacters(in: .whitespaces).lowercased()
        guard let text, text.isEmpty || LeadLaunch.effortLevels.contains(text) else {
            throw Problem(text: "effort is \(LeadLaunch.effortLevels.joined(separator: ", ")), not \(given). Nothing was changed.")
        }
        return text
    }

    /// The `done_check` passed to add_task or update_task: nil when none was, "" to clear it. One line.
    private func doneCheckArgument(_ arguments: [String: Any]) throws -> String? {
        guard let given = arguments["done_check"], !(given is NSNull) else { return nil }
        guard let text = (given as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.contains(where: \.isNewline) else {
            throw Problem(text: "done_check is one line, a shell command (or off), not \(given). Nothing was changed.")
        }
        return text
    }

    /// The `budget_min` passed to add_task or update_task; nil when none was.
    private func budgetArgument(_ arguments: [String: Any]) throws -> Int? {
        guard let given = arguments["budget_min"], !(given is NSNull), !((given as? String)?.isEmpty ?? false) else { return nil }
        let number = (given as? NSNumber)?.doubleValue ?? (given as? String).flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard let number, number >= 0, number == number.rounded() else {
            throw Problem(text: "budget_min is a whole number of minutes, 0 (no budget) or more, not \(given). Nothing was changed.")
        }
        return Int(number)
    }

    /// submit_audit's `contract_version`: a whole number, 1 or more; nil when none was given.
    static func contractVersionArgument(_ given: Any?) throws -> Int? {
        guard let given, !(given is NSNull), !((given as? String)?.isEmpty ?? false) else { return nil }
        let number = (given as? NSNumber)?.doubleValue ?? (given as? String).flatMap { Double($0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "vV"))) }
        guard let number, number >= 1, number == number.rounded(), number < 1_000_000 else {
            throw Problem(text: "contract_version is the version of the contract you judged, a whole number (your brief's, or the newest the lead sent), not \(given). Nothing was recorded; call submit_audit again.")
        }
        return Int(number)
    }

    static var originProperty: MCPToolInfo.Property {
        MCPToolInfo.Property(type: "string", description: "Where the work came from, for the scorecard (bugs the user found vs bugs the system found): "
                             + "user_report (the user reported it: a bug or problem they hit), incident, log_watcher, flake, audit (the system found it), "
                             + "lead (your own plan) or other. from_finding: audit unless you say otherwise.",
                             options: LeadTask.Origin.allCases.map(\.rawValue))
    }

    /// The `origin` passed to add_task; nil when none was. Anything not an `Origin` is refused.
    static func originArgument(_ arguments: [String: Any]) throws -> LeadTask.Origin? {
        guard let given = arguments["origin"], !(given is NSNull), !((given as? String)?.isEmpty ?? false) else { return nil }
        guard let text = given as? String, let origin = LeadTask.Origin(text: text) else {
            throw Problem(text: "origin is one of " + LeadTask.Origin.allCases.map(\.rawValue).joined(separator: ", ") + ", not \(given). Nothing was added.")
        }
        return origin
    }

    static var autoAdvanceProperty: MCPToolInfo.Property {
        MCPToolInfo.Property(type: "boolean", description: "false: VibeSwitcher moves nothing on this task by itself (no automatic start, audit, merge, send-back or cleanup), whatever workflow.md's auto_advance says; true (the default) clears that")
    }

    /// The states the lead settles a task in: finished, never counted as failed; nothing starts, audits or merges on it.
    static let settledStates: [LeadTask.Status] = [.folded, .abandoned, .reverted]

    // MARK: Lead

    private func addTask(_ arguments: [String: Any]) throws -> MCPToolResult {
        // A finding made a task: its contract comes from the finding; what the lead passes replaces that part.
        var origin: (slug: String, finding: LeadFinding)?
        if let reference = (arguments["from_finding"] as? String)?.trimmingCharacters(in: .whitespaces), !reference.isEmpty {
            origin = try finding(reference)
            // A Nit never becomes a task (the working policy, 2026-10-21: four picker-card tasks chained from Nits).
            if let origin, origin.finding.severity == .nit {
                throw Problem(text: "Not added: \(origin.slug):\(origin.finding.id) is a Nit, and a Nit never becomes a task: it stays recorded on "
                              + "\(origin.slug), and a worker fixes it only while it's in that code anyway. If it really breaks something, "
                              + "it isn't a Nit: plan that problem as a task of its own with add_task, saying what goes wrong.")
            }
        }
        let given = { (key: String) in (arguments[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        guard let title = given("title") ?? origin.map({ Self.findingTitle($0.finding) }), let goal = given("goal") ?? origin.map({ Self.findingGoal($0.finding) }) else {
            throw Problem(text: "A task needs a title and a goal (or from_finding, which gives them).")
        }
        let contract = LeadContract(goal: goal,
                                    acceptance: arguments["acceptance"] != nil ? strings(arguments["acceptance"]) : origin.map { [Self.findingCheck($0.finding)] } ?? [],
                                    boundaries: arguments["boundaries"] != nil ? strings(arguments["boundaries"]) : origin.map { ["\($0.finding.file) and its tests"] } ?? [],
                                    context: given("context") ?? origin.map { Self.findingContext($0.finding, of: $0.slug) } ?? "")
        guard !contract.acceptance.isEmpty else { throw Problem(text: "Give at least one acceptance check: something that can be run or seen.") }
        let givenReview = try reviewArgument(arguments)
        let auto = try autoArgument(arguments)
        let budget = try budgetArgument(arguments)
        let model = try modelArgument(arguments).flatMap { $0.isEmpty ? nil : $0 }
        let advisor = try advisorArgument(arguments).flatMap { $0.isEmpty ? nil : $0 }
        let effort = try effortArgument(arguments).flatMap { $0.isEmpty ? nil : $0 }
        let doneCheck = try doneCheckArgument(arguments).flatMap { $0.isEmpty ? nil : $0 }
        // Not given: workflow.md's agent_default (claude or auto, never codex).
        let agent = try agentArgument(arguments) ?? workflow.agentDefault
        // A Codex task is always audited (by a Claude verifier; by Codex only as the usage-limit fallback): review none isn't taken for it.
        if agent == .codex, givenReview == LeadTask.Review.none {
            throw Problem(text: "Not added: a Codex task is always audited (by a Claude verifier; by Codex only while Claude is at its usage limit), so its review can't be none. Leave review out (it's audit) or run it on Claude.")
        }
        let auditReason = try Self.auditReasonArgument(arguments, review: givenReview) ?? nil
        let review: LeadTask.Review? = agent == .codex || auditReason != nil ? .audit : givenReview
        let taskOrigin = try Self.originArgument(arguments) ?? (origin != nil ? .audit : nil)
        let parts = try Self.teamArgument(arguments)
        let goals = GoalStore(board: store).load()
        let task = try store.update { board -> LeadTask in
            let goalID = try goalArgument(arguments, on: goals)
            var task = LeadTask(slug: Slug.make(title, taken: store.takenSlugs(board)), title: title, contract: contract)
            task.goalID = goalID ?? nil
            if let estimate = try Self.estimateArgument(arguments, by: .lead) { task.add(estimate) }
            task.review = review
            task.auditReason = auditReason
            task.origin = taskOrigin?.rawValue
            if arguments["after"] != nil { task.after = try Self.afterList(strings(arguments["after"]), on: store.withArchive(board), for: task.slug) }
            task.autoAdvance = auto == false ? false : nil
            task.budgetMin = budget
            task.model = model
            task.advisor = advisor
            task.effort = effort
            task.doneCheck = doneCheck
            task.agent = agent == .claude ? nil : agent
            if let parts, !parts.isEmpty { _ = try LeadTeam.set(parts, on: &task, root: root) }
            board.tasks.append(task)
            return task
        }
        // Seal task-specific done_check in the vault so a worker editing board.json cannot inject a command into doneCheck().
        if let doneCheck { try? vault.setGuardedSettings(["done_check:\(task.slug)": LeadVault.hash(doneCheck)], root: root) }
        // What small_task_min judges it by, where a worker can't write it: filed where audit_reason could be given.
        noteSmallTask(task.slug, LeadVault.SmallTaskNote(auditReason: auditReason?.rawValue, reviewOffered: true, codex: agent == .codex ? true : nil))
        try? store.appendProgress("Planned \(task.slug): \(title)" + (review == .audit ? " (review audit\(auditReason.map { ", for \($0.rawValue)" } ?? ""))" : ""))
        let recorded = review.map { recordReview($0, slug: task.slug) } ?? ""
        var closed = ""
        // An unconfirmed one strict_paths holds is closed too: making it a task is the lead's ruling on it.
        let held = origin.map { origin in
            origin.finding.status == .unconfirmed && hold(origin.slug, vault.audits(root: root, task: origin.slug)).held.contains { $0.id == origin.finding.id }
        } ?? false
        if let origin, origin.finding.isOpen || held {
            // It's the new task's now: closed on the one it came from, so it neither holds that one's merge back nor
            // comes up in its re-audits.
            do {
                let ledger = try vault.dismissFinding(root: root, task: origin.slug, id: origin.finding.id, reason: "moved to task \(task.slug)", followUp: task.slug)
                mirror(ledger, on: origin.slug)
                closed = " \(origin.slug):\(origin.finding.id) is closed on \(origin.slug) as moved to it."
                    + closeReaudit(origin.slug, ledger, reason: "\(origin.finding.id) moved to task \(task.slug)")
                if let why = backToReview(origin.slug, ledger) { closed += " No Important finding is open on \(origin.slug) now and \(why): it's back in review; merge(\(origin.slug)) when you're ready." }
            } catch {
                closed = " \(origin.slug):\(origin.finding.id) couldn't be closed on \(origin.slug) (\(error)): dismiss_finding it."
            }
        }
        let runsOn = (agent == .codex ? " Its worker is Codex (a Claude verifier audits it before merge; Codex does only while Claude is at its usage limit)." : "")
            + (agent == .auto ? " Its agent is auto: " + Self.autoNote + " Now: \(workerRoute(for: task, sessions: nil).why)." : "")
            + (model.map { " Its worker runs on \($0)" + (agent == .auto ? " when it's Claude." : ".") } ?? "")
            + (task.hard ? " It's marked hard (advisor fable): its Claude worker consults Fable, at effort \(task.effort ?? LeadLaunch.hardEffort)"
                + (agent == .auto ? ", and auto prefers Claude while Claude's usage allows." : ".")
                : (advisor.map { " Its worker's advisor: \($0)." } ?? "") + (effort.map { " Its worker's effort: \($0)." } ?? ""))
        let goalNote = task.goalID.map { " Its goal: \($0)." } ?? ""
        return MCPToolResult(text: "Added task \(task.slug) (\(title)), review \(task.reviewLevel.rawValue).\(goalNote)\(runsOn)\(closed)\(recorded) " + startHint(task))
    }

    /// The review level passed as `review`; nil when none was passed. Anything but none or audit is refused.
    private func reviewArgument(_ arguments: [String: Any]) throws -> LeadTask.Review? {
        guard let given = arguments["review"], !((given as? String)?.isEmpty ?? false) else { return nil }
        guard let text = given as? String, let review = LeadTask.Review(text: text) else {
            throw Problem(text: "review is none or audit, not \(given). Nothing was changed.")
        }
        return review
    }

    /// The `audit_reason` passed to add_task or update_task: nil when none was, .some(nil) when it was cleared (empty).
    /// With review none it's refused: a reason to audit is audit.
    static func auditReasonArgument(_ arguments: [String: Any], review: LeadTask.Review?) throws -> LeadTask.AuditReason?? {
        guard let given = arguments["audit_reason"], !(given is NSNull) else { return nil }
        if (given as? String)?.trimmingCharacters(in: .whitespaces).isEmpty == true { return .some(nil) }
        guard let text = given as? String, let reason = LeadTask.AuditReason(text: text) else {
            throw Problem(text: "audit_reason is " + LeadTask.AuditReason.allCases.map(\.rawValue).joined(separator: " or ") + " (empty clears it), not \(given). Nothing was changed.")
        }
        if review == LeadTask.Review.none {
            throw Problem(text: "audit_reason \(reason.rawValue) keeps the task audited, so its review can't be none. Nothing was changed.")
        }
        return .some(reason)
    }

    /// The `auto_advance` passed to add_task or update_task; nil when none was.
    private func autoArgument(_ arguments: [String: Any]) throws -> Bool? {
        guard let given = arguments["auto_advance"], !(given is NSNull), !((given as? String)?.isEmpty ?? false) else { return nil }
        if let flag = given as? Bool { return flag }
        guard let text = given as? String, let flag = LeadWorkflow.flag(text) else {
            throw Problem(text: "auto_advance is true or false, not \(given). Nothing was changed.")
        }
        return flag
    }

    /// `after` as the board has it: each a task on it (by slug or id), never `slug` itself nor one that waits on
    /// `slug` already (a loop would never start); duplicates dropped. Empty clears it (nil).
    static func afterList(_ given: [String], on board: LeadBoard, for slug: String) throws -> [String]? {
        var list: [String] = []
        for name in given.map({ $0.trimmingCharacters(in: .whitespaces) }) where !name.isEmpty {
            guard let task = board.task(name) else { throw BoardError(text: "after names \(name), which isn't a task on the board. Nothing was changed.") }
            guard task.slug != slug else { throw BoardError(text: "\(slug) can't come after itself. Nothing was changed.") }
            if !list.contains(task.slug) { list.append(task.slug) }
        }
        // A loop: one of them waits, through its own after, on this one.
        var seen: Set<String> = [], queue = list
        while let next = queue.popLast() {
            guard seen.insert(next).inserted else { continue }
            let waits = board.task(next)?.after ?? []
            if waits.contains(slug) { throw BoardError(text: "\(next) already comes after \(slug), so \(slug) can't come after it: neither would start. Nothing was changed.") }
            queue += waits
        }
        return list.isEmpty ? nil : list
    }

    /// What add_task's reply says about starting the task: by itself (auto_advance) or with start_worker.
    private func startHint(_ task: LeadTask) -> String {
        let after = (task.after ?? []).joined(separator: ", ")
        guard workflow.autoAdvance, task.autoAdvance != false else {
            return after.isEmpty ? "Start it with start_worker when it doesn't depend on unfinished work."
                : "Start it with start_worker once \(after) \((task.after ?? []).count == 1 ? "is" : "are") done."
        }
        return (after.isEmpty ? "auto_advance is on: it starts by itself, in board order, as soon as a worker slot and the Mac have room"
            : "auto_advance is on: it starts by itself once \(after) \((task.after ?? []).count == 1 ? "is" : "are") done and a worker slot and the Mac have room")
            + " (to hold it, update_task(\(task.slug), status: blocked), or auto_advance: false for this task)."
    }

    /// Records the task's review level in the vault, which merge goes by (the board's copy can't lower it). Empty
    /// when it was recorded; else what that means, for the lead.
    private func recordReview(_ review: LeadTask.Review, slug: String) -> String {
        do { try vault.setReview(review, root: root, task: slug) } catch {
            return review == .audit
                ? " Its review level couldn't be recorded in the vault (\(error)); the board's audit still holds its merge to a passing audit."
                : " Its review level couldn't be recorded in the vault (\(error)): if the vault had audit for \(slug), merge still asks for an audit."
        }
        return ""
    }

    /// A finding as the lead names it: <task>:<id> (also <task>/<id> or <task>#<id>), as the vault has it.
    private func finding(_ reference: String) throws -> (slug: String, finding: LeadFinding) {
        guard let cut = reference.lastIndex(where: { ":/#".contains($0) }) else {
            throw Problem(text: "Name the finding as <task>:<id> (e.g. add-b:F2), as status and board show it.")
        }
        let wanted = String(reference[..<cut]).trimmingCharacters(in: .whitespaces), id = String(reference[reference.index(after: cut)...])
        guard let slug = store.loadAll().task(wanted)?.slug else { throw Problem(text: "No task \(wanted) on the board.") }
        guard let finding = vault.audits(root: root, task: slug)?.finding(id) else { throw Problem(text: "\(slug) has no finding \(id).") }
        return (slug, finding)
    }

    static func findingTitle(_ finding: LeadFinding) -> String {
        "Fix \((finding.file as NSString).lastPathComponent):\(finding.line): \(clip(finding.evidence, 50))"
    }

    static func findingGoal(_ finding: LeadFinding) -> String {
        "What the \(finding.severity.rawValue) finding at \(finding.place) shows is no longer true: \(finding.evidence)"
    }

    static func findingCheck(_ finding: LeadFinding) -> String {
        "The finding at \(finding.place) no longer holds: what showed it (\(clip(finding.evidence, 160))) now shows it fixed, with a test that would have caught it"
    }

    static func findingContext(_ finding: LeadFinding, of slug: String) -> String {
        "From the audit of \(slug) (round \(finding.raised)): \(finding.label). \(finding.evidence)"
    }

    private func dismissFinding(_ arguments: [String: Any]) throws -> MCPToolResult {
        let slug = try taskSlug(arguments)
        var id = (arguments["id"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        if let cut = id.lastIndex(where: { ":/#".contains($0) }) { id = String(id[id.index(after: cut)...]) }
        let reason = try text(arguments, "reason", missing: "Say why it's dismissed.")
        guard !id.isEmpty else { throw Problem(text: "Which finding? Pass its id (F2).") }
        // Unreadable findings are held to the Important bar: not knowing the severity must not lift the requirement.
        // An unknown or closed finding goes on to the vault, which says so.
        let recorded = vault.audits(root: root, task: slug)
        let finding = recorded?.finding(id)
        if recorded == nil || (finding?.severity == .important && finding?.isLive == true), !Self.citesEvidence(reason) {
            let what = finding.map { "\($0.label) is Important" } ?? "\(slug)'s findings couldn't be read and \(id) may be Important"
            throw Problem(text: "Not dismissed: \(what), so the reason must cite something that can be checked: "
                + "a file and line (path/File.swift:123), a decision's timestamp as decisions.md has it (2026-11-07 20:08:15), or the question id of the user's answer "
                + "(its full id, or question 1A2B3C4D). If the only evidence is your memory, record_decision first and cite it, or ask_user.")
        }
        let ledger: LeadAuditLedger?
        do { ledger = try vault.dismissFinding(root: root, task: slug, id: id, reason: reason) } catch { throw Problem(text: "\(error)") }
        mirror(ledger, on: slug)
        try? store.appendProgress("Dismissed \(slug):\(id): \(reason)")
        let hold = self.hold(slug, ledger)
        let left = hold.findings
        let mergeable = backToReview(slug, ledger).map { " No Important finding is open now and \($0): \(slug) is back in review; merge(\(slug)) when you're ready." } ?? ""
        return MCPToolResult(text: "Dismissed \(slug):\(id).\(left.isEmpty ? "" : " Still open and holding the merge back: \(left.map(\.label).joined(separator: ", "))\(hold.why.isEmpty ? "" : " (\(hold.why))").")\(mergeable)"
            + closeReaudit(slug, ledger, reason: "\(id) dismissed: \(reason)"))
    }

    /// A post-merge Claude re-audit whose verdict is in, closed once the lead has dismissed (or moved to a task) the
    /// Important findings of that verdict and none is left holding it: the lead's ruling on them, as dismissing one
    /// before a merge is. Never one without a Claude verdict (its verifier ended or never ran): that one is audited.
    /// " Its post-merge Claude re-audit is closed…" when it closed; "" when not.
    func closeReaudit(_ slug: String, _ ledger: LeadAuditLedger?, reason: String) -> String {
        guard let ledger, let task = store.load().task(slug), task.merged != nil, let followup = task.claudeReaudit, followup.pending,
              let evidence = followup.evidence, evidence.integrity == .clean, evidence.commit == ledger.commit,
              ledger.findings.contains(where: { $0.severity == .important && $0.status == .dismissed && $0.closedBy == "lead" && $0.closed == ledger.rounds }),
              hold(slug, ledger, head: followup.head).isEmpty else { return "" }
        try? store.update { board in
            guard let index = board.taskIndex(slug), board.tasks[index].claudeReaudit?.evidence == evidence else { return }
            board.tasks[index].claudeReaudit?.passed = true
            board.tasks[index].claudeReaudit?.closed = LeadToolset.clip(reason, 200)
        }
        guard store.load().task(slug)?.claudeReaudit?.pending == false else { return "" }
        try? store.appendProgress("Post-merge Claude re-audit of \(slug) closed by the lead: \(reason)")
        return " Its post-merge Claude re-audit is closed with it (no Important finding of it is open): \(slug)'s branch can be cleaned up now."
    }

    /// Whether a dismissal's reason names something that can be checked. The format only: it doesn't look the citation up.
    /// A file and line (a name with an extension or a folder, so `round:3` and a URL's port aren't one), a decision's
    /// `yyyy-MM-dd HH:mm[:ss]` as decisions.md heads it, or a question's id. The 8 characters the lead is shown need the
    /// word "question", since bare they'd pass for a commit.
    static func citesEvidence(_ reason: String) -> Bool {
        let fileAndLine = #"(?<![\w.\-/:~+@])[\w.\-~+@/]*(?:\.[A-Za-z][A-Za-z0-9]*|/[\w.\-~+@]+):[1-9]\d*(?!\w)"#
        let decision = #"(?<![\d-])\d{4}-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12]\d|3[01]) (?:[01]\d|2[0-3]):[0-5]\d(?::[0-5]\d)?(?!\d)"#
        let questionID = #"(?i)\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b"#
        let shortQuestionID = #"(?i)\bquestion(?:[\s_-]+id)?[\s:#=(]+[0-9a-f]{8}\b"#
        return [fileAndLine, decision, questionID, shortQuestionID].contains { reason.range(of: $0, options: .regularExpression) != nil }
    }

    /// What holds a task's merge back: its open Important findings, and on a branch that touches strict_paths, the
    /// Important ones its audit's vote left unconfirmed too, until the lead dismisses one (dismiss_finding), makes it a
    /// task (add_task from_finding) or a re-audit closes it.
    struct Hold: Equatable {
        var findings: [LeadFinding] = []
        /// The strict paths the branch touches, when an unconfirmed finding is among `findings`.
        var strict: [String] = []
        /// The branch's changes couldn't be read, so its unconfirmed Important findings are held all the same.
        var unread: String?

        var isEmpty: Bool { findings.isEmpty }
        /// The unconfirmed ones, held by strict_paths alone.
        var held: [LeadFinding] { findings.filter { $0.status == .unconfirmed } }

        /// Why the unconfirmed ones hold the merge ("" when none does): "F3 is unconfirmed by the finders' vote, and
        /// strict_paths holds it: the branch touches src/signing/key.swift".
        var why: String {
            let held = self.held
            guard !held.isEmpty else { return "" }
            let ids = held.map(\.id), one = held.count == 1
            let names = ids.count == 1 ? ids[0] : ids.dropLast().joined(separator: ", ") + " and " + ids[ids.count - 1]
            let touches = unread.map { "the branch's changed files couldn't be read (\($0)), so they're taken as touching it" }
                ?? "the branch touches " + LeadRisk.list(strict)
            return "\(names) \(one ? "is" : "are") unconfirmed by the finders' vote, and strict_paths holds \(one ? "it" : "them"): \(touches)"
        }

        /// The findings, named <task>:<id> with what each is, and why the unconfirmed ones hold it.
        func list(_ slug: String, clip: Int = 200) -> String {
            findings.map { "\(slug):" + LeadToolset.clip($0.line1, clip) }.joined(separator: "; ") + (why.isEmpty ? "" : " (\(why))")
        }
    }

    /// The `Hold` on `slug`'s merge, from its audits' ledger and its branch at `head` (its branch's tip when nil). The
    /// branch's files are read only when strict_paths is set and an unconfirmed Important finding is live.
    func hold(_ slug: String, _ ledger: LeadAuditLedger?, head: String? = nil) -> Hold {
        guard let ledger else { return Hold() }
        let workflow = self.workflow
        guard workflow.strictGlobs != nil, !ledger.unconfirmedImportant.isEmpty else { return Hold(findings: ledger.blocking) }
        let baseline = store.load().task(slug)?.claudeReaudit?.base ?? workflow.base
        let diff = Self.changedFiles("\(baseline)...\(head ?? Worktrees.branch(slug))", root: root)
        guard diff.ok else {
            let error = diff.error.trimmingCharacters(in: .whitespacesAndNewlines)
            return Hold(findings: ledger.holding(strict: true), unread: Self.clip(error.isEmpty ? "git diff failed" : error, 120))
        }
        let strict = workflow.strictTouched(diff.output.split(whereSeparator: \.isNewline).map(String.init))
        return strict.isEmpty ? Hold(findings: ledger.blocking) : Hold(findings: ledger.holding(strict: true), strict: strict)
    }

    /// A pass that only its open Important findings left failed goes back to review once the last one is closed,
    /// its setback gone: the verdict stands on the branch's head, so merge can go ahead. So does a complete audit whose
    /// tests passed once the lead has dismissed every Important finding that failed it (see `Verdict.dismissed`).
    /// Says why it went back (nil: it didn't).
    private func backToReview(_ slug: String, _ ledger: LeadAuditLedger?) -> String? {
        guard let ledger, let verdict = vault.verdict(root: root, task: slug), verdict.commit == ledger.commit,
              verdict.commit == branchHead(Worktrees.branch(slug)), hold(slug, ledger, head: verdict.commit).isEmpty else { return nil }
        let why: String
        if ledger.passed == true && verdict.passes {
            why = "its audit passed"
        } else if verdict.dismissed(in: ledger) != nil {
            why = "its audit was complete with its tests passing, with every Important finding that failed it dismissed"
        } else {
            return nil
        }
        let moved = (try? store.update { board -> Bool in
            guard let index = board.taskIndex(slug), board.tasks[index].status == .failed else { return false }
            board.tasks[index].status = .review
            board.tasks[index].setback = nil
            return true
        }) ?? false
        guard moved else { return nil }
        try? store.appendProgress("\(slug) back in review: no Important finding open, and \(why)")
        return why
    }

    /// Why dismissing findings doesn't let `verdict` merge, as the end of merge's refusal ("" for a passing one).
    static func notDismissable(_ verdict: LeadVault.Verdict) -> String {
        guard !verdict.passes else { return "" }
        if verdict.completion != .complete { return " (this one is \(verdict.completion.rawValue), which dismissing findings doesn't change)" }
        switch verdict.tests {
        case .failed?: return " (this one's tests failed, which dismissing findings doesn't change)"
        case .notRun?, nil: return " (its verifier didn't say its tests passed, so dismissing findings doesn't make it pass)"
        case .passed?: return " (or a complete one whose tests passed with every Important finding that failed it dismissed: this one has none dismissed since that audit)"
        }
    }

    /// Shows the vault's findings and rounds for `slug` on the board.
    private func mirror(_ ledger: LeadAuditLedger?, on slug: String) {
        try? store.update { board in
            guard let index = board.taskIndex(slug) else { return }
            board.tasks[index].audits = ledger
        }
    }

    /// submit_audit's findings, as its schema tells the verifier.
    static let evidenceShape = "With done: one object per acceptance check of your contract, {check, how, result, screenshots}. check: "
        + "the check's number (1 for the first) or its text; how: the command you ran and what it printed, the test's name, or "
        + "what you looked at; result: what it showed (passed, the numbers, what you saw); screenshots: the paths of any "
        + "screenshots, optional. A task with no acceptance checks needs one entry, for its goal. Not needed with blocked."
    static let blindCheckShape = "With done: what your blind check (a fresh subagent given only the contract and the diff) found, "
        + "and for each item what you did: fixed (in which commit) or why not. \"Nothing blocking\" when it found nothing."

    static let introducedByShape = "With done on a bug fix: the commit that introduced the bug (its hash, from git blame or git log "
        + "on the lines you fixed), or \"unknown\" when you can't find it. Optional; the weekly scorecard counts bugs that got past review by it."

    static let findingsShape = "Each problem you found, one object each: {id, severity, file, line, evidence, failure_scenario, status, reason}. "
        + "severity: Important only for a concrete problem that blocks the merge (an acceptance check that fails, a bug, a weakened test), "
        + "and it needs failure_scenario: these inputs or this state give this wrong result or crash; an Important finding without one is "
        + "recorded as a Nit. Nit: everything else (worth fixing, never blocks). Pre-existing: already wrong before this branch; never fails "
        + "the task. file and line: where it is (path from the repository's root). "
        + "evidence: what you ran and what it gave, or what the code at file:line does. status: open; in a re-audit, each open finding you were given "
        + "by its id: fixed, open (still), or dismissed with a reason. id: leave it out for a new finding. rule: the id of the REVIEW.md rule it "
        + "comes from (R3), when one does. Empty or left out: you found nothing."

    /// submit_audit's `rules`, as its schema tells the verifier.
    static let rulesShape = "The ids of the REVIEW.md rules you applied (R1, R4): those whose trigger this diff matches, and those with "
        + "no narrower trigger. Leave it out when the project has no REVIEW.md or its rules have no ids"

    static let updateKeys: Set<String> = ["task", "title", "goal", "acceptance", "boundaries", "context", "append_context", "status", "reason", "into", "review", "audit_reason", "reroll",
                                          "after", "auto_advance", "budget_min", "model", "agent", "advisor", "effort", "done_check", "exception", "accept_verdict", "hold_audit", "team",
                                          "goal_id", "likely_min", "worst_min", "keep_folder", "overrun", "overrun_why"]

    private func updateTask(_ arguments: [String: Any]) throws -> MCPToolResult {
        let slug = try taskSlug(arguments)
        // Nothing passed is dropped unsaid: a name it doesn't take, or a state it doesn't set, is refused whole.
        let unknown = Set(arguments.keys).subtracting(Self.updateKeys)
        guard unknown.isEmpty else {
            throw Problem(text: "update_task doesn't take \(unknown.sorted().joined(separator: ", ")); it takes \(Self.updateKeys.sorted().joined(separator: ", ")). Nothing was changed.")
        }
        // Its folder's hold: a call of its own.
        if arguments["keep_folder"] != nil { return try keepFolder(slug, arguments) }
        // A task's goal: set (or cleared) first, on its own; alone, that is the whole call.
        var goalNote = ""
        if arguments["goal_id"] != nil {
            let goals = GoalStore(board: store).load()
            let goal = try store.update { board -> String? in
                guard let at = board.taskIndex(slug) else { throw Problem(text: "No task \(slug) on the board. Nothing was changed.") }
                let goal = try goalArgument(arguments, on: goals) ?? nil
                board.tasks[at].goalID = goal
                return goal
            }
            goalNote = goal.map { "\(slug)'s goal: \($0)." } ?? "\(slug) has no goal now."
            if Set(arguments.keys).subtracting(["task", "goal_id"]).isEmpty { return MCPToolResult(text: goalNote) }
        }
        // Why it runs past its worst case, the same way.
        if arguments["overrun"] != nil || arguments["overrun_why"] != nil {
            let named = (arguments["overrun"] as? String)?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
            guard let cause = LeadOverrun.Cause(rawValue: named) else {
                throw Problem(text: "overrun is one of \(LeadOverrun.Cause.allCases.map(\.rawValue).joined(separator: ", ")), with overrun_why. Nothing was changed.")
            }
            guard let why = try LeadGoals.text(arguments["overrun_why"], "overrun_why") else {
                throw Problem(text: "Say what is in the way (overrun_why), one line. Nothing was changed.")
            }
            try store.update { board in
                guard let at = board.taskIndex(slug) else { throw Problem(text: "No task \(slug) on the board. Nothing was changed.") }
                board.tasks[at].overrun = LeadOverrun(cause: cause, why: why)
            }
            let said = "\(slug) runs over: \(cause.rawValue), \(why)."
            goalNote = [goalNote, said].filter { !$0.isEmpty }.joined(separator: " ")
            if Set(arguments.keys).subtracting(["task", "goal_id", "overrun", "overrun_why"]).isEmpty { return MCPToolResult(text: goalNote) }
        }
        // The lead's estimate (sets or corrects the worker's), the same way.
        if let estimate = try Self.estimateArgument(arguments, by: .lead) {
            try store.update { board in
                guard let at = board.taskIndex(slug) else { throw Problem(text: "No task \(slug) on the board. Nothing was changed.") }
                board.tasks[at].add(estimate)
            }
            let said = "\(slug)'s estimate (yours): \(estimate.likelyMin) min likely, \(estimate.worstMin) at worst, from now."
            if Set(arguments.keys).subtracting(["task", "goal_id", "likely_min", "worst_min", "overrun", "overrun_why"]).isEmpty {
                return MCPToolResult(text: [goalNote, said].filter { !$0.isEmpty }.joined(separator: " "))
            }
        }
        var status: LeadTask.Status?
        let reason = (arguments["reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let reroll = arguments["reroll"] as? Bool ?? false
        if reroll {
            let others = ["status", "reason", "into"].filter { arguments[$0] != nil }
            guard others.isEmpty else {
                throw Problem(text: "reroll doesn't go with \(others.joined(separator: ", ")): it puts the task back to work itself. Nothing was changed.")
            }
            try checkRerollable(slug)
        }
        var held = false
        if let given = arguments["status"] as? String, !given.isEmpty {
            if given.lowercased() == Self.removedState { return try removeTask(slug, arguments, reason: reason) }
            held = given.lowercased() == Self.heldState
            guard let wanted = held ? .blocked : LeadTask.Status(rawValue: given.lowercased()), held || Self.settableStates.contains(wanted) else {
                throw Problem(text: "update_task sets the state to \((Self.settableStates.map(\.rawValue) + [Self.heldState, Self.removedState]).joined(separator: ", ")), not \(given). Nothing was changed.")
            }
            status = wanted
        }
        if held, reason.isEmpty {
            throw Problem(text: "Say why it's put aside (reason), in words the user reads: the page shows \"On hold by the lead: <reason>\". Nothing was changed.")
        }
        if status == .kept, reason.isEmpty {
            throw Problem(text: "Say what keeps it from merging (reason): a decision, the user's word. merge names it when it refuses. Nothing was changed.")
        }
        if status == .abandoned, reason.isEmpty {
            throw Problem(text: "Say why nothing will carry its work (reason): dropped, no longer wanted, the user's word. Nothing was changed.")
        }
        if status == .abandoned { try checkSettleable(slug, "abandon") }
        let into = (arguments["into"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if status == .folded {
            guard !into.isEmpty else {
                throw Problem(text: "Say which task carries its work (into: that task's slug). Nothing was changed.")
            }
            try checkSettleable(slug, "fold")
        } else if !into.isEmpty {
            throw Problem(text: "into goes with status folded (the task that carries this one's work). Nothing was changed.")
        }
        let givenReview = try reviewArgument(arguments)
        let auto = try autoArgument(arguments)
        let budget = try budgetArgument(arguments)
        let model = try modelArgument(arguments)
        let advisor = try advisorArgument(arguments)
        let effort = try effortArgument(arguments)
        let doneCheck = try doneCheckArgument(arguments)
        let agent = try agentArgument(arguments)
        let parts = try Self.teamArgument(arguments)
        let given = try Self.exceptionArgument(arguments["exception"])
        let acceptVerdict = try Self.flagArgument(arguments, "accept_verdict") ?? false
        let holdAudit = try Self.flagArgument(arguments, "hold_audit")
        if acceptVerdict, given == nil {
            throw Problem(text: "accept_verdict goes with exception (scope, reason, evidence): that's what it accepts. Nothing was changed.")
        }
        if given != nil {
            let others = ["status", "reason", "into", "reroll"].filter { arguments[$0] != nil }
            guard others.isEmpty else {
                throw Problem(text: "exception doesn't go with \(others.joined(separator: ", ")): record it in a call of its own. Nothing was changed.")
            }
            if holdAudit == true {
                throw Problem(text: "hold_audit: true holds an audit until an exception is in, and this call brings one: give one or the other. Nothing was changed.")
            }
        }
        // Sealed before the board's lock (the host may take a moment), and refused here when it can't be: an exception
        // nobody can tell is the lead's would be no exception.
        var exceptionNote: LeadNote?
        if var exception = given {
            if acceptVerdict { exception.settles = try settlement(of: slug, scope: exception.scope) }
            var note = leadNote(.context, exception.text, on: slug)
            guard note.seal != nil else {
                throw Problem(text: "Not recorded: the session host didn't seal the exception as yours, and an unsealed one counts for nothing. Nothing was changed.")
            }
            note.exception = exception
            exceptionNote = note
        }
        let branchAt = (given != nil || holdAudit != nil) ? branchHead(Worktrees.branch(slug)) : nil
        // Codex's work is always audited: review none isn't taken while its worker is Codex or once Codex worked on it.
        if givenReview == LeadTask.Review.none, let task = store.loadAll().task(slug),
           let why = (agent.map { changed -> LeadTask in var task = task; task.agent = changed; return task } ?? task).codexAudit {
            throw Problem(text: "Not changed: \(why) Its review stays audit. Nothing was changed.")
        }
        let auditReason = try Self.auditReasonArgument(arguments, review: givenReview)
        let review: LeadTask.Review? = agent == .codex || (auditReason ?? nil) != nil ? .audit : givenReview
        let defaultBudget = workflow.taskBudgetMinutes
        var budgetCleared = false
        let appended = (arguments["append_context"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let note = appended.isEmpty ? nil : leadNote(.context, appended, on: slug)
        // Folded or abandoned, it ends; kept unmerged, it gets one too (an experiment's arm: `LeadReceipt.Ending.kept`):
        // its receipt's tokens are read before the board's lock is taken.
        let ending: LeadReceipt.Ending? = status == .folded ? .folded : status == .abandoned ? .abandoned : status == .kept ? .kept : nil
        let usage = ending == nil ? nil : store.load().task(slug).map(receiptUsage)
        // Kept: its dry run is its merge-ready only when it tested the branch's head as it's kept (not an older commit).
        let keptAt = ending == .kept ? branchHead(Worktrees.branch(slug)) : nil
        var changed: [String] = []
        var contractVersion: Int?
        // The audit already started when this exception or hold arrived: as the board's lock has it.
        var started: LeadAuditOpening?
        try boardChange { board in
            // A task in the board's archive comes back to be changed (reopened, renamed).
            guard let index = store.restore(slug, into: &board) else { return }
            if let exceptionNote {
                guard ![.done, .reverted, .folded, .abandoned].contains(board.tasks[index].status) else {
                    throw BoardError(text: "\(slug) is \(board.tasks[index].status.rawValue): there's nothing left for an exception to cover. Nothing was changed.")
                }
                board.tasks[index].keep(exceptionNote)
                // It's in: an audit held for it can start.
                if board.tasks[index].auditHeld != nil {
                    board.tasks[index].auditHeld = nil
                    changed.append("audit no longer held")
                }
                let exception = exceptionNote.exception
                changed.append("exception recorded (accepting edits to \(exception?.accepts.joined(separator: ", ") ?? ""))")
                if exception?.settles != nil, board.tasks[index].status == .failed, board.tasks[index].setback?.stage == .review {
                    board.tasks[index].status = .review
                    board.tasks[index].setback = nil
                    changed.append("verdict settled: it goes on to merge with no new audit")
                }
            }
            if let holdAudit {
                board.tasks[index].auditHeld = holdAudit ? Date().timeIntervalSince1970 : nil
                changed.append(holdAudit ? "audit held" : "audit no longer held")
            }
            // Its audit has started on the branch as it is now, in the same lock as what was just kept.
            if exceptionNote != nil || holdAudit == true, let opening = board.tasks[index].auditOpening, opening.commit == branchAt { started = opening }
            if let status, board.tasks[index].status == .reverted {
                throw BoardError(text: "\(slug) was merged and reverted\(board.tasks[index].merged?.revertedBy.map { " (by \($0.prefix(8)))" } ?? ""); it stays reverted, not \(status.rawValue). To do its work again, add_task a new task. Nothing was changed.")
            }
            if let status, board.tasks[index].status == .done {
                throw BoardError(text: "\(slug) is merged already\(board.tasks[index].merged.map { " (at \($0.commit.prefix(8)))" } ?? ""); it stays done, not \(status.rawValue). Nothing was changed.")
            }
            if !reason.isEmpty, ![.kept, .abandoned, .blocked].contains(status ?? board.tasks[index].status) {
                throw BoardError(text: "reason goes with status held (why it's put aside), blocked (what it waits on), kept (what holds the task back) or abandoned (why nothing will carry it); \(slug) is none of them. Nothing was changed.")
            }
            var target: LeadTask?
            if status == .folded {
                guard let found = board.task(into) ?? store.withArchive(board).task(into) else {
                    throw BoardError(text: "No task \(into) on the board to fold \(slug) into. Nothing was changed.")
                }
                guard found.id != board.tasks[index].id else {
                    throw BoardError(text: "\(slug) can't be folded into itself: name the task that carries its work. Nothing was changed.")
                }
                // One step: a task folded into a folded one would point at a task that carries nothing.
                if found.status == .folded {
                    throw BoardError(text: "\(found.slug) is itself folded into \(found.foldedInto ?? "another task"); fold \(slug) into that one. Nothing was changed.")
                }
                if found.isAbandoned {
                    throw BoardError(text: "\(found.slug) is abandoned: it carries nothing. Fold \(slug) into the task that carries its work, or abandon it too. Nothing was changed.")
                }
                target = found
            }
            let contractBefore = board.tasks[index].contract
            if let title = arguments["title"] as? String { board.tasks[index].title = title; changed.append("title") }
            if let goal = arguments["goal"] as? String { board.tasks[index].contract.goal = goal; changed.append("goal") }
            if arguments["acceptance"] != nil { board.tasks[index].contract.acceptance = strings(arguments["acceptance"]); changed.append("acceptance") }
            if arguments["boundaries"] != nil { board.tasks[index].contract.boundaries = strings(arguments["boundaries"]); changed.append("boundaries") }
            if let context = arguments["context"] as? String { board.tasks[index].contract.context = context; changed.append("context (replaced)") }
            if let review { board.tasks[index].review = review; changed.append("review \(review.rawValue)") }
            // The lead lowering it to none drops its reason to audit too.
            if review == LeadTask.Review.none, board.tasks[index].auditReason != nil {
                board.tasks[index].auditReason = nil
                changed.append("audit_reason cleared")
            }
            if let auditReason {
                board.tasks[index].auditReason = auditReason
                changed.append(auditReason.map { "audit_reason \($0.rawValue)" } ?? "audit_reason cleared")
            }
            if arguments["after"] != nil {
                board.tasks[index].after = try Self.afterList(strings(arguments["after"]), on: store.withArchive(board), for: slug)
                changed.append(board.tasks[index].after.map { "after \($0.joined(separator: ", "))" } ?? "after cleared")
            }
            if let parts { changed.append(try LeadTeam.set(parts, on: &board.tasks[index], root: root)) }
            if let auto {
                board.tasks[index].autoAdvance = auto ? nil : false
                changed.append(auto ? "auto_advance on for it" : "auto_advance off for it (nothing moves on it by itself)")
            }
            if let budget {
                let before = board.tasks[index].budgetMin ?? defaultBudget
                board.tasks[index].budgetMin = budget
                // A new budget is a new stop: the over-budget state goes, and the worker is told again at the new one.
                if budget != before, let over = board.tasks[index].overBudget {
                    board.tasks[index].overBudget = nil
                    budgetCleared = true
                    changed.append("budget_min \(budget) (it was over its \(over.minutes) min budget, \(LeadBudget.text(board.tasks[index].worked ?? 0)) worked: "
                                   + (budget == 0 ? "no budget now" : "the next stop comes at \(budget) min") + ")")
                } else {
                    changed.append(budget == 0 ? "budget_min 0 (no budget)" : "budget_min \(budget)")
                }
            }
            if let agent, agent != board.tasks[index].workerAgent {
                let before = board.tasks[index].workerAgent
                board.tasks[index].agent = agent == .claude ? nil : agent
                changed.append(agent == .codex ? "agent codex (from its next worker; review audit, by a Claude verifier, or Codex at Claude's usage limit)"
                               : agent == .auto ? "agent auto (from its next worker: \(Self.autoNote))" : "agent claude (from its next worker)")
                // A model is one agent's (sonnet is Claude's, gpt-5.5 Codex's): the other's CLI would refuse it at its
                // first request. Cleared, unless this call gives one. An auto task's is Claude's.
                if model == nil, (before == .codex) != (agent == .codex), let old = board.tasks[index].model {
                    board.tasks[index].model = nil
                    changed.append("model \(old) cleared (it was for \(before == .codex ? "Codex" : "Claude"); give model with agent to set one for \(agent == .codex ? "Codex" : "Claude"))")
                }
            }
            if let doneCheck {
                board.tasks[index].doneCheck = doneCheck.isEmpty ? nil : doneCheck
                changed.append(doneCheck.isEmpty ? "done_check cleared (its done reports run the project's pre-done check)" : "done_check `\(doneCheck)`")
            }
            if let model {
                board.tasks[index].model = model.isEmpty ? nil : model
                changed.append(model.isEmpty ? "model cleared (its next worker runs on the project's Claude command's)" : "model \(model) (from its next worker)")
            }
            if let advisor {
                board.tasks[index].advisor = advisor.isEmpty ? nil : advisor
                changed.append(advisor.isEmpty ? "advisor cleared (worker_advisor from its next worker)"
                               : advisor == "fable" ? "advisor fable: marked hard (from its next worker)" : "advisor \(advisor) (from its next worker)")
            }
            if let effort {
                board.tasks[index].effort = effort.isEmpty ? nil : effort
                changed.append(effort.isEmpty ? "effort cleared (from its next worker)" : "effort \(effort) (from its next worker)")
            }
            if !appended.isEmpty {
                let context = board.tasks[index].contract.context.trimmingCharacters(in: .whitespacesAndNewlines)
                board.tasks[index].contract.context = context.isEmpty ? appended : context + "\n\n" + appended
                if let note { board.tasks[index].keep(note) }
                changed.append("context (added to)")
            }
            // A new contract is a new version (the same text given again isn't): a verifier at work hears of it below.
            if board.tasks[index].contract != contractBefore {
                board.tasks[index].contractVersion = board.tasks[index].contractRevision + 1
                contractVersion = board.tasks[index].contractVersion
                changed.append("contract now v\(board.tasks[index].contractRevision)")
                // The lead gave it a contract: record_incident's generic brief no longer holds it back.
                board.tasks[index].genericBrief = nil
            }
            // auto_advance: true says go, even on record_incident's generic brief (a changed contract ended the wait already).
            if auto == true, board.tasks[index].genericBrief == true {
                if board.tasks[index].waitsForContract { changed.append("it starts by itself on record_incident's generic brief") }
                board.tasks[index].genericBrief = nil
            }
            if let status {
                // Re-planned: its next worker's time counts from zero.
                if status == .planned, board.tasks[index].status != .planned {
                    board.tasks[index].worked = nil
                    board.tasks[index].workedAt = nil
                    LeadTeam.forgetWork(&board.tasks[index])
                    store.dropBudgetClock(board.tasks[index].id)
                    board.tasks[index].overBudget = nil
                }
                let before = board.tasks[index].status
                board.tasks[index].status = status
                board.tasks[index].keptBecause = status == .kept ? reason : nil
                // Held: put aside, by the lead, why in its words. Blocked: what it waits on is the reason (the page says the
                // lead hasn't said when there's none). Any other state holds nothing.
                board.tasks[index].hold = held ? LeadHold(why: reason) : nil
                if held { board.tasks[index].blocker = nil } else if status == .blocked, !reason.isEmpty { board.tasks[index].blocker = reason }
                board.tasks[index].abandonedBecause = status == .abandoned ? reason : nil
                board.tasks[index].foldedInto = target?.slug
                // Ended now (not when it was already folded or abandoned): its receipt, counted again over every round
                // of work if it ended before and was reopened. Open again: none (it's written when it ends).
                if let ending, let usage, board.tasks[index].status != before {
                    board.tasks[index].receipt = LeadReceipt(board.tasks[index], ending: ending, questions: board.questions, usage: usage)
                    // Kept: a dry run of an older commit than the branch's head isn't its merge-ready (nor its test count).
                    if ending == .kept, let run = board.tasks[index].dryRun, keptAt == nil || run.commit != keptAt {
                        board.tasks[index].receipt?.mergeReady = nil
                        board.tasks[index].receipt?.tests = nil
                    }
                } else if ending == nil {
                    board.tasks[index].receipt = nil
                }
                changed.append("state \(held ? Self.heldState : status.rawValue)" + (target.map { " into \($0.slug)" } ?? ""))
            } else if !reason.isEmpty, board.tasks[index].status == .abandoned {
                board.tasks[index].abandonedBecause = reason
                changed.append("why it's abandoned")
            } else if !reason.isEmpty, board.tasks[index].status == .blocked, let hold = board.tasks[index].hold {
                board.tasks[index].hold = LeadHold(by: hold.by, why: reason, since: hold.since)
                changed.append("why it's on hold")
            } else if !reason.isEmpty, board.tasks[index].status == .blocked {
                board.tasks[index].blocker = reason
                changed.append("what it waits on")
            } else if !reason.isEmpty {
                board.tasks[index].keptBecause = reason
                changed.append("why it's kept")
            }
        }
        if let doneCheck {
            try? vault.setGuardedSettings(["done_check:\(slug)": LeadVault.hash(doneCheck.isEmpty ? "" : doneCheck)], root: root)
        }
        if status == .kept { try? store.appendProgress("Kept \(slug) unmerged: \(reason)") }
        if held { try? store.appendProgress("Put \(slug) on hold: \(reason)") }
        if status == .abandoned { try? store.appendProgress("Abandoned \(slug): \(reason)") }
        if status == .folded, let target = store.load().task(slug)?.foldedInto {
            try? store.appendProgress("Folded \(slug) into \(target): that task carries its work")
        }
        // Planned again: re-planned, so its failed audit rounds count from here (its findings stay).
        if status == .planned, let ledger = vault.audits(root: root, task: slug), ledger.failedRounds > 0 {
            if let replanned = try? vault.replan(root: root, task: slug) { mirror(replanned, on: slug) }
        }
        // Its review set where audit_reason could be given (none drops the reason too), as the vault keeps it.
        if review != nil || auditReason != nil {
            let reason = auditReason.map { $0?.rawValue ?? "" } ?? (review == LeadTask.Review.none ? "" : nil)
            noteSmallTask(slug, LeadVault.SmallTaskNote(auditReason: reason, reviewOffered: true, codex: agent == .codex ? true : nil))
        }
        var recorded = ""
        if let review {
            try? store.appendProgress("Review of \(slug): \(review.rawValue)")
            recorded = recordReview(review, slug: slug)
            if review == .none, vault.current(.verifier, root: root, task: slug) != nil {
                recorded += " An audit was started on \(slug) already: its verdict decides its merge."
            }
        }
        if reroll {
            return MCPToolResult(text: (changed.isEmpty ? "" : "Updated \(slug): \(changed.joined(separator: ", ")).\(recorded) ") + (try rerollTask(slug)))
        }
        let goOn = budgetCleared && status == nil ? " If its worker stopped for the budget, message(\(slug), …) to tell it to go on." : ""
        var heldSaid = ""
        if let exceptionNote {
            let exception = exceptionNote.recordedException
            try? store.appendProgress("Exception on \(slug) by \(exceptionNote.by): edits to \(exception?.accepts.joined(separator: ", ") ?? "?") accepted. Reason: \(Self.clip(exception?.reason ?? "", 200))")
            if let settles = exception?.settles {
                try? store.appendProgress("\(exceptionNote.by) accepted the \(settles.integrity.rawValue) verdict on \(slug) at \(settles.commit.prefix(8)) "
                                          + "as an exception: it named only \(settles.files.joined(separator: ", ")), outside the boundaries. It goes on to merge with no new audit")
            }
            heldSaid = " " + (started.map { opening in
                "It isn't presented as covering the audit of \(slug) at \(opening.commit.prefix(8)) that started at \(LeadBoard.clock(opening.at)), before it was recorded: "
                    + "that audit's verifiers have the notes as they stood then. Its next audit's verifier sees it."
            } ?? "Its next audit's verifier sees it in the lead's notes.")
            if let opening = started, let settles = exception?.settles {
                heldSaid += " The verdict at \(settles.commit.prefix(8)) stands as what its verifier said; this is your acceptance on top of it (\(opening.commit.prefix(8))'s audit didn't weigh it)."
            }
        } else if holdAudit == true, let started {
            heldSaid = " The audit at \(started.commit.prefix(8)) had started already (\(LeadBoard.clock(started.at))): it runs on; the hold is for the next one."
        }
        // An audit under way judges the new version: its verifiers are sent what changed, at their next step. So is a
        // worker at work: its report answers to the new version.
        let heard = contractVersion == nil ? "" : [sendContractChange(slug), sendWorkerContractChange(slug)].compactMap { $0.map { " " + $0 } }.joined()
        return MCPToolResult(text: changed.isEmpty ? "Nothing to change on \(slug)." : "Updated \(slug): \(changed.joined(separator: ", ")).\(recorded)\(goOn)\(heard)\(heldSaid)")
    }

    // MARK: Exceptions

    /// update_task's `exception`: scope, reason and evidence, each required; nil when none was given.
    static func exceptionArgument(_ value: Any?) throws -> LeadException? {
        guard let value, !(value is NSNull) else { return nil }
        var parsed = value as? [String: Any]
        if parsed == nil, let text = value as? String, let data = text.data(using: .utf8) {
            parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        guard let object = parsed else {
            throw Problem(text: "exception is an object of scope, reason and evidence, not \(value). Nothing was changed.")
        }
        let unknown = Set(object.keys).subtracting(["scope", "reason", "evidence"])
        guard unknown.isEmpty else {
            throw Problem(text: "exception doesn't take \(unknown.sorted().joined(separator: ", ")); it takes scope, reason and evidence. Nothing was changed.")
        }
        let scope: [String]
        switch object["scope"] {
        case let one as String: scope = [one]
        case let many as [String]: scope = many
        case nil, is NSNull: scope = []
        default: throw Problem(text: "An exception's scope is files or a glob: a string, or a list of strings. Nothing was changed.")
        }
        let cleaned = scope.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let text = { (key: String) in (object[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        var missing: [String] = []
        if cleaned.isEmpty { missing.append("scope (files or a glob)") }
        if text("reason").isEmpty { missing.append("reason") }
        if text("evidence").isEmpty { missing.append("evidence") }
        guard missing.isEmpty else {
            throw Problem(text: "Not recorded: this exception is missing its \(missing.joined(separator: ", ")). An exception needs scope, reason and evidence, all three. Nothing was changed.")
        }
        for entry in cleaned {
            if let problem = Self.scopeProblem(entry) { throw Problem(text: "Not recorded: \(problem) Nothing was changed.") }
        }
        return LeadException(scope: cleaned.map { $0.hasPrefix("./") ? String($0.dropFirst(2)) : $0 }, reason: text("reason"), evidence: text("evidence"))
    }

    /// Why `entry` can't be an exception's scope (nil: it can). Unusual input is refused, not guessed at.
    static func scopeProblem(_ entry: String) -> String? {
        if entry.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) { return "a scope is one path or glob on a line, not \(entry.debugDescription)." }
        if entry.hasPrefix("/") || entry.hasPrefix("~") { return "a scope is relative to the repository's root, not \(entry)." }
        if entry.split(separator: "/", omittingEmptySubsequences: false).contains("..") { return "a scope stays inside the repository; \(entry) climbs out of it." }
        // A glob for every path accepts everything: that's no exception.
        let bare = entry.hasPrefix("./") ? String(entry.dropFirst(2)) : entry
        if LeadWorkflow.matches("zz-probe.x", glob: bare), LeadWorkflow.matches("qq-probe/zz-probe.x", glob: bare) {
            return "\(entry) matches every path in the repository; name the files or the folder it covers."
        }
        return nil
    }

    /// `accept_verdict` or `hold_audit`: true or false; nil when none was given.
    static func flagArgument(_ arguments: [String: Any], _ key: String) throws -> Bool? {
        guard let given = arguments[key], !(given is NSNull), !((given as? String)?.isEmpty ?? false) else { return nil }
        if let flag = given as? Bool { return flag }
        guard let text = given as? String, let flag = LeadWorkflow.flag(text) else {
            throw Problem(text: "\(key) is true or false, not \(given). Nothing was changed.")
        }
        return flag
    }

    /// A verdict held up only by edits outside the boundaries: the files, and those of them on sensitive paths.
    struct BoundaryConcern: Equatable {
        let files: [String]
        let sensitive: [String]
    }

    /// `verdict` as one the lead settles, not the worker: suspect, complete, its tests passed, no Important finding live
    /// (an unconfirmed one included) on its audit's ledger, and files outside the boundaries named by its verifier that
    /// are all among the branch's changes. Nil for any other verdict (one that names a file the branch didn't change, or
    /// a diff that can't be read, too), which is handled as ever.
    func boundaryConcern(_ slug: String, _ verdict: LeadVault.Verdict) -> BoundaryConcern? {
        guard verdict.integrity == .suspect, verdict.completion == .complete, verdict.tests == .passed,
              let files = verdict.outsideBoundaries, !files.isEmpty,
              let ledger = vault.audits(root: root, task: slug), ledger.commit == verdict.commit,
              !ledger.findings.contains(where: { $0.severity == .important && $0.isLive }) else { return nil }
        let workflow = self.workflow
        let diff = Self.changedFiles("\(workflow.base)...\(verdict.commit)", root: root)
        guard diff.ok else { return nil }
        let changed = Set(diff.output.split(whereSeparator: \.isNewline).map(String.init))
        guard files.allSatisfy(changed.contains) else { return nil }
        return BoundaryConcern(files: files.sorted(), sensitive: files.filter { path in workflow.sensitiveGlobs.contains { LeadWorkflow.matches(path, glob: $0) } }.sorted())
    }

    /// What accept_verdict settles, for an exception of `scope`; throws why it can't be settled so.
    private func settlement(of slug: String, scope: [String]) throws -> LeadException.Settled {
        let head = branchHead(Worktrees.branch(slug))
        guard let verdict = vault.verdict(root: root, task: slug), verdict.commit == head else {
            throw Problem(text: "Not accepted: \(slug) has no verdict on its branch's head to accept. Record the exception without accept_verdict, and its next audit's verifier sees it. Nothing was changed.")
        }
        guard let concern = boundaryConcern(slug, verdict) else {
            throw Problem(text: "Not accepted: \(slug)'s verdict at \(verdict.commit.prefix(8)) (\(verdict.completion.rawValue), \(verdict.integrity.rawValue)) isn't one accept_verdict settles: "
                          + "that's a suspect, complete verdict with its tests passing, no Important finding live, and its only concern files outside the boundaries that its verifier named. "
                          + "Handle this one as ever (message the worker, or re-plan). Nothing was changed.")
        }
        guard concern.sensitive.isEmpty else {
            throw Problem(text: "Not accepted: \(concern.sensitive.joined(separator: ", ")) is on a sensitive path, and an exception doesn't skip the audit of one. "
                          + "Record the exception without accept_verdict and audit(\(slug)) again, so its verifier weighs it; or send it back with message. Nothing was changed.")
        }
        let uncovered = concern.files.filter { file in !scope.contains { LeadWorkflow.matches(file, glob: $0) } }
        guard uncovered.isEmpty else {
            throw Problem(text: "Not accepted: the exception's scope doesn't cover \(uncovered.joined(separator: ", ")), which the verdict names. Widen the scope to name \(uncovered.count == 1 ? "it" : "them"), or send the work back with message. Nothing was changed.")
        }
        return LeadException.Settled(commit: verdict.commit, verifier: verdict.verifier, integrity: verdict.integrity,
                                     summary: Self.clip(verdict.summary, 300), files: concern.files)
    }

    /// The lead's sealed acceptance of `verdict` as an exception, when there is one and the verdict still stands that
    /// way: only for the very verdict it names (commit and verifier), only the files that verdict names, every one in the
    /// exception's scope, none sensitive. Nil else; a note that isn't the lead's (`leadNotes`) never gets here.
    func acceptedException(_ task: LeadTask, _ verdict: LeadVault.Verdict) -> LeadException? {
        guard let concern = boundaryConcern(task.slug, verdict), concern.sensitive.isEmpty else { return nil }
        return leadNotes(task).lead.reversed().lazy.compactMap(\.recordedException).first { exception in
            guard let settles = exception.settles, settles.commit == verdict.commit, settles.verifier == verdict.verifier,
                  settles.integrity == verdict.integrity, settles.files.sorted() == concern.files else { return false }
            return concern.files.allSatisfy { file in exception.scope.contains { LeadWorkflow.matches(file, glob: $0) } }
        }
    }

    /// The lead's report's closing for a verdict it settles (`BoundaryConcern`).
    static func settleText(_ concern: BoundaryConcern, of slug: String) -> String {
        let files = concern.files.joined(separator: ", ")
        var text = "This verdict's only concern is an edit outside the boundaries (\(files)), with no Important finding and its tests passing: it's yours to settle, and it doesn't go back to the worker by itself. "
        if concern.sensitive.isEmpty {
            text += "Accept it: update_task(\(slug), exception: {scope, reason, evidence}, accept_verdict: true) and it goes on to merge with no new audit. Or send it back with message."
        } else {
            text += "\(concern.sensitive.joined(separator: ", ")) is on a sensitive path, so accepting it doesn't skip the audit: record the exception (update_task(\(slug), exception: {…})) and audit(\(slug)) again, or send it back with message."
        }
        return text
    }

    /// Takes the audit's start: its hold checked and its notes read in one step under the board's lock, so an exception
    /// recorded before this is in the verifier's prompt and one recorded after is told it isn't (`LeadAuditOpening`). The
    /// board's task, with the notes as they are now: the caller may have loaded it minutes ago, before the audit's test run.
    private func openAudit(_ slug: String, head: String, not: String) throws -> LeadTask {
        var opened: LeadTask?
        var held = false
        try store.update { board in
            guard let index = board.taskIndex(slug) else { return }
            guard board.tasks[index].auditHeld == nil else { held = true; return }
            board.tasks[index].auditOpening = LeadAuditOpening(commit: head, notes: (board.tasks[index].notes ?? []).map(\.id))
            opened = board.tasks[index]
        }
        if held { throw Problem(text: Self.auditHeldRefusal(slug, not: not)) }
        guard let opened else { throw Problem(text: "No task \(slug).") }
        return opened
    }

    static func auditHeldRefusal(_ slug: String, not: String) -> String {
        "\(not): the lead held \(slug)'s audit (update_task hold_audit). It starts once an exception is recorded (update_task(\(slug), exception: {scope, reason, evidence})), or with hold_audit: false."
    }

    /// `text` added to `task`'s contract context as a paragraph of its own; a contract it changed is a new version, as
    /// update_task's are (`LeadTask.contractVersion`). The caller sends an audit under way what changed
    /// (`sendContractChange`) once the board is written.
    static func appendContext(_ text: String, to task: inout LeadTask) {
        let before = task.contract
        let context = task.contract.context.trimmingCharacters(in: .whitespacesAndNewlines)
        task.contract.context = context.isEmpty ? text : context + "\n\n" + text
        if task.contract != before { task.contractVersion = task.contractRevision + 1 }
    }

    /// A task may be re-rolled while it's still to land: not merged, kept, folded or abandoned, and no merge of it under way.
    private func checkRerollable(_ slug: String) throws {
        guard let task = store.load().task(slug) else { throw Problem(text: "No task \(slug).") }
        if [.done, .kept, .folded, .abandoned, .reverted].contains(task.status) {
            throw Problem(text: "\(slug) is \(Self.shownState(task)): there's nothing to re-roll\(task.status == .kept ? " (update_task(\(slug), status: planned) first, if it's wanted after all)" : ""). Nothing was changed.")
        }
        guard let lock = FileLock.attempt((store.folder as NSString).appendingPathComponent("run/merge-\(slug).lock")) else {
            throw Problem(text: "A merge of \(slug) is under way: re-roll it once its result is back. Nothing was changed.")
        }
        lock.release()
    }

    /// update_task(reroll: true): the task starts over from the base with what its audit rounds learned, instead of a
    /// third round of patching. Its sessions end; its branch is kept as archive/<slug>-<n> (and uncommitted changes
    /// to tracked files as a commit on archive/<slug>-<n>-uncommitted); its worktree and agent/<slug> go; its context
    /// gets the summary of the findings and the worker's answers (`LeadAuditLedger.rerollSummary`); its rounds count
    /// from zero, its findings stay for the fresh branch's first audit to check again; and a fresh worker starts.
    private func rerollTask(_ slug: String) throws -> String {
        guard let task = store.load().task(slug) else { throw Problem(text: "No task \(slug).") }
        let refused = "\(slug) wasn't re-rolled"
        let folder = (Worktrees.path(root: root, slug: slug) as NSString).standardizingPath
        // A team task's members too: their workers, and what runs in their worktrees.
        let folders = [folder] + (task.team ?? []).dropFirst().map { (Worktrees.path(root: root, slug: Worktrees.memberSlug(slug, member: $0.name)) as NSString).standardizingPath }
        let ours = Set([task.worker, task.verifier].compactMap { $0 } + (task.panel?.sessions ?? []) + (task.team ?? []).compactMap(\.worker))
        let sessions = try hostSessions(refused + "; nothing was changed").filter { session in
            session.live && (ours.contains(session.id) || folders.contains { Self.isTeamSession(session, in: $0) })
        }
        let endings = try endItself(try end(sessions, refused: refused), refused: refused)
        let failed = endings.filter { $0.failure != nil }
        guard failed.isEmpty else {
            throw Problem(text: "\(refused): \(failed.map(\.said).joined(separator: "; ")). Its branch and worktree stay while a session may still write there. If the host refuses, tell the user (they can end it in VibeSwitcher), then re-roll again.")
        }
        let number = (task.rerolls?.count ?? 0) + 1
        let head = branchHead(Worktrees.branch(slug))
        var archive: String?
        var kept: [String] = []
        if let head {
            var suffix = number
            while branchHead("archive/\(slug)-\(suffix)") != nil { suffix += 1 }
            let name = "archive/\(slug)-\(suffix)"
            let made = Git.run(["branch", name, head], in: root)
            guard made.ok else {
                throw Problem(text: "\(refused): its branch couldn't be kept as \(name) (\(made.error)), so nothing of it was removed. \(endings.isEmpty ? "" : "Its sessions were ended: \(endings.map(\.said).joined(separator: ", ")).")")
            }
            archive = name
            kept.append("its branch is kept as \(name) (at \(head.prefix(8)))")
            // `git stash create` makes a commit of the uncommitted changes to tracked files, touching no file and no ref.
            if Worktrees.isWorktree(root: root, slug: slug) {
                let stash = Git.run(["stash", "create", "uncommitted when \(slug) was re-rolled"], in: Worktrees.path(root: root, slug: slug))
                if stash.ok, !stash.output.isEmpty, Git.run(["branch", name + "-uncommitted", stash.output], in: root).ok {
                    kept.append("its uncommitted changes as \(name)-uncommitted")
                }
            }
        }
        // A team task's members' branches kept beside its own, then their worktrees and branches gone.
        if task.isTeam || !Worktrees.members(root: root, slug: slug).isEmpty {
            do { kept += try rerollMembers(task, archive: archive.flatMap { Int($0.dropFirst("archive/\(slug)-".count)) } ?? number) } catch let problem as Problem {
                throw Problem(text: "\(refused) all the way: \(problem.text). \(kept.isEmpty ? "" : "Kept: \(kept.joined(separator: ", ")). ")Tell the user.")
            }
        }
        let untracked = Worktrees.isWorktree(root: root, slug: slug) ? Worktrees.leftovers(root: root, slug: slug) : []
        _ = removeFolder((Worktrees.path(root: root, slug: slug) as NSString).appendingPathComponent(".build"))
        _ = removeFolder((store.folder as NSString).appendingPathComponent("audit/\(slug)"))
        if FileManager.default.fileExists(atPath: Worktrees.path(root: root, slug: slug)) || head != nil {
            do { try Worktrees.remove(root: root, slug: slug, force: true) } catch {
                throw Problem(text: "\(refused) all the way: \(kept.joined(separator: ", ")), but its worktree or \(Worktrees.branch(slug)) couldn't be removed (\(error)). Tell the user; start_worker would continue on the old branch.")
            }
        }
        let ledger = vault.audits(root: root, task: slug)
        let replanned = ledger == nil ? nil : (try? vault.replan(root: root, task: slug)) ?? nil
        try? vault.clearVerdict(root: root, task: slug)
        let summary = (ledger ?? LeadAuditLedger()).rerollSummary(answers: task.answers ?? [], archive: archive ?? "(none: nothing was committed)",
                                                                  base: workflow.base, number: number)
        let note = leadNote(.context, summary, on: slug)
        let record = LeadReroll(archive: archive ?? "", commit: head, round: ledger?.rounds ?? 0)
        restoreSmallTask(slug, "re-rolled")
        try store.update { board in
            guard let index = board.taskIndex(slug) else { return }
            Self.appendContext(summary, to: &board.tasks[index])
            board.tasks[index].keep(note)
            board.tasks[index].rerolls = (board.tasks[index].rerolls ?? []) + [record]
            board.tasks[index].answers = nil
            board.tasks[index].attempts = (board.tasks[index].attempts ?? 1) + 1
            board.tasks[index].status = .planned
            board.tasks[index].stopped = task.worker
            board.tasks[index].verifier = nil
            board.tasks[index].panel = nil
            board.tasks[index].worktree = nil
            board.tasks[index].branch = nil
            LeadTeam.reset(&board.tasks[index])
            board.tasks[index].evidence = nil
            board.tasks[index].outdatedEvidence = nil
            board.tasks[index].report = nil
            board.tasks[index].auditNeeded = nil
            board.tasks[index].blocker = nil
            board.tasks[index].hold = nil
            board.tasks[index].worked = nil
            board.tasks[index].workedAt = nil
            store.dropBudgetClock(board.tasks[index].id)
            board.tasks[index].overBudget = nil
            if let replanned { board.tasks[index].audits = replanned }
        }
        // Its sessions ended above, so this tells no verifier; kept for one started in between.
        _ = sendContractChange(slug)
        try? store.appendProgress("Re-rolled \(slug) after \(ledger?.rounds ?? 0) audit round\((ledger?.rounds ?? 0) == 1 ? "" : "s")" + (archive.map { ": its branch is kept as \($0)" } ?? ""))
        let ended = endings.isEmpty ? "" : " Ended " + endings.map(\.said).joined(separator: ", ") + "."
        let dropped = untracked.isEmpty ? "" : " Untracked files left in its worktree went with it: " + untracked.prefix(10).map(\.path).joined(separator: ", ") + (untracked.count > 10 ? ", …" : "") + "."
        let important = ledger?.findings.filter { $0.severity == .important }.count ?? 0
        var text = "Re-rolled \(slug):\(ended) " + (kept.isEmpty ? "it had no branch to keep" : kept.joined(separator: ", ")) + ".\(dropped) "
            + "Its context now ends with a summary of what the rounds learned (\(important) Important finding\(important == 1 ? "" : "s") with the worker's answers); "
            + "its audit rounds count from zero, and the fresh branch's first audit checks each open finding again. "
        do {
            text += try startWorker(slug).text
        } catch let problem as Problem {
            text += "The fresh worker wasn't started: \(problem.text) It's planned; start_worker(\(slug)) then."
        }
        return text
    }

    /// A task may be folded or abandoned (`verb`) once nothing works on it: refused while its worker runs or a merge
    /// of it is under way.
    private func checkSettleable(_ slug: String, _ verb: String) throws {
        guard let task = store.load().task(slug) else { return }
        let sessions = try hostSessions("whether \(slug)'s worker still runs isn't known; nothing was changed")
        if let worker = task.worker, sessions.contains(where: { $0.id == worker && $0.live }) {
            throw Problem(text: "\(slug)'s worker is still running: stop_worker first, then \(verb) it. Nothing was changed.")
        }
        guard let lock = FileLock.attempt((store.folder as NSString).appendingPathComponent("run/merge-\(slug).lock")) else {
            throw Problem(text: "A merge of \(slug) is under way: \(verb) it once its result is back. Nothing was changed.")
        }
        lock.release()
    }

    /// The refusal for a folded or abandoned task: nothing more happens on it (`what`: what was refused).
    private static func settledRefusal(_ task: LeadTask, _ what: String) -> Problem {
        let back = "update_task(\(task.slug), status: planned) first"
        if task.status == .reverted {
            return Problem(text: "\(what): \(task.slug) was merged and then reverted" + (task.merged?.revertReason.map { " (\($0))" } ?? "")
                           + ". Its work stays undone; to do it again, plan a new task (add_task) that does it without what broke.")
        }
        if task.status == .abandoned {
            return Problem(text: "\(what): \(task.slug) is abandoned (\(task.abandonedBecause ?? "no reason recorded")). If it's wanted after all, \(back).")
        }
        let target = task.foldedInto ?? "another task"
        return Problem(text: "\(what): \(task.slug) is folded into \(target), which carries its work. Work on \(target); if \(task.slug) has to go on by itself after all, \(back).")
    }

    /// update_task(status: removed): a record made by mistake that never ran leaves the board for its `removed` list
    /// (kept for the record, shown and counted nowhere). Anything that ran is folded or abandoned instead.
    private func removeTask(_ slug: String, _ arguments: [String: Any], reason: String) throws -> MCPToolResult {
        let others = Set(arguments.keys).subtracting(["task", "status", "reason"])
        guard others.isEmpty else {
            throw Problem(text: "status removed takes task and reason only, not \(others.sorted().joined(separator: ", ")). Nothing was changed.")
        }
        let instead = "remove is only for a record made by mistake that never ran; fold it (status: folded, into: the task that carries it) or abandon it (status: abandoned, reason: why) instead. Nothing was changed."
        // What git has, beside what the board says: a branch or worktree left from a run the board lost.
        let branch = branchHead(Worktrees.branch(slug)) != nil || Worktrees.isWorktree(root: root, slug: slug)
        try boardChange { board in
            guard let index = board.taskIndex(slug) else { throw BoardError(text: "No task \(slug) on the board. Nothing was changed.") }
            let task = board.tasks[index]
            if let ran = task.ranBecause ?? (branch ? "it has a branch (\(Worktrees.branch(task.slug)))" : nil) {
                throw BoardError(text: "\(task.slug) can't be removed: \(ran); " + instead)
            }
            let folded = board.tasks.filter { $0.foldedInto == task.slug }.map(\.slug)
            if !folded.isEmpty {
                throw BoardError(text: "\(task.slug) can't be removed: \(folded.joined(separator: ", ")) \(folded.count == 1 ? "is" : "are") folded into it. Fold \(folded.count == 1 ? "it" : "them") into the task that carries the work first. Nothing was changed.")
            }
            var removed = board.tasks.remove(at: index)
            removed.removedAt = Date().timeIntervalSince1970
            removed.removedBecause = reason.isEmpty ? nil : reason
            board.removed = (board.removed ?? []) + [removed]
        }
        try? store.appendProgress("Removed \(slug) from the board (a record that never ran)" + (reason.isEmpty ? "" : ": \(reason)"))
        return MCPToolResult(text: "Removed \(slug) from the board: it never ran. Its record is kept in board.json's removed list, shown and counted nowhere.")
    }

    /// One start at a time, in this server and any other: each counts the workers running and starts its own before
    /// the next counts, so calls at once can't go past max_workers (or start two workers on one task).
    /// `when` (an automatic start, see `LeadAdvance`): whether the task is still due, asked in that one-at-a-time lock.
    /// `warned` (an automatic start): given the overlap warning (see `LeadOverlap`) of a start that went ahead.
    /// `replacing` (a worker Fable's refusal halted, see `LeadUsageFallback`): that live worker is ended once every
    /// check has passed, and the new one takes its place; `note` goes to the new one's first message.
    func startWorker(_ slug: String, recover: Bool = false, overrideUsage: Bool = false, when: ((LeadTask) -> Bool)? = nil,
                             warned: ((String) -> Void)? = nil, replacing: String? = nil, note: String? = nil) throws -> MCPToolResult {
        try exclusively("start-worker") {
            var result = try startWorkerAlone(slug, recover: recover, overrideUsage: overrideUsage, when: when, warned: warned, replacing: replacing, note: note)
            guard !LeadAdvance.isAutomatic else { return result }
            let now = macTime.wall().timeIntervalSince1970
            let recent = roomWaits.latestStart
            let age = now - max(recent, lastManualStart)
            if age >= 0 && age < LeadAdvance.settle {
                result.text += " A start was made \(Int(age)) seconds ago. Space starts a minute apart after a hold."
            }
            if now.isFinite {
                lastManualStart = now
                if FileManager.default.fileExists(atPath: LeadAdvance.releaseMarker(root).path) || now - recent < LeadAdvance.settle {
                    _ = roomWaits.recordStart(now, manual: true)
                }
            }
            return result
        }
    }

    // MARK: The account's usage (see `AccountUsage`)

    /// The model a task's worker runs on: its own (add_task's `model`), else the project's Claude command's.
    func workerModel(for task: LeadTask) -> String? { task.intendedModel ?? workflow.floor?.workerModel ?? runtime.workerModel(root: root) }

    /// The model a session of the team was started on, as its task noted at its start (`LeadTask.launchedModels`); nil
    /// for Claude's default or a session no task names: not known. Never the task's model or verifier_model as they are
    /// now: a lead that moved audits to opus after a verifier stopped at the Fable limit would hold opus back too.
    private func sessionModel(_ session: String, _ board: LeadBoard) -> String? {
        board.tasks.lazy.compactMap { $0.launchedModels?[session] }.first.flatMap { $0.isEmpty ? nil : $0 }
            ?? (session == board.leadSession ? board.leadModel : nil)
    }

    /// The account's usage as known now: what's kept (`usageStore`), with the limits the team's `sessions` stopped at
    /// kept first (a session whose turn ended on a refusal: `LeadSessionInfo.usageLimit`). A model-only refusal from a
    /// session the board doesn't name (its model unknown) isn't kept: unknown usage is no back-off.
    /// Each refusal is its session's account's (`UsageLimit.account`); one whose transcript didn't say is the account
    /// logged in to when it's first kept, never re-kept for another after a /login (a stopped session stays live).
    /// Every account's readings kept, whatever their age: `AccountUsage.current` (and `hold`, `statusText`) take the
    /// active account's still current, and status shows the others'.
    /// `now`: `usageClock`'s when not given.
    func accountUsage(sessions: [LeadSessionInfo]?, now: Date? = nil) -> AccountUsage {
        let now = now ?? usageClock()
        if let sessions {
            let board = store.load()
            let kept = usageStore.load().limits
            let active = usageStore.activeAccount()?.id
            let refusals = sessions.compactMap { info -> AccountUsage.Limit? in
                guard info.live, let limit = info.usageLimit,
                      var refusal = AccountUsage.sessionReading(limit, model: sessionModel(info.id, board), now: now) else { return nil }
                if refusal.account == nil {
                    if kept.contains(where: { $0.sameRefusal(refusal) }) { return nil }
                    // Scope correction must keep the account this untagged refusal was first recorded for,
                    // even if /login has since moved to another account (or its old account wasn't known).
                    if refusal.model != nil, let old = kept.first(where: { $0.model == nil && $0.sameRefusal(refusal, ignoringModel: true) }) {
                        refusal.account = old.account
                    } else {
                        refusal.account = active
                    }
                }
                return refusal
            }
            usageStore.record(refusals, now: now)
            recordModelRefusals(sessions, board: board, now: now)
        }
        var usage = usageStore.load()
        usage.hostMythosAccess = auditEvidence.positive(account: usage.account, now: now)
        return usage
    }

    /// Check advisory readings only on a launch. Status and the choice itself read the cached host decision.
    func checkAuditQuotas(_ workflow: LeadWorkflow, task: LeadTask, security: Bool) {
        guard let confirmAuditQuota else { return }
        let now = usageClock()
        let usage = usageStore.load()
        var checked = Set<String>()
        while let choice = floorChoice(workflow, task: task, security: security), let model = WorkerLaunch.family(of: choice),
              checked.insert(model).inserted, let limit = usage.hold(model: model, now: now, ignoring: macLimits().ignoreUsageLimits),
              limit.name != AccountUsage.unavailableName {
            let global = limit.model == nil
            if auditEvidence.quotaHeld(model, global: global, account: usage.account, now: now) != nil { return }
            let held = confirmAuditQuota(model, global)
            guard usageStore.activeAccount()?.id == usage.account else { return }
            auditEvidence.noteQuota(held, model: model, global: global, account: usage.account, now: now)
            if !held || global { return }
        }
    }

    private func confirmedAuditHold(_ model: String, usage: AccountUsage, now: Date) -> AccountUsage.Limit? {
        let family = AccountUsage.family(model) ?? model
        var confirmed = usage
        confirmed.limits = usage.limits.filter { limit in
            auditEvidence.quotaHeld(family, global: limit.model == nil, account: usage.account, now: now) == true
        }
        return confirmed.hold(model: model, now: now, ignoring: macLimits().ignoreUsageLimits)
    }

    private func auditFableFallback(_ usage: AccountUsage, now: Date) -> AccountUsage? {
        guard usage.fableHeldBack(now: now) != nil,
              confirmedAuditHold("fable", usage: usage, now: now)?.model != nil || usage.unavailableModels(now: now).contains("fable") else { return nil }
        return usage
    }

    /// status's lines on both accounts' usage, each limit with its pace, and where the next auto task would go: Claude's
    /// when known, Codex's (or why it isn't known), and the next auto task's route (the first planned auto task's, else
    /// one on the project's model). Codex's and the route only when they say something: either account's usage is
    /// known, an open task is auto, or agent_default is auto (status stays bounded on a board that uses neither).
    func usageLines(sessions: [LeadSessionInfo]?, now: Date? = nil) -> [String] {
        let now = now ?? usageClock()
        var lines: [String] = []
        let claude = accountUsage(sessions: sessions, now: now)
        if let line = claude.statusText(now: now, ignored: macLimits().ignoreUsageLimits) {
            lines.append(codexWorkers && workflow.codexVerifier == .fallback
                ? line.replacingOccurrences(of: "workers and audits on Opus", with: "workers on Opus; audits fall back to Codex while their Claude model is held") : line)
        }
        let codex = codexUsage.read(now: now)
        let tasks = store.load().tasks
        let auto = workflow.agentDefault == .auto || tasks.contains { $0.workerAgent == .auto && !Self.finishedStates.contains($0.status) }
        guard auto || !claude.current(now: now).limits.isEmpty || codex.usage != nil else { return lines }
        lines.append(codex.statusText(now: now))
        let planned = tasks.first { $0.status == .planned && $0.workerAgent == .auto }
        let next = planned ?? LeadTask(slug: "next", title: "next", contract: LeadContract(goal: "", acceptance: [], boundaries: [], context: ""))
        let route = workerRoute(for: next, sessions: nil, now: now)
        lines.append("Next auto task → \(route.agent.rawValue) (\(route.why))" + (planned.map { ", \($0.slug) first" } ?? "")
                     + (workflow.agentDefault == .auto ? "; agent_default is auto, so new tasks that name no agent are auto." : "."))
        return lines
    }

    /// A transcript can request an independent check only for an awaited verifier recorded by the host.
    private func recordModelRefusals(_ sessions: [LeadSessionInfo], board: LeadBoard, now: Date) {
        guard let confirmModelRefusal else { return }
        let awaited = Set(board.tasks.flatMap(\.verifiersAwaitingVerdict))
        let candidates = sessions.compactMap { info -> (id: String, apiError: String)? in
            guard awaited.contains(info.id), let error = info.apiError ?? (info.live ? nil : runtime.exitedModelError(info.id)),
                  AccountUsage.refusedModel(error) != nil else { return nil }
            return (info.id, error)
        }
        guard !candidates.isEmpty else { return }
        let roster = (try? vault.roster(root: root)) ?? []
        let verifiers = Set(roster.filter { $0.role == .verifier }.map { $0.session.lowercased() })
        let launches = LeadModelLaunches(root: root)
        for info in candidates where verifiers.contains(info.id.lowercased()) {
            launches.recordRefusal(error: info.apiError, session: info.id, store: usageStore, now: now, confirm: confirmModelRefusal)
        }
    }

    func fableFallback(sessions: [LeadSessionInfo]? = nil) -> AccountUsage? {
        let now = usageClock()
        let usage = accountUsage(sessions: sessions, now: now)
        return usage.fableHeldBack(now: now) == nil ? nil : usage
    }

    /// The limit that holds back a session on `model` now, if any (see `AccountUsage.hold`).
    func usageHold(model: String?, sessions: [LeadSessionInfo]?) -> AccountUsage.Limit? {
        let now = usageClock()
        return accountUsage(sessions: sessions, now: now).hold(model: model, now: now, ignoring: macLimits().ignoreUsageLimits)
    }

    /// Why `what` isn't started on `model`: the account's usage is at `AccountUsage.threshold` or more of a limit on it;
    /// nil when it isn't (or isn't known). `instead`: what else the lead can do when the limit is the model's only.
    /// `codex`: the task a Codex worker could take instead, a limit on every Claude model included (Codex's account is
    /// another one).
    func usageRefusal(model: String?, sessions: [LeadSessionInfo]?, not: String, what: String, instead: String, codex: String? = nil, forAudit: Bool = false) -> String? {
        guard let limit = usageHold(model: model, sessions: sessions) else { return nil }
        if forAudit, let model, limit.name != AccountUsage.unavailableName,
           confirmedAuditHold(model, usage: accountUsage(sessions: nil), now: usageClock()) == nil {
            return "\(not): the account's usage is near a limit, \(limit.text). This reading is advisory; the audit remains on \(model). "
                + "Wait for the reset, or call \(what) with override_usage: true to start on that model."
        }
        let ignored = macLimits().ignoreUsageLimits
            ? " The user set Ignore usage limits in Settings, which starts sessions at any share of a limit, but not into one Claude already refuses at." : ""
        return "\(not): the account's usage is near a limit, \(limit.text). " + Self.usageBackoff(limit, model: model) + ignored
            + (limit.model == nil ? " Wait for the reset" + (codex.flatMap { codexWorkers ? ", or " + Self.codexInstead($0) : nil } ?? "") : " Wait for the reset, or \(instead)")
            + ", or call \(what) with override_usage: true if the user wants the rest of the limit spent."
    }

    /// What VibeSwitcher does at a limit, in words.
    static func usageBackoff(_ limit: AccountUsage.Limit, model: String?) -> String {
        "At \(Int(AccountUsage.threshold))% of a limit VibeSwitcher starts no workers or audits on "
            + (limit.model.map { "\($0)" } ?? "any model") + (limit.model == nil ? "" : model.map { " (this one runs \($0))" } ?? "")
            + ", so the limit doesn't stop one mid-task; sessions already running go on."
    }

    /// The states a task's line names no Claude worker in, Codex tasks beside it or not.
    static let finishedStates: [LeadTask.Status] = [.done, .reverted, .folded, .abandoned]

    /// The board has an open task for Codex (or one Codex worked on): status and board then name every open task's
    /// worker's agent, Claude included.
    static func mixedAgents(_ board: LeadBoard) -> Bool {
        board.tasks.contains { ($0.workerAgent != .claude || $0.codexWorked == true) && !finishedStates.contains($0.status) }
    }

    /// What a usage refusal offers instead of waiting for a start: another model, or Codex for a bounded mechanical
    /// task (another account's limits; always audited: by a Claude verifier, or Codex at Claude's limit). The lead decides.
    /// The same without Codex, while Codex workers can't be started.
    static func modelInstead(_ slug: String) -> String { "run it on another model (update_task(\(slug), model: sonnet) for a mechanical task)" }

    static func usageInstead(_ slug: String) -> String {
        "run it on another model (update_task(\(slug), model: sonnet) for a mechanical task), or " + codexInstead(slug)
    }

    static func codexInstead(_ slug: String) -> String {
        "on Codex if it's a bounded, mechanical task with a tight contract (update_task(\(slug), agent: codex): Codex's account, "
            + "and it's always audited: by a Claude verifier, or by Codex while Claude is at its limit)"
    }

    /// What a Codex worker's session is noted as having started on (`LeadTask.launchedModels`): never a Claude model's
    /// name, so no Claude usage refusal is held against it.
    static func codexMarker(_ model: String?) -> String { "codex" + (model.map { ":\($0)" } ?? "") }

    /// Where an auto task's worker would start now, and why (see `UsageRouting.route`): from Claude's usage on its
    /// model and Codex's as its newest session file says. Unknown usage on either side: Claude.
    /// A hard task (advisor fable) goes to Claude, Opus with a Fable advisor, unless Claude's usage holds back the model
    /// it would start on (`AccountUsage.hold`, what start_worker refuses at); then it's routed as any other.
    func workerRoute(for task: LeadTask, sessions: [LeadSessionInfo]?, now: Date? = nil) -> UsageRouting.Route {
        let now = now ?? usageClock()
        let usage = accountUsage(sessions: sessions, now: now)
        if task.hard {
            let model = usage.startModel(workerModel(for: task), now: now)
            if usage.hold(model: model, now: now, ignoring: macLimits().ignoreUsageLimits) == nil {
                return UsageRouting.Route(agent: .claude, why: "Claude: a hard task (advisor fable) runs on Claude with a Fable advisor while Claude's usage allows")
            }
        }
        return UsageRouting.route(claude: usage, codex: codexUsage.read(now: now), model: workerModel(for: task),
                           codexWorkers: codexWorkers, ignoringLimits: macLimits().ignoreUsageLimits, now: now)
    }

    /// Who runs a task's worker, as status and board name it: "Codex", "Claude", "auto (now Codex)" (its running worker's,
    /// as it was routed), "auto".
    static func agentText(_ task: LeadTask) -> String {
        guard task.workerAgent == .auto else { return task.workerAgent.name }
        return "auto" + (task.status == .running ? task.runningAgent.map { " (now \($0.name))" } ?? "" : "")
    }

    /// What agent auto means, in a sentence.
    static var autoNote: String {
        "each start picks Codex when Claude's usage is tight (a limit at \(Int(UsageRouting.claudeTightPercent))% or more, or a weekly one more than "
            + "\(Int(UsageRouting.claudeWeeklyAheadPoints)) points ahead of pace) and Codex has room (its limits under \(Int(UsageRouting.codexRoomPercent))%, "
            + "or under 100% with credits), else Claude; a start on Codex is audited by a Claude verifier (Codex at Claude's usage limit, codex_verifier: fallback)"
    }

    /// start_worker's word on a Codex worker: always audited, and what its sandbox can't hold.
    static var codexStartNote: String {
        "Codex implements it; a Claude verifier audits it before merge whatever its review says. At Claude's usage limit, Codex verifies instead (codex_verifier: fallback) and its merge gets a Claude re-audit after reset. Its sandbox writes only "
            + "in its worktree, its git folders and TMPDIR, with no network; what Codex can't be made to refuse ("
            + LeadLaunch.codexUnenforced.map(\.rule).joined(separator: "; ") + ") the audit's integrity check and merge's checks cover."
            + " Read its work critically."
    }

    /// Runs `body` holding the lock `run/<name>.lock` in the project's folder, waiting for it while another thread or
    /// process holds it.
    func exclusively<T>(_ name: String, _ body: () throws -> T) throws -> T {
        let path = (store.folder as NSString).appendingPathComponent("run/\(name).lock")
        try? VibePaths.ensurePrivate(URL(fileURLWithPath: (path as NSString).deletingLastPathComponent, isDirectory: true))
        // Its own open file: flock locks are per open file, so another thread's open of it waits too.
        let fd = open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Problem(text: "Couldn't open \(path) to take its lock: \(String(cString: strerror(errno))).") }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            guard errno == EINTR else { throw Problem(text: "Couldn't take the lock \(path): \(String(cString: strerror(errno))).") }
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }

    private func startWorkerAlone(_ slug: String, recover: Bool, overrideUsage: Bool, when: ((LeadTask) -> Bool)?, warned: ((String) -> Void)?,
                                  replacing: String? = nil, note: String? = nil) throws -> MCPToolResult {
        let board = try store.read()
        guard let task = board.task(slug) else { throw Problem(text: "No task \(slug).") }
        // Held, or no longer due, since the automatic step looked: not started, and nothing said.
        if let when, !when(task) { throw LeadAdvance.NotDue() }
        if Self.settledStates.contains(task.status) { throw Self.settledRefusal(task, "No worker started") }
        if task.workerAgent == .codex, !codexWorkers {
            throw Problem(text: "Not started: \(LeadLaunch.codexUnusable) Run it on Claude (update_task(\(slug), agent: claude)) or keep it planned.")
        }
        // One worker per worktree: two sessions editing the same files would undo each other.
        let sessions = try hostSessions("whether \(slug)'s worker still runs isn't known; no worker was started")
        // A team task: its stored team checked first; once split, with its integrator running, its members start.
        if let team = task.team, task.isTeam, let problem = LeadTeam.problem(team, slug: slug, root: root) {
            throw Problem(text: "Not started: \(slug)'s team as the board holds it isn't valid (\(problem)). Set it again with update_task(\(slug), team: …).")
        }
        if replacing == nil, let members = try startMembers(task, sessions: sessions, overrideUsage: overrideUsage) { return members }
        if let worker = task.worker, worker != replacing, sessions.contains(where: { $0.id == worker && $0.live }) {
            throw Problem(text: "\(slug)'s worker is still running. Send it what to do with message, or stop_worker first.")
        }
        // A running task whose worker ended without reporting (killed, crashed) starts again as it is.
        guard [.planned, .failed, .blocked, .running].contains(task.status) else {
            throw Problem(text: "\(slug) is \(task.status.rawValue); start a worker only on a planned, failed or blocked task, or a running one whose worker ended.")
        }
        let workflow = self.workflow
        try checkSettings(workflow, not: "Not started")
        try checkBattery(not: "Not started")
        let running = board.tasks.filter { $0.status == .running && $0.id != task.id }.count
            + LeadTeam.memberWorkers(board, live: Set(sessions.filter(\.live).map(\.id)))
        let limit = maxWorkers(workflow)
        guard running < limit else {
            throw Problem(text: "\(running) workers already run (\(maxWorkersText(workflow))). Wait for one to finish; you'll get a message.")
        }
        // The Mac is every project's: its memory and their teams count, not only this one's. A session already in this
        // task's worktree (an ended worker's earlier verifier) is the one this worker replaces.
        let mac = try macLoad(sessions, except: Worktrees.path(root: root, slug: slug),
                              refused: "whether the Mac has room for \(slug)'s worker isn't known; no worker was started")
        // The disk the tasks in flight need only holds a worker that makes a new worktree: one restarted in its task's
        // (sent back from an audit or a failed merge, replacing an ended one) takes no more, and is in flight itself.
        let disk = newWorktree(slug) ? loadRunRoom(workflow) : nil
        if let refusal = macRefusal(mac, not: "Not started", what: "start_worker(\(slug))", need: 1, disk: disk) { throw Problem(text: refusal) }
        // An auto task goes where both accounts' usage says, now (see `UsageRouting`): Codex when Claude's is tight
        // and Codex has room, so Claude's back-off below doesn't hold it while Codex has room; else Claude, as a
        // claude task. Its model is Claude's: on Codex, Codex's own.
        let route = task.workerAgent == .auto ? workerRoute(for: task, sessions: sessions) : nil
        let agent = route?.agent ?? task.workerAgent
        // Near one of the account's usage limits on its model: a worker started now would stop mid-task at it.
        // A Codex worker runs on the Codex account: Claude's limits don't hold it back.
        let codex = agent == .codex
        let launchModel = route?.agent == .codex ? nil : task.model
        // Its model, advisor and effort (`LeadLaunch.workerRun`). Fable held back (Claude refused it,
        // `AccountUsage.fableHeldBack`): a worker meant for Fable starts on Opus and a Fable advisor is dropped, its
        // task's own settings unchanged, so the next start after the reset is on Fable again.
        let projectModel = runtime.workerModel(root: root)
        let held = codex ? nil : fableFallback(sessions: sessions)?.fableHeldBack(now: usageClock())
        let run = LeadLaunch.workerRun(task, workflow: workflow, codex: codex, routed: route?.agent == .codex, defaultModel: projectModel,
                                       fableHeldBack: held != nil)
        let meant = LeadLaunch.workerRun(task, workflow: workflow, codex: codex, routed: route?.agent == .codex, defaultModel: projectModel,
                                         fableHeldBack: false)
        let heldFable = held != nil && run != meant ? held : nil
        let runModel = run.model
        let model = codex ? runModel : runModel ?? projectModel
        let routed = route.map { " (auto → \($0.why))" } ?? ""
        if !codex, !overrideUsage, let refusal = usageRefusal(model: model, sessions: sessions, not: "Not started", what: "start_worker(\(slug))",
                                                              instead: codexWorkers ? Self.usageInstead(slug) : Self.modelInstead(slug), codex: slug) {
            throw Problem(text: refusal + (route.map { " Its agent is auto, and it stays on Claude: \($0.why)." } ?? ""))
        }
        // The build slots clones of tasks no longer at work still claim go back first (`BuildSlots`): the next build takes one.
        releaseIdleSlots()
        // A worker on a full disk fails, and takes every other session with it (none can write its output).
        if let free = freeSpace(worktreesFolder), free < workflow.diskFloor {
            throw Problem(text: "Not started: only \(DiskSpace.text(free)) free on the volume holding the worktrees, under disk_floor_gb (\(Self.gb(workflow.diskFloorGB)) GB in workflow.md). A worker started now would fail once the disk fills. Free space first: cleanup finished tasks (status lists the biggest task folders), or tell the user.")
        }
        // Nor one that would take it there: a worker here takes what the biggest folder of a task at work holds now.
        // Only a start that makes a new worktree: one restarted in its task's own takes no more (as `disk` above).
        if newWorktree(slug), let free = freeSpace(worktreesFolder), let refusal = diskTakenRefusal(free: free, workflow: workflow) {
            throw Problem(text: refusal)
        }
        // A worktree left partway through a rebase or merge (a refused --continue): said what it's in, and undone
        // only when asked, back to the branch's head.
        let stuck = Worktrees.interrupted(root: root, slug: slug)
        // One on another branch or a detached HEAD (one its worker made for a review, a review flow's leftover) goes
        // back on agent/<slug> here (the worker's shell is denied `git switch`), its uncommitted files along as git
        // carries them; when git won't without overwriting some, the worker starts where it is, told to commit them.
        var offBranch = "", offSaid = "", stayed = false
        if let off = Worktrees.offBranch(root: root, slug: slug) {
            let was = "\(off.place) at \(off.commit.prefix(8))"
            do {
                try Worktrees.putBack(root: root, slug: slug, carry: true)
                try? store.appendProgress("Put \(slug)'s worktree back on \(off.branch) for its worker (it was on \(was))")
                let files = off.uncommitted.map(\.path).joined(separator: ", ")
                let commits = off.ahead.prefix(5).joined(separator: "; ") + (off.ahead.count > 5 ? "; …" : "")
                let ahead = off.ahead.isEmpty ? "" : " \(off.ahead.count) commit\(off.ahead.count == 1 ? "" : "s") there \(off.ahead.count == 1 ? "isn't" : "aren't") on \(off.branch): \(commits)."
                offSaid = "Put its worktree back on \(off.branch) (it was on \(was)\(files.isEmpty ? "" : "; its uncommitted files came along: \(files)")).\(ahead) "
                offBranch = " Your worktree was on \(was), not on your task's branch \(off.branch); the lead's tools put it back on \(off.branch)."
                    + (files.isEmpty ? "" : " Its uncommitted files came along as they were: \(files).")
                    + (off.ahead.isEmpty ? "" : "\(ahead) If they're your task's, bring them over first: `\(off.mergeCommand)`, on its own.")
            } catch {
                stayed = true
                offSaid = "Its worktree is on \(was), not on \(off.branch), and wasn't switched (\(error)); the worker was told to commit its files there. "
                offBranch = " Your worktree is on \(was), not on your task's branch \(off.branch), and switching it back would overwrite uncommitted files (\(off.uncommitted.map(\.path).joined(separator: ", "))). "
                    + "Commit them where you are: \(off.commitCommand), each command on its own; then report. Don't switch branches (you can't): the lead's next audit puts the worktree back on \(off.branch) and tells you how to bring the commit over."
            }
        }
        let worktree: String
        do {
            worktree = stayed ? Worktrees.path(root: root, slug: slug) : try Worktrees.open(root: root, slug: slug, base: base, recover: recover)
        } catch let stuck as Worktrees.Interrupted {
            let way = stuck.unsafe.map { "It can't be undone safely: \($0). Tell the user." }
                ?? "start_worker with recover: true runs `git \(stuck.kind.rawValue) --abort` there: the worktree goes back on \(stuck.branch) at \(stuck.head.prefix(8)) with all its commits (what's staged in the middle of the \(stuck.kind.rawValue) is dropped), then the worker starts."
            throw Problem(text: "Not started: \(stuck) \(way)")
        }
        // A merge into the branch that its last worker left unfinished: the new one finishes its resolution.
        let merging = recover ? nil : stuck.flatMap { $0.kind == .merge && !$0.detached ? $0 : nil }
        var finish = offBranch + (merging.map { " Your worktree is in the middle of a merge: \($0) Finish it first: resolve what's unresolved, `git add` the files, then `git commit`, each command on its own; `git merge --abort` starts the merge over." } ?? "")
        // A lock left in its worktree would stop the worker's first commit. A stale one goes (the folder is the
        // team's own); one a process holds stays, and is said.
        var locked = ""
        if let lock = IndexLock.find(in: worktree) {
            if lock.removeIfStale() {
                locked = "Removed a stale index.lock from its worktree (\(lock.size) bytes, last written \(Self.age(lock.age())) ago; no process held it). "
            } else {
                let wait = lock.holder != nil ? " git commands that change the index there wait until it's done."
                    : lock.stale ? " It's under a minute old, so it was left; if git still refuses because of it, remove it (`rm '\(lock.path)'`)."
                    : " It was left; remove it only once you've seen nothing runs git in this worktree (`lsof '\(lock.path)'`)."
                locked = "In its worktree, \(lock).\(wait) "
                finish += " In your worktree, \(lock).\(wait)"
            }
        }
        // Named before its grant goes to the new one.
        let noTools = noToolsBefore(task, .worker, sessions: sessions)
        // Host checks and worktree setup can take time; update_task may have replaced the contract since
        // the first board read. Write the brief from the board now, for manual and automatic starts alike.
        guard var briefed = try store.read().task(slug), briefed.id == task.id else {
            throw Problem(text: "No task \(slug) to start anymore.")
        }
        if Self.settledStates.contains(briefed.status) { throw Self.settledRefusal(briefed, "No worker started") }
        guard [.planned, .failed, .blocked, .running].contains(briefed.status),
              briefed.status != .blocked || task.status == .blocked else {
            throw Problem(text: "No worker started: \(slug) became \(briefed.status.rawValue) during startup. Check the task before starting it again.")
        }
        if let when, !when(briefed) { throw LeadAdvance.NotDue() }
        // Keep the agent/model this launch selected; the contract, review and budget are current.
        briefed.agent = codex ? .codex : nil
        briefed.model = launchModel
        // Told, never held: the start goes ahead whatever this says.
        let overlap = overlapWarning(briefed)
        // The halted worker it replaces goes now, every check passed: marked stopped first, so its end is no news.
        if let replacing, let halted = sessions.first(where: { $0.id == replacing && $0.live }) {
            try store.update { board in
                guard let index = board.taskIndex(slug), board.tasks[index].worker == replacing else { return }
                board.tasks[index].stopped = replacing
            }
            let ended = try end([halted], refused: "\(slug)'s halted worker wasn't ended")[0]
            if ended.failure != nil {
                throw Problem(text: "No worker started: \(slug)'s halted worker wasn't ended (\(ended.said)). If the host keeps refusing, tell the user.")
            }
        }
        // Codex's work is audited, whatever small_task_min says: noted where a worker can't write it, before it starts.
        if codex { noteSmallTask(slug, LeadVault.SmallTaskNote(codex: true)) }
        // A worker granted on it before (the vault's own record, not the board's status or attempts, which anyone may
        // write) makes this one a later round: small_task_min's drop is for the first. Unreadable: taken as later.
        let laterWorker = (try? vault.smallTaskFacts(root: root, task: slug)).map { $0?.startedAt != nil } ?? true
        // The base's red as its brief says it (none for its fix's own worker): what this worker was told.
        let red = store.load().mainRed.flatMap { $0.fixes.contains(slug) ? nil : $0 }
        let session = try launch(.worker, task: slug, name: "worker-\(slug)", in: worktree, label: "Worker: \(briefed.title)", trust: true,
                                 prompt: LeadPrompts.worker(task: briefed, root: root, workflow: workflow, mainRed: red, team: LeadTeam.integratorBrief(briefed)),
                                 start: (note.map { $0 + " " } ?? "") + "Start on your task (it's in your instructions)." + finish
                                    + " Call progress at each milestone. When done, call report.",
                                 model: runModel, advisor: run.advisor, effort: run.effort, branch: base, agent: agent)
        // A failed task started again is a new round: small_task_min's drop was for its first. So is any start after a
        // drop, whatever the board's status says (anyone may write it).
        if laterWorker || store.load().task(slug)?.status == .failed { restoreSmallTask(slug, "a new round of work") }
        endSmallTaskRound(slug, "a worker started again after its drop")
        try store.update { board in
            guard let index = board.taskIndex(slug) else { return }
            // A failed task started again is a new round of work; its setback stays to say why.
            let previous = board.tasks[index]
            let rounds = previous.attempts ?? (previous.worker == nil ? 0 : 1)
            board.tasks[index].attempts = rounds == 0 || previous.status == .failed ? rounds + 1 : rounds
            board.tasks[index].startedAt = previous.startedAt ?? Date().timeIntervalSince1970
            // Working again: a receipt from an earlier ending goes; the next ending counts every round.
            board.tasks[index].receipt = nil
            board.tasks[index].blocker = nil
            board.tasks[index].hold = nil
            board.tasks[index].status = .running
            board.tasks[index].worker = session
            if board.tasks[index].isTeam { board.tasks[index].team?[0].worker = session }
            board.tasks[index].launched([session], on: codex ? Self.codexMarker(model) : model, advisor: run.advisor, effort: run.effort)
            if codex { board.tasks[index].codexWorked = true }
            board.tasks[index].routed = route?.why
            board.tasks[index].stopped = nil
            board.tasks[index].released = nil
            board.tasks[index].branch = Worktrees.branch(slug)
            board.tasks[index].worktree = worktree
            board.tasks[index].evidence = nil
            // The contract its brief was written from: an update_task from here on is sent to it (sendWorkerContractChange).
            board.tasks[index].workerBrief = LeadWorkerBrief(version: briefed.contractRevision, contract: briefed.contract)
            board.tasks[index].genericBrief = nil
            board.tasks[index].mainRedTold = red?.tests
        }
        // Main turned red or green while it launched (its brief has what was before): told now.
        if store.load().mainRed?.tests != red?.tests { tellRunningWorkers() }
        // An update_task while it started went to no worker yet (the board named none, or the one before): sent now.
        let amended = sendWorkerContractChange(slug).map { " " + $0 } ?? ""
        try? store.appendProgress("Started a worker on \(slug)\(routed)")
        let recovered = merging.map { "Its worktree is in the middle of a merge, which the worker was told to finish (start_worker with recover: true aborts it instead): \($0) " }
            ?? stuck.map { "Aborted the \($0.kind.rawValue) its worktree was stuck in; it's back on \($0.branch) at \($0.head.prefix(8)). " } ?? ""
        let runsOn = ", " + Self.runText(agent: codex ? .codex : .claude, run: run, fallback: codex ? codexDefaults.model : projectModel,
                                         fallbackEffort: codex ? codexDefaults.effort : nil)
            + (heldFable.map { " in Fable's place: " + AccountUsage.fallbackText($0) } ?? "")
        let audited = codex ? " " + Self.codexStartNote : ""
        let why = route.map { " Its agent is auto, so it went to \($0.why)." } ?? ""
        if let overlap { warned?(overlap) }
        return MCPToolResult(text: noTools + offSaid + recovered + locked + "Worker started on \(slug) in \(worktree) (branch agent/\(slug)\(runsOn)).\(why) You'll get a message when it reports, needs input or stalls.\(audited)\(amended)"
                             + (overlap.map { "\n" + $0 } ?? ""))
    }

    private func stopWorker(_ slug: String) throws -> MCPToolResult {
        guard let task = store.load().task(slug) else { throw Problem(text: "No task \(slug).") }
        let refused = "\(slug)'s worker wasn't stopped"
        // A session that's gone (ended, or lost with a replaced host) has nothing left to kill.
        let sessions = try hostSessions(refused)
        let running = task.worker.flatMap { worker in sessions.first { $0.id == worker && $0.live } }
        let ended = try running.map { try end([$0], refused: refused)[0] }
        if let ended, ended.failure != nil {
            throw Problem(text: "\(slug)'s worker wasn't stopped: \(ended.said). It's still running; if the host keeps refusing, tell the user (they can end it in VibeSwitcher).")
        }
        // A team task's members stop with it: none runs on, uncounted, beside a stopped task.
        let members = try end(LeadTeam.liveMembers(task, in: sessions), refused: refused)
        if let failed = members.first(where: { $0.failure != nil }) {
            throw Problem(text: "\(slug)'s members weren't all stopped: \(failed.said). \(ended == nil ? "" : "Its integrator was. ")If the host keeps refusing, tell the user (they can end it in VibeSwitcher).")
        }
        try store.update { board in
            guard let index = board.taskIndex(slug) else { return }
            board.tasks[index].stopped = task.worker
            if board.tasks[index].status == .running {
                board.tasks[index].status = .blocked
                board.tasks[index].blocker = "The lead stopped its worker."
                board.tasks[index].hold = nil
            }
        }
        return MCPToolResult(text: (ended.map { "Stopped the worker on \(slug): \($0.said)." } ?? "\(slug)'s worker had already ended.")
                             + (members.isEmpty ? "" : " Its members' workers too: \(members.map(\.said).joined(separator: ", ")).")
                             + " Its worktree and commits stay; start_worker continues there.")
    }

    /// audit's verifier takes the place of the task's own worker: `MacLoad.count` leaves the task's worktree out. Where
    /// the Mac would be past mac_max_sessions with that worker still there, a worker idle since its done report on
    /// `head` is ended as stop_worker ends one, so the place is real (2026-10-24: finished workers waiting for their
    /// audits held 4 to 5 of the Mac's 10 slots, verifiers were refused for mac_max_sessions, and the lead ended them by
    /// hand). One mid-turn, waiting on a prompt, or whose last report wasn't done on `head` is never ended. What audit's
    /// reply says of it; "" when nothing was ended.
    private func makeRoom(_ task: LeadTask, head: String, need: Int, limits: MacLimits) -> String {
        let refused = "\(task.slug)'s worker wasn't ended to make room"
        guard let worker = task.worker, worker != task.stopped, let sessions = try? hostSessions(refused),
              let info = sessions.first(where: { $0.id == worker && $0.live }) else { return "" }
        guard let others = try? macLoad(sessions, except: Worktrees.path(root: root, slug: task.slug), judged: false),
              others.sessions + need + 1 > limits.maxSessions, info.waiting == nil, info.status == LeadActivity.idle(background: nil).text,
              (try? vault.unaudited(root: root, task: task.slug))?.reported == head else { return "" }
        guard let ending = try? end([info], refused: refused).first else { return "" }
        if ending.failure != nil {
            return "\(task.slug)'s worker, idle since its done report, wasn't ended to make room for the verifier (\(ending.said)): the verifier starts beside it. "
        }
        try? store.update { board in
            guard let index = board.taskIndex(task.slug) else { return }
            board.tasks[index].stopped = worker
            board.tasks[index].released = worker
        }
        try? store.appendProgress("Ended \(task.slug)'s worker (idle since its done report on \(head.prefix(8))) to make room on the Mac for its audit")
        return "Ended \(task.slug)'s worker, idle since its done report on \(head.prefix(8)), to make room: beside it the audit would take the Mac's team sessions past "
            + "mac_max_sessions (\(others.sessions + 1 + need) with it, \(limits.maxSessions) at most), and the audit takes its slot (\(ending.said)). "
            + "Its worktree and commits stay; start_worker continues there if there's rework. "
    }

    /// Delivers `text` to the task's `worker` under the task's delivery lock, which `releaseWorker` holds from its last
    /// look at the worker through its end, recording it first (`LeadTask.messagedAt`): a worker idle when looked at is
    /// never ended with a message just gone in, its new turn not begun yet. `sender`: the lead's unless given (a
    /// teammate's wall post, `deliverWall`).
    func deliver(_ slug: String, worker: String, text: String, clearDraft: Bool, from sender: SteerMessage.Sender? = nil) throws -> LeadDelivery.Delivered {
        try exclusively("deliver-\(slug)") {
            try? store.update { board in
                guard let index = board.taskIndex(slug), board.tasks[index].worker == worker else { return }
                board.tasks[index].messagedAt = Date().timeIntervalSince1970
            }
            return try runtime.steer(.session(worker), from: sender ?? .lead("lead of \(project)"), text: text, clearDraft: clearDraft)
        }
    }

    /// What `releaseWorker` did: ended the worker (`released`), or the host wouldn't end it.
    struct Release {
        var released: Bool
        var text: String
    }

    /// A task whose audit is under way frees its worker's Mac slot (mac_max_sessions) and memory (~450 MB) while the
    /// verdict is out, minutes to an hour: its worker, idle since its done report on the branch's head, is ended as
    /// stop_worker ends one, its worktree and branch kept (`LeadTask.released`, and `stopped`: its end is no news).
    /// Only once the audit's verifier is up on that head, and only for a task auto_advance moves (`advances`): a
    /// verdict that sends findings back starts a fresh worker there with them (`LeadAdvance.sendBack`), a clean one
    /// merges with none. Never another task's worker, nor one mid-turn, waiting on a prompt or on its background task,
    /// or whose last report wasn't done on the head: the loop looks again once its turn ends (the app nudges it,
    /// `LeadWitness.releasableForAdvance`). nil when nothing was ended or tried.
    func releaseWorker(_ slug: String) -> Release? {
        guard advances(slug), let task = store.load().task(slug), task.status == .review, task.evidence == nil,
              let worker = task.worker, worker != task.stopped, let head = branchHead(Worktrees.branch(slug)) else { return nil }
        // The audit's verifiers are up, on the head (the panel's commit, or the verifier's grant's).
        let grant = vault.current(.verifier, root: root, task: slug)
        guard !task.awaitedVerifiers.isEmpty,
              (task.panel?.commit ?? (grant?.session == task.verifier ? grant?.auditing : nil)) == head else { return nil }
        let refused = "\(slug)'s worker wasn't released during its audit"
        /// Idle between turns, with no message delivered since its done report: `info` as the host has it now.
        func idle() -> LeadSessionInfo? {
            guard let now = store.load().task(slug), now.worker == worker, now.stopped != worker,
                  (now.messagedAt ?? 0) < (now.since ?? .infinity),
                  let info = (try? hostSessions(refused))?.first(where: { $0.id == worker && $0.live }),
                  info.waiting == nil, info.status == LeadActivity.idle(background: nil).text else { return nil }
            return info
        }
        guard idle() != nil, (try? vault.unaudited(root: root, task: slug))?.reported == head else { return nil }
        // Looked at again and ended under the delivery lock: a message can't go in between (see `deliver`).
        guard let ending = try? exclusively("deliver-\(slug)", { () -> Ending? in
            guard let info = idle() else { return nil }
            return try end([info], refused: refused).first
        }) else { return nil }
        if ending.failure != nil {
            return Release(released: false, text: "\(slug)'s worker, idle since its done report, wasn't released during its audit (\(ending.said)): it stays beside the verifier.")
        }
        try? store.update { board in
            guard let index = board.taskIndex(slug), board.tasks[index].worker == worker else { return }
            board.tasks[index].stopped = worker
            board.tasks[index].released = worker
        }
        try? store.appendProgress("Released \(slug)'s worker (idle since its done report on \(head.prefix(8))) while its audit runs")
        return Release(released: true, text: "Released \(slug)'s worker, idle since its done report on \(head.prefix(8)), while its audit runs (\(ending.said)): "
                       + "its Mac slot and memory are free. Its worktree and branch stay; findings the verdict sends back go to a fresh worker there, "
                       + "and a clean verdict merges with none.")
    }

    private func message(_ slug: String, _ arguments: [String: Any]) throws -> MCPToolResult {
        var arguments = arguments
        if let named = arguments["findings"], !(named is NSNull) {
            arguments["text"] = try text(arguments, "text", missing: "Nothing to send.") + "\n\n" + (try namedFindings(slug, named))
        }
        if let toMember = try messageMember(slug, arguments, note: { leadNote(.message, $0, on: slug) }) { return toMember }
        return try sent(slug, arguments).result
    }

    /// message(), with what became of the message (auto_advance acts on it, see `LeadAdvance.sendToWorker`).
    func sent(_ slug: String, _ arguments: [String: Any]) throws -> (delivered: LeadDelivery.Delivered, result: MCPToolResult) {
        let text = try self.text(arguments, "text", missing: "Nothing to send.")
        guard let worker = store.load().task(slug)?.worker else { throw Problem(text: "\(slug) has no worker.") }
        let clear = arguments["clear_draft"] as? Bool ?? false
        // The base's red (or green again) that its worker hasn't heard goes with it: one in review missed the news
        // (`tellRunningWorkers`), and this may send it back to work.
        var news: (told: [String]?, before: [String]?)?
        var sending = text
        try? store.update { board in
            guard let index = board.taskIndex(slug), board.tasks[index].worker == worker,
                  let said = Self.mainRedNews(board.tasks[index], red: board.mainRed, base: base) else { return }
            news = (said.told, board.tasks[index].mainRedTold)
            board.tasks[index].mainRedTold = said.told
            sending += "\n\n" + said.text
        }
        let delivered: LeadDelivery.Delivered
        do { delivered = try deliver(slug, worker: worker, text: sending, clearDraft: clear) } catch {
            if let news { untell(slug, worker: worker, news.told, back: news.before) }
            throw error
        }
        if let news, !Self.went(delivered) { untell(slug, worker: worker, news.told, back: news.before) }
        // The wall's posts held for an idle integrator ride along with this message (`deliverWall`).
        if Self.went(delivered), let integrator = store.load().task(slug)?.integrator?.name { deliverWall(slug, riding: [integrator]) }
        // Kept for the verifier: what the lead accepts here (an edit outside the contract's files) is in scope.
        let note = leadNote(.message, text, on: slug)
        try store.update { board in
            guard let index = board.taskIndex(slug) else { return }
            board.tasks[index].keep(note)
            guard board.tasks[index].worker == worker else { return }
            board.tasks[index].leadQuestionAt = nil
        }
        // Telling a failed or blocked task's live worker what to do sends it back to work: a failed one starts a
        // rework round (its setback stays to say why).
        // (Delivered already: a host that can't be read now only leaves the board's state as it was.)
        if (try? listed())?.contains(where: { $0.id == worker && $0.live }) == true {
            // A failed one's rework is a new round: small_task_min's drop was for its first.
            if store.load().task(slug).map({ $0.worker == worker && $0.status == .failed }) == true {
                restoreSmallTask(slug, "sent back to work")
            } else if (try? vault.unaudited(root: root, task: slug))?.reported != nil,
                      (try? vault.smallTaskFacts(root: root, task: slug))??.dropped == nil {
                // Work after a done report that wasn't dropped is a later round, whatever the board's status says
                // (anyone may write it): its next done report keeps its audit.
                noteSmallTask(slug, LeadVault.SmallTaskNote(kept: "sent back to work after its done report"))
            }
            try store.update { board in
                guard let index = board.taskIndex(slug), board.tasks[index].worker == worker,
                      [.failed, .blocked].contains(board.tasks[index].status) else { return }
                if board.tasks[index].status == .failed {
                    board.tasks[index].attempts = (board.tasks[index].attempts ?? 1) + 1
                    board.tasks[index].evidence = nil
                }
                board.tasks[index].status = .running
                board.tasks[index].blocker = nil
                board.tasks[index].hold = nil
            }
        }
        let result: MCPToolResult
        switch delivered {
        case .steered: result = MCPToolResult(text: "Sent to \(slug)'s worker while it works; it gets it at its next step.")
        case .typed: result = MCPToolResult(text: "Typed into \(slug)'s worker as its next prompt (it was between turns\(clear ? "; a leftover draft was cleared first" : "")).")
        case .awaitingAnswer(let asked):
            result = MCPToolResult(text: "\(slug)'s worker is stopped on a prompt\(asked.map { " (\($0))" } ?? ""). The message is in its inbox and goes in at its next step, once that's answered: answer it yourself if it's yours to, or ask the user.")
        case .behindDraft(let draft):
            result = MCPToolResult(text: "\(slug)'s worker is between turns, but its input box holds a draft: “\(Self.clip(draft))”. The message waits in its inbox (it goes in with the next prompt, or once the box is empty). To clear the draft and send now, message again with clear_draft: true.")
        case .draftStayed(let before, let after):
            // clear_draft was on already: asking for it again would do the same.
            let saw = after.map { $0.isEmpty ? "then read empty, but typing didn't go out" : "still showed “\(Self.clip($0))”" }
                ?? "couldn't be cleared (the ^C didn't go out, or its screen couldn't be read)"
            result = MCPToolResult(text: "\(slug)'s worker is between turns with “\(Self.clip(before))” in its input box. clear_draft sent one ^C, and the box \(saw). The message waits in its inbox and goes in with its next prompt or once the box reads empty. Don't send it again; read_session to see where it is, or tell the user what's in its box.")
        case .typedWhileWorking:
            result = MCPToolResult(text: "Typed into \(slug)'s worker while it works (Codex takes a message typed into its box into its running turn): it gets it at its next step.")
        case .atTurnEnd(let draft):
            let held = draft.map { "its input box holds a draft, “\(Self.clip($0))”, which isn't cleared mid-turn (a ^C there would stop its turn)" }
                ?? "its input box couldn't be read or typed into just now"
            result = MCPToolResult(text: "\(slug)'s worker runs Codex and is mid-turn. Codex takes a message only typed into its input box, and \(held). "
                                 + "The message waits in its inbox and is typed in once its turn ends; it doesn't have it yet. read_session to see where it is.")
        case .notSubmitted(let shown):
            result = MCPToolResult(text: "Typed into \(slug)'s worker\(clear ? " (a leftover draft was cleared first)" : ""), but it wasn't submitted: "
                                 + "its input box still shows “\(Self.clip(shown))” and no turn started, one more Enter too. It's in its box, not its inbox. "
                                 + "message again with clear_draft: true to clear it and type it once more; if that isn't submitted either, stop_worker and "
                                 + "start_worker (its worktree and commits stay), or tell the user what's in its box.")
        case .queued:
            result = MCPToolResult(text: "\(slug)'s worker is between turns, but its screen couldn't be read, so the message waits in its inbox; it goes in with its next prompt, or as soon as the box reads empty. read_session to see where it is.")
        }
        return (delivered, result)
    }

    private func readSession(_ slug: String, who: String) throws -> MCPToolResult {
        // Several finders: the first that ended without submitting, else the first still at work.
        let sessions = (try? listed()) ?? []
        let live = Dictionary(sessions.map { ($0.id, $0.live) }, uniquingKeysWith: { a, _ in a })
        guard let task = store.load().task(slug), let session = who == "verifier" ? task.awaitedVerifier(ended: { live[$0] != true }) : task.worker else {
            throw Problem(text: "\(slug) has no \(who).")
        }
        // While it waits on a prompt: that prompt in full, after the conversation.
        let waiting = sessions.first { $0.id == session && $0.live }?.waiting
        let found: String?
        do { found = try runtime.transcript(of: session) } catch {
            throw Problem(text: "The session host can't be read (\(error)), so \(slug)'s \(who) can't be found. Try again in a moment.")
        }
        guard let path = found, let (url, format) = TranscriptReader.checkedURL(path, home: VibePaths.home),
              let data = try? Data(contentsOf: url) else {
            return MCPToolResult(text: "No conversation yet for \(slug)'s \(who)." + (waiting.map { "\n\n" + Self.waitingSection($0) } ?? ""))
        }
        var log = ChatLog()
        let tail = data.count > 2_000_000 ? data.suffix(2_000_000) : data
        log.append(ChatReader.read(Data(tail), format: format).events)
        return MCPToolResult(text: SessionDigest.text(log, limit: 12_000) + (waiting.map { "\n\n" + Self.waitingSection($0) } ?? ""))
    }

    /// The tokens `task`'s own workers and verifiers spent, from their transcripts, for its receipt (see `LeadReceipts`);
    /// a team task's per member as well (`LeadReceipts.usage(root:task:…)`).
    func receiptUsage(_ task: LeadTask) -> LeadReceipts.Usage {
        // A Codex worker's tokens are in its rollouts, read only for a task one worked on.
        let codex = task.workerAgent == .codex || task.codexWorked == true
        return LeadReceipts.usage(root: root, task: task, home: claudeHome, codexHome: codex ? codexUsage.home.path : nil)
    }

    /// read_session's last section: "Waiting on: since 09:52 (6 min), the prompt it shows:" and that prompt in full.
    static func waitingSection(_ prompt: PendingPrompt, now: Date = Date()) -> String {
        "Waiting on:" + (prompt.waited(now: now).map { " \($0)," } ?? "") + " the prompt it shows:\n" + prompt.quoted
    }

    /// Starts a worker or a verifier with a new grant (it replaces the role's earlier one), bound to its session as soon
    /// as that's started, before its trust question is answered (with `trust`): Claude Code can start the session's tool
    /// server at once (2.1.311 asks no trust question in a worktree), and one that asks before the bind waits for its
    /// role. Then, with `toolsWait`, waits for its tools to connect: a session that never gets them is ended and the call
    /// fails, rather than leave a worker that can't report. Its launch files go in the vault's folder. `auditLogs`: the
    /// files of the audit's shared run a verifier's brief names, which it reads without a prompt (`LeadLaunch.auditLogReads`).
    func launch(_ role: LeadLaunch.Role, task slug: String, name: String, in folder: String, label: String, trust: Bool,
                        prompt: String, start: String, model: String? = nil, advisor: String? = nil, effort: String? = nil,
                        branch: String? = nil, auditing: String? = nil,
                        finder: LeadVault.Finder? = nil, agent: LeadTask.WorkerAgent = .claude, auditLogs: [String] = []) throws -> String {
        // Codex implements tasks and, at Claude's quota limit, verifies them. Leads stay Claude.
        let codex = agent == .codex && role != .lead
        // Before a grant or a session: one started without its agent's CLI (or git) would only end, or wait out
        // `toolsWait` for tools that never connect, and say nothing of why.
        let command = codex ? runtime.codexCommand(root: root) : runtime.claudeCommand(root: root)
        if let missing = runtime.preflight(command: command) {
            throw Problem(text: "Not started: \(missing.description) Tell the user: VibeSwitcher only checks for it and never installs anything.")
        }
        // What the session would load from outside its worktree, as sealed: a worker's shell may have written it.
        let notStarted = "\(role == .worker ? "\(slug)'s worker" : "\(slug)'s \(finder == nil ? "verifier" : "finder")") not started"
        try checkConfig(not: notStarted)
        // The launch's files first: the grant carries the digest of the settings file it wrote (where settings aren't
        // inline), which the vault keeps and its bind compares with what it reads (`LeadVault.Member.settingsDigest`).
        // In a launch folder of its own (`LeadVault.newLaunchName`), never an earlier launch's: made, not written, here.
        let launchFolder = vault.runFolder(root: root, name: LeadVault.newLaunchName())
        let launch = codex
            ? try LeadLaunch.prepareCodex(root: root, task: slug, base: command, prompt: prompt, start: start, server: runtime.server,
                                          name: name, model: model, effort: effort, folder: launchFolder, cwd: folder,
                                          role: role, temporary: sessionTempRoot, toolTimeout: LeadDoneCheck.callTimeout(limit: workflow.doneCheckTimeout),
                                          write: false)
            : try LeadLaunch.prepare(role: role, root: root, task: slug, base: command, prompt: prompt,
                                     start: start, server: runtime.server, name: name, model: model, advisor: advisor, effort: effort, branch: branch,
                                     records: workflow.recordsDir, folder: launchFolder,
                                     cwd: folder, temporary: sessionTempRoot, home: claudeHome, teamPlugins: workflow.teamPlugins,
                                     listedPlugins: listPlugins(command: command, role: role),
                                     box: role == .verifier ? vault.sandboxPolicy(workflow, root: root, home: BranchRun.accountHome) : .success(.standard),
                                     auditLogs: auditLogs, pinModels: workflow.floor?.verifierDifferent == true, write: false)
        // Reserved with the vault, then placed whole (`LeadVault.placeLaunch`), and looked at again before the session
        // starts: its files come unheld as reserved; anything else a session wrote in the launch folders meanwhile holds,
        // and the launch with it (`checkConfig`'s refusal).
        let placed: Bool
        do { placed = try vault.placeLaunch(launch, root: root, name: launchFolder.lastPathComponent) } catch {
            throw Problem(text: "\(notStarted): its launch files weren't placed (\(error)).")
        }
        if placed { try checkConfig(not: notStarted, landed: launchFolder.lastPathComponent) }
        let grant: String
        do {
            grant = try vault.issue(role: role, root: root, task: slug, auditing: auditing, finder: finder, agent: codex ? .codex : nil,
                                    settings: launch.settingsDigest)
        } catch { throw Problem(text: "\(error)") }
        do {
            // The project's heavy_slots for its sessions' vs-heavy too.
            var environment = launch.environment
            if let slots = workflow.heavySlots { environment[TestLock.slotsVariable] = String(slots) }
            // And its test_timeout_min, when it sets one of its own, as vs-heavy's: no run holds a slot past it.
            if workflow.testTimeoutMinutes != LeadWorkflow().testTimeoutMinutes {
                environment[TestLock.timeoutVariable] = "\(Int(workflow.testTimeout.rounded(.up)))s"
            }
            // And its stall_min, likewise: vs-heavy stops a run that makes no progress that long ("off" for 0).
            if workflow.stallMinutes != LeadWorkflow().stallMinutes {
                environment[TestLock.stallVariable] = workflow.stall.map { "\(Int($0.rounded(.up)))s" } ?? "off"
            }
            let session = try runtime.spawn(cwd: folder, command: launch.command, env: environment, label: label,
                                            agent: codex ? Agent.codex.rawValue : Agent.claude.rawValue)
            LeadAdvance.startedWork()
            do { try vault.bind(grant, root: root, session: session) } catch {
                // A session without its role would run with no tools: it goes.
                try? runtime.kill(session)
                runtime.forget(session)
                throw error
            }
            // What this verifier was started on, kept where no session's box reaches (`LeadModelLaunches`): the only model
            // a refusal in its transcript may be kept for.
            if role == .verifier, !codex {
                let pinned = workflow.floor?.verifierDifferent == true ? model.map(WorkerLaunch.fullID) : model
                LeadModelLaunches(root: root).record(session: session, model: pinned)
            }
            // A worktree is a new folder to Claude: its trust question is answered for that folder (the user started the
            // lead in this repository), unless the lead says not to (a branch that brings its own settings).
            // Codex is told on its command line that the worktree is trusted (`LeadLaunch.prepareCodex`): it asks nothing.
            guard trust else { return session }
            if !codex { runtime.answerTrust(session: session, folder: folder) }
            if !toolsConnected(session, role: role) {
                if role == .verifier, !codex, let model,
                   let error = (try? runtime.sessions())?.first(where: { $0.id == session })?.apiError ?? runtime.exitedModelError(session),
                   let refused = AccountUsage.refusedModel(error), WorkerLaunch.family(of: refused) == WorkerLaunch.family(of: model) {
                    try? runtime.kill(session)
                    if let confirmModelRefusal {
                        LeadModelLaunches(root: root).recordRefusal(error: error, session: session, store: usageStore, now: usageClock(), confirm: confirmModelRefusal)
                    }
                    throw Problem(text: "\(slug)'s verifier ended at launch on \(model). Its transcript's last line reports a model error (unverified): \(Self.clip(error, 160))")
                }
                try? runtime.kill(session)
                let who = role == .worker ? "\(slug)'s worker" : "\(slug)'s \(finder == nil ? "verifier" : "finder")"
                throw Problem(text: "\(who) was ended: its vibeswitcher tools didn't connect within \(Int(toolsWait)) s of its start (its tool server "
                              + "never asked the session host which role its session holds), so it couldn't have reported, and its grant was withdrawn. "
                              + "Try again once; if it happens again, tell the user: Claude Code's MCP log for \(folder) says why "
                              + "(~/Library/Caches/claude-cli-nodejs/, mcp-logs-vibeswitcher).")
            }
            return session
        } catch {
            try? vault.revoke(grant, root: root)
            throw error
        }
    }

    /// Whether the session's tool server asked the session host who it is within `toolsWait` (see `launch`). True when
    /// that isn't waited for (0), or can't be told: a host that doesn't keep the time (an older one, no `boundAt`) or
    /// whose roster can't be read, or a role that went to another session meanwhile.
    private func toolsConnected(_ session: String, role: LeadLaunch.Role) -> Bool {
        guard toolsWait > 0 else { return true }
        let deadline = Date().addingTimeInterval(toolsWait)
        while true {
            guard let roster = try? vault.roster(root: root),
                  let entry = roster.first(where: { $0.session == session && $0.role == role && $0.holds }),
                  entry.boundAt != nil else { return true }
            if entry.toolsAt != nil { return true }
            guard Date() < deadline else { return false }
            Thread.sleep(forTimeInterval: toolsPoll)
        }
    }

    func audit(_ slug: String, restart: Bool = false, overrideUsage: Bool = false, overrideSlots: Bool = false,
                       expectedHead: String? = nil) throws -> MCPToolResult {
        if store.load().task(slug)?.claudeReaudit?.pending == true { return try startClaudeReaudit(slug, overrideSlots: overrideSlots, overrideUsage: overrideUsage) }
        if let task = store.load().task(slug), Self.settledStates.contains(task.status) { throw Self.settledRefusal(task, "Not audited") }
        // A verifier already at work on the branch's head is left to it: another would end it and throw its work away
        // (2026-10-27: audit(land-pr-1-host) ended the one auto_advance had started on that very head).
        if !restart, let running = try runningAudit(slug) { return MCPToolResult(text: running) }
        // Before anything is built or tested for it; `openAudit` looks again as the audit starts.
        if store.load().task(slug)?.auditHeld != nil { throw Problem(text: Self.auditHeldRefusal(slug, not: "Not audited, no verifier started")) }
        try checkBattery(not: "Not audited, no verifier started")
        // A worktree that left its branch goes back on it first (see putBackForAudit).
        let putBack = try store.load().task(slug).map { try putBackForAudit(slug, $0) } ?? ""
        // The task's own worktree (not whatever folder the board names) on the commit the branch is at now: that
        // commit is what this verifier's verdict covers.
        guard let task = store.load().task(slug), Worktrees.isWorktree(root: root, slug: slug), let head = branchHead(Worktrees.branch(slug)) else {
            throw Problem(text: "\(slug) has no worktree to check.")
        }
        if let expectedHead, head != expectedHead { throw Problem(text: "Not restarted: \(slug) moved since the interrupted audit at \(expectedHead.prefix(8)).") }
        // A passing verdict on this very commit with nothing Important open: another round would check the same code
        // again, for Nits at most (the working policy: no audit rounds without a concrete open concern; 2026-10-21, text
        // selection took four rounds and the picker card four tasks).
        // Unless the contract changed after its verifiers last heard: then this audit judges what changed since the
        // version that verdict judged (`StaleVerdict`), on the same commit.
        let verdict = vault.verdict(root: root, task: slug)
        // Only a verdict that let it merge (passing, or failed only on findings the lead dismissed): one that failed
        // otherwise judged nothing to narrow a re-audit to, and this audit checks the whole branch as ever.
        let stale = verdict.flatMap { verdict in
            verdict.commit == head && (verdict.passes || verdict.dismissed(in: vault.audits(root: root, task: slug)) != nil || acceptedException(task, verdict) != nil) ? Self.staleVerdict(task) : nil
        }
        if let verdict, verdict.passes, verdict.commit == head, stale == nil,
           hold(slug, vault.audits(root: root, task: slug), head: head).isEmpty {
            throw Problem(text: "Not audited: \(slug)'s audit at \(head.prefix(8)) passed (complete, clean) with no Important finding open, and its branch "
                          + "hasn't moved since, so another audit would check the same commit again. merge(\(slug)) when nothing holds it back; "
                          + "Nits don't need a round. A concrete problem it missed: have the worker fix it and commit, then audit the new commit.")
        }
        let workflow = self.workflow
        let upToDate = try checkUpToDate(slug, head: head, base: workflow.base)
        let behind = upToDate.said
        // Not on a Mac every project's teams already load: the task's own worker (done) and earlier verifier aren't
        // counted, the verifier takes their place.
        let sessions = try hostSessions("whether the Mac has room for a verifier isn't known; no verifier was started")
        // No more of this project's audits at once than heavy_slots (`claimAuditStart`): its place is held through its
        // build and test run, until its verifier is on the board.
        try claimAuditStart(slug, workflow: workflow, sessions: sessions, override: overrideSlots, not: "Not audited, no verifier started")
        defer { auditStarted(slug) }
        let mac = try macLoad(sessions, except: Worktrees.path(root: root, slug: slug),
                              refused: "whether the Mac has room for a verifier isn't known; no verifier was started")
        // The finders' number and their Nits' cap as the lead set them, not as a worker rewrote them; and the models the
        // audit picks from (`auditPick`), so an unaccepted verifier_model never chooses who reviews this commit (the
        // independent review of 2026-11-29, round 2).
        try checkSettings(workflow, not: "Not audited, no verifier started", keys: ["audit_finders", "audit_nit_cap", "security_audit_model", "codex_verifier", "verifier_model"])
        _ = accountUsage(sessions: sessions)
        let security = Self.securityReason(root: root, head: head, workflow: workflow, raised: task.riskRaised)
        checkAuditQuotas(workflow, task: task, security: security != nil)
        try checkRequestedMythos(workflow, task: task, security: security != nil)
        let codex = !overrideUsage && codexVerifierFallback(workflow, task: task, security: security != nil, sessions: sessions)
        // Several finders, or a merged result to test: the audit itself runs init_command and test_command as the lead
        // first (a scratch home is no boundary), so every guard rail must be the lead's, as for merge.
        if codex || workflow.findersInForce > 1 || upToDate.merged != nil {
            try checkSettings(workflow, not: "Not audited, nothing built or tested, no " + (workflow.findersInForce > 1 ? "finder" : "verifier") + " started")
        }
        let finders = workflow.findersInForce
        if let refusal = macRefusal(mac, not: "No verifier started", what: "audit(\(slug))", need: finders) { throw Problem(text: refusal) }
        // The team's refusals kept first: one at the Fable limit moves the audit to another model (`auditModel`).
        _ = accountUsage(sessions: sessions)
        // A sensitive or security branch is audited on security_audit_model (where the floor allows it).
        guard let pick = auditPick(workflow, task: task, security: security != nil) else {
            // Every model is one the floor keeps this audit off: held, and the user asked, never run on one of those.
            let why = workersBasis(task, projectDefault: runtime.workerModel(root: root), workflow: workflow).text
            throw Problem(text: "Not audited, no verifier started: \(why), with the task's own model, and no model is left. "
                          + askWhichModelAudits(task, head: head))
        }
        let verifierModel = pick.model
        let fallback = security != nil && LeadReviewFloor.sameModel(workflow.securityAuditModel, AccountUsage.heldBackFamily)
            && !LeadReviewFloor.sameModel(verifierModel, workflow.securityAuditModel)
            ? auditFableFallback(accountUsage(sessions: nil), now: usageClock())?.fableHeldBack(now: usageClock()) : nil
        // Under a floor that keeps audits off the workers' model, what their model was judged by (`WorkerLaunch.basis`):
        // in the audit's reply and its progress line, so why a model was passed over can be seen.
        let basis = workflow.floor?.verifierDifferent == true ? workersBasis(task, projectDefault: runtime.workerModel(root: root), workflow: workflow).text : nil
        // A sensitive or security audit that doesn't run on security_audit_model is said, with why: on the reply, the
        // progress log and, once per refusal record, to the user.
        let offSecurity = security != nil && !codex ? securityModelNotice(workflow, model: verifierModel, task: slug, heldFable: fallback != nil) : nil
        // Always the model the session is started on (`launch`'s --model): what the reply says is what ran.
        let allowanceUpdate = codex ? nil : pick.allowance.map { Self.modelAllowanceUpdate($0, task: slug) }
        let allowanceNotice = allowanceUpdate.map { " " + $0.body } ?? ""
        let modelNotice = allowanceNotice + (offSecurity?.text ?? "") + (fallback.map { " on \(verifierModel) in Fable's place: Fable held back until \(UsageLimit.resetText(AccountUsage.ends($0)))" }
                           ?? (basis == nil ? " on \(verifierModel)" : ""))
            + (basis.map { " (on \(verifierModel): \($0))" } ?? "")
        // Near one of the account's usage limits on the audits' model: a verifier started now would stop mid-audit at it.
        let instead = security == nil ? "audit on another model (configure verifier_model, e.g. opus)"
            : "let it wait: this sensitive or security audit runs on \(verifierModel) under the review floor"
        if !codex, !overrideUsage, let refusal = usageRefusal(model: verifierModel, sessions: sessions, not: "Not audited, no verifier started",
                                                      what: "audit(\(slug))", instead: instead, forAudit: true) {
            let codexWait = workflow.codexVerifier == .fallback && codexWorkers
                ? " Codex fallback is waiting too: " + UsageRouting.codex(codexUsage.read(now: usageClock()), now: usageClock()).text + "." : ""
            throw Problem(text: refusal + codexWait)
        }
        // Each finder is a session of its own: the Mac must have room for all of them.
        let limits = macLimits()
        if finders > 1, mac.sessions + finders > limits.maxSessions {
            let room = max(0, limits.maxSessions - mac.sessions)
            roomWaits.record(root: root, what: "audit(\(slug))", need: finders, auto: LeadAdvance.isAutomatic)
            throw Problem(text: "Not audited, no finder started: audit_finders is \(finders), and mac_max_sessions leaves room for \(room) more session\(room == 1 ? "" : "s") now "
                          + "(each finder is one, counted with every project's workers and verifiers). Now: \(Self.sessionText(mac, limits, root: root)). "
                          + "Set audit_finders lower with configure (1 is one verifier), or audit again once sessions have ended. " + LeadPrompts.retryWhenWoken)
        }
        // Settings, hooks or MCP servers the branch brings would run in the verifier: it starts with project settings
        // off (see LeadLaunch), and VibeSwitcher doesn't say yes to Claude's trust question for that folder. What the
        // branch's commits change counts (what would merge), and what Claude reads there uncommitted (see localAgentConfig);
        // any other untracked file (a bench's scratch home, .claude/ and all) is a leftover: it doesn't merge, and cleanup
        // removes the worktree, so the worker names it in its report instead of an rm that could wait on a prompt.
        let committed = Worktrees.committedAgentConfig(root: root, slug: slug, base: workflow.base)
        let local = Worktrees.localAgentConfig(root: root, slug: slug)
        let config = Array(Set(committed + local)).sorted()
        let leftovers = Worktrees.leftovers(root: root, slug: slug)
        // A re-audit checks the open findings and the diff since the commit the last audit covered, not everything again.
        let ledger = vault.audits(root: root, task: slug)
        let recheck = ledger.flatMap { ledger in ledger.isReaudit ? reaudit(ledger, slug: slug, head: head) : nil }
        // A passing verdict on this commit that judged an older contract: this one judges what changed since.
        let amendedScope = stale.map { LeadPrompts.ContractReaudit(judged: $0.judged, current: $0.current, commit: head, changes: $0.changes) }
        // Named before its grant goes to the new one.
        let noTools = noToolsBefore(task, .verifier, sessions: sessions)
        let room = makeRoom(task, head: head, need: finders, limits: limits)
        let session: String
        var panel: LeadAuditPanel?
        var merged = upToDate.merged
        let earlier: String
        // The audit starts here (a merged result's test run is part of it): its wait ends, its time begins.
        let auditStart = Date().timeIntervalSince1970
        // An audit that didn't start after all is no audit an exception came too late for.
        var launched = false
        defer { if !launched { closeOpening(slug, since: auditStart) } }
        if finders > 1 {
            let started = try startFinders(finders, task: task, head: head, merged: merged, workflow: workflow, recheck: recheck, amended: amendedScope,
                                           trust: config.isEmpty, expectedHead: expectedHead, model: verifierModel, codex: codex)
            (panel, earlier) = (started.0, started.1)
            session = started.0.sessions[0]
        } else {
            let hostRun = codex ? try auditRun(slug, commit: merged?.commit ?? head, workflow: workflow, not: "no verifier started") : nil
            // Behind the base where it matters: its tests run once on the merged result, which the verifier reads.
            if let commit = merged?.commit {
                let run = try hostRun ?? auditRun(slug, commit: commit, workflow: workflow, not: "no verifier started")
                merged?.logs = run.logs
                merged?.run = run.outcome.text
                try? store.appendProgress("Audit of \(slug) at \(head.prefix(8)) tested its merged result \(commit.prefix(8)) onto \(workflow.base): \(run.outcome.text)")
            }
            if let expectedHead, branchHead(Worktrees.branch(slug)) != expectedHead {
                throw Problem(text: "Not restarted: \(slug) moved since the interrupted audit at \(expectedHead.prefix(8)).")
            }
            // Notes as they are now: a merged result's test run may have taken minutes since `task` was read.
            let opened = try openAudit(slug, head: head, not: "Not audited, no verifier started")
            earlier = try endEarlierVerifiers(task, not: "Not audited, no verifier started")
            session = try launch(.verifier, task: slug, name: "verify-\(slug)", in: Worktrees.path(root: root, slug: slug),
                                 label: "Verifier: \(task.title)", trust: config.isEmpty,
                                 prompt: LeadPrompts.verifier(task: task, root: root, workflow: workflow, reaudit: recheck, amended: amendedScope, merged: merged,
                                                              notes: leadNotes(opened), report: doneReport(task, head: head),
                                                              guide: LeadRisk.reviewGuide(root: root, base: workflow.base),
                                                              security: security, codexRun: hostRun),
                                 start: "Verify the task now, then call submit_audit.", model: codex ? nil : verifierModel, auditing: head,
                                 agent: codex ? .codex : .claude, auditLogs: merged?.logs ?? [])
        }
        try store.update { board in
            guard let index = board.taskIndex(slug) else { return }
            board.tasks[index].verifier = session
            board.tasks[index].panel = panel
            // The contract their brief was written from: an update_task from here on is sent to them (sendContractChange).
            board.tasks[index].auditBrief = LeadAuditBrief(version: task.contractRevision, contract: task.contract)
            board.tasks[index].launched(panel?.sessions ?? [session], on: codex ? Self.codexMarker(nil) : verifierModel)
            board.tasks[index].noteWaits { $0.auditStarted(at: auditStart, sessions: panel?.sessions.count ?? 1) }
            // A kept task stays kept through a new audit: what holds it back hasn't changed.
            if ![.kept, .folded, .abandoned, .reverted].contains(board.tasks[index].status) { board.tasks[index].status = .review }
            board.tasks[index].evidence = nil
            if let allowanceUpdate { board.updates.append(allowanceUpdate) }
        }
        launched = true
        if let allowanceUpdate { try? store.appendProgress(allowanceUpdate.body) }
        if let offSecurity { postSecurityModelNotice(offSecurity, workflow: workflow, model: verifierModel, task: slug, head: head) }
        // The audit's line in the progress log says what the workers' model was judged by, as its reply does.
        if let basis { try? store.appendProgress("Audit of \(slug) on \(verifierModel): \(basis).") }
        // An update_task while it started went to no verifier yet (the board named none, or the one before): sent now.
        let amended = sendContractChange(slug).map { " " + $0 } ?? ""
        // The verifier is up: its worker, idle since its done report, needn't hold a Mac slot through the audit.
        let released = amended + (releaseWorker(slug).map { " " + $0.text } ?? "")
        let flagged: String
        if !committed.isEmpty {
            flagged = " The branch changes Claude's settings or instructions (\(config.prefix(5).joined(separator: ", "))\(config.count > 5 ? ", …" : "")): the verifier runs with project settings off, and VibeSwitcher didn't answer its trust question; tell the user it waits for them to decide, and have the verifier look hard at those files."
        } else if !local.isEmpty {
            flagged = " The worktree holds Claude settings or instructions that aren't committed (\(local.prefix(5).joined(separator: ", "))\(local.count > 5 ? ", …" : "")), which Claude reads when it starts there: the verifier runs with project settings off, and VibeSwitcher didn't answer its trust question; tell the user it waits for them to decide, and have the worker remove them."
        } else {
            flagged = ""
        }
        let round = recheck.map { recheck in
            let covers: String
            switch recheck.scope {
            case .since: covers = "the diff since \(recheck.since.prefix(8)) only"
            case .ownFiles: covers = "the branch's own files since \(recheck.since.prefix(8)) only (it merged \(workflow.base) in since)"
            case .wholeBranch(let same): covers = "the whole branch (\(same ? "the commit audited before, again" : "\(recheck.since.prefix(8)) is no longer in its history"))"
            }
            return " It's a re-audit (round \(recheck.round)): the verifier checks the \(recheck.open.count) open finding\(recheck.open.count == 1 ? "" : "s") and \(covers)."
        } ?? ""
        let cap = (ledger?.reconsider == true ? " " + Self.reconsiderText(ledger!, of: slug) : "")
            + (stale.map { " Its passing audit at \(head.prefix(8)) \($0.text): this one judges " + ($0.changes == nil ? "the whole of v\($0.current) (v\($0.judged)'s text isn't on record)." : "only what changed since v\($0.judged).") } ?? "")
        let tested = merged.map { " One build and test run of its merged result \($0.commit.prefix(8)) came first, and the verifier reads its logs (\($0.run ?? "")): \($0.logs.joined(separator: ", "))." } ?? ""
        if let panel {
            return MCPToolResult(text: noTools + putBack + behind + room + earlier + "\(panel.size) finders started on \(slug) (checking \(head.prefix(8)))\(modelNotice): " + Self.focusesText(panel.focuses) + ". "
                                 + "One build and test run\(merged.map { " of its merged result \($0.commit.prefix(8))" } ?? "") came first, and every finder reads its logs (\(panel.run)): \(panel.logs.joined(separator: ", ")). "
                                 + "Their findings are voted into one verdict, which arrives as a message once all \(panel.size) have submitted.\(round)\(flagged)\(Self.leftoversText(leftovers))\(cap)" + released)
        }
        return MCPToolResult(text: noTools + putBack + behind + room + earlier + "\(codex ? "Codex verifier" : "Verifier") started on \(slug) (checking \(head.prefix(8)))\(codex ? "" : modelNotice). Its verdict arrives as a message.\(tested)\(round)\(flagged)\(Self.leftoversText(leftovers))\(cap)" + released)
    }

    /// What audit's reply says of the task's audit still at work on its branch's head: the verifiers it waits on
    /// (see `awaitedVerifiers`), none of which has submitted, ended or had its agent quit, on the commit the branch is
    /// at now; nil when there's none (no audit, one on an older commit, or one whose verifier has died), and audit
    /// starts a new one as before.
    private func runningAudit(_ slug: String) throws -> String? {
        guard let task = store.load().task(slug), task.evidence == nil, let head = branchHead(Worktrees.branch(slug)) else { return nil }
        let waiting = task.awaitedVerifiers
        guard !waiting.isEmpty else { return nil }
        // The commit they check: the panel's, or the verifier's grant's.
        let grant = vault.current(.verifier, root: root, task: slug)
        let commit = task.panel?.commit ?? (grant?.session == task.verifier ? grant?.auditing : nil)
        guard commit == head else { return nil }
        let sessions = try hostSessions("whether \(slug)'s verifier is still auditing isn't known; no verifier was started or ended")
        let roster = (try? vault.roster(root: root)) ?? []
        let submitted = Set(roster.filter { $0.submittedAt != nil }.map(\.session))
        if sessions.contains(where: { waiting.contains($0.id) && $0.usageLimit != nil }),
           limitedVerifierCanRestart(task, head: head, sessions: sessions) { return nil }
        for verifier in waiting {
            guard !submitted.contains(verifier), let info = sessions.first(where: { $0.id == verifier }), info.live,
                  runtime.agentEnding(info) == nil else { return nil }
        }
        let started = roster.first { $0.session == waiting[0] }?.boundAt ?? (grant?.session == waiting[0] ? grant?.issuedAt : nil)
        let since = started.map { " since \(LeadBoard.clock($0)) (\(PendingPrompt.minutes($0, now: Date())) ago)" } ?? ""
        let who = task.panel.map { "\($0.size) finders (\($0.progress); sessions \($0.sessions.joined(separator: ", ")))" } ?? "verifier (session \(waiting[0]))"
        return "Not started again: \(slug)'s \(who) \(task.panel == nil ? "is" : "are") already auditing \(head.prefix(8))\(since), the branch's head, "
            + "so it was left alone; its verdict arrives as a message. A new commit, or its verifier ending without a verdict, lets audit start "
            + "another; audit(\(slug), restart: true) ends it now and starts one on the same commit, throwing its work away."
    }

    /// Why an audit's verifiers get the security checklist (`LeadPrompts.securitySection`); nil when they don't. The
    /// branch touches sensitive_paths, the risk check raised it (a model raises only for security, secrets, stored data
    /// or other sessions; its triggers count for `securityKinds`), or its code changes permissions, spawns processes or
    /// deletes or rewrites files by the risk check's own patterns, on any audit: the lead's review audit too, which the
    /// risk check never reads (a-fix-s-regression was filed so, and its escapes were in a permissions list). Locks
    /// and threads alone are concurrency, not security. `patch`: the branch's `git diff -U0`, read only when needed.
    static func securityReason(sensitive: [String], raised: LeadRiskRaise?, patch: () -> String?) -> String? {
        if !sensitive.isEmpty { return "it touches sensitive_paths: " + LeadRisk.list(sensitive) }
        if let raised, raised.byModel || securityKinds.contains(where: raised.reason.contains) {
            return "the risk check raised it: \(raised.reason)"
        }
        guard let patch = patch(), let flagged = LeadRisk.flagged(patch, kinds: securityKinds) else { return nil }
        return "it has code that \(flagged.what) (\(flagged.path): \(flagged.line))"
    }

    static let securityKinds = Set(LeadRisk.patterns.map(\.what).filter { $0 != "adds locks or threads" })

    /// `securityReason` for the branch at `head` in `root` (`sensitive`: the sensitive paths it touches, when known),
    /// as an audit gives it; scripts/verifier-eval.sh's replay too (vibeswitcher-mcp --verifier-prompt).
    public static func securityReason(root: String, head: String, workflow: LeadWorkflow, raised: LeadRiskRaise?, sensitive: [String]? = nil) -> String? {
        securityReason(sensitive: sensitive ?? sensitiveChanges(root: root, head: head, workflow: workflow), raised: raised, patch: {
            let patch = Git.run(["diff", "-U0", "--no-color", "\(workflow.base)...\(head)"], in: root)
            return patch.ok ? patch.output : nil
        })
    }

    /// `git diff --name-only` of `range` in `root` with both sides of each rename: git's rename detection (on by
    /// default, or by diff.renames) lists only a moved file's new path, so a file moved out of a strict or sensitive
    /// path would seem untouched.
    static func changedFiles(_ range: String, root: String) -> Git.Result {
        Git.run(["diff", "--name-only", "--no-renames", range], in: root)
    }

    /// The sensitive paths the branch changes from `base` to `head`.
    static func sensitiveChanges(root: String, head: String, workflow: LeadWorkflow) -> [String] {
        let changed = changedFiles("\(workflow.base)...\(head)", root: root).output.split(whereSeparator: \.isNewline).map(String.init)
        return changed.filter { path in workflow.sensitiveGlobs.contains { LeadWorkflow.matches(path, glob: $0) } }
    }

    /// The model this project's audits run on: verifier_model, or another than the workers' (see `LeadWorkflow.auditModel`).
    /// `task`: the task audited, whose own model (add_task's model) counts as the workers' under the floor. The workers'
    /// models are the floor's worker_model when the user set one, else the project's default (Claude Code's model:
    /// `LeadRuntime.workerModel`), and every family the host recorded for the task's and its members' launches
    /// (`workersBasis`): the record only ever adds. The lead's own model isn't one of them (the security architecture's
    /// open list). When they leave no model, the audit is held and the user asked (`auditChoice`).
    /// While Fable is held back (`AccountUsage.fableHeldBack`), the workers' model and the task's are the ones their
    /// sessions start on (opus in Fable's place), and the audit goes on the most capable model that isn't Fable and that
    /// the floor allows.
    /// The model its current worker was started on counts as the workers' too (a worker run on Opus while Fable was
    /// held back is never audited on Opus under that floor, the reset passed or not).
    /// `security`: the branch touches sensitive_paths or is flagged for security (`securityReason`): security_audit_model
    /// (Mythos unless set), where the floor allows it (see `LeadWorkflow.auditModel`). While Fable is refused, sensitive and security audits on it follow
    /// the same automatic fallback as other audits: the most capable other model the floor allows, even with no
    /// verifier_model set. At the reset the ordinary Fable preference applies again.
    func auditModel(_ workflow: LeadWorkflow, task: LeadTask? = nil, security: Bool = false) -> String {
        auditChoice(workflow, task: task, security: security) ?? LeadWorkflow.noneLeft
    }

    /// `auditModel`'s choice for an audit to start on: nil when the floor excludes every model and the user allowed
    /// none for the task at its branch's head (`auditPick`): the audit is held.
    func auditChoice(_ workflow: LeadWorkflow, task: LeadTask? = nil, security: Bool = false) -> String? {
        auditPick(workflow, task: task, security: security)?.model
    }

    /// The model, and the user's allowance it came from (`AuditAllowance`, their answer to `askWhichModelAudits`) when
    /// the floor left none: one for the task at exactly its branch's head now, used once (`audit` consumes it).
    func auditPick(_ workflow: LeadWorkflow, task: LeadTask? = nil, security: Bool = false) -> (model: String, allowance: AuditAllowance?)? {
        if let model = floorChoice(workflow, task: task, security: security) { return (model, nil) }
        // The vault takes it at the verifier's bind (`AuditAllowance.usedBy`): one taken isn't offered again.
        guard let task, let allowance = unusedAllowance(task),
              !accountUsage(sessions: nil).unavailableForAudit(now: usageClock()).contains(allowance.model) else { return nil }
        return (allowance.model, allowance)
    }

    private func unusedAllowance(_ task: LeadTask) -> AuditAllowance? {
        guard let allowance = vault.auditAllowance(root: root, task: task.slug), allowance.usedBy == nil,
              branchHead(Worktrees.branch(task.slug)) == allowance.commit else { return nil }
        return allowance
    }

    private func securityModelNotice(_ workflow: LeadWorkflow, model verifierModel: String, task slug: String,
                                     heldFable: Bool) -> (text: String, record: AccountUsage.Limit?)? {
        guard !LeadReviewFloor.sameModel(verifierModel, workflow.securityAuditModel) else { return nil }
        let now = usageClock()
        let record = accountUsage(sessions: nil, now: now).unavailableRecords(now: now)
            .first { $0.model == AccountUsage.family(workflow.securityAuditModel) }
        let why: String
        if let record {
            why = "Claude refused \(workflow.securityAuditModel) for this login (kept off audits until \(UsageLimit.resetText(AccountUsage.ends(record))); "
                + "audit(\(slug), retry_refused_models: true) tries it again)"
        } else if let family = AccountUsage.family(workflow.securityAuditModel),
                  auditEvidence.quotaHeld(family, global: false, account: usageStore.activeAccount()?.id, now: now) == true {
            why = "the independent provider check confirmed a usage limit on " + family
        } else if AccountUsage.family(workflow.securityAuditModel) == "mythos",
                  accountUsage(sessions: nil, now: now).unavailableForAudit(now: now).contains("mythos") {
            why = "there is no confirmed Mythos access for this login"
        } else if heldFable {
            why = "Fable is held back"
        } else if let hold = confirmedAuditHold(workflow.securityAuditModel, usage: accountUsage(sessions: nil, now: now), now: now) {
            why = "the independent provider check confirmed " + hold.label
        } else if workflow.floor?.verifierDifferent == true {
            why = "the review floor keeps audits off the workers' models, and the task's, which \(workflow.securityAuditModel) is among"
        } else {
            why = "\(workflow.securityAuditModel) is held back by a usage limit on it (status's account usage line has it)"
        }
        return (" This is a sensitive or security audit: it should run on \(workflow.securityAuditModel) (security_audit_model) and runs on \(verifierModel) because \(why).", record)
    }

    private func postSecurityModelNotice(_ offSecurity: (text: String, record: AccountUsage.Limit?), workflow: LeadWorkflow,
                                         model verifierModel: String, task slug: String, head: String) {
        try? store.appendProgress("Sensitive audit of \(slug) on \(verifierModel), not \(workflow.securityAuditModel):" + offSecurity.text.replacingOccurrences(of: " This is a sensitive or security audit:", with: ""))
        // Tell this project's user once for each login's refusal.
        let noticeKey = offSecurity.record.map { "off-security|\($0.account ?? "")|\($0.model ?? "")|\(Int($0.at))" }
            ?? "off-security|\(usageStore.activeAccount()?.id ?? "")|\(slug)|\(head)|\(verifierModel)"
        if LeadModelLaunches(root: root).tell(noticeKey) {
            let update = LeadUpdate(title: "Sensitive audits are off \(workflow.securityAuditModel)",
                                    body: "\(slug)'s audit runs on \(verifierModel), not \(workflow.securityAuditModel) (security_audit_model):" + offSecurity.text.replacingOccurrences(of: " This is a sensitive or security audit:", with: ""))
            try? store.update { board in board.updates.append(update) }
        }
    }

    private static func modelAllowanceUpdate(_ allowance: AuditAllowance, task: String) -> LeadUpdate {
        return LeadUpdate(title: "Audit of \(task) used the one-commit model allowance",
                   body: "The different-model floor could not be kept. You allowed \(allowance.model) for this commit because every eligible model was excluded.")
    }

    func needsMythosCheck(_ workflow: LeadWorkflow, task: LeadTask, security: Bool) -> Bool {
        guard probeModelAccess != nil else { return false }
        let requested = AccountUsage.family(security ? workflow.securityAuditModel : workflow.verifierModel) == "mythos"
        guard requested || workflow.floor?.verifierDifferent == true else { return false }
        if !requested, let choice = floorChoice(workflow, task: task, security: security),
           confirmedAuditHold(choice, usage: accountUsage(sessions: nil), now: usageClock())?.model == nil { return false }
        if workflow.floor?.verifierDifferent == true {
            let floor = vault.auditEligibility(root: root, task: task.slug) { _ in .usable }
            guard floor?.contains(where: { $0.0 == "mythos" && $0.1 == .free }) == true
                    || unusedAllowance(task)?.model == "mythos" else { return false }
        }
        let now = usageClock()
        let usage = accountUsage(sessions: nil, now: now)
        return usage.unavailableForAudit(now: now).contains("mythos") && !usage.unavailableModels(now: now).contains("mythos") && auditEvidence.quotaHeld("mythos", global: false, account: usage.account, now: now) != true
    }

    private func checkRequestedMythos(_ workflow: LeadWorkflow, task: LeadTask, security: Bool) throws {
        guard needsMythosCheck(workflow, task: task, security: security), let probeModelAccess else { return }
        let now = usageClock()
        let account = usageStore.activeAccount()?.id
        let access = probeModelAccess("mythos")
        if let account, usageStore.activeAccount()?.id == account, access != .inconclusive {
            let at = now.timeIntervalSince1970
            if access == .limited {
                auditEvidence.noteQuota(true, model: "mythos", account: account, now: now)
                return
            }
            if access == .usable {
                auditEvidence.noteAccess(account: account, now: now)
                for global in [false, true] { auditEvidence.noteQuota(false, model: "mythos", global: global, account: account, now: now) }
                return
            }
            if usageStore.record([AccountUsage.unavailable("mythos", at: at, account: account)], now: now, observe: { _ in }) { return }
        }
        let text: String
        if account == nil {
            text = "The host could not establish Mythos access because it cannot identify the active Claude login. Use /login in Claude Code on this node, then retry audit(\(task.slug))."
        } else if usageStore.activeAccount()?.id != account {
            text = "The Claude login changed during the Mythos check. Retry audit(\(task.slug)) under the intended login."
        } else {
            text = "The host could not establish Mythos access for this login with user and project settings disabled. Run claude --setting-sources '' --model mythos to check access, then retry audit(\(task.slug))."
        }
        throw Problem(text: "No verifier started. " + auditHold(task, reason: text))
    }

    private func floorChoice(_ workflow: LeadWorkflow, task: LeadTask?, security: Bool) -> String? {
        let launched = task.flatMap { task in task.worker.flatMap { task.launchedModels?[$0] } }
            .flatMap { $0.isEmpty || $0.hasPrefix("codex") ? nil : $0 }
        // A re-rolled task's Fable counts as its own model (`LeadTask.intendedModel`).
        let taskModel = task?.intendedModel
        let now = usageClock()
        let account = accountUsage(sessions: nil, now: now)
        let usage = auditFableFallback(account, now: now)
        let refused = account.unavailableForAudit(now: now)
        // worker_model, else the project's default (as a worker would start on it now: Opus in Fable's place while Fable
        // is held back), and what the host recorded for the task's launches.
        let projectDefault = runtime.workerModel(root: root)
        let workers = workersBasis(task, projectDefault: projectDefault, workflow: workflow, fallback: usage?.startModel(projectDefault, now: now)).workers
        let effectiveTask = launched == nil ? usage?.startModel(taskModel, now: now) ?? taskModel : taskModel
        var chosen = workflow.auditModelChoice(workerModel: workers.first ?? nil, moreWorkers: Array(workers.dropFirst()), taskModel: effectiveTask,
                                               launchedModel: launched, heldBack: usage == nil ? nil : AccountUsage.heldBackFamily, security: security,
                                               refused: refused)
        if workflow.floor?.verifierDifferent == true, let task {
            guard let choices = vault.auditEligibility(root: root, task: task.slug, explicit: chosen, probe: { model in
                if refused.contains(model) { return .refused }
                if confirmedAuditHold(model, usage: account, now: now)?.model != nil { return .limited }
                return .usable
            }) else { return nil }
            let state = choices.first { $0.0 == WorkerLaunch.family(of: chosen) }?.1
            // A confirmed quota may still route to Codex or wait for reset below. A bind exclusion never can.
            if state != .free {
                let independent = choices.first { $0.1 == .free }?.0
                if independent != nil || state != .limited { chosen = independent }
            }
        }
        guard let chosen, workflow.codexVerifier == .fallback || usage != nil, confirmedAuditHold(chosen, usage: account, now: now)?.model != nil else { return chosen }
        // Preserve verifier_model while it has room. At a limit, try the remaining Claude models in capability
        // order before Codex, keeping the same exclusions as the choice (every workers' model, the task's, its worker's).
        let different = workflow.floor?.verifierDifferent == true
        let excluded = workers.map(LeadReviewFloor.workersModel)
        return ["fable", "opus", "sonnet"].first { model in
            !refused.contains(model) && (!different || !LeadWorkflow.excluded(model, workers: excluded, taskModel: effectiveTask, launchedModel: launched))
                && confirmedAuditHold(model, usage: account, now: now) == nil
        } ?? chosen
    }

    /// Expose the same recovery instruction on the user's card and in the lead's tool reply.
    private func auditHold(_ task: LeadTask, reason: String) -> String {
        if let question = try? store.update({ board -> LeadQuestion? in
            guard !board.questions.contains(where: { $0.isOpen && $0.task == task.slug && $0.text == reason }) else { return nil }
            return board.ask(reason, options: [], priority: .important, whyNow: nil, proposal: nil, decideIn: nil, task: task.slug)
        }) { NodeQuestionPost.post(question, op: .post, root: root, vault: vault) }
        return reason
    }

    /// The floor left no model for `task`'s audit at `head`: the user is asked which may audit it (once while the
    /// question is open), each option "Audit <task> at <head's 12> on <model>", and the vault told the question is the
    /// audit's (`AuditOffer`): only an answer to it, recorded by the app, allows a model, for that commit, once. What to
    /// say.
    func askWhichModelAudits(_ task: LeadTask, head: String) -> String {
        let short = String(head.prefix(12))
        // Not a model this login was refused at launch, nor the held-back one: an answer naming one couldn't start an audit.
        let now = usageClock()
        let usage = accountUsage(sessions: nil, now: now)
        let account = usage.account
        let choices = vault.auditEligibility(root: root, task: task.slug) { model in
            if usage.unavailableModels(now: now).contains(model) { return .refused }
            if confirmedAuditHold(model, usage: usage, now: now) != nil ||
                auditEvidence.quotaHeld(model, global: false, account: account, now: now) == true { return .limited }
            if model == "mythos", account == nil { return .inconclusive }
            return probeModelAccess?(model) ?? .inconclusive
        }
        let retry = "Retry audit(\(task.slug), retry_refused_models: true) after checking this login's model access."
        let details = choices?.map { "\($0.0) (\($0.1.reason))" }.joined(separator: ", ") ?? ""
        if let hold = LeadVault.allowanceHold(choices, root: root, task: task.slug) {
            return auditHold(task, reason: hold)
        }
        guard account == usageStore.activeAccount()?.id else { return auditHold(task, reason: "The login changed during the check. " + retry) }
        let options = (choices ?? []).compactMap { model, state in state == .worker ? "Audit \(task.slug) at \(short) on \(model)" : nil }
        guard !options.isEmpty else { return auditHold(task, reason: "No eligible worker model for this commit: \(details). " + retry) }
        let unavailable = (choices ?? []).filter { $0.1 != .worker }.map { "\($0.0) (\($0.1.reason))" }
        let omitted = unavailable.isEmpty ? "" : " These can't be started now: " + unavailable.joined(separator: ", ") + "."
        let question = "Audit \(task.slug) at \(short): the review floor leaves no independent model." + omitted
            + "\nA sensitive audit on a model its worker also used has less independent review. The provider was checked with user and project settings disabled. Answer here to allow one model for this commit only."
        let digest = AuditOffer.questionDigest(text: question, options: options)
        let asked: LeadQuestion
        var new = false
        // Asked once while open: only a question this audit made and the vault holds its offer for, at this commit, as
        // asked (never one found by its words: a lead could have written those first).
        if let open = store.load().questions.first(where: { question in
            question.isOpen && question.task == task.slug
                && vault.auditOffer(root: root, question: question.id).map { $0.commit == head && $0.digest == digest } == true
                && AuditOffer.questionDigest(text: question.text, options: question.options) == digest
        }) {
            asked = open
        } else {
            new = true
            guard let made = try? store.update({ board in
                board.ask(question, options: options, priority: .important, whyNow: nil, proposal: nil, decideIn: nil, task: task.slug)
            }) else { return "The question couldn't be put on the board: ask again by auditing again." }
            asked = made
        }
        // The vault told first, so the card the node draws for it finds the offer (its facts).
        do { try vault.offerAuditModels(root: root, task: task.slug, commit: head, question: asked.id, digest: digest) } catch {
            let reason = "The vault did not accept the audit question for this commit (\(error)). Retry audit(\(task.slug)) to request a current card."
            if new { _ = try? store.update { try $0.withdraw(asked.id, reason: reason) } }
            return auditHold(task, reason: reason)
        }
        if new { NodeQuestionPost.post(asked, op: .post, root: root, vault: vault) }
        return "The user is asked which model may audit it (\(asked.short)): the audit waits for their answer. Once they answer, audit again."
    }

    /// The model `task`'s audit at `head` runs on, as `audit` picks it: security_audit_model for a sensitive or security branch where
    /// the floor allows (`securityReason`), else `auditModel`'s. What auto_advance checks usage on before it starts one.
    func auditModel(_ workflow: LeadWorkflow, task: LeadTask?, head: String) -> String {
        let security = task.map { Self.securityReason(root: root, head: head, workflow: workflow, raised: $0.riskRaised) != nil } ?? false
        return auditModel(workflow, task: task, security: security)
    }

    /// Codex is the last fallback: no eligible Claude verifier model has room, and Codex's own account does.
    func codexVerifierFallback(_ workflow: LeadWorkflow, task: LeadTask?, security: Bool, sessions: [LeadSessionInfo]? = nil) -> Bool {
        guard workflow.codexVerifier == .fallback, codexWorkers else { return false }
        _ = accountUsage(sessions: sessions)
        return confirmedAuditHold(auditModel(workflow, task: task, security: security), usage: accountUsage(sessions: nil), now: usageClock()) != nil
            && UsageRouting.codex(codexUsage.read(now: usageClock()), now: usageClock()).room
    }

    /// A halted Claude verifier can be replaced once either another eligible Claude model or Codex has room.
    func limitedVerifierCanRestart(_ task: LeadTask, head: String, sessions: [LeadSessionInfo]) -> Bool {
        _ = accountUsage(sessions: sessions)
        let sensitive = Self.securityReason(root: root, head: head, workflow: workflow, raised: task.riskRaised) != nil
        if needsMythosCheck(workflow, task: task, security: sensitive) { return true }
        checkAuditQuotas(workflow, task: task, security: sensitive)
        let model = auditModel(workflow, task: task, security: sensitive)
        return usageHold(model: model, sessions: nil) == nil
            || codexVerifierFallback(workflow, task: task, head: head, sessions: sessions)
    }

    func codexVerifierFallback(_ workflow: LeadWorkflow, task: LeadTask?, head: String, sessions: [LeadSessionInfo]? = nil) -> Bool {
        let security = task.map { Self.securityReason(root: root, head: head, workflow: workflow, raised: $0.riskRaised) != nil } ?? false
        return codexVerifierFallback(workflow, task: task, security: security, sessions: sessions)
    }

    /// The trusted verdict's agent survives cleanup. A Codex merge that touches sensitive_paths, or whose task a Codex
    /// worker worked on (so Codex never has the only say on its own work), also retains a Claude review obligation.
    func noteCodexMerge(_ task: inout LeadTask, head: String, onto: String, workflow: LeadWorkflow, auditor: Agent?) {
        guard auditor == .codex else { return }
        task.merged?.agent = .codex
        var before = workflow
        before.baseBranch = onto
        let sensitive = Self.sensitiveChanges(root: root, head: head, workflow: before)
        let codexWorked = task.workerAgent == .codex || task.codexWorked == true
        guard !sensitive.isEmpty || codexWorked else { return }
        let baseline = Git.run(["merge-base", onto, head], in: root)
        // Both are known commits of a successfully tested merge. An unreadable baseline keeps the obligation.
        // A Codex-worked branch touching no sensitive_paths can still be a security one (`securityReason`).
        let security = Self.securityReason(root: root, head: head, workflow: before, raised: task.riskRaised, sensitive: sensitive) != nil
        task.claudeReaudit = LeadClaudeReaudit(head: head, base: baseline.ok ? baseline.output : onto,
                                             model: auditModel(workflow, task: task, security: security), sensitive: sensitive,
                                             codexWorked: codexWorked ? true : nil)
    }

    /// A post-merge Claude check is independent of auto_advance and never reopens or re-merges the task.
    /// Its pinned baseline is from before merge: diffing against today's base would hide the code already landed.
    func startClaudeReaudit(_ slug: String, overrideSlots: Bool = false, overrideUsage: Bool = false) throws -> MCPToolResult {
        try exclusively("claude-reaudit-\(slug)") {
            guard let task = store.load().task(slug), let followup = task.claudeReaudit, followup.pending, task.merged != nil else {
                throw Problem(text: "No pending post-merge Claude re-audit on \(slug).")
            }
            try checkBattery(not: "No post-merge Claude verifier started")
            let workflow = self.workflow
            try checkSettings(workflow, not: "No post-merge Claude verifier started")
            let sessions = try hostSessions("whether the Mac has room for a Claude re-audit isn't known")
            _ = accountUsage(sessions: sessions)
            if let session = followup.session, followup.evidence == nil,
               let info = sessions.first(where: { $0.id == session }), info.live, info.usageLimit == nil,
               info.apiError.flatMap(AccountUsage.refusedModel) == nil, runtime.agentEnding(info) == nil {
                return MCPToolResult(text: "Post-merge Claude re-audit of \(slug) is already running (session \(session)).")
            }
            // Whether it's a security audit, decided once, as the merge noted it (`noteCodexMerge`: sensitive paths, or
            // `securityReason` on the pinned baseline: a raised risk, the risk model): its model and its prompt both by it.
            var pinned = workflow
            pinned.baseBranch = followup.base
            let security = followup.sensitive.isEmpty
                ? Self.securityReason(root: root, head: followup.head, workflow: pinned, raised: task.riskRaised, sensitive: [])
                : "it merged over sensitive_paths: " + followup.sensitive.joined(separator: ", ")
            checkAuditQuotas(workflow, task: task, security: security != nil)
            try checkRequestedMythos(workflow, task: task, security: security != nil)
            // Chosen now, as every audit is (`auditPick`: the vault's exclusions and the board's): never the noted text of a
            // choice that found none, nor a model the verifier's bind would refuse.
            guard let pick = auditPick(workflow, task: task, security: security != nil) else {
                let why = workersBasis(task, projectDefault: runtime.workerModel(root: root), workflow: workflow).text
                throw Problem(text: "No post-merge Claude verifier started: \(why), with the task's own model, and no model is left. "
                              + askWhichModelAudits(task, head: followup.head))
            }
            let model = pick.model
            let offSecurity = security == nil ? nil : securityModelNotice(workflow, model: model, task: slug, heldFable: auditFableFallback(accountUsage(sessions: nil), now: usageClock()) != nil &&
                LeadReviewFloor.sameModel(workflow.securityAuditModel, AccountUsage.heldBackFamily))
            let allowanceUpdate = pick.allowance.map { Self.modelAllowanceUpdate($0, task: slug) }
            if !overrideUsage, let refusal = usageRefusal(model: model, sessions: sessions, not: "No post-merge Claude verifier started",
                                          what: "audit(\(slug))", instead: "wait for Claude's reset", forAudit: true) { throw Problem(text: refusal) }
            // One of this project's audits too: within heavy_slots (`claimAuditStart`).
            try claimAuditStart(slug, workflow: workflow, sessions: sessions, override: overrideSlots, not: "No post-merge Claude verifier started")
            defer { auditStarted(slug) }
            let mac = try macLoad(sessions, except: Worktrees.path(root: root, slug: slug), judged: false)
            if let refusal = macRefusal(mac, not: "No post-merge Claude verifier started", what: "audit(\(slug))", need: 1) { throw Problem(text: refusal) }
            guard branchHead(Worktrees.branch(slug)) == followup.head, Worktrees.isWorktree(root: root, slug: slug) else {
                throw Problem(text: "Post-merge Claude re-audit of \(slug) needs its retained branch at \(followup.head.prefix(8)); it moved or its worktree is gone.")
            }
            let opened = try openAudit(slug, head: followup.head, not: "No post-merge Claude verifier started")
            _ = try endEarlierVerifiers(task, not: "No post-merge Claude verifier started")
            let ledger = vault.audits(root: root, task: slug)
            let known = ledger.map { ledger in
                "\nEarlier findings (give every open one its id and status in submit_audit; closed ones stay closed):\n"
                    + ledger.findings.map { "- \($0.id) [\($0.severity.rawValue), \($0.status.rawValue)] \($0.place): \($0.evidence)" }.joined(separator: "\n")
            } ?? ""
            let prompt = LeadPrompts.verifier(task: task, root: root, workflow: pinned, notes: leadNotes(opened),
                                              report: doneReport(task, head: followup.head), guide: LeadRisk.reviewGuide(root: root, base: workflow.base),
                                              security: security)
                + "\nThis is the independent post-merge Claude re-audit required after a Codex fallback verdict"
                + (followup.codexWorked == true ? " on a task Codex worked on" : "") + ". Review the whole change against the pinned baseline "
                + followup.base + ", not only the earlier findings. It is already merged: report Important findings to the lead through submit_audit; don't merge or change it." + known
            let session = try launch(.verifier, task: slug, name: "verify-\(slug)", in: Worktrees.path(root: root, slug: slug),
                                     label: "Verifier: \(task.title) (post-merge Claude re-audit)",
                                     trust: Worktrees.committedAgentConfig(root: root, slug: slug, base: followup.base).isEmpty
                                        && Worktrees.localAgentConfig(root: root, slug: slug).isEmpty,
                                     prompt: prompt, start: "Audit the merged task independently now, then call submit_audit.", model: model, auditing: followup.head)
            try store.update { board in
                guard let index = board.taskIndex(slug) else { return }
                board.tasks[index].verifier = session
                board.tasks[index].panel = nil
                board.tasks[index].auditBrief = LeadAuditBrief(version: task.contractRevision, contract: task.contract)
                board.tasks[index].claudeReaudit?.session = session
                board.tasks[index].claudeReaudit?.evidence = nil
                board.tasks[index].claudeReaudit?.limitedUntil = nil
                // Only the lead starts one that stopped after its endings (auto_advance leaves it): its count starts over.
                if followup.stopped { board.tasks[index].claudeReaudit?.endings = nil }
                board.tasks[index].launched([session], on: model)
                if let allowanceUpdate { board.updates.append(allowanceUpdate) }
            }
            if let allowanceUpdate { try? store.appendProgress(allowanceUpdate.body) }
            if let offSecurity { postSecurityModelNotice(offSecurity, workflow: workflow, model: model, task: slug, head: followup.head) }
            // auto_advance stopped watching it at its endings: it looks again (merged tasks get no verifier-death notice).
            if followup.stopped { LeadAdvance.nudge(root: root) }
            let allowanceNotice = allowanceUpdate.map { " " + $0.body } ?? ""
            return MCPToolResult(text: "Started post-merge Claude re-audit of \(slug) at \(followup.head.prefix(8)) on \(model)." + allowanceNotice + (offSecurity?.text ?? "") + " It stays merged; its verdict and Important findings go to the lead.")
        }
    }

    /// Codex's own model and effort for a session given none (config.toml's), for showing.
    var codexDefaults: (model: String?, effort: String?) { LeadLaunch.codexDefaults() }

    /// "Claude on opus, effort high, advisor fable"; "Codex on gpt-6.1-sol (config default), effort medium (config default)".
    /// `fallback`, `fallbackEffort`: what runs when the session was given none (nil: not known).
    static func runText(agent: LeadTask.WorkerAgent, run: LeadLaunch.Run, fallback: String?, fallbackEffort: String? = nil) -> String {
        let shown = agent == .codex ? "config default" : "its command's default"
        var run = run
        if run.effort == nil, let fallbackEffort { run.effort = "\(fallbackEffort) (\(shown))" }
        return "\(agent.name) on " + run.text(fallback: fallback.map { "\($0) (\(shown))" } ?? (agent == .codex ? "Codex's default model" : "Claude's default model"))
    }

    /// status's lines on what each running session of the team runs on (agent, model, effort, advisor), as each was
    /// started, and the lead's as workflow.md starts it now; empty when the host can't be read.
    func sessionRunLines(_ board: LeadBoard, _ sessions: [String: LeadSessionInfo]?, workflow: LeadWorkflow) -> [String] {
        guard let sessions else { return [] }
        let projectModel = runtime.workerModel(root: root)
        let codex = codexDefaults
        var lines: [String] = []
        for task in board.tasks {
            for member in task.members where sessions[member]?.live == true {
                guard let noted = task.launchedModels?[member] else { continue }
                let onCodex = noted == "codex" || noted.hasPrefix("codex:")
                let model = onCodex ? (noted.hasPrefix("codex:") ? String(noted.dropFirst("codex:".count)) : nil) : (noted.isEmpty ? nil : noted)
                let run = LeadLaunch.Run(model: model, advisor: task.launchedAdvisors?[member], effort: task.launchedEfforts?[member])
                let role = member == task.worker ? "worker" : task.panel.map { panel in
                    panel.sessions.firstIndex(of: member).map { $0 == 0 ? "verifier" : "finder \($0 + 1)" } ?? "verifier"
                } ?? "verifier"
                lines.append("- \(task.slug) \(role): " + Self.runText(agent: onCodex ? .codex : .claude, run: run,
                                                                     fallback: onCodex ? codex.model : projectModel,
                                                                     fallbackEffort: onCodex ? codex.effort : nil))
            }
        }
        let cap = Self.statusRunLines
        let shown = Array(lines.prefix(cap)) + (lines.count > cap ? ["- … and \(lines.count - cap) more"] : [])
        let lead = "lead (by lead_model now): " + Self.runText(agent: .claude, run: LeadLaunch.leadRun(workflow, defaultModel: projectModel,
                                                                                                         fableHeldBack: fableFallback() != nil),
                                                                fallback: projectModel)
        // Bounded: one line while no session of the team runs.
        guard !shown.isEmpty else { return ["Models: " + lead + "."] }
        return ["\nModels (each session as it started):", "- " + lead] + shown
    }

    /// The model a task's worker would start on now: its own or the project's (`workerModel`), Opus in Fable's place
    /// while Fable is held back.
    func startModel(for task: LeadTask) -> String? {
        let model = workerModel(for: task)
        return fableFallback()?.startModel(model, now: usageClock()) ?? model
    }

    /// " The worktree has 3 untracked files (12.0 KB), leftovers …: path (size), …", or "" for none.
    static func leftoversText(_ leftovers: [Worktrees.Leftover]) -> String {
        guard !leftovers.isEmpty else { return "" }
        let shown = 10, total = leftovers.reduce(Int64(0)) { $0 + $1.bytes }
        let list = leftovers.prefix(shown).map(\.text).joined(separator: ", ") + (leftovers.count > shown ? ", and \(leftovers.count - shown) more" : "")
        return " The worktree has \(leftovers.count) untracked file\(leftovers.count == 1 ? "" : "s") (\(Worktrees.Leftover.size(total))), leftovers that don't merge: "
            + "\(list). Leave them: the merge takes only commits and cleanup removes the worktree, so don't have the worker rm "
            + "them (a removal can wait on a permission prompt only the user answers). Scratch goes in its session's TMPDIR, "
            + "never the worktree; they don't change the audit."
    }

    /// "finder 1: contract and acceptance, finder 2: bugs and regressions".
    static func focusesText(_ focuses: [String]) -> String {
        focuses.enumerated().map { "finder \($0.offset + 1): \($0.element)" }.joined(separator: ", ")
    }

    /// An audit by `count` finders: one build and test run of `head` first (its logs kept per commit, so an audit
    /// of the same commit again reuses them), then each finder started with its focus and those logs, as one panel
    /// in the vault. A finder that fails to start ends the ones started before it. The task's earlier verifiers are
    /// ended first (see `endEarlierVerifiers`), and the panel comes with what audit's reply says of them.
    /// A branch behind the base where it matters is tested as it would land: `merged`'s commit, not `head`.
    private func startFinders(_ count: Int, task: LeadTask, head: String, merged: LeadPrompts.Merged?, workflow: LeadWorkflow,
                              recheck: LeadPrompts.Reaudit?, amended: LeadPrompts.ContractReaudit? = nil, trust: Bool,
                              expectedHead: String? = nil, model: String, codex: Bool = false) throws -> (LeadAuditPanel, String) {
        let slug = task.slug
        let tested = merged?.commit ?? head
        let run = try auditRun(slug, commit: tested, workflow: workflow, not: "no finder started")
        if let expectedHead, branchHead(Worktrees.branch(slug)) != expectedHead {
            throw Problem(text: "Not restarted: \(slug) moved since the interrupted audit at \(expectedHead.prefix(8)).")
        }
        let sensitive = Self.sensitiveChanges(root: root, head: head, workflow: workflow)
        let focuses = LeadPrompts.Focus.panel(count, sensitive: !sensitive.isEmpty)
        let strict = workflow.strictGlobs == nil ? [] : workflow.strictTouched(
            Self.changedFiles("\(workflow.base)...\(head)", root: root).output.split(whereSeparator: \.isNewline).map(String.init))
        // Notes as they are now, after the shared run above.
        let opened = try openAudit(slug, head: head, not: "Not audited, no finder started")
        let notes = leadNotes(opened), report = doneReport(task, head: head), guide = LeadRisk.reviewGuide(root: root, base: workflow.base)
        let security = Self.securityReason(root: root, head: head, workflow: workflow, raised: task.riskRaised, sensitive: sensitive)
        let earlier = try endEarlierVerifiers(task, not: "Not audited, no finder started")
        let id = UUID().uuidString
        var sessions: [String] = []
        for (offset, focus) in focuses.enumerated() {
            let index = offset + 1
            let finder = LeadPrompts.Finder(index: index, size: count, focus: focus, commit: tested, logs: run.logs, run: run.outcome.text,
                                            sensitive: sensitive, nitCap: workflow.auditNitCap, strict: strict)
            do {
                sessions.append(try launch(.verifier, task: slug, name: index == 1 ? "verify-\(slug)" : "finder\(index)-\(slug)",
                                           in: Worktrees.path(root: root, slug: slug), label: "Verifier: \(task.title) (finder \(index)/\(count): \(focus.rawValue))",
                                           trust: trust, prompt: LeadPrompts.verifier(task: task, root: root, workflow: workflow, reaudit: recheck, amended: amended, finder: finder,
                                                                                      merged: merged, notes: notes, report: report, guide: guide,
                                                                                      security: security, codexRun: codex ? run : nil),
                                           start: "Look for findings in your focus now, then call submit_audit.", model: codex ? nil : model, auditing: head,
                                           finder: LeadVault.Finder(panel: id, index: index, size: count, focus: focus.rawValue, nitCap: workflow.auditNitCap), agent: codex ? .codex : .claude,
                                           auditLogs: run.logs))
            } catch {
                for started in sessions { try? runtime.kill(started) }
                throw Problem(text: "Not audited: finder \(index) of \(count) couldn't start (\(error))" + (sessions.isEmpty ? "." : "; the \(sessions.count) started before it were ended."))
            }
        }
        try? store.appendProgress("Audit of \(slug) at \(head.prefix(8)) by \(count) finders (\(focuses.map(\.rawValue).joined(separator: "; "))); the shared run"
                                  + (merged == nil ? "" : " of its merged result \(tested.prefix(8))") + ": \(run.outcome.text)")
        return (LeadAuditPanel(focuses: focuses.map(\.rawValue), sessions: sessions, commit: head, logs: run.logs, run: run.outcome.text), earlier)
    }

    /// The task's verifiers still running (the board's, and any other in its worktree), ended before an audit starts
    /// its own: a task has one live verifier, or audit_finders finders, at a time. The new grant replaces theirs, so no
    /// verdict can come from them now (2026-10-24: project-c's app-security-rpc-trust had four verifiers alive at once, one
    /// per audit call on the same commit, until all four were ended with its fold). One the host doesn't end refuses the
    /// audit (`not`: what didn't happen): started beside it, the task would have one more. What audit's reply says of
    /// them; "" for none.
    private func endEarlierVerifiers(_ task: LeadTask, not: String) throws -> String {
        let refused = "whether \(task.slug) has a verifier still running isn't known; \(not.prefix(1).lowercased() + not.dropFirst())"
        let folder = (Worktrees.path(root: root, slug: task.slug) as NSString).standardizingPath
        let ours = Set((task.panel?.sessions ?? []) + [task.verifier].compactMap { $0 })
        let earlier = try hostSessions(refused).filter { session in
            session.live && (ours.contains(session.id)
                || (Self.isTeamSession(session, in: folder) && LeadTeams.role(label: session.label) == .verifier))
        }
        guard !earlier.isEmpty else { return "" }
        // Off the board first: a witness pass while they end (or while the new one starts) would take one for a
        // verifier that ended without its verdict, and tell the lead to audit again.
        let named = try store.update { board -> (verifier: String?, panel: LeadAuditPanel?) in
            guard let index = board.taskIndex(task.slug) else { return (nil, nil) }
            defer { (board.tasks[index].verifier, board.tasks[index].panel) = (nil, nil) }
            return (board.tasks[index].verifier, board.tasks[index].panel)
        }
        // One the host didn't end, ended as cleanup ends one (see endItself).
        let endings = try endItself(try end(earlier, refused: refused), refused: refused)
        let failed = endings.filter { $0.failure != nil }
        guard failed.isEmpty else {
            // Still running: the board names it again, as before this audit.
            try? store.update { board in
                guard let index = board.taskIndex(task.slug), board.tasks[index].verifier == nil, board.tasks[index].panel == nil else { return }
                (board.tasks[index].verifier, board.tasks[index].panel) = named
            }
            throw Problem(text: "\(not): \(task.slug)'s earlier verifier is still running (\(failed.map(\.said).joined(separator: "; "))), and one more beside it "
                          + "would make two. If the host refuses, tell the user (they can end it in VibeSwitcher), then audit again.")
        }
        let which = endings.count == 1 ? "earlier verifier" : "\(endings.count) earlier verifiers"
        return "Ended \(task.slug)'s \(which) first (\(endings.map(\.said).joined(separator: ", "))): this audit's grant replaces "
            + "\(endings.count == 1 ? "its" : "theirs"), so no verdict could come from \(endings.count == 1 ? "it" : "them"). "
    }

    /// The audit's one build and test run of `commit` (the branch's head, or its merged result), its logs kept per
    /// commit, so an audit of the same commit again reuses them. `not`: what didn't start when it was cancelled.
    private func auditRun(_ slug: String, commit: String, workflow: LeadWorkflow, not: String) throws -> Worktrees.AuditRun {
        guard let lock = FileLock.attempt((store.folder as NSString).appendingPathComponent("run/audit-\(slug).lock")) else {
            throw Problem(text: "An audit of \(slug) is already making its build and test run; its verdict comes as a report.")
        }
        defer { lock.release() }
        let logs = URL(fileURLWithPath: store.folder).appendingPathComponent("audit/\(slug)/\(commit.prefix(12))")
        let sealKey = "audit_run:\(slug):\(commit.prefix(12))"
        let expectedSeal = (try? vault.guardedSettings(root: root))?[sealKey]
        let run: Worktrees.AuditRun
        if let expectedSeal, let shared = Self.sharedRun(at: logs, setup: workflow.initCommand, test: workflow.testCommand, expectedSeal: expectedSeal) {
            run = shared
        } else {
            // The branch's code runs from here, outside any session: the team isn't quiet (`ConfigSeal`). Unmarked, it
            // doesn't run.
            let mark = try markBranchRun(not: "The audit of \(slug) didn't make its build and test run; \(not)")
            defer { endBranchRun(mark) }
            LeadAdvance.startedWork()
            run = Worktrees.auditRun(root: root, commit: commit, setup: workflow.initCommand, test: workflow.testCommand,
                                     scratch: vault.scratch(root: root, "audit-\(slug)"), home: vault.scratch(root: root, "audit-\(slug)-home"),
                                     logs: logs, timeout: workflow.testTimeout, lock: heavyLock(workflow))
            if let seal = Self.auditRunSeal(at: logs, outcome: run.outcome, setup: workflow.initCommand, test: workflow.testCommand) {
                try? vault.setGuardedSettings([sealKey: seal], root: root)
            }
        }
        if case .cancelled = run.outcome {
            throw Problem(text: "The audit of \(slug) was cancelled during its build and test run; \(not).")
        }
        return run
    }

    /// Digest binding a finished audit run's outcome, setup/test commands, and log file contents so workers cannot
    /// poison `.vibeswitcher/audit/` or reuse logs after `test_command` / `init_command` changes.
    private static func auditRunSeal(at logs: URL, outcome: Worktrees.AuditRun.Outcome, setup: String?, test: String?) -> String? {
        switch outcome {
        case .passed, .noTests, .failed("init_command"), .failed("test command"): break
        default: return nil
        }
        var parts = [setup ?? "", test ?? "", outcome.text]
        for name in ["init.log", "test.log"] {
            let path = logs.appendingPathComponent(name).path
            if let data = ConfigSeal.regularContents(path, limit: 32 << 20, followLink: false) {
                parts.append(name + ":" + LeadVault.hash(String(decoding: data, as: UTF8.self)))
            } else {
                parts.append(name + ":missing")
            }
        }
        return LeadVault.hash(parts.joined(separator: "\0"))
    }

    /// A finished shared run kept at `logs` (its run.txt is written last), for an audit of the same commit again.
    static func sharedRun(at logs: URL, setup: String? = nil, test: String? = nil, expectedSeal: String? = nil) -> Worktrees.AuditRun? {
        guard let raw = ConfigSeal.regularContents(logs.appendingPathComponent("run.txt").path, limit: 4096, followLink: false),
              let said = String(data: raw, encoding: .utf8) else { return nil }
        let files = ["init.log", "test.log"].map { logs.appendingPathComponent($0).path }.filter {
            ConfigSeal.regularContents($0, limit: 32 << 20, followLink: false) != nil
        }
        let text = said.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only a run that ran to its end is kept: one that couldn't run runs again.
        let outcome: Worktrees.AuditRun.Outcome
        switch text {
        case Worktrees.AuditRun.Outcome.passed.text: outcome = .passed
        case Worktrees.AuditRun.Outcome.noTests.text: outcome = .noTests
        case Worktrees.AuditRun.Outcome.failed("init_command").text: outcome = .failed("init_command")
        case Worktrees.AuditRun.Outcome.failed("test command").text: outcome = .failed("test command")
        default: return nil
        }
        if let expectedSeal {
            guard Self.auditRunSeal(at: logs, outcome: outcome, setup: setup, test: test) == expectedSeal else { return nil }
        }
        return Worktrees.AuditRun(outcome: outcome, logs: files)
    }

    /// What a re-audit's verifier is handed: the open findings, the closed ones (not to raise again) and the diff its
    /// new findings come from (whole while it's short, else its stat and the command; see `reauditScope`).
    private func reaudit(_ ledger: LeadAuditLedger, slug: String, head: String) -> LeadPrompts.Reaudit? {
        guard let since = ledger.commit else { return nil }
        let base = workflow.base
        let scope = reauditScope(since: since, head: head, base: base)
        let range = Self.diffArguments(scope, since: since, head: head, base: base)
        // No file of its own to show: no diff to run (`git diff a...b --` alone would show everything).
        let stat = range.map { Git.run(["diff", "--stat"] + $0, in: root) }
        let diff = range.map { Git.run(["diff"] + $0, in: root) }
        let task = store.load().task(slug)
        // On a branch touching strict_paths, the unconfirmed Important findings that hold it are rechecked too (the
        // worker's answers to them judged), so a re-audit can close them.
        let held = Set(hold(slug, ledger, head: head).held.map(\.id))
        return LeadPrompts.Reaudit(round: ledger.rounds + 1, since: since, head: head, open: ledger.toRecheck + ledger.findings.filter { held.contains($0.id) },
                                   known: ledger.findings.filter { (!$0.isOpen && !held.contains($0.id)) || $0.severity == .preExisting },
                                   stat: stat.map { $0.ok ? $0.output : "(git diff --stat failed: \($0.error))" } ?? "",
                                   diff: diff.flatMap { $0.ok && $0.output.count <= LeadPrompts.Reaudit.diffLimit ? $0.output : nil },
                                   base: base, scope: scope, answers: task?.currentAnswers(ledger) ?? [:], reroll: task?.pendingReroll(ledger))
    }

    /// What a re-audit of `head` covers, the last audit having covered `since`: the same commit again (a 'blocked'
    /// verdict, say) or a history without `since` is the whole branch since its merge-base with the base; a branch
    /// that merged the base since is its own commits' files, against that merge-base (the base's commits aren't the
    /// branch's to review); otherwise the diff since `since`.
    func reauditScope(since: String, head: String, base: String) -> LeadPrompts.Reaudit.Scope {
        if since == head { return .wholeBranch(sameCommit: true) }
        guard Git.run(["merge-base", "--is-ancestor", since, head], in: root).ok else { return .wholeBranch(sameCommit: false) }
        let before = Git.run(["merge-base", base, since], in: root), now = Git.run(["merge-base", base, head], in: root)
        guard before.ok, now.ok, before.output != now.output else { return .since }
        return .ownFiles(ownFiles(since: since, head: head, base: base).sorted())
    }

    /// The files the branch's own commits since `since` touched, not the base's it took in: each commit's against
    /// its parent, a merge's only where it differs from every parent (what resolving it changed).
    private func ownFiles(since: String, head: String, base: String) -> Set<String> {
        let commits = Git.run(["rev-list", "--parents", head, "^" + since, "^" + base], in: root)
        guard commits.ok else { return [] }
        var files: Set<String> = []
        for line in commits.output.split(whereSeparator: \.isNewline) {
            let ids = line.split(separator: " ").map(String.init)
            guard let commit = ids.first else { continue }
            let parents = ids.dropFirst()
            guard let first = parents.first else {
                files.formUnion(changedFiles(from: Self.emptyTree, to: commit) ?? [])
                continue
            }
            var touched = changedFiles(from: first, to: commit) ?? []
            for parent in parents.dropFirst() { touched.formIntersection(changedFiles(from: parent, to: commit) ?? []) }
            files.formUnion(touched)
        }
        return files
    }

    /// git's empty tree, the parent of a root commit.
    static let emptyTree = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"

    /// `git diff`'s arguments for a re-audit's scope (nil: a branch's own files when there are none).
    static func diffArguments(_ scope: LeadPrompts.Reaudit.Scope, since: String, head: String, base: String) -> [String]? {
        switch scope {
        case .since: return [since, head]
        case .ownFiles(let files): return files.isEmpty ? nil : ["\(base)...\(head)", "--"] + files
        case .wholeBranch: return ["\(base)...\(head)"]
        }
    }

    /// The files a re-audit's new findings may be in (nil: git can't tell).
    func reauditFiles(since: String, head: String) -> Set<String>? {
        let base = workflow.base
        let scope = reauditScope(since: since, head: head, base: base)
        if case .ownFiles(let files) = scope { return Set(files) }
        guard let range = Self.diffArguments(scope, since: since, head: head, base: base) else { return [] }
        let names = Git.run(["diff", "--name-only"] + range, in: root)
        return names.ok ? Set(names.output.split(whereSeparator: \.isNewline).map(String.init)) : nil
    }

    /// A task's worktree on another branch (one its worker made for a review, a review flow's leftover) or a detached
    /// HEAD is put back on agent/<slug> from here, where git belongs: the worker's shell and the lead's are denied
    /// `git switch` on purpose, and the user was once asked to run it (2026-10-19, seven hours later). Clean, it's
    /// switched (recorded in progress.md) and the audit goes on, said in what this returns; with commits there the
    /// branch lacks, or uncommitted files, nothing is audited and the worker is told the one thing to run.
    private func putBackForAudit(_ slug: String, _ task: LeadTask) throws -> String {
        guard let off = Worktrees.offBranch(root: root, slug: slug) else { return "" }
        let branch = off.branch
        if !off.uncommitted.isEmpty {
            let files = off.uncommitted.map { "\($0.path) (\($0.state))" }.joined(separator: ", ")
            let told = tellWorker(task, "Your worktree is on \(off.place) at \(off.commit.prefix(8)), not on your task's branch \(branch), with uncommitted files: \(files). Commit them where you are: \(off.commitCommand), each command on its own; then report again. Don't switch branches (you can't): the lead's next audit puts the worktree back on \(branch) and tells you how to bring the commit over.")
            throw Problem(text: "Not audited, no verifier started: \(slug)'s worktree is on \(off.place) at \(off.commit.prefix(8)), not on \(branch), with uncommitted files: \(files). "
                          + "It wasn't switched, so nothing of them is lost. The worker should commit them where they are: \(off.commitCommand); "
                          + "the next audit puts the worktree back on \(branch) and has it bring that commit over. " + told)
        }
        do { try Worktrees.putBack(root: root, slug: slug) } catch {
            throw Problem(text: "Not audited, no verifier started: \(off) Putting it back on \(branch) failed: \(error)")
        }
        let was = "\(off.place) at \(off.commit.prefix(8))"
        try? store.appendProgress("Put \(slug)'s worktree back on \(branch) for its audit (it was on \(was))")
        guard off.ahead.isEmpty else {
            let commits = off.ahead.prefix(5).joined(separator: "; ") + (off.ahead.count > 5 ? "; …" : "")
            let told = tellWorker(task, "Your worktree was on \(was), not on your task's branch \(branch); the lead's tools put it back on \(branch). \(off.ahead.count) commit\(off.ahead.count == 1 ? "" : "s") there \(off.ahead.count == 1 ? "isn't" : "aren't") on \(branch): \(commits). If they're your task's, bring them over: `\(off.mergeCommand)` (on its own), run the tests, then report again.")
            throw Problem(text: "Put \(slug)'s worktree back on \(branch) (it was on \(was)). Not audited, no verifier started: \(off.ahead.count) commit\(off.ahead.count == 1 ? "" : "s") there \(off.ahead.count == 1 ? "isn't" : "aren't") on \(branch) "
                          + "(\(commits)), and a verifier would check \(branch) without them. The worker should run `\(off.mergeCommand)` in its worktree, then report; audit again then. " + told)
        }
        return "\(slug)'s worktree was on \(was), not on \(branch); it's back on \(branch) (nothing there that \(branch) lacks). "
    }

    /// Takes back the opening (`LeadAuditOpening`) of an audit that didn't start after all, if it's still this one's.
    private func closeOpening(_ slug: String, since: Double) {
        try? store.update { board in
            guard let index = board.taskIndex(slug), let opening = board.tasks[index].auditOpening, opening.at >= since else { return }
            board.tasks[index].auditOpening = nil
        }
    }

    /// The lead's note on `slug`, sealed by the session host as the lead's (unsealed when the host doesn't answer: the
    /// verifier is then told it isn't the lead's word, see `leadNotes`).
    private func leadNote(_ kind: LeadNote.Kind, _ text: String, on slug: String) -> LeadNote {
        var note = LeadNote(kind: kind, text: text, by: "lead of \(project)")
        note.seal = try? vault.seal(note.sealed(task: slug))
        return note
    }

    /// The task's notes for its verifier: those whose seal holds as the lead's for this task, and how many don't (a
    /// line written onto the board by hand, a note copied from another task) or couldn't be checked now.
    func leadNotes(_ task: LeadTask) -> LeadPrompts.Notes {
        let notes = task.notes ?? []
        guard !notes.isEmpty else { return LeadPrompts.Notes() }
        guard let valid = try? vault.verify(notes.map { $0.sealed(task: task.slug) }), valid.count == notes.count else {
            return LeadPrompts.Notes(unverified: notes.count, unchecked: true)
        }
        let held = zip(notes, valid).filter(\.1).map(\.0)
        return LeadPrompts.Notes(lead: held, unverified: notes.count - held.count)
    }

    /// The worker's done report for its verifier: the board's copy, when the vault has the task's own worker
    /// reporting done on `head` (the board is anyone's to write; the vault takes "done" only from that worker).
    /// Its evidence comes from the vault, kept with that done.
    func doneReport(_ task: LeadTask, head: String) -> String? {
        guard let report = task.report, let kept = try? vault.unaudited(root: root, task: task.slug), kept.reported == head else { return nil }
        guard let evidence = kept.evidence else { return report }
        return report + "\n\nIts evidence, check by check (what it says it ran and saw):\n" + evidence.lines.joined(separator: "\n")
    }

    /// Sends the verifiers its audit still waits on (live, not yet submitted) what changed in the task's contract since
    /// the version they have (`LeadTask.auditBrief`), through the channel the lead's messages take (at their next
    /// step), and makes the new version theirs once each was sent it: a lead's note that arrived after the audit began
    /// reached no verifier, and two audits came back suspect on 2026-11-07 for an edit it had accepted. What the lead's
    /// result says of it; nil when no audit is under way, or its verifiers have the current version. Under the task's
    /// contract lock: update_task and the audit's launch may both send it, and each change goes once.
    func sendContractChange(_ slug: String) -> String? {
        var version = 0
        do {
            return try exclusively("contract-\(slug)") { () -> String? in
                guard let task = store.load().task(slug), task.evidence == nil, let brief = task.auditBrief,
                      brief.version < task.contractRevision else { return nil }
                version = task.contractRevision
                let live = Set(try listed().filter(\.live).map(\.id))
                let verifiers = task.awaitedVerifiers.filter(live.contains)
                guard !verifiers.isEmpty else { return nil }
                let text = LeadPrompts.contractAmended(slug: slug, from: brief.version, to: version, changes: task.contract.changes(from: brief.contract))
                var failed: [String] = []
                for verifier in verifiers {
                    do { _ = try runtime.steer(.session(verifier), from: .lead("lead of \(project)"), text: text, clearDraft: false) } catch {
                        failed.append("\(verifier): \(error)")
                    }
                }
                let who = verifiers.count == 1 ? "Its audit's verifier (session \(verifiers[0]))" : "Its audit's \(verifiers.count) finders still at work"
                guard failed.isEmpty else {
                    return "\(who) couldn't all be sent the change (\(failed.joined(separator: "; "))): its verdict will say it judged contract v\(brief.version), not v\(version)."
                }
                try store.update { board in
                    guard let index = board.taskIndex(slug), board.tasks[index].auditBrief == brief, board.tasks[index].verifier == task.verifier else { return }
                    board.tasks[index].auditBrief?.version = version
                    board.tasks[index].auditBrief?.contract = task.contract
                }
                try? store.appendProgress("Sent \(slug)'s audit contract v\(version) (it had v\(brief.version))")
                return "\(who) \(verifiers.count == 1 ? "was" : "were") sent what changed (contract v\(brief.version) to v\(version)), at \(verifiers.count == 1 ? "its" : "their") next step; its verdict records the version it judged."
            }
        } catch {
            return "Its audit's verifiers couldn't be sent the change (\(error)): its verdict will say if it judged an older contract than v\(version)."
        }
    }

    /// Sends the task's live worker what changed in its contract since the version it has (`LeadTask.workerBrief`),
    /// through the channel the lead's messages take (at its next step), and makes the new version its own once it was
    /// sent: 2026-11-08, turn-this-incident-into-16's worker worked on v1 after the lead wrote v2, and its done report
    /// was refused for a check it had never seen. What the lead's result says of it; nil when no worker is at work on
    /// it, or it has the current version. Under its own lock: update_task and start_worker may both send it, once.
    func sendWorkerContractChange(_ slug: String) -> String? {
        var version = 0
        do {
            return try exclusively("contract-worker-\(slug)") { () -> String? in
                guard let task = store.load().task(slug), let worker = task.worker, worker != task.stopped,
                      ![.done, .kept, .folded, .abandoned, .reverted].contains(task.status) else { return nil }
                version = task.contractRevision
                let had = task.workerBrief
                guard had.map({ $0.version < version }) ?? true, try listed().contains(where: { $0.id == worker && $0.live }) else { return nil }
                let text = LeadPrompts.workerContractAmended(slug: slug, from: had?.version, to: version,
                                                             changes: had.map { task.contract.changes(from: $0.contract) } ?? WorkerBrief.render(task),
                                                             acceptance: task.contract.acceptance, reported: task.status == .review)
                let who = "Its worker (session \(worker))"
                var delivered: LeadDelivery.Delivered
                do {
                    delivered = try deliver(slug, worker: worker, text: text, clearDraft: false)
                    // Typed but kept in its box, in place of the inbox: once more with the box cleared, as the loop's sends do.
                    if case .notSubmitted = delivered { delivered = try deliver(slug, worker: worker, text: text, clearDraft: true) }
                } catch {
                    return "\(who) couldn't be sent the change (\(error)): message it this, or its report answers to a contract it hasn't seen."
                }
                if case .notSubmitted(let box) = delivered {
                    return "\(who) couldn't be sent the change (its box kept it: \(Self.clip(box, 200))): message it this, or its report answers to a contract it hasn't seen."
                }
                try store.update { board in
                    guard let index = board.taskIndex(slug), board.tasks[index].worker == worker else { return }
                    board.tasks[index].workerBrief = LeadWorkerBrief(version: version, contract: task.contract)
                }
                try? store.appendProgress("Sent \(slug)'s worker contract v\(version)" + (had.map { " (it had v\($0.version))" } ?? ""))
                return "\(who) was sent what changed (contract " + (had.map { "v\($0.version) to " } ?? "") + "v\(version)), at its next step."
            }
        } catch {
            return "Its worker couldn't be sent the change (\(error)): message it contract v\(version)."
        }
    }

    /// Sends `text` to the task's worker when it runs; what the lead's result says about it.
    private func tellWorker(_ task: LeadTask, _ text: String) -> String {
        guard let worker = task.worker, (try? listed())?.contains(where: { $0.id == worker && $0.live }) == true else {
            return "Its worker isn't running: start_worker again, then message it this."
        }
        do {
            _ = try deliver(task.slug, worker: worker, text: text, clearDraft: false)
            return "Its worker was sent this."
        } catch {
            return "Telling its worker failed (\(error)): message it this."
        }
    }

    /// What `checkUpToDate` found of a branch that may be audited: how far behind the base it is, said in a line, and
    /// the merged result the audit checks when the base changed files it changes too.
    struct UpToDate {
        var said: String
        var merged: LeadPrompts.Merged?
    }

    /// A trial merge onto the base first: a branch that conflicts can't land, and its worker is the one to resolve it
    /// (2026-10-20: a-role-session-s passed its audit, then its verifier found by hand that it conflicted with work
    /// merged meanwhile; one more audit and verifier for the resolution). A branch that hasn't taken in what the base
    /// did since to files it changes too can still break once it's rebased at merge (2026-10-19, twice: base commits
    /// that came after a worker's last `git merge` changed the test file it changed, and the merge's build failed);
    /// it used to be refused, and every merge sent the other branches back for a catch-up their trial merges didn't
    /// need (2026-10-24: about 8 worker turns, all conflict-free). Now its audit checks the merged result instead
    /// (`UpToDate.merged`), and merge's full suite runs on the result as ever. The lead's records (`records_dir`)
    /// count in neither check: merge takes the base's of them (`Worktrees.takeBaseRecords`), and the worker may not
    /// touch them.
    private func checkUpToDate(_ slug: String, head: String, base: String) throws -> UpToDate {
        let records = Set(workflow.recordsDir.map(LeadRecords.paths) ?? [])
        let since: Worktrees.BaseSince
        switch Worktrees.baseSince(root: root, base: base, commit: head) {
        case .success(let found): since = found
        case .failure(let error): throw Problem(text: "No verifier started: whether agent/\(slug) is up to date with \(base) can't be told (\(error)).")
        }
        let conflicts: [String]
        switch Worktrees.trialMerge(root: root, base: base, commit: head) {
        case .success(let found): conflicts = found.filter { !records.contains($0) }
        case .failure(let error): throw Problem(text: "No verifier started: whether agent/\(slug) merges cleanly onto \(base) can't be told (\(error)).")
        }
        if !conflicts.isEmpty {
            let commits = since.commits(touching: conflicts)
            let listed = commits.prefix(8).map { commit in
                "\(commit.line) (\(commit.files.filter(conflicts.contains).joined(separator: ", ")))"
            }
            let files = conflicts.prefix(12).joined(separator: ", ") + (conflicts.count > 12 ? ", …" : "")
            throw Problem(text: "Not audited, no verifier started: a trial merge of agent/\(slug) (\(head.prefix(8))) onto \(base) (git merge-tree) conflicts, so it can't land as it is. "
                          + "Files: \(files). "
                          + "\(base)'s commits that touched them since agent/\(slug) last took it in (at \(since.mergeBase.prefix(8))): "
                          + (listed.isEmpty ? "none found" : listed.joined(separator: "; ") + (commits.count > 8 ? "; …" : "")) + ". "
                          + "Message its worker this: \"Your branch conflicts with \(base) in \(files). In your worktree run `git merge \(base)`, resolve the conflicts in those files, `git add` them, then `git commit`, each command on its own (no pipes, && or 2>&1); "
                          + "then run the test suite once and report.\" (start_worker again if it has stopped). Then audit again: a verifier only checks a branch that merges cleanly.")
        }
        let behind = since.commits.isEmpty ? "" : "agent/\(slug) is \(since.commits.count) commit\(since.commits.count == 1 ? "" : "s") behind \(base); a trial merge onto it is clean. "
        let files = since.overlap.filter { !records.contains($0) }
        guard !files.isEmpty else { return UpToDate(said: behind) }
        let merge: String
        switch Worktrees.mergedCommit(root: root, base: base, commit: head) {
        case .success(let made): merge = made
        case .failure(let error): throw Problem(text: "No verifier started: agent/\(slug) is behind \(base) in files it changes too, and the merged result its audit checks couldn't be made (\(error)).")
        }
        let commits = since.commits(touching: files)
        let listed = commits.prefix(4).map { commit in
            "\(commit.line) (\(commit.files.filter(files.contains).joined(separator: ", ")))"
        }
        let said = "agent/\(slug) is \(since.commits.count) commit\(since.commits.count == 1 ? "" : "s") behind \(base), and \(commits.count) of them change files it changes too "
            + "(\(files.prefix(12).joined(separator: ", "))\(files.count > 12 ? ", …" : "")): \(listed.joined(separator: "; "))\(commits.count > 4 ? "; …" : ""). "
            + "A trial merge onto \(base) is clean, so the audit checks the merged result, \(merge.prefix(8)) (\(base) with the branch merged in; its worker needn't catch up), "
            + "and merge runs the full suite on the result again. "
        return UpToDate(said: said, merged: LeadPrompts.Merged(commit: merge, base: base, head: head, files: files))
    }

    /// What the lead tells a worker whose branch conflicts with the base.
    static func bringUpToDate(_ base: String) -> String {
        "Message its worker to bring its branch up to date by merging, in its worktree: `git merge \(base)`, resolve the conflicts, `git add` the files, then `git commit`, each command on its own (no pipes, && or 2>&1); then run the tests and report again (start_worker again if it has stopped). Then audit again; merge puts the work on top of \(base) itself."
    }

    /// What lets a task merge, as merge checks it before anything is tested: the task, the commit that merges, whether
    /// a passing audit let it in, the Important findings the lead dismissed on a verdict that failed only on them, and
    /// the lead's reason for merging on a verdict that judged an older version of its contract (`StaleVerdict`).
    struct MergeGate {
        let task: LeadTask
        let commit: String
        let audited: Bool
        let dismissed: [LeadFinding]
        /// Captured with the accepted verdict, before a long test run can replace it.
        var auditor: Agent? = nil
        var staleAccepted: (stale: StaleVerdict, reason: String)? = nil
        /// The lead's exception that settles a suspect verdict held up only by edits outside the boundaries.
        var accepted: LeadException? = nil
    }

    /// A verdict that judged an older version of its task's contract than the task has now: the lead amended the
    /// contract after its verifiers last heard, so the verdict doesn't cover what was added. `changes`: what changed
    /// since the version judged (`LeadContract.changes`), nil when that version's text isn't on record (a finder
    /// judged an older version than the one its audit was last sent).
    struct StaleVerdict: Equatable {
        let judged: Int
        let current: Int
        let changes: String?

        /// "judged contract v1, and its contract is now v2".
        var text: String { "judged contract v\(judged), and its contract is now v\(current)" }
    }

    /// `task`'s verdict as a `StaleVerdict` when it judged an older version of the contract than the task has (see
    /// `LeadEvidence.contract`); nil when it judged the current one, or the version isn't known (a verdict from before
    /// contracts had versions).
    static func staleVerdict(_ task: LeadTask) -> StaleVerdict? {
        // The board's copy of the verdict, or, before submit_audit writes it (the vault has the verdict first), the
        // version its verifiers' brief says they judged (`judgedVersion`).
        let judged = task.evidence.map(\.contract) ?? task.auditBrief.map(Self.judgedVersion)
        guard let judged, judged < task.contractRevision else { return nil }
        // The brief's text is the version judged when no amendment reached its verifiers after the one they judged.
        let old = task.auditBrief.flatMap { $0.version == judged ? $0.contract : nil }
        return StaleVerdict(judged: judged, current: task.contractRevision, changes: old.map { task.contract.changes(from: $0) })
    }

    /// The version an audit's verifiers judged, as their brief records it: what they said (the oldest, with several
    /// finders), else the version their brief was written from (one sent later may not have reached them).
    static func judgedVersion(_ brief: LeadAuditBrief) -> Int { brief.judged ?? brief.briefed ?? brief.version }

    /// merge's `accept_stale_verdict`: the lead's reason, trimmed; nil when none was given.
    static func staleReason(_ arguments: [String: Any]) -> String? {
        guard let given = (arguments["accept_stale_verdict"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !given.isEmpty else { return nil }
        return given
    }

    /// Every check merge makes of `slug` before its test run, a batch's (`mergeBatch`) for each of its tasks too: not
    /// merged or settled already, no battery hold, not kept, its passing audit on its branch's head (or, for review
    /// none, its worker's done report there), no Important finding open or held by strict_paths, and the merge policy
    /// (the user's approval of that commit when it asks for one), and a verdict that judged the contract's current
    /// version (or the lead's reason for merging on one that judged an older one, `acceptStale`). Throws the refusal.
    func mergeGate(_ slug: String, acceptStale: String? = nil, fetched: String?) throws -> MergeGate {
        guard let task = store.load().task(slug) else { throw Problem(text: "No task \(slug).") }
        if task.status == .done {
            throw Problem(text: "\(slug) is already merged" + (task.merged.map { " at \($0.commit.prefix(8)) (\(LeadBoard.clock($0.at)))" } ?? "")
                          + ". Nothing to do but cleanup, if it isn't done yet.")
        }
        if Self.settledStates.contains(task.status) { throw Self.settledRefusal(task, "Not merged") }
        try checkBattery(not: "Not merged")
        // Held back on purpose (a decision, the user's word): only the lead setting it back lets it merge.
        if task.status == .kept {
            throw Problem(text: "Not merged: \(slug) is kept unmerged (\(task.keptBecause ?? "no reason recorded")). If that no longer holds (the user said so, a newer decision), update_task(\(slug), status: planned) first, and say why with record_decision.")
        }
        // The commit that merges, and whether a passing audit let it in.
        let commit: String, audited: Bool
        // The Important findings the lead dismissed on a verdict that failed only on them (see `Verdict.dismissed`).
        var dismissed: [LeadFinding] = []
        var staleAccepted: (stale: StaleVerdict, reason: String)?
        var accepted: LeadException?
        var auditor: Agent?
        // The verdict as the verifier's own tool server recorded it in the vault (the board's copy is for showing):
        // from the verifier VibeSwitcher started last for this task, on the commit it was started on.
        if let verdict = vault.verdict(root: root, task: slug) {
            if !verdict.passes {
                let ledger = vault.audits(root: root, task: slug)
                if let waived = verdict.dismissed(in: ledger) {
                    dismissed = waived
                } else if let exception = acceptedException(task, verdict) {
                    accepted = exception
                } else if !(verdict.completion == .complete && verdict.tests == .passed && ledger?.commit == verdict.commit && ledger?.blocking.isEmpty == false) {
                    throw Problem(text: vault.missingVerdictReason(root: root, task: slug)
                        ?? "\(slug) has no passing audit. Run audit: merge takes a complete, clean verdict" + Self.notDismissable(verdict) + ".")
                }
                // Else it's open Important findings that hold it back, and the check below says which.
            }
            guard let verifier = vault.current(.verifier, root: root, task: slug), verifier.id == verdict.verifier,
                  verifier.session == verdict.session, verifier.auditing == verdict.commit else {
                throw Problem(text: "\(slug)'s verdict isn't from the verifier last started on it. Run audit again.")
            }
            // The verdict covers the commit the verifier saw; anything committed since hasn't been checked.
            let head = Git.run(["rev-parse", Worktrees.branch(slug)], in: root).output
            guard verdict.commit == head else {
                throw Problem(text: "agent/\(slug) has commits the verifier didn't see (audited \(verdict.commit.prefix(8)), now \(head.prefix(8))). Run audit again.")
            }
            (commit, audited) = (verdict.commit, true)
            auditor = verdict.agent
            // The contract changed after its verifiers last heard: the verdict doesn't cover what changed, so it
            // doesn't merge on it unless the lead says why it holds for the current version.
            if let stale = Self.staleVerdict(task) {
                guard let acceptStale else {
                    throw Problem(text: "Not merged: \(slug)'s passing audit \(stale.text) (the contract changed after its verifier last heard). "
                        + "audit(\(slug)) again for a verdict on v\(stale.current): it judges only what changed since v\(stale.judged). "
                        + "Or, if v\(stale.judged)'s verdict covers v\(stale.current) as it is, merge(\(slug), accept_stale_verdict: \"why\"): "
                        + "the reason goes into the progress log.")
                }
                staleAccepted = (stale, acceptStale)
            }
        } else {
            let head = branchHead(Worktrees.branch(slug))
            if let needed = reviewNeeded(slug, commit: head, model: true) {
                throw Problem(text: (vault.missingVerdictReason(root: root, task: slug)
                    ?? "\(slug) has no passing audit. Run audit: merge takes a complete, clean verdict.") + " " + needed)
            }
            // review none: its worker's "done" on the head, and the merge's own test run below, are the check.
            commit = try unauditedCommit(slug, head: head)
            audited = false
        }
        // Every Important finding is resolved (fixed in a later round, or dismissed with a reason) before it merges.
        // On a branch touching strict_paths, an unconfirmed Important one too, until the lead rules on it.
        let hold = self.hold(slug, vault.audits(root: root, task: slug), head: commit)
        if !hold.isEmpty {
            let blocking = hold.findings
            throw Problem(text: "Not merged: \(slug) has \(blocking.count) \(hold.held.isEmpty ? "open " : "")Important finding\(blocking.count == 1 ? "" : "s")"
                + (hold.held.isEmpty ? ": " : " holding it back: ") + hold.list(slug)
                + ". Have the worker fix \(blocking.count == 1 ? "it" : "them") and audit again, or dismiss_finding with a reason, or add_task(from_finding: …) to move one to a task of its own.")
        }
        try checkMergePolicy(task, commit: commit)
        try checkRemoteCarried(slug, commit: commit, fetched: fetched)
        return MergeGate(task: task, commit: commit, audited: audited, dismissed: dismissed, auditor: auditor, staleAccepted: staleAccepted, accepted: accepted)
    }

    /// How `gate`'s branch lands on the base, at `onto` (`Worktrees.shape`), read before anything is tested or moved.
    /// Throws when git can't say: a branch that merged others would land flattened, the branches it joined in no history.
    func branchShape(_ gate: MergeGate, onto: String) throws -> Worktrees.BranchShape {
        let branch = Worktrees.branch(gate.task.slug)
        switch Worktrees.shape(of: gate.commit, onto: onto, git: { [root, probe = records.landingProbe] in probe?.git?($0) ?? Git.run($0, in: root) }) {
        case .success(let shape): return shape
        case .failure(let failure):
            throw Problem(text: "Not merged (nothing was tested): couldn't read which branches \(branch) merged (\(failure)), and a rebase or a squash would flatten them. "
                + "Neither \(branch) nor the base was moved: merge again once git answers `git rev-list --parents \(onto.prefix(8))..\(gate.commit.prefix(8))`.")
        }
    }

    /// What merge says of `slug`'s branch, of `shape`, when it didn't land on `onto` as its own commits rebased: squashed
    /// into `landed`, or whole under it; nil when it did, or nothing of it was left to land.
    func landedNote(_ slug: String, _ shape: Worktrees.BranchShape?, landed: String, onto: String, base: String) -> String? {
        guard landed != onto else { return nil }
        let parents = Git.run(["rev-list", "--parents", "-n", "1", landed], in: root)
        if parents.ok ? parents.output.split(separator: " ").count > 2 : shape == .joined {
            return "\(slug) landed as a merge commit (\(landed.prefix(8))): its branch's commits, and each head it merged, are in \(base)'s history."
        }
        guard let shape, shape != .line else { return nil }
        return "\(slug) was squashed into one commit (\(landed.prefix(8)), titled as the task), since its worker had merged \(base) in: its branch's own commits aren't in \(base)'s history."
    }

    func merge(_ slug: String, acceptStale: String? = nil, locked: (() -> Void)? = nil) throws -> MCPToolResult {
        try checkConfig(not: "Not merged (nothing was tested)")
        // The remote's tip, read once: what the gate checks the branch against, what it lands as and whose records are
        // taken after are the same answer, and no answer stops it here, before anything is tested.
        let fetched = try fetchedTip(self.workflow, not: "Not merged (nothing was tested)")
        let gate = try mergeGate(slug, acceptStale: acceptStale, fetched: fetched)
        let (task, commit, audited, dismissed) = (gate.task, gate.commit, gate.audited, gate.dismissed)
        guard let lock = FileLock.attempt((store.folder as NSString).appendingPathComponent("run/merge-\(slug).lock")) else {
            throw Problem(text: "A merge of \(slug) is already running; its result comes back to the call that started it.")
        }
        defer { lock.release() }
        let workflow = self.workflow
        try checkSettings(workflow, not: "Not merged (nothing was tested)")
        let base = workflow.base
        // One merge into a branch at a time: each checks the head the other one moves.
        let baseLock = vault.scratch(root: root, "merge-into-\(LeadVault.hash(base).prefix(16)).lock")
        try vault.ensurePrivate(baseLock.deletingLastPathComponent())
        guard let held = FileLock.attempt(baseLock.path) else {
            throw Problem(text: "Another merge into \(base) is running; merge \(slug) when it's done.")
        }
        defer { held.release() }
        noteMergeStarted([slug])
        guard let found = branchHead(base) else { throw Problem(text: "There's no branch \(base) to merge into.") }
        try checkBaseMoves(base: base, current: found)
        let shape = try branchShape(gate, onto: found)
        // A lock in the main checkout stops the fast-forward at the end: said now, before the tests run.
        if let lock = Worktrees.indexLock(blocking: base, root: root) {
            throw Problem(text: "Not merged (nothing was tested): \(Worktrees.refusal(lock))")
        }
        locked?()
        // Timing-sensitive tests fail on a Mac every project's team is loading: the tests wait (a bounded time) for
        // the load to drop.
        let kept = keptMerge([gate], onto: found, fetched: fetched, workflow: workflow)
        let waited = try kept == nil ? waitForLoad(workflow, slug: slug) : nil
        // The lead's records not committed yet go in first, under this merge's lock, and it rebases onto them: it
        // never fails on the records' own lines. Past the gate and the waits, so a merge refused there moves nothing.
        let current = kept == nil ? (commitRecordsFirst(not: slug, holdingBaseLock: true) ?? found) : found
        // Exactly the audited commit, rebased and tested where no agent works. A failing test command runs once more
        // (`MergeRerun`): what failed, then the rerun that passed, when that's how it passed.
        let tested: String
        var rerun: MergeRerun.Plan?
        var flaked: (plan: MergeRerun.Plan, failed: String)?
        // Its rerun failed on tests that failed on the base too (`Worktrees.Check.passedRedOnBase`): they, and the
        // rerun's output (their failing lines).
        var redOnBase: (tests: [String], rerun: String, onBase: String)?
        // The passing run's test count, for its receipt.
        var testCount: Int?
        // The width the passing run got (`MergeSample.cores`), from its output.
        var testedCores: Int?
        // When its commands started (the slot taken) and the load then, for the merge stats line.
        let called = Date()
        var begun: (at: Date, load: [Double])?
        // The branch's code runs from here, outside any session: the team isn't quiet (`ConfigSeal`). Unmarked, it
        // doesn't run.
        let mark = try markBranchRun(not: "Not merged (nothing was tested)")
        defer { endBranchRun(mark) }
        // Check again after waiting and before executing setup or tests.
        try checkConfig(not: "Not merged (nothing was tested)")
        // The failing tests' one run on the base after a rerun: record only (`MergeRerun.baseline`).
        let pairing = MergeRerun.Pairing()
        let checked = kept?.check ?? Worktrees.rebaseAndTest(root: root, commit: commit, onto: current, setup: workflow.initCommand, test: workflow.mergeChecks,
                                              scratch: vault.scratch(root: root, "merge-\(slug)"), home: vault.scratch(root: root, "merge-\(slug)-home"),
                                              timeout: workflow.testTimeout, lock: heavyLock(workflow), records: workflow.recordsDir,
                                              remote: fetched, title: task.title, trailers: provenance(gate), prepareRerun: { output, run in
                                                  rerun = MergeRerun.plan(after: output, workflow: workflow, suites: {
                                                      workflow.testCommand.flatMap { MergeRerun.discoverTests(command: $0, run: run) }
                                                  })
                                                  if let plan = rerun {
                                                      let date = Date()
                                                      let log = String(MergeRerun.evidencePath(task: slug, commit: commit, at: date).dropLast(4)) + "-first-run.log"
                                                      let saved = self.saveEvidence(MergeRerun.firstRunLog(task: slug, commit: commit, plan: plan, output: output), log: log)
                                                      if let note = plan.note {
                                                          rerun?.note = note + "\n" + (saved.map { "First-run evidence: " + $0 } ?? "First-run evidence could not be saved.")
                                                      }
                                                  }
                                                  return rerun?.annotatedCommand
                                              }, baseline: baseline(on: current, plan: { rerun }, pairing: pairing),
                                              tested: { testCount = LeadReceipt.testCount($0); testedCores = MergeSample.cores(in: $0) },
                                              begun: { begun = ($0, LoadRecorder.averages() ?? []) })
        if let kept {
            testCount = kept.tests
            testedCores = kept.cores
            rerun = kept.failed.flatMap { MergeRerun.plan(after: $0, workflow: workflow) }
        }
        // Which of the lead's records its failure named, for the next merge (`LeadRecords.commitBeforeMerge`).
        if kept == nil, let failing = checked.failingOutputs { records.noteMergeRun(failing: failing) }
        if kept == nil { noteMainGreen(checked, rerun: rerun) }
        if kept == nil, let folder = mergeStats() {
            let start = begun?.at ?? called
            var sample = MergeSample(check: checked, rerun: rerun, project: (root as NSString).lastPathComponent, task: slug,
                                     started: start, load: begun?.load ?? LoadRecorder.averages() ?? [], waited: waited?.after ?? 0,
                                     slotWait: begun.map { $0.at.timeIntervalSince(called) }, ended: Date())
            sample.cores = MergeSample.cores(in: checked) ?? testedCores
            try? sample.append(in: folder, at: start)
        }
        // Its waits for the load and a slot, and its run's time, for the task's receipt (`LeadWaits`).
        let ranUntil = kept?.ended ?? Date()
        if kept == nil {
            try? store.update { board in
                guard let index = board.taskIndex(slug) else { return }
                board.tasks[index].noteMergeRun(loadWait: waited?.after ?? 0, called: called, begun: begun?.at, ended: ranUntil)
            }
        }
        // A run that went to a rerun, in the flake ledger with its paired base run: record only.
        if kept == nil, let plan = rerun {
            switch checked {
            case .passedOnRerun(_, _, let again):
                recordRerun(plan, task: slug, commit: commit, base: current, passed: MergeRerun.unshown(plan, rerun: again).isEmpty,
                            load: begun?.load.first, pairing: pairing)
            case .passedRedOnBase(_, let failed, let again, _):
                recordRerun(plan, task: slug, commit: commit, base: current, passed: false, load: begun?.load.first, pairing: pairing,
                            redOnBase: MergeRerun.redOnBranch(plan, first: failed, rerun: again) ?? [])
            case .failed:
                recordRerun(plan, task: slug, commit: commit, base: current, passed: false, load: begun?.load.first, pairing: pairing)
            default: break
            }
        }
        switch checked {
        case .passed(let commit): tested = commit
        case .passedOnRerun(let commit, let failed, let again):
            guard let plan = rerun else { throw Problem(text: "Not merged: \(slug)'s tests passed on a rerun nobody planned.") }
            // A filter that matched nothing ran nothing: that's no pass.
            let unshown = MergeRerun.unshown(plan, rerun: again)
            guard unshown.isEmpty else {
                let names = unshown.prefix(8).joined(separator: ", ")
                if let changed = changedMeanwhile(slug, since: task, tests: "failed") { throw changed }
                let told = testFailure(failed, slug: slug, base: base, commit: commit, onto: current)
                    + "\nIts rerun of the failing tests exited 0 but didn't show \(names) passing (a filter that matched nothing), so it doesn't count."
                try setStatus(slug, .failed, setback: LeadSetback(stage: .merge, reason: "Tests fail rebased onto \(base): \(Self.clip(plan.tests.joined(separator: ", "), 200))",
                                                                  detail: MergeFailure.capped(told)))
                throw Problem(text: told)
            }
            tested = commit
            _ = saveMergeLog(failed + "\n" + again, slug: slug)
            flaked = (plan, failed)
        case .passedRedOnBase(let commit, let failed, let again, let onBase):
            // Only `runChecks` decides this, on the rerun's tests (`MergeRerun.redOnBranch`) and the base's run.
            guard let plan = rerun, let red = MergeRerun.redOnBranch(plan, first: failed, rerun: again) else {
                throw Problem(text: "Not merged: \(slug)'s rerun failed and the base excused it, but no rerun of named tests was planned.")
            }
            tested = commit
            _ = saveMergeLog(failed + "\n" + again + "\n" + onBase, slug: slug)
            redOnBase = (red, again, onBase)
            // What failed the first run and passed the rerun is a flake, as on any rerun.
            if MergeRerun.flakes(in: failed).contains(where: { !red.contains($0) }) { flaked = (plan, failed) }
        case .cancelled:
            // Stopped by the caller: nothing is known about the work, and the task stays as it was.
            throw Problem(text: "The merge of \(slug) was cancelled; nothing was merged, and \(slug) stays as it was.")
        case .hung(let command, let after, let output, let stall):
            // Not a failure of the work as far as anyone knows: the task stays as it was, and the lead decides.
            let (what, they) = command == "init_command" ? ("init_command", "it was") : ("tests", "they were")
            _ = saveMergeLog(output, slug: slug)
            let copy = copyMergeLog(output, slug: slug, commit: commit, name: "merge-hung.log")
            let shown = scrubbed(output)
            // The tests that never finished and the output's tail, where the worker who fixes the hang can read them
            // (the merge's log is in the vault).
            // What it was doing: the tests it left unfinished, or the build's last line when no test had started.
            let phase = Self.clip(MergeRerun.phaseText(shown))
            let readable = saveEvidence(MergeRerun.hungLog(task: slug, commit: commit, command: command, after: after, output: shown, stall: stall),
                                        log: MergeRerun.hungPath(task: slug, commit: commit, at: Date()))
                .map { MergeRerun.evidenceFile(root: root, log: $0) }
            let named = phase + " "
            // Stopped for making no progress: the test it was stuck in goes in the flake ledger, so a test that hangs
            // merges again and again gets a task of its own (`planFlakeFixes`).
            var ledger = ""
            if let stuck = stall?.lastTest.map(Redaction.secrets(in:)) {
                let plan = (try? store.update { board in
                    planFlakeFixes(&board, flakes: [stuck], slug: slug, commit: commit, at: Date(), logged: [], log: nil,
                                   load: begun?.load.first, limit: LeadBoard.hangLimit, workflow: workflow)
                }) ?? FlakePlan()
                sendFlakeNotes(plan)
                let planned = plan.planned
                ledger = "\(Self.clip(stuck, 200)), the last test it started, is recorded in the flake ledger"
                    + (planned.first.map { $0.noted ? " (the open task \($0.slug) names it: noted in its context)" : " (it hung or flaked \(LeadBoard.hangLimit) times: planned \($0.slug) to fix it)" } ?? "")
                    + ". "
                if !plan.recurred.isEmpty { ledger += tellRecurrences(plan.recurred, slug: slug).trimmingCharacters(in: .whitespaces) + " " }
            }
            try? store.appendProgress("Hung in \(slug)'s merge: the \(what) "
                                      + (stall.map { "made \(Redaction.secrets(in: $0.summary)), stopped \(Worktrees.duration(after)) in" } ?? "stopped after \(Worktrees.duration(after))")
                                      + "; " + phase.prefix(1).lowercased() + (phase.hasSuffix(".") ? phase.dropFirst().dropLast() : phase.dropFirst())
                                      + (readable.map { " (\($0))" } ?? ""))
            let advice = stall == nil
                ? "If they only need longer, raise test_timeout_min (\(Self.gb(workflow.testTimeoutMinutes)) in workflow.md) with configure; else have the worker find what hangs."
                : "If they only work silently that long, raise stall_min (\(Self.gb(workflow.stallMinutes)) in workflow.md) with configure; else have the worker find what hangs."
            throw Problem(text: "Not merged: the \(what) \(Worktrees.hung(after: after, stall: stall)) on \(slug) rebased onto \(base); \(they) stopped, with everything started under them. \(slug) stays as it was. "
                          + copy.said("The output so far", stop: ".") + " "
                          + MergeRerun.causeText(shown) + named + ledger
                          + (readable.map { "Those and the output's last \(MergeRerun.hungTail) lines, readable by the worker who fixes it: \($0). " } ?? "")
                          + advice + "\n" + MergeFailure.end(of: shown))
        case .conflict:
            if let changed = changedMeanwhile(slug, since: task, tests: "didn't run: the branch conflicts with \(base)") { throw changed }
            try setStatus(slug, .failed, setback: LeadSetback(stage: .merge, reason: "Conflicts with \(base): the branch needs bringing up to date."))
            throw Problem(text: "\(slug) conflicts with \(base). " + Self.bringUpToDate(base))
        case .failed(let output):
            let what = Platform.lines(output).contains(LeadWorkflow.regressionMarker) ? "regression_command fails" : "Tests fail"
            if let changed = changedMeanwhile(slug, since: task, tests: "failed") { throw changed }
            // Red on the base too (its paired base run): those tests send no branch back; when they're the whole
            // failure, nothing does, and the merge waits for their fix.
            var redOnMain: [String] = []
            var mainSaid = ""
            if let red = MergeRerun.redOnBase(output, pairing: pairing) {
                let said = mainIsRed(red, rerun: output, slug: slug, onto: current, workflow: workflow)
                if red.all {
                    throw Problem(text: "Not merged, and \(slug) isn't sent back: its run failed only on tests that fail on \(base) itself. " + said + "\n" + MergeFailure.end(of: scrubbed(output)))
                }
                redOnMain = red.red
                mainSaid = "\n" + said
            }
            let told = testFailure(output, slug: slug, base: base, commit: commit, onto: current)
            try setStatus(slug, .failed, setback: LeadSetback(stage: .merge, reason: "\(what) rebased onto \(base): \(MergeFailure.reason(in: scrubbed(output), redOnBase: redOnMain))", detail: MergeFailure.capped(told)))
            throw Problem(text: told + mainSaid)
        case .error(let text):
            throw Problem(text: "Not merged: \(text)")
        }
        // Cancelled after its checks passed: it doesn't land. Past here, it lands whole or not at all.
        if ShellCancel.current?.isCancelled == true {
            throw Problem(text: "The merge of \(slug) was cancelled after its checks passed; nothing was merged, and \(slug) stays as it was.")
        }
        // Held, re-planned, folded or abandoned by the lead while the tests ran: that word stands, and it doesn't land.
        if let changed = changedMeanwhile(slug, since: task, tests: "passed") { throw changed }
        if let amended = amendedMeanwhile(slug, since: task, tests: "passed") { throw amended }
        if let moved = movedMeanwhile(slug, since: task, tested: commit, tests: "passed") { throw moved }
        // Keep only a validated pass, before the seal can refuse it. Neither a pending Accept nor an unavailable
        // host permits landing. A retry still enters through mergeGate and checks the base before taking this pass.
        if let saved = KeptMerge(context: mergeSealContext([gate], onto: current, fetched: fetched, workflow: workflow),
                                  tips: [tested], check: checked, tests: testCount, cores: testedCores, ended: ranUntil) {
            try keepMerge(saved, gates: [gate])
        }
        try checkConfig(not: "Not merged: \(slug)'s passing result at \(tested.prefix(8)) on \(current.prefix(8)) is kept; after its tests")
        let nowWorkflow = self.workflow
        try checkSettings(nowWorkflow, not: "Not merged: \(slug)'s passing result at \(tested.prefix(8)) on \(current.prefix(8)) is kept; after its tests")
        try checkBattery(not: "Not merged")
        try checkMergePolicy(task, commit: commit)
        let carried = try carriedRemote(fetched, branch: commit, onto: current)
        switch ShellCancel.with(nil, { Worktrees.fastForward(root: root, base: base, to: tested, from: current,
                                                            landing: landingCheck("merge(\(slug))", carried: carried, workflow: nowWorkflow)) }) {
        case .merged:
            forgetKeptMerge([gate])
            // A head the vault didn't take doesn't stop the board's record: the merge has happened, and a merge run
            // again on a board that doesn't say so would record an empty one. Said when it's done, below.
            let unrecorded = recordLanding(base: base, from: current, to: tested, with: slug)
            // Not the tests red on the base too: they failed the rerun as well, and get a task of their own below.
            let flakes = (flaked.map { MergeRerun.flakes(in: $0.failed) } ?? []).filter { !(redOnBase?.tests.contains($0) ?? false) }
            // Each flaky test's failure lines, where every session can read them (the merge's log is in the vault).
            let flakeLines = flaked.map { MergeRerun.evidence(in: $0.failed, tests: flakes) } ?? [:]
            // One moment for the file's day and the ledger's entry.
            let flakedAt = Date()
            let flakeLog = flakeLines.isEmpty ? nil : saveFlakeEvidence(flakeLines, tests: flakes, slug: slug, commit: tested, at: flakedAt)
            // Its receipt, written with the merge: its transcripts read before the board's lock is taken.
            let usage = receiptUsage(task)
            let build = runningBuild()?.label
            let brought = Int(Git.run(["rev-list", "--count", "\(current)..\(tested)"], in: root).output)
            let flakePlan: FlakePlan
            var redPlan: [(test: String, slug: String, noted: Bool)] = []
            do { flakePlan = try store.update { board -> FlakePlan in
                guard let index = board.taskIndex(slug) else { return FlakePlan() }
                board.tasks[index].status = .done
                board.tasks[index].merged = LeadMergeRecord(commit: tested, tested: workflow.testCommand != nil, onto: current,
                                                             regression: workflow.regressionCommand.map { _ in true }, audited: audited ? nil : false,
                                                             branchHead: commit)
                noteCodexMerge(&board.tasks[index], head: commit, onto: current, workflow: workflow, auditor: gate.auditor)
                board.tasks[index].receipt = LeadReceipt(board.tasks[index], ending: .merged, questions: board.questions, usage: usage,
                                                         tests: workflow.testCommand == nil ? nil : testCount, mergeReruns: flaked == nil && redOnBase == nil ? 0 : 1,
                                                         commits: brought)
                board.tasks[index].receipt?.build = build
                // Merge-ready: its test run passed then (the team experiment's endpoint, as a dry run records it).
                board.tasks[index].receipt?.mergeReady = ranUntil.timeIntervalSince1970
                if let redOnBase {
                    redPlan = planRedOnBaseFixes(&board, tests: redOnBase.tests, rerun: redOnBase.rerun, slug: slug, onto: current, workflow: workflow)
                }
                return planFlakeFixes(&board, flakes: flakes, slug: slug, commit: tested, at: flakedAt, logged: Set(flakeLines.keys),
                                      log: flakeLog, load: begun?.load.first, filtered: flaked?.plan.filtered, workflow: workflow)
            } } catch {
                let text = "\(base) moved to \(tested.prefix(8)) with \(slug), but the board couldn't be written (\(error)), so its merge isn't recorded: check \(base) and the board before merging anything more."
                try? store.appendProgress(text)
                throw Problem(text: [unrecorded, text].compactMap { $0 }.joined(separator: " "))
            }
            let planned = flakePlan.planned
            sendFlakeNotes(flakePlan)
            sendFlakeNotes(FlakePlan(planned: redPlan))
            // A fix-the-flaky-test task (or an open one a due flake was noted in) merging fixes its test.
            noteFlakeFixes([(slug, tested)])
            // Nothing ran: say so, it isn't a pass.
            let untested = workflow.testCommand == nil
                ? " (merged without tests: no test_command\(workflow.problem.map { "; \($0)" } ?? ""). Set one with configure.)" : ""
            try? store.appendProgress("Merged \(slug): \(task.title)\(untested.isEmpty ? "" : " (without tests: no test_command)")\(audited ? "" : " (no audit: review none)")"
                + (dismissed.isEmpty ? "" : " (its audit's Important findings dismissed by the lead: \(dismissed.map(\.id).joined(separator: ", ")))")
                + ((gate.accepted?.settles).map { " (its \($0.integrity.rawValue) audit accepted by the lead as an exception for \($0.files.joined(separator: ", ")))" } ?? "")
                + (gate.staleAccepted.map { " (on a verdict that \($0.stale.text), accepted by the lead: \(Redaction.secrets(in: Self.clip($0.reason, 400))))" } ?? "")
                + buildNote)
            let ran = workflow.regressionCommand == nil ? "" : " (regression_command passed too.)"
            let patience = Self.loadPatience(waited)
            let unaudited = audited ? "" : " (No audit: review none, on its worker's done report and the tests that just passed.)"
            // Only the evidence of a done on the commit merged: an older one's claims aren't this commit's.
            let kept = try? vault.unaudited(root: root, task: slug)
            let evidence = kept?.reported == commit ? kept?.evidence.map { " Its worker's evidence: \($0.brief())" } ?? "" : ""
            let overruled = dismissed.isEmpty ? "" : " (Its audit was complete with its tests passing, and \(dismissed.count == 1 ? "the one Important finding that failed it" : "the \(dismissed.count) Important findings that failed it") you dismissed: "
                + dismissed.map { "\($0.id) \($0.place) (\(Self.clip($0.reason ?? "", 120)))" }.joined(separator: "; ") + ".)"
            let excepted = (gate.accepted?.settles).map { " (Its audit was \($0.integrity.rawValue) only for \($0.files.joined(separator: ", ")), outside the boundaries, which you accepted as an exception.)" } ?? ""
            var flakeNote = ""
            if let flaked {
                let names = flakes.joined(separator: ", ")
                let scope = flaked.plan.continuing ? "the unfinished and never-started suites" : flaked.plan.filtered ? "the failing tests only" : "the whole test command"
                let selection = flaked.plan.note?.components(separatedBy: "\n").first.map { " " + $0 } ?? ""
                try? store.appendProgress("Flaky in \(slug)'s merge: \(Self.clip(names, 300)) failed the first test run and passed its rerun (\(scope)); merged on the rerun" + selection)
                for (test, fix, noted) in planned {
                    try? store.appendProgress((noted ? "Noted in \(fix)'s context (an open task naming it; no new task)" : "Planned \(fix)")
                                              + ": \(test) flaked in \(slug)'s merge")
                }
                let due = planned.map { test, fix, noted -> String in
                    let what = noted ? "the open task \(fix) names it, so that's noted in its context and no new task was planned." : "planned \(fix) to fix it."
                    return "\(test) flaked: " + what
                }
                let what = flaked.plan.continuing ? "the unfinished and never-started suites" : flaked.plan.filtered ? "those tests" : "the whole test command"
                flakeNote = " (Its first test run failed on \(Self.clip(names, 300)) and the rerun of \(what) passed, so it merged on the rerun: recorded in the flake ledger, which status lists."
                let readable = flakeLog.map { " Each flaky test's failing lines, readable by its fixer: \(MergeRerun.evidenceFile(root: root, log: $0))." } ?? ""
                flakeNote += readable
                    + (due.isEmpty ? "" : " " + due.joined(separator: " "))
                    + tellRecurrences(flakePlan.recurred, slug: slug)
                    + ")"
            }
            if let redOnBase {
                flakeNote += tellRedOnBase(redOnBase.tests, planned: redPlan, slug: slug, base: base, onto: current)
                // Merged without them, and main is red all the same: the lead hears it, with the base run's first lines.
                mainIsRed((redOnBase.tests, false, redOnBase.onBase), rerun: redOnBase.rerun, slug: slug, onto: current, workflow: workflow, planned: redPlan)
            }
            let caughtUp = tellToCatchUp(merged: slug, from: current, to: tested, base: base)
            archiveFinished(force: false)
            let staleNote = gate.staleAccepted.map { " (Its passing audit \($0.stale.text): merged on it with your reason, in the progress log.)" } ?? ""
            let how = landedNote(slug, shape, landed: tested, onto: current, base: base).map { " (\($0))" } ?? ""
            let reply = "Merged \(slug) into \(base)\(untested).\(how) Next: cleanup(\(slug)). \(LeadPrompts.Policy.updates)\(overruled)\(excepted)\(staleNote)\(unaudited)\(ran)\(patience)\(evidence)\(flakeNote)\(caughtUp)"
            // An error, so auto_advance tells the lead too; the board and the branch already say merged.
            if let unrecorded { throw Problem(text: "\(unrecorded) \(reply)") }
            return MCPToolResult(text: reply)
        case .refused(let reason):
            throw Problem(text: "Not merged: \(reason)")
        }
    }

    /// What `planFlakeFixes` did: each test that flaked too often, the task that has it, and whether that's an open
    /// one's note (no new task); and each test that flaked for the first time since a fix for it merged.
    struct FlakePlan {
        var planned: [(test: String, slug: String, noted: Bool)] = []
        var recurred: [FlakeLedger.Recurrence] = []

        /// The fix tasks it planned, each audited for good (`sendFlakeNotes`): its contract lets its worker delete the
        /// test when the root cause can't be found, which no test run would catch.
        var audited: [String] { planned.filter { !$0.noted }.map(\.slug) }
    }

    /// The flake ledger's file (`FlakeLedgerStore`).
    var flakeLedger: FlakeLedgerStore { FlakeLedgerStore(root: root) }

    /// The flake ledger for `flakes` of `slug`'s merge (tested at `commit`, its run started at the 1-minute `load`, its
    /// rerun `filtered` or whole), and a task for each test that flaked once too often (once: `recordFlakes`), unless an
    /// open task names it already: its count goes in that task's context. Called under the board's lock: the board's
    /// own flakes from before the ledger's file move there first (`FlakeLedgerStore.migrate`).
    func planFlakeFixes(_ board: inout LeadBoard, flakes: [String], slug: String, commit: String, at date: Date, logged: Set<String>,
                        log: String?, load: Double? = nil, filtered: Bool? = nil, limit: Int = LeadBoard.flakeLimit,
                        workflow: LeadWorkflow) -> FlakePlan {
        guard !flakes.isEmpty else { return FlakePlan() }
        let ledgerStore = flakeLedger
        do {
            try ledgerStore.migrate(&board, tasks: { store.archived() })
            return try ledgerStore.update { ledger in
                let (due, recurred) = ledger.recordFlakes(flakes, task: slug, commit: commit, now: date.timeIntervalSince1970, logged: logged,
                                                          log: log, load: load, filtered: filtered, limit: limit)
                var plan = FlakePlan(recurred: recurred)
                plan.planned = due.map { test, _, counted in
                    if let open = board.openTask(naming: test), let index = board.taskIndex(open.id) {
                        // A new version of its contract: an audit under way hears of it once the board is written
                        // (`sendFlakeNotes`; this runs under the board's lock).
                        Self.appendContext(MergeRerun.flakeNote(test: test, flakes: counted, root: root), to: &board.tasks[index])
                        ledger.notePlanned(open.slug, for: test)
                        return (test, open.slug, true)
                    }
                    let title = "Fix the flaky test " + Self.clip(test, 60)
                    var fix = LeadTask(slug: Slug.make(title, taken: store.takenSlugs(board)), title: title,
                                       contract: MergeRerun.fixContract(test: test, flakes: counted, workflow: workflow, root: root))
                    fix.origin = LeadTask.Origin.flake.rawValue
                    // Audited, and never dropped by small_task_min (`sendFlakeNotes`): a quick "deleted it" needs a look.
                    fix.review = .audit
                    board.tasks.append(fix)
                    ledger.notePlanned(fix.slug, for: test)
                    return (test, fix.slug, false)
                }
                return plan
            }
        } catch {
            try? store.appendProgress("The flake ledger couldn't record \(Self.clip(flakes.joined(separator: ", "), 300)) from \(slug)'s merge: \(error)")
            return FlakePlan()
        }
    }

    /// The open tasks `plan` noted a flaky test in (a new version of each one's contract, see `planFlakeFixes`): an
    /// audit under way on one is sent what changed (`sendContractChange`). And the fix tasks it planned are audited for
    /// good, in the vault (what merge and small_task_min go by): one may delete its test, and a deletion done in
    /// minutes is just what small_task_min would drop to review none. Called once the board is written.
    func sendFlakeNotes(_ plan: FlakePlan) {
        for slug in Set(plan.planned.filter(\.noted).map(\.slug)) { _ = sendContractChange(slug) }
        for slug in plan.audited {
            _ = recordReview(.audit, slug: slug)
            noteSmallTask(slug, LeadVault.SmallTaskNote(kept: "a flaky test's fix, which may delete the test"))
        }
    }

    /// Moves the board's flakes from before the ledger's file there, once (`FlakeLedgerStore.migrate`).
    func migrateFlakes() {
        guard store.load().flakes != nil else { return }
        let archived = store.archived()
        try? store.update { board in try? flakeLedger.migrate(&board, tasks: { archived }) }
    }

    /// `merged` landed: each test a merged task was planned to fix is recorded fixed by it (`FlakeLedger.noteFixed`).
    func noteFlakeFixes(_ merged: [(slug: String, commit: String)]) {
        migrateFlakes()
        let now = Date().timeIntervalSince1970
        try? flakeLedger.update { ledger in
            for (slug, commit) in merged { ledger.noteFixed(slug, commit: commit, now: now) }
        }
    }

    /// Tells the lead, once each (`FlakeLedger.recordFlakes` marks it), of each test that flaked in `slug`'s merge
    /// though a task merged to fix it: the fix didn't hold. Its words, for the merge's result too.
    func tellRecurrences(_ recurred: [FlakeLedger.Recurrence], slug: String) -> String {
        guard !recurred.isEmpty else { return "" }
        let text = recurred.map { test, fix in
            "\(test) flaked again in \(slug)'s merge, though \(fix.fixedBy) merged to fix it (\(fix.commit.prefix(8)), \(LeadBoard.clock(fix.at)))."
        }.joined(separator: " ") + " The fix didn't hold: the flake has a task to fix it again (or a note in the open task that names it), its evidence in the flake ledger's files."
        for (test, fix) in recurred {
            try? store.appendProgress("Flaked again: \(test) in \(slug)'s merge, after \(fix.fixedBy) merged to fix it")
        }
        _ = try? tellLead(text, about: "flake ledger")
        return " " + text
    }

    /// Records a merge run that went to a rerun (`plan`), in the flake ledger: whether it passed, and the paired base
    /// run (`pairing`). Record only.
    func recordRerun(_ plan: MergeRerun.Plan, task: String, commit: String, base: String, passed: Bool, load: Double?, pairing: MergeRerun.Pairing,
                     redOnBase: [String]? = nil) {
        let paired = pairing.result
        let notes = [plan.note, paired?.note].compactMap { $0 }
        let record = LeadRerunRecord(task: task, commit: commit, at: Date().timeIntervalSince1970, tests: plan.tests, filtered: plan.filtered,
                                     passed: passed, load: load, baseCommit: paired == nil ? nil : base, base: paired?.base,
                                     baseNote: notes.isEmpty ? nil : notes.joined(separator: "\n"),
                                     redOnBase: redOnBase)
        try? flakeLedger.append(record)
    }

    /// A task to fix each of `tests`, which failed `slug`'s merge run, its rerun (`rerun`, its output) and the same run on
    /// `base` at `onto`, so the merge went ahead without them (`Worktrees.Check.passedRedOnBase`); or, when an open task
    /// names one already (a fix planned by an earlier merge, a flake's), a note in that task's context. Called under
    /// the board's lock: an audit under way on a noted task hears of it once the board is written (`sendFlakeNotes`).
    func planRedOnBaseFixes(_ board: inout LeadBoard, tests: [String], rerun: String, slug: String, onto: String,
                            workflow: LeadWorkflow, landed: Bool = true) -> [(test: String, slug: String, noted: Bool)] {
        let base = workflow.base
        let lines = MergeRerun.evidence(in: rerun, tests: tests)
        let planned = tests.map { test -> (test: String, slug: String, noted: Bool) in
            let said = "Merge rerun: \(test) failed \(slug)'s merge run, its rerun, and the same run on \(base) (\(onto.prefix(8))), so it's red on \(base) and didn't send \(slug) back: "
                + (landed ? "the merge went ahead without it." : "every merge fails on it while it's red, so merges wait on this fix.")
                + (lines[test].map { "\nIts failing lines in the rerun (secrets masked):\n" + $0.map { "    " + $0 }.joined(separator: "\n") } ?? "")
            if let open = board.openTask(naming: test), let index = board.taskIndex(open.id) {
                Self.appendContext(said, to: &board.tasks[index])
                return (test, open.slug, true)
            }
            let title = "Fix the test " + Self.clip(test, 60) + ", red on " + base
            var fix = LeadTask(slug: Slug.make(title, taken: store.takenSlugs(board)), title: title,
                               contract: MergeRerun.redOnBaseContract(test: test, workflow: workflow, context: said))
            fix.origin = LeadTask.Origin.flake.rawValue
            board.tasks.append(fix)
            return (test, fix.slug, false)
        }
        Self.putFirst(planned.map(\.slug), in: &board)
        return planned
    }

    /// Urgent: `slugs`' planned tasks moved before every other planned task, in their order, so auto_advance (which
    /// starts planned tasks in board order) starts them first. A test red on the base fails every merge.
    static func putFirst(_ slugs: [String], in board: inout LeadBoard) {
        var moving: [LeadTask] = []
        for slug in slugs where !moving.contains(where: { $0.slug == slug }) {
            guard let index = board.taskIndex(slug), board.tasks[index].status == .planned else { continue }
            moving.append(board.tasks.remove(at: index))
        }
        guard !moving.isEmpty else { return }
        let at = board.tasks.firstIndex { $0.status == .planned } ?? board.tasks.count
        board.tasks.insert(contentsOf: moving, at: at)
    }

    /// `red` failed a merge's run, its rerun and the same run on the base at `onto` (`MergeRerun.redOnBase`), and the
    /// merge (`slug`'s, or a batch's top) didn't go ahead on it: each test gets a fix task at the front of the plan (or a
    /// note in an open task naming it), the board keeps it (`LeadMainRed`), and the lead is told "main is red", with the
    /// base run's first failing lines, once for these tests on this commit. Returns what's said. `planned`: the merge
    /// went ahead without them (`Worktrees.Check.passedRedOnBase`), and planned their fixes already, with its own
    /// progress line (`tellRedOnBase`): the board keeps the red and the lead is told all the same.
    @discardableResult
    func mainIsRed(_ red: (red: [String], all: Bool, output: String), rerun: String, slug: String, onto: String, workflow: LeadWorkflow,
                   planned given: [(test: String, slug: String, noted: Bool)]? = nil) -> String {
        let evidence = MergeRerun.evidence(in: red.output, tests: red.red)
        var lines = Array(red.red.flatMap { evidence[$0] ?? [] }.prefix(8))
        if lines.isEmpty { lines = MergeRerun.capped(Array(red.output.components(separatedBy: "\n").filter { $0.contains("✘") }.prefix(8))) }
        var planned: [(test: String, slug: String, noted: Bool)] = []
        var record: LeadMainRed?
        var isNew = true
        // Read before the board's lock: the same red, still holding (records commits since), isn't told again.
        let earlier = store.load().mainRed
        let stillHolds = earlier.map { !mainRedLifted($0) } ?? false
        try? store.update { board in
            planned = given ?? planRedOnBaseFixes(&board, tests: red.red, rerun: rerun, slug: slug, onto: onto, workflow: workflow, landed: false)
            var fixes: [String] = []
            for fix in planned.map(\.slug) where !fixes.contains(fix) { fixes.append(fix) }
            let made = LeadMainRed(tests: red.red, onto: onto, at: Date().timeIntervalSince1970, all: red.all, fixes: fixes, lines: lines)
            if let old = board.mainRed, Set(old.tests) == Set(red.red), old.all == red.all,
               old.onto == onto || (old == earlier && stillHolds) { isNew = false }
            board.mainRed = made
            record = made
        }
        if given == nil { sendFlakeNotes(FlakePlan(planned: planned)) }
        guard let record else { return "\(workflow.base) is red: \(red.red.joined(separator: ", ")) (the board couldn't be written)." }
        let text = record.text(base: workflow.base)
        if isNew {
            if given == nil { try? store.appendProgress("\(workflow.base) is red in \(slug)'s merge: \(Self.clip(red.red.joined(separator: ", "), 300)) failed its run, its rerun and the same run on \(workflow.base) (\(onto.prefix(8))); nothing sent back for them"
                                      + (record.fixes.isEmpty ? "" : "; to fix first: \(record.fixes.joined(separator: ", "))")) }
            _ = try? tellLead(text, about: LeadAdvance.sender)
        }
        tellRunningWorkers()
        return text
    }

    /// What `task`'s worker hasn't heard of the base's red (`red`, the board's) and is told with its next message: the
    /// red tests, when they aren't the ones it was told (`LeadTask.mainRedTold`), or green again, when it was told red
    /// and the base isn't; and what it was told then. Nil when that's no news, or for a task fixing the red. The text is
    /// VibeSwitcher's own record of the failing tests, never a worker's words.
    static func mainRedNews(_ task: LeadTask, red: LeadMainRed?, base: String) -> (text: String, told: [String]?)? {
        mainRedNews(slug: task.slug, told: task.mainRedTold, red: red, base: base)
    }

    /// `mainRedNews` for a worker of task `slug` that was last told `told` (a team member's, `LeadTeamMember.mainRedTold`).
    static func mainRedNews(slug: String, told: [String]?, red: LeadMainRed?, base: String) -> (text: String, told: [String]?)? {
        if let red {
            guard !red.fixes.contains(slug), told.map(Set.init) != Set(red.tests) else { return nil }
            return (red.workerText(base: base), red.tests)
        }
        return told.map { (LeadMainRed.greenText(tests: $0, base: base), nil) }
    }

    /// Tells each running task's live worker (never a verifier) the base's red or green that's news to it
    /// (`mainRedNews`), one message each. One in review, failed or blocked hears it with the message that sends it back
    /// to work (`sent`). A team task's other live members are told as its worker is, each once (`memberMainRedNews`);
    /// one not told hears it with its next message (a wall post, `deliverWall`).
    func tellRunningWorkers() {
        guard let live = try? Set(listed().filter(\.live).map(\.id)) else { return }
        // Claimed under the board's lock: two merges finding the same red at once send it once.
        var sends: [(slug: String, member: String?, worker: String, news: (text: String, told: [String]?), before: [String]?)] = []
        try? store.update { board in
            for index in board.tasks.indices where board.tasks[index].status == .running {
                let task = board.tasks[index]
                if let worker = task.worker, worker != task.stopped, live.contains(worker),
                   let news = Self.mainRedNews(task, red: board.mainRed, base: base) {
                    board.tasks[index].mainRedTold = news.told
                    sends.append((task.slug, nil, worker, news, task.mainRedTold))
                }
                for told in Self.memberMainRedNews(task, red: board.mainRed, base: base, live: live) {
                    board.tasks[index].team?[told.at].mainRedTold = told.news.told
                    sends.append((task.slug, told.member.name, told.worker, told.news, told.member.mainRedTold))
                }
            }
        }
        for send in sends {
            let delivered = try? deliver(send.slug, worker: send.worker, text: send.news.text, clearDraft: false)
            if delivered.map(Self.went) != true { untell(send.slug, member: send.member, worker: send.worker, send.news.told, back: send.before) }
        }
    }

    /// A delivery that went (into its context, or its inbox), not one typed and left in its box.
    static func went(_ delivered: LeadDelivery.Delivered) -> Bool {
        if case .notSubmitted = delivered { return false } else { return true }
    }

    /// `slug`'s worker (its team's `member`, given) didn't get the base's red or green it was claimed told (`told`):
    /// its next message says it.
    func untell(_ slug: String, member name: String? = nil, worker: String, _ told: [String]?, back before: [String]?) {
        try? store.update { board in
            guard let index = board.taskIndex(slug) else { return }
            if let name {
                guard let at = board.tasks[index].team?.firstIndex(where: { $0.name == name }), at > 0,
                      board.tasks[index].team?[at].worker == worker, board.tasks[index].team?[at].mainRedTold == told else { return }
                board.tasks[index].team?[at].mainRedTold = before
                return
            }
            guard board.tasks[index].worker == worker, board.tasks[index].mainRedTold == told else { return }
            board.tasks[index].mainRedTold = before
        }
    }

    /// Whether `red` no longer holds merges: one of its fixes landed, or the base moved past `red.onto` by anything but
    /// the lead's records commits (which `mainIsRed`'s own progress line makes: they mustn't lift it, or every ready
    /// task would run its whole merge again on the same red tests, each round). A base git can't read lifts it.
    func mainRedLifted(_ red: LeadMainRed) -> Bool {
        let board = store.loadAll()
        if red.fixes.contains(where: { board.task($0)?.status == .done }) { return true }
        guard let head = branchHead(base) else { return true }
        guard head != red.onto else { return false }
        let log = Git.run(["log", "--format=%s", "\(red.onto)..\(head)"], in: root)
        guard log.ok, Git.run(["merge-base", "--is-ancestor", red.onto, head], in: root).ok else { return true }
        return log.output.split(separator: "\n").contains { !LeadRecords.isSubject($0) }
    }

    /// A merge's run passed on the base at `onto`, first time or on its rerun (`plan`'s, which shows each test it was
    /// for passing): nothing is red there that it ran. Running workers told it was red are told it's green again.
    func noteMainGreen(_ check: Worktrees.Check, rerun plan: MergeRerun.Plan?) {
        switch check {
        case .passed: break
        case .passedOnRerun(_, _, let again): guard let plan, MergeRerun.unshown(plan, rerun: again).isEmpty else { return }
        default: return
        }
        guard store.load().mainRed != nil else { return }
        try? store.update { board in board.mainRed = nil }
        tellRunningWorkers()
    }

    /// Why auto_advance doesn't merge `slug` now: the base is red on tests that are the whole failure of every merge
    /// (`LeadMainRed.holds`), and `slug` isn't their fix. Nil when it may merge.
    func mainRedHold(_ slug: String) -> String? {
        guard let red = store.load().mainRed, red.all, !red.fixes.contains(slug), red.holds(slug, lifted: mainRedLifted(red)) else { return nil }
        return "\(base) is red (\(Self.clip(red.tests.joined(separator: ", "), 200)) fail on \(base) itself at \(red.onto.prefix(8))), so any merge would fail on them: "
            + (red.fixes.isEmpty ? "it waits for \(base) to move." : "it waits for \(red.fixes.joined(separator: ", ")) to land.")
    }

    /// What a merge that went ahead on `tests` red on `base` too says, and the progress log: which task fixes each.
    func tellRedOnBase(_ tests: [String], planned: [(test: String, slug: String, noted: Bool)], slug: String, base: String, onto: String) -> String {
        let names = Self.clip(tests.joined(separator: ", "), 300)
        try? store.appendProgress("Red on \(base) in \(slug)'s merge: \(names) failed its run, its rerun, and the same run on \(base) (\(onto.prefix(8))); merged without them")
        for (test, fix, noted) in planned {
            try? store.appendProgress((noted ? "Noted in \(fix)'s context (an open task naming it; no new task)" : "Planned \(fix)") + ": \(test) is red on \(base)")
        }
        return " (Its rerun failed on \(names), which failed on \(base) (\(onto.prefix(8))) too, and the rest of its checks passed without them: red before the branch, so it merged. Recorded in the flake ledger. "
            + planned.map { test, fix, noted in noted ? "\(test): noted in the open task \(fix), which names it." : "\(test): planned \(fix) to fix it." }.joined(separator: " ")
            + ")"
    }

    /// The base run of a merge's failing tests on `base` after its rerun failed (`MergeRerun.baseline`).
    func baseline(on base: String, plan: @escaping () -> MergeRerun.Plan?, pairing: MergeRerun.Pairing) -> Worktrees.Baseline {
        MergeRerun.baseline(commit: base, plan: plan, workflow: workflow, pairing: pairing)
    }

    /// Before a merge of `merging` rebases: the records committed first when they have changes not committed
    /// (`LeadRecords.commitBeforeMerge`); the merge calls it holding its lock on the base (`holdingBaseLock`), past
    /// its gate and its waits, and rebases onto the commit it returns (nil: none was made). Noted in the progress log
    /// only when the last merge failed on one of them or a redaction waited: the routine commit before each merge adds
    /// no line of its own (it would leave the records changed again after every one), and a routine commit that waits
    /// or fails shows in status (`statusLine`).
    @discardableResult
    func commitRecordsFirst(not merging: String, holdingBaseLock: Bool = false) -> String? {
        let failedOn = records.mergeFailedOn
        let noted = !failedOn.isEmpty || !LeadRedaction.pending(store).isEmpty
        guard let outcome = records.commitBeforeMerge(base: base, holdingBaseLock: holdingBaseLock) else { return nil }
        // A commit the vault couldn't record (`LandedMoves`) landed all the same: the merge goes on from it, or its
        // fast-forward would find the base moved under it.
        let made: String? = switch outcome {
        case .committed(let commit): commit
        case .failed: records.landed.noted(base: base).flatMap { $0 == branchHead(base) ? $0 : nil }
        default: nil
        }
        guard noted else { return made }
        let why = failedOn.isEmpty ? "a redaction (redact_record) waited" : "the last merge failed on \(failedOn.joined(separator: ", "))"
        switch outcome {
        case .committed(let commit):
            try? store.appendProgress("Committed the records at \(commit.prefix(8)) before merging \(merging): \(why)")
        case .recorded(let commit):
            try? store.appendProgress("Committed the records in their own repository at \(commit.prefix(8)) before merging \(merging): \(why)")
        case .waiting(let text), .failed(let text):
            // The refusal may quote the line main has that the records lost (`Worktrees.landingRefusal`): a line the
            // lints fail on, put back into progress.md, would fail every merge again. The lead hears it whole; the log
            // keeps it only when it's clean.
            let clean = RecordLint.problems(in: text, lints: recordLints()).isEmpty
            try? store.appendProgress("The records couldn't be committed before merging \(merging) (\(why))"
                                      + (clean ? ": \(text)" : "; why is in the lead's reports (it quotes a line the records lints fail on)"))
            if !clean { _ = try? tellLead("The records couldn't be committed before merging \(merging) (\(why)): \(text) Clear the line with redact_record.", about: LeadAdvance.sender) }
        case .unchanged, .local: break
        }
        return made
    }

    /// The base moves only through merges and reverts: anything else that moved it from where the vault last saw it
    /// (a worker's git, a hand-made commit) is something nobody audited, and is refused (`BaseMoveRefusal`). Except
    /// the user's own commits, which the vault takes when their sessions' hooks account for every one.
    ///
    /// A host that didn't answer isn't "none recorded": nothing is recorded then, and the caller stops. A move of the
    /// lead's own that the vault couldn't record (`recordLanding`) is recorded now rather than refused.
    func checkBaseMoves(base: String, current: String) throws {
        let recorded = try recordedHead(base, "the lead last left \(base)", not: "Stopped, nothing changed")
        if let known = recorded, known != current {
            do {
                if try records.landed.settle(base: base, known: known, current: current, root: root, vault: vault) {
                    try? store.appendProgress("Recorded \(base) at \(current.prefix(8)): the lead's own move, which the vault couldn't record when it landed")
                    return
                }
            } catch {
                throw Problem(text: "Stopped, nothing changed: \(base) is at \(current.prefix(8)), the lead's own move, and the vault still couldn't record it. \(error) Try again once the session host answers.")
            }
            let move = Result { try vault.acceptMove(root: root, branch: base) }
            guard case .success(let taken) = move, taken.accepted, taken.to == current else {
                // Its merges wait on the user now: the window tells them (`AlertRules.baseMoved`).
                LeadVault.BaseMoveRefusal.mark(base: base, current: current, move: move, root: root)
                throw Problem(text: LeadVault.moveRefusal(base: base, known: known, current: current, move: move, root: root))
            }
            try? store.update { $0.updates.append(LeadUpdate(title: "Took \(taken.count) on \(base)", body: taken.acceptedLine)) }
            try? store.appendProgress(taken.acceptedLine)
        } else if recorded == nil {
            try vault.setHead(current, root: root, branch: base)
        }
    }

    /// `base` was fast-forwarded from `from` to `to` (with `what`): the vault records it. Nil when it did. Else what's
    /// wrong, said in the progress log too, and the move noted (`LandedMoves`) so this server's next check of the base
    /// finishes recording it instead of refusing the lead's own merge as a move nobody made.
    func recordLanding(base: String, from: String, to: String, with what: String) -> String? {
        do {
            try vault.setHead(to, root: root, branch: base)
            return nil
        } catch {
            records.landed.note(base: base, from: from, to: to)
            let text = "\(base) moved to \(to.prefix(8)) with \(what), but the vault couldn't record its head (\(error)). The next merge from this tool server records it and doesn't take it for a move nobody made; if the server restarts first, that merge asks the user about it."
            try? store.appendProgress(text)
            return text
        }
    }

    /// Undoes a merged task in one step: one commit on top of the base reverts the commits its merge put there (the
    /// board's `merged.onto..merged.commit`), made and tested where no agent works (`Worktrees.revertAndTest`), and the
    /// base fast-forwards to it. It keeps what merge keeps: the battery hold, the Mac-wide test lock, the load wait,
    /// the guarded settings, one move of the base at a time, and the base-move check. It only adds a commit: a failed
    /// test run or a conflict with what came later leaves the base as it was, the task merged.
    private func revert(_ slug: String, reason given: String) throws -> MCPToolResult {
        let reason = given.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reason.isEmpty else {
            throw Problem(text: "Not reverted: say what the merge broke (reason), in one line; it goes into the revert commit and the task's record.")
        }
        guard let task = store.loadAll().task(slug) else { throw Problem(text: "No task \(slug).") }
        if task.status == .reverted {
            throw Problem(text: "\(slug) is reverted already" + (task.merged?.revertedBy.map { " (by \($0.prefix(8)))" } ?? "") + ". Nothing to do.")
        }
        guard task.status == .done, let merged = task.merged else {
            throw Problem(text: "Not reverted: \(slug) isn't merged (it's \(Self.shownState(task))), so nothing of it is on the base to undo.")
        }
        guard let onto = merged.onto else {
            throw Problem(text: "Not reverted: \(slug) merged (at \(merged.commit.prefix(8))) before the board recorded the commit it went onto, so which commits it brought can't be told for sure. "
                          + "Revert it by hand, or plan a fix-forward task (add_task).")
        }
        if let by = merged.revertedBy {
            throw Problem(text: "Not reverted: \(by.prefix(8)) on the base already reverts \(slug)'s merge (all or part of it). `git show \(by.prefix(8))` shows what it undid; a fix-forward task (add_task) handles anything left.")
        }
        try checkBattery(not: "Not reverted")
        guard let lock = FileLock.attempt((store.folder as NSString).appendingPathComponent("run/merge-\(slug).lock")) else {
            throw Problem(text: "A merge or revert of \(slug) is already running; its result comes back to the call that started it.")
        }
        defer { lock.release() }
        let workflow = self.workflow
        try checkSettings(workflow, not: "Not reverted (nothing was tested)")
        let base = workflow.base
        // One move of the branch at a time, merges and reverts alike: each checks the head the other one moves.
        let baseLock = vault.scratch(root: root, "merge-into-\(LeadVault.hash(base).prefix(16)).lock")
        try vault.ensurePrivate(baseLock.deletingLastPathComponent())
        guard let held = FileLock.attempt(baseLock.path) else {
            throw Problem(text: "A merge or revert into \(base) is running; revert \(slug) when it's done.")
        }
        defer { held.release() }
        guard let current = branchHead(base) else { throw Problem(text: "There's no branch \(base) to revert on.") }
        try checkBaseMoves(base: base, current: current)
        if let lock = Worktrees.indexLock(blocking: base, root: root) {
            throw Problem(text: "Not reverted (nothing was tested): \(Worktrees.refusal(lock))")
        }
        let range = "\(onto)..\(merged.commit)"
        let listed = Git.run(["rev-list", range], in: root)
        let commits = listed.output.split(whereSeparator: \.isNewline).map(String.init)
        guard listed.ok, !commits.isEmpty else {
            throw Problem(text: "Not reverted: the commits \(slug)'s merge brought (\(onto.prefix(8))..\(merged.commit.prefix(8))) can't be listed: \(Worktrees.said(listed))")
        }
        let asMerge: Bool
        switch Worktrees.landedAsMerge(onto: onto, commit: merged.commit, head: merged.branchHead, root: root) {
        case .success(let landed): asMerge = landed
        case .failure(let failure): throw Problem(text: "Not reverted (nothing was tested): \(failure) \(base) is as it was.")
        }
        // A branch's own edits to the lead's records never land: a merge commit that changed them brought a remote's
        // lines (`Worktrees.landAsMerge`), and undoing it would take lines out of records that only grow.
        if asMerge, let records = workflow.recordsDir {
            let changed = Git.run(["diff", "--name-only", onto, merged.commit, "--"] + LeadRecords.paths(records), in: root)
            guard changed.ok, changed.output.isEmpty else {
                throw Problem(text: "Not reverted (nothing was tested): \(slug) landed as a merge commit (\(merged.commit.prefix(8))) that "
                              + (changed.ok ? "brought lines of the lead's records (\(records)) with it, and a revert would take them out"
                                            : "can't be checked for lines of the lead's records (\(Worktrees.said(changed)))")
                              + "; revert it by hand, or plan a fix-forward task (add_task). \(base) is as it was.")
            }
        }
        try checkConfig(not: "Not reverted (nothing was tested)")
        let waited = try waitForLoad(workflow, slug: slug, doing: "revert", done: "reverted")
        try checkConfig(not: "Not reverted (nothing was tested)")
        // `LeadReverts` reads the hashes from the message, as git's own revert writes them. A merge commit's names it
        // alone: the commits it joined are still the branches' own.
        let message = "Revert \(slug): \(Self.clip(task.title, 60))\n\n\(reason)\n\n"
            + (asMerge ? "This reverts commit \(merged.commit), reversing\nchanges made to \(onto)."
                       : commits.map { "This reverts commit \($0)." }.joined(separator: "\n"))
        let made: String
        // The base's code runs from here, outside any session: the team isn't quiet (`ConfigSeal`). Unmarked, it
        // doesn't run.
        let mark = try markBranchRun(not: "Not reverted (nothing was tested)")
        defer { endBranchRun(mark) }
        switch Worktrees.revertAndTest(root: root, onto: onto, commit: merged.commit, head: merged.branchHead, base: current, message: message,
                                       setup: workflow.initCommand, test: workflow.mergeChecks,
                                       scratch: vault.scratch(root: root, "revert-\(slug)"), home: vault.scratch(root: root, "revert-\(slug)-home"),
                                       timeout: workflow.testTimeout, lock: heavyLock(workflow)) {
        case .passed(let commit):
            // What its tests wrote outside the checkout (the agents' config) holds the revert, whatever they said.
            try checkConfig(not: "Not reverted: the tests passed with \(slug) reverted, and after them")
            made = commit
        case .conflict(let files):
            let shown = laterTouches(files.prefix(12).map { $0 }, slug: slug, after: merged.commit, current: current)
            throw Problem(text: "Not reverted: reverting \(slug) conflicts with what \(base) did since it merged, in \(files.count) file\(files.count == 1 ? "" : "s"): "
                          + shown.joined(separator: "; ") + (files.count > 12 ? "; …" : "") + ". \(base) is as it was, and \(slug) stays merged. "
                          + "Undoing it would mean undoing those too: plan a fix-forward task instead (add_task), saying what \(slug) broke (\(Self.clip(reason, 120))).")
        case .failed(let output):
            _ = saveMergeLog(output, slug: slug, name: "revert-test.log")
            let copy = copyMergeLog(output, slug: slug, commit: merged.commit, name: "revert-test.log", inWorktree: false)
            let which = output.hasPrefix("init_command failed:\n") ? "init_command" : "test command"
            throw Problem(text: "Not reverted: the \(which) fails with \(slug) reverted on \(base). \(base) is as it was, and \(slug) stays merged.\n\(MergeFailure.detail(scrubbed(output)))\n"
                          + copy.said("Full output")
                          + "\nIf the tests fail without the change too, fix forward (add_task); if they only fail reverted, its later work depends on it.")
        case .hung(let command, let after, let output, let stall):
            _ = saveMergeLog(output, slug: slug, name: "revert-test.log")
            let copy = copyMergeLog(output, slug: slug, commit: merged.commit, name: "revert-test.log", inWorktree: false)
            throw Problem(text: "Not reverted: the \(command) \(Worktrees.hung(after: after, stall: stall)) with \(slug) reverted on \(base), and was stopped with everything started under it. \(base) is as it was. "
                          + copy.said("The output so far", stop: ".") + " " + MergeRerun.causeText(scrubbed(output)) + "\n" + MergeFailure.end(of: scrubbed(output)))
        case .cancelled:
            throw Problem(text: "The revert of \(slug) was cancelled; \(base) is as it was, and \(slug) stays merged.")
        case .error(let text):
            throw Problem(text: "Not reverted: \(text) \(base) is as it was.")
        }
        if ShellCancel.current?.isCancelled == true {
            throw Problem(text: "The revert of \(slug) was cancelled after its checks passed; \(base) is as it was, and \(slug) stays merged.")
        }
        switch ShellCancel.with(nil, { Worktrees.fastForward(root: root, base: base, to: made, from: current,
                                                            landing: landingCheck("revert(\(slug))", workflow: workflow)) }) {
        case .merged:
            if let unrecorded = recordLanding(base: base, from: current, to: made, with: "the revert of \(slug)") { throw Problem(text: unrecorded) }
            let now = Date().timeIntervalSince1970
            try store.update { board in
                guard let index = store.restore(slug, into: &board) else { return }
                board.tasks[index].status = .reverted
                board.tasks[index].merged?.revertedBy = made
                board.tasks[index].merged?.revertedAt = now
                board.tasks[index].merged?.revertReason = reason
            }
            try? store.appendProgress("Reverted \(slug): \(task.title), by \(made.prefix(8)) (\(Self.clip(reason, 200)))")
            let untested = workflow.testCommand == nil
                ? " (reverted without tests: no test_command\(workflow.problem.map { "; \($0)" } ?? ""). Set one with configure.)" : " The test command passed on it."
            let patience = Self.loadPatience(waited)
            let caughtUp = tellToCatchUp(merged: "the revert of \(slug)", from: current, to: made, base: base)
            let undone = asMerge ? "the merge commit it landed as (\(merged.commit.prefix(8)), back to its first parent \(onto.prefix(8)))"
                : "the \(commits.count) commit\(commits.count == 1 ? "" : "s") its merge brought (\(onto.prefix(8))..\(merged.commit.prefix(8)))"
            let kept = asMerge ? " Its branch's commits and the heads it merged stay in \(base)'s history, so merging them again brings nothing back: to have their work again, revert \(made.prefix(8)) first." : ""
            return MCPToolResult(text: "Reverted \(slug) on \(base): one commit, \(made.prefix(8)) “Revert \(slug)”, undoes \(undone).\(untested) \(slug) reads reverted.\(kept) "
                                 + "Next: post_update what was undone and why (the user installs as usual), and record_incident(what, evidence, task: \(slug)) so what broke becomes a check before merge. "
                                 + "If its work is still wanted, plan a new task (add_task) that does it again without what broke.\(patience)\(caughtUp)")
        case .refused(let why):
            throw Problem(text: "Not reverted: \(why) The revert commit wasn't put on \(base); \(slug) stays merged.")
        }
    }

    /// For each of `files` (a revert's conflicts), who changed it on the base after `slug`'s merge (`after`) up to
    /// `current`: the later tasks whose merged ranges (`merged.onto..merged.commit`) hold such a commit, and the
    /// commits no task's range holds (the user's own), by hash and subject.
    private func laterTouches(_ files: [String], slug: String, after: String, current: String) -> [String] {
        let lines = { (output: String) in output.split(whereSeparator: \.isNewline).map(String.init) }
        var owner: [String: String] = [:]
        for task in store.loadAll().tasks where task.slug != slug {
            guard let merged = task.merged, let onto = merged.onto else { continue }
            let listed = Git.run(["rev-list", "\(onto)..\(merged.commit)"], in: root)
            guard listed.ok else { continue }
            for commit in lines(listed.output) { owner[commit] = task.slug }
        }
        return files.map { file in
            let log = Git.run(["log", "--format=%H%x1f%s", "\(after)..\(current)", "--", file], in: root)
            var tasks: [String] = [], others: [String] = []
            for entry in lines(log.output) {
                let parts = entry.split(separator: "\u{1f}", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                if let task = owner[parts[0]] {
                    if !tasks.contains(task) { tasks.append(task) }
                } else {
                    others.append("\(parts[0].prefix(8)) “\(Self.clip(parts.count > 1 ? parts[1] : "", 60))”")
                }
            }
            var who: [String] = []
            if !tasks.isEmpty { who.append((tasks.count == 1 ? "task " : "tasks ") + tasks.joined(separator: ", ")) }
            if !others.isEmpty {
                who.append((others.count == 1 ? "commit " : "commits ") + others.prefix(3).joined(separator: ", ") + (others.count > 3 ? ", …" : ""))
            }
            return file + (who.isEmpty ? " (no later commit changed it)" : " (changed since by " + who.joined(separator: " and ") + ")")
        }
    }

    /// After `merged`'s merge moved `base` from `old` to `new`: each running task whose branch changes a file the merge
    /// changed too gets one message to its worker to merge `base` now, naming the files, while the conflict is still
    /// small (2026-10-25: 21 merge conflicts cost 40.7 task-hours, most found only at merge). Branches that overlap no
    /// file get nothing; the lead's records count in neither. What the lead's result says about it ("" for nothing).
    func tellToCatchUp(merged: String, from old: String, to new: String, base: String) -> String {
        let records = Set(workflow.recordsDir.map(LeadRecords.paths) ?? [])
        let lines = { (output: String) in output.split(whereSeparator: \.isNewline).map(String.init) }
        let moved = Git.run(["diff", "--name-only", old, new], in: root)
        let changed = Set(moved.ok ? lines(moved.output) : []).subtracting(records)
        guard !changed.isEmpty else { return "" }
        var told: [String] = []
        for task in store.load().tasks where task.status == .running && task.slug != merged {
            // What the branch changes since it last took the base in.
            let diff = Git.run(["diff", "--name-only", "\(new)...\(Worktrees.branch(task.slug))"], in: root)
            guard diff.ok else { continue }
            // A team task's: its members' branches' too (`memberBranches`).
            let members = memberBranches(task).map { Git.run(["diff", "--name-only", "\(new)...\($0)"], in: root) }.filter(\.ok)
            let files = Set(([diff] + members).flatMap { lines($0.output) }).filter(changed.contains).sorted()
            guard !files.isEmpty else { continue }
            let said = tellWorker(task, LeadDelivery.catchUp(base: base, merged: merged, files: files))
                + tellMembersToCatchUp(task, base: base, merged: merged, files: files)
            told.append("\(task.slug) (\(files.prefix(4).joined(separator: ", "))\(files.count > 4 ? ", …" : "")): \(said)")
        }
        return told.isEmpty ? "" : " \(merged) changed files that running branches change too, so their workers were told to merge \(base) now: " + told.joined(separator: " ")
    }

    /// Why `slug`'s merge needs a passing audit, in a sentence; nil when it doesn't: review none on the board and in
    /// the vault (only the lead lowers it there), no audit started on it (once one is, its verdict decides), and its
    /// branch at `commit` touches nothing in sensitive_paths (always audited, whatever its review says).
    /// Past those, the risk check (see `LeadRisk`): its deterministic triggers on what the branch changes, then, with
    /// `model` (merge, and auto_advance's step to it, in the lead's server), headless Claude's word. A raise is the
    /// vault's review audit from then on (`raiseReview`), never lowered by it.
    func reviewNeeded(_ slug: String, commit: String?, model: Bool = false) -> String? {
        let task = store.load().task(slug)
        let level = task?.reviewLevel ?? .none
        let kept: LeadVault.Unaudited
        do { kept = try vault.unaudited(root: root, task: slug) } catch {
            return "Its review level can't be read from the vault (\(error)), so it's audited."
        }
        // Codex's work: a Claude verifier's passing audit, whatever the board's or the vault's review says.
        if let codex = task?.codexAudit { return codex }
        if level.atLeast(kept.review) == .audit {
            return "Its review is audit." + (task?.riskRaised.map { " (audited: \($0.reason), as the risk check found.)" } ?? "")
        }
        if vault.current(.verifier, root: root, task: slug) != nil { return "An audit was started on it: its verdict decides." }
        guard let commit else { return "Its branch \(Worktrees.branch(slug)) isn't there." }
        let workflow = self.workflow
        let diff = Self.changedFiles("\(workflow.base)...\(commit)", root: root)
        guard diff.ok else { return "Which files it changes can't be told (\(diff.error)), so it's audited." }
        let sensitive = diff.output.split(whereSeparator: \.isNewline).map(String.init).filter { path in
            workflow.sensitiveGlobs.contains { LeadWorkflow.matches(path, glob: $0) }
        }
        guard sensitive.isEmpty else {
            return "It touches sensitive_paths (" + sensitive.prefix(8).joined(separator: ", ") + (sensitive.count > 8 ? ", …" : "")
                + "), so it's treated as audit whatever its review says."
        }
        // Only the commit its worker reported done on: one committed since isn't finished work yet (merge refuses it
        // for that), and a raise or a model's answer on it would be on work nobody said is done.
        guard kept.reported == commit else { return nil }
        return riskRaise(task, commit: commit, workflow: workflow, model: model)
    }

    // MARK: Small tasks (`LeadSmallTask`)

    /// Why `task` at `head` doesn't qualify for small_task_min's drop to review none; nil when it does: what the vault
    /// keeps of it and the board (`LeadSmallTask.ineligible`), then its branch's paths and the risk check's deterministic
    /// triggers (the model pass runs after the drop, as for any review none task, and can only raise it). `facts`: the
    /// vault's, as read (nil: read them here).
    func smallTaskIneligible(_ task: LeadTask, head: String, facts given: LeadVault.SmallTaskFacts?? = nil, redrop: Bool = false) -> String? {
        let workflow = self.workflow
        let facts: LeadVault.SmallTaskFacts?
        if let given { facts = given } else {
            do { facts = try vault.smallTaskFacts(root: root, task: task.slug) } catch { return "the vault can't be read (\(error))" }
        }
        // The settings it's judged by (small_task_min, the sample, sensitive and strict paths, what the risk check reads)
        // count only as the lead last set them with configure: any session of the team can write workflow.md, and a
        // worker that raised small_task_min for its done report could set it back before merge looks. Judged on this
        // one read of the file; a guard rail the vault has no record of keeps the audit.
        let recorded: [String: String]
        do { recorded = try vault.guardedSettings(root: root) ?? [:] } catch { return "the vault can't say what the lead last set workflow.md's settings to (\(error))" }
        let hashes = LeadVault.guardedHashes(workflow)
        let unset = LeadVault.guardedKeys.filter { recorded[$0] == nil }
        if !unset.isEmpty { return "the vault has no record of workflow.md's \(unset.joined(separator: ", ")) as the lead set it" }
        let changed = LeadVault.guardedKeys.filter { recorded[$0] != hashes[$0] }
        if !changed.isEmpty { return "workflow.md's \(changed.joined(separator: ", ")) isn't what the lead last set with configure" }
        let rounds = max(task.audits?.rounds ?? 0, vault.audits(root: root, task: task.slug)?.rounds ?? 0)
        if let why = LeadSmallTask.ineligible(task, facts: facts, workflow: workflow, auditRounds: rounds, redrop: redrop) { return why }
        let range = "\(workflow.base)...\(head)"
        let diff = Self.changedFiles(range, root: root)
        guard diff.ok else { return "which files it changes can't be told (\(diff.error))" }
        let files = diff.output.split(whereSeparator: \.isNewline).map(String.init)
        let sensitive = files.filter { path in workflow.sensitiveGlobs.contains { LeadWorkflow.matches(path, glob: $0) } }
        if !sensitive.isEmpty { return "it touches sensitive_paths (\(LeadRisk.list(sensitive)))" }
        let strict = files.filter { path in (workflow.strictGlobs ?? []).contains { LeadWorkflow.matches(path, glob: $0) } }
        if !strict.isEmpty { return "it touches strict_paths (\(LeadRisk.list(strict)))" }
        let numstat = Git.run(["diff", "--numstat", "--no-color", range], in: root)
        guard numstat.ok else { return "what its branch changes can't be read for the risk check (\(numstat.error))" }
        if let flagged = LeadRisk.deterministic(changes: LeadRisk.changes(numstat: numstat.output), patch: {
            let patch = Git.run(["diff", "-U0", "--no-color", range], in: root)
            return patch.ok ? patch.output : nil
        }, workflow: workflow) {
            return "the risk check flags it: \(flagged)"
        }
        return nil
    }

    /// The minutes of work (as the vault counted them) `slug`'s done report on `head` would be dropped to review none
    /// for: its review is audit, no audit has started on it, and it qualifies; nil when it wouldn't be.
    func smallTaskQualifies(_ slug: String, head: String?) -> Int? {
        guard let head, let task = store.load().task(slug) else { return nil }
        guard let kept = try? vault.unaudited(root: root, task: slug), task.reviewLevel.atLeast(kept.review) == .audit,
              vault.current(.verifier, root: root, task: slug) == nil, task.auditHeld == nil,
              let facts = try? vault.smallTaskFacts(root: root, task: slug), facts.dropped == nil else { return nil }
        return smallTaskIneligible(task, head: head, facts: .some(facts)) == nil ? Int((facts.worked ?? 0) / 60) : nil
    }

    /// Notes `note` on `slug` in the vault (the lead's tool server only: the host refuses anyone else's), for
    /// small_task_min. A note that can't be recorded leaves the task audited, as nothing on record does.
    func noteSmallTask(_ slug: String, _ note: LeadVault.SmallTaskNote) {
        guard role == .lead else { return }
        try? vault.noteSmallTask(note, root: root, task: slug)
    }

    /// auto_advance's step at a done report (lead only: the vault takes a review level from the lead alone): a review
    /// audit task that qualifies has its review dropped to none for this round, in the vault and on the board, recorded
    /// on it and in progress.md; one dropped earlier that no longer qualifies (a raise, more work) goes back to audit,
    /// for good. What decides is the vault's (`LeadVault.SmallTaskFacts`), never only the board's.
    func advanceSmallTask(_ slug: String, head: String) {
        guard role == .lead, let task = store.load().task(slug), let facts = try? vault.smallTaskFacts(root: root, task: slug) else { return }
        if facts.dropped != nil {
            if facts.kept == nil, let why = smallTaskIneligible(task, head: head, facts: .some(facts), redrop: true) {
                restoreSmallTask(slug, "at \(head.prefix(8)): \(why)")
            }
            return
        }
        // Only on its worker's done report on this head: work nobody said is done isn't judged.
        guard (try? vault.unaudited(root: root, task: slug))?.reported == head, let minutes = smallTaskQualifies(slug, head: head) else { return }
        // Recorded as dropped first: a drop the vault doesn't know of would never be undone.
        do {
            try vault.noteSmallTask(LeadVault.SmallTaskNote(dropped: head), root: root, task: slug)
            try vault.setReview(.none, root: root, task: slug)
        } catch { return }
        try? store.update { board in
            guard let index = board.taskIndex(slug) else { return }
            board.tasks[index].review = LeadTask.Review.none
            board.tasks[index].auditNeeded = nil
            board.tasks[index].smallTask = LeadSmallTask(minutes: minutes, commit: head)
        }
        try? store.appendProgress(LeadSmallTask.progressText(slug, minutes: minutes))
    }

    /// small_task_min's round ends (`why`): when the vault says it was dropped, it's audited for good from now.
    func endSmallTaskRound(_ slug: String, _ why: String) {
        guard role == .lead, (try? vault.smallTaskFacts(root: root, task: slug))?.dropped != nil else { return }
        restoreSmallTask(slug, why)
    }

    /// `slug` is audited for good from now (`why`): noted in the vault, and when small_task_min dropped it, its review
    /// goes back to audit, the vault's first, the board's and progress.md after. A new round (the lead's tools sending it
    /// back to work, a restart, a re-roll), a raise by the risk check or the sample, or a drop that no longer qualifies.
    func restoreSmallTask(_ slug: String, _ why: String) {
        guard role == .lead else { return }
        let facts = try? vault.smallTaskFacts(root: root, task: slug)
        try? vault.noteSmallTask(LeadVault.SmallTaskNote(kept: why), root: root, task: slug)
        guard facts?.dropped != nil, facts?.kept == nil else { return }
        try? vault.setReview(.audit, root: root, task: slug)
        try? store.update { board in
            guard let index = board.taskIndex(slug) else { return }
            board.tasks[index].review = .audit
            if board.tasks[index].smallTask?.restored == nil { board.tasks[index].smallTask?.restored = why }
        }
        try? store.appendProgress("\(slug) small task: back to audit (\(why))")
    }

    /// What `LeadRisk` says of `task`'s branch at `commit`, as reviewNeeded's sentence; nil: it stays review none. The
    /// model pass runs only when nothing deterministic raised it, once per commit, and its keep, error or timeout leave
    /// the deterministic result. Only the stat, the contract and the base branch's REVIEW.md go to it.
    private func riskRaise(_ task: LeadTask?, commit: String, workflow: LeadWorkflow, model: Bool) -> String? {
        guard let task else { return nil }
        let range = "\(workflow.base)...\(commit)"
        let numstat = Git.run(["diff", "--numstat", "--no-color", range], in: root)
        guard numstat.ok else { return "What its branch changes can't be read for the risk check (\(numstat.error)), so it's audited." }
        var reason = LeadRisk.deterministic(changes: LeadRisk.changes(numstat: numstat.output), patch: {
            let patch = Git.run(["diff", "-U0", "--no-color", range], in: root)
            return patch.ok ? patch.output : nil
        }, workflow: workflow)
        var byModel = false
        if reason == nil, model, workflow.riskModelInForce, let ask = riskModel {
            let key = "\(task.slug)@\(commit)"
            riskLock.lock()
            let asked = riskAnswers[key]
            riskLock.unlock()
            let answer: String?
            if let asked {
                answer = asked
            } else {
                let stat = Git.run(["diff", "--stat", "--no-color", range], in: root)
                let prompt = LeadRisk.prompt(stat: stat.ok ? stat.output : "(the stat can't be read)", contract: WorkerBrief.render(task),
                                             guide: LeadRisk.reviewGuide(root: root, base: workflow.base))
                if case .raise(let why)? = LeadRisk.parse(ask(prompt)) { answer = why } else { answer = nil }
                riskLock.lock()
                riskAnswers[key] = .some(answer)
                riskLock.unlock()
            }
            if let answer {
                reason = "headless Claude said raise: \(answer)"
                byModel = true
            }
        }
        guard let reason else { return nil }
        if role == .lead { raiseReview(task.slug, LeadRiskRaise(reason: reason, commit: commit, byModel: byModel)) }
        return "The risk check raised it to audit: \(reason)."
    }

    /// Records the risk check's raise: the vault's review audit (what merge goes by, which only the lead lowers), the
    /// board's level and why (for showing), and a line in the progress log, once.
    private func raiseReview(_ slug: String, _ raise: LeadRiskRaise) {
        try? vault.setReview(.audit, root: root, task: slug)
        var first = false
        try? store.update { board in
            guard let index = board.taskIndex(slug) else { return }
            board.tasks[index].review = .audit
            if board.tasks[index].riskRaised == nil {
                board.tasks[index].riskRaised = raise
                first = true
            }
        }
        if first { try? store.appendProgress("Raised \(slug) to audit (the risk check, at \(raise.commit.prefix(8))): \(raise.reason)") }
        restoreSmallTask(slug, "the risk check raised it")
    }

    /// The commit a review none task merges at: its branch's head, as long as its own worker reported done on it (as
    /// the vault has it) and there's a test command to run on it (without one, nothing would check it).
    private func unauditedCommit(_ slug: String, head: String?) throws -> String {
        let workflow = self.workflow
        guard workflow.testCommand != nil else {
            throw Problem(text: "Not merged: \(slug) has no passing audit, and with no test_command a review none task would merge with nothing checking it. Set test_command with configure, or audit it.")
        }
        let reported: String?
        do { reported = try vault.unaudited(root: root, task: slug).reported } catch {
            throw Problem(text: "Not merged: whether \(slug)'s worker reported done can't be read from the vault (\(error)).")
        }
        guard let head, reported == head else {
            let said = reported.map { "it reported done on \($0.prefix(8))" } ?? "its last report wasn't done, or it sent none"
            throw Problem(text: "Not merged: \(slug) has no passing audit, and a review none task merges without one only on its worker's done report on \(Worktrees.branch(slug))'s head"
                + " (\(head.map { String($0.prefix(8)) } ?? "not there")), and \(said). Have the worker commit and report done, or audit it.")
        }
        return head
    }

    /// The owner's merge policy (workflow.md's merge_policy): a commit it holds back waits for the user's answer
    /// approving that exact commit for this task, as the app recorded it in the vault when they answered (the board's
    /// copy of the answer is for showing: the team can write board.json).
    func checkMergePolicy(_ task: LeadTask, commit: String) throws {
        let workflow = self.workflow
        // The policy as the lead set it, not as a worker rewrote it.
        try checkSettings(workflow, not: "Not merged")
        guard workflow.policyInForce != .auto else { return }
        let diff = Self.changedFiles("\(workflow.base)...\(commit)", root: root)
        guard diff.ok else { throw Problem(text: "Not merged: can't tell which files \(task.slug) changes (\(diff.error)), so the merge policy can't be checked.") }
        let changed = diff.output.split(whereSeparator: \.isNewline).map(String.init)
        guard let files = workflow.filesNeedingApproval(changed) else { return }
        let approved: Bool
        do { approved = try vault.approved(root: root, task: task.slug, commit: commit) } catch {
            throw Problem(text: "Not merged: the vault can't say whether the user approved \(task.slug) at \(commit.prefix(8)) (\(error)).")
        }
        if approved { return }
        // An approval only the board shows wasn't given in the app: it doesn't count.
        let boardOnly = store.load().questions.contains { LeadWorkflow.approves($0, commit: commit) }
            ? " The board shows an approval of \(commit.prefix(8)), but the user gave none in VibeSwitcher for \(task.slug): only their answer there counts." : ""
        let policy = workflow.policyInForce?.rawValue ?? "ask_sensitive (no merge_policy is set yet: ask the owner once which one they want, then set it with configure)"
        let touches = files.isEmpty ? "" : " It touches " + files.prefix(8).joined(separator: ", ") + (files.count > 8 ? ", …" : "") + "."
        throw Problem(text: "Not merged yet: the merge policy is \(policy), so the user approves \(task.slug) at \(commit.prefix(8)) first.\(touches) "
            + "Ask once: ask_user(question: \"Merge \(task.slug) (\(task.title)) at \(commit.prefix(8))? …what it changes and the risk…\", "
            + "options: [\"\(LeadWorkflow.approval(of: commit))\", \"Not yet\"], priority: blocking, task: \"\(task.slug)\"), with no timer, and merge again when they approve. "
            + "The approval covers this commit only: a new commit needs a new one.\(boardOnly)")
    }

    /// A failed merge's test run, told by what failed: the failing tests and their lines first (the output's end
    /// is usually the build's warnings), then the log's end, with the whole log copied where its reader can read it.
    /// Masked and capped (`MergeFailure`): this is what goes to the worker and onto the board.
    func testFailure(_ output: String, slug: String, base: String, commit: String, onto current: String, worktree: URL? = nil) -> String {
        let setup = output.hasPrefix("init_command failed:\n")
        let output = setup ? String(output.dropFirst("init_command failed:\n".count)) : output
        _ = saveMergeLog(output, slug: slug)
        let copy = copyMergeLog(output, slug: slug, commit: commit)
        let failures = TestFailures(output: output)
        // The errors name files in the merge's own worktree (see rebaseAndTest).
        let place = worktree ?? vault.scratch(root: root, "merge-\(slug)")
        let inside = [place.path, place.resolvingSymlinksInPath().path].map { $0 + "/" }
        let files = failures.errorFiles.map { file in inside.first(where: file.hasPrefix).map { String(file.dropFirst($0.count)) } ?? file }
        let touched = baseCommits(touching: files, slug: slug, base: base, commit: commit, onto: current).map { $0 + "\n" } ?? ""
        // The test command passed and the incidents' checks ran after it.
        let regression = !setup && Platform.lines(output).contains(LeadWorkflow.regressionMarker)
        let which = setup ? "init_command" : regression ? "regression_command (the checks incidents became; test_command passed)" : "test command"
        // A rerun (`MergeRerun`) failed too: its output is what's told.
        let again = output.hasPrefix(Worktrees.rerunHeader) ? ", and again on its rerun (run once, after the first run failed)" : ""
        return "The \(which) fails on \(slug) rebased onto \(base)\(again).\n\(MergeFailure.detail(scrubbed(output)))\n\(touched)" + copy.said("Full output")
    }

    /// For each file in a build's errors, the base's commits since the branch last
    /// took it in that touched it: what the worker's `git merge` brings in, for the lead's message. Nil when the
    /// errors name no file.
    private func baseCommits(touching paths: [String], slug: String, base: String, commit: String, onto current: String) -> String? {
        guard !paths.isEmpty else { return nil }
        guard case .success(let since) = Worktrees.baseSince(root: root, base: current, commit: commit) else {
            return "(Which of \(base)'s commits touched the files in the errors couldn't be told.)"
        }
        // The repository's path each error's path ends with, the longest one (one the compiler wrote otherwise).
        let known = Set(since.baseFiles + since.branchFiles).sorted { $0.count > $1.count }
        var lines: [String] = []
        for path in paths {
            let file = known.first { path == $0 || path.hasSuffix("/" + $0) } ?? path
            guard !lines.contains(where: { $0.hasPrefix("- \(file):") }) else { continue }
            let commits = since.commits(touching: [file])
            lines.append("- \(file): " + (commits.isEmpty ? "no commit of \(base)'s since \(since.mergeBase.prefix(8))"
                : commits.prefix(6).map(\.line).joined(separator: "; ") + (commits.count > 6 ? "; …" : "")))
        }
        return "\(base)'s commits since agent/\(slug) last took it in (at \(since.mergeBase.prefix(8))), by file in the errors (its worker's `git merge \(base)` brings them in):\n"
            + lines.joined(separator: "\n")
    }

    /// Writes a merge's flake evidence to `MergeRerun.evidenceFile` (0600, in a 0700 folder in the repository's
    /// ignored `.vibeswitcher/`); its path relative to the root, as the ledger keeps it, or nil when it couldn't be
    /// written (the merge's log in the vault keeps them).
    func saveFlakeEvidence(_ evidence: [String: [String]], tests: [String], slug: String, commit: String, at date: Date) -> String? {
        saveEvidence(MergeRerun.evidenceLog(task: slug, commit: commit, evidence: evidence, tests: tests),
                     log: MergeRerun.evidencePath(task: slug, commit: commit, at: date))
    }

    /// Writes `text` to `log` (relative to the root, in `.vibeswitcher/flakes/`), 0600 in a 0700 folder; `log`, or nil
    /// when it couldn't be written.
    func saveEvidence(_ text: String, log: String) -> String? {
        let file = URL(fileURLWithPath: MergeRerun.evidenceFile(root: root, log: log))
        guard (try? VibePaths.ensurePrivate(file.deletingLastPathComponent(), within: URL(fileURLWithPath: store.folder))) != nil,
              (try? VibePaths.writePrivate(Data(text.utf8), to: file)) != nil else { return nil }
        return log
    }

    /// Saves a merge's test output unmasked in the vault (0600, in a 0700 folder), the user's to read: every session's
    /// rules refuse that folder, so no message names it (`copyMergeLog` makes the copy they read). Its path, or nil when
    /// it couldn't be saved.
    func saveMergeLog(_ output: String, slug: String, name: String = "merge-test.log") -> String? {
        let log = vault.scratch(root: root, "\(slug)/\(name)")
        return (try? vault.ensurePrivate(log.deletingLastPathComponent())).flatMap {
            (try? VibePaths.writePrivate(Data(output.utf8), to: log)).map { log.path }
        }
    }

    /// `target`: for a kept task, one more branch its work may have landed in. `onlyContained`: auto_advance's removal
    /// of a kept task's folder, which ends no session and archives nothing (`settleKeptFolder`).
    func cleanup(_ slug: String, force: Bool, reason: String? = nil, target: String? = nil, onlyContained: Bool = false) throws -> MCPToolResult {
        let board = store.load()
        guard let task = board.task(slug) else { throw Problem(text: "No task \(slug).") }
        if let held = heldRefusal(task) { throw held }
        // Kept: its folder goes once what it holds is in a target or a verified archive, with or without force.
        let kept = task.status == .kept
        if kept {
            guard FileManager.default.fileExists(atPath: Worktrees.path(root: root, slug: slug)) else {
                throw Problem(text: "Not cleaned up: \(slug) is kept and has no folder to remove. Its branch, if it has one, stays"
                              + (task.folderArchive.map { "; its folder's archive is in \($0) (restore_task(\(slug)) brings it back)." } ?? "."))
            }
            guard Worktrees.members(root: root, slug: slug, team: Self.memberNames(task)).isEmpty else {
                throw Problem(text: "Not cleaned up: \(slug) is kept and has members' worktrees or branches, which this doesn't archive yet. Nothing was touched. "
                              + "Have their work taken into \(Worktrees.branch(slug)) and their worktrees removed, or mark it abandoned to drop it all.")
            }
        }
        if task.claudeReaudit?.pending == true {
            // The lead's explicit decision only (force, and a reason that cites something checkable): a re-audit that
            // can't be audited would otherwise hold the branch forever.
            guard force, let reason, !reason.isEmpty, Self.citesEvidence(reason) else {
                throw Problem(text: "Not cleaned up: \(slug)'s post-merge Claude re-audit is pending. Its branch and worktree stay until it passes; audit(\(slug)) retries it. "
                    + "If it can't be audited, cleanup(\(slug), force: true, reason: …) closes it as your decision; the reason must cite something that can be checked: "
                    + "a file and line (path/File.swift:123), a decision's timestamp as decisions.md has it (2026-11-07 20:08:15), or the question id of the user's answer.")
            }
            try store.update { board in
                guard let index = board.taskIndex(slug), board.tasks[index].claudeReaudit?.pending == true else { return }
                board.tasks[index].claudeReaudit?.passed = true
                board.tasks[index].claudeReaudit?.closed = LeadToolset.clip("cleanup: " + reason, 200)
            }
            try? store.appendProgress("Post-merge Claude re-audit of \(slug) closed by the lead without its verdict (cleanup): \(reason)")
        }
        // Folded (another task carries its work) or abandoned by the lead: it goes without force.
        guard [.done, .folded, .abandoned, .reverted].contains(task.status) || force || kept else {
            throw Problem(text: "\(slug) isn't merged. Use force: true to abandon its work.")
        }
        // Commits that didn't merge: nothing is touched, its worker still running included.
        let base = workflow.base
        if let refusal = unmergedRefusal(task, force: force, base: base) { throw refusal }
        // A team task's members' work that would be lost, likewise.
        _ = try memberWork(task, force: force, base: base)
        // Something at its worktree path that isn't a worktree, other than a folder holding only Finder's .DS_Store:
        // nothing is touched (its build folder there would be someone else's), said once to auto_advance (`strayKept`).
        if let stray = Worktrees.strayFolder(root: root, slug: slug), case .kept(let what) = stray {
            try? store.update { board in
                guard let index = board.taskIndex(slug) else { return }
                board.tasks[index].strayKept = what
            }
            throw Problem(text: "Not cleaned up: \(Worktrees.strayText(Worktrees.path(root: root, slug: slug), stray)), with its branch and sessions. "
                          + "Cleanup removes a folder there only when it's empty or holds just .DS_Store; force doesn't change that. "
                          + "Have the user move or remove what's there, then cleanup(\(slug)) again: auto_advance won't try while it's there.")
        }
        // Only the ones still running are ended: a session that's gone (lost with a replaced host) has nothing to kill.
        // Its worker and verifier, and any earlier one still running in its worktree (a verifier a later audit
        // replaced is off the board, not ended).
        let refused = "\(slug)'s sessions can't be checked; nothing was cleaned up"
        let folder = (Worktrees.path(root: root, slug: slug) as NSString).standardizingPath
        // A team task's members too: their workers, and what runs in their worktrees. Only a folder that is the member's
        // worktree (`memberCheckout`): through a symlink there, its build folder would be another task's.
        let memberWorktrees = Worktrees.members(root: root, slug: slug, team: Self.memberNames(task)).compactMap { Worktrees.memberCheckout(root: root, slug: slug, member: $0) }
        let folders = [folder] + memberWorktrees.map { ($0 as NSString).standardizingPath }
        let workers = [task.worker, task.verifier] + (task.team ?? []).map(\.worker)
        let sessions = try hostSessions(refused).filter { session in
            session.live && (workers.contains(session.id) || folders.contains { Self.isTeamSession(session, in: $0) })
        }
        // By itself, a kept task's folder never goes from under a session: none is ended for it.
        if onlyContained, let live = try sessions.first ?? hostSessions(refused).first(where: { $0.live && Self.isInside($0.cwd, folder: folder) }) {
            throw Problem(text: "\(slug) has a live session (\(live.label)): its folder stays.")
        }
        // One the host didn't end, cleanup ends itself: its processes, the user's carrying its session's id.
        let endings = try endItself(try end(sessions, refused: refused), refused: refused)
        // Not under a session that's still writing there (its next write would leave a stray folder behind).
        let failed = endings.filter { $0.failure != nil }
        guard failed.isEmpty else {
            throw Problem(text: "Not cleaned up: \(failed.map(\.said).joined(separator: "; ")). Its worktree stays while a session may still write there. If the host refuses, tell the user (they can end it in VibeSwitcher), then cleanup again.")
        }
        // Its sessions' temporary folders and TMPDIRs, found by the worktree's path while it's still there to resolve.
        let worktree = Worktrees.path(root: root, slug: slug)
        let temporary = ([worktree] + memberWorktrees).flatMap { ClaudeScratch.folders(for: $0, in: scratchRoot) + SessionTemp.folders(for: $0, in: sessionTempRoot) }
        // Again now its sessions are ended: a commit made while they were going counts too.
        let endedSaid = " (Its sessions were ended: \(endings.map(\.said).joined(separator: ", ")).)"
        if let refusal = unmergedRefusal(task, force: force, base: base) {
            throw endings.isEmpty ? refusal : Problem(text: refusal.text + endedSaid)
        }
        let dropped: [Worktrees.MemberWork]
        do { dropped = try memberWork(task, force: force, base: base) } catch let refusal as Problem {
            throw endings.isEmpty ? refusal : Problem(text: refusal.text + endedSaid)
        }
        // A kept task's work, before anything of its folder goes: in a target, or archived and verified now. Then
        // its folder, moved aside and read once more there before it's deleted (`removeKeptFolder`): nothing is
        // walked or removed between the last look and the move.
        var keptFolder: KeptFolder?
        var held: Int64 = 0, branchNote = ""
        if kept {
            do {
                let settled = try settleKeptFolder(task, target: target?.isEmpty == false ? target : nil, onlyContained: onlyContained)
                keptFolder = settled.kept
                folderSettled?()
                (held, branchNote) = try removeKeptFolder(slug, settled: settled)
            } catch let refusal as Problem {
                throw endings.isEmpty ? refusal : Problem(text: refusal.text + endedSaid)
            }
        }
        // Merged work is in main; leftovers in the worktree (build output) can go. Abandoned work goes only on request.
        // The build folder goes first and whatever git makes of the rest: it's most of the space.
        var freed = removeFolder((worktree as NSString).appendingPathComponent(".build"))
        // Its audits' shared build and test logs.
        freed += removeFolder((store.folder as NSString).appendingPathComponent("audit/\(slug)"))
        // Its members' worktrees and sub-branches before its own: their build folders first, as for its own.
        freed += memberWorktrees.reduce(0) { $0 + removeFolder(($1 as NSString).appendingPathComponent(".build")) }
        try Worktrees.removeMembers(root: root, slug: slug, team: Self.memberNames(task))
        // A kept task's folder and branch went above, or stay: never by a blind removal here.
        if !kept, FileManager.default.fileExists(atPath: worktree) || branchHead(Worktrees.branch(slug)) != nil {
            try Worktrees.remove(root: root, slug: slug, force: true)
        }
        freed += temporary.reduce(0) { $0 + removeFolder($1.path) }
        freed += sweepFinished(board, except: slug)
        try? vault.retire(root: root, task: slug)
        // Cleaned up unmerged after a worker ran: abandoned, as the board reads it, so it gets its receipt.
        let usage = [.done, .folded, .abandoned, .reverted].contains(task.status) || task.isAbandoned ? nil : receiptUsage(task)
        let after = try store.update { board -> LeadTask? in
            guard let index = board.taskIndex(slug) else { return nil }
            board.tasks[index].worktree = nil
            board.tasks[index].strayKept = nil
            if case .archived(let archive)? = keptFolder { board.tasks[index].folderArchive = archive.folder.path }
            // Kept stays kept: its work is in a target or its archive, and restore_task brings its folder back.
            if ![.done, .folded, .abandoned, .reverted].contains(board.tasks[index].status), !kept { board.tasks[index].status = .failed }
            if let usage, board.tasks[index].isAbandoned {
                board.tasks[index].receipt = LeadReceipt(board.tasks[index], ending: .abandoned, questions: board.questions, usage: usage)
            }
            return board.tasks[index]
        }
        // Its workers and verifiers, this one and any before it, are history now: off the session list.
        for session in (try? listed()) ?? [] where !session.live && folders.contains(where: { Self.isTeamSession(session, in: $0) }) {
            runtime.forget(session.id)
        }
        let ended = endings.isEmpty ? "" : "; " + endings.map(\.said).joined(separator: ", ")
        let members = memberWorktrees.isEmpty ? "" : "; with its members' worktrees and branches (\(memberWorktrees.count))"
        let droppedSaid = dropped.isEmpty ? "" : " Dropped, as force said: " + dropped.map(\.text).joined(separator: "; ") + "."
        folderSizes.forget()
        if let keptFolder {
            let what: String
            switch keptFolder {
            case .contained(let said): what = "Removed \(slug)'s folder\(branchNote.isEmpty ? " and \(Worktrees.branch(slug))" : ""); \(said)"
            case .archived(let archive):
                what = "Archived \(slug), then removed its folder\(branchNote.isEmpty ? " and \(Worktrees.branch(slug))" : ""): \(archive.text). restore_task(\(slug)) brings it back"
                try? store.appendProgress("Archived \(slug)'s folder to \(archive.folder.path) and removed it")
            }
            return MCPToolResult(text: what + ended + " (freed \(DiskSpace.text(held + freed)))." + branchNote + " It stays kept.")
        }
        return MCPToolResult(text: "Cleaned up \(slug)" + ended + members + (freed > 0 ? " (freed \(DiskSpace.text(freed)) of build output and temporary folders)." : ".")
                             + droppedSaid + (after.map { " " + Self.cleanedState(before: task, after: $0) } ?? ""))
    }

    /// A team task's members' work cleanup would lose (`Worktrees.memberWork`): uncommitted files in a member's
    /// worktree whatever the task's state, and, for a done task, commits on a member's branch the integrator didn't
    /// take (as `unmergedRefusal` for the task's own branch). Without `force` that's refused, naming them, nothing
    /// touched; with `force` it's returned, for the reply to name as dropped.
    private func memberWork(_ task: LeadTask, force: Bool, base: String) throws -> [Worktrees.MemberWork] {
        let slug = task.slug
        switch Worktrees.memberWork(root: root, slug: slug, base: base, merged: task.merged?.branchHead, team: Self.memberNames(task)) {
        case .failure(let failure):
            guard force else {
                throw Problem(text: "Not cleaned up: can't tell whether \(slug)'s members' worktrees hold work (\(failure.description)), so they and its own stay. cleanup(\(slug), force: true) removes them anyway.")
            }
            return []
        case .success(let found):
            let lost = found.compactMap { work -> Worktrees.MemberWork? in
                var work = work
                if task.status != .done { work.untaken = [] }
                return work.uncommitted.isEmpty && work.untaken.isEmpty ? nil : work
            }
            guard !lost.isEmpty, !force else { return lost }
            throw Problem(text: "Not cleaned up: \(lost.count == 1 ? "a member's" : "members'") worktree or branch holds work that would be lost: "
                          + Redaction.secrets(in: lost.map(\.text).joined(separator: "; ")) + ". Its worktrees, branches and sessions stay. "
                          + "Have it committed and taken into \(Worktrees.branch(slug)), or cleanup(\(slug), force: true) to drop it.")
        }
    }

    /// A task's state as status and the board say it: folded, abandoned (`LeadTask.isAbandoned`), or its status.
    static func shownState(_ task: LeadTask) -> String {
        task.status == .folded ? "folded" : task.isAbandoned ? "abandoned" : task.status.rawValue
    }

    /// What cleanup left the task as, the way status and the board show it: "It stays done.", "It was failed: now
    /// abandoned.". A failed task that never had a worker stays failed there, which is said with what to do.
    static func cleanedState(before: LeadTask, after: LeadTask) -> String {
        let was = shownState(before), now = shownState(after)
        let state = was == now ? "It stays \(now)." : "It was \(was): now \(now)."
        guard now == LeadTask.Status.failed.rawValue else { return state }
        return state + " It never had a worker, so status and the board count it as failed, not abandoned: update_task it to abandoned with a reason if nothing will carry it."
    }

    /// Ends itself each session `endings` says the host didn't end: SIGTERM to its processes (`sessionProcesses`: the
    /// user's carrying its `VIBESWITCHER_SESSION` id, its agent among them), SIGKILL to those still running after
    /// `stopWait` (5 s at most), then waits as long again for the host to see it gone. What still runs is named, by pid
    /// and command, with the host's answer.
    private func endItself(_ endings: [Ending], refused: String) throws -> [Ending] {
        guard endings.contains(where: { $0.failure != nil }) else { return endings }
        let grace = min(5, stopWait)
        var found: [String: [SessionStrays.Found]] = [:]
        for ending in endings where ending.failure != nil {
            let processes = sessionProcesses(ending.session.id)
            processes.forEach { Sys.kill($0.pid, SIGTERM) }
            found[ending.session.id] = processes
        }
        var running = found.values.joined().filter(SessionStrays.isRunning)
        let killAt = Date().addingTimeInterval(grace)
        while !running.isEmpty, Date() < killAt {
            usleep(50_000)
            running = running.filter(SessionStrays.isRunning)
        }
        running.forEach { Sys.kill($0.pid, SIGKILL) }
        // The host sees the session end once its agent's process is gone.
        let ids = Set(found.filter { !$0.value.isEmpty }.keys)
        var live = ids
        let deadline = Date().addingTimeInterval(stopWait)
        while !live.isEmpty {
            live.formIntersection(try hostSessions(refused).filter(\.live).map(\.id))
            guard !live.isEmpty, Date() < deadline else { break }
            usleep(200_000)
        }
        return endings.map { ending in
            guard let failure = ending.failure else { return ending }
            let processes = found[ending.session.id] ?? []
            if ids.contains(ending.session.id), !live.contains(ending.session.id) {
                return Ending(session: ending.session, failure: nil,
                              itself: "itself, after the host didn't (\(failure)): \(processes.count) process\(processes.count == 1 ? "" : "es") carrying its session's id")
            }
            // What still runs of it: its agent, and those of its processes that outlived the signals.
            let pids = ([ending.session.pid].compactMap { $0 }.filter { Sys.kill($0, 0) == 0 }
                        + processes.filter(SessionStrays.isRunning).map(\.pid))
            let remaining = pids.reduce(into: [Int32]()) { if !$0.contains($1) { $0.append($1) } }
            let named = remaining.isEmpty ? "" : "; still running: " + remaining.prefix(8).map { "pid \($0) (\(Self.command(of: $0)))" }.joined(separator: ", ")
                + (remaining.count > 8 ? ", and \(remaining.count - 8) more" : "")
            let none = processes.isEmpty ? "; no process carries its session's id, so cleanup ended none itself" : ""
            return Ending(session: ending.session, failure: failure + none + named)
        }
    }

    /// A process's command line, cut short ("node server.js"); its name from the kernel when that can't be read.
    static func command(of pid: Int32) -> String {
        let line = ProcessTable.commandLine(pid: pid).joined(separator: " ")
        let command = line.isEmpty ? ProcessTable.info(pid: pid)?.comm ?? "?" : line
        return command.count > 80 ? String(command.prefix(79)) + "…" : command
    }

    /// The task's worker or verifier that never got its tools (its tool server never asked the host who it is), in a
    /// sentence that comes first in start_worker's or audit's reply, before another is started: "" when none, or the
    /// roster can't be read. One that ended before `LeadWitness.toolsWithin` without them counts too.
    private func noToolsBefore(_ task: LeadTask, _ role: LeadLaunch.Role, sessions: [LeadSessionInfo]) -> String {
        let mine = role == .worker ? [task.worker].compactMap { $0 } : (task.panel?.sessions ?? []) + [task.verifier].compactMap { $0 }
        guard !mine.isEmpty, let roster = try? vault.roster(root: root) else { return "" }
        let now = Date()
        let live = Set(sessions.filter(\.live).map(\.id))
        let dead = roster.filter { entry in
            // Not one the lead stopped (it may have, before its tools had a moment to connect).
            guard entry.holds, entry.role == role, mine.contains(entry.session), entry.session != task.stopped, let bound = entry.boundAt else { return false }
            return LeadWitness.neverGotTools(boundAt: bound, toolsAt: entry.toolsAt, submittedAt: entry.submittedAt, now: now)
                || (!live.contains(entry.session) && entry.toolsAt == nil && entry.submittedAt == nil)
        }
        guard !dead.isEmpty else { return "" }
        let which = dead.map { entry in "session \(entry.session.prefix(8)), started \(LeadBoard.clock(entry.boundAt ?? 0))" }.joined(separator: "; ")
        let who = role == .worker ? "worker" : dead.count == 1 ? "verifier" : "verifiers"
        let lost = role == .worker ? "no report could come from it" : "no verdict could come from \(dead.count == 1 ? "it" : "them")"
        return "The earlier \(who) on \(task.slug) (\(which)) never got \(dead.count == 1 ? "its" : "their") tools: its vibeswitcher tool server never answered, so \(lost). "
            + "If this one doesn't get them either, tell the user (the session host or the tool server is broken) instead of starting more. "
    }

    /// A worker's or verifier's session in the worktree `folder` (standardized).
    private static func isTeamSession(_ session: LeadSessionInfo, in folder: String) -> Bool {
        (session.cwd as NSString).standardizingPath == folder && [.worker, .verifier].contains(LeadTeams.role(label: session.label))
    }

    /// Status's line on Boost mode (see `BoostState`), when the app has said: "boost: on (automatic: away, on AC):
    /// load_threshold 36, mac_max_sessions 18, max_workers 7 (5 in workflow.md), heavy_slots 3; merge_batching boost
    /// batches now", or "boost: off (automatic: you're at the Mac): the normal limits hold". Nil while the app hasn't
    /// said (Boost mode never set, or the app not running): the normal limits hold, as the Mac line says.
    func boostLine(_ workflow: LeadWorkflow, now: Date = Date()) -> String? {
        let limits = macLimits()
        guard let state = limits.boost else {
            guard let said = boostState(now), !said.on else { return nil }
            return said.text + ": the normal limits hold."
        }
        let workers = maxWorkers(workflow, limits)
        var parts = ["load_threshold \(MacLoad.number(limits.loadLimit))", "mac_max_sessions \(limits.maxSessions)",
                     "max_workers \(workers)" + (workers == workflow.maxWorkers ? "" : " (\(workflow.maxWorkers) in workflow.md)")]
        if let lock = heavyLock(workflow) { parts.append("heavy_slots \(lock.slots)") }
        let batching = workflow.mergeBatching == .boost ? "; merge_batching boost batches now" : ""
        return state.text + ": " + parts.joined(separator: ", ") + batching
            + ". Freed room goes first to the project the user last worked in; heavy jobs cap their own parallelism near the cores ÷ heavy_slots."
    }

    /// The Mac's load and every project's team sessions, against the Mac-wide limits, in one line, naming only the
    /// project `root` (see `MacLoad.sessionsText(for:)`: refusals and merge replies go into the repo's records).
    /// `short`: status's form, read at every wake: the reading in a few words (`Room.shortReason`) and load_threshold
    /// in force without how it was set (status's boost line says the normal one while boosted).
    static func macText(_ mac: MacLoad, _ limits: MacLimits, root: String, short: Bool = false) -> String {
        let reason = mac.room.map { (short ? $0.shortReason : $0.reason) + "; " } ?? ""
        let threshold = short ? MacLoad.number(limits.loadLimit) + (limits.boost != nil ? " boosted" : "") : limits.loadLimitText
        return "load \(mac.loadText) (\(reason)load_threshold \(threshold)), " + sessionText(mac, limits, root: root)
    }

    private static func sessionText(_ mac: MacLoad, _ limits: MacLimits, root: String, disk: LoadRunRoom? = nil) -> String {
        mac.sessionsText(for: root) + " (mac_max_sessions \(limits.maxSessionsText))"
            + (mac.memory.map { ", \($0.text)" } ?? "") + (disk.map { ", \(DiskSpace.text($0.free)) of disk free" } ?? "")
    }

    /// Why no worker or verifier may start now on the Mac as `mac` has it (`not`: what didn't happen); nil when one may.
    /// With `what`, a refusal is kept (see `LeadWitness.RoomWaits`) so this lead is woken once there's room for `need`
    /// more sessions. The limits are the user's, Mac-wide: the text never suggests changing them.
    /// `disk`: a new worker's start (start_worker's, a team member's), which also waits for the room the tasks in flight
    /// need for their load checks (`loadRunRoom`); audits and merges don't.
    func macRefusal(_ mac: MacLoad, not: String, what: String? = nil, need: Int = 1, disk: LoadRunRoom? = nil) -> String? {
        let limits = macLimits()
        var over: [String] = []
        if let hold = mac.memoryHold(limits) { over.append(hold) }
        if mac.isFull(max: limits.maxSessions) { over.append("the team sessions of all its projects are at mac_max_sessions") }
        let diskHeld = disk?.held == true
        if let disk, diskHeld { over.append("it has \(disk.text)") }
        if over.isEmpty, roomWaits.heldFor(root: root, need: need, mac: mac, limits: limits, freeSpace: freeSpace) != nil {
            over.append("while boosted, the room left is kept for the project the user last worked in, whose start waits for it")
        }
        guard !over.isEmpty else { return nil }
        if let what { roomWaits.record(root: root, what: what, need: need, auto: LeadAdvance.isAutomatic, disk: disk?.needed) }
        return "\(not): the Mac is shared by every project's team, and \(over.joined(separator: " and ")). Now: \(Self.sessionText(mac, limits, root: root, disk: disk)). "
            + (what == nil ? "" : "VibeSwitcher sends you one message once there's room again. ") + LeadPrompts.retryWhenWoken + " "
            + "Builds and test runs wait for a heavy slot. Meanwhile merge and cleanup finished tasks (cleanup ends their sessions\(diskHeld ? " and frees their worktrees" : "")), plan, or answer the user."
            + (diskHeld ? " Freeing other space on the disk is the user's call: tell them if it stays this full." : "")
    }

    /// The battery hold, as start_worker, audit and merge keep it (auto_advance's loop keeps it too, see `LeadAdvance`):
    /// nothing starts, audits or merges while the witness's hold under the user's limit lasts (see `PowerWatch`). The
    /// lead used to keep it by hand from the witness's messages (decisions 2026-10-19 15:50, 2026-10-20 22:12): two
    /// verifiers and a merge's test run died in the Mac's sleeps on 2026-10-19 at 2 %. `not`: what didn't happen.
    func checkBattery(not: String) throws {
        guard let power = power(), power.onBattery, let limit = power.heldUnder else { return }
        let said = "\(not): the Mac is on battery at \(power.percent) %, under the user's \(limit) % limit (Settings › Performance), "
            + "so nothing starts, audits or merges until AC power returns or the limit is lowered; work in flight finishes. "
            + "The witness tells you when to resume. " + LeadPrompts.retryWhenWoken
        throw Problem(text: said, hold: .battery)
    }

    /// Waits while the Mac's load (`roomLoad`, the census and heavy slots read again each time) is above load_threshold, reading it every `loadPoll`, for at most
    /// test_timeout_min of the time the Mac was awake; nil when it didn't wait, else how long and from what load (nil: it
    /// couldn't be read). A load that can't be read is waited out as one over load_threshold (fails toward waiting, as
    /// start_worker refuses it), within the same bound. Throws, with the numbers, when the
    /// load didn't drop in time (nothing was tested). The limits are read again at each poll: Boost mode ending during
    /// the wait puts load_threshold back to the normal one at once.
    /// `doing` and `done`: what waits ("merge", "merged"; a revert's say so).
    /// The wait ends early, the tests run anyway, once it has waited merge_load_wait_min (`MacLimits.mergeLoadWait`,
    /// read again at each poll): `ranAnyway`, and what's said of the merge says so (`loadPatience`).
    func waitForLoad(_ workflow: LeadWorkflow, slug: String, doing: String = "merge", done: String = "merged") throws -> LoadWaited? {
        // Its limit counts the time the Mac was awake, as a merge's run does (`Shell.run`): a Mac that slept through the
        // wait hasn't waited, and the load it reads on waking says nothing of the time between.
        let clock = macTime.awake
        let start = clock()
        let deadline = start + workflow.testTimeout
        var limits = macLimits()
        var room = roomLoad()
        func over(_ room: MacLoad.Room?) -> Bool { room.map { $0.load > limits.loadLimit } ?? true }
        guard over(room) else {
            LoadHold.shared.clear(root)
            return nil
        }
        // merge_load_wait_min counts from when the load was first seen over the limit (auto_advance's gate may have
        // held the merge already: `mergeHeldByLoad`), never more than this wait's own start.
        let held = room == nil ? start : LoadHold.shared.note(root, at: start)
        let first = room?.load
        let progress = ToolProgress.current
        var told: TimeInterval?
        while over(room) {
            let reading = room
            if let progress, told.map({ clock() - $0 >= progress.every }) ?? true {
                told = clock()
                let what = reading.map { "the Mac's load (\(MacLoad.number($0.load)), \($0.reason)) to drop below" } ?? "the Mac's load, which can't be read, to read below"
                let anyway = limits.mergeLoadWait.map { " The tests run anyway after \(Worktrees.duration($0)) (merge_load_wait_min)." } ?? ""
                progress.send("Waiting \(Worktrees.duration(clock() - start)) for \(what) load_threshold (\(MacLoad.number(limits.loadLimit))) before testing \(slug).\(anyway)")
            }
            if ShellCancel.current?.isCancelled == true {
                throw Problem(text: "The \(doing) of \(slug) was cancelled while it waited for the Mac's load to drop; nothing was \(done), and \(slug) stays as it was.")
            }
            // Only a load that was read: one that can't be read is waited out to test_timeout_min, as ever.
            if let cap = limits.mergeLoadWait, reading != nil, clock() - held >= cap, held + cap <= deadline {
                LoadHold.shared.clear(root)
                return LoadWaited(after: clock() - held, from: first, ranAnyway: true, limit: limits.loadLimit, cap: cap)
            }
            guard clock() < deadline else {
                let listing = (try? listed()) ?? []
                let mac = ((try? macLoad(listing, judged: false)) ?? MacLoad.count(listing.map { ($0.label, $0.cwd, $0.live) }, load: nil)).judging(reading)
                roomWaits.record(root: root, what: "\(doing)(\(slug))", need: 0, auto: LeadAdvance.isAutomatic)
                let stayed = reading == nil ? "couldn't be read" : "stayed above load_threshold"
                throw Problem(text: "Not \(done) (nothing was tested): the Mac's load \(stayed) for the \(Worktrees.duration(workflow.testTimeout)) \(doing) waits (test_timeout_min). Now: \(Self.macText(mac, limits, root: root)). "
                              + "Timing-sensitive tests fail on a Mac this busy, so \(slug) wasn't tested and stays as it was. \(LeadPrompts.retryWhenWoken) Builds and test runs wait for a heavy slot. Tell the user if the load stays this high.")
            }
            Thread.sleep(forTimeInterval: min(loadPoll, progress?.every ?? loadPoll, max(0, deadline - clock())))
            room = roomLoad()
            limits = macLimits()
        }
        LoadHold.shared.clear(root)
        return LoadWaited(after: clock() - start, from: first, ranAnyway: false, limit: limits.loadLimit, cap: limits.mergeLoadWait)
    }

    /// When each project's merges were first seen held by the load, on the awake clock, in this tool server (`mergeHeldByLoad`).
    final class LoadHold: @unchecked Sendable {
        static let shared = LoadHold()
        private let lock = NSLock()
        private var since: [String: TimeInterval] = [:]

        /// The first time `root`'s merges were seen held, `at` if this is the first.
        func note(_ root: String, at: TimeInterval) -> TimeInterval {
            lock.lock()
            defer { lock.unlock() }
            let first = min(since[root] ?? at, at)
            since[root] = first
            return first
        }

        func clear(_ root: String) {
            lock.lock()
            since[root] = nil
            lock.unlock()
        }
    }

    /// How a merge's wait for the load went (`waitForLoad`): how long, from what load (nil: unread), and whether it ran
    /// its tests anyway at merge_load_wait_min (`cap`, under load_threshold `limit`).
    struct LoadWaited: Equatable {
        var after: TimeInterval
        var from: Double?
        var ranAnyway: Bool
        var limit: Double
        var cap: TimeInterval?
    }

    /// What a merge's result says of its wait for the load: " (The tests waited 4 min for the Mac's load to drop from
    /// 150 below load_threshold.)", or that they ran anyway once merge_load_wait_min was up; "" when it didn't wait.
    static func loadPatience(_ waited: LoadWaited?) -> String {
        guard let waited else { return "" }
        let from = waited.from.map { " from \(MacLoad.number($0))" } ?? ""
        if waited.ranAnyway {
            return " (The Mac's load stayed above load_threshold (\(MacLoad.number(waited.limit)))\(from) for \(Worktrees.duration(waited.after)) "
                + "(merge_load_wait_min \(waited.cap.map { MacLoad.number($0 / 60) } ?? "?")), so the tests ran anyway at that load: a timing-sensitive failure may be the load's.)"
        }
        return " (The tests waited \(Worktrees.duration(waited.after)) for the Mac's load to drop\(from) below load_threshold.)"
    }

    /// What became of a session asked to end: `failure` nil when its process is gone.
    struct Ending {
        let session: LeadSessionInfo
        let failure: String?
        /// Ended by cleanup itself after the host didn't: how (see `endItself`).
        var itself: String? = nil

        /// "ended pid N (label)", "ended pid N (label) itself, after the host didn't (…): …", or "couldn't end pid N
        /// (label): why".
        var said: String {
            let which = session.pid.map { "pid \($0)" } ?? "session \(session.id.prefix(8))"
            return failure.map { "couldn't end \(which) (\(session.label)): \($0)" }
                ?? "ended \(which) (\(session.label))" + (itself.map { " \($0)" } ?? "")
        }
    }

    /// Asks the host to end each of `sessions`, then waits (up to `stopWait`) until each one it took is gone. A refusal
    /// is said with the host's own words, never taken for an end.
    private func end(_ sessions: [LeadSessionInfo], refused: String) throws -> [Ending] {
        var failures: [String: String] = [:]
        for session in sessions {
            do { try runtime.kill(session.id) } catch { failures[session.id] = "\(error)" }
        }
        var running = Set(sessions.map(\.id)).subtracting(failures.keys)
        let deadline = Date().addingTimeInterval(stopWait)
        while !running.isEmpty {
            running.formIntersection(try hostSessions(refused).filter(\.live).map(\.id))
            guard !running.isEmpty, Date() < deadline else { break }
            usleep(200_000)
        }
        for id in running { failures[id] = "it's still running \(Int(stopWait.rounded(.up))) s after the host was asked to end it" }
        return sessions.map { Ending(session: $0, failure: failures[$0.id]) }
    }

    /// Removes a folder, if it's there; returns what it took.
    func removeFolder(_ path: String) -> Int64 {
        guard FileManager.default.fileExists(atPath: path) else { return 0 }
        let bytes = DiskSpace.size(of: path)
        return (try? FileManager.default.removeItem(atPath: path)) == nil ? 0 : bytes
    }

    /// The temporary folders and TMPDIRs other finished tasks left behind (cleaned up before cleanup removed them): only a task
    /// merged or abandoned whose worktree is gone, with no session running there.
    private func sweepFinished(_ board: LeadBoard, except slug: String) -> Int64 {
        // Which folders sessions still run in isn't known: nothing goes.
        guard let sessions = try? listed() else { return 0 }
        let live = Set(sessions.filter(\.live).map { ($0.cwd as NSString).standardizingPath })
        var freed: Int64 = 0
        for task in board.tasks where task.slug != slug && task.worktree == nil && [.done, .failed, .folded, .abandoned, .reverted].contains(task.status) {
            let worktree = Worktrees.path(root: root, slug: task.slug)
            guard !FileManager.default.fileExists(atPath: worktree), !live.contains((worktree as NSString).standardizingPath) else { continue }
            freed += (ClaudeScratch.folders(for: worktree, in: scratchRoot) + SessionTemp.folders(for: worktree, in: sessionTempRoot))
                .reduce(0) { $0 + removeFolder($1.path) }
        }
        return freed
    }

    /// Where the worktrees go (the volume they fill).
    var worktreesFolder: String { (root as NSString).appendingPathComponent(".vibeswitcher/worktrees") }

    /// A worker started on `slug` now makes its worktree (none at its path yet), so it takes new disk.
    func newWorktree(_ slug: String) -> Bool { !FileManager.default.fileExists(atPath: Worktrees.path(root: root, slug: slug)) }

    /// The room a new worker waits for so the tasks in flight can run their load check (see `LoadRunDisk`): nil when
    /// the project has no load script or the volume's free space can't be read.
    func loadRunRoom(_ workflow: LeadWorkflow) -> LoadRunRoom? {
        guard let floor = LoadRunDisk.floorGB(root: root), let free = freeSpace(worktreesFolder) else { return nil }
        return LoadRunRoom(free: free, floorGB: floor, headroomGB: workflow.diskHeadroomGB)
    }

    /// 10 → "10", 2.5 → "2.5".
    static func gb(_ value: Double) -> String { String(format: "%g", value) }

    /// Low disk space, with what takes it (status says it while it lasts; the witness tells it once).
    /// `sessions`: every project's listed sessions, to name the big TMPDIRs by.
    func diskWarning(_ workflow: LeadWorkflow, board: LeadBoard, sessions: [LeadSessionInfo]? = nil) -> [String] {
        guard let free = freeSpace(worktreesFolder), free < workflow.diskWarning else { return [] }
        return [LeadWitness.diskText(free: free, workflow: workflow, folders: TaskFolder.all(root: root, board: board, scratch: scratchRoot,
                                                                                                 sessions: sessionTempRoot),
                                     tmpdirs: SessionTemp.big(cwds: (sessions ?? []).map(\.cwd), in: sessionTempRoot))]
    }

    private func askUser(_ arguments: [String: Any]) throws -> MCPToolResult {
        guard let question = arguments["question"] as? String, !question.isEmpty else { throw Problem(text: "Ask something.") }
        let priority = try self.priority(arguments["priority"])
        let whyNow = (arguments["why_now"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let options = strings(arguments["options"])
        var proposal = (arguments["proposal"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if proposal?.isEmpty == true { proposal = nil }
        let decideIn = try minutes(arguments["decide_in"])
        var about: String?
        if let wanted = (arguments["task"] as? String)?.trimmingCharacters(in: .whitespaces), !wanted.isEmpty {
            guard let task = store.loadAll().task(wanted) else { throw Problem(text: "No task \(wanted) on the board: name the task the question is about by its slug, or leave task out.") }
            about = task.slug
        }
        if decideIn != nil, proposal == nil { throw Problem(text: "decide_in needs a proposal: the answer you'd go ahead with.") }
        if let given = proposal {
            if let refusal = LeadQuestion.timerRefusal(text: question, options: options, whyNow: whyNow, priority: priority) { throw Problem(text: refusal) }
            guard let option = options.first(where: { $0.caseInsensitiveCompare(given) == .orderedSame }) else {
                throw Problem(text: "The proposal must be one of the options (\(options.isEmpty ? "there are none" : options.joined(separator: " | "))).")
            }
            proposal = option
        }
        let asked = try store.update { board in
            board.ask(question, options: options, priority: priority, whyNow: whyNow, proposal: proposal, decideIn: decideIn, task: about)
        }
        NodeQuestionPost.post(asked, op: .post, root: root, vault: vault)
        let timer = asked.proposal.map { proposal in
            " You proposed ‘\(proposal)’: unless the user answers or holds it, a message at \(LeadBoard.clock(asked.decideBy ?? 0)) (in \(asked.decideInText)) "
                + "tells you to go ahead with it. Until then, don't act on it."
        } ?? ""
        return MCPToolResult(text: "Asked (\(asked.short), \(asked.rank.rawValue)).\(timer) Keep working; the answer arrives as a message. If it stops applying, withdraw_question(\(asked.short)); if you learn something, revise_question.")
    }

    /// `ask_user_to_do`: a to-do for the user (`LeadQuestion.ToDo`), on the board and posted to the node's server as a
    /// question is (`NodeQuestionPost`, the same seal and binding), so the user's card is made from the lead's own post.
    private func askUserToDo(_ arguments: [String: Any]) throws -> MCPToolResult {
        let what = (arguments["what"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !what.isEmpty else { throw Problem(text: "Say what the user should do (what), in one line.") }
        var command = (arguments["command"] as? String).map { $0.trimmingCharacters(in: .newlines) }
        if command?.trimmingCharacters(in: .whitespaces).isEmpty == true { command = nil }
        if let refusal = LeadQuestion.ToDo.refusal(what: what, command: command) { throw Problem(text: refusal) }
        let why = (arguments["why"] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        let priority = try self.priority(arguments["priority"])
        var about: String?
        if let wanted = (arguments["task"] as? String)?.trimmingCharacters(in: .whitespaces), !wanted.isEmpty {
            guard let task = store.loadAll().task(wanted) else { throw Problem(text: "No task \(wanted) on the board: name the task waiting on it by its slug, or leave task out.") }
            about = task.slug
        }
        let asked = try store.update { board in
            board.ask(what, options: [], priority: priority, whyNow: why, task: about, todo: LeadQuestion.ToDo(command: command))
        }
        NodeQuestionPost.post(asked, op: .post, root: root, vault: vault)
        return MCPToolResult(text: "Handed to the user (\(asked.short), \(asked.rank.rawValue)): it waits in Needs you until they mark it done, "
            + "and you get a message then, with what they pasted back. Keep working. If it stops applying, withdraw_question(\(asked.short)); "
            + "if it waits long, say so again in your next update rather than assume they saw it.")
    }

    /// A timer's length: whole minutes, at least 1, at most a day.
    private func minutes(_ value: Any?) throws -> Int? {
        guard let value, !(value is NSNull) else { return nil }
        let number: Double? = (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard let number, number.rounded() == number, number >= 1, number <= 24 * 60 else {
            throw Problem(text: "decide_in is whole minutes, from 1 to \(24 * 60).")
        }
        return Int(number)
    }

    private func priority(_ value: Any?) throws -> LeadQuestion.Priority? {
        guard let text = value as? String, !text.isEmpty else { return nil }
        guard let priority = LeadQuestion.Priority(rawValue: text.lowercased()) else {
            throw Problem(text: "priority must be blocking, important or whenever.")
        }
        return priority
    }

    private func reviseQuestion(_ arguments: [String: Any]) throws -> MCPToolResult {
        guard let id = arguments["id"] as? String, !id.isEmpty else { throw Problem(text: "Which question? Give its id.") }
        let note = (arguments["note"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.isEmpty else { throw Problem(text: "Say what changed and why (note): the user sees it on the card.") }
        let text = arguments["text"] as? String
        let options = arguments["options"].map { strings($0) }
        guard text?.isEmpty == false || options != nil else { throw Problem(text: "Give the new text, new options, or both.") }
        let board = try store.read()
        let before = (try? board.questionIndex(id)).map { board.questions[$0] }
        if before?.isToDo == true, options?.isEmpty == false {
            throw Problem(text: "\(before?.short ?? id) is a to-do: it has no options. Reword it with text, or withdraw it and hand a new one (ask_user_to_do) for another command.")
        }
        if before?.isToDo == true, let text, let refused = LeadQuestion.ToDo.refusal(what: text, command: nil) { throw Problem(text: refused) }
        let revised = try boardChange { board in try board.revise(id, text: text, options: options, note: note) }
        NodeQuestionPost.revise(revised.id, text: text, options: options, note: note, root: root, vault: vault)
        var timer = ""
        if revised.isCounting {
            timer = " Its timer starts again: you go ahead with ‘\(revised.proposal ?? "")’ at \(LeadBoard.clock(revised.decideBy ?? 0)) unless the user answers."
        } else if before?.isCounting == true, let proposal = before?.proposal, revised.options.contains(proposal),
                  let refusal = LeadQuestion.timerRefusal(text: revised.text, options: revised.options, whyNow: revised.whyNow, priority: revised.priority) {
            timer = " Its timer is off, it waits for the user's answer: \(refusal)"
        } else if before?.isCounting == true {
            timer = " Your proposal isn't one of the options any more, so its timer is off: it waits for the user's answer."
        }
        return MCPToolResult(text: "Revised \(revised.short) (now version \(revised.version)). The user sees the new wording and your note; an answer to an earlier wording says which one it was.\(timer)")
    }

    private func withdrawQuestion(_ arguments: [String: Any]) throws -> MCPToolResult {
        guard let id = arguments["id"] as? String, !id.isEmpty else { throw Problem(text: "Which question? Give its id.") }
        let reason = (arguments["reason"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reason.isEmpty else { throw Problem(text: "Say why (reason): the user sees it.") }
        let withdrawn = try boardChange { board in try board.withdraw(id, reason: reason) }
        NodeQuestionPost.post(withdrawn, op: .withdraw, root: root, vault: vault)
        return MCPToolResult(text: "Withdrew \(withdrawn.short) “\(withdrawn.text)”. It no longer waits on the user.")
    }

    /// A board change whose refusal (`BoardError`) is the lead's to read, not a failure.
    /// The host's sessions. One that can't be read is a refusal saying what didn't happen (`refused`), never "no
    /// sessions": a second worker started in a live worktree would undo the first's work.
    func hostSessions(_ refused: String) throws -> [LeadSessionInfo] {
        do { return try listed() } catch {
            throw Problem(text: "The session host can't be read (\(error)), so \(refused). Try again in a moment; if it keeps failing, tell the user (VibeSwitcher may be restarting its session host).")
        }
    }

    /// The Mac as its limits count it: every project's team from the host's census (`HostCensus`), `sessions` (what
    /// the host lists this lead, its own team) only for the task worktree `except` leaves out. Throws when the census can't be read: counted from its own team, a lead would start
    /// past mac_max_sessions.
    /// `judged`: its load read and judged by the gates' one rule (`roomLoad`), from the same census; else no load.
    func macLoad(_ sessions: [LeadSessionInfo], except folder: String? = nil, judged: Bool = true) throws -> MacLoad {
        let listed = sessions.map { ($0.label, $0.cwd, $0.live) }
        guard let census = try runtime.census() else { throw Problem(text: "The session host does not provide a Mac-wide team count.") }
        var mac = MacLoad.count(census: census, sessions: listed, load: nil, except: folder)
        mac.memory = runtime.memoryReading()
        if judged { mac.judge(roomLoad(census: census)) }
        return mac
    }

    /// As `macLoad`, a census that can't be read a refusal saying what didn't happen (`refused`).
    func macLoad(_ sessions: [LeadSessionInfo], except folder: String?, refused: String) throws -> MacLoad {
        do { return try macLoad(sessions, except: folder, judged: false) } catch {
            throw Problem(text: "The session host's count of every project's team sessions can't be read (\(error)), so \(refused). Try again in a moment; if it keeps failing, tell the user (VibeSwitcher may be restarting its session host).")
        }
    }

    /// The Mac's load as every gate judges room by (`MacLoad.room`, rule (cI)): its averages, every project's workers
    /// and verifiers from the host's census, and the heavy slots held (`testLock`'s). A census that can't be read or a
    /// host that doesn't count (nil), or slots that can't be read (no `testLock`, a slot that can't be opened), count
    /// as something of ours running: the greater of the 1- and 5-minute. Nil when the averages can't be read: no room.
    func roomLoad() -> MacLoad.Room? {
        roomLoad(census: (try? runtime.census()) ?? nil)
    }

    /// As `roomLoad`, with the census as read (nil: not counted).
    func roomLoad(census: [HostCensus]?) -> MacLoad.Room? {
        let team = census.map { MacLoad.count(census: $0, sessions: [], load: nil).sessions }
        return MacLoad.room(runtime.loadAverages(), teamSessions: team, slotsHeld: testLock?.readHolders()?.count)
    }

    /// Whether the load (`roomLoad`) is over load_threshold now; an unreadable load is (fails toward waiting).
    func loadOver(_ limits: MacLimits) -> Bool {
        roomLoad().map { $0.load > limits.loadLimit } ?? true
    }

    /// Whether auto_advance's merge waits on the load now: over load_threshold (or unread), and not yet for
    /// merge_load_wait_min since the load was first seen over it (`LoadHold`, on the awake clock). Once that's up the merge
    /// starts, and its own wait (`waitForLoad`) counts from the same moment, so it runs its tests at once and says so. A
    /// load seen under the limit starts the count again. The user's node, 2026-12-05: auto_advance held a merge for hours.
    func mergeHeldByLoad(_ limits: MacLimits) -> Bool {
        // Unread: it waits, as ever (fails toward waiting).
        guard let room = roomLoad() else { return true }
        guard room.load > limits.loadLimit else {
            LoadHold.shared.clear(root)
            return false
        }
        let since = LoadHold.shared.note(root, at: macTime.awake())
        guard let cap = limits.mergeLoadWait else { return true }
        return macTime.awake() - since < cap
    }

    /// `listed`, for the task folders' lines and checks; nil when the host can't be read.
    func folderSessions() -> [LeadSessionInfo]? { try? listed() }

    /// The host's sessions, a live one whose process is gone (the host hadn't seen it end yet) as ended.
    func listed() throws -> [LeadSessionInfo] {
        try runtime.sessions().map { session in
            var session = session
            if session.live, let pid = session.pid, Sys.kill(pid, 0) != 0, errno == ESRCH { session.live = false }
            return session
        }
    }

    private func boardChange<T>(_ change: (inout LeadBoard) throws -> T) throws -> T {
        do { return try store.update(change) } catch let error as BoardError { throw Problem(text: error.text) }
    }

    /// The lead's answer to a message of the user's, posted to the node with the host's seal (`NodeReplyPost`): the node
    /// keeps it and the page shows it under the message. Never on the board, which any session can write. A line in the
    /// log so a later lead sees it was said.
    private func replyUser(_ arguments: [String: Any]) throws -> MCPToolResult {
        guard let text = (arguments["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            throw Problem(text: "A reply needs its text.")
        }
        guard text.utf8.count <= NodeReplyPost.bytesAtMost else {
            throw Problem(text: "A reply holds at most \(NodeReplyPost.bytesAtMost) bytes (this one has \(text.utf8.count)): say the gist, and put the rest in a result (post_update) or a file you name.")
        }
        // Its id from its words: the same answer sent again (after a post that timed out, the node having taken it) is kept once.
        let id = String(BuildInfo.sha256(of: Data("\(root)\n\(text)".utf8)).prefix(32))
        let shown = NodeReplyPost.post(.init(id: id, text: text), root: root, vault: vault)
        try? store.appendProgress("Reply to the user: \(Self.clip(text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text, 200))")
        return MCPToolResult(text: shown
            ? "Sent: the user reads it on the project's page, under their message."
            : "Not confirmed on the page: no node took it in time (this lead runs where no node's server listens, the node refused the post, or it was slow). Say it in your turn: the user reads your chat. Sending the same words again shows them once.")
    }

    private func postUpdate(_ arguments: [String: Any]) throws -> MCPToolResult {
        guard let title = arguments["title"] as? String, let body = arguments["body"] as? String else { throw Problem(text: "An update needs a title and a body.") }
        let blocker = (arguments["blocked_on_user"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !blocker.isEmpty, let refusal = LeadQuestion.ToDo.refusal(what: blocker, command: nil) {
            throw Problem(text: "Not posted: blocked_on_user: \(refusal)")
        }
        var update = LeadUpdate(title: title, body: body)
        update.images = try keptImages(strings(arguments["images"]), as: "\(KeptImages.updates)/\(update.id)", relativeTo: root, not: "Not posted")
        let handed: LeadQuestion? = try store.update { board in
            board.updates.append(update)
            guard !blocker.isEmpty else { return nil }
            return board.ask(blocker, options: [], priority: .blocking, whyNow: Self.clip(title, 200), task: nil, todo: LeadQuestion.ToDo(command: nil))
        }
        let confirmed = handed.map { NodeQuestionPost.post($0, op: .post, root: root, vault: vault) } ?? false
        // Past the cap the oldest go to the archive (at most hourly: `archiveFinished`).
        archiveFinished(force: false)
        // In the log too, so a later lead sees the updates, check-ins and retrospectives.
        let first = body.split(whereSeparator: \.isNewline).first.map { Self.clip(String($0), 200) }
        try? store.appendProgress("Update: \(Self.clip(title, 200))" + (first.map { " — \($0)" } ?? ""))
        if let handed {
            let receipt = confirmed ? "Posted in Needs you" : "Recorded on the board; delivery to the node's page is unconfirmed"
            return MCPToolResult(text: "\(receipt). Blocking to-do \(handed.short): withdraw_question(\(handed.short)) once resolved.")
        }
        return MCPToolResult(text: "Posted.")
    }

    /// `paths` kept as group `group` (`KeptImages`); a path that isn't there or isn't an image is refused, `not` saying
    /// what didn't happen.
    func keptImages(_ paths: [String], as group: String, relativeTo base: String, confinedTo allowedRoots: [String]? = nil, not: String) throws -> [String] {
        do { return try KeptImages(folder: store.folder).keep(paths, as: group, relativeTo: base, confinedTo: allowedRoots) } catch let refusal as KeptImages.Refusal {
            throw Problem(text: "\(not): \(refusal.text)")
        }
    }

    private func recordDecision(_ arguments: [String: Any]) throws -> MCPToolResult {
        guard let decision = arguments["decision"] as? String, let why = arguments["why"] as? String else { throw Problem(text: "A decision needs a reason.") }
        try store.appendDecision(decision, why: why)
        return MCPToolResult(text: store.recordsDir.map { "Recorded in \($0)/decisions.md (committed to \(base) with the next batch)." }
                             ?? store.recordsOutside.map { "Recorded in \($0)/decisions.md (committed in its own repository with the next batch)." } ?? "Recorded.")
    }

    /// Moves the named decisions to decisions-archive.md (`LeadRecords.archive`); committed with the next batch, as
    /// record_decision's are.
    private func archiveDecisions(_ arguments: [String: Any]) throws -> MCPToolResult {
        let archived: LeadRecords.Archived
        do {
            archived = try LeadRecords.archive(strings(arguments["entries"]), reason: arguments["reason"] as? String ?? "", in: store)
        } catch let refusal as LeadRecords.Refusal { throw Problem(text: refusal.text) }
        let file = store.recordsDir.map { "\($0)/decisions-archive.md (committed to \(base) with the next batch)" }
            ?? store.recordsOutside.map { "\($0)/decisions-archive.md (committed in its own repository with the next batch)" } ?? "decisions-archive.md"
        return MCPToolResult(text: "Archived \(archived.moved.count) \(archived.moved.count == 1 ? "entry" : "entries") in \(file): "
                             + archived.moved.map { "“\(Self.clip($0, 80))”" }.joined(separator: ", ")
                             + ". decisions.md keeps \(archived.kept); the archive holds \(archived.archived).")
    }

    /// move_records: the in-tree records copied, with their history, into a folder outside the project (`LeadRecords.move`).
    private func moveRecords(_ arguments: [String: Any]) throws -> MCPToolResult {
        let moved: LeadRecords.Moved
        do {
            moved = try LeadRecords.move(store, from: (arguments["from"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? LeadWorkflow.defaultRecordsDir,
                                         base: base, to: arguments["to"] as? String ?? "")
        } catch let refusal as LeadRecords.OutsideRefusal { throw Problem(text: refusal.text) }
        // No progress line of its own: written in the tree, it would be new to the next run, which then isn't a no-op.
        return MCPToolResult(text: moved.text)
    }

    /// redact_record: one line of the records replaced to clear a lint (`LeadRedaction`), committed now when no merge
    /// runs (else before the next one starts: `flushRecordsFirst`), and noted in the progress log without the old line.
    private func redactRecord(_ arguments: [String: Any]) throws -> MCPToolResult {
        let done: (redaction: LeadRedaction, written: Bool)
        do {
            done = try LeadRedaction.redact(arguments["file"] as? String ?? "", line: arguments["line"] as? String ?? "",
                                            with: arguments["text"] as? String ?? "", in: store, base: base, lints: recordLints())
        } catch let refusal as LeadRedaction.Refusal { throw Problem(text: refusal.text) }
        let redaction = done.redaction
        try? store.appendProgress("Redacted one line of \(redaction.file) to clear \(redaction.lints.joined(separator: " and ")) (redact_record): now “\(Self.clip(redaction.new, 160))”")
        let outcome = records.flush(base: base)
        let committed: String
        switch outcome {
        case .committed(let commit): committed = "Committed to \(base) at \(commit.prefix(8)), the redaction named in its message."
        case .recorded(let commit): committed = "Committed in the records' own repository at \(commit.prefix(8)), the redaction named in its message."
        case .waiting(let why), .failed(let why): committed = "Not committed yet (\(why)): the records commit carries it before the next merge starts."
        case .unchanged, .local: committed = "Nothing new to commit."
        }
        return MCPToolResult(text: (done.written ? "Replaced the line in \(redaction.file)" : "The line in \(redaction.file) was corrected already (by hand); kept the redaction")
                             + " (it failed \(redaction.lints.joined(separator: " and "))). " + committed)
    }

    /// An incident in incidents.md, and the planned task that turns it into a check run before merge.
    private func recordIncident(_ arguments: [String: Any]) throws -> MCPToolResult {
        let given = { (key: String) in (arguments[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        let what = given("what"), evidence = given("evidence"), wanted = given("task")
        guard !what.isEmpty else { throw Problem(text: "Say what happened (what), in one line.") }
        guard !evidence.isEmpty else { throw Problem(text: "Give the evidence: the transcript, log, commit or steps that show it (evidence).") }
        var about: String?
        if !wanted.isEmpty {
            guard let task = store.loadAll().task(wanted) else { throw Problem(text: "No task \(wanted) on the board: name the task by its slug, or leave task out.") }
            about = task.slug
        }
        let workflow = self.workflow
        let contract = Self.incidentContract(what: what, evidence: evidence, task: about, workflow: workflow)
        let title = "Turn this incident into a check: " + Self.clip(what.split(whereSeparator: \.isNewline).joined(separator: " "), 60)
        let task = try store.update { board -> LeadTask in
            var task = LeadTask(slug: Slug.make(title, taken: store.takenSlugs(board)), title: title, contract: contract)
            task.origin = LeadTask.Origin.incident.rawValue
            task.genericBrief = true
            board.tasks.append(task)
            return task
        }
        try store.appendIncident(what, evidence: evidence, task: about, check: task.slug)
        try? store.appendProgress("Incident: \(Self.clip(what, 160))\(about.map { " (in \($0))" } ?? ""); planned \(task.slug) to turn it into a check")
        let file = store.recordsDir.map { "\($0)/incidents.md (committed to \(base) with the next batch)" }
            ?? store.recordsOutside.map { "\($0)/incidents.md (committed in its own repository with the next batch)" } ?? "incidents.md"
        let regression = workflow.regressionCommand.map { " regression_command is `\($0)`: its check can be a case there." }
            ?? " There's no regression_command yet: when the check is a run of its own (a bench corpus), set it with configure (regression_command), and merge runs it after test_command."
        let starts = workflow.autoAdvance
            ? " It waits for you: auto_advance doesn't start it on this generic brief. Give it its contract with update_task (goal, acceptance, boundaries or context) and it starts by itself; "
                + "to set it going as it is, update_task(\(task.slug), auto_advance: true) or start_worker."
            : " Give it its contract with update_task, then start it with start_worker."
        return MCPToolResult(text: "Recorded in \(file). Planned task \(task.slug) turns it into a check that runs before merge.\(regression)\(starts)")
    }

    /// The contract of the task an incident becomes: a check that fails while the incident can happen and runs before
    /// every merge.
    static func incidentContract(what: String, evidence: String, task: String?, workflow: LeadWorkflow) -> LeadContract {
        let tests = workflow.testCommand.map { "`\($0)` passes" } ?? "The project's tests pass"
        return LeadContract(
            goal: "This incident becomes a check that runs before every merge, so a merge that brings it back is refused: \(what)",
            acceptance: ["A new check reproduces the incident: it fails on the code as it was when it happened (or with its fix reverted), shown with its output in the report",
                         "It passes now, and runs in test_command or regression_command" + (workflow.regressionCommand.map { " (`\($0)`)" } ?? " (the lead sets regression_command with configure when it's a run of its own)") + ", so merge runs it",
                         tests],
            boundaries: ["The check and what it needs (tests, a bench corpus case, fixtures); the behaviour it guards changes only if the incident still happens"],
            context: "Incident (in incidents.md): \(what)\nEvidence: \(evidence)" + (task.map { "\nIt happened in task \($0)." } ?? ""))
    }

    private func configure(_ arguments: [String: Any]) throws -> MCPToolResult {
        let mac = LeadWorkflow.macKeys.filter { arguments[$0] != nil }
        guard mac.isEmpty else {
            throw Problem(text: "Nothing was changed: \(mac.joined(separator: " and ")) \(mac.count == 1 ? "is" : "are") set once for the whole Mac, "
                          + "by the user in VibeSwitcher's Settings › Performance (every project's leads share it), not in workflow.md. "
                          + "Now: \(Self.macLimitsText(macLimits())).")
        }
        let unknown = Set(arguments.keys).subtracting(LeadWorkflow.configurable)
        guard unknown.isEmpty else {
            throw Problem(text: "configure sets only \(LeadWorkflow.configurable.joined(separator: ", ")); not \(unknown.sorted().joined(separator: ", ")).")
        }
        var changes: [(key: String, value: String)] = []
        for key in LeadWorkflow.configurable {
            guard let given = arguments[key], !(given is NSNull) else { continue }
            var value: String
            if key == "sensitive_paths" || key == "strict_paths", let list = given as? [Any] { value = list.compactMap { $0 as? String }.joined(separator: ", ") }
            else if let text = given as? String { value = text.trimmingCharacters(in: .whitespaces) }
            else if let number = given as? NSNumber { value = number.stringValue }
            else { throw Problem(text: "\(key) must be a string.") }
            guard !value.contains(where: \.isNewline) else { throw Problem(text: "\(key) must be one line.") }
            switch key {
            case "max_workers":
                guard let count = Int(value), count >= 1 else { throw Problem(text: "max_workers must be a whole number, at least 1.") }
                value = String(count)
            case "disk_warning_gb", "disk_floor_gb", "disk_headroom_gb", "finished_folders_gb":
                guard !value.isEmpty else { break }
                guard let size = LeadWorkflow.gigabytes(value) else { throw Problem(text: "\(key) must be a number of GB, 0 or more.") }
                value = Self.gb(size)
            case "heavy_slots":
                guard !value.isEmpty else { break }
                guard let count = Int(value), count >= 1 else { throw Problem(text: "heavy_slots must be a whole number, at least 1 (empty: VibeSwitcher's Settings value).") }
                value = String(count)
            case "audit_finders":
                guard !value.isEmpty else { break }
                guard let count = Int(value), (1...LeadWorkflow.maxFinders).contains(count) else {
                    throw Problem(text: "audit_finders must be 1 (one verifier), 2 or \(LeadWorkflow.maxFinders) (that many finders and a vote).")
                }
                value = String(count)
            case "audit_nit_cap":
                guard !value.isEmpty else { break }
                guard let count = Int(value), count >= 0 else { throw Problem(text: "audit_nit_cap must be a whole number, 0 or more.") }
                value = String(count)
            case "risk_lines":
                guard !value.isEmpty else { break }
                guard let count = Int(value), count >= 0 else { throw Problem(text: "risk_lines must be a whole number of lines, 0 (no size trigger) or more.") }
                value = String(count)
            case "audit_sample_percent":
                guard !value.isEmpty else { break }
                guard let percent = Int(value), (0...100).contains(percent) else {
                    throw Problem(text: "audit_sample_percent must be a whole number from 0 (no sampling) to 100.")
                }
                value = String(percent)
            case "small_task_min":
                guard !value.isEmpty else { break }
                guard let count = Int(value), count >= 0 else { throw Problem(text: "small_task_min must be a whole number of minutes, 0 (off) or more.") }
                value = String(count)
            case "handover_idle_min":
                guard !value.isEmpty else { break }
                guard let count = Int(value), count == 0 || count >= LeadRotation.minimumIdleMinutes else {
                    throw Problem(text: "handover_idle_min must be a whole number of minutes: 0 (off) or \(LeadRotation.minimumIdleMinutes) or more.")
                }
                value = String(count)
            case "handover_tokens":
                guard !value.isEmpty else { break }
                guard let count = Int(value), count == 0 || count >= LeadRotation.minimumTokens else {
                    throw Problem(text: "handover_tokens must be a whole number of tokens: 0 (off) or \(LeadRotation.minimumTokens) or more.")
                }
                value = String(count)
            case "task_budget_min":
                guard !value.isEmpty else { break }
                guard let count = Int(value), count >= 0 else { throw Problem(text: "task_budget_min must be a whole number of minutes, 0 (no budget) or more.") }
                value = String(count)
            case "done_check_min":
                guard !value.isEmpty else { break }
                guard let minutes = LeadWorkflow.minutes(value) else { throw Problem(text: "done_check_min must be a number of minutes, more than 0.") }
                value = Self.gb(minutes)
            case "test_timeout_min":
                guard !value.isEmpty else { break }
                guard let minutes = LeadWorkflow.minutes(value) else { throw Problem(text: "test_timeout_min must be a number of minutes, more than 0.") }
                value = Self.gb(minutes)
            case "stall_min":
                guard !value.isEmpty else { break }
                guard let minutes = Double(value), minutes.isFinite, minutes >= 0 else {
                    throw Problem(text: "stall_min must be a number of minutes, 0 (no stall watch, only test_timeout_min) or more.")
                }
                value = Self.gb(minutes)
            case "security_audit_model" where !value.isEmpty:
                value = try modelArgument(["model": value], key: key)?.lowercased() ?? ""
                guard LeadReviewFloor.knownModel(value) else {
                    throw Problem(text: "security_audit_model \(value) doesn't say which model it is (name one: mythos, fable, opus, sonnet, haiku, or its claude-… id). Nothing was changed.")
                }
            case "lead_model" where !value.isEmpty:
                value = try modelArgument(["model": value], key: "lead_model")?.lowercased() ?? ""
            case "lead_advisor" where !value.isEmpty, "worker_advisor" where !value.isEmpty:
                value = try advisorArgument([key: value], key: key) ?? ""
            case "agent_default" where !value.isEmpty:
                guard let agent = LeadTask.WorkerAgent(text: value), agent != .codex else {
                    throw Problem(text: "agent_default is claude or auto (each start picks Codex when Claude's usage is tight and Codex has room); "
                                  + "never codex: pin a task to Codex with add_task's agent.")
                }
                value = agent.rawValue
            case "codex_verifier" where !value.isEmpty:
                guard LeadWorkflow.CodexVerifier(rawValue: value.lowercased()) != nil else {
                    throw Problem(text: "codex_verifier is fallback or off.")
                }
                value = value.lowercased()
            case "merge_batching" where !value.isEmpty:
                guard let batching = LeadWorkflow.MergeBatching(text: value) else {
                    throw Problem(text: "merge_batching is one of \(LeadWorkflow.MergeBatching.allCases.map(\.rawValue).joined(separator: ", ")).")
                }
                value = batching.rawValue
            case "merge_policy" where !value.isEmpty:
                guard let policy = LeadWorkflow.MergePolicy(text: value) else {
                    throw Problem(text: "merge_policy is one of \(LeadWorkflow.MergePolicy.allCases.map(\.rawValue).joined(separator: ", ")).")
                }
                value = policy.rawValue
            case "sensitive_paths", "strict_paths":
                value = LeadWorkflow.globs(value)?.joined(separator: ", ") ?? ""
            case "team_plugins":
                let ids = LeadWorkflow.globs(value) ?? []
                if let bad = ids.first(where: { !LeadLaunch.isPluginName($0) }) {
                    throw Problem(text: "team_plugins is a comma-separated list of plugin ids as `claude plugin list` shows them (plugin@marketplace, or a plugin's name alone); \"\(bad)\" isn't one.")
                }
                value = ids.joined(separator: ", ")
            case "records_dir" where !value.isEmpty:
                if let outside = LeadWorkflow.outsideRecordsFolder(value) {
                    // Outside the project: refused now, with words, when the folder may not hold them.
                    if let problem = LeadRecords.outsideProblem(outside, project: root) { throw Problem(text: problem) }
                    value = value.trimmingCharacters(in: .whitespaces)
                    break
                }
                guard let folder = LeadWorkflow.recordsFolder(value) else {
                    throw Problem(text: "records_dir is a folder inside the repository (e.g. docs/lead), not in .git or .vibeswitcher, or one outside the project given absolute or as ~/… (committed in its own git repository); empty keeps the logs in .vibeswitcher.")
                }
                value = folder
            case "auto_advance" where !value.isEmpty, "watch_app_logs" where !value.isEmpty, "risk_model" where !value.isEmpty:
                // A JSON true or false arrives as a number.
                let flag = (given as? Bool) ?? LeadWorkflow.flag(value)
                guard let flag else { throw Problem(text: "\(key) is true or false.") }
                value = String(flag)
            case "remote" where !value.isEmpty:
                guard LeadRemote.isName(value) else {
                    throw Problem(text: "remote is a git remote's name (letters, digits, . _ -), as `git remote` lists it: never a URL or a refspec. Empty: origin.")
                }
            case "base_branch" where !value.isEmpty:
                guard Git.run(["rev-parse", "--verify", "--quiet", "refs/heads/\(value)"], in: root).ok else {
                    throw Problem(text: "There's no local branch \(value) to work on.")
                }
            default: break
            }
            changes.append((key, value))
        }
        try checkFloor(changes)
        guard !changes.isEmpty else { return MCPToolResult(text: workflowText()) }
        try store.prepare()
        let path = workflowPath
        // The file and its record in the vault change together, as the automatic passes read them (`LeadAdvance.pass`):
        // one between them would take the lead's own change for a worker's.
        try exclusively("configure") {
            let current = FileManager.default.contents(atPath: path) ?? Data(LeadWorkflow.template.utf8)
            let before = LeadWorkflow.load(from: path)
            try LeadWorkflow.write(LeadWorkflow.updating(current, with: changes), to: path)
            // What the next read sees is what counts.
            let after = LeadWorkflow.load(from: path)
            let read: [String: String] = ["test_command": after.testCommand ?? "", "regression_command": after.regressionCommand ?? "",
                                          "init_command": after.initCommand ?? "",
                                          "done_check_command": after.doneCheckCommand ?? "", "done_check_min": Self.gb(after.doneCheckMinutes),
                                          "base_branch": after.baseBranch ?? "", "remote": after.remote ?? "", "verifier_model": after.verifierModel ?? "",
                                          "security_audit_model": after.securityAuditModel,
                                          "codex_verifier": after.codexVerifier.rawValue,
                                          "lead_model": after.leadModel, "lead_advisor": after.leadAdvisor ?? "none",
                                          "worker_advisor": after.workerAdvisor ?? "none", "team_plugins": after.teamPlugins.joined(separator: ", "),
                                          "max_workers": String(after.maxWorkers),
                                          "disk_warning_gb": Self.gb(after.diskWarningGB), "disk_floor_gb": Self.gb(after.diskFloorGB),
                                          "disk_headroom_gb": Self.gb(after.diskHeadroomGB),
                                          "finished_folders_gb": Self.gb(after.finishedFoldersGB), "archive_targets": after.archiveTargets.joined(separator: ", "),
                                          "test_timeout_min": Self.gb(after.testTimeoutMinutes), "stall_min": Self.gb(after.stallMinutes),
                                          "task_budget_min": String(after.taskBudgetMinutes),
                                          "heavy_slots": after.heavySlots.map(String.init) ?? "",
                                          "audit_finders": String(after.auditFinders), "audit_nit_cap": String(after.auditNitCap),
                                          "merge_policy": after.mergePolicy?.rawValue ?? "", "sensitive_paths": after.sensitivePaths?.joined(separator: ", ") ?? "",
                                          "strict_paths": after.strictPaths?.joined(separator: ", ") ?? "",
                                          "records_dir": after.recordsDir ?? after.recordsOutside.map { outside in
                                              // Outside, as given (`~/…` too) when it reads back as the same folder.
                                              changes.first { $0.key == "records_dir" }.flatMap { LeadWorkflow.outsideRecordsFolder($0.value) == outside ? $0.value : nil } ?? outside
                                          } ?? "", "auto_advance": String(after.autoAdvance),
                                          "merge_batching": after.mergeBatching.rawValue,
                                          "risk_lines": String(after.riskLines), "risk_model": String(after.riskModel),
                                          "audit_sample_percent": String(after.auditSamplePercent), "small_task_min": String(after.smallTaskMin),
                                          "watch_app_logs": String(after.watchAppLogs), "agent_default": after.agentDefault.rawValue,
                                          "handover_idle_min": String(after.handoverIdleMinutes), "handover_tokens": String(after.handoverTokens)]
            // A limit cleared reads back as its default.
            let defaults = ["security_audit_model": LeadWorkflow.defaultSecurityAuditModel, "lead_model": LeadWorkflow.defaultLeadModel, "lead_advisor": LeadWorkflow.defaultLeadAdvisor, "worker_advisor": "none",
                            "disk_warning_gb": Self.gb(LeadWorkflow().diskWarningGB), "disk_floor_gb": Self.gb(LeadWorkflow().diskFloorGB),
                            "disk_headroom_gb": Self.gb(LeadWorkflow().diskHeadroomGB), "finished_folders_gb": Self.gb(LeadWorkflow().finishedFoldersGB),
                            "test_timeout_min": Self.gb(LeadWorkflow().testTimeoutMinutes), "stall_min": Self.gb(LeadWorkflow().stallMinutes),
                            "done_check_min": Self.gb(LeadWorkflow().doneCheckMinutes),
                            "task_budget_min": String(LeadWorkflow().taskBudgetMinutes),
                            "audit_finders": String(LeadWorkflow().auditFinders), "audit_nit_cap": String(LeadWorkflow().auditNitCap),
                            "auto_advance": String(LeadWorkflow().autoAdvance), "watch_app_logs": String(LeadWorkflow().watchAppLogs),
                            "merge_batching": LeadWorkflow().mergeBatching.rawValue,
                            "risk_lines": String(LeadWorkflow().riskLines), "risk_model": String(LeadWorkflow().riskModel),
                            "audit_sample_percent": String(LeadWorkflow().auditSamplePercent), "small_task_min": String(LeadWorkflow().smallTaskMin),
                            "agent_default": LeadWorkflow().agentDefault.rawValue, "codex_verifier": LeadWorkflow().codexVerifier.rawValue,
                            "handover_idle_min": String(LeadWorkflow().handoverIdleMinutes), "handover_tokens": String(LeadWorkflow().handoverTokens)]
            for change in changes where read[change.key] != (change.value.isEmpty ? defaults[change.key] ?? "" : change.value) {
                throw Problem(text: "Wrote workflow.md, but \(change.key) reads back as \"\(read[change.key] ?? "")\", not \"\(change.value)\". Check the file.")
            }
            // The guard rails set here are the lead's; the others stay as recorded (any not recorded yet, as they were).
            let given = LeadVault.guardedHashes(after).filter { key, _ in changes.contains { $0.key == key } }
            do {
                let recorded = try vault.guardedSettings(root: root) ?? [:]
                let hashes = LeadVault.configureHashes(before: before, given: given, recorded: recorded)
                if !hashes.isEmpty { try vault.setGuardedSettings(hashes, root: root) }
            } catch {
                throw Problem(text: "Wrote workflow.md, but the session host didn't record its settings as yours (\(error)); merge and start_worker refuse them until it does. Run configure with them again.")
            }
        }
        // The remote set: its URL now is the one fetch_remote takes (`LeadRemote.urlKey`).
        if changes.contains(where: { $0.key == "remote" }) {
            let remote = self.workflow.remoteName
            if case .success(let url) = LeadRemote.url(root: root, remote: remote) {
                try? vault.setGuardedSettings([LeadRemote.urlKey(remote): LeadVault.hash(url)], root: root)
            }
        }
        // A branch the lead hasn't merged into yet: its head now is where merges into it start from.
        let base = self.base
        if vault.noHeadRecorded(root: root, branch: base), let head = branchHead(base) { try? vault.setHead(head, root: root, branch: base) }
        let set = changes.map { $0.value.isEmpty ? "cleared \($0.key)" : "\($0.key) = `\($0.value)`" }.joined(separator: ", ")
        try? store.appendProgress("Workflow: \(set)")
        return MCPToolResult(text: "Set \(set).\n\n\(workflowText())")
    }

    /// configure's review rules at or above the floor the user set (`LeadReviewFloor`); else nothing is changed and the
    /// refusal names each rule and where the user changes the floor.
    func checkFloor(_ changes: [(key: String, value: String)]) throws {
        let rules = changes.filter { LeadReviewFloor.keys.contains($0.key) }
        guard !rules.isEmpty else { return }
        let floor: LeadReviewFloor?
        do { floor = try vault.reviewFloor(root: root) } catch {
            throw Problem(text: "Nothing was changed: the session host couldn't say what floor the user set for the review rules (\(error)), so \(rules.map(\.key).joined(separator: ", ")) can't be checked against it. Try again.")
        }
        guard let floor else { return }
        let model = floor.workerModel ?? runtime.workerModel(root: root)
        let refused = rules.compactMap { floor.refusal(key: $0.key, value: $0.value, workerModel: model) }
        guard !refused.isEmpty else { return }
        throw Problem(text: "Nothing was changed: \(refused.joined(separator: "; ")). The user set that floor in \(LeadReviewFloor.place); "
                      + "configure may raise a review rule above it, never lower one below it. If it should be lower, ask the user to change it there.")
    }

    /// workflow.md's guard rails (`LeadVault.guardedKeys`: its commands run as the lead, its policy and limits hold
    /// the team) count only as the lead last set them with configure, since any session of the team can write the file.
    func checkSettings(_ workflow: LeadWorkflow, not: String, keys: Set<String>? = nil) throws {
        var changed: [(key: String, value: String)]
        do { changed = try vault.changedSettings(workflow, root: root) } catch {
            throw Problem(text: "\(not): the session host couldn't say what you last set workflow.md's guard rails to (\(error)).", hold: .settingsUnread)
        }
        if let keys { changed = changed.filter { keys.contains($0.key) } }
        guard !changed.isEmpty else { return }
        let now = changed.map { $0.value.isEmpty ? "\($0.key) is now empty" : "\($0.key) is now `\($0.value)`" }.joined(separator: "; ")
        throw Problem(text: "\(not): workflow.md's \(now), not what you last set with configure. Its commands run as you, its policy and limits hold the team, and any session of the team can write the file: a worker may have changed it. If you or the user did, set it again with configure (as it should read) and try again; if not, set it back with configure and tell the user.", hold: .settings)
    }

    /// What every gate says when the look at the agents' config didn't complete (`checkConfig(not:)`): that nothing
    /// was checked, why that's likely, and what to do. It holds as a change does: nothing passes on an older look.
    static func configUnchecked(not: String, _ error: Error) -> String {
        "\(not): the session host couldn't say whether the agents' config is as sealed (\(error)), so it couldn't be checked, "
            + "and nothing starts or merges until it can. Likely causes: the session host is busy, restarting or not running "
            + "(VibeSwitcher was quit, or is updating), or it's still reading a watched folder (~/.claude/skills, commands, "
            + "hooks, agents) that a session filled with many or very large files. What to do: try again in a minute; if it "
            + "keeps failing, tell the user to open VibeSwitcher (it starts the session host) and to look in those folders "
            + "for files no one meant to put there."
    }

    /// The agents' config (`ConfigSeal`), looked at by the vault: a change made while the team's sessions ran holds new
    /// workers, verifiers and merges (`not` says what didn't happen) until the user accepts it in the app; one made
    /// while the team was quiet is the user's, sealed as it is and noted in the progress log.
    func checkConfig(not: String, landed: String? = nil) throws {
        let found: LeadVault.ConfigCheck
        do { found = try vault.checkConfig(root: root, landed: landed) } catch {
            throw Problem(text: Self.configUnchecked(not: not, error), sealHeld: true, hold: .sealUnchecked)
        }
        if !found.quietEdits.isEmpty {
            try? store.appendProgress("Agents' config changed while no worker or verifier ran (the user's), sealed as they are: \(ConfigSeal.list(found.quietEdits))")
        }
        // A round of Claude Code's skill sync the vault accepted by itself, at this look or another (the app's, a
        // branch run's end): noted once in this team's log, by its time. Counts only: the log may be a public
        // repository's, and a synced skill's name may be an organisation's own (the paths stay in the vault's record).
        if let round = found.lastSyncRound {
            let tag = "Claude Code's skill sync finished a round (\(String(round.at))) in ~/.claude/skills/synced, accepted by itself (nothing held): "
            let logged = (try? String(contentsOfFile: store.recordPath("progress.md"), encoding: .utf8)) ?? ""
            if !logged.contains(tag) {
                let counts = ["changed", "added", "removed"].compactMap { word -> String? in
                    let count = round.files.filter { $0.hasSuffix(" " + word) }.count
                    return count > 0 ? "\(count) \(word)" : nil
                }
                try? store.appendProgress(tag + (counts.isEmpty ? "no paths" : counts.joined(separator: ", ")))
            }
        }
        guard found.held.isEmpty else {
            LeadAdvance.holdStarts(root: root)
            throw Problem(text: ConfigSeal.refusal(found.held, outside: found.outside, not: not), sealHeld: true, hold: .seal)
        }
    }

    /// Tells the vault a branch's code is about to run outside any session (`ConfigSeal`): a change it makes isn't
    /// taken as the user's. When the vault can't be told, the code doesn't run (`not` says what didn't happen): a run
    /// it never heard of would leave the team quiet, and what the run wrote would be sealed as the user's.
    /// It counts as running until `endBranchRun` with the id this gives.
    func markBranchRun(not: String) throws -> String {
        if let why = BranchRun.launchRefusal { throw Problem(text: "\(not): \(why)") }
        do {
            let id = try vault.markBranchRun(root: root)
            // Until its end, this thread's runs are boxed by the project's settings, as the user accepted them.
            BranchRun.enter(policy: vault.sandboxPolicy(workflow, root: root, home: BranchRun.accountHome))
            return id
        } catch {
            throw Problem(text: "\(not): the session host couldn't record that the branch's code runs (\(error)), so it didn't run.")
        }
    }

    /// The branch run `id` (`markBranchRun`'s) ended. Not told, the vault counts it as running for a day: never quiet.
    func endBranchRun(_ id: String) {
        BranchRun.leave()
        try? vault.endBranchRun(id, root: root)
    }

    /// A merge's test run takes minutes, in which update_task answers as ever: the lead may hold the task (kept,
    /// blocked), re-plan, fold or abandon it meanwhile, and that word stands over the run's result, which was started
    /// on a task in another state. This is the refusal when `slug`'s state isn't `started`'s any more (or the task is
    /// gone from the board): the task stays as the lead set it, nothing is written to it, and nothing lands. 2026-10-30,
    /// build-app-sh-install: set kept while auto_advance's merge ran its tests; the run failed, merge set it failed,
    /// and the loop sent its worker the output and put it back to work, kept reason and all.
    func changedMeanwhile(_ slug: String, since started: LeadTask, tests: String) -> Problem? {
        guard let now = store.load().task(slug) else {
            return Problem(text: "Not merged: \(slug) was removed from the board while its tests ran (they \(tests)). Nothing was changed.")
        }
        // Review is a worker's word (its done report on a running task), not the lead's: the merge goes on.
        guard now.status != started.status, now.status != .review else { return nil }
        let why = now.status == .kept ? now.keptBecause : now.isAbandoned ? now.abandonedBecause : now.status == .folded ? now.foldedInto.map { "into \($0)" } : nil
        let state = Self.shownState(now) + (why.map { " (\($0))" } ?? "")
        try? store.appendProgress("Didn't merge \(slug): set \(state) while its tests ran (they \(tests)); it stays \(Self.shownState(now))")
        return Problem(text: "Not merged: \(slug) was set \(state) while its tests ran (they \(tests)), and that stands: it stays \(Self.shownState(now)), its worker wasn't told, and nothing was changed."
                       + (now.status == .kept ? " If it's wanted after all, update_task(\(slug), status: planned) first, and say why with record_decision." : ""))
    }

    /// The contract's version can move in those minutes too, and the gate only saw it before them: this is the refusal
    /// when `slug`'s verdict is out of date in a way it wasn't when the merge began (or a different way than the lead
    /// accepted with accept_stale_verdict). Only once the tests have passed: a failure goes to the worker as ever.
    func amendedMeanwhile(_ slug: String, since started: LeadTask, tests: String) -> Problem? {
        guard let now = store.load().task(slug), let stale = Self.staleVerdict(now), stale != Self.staleVerdict(started) else { return nil }
        try? store.appendProgress("Didn't merge \(slug): its contract was amended while its tests ran (they \(tests)); its passing audit \(stale.text)")
        return Problem(text: "Not merged: \(slug)'s contract was amended while its tests ran (they \(tests)): its passing audit \(stale.text). "
                       + "It stays in review, and nothing was changed. audit(\(slug)) again to judge what changed, "
                       + "or merge(\(slug), accept_stale_verdict: \"why\") if this verdict covers v\(stale.current).")
    }

    /// The branch can move in those minutes too (a worker's commit, its done report on it, with the task still in
    /// review, so `changedMeanwhile` sees nothing), and the gate only read its head before them: this is the refusal
    /// when `agent/<slug>` isn't `commit`, the commit the run tested, any more. What's new on it hasn't been audited or
    /// tested, and landing the old commit would let cleanup delete the new one.
    func movedMeanwhile(_ slug: String, since started: LeadTask, tested commit: String, tests: String) -> Problem? {
        let branch = Worktrees.branch(slug)
        let now = branchHead(branch)
        guard now != commit else { return nil }
        let moved = now.map { "\(branch) moved from \(commit.prefix(8)) to \($0.prefix(8))" } ?? "\(branch), at \(commit.prefix(8)) when they started, is gone"
        let state = Self.shownState(started)
        try? store.appendProgress("Didn't merge \(slug): \(moved) while its tests ran (they \(tests)); it stays \(state)")
        return Problem(text: "Not merged: \(moved) while its tests ran (they \(tests), on \(commit.prefix(8)) alone). Nothing landed, and \(slug) stays \(state). "
                       + "The new head needs its own audit (review none: its worker's done report on it) before it merges.")
    }

    /// The refusal when `task`, merged, has commits on its branch that didn't merge (`Worktrees.unmerged`), so that
    /// removing the branch would lose them: only a done task, and not with `force`, the lead's word that they can go.
    /// An abandoned, folded or reverted task's branch goes as ever.
    private func unmergedRefusal(_ task: LeadTask, force: Bool, base: String) -> Problem? {
        guard !force, task.status == .done else { return nil }
        let slug = task.slug, branch = Worktrees.branch(slug)
        switch Worktrees.unmerged(root: root, slug: slug, base: base, merged: task.merged?.branchHead) {
        case .failure(let failure):
            return Problem(text: "Not cleaned up: can't tell whether \(branch) holds commits that didn't merge (\(failure.description)), so its worktree and branch stay. cleanup(\(slug), force: true) removes them anyway.")
        case .success(let commits):
            guard !commits.isEmpty else { return nil }
            let named = commits.prefix(3).map { commit -> String in
                let subject = Redaction.secrets(in: Git.run(["log", "-1", "--format=%s", commit], in: root).output)
                return "\(commit.prefix(8)) (\(Self.clip(subject, 80)))"
            }.joined(separator: ", ") + (commits.count > 3 ? " and \(commits.count - 3) more" : "")
            return Problem(text: "Not cleaned up: \(branch) holds \(commits.count) commit\(commits.count == 1 ? "" : "s") \(base) doesn't have, beyond what merged: \(named). "
                           + "Its worktree, branch and sessions stay. Land that work with a task of its own, or cleanup(\(slug), force: true) to drop it.")
        }
    }

    func setStatus(_ slug: String, _ status: LeadTask.Status, setback: LeadSetback? = nil) throws {
        // A merge that failed ends small_task_min's round: what comes next is audited.
        if setback?.stage == .merge { endSmallTaskRound(slug, "its merge failed") }
        try store.update { board in
            guard let index = board.taskIndex(slug) else { return }
            board.tasks[index].status = status
            if let setback { board.tasks[index].setback = setback }
        }
    }

}
