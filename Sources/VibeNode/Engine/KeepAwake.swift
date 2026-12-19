import Foundation
import VibeCore

/// What keeping the machine awake asks of the system: power assertions, and whether it runs on AC power. The node's is
/// `SystemKeepAwakePower` (`Platform.Power`); tests give a fake, and never hold a real assertion (`PowerLintTests`).
public protocol KeepAwakePower: AnyObject, Sendable {
    /// Whether this system keeps anything awake at all: the Mac yes, Linux no (then nothing else is asked).
    var isAvailable: Bool { get }
    /// Holds an assertion that keeps the machine from idle sleep (not the display): its id, or nil when refused.
    func hold(_ name: String) -> UInt32?
    func release(_ id: UInt32)
    /// Whether the machine runs on AC power now (it can take seconds: asked only on keep-awake's own queue).
    func onACPower() -> Bool
}

/// The system's: `pmset -g assertions` lists what it holds, and the system drops it when the server's process ends.
public final class SystemKeepAwakePower: KeepAwakePower {
    public init() {}
    public var isAvailable: Bool { Platform.Power.isAvailable }
    public func hold(_ name: String) -> UInt32? { Platform.Power.holdIdleSleep(name) }
    public func release(_ id: UInt32) { Platform.Power.release(id) }
    /// No power source information: taken as power, as the app takes it (a desktop Mac says AC anyway).
    public func onACPower() -> Bool { Platform.Power.providingAC() ?? true }
}

/// Keeps the machine awake while a team of the node works (decision 2026-11-27 21:44, Q9: without the app, a sleeping
/// Mac stops every lead), as the app's `KeepAwake` (Sources/VibeSwitcher/KeepAwake.swift) does: the same rule
/// (`working`), the same setting (`Mode`, Settings' `keep_awake`, the app's defaults' key `keepAwake`, on power only by
/// default), one assertion per project, "VibeSwitcher node: team working on <project>", held while its team works and
/// released at the first refresh that finds it idle (the engine's, every 3 s), and all of them when the node stops. On
/// battery nothing is held unless the setting says always; the power source is asked only while there's work, at most
/// once every `acMaxAge`. Linux holds nothing (`KeepAwakePower.isAvailable`).
///
/// The engine only decides what it wants (`update`, on its queue); holding and releasing, and reading the power source,
/// happen on a serial queue of keep-awake's own: `IOPMAssertionCreateWithName`, `IOPMAssertionRelease` and the power
/// source's read ask powerd, which can keep them waiting seconds around sleep and charging changes (the app's window
/// froze 6.4 s on that read, 2026-10-28). One project's hold and release reach the system in the order asked, never
/// twice held; asked again while the queue is stuck, only the last ask waits, not a pile.
public final class NodeKeepAwake: @unchecked Sendable {
    /// Settings' "Keep the machine awake while a team works" (the app's `KeepAwakeMode`, its raw values).
    public enum Mode: String, CaseIterable, Sendable {
        case always
        case onPower
        case never
    }

    /// The setting's key in the node's `settings.plist` (the app's defaults' key).
    public static let settingKey = "keepAwake"
    public static let defaultMode = Mode.onPower

    /// The setting as `store` keeps it (the default when it says nothing, or something else).
    public static func mode(_ store: (any SettingsStore)?) -> Mode {
        Mode(rawValue: store?.string(forKey: settingKey) ?? "") ?? defaultMode
    }

    /// What `status` and the page say: the setting, the projects held for, and why.
    public struct State: Equatable, Sendable {
        public var mode: Mode
        /// The roots an assertion is held for now.
        public var holding: Set<String>
        public var why: String

        /// As `status` and the `node` stream carry it (`node.keepAwake`).
        public var value: NodeWire.Value {
            .object(["mode": .string(mode.rawValue), "holding": .bool(!holding.isEmpty),
                     "projects": .array(holding.map { LeadMail.project(of: $0) }.sorted().map(NodeWire.Value.string)),
                     "why": .string(why)])
        }
    }

    static func name(root: String) -> String {
        "VibeSwitcher node: team working on \(LeadMail.project(of: root))"
    }

    /// What a lead's `merge` and `revert` tool calls show as its session's activity while they run (see `ToolActivity`).
    static let mergeActivity = ToolActivity.describe(toolName: "mcp__vibeswitcher__merge", input: [:])
    static let revertActivity = ToolActivity.describe(toolName: "mcp__vibeswitcher__revert", input: [:])

    /// Whether a lead's team works (the app's `KeepAwake.working`): a worker or verifier of its board runs a turn (or
    /// shells after one, its tests in the background), or the lead merges or reverts (its `merge` or `revert` tool call
    /// runs the tests: its session reads working, on that tool, until the call ends). One waiting on you, or done, isn't
    /// working. `hosted` and `sessions` by host session id.
    static func working(board: LeadBoard, hosted: [String: HostSession], sessions: [String: Session]) -> Bool {
        func live(_ id: String) -> Session? { hosted[id]?.isLive == true ? sessions[id] : nil }
        let members = board.tasks.flatMap { [$0.worker, $0.verifier] }.compactMap { $0 }
        if members.contains(where: { live($0).map { [.working, .background].contains($0.status) } == true }) { return true }
        guard let lead = board.leadSession.flatMap(live) else { return false }
        return lead.status == .working && [mergeActivity, revertActivity].contains(lead.activity)
    }

    /// The projects whose team works, of the boards a refresh read (by root) and its team readings.
    static func working(_ boards: [String: LeadBoard], teams: [String: TeamReading]) -> Set<String> {
        Set(boards.compactMap { root, board in
            teams[root].map { working(board: board, hosted: $0.hosted, sessions: $0.sessions) } == true ? root : nil
        })
    }

    private let power: KeepAwakePower
    private let acMaxAge: TimeInterval
    private let now: @Sendable () -> TimeInterval
    private let note: @Sendable (String) -> Void
    private let queue = DispatchQueue(label: "vibeswitcher-server.keep-awake", qos: .utility)
    private let lock = NSLock()
    /// Under `lock`: the last ask the queue hasn't taken yet, whether the queue drains them, whether the node stops
    /// (nothing held from then until `resume`), and the state as the queue last left it.
    private var pending: (roots: Set<String>, mode: Mode)?
    private var draining = false
    private var stopped = false
    private var current: State
    /// On the queue only: each held root's assertion, and the power source as last read, and when.
    private var ids: [String: UInt32] = [:]
    private var ac: (value: Bool, at: TimeInterval)?

    /// `acMaxAge`: how long a read of the power source stands (a test's 0 reads it at each ask). `now`: the clock that
    /// ages it. `note`: the server's log, a line at each hold and release.
    public init(power: KeepAwakePower = SystemKeepAwakePower(), acMaxAge: TimeInterval = 30,
                now: @escaping @Sendable () -> TimeInterval = { MacTime.real.awake() }, note: @escaping @Sendable (String) -> Void = { _ in }) {
        self.power = power
        self.acMaxAge = acMaxAge
        self.now = now
        self.note = note
        current = State(mode: Self.defaultMode, holding: [], why: power.isAvailable ? "no team works" : Self.notHere)
    }

    static let notHere = "this system has no keep-awake (Linux): a node there runs on mains"

    /// The state as the queue last left it.
    public var state: State { lock.withLock { current } }

    /// Holds an assertion for each of `roots` (the projects whose team works), as `mode` and the power source allow,
    /// and releases the rest, on the queue. Asked at every refresh, so an assertion the system refused is asked for
    /// again at the next. From any thread.
    public func update(working roots: Set<String>, mode: Mode) {
        ask(roots, mode)
    }

    /// The node stops: every assertion released, and none held until `resume`. From any thread.
    public func stop() {
        let mode = lock.withLock { () -> Mode in
            stopped = true
            return pending?.mode ?? current.mode
        }
        ask([], mode)
    }

    /// The stop was refused: held again from the next refresh. From any thread.
    public func resume() {
        lock.withLock { stopped = false }
    }

    /// As `stop`, then waits for the releases at most `timeout` seconds: before the server's process exits (the system
    /// drops its assertions with it anyway). From any thread but the queue's.
    public func stopAndWait(timeout: TimeInterval = 2) {
        stop()
        let done = DispatchSemaphore(value: 0)
        queue.async { done.signal() }
        _ = done.wait(timeout: .now() + timeout)
    }

    /// Runs `then` on the queue once every hold and release asked for so far has ended (for tests).
    func settled(then: @escaping @Sendable () -> Void) {
        queue.async(execute: then)
    }

    private func ask(_ roots: Set<String>, _ mode: Mode) {
        let start = lock.withLock {
            pending = (roots, mode)
            defer { draining = true }
            return !draining
        }
        if start { queue.async { self.drain() } }
    }

    private func drain() {
        while let next = lock.withLock({ () -> (roots: Set<String>, mode: Mode, stopped: Bool)? in
            defer { pending = nil }
            if pending == nil { draining = false }
            return pending.map { ($0.roots, $0.mode, stopped) }
        }) {
            apply(next.roots, mode: next.mode, stopped: next.stopped)
        }
    }

    /// The roots to hold for, and why, by the rule. On the queue (it may read the power source).
    private func wanted(_ roots: Set<String>, mode: Mode, stopped: Bool) -> (roots: Set<String>, why: String) {
        guard power.isAvailable else { return ([], Self.notHere) }
        if stopped { return ([], "the node is stopping") }
        switch mode {
        case .never: return ([], "off in Settings")
        case .always: return roots.isEmpty ? ([], "no team works") : (roots, "a team works (always, in Settings)")
        case .onPower:
            guard !roots.isEmpty else { return ([], "no team works") }
            return acPower() ? (roots, "a team works, on power") : ([], "on battery: Settings says on power only")
        }
    }

    private func acPower() -> Bool {
        let time = now()
        if let ac, time - ac.at < acMaxAge { return ac.value }
        let value = power.onACPower()
        ac = (value, time)
        return value
    }

    private func apply(_ roots: Set<String>, mode: Mode, stopped: Bool) {
        let (wanted, why) = wanted(roots, mode: mode, stopped: stopped)
        for (root, id) in ids.sorted(by: { $0.key < $1.key }) where !wanted.contains(root) {
            power.release(id)
            ids[root] = nil
            note("keep awake: released for \(LeadMail.project(of: root)) (\(why))")
        }
        var refused: [String] = []
        for root in wanted.sorted() where ids[root] == nil {
            guard let id = power.hold(Self.name(root: root)) else {
                refused.append(root)
                continue
            }
            ids[root] = id
            note("keep awake: holding for \(LeadMail.project(of: root))")
        }
        let held = Set(ids.keys)
        let said = refused.isEmpty ? why
            : "the system refused the assertion for \(refused.map { LeadMail.project(of: $0) }.joined(separator: ", ")): asked again at the next refresh"
        lock.withLock { current = State(mode: mode, holding: held, why: said) }
    }
}
