import Foundation
import VibeCore

/// What the server does with a request (the engine plan's "The protocol"): kind → voice → handler, and the list of the
/// user's-voice requests it accepted. On the engine's queue (`queue`, the link's), as `NodeServer` calls it.
///
/// Every accepted user's-voice request is, in this order, recorded (before E6's `vaultV2`, in the server's memory:
/// `accepted`), acted on, and kept among the last 50 `status` shows: its kind, card or project, when, the sender's pid,
/// cgroup and command line, and its action id. The command line writes it to the journal itself (EN-D15).
public final class Requests: @unchecked Sendable {
    /// One accepted user's-voice request, as `status` shows it.
    public struct Accepted: Equatable, Sendable {
        public var kind: String
        public var action: String?
        /// The card, project, folder or session it named, when it named one; else a setting's key.
        public var subject: String?
        public var at: Date
        public var pid: pid_t
        public var cgroup: String?
        public var commandLine: [String]

        public var value: NodeWire.Value {
            .object(["kind": .string(kind), "action": action.map(NodeWire.Value.string) ?? .null,
                     "subject": subject.map(NodeWire.Value.string) ?? .null, "at": .date(at), "pid": .int(Int(pid)),
                     "cgroup": cgroup.map(NodeWire.Value.string) ?? .null,
                     "commandLine": .array(commandLine.map(NodeWire.Value.string))])
        }
    }

    /// How many accepted requests `status` keeps.
    public static let acceptedKept = 50
    /// How long `stop` waits for the sessions it ended to be gone.
    public static let stopWait: TimeInterval = 30

    public let queue: DispatchQueue
    public let link: HostLink
    public let sessions: NodeSessions?
    public let rule: VoiceRule
    public let root: URL
    public let hostSocket: String
    /// A UUID made at this server's start (rule 8).
    public let epoch = UUID().uuidString.lowercased()
    public let startedAt = Date()
    public let commit: String
    let note: (String) -> Void
    /// Where a line about an errand kind goes (`say(about:_:)`): the server's log alone, never the health digest that
    /// `status` shows any session (the errands design's slice 1: no viewer, no read receipt). The server's start passes
    /// `ServerStart.sayPrivately`; unset, `note`.
    let privateNote: (String) -> Void
    /// The host and the server, for the voice rule's ancestry.
    private let hostPID: pid_t
    let serverPID = getpid()

    public private(set) var accepted: [Accepted] = []
    /// The host's notes as last asked, and when they came.
    public private(set) var notes: (notes: HostNotes, at: Date)?
    /// `stop` is under way: no other state-changing request is taken.
    public internal(set) var stopping = false
    /// The host's shutdown, as `stop` asks it; a test gives its own.
    var shutdown: () -> HostEvent? = { nil }
    /// The stop path's wait for the engine's records before the host is asked to end this server (nil: the engine's
    /// `recordsWritten`; a test's order).
    var recordsWritten: (() -> Void)?
    /// The lead engine `lead` starts leads through, and whose leads `status` lists (E4); none: `lead` is refused.
    public var engine: LeadEngine?
    /// The node's errands (`ErrandRequests.swift`, the errands design's slice 1): their own store, never the engine's
    /// cards. None: every errand kind is refused `off`.
    public var errands: Errands?
    /// The errands' sweep on the engine's clock (`Errands.attach`).
    var errandSweep: Subscription?
    /// The node's shows (`ShowRequests.swift`, the errands design's slice 1a): in memory, their own tray. None: every show
    /// kind is refused `off`.
    public var shows: Shows?
    /// The shows' sweep on the engine's clock (`Shows.attach`).
    var showSweep: Subscription?
    /// The messages web pages left for sessions (`session.draft`), by the node's id for each: told to nobody until
    /// `vibeswitcher send SESSION` types one. On `queue`.
    public let sessionDrafts = Changes<SessionDraft>()
    /// The messages `send` holds for sessions while a question is open on their screens (`HeldSend`), by the node's id
    /// for each, oldest first. On `queue`.
    public let heldSends = Changes<[HeldSend]>()
    /// The sessions whose held messages are being typed in now (`pumpHeld`). On `queue`.
    var pumping: Set<UUID> = []
    /// The held messages' vault calls and file writes, one after another (`HeldSendStore.swift`), and whether the file's
    /// were restored yet (at the first welcome). On `queue`.
    let heldWrites = DispatchQueue(label: "vibeswitcher-server.held-sends")
    var heldRestored = false
    /// How a held message's action is spent in the vault (`spendHeld`): the vault's call; a test's that fails.
    /// Where a voiced request is recorded, its retry looks, and its outcome is written: the host's vault (a test's own).
    /// Read from any thread (a pending switch's vault steps run off `queue`, the start's check from `init`), so kept
    /// under a lock of its own; a test sets its own.
    var actionRecord: LeadVaultV2Client {
        get { actionRecordLock.withLock { if let set = actionRecordSet { return set }; let made = link.vaultV2; actionRecordSet = made; return made } }
        set { actionRecordLock.withLock { actionRecordSet = newValue } }
    }
    private let actionRecordLock = NSLock()
    private var actionRecordSet: LeadVaultV2Client?
    lazy var spendUserActions: @Sendable ([String]) throws -> Void = { [client = link.vaultV2] actions in try client.spendUserActions(actions) }
    /// The vault's roster of the teams' workers and verifiers (`send`'s interrupt and send-now ask it): the vault's; a test's.
    var teamRoster: @Sendable (LeadVault) throws -> [LeadVault.RosterEntry] = { try $0.roster() }
    /// What sessions' composers complete (`session.complete`), kept a while.
    let completionIndex = SessionCompletions()
    /// Images web pages are sending in parts (`session.attach`). On `queue`.
    let attachments = SessionAttachments()
    /// The `logs` reads under way (`NodeLogs.readsInFlight` at most). On `queue`.
    var logReads = 0
    /// The `folder.list` listings under way, those past their deadline whose call hasn't returned among them
    /// (`folderListsAtOnce` at most). On `queue`.
    var folderLists = 0
    /// What lists a folder for `folder.list` (`FolderLister.list`; a test's counts, or holds its listing at a gate).
    var folderLister: @Sendable (FolderLister.Ask) -> Result<FolderLister.Listing, FolderLister.Refusal> = { FolderLister.list($0) }
    /// How long a `folder.list` listing may take before its request is answered without it.
    var folderListWait: TimeInterval = 5
    /// What reads the user's other devices for `network.peers` (`Tailnet.networkPeers` over `Tailnet.peers`; a test's fixture).
    var peersReader: @Sendable () -> WireKinds.NetworkPeers.Result = { Tailnet.networkPeers() }
    /// The `network.peers` asks waiting on the one read under way (nil: none runs). On `queue`.
    var peersWaiting: [(WireKinds.NetworkPeers.Result) -> Void]?
    /// What serves the user's other devices, behind its seam (`readers.state`, `readers.close`): the endpoint's adapter
    /// once the durable grant's slice is joined; nil until then (a node without the feature), a test's fake.
    var readers: (any ReadersSource)?
    /// Whether this node has reads from the user's other devices at all (`Readers.gate`: a Mac node, the kill switch).
    var readersGate: Readers.Gate = Readers.gate()
    /// This node's half of node links (`NodeLinkService`); nil while they are off (`NodeLinks.usersNode`): then
    /// `network.peer` is a kind this server doesn't take.
    public var nodeLink: NodeLinkService?
    /// The `network.peer` asks sharing the read that hasn't begun (nil: none waits), and whether one of them asked a
    /// reload. On `queue`.
    var peerPending: (reload: Bool, waiting: [(WireKinds.NetworkPeer.Result) -> Void])?
    /// Where `network.peer`'s reads run, one at a time.
    let peerReads = DispatchQueue(label: "vibeswitcher.network-peer")
    /// The reply each recorded action (and each page's draft) got, by action id, the newest `repliesKept` (a retry is
    /// answered so).
    var replies: [String: NodeWire.Reply] = [:]
    /// Each kept reply's request's arguments, digested (`argsDigest`): a retry is answered from memory only when its own
    /// match.
    private var replyDigests: [String: String] = [:]
    /// What a kept reply gave that a lost reply leaves behind, by action id (`lostWith`): a `web.open`'s link, an
    /// answer's plugin page (its card). Resolved at the first retry from memory.
    private var leftBehind: [String: LeftBehind] = [:]
    enum LeftBehind { case link(String, tailnet: Bool), page(card: String) }
    private var replyOrder: [String] = []
    /// The recorded actions being done now (recorded, their reply not yet given), each with its request's arguments'
    /// digest. On `queue`.
    var doing: [String: String] = [:]
    /// A scratch server's test (`--test-stall=`): true once for each `<root>/test-hold-act` made, and that recorded
    /// action is held for good after its record, before its act, as a server that ends in between leaves it.
    var testHoldsAct: (() -> Bool)?
    /// The same for `<root>/test-hold-reply`: that action is done and its outcome recorded, and its reply held for good,
    /// as a server (or host) that ends just then leaves it.
    var testHoldsReply: (() -> Bool)?
    /// Each request as it is acted on, after the voice, the code and the vault's record (for tests). On `queue`.
    public var acting: (NodeWire.Request) -> Void = { _ in }
    /// How long `session.end` and `shell.end` wait for what they ended to be gone before they reply: `standardEndWait`,
    /// or a scratch server's test's (`ServerArguments.testEndWait`). Set at the start, before any request.
    var endWait: TimeInterval = Requests.standardEndWait
    /// The build's folder (`ServerArguments.nodeRoot`): where `hooks.install` reads the programs it installs; none:
    /// `hooks.install` is refused.
    public var nodeRoot: String?
    /// The project allow-list a lead's start reads first and a terminal's `lead --allow` adds to (`NodeAllowList`): the
    /// user's node on Linux only; nil (every folder allowed here, as the host allows) on the Mac and every scratch node.
    public var allowList: URL?
    /// The home `hooks.install` and `hooks.remove` write in: the server's own (`getpwuid`'s on the node, the scratch home
    /// on a scratch node).
    public var home = VibePaths.home
    /// Whether Codex's sandbox is measured on this system (`Platform.Tools.codexSandboxMeasured`), which decides the
    /// Codex workers `status` and `settings` report (`LeadEngine.codexWorkers`); tests set each answer.
    var codexSandboxMeasured = Platform.Tools.codexSandboxMeasured
    /// Whether this node runs beside the Mac app (`LeadBeside.enabled`): its `hooks.install` and `hooks.remove` refused,
    /// and `status` and `approve` ask for no hooks install (`HooksRequest.besideAppRefusal`). Tests off the Mac's rule set it.
    public var hooksBeside = LeadBeside.enabled
    /// `stats`' collector (`Stats/StatisticsWire.swift`): the node's root, the home's Codex folder; made at the first ask
    /// and kept, so a file unchanged is parsed once.
    lazy var statsCollector = SetupStatsCollector(home: root, codexHome: URL(fileURLWithPath: home).appendingPathComponent(".codex"))
    /// Where `build.switch` finds the builds it switches between, and `status` the install record (the start plan's
    /// S8b): the account's `NodeFolders.defaultPrefix` on the node, `--test-install-root` on a scratch node; none:
    /// `build.switch` is refused and `status` gives no `builds`.
    public var installRoot: String?
    /// How a switch, and `status`'s builds, read the build the host runs (`SwitchRequest.Running`): the host's notes, or
    /// on a checked Mac node the server's verified look (`ServerStart`).
    public var runningBuild: SwitchRequest.Running = .notes
    /// Why a switch is refused now for a change the seal holds under the builds or the unit's folder (`HeldChange`), asked
    /// before the Mac's dialog (`approvalJudgment`); nil: the vault's own answer. Blocking. A test's own.
    var switchHeld: (@Sendable () -> String?)?
    /// The Mac's voice (`VoiceRule.Mode.approval`): the caller checks and Touch ID per state change. Nil elsewhere.
    public var approval: ApprovalVoice?
    /// The Touch ID approvals waiting or asked: one at a time, on a queue of their own (`approvalVoice`). On `queue`.
    var approvalsPending = 0
    /// Whether the link to the host is welcomed, as the Mac's rule asks before a dialog (nil: `link.state`'s; a test's own).
    var approvalLinkWelcomed: (() -> Bool)?
    /// No dialog before this, after one that came to nothing (`approvalCooldown`), and the clock it's judged by.
    var approvalQuietUntil: Date?
    /// A window key's own quiet time after a dialog that came to nothing (`WindowCooldown`).
    let windowCooldown = WindowCooldown()
    /// Whether a window key's claim "my approval key lives in the Secure Enclave" is believed (then one fingerprint is all, and the node's own
    /// Touch ID isn't asked after the signature). False: nothing attests where a key lives, so the node asks its own Touch ID for every act
    /// the window signs, whatever the key says of itself. Only a test, or a later attestation, sets it.
    var enclaveAttested = false
    let windowApprovals = WindowApprovals()
    /// A folder holding git's copy of a commit this node hasn't installed, to read its tree before an update is asked (`windowContent`); none
    /// by default: an update with no copy to read is not described, so nothing is asked.
    var contentRepository: @Sendable (String) -> String? = { _ in nil }
    /// Root's list of an installed build's files (`BuildFiles`), a seam for tests.
    var buildFileList: @Sendable (String) -> BuildFiles.Read = { BuildFiles.read(commit: $0) }
    var approvalNow: () -> Date = Date.init
    let approvals = DispatchQueue(label: "vibenode.requests.approvals", qos: .userInitiated)
    /// The health digest (`NodeHealth`): the server's own watchdog, slow refreshes and last errors.
    public var health: NodeHealth?
    /// Check for Updates (`UpdateWatch`): the user's node's only. Its notice is `status`'s, its last answer `update`.
    public var updates: UpdateWatch?
    /// The pending switch (`PendingSwitches`): approved once by `build.pending`, kept in the node's root, told to every
    /// lead. Made at the start, its file read then.
    public private(set) var pendingSwitches: PendingSwitches!
    /// Root's list of a build's files (`BuildFiles`), by commit: the installed one; a test's scratch list.
    public var buildFiles: @Sendable (String) -> BuildFiles.Read = { BuildFiles.read(commit: $0) }
    /// The batches `approve.list` kept for `approve` (`ApproveRequest.swift`). On `queue`.
    var approveBatches: [ApproveBatch] = []
    /// The waits a `build.switch` runs on (a test's shorter ones).
    public var switchTiming = SwitchRequest.Timing()
    /// What runs `update`'s install (`UpdateInstall.Installer`): the user's node's own build's install-node in a scope of
    /// its manager, set at the server's start (`ServerStart`); a test's fake. Nil: `update` installs nothing (it is
    /// refused). Never a request's.
    public var updateInstaller: UpdateInstall.Installer?
    /// The web's gate and tokens (the live plan's I1, `NodeLive`): what `web.open` and `web.revoke` act on; none:
    /// both are refused.
    public var web: WebAccess?
    /// The page on the user's tailnet (`NodeLive`'s, the user's node only): what `web.open` with `tailnet` acts on, and
    /// `web.revoke` too; none: `web.open` with `tailnet` is refused.
    public var tailnet: TailnetWeb?
    /// Acting from the page (`ActingPages`, set by `NodeLive`): what `set web_acts` keeps; none: refused.
    public var actingPages: ActingPages?
    /// The confirmation an acting page's request passes at the level `trust` (`PageVoice`): none.
    public var pageVoice: PageVoice = NoPageVoice()
    /// The confirmation at the level `confirm`: a passkey per request (`PasskeyVoice`, set at init).
    public lazy var confirmVoice: PageVoice = PasskeyVoice(requests: self)
    /// The loopback screen's pairings (`NodeLive`): whether a pairing's connection is open, and its confirmation.
    public var pairings: PairingSeat?
    /// Typing from the page, phase 1 (`NodeLive`'s switch, in this process's memory): what `web.typing.on` and `.off`
    /// set; none: both are refused.
    public var pageTyping: PageTyping?
    /// The page mark of each action an acting page asked, while it is done (`approve`'s items are recorded with it). On
    /// `queue`.
    var pageMarks: [String: String] = [:]
    /// `lead --init`'s first commits approved at the Mac, by action id: the plan's digest the dialog named
    /// (`approvalJudgment`), taken by that action's act and by nothing else (`leadWithFirstCommit`). On `queue`.
    var approvedFirstCommits: [String: String] = [:]
    /// `journal.ack`s approved at the Mac, by action id: the restart its dialog named (`approvalJudgment`), taken by that
    /// action's act and by nothing else (`JournalAckRequest`'s `approvedAck`). On `queue`.
    var approvedAcks: [String: JournalAck.Approved] = [:]
    /// The level `confirm`'s challenges issued for acts, by challenge (base64url), and its registrations asked, by id;
    /// the line each act's passkey approved, by action, while it is done. On `queue`.
    var passkeyChallenges: [String: PasskeyChallenge] = [:]
    var passkeyRegistrations: [String: PasskeyRegistration] = [:]
    var approvedLines: [String: String] = [:]
    /// The line each page act's passkey approved, by action, once recorded (at most `repliesKept`): a repeat of that act
    /// (its reply lost, sent again after a reconnect) is answered with it too, so the page says what was recorded (the
    /// browser check's flake on CI, 2026-11-25: the repeat's kept reply carried none). On `queue`.
    var recordedLines: [String: String] = [:]
    var recordedOrder: [String] = []
    /// The challenges used already (a second use is said so: `passkey`, not `assertion-needed`). On `queue`.
    var usedChallenges: Set<String> = []
    /// Each action an acting page made: that page's token (its digest), and its kind and arguments as the page sent
    /// them (their digest): only that page's very same request is a repeat of it. Newest last, `actionPagesKept`. On
    /// `queue`.
    var actionPages: [(action: String, token: String, kind: String, args: String)] = []
    static let actionPagesKept = 512
    /// `status`'s `web`: the listener's state (`NodeLive.webValue`); none: off.
    public var webValue: (() -> NodeWire.Value)?
    /// The `seq` a live stream is at, by collection (`LiveHub.seq(of:)`, set by `NodeLive`): a draft's `applied`. On
    /// `queue`.
    public var liveSeq: ((String) -> Int)?
    /// Each lead's board value by project (`LiveBoards`, set by `NodeLive`): `board`'s answer. On `queue`.
    public var boards: (() -> [String: NodeWire.Value])?
    /// A scratch server's `--test-web-pair`: `web.open` is taken from any process of the uid, its voice and typed code
    /// not asked (the sandbox's and the tests' scratch form). Never on the user's node (`ServerArguments` refuses it).
    public var openWebForAnyone = false
    /// The repository a request's folder is in (`repository(_:)`, git: never on `queue`); a test's instead.
    var repositoryOf: @Sendable (String) -> String = { Requests.repository($0) }

    public init(link: HostLink, sessions: NodeSessions?, rule: VoiceRule, root: URL, hostSocket: String, commit: String,
                hostPID: pid_t = getppid(), note: @escaping (String) -> Void = { _ in }, privately: ((String) -> Void)? = nil) {
        queue = link.queue
        queue.setSpecific(key: Self.onQueue, value: true)
        self.link = link
        self.sessions = sessions
        self.rule = rule
        self.root = root
        self.hostSocket = hostSocket
        self.commit = commit
        self.hostPID = hostPID
        self.note = note
        self.privateNote = privately ?? note
        pendingSwitches = PendingSwitches(file: Self.pendingFile(root: root), tell: { [weak self] text in self?.engine?.tellEveryLead(text) },
                                          vouch: { [weak self] pending in
                                              guard let self else { return PendingSwitches.Vouch.none }
                                              return self.pendingVouch(pending)
                                          },
                                          ended: { [weak self] pending in self?.recordPendingEnd(pending, as: pending.phase.rawValue, tries: 60) })
        settlePendingSwitch(tries: 60)
        // Its worst case kept what it was (1 s for the host's answer through the server child's connector, then 15 s):
        // `stop` has ended the sessions already, and its command line waits `stopWait` and 30 s in all.
        shutdown = { [hostSocket] in
            try? HostCall.request(.shutdown, socket: hostSocket, appKey: nil, timeout: 15, connectorWait: HostCall.connectPatience)
        }
    }

    /// The live sessions now, for the voice rule. On `queue`.
    public var live: LiveSessions { LiveSessions(link.sessions, host: hostPID, server: serverPID) }

    /// A line about a request of `kind`: an errand kind's to the log alone (`privateNote`), classified by the request it
    /// is about, never by its words (a project named `errands-app` is any other project).
    func say(about kind: String, _ line: String) {
        (Self.errandKinds.contains(kind) || Self.showKinds.contains(kind) ? privateNote : note)(line)
    }

    /// A refusal of a request from `pid`, in the log: at most `refusalsPerWindow` lines a sender in each
    /// `refusalWindow`, the rest counted and said in one line when the next window opens (a peer pipelining refused
    /// requests would otherwise write a line for each: the review of the runtime hardening). On `queue`.
    func refusalNote(_ pid: pid_t, kind: String, _ line: String) {
        let now = MacTime.real.awake()
        var entry = refusals[pid] ?? (since: now, said: 0, held: 0)
        if now - entry.since >= Self.refusalWindow {
            if entry.held > 0 { note("\(entry.held) more refusals from pid \(pid) weren't logged") }
            entry = (now, 0, 0)
        }
        if entry.said < Self.refusalsPerWindow {
            entry.said += 1
            say(about: kind, line + (entry.said == Self.refusalsPerWindow ? " (more from pid \(pid) in the next \(Int(Self.refusalWindow)) s are counted, not logged)" : ""))
        } else {
            entry.held += 1
        }
        refusals[pid] = entry
        if refusals.count > 256 { refusals = refusals.filter { now - $0.value.since < Self.refusalWindow } }
    }

    /// How many stuck ends in a row of the server (`HostNotes.serverStuckInARow`) `status` says.
    static let stuckNoticeAfter = 3

    static let refusalsPerWindow = 5
    static let refusalWindow: TimeInterval = 10
    private var refusals: [pid_t: (since: TimeInterval, said: Int, held: Int)] = [:]

    /// Whether the process `facts` reads may be the user's voice, as a connection's accept judges it (the slots only it
    /// takes, `NodeServer.reservedForUser`): the voice rule's verdict; under the Mac's rule (asked per request) a process
    /// that isn't a session's. Never a judgment of a request: each is judged again as it comes. On `queue`.
    ///
    /// Under the Mac's rule only what a session's process can't change counts (its environment's marker is its own to
    /// set): its user, an ancestry read whole with no live session's program, the host or the server in it, no branch
    /// code runner above it, and a terminal that isn't a live session's (`Voice.judge`'s own checks of these).
    func mayBeUsersVoice(_ facts: PeerFacts) -> Bool {
        guard rule.mode == .approval else {
            if case .user = Voice.judge(facts, live: live, rule: rule) { return true }
            return false
        }
        let live = self.live
        guard facts.uid == rule.uid, let ancestry = facts.ancestry, facts.underRunner == false else { return false }
        guard !ancestry.contains(where: { $0.pid == live.host || $0.pid == live.server || live.programs.contains($0.pid) }) else { return false }
        switch facts.terminal {
        case .unreadable: return false
        case .named(let name): return !live.terminals.contains(name)
        case .none: return true
        }
    }

    /// The share a connection from `facts` counts toward (`NodeServer`'s caps), by what the process can't
    /// change: the live session its ancestry runs under; else, under the systemd rule, its cgroup (a scope: a
    /// terminal's, an app's, the host's service); else its pid alone. A process that forks for more connections stays
    /// in its session's or cgroup's share. On `queue`.
    func share(_ facts: PeerFacts) -> String {
        let live = self.live
        if let program = facts.ancestry?.first(where: { live.programs.contains($0.pid) }) { return "session \(program.pid)" }
        if rule.mode == .systemd, let lines = facts.cgroup, let last = lines.last, !last.isEmpty { return "cgroup \(last)" }
        return "pid \(facts.pid)"
    }

    /// The hello a new connection from `peer` gets. On `queue`.
    public func hello(peer: PeerFacts?, token: Platform.PeerToken? = nil) -> NodeWire.Hello {
        // Under the Mac's rule a read's voice (no dialog: `status` changes nothing) says whether the peer passes the
        // caller checks.
        let voice = peer.map { facts in
            rule.mode == .approval
                ? (approval?.judge(kind: "status", card: nil, peer: token, facts: facts, live: live, uid: rule.uid) ?? .notUser(Self.approvalUnset))
                : Voice.judge(facts, live: live, rule: rule)
        } ?? .notUser("its process can't be read")
        let why: String? = { if case .notUser(let why) = voice { return why } else { return nil } }()
        return NodeWire.Hello(node: NodeIds.node, epoch: epoch,
                              server: .init(commit: commit, startedAt: NodeWire.dateText(startedAt), pid: serverPID),
                              host: .init(startedAt: link.hostStartedAt.map(NodeWire.dateText), notes: notes.map { Self.value($0.notes, at: $0.at) },
                                          pid: link.hostPID),
                              kinds: NodeWire.taken, peer: .init(voice: voice == .user ? "user" : "other", why: why),
                              rule: rule.mode.rawValue, plugins: engine?.plugins.onValue)
    }

    /// The hello a web connection gets once its `auth` was admitted (the live wire contract's §2): the Unix socket's,
    /// with the kinds its rights may send (an acting page's: the user's kinds a page may send too), its peer, `auth`, and
    /// the build of the files served.
    /// On `queue`.
    public func webHello(_ admission: WebAdmission, assets: String) -> NodeWire.Hello {
        var hello = hello(peer: nil)
        hello.kinds = admission.reader ? Principal.serveReader.kinds : WebAccess.kinds(for: admission.rights)
        hello.peer = .init(voice: "other", why: admission.reader ? ServeGate.readerWhy : admission.rights.contains(.act) ? WebAccess.actingWhy
                                                : admission.rights.contains(.watch) ? WebAccess.watchingWhy : WebAccess.peerWhy)
        hello.auth = admission.auth
        hello.assets = assets
        return hello
    }

    /// Asks the host's notes (`HostLink.notes`) and keeps them; `done` once they came, or didn't. Each housekeeping
    /// asks, and `status` asks too. On `queue`.
    public func refreshNotes(_ done: @escaping () -> Void = {}) {
        link.notes { [weak self] notes in
            guard let self else { return done() }
            self.queue.async {
                if let notes { self.notes = (notes, Date()) }
                self.refreshBuilds { self.refreshHooks(done) }
            }
        }
    }

    /// `status`'s `builds` as last read (`refreshBuilds`), for the build that ran then: the install root's folders and its
    /// `installs` file are read off `queue` (the architecture review's row 19), never by `statusValue`, which every
    /// change of the node's stream calls. On `queue`.
    var builds: NodeWire.Value?
    private let buildsReads = DispatchQueue(label: "vibenode.status-builds", qos: .utility)
    /// The hooks as `vibeswitcher approve` would find them, as last read (`refreshHooks`): `status`'s notice.
    let hooksLook = HooksLook()

    /// The install root read again on a queue of its own, `builds` set on `queue`, then `done` there. At each
    /// `refreshNotes` (each `status`, and each housekeeping). Nothing without an install root.
    func refreshBuilds(_ done: @escaping () -> Void = {}) {
        guard let installRoot else { return done() }
        let (noted, look) = (notes?.notes.build, runningBuild)
        buildsReads.async { [weak self] in
            // The running build: the host's notes, or a checked Mac node's verified look (unverifiable: none, no rollback).
            let value: NodeWire.Value
            switch look {
            case .notes: value = SwitchRequest.buildsValue(installRoot: installRoot, running: noted)
            case .verified(let check): value = SwitchRequest.buildsValue(installRoot: installRoot, running: try? check().get(), verified: true)
            }
            guard let self else { return }
            self.queue.async {
                self.builds = value
                done()
            }
        }
    }

    /// The kinds recorded in the vault before they are acted on (EN-D11): every state-changing user's-voice request
    /// (`KindSpec`'s `recorded`).
    public static let recorded: Set<String> = Set(KindSpec.all.filter { $0.recorded != nil }.map(\.name))
    /// The kinds on a card: the card's code (EN-D5), typed by the user, is checked here.
    public static let carded: Set<String> = Set(KindSpec.all.filter { $0.recorded?.carded == true }.map(\.name))
    /// How many replies to recorded actions are kept, so a repeated action (a retry) gets the reply it got.
    static let repliesKept = 200

    /// Answers `request` from the process `facts` reads (whose kind this server takes: `NodeServer` answers the
    /// rest), through `reply`, once. On `queue`.
    ///
    /// A user's-voice request passes the voice, then (one on a card) its card's code, then, when it changes state, is
    /// recorded in the host's vault with its action id and digest (`LeadVaultV2Client.recordUserAction`) before it is
    /// acted on: one the vault doesn't take is refused, and an action the vault holds already (a retry) is answered as
    /// it was, not done again.
    /// Set on `queue`: whether an answer is given on it (`handle`).
    static let onQueue = DispatchSpecificKey<Bool>()
    private let offQueueLock = NSLock()
    nonisolated(unsafe) private var offQueue: Set<String> = []

    /// The kinds of the requests answered off `queue` so far (each noted once). Empty: every answer came on it.
    public var offQueueReplies: Set<String> { offQueueLock.withLock { offQueue } }

    private func noteOffQueue(_ kind: String) {
        let first = offQueueLock.withLock { offQueue.insert(kind).inserted }
        if first { say(about: kind, "internal: \(kind) answered off the requests' queue") }
    }

    public func handle(_ request: NodeWire.Request, from facts: PeerFacts, token: Platform.PeerToken? = nil,
                       reply given: @escaping (NodeWire.Reply) -> Void) {
        // Each answer comes on `queue` (the server writes it from there); one given elsewhere is noted by its kind
        // (`offQueueReplies`), which the tests' worlds expect empty (`settings` answered from its reading queue until
        // 2026-11-22, and the server crashed on the race).
        let reply = { [weak self] (answer: NodeWire.Reply) in
            if DispatchQueue.getSpecific(key: Self.onQueue) != true { self?.noteOffQueue(request.kind) }
            given(answer)
        }
        let route = Principal.process(facts).route(request.kind)
        if route == .toolPost {
            return request.kind == NodeReplyPost.kind ? replyPost(request, from: facts, reply: reply) : questionPost(request, from: facts, reply: reply)
        }
        // A draft comes from a web page (`NodeLive` hands those to `draft` itself): from here it is no one's to leave.
        if case .refused(let code, let why) = route {
            refusalNote(facts.pid, kind: request.kind, "refused \(request.kind) from pid \(facts.pid): a draft comes from a web page")
            return reply(.init(re: request.id, error: .init(code, why)))
        }
        // A scratch server's form (--test-web-pair, refused on the user's node): a test pairs its page, and confirms it
        // (`web.pairing`, `web.confirm`) and registers its passkey (`web.passkey`, `web.passkey.add`), from its own
        // socket, as it opens the web.
        if ["web.open", "web.pairing", "web.confirm", "web.passkey", "web.passkey.add"].contains(request.kind), openWebForAnyone, request.args?["tailnet"] == nil {
            note("web.open from pid \(facts.pid), in a scratch server's form (--test-web-pair): no voice asked")
            return act(request, from: facts, reply: reply)
        }
        // The user's voice (a private record's read on the socket among them; a page's comes through
        // `webRead(_:reply:)`), and, as always, a kind this server doesn't know (`act` refuses it once judged).
        if route == .usersVoice || (route == .unknown && KindSpec.spec(request.kind) == nil) {
            // The Mac's rule: the caller checks, then Touch ID for a state change, off `queue` (`approvalVoice`).
            if rule.mode == .approval { return approvalVoice(request, from: facts, token: token, reply: reply) }
            if case .notUser(let why) = Voice.judge(facts, live: live, rule: rule) {
                refusalNote(facts.pid, kind: request.kind, "refused \(request.kind) from pid \(facts.pid): not the user's voice: \(why)")
                return reply(.init(re: request.id, error: .init(.voice, "not the user's voice: \(why)")))
            }
            if let why = Voice.handsRefusal(facts, kind: request.kind, rule: rule) {
                refusalNote(facts.pid, kind: request.kind, "refused \(request.kind) from pid \(facts.pid): \(why)")
                return reply(.init(re: request.id, error: .init(.voice, why)))
            }
            return voiced(request, from: facts, reply: reply)
        }
        act(request, from: facts, token: token, reply: reply)
    }

    /// A user's-voice request whose voice passed: its action id, the card's code, the vault's record, then the act. On
    /// `queue`.
    /// `via`: made from an acting page (`pageVoiced`): which, for its record.
    func voiced(_ request: NodeWire.Request, from facts: PeerFacts, via: String? = nil, reply given: @escaping (NodeWire.Reply) -> Void) {
        // Checked here too: `approve` calls this for each of its batch's items, which `handle` doesn't see.
        let reply = { [weak self] (answer: NodeWire.Reply) in
            if DispatchQueue.getSpecific(key: Self.onQueue) != true { self?.noteOffQueue(request.kind) }
            given(answer)
        }
        // Typing from the page turned off: the voice alone, before every other gate (a stopping node, a host link that
        // isn't welcomed): an off is never refused for those, and it reads no argument.
        if request.kind == "web.typing.off" { return act(request, from: facts, reply: reply) }
        let records = Self.recorded.contains(request.kind)
        guard !records || request.action.map({ UUID(uuidString: $0) != nil }) == true else {
            return reply(.init(re: request.id, error: .init(.badArgs, "\(request.kind) needs an action id (a UUID)")))
        }
        if let refusal = RequestArguments.refusal(request) ?? RequestArguments.formRefusal(request) { return reply(refusal) }
        // An action this server answered already, or is doing now: answered so at once, before its card's code, its batch
        // and the vault's record are asked again (a command line asking again after a lost reply, `NodeClient.send`, polls
        // while it is done: no record call a poll, and `approve`'s batch, taken by the first, isn't "gone"). Never an errand
        // act: nothing of one is told before the gate, the hold and its record's caller are judged (`errandRetry`).
        if records, !Self.errandActs.contains(request.kind), let action = request.action?.lowercased(), let known = kept(request, action: action) {
            return reply(known)
        }
        guard !stopping else { return reply(.init(re: request.id, error: .init(.stopping, "the node is stopping"))) }
        // Before the host's welcome (and while the link reconnects) its session list isn't known: a state change
        // judged on it could be wrong (a `stop` would find nothing live). The command line asks again.
        guard link.state == .connected else {
            return reply(.init(re: request.id, error: .init(.notYet, "the server's link to its host isn't welcomed yet: retry")))
        }
        if Self.carded.contains(request.kind), let refusal = cardRefusal(request) { return reply(refusal) }
        // An errand card's act: its own check, resolving in `ErrandCards` (never `cardRefusal`, never `CardStore`).
        if Self.errandActs.contains(request.kind), let refusal = errandRefusal(request) { return reply(refusal) }
        // A retry of an approve already done (its action's reply kept) is answered as before, below; any other is checked first.
        if request.kind == "approve", request.action.map({ replies[$0.lowercased()] == nil }) ?? true, let refusal = approveRefusal(request) {
            return reply(refusal)
        }
        if records, let action = request.action?.lowercased() {
            return record(request, action: action, from: facts, via: via) { [weak self] recorded in
                guard let self else { return }
                switch recorded {
                case .failure(let why):
                    self.say(about: request.kind, "refused \(request.kind) (action \(action)): not recorded in the vault: \(why)")
                    reply(.init(re: request.id, error: .init(.internal, "not recorded in the host's vault, so not done: \(ConfigSeal.inert(why.description, limit: .max))")))
                case .success(false):
                    self.retry(request, action: action, from: facts, via: via, reply: reply)
                case .success(true):
                    if self.testHoldsAct?() == true {
                        return self.say(about: request.kind, "a scratch node's test: \(request.kind) (action \(action)) recorded, and held for good before its act")
                    }
                    if let via { self.pageMarks[action] = via }
                    self.perform(request, action: action, from: facts) { [weak self] answer in
                        self?.pageMarks[action] = nil
                        reply(answer)
                    }
                }
            }
        }
        act(request, from: facts, reply: reply)
    }

    /// What `request` does, once it passed.
    private func act(_ request: NodeWire.Request, from facts: PeerFacts, token: Platform.PeerToken? = nil, reply: @escaping (NodeWire.Reply) -> Void) {
        acting(request)
        switch request.kind {
        // The errands' own kinds (`ErrandRequests.swift`), never the lead's cards' handlers.
        case "errand.file", "errand.status", "errand.cancel", "errand.cards", "errand.answer", "errand.decline", "errand.mute":
            errandAct(request, from: facts, reply: reply)
        // The shows' own kinds (`ShowRequests.swift`).
        case "show.file", "show.list": showAct(request, reply: reply)
        case "status": status(request, reply: reply)
        case "start": start(request, reply: reply)
        case "stop": stop(request, reply: reply)
        case "lead": lead(request, reply: reply)
        case "lead.end": endLead(request, reply: reply)
        case "project.new": newProject(request, reply: reply)
        case "questions": questions(request, reply: reply)
        case "board": board(request, reply: reply)
        case "settings": settings(request, reply: reply)
        case "recent": recent(request, reply: reply)
        case "brief": brief(request, reply: reply)
        case "logs": logs(request, reply: reply)
        case "update.check": updateCheck(request, reply: reply)
        case "approve.list": approveList(request, reply: reply)
        case "web.pairing": webPairing(request, reply: reply)
        case "web.confirm": webConfirm(request, reply: reply)
        case "web.passkey": webPasskey(request, reply: reply)
        case "web.passkey.add": webPasskeyAdd(request, reply: reply)
        case "window.pair": windowPair(request, reply: reply)
        case "approval.pending": approvalPending(request, reply: reply)
        case "approval.give": approvalGive(request, from: facts, token: token, reply: reply)
        case "web.passkey.forget": webPasskeyForget(request, reply: reply)
        case "web.typing.on", "web.typing.off": webTyping(request, reply: reply)
        case "approve": approve(request, from: facts, reply: reply)
        case "plugin.list": pluginList(request, page: facts.pid == NodeLive.webPeer.pid, reply: reply)
        case "plugin.on", "plugin.off": pluginSet(request, reply: reply)
        case "plugin.inspect": pluginInspect(request, reply: reply)
        case "plugin.add": pluginAdd(request, reply: reply)
        case "plugin.remove": pluginRemove(request, reply: reply)
        case "plugin.file": pluginFile(request, from: facts, reply: reply)
        case "session.ports": sessionPorts(request, reply: reply)
        case "network.peers": networkPeers(request, reply: reply)
        case "readers.state": readersState(request, reply: reply)
        case "readers.close": readersClose(request, reply: reply)
        case "network.peer": networkPeer(request, reply: reply)
        case "set": set(request, reply: reply)
        case "answer": answer(request, reply: reply)
        case "answer.replace": answerReplace(request, reply: reply)
        case "tell.retract": tellRetract(request, reply: reply)
        case "hold": hold(request, reply: reply)
        case "tell": tell(request, reply: reply)
        case "push", "push.decline": push(request, reply: reply)
        case "send": send(request, reply: reply)
        case "session.new": newSession(request, reply: reply)
        case "session.end": endSession(request, reply: reply)
        case "session.reply": replySession(request, reply: reply)
        case "session.presets": presets(request, terminal: facts.pid != NodeLive.webPeer.pid && facts.uid != nil, reply: reply)
        case "session.complete": complete(request, reply: reply)
        case "stats": stats(request, reply: reply)
        case "board.task": boardTask(request, reply: reply)
        case "board.image": boardImage(request, reply: reply)
        case "session.reopen": reopenSessions(request, reply: reply)
        case "mail": mail(request, reply: reply)
        case "prompt-audit": promptAudit(request, reply: reply)
        case "session.rename": renameSession(request, reply: reply)
        case "session.pause": pauseSession(request, reply: reply)
        case "session.resume": resumeSession(request, reply: reply)
        case "shells": shells(request, reply: reply)
        case "folder.list": folderList(request, page: facts.pid == NodeLive.webPeer.pid, reply: reply)
        case "session.close-shells": closeShells(request, reply: reply)
        case "presets.edit": editPreset(request, reply: reply)
        case "seen": seen(request, reply: reply)
        case "config.held": configHeld(request, terminal: Self.isTerminal(facts), reply: reply)
        case "config.accept": configAccept(request, reply: reply)
        case "base.show": baseShow(request, reply: reply)
        case "base.accept", "base.keep": baseAnswer(request, reply: reply)
        case "hooks.install", "hooks.remove": hooks(request, reply: reply)
        case "build.switch": buildSwitch(request, reply: reply)
        case "build.seal": buildSeal(request, reply: reply)
        case "build.pending": buildPending(request, from: facts.pid, reply: reply)
        case "build.installed": buildInstalled(request, reply: reply)
        case "update": update(request, reply: reply)
        case "journal.ack": journalAck(request, reply: reply)
        case "claude.autoupdate": claudeAutoUpdate(request, reply: reply)
        case "web.open", "web.revoke":
            if request.kind == "web.open", request.args?["tailnet"]?.bool == true { return webOpenTailnet(request, reply: reply) }
            guard let web else { return reply(.init(re: request.id, error: .init(.refused, "this server has no web listener"))) }
            if request.kind == "web.open" { webOpen(request, web: web, reply: reply) } else { webRevoke(request, web: web, reply: reply) }
        default: reply(.init(re: request.id, error: .init(.unknownKind, "this server doesn't take \(request.kind)")))
        }
    }

    /// The act of a recorded action (its record made first), then its outcome written on that record, through the host
    /// as the record was (`finishUserAction`), before the answer goes: an answer someone saw is in the record. A host
    /// that doesn't take the outcome (one before it) leaves the record begun, noted. On `queue`.
    func perform(_ request: NodeWire.Request, action: String, from facts: PeerFacts, reply: @escaping (NodeWire.Reply) -> Void) {
        doing[action] = Self.argsDigest(request)
        act(request, from: facts) { [weak self] answer in
            guard let self else { return reply(answer) }
            // An act on a card (an answer, an accept, a batch of them): the open cards' file written first (`flushCards`).
            let flush: (@escaping () -> Void) -> Void = { [weak self] next in
                guard let engine = self?.engine, Self.carded.contains(request.kind) || request.kind == "approve" else { return next() }
                engine.queue.async { engine.flushCards(then: next) }
            }
            flush { self.queue.async {
                // An errand act's reply is never kept for a retry: the errands' committed state answers that (`errandRetry`).
                if !Self.errandActs.contains(request.kind) { self.keep(answer, for: action, request: request) }
                let (client, kind, outcome) = (self.actionRecord, request.kind, Self.outcome(of: answer, kind: request.kind))
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let written = Result { try client.finishUserAction(action, kind: kind, outcome: outcome) }
                    self?.queue.async {
                        if case .failure(let why) = written { self?.say(about: kind, "\(kind) (action \(action)): its outcome isn't in the vault's record: \(why)") }
                        self?.doing[action] = nil
                        if self?.testHoldsReply?() == true {
                            self?.say(about: kind, "a scratch node's test: \(kind) (action \(action)) done and its outcome recorded, its reply held for good")
                            return
                        }
                        reply(answer)
                    }
                }
            } }
        }
    }

    /// What the record keeps of `answer`: failed with why; done with its result, without what is secret
    /// (`withoutSecret`), when `kind`'s rule keeps it (`retryRules`), else done and no more.
    static func outcome(of answer: NodeWire.Reply, kind: String) -> LeadVaultV2.UserAction.Outcome {
        guard answer.ok else { return .init(done: false, note: answer.error?.message ?? "no reason given", code: answer.error?.code) }
        guard retryRules[kind]?.keepsResult == true else { return .init(done: true, note: nil) }
        return .init(done: true, note: withoutSecret(answer.result).map { String(decoding: NodeWire.line($0).dropLast(), as: UTF8.self) })
    }

    /// A result as a repeat is given it: a plugin page's address (an answer whose reply is `once`) replaced by where it
    /// went. Every other result a kind keeps holds no secret.
    static func withoutSecret(_ result: NodeWire.Value?) -> NodeWire.Value? {
        guard case .object(var fields)? = result, fields["once"]?.bool == true else { return result }
        fields["say"] = .array([.string(pageWent)])
        return .object(fields)
    }

    static let pageWent = "Its page's address went to the terminal that answered first: it works once, and isn't given again."

    /// The result a repeat of a done action is given when its own isn't kept (web.open's link; one too long for the
    /// record): a success, `repeat` set, with what to say (the command line prints it and exits 0, `NodeClient.change`).
    static func repeatResult(_ lines: [String]) -> NodeWire.Value {
        .object(["repeat": .bool(true), "say": .array(lines.map(NodeWire.Value.string))])
    }

    /// What a retry of a recorded kind may be given and done, stated for every recorded kind (RequestKindsLint holds its
    /// keys to `recorded`; a kind with none keeps no result and isn't done again).
    struct RetryRule: Equatable, Sendable {
        /// Its result holds no secret, so the vault's record keeps it and a retry is given it (a success either way: a
        /// repeat of a done action is ok). Every kind but web.open: its result is its link, a pairing code, so it isn't
        /// kept (a retry is told it was done, and gets no link). A plugin page's address in an answer's result is replaced
        /// by where it went (`withoutSecret`); a setting's value, a card's text, a batch's items are the user's own, given
        /// back only to the same action id with the same arguments.
        var keepsResult: Bool
        /// A second act leaves things as one does (it sets a state or ends what it names), so a retry of one begun with
        /// no outcome (its server ended in between) does it again, when nothing later was recorded on the same subject.
        /// Not so (it types or sends text, starts a session or a lead, answers or runs what a card asks, pushes, switches
        /// the build, opens a link, stops the node): told it began and its outcome isn't known (`unknownCheck`). An errand
        /// act's retry isn't decided by this rule at all (`errandRetry`: the errands' committed state answers it).
        /// A card's kind is never done again: its card is in the server's memory alone, so after a restart its id is
        /// refused (`cardRefusal`) before the record is asked.
        var rerun: Bool
    }

    static let retryRules: [String: RetryRule] = Dictionary(uniqueKeysWithValues: KindSpec.all.compactMap { spec in
        spec.recorded.map { (spec.name, RetryRule(keepsResult: $0.keepsResult, rerun: $0.rerun)) }
    })

    /// The kinds a retry begun with no outcome does again (`RetryRule.rerun`).
    public static var rerunnable: Set<String> { Set(retryRules.filter(\.value.rerun).keys) }
    /// How old a begun record may be for its retry to do it again: later, something else may have set it since.
    static let rerunWithin: TimeInterval = 15 * 60

    /// A retry of `action`, recorded already. Answered from what this server kept when it can (its reply; or that it is
    /// being done now); else from the vault's record (the architecture review's row 10), and only when asked with the
    /// arguments it was recorded with (else nothing of it): done, its recorded result when its kind keeps one
    /// (`RetryRule.keepsResult`), else that it was done; failed, why, and whether a new attempt can do it; begun with no
    /// outcome (the server ended in between), done again when its kind's rule says so and nothing recorded since names
    /// the same subject, else that it began and its outcome isn't known, with what to look at. A record the host can't
    /// give (one before outcomes) is told the outcome isn't known. Never "done" unless it was. On `queue`.
    /// `via`: the page this retry came from (nil: a terminal's). Done again, it is the page's when either this retry or
    /// the record's first run was (`pageMarks`: a page's `set` lowers only, on every run).
    func retry(_ request: NodeWire.Request, action: String, from facts: PeerFacts, via: String? = nil, reply: @escaping (NodeWire.Reply) -> Void) {
        if Self.errandActs.contains(request.kind) { return errandRetry(request, action: action, from: facts, via: via, reply: reply) }
        if let known = kept(request, action: action) { return reply(known) }
        let (client, kind) = (actionRecord, request.kind)
        let digest = LeadVaultV2.digest(String(decoding: NodeWire.line(request.args ?? [:]), as: UTF8.self))
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let record = Result { try client.userAction(action, kind: kind) }
            // Begun with no outcome: what was recorded since, which a second act would undo.
            let since = (try? record.get()).flatMap { $0?.outcome == nil ? $0?.at : nil }.flatMap { try? client.userActions(since: $0) }
            guard let self else { return }
            self.queue.async {
                // Asked again meanwhile, and done, or under way, since.
                if let known = self.kept(request, action: action) { return reply(known) }
                switch record {
                case .failure(let why):
                    self.say(about: kind, "\(kind) (action \(action)) was recorded already; its record can't be read (\(why)): its outcome isn't known")
                    reply(.init(re: request.id, error: .init(.refused, Self.outcomeUnknown(action: action))))
                case .success(nil):
                    reply(.init(re: request.id, error: .init(.refused, Self.outcomeUnknown(action: action))))
                case .success(let recorded?):
                    let began = Date(timeIntervalSince1970: recorded.at)
                    guard recorded.digest == digest else {
                        self.say(about: kind, "\(kind) (action \(action)) asked again with other arguments than its record's: nothing given")
                        return reply(.init(re: request.id, error: .init(.refused, Self.otherArguments(action: action))))
                    }
                    if let outcome = recorded.outcome {
                        self.say(about: kind, "\(kind) (action \(action)) was recorded already: answered from its record (\(outcome.done ? "done" : "failed")), not done again")
                        return reply(Self.answer(request, action: action, outcome: outcome))
                    }
                    // Done again only when what was recorded since can be read and changes nothing of the same subject.
                    if Self.retryRules[kind]?.rerun == true, Date().timeIntervalSince(began) <= Self.rerunWithin, let since {
                        if Self.changedSince(recorded, by: since) {
                            self.say(about: kind, "\(kind) (action \(action)) began at \(Self.shown(began)) with no outcome recorded; a later action changed the same thing: not done again")
                            return reply(.init(re: request.id, error: .init(.refused, Self.changedLater(action: action, kind: kind, at: began))))
                        }
                        self.say(about: kind, "\(kind) (action \(action)) began at \(Self.shown(began)) with no outcome recorded: done again, as a second act leaves it as one does")
                        // A page's act done again is the page's still: its mark from this retry, or kept in its record.
                        guard let mark = via ?? recorded.via else { return self.perform(request, action: action, from: facts, reply: reply) }
                        self.pageMarks[action] = mark
                        return self.perform(request, action: action, from: facts) { [weak self] answer in
                            self?.pageMarks[action] = nil
                            reply(answer)
                        }
                    }
                    self.say(about: kind, "\(kind) (action \(action)) began at \(Self.shown(began)) with no outcome recorded: not done again")
                    reply(.init(re: request.id, error: .init(.refused, Self.begunUnknown(action: action, kind: kind, at: began))))
                }
            }
        }
    }

    /// Whether an action recorded after `recorded` (among `since`) names the same subject (one with none: any other
    /// with none, the node's own), so that doing `recorded` again would undo it.
    static func changedSince(_ recorded: LeadVaultV2.UserAction, by since: [LeadVaultV2.UserAction]) -> Bool {
        since.contains { $0.action != recorded.action && $0.at >= recorded.at && $0.subject == recorded.subject }
    }

    /// What a retry whose arguments aren't its record's is told: nothing of the record.
    static func otherArguments(action: String) -> String {
        "action \(action) was recorded with other arguments than these: nothing is given for it, and it isn't done"
    }

    /// What a retry of a begun action is told when a later action changed the same thing.
    static func changedLater(action: String, kind: String, at began: Date) -> String {
        "action \(action) (\(kind)) began at \(shown(began)) and the server ended before it finished; a later action changed the same thing since, so it isn't done again; `vibeswitcher status` shows what is now"
    }

    /// The answer a retry gets from this server's memory: the reply it kept, or that its first request is being done;
    /// either only when its arguments are the first's (else that the action was recorded with others, and nothing of it).
    func kept(_ request: NodeWire.Request, action: String) -> NodeWire.Reply? {
        let digest = Self.argsDigest(request)
        if var kept = replies[action] {
            guard replyDigests[action] == digest else { return .init(re: request.id, error: .init(.refused, Self.otherArguments(action: action))) }
            if let left = leftBehind.removeValue(forKey: action) {
                kept = Self.resolved(kept, saying: lostWith(left, action: action))
                replies[action] = kept
            }
            kept.re = request.id
            return kept
        }
        if let first = doing[action] {
            guard first == digest else { return .init(re: request.id, error: .init(.refused, Self.otherArguments(action: action))) }
            return .init(re: request.id, error: .init(.refused, Self.beingDoneNow(action: action)))
        }
        return nil
    }

    /// `request`'s arguments, digested as the vault's record digests them.
    static func argsDigest(_ request: NodeWire.Request) -> String {
        LeadVaultV2.digest(String(decoding: NodeWire.line(request.args ?? [:]), as: UTF8.self))
    }

    /// What a retry of an action still being done (its first request's act not finished) is told: the command line asks
    /// again until it is finished (`NodeClient.send`).
    public static func beingDoneNow(action: String) -> String {
        "action \(action) is being done now, from its first request: not done again; that request's answer says how it went"
    }

    /// A retry's answer from a recorded outcome: done, the result recorded (or that it was done, when its answer was too
    /// long to keep); failed, why, under the code it failed with, and whether running the command again can do it.
    static func answer(_ request: NodeWire.Request, action: String, outcome: LeadVaultV2.UserAction.Outcome) -> NodeWire.Reply {
        let when = shown(Date(timeIntervalSince1970: outcome.at))
        if outcome.done {
            if let note = outcome.note, let result = try? JSONDecoder().decode(NodeWire.Value.self, from: Data(note.utf8)) {
                return .init(re: request.id, result: result)
            }
            return .init(re: request.id, result: repeatResult(["action \(action) was done at \(when) (its answer isn't kept): not done again; " + afterRestart(request.kind)]))
        }
        let code = outcome.code.flatMap(NodeWire.Code.init(rawValue:)) ?? .refused
        let again = code == .gone ? "what it named is gone, so a new attempt can't do it" : "nothing was done, and running the command again is a new attempt"
        return .init(re: request.id, error: .init(code, "action \(action) failed at \(when): \(ConfigSeal.inert(outcome.note ?? "no reason given", limit: .max)). Not done again: \(again)"))
    }

    /// What to do about a done action whose answer went with a server that ended (the retry is answered from the vault's
    /// record): a link or a plugin's page lived in that server's memory and ended with it.
    static func afterRestart(_ kind: String) -> String {
        switch kind {
        case "web.open": return "its link ended with the server that made it: run `vibeswitcher web` again for a new one"
        case "answer": return "a plugin page it opened ended with its server, unanswered: ask the agent to file the request again"
        default: return "`vibeswitcher status` shows what is now"
        }
    }

    /// What a retry of a recorded action whose reply isn't kept, and whose record says nothing more, is told.
    static func outcomeUnknown(action: String) -> String {
        "action \(action) was recorded before this server restarted (or too long ago for its answer to be kept): whether it was carried out isn't known, and it isn't done again; `vibeswitcher status` shows what is now"
    }

    /// What a retry of an action that began and has no outcome (its server ended in between) is told, when its kind
    /// isn't done again.
    static func begunUnknown(action: String, kind: String, at began: Date) -> String {
        "action \(action) (\(kind)) began at \(shown(began)) and the server ended before it finished: whether it was carried out isn't known, and it isn't done again, as a second \(kind) wouldn't be the same as one; \(unknownCheck(kind))"
    }

    /// What to look at to see whether an action of `kind` happened.
    static func unknownCheck(_ kind: String) -> String {
        switch kind {
        case "send", "session.reply": return "the session's screen shows whether the text arrived"
        case "tell", "tell.retract": return "the lead's chat shows whether the message arrived"
        case "answer.replace": return "`vibeswitcher questions --all` shows the card's answer now"
        case "lead", "session.new", "session.reopen": return "`vibeswitcher status` lists the sessions running now"
        case "project.new": return "the projects folder shows whether the project's folder was made, and `vibeswitcher status` whether its lead runs"
        case "answer", "approve": return "`vibeswitcher questions` shows whether the card is still open (a shell request's session shows whether its command ran)"
        case "push": return "the repository's remote shows whether the push went"
        case "build.switch": return "`vibeswitcher status` names the build running now"
        case "build.seal": return "`vibeswitcher config held` shows what is still held"
        case "web.open": return "`vibeswitcher web open` gives a link again"
        case "presets.edit": return "`vibeswitcher presets` shows the presets now"
        default: return "`vibeswitcher status` shows what is now"
        }
    }

    /// `date` as a retry's answer says it: local time, to the second.
    static func shown(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return format.string(from: date)
    }

    /// `reply` kept for `action`, with `request`'s arguments' digest. A recorded kind whose result isn't kept in the
    /// vault (`RetryRule.keepsResult`: a link with its pairing code, a page's address with its token, a setting's value)
    /// isn't kept in memory either: a retry is told it was done, and where a link went, never given it again.
    func keep(_ reply: NodeWire.Reply, for action: String, request: NodeWire.Request) {
        var reply = reply
        if reply.ok, Self.recorded.contains(request.kind) {
            if request.kind == "web.open", let url = reply.result?["url"]?.string {
                leftBehind[action] = .link(url, tailnet: request.args?["tailnet"]?.bool == true)
            } else if reply.result?["once"]?.bool == true, let card = request.args?["card"]?.string {
                leftBehind[action] = .page(card: card)
            }
            if Self.retryRules[request.kind]?.keepsResult != true {
                reply.result = Self.repeatResult([Self.doneNotKept(action: action, link: request.kind == "web.open")])
            } else {
                reply.result = Self.withoutSecret(reply.result)
            }
        }
        replies[action] = reply
        replyDigests[action] = Self.argsDigest(request)
        replyOrder.append(action)
        if replyOrder.count > Self.repliesKept {
            let gone = replyOrder.removeFirst()
            replies[gone] = nil
            replyDigests[gone] = nil
            leftBehind[gone] = nil
        }
    }

    /// A retry of a done action asked from memory means its reply didn't reach the command line: what that reply gave is
    /// made true for it. A `web.open`'s pairing code is dropped while untaken (a new `vibeswitcher web` makes another);
    /// a plugin page opened by an answer is stopped unanswered (`PluginRuntime.stopPage`), its request closed, and the
    /// agent asked to file again. Each said, with what to do. On `queue`.
    func lostWith(_ left: LeftBehind, action: String) -> String {
        switch left {
        case .link(_, tailnet: true):
            return "action \(action) was done, but its link didn't reach you (its reply was lost): it isn't given again, and it pairs once and runs out "
                + "within \(Int(WebAccess.codeLife / 60)) minutes; run `vibeswitcher web --tailnet` again for a new one"
        case .link(let url, tailnet: false):
            if web?.dropCode(inURL: url) == true {
                note("web.open (action \(action)): its reply was lost, so its pairing code is dropped, unused")
                return "action \(action) was done, but its link didn't reach you (its reply was lost): that link is cancelled now, unused; "
                    + "run `vibeswitcher web` again for a new one"
            }
            return "action \(action) was done, and its link was taken or ran out (a link pairs once, within \(Int(WebAccess.codeLife / 60)) minutes): "
                + "run `vibeswitcher web` again for a new one; `vibeswitcher web --revoke` ends every page if one you don't know paired"
        case .page(let card):
            if engine?.pluginRuntime.stopPage(card: card) == true {
                return "action \(action) was done: its plugin page opened, but its address didn't reach you (its reply was lost), and it is gone for good; "
                    + "the page is stopped now, unanswered, and its request closed: ask the agent to file it again"
            }
            return "action \(action) was done: its plugin page's address went to the terminal that answered first and isn't given again; the page has "
                + "ended, and card \(card) says how (`vibeswitcher questions`)"
        }
    }

    /// What a retry of a done action whose kind keeps no result is told from memory (the record's path says the same,
    /// `answer(_:action:outcome:)`): done, not done again; `link`: its link or page's address went to the terminal that asked.
    static func doneNotKept(action: String, link: Bool) -> String {
        "action \(action) was done" + (link ? ", and its link went to the terminal that asked first (it isn't given again)" : " (its answer isn't kept)")
            + ": not done again; `vibeswitcher status` shows what is now"
    }

    /// A kept success with what a lost reply left behind said instead (`lostWith`): a page's answer keeps its fields with
    /// that said; a link is a `repeat` saying it.
    static func resolved(_ kept: NodeWire.Reply, saying text: String) -> NodeWire.Reply {
        var kept = kept
        if case .object(var fields)? = kept.result, fields["repeat"] == nil {
            fields["say"] = .array([.string(text)])
            kept.result = .object(fields)
        } else {
            kept.result = repeatResult([text])
        }
        return kept
    }

    /// A user's-voice request, recorded in the vault (`done` on `queue` with whether it is the action's first record,
    /// or why it wasn't recorded), then kept for `status`.
    private func record(_ request: NodeWire.Request, action: String, from facts: PeerFacts, via: String? = nil,
                        done: @escaping (Result<Bool, RecordFailure>) -> Void) {
        let subject = Self.subject(request)
        let digest = LeadVaultV2.digest(String(decoding: NodeWire.line(request.args ?? [:]), as: UTF8.self))
        let (client, kind) = (actionRecord, request.kind)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let recorded = Result {
                if let via { return try client.recordPageAction(action, kind: kind, subject: subject, digest: digest, via: via) }
                return try client.recordUserAction(action, kind: kind, subject: subject, digest: digest)
            }.mapError { RecordFailure("\($0)") }
            guard let self else { return }
            self.queue.async {
                // An errand act is never among `status`'s accepted: it would show every session the act, its time, its
                // process and its command line.
                if case .success = recorded, !Self.errandKinds.contains(request.kind), !Self.showKinds.contains(request.kind) {
                    self.accepted.append(Accepted(kind: request.kind, action: action, subject: subject, at: Date(), pid: facts.pid,
                                                  cgroup: facts.cgroup.flatMap { PeerFacts.unifiedPath($0) ?? PeerFacts.systemdPath($0) },
                                                  commandLine: facts.commandLine))
                    if self.accepted.count > Self.acceptedKept { self.accepted.removeFirst(self.accepted.count - Self.acceptedKept) }
                    self.note("accepted \(request.kind) (action \(action)) from \(via ?? "pid \(facts.pid)"), recorded in the vault")
                }
                done(recorded)
            }
        }
    }

    struct RecordFailure: Error, CustomStringConvertible {
        var description: String
        init(_ description: String) { self.description = description }
    }

    /// The card or project a request names, as recorded and shown.
    static func subject(_ request: NodeWire.Request) -> String? {
        // A new project by its name (it has no folder yet).
        if request.kind == "project.new" { return request.args?["name"]?.string }
        return request.args?["card"]?.string ?? request.args?["project"]?.string ?? request.args?["folder"]?.string
            ?? request.args?["session"]?.string ?? request.args?["key"]?.string ?? request.args?["plugin"]?.string
    }

}
