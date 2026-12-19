import Foundation
import VibeCore

/// The user's voice on the Mac, built behind a seam and not yet the server's rule (the node on the Mac's design, "The
/// user's voice"; the user's decision of 2026-11-20: Touch ID or the login password for each state change, with the
/// caller check). Until the design's step 4 has measured it on a real Mac (LocalAuthentication from a LaunchAgent in
/// `gui/<uid>`, the lid closed, over ssh, no Touch ID; the environment line under SIP), the user's server there stays on
/// the closed rule (`VoiceRule.at`'s `usersNode`) and the user's node isn't started (`NodeSystem`); nothing calls
/// `judge` but the tests.
///
/// A request is the user's voice when, in this order (the cheap and silent checks first, so a session's request never
/// puts a dialog on the screen):
/// 1. its peer is the server's uid;
/// 2. its peer runs the installed command line's code (`commandLine`, its cdhash read at the server's start; the peer's
///    audit token checked by Security, `Platform.CodeIdentity.runs`) with the Hardened Runtime (`hardened`: no injected
///    library, no task port for another process): the request came through the command line;
/// 3. the guard rails: its ancestry holds no live session's program, the host or the server; its controlling terminal
///    is no live session's; no branch code runner is above it; it isn't in the server's own launchd coalition (the
///    coalition line); its own environment doesn't carry `VIBESWITCHER_SESSION` (the environment line, an early
///    refusal, not a boundary). The last two are the spec's row 3, settled from the user's measurements of 2026-11-26
///    ("The rule's lines, settled from the measurements"). Every line runs before the kind is looked at, so what they
///    refuse is everything that reaches `judge`: every state change, and the user's own reads, the socket's kinds of
///    sender `.user` or `.webRead` with `effect: .read` (`mail`, `recent`, `brief`, `shells`, `config.held`,
///    `base.show`, `approve.list`, `plugin.inspect`, `update.check`, `start`, `web.passkey`, `web.pairing`). Anyone's
///    kinds (`status`, `board`, `questions`, `plugin.list` and the other `.anyone` reads) never reach it: the socket
///    routes them `.read` (`Principal.route`), so a shell card keeps them. The hello's voice word, judged here, says
///    `other` with the line's words.
/// 4. a request that changes nothing (`NodeWire.changesState` false) is the user's voice then, as on Linux;
/// 5. a state change is put to the person at the Mac (`authenticator`, LocalAuthentication's dialog), its reason the
///    card's text the engine built (`reason(kind:card:)`, never the board's): approved, it is the user's voice; declined,
///    or nothing can be asked here (no Touch ID and no password, no GUI session), it isn't. A state change with no card
///    text is refused without asking.
///
/// What it proves beyond Linux's cgroup rule: a person agreed to *this* card; a session's process can make the dialog
/// appear but can't answer it. What it doesn't: a person who approves an unexpected dialog (prompt fatigue).
public struct ApprovalVoice: Sendable {
    /// What asks the person: the system's dialog (`System`), or a test's fake.
    public protocol Authenticator: Sendable {
        /// Asks the person to agree to `reason`, blocking until they answer or it times out.
        func ask(_ reason: String) -> Platform.Approval.Outcome
    }

    /// LocalAuthentication's dialog (`Platform.Approval.ask`), waiting at most `timeout` seconds. Never in a test: it
    /// would put a dialog on the screen of the person at the Mac (`ApprovalLintTests`).
    public struct System: Authenticator {
        public var timeout: TimeInterval
        public init(timeout: TimeInterval = 120) { self.timeout = timeout }
        public func ask(_ reason: String) -> Platform.Approval.Outcome { Platform.Approval.ask(reason, timeout: timeout) }
    }

    public var authenticator: any Authenticator
    /// The installed command line's cdhash, read once at the server's start from the node's record (`commandLineAnchor`:
    /// the row whose server is this server's own running code, never a file under the node's root); nil when it
    /// couldn't be taken, and then no peer is the user's.
    public var commandLine: Data?
    /// The server's own launchd resource coalition (`Platform.Processes.coalition(getpid())`), read once at its start
    /// (the measurement record's M4, `self`): the node job's, which the host, the server and every session descend from.
    /// nil when it couldn't be read, and then no peer is the user's (the coalition line).
    public var coalition: UInt64?
    /// Whether a peer's token runs code of a cdhash (`Platform.CodeIdentity.runs(_:cdhash:)`; a test's table).
    public var runs: @Sendable (Platform.PeerToken, Data) -> Bool
    /// Whether a peer runs with the Hardened Runtime (`Platform.CodeIdentity.isHardened`; unreadable is no; a test's own).
    public var hardened: @Sendable (Platform.PeerToken) -> Bool
    /// The node's record of its builds, read afresh for each cross-build switch's caller (`crossBuildRefusal`;
    /// `NodePins.read`, root's to write; a test's own).
    public var pins: @Sendable () -> Result<NodePins, NodePins.Refused>
    /// The cdhash of the Mac window app the owner named (`vibeswitcher set window_app`, kept in the vault: `ActingPages.windowApp`), read afresh
    /// for each `window.pair`; nil for none. What `window.pair` is asked of in place of the command line's cdhash (the app is built on its
    /// own, so no build's record holds its cdhash): the peer must RUN that very code (`runs`), hardened, with every other line. A rebuilt app
    /// has a new cdhash, so a stale pin refuses with the command to run. A test's own.
    public var windowPin: @Sendable () -> Data?
    /// This server's own running code (`Platform.CodeIdentity.ownCdhash`, the kernel's), which finds its own row in that
    /// record; nil when it couldn't be read, and then no cross-build caller is taken.
    public var own: Data?

    /// The installed command line's cdhash the server holds for this rule, read once at its start (item 3's owed half,
    /// the node on the Mac's design, "The anchor", check 3): the command line of the build whose server is this
    /// server's own running code (`own`, `Platform.CodeIdentity.ownCdhash`) in the node's record (`pins`, root's to
    /// write). Never read from `<nodeRoot>/bin/vibeswitcher` (`nodeRoot` chooses nothing), so a command line swapped
    /// there after the host's start isn't the installed one. nil when the record can't be taken or names no build for
    /// this server: then no peer is the user's.
    public static func commandLineAnchor(nodeRoot: String?, own: Data?, pins: Result<NodePins, NodePins.Refused>) -> Data? {
        guard case .success(let record) = pins, let own else { return nil }
        return record.build(server: own)?.cli
    }

    public init(authenticator: any Authenticator, commandLine: Data?, coalition: UInt64?,
                runs: @escaping @Sendable (Platform.PeerToken, Data) -> Bool = { Platform.CodeIdentity.runs($0, cdhash: $1) },
                hardened: @escaping @Sendable (Platform.PeerToken) -> Bool = { Platform.CodeIdentity.isHardened($0) == true },
                pins: @escaping @Sendable () -> Result<NodePins, NodePins.Refused> = { NodePins.read() },
                own: Data? = Platform.CodeIdentity.ownCdhash(),
                windowPin: @escaping @Sendable () -> Data? = { nil }) {
        self.authenticator = authenticator
        self.commandLine = commandLine
        self.coalition = coalition
        self.runs = runs
        self.hardened = hardened
        self.pins = pins
        self.own = own
        self.windowPin = windowPin
    }

    /// Whose voice the request of `kind` from `peer` (its token, read from the socket: `Platform.Sockets.peerToken`) is,
    /// `facts` read of it, `live` the live sessions, `uid` the server's, `card` the text of the card it acts on as the
    /// engine built it (nil for none). Asks the person only at step 5 above.
    /// `args`: the request's own arguments (a cross-build switch's `commit`, `crossBuildRefusal`).
    /// `window`: the caller is the Mac window asking to pair (`callerRefusal`'s `window`), as the server's own check before the
    /// dialog judged it; taken for `window.pair` alone: for any other kind the caller is held to the command line's code
    /// whatever the flag says. (Build 12 dropped it here, so the window app was held to the command line's cdhash and every
    /// `window.pair` was refused before its dialog.)
    public func judge(kind: String, card: String?, args: [String: NodeWire.Value]? = nil, peer: Platform.PeerToken?, facts: PeerFacts,
                      live: LiveSessions, uid: uid_t, window: Bool = false) -> Voice {
        let window = window && kind == WireKinds.WindowPair.kind
        if let why = callerRefusal(kind: kind, args: args, peer: peer, facts: facts, live: live, uid: uid, window: window) { return .notUser(why) }
        guard NodeWire.changesState(kind) else { return .user }
        guard let card, !card.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .notUser("\(kind) changes state and has no card to ask the person at the Mac about")
        }
        switch authenticator.ask(Self.reason(kind: kind, card: card)) {
        case .approved: return .user
        case .declined(let why): return .notUser("declined at the Mac (\(why))")
        case .unavailable(let why): return .notUser("Touch ID or the login password can't be asked here (\(why))")
        }
    }

    /// Why the caller fails steps 1 to 3 (its uid, the installed command line's code, a hardened process, the guard
    /// rails, the coalition and environment lines last), or nil when it passes: silent, never asks. The server runs it before it takes the one dialog's place.
    ///
    /// `window`: the caller is the Mac window asking to pair (`window.pair`), not the command line: the installed command
    /// line's code is not asked of it (it is another program), every other line is, the Hardened Runtime's included (a
    /// valid signature, no injected library, no task port for another process). What that leaves of "is it the owner's
    /// app" is the dialog and the key (docs/superpowers/specs/2026-12-08-v2-mac-window.md).
    public func callerRefusal(kind: String? = nil, args: [String: NodeWire.Value]? = nil, peer: Platform.PeerToken?, facts: PeerFacts,
                              live: LiveSessions, uid: uid_t, window: Bool = false) -> String? {
        guard let peerUID = facts.uid else { return "its user can't be read" }
        guard peerUID == uid else { return "it is another user's (uid \(peerUID))" }
        if !window { guard commandLine != nil else { return "the installed command line's code couldn't be read at the server's start" } }
        guard let peer else { return "its process can't be named (no audit token)" }
        if window {
            guard let pin = windowPin() else {
                return "no window app is named on this node: run `vibeswitcher set window_app CDHASH` (the Vibe Node app's build prints the exact command)"
            }
            guard runs(peer, pin) else {
                return "it isn't the window app this node was told of (a rebuilt app has a new cdhash): run the `vibeswitcher set window_app CDHASH` command the Vibe Node app's build printed"
            }
        }
        if !window, let commandLine {
            // Another pinned build's command line: every kind, a switch to its own build alone (`crossBuildRefusal`, "S2");
            // every line below still runs for it.
            if !runs(peer, commandLine), let why = crossBuildRefusal(kind: kind, args: args, peer: peer, uid: uid) { return why }
        }
        // The Hardened Runtime refuses an injected library (DYLD_INSERT_LIBRARIES) and another process's task port: a
        // command line without it could be made to send anything under its own code.
        guard hardened(peer) else { return "the command line doesn't run with the Hardened Runtime, so another process could steer it" }
        guard let ancestry = facts.ancestry else { return "its ancestry can't be read" }
        for ancestor in ancestry {
            if ancestor.pid == live.host { return "it runs under the session host (pid \(ancestor.pid))" }
            if ancestor.pid == live.server { return "it runs under the server (pid \(ancestor.pid))" }
            if live.programs.contains(ancestor.pid) { return "it runs under a live session's program (pid \(ancestor.pid))" }
        }
        switch facts.terminal {
        case .unreadable: return "its controlling terminal can't be read"
        case .named(let name) where live.terminals.contains(name): return "its terminal \(name) is a live session's"
        case .named, .none: break
        }
        guard let runner = facts.underRunner else { return "whether it runs under branch code can't be read" }
        guard !runner else { return "it runs under a branch code runner" }
        // The coalition line: the peer isn't in the server's own resource coalition, the node job's, which the host, the
        // server and every session descend from. A process keeps its coalition through fork, exec, setsid and being
        // reparented to launchd (M4; a LaunchAgent job's setsid child, K-AG-1), so a node session's descendant that
        // didn't go through launchd is refused here however it detached. The peer's is read by the kernel of the
        // process itself (`PeerFacts.coalition`), never from anything it sent; unread on either side, refused. A guard
        // rail: launchd's escapes (`open -a Terminal`, AppleScript, a job of its own) land in another (K-ESC-1 to 3).
        guard let coalition else { return Self.ownCoalitionUnread }
        guard let peerCoalition = facts.coalition else { return Self.coalitionUnread }
        guard peerCoalition != coalition else { return Self.inNodeCoalition(coalition) }
        // The peer's environment line, an EARLY REFUSAL, NOT A SECURITY BOUNDARY (the lead's call, 2026-11-26): a
        // session drops the variable at will (`env -u`, a re-exec, a job of its own, an escape into Terminal, K-ESC-1 to
        // 3) and then passes it. It keeps the Mac app's shell cards and agent sessions (which carry it, and which no
        // other line refuses) and a node session's descendant that kept it away from the dialog. The guarantee for a
        // state change rests on the dialog alone. Read of the peer itself (`KERN_PROCARGS2`, readable for the user's
        // builds with SIP on, M2), never of an ancestor (Apple's binaries read empty); unreadable, refused.
        guard let marker = facts.sessionMarker else { return Self.environmentUnread }
        guard !marker else { return Self.carriesSession }
        return nil
    }

    /// The refusal of a command line that is no build's in the node's record (and, before 2026-12-05, of another pinned
    /// build's for any kind but a switch to its own build).
    public static let notTheCommandLine = "it isn't the installed command line (its code isn't the build's)"

    /// Why `peer`, which doesn't run this server's own build's command line, isn't taken for `kind` (nil: taken, the
    /// other lines still to run): the one other caller A's server takes (the Mac spec's "S2. A switch between two pinned
    /// builds"), B's command line, a build the root-owned record pins. The node's record is read afresh, once, and that
    /// read decides: it must read (`pins`; every refusal of the record is one here), be this uid's, still name this
    /// server's own row (by its own running code, `own`), and name exactly one row whose command line `peer` runs (`runs`,
    /// Security's dynamic check of its token), not this server's own. Then B's command line is taken for every kind as
    /// A's own is (2026-12-05: the install moves `current` to B, and the user's everyday `vibeswitcher` was refused until
    /// the switch; security note: docs/process/v2-mac-update.md), except `build.switch`, whose `commit` must be B's own row's
    /// (only B's command line can hand B's image the record's key) and which carries nothing but `commit` and `pending`.
    func crossBuildRefusal(kind: String?, args: [String: NodeWire.Value]?, peer: Platform.PeerToken, uid: uid_t) -> String? {
        guard let why = crossBuildWhy(kind: kind, args: args, peer: peer, uid: uid) else { return nil }
        // Any kind but a switch: refused as any command line no build of the record runs, in the words it always had.
        return kind == WireKinds.BuildSwitch.kind ? why : Self.notTheCommandLine
    }

    private func crossBuildWhy(kind: String?, args: [String: NodeWire.Value]?, peer: Platform.PeerToken, uid: uid_t) -> String? {
        let record: NodePins
        switch pins() {
        case .failure(let why): return "it isn't this build's command line, and the node's record can't be read to name its build: \(why.description)"
        case .success(let read): record = read
        }
        guard record.uid == uid else { return "it isn't this build's command line, and the node's record read is uid \(record.uid)'s, not uid \(uid)'s" }
        guard let own, let mine = record.build(server: own) else {
            return "it isn't this build's command line, and this server's own build isn't in the node's record now: restart the node"
        }
        let rows = record.builds.filter { runs(peer, $0.cli) }
        guard let row = rows.first else { return Self.notTheCommandLine + ": its code is no build's command line in the node's record" }
        guard rows.count == 1 else { return "its code is the command line of more than one build in the node's record, so its build can't be told" }
        guard row != mine else {
            return "it runs this server's own build's command line by the node's record now, but not the one read at this server's start: restart the node"
        }
        // Between an install and its switch (2026-12-05): the installed command line (`current`'s, the build the user just
        // installed) is a build the record pins, so it is taken for every kind as this build's own is, the other lines
        // still to run (and on the Mac every state change still asked at the dialog). But a switch: only to its own build.
        guard kind == WireKinds.BuildSwitch.kind else { return nil }
        // `commit` alone, and a pending switch's approval (`pending`): a switch's other arguments (`buildsAfter`,
        // `buildsBeforeListing`: the update's acceptance of the builds folder) aren't another build's command line's to send.
        if let extra = (args ?? [:]).keys.sorted().first(where: { $0 != "commit" && $0 != "pending" }) {
            return "it is build \(row.commit)'s command line, which this server takes a switch's commit from and nothing else (it sent \(ConfigSeal.inert(extra, limit: 40)))"
        }
        let target = args?["commit"]?.string
        guard target == row.commit else {
            return "it is build \(row.commit)'s command line, which this server takes only a switch to \(row.commit) from"
                + " (asked: \(target.map { ConfigSeal.inert($0, limit: 64) } ?? "no commit"))"
        }
        return nil
    }

    /// The coalition line's refusals: the server's own coalition unread at its start, the peer's unread, the peer in it.
    public static let ownCoalitionUnread = "this server's own launchd coalition couldn't be read at its start, so no caller can be told apart from the node's sessions: restart the node"
    public static let coalitionUnread = "its launchd coalition can't be read"
    public static func inNodeCoalition(_ coalition: UInt64) -> String {
        "it runs in the node's own launchd coalition (\(coalition)), as a node session's process does however it detached"
    }

    /// The environment line's refusals, each saying what the user does instead: the command line from Terminal, or
    /// the page. The Mac app's shell cards carry the variable, so the user's own command line typed in one is refused
    /// here, the user's own reads included (the `.user` and `.webRead` ones; anyone's kinds never reach this: the
    /// spec's row 3).
    public static let carriesSession = "it carries \(PeerFacts.sessionMarkerName), as a VibeSwitcher session's process does (the Mac app's shell cards "
        + "and agent sessions included): run the command line from Terminal, or use the page"
    public static let environmentUnread = "its environment can't be read, so whether it carries \(PeerFacts.sessionMarkerName) can't be told: "
        + "run the command line from Terminal, or use the page"

    /// The longest card text a reason carries: the dialog is small, and the rest is on the command line's screen.
    public static let cardLimit = 200

    /// The dialog's reason for a state change of `kind` on `card` (the text the engine built for it), which the system
    /// shows after "<program> is trying to ": what the request does, then the card, on one line, inert
    /// (`ConfigSeal.inert`: no control or invisible character acts) and cut at `cardLimit`.
    public static func reason(kind: String, card: String) -> String {
        "\(action(kind)): \(ConfigSeal.inert(card.trimmingCharacters(in: .whitespacesAndNewlines), limit: cardLimit))"
    }

    /// What a state change of `kind` does, as a phrase that follows "is trying to " (`KindSpec.phrase`).
    public static func action(_ kind: String) -> String {
        KindSpec.spec(kind)?.phrase ?? "do \(ConfigSeal.inert(kind, limit: 40)) for you"
    }
}
