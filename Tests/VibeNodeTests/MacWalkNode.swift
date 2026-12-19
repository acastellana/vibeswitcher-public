import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// A scratch node on the Mac, run by launchd, for the Mac acceptance walk (`MacAcceptanceWalkTests`): what `ScratchNode`
/// is on Linux, where the test process is its host's app through a connector the Mac doesn't have.
///
/// - **The job.** A scratch label in this Mac's `gui/<uid>` (`dev.vibeswitcher.node.test-<random>`, never the node's
///   own), its plist in the scratch folder (never `~/Library/LaunchAgents`), `KeepAlive` false and `RunAtLoad` false
///   (`NodeAgent.plist`), started by `kickstart`, booted out at `stop()`. The host ends with this process
///   (`--exit-with`), so a killed run leaves no host running either.
/// - **The node.** The built host with its server child (`--server`), as the user's node runs: a copy of the built
///   server signed with the Hardened Runtime (the Mac's connector answers only such a child, `MacServerChildTests`), in
///   `<root>/build/bin` beside links to the other built products, `build-info` recording each one's bytes (the host's
///   start check). Its root, its home and its sessions' `HOME` are scratch folders; `claude` is `FakeClaude`
///   (`<root>/v2/test/claude`, the scratch node's stand-in). A scratch host holds no vault key, so the Keychain is never read
///   (`HostRole`: only the account's host reads it).
/// - **The user's requests.** Each one the command line sends (its kind, and its arguments encoded from the same typed
///   values), from a process on a pty of its own, outside every session (`wire`): the built command line itself refuses
///   every scratch node on the Mac (`wire`'s note).
///
/// The server is a scratch server, so it runs under the weaker rule (a state change needs the controlling terminal its
/// code is typed on), not the Mac's rule: no scratch server can take that one on this build (`NodeSystem.approvalMeasured`
/// is off and no test flag turns it on), and it would ask a real dialog. What the user's node would ask is checked
/// for each step through the rule's own seam (`MacRuleSeam`).
final class MacWalkNode: @unchecked Sendable {
    let root: URL
    let home: URL
    let nodeRoot: URL
    let testFolder: URL
    let socket: String
    let place: NodeAgent.Place
    let fake: FakeClaude.Install
    private var stopped = false
    private let lockForStop = NSLock()

    /// The scratch label's prefix: every job this stand loads has it (`precondition`), and the node's own label doesn't.
    static let labelPrefix = "dev.vibeswitcher.node.test-"

    init(_ scratch: Scratch, holdFirstLook: Bool = false, hostArguments: [String] = []) async throws {
        root = try scratch.shortFolder("vmw")
        home = root.appendingPathComponent("home", isDirectory: true)
        nodeRoot = root.appendingPathComponent("build", isDirectory: true)
        testFolder = root.appendingPathComponent("v2/test", isDirectory: true)
        socket = root.appendingPathComponent("host.sock").path
        let files = FileManager.default
        for folder in [home, nodeRoot.appendingPathComponent("bin"), testFolder, root.appendingPathComponent("tmp"),
                       root.appendingPathComponent("LaunchAgents")] {
            try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try files.createSymbolicLink(atPath: home.appendingPathComponent(".vibeswitcher").path, withDestinationPath: root.path)
        let label = Self.labelPrefix + UUID().uuidString.prefix(8).lowercased()
        precondition(label.hasPrefix(Self.labelPrefix) && label != NodeAgent.label)
        place = NodeAgent.Place(label: label, plistFolder: root.appendingPathComponent("LaunchAgents").path, dataRoot: root.path,
                                lock: root.appendingPathComponent(NodeCheck.scratchLock).path, uid: getuid(), launchctl: "/bin/launchctl")
        try Self.install(into: nodeRoot)
        fake = try FakeClaude.install(in: testFolder.appendingPathComponent("fake-claude", isDirectory: true))
        try files.createSymbolicLink(atPath: testFolder.appendingPathComponent("claude").path, withDestinationPath: fake.launcher.path)
        try Self.wireClient.write(to: testFolder.appendingPathComponent("wire.py"), atomically: true, encoding: .utf8)

        var arguments = [nodeRoot.appendingPathComponent("bin/vibeswitcher-host").path,
                         "--socket", socket, "--lock", place.lock, "--idle-exit", "600", "--log", root.appendingPathComponent("host.log").path,
                         "--server", nodeRoot.appendingPathComponent("bin/vibeswitcher-server").path, "--node-root", nodeRoot.path,
                         "--exit-with", String(getpid()),
                         "--server-arg", ServerArguments.testVaultTimeoutFlag + String(ScratchNode.vaultTimeout),
                         "--server-arg", ServerArguments.testEndWaitFlag + String(ScratchNode.endWait)]
        if holdFirstLook { arguments += ["--hold-first-look", "--server-arg", ServerArguments.testFirstLookFlag] }
        // Under a branch code runner (a merge's or an audit's run of the tests) only, as `ScratchNode` does.
        if ScratchNode.runnerAbove { arguments += ["--server-arg", ServerArguments.testRunnerAboveFlag] }
        arguments += hostArguments
        let environment = ["HOME": home.path, "CFFIXED_USER_HOME": home.path, "VIBESWITCHER_HOME": root.path, "SHELL": "/bin/sh",
                           "PATH": "/usr/bin:/bin", "TMPDIR": root.appendingPathComponent("tmp").path + "/", "SWIFT_BACKTRACE": "enable=no"]
        let job = NodeAgent.Job(label: label, programArguments: arguments, environment: environment,
                                standardErrorPath: root.appendingPathComponent("host.out").path, atLogin: false)
        try NodeAgent.plist(job).get().write(to: URL(fileURLWithPath: place.plistPath))
        files.createFile(atPath: root.appendingPathComponent("host.out").path, contents: nil)
        guard launchctl(["bootstrap", place.domain, place.plistPath])?.status == 0 else {
            throw HostCall.Failure(description: "launchctl bootstrap of the scratch job failed")
        }
        guard launchctl(["kickstart", place.target])?.status == 0 else {
            stop()
            throw HostCall.Failure(description: "launchctl kickstart of the scratch job failed: \(said)")
        }
        var last = "no attempt"
        let up = await eventually(timeout: 120) { [self] in
            guard FileManager.default.fileExists(atPath: serverSocket) else { last = "no server socket"; return false }
            guard let client = try? WireClient(path: serverSocket) else { last = "no hello"; return false }
            if client.hello.host.startedAt != nil { return true }
            last = "a hello with no host start"
            return false
        }
        if !up { stop() }
        try #require(up, "the scratch launchd node's server never answered (\(last)): \(said)")
    }

    deinit { stop() }

    var serverSocket: String { root.appendingPathComponent("v2/server.sock").path }

    /// The host's and server's output and the host's log.
    var said: String {
        ["host.out", "host.log"].map { (try? String(contentsOf: root.appendingPathComponent($0), encoding: .utf8)) ?? "" }
            .joined(separator: "\n").split(separator: "\n").suffix(60).joined(separator: "\n")
    }

    func launchctl(_ arguments: [String]) -> MacAgent.Ran? {
        NodeStarter.run(place.launchctl, arguments, environment: ["PATH=/usr/bin:/bin"], timeout: 30).map { MacAgent.Ran(status: $0.status, output: $0.output) }
    }

    /// launchd's word on the scratch job (nil: not loaded).
    func printed() -> NodeAgent.Printed? {
        guard let ran = launchctl(["print", place.target]), ran.status == 0 else { return nil }
        return NodeAgent.printed(ran.output)
    }

    /// `<folder>/bin/<product>` for each built product: links, but the server, a copy signed with the Hardened Runtime;
    /// `build-info` recording each one's bytes as found there.
    static func install(into folder: URL) throws {
        var hashes: [String: String] = [:]
        for name in ScratchNode.products {
            let path = folder.appendingPathComponent("bin/" + name).path
            let built = builtProducts.appendingPathComponent(name).path
            if name == "vibeswitcher-server" {
                try #require(try runToEnd("/bin/cp", [built, path]) == 0)
                try #require(try runToEnd("/usr/bin/codesign", ["--force", "-s", "-", "-o", "runtime", path]) == 0)
            } else {
                try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: built)
            }
            hashes[name] = BuildInfo.sha256(of: try Data(contentsOf: URL(fileURLWithPath: path)))
        }
        let info = BuildInfo(commit: ScratchNode.commit, binaries: hashes, swift: "test", resolved: String(repeating: "0", count: 64))
        try info.encoded.write(to: folder.appendingPathComponent(BuildInfo.fileName))
    }

    // MARK: The user's requests

    /// The user's request `kind` with `args` (`action`: a new id for a state change), sent as the command line sends it:
    /// one line on the server's socket from a process on a pty of its own (its controlling terminal, which the weaker
    /// rule asks of a state change), outside every session, its environment the command line's on this node. A `not-yet`
    /// is asked again, as `NodeClient.send` does. The reply, or nil with what the terminal showed.
    ///
    /// Not the built command line: on the Mac it refuses every scratch node before it sends anything ("whether the
    /// process listening on the server's socket … runs the installed build's server code can't be told": its check of
    /// the server's code, `ServerCheck.verdict`, knows a code only through the user's launchd job, which a scratch node
    /// doesn't have). The client is `wire.py`, run by the Mac's `/usr/bin/python3` (as `FakeClaude`'s launcher is).
    ///
    /// A request naming a session the walk didn't start itself (`created`) is refused here, before anything is sent: a
    /// scratch node's `status` on the Mac lists the user's own Terminal sessions too (`hosted: false`), and the walk
    /// never sends, types or steers into one of them (AGENTS.md's first hard rule).
    func wire(_ kind: String, _ args: [String: NodeWire.Value]?, action: String? = nil) async throws -> (reply: NodeWire.Reply?, shown: String) {
        try Self.refuseUnstarted(kind, args, created: created)
        let action = action ?? (NodeWire.changesState(kind) ? UUID().uuidString.lowercased() : nil)
        let request = NodeWire.Request(id: "walk", kind: kind, args: args, action: action)
        let line = String(decoding: NodeWire.line(request), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let ran = try await Self.onTerminal("/usr/bin/python3", ["-I", testFolder.appendingPathComponent("wire.py").path, serverSocket, line],
                                            environment: environment(), answer: { _ in nil })
        guard let start = ran.output.range(of: "<<<REPLY "), let end = ran.output.range(of: " REPLY>>>", range: start.upperBound..<ran.output.endIndex) else {
            return (nil, ran.output)
        }
        let text = ran.output[start.upperBound..<end.lowerBound].replacingOccurrences(of: "\r\n", with: "")
        return (NodeWire.decode(NodeWire.Reply.self, Data(text.utf8)), ran.output)
    }

    /// The sessions this walk started itself (the ids its own `session.new` replies gave): the only ones it may name.
    var created: Set<String> {
        get { lock.withLock { started } }
        set { lock.withLock { started = newValue } }
    }
    private var started: Set<String> = []
    private let lock = NSLock()

    /// Refuses `kind` with `args` when they name a session (`session`, `sessions`, `terminal`) not in `created`.
    static func refuseUnstarted(_ kind: String, _ args: [String: NodeWire.Value]?, created: Set<String>) throws {
        let named = [args?["session"]?.string, args?["terminal"]?.string].compactMap { $0 } + (args?["sessions"]?.array?.compactMap(\.string) ?? [])
        for id in named where !created.contains(id) {
            throw HostCall.Failure(description: "refused before sending: \(kind) names \(id), a session this walk didn't start (it may be one of the user's own)")
        }
    }

    /// What the record probe found (`recordProbe`): a recorded line walks its real half only on `.records`.
    enum RecordProbe: Equatable, CustomStringConvertible {
        /// The positive signal: the probe's action is among `status`'s accepted ones, which the server adds only once
        /// the host's record took it (`Requests.record`).
        case records
        /// The server's refusal for want of the record: on the Mac, a scratch host keeps none (`vaultV2` is listed only
        /// by a checked node host, `HostServer.isMacNodeHost`).
        case noRecord(String)
        /// Refused before the record as not the user's voice: this run's processes are under a branch code runner (a
        /// merge's or an audit's test command), and the launchd-started server isn't, so `--test-runner-above` leaves
        /// out nothing on the Mac. Whether the node records can't be told in this run.
        case underARunner(String)
        /// Any other answer, or none: named, and never walked on.
        case unrecognised(String)

        var description: String {
            switch self {
            case .records: return "the node records the user's actions"
            case .noRecord(let why): return why
            case .underARunner(let why): return "not in this run: the probe was refused before the record, as \(why)"
            case .unrecognised(let what): return "not walked on: the probe's answer isn't one the walk knows: \(what)"
            }
        }
    }

    /// Whether this node records the user's actions: a `tell` to a folder with no lead (recorded before it is acted on,
    /// then refused for want of a lead, changing nothing), with its own action id, then `status`. Fails closed: only that
    /// action among `status`'s accepted ones is `.records`.
    func recordProbe() async throws -> RecordProbe {
        let probe = root.appendingPathComponent("probe")
        try FileManager.default.createDirectory(at: probe, withIntermediateDirectories: true)
        let action = UUID().uuidString.lowercased()
        guard case .object(let args) = NodeWire.Value(wire: WireKinds.Tell.Args(folder: probe.path, text: "walk probe")) else {
            return .unrecognised("the probe's arguments didn't encode")
        }
        let asked = try await wire(WireKinds.Tell.kind, args, action: action)
        guard let reply = asked.reply else { return .unrecognised("no reply: \(asked.shown)") }
        let said = String(decoding: NodeWire.line(reply), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if let error = reply.error {
            if error.message.hasPrefix(Self.notRecorded) { return .noRecord(error.message) }
            if error.code == NodeWire.Code.voice.rawValue, error.message.hasSuffix(Self.underARunner) { return .underARunner(error.message) }
        }
        let accepted = (try? status())?["accepted"]?.array ?? []
        return accepted.contains { $0["action"]?.string == action } ? .records : .unrecognised(said)
    }

    /// How the server ends its refusal of a sender under a branch code runner (`VoiceRule`'s judgment).
    static let underARunner = "it runs under a branch code runner"

    /// How the server begins its refusal of a request the host's record didn't take (`Requests.voiced`).
    static let notRecorded = "not recorded in the host's vault"

    /// `wire` of a typed kind's arguments, encoded as the command line encodes them (`NodeClient.change`).
    func change<K: WireChangeKind>(_ kind: K.Type, _ args: K.Args) async throws -> (reply: NodeWire.Reply?, shown: String) {
        guard case .object(let fields) = NodeWire.Value(wire: args) else { return try await wire(K.kind, nil) }
        return try await wire(K.kind, fields.isEmpty ? nil : fields)
    }

    /// The command line's environment on this node (as `ScratchNode.environment`): no session's marker.
    func environment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        for key in ["CLAUDE_CONFIG_DIR", "CODEX_HOME", PeerFacts.sessionMarkerName, "DBUS_SESSION_BUS_ADDRESS"] { environment[key] = nil }
        for key in environment.keys where key.hasPrefix("PYTHON") { environment[key] = nil }
        environment["HOME"] = home.path
        environment["CFFIXED_USER_HOME"] = home.path
        environment["VIBESWITCHER_HOME"] = root.path
        environment["TMPDIR"] = root.appendingPathComponent("tmp").path + "/"
        return environment
    }

    /// The wire client the user's requests go through: connects, reads the hello, sends the request line, and prints the
    /// reply to it between markers; a `not-yet` is sent again (a new id, the same action) for up to 60 s.
    static let wireClient = """
        import json, socket, sys, time
        path, line = sys.argv[1], sys.argv[2]
        request = json.loads(line)
        deadline = time.monotonic() + 60
        count = 0
        while True:
            count += 1
            request["id"] = "walk-%d" % count
            s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            s.settimeout(150)
            s.connect(path)
            f = s.makefile("rb")
            f.readline()
            s.sendall(json.dumps(request).encode() + b"\\n")
            reply = None
            while True:
                got = f.readline()
                if not got:
                    break
                message = json.loads(got)
                if message.get("re") == request["id"] or "bye" in message:
                    reply = got.decode().strip()
                    break
            s.close()
            if reply is None:
                print("<<<NOREPLY>>>")
                sys.exit(3)
            if json.loads(reply).get("error", {}).get("code") == "not-yet" and time.monotonic() < deadline:
                time.sleep(0.25)
                continue
            sys.stdout.write("<<<REPLY " + reply + " REPLY>>>\\n")
            sys.stdout.flush()
            break

        """

    /// `status`'s result, asked as anyone (a read every client may make).
    func status() throws -> [String: NodeWire.Value] {
        let reply = try #require(WireClient.reply(client().request("status", action: nil)), "no reply to status: \(said)")
        return try #require(reply.result?.object, "\(reply)")
    }

    /// Whether `status` comes to satisfy `condition` within `timeout`.
    func eventuallyStatus(timeout: TimeInterval = 60, _ condition: @escaping ([String: NodeWire.Value]) -> Bool) async -> Bool {
        var patience = Patience(timeout)
        while patience.lasts() {
            if let status = try? status(), condition(status) { return true }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        return false
    }

    /// The held config card of `folder` accepted: `config.held`, then `config.accept` with its code.
    func acceptConfig(_ folder: URL) async throws {
        let held = try await wire("config.held", ["folder": .string(folder.path)])
        let card = try #require(held.reply?.result?["card"]?["id"]?.string, "no held card: \(held.shown)\n\(said)")
        let accepted = try await change(WireKinds.ConfigAccept.self, .init(card: card, code: NodeIds.code(card: card)))
        try #require(accepted.reply?.ok == true, "\(accepted.shown)\n\(said)")
    }

    /// The base's move accepted: `base.show` from `from`, then `base.accept` with its code.
    func acceptBase(_ repo: URL, from: String) async throws {
        let shown = try await wire("base.show", ["folder": .string(repo.path), "from": .string(from)])
        let card = try #require(shown.reply?.result?["card"]?["id"]?.string, "no base card: \(shown.shown)\n\(said)")
        let accepted = try await change(WireKinds.BaseAccept.self, .init(card: card, code: NodeIds.code(card: card)))
        try #require(accepted.reply?.ok == true, "\(accepted.shown)\n\(said)")
    }

    /// The host's sessions now (its welcome's list).
    func sessions() throws -> [HostSession] { try HostCall.sessions(socket: socket, appKey: nil, timeout: ScratchNode.callTimeout) }

    /// A session's screen as the host draws it now.
    func screen(_ id: UUID) -> String? { HostCall.styledScreen(id, socket: socket, appKey: nil)?.text }

    /// A client of the server, as the command line is one.
    func client() throws -> WireClient { try WireClient(path: serverSocket) }

    /// What Claude Code's hook would write for `payload` in the node's state folder (`hook(_:_:tty:pid:)`'s).
    func hook(_ payload: [String: Any], tty: String, pid: Int32) throws {
        let file = root.appendingPathComponent("state/\(tty).json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard case .write(let state) = HookState.reduce(current: HookState.load(from: file), payload: payload, agent: .claude, tty: tty,
                                                        agentPid: pid, now: Date().timeIntervalSince1970) else {
            throw HostCall.Failure(description: "the hook wouldn't write \(payload)")
        }
        try state.save(to: file)
    }

    /// The card `questions` lists for `question` (its id, and its question's version), once it does.
    func card(question: String, timeout: TimeInterval = 60) async throws -> (id: String, version: Int?) {
        var listed: (String, Int?)?
        var patience = Patience(timeout)
        while listed == nil, patience.lasts() {
            listed = await offPool { [serverSocket] () -> (String, Int?)? in
                guard let client = try? WireClient(path: serverSocket), let reply = WireClient.reply(client.request("questions", action: nil, timeout: 10)),
                      let card = reply.result?["cards"]?.array?.first(where: { $0["question"]?["text"]?.string == question }),
                      let id = card["id"]?.string else { return nil }
                return (id, card["question"]?["version"]?.int)
            }
            if listed == nil { try await Task.sleep(nanoseconds: 300_000_000) }
        }
        let found = try #require(listed, "no card for \(question): \(said)")
        return (found.0, found.1)
    }

    // MARK: Stop

    /// Boots the scratch job out (its label checked again first), then ends what is left under the root: the host's
    /// sessions, their agents and tool servers (`ScratchNode.endStrays`). Once.
    func stop() {
        let first = lockForStop.withLock { () -> Bool in
            defer { stopped = true }
            return !stopped
        }
        guard first else { return }
        precondition(place.label.hasPrefix(Self.labelPrefix) && place.label != NodeAgent.label)
        let host = printed()?.pid
        let under = host.map { ScratchNode.descendants(of: $0) } ?? []
        _ = launchctl(["bootout", place.target])
        if let host, kill(host, 0) == 0, Platform.Processes.arguments(host).first.map({ $0.hasPrefix(root.path) }) == true {
            var patience = Patience(10)
            while kill(host, 0) == 0, patience.waited(0.02) {}
            if kill(host, 0) == 0 { kill(host, SIGKILL) }
        }
        ScratchNode.waitForEnd(under)
        ScratchNode.endStrays(of: root.path)
    }

    // MARK: A terminal

    /// `program` with `arguments` on a pty of its own (BSD `script -q /dev/null …`, the Mac's), its output read as it
    /// comes; when it shows "Type CODE and Enter", `answer(CODE)` is typed. Its status and what it showed. Past 120 s it
    /// is killed. As `ScratchNode.onTerminal`, which runs util-linux's `script`.
    static func onTerminal(_ program: String, _ arguments: [String], environment: [String: String],
                           answer: @escaping @Sendable (String) -> String?) async throws -> CommandRun {
        var input: [Int32] = [-1, -1], output: [Int32] = [-1, -1]
        guard Sys.pipeClosedOnExec(&input) == 0 else { throw Platform.Errno(code: errno) }
        guard Sys.pipeClosedOnExec(&output) == 0 else {
            let code = errno
            input.forEach { Sys.close($0) }
            throw Platform.Errno(code: code)
        }
        var spawn = Platform.Spawn(executable: "/usr/bin/script", arguments: ["/usr/bin/script", "-q", "/dev/null", program] + arguments)
        spawn.environment = environment.merging(["SHELL": "/bin/sh"]) { $1 }.map { "\($0.key)=\($0.value)" }
        spawn.stdin = .descriptor(input[0])
        spawn.stdout = .descriptor(output[1])
        spawn.stderr = .descriptor(output[1])
        let terminal: SpawnedHost
        do { terminal = SpawnedHost(pid: try await startRetrying(spawn)) } catch {
            (input + output).forEach { Sys.close($0) }
            throw error
        }
        Sys.close(input[0])
        Sys.close(output[1])
        let (writing, reading) = (input[1], output[0])
        let shown = await offPool { () -> String in
            defer { Sys.close(reading) }
            var seen = Data()
            var answered = false, killed = false
            var patience = Patience(120)
            var chunk = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                if !patience.lasts() {
                    guard !killed else { break }
                    Sys.kill(terminal.processIdentifier, SIGKILL)
                    killed = true
                    patience = Patience(10)
                }
                var watched = [pollfd(fd: reading, events: Int16(POLLIN), revents: 0)]
                guard poll(&watched, 1, 100) > 0 else { continue }
                let count = Sys.read(reading, &chunk, chunk.count)
                if count < 0, errno == EINTR || errno == EAGAIN { continue }
                if count <= 0 { break }
                seen.append(contentsOf: chunk[0..<count])
                let text = String(decoding: seen, as: UTF8.self)
                if !answered, let range = text.range(of: #"Type ([A-Z]{4}) and Enter"#, options: .regularExpression) {
                    answered = true
                    let code = String(text[range].dropFirst(5).prefix(4))
                    if let typed = answer(code) {
                        let bytes = Array((typed + "\r").utf8)
                        var done = 0
                        while done < bytes.count {
                            let wrote = bytes.withUnsafeBytes { Sys.write(writing, $0.baseAddress! + done, bytes.count - done) }
                            if wrote < 0, errno == EINTR { continue }
                            guard wrote > 0 else { break }
                            done += wrote
                        }
                    }
                }
            }
            return String(decoding: seen, as: UTF8.self)
        }
        Sys.close(writing)
        #expect(await exited(terminal, within: 120), "\(arguments.joined(separator: " ")) on a terminal never ended")
        let raw = terminal.waitStatus ?? -1
        let status = raw < 0 ? -1 : raw & 0x7f == 0 ? (raw >> 8) & 0xff : raw & 0x7f
        return CommandRun(status: status, output: shown, errors: "")
    }
}

/// The Mac's rule's seam (`VoiceRule.Mode.approval`, `ApprovalVoice`), as `ApprovalJudgmentTests` uses it: the server's
/// own `Requests` on the Mac's rule, a fake person who agrees (`ApprovalVoiceTests.Person`: no dialog is ever shown, no
/// Keychain or LocalAuthentication call made), the caller the installed command line's code outside every session. What
/// the user's node asks the person at the Mac for a request, and whether it asks at all: a request whose dialog can't be
/// shown is refused there before anything is done. Its engine holds the cards a step's dialog names (`put`); it has no
/// host (the walk's node is the launchd one).
final class MacRuleSeam: @unchecked Sendable {
    let requests: Requests
    let person = ApprovalVoiceTests.Person(.approved)

    private struct NoHost: HostDialer {
        func connect(queue: DispatchQueue, patience: TimeInterval) throws -> HostConnection { throw HostLink.Failure("the seam has no host") }
    }

    static let pid: pid_t = 9_000_907
    static let commandLine = Data(repeating: 0xc7, count: 20)
    /// The user at Terminal: the command line's process, outside every session and the node's coalition.
    static let user = PeerFacts(pid: pid, uid: getuid(), cgroup: nil, ancestry: [.init(pid: pid, startTicks: 5)], terminal: .named("ttywalk-mac"),
                                sessionMarker: false, underRunner: false, coalition: ApprovalVoiceTests.terminalCoalition)

    init(_ scratch: Scratch) throws {
        let queue = DispatchQueue(label: "mac-rule-seam")
        let root = scratch.url("seam-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let link = HostLink(dialer: NoHost(), root: root, queue: queue)
        requests = Requests(link: link, sessions: nil, rule: VoiceRule(mode: .approval, scopes: [], uid: getuid(), says: VoiceRule.approvalSays),
                            root: root, hostSocket: scratch.url("seam.sock").path, commit: "test", hostPID: 1)
        requests.engine = LeadEngine(root: root, nodeRoot: nil, link: link, clock: nil)
        requests.approval = ApprovalVoice(authenticator: person, commandLine: Self.commandLine, coalition: ApprovalVoiceTests.nodeCoalition,
                                          runs: { token, code in code == Self.commandLine && token.pid == Self.pid }, hardened: { _ in true })
        requests.approvalLinkWelcomed = { true }
    }

    /// A card in the seam's engine, as the node holds the one a step answers.
    func put(_ card: CardStore.Card) { requests.queue.sync { requests.engine?.cards.put(card) } }

    /// A batch `approve.list` would have listed, as the node holds the one `approve` names.
    func list(_ batch: Requests.ApproveBatch) { requests.queue.sync { requests.approveBatches.append(batch) } }

    /// What the Mac's rule does with `kind` and `args` from the user at Terminal: nil when it goes on (asked and agreed,
    /// or a read that asks nothing), else the refusal's words. `asked`: the dialog's text, when one was shown.
    func judge(_ kind: String, _ args: [String: NodeWire.Value]?) async -> (refused: String?, asked: String?) {
        let before = person.asked.count
        let result = Locked<(Bool, NodeWire.Reply?)>((false, nil))
        let action = UUID().uuidString.lowercased()
        let request = NodeWire.Request(id: UUID().uuidString, kind: kind, args: args, action: NodeWire.changesState(kind) ? action : nil)
        let token = ApprovalVoiceTests.token(Self.pid)
        requests.queue.async { [requests] in requests.approvalJudgment(request, from: Self.user, token: token) { result.value = (true, $0) } }
        _ = await eventually(timeout: 60) { result.value.0 }
        let asked = person.asked.count > before ? person.asked.last : nil
        guard result.value.0 else { return ("no answer from the Mac's rule in 60 s", asked) }
        return (result.value.1.map { $0.error?.message ?? "\($0)" }, asked)
    }

    /// `judge` of a typed kind's arguments, encoded as the command line encodes them (`NodeClient.change`).
    func judge<K: WireChangeKind>(_ kind: K.Type, _ args: K.Args) async -> (refused: String?, asked: String?) {
        guard case .object(let fields) = NodeWire.Value(wire: args) else { return await judge(K.kind, nil) }
        return await judge(K.kind, fields.isEmpty ? nil : fields)
    }
}

/// The walk's lines: each prints the bar line it covers (REPORT-v2-readiness.md §1), so the acceptance run
/// (`v2-ready.sh --mac`) can list them by name.
enum MacWalk {
    static func line(_ id: String, _ words: String, seam: String) {
        print("mac-walk \(id) \(words) · on a scratch launchd node; the Mac's dialog through the approval seam: \(seam)")
    }

    /// A line whose real half can't run on a scratch launchd node: why (the server's refusal), said, not skipped silently.
    static func notWalkable(_ id: String, _ why: String) {
        print("mac-walk \(id) not walkable on a scratch launchd node: \(why)")
    }

    /// The Mac a walk runs on, as far as launchd's word for a scratch job depends on it.
    struct Machine: Equatable, Sendable {
        /// GitHub's hosted runner (`GITHUB_ACTIONS`, `RUNNER_ENVIRONMENT=github-hosted`, as scripts/test.sh reads them).
        var githubHosted: Bool
        /// System Integrity Protection off (`csrutil status`, as scripts/test.sh's audit gate reads it).
        var sipOff: Bool

        static let userMac = Machine(githubHosted: false, sipOff: false)
        static let hostedRunner = Machine(githubHosted: true, sipOff: true)

        static var this: Machine {
            let environment = ProcessInfo.processInfo.environment
            let hosted = environment["GITHUB_ACTIONS"] == "true" && environment["RUNNER_ENVIRONMENT"] == "github-hosted"
            let status = NodeStarter.run("/usr/bin/csrutil", ["status"], environment: ["PATH=/usr/bin:/bin"], timeout: 30)
            let off = status?.output.trimmingCharacters(in: .whitespacesAndNewlines) == "System Integrity Protection status: disabled."
            return Machine(githubHosted: hosted, sipOff: off)
        }
    }

    /// The words start refuses a job with when launchd prints it as GitHub's hosted Mac does (macOS 27.0.1, SIP off: runs
    /// 46934982044 and 47496863504): every identity line placed (label, plist, program, arguments, environment, domain),
    /// then `properties = inferred program | system service | tle system`, two of launchd's own flags that a Mac with SIP
    /// on gives only Apple's jobs. The grammar refuses them, as it must on a user's Mac (MacAgentGrammarTests), and
    /// scripts/ci/macos-runner-skips.txt skips the tests that start a real job there for them.
    static let runnersRefusal = try! Regex(#"^launchd's word for the job it loaded isn't the job start wrote: launchd's print isn't the job start wrote: properties \(line [0-9]+:  properties = inferred program \| system service \| tle system\); [^\n]*$"#)

    /// A walk's start of its scratch launchd node: whether the job runs (true), or the start's refusal thrown. On GitHub's
    /// hosted Mac with SIP off, start's refusal of exactly the runner's system-service print (`runnersRefusal`, exit 77)
    /// is a known issue instead (false: the walk's launchd half isn't walkable there); any other refusal, and that one on
    /// any other Mac, throws.
    static func started(_ id: String, _ start: Result<String, StartRefusal>, on machine: Machine) throws -> Bool {
        guard case .failure(let refusal) = start else { return true }
        guard machine == .hostedRunner, refusal.exitCode == 77, refusal.text.wholeMatch(of: runnersRefusal) != nil else { throw refusal }
        notWalkable(id, "GitHub's hosted Mac (SIP off) has launchd print the scratch job as a system service: \(refusal.text)")
        withKnownIssue("GitHub's hosted Mac (macOS 27.0.1, SIP off): launchd prints a user's job as a system service, which start refuses (scripts/ci/macos-runner-skips.txt)") {
            Issue.record("\(refusal.text)")
        }
        return false
    }
}
