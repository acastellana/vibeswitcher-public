import Foundation
import VibeCore

/// The host's vault as this server's own calls find it (`HostLink.vault`, `vaultV2`: each a fresh connection through
/// the connector). On 2026-12-05 the user's node lived 17 hours with its main link to the host welcomed and every
/// vault call failing: each fresh connection was closed on the server's side before the host read its first bytes (the
/// host, reading them with their sender gone, logged "pid … is no longer the one sending on its connection: it's no one
/// to the vault now"; the server said "the session host closed the connection before answering"), so every state change
/// was answered "not recorded in the host's vault", `stop` included, and nothing ended it but a `launchctl bootout` by
/// hand. Its cause (review P1, measured on this Mac): one call that gave up after its request left the host's answer
/// queued, so every later call took the previous one's connection, which had waited on the connector since, and the
/// Mac's kernel breaks a socket held only by a message in transit for about 100 ms; both are fixed
/// (`HostConnector.dropStale`, `ClientConnection.inTransit`). This watch stays as the backstop, so that any such state is short: calls that fail so (`Outcome.fault`), none answered between them, for
/// `window` seconds and at least `calls` of them, make the link broken once (`HostLink.onVaultBroken`), and the server
/// exits then, its connector left open, so its host starts a fresh one (`ServerChild`), with a fresh connector.
///
/// A call that wasn't answered in time (`Outcome.slow`: a host busy, the connector's lock held) neither counts nor
/// clears: a fresh server doesn't help a slow host. Thread-safe: calls are made from any thread.
public final class VaultCallWatch: @unchecked Sendable {
    /// What one call came to.
    public enum Outcome: Equatable, Sendable {
        /// The host answered it (its vault's refusal too).
        case answered
        /// It failed so that no answer will come on this server's connections: closed before answering, the connector
        /// failing, or answered as no one's (`HostProtocol.unauthorized`): why, in the server's words.
        case fault(String)
        /// Not answered within its wait: neither.
        case slow
    }

    /// The faults since the last answer: when the first came (the watch's clock), how many, and the last one's why.
    public struct Streak: Equatable, Sendable {
        public var since: TimeInterval
        public var calls: Int
        public var why: String
    }

    /// How long faults with no answer between them make the link broken, and how many at least.
    public let window: TimeInterval
    public let calls: Int
    private let now: () -> TimeInterval
    private let lock = NSLock()
    private var streak: Streak?
    private var told = false
    /// Told once (from the thread of the call that crossed), the streak's words: the link is broken. The link's own
    /// (`HostLink.onVaultBroken`) unless a test watches the watch alone.
    public var onBroken: ((String) -> Void)? {
        get { lock.withLock { broken } }
        set { lock.withLock { broken = newValue } }
    }
    private var broken: ((String) -> Void)?
    /// Told after each fault (from the call's thread): the link reads the vault again until it answers (`HostLink`).
    public var onFault: (() -> Void)? {
        get { lock.withLock { faulted } }
        set { lock.withLock { faulted = newValue } }
    }
    private var faulted: (() -> Void)?

    /// Whether the link was told broken since the last `restart`.
    public var hasTold: Bool { lock.withLock { told } }

    public init(window: TimeInterval, calls: Int, now: @escaping () -> TimeInterval) {
        self.window = window
        self.calls = calls
        self.now = now
    }

    /// The faults since the last answer, nil after one (or before any call).
    public var current: Streak? { lock.withLock { streak } }

    /// What the faults since the last answer say, for `status` (`host.vaultUnanswered`, which `stop` takes for a server
    /// that can't record its stop): nil when the last call that came to something was answered, or fewer than `calls`
    /// have failed since, or within less than `window` (one dropped connection, or a few during a switch's handover,
    /// isn't a server that can't record: a stop then is retried by hand, not unloaded unrecorded).
    public var unanswered: String? {
        lock.withLock { streak }.flatMap { streak in
            guard streak.calls >= calls, now() - streak.since >= window else { return nil }
            let seconds = max(0, Int(now() - streak.since))
            return "\(streak.calls) call\(streak.calls == 1 ? "" : "s") in \(seconds) s, none answered: \(streak.why)"
        }
    }

    /// Watched from now as from nothing: no streak, and the link may be told broken again (a fresh welcome, or a streak
    /// that crossed while the link wasn't welcomed).
    public func restart() { lock.withLock { streak = nil; told = false } }

    /// One call's outcome. A fault that makes the streak cross (`window` and `calls` both) tells `onBroken`, once.
    public func record(_ outcome: Outcome) {
        let crossed: String? = lock.withLock {
            switch outcome {
            case .answered:
                streak = nil
                return nil
            case .slow:
                return nil
            case .fault(let why):
                let at = now()
                var next = streak ?? Streak(since: at, calls: 0, why: why)
                next.calls += 1
                next.why = why
                streak = next
                guard !told, next.calls >= calls, at - next.since >= window else { return nil }
                told = true
                return "the host's vault answered none of this server's last \(next.calls) calls in \(Int(at - next.since)) s (\(why))"
            }
        }
        if let crossed, let tell = onBroken { tell(crossed) }
        if case .fault = outcome, let fault = onFault { fault() }
    }

    /// `call` made, its outcome recorded: what it threw, or what it returned (`refusedAsNoOne`: a reply that is the
    /// host's refusal of a caller that is no one to it).
    func watching<T>(_ call: () throws -> T, refusedAsNoOne: (T) -> Bool) rethrows -> T {
        do {
            let reply = try call()
            record(refusedAsNoOne(reply) ? .fault("the host answered as to no one: \(HostProtocol.unauthorized)") : .answered)
            return reply
        } catch {
            record(Self.outcome(of: error))
            throw error
        }
    }

    /// What a call's error says: a wait that ran out is `.slow`, anything else a fault.
    static func outcome(of error: Error) -> Outcome {
        if let failure = error as? HostLink.Failure, failure.message == HostLink.unansweredInTime { return .slow }
        if let failure = error as? HostConnector.Failure, failure == .timedOut { return .slow }
        return .fault("\(error)")
    }
}
