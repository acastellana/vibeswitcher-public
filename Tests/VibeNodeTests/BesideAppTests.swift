import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode
@testable import VibeHost

/// The node beside the Mac app (the node on the Mac's design, row 14; the user's Q4 (a)). The app keeps running beside
/// the node, and each project is led by one or the other. The node's sessions carry the node's root, so the app's
/// unchanged hook writes their state under the node's root and their tool servers reach the node's host and vault, never
/// the app's. The node's `lead` refuses a project the app leads, and on the Mac its `hooks install`, `hooks remove` and
/// Codex trust are refused outright: the app installs the hooks there. Everything runs on scratch homes: the "app" is a second scratch host, its lead a process named
/// `claude` on that host's terminal, and the account's home a scratch folder given as the user database would give it.
@Suite(.timeLimit(.minutes(10)))
struct BesideAppTests {
    private let scratch = Scratch()

    private struct NoHost: HostDialer {
        func connect(queue: DispatchQueue, patience: TimeInterval) throws -> HostConnection { throw HostLink.Failure("no host in this test") }
    }

    // MARK: The root the node's sessions get

    /// On the Mac the user's node (`~/.vibeswitcher/v2/node`, beside the app's folder) gives its sessions its root, as a
    /// scratch node does. The account's own `~/.vibeswitcher` (the app's folder on the Mac, the user's node on Linux)
    /// gives none, so nothing changes on Linux or for the app's own sessions.
    @Test func theUsersNodeOnTheMacGivesItsSessionsItsRootAndTheAccountsFolderGivesNone() {
        let home = scratch.url("account").path
        let account = URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent(".vibeswitcher", isDirectory: true)
        let node = URL(fileURLWithPath: NodeFolders.nodeRoot(accountHome: home), isDirectory: true)
        let other = scratch.url("scratch-node")
        #expect(NodeFolders.sessionRoot(account, accountHome: home) == nil)
        #expect(NodeFolders.sessionRoot(URL(fileURLWithPath: home + "/./.vibeswitcher/", isDirectory: true), accountHome: home) == nil)
        if Platform.Service.nodeRootIsTheAccountRoot {
            #expect(NodeFolders.sessionRoot(node, accountHome: home) == nil, "Linux: the user's node's root is the account's")
        } else {
            #expect(NodeFolders.sessionRoot(node, accountHome: home) == node.path)
        }
        #expect(NodeFolders.sessionRoot(other, accountHome: home) == other.path)
    }

    /// The lead's environment (`LeadEngine.environment`, which the idle handover's new lead gets too) carries the node's
    /// root for the user's node on a Mac, and the shell plugin's run shells take the same root (`pluginSessionRoot`).
    @Test func theLeadsEnvironmentCarriesTheUsersNodeRootOnTheMac() throws {
        let home = scratch.url("account").path
        let root = URL(fileURLWithPath: NodeFolders.nodeRoot(accountHome: home), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var options = LeadEngine.Options()
        options.accountHome = home
        options.home = home
        let queue = DispatchQueue(label: "beside-app.engine")
        let engine = LeadEngine(root: root, nodeRoot: nil, link: HostLink(dialer: NoHost(), root: root, queue: queue), clock: nil, options: options)
        let launch = LeadLaunch.Prepared(command: "claude", promptFile: "p", mcpFile: "m", settingsFile: "s", environment: ["TMPDIR": "/t"])
        let (environment, plugin) = queue.sync { (engine.environment(launch, program: "/bin/claude"), engine.pluginSessionRoot) }
        let expected = Platform.Service.nodeRootIsTheAccountRoot ? nil : root.path
        #expect(environment[VibePaths.rootVariable] == expected, "\(environment)")
        #expect(plugin == expected)
        #expect(environment["TMPDIR"] == "/t")
    }

    /// The host's rule on its own (`SessionRootSpawn`): with a root, a request that names none gets it, one naming the
    /// same root (however spelled) keeps it, one naming another or an empty root is refused, and the root is never among
    /// the caller's names. With none, the request is as it was. A host gives one only with a server child and off the
    /// account's own folder.
    @Test func theNodesHostSetsItsRootOnEveryRequestAndRefusesAnother() {
        let root = "/n/.vibeswitcher/v2/node"
        let worker = ["TMPDIR": "/t", SessionNote.roleVariable: "worker"]
        let given = SessionRootSpawn.apply(worker, root: root)
        #expect(given == .success(.init(environment: worker.merging([VibePaths.rootVariable: root]) { $1 }, callerNames: Array(worker.keys))))
        let carried = SessionRootSpawn.apply(worker.merging([VibePaths.rootVariable: root + "/./"]) { $1 }, root: root)
        #expect((try? carried.get())?.environment[VibePaths.rootVariable] == root)
        #expect((try? carried.get()).map { Set($0.callerNames) } == Set(worker.keys))
        for other in ["/elsewhere", "", "relative/n/.vibeswitcher/v2/node", "/n/.vibeswitcher"] {
            guard case .failure(let why) = SessionRootSpawn.apply([VibePaths.rootVariable: other], root: root) else {
                Issue.record("\(other.isEmpty ? "an empty root" : other) was taken"); continue
            }
            #expect(why.description.hasPrefix("A session of this node starts under its root \(root)"), "\(why)")
        }
        #expect(SessionRootSpawn.apply(worker, root: nil) == .success(.init(environment: worker, callerNames: Array(worker.keys))))
        let home = scratch.url("account").path
        let account = URL(fileURLWithPath: home + "/.vibeswitcher", isDirectory: true)
        let node = URL(fileURLWithPath: NodeFolders.nodeRoot(accountHome: home), isDirectory: true)
        #expect(SessionRootSpawn.root(account, hasServer: true, accountHome: home) == nil, "the account's own folder")
        #expect(SessionRootSpawn.root(node, hasServer: false, accountHome: home) == nil, "no server child: not a node's host")
        #expect(SessionRootSpawn.root(node, hasServer: true, accountHome: home)
                == (Platform.Service.nodeRootIsTheAccountRoot ? nil : node.path))
    }

    /// A node's host off the account's folder gives every session its root, whoever asks and whatever the request left
    /// out (the review of b4's I1): a session started with no root gets it; one asking for another root is refused and
    /// nothing starts. A worker and a verifier started as the stock tool server starts them (their launch built by
    /// `LeadLaunch.prepare`, with the toolset's heavy-slot names; with the root and without it, as an older and the
    /// current tool server send them) bind under `floor_verifier_different`: the host's record of the caller's names,
    /// which the vault's bind takes (`WorkerLaunch.Seen`), holds no root, and the bind's check of those facts passes.
    @Test func theNodesHostGivesEverySessionItsRootAndItsWorkersStillBindUnderTheFloor() async throws {
        let nodeRoot = try scratch.shortFolder("bnr").appendingPathComponent("node", isDirectory: true)
        try FileManager.default.createDirectory(at: nodeRoot, withIntermediateDirectories: true)
        let host = try NodeTestHost(scratch, macApp: true, sessionRoot: nodeRoot.path)
        defer { host.stop() }

        // A session asking for none (as a live session asking for a child, or the stock tool server): it gets the root.
        let seen = host.folder.appendingPathComponent("seen")
        _ = try await host.spawn("printf '%s' \"$VIBESWITCHER_HOME\" > \(FakeClaude.quoted(seen.path)).part && mv \(FakeClaude.quoted(seen.path)).part \(FakeClaude.quoted(seen.path))")
        try #require(await eventually(timeout: 120) { FileManager.default.fileExists(atPath: seen.path) }, "the session never ran")
        #expect((try? String(contentsOf: seen, encoding: .utf8)) == nodeRoot.path)

        // Another root: refused, nothing started.
        let before = try host.sessions().count
        for other in ["/elsewhere", ""] {
            let request = SpawnRequest(cwd: host.home.path, command: "true", env: [VibePaths.rootVariable: other], cols: 80, rows: 24,
                                       keepShell: false, label: "Other", agent: nil)
            let reply = try await offPool { [socket = host.socket, key = host.appKey] in try HostCall.request(.spawn(request), socket: socket, appKey: key, timeout: 60) }
            guard case .error(let why) = reply else { Issue.record("a spawn naming \(other.isEmpty ? "an empty root" : other) started: \(reply)"); continue }
            #expect(why.contains("starts under its root \(nodeRoot.path)"), "\(why)")
        }
        #expect(try host.sessions().count == before)

        // Workers and verifiers as the stock tool server starts them, judged as the bind judges them under the floor.
        let repo = host.folder.appendingPathComponent("repo").path
        let leads = host.folder.appendingPathComponent("leads")
        try FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: leads, withIntermediateDirectories: true)
        let launches = LeadVault(folder: leads) { _ in .ok }
        let toolset = [TestLock.slotsVariable: "1", TestLock.timeoutVariable: "60", TestLock.stallVariable: "60"]
        for role in [LeadLaunch.Role.worker, .verifier] {
            for withRoot in [false, true] {
                let name = "\(role.rawValue)-\(withRoot)"
                let prepared = try LeadLaunch.prepare(role: role, root: repo, task: "t", base: "claude", prompt: "p", start: "Go", server: "/s",
                                                      name: name, model: "claude-opus-5-5", folder: launches.runFolder(root: repo, name: name),
                                                      temporary: host.folder.appendingPathComponent("tmp"), home: host.home.path)
                var env = prepared.environment.merging(toolset) { $1 }
                if withRoot { env[VibePaths.rootVariable] = nodeRoot.path }
                let session = try await host.spawn("true", label: name, agent: "claude", env: env)
                let names = try #require(host.server.queue.sync { host.server.sessions[session.id]?.requestEnvironmentNames }, "\(name): no record")
                #expect(!names.contains(VibePaths.rootVariable), "\(name): the host counted its own root as the caller's: \(names)")
                let facts = WorkerLaunch.bindFacts(seen: .init(command: prepared.command, environmentNames: names), home: host.home.path, limit: 60)
                let why = RoleLaunchCheck.refusal(facts, agent: .claude, role: role, digest: prepared.settingsDigest, root: repo, lead: leads)
                #expect(why == nil, "\(name): \(why ?? "")")
            }
        }
    }

    // MARK: The node's agent selection

    /// On the Mac a node's tool server starts its workers and verifiers with the program the node resolved and gave its
    /// lead (`VIBESWITCHER_CLAUDE`), never with a command from the app's settings (the review of b4's I4): a
    /// `claudeCommand` set for the app's windows isn't read at all in a node's session, with or without the variable.
    /// The app's own sessions read their settings as before, and Linux too.
    @Test func aNodesToolServerNeverTakesItsRolesCommandFromTheAppsSettings() {
        let home = scratch.url("account").path
        // The simulated Mac's node root, explicitly (on Linux `NodeFolders.nodeRoot` is the account's own folder).
        let node = home + "/.vibeswitcher/v2/node"
        let presets = scratch.url("presets.json")
        let asked = Locked<[String]>([])
        let appSettings = { (key: String) -> String? in
            asked.mutate { $0.append(key) }
            return key == "claudeCommand" ? "/app/claude-wrapper --app" : "/app/codex-wrapper"
        }
        func command(_ agent: Agent, _ environment: [String: String], mac: Bool = true) -> String? {
            RoleProgram.command(agent, root: "/repo", environment: environment, accountHome: home, mac: mac, presetsFile: presets, preference: appSettings)
        }
        let nodeSession = [VibePaths.rootVariable: node, RoleProgram.variable: "/opt/claude/2.1.400"]
        #expect(command(.claude, nodeSession) == RecentProjects.shellQuote("/opt/claude/2.1.400"))
        #expect(command(.claude, [VibePaths.rootVariable: node]) == "claude", "no variable: the default, not the app's")
        // The Mac's user's node's Codex roles start as v1's do (bare `codex`); on Linux that folder is a scratch node's,
        // whose Codex roles start by its stand-in (`RoleProgram.scratchCodex`).
        #expect(command(.codex, nodeSession) == (Platform.CodeIdentity.isAvailable ? "codex" : RecentProjects.shellQuote(node + "/v2/test/codex")))
        #expect(asked.value.isEmpty, "a node's session read the app's settings: \(asked.value)")
        #expect(RoleProgram.isNodeSession(environment: nodeSession, accountHome: home))
        // The app's own sessions on the Mac: its settings, as before (and the variable isn't theirs).
        #expect(command(.claude, [RoleProgram.variable: "/opt/claude/2.1.400"])?.hasPrefix("/app/claude-wrapper") == true)
        #expect(command(.claude, [VibePaths.rootVariable: home + "/.vibeswitcher"])?.hasPrefix("/app/claude-wrapper") == true)
        // Linux: the lead's program for Claude, the settings for Codex, as before.
        asked.value = []
        #expect(command(.claude, [RoleProgram.variable: "/opt/claude/2.1.400"], mac: false) == RecentProjects.shellQuote("/opt/claude/2.1.400"))
        #expect(command(.codex, [:], mac: false)?.hasPrefix("/app/codex-wrapper") == true)
    }

    /// The vault's binder counts a test's stand-in (`<root>/v2/test/claude`) as an agent only on a scratch node: never on
    /// the user's node, whose root on the Mac is `~/.vibeswitcher/v2/node`, nor on the account's own folder (the review
    /// of b4's I4). The binder and the node's preflight share one definition of the user's root.
    @Test func theVaultTakesScratchStandInsOnlyOnAScratchNode() {
        let home = scratch.url("account").path
        let users = URL(fileURLWithPath: NodeFolders.nodeRoot(accountHome: home), isDirectory: true)
        let account = URL(fileURLWithPath: home + "/.vibeswitcher", isDirectory: true)
        let other = scratch.url("scratch-node")
        #expect(WorkerLaunch.nodeLinks(root: users, accountHome: home).isEmpty, "the user's node took stand-ins")
        #expect(WorkerLaunch.nodeLinks(root: URL(fileURLWithPath: users.path + "/./", isDirectory: true), accountHome: home).isEmpty)
        #expect(WorkerLaunch.nodeLinks(root: account, accountHome: home).isEmpty)
        #expect(WorkerLaunch.nodeLinks(root: other, accountHome: home)[.claude] == [other.appendingPathComponent("v2/test/claude").path])
        for root in [users, account, other] {
            #expect(VibePaths.isUsersRoot(root, accountHome: home) == NodeFolders.isUsersRoot(root, accountHome: home))
        }
        #expect(NodePreflight.claudeLink(root: users, accountHome: home) == home + "/.local/bin/claude")
    }

    // MARK: The app's hook, run in a node's session

    /// The hook's state as a session runs it: the built `vibeswitcher-hook` started as a session of a scratch host
    /// (its own terminal, as Claude Code runs it under a session), its HOME the scratch account's, with
    /// `VIBESWITCHER_HOME` as the node gives it, or none (the app's own sessions). Waits on the state file it writes.
    private func runHook(on host: NodeTestHost, rootVariable: String?, payload: URL) async throws -> HostSession {
        let hook = builtProducts.appendingPathComponent("vibeswitcher-hook").path
        let line = "\(FakeClaude.quoted(hook)) claude < \(FakeClaude.quoted(payload.path))"
        let request = SpawnRequest(cwd: host.home.path, command: line, env: rootVariable.map { [VibePaths.rootVariable: $0] } ?? [:],
                                   cols: 100, rows: 40, keepShell: false, label: "Hook", agent: nil)
        let reply = try await offPool { [socket = host.socket, key = host.appKey] in try HostCall.request(.spawn(request), socket: socket, appKey: key, timeout: 60) }
        guard case .spawned(let session) = reply else { throw HostCall.Failure(description: "the scratch host didn't start the hook: \(reply)") }
        return session
    }

    private static func states(in root: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("state").path)) ?? []).filter { $0.hasSuffix(".json") }
    }

    /// In a node's session (its root carried) the app's unchanged hook writes the session's state under the node's root
    /// and nothing under the app's folder; in one of the app's (no variable) it writes under the app's folder, as it
    /// always did. On Linux the node's root is the account's folder, so both land there.
    @Test func theHookInANodesSessionWritesUnderTheNodesRootAndNothingInTheAppsFolder() async throws {
        let host = try NodeTestHost(scratch, macApp: true)
        defer { host.stop() }
        let account = host.home.path
        let app = host.home.appendingPathComponent(".vibeswitcher", isDirectory: true)
        let node = URL(fileURLWithPath: NodeFolders.nodeRoot(accountHome: account), isDirectory: true)
        let payload = host.folder.appendingPathComponent("payload.json")
        try JSONSerialization.data(withJSONObject: ["hook_event_name": "UserPromptSubmit", "session_id": "beside-1", "cwd": host.home.path, "prompt": "hi"])
            .write(to: payload)
        let carried = NodeFolders.sessionRoot(node, accountHome: account)
        #expect(carried == (Platform.Service.nodeRootIsTheAccountRoot ? nil : node.path))

        _ = try await runHook(on: host, rootVariable: carried, payload: payload)
        try #require(await eventually(timeout: 120) { !Self.states(in: node).isEmpty }, "no state under the node's root \(node.path)")
        if !Platform.Service.nodeRootIsTheAccountRoot {
            #expect(Self.states(in: app).isEmpty, "the hook wrote in the app's folder: \(Self.states(in: app))")
            // The app's own session: no variable, the app's folder, as before.
            _ = try await runHook(on: host, rootVariable: nil, payload: payload)
            try #require(await eventually(timeout: 120) { !Self.states(in: app).isEmpty }, "no state under the app's folder \(app.path)")
        }
    }

    // MARK: The node's tool server

    /// A Unix socket listening at `path` (a stand-in host): what connects to it, and what it sent first.
    final class Listener: @unchecked Sendable {
        let path: String
        let fd: Int32

        init(_ path: String) throws {
            self.path = path
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            fd = Platform.Sockets.makeSocket(type: Platform.Sockets.stream)
            guard fd >= 0, let address = Platform.Sockets.unixAddress(path),
                  Platform.Sockets.bindOwnerOnly(fd, to: address, path: path, mode: 0o600) == nil, listen(fd, 8) == 0 else {
                throw HostCall.Failure(description: "no listener at \(path)")
            }
        }

        deinit { Sys.close(fd) }

        /// Whether a connection waits to be accepted now (no wait).
        var hasPending: Bool {
            var entry = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            return poll(&entry, 1, 0) > 0
        }

        /// The first connection within `timeout`, and what it sent until `marker` showed (or 10 s went by); nil: none came.
        func firstConnection(timeout: TimeInterval, marker: String) async -> String? {
            await offPool { [fd] () -> String? in
                var entry = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                guard poll(&entry, 1, Int32(timeout * 1000)) > 0 else { return nil }
                let client = accept(fd, nil, nil)
                guard client >= 0 else { return nil }
                defer { Sys.close(client) }
                var received = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                var patience = Patience(10)
                while patience.lasts(), !String(decoding: received, as: UTF8.self).contains(marker) {
                    var wait = pollfd(fd: client, events: Int16(POLLIN), revents: 0)
                    guard poll(&wait, 1, 1000) >= 0 else { break }
                    guard wait.revents != 0 else { continue }
                    let count = read(client, &buffer, buffer.count)
                    guard count > 0 else { break }
                    received.append(buffer, count: count)
                }
                return String(decoding: received, as: UTF8.self)
            }
        }
    }

    /// The built `vibeswitcher-mcp`, started with a node session's environment (the scratch account's HOME and the
    /// variable the node gives it), asks its host's vault at its start (`whoami`): that call reaches a host at the
    /// node's root, `<node root>/host.sock`, and none at the app's `<home>/.vibeswitcher/host.sock`.
    @Test func theNodesToolServerAsksTheNodesHostAndVaultNeverTheApps() async throws {
        let account = try scratch.shortFolder("bsa")
        let home = account.path
        let node = URL(fileURLWithPath: NodeFolders.nodeRoot(accountHome: home), isDirectory: true)
        let appSocket = home + "/.vibeswitcher/host.sock"
        let nodeSocket = node.appendingPathComponent("host.sock").path
        let atNode = try Listener(nodeSocket)
        let atApp: Listener? = nodeSocket == appSocket ? nil : try Listener(appSocket)
        let repo = account.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

        var environment = ["HOME": home, "PATH": "/usr/bin:/bin", "TMPDIR": account.appendingPathComponent("tmp").path]
        environment[VibePaths.rootVariable] = NodeFolders.sessionRoot(node, accountHome: home)
        try FileManager.default.createDirectory(atPath: environment["TMPDIR"]!, withIntermediateDirectories: true)
        var spawn = Platform.Spawn(executable: builtProducts.appendingPathComponent("vibeswitcher-mcp").path,
                                   arguments: ["vibeswitcher-mcp", "--role", "lead", "--root", repo.path])
        spawn.environment = environment.map { "\($0.key)=\($0.value)" }
        var input: [Int32] = [-1, -1]
        try #require(Sys.pipeClosedOnExec(&input) == 0)
        spawn.stdin = .descriptor(input[0])
        spawn.stdout = .path("/dev/null", flags: O_WRONLY)
        spawn.stderr = .path("/dev/null", flags: O_WRONLY)
        let pid = try spawn.start().get()
        Sys.close(input[0])
        defer {
            Sys.close(input[1])
            var status: Int32 = 0
            kill(pid, SIGKILL); waitpid(pid, &status, 0)
        }
        // Its first host call is the vault's, after its hello naming it.
        let sent = await atNode.firstConnection(timeout: 120, marker: "vibeswitcher-mcp")
        #expect(sent?.contains("vibeswitcher-mcp") == true, "the tool server never asked \(nodeSocket): \(sent ?? "no connection")")
        if let atApp { #expect(!atApp.hasPending, "the tool server asked the app's host at \(appSocket)") }
    }

    // MARK: `lead` beside the app

    /// The rule on its own (the review of b4's I2): a tool server started for the project (`--role … --root ROOT`,
    /// however the root is spelled) or an agent whose tool config is in the app's run folder for the project, outside
    /// this node's own live sessions, is another VibeSwitcher's team. The same under one of this node's sessions, a tool
    /// server for another project, an agent with another project's config and a plain `claude` on a terminal aren't
    /// (an unrelated agent no longer makes a false refusal). Nothing of the board is read: no board names or hides a
    /// lead. With the table unread or this node's sessions unknown, it can't be told, which refuses.
    @Test func anotherTeamIsToldByItsProcessesNotTheBoardAndUnknownRefuses() throws {
        let repo = scratch.url("repo")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        let root = repo.path
        let appRoot = scratch.url("account/.vibeswitcher").path
        let run = appRoot + "/lead/run/\(LeadVault.key(root))/lead-repo/mcp.json"
        let otherRun = appRoot + "/lead/run/\(LeadVault.key("/elsewhere"))/lead-elsewhere/mcp.json"
        func info(_ pid: Int32, parent: Int32 = 1, tty: String? = "ttys009", comm: String = "claude", agent: Agent? = nil) -> ProcInfo {
            ProcInfo(pid: pid, ppid: parent, tty: tty, comm: comm, startTime: Date(), agent: agent)
        }
        let session = HostSession(id: UUID(), tty: "ttys001", childPID: 100, cwd: root, command: nil, label: "Lead · repo", agent: "claude",
                                  title: "", startedAt: Date(), cols: 80, rows: 24, exit: nil)
        // 100: this node's lead session (its agent 101, its tool server 102); 200: the app's lead agent, 201 its tool server.
        let table: [Int32: ProcInfo] = [100: info(100, tty: "ttys001", comm: "zsh"), 101: info(101, parent: 100, tty: "ttys001", agent: .claude),
                                        102: info(102, parent: 101, tty: "ttys001", comm: "vibeswitcher-mcp"),
                                        200: info(200, agent: .claude), 201: info(201, parent: 200, comm: "vibeswitcher-mcp"),
                                        300: info(300, tty: "ttys012", agent: .claude)]
        var argv: [Int32: [String]] = [101: ["claude", "--mcp-config", "/n/run/mcp.json"], 102: ["vibeswitcher-mcp", "--keeper", "--role", "lead", "--root", root],
                                       200: ["claude", "--mcp-config", run], 201: ["vibeswitcher-mcp", "--keeper", "--role", "lead", "--root", root + "/./"],
                                       300: ["claude", "--model", "opus"]]
        func find(_ table: [Int32: ProcInfo]?, own: [HostSession]? = [session]) -> LeadBeside.Finding {
            LeadBeside.otherTeam(root: root, processes: table, own: own, appRoot: appRoot) { argv[$0] ?? [] }
        }
        #expect(find(table) == .other(pid: 200, tty: "ttys009", what: "an agent of the app's team"))
        // The app's tool server alone (its agent's config elsewhere, or restarting): still told.
        argv[200] = ["claude", "--mcp-config", otherRun]
        #expect(find(table) == .other(pid: 201, tty: "ttys009", what: "a lead's tool server"))
        // Only this node's own team, a tool server for another project, a plain agent: nobody.
        argv[201] = ["vibeswitcher-mcp", "--keeper", "--role", "worker", "--root", "/elsewhere"]
        #expect(find(table) == .nobody)
        // This node's sessions unknown, or the table unread: can't be told.
        guard case .unknown = find(table, own: nil) else { Issue.record("own sessions unknown: not refused"); return }
        guard case .unknown = find(nil) else { Issue.record("the table unread: not refused"); return }
        // Its own session ended: its old processes are no longer its own.
        let ended = HostSession(id: session.id, tty: "ttys001", childPID: 100, cwd: root, command: nil, label: "Lead · repo", agent: "claude",
                                title: "", startedAt: Date(), cols: 80, rows: 24, exit: HostSession.Exit(status: 0, at: Date()))
        #expect(find(table, own: [ended]) == .other(pid: 102, tty: "ttys001", what: "a lead's tool server"))
        #expect(LeadBeside.refusal(project: "repo", .nobody) == nil)
        #expect(LeadBeside.refusal(project: "repo", .other(pid: 201, tty: "ttys009", what: "a lead's tool server"))?
            .hasPrefix("the VibeSwitcher app (or another VibeSwitcher) leads repo on this Mac") == true)
        #expect(LeadBeside.refusal(project: "repo", .unknown("x"))?.hasPrefix("can't tell whether the VibeSwitcher app leads repo") == true)
        // On where the node's root is beside the app's: the Mac, never Linux.
        #expect(LeadBeside.enabled == !Platform.Service.nodeRootIsTheAccountRoot)
    }

    /// The node's `lead` on a project whose team runs under the app (a second scratch host here: its session a process
    /// started as the app's lead's tool server is, `--role lead --root ROOT`) is refused in words naming the app, and
    /// nothing starts, whatever the board says: cleared, as an edit would hide the lead. A board naming an ended app
    /// lead (its pid gone) refuses nothing. Once the app's team ends, nobody leads the project, and the start goes on past
    /// the rule to the lead's launch (here refused for the missing build folder, which no start before reaches). With
    /// the process table unreadable the start is refused as "can't tell".
    @Test func leadRefusesAProjectTheAppLeadsAndGoesOnOnceNobodyLeadsIt() async throws {
        let nodeHost = try NodeTestHost(scratch, macApp: true)
        defer { nodeHost.stop() }
        let appHost = try NodeTestHost(scratch, macApp: true)
        defer { appHost.stop() }
        let repo = nodeHost.folder.appendingPathComponent("repo", isDirectory: true)
        try await scratchRepository(repo)
        let root = repo.resolvingSymlinksInPath().path
        // The app's lead's tool server, as its launch starts it (the shell stays: `; :` keeps it from exec'ing sleep).
        let lead = try await appHost.spawn("exec /bin/sh -c 'sleep 600; :' vibeswitcher-mcp --keeper --role lead --root \(FakeClaude.quoted(root))",
                                           cwd: root, label: "Lead · repo", agent: "claude")
        var server: Int32?
        try #require(await eventually(timeout: 120) {
            server = ProcessTable.trySnapshot()?.values.first { info in
                info.tty == lead.tty && Platform.Processes.arguments(info.pid).contains("--role")
            }?.pid
            return server != nil
        }, "the app's tool server never ran on \(lead.tty)")
        let pid = try #require(server)
        // The board says nothing of it (cleared: an edit hides nothing).
        try BoardStore(root: root).prepare()
        try BoardStore(root: root).update { board in
            board.leadSession = nil
            board.leadPid = nil
            board.leadTTY = nil
        }

        let fake = try FakeClaude.install(in: nodeHost.folder.appendingPathComponent("fake", isDirectory: true))
        let claudeLink = nodeHost.folder.appendingPathComponent("claude-link").path
        try FileManager.default.createSymbolicLink(atPath: claudeLink, withDestinationPath: fake.launcher.path)
        let readable = Locked(true)
        var options = LeadEngine.Options()
        options.claudeLink = claudeLink
        options.answersTrust = false
        options.home = nodeHost.home.path
        // The Mac's rule, on Linux too (where no app runs, so it's off there by default): the wiring is the same.
        options.beside = LeadBeside.Look(enabled: true, processes: { readable.value ? ProcessTable.trySnapshot() : nil })
        let queue = DispatchQueue(label: "beside-app.lead")
        let link = HostLink(dialer: nodeHost.dialer, root: nodeHost.root, queue: queue)
        let engine = LeadEngine(root: nodeHost.root, nodeRoot: nil, link: link, clock: nil, options: options)
        link.onWelcome = { _, _ in engine.welcomed() }
        let spawned = Locked(0)
        queue.sync { engine.spawning = { _ in spawned.mutate { $0 += 1 } } }
        link.start()
        try #require(await eventually(timeout: 60) { queue.sync { link.state == .connected } })
        func start() async -> LeadEngine.StartOutcome {
            let answer = Locked<LeadEngine.StartOutcome?>(nil)
            engine.startLead(folder: root, goal: nil, takeHead: false, replace: false) { answer.value = $0 }
            _ = await eventually(timeout: 180) { answer.value != nil }
            return answer.value ?? .refused("the test: no answer to the start in 180 s")
        }

        let refused = await start()
        guard case .refused(let why) = refused else { Issue.record("not refused: \(refused)"); return }
        #expect(why.hasPrefix("the VibeSwitcher app (or another VibeSwitcher) leads repo on this Mac"), "\(why)")
        #expect(why.contains("pid \(pid)") && why.contains(lead.tty), "\(why)")
        #expect(spawned.value == 0)
        #expect(((try? nodeHost.sessions()) ?? []).isEmpty, "the node started a session")

        // The app's team ends; the board still names a lead of the app's (ended): nobody leads the project.
        _ = try await offPool { [socket = appHost.socket, key = appHost.appKey] in try HostCall.request(.kill(id: lead.id), socket: socket, appKey: key, timeout: 30) }
        try #require(await eventually(timeout: 120) { ProcessTable.trySnapshot()?[pid] == nil }, "the app's tool server didn't end")
        try BoardStore(root: root).update { board in
            board.leadSession = lead.id.uuidString
            board.leadPid = pid
            board.leadTTY = lead.tty
        }
        // The table unreadable: can't tell, refused.
        readable.value = false
        let blind = await start()
        guard case .refused(let unknown) = blind else { Issue.record("not refused with the table unread: \(blind)"); return }
        #expect(unknown.hasPrefix("can't tell whether the VibeSwitcher app leads repo"), "\(unknown)")
        readable.value = true
        // "Can't tell" from what the Mac's other processes do meanwhile is tried again, as the refusal asks.
        let next = await pastCantTell(start)
        guard case .refused(let later) = next else { Issue.record("expected the launch's own refusal: \(next)"); return }
        #expect(!later.contains("leads repo"), "\(later)")
        #expect(later.contains("--node-root"), "the start didn't go on to the lead's launch: \(later)")
    }

    /// The lead claim (`LeadClaims`, the lead's ask after the review of B4's I2): one exclusive `flock` per project in a
    /// folder every VibeSwitcher of the account shares, taken before a lead starts and held while it runs. Two scratch
    /// nodes here, on two scratch hosts and one claims folder: node B's lead runs on the project (its session, the claim
    /// taken as a server started anew takes it for its running leads), so node A's `lead` is refused in words naming the
    /// claim, though no process of B's looks like a team. Once B's lead ends, B lets the claim go, A's start goes on (to
    /// the launch's own refusal here), and A, left with no lead, lets it go too: a third holder takes it. A claim file
    /// that can't be opened refuses the start (fails closed).
    @Test func twoNodesNeverBothHoldOneProjectsLeadClaim() async throws {
        let hostA = try NodeTestHost(scratch, macApp: true)
        defer { hostA.stop() }
        let hostB = try NodeTestHost(scratch, macApp: true)
        defer { hostB.stop() }
        let repo = hostA.folder.appendingPathComponent("repo", isDirectory: true)
        try await scratchRepository(repo)
        let root = repo.resolvingSymlinksInPath().path
        let folder = scratch.url("lead-claims")
        let fake = try FakeClaude.install(in: hostA.folder.appendingPathComponent("fake", isDirectory: true))
        let claudeLink = hostA.folder.appendingPathComponent("claude-link").path
        try FileManager.default.createSymbolicLink(atPath: claudeLink, withDestinationPath: fake.launcher.path)
        func engine(on host: NodeTestHost, claims: LeadClaims, label: String) async throws -> (LeadEngine, HostLink) {
            var options = LeadEngine.Options()
            options.claudeLink = claudeLink
            options.answersTrust = false
            options.home = host.home.path
            options.beside = LeadBeside.Look(enabled: true, processes: { ProcessTable.trySnapshot() })
            options.claims = claims
            let queue = DispatchQueue(label: "beside-app.claims.\(label)")
            let link = HostLink(dialer: host.dialer, root: host.root, queue: queue)
            let engine = LeadEngine(root: host.root, nodeRoot: nil, link: link, clock: nil, options: options)
            link.onWelcome = { _, _ in engine.welcomed() }
            link.start()
            try #require(await eventually(timeout: 60) { queue.sync { link.state == .connected } })
            return (engine, link)
        }
        let claimsA = LeadClaims(folder: folder), claimsB = LeadClaims(folder: folder)
        let (a, linkA) = try await engine(on: hostA, claims: claimsA, label: "a")
        let (b, linkB) = try await engine(on: hostB, claims: claimsB, label: "b")
        _ = b
        func start() async -> LeadEngine.StartOutcome {
            let answer = Locked<LeadEngine.StartOutcome?>(nil)
            a.startLead(folder: root, goal: nil, takeHead: false, replace: false) { answer.value = $0 }
            _ = await eventually(timeout: 180) { answer.value != nil }
            return answer.value ?? .refused("the test: no answer to the start in 180 s")
        }

        // Node B's lead runs on the project: B holds its claim.
        let lead = try await hostB.spawn("exec sleep 600", cwd: root, label: "Lead · repo", agent: "claude")
        try #require(await eventually(timeout: 120) { linkB.queue.sync { claimsB.projects.contains(root) } }, "node B never took the claim of its running lead")
        let refused = await start()
        guard case .refused(let why) = refused else { Issue.record("not refused: \(refused)"); return }
        #expect(why.hasPrefix("another VibeSwitcher (the app or another node) holds the lead's claim on repo"), "\(why)")
        #expect(((try? hostA.sessions()) ?? []).isEmpty, "node A started a session")
        #expect(linkA.queue.sync { claimsA.projects.isEmpty })

        // B's lead ends: B lets the claim go, and A's start goes on past it.
        _ = try await offPool { [socket = hostB.socket, key = hostB.appKey] in try HostCall.request(.kill(id: lead.id), socket: socket, appKey: key, timeout: 30) }
        try #require(await eventually(timeout: 120) { linkB.queue.sync { claimsB.projects.isEmpty } }, "node B kept the claim of its ended lead")
        let next = await pastCantTell(start)
        guard case .refused(let later) = next else { Issue.record("expected the launch's own refusal: \(next)"); return }
        #expect(!later.contains("claim"), "\(later)")
        #expect(later.contains("--node-root"), "the start didn't go on to the lead's launch: \(later)")
        #expect(linkA.queue.sync { claimsA.projects.isEmpty }, "node A kept the claim of a start that left no lead")
        let third = LeadClaims(folder: folder)
        #expect(third.take(root) == nil, "the claim stayed held")
        third.release(root)

        // A claim file that can't be opened: refused, failing closed.
        let blocked = LeadClaims(folder: scratch.url("blocked-claims"))
        try FileManager.default.createDirectory(at: blocked.file(root), withIntermediateDirectories: true)
        #expect(blocked.take(root)?.hasPrefix("the lead's claim on repo couldn't be taken") == true)
    }

    /// A node engine on `host` with the Mac's rule on (`beside`), the lead claims `claims` (else the engine's own), a fake
    /// `claude`, and what it notes kept in `notes`; connected.
    private func besideEngine(on host: NodeTestHost, beside: LeadBeside.Look, claims: LeadClaims? = nil, notes: Locked<[String]>? = nil,
                              label: String) async throws -> (LeadEngine, HostLink) {
        let fake = try FakeClaude.install(in: host.folder.appendingPathComponent("fake-\(label)", isDirectory: true))
        let claudeLink = host.folder.appendingPathComponent("claude-link-\(label)").path
        try FileManager.default.createSymbolicLink(atPath: claudeLink, withDestinationPath: fake.launcher.path)
        var options = LeadEngine.Options()
        options.claudeLink = claudeLink
        options.answersTrust = false
        options.home = host.home.path
        options.beside = beside
        options.claims = claims
        let queue = DispatchQueue(label: "beside-app.\(label)")
        let link = HostLink(dialer: host.dialer, root: host.root, queue: queue)
        let engine = LeadEngine(root: host.root, nodeRoot: nil, link: link, clock: nil, options: options) { line in notes?.mutate { $0.append(line) } }
        link.onWelcome = { _, _ in engine.welcomed() }
        link.start()
        try #require(await eventually(timeout: 60) { queue.sync { link.state == .connected } })
        return (engine, link)
    }

    /// `start` asked again while it answers "can't tell" (what the Mac's other processes do meanwhile, a busy Mac's
    /// short-lived ones: the refusal says to try again), for up to 180 s: what it answered last.
    private func pastCantTell(_ start: () async -> LeadEngine.StartOutcome) async -> LeadEngine.StartOutcome {
        var patience = Patience(180)
        var last = await start()
        while patience.lasts(), case .refused(let why) = last, why.hasPrefix("can't tell") {
            last = await start()
        }
        return last
    }

    /// `engine`'s `lead` on `root` and what it answered.
    private func startLead(_ engine: LeadEngine, _ root: String, replace: Bool = false) async -> LeadEngine.StartOutcome {
        let answer = Locked<LeadEngine.StartOutcome?>(nil)
        engine.startLead(folder: root, goal: nil, takeHead: false, replace: replace) { answer.value = $0 }
        _ = await eventually(timeout: 180) { answer.value != nil }
        return answer.value ?? .refused("the test: no answer to the start in 180 s")
    }

    /// The review of B4's fix, I2 (a): a process whose command line couldn't be read whole is never passed over: the
    /// look can't tell, which refuses. Before, an empty read was skipped, so a team that ended between the table's read
    /// and its own (its replacement not in the table) read as nobody.
    @Test func aCommandLineThatCouldntBeReadWholeCantTell() {
        let root = scratch.url("repo").path
        let appRoot = scratch.url("account/.vibeswitcher").path
        let table: [Int32: ProcInfo] = [500: ProcInfo(pid: 500, ppid: 1, tty: "ttys009", comm: "claude", startTime: Date(), agent: .claude),
                                        501: ProcInfo(pid: 501, ppid: 1, tty: nil, comm: "zsh", startTime: Date(), agent: nil)]
        let argv: [Int32: [String]] = [501: ["zsh", "-l"]]
        guard case .unknown(let why) = LeadBeside.otherTeam(root: root, processes: table, own: [], appRoot: appRoot, arguments: { argv[$0] ?? [] }) else {
            Issue.record("a command line unread was passed over")
            return
        }
        #expect(why.contains("500"), "\(why)")
    }

    /// The review of B4's fix, I2 (a), through the node's `lead`, with the table read twice: a team process that starts
    /// while the table is read (in each look's second read only) is read and refuses the start in words naming the app;
    /// a process still there whose command line can't be read makes it "can't tell", refused, nothing started; a listed
    /// process gone before its read (no such pid) runs nothing and is passed over. With the table as it is, 20 starts
    /// during this run (the Mac's other processes and the parallel tests starting and ending) all go on past the rule (to
    /// the launch's own refusal here): none answers "can't tell".
    @Test func aProcessThatStartsWhileTheTableIsReadIsSeenAndAnUnreadOneCantTell() async throws {
        let nodeHost = try NodeTestHost(scratch, macApp: true)
        defer { nodeHost.stop() }
        let otherHost = try NodeTestHost(scratch, macApp: true)
        defer { otherHost.stop() }
        let repo = nodeHost.folder.appendingPathComponent("repo", isDirectory: true)
        try await scratchRepository(repo)
        let root = repo.resolvingSymlinksInPath().path
        // A process of the account's that isn't this node's, read as the mode says.
        let other = try await otherHost.spawn("exec sleep 600", cwd: root, label: "Other")
        try #require(await eventually(timeout: 120) { Platform.Processes.arguments(other.childPID).first == "sleep" }, "the other process never ran")
        let mode = Locked("appears"), calls = Locked(0)
        let gone = ProcInfo(pid: Int32.max - 7, ppid: 1, tty: "ttys009", comm: "claude", startTime: Date(), agent: .claude)
        let team = ["vibeswitcher-mcp", "--keeper", "--role", "lead", "--root", root]
        let look = LeadBeside.Look(enabled: true, processes: {
            guard var table = ProcessTable.trySnapshot() else { return nil }
            calls.mutate { $0 += 1 }
            switch mode.value {
            case "appears": if calls.value % 2 == 1 { table[other.childPID] = nil }   // a look's second read has it, its first not
            case "gone": table[gone.pid] = gone                                       // listed, and no such process to read
            default: break
            }
            return table
        }, arguments: { pid in
            if pid == other.childPID {
                if mode.value == "appears" { return team }                            // the app's lead's tool server
                if mode.value == "unreadable" { return [] }                           // there, its command line unread
            }
            return Platform.Processes.arguments(pid)
        })
        let (engine, _) = try await besideEngine(on: nodeHost, beside: look, label: "table")

        let appeared = await startLead(engine, root)
        guard case .refused(let why) = appeared else { Issue.record("not refused with a team started meanwhile: \(appeared)"); return }
        #expect(why.hasPrefix("the VibeSwitcher app (or another VibeSwitcher) leads repo on this Mac"), "\(why)")
        #expect(why.contains("pid \(other.childPID)"), "\(why)")
        mode.value = "unreadable"
        let unread = await startLead(engine, root)
        guard case .refused(let blind) = unread else { Issue.record("not refused with a process unread: \(unread)"); return }
        #expect(blind.hasPrefix("can't tell whether the VibeSwitcher app leads repo"), "\(blind)")
        #expect(blind.contains("\(other.childPID)"), "\(blind)")
        #expect(((try? nodeHost.sessions()) ?? []).isEmpty, "the node started a session")
        mode.value = "gone"
        let passed = await pastCantTell { await self.startLead(engine, root) }
        guard case .refused(let past) = passed else { Issue.record("expected the launch's own refusal: \(passed)"); return }
        #expect(past.contains("--node-root"), "a process gone wasn't passed over: \(past)")

        mode.value = "as it is"
        var cantTell: [String] = []
        for _ in 0..<20 {
            let outcome = await startLead(engine, root)
            guard case .refused(let later) = outcome else { Issue.record("expected the launch's own refusal: \(outcome)"); return }
            if later.hasPrefix("can't tell") { cantTell.append(later) }
            else { #expect(later.contains("--node-root"), "the start didn't go on to the lead's launch: \(later)") }
        }
        #expect(cantTell.isEmpty, "\(cantTell.count) of 20 starts couldn't tell: \(cantTell.prefix(3))")
    }

    /// The review of B4's fix, I2 (a): a running lead whose claim a server started anew can't take again (another holds
    /// it) is said to run unclaimed, and no new lead is granted for its project (`lead --replace` refused before any
    /// launch) until the claim is taken again; then the start goes on (to the launch's own refusal here), the claim held.
    @Test func aLeadWhoseClaimIsntTakenAgainRunsUnclaimedAndGetsNoNewGrant() async throws {
        let host = try NodeTestHost(scratch, macApp: true)
        defer { host.stop() }
        let repo = host.folder.appendingPathComponent("repo", isDirectory: true)
        try await scratchRepository(repo)
        let root = repo.resolvingSymlinksInPath().path
        let folder = scratch.url("lead-claims")
        let blocker = LeadClaims(folder: folder)
        try #require(blocker.take(root) == nil)
        let claims = LeadClaims(folder: folder)
        let notes = Locked<[String]>([])
        let (engine, link) = try await besideEngine(on: host, beside: LeadBeside.Look(enabled: true, processes: { ProcessTable.trySnapshot() }),
                                                    claims: claims, notes: notes, label: "unclaimed")
        // The lead runs (as after a server restart), and its claim can't be taken.
        _ = try await host.spawn("exec sleep 600", cwd: root, label: "Lead · repo", agent: "claude")
        try #require(await eventually(timeout: 120) { notes.value.contains { $0.contains("repo: its lead runs") } }, "the claim was never taken again")
        #expect(notes.value.contains { $0.contains("repo: its lead runs unclaimed") }, "\(notes.value)")
        #expect(link.queue.sync { claims.projects.isEmpty })
        // `status` says so.
        let notices = link.queue.sync { engine.claimNotices }
        #expect(notices.count == 1 && notices.first?.hasPrefix("the lead of repo runs unclaimed") == true, "\(notices)")

        let refused = await startLead(engine, root, replace: true)
        guard case .refused(let why) = refused else { Issue.record("not refused: \(refused)"); return }
        #expect(why.contains("runs here without its claim"), "\(why)")
        #expect(((try? host.sessions()) ?? []).count == 1, "a new lead was started")

        // The other holder lets it go: the start goes on, the claim taken.
        blocker.release(root)
        let next = await startLead(engine, root, replace: true)
        guard case .refused(let later) = next else { Issue.record("expected the launch's own refusal: \(next)"); return }
        #expect(later.contains("--node-root"), "the start didn't go on to the lead's launch: \(later)")
        #expect(link.queue.sync { claims.projects.contains(root) })
        #expect(link.queue.sync { engine.claimNotices }.isEmpty, "still said unclaimed once taken")
    }

    // MARK: The app's hooks

    /// What `hooks install`, `hooks remove` and Codex's trust could touch, on scratch folders: the node's root (its
    /// vault's folder in it), a scratch home inside it with its own configs, as `ScratchNode`'s, and a stand-in for the
    /// account's home holding the app's hooks. The build's programs are the ones its `binaries` name, so off the Mac
    /// (`beside` false) the same install goes in: the refusal on the Mac is the rule's, not the fixture's.
    private struct HooksWorld {
        let root: URL
        let home: URL
        let account: URL
        let build: URL
        let binaries: [String: String]
        let book = LeadVault.Book()

        init(_ scratch: Scratch) throws {
            root = scratch.url("node")
            home = root.appendingPathComponent("home")
            account = scratch.url("account")
            build = scratch.url("build")
            let files = FileManager.default
            for folder in [home.appendingPathComponent(".claude"), home.appendingPathComponent(".codex"), root.appendingPathComponent("vault"),
                           account.appendingPathComponent(".claude"), account.appendingPathComponent(".codex"), build.appendingPathComponent("bin")] {
                try files.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            try Data("{\"theme\": \"dark\"}\n".utf8).write(to: home.appendingPathComponent(".claude/settings.json"))
            try Data("model = \"x\"\n".utf8).write(to: home.appendingPathComponent(".codex/config.toml"))
            let appHook = account.appendingPathComponent(".vibeswitcher/bin/vibeswitcher-hook").path
            try HookInstaller.install(agent: .claude, at: account.appendingPathComponent(".claude/settings.json"), hookBinary: appHook)
            try HookInstaller.install(agent: .codex, at: account.appendingPathComponent(".codex/hooks.json"), hookBinary: appHook)
            var binaries: [String: String] = [:]
            for name in HooksRequest.programs {
                let program = build.appendingPathComponent("bin/\(name)")
                try writeClosedOnExec("#!/bin/sh\n# \(name)\n", to: program)
                binaries[name] = HooksRequest.sha256(program.path)
            }
            self.binaries = binaries
        }

        /// The home's request, on the Mac's rule unless `beside` is false (the off-the-Mac seam).
        func request(beside: Bool) -> HooksRequest {
            var hooks = HooksRequest(nodeRoot: build.path, home: home.path, binaries: binaries,
                                     vault: book.vault(folder: root.appendingPathComponent("vault"), as: { .app }))
            hooks.beside = beside
            return hooks
        }

        /// Every name under the node's root (the home and the vault's folder in it) and the account's stand-in, each with
        /// its kind, inode, link count, size and modification and change times to the nanosecond, without following a
        /// link: a file made, removed, written or renamed over changes it.
        func listing() -> [String] {
            var said: [String] = []
            for top in [root, account] {
                var stack = [top.path]
                while let path = stack.popLast() {
                    var info = stat()
                    guard lstat(path, &info) == 0 else { said.append("\(path) gone"); continue }
                    let modified = Platform.Files.modified(info), changed = Platform.Files.changed(info)
                    said.append("\(path) \(info.st_mode) \(info.st_ino) \(info.st_nlink) \(info.st_size) \(modified) \(changed)")
                    if info.st_mode & S_IFMT == S_IFDIR {
                        stack += ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).map { (path as NSString).appendingPathComponent($0) }
                    }
                }
            }
            return said.sorted()
        }
    }

    /// On the Mac the node's `hooks install`, `hooks remove` and Codex's trust are refused outright on every node, the
    /// user's and a scratch one, in words naming the app (the review of b4's third fix: the app installs the hooks there,
    /// and the node's sessions use them through their VIBESWITCHER_HOME): nothing under the node's root, its scratch home
    /// or the account's stand-in is made or changed (a listing with times, before and after). The same requests off the
    /// Mac go in, so the refusal is the rule's.
    @Test func hooksInstallRemoveAndTrustAreRefusedOnTheMacWithNothingTouched() throws {
        let world = try HooksWorld(scratch)
        let hooks = world.request(beside: true)
        let before = world.listing()
        guard case .failure(let installed) = hooks.install(agents: Agent.allCases) else {
            Issue.record("hooks install went on on the Mac")
            return
        }
        #expect(installed.text == HooksRequest.besideAppRefusal)
        guard case .failure(let removed) = hooks.remove(agents: Agent.allCases) else {
            Issue.record("hooks remove went on on the Mac")
            return
        }
        #expect(removed.text == HooksRequest.besideAppRefusal)
        let trust = hooks.trustCodex(shown: "/bin/codex", root: world.build, expected: [])
        #expect(trust.trusted == nil && trust.note == HooksRequest.besideAppRefusal, "\(trust.note ?? "nil")")
        #expect(world.listing() == before, "a file was made or changed")
        #expect(HooksRequest.besideAppRefusal.contains("VibeSwitcher app installs the hooks") && HooksRequest.besideAppRefusal.contains("VIBESWITCHER_HOME"))

        // Off the Mac (Linux's node, `beside` false) the same install goes in and the remove takes the hooks out.
        let linux = world.request(beside: false)
        guard case .success = linux.install(agents: [.claude]) else { Issue.record("off the Mac the install was refused"); return }
        #expect(HookInstaller.isComplete(in: HookInstaller.readConfig(world.home.appendingPathComponent(".claude/settings.json")) ?? [:], agent: .claude))
        #expect(throws: Never.self) { try linux.remove(agents: [.claude]).get() }
        #expect(!HookInstaller.isComplete(in: HookInstaller.readConfig(world.home.appendingPathComponent(".claude/settings.json")) ?? [:], agent: .claude))
        // On the Mac's rule wherever the node's root is beside the app's: the Mac, never Linux.
        #expect(HooksRequest(nodeRoot: "", home: "", binaries: nil, vault: world.book.vault(folder: world.root.appendingPathComponent("vault"), as: { .app })).beside
            == LeadBeside.enabled)
    }

    /// `status`'s notice and `approve`'s list (`HooksRequest.outOfDate`) never ask for a node hooks install on the Mac,
    /// and read nothing to say so: a home with neither program and a config without the hooks has nothing out of date
    /// there. Off the Mac the same home has both programs and the config said.
    @Test func statusAndApproveNeverAskForAHooksInstallOnTheMac() {
        let home = scratch.url("account").path
        let book = LeadVault.Book()
        var hooks = HooksRequest(nodeRoot: scratch.url("build").path, home: home, binaries: ["vibeswitcher-hook": "aa", "vibeswitcher-mcp": "bb"],
                                 vault: book.vault(folder: scratch.url("vault"), as: { .app }))
        hooks.beside = true
        let read = Locked(0)
        #expect(hooks.outOfDate(agents: Agent.allCases, hash: { _ in read.value += 1; return nil }).isEmpty)
        #expect(read.value == 0)
        hooks.beside = false
        #expect(!hooks.outOfDate(agents: Agent.allCases).isEmpty, "Linux: the missing programs are said")
        // Nor does `approve`'s answer to too many accepts name `hooks install` among the ways to settle them one by one.
        #expect(Requests.hooksHint(beside: true).isEmpty && Requests.hooksHint(beside: false) == ", hooks install")
    }

    /// The command line's `hooks install` and `hooks remove` on the Mac (a scratch HOME and VIBESWITCHER_HOME): refused
    /// before any code is asked or the node reached, in the same words, and nothing made under the scratch folder.
    @Test(.enabled(if: LeadBeside.enabled, "the Mac's rule")) func theCommandLineRefusesHooksOnTheMac() async throws {
        let folder = scratch.url("cli")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("home"), withIntermediateDirectories: true)
        for action in ["install", "remove"] {
            let ran = try await run(commandLine, ["hooks", action], environment: scratchEnvironment(folder))
            #expect(ran.status == 77, "\(action): \(ran.status) \(ran.output) \(ran.errors)")
            #expect(ran.errors.contains(HooksRequest.besideAppRefusal), "\(action): \(ran.errors)")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["home"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("home").path).isEmpty)
    }

    @Test func leadClaimsKnowAProjectUnderEverySpellingItsVaultKeyIsTheSameFor() async throws {
        let folder = scratch.url("claims-canon")
        let repo = scratch.url("ClaimsRepo")
        let link = scratch.url("claims-link")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: repo)
        let claims = LeadClaims(folder: folder)

        #expect(claims.take(repo.path) == nil)
        // The same claim again, by a trailing slash or a symbolic link (one `LeadVault.key`, one lock file): kept, not
        // opened a second time, which `flock(LOCK_NB)` would refuse as another holder's (a refusal of its own claim).
        #expect(claims.take(repo.path + "/") == nil)
        #expect(claims.take(link.path) == nil)
        #expect(claims.projects == [repo.path])
        let lead = UUID()
        claims.assign(link.path, to: lead)
        // Its running lead listed under another spelling keeps it.
        #expect(claims.follow(live: [repo.path + "/": lead], listed: [lead: true], starting: []).isEmpty)
        #expect(claims.projects == [repo.path])
        // Unclaimed under one spelling is unclaimed under the others.
        claims.release(repo.path)
        claims.markUnclaimed(link.path, why: "taken by another")
        #expect(claims.unclaimed(repo.path + "/") == "taken by another")
        claims.keepUnclaimed([repo.path])
        #expect(claims.unclaimedProjects == [link.path: "taken by another"])
        claims.keepUnclaimed([])
        // A claim let go is free once its descriptor's last copy closes: a child another test forks at that moment holds
        // one until it execs (O_CLOEXEC), so a take right after a release waits for that, never for a time.
        func retaken(_ claims: LeadClaims, _ path: String) async -> Bool { await eventually { claims.take(path) == nil } }
        // Let go by the link: the claim taken by the path is gone, and another holder may take it.
        #expect(await retaken(claims, repo.path))
        claims.release(link.path)
        #expect(claims.projects.isEmpty)
        let other = LeadClaims(folder: folder)
        #expect(await retaken(other, repo.path))
        other.release(repo.path)

        // Case: `LeadVault.key` resolves `.`, `..` and links, and folds no case (LeadVault.canonical), so on a volume that
        // ignores case another casing may be another key and another lock file. Whichever it is, a second spelling of a
        // claim this holds is never refused as another's, and each spelling lets go of what it took.
        let upper = repo.deletingLastPathComponent().appendingPathComponent("CLAIMSREPO").path
        if FileManager.default.fileExists(atPath: upper) {
            #expect(await retaken(claims, repo.path))
            #expect(claims.take(upper) == nil)
            claims.release(upper)
            claims.release(repo.path)
            #expect(claims.projects.isEmpty)
        }
    }
}
