import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// Keep-awake on the node (decision 2026-11-27 21:44, Q9), as the app's `KeepAwake` (KeepAwakeTests): held while a
/// team works, released when all are idle and when the node stops, on battery only under `always`, nothing on Linux.
/// Every test gives a fake power: no real assertion is ever held (`PowerLintTests`).
@Suite(.timeLimit(.minutes(2)))
struct NodeKeepAwakeTests {
    private let scratch = Scratch()

    /// Assertions as the system would hold them, and the power source; held and released on keep-awake's queue, read by
    /// the test: under a lock.
    final class FakePower: KeepAwakePower, @unchecked Sendable {
        private let lock = NSLock()
        private var assertions: [UInt32: String] = [:]
        private var log: [String] = []
        private var ac = true
        private var refusing = false
        private var acReads = 0
        private var next: UInt32 = 1
        let isAvailable: Bool

        init(available: Bool = true) {
            isAvailable = available
        }

        var held: [UInt32: String] { lock.withLock { assertions } }
        var names: Set<String> { Set(held.values) }
        /// Each call as it reached the system, in order: "hold <name>", "release <id>", "ac".
        var calls: [String] { lock.withLock { log } }
        var onAC: Bool {
            get { lock.withLock { ac } }
            set { lock.withLock { ac = newValue } }
        }
        var refuse: Bool {
            get { lock.withLock { refusing } }
            set { lock.withLock { refusing = newValue } }
        }

        func hold(_ name: String) -> UInt32? {
            lock.withLock {
                log.append("hold \(name)")
                guard !refusing else { return nil }
                defer { next += 1 }
                assertions[next] = name
                return next
            }
        }

        func release(_ id: UInt32) {
            lock.withLock {
                log.append("release \(id)")
                assertions[id] = nil
            }
        }

        func onACPower() -> Bool {
            lock.withLock {
                log.append("ac")
                return ac
            }
        }
    }

    /// Waits until every hold and release `awake` was asked for so far has ended.
    static func settle(_ awake: NodeKeepAwake) async {
        await withCheckedContinuation { done in awake.settled { done.resume() } }
    }

    static let root = "/home/u/dev/site"
    static let name = "VibeSwitcher node: team working on site"

    /// A lead's team as the refresh reads it: the lead, a worker and a verifier, each a live hosted session, and one
    /// session that isn't the team's.
    struct Team {
        var board = LeadBoard()
        var hosted: [String: HostSession] = [:]
        var sessions: [String: Session] = [:]
        let lead = UUID().uuidString
        let worker = UUID().uuidString
        let verifier = UUID().uuidString
        let other = UUID().uuidString

        init() {
            board.leadSession = lead
            var task = LeadTask(slug: "fix", title: "Fix", contract: LeadContract(goal: "g", acceptance: ["a"], boundaries: [], context: ""),
                                status: .review)
            task.worker = worker
            task.verifier = verifier
            board.tasks = [task]
            for (index, id) in [lead, worker, verifier, other].enumerated() {
                let uuid = UUID(uuidString: id)!
                hosted[id] = HostSession(id: uuid, tty: "/dev/pts/9\(index)", childPID: 1, cwd: NodeKeepAwakeTests.root, command: "claude",
                                         label: "member \(index)", agent: "claude", title: "", startedAt: Date(), cols: 80, rows: 24, exit: nil)
                var session = Session(tty: "/dev/pts/9\(index)", agent: .claude, pid: Int32(9000 + index), startedAt: Date(), cwd: NodeKeepAwakeTests.root,
                                      project: "site", task: nil, status: .idle, statusSince: Date(), detail: nil, hasHooks: true, inTerminalApp: false)
                session.hostID = uuid
                sessions[id] = session
            }
        }

        mutating func set(_ id: String, _ status: SessionStatus, activity: String? = nil) {
            sessions[id]?.status = status
            sessions[id]?.activity = activity
        }

        var reading: TeamReading { TeamReading(hosted: hosted, sessions: sessions) }
        var working: Bool { NodeKeepAwake.working(board: board, hosted: hosted, sessions: sessions) }
    }

    // MARK: What counts as the team working (the app's rule)

    @Test func aWorkerOrVerifierRunningATurnOrShellsAfterOneIsWork() {
        var team = Team()
        #expect(!team.working)
        team.set(team.worker, .working, activity: "Run swift test")
        #expect(team.working)
        team.set(team.worker, .background)
        #expect(team.working)
        team.set(team.worker, .done)
        team.set(team.verifier, .working)
        #expect(team.working)
    }

    @Test func waitingOnYouFinishedOrEndedIsntWork() {
        var team = Team()
        for status in [SessionStatus.needsInput, .done, .idle, .unknown] {
            team.set(team.worker, status)
            team.set(team.verifier, status)
            #expect(!team.working)
        }
        team.set(team.worker, .working)
        team.hosted[team.worker]?.exit = HostSession.Exit(status: 0, at: Date())
        #expect(!team.working)
        team.set(team.other, .working)
        #expect(!team.working)
    }

    @Test func theLeadMergingOrRevertingIsWorkItsOtherTurnsArent() {
        var team = Team()
        let merging = ToolActivity.describe(toolName: "mcp__vibeswitcher__merge", input: ["task": "fix"])
        team.set(team.lead, .working, activity: merging)
        #expect(team.working)
        team.set(team.lead, .working, activity: ToolActivity.describe(toolName: "mcp__vibeswitcher__revert", input: ["task": "fix"]))
        #expect(team.working)
        team.set(team.lead, .working, activity: ToolActivity.describe(toolName: "mcp__vibeswitcher__status", input: [:]))
        #expect(!team.working)
        team.set(team.lead, .done, activity: merging)
        #expect(!team.working)
    }

    @Test func theProjectsWorkingAreReadPerBoard() {
        var busy = Team()
        busy.set(busy.worker, .working)
        let quiet = Team()
        let boards = ["/r/busy": busy.board, "/r/quiet": quiet.board, "/r/unread": busy.board]
        #expect(NodeKeepAwake.working(boards, teams: ["/r/busy": busy.reading, "/r/quiet": quiet.reading]) == ["/r/busy"])
    }

    // MARK: Holding and releasing

    /// A working session holds the assertion from the first refresh that sees it until the first refresh after the
    /// last one ended; looked at again and again, still the one assertion.
    @Test func heldWhileATeamWorksReleasedWhenAllAreIdle() async {
        let power = FakePower()
        let awake = NodeKeepAwake(power: power, acMaxAge: 0)
        var team = Team()
        func look() async {
            awake.update(working: NodeKeepAwake.working([Self.root: team.board], teams: [Self.root: team.reading]), mode: .onPower)
            await Self.settle(awake)
        }

        await look()
        #expect(power.held.isEmpty && !awake.state.value["holding"]!.bool!)
        team.set(team.worker, .working)
        team.set(team.verifier, .working)
        await look()
        #expect(power.names == [Self.name])
        #expect(awake.state.holding == [Self.root])
        #expect(awake.state.value == .object(["mode": .string("onPower"), "holding": .bool(true), "projects": .array([.string("site")]),
                                              "why": .string("a team works, on power")]))
        let id = power.held.keys.first
        await look()
        #expect(power.held.keys.first == id && power.held.count == 1)
        team.set(team.worker, .done)
        await look()
        #expect(power.names == [Self.name])
        team.set(team.verifier, .needsInput)
        await look()
        #expect(power.held.isEmpty && awake.state.holding.isEmpty)
        #expect(awake.state.why == "no team works")
        // No lead running at all: nothing held.
        awake.update(working: NodeKeepAwake.working([:], teams: [:]), mode: .always)
        await Self.settle(awake)
        #expect(power.held.isEmpty)
    }

    @Test func oneAssertionPerProjectNamedForIt() async {
        let power = FakePower()
        let awake = NodeKeepAwake(power: power, acMaxAge: 0)
        awake.update(working: ["/home/u/dev/site", "/home/u/dev/app"], mode: .always)
        await Self.settle(awake)
        #expect(power.names == ["VibeSwitcher node: team working on site", "VibeSwitcher node: team working on app"])
        #expect(awake.state.value["projects"] == .array([.string("app"), .string("site")]))
        awake.update(working: ["/home/u/dev/app"], mode: .always)
        await Self.settle(awake)
        #expect(power.names == ["VibeSwitcher node: team working on app"])
        #expect(awake.state.holding == ["/home/u/dev/app"])
    }

    /// The app's battery rule: on battery nothing is held unless the setting says always; the power source is read only
    /// while there's work.
    @Test func onBatteryNothingIsHeldUnlessTheSettingSaysAlways() async {
        let power = FakePower()
        power.onAC = false
        let awake = NodeKeepAwake(power: power, acMaxAge: 0)
        awake.update(working: [], mode: .onPower)
        await Self.settle(awake)
        #expect(power.calls.isEmpty)
        awake.update(working: [Self.root], mode: .onPower)
        await Self.settle(awake)
        #expect(power.held.isEmpty && awake.state.holding.isEmpty)
        #expect(awake.state.why == "on battery: Settings says on power only")
        awake.update(working: [Self.root], mode: .always)
        await Self.settle(awake)
        #expect(power.names == [Self.name])
        awake.update(working: [Self.root], mode: .onPower)
        await Self.settle(awake)
        #expect(power.held.isEmpty)
        power.onAC = true
        awake.update(working: [Self.root], mode: .onPower)
        await Self.settle(awake)
        #expect(power.names == [Self.name])
        // Unplugged while held: released.
        power.onAC = false
        awake.update(working: [Self.root], mode: .onPower)
        await Self.settle(awake)
        #expect(power.held.isEmpty && awake.state.holding.isEmpty)
    }

    /// The power source's read stands `acMaxAge` on keep-awake's clock: not asked of powerd at every 3 s refresh.
    @Test func thePowerSourceIsReadAtMostOnceAnAge() async {
        let power = FakePower()
        final class Clock: @unchecked Sendable {
            private let lock = NSLock()
            private var time: TimeInterval = 100
            var now: TimeInterval {
                get { lock.withLock { time } }
                set { lock.withLock { time = newValue } }
            }
        }
        let clock = Clock()
        let awake = NodeKeepAwake(power: power, acMaxAge: 30, now: { clock.now })
        for _ in 0..<3 {
            awake.update(working: [Self.root], mode: .onPower)
            await Self.settle(awake)
        }
        #expect(power.calls.filter { $0 == "ac" }.count == 1)
        power.onAC = false
        clock.now = 131
        awake.update(working: [Self.root], mode: .onPower)
        await Self.settle(awake)
        #expect(power.calls.filter { $0 == "ac" }.count == 2)
        #expect(power.held.isEmpty)
    }

    @Test func neverHoldsNothingAndTurningItOffReleases() async {
        let power = FakePower()
        let awake = NodeKeepAwake(power: power, acMaxAge: 0)
        awake.update(working: [Self.root], mode: .always)
        await Self.settle(awake)
        #expect(power.held.count == 1)
        awake.update(working: [Self.root], mode: .never)
        await Self.settle(awake)
        #expect(power.held.isEmpty && awake.state.why == "off in Settings")
    }

    @Test func aRefusedAssertionIsAskedForAgainAtTheNextRefresh() async {
        let power = FakePower()
        power.refuse = true
        let awake = NodeKeepAwake(power: power, acMaxAge: 0)
        awake.update(working: [Self.root], mode: .always)
        await Self.settle(awake)
        #expect(awake.state.holding.isEmpty && awake.state.why.contains("refused"))
        power.refuse = false
        awake.update(working: [Self.root], mode: .always)
        await Self.settle(awake)
        #expect(power.names == [Self.name] && awake.state.holding == [Self.root])
    }

    /// The node stops: everything released, nothing held again at the refreshes still under way, until a refused stop
    /// resumes.
    @Test func theNodeStoppingReleasesAndHoldsNothingUntilResumed() async {
        let power = FakePower()
        let awake = NodeKeepAwake(power: power, acMaxAge: 0)
        awake.update(working: [Self.root, "/home/u/dev/app"], mode: .always)
        await Self.settle(awake)
        #expect(power.held.count == 2)
        awake.stop()
        await Self.settle(awake)
        #expect(power.held.isEmpty && awake.state.holding.isEmpty && awake.state.why == "the node is stopping")
        awake.update(working: [Self.root], mode: .always)
        await Self.settle(awake)
        #expect(power.held.isEmpty)
        awake.resume()
        awake.update(working: [Self.root], mode: .always)
        await Self.settle(awake)
        #expect(power.names == [Self.name])
        // Before the server's process exits: released, waited for.
        await offPool { awake.stopAndWait() }
        #expect(power.held.isEmpty)
    }

    /// Linux: no power assertions. Whatever works and whatever the setting, nothing is asked of the system.
    @Test func linuxHoldsNothingAndSaysWhy() async {
        let power = FakePower(available: false)
        let awake = NodeKeepAwake(power: power, acMaxAge: 0)
        for mode in NodeKeepAwake.Mode.allCases {
            awake.update(working: [Self.root], mode: mode)
            await Self.settle(awake)
        }
        #expect(power.calls.isEmpty && awake.state.holding.isEmpty)
        #expect(awake.state.why == NodeKeepAwake.notHere)
    }

    /// The system's power says what this build's system has, nothing held to know it.
    @Test func theSystemsPowerIsTheMacsAlone() {
        #expect(SystemKeepAwakePower().isAvailable == (Platform.systemName == "macos"))
        if Platform.systemName == "linux" { #expect(Platform.Power.providingAC() == nil) }
    }

    // MARK: On the engine

    /// A link to no host: the engine's list is empty.
    private struct NoHost: HostDialer {
        func connect(queue: DispatchQueue, patience: TimeInterval) throws -> HostConnection { throw HostLink.Failure("no host in this test") }
    }

    private func engine(_ name: String, keepAwake: NodeKeepAwake?) throws -> (engine: LeadEngine, root: URL, queue: DispatchQueue) {
        let root = scratch.url(name).appendingPathComponent(".vibeswitcher", isDirectory: true).standardizedFileURL
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let queue = DispatchQueue(label: "keep-awake-tests.engine")
        let link = HostLink(dialer: NoHost(), root: root, queue: queue)
        var options = LeadEngine.Options()
        options.keepAwake = keepAwake
        return (LeadEngine(root: root, nodeRoot: nil, link: link, clock: nil, options: options), root, queue)
    }

    /// `stop`'s first step (`stopStarting`) releases what's held; a refused stop (`startAgain`) holds again.
    @Test func theEnginesStopReleasesAndARefusedStopResumes() async throws {
        let power = FakePower()
        let awake = NodeKeepAwake(power: power, acMaxAge: 0)
        let (engine, _, queue) = try engine("stop", keepAwake: awake)
        awake.update(working: [Self.root], mode: .always)
        await Self.settle(awake)
        #expect(power.names == [Self.name])
        queue.sync { engine.stopStarting() }
        await Self.settle(awake)
        #expect(power.held.isEmpty)
        queue.sync { engine.startAgain() }
        awake.update(working: [Self.root], mode: .always)
        await Self.settle(awake)
        #expect(power.names == [Self.name])
    }

    /// `status` and the `node` stream carry it (`node.keepAwake`), and the command line says it; a scratch node's
    /// engine has none and sends none.
    @Test func statusCarriesWhetherItHolds() async throws {
        let power = FakePower()
        let awake = NodeKeepAwake(power: power, acMaxAge: 0)
        let (engine, root, queue) = try engine("status", keepAwake: awake)
        awake.update(working: [Self.root], mode: .always)
        await Self.settle(awake)
        let requests = Requests(link: engine.link, sessions: nil, rule: VoiceRule(mode: .weaker, scopes: [], uid: getuid(), says: "test"),
                                root: root, hostSocket: "/nonexistent/host.sock", commit: "test", hostPID: 1)
        requests.engine = engine
        let status = queue.sync { requests.statusValue(forPage: true) }
        let value = try #require(NodeStatusStore.value(status: status, web: NodeStatusStore.webOff)["keepAwake"])
        #expect(WireSchema.check(value, as: "node.keepAwake", strict: true) == nil)
        #expect(value["holding"] == .bool(true) && value["projects"] == .array([.string("site")]))
        #expect(LeadEngine.keepAwakeLine(value) == "keep awake: holding for site (a team works (always, in Settings))")
        awake.update(working: [], mode: .always)
        await Self.settle(awake)
        #expect(LeadEngine.keepAwakeLine(awake.state.value) == "keep awake: not holding (no team works)")

        let (scratchEngine, scratchRoot, scratchQueue) = try self.engine("scratch", keepAwake: nil)
        let other = Requests(link: scratchEngine.link, sessions: nil, rule: VoiceRule(mode: .weaker, scopes: [], uid: getuid(), says: "test"),
                             root: scratchRoot, hostSocket: "/nonexistent/host.sock", commit: "test", hostPID: 1)
        other.engine = scratchEngine
        let none = scratchQueue.sync { other.statusValue(forPage: true) }
        #expect(none["keepAwake"] == nil)
        #expect(LeadEngine.keepAwakeLine(nil) == nil)
    }

    /// Settings' `keep_awake`: the app's key and values, on power only by default.
    @Test func theSettingIsTheAppsKeyOnPowerByDefault() throws {
        let files = NodeSettings.Files(root: scratch.url("settings"))
        try FileManager.default.createDirectory(at: files.root, withIntermediateDirectories: true)
        let setting = try #require(NodeSettings.setting("keep_awake"))
        #expect(setting.choices == ["always", "onPower", "never"])
        #expect(NodeSettings.node(files: files).first { $0.setting.key == "keep_awake" }?.value == "onPower")
        #expect(NodeKeepAwake.mode(files.preferences) == .onPower)
        _ = try NodeSettings.setNode(setting, to: "never", files: files)
        #expect(NodeKeepAwake.mode(files.preferences) == .never)
        #expect(files.preferences?.string(forKey: "keepAwake") == "never")
        _ = try NodeSettings.setNode(setting, to: nil, files: files)
        #expect(NodeKeepAwake.mode(files.preferences) == .onPower)
    }
}
