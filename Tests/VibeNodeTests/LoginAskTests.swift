import Foundation
import Testing
import VibeCore

/// One Touch ID dialog at a time at login, a typed start's first (`LoginAsk`): the claim in the node's root, the typed
/// start making the host's own start give way, the host's own start not asking while a typed one does, and the cancel
/// that only declines. The processes are the test's (links, code and signals through `LoginAsk.Steps`); nothing is
/// signalled for real and no Touch ID is asked.
struct LoginAskTests {
    let scratch = Scratch()

    static let job: pid_t = 500
    static let pinned = Data(repeating: 3, count: 20)
    static let hostsStart = Platform.Processes.Link(pid: 600, parent: job, startTicks: 6, terminal: nil)
    static let typed = Platform.Processes.Link(pid: 700, parent: 1, startTicks: 7, terminal: nil)

    /// Processes the test says run, by pid; a signal ends the one it reaches when `endsOnSignal`.
    final class World: @unchecked Sendable {
        private let lock = NSLock()
        private var running: [pid_t: Platform.Processes.Link]
        private var codes: [pid_t: Data]
        private var sent: [pid_t] = []
        let endsOnSignal: Bool
        init(_ links: [Platform.Processes.Link], code: Data = LoginAskTests.pinned, endsOnSignal: Bool = true) {
            running = Dictionary(uniqueKeysWithValues: links.map { ($0.pid, $0) })
            codes = Dictionary(uniqueKeysWithValues: links.map { ($0.pid, code) })
            self.endsOnSignal = endsOnSignal
        }
        var signalled: [pid_t] { lock.withLock { sent } }
        var steps: LoginAsk.Steps {
            LoginAsk.Steps(link: { pid in self.lock.withLock { self.running[pid] } },
                           code: { pid in self.lock.withLock { self.codes[pid] } },
                           signal: { pid in self.lock.withLock {
                               self.sent.append(pid)
                               if self.endsOnSignal { self.running[pid] = nil }
                           } },
                           pause: {}, now: { Date() })
        }
    }

    func root(_ name: String) throws -> String {
        let path = scratch.url(name).path
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return path
    }

    /// The claim is exclusive and released only by its maker.
    @Test func theClaimIsOnesAtATime() throws {
        let root = try root("claim")
        #expect(LoginAsk.claim(root: root, me: Self.typed))
        #expect(!LoginAsk.claim(root: root, me: Self.hostsStart))
        LoginAsk.release(root: root, me: Self.hostsStart)
        #expect(LoginAsk.recorded(root: root).map { $0.pid } == Self.typed.pid, "released by another process")
        LoginAsk.release(root: root, me: Self.typed)
        #expect(LoginAsk.recorded(root: root) == nil)
    }

    /// A typed start finding the host's own start on its dialog cancels it (the signal), waits for it to end, then claims.
    @Test func aTypedStartMakesTheHostsOwnAskGiveWay() throws {
        let root = try root("typed")
        #expect(LoginAsk.claim(root: root, me: Self.hostsStart))
        let world = World([Self.hostsStart, Self.typed])
        let turn = LoginAsk.take(root: root, me: Self.typed, job: Self.job, pinned: [Self.pinned], hostsOwn: false, steps: world.steps)
        #expect(turn == .claimed(gaveWay: true) && world.signalled == [Self.hostsStart.pid], "\(turn) \(world.signalled)")
        #expect(LoginAsk.recorded(root: root).map { $0.pid } == Self.typed.pid)
    }

    /// The host's own start finding a typed start holding the ask doesn't ask, and signals nothing.
    @Test func theHostsOwnStartDoesntAskWhileATypedOneDoes() throws {
        let root = try root("host")
        #expect(LoginAsk.claim(root: root, me: Self.typed))
        let world = World([Self.hostsStart, Self.typed])
        let turn = LoginAsk.take(root: root, me: Self.hostsStart, job: Self.job, pinned: [Self.pinned], hostsOwn: true, steps: world.steps)
        #expect(turn == .held && world.signalled.isEmpty)
        #expect(LoginAsk.recorded(root: root).map { $0.pid } == Self.typed.pid)
    }

    /// Only the host's own start is ever signalled: not another typed start, not a process of another parent or code, and
    /// a record whose process ended is stale and taken over.
    @Test func onlyTheHostsOwnStartIsSignalled() throws {
        let other = Platform.Processes.Link(pid: 800, parent: 1, startTicks: 8, terminal: nil)
        let root = try root("only")
        #expect(LoginAsk.claim(root: root, me: other))
        let typedHeld = World([other, Self.typed])
        #expect(LoginAsk.take(root: root, me: Self.typed, job: Self.job, pinned: [Self.pinned], hostsOwn: false, steps: typedHeld.steps) == .held)
        #expect(typedHeld.signalled.isEmpty)

        LoginAsk.release(root: root, me: other)
        #expect(LoginAsk.claim(root: root, me: Self.hostsStart))
        let unpinned = World([Self.hostsStart, Self.typed], code: Data(repeating: 9, count: 20))
        #expect(LoginAsk.take(root: root, me: Self.typed, job: Self.job, pinned: [Self.pinned], hostsOwn: false, steps: unpinned.steps) == .held)
        #expect(unpinned.signalled.isEmpty, "a process not running a pinned command line was signalled")

        let ended = World([Self.typed])
        #expect(LoginAsk.take(root: root, me: Self.typed, job: Self.job, pinned: [Self.pinned], hostsOwn: false, steps: ended.steps)
            == .claimed(gaveWay: false))
        #expect(ended.signalled.isEmpty)
    }

    /// The host's own start past its dialog ignores the signal (it may be in its Keychain read): the typed start waits
    /// its limit, then asks anyway; nothing was killed.
    @Test func aStartPastItsDialogIsWaitedForNotKilled() throws {
        let root = try root("past")
        #expect(LoginAsk.claim(root: root, me: Self.hostsStart))
        let world = World([Self.hostsStart, Self.typed], endsOnSignal: false)
        let turn = LoginAsk.take(root: root, me: Self.typed, job: Self.job, pinned: [Self.pinned], hostsOwn: false, limit: 0, steps: world.steps)
        #expect(turn == .held && !world.signalled.isEmpty)
    }

    /// The cancel only declines, once, and a cancel that came before the ask registered still reaches it.
    @Test func theCancelRunsEachHookOnce() {
        let cancelling = LoginAsk.Cancelling()
        let count = Counter()
        cancelling.onCancel { count.add() }
        cancelling.cancel()
        cancelling.cancel()
        #expect(count.value == 1 && cancelling.cancelled)
        cancelling.onCancel { count.add() }
        #expect(count.value == 2)
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func add() { lock.withLock { n += 1 } }
        var value: Int { lock.withLock { n } }
    }
}
