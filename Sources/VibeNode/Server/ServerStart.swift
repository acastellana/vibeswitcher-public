import Foundation
import VibeCore

/// `vibeswitcher-server`'s start after its first statements (the engine plan's E1; its `main.swift` makes those, in
/// their canonical order: the inherited image closed, hardened, a traced server's exit 75, the connector marked
/// close-on-exec, SIGPIPE settled). Then: the root (EN-D3); exit 78 unless `--host-socket` is the root's host socket;
/// exit 69 without a git only root can change (stage 2's Task 10c); the connector registered for the host's socket, so
/// every `VibeCore` call that reaches the host goes through it; `HostLink` on `ConnectorDialer`; `NodeSessions`; the
/// server's socket; `dispatchMain()`. The host gone (its end of the connector closed, or the link gone) ends the
/// server with a log line. It never closes or shuts down its connector itself: it exits with it open (the host
/// SIGKILLs a server whose connector closed while it ran). It never execs (`ServerLintTests.theServerNeverExecs`).
public enum ServerStart {
    /// Whether something traces this process (`TracerPid` isn't 0, or can't be read), on Linux; never on the Mac,
    /// which has no server child.
    public static var isTraced: Bool {
        !Platform.CodeIdentity.isAvailable && Platform.ProcessSelf.tracer() != 0
    }

    /// The connector named in `arguments` made close-on-exec: it arrives kept, so inheritable, and no child of the
    /// server may hold it.
    public static func markConnector(_ arguments: [String]) {
        guard let connector = ServerArguments.connector(in: arguments) else { return }
        _ = fcntl(connector, F_SETFD, fcntl(connector, F_GETFD) | FD_CLOEXEC)
    }

    /// What the user's server (`--node`) sets `VIBESWITCHER_HOME` to, the account's home `accountHome` from the user
    /// database: nil (unset, the root then `<HOME>/.vibeswitcher`) where the node's root is the account's own folder
    /// (Linux), else the node's root (the Mac's `~/.vibeswitcher/v2/node`). Never the environment's.
    public static func nodeRootVariable(accountHome: String) -> String? {
        Platform.Service.nodeRootIsTheAccountRoot ? nil : NodeFolders.nodeRoot(accountHome: accountHome)
    }

    /// A line on the server's stderr, which the host's stderr is (the unit sends it to the journal).
    public static func say(_ line: String) {
        Platform.Stdio.error("vibeswitcher-server: \(line)\n")
        heard.get()?(line)
    }

    /// A line on the server's stderr alone, never the health digest's: what the errands say, and the requests' lines about
    /// an errand kind (`Requests.say(about:_:)`): `status` shows the digest to any session (the errands design's slice 1:
    /// no viewer, no read receipt). Chosen by where the line comes from, never by its words.
    public static func sayPrivately(_ line: String) {
        Platform.Stdio.error("vibeswitcher-server: \(line)\n")
    }

    /// Who else hears each line: the health digest's last errors (`NodeHealth.heard`), once it is made.
    static let heard = Locked<((String) -> Void)?>(nil)

    /// The rest of the start; never returns.
    public static func run(_ arguments: [String]) -> Never {
        let parsed: ServerArguments
        switch ServerArguments.parse(arguments) {
        case .failure(let usage):
            say("not started: \(usage)")
            exit(64)
        case .success(let given):
            parsed = given
        }
        for flag in parsed.refused { say("refused \(flag): the user's server takes no test flags") }

        // The root, before anything reads VibePaths (EN-D3).
        var accountHome: String?
        if parsed.node {
            guard let home = getpwuid(getuid()).map({ String(cString: $0.pointee.pw_dir) }), home.hasPrefix("/") else {
                say("not started: the account has no home in the user database")
                exit(78)
            }
            accountHome = home
            setenv("HOME", home, 1)
            // The node's root: the account's ~/.vibeswitcher on Linux (VIBESWITCHER_HOME unset), its own folder beside
            // the app's on the Mac (`Platform.Service.nodeRoot`), named so.
            if let own = nodeRootVariable(accountHome: home) { setenv("VIBESWITCHER_HOME", own, 1) } else { unsetenv("VIBESWITCHER_HOME") }
            unsetenv("CFFIXED_USER_HOME")
        } else if let root = parsed.root {
            setenv("VIBESWITCHER_HOME", root, 1)
        }
        let root = VibePaths.root
        guard ServerArguments.isRootsHostSocket(parsed.hostSocket, root: root) else {
            say("not started: --host-socket \(parsed.hostSocket) isn't this root's host socket (\(VibePaths.hostSocket.path))")
            exit(78)
        }
        guard Platform.Tools.git != Platform.Tools.absentGit else {
            say("not started: no git on PATH in a folder owned by root that only root can write")
            exit(69)
        }
        if let child = parsed.testChild { startTestChild(child) }
        // The Mac's node server (never started yet: the host refuses `--node` there) takes only the connector a handout
        // it judged gave it (`ServerHandout`: its sender its parent running its own row's host, hardened, by the kernel's
        // record of that message), never one it inherited (the B5 ruling: a pair's token can be a holder's).
        if let why = ServerHandout.inheritedRefusal(node: parsed.node, mac: Platform.CodeIdentity.isAvailable, connector: parsed.connector,
                                                    proven: ServerHandout.proven) {
            say("not started: \(why)")
            exit(64)
        }
        // And, kept: its connector's peer must run the host of its own row in the node's record, before anything is
        // served or written (the review's F7).
        if parsed.node, Platform.CodeIdentity.isAvailable,
           let why = NodeCheck.macConnectorRefusal(token: Platform.Sockets.peerToken(parsed.connector), own: Platform.CodeIdentity.ownCdhash(),
                                                   pins: NodePins.read()) {
            say("not started: \(why)")
            exit(77)
        }

        HostConnection.register(connector: parsed.connector, for: parsed.hostSocket)
        watchConnector(parsed.connector)

        // A file watch the system can't give (no inotify instance or watch left) is said once here, counted in
        // `status --health`, and its owner looks at its housekeeping instead.
        Platform.Watches.whenFirstUnmade = { say($0) }
        Platform.Watches.testNoInstance = parsed.testNoInotify
        Platform.Watches.testCensus = parsed.testInotifyCensus
        let queue = DispatchQueue(label: "vibeswitcher-server.engine")
        let clock = NodeClock(queue: queue)
        // A scratch server's test's wait for each vault call (`--test-vault-timeout=`), read at each call; the user's node
        // keeps `HostCall.vaultTimeout`'s 5 s.
        if let timeout = parsed.testVaultTimeout { HostCall.vaultTimeout = timeout }
        let link = HostLink(dialer: ConnectorDialer(path: parsed.hostSocket), root: root, queue: queue, clock: clock, note: say)
        link.onGone = { why in
            say("the session host is gone (\(why)): exiting")
            beforeExit.get()?()
            exit(0)
        }
        // The host lives but answers none of this server's vault calls (2026-12-05: 17 hours of "not recorded in the
        // host's vault"): exit, the connector left open (closing it first gets a server killed mid-way, `ServerChild`),
        // so the host starts a fresh server with a fresh connector; its leads and sessions are the host's, and stay.
        link.onVaultBroken = { why in
            say("\(why): exiting, so the session host starts a fresh server")
            beforeExit.get()?()
            exit(ServerStart.vaultBrokenExit)
        }
        // A scratch node (a root other than the account's) lists only the sessions its host started (but one a test asks
        // to list the others too, as the user's node does).
        let sessions = NodeSessions(root: root, home: VibePaths.home, queue: queue, link: link, clock: clock,
                                    onlyHosted: !NodeFolders.isUsersRoot(root, accountHome: VibePaths.accountHome) && !parsed.testListsUnhosted,
                                    note: say)
        sessions.marks = SessionMarks(root: root)
        let rule = VoiceRule.at(start: Platform.Processes.cgroup(getpid()), testScopes: parsed.testUserScopes, usersNode: parsed.node)
        say("voice rule: \(rule.says)")
        if let root = parsed.testCgroupRoot { say("a scratch node's test: each sender's cgroup is read from \(ConfigSeal.inert(root, limit: .max))") }
        // Read once, here, of this process alone: no argument, file or request names a runner.
        let runnersAbove = parsed.testRunnerAbove ? PeerFacts.runners(above: getpid()) : []
        if parsed.testRunnerAbove {
            let pids = runnersAbove.map { String($0.pid) }.joined(separator: ", ")
            say("a scratch node's test: the branch code runners this server itself runs under (\(pids.isEmpty ? "none found" : "pid \(pids)")) aren't counted as a sender's")
        }
        let commit = parsed.nodeRoot.flatMap { folder -> String? in
            if case .success(let info) = BuildInfo.read(buildFolder: folder) { return info.commit } else { return nil }
        } ?? "unknown"
        let requests = Requests(link: link, sessions: sessions, rule: rule, root: root, hostSocket: parsed.hostSocket,
                                commit: commit, note: say, privately: sayPrivately)
        // The Mac's rule (`NodeSystem.approvalMeasured`): Touch ID asked by this server, the caller's code the installed
        // command line's, read once from the node's record (the row whose server is this server's own running code, never
        // `<node root>/bin/vibeswitcher`: `ApprovalVoice.commandLineAnchor`); unreadable, no peer is the user's.
        // A checked Mac node's server reads the build its host runs by its connector's token and code, verified at each
        // look, never a note (Mac hosts carry none; the Mac spec's "S2"): what a switch's plan and outcome and `status`'s
        // rollback go by. Linux keeps the host's notes.
        if parsed.node, Platform.CodeIdentity.isAvailable {
            let connector = parsed.connector
            requests.runningBuild = .verified {
                NodeCheck.macRunningBuild(token: Platform.Sockets.peerToken(connector), own: Platform.CodeIdentity.ownCdhash(), pins: NodePins.read())
            }
        }
        if rule.mode == .approval {
            let commandLine = ApprovalVoice.commandLineAnchor(nodeRoot: parsed.nodeRoot, own: Platform.CodeIdentity.ownCdhash(), pins: NodePins.read())
            // This server's own coalition, read once here (the node job's): a peer in it is refused (the coalition line).
            let coalition = Platform.Processes.coalition(getpid())
            requests.approval = ApprovalVoice(authenticator: ApprovalVoice.System(timeout: 60), commandLine: commandLine, coalition: coalition,
                                              pins: { NodePins.read() }, own: Platform.CodeIdentity.ownCdhash(),
                                              // The window app the owner named (`set window_app`): read afresh at each `window.pair`.
                                              windowPin: { [weak requests] in requests?.actingPages?.windowApp.flatMap(NodePins.bytes) })
            say("the Mac's rule: Touch ID per state change; the command line's code \(commandLine == nil ? "couldn't be read: no peer is the user's" : "read")"
                + "; this server's coalition \(coalition.map { "\($0)" } ?? "couldn't be read: no peer is the user's")")
        }
        var options = LeadEngine.Options()
        if parsed.node { options.confirmModelRefusal = { LeadModelLaunches.confirmRefusal(model: $0) } }
        options.firstLook = parsed.node || parsed.testFirstLook
        // A held `.user` message is the user's after a restart only when the vault's record holds its action (EN-D9, E6).
        options.userActions = VaultUserActions(client: link.vaultV2)
        // The finished tasks' role sessions end (E7); the user's node's witness reads the machine's test lock, a
        // scratch one's none outside its root.
        options.sweepsRoles = true
        options.lock = parsed.node ? TestLock.standard() : nil
        // The AI summaries' model (Haiku, headless) on the user's node only: a scratch node's engine asks none.
        options.summarize = parsed.node ? NodeSummaries.headless(root: root) : nil
        options.summarizeBatch = parsed.node ? NodeSummaries.headless(root: root, system: BatchSummaryPrompts.system, timeout: ClaudeHeadless.briefingTimeout) : nil
        options.summarizeBrief = parsed.node ? NodeSummaries.headless(root: root, system: BriefingPrompts.system, timeout: ClaudeHeadless.briefingTimeout) : nil
        // A plugin's page for the browser (the wallet's signing page) on a socket the session host holds, as the web's (H1).
        options.pluginBind = .forServer(connector: parsed.connector, note: say)
        // The machine kept awake while a team works, on the user's node only, its root the account's own (on Linux it
        // says why it holds nothing): a scratch node, and a test's server (`--node` under a scratch home, whose root is
        // never the account's: `VibePaths.testRefusal`), never hold an assertion on the Mac they run on.
        options.keepAwake = parsed.node && NodeFolders.isUsersRoot(root, accountHome: VibePaths.accountHome) ? NodeKeepAwake(note: say) : nil
        // The build each lead it starts is started on: one started on another build (before a switch) is restarted on this one.
        options.build = commit == "unknown" ? nil : commit
        let engine = LeadEngine(root: root, nodeRoot: parsed.nodeRoot.map { URL(fileURLWithPath: $0, isDirectory: true) }, link: link,
                                clock: clock, sessions: sessions, options: options, note: say)
        if parsed.node { engine.auditModelProbe = { LeadModelLaunches.probe(model: $0) } }
        requests.engine = engine
        // A pending switch handed over to this server's own build (`PendingSwitches.started`): done, and every lead told
        // (once the link lists them, `tellEveryLead`).
        requests.pendingSwitches.started(running: commit)
        // The exits on the host's end (`watchConnector`, the link gone): a keystroke's records on disk first.
        beforeExit.set {
            engine.recordsWritten()
            engine.keepAwake?.stopAndWait()
        }
        engine.privateNote = sayPrivately
        // The health digest (`NodeHealth`): the engine's queue watched from a thread of its own, its refreshes timed,
        // the server's failing lines kept.
        // A queue left stalled for 120 s ends the server (`NodeHealth.exitStuck`): the host starts it again, the sessions
        // run on.
        let timing = parsed.testStall.map { NodeHealth.Timing(beat: 0.25, stallAfter: 1, exitAfter: $0) } ?? .standard
        let health = NodeHealth(file: root.appendingPathComponent("health.json"), timing: timing, stuck: NodeHealth.exitStuck)
        requests.health = health
        engine.health = health
        heard.set { health.heard($0) }
        health.watch(queue, reads: engine.reads.queue)
        if parsed.testStall != nil {
            testBlocks(root: root, engine: queue, reads: engine.reads.queue)
            let hold = root.appendingPathComponent("test-hold-act").path
            requests.testHoldsAct = { unlink(hold) == 0 }
            let holdReply = root.appendingPathComponent("test-hold-reply").path
            requests.testHoldsReply = { unlink(holdReply) == 0 }
        }
        requests.nodeRoot = parsed.nodeRoot
        // A scratch server's test's longest wait for an ended session to go (`--test-end-wait=`); the user's node keeps 10 s.
        if let wait = parsed.testEndWait { requests.endWait = wait }
        requests.allowList = NodeAllowList.file(root: root, accountHome: VibePaths.accountHome)
        // Where `build.switch` finds the builds: the account's own install folder on the node, a test's on a scratch node.
        requests.installRoot = accountHome.map { NodeFolders.defaultPrefix(accountHome: $0) } ?? parsed.testInstallRoot
        // G3's `update` on the user's Linux node only (a scratch server, and the Mac's, have none): its install,
        // install-node of the build this server's own image is (`/proc/self/exe`, as the command line proves its own) in a
        // scope of the user's manager.
        if parsed.node, !Platform.CodeIdentity.isAvailable, let accountHome,
           case .success(let build) = NodeFolders.installedBuild(executable: "/proc/self/exe", prefix: NodeFolders.defaultPrefix(accountHome: accountHome),
                                                                 program: UpdateInstall.serverProgram) {
            requests.updateInstaller = .script(own: build.folder, scope: UpdateInstall.systemdRun)
        }
        // Check for Updates on the user's node (`UpdateWatch`): a scratch server asks GitHub nothing.
        if parsed.node, let accountHome {
            let updates = UpdateWatch(file: root.appendingPathComponent("update-check.json"), running: commit,
                                      looker: .github(home: accountHome), queue: queue, note: say)
            requests.updates = updates
            updates.start(clock: clock)
        } else if let answers = parsed.testUpdateAnswers {
            // A scratch server's check against a test's answers: on `update.check` only, never on a timer.
            let file = URL(fileURLWithPath: answers)
            requests.updates = UpdateWatch(file: root.appendingPathComponent("update-check.json"),
                                           running: UpdateWatch.Answers.read(file)?.running ?? commit,
                                           looker: .answers(file), queue: queue, note: say)
        }
        // A session's ask of the user (the errands design's slice 1): off unless the build is reviewed and the user set it.
        let errands = queue.sync { Errands.attach(to: requests, engine: engine, clock: clock, note: sayPrivately) }
        // Errands held (their keep untrusted) is a problem the health digest shows, by that event's kind.
        queue.sync { errands.problem = say }
        // A session's text shown to the user (the errands design's slice 1a, in memory): off unless the build is reviewed and
        // the user set it; independent of the errands' gate. An unreviewed build attaches nothing (no sweep, no collector).
        let shows = queue.sync { Shows.attach(to: requests, engine: engine, clock: clock, note: sayPrivately) }
        engine.watchRoom()
        let server = NodeServer(root: root, requests: requests, housekeeping: parsed.testHousekeeping ?? ServerArguments.housekeeping,
                                clock: clock, cgroupRoot: parsed.testCgroupRoot, runnersAbove: runnersAbove,
                                idle: parsed.testIdle.map { NodeServer.Idle(hello: $0, quiet: 2 * $0, every: 0.25) } ?? .standard, note: say)
        // The live protocol and the web (the live plan's I1): the hub on the stores, the Unix socket's `subscribe`, and
        // the loopback listener, off until `vibeswitcher web` (or a live token at rest) wants it.
        let live = NodeLive(requests: requests, sessions: sessions, engine: engine, clock: clock, port: parsed.testWebPort ?? NodeWeb.port,
                            webRoot: parsed.testWebRoot.map { URL(fileURLWithPath: $0, isDirectory: true) }, terminals: parsed.webTerminal,
                            // The tailnet's page (`web --tailnet`) on the user's node only: a scratch server never binds it.
                            tailnet: parsed.node ? TailnetWeb.Options() : nil,
                            // H1: the web's sockets are the session host's, asked for over the connector and held by it
                            // across this server's restarts and its handovers; this server never binds one itself, on
                            // Linux or the Mac (`WebBind.forServer`).
                            bind: .forServer(connector: parsed.connector, note: say), note: say, privately: sayPrivately)
        requests.openWebForAnyone = parsed.testWebPair
        // This node › Reading from your devices: on the user's node with the switch on, the endpoint's control socket
        // (`EndpointReaders`); a scratch server's test names its own endpoint, or a Mac node's gate. Off, nothing is
        // made and the panel says not set up.
        if parsed.node {
            if Readers.gate() == .on { queue.sync { requests.readers = EndpointReaders() } }
        } else if let readers = parsed.testReaders {
            let gate = readers == "mac" ? Readers.Gate.mac : Readers.gate(usersNode: true)
            queue.sync {
                requests.readersGate = gate
                if readers != "mac" { requests.readers = EndpointReaders(path: readers) }
            }
        }
        server.hub = live.hub
        // Node links (the two-node design), on the user's node only and only in a build with them on: the Mac dials
        // linuxhost, its key the checked host's; linuxhost talks to its endpoint. Off, nothing here is made or asked.
        if NodeLinks.usersNode, parsed.node {
            let codes = live.access.liveCodes
            let side: NodeLinkService.Side = Platform.Service.manager == .launchd ? .mac(.usersNode(vault: link.vaultV2)) : .linuxhost(.usersNode())
            var linking = NodeLinkService.Config(side: side, sessions: { [weak sessions] in
                guard let sessions else { return [] }
                return sessions.queue.sync { NodeLinkService.sources(sessions.sessions, prompts: sessions.prompts.values) }
            }, codes: { codes.codes })
            // Its projects and their open cards (the engine's, on its queue), its load and its build: what the peer's
            // card shows beside the sessions (T2).
            let (commit, started) = (requests.commit, Int(requests.startedAt.timeIntervalSince1970))
            linking.facts = { [weak sessions, weak engine] in
                let list = sessions.map { sessions in sessions.queue.sync { sessions.sessions } } ?? []
                let (leads, boards) = engine.map { engine in engine.queue.sync { (Array(engine.leads.leads.values), engine.boards) } } ?? ([], [:])
                return NodeLinkService.facts(leads: leads, boards: boards, sessions: list, home: VibePaths.accountHome, load: NodeLinkService.machineLoad(),
                                             node: .init(system: NodeSummary.System(rawValue: NodeMachine.system), commit: commit, started: started))
            }
            linking.note = say
            // Linuxhost's relayed readers (T3b): the hub behind a screen of their own, every connection on it a
            // `serve.reader`, its frames through `ServeReader`'s masks.
            let relayScreen = WebRequestScreen(live.hub, terminals: false, note: say, privately: sayPrivately, admissionOf: { _ in RelayedReaders.admission })
            let assets = live.assets
            linking.relayed = .init(handler: relayScreen, queue: queue, hello: { [weak requests] in
                requests.map { NodeWire.message($0.webHello(RelayedReaders.admission, assets: assets.build)) }
            }, codes: codes)
            let nodeLink = NodeLinkService(linking)
            queue.sync { requests.nodeLink = nodeLink }
            nodeLink.start()
        }
        link.onWelcome = { hostStartedAt, _ in
            // What `status` says of acting from the page: the vault asked again (a host call, off the queue). When the
            // host (and its vault) started: a page token older than that, which the vault doesn't hold, was forgotten.
            live.acting.hostStarted(at: hostStartedAt)
            live.acting.refreshLater()
            requests.refreshNotes()
            requests.restoreHeldSends()
            errands.welcomed(hostStartedAt: hostStartedAt?.timeIntervalSince1970)
            // The shows' level asked of the vault again (a new host's record may hold another).
            queue.async { shows?.refreshLevel() }
            engine.welcomed()
        }
        // External plugins' cgroups a server before this one left, emptied (`PluginCgroup`): never a live server's.
        PluginCgroup.sweep(note: say)
        link.start()
        sessions.start()
        queue.sync { live.start() }
        do {
            try server.start()
        } catch {
            say("not started: its socket \(server.socketPath) couldn't be made: \(error)")
            exit(1)
        }
        say("started, pid \(getpid()), root \(root.path), socket \(server.socketPath)")
        Retained.keep([link, sessions, requests, server, clock, engine, live])
        dispatchMain()
    }

    /// The host's end of the connector closed (the host gone): the server exits, saying so. Watched on a thread of its
    /// own (`Platform.Sockets.waitUntilPeerHasGone`: on Linux a poll asking for no event, on the Mac a kqueue's end of
    /// file), so a hang-up or an error is all that ends the wait and nothing on the connector is read here
    /// (`HostConnector.connect` reads its replies). A connector that isn't open is watched no more.
    /// What the server's exits on the host's end wait for first (the engine's `recordsWritten`, bounded), once the
    /// engine is made.
    static let beforeExit = Locked<(@Sendable () -> Void)?>(nil)

    /// The exit of a server whose host answers none of its vault calls (`HostLink.onVaultBroken`): EX_IOERR, apart from a traced server's 75. The host
    /// starts it again (`ServerChild`), as after any end.
    static let vaultBrokenExit: Int32 = 74

    static func watchConnector(_ connector: Int32) {
        let thread = Thread {
            guard Platform.Sockets.waitUntilPeerHasGone(connector) else { return }
            say("the session host is gone (its connector closed): exiting")
            beforeExit.get()?()
            exit(0)
        }
        thread.name = "connector-watch"
        thread.start()
    }

    /// A scratch host's test's program (`--test-child`), started once, keeping every descriptor that isn't
    /// close-on-exec as any child would, its stdio /dev/null; not waited for.
    static func startTestChild(_ path: String) {
        var spawn = Platform.Spawn(executable: path, arguments: [path])
        spawn.keep = nil
        spawn.stdin = .path("/dev/null", flags: O_RDONLY)
        spawn.stdout = .path("/dev/null", flags: O_WRONLY)
        if case .failure(let error) = spawn.start() { say("the test child \(path) didn't start (errno \(error.code))") }
    }

    /// A scratch server's test of its watchdog (`--test-stall=`): `<root>/test-block-engine` or `<root>/test-block-reads`
    /// made by the test is removed, and that lane (the engine's queue, the refresh's reads) blocked for good, as a hang
    /// would. Looked for every 0.2 s on a thread of its own, and each block done on the lane itself.
    static func testBlocks(root: URL, engine: DispatchQueue, reads: DispatchQueue) {
        let thread = Thread {
            while true {
                for (name, lane) in [("test-block-engine", engine), ("test-block-reads", reads)] {
                    let trigger = root.appendingPathComponent(name).path
                    guard unlink(trigger) == 0 else { continue }
                    say("a scratch node's test: \(name), blocking that lane for good")
                    lane.async { while true { sleep(60) } }
                }
                usleep(200_000)
            }
        }
        thread.name = "test-blocks"
        thread.start()
    }

    /// What `run` keeps alive for the process's life.
    private enum Retained {
        nonisolated(unsafe) static var objects: [AnyObject] = []
        static func keep(_ list: [AnyObject]) { objects = list }
    }
}
