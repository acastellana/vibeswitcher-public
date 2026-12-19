import Foundation

/// One holding host's grants. The hold can begin once, and ending it discards any outstanding ask.
public final class MacLoginGrant: @unchecked Sendable {
    public enum Session: Sendable { case locked, unlocked, unknown }
    public enum Window: Sendable { case inside, outside }
    public enum Hold: Sendable { case cold, replacement }
    public enum Event: UInt8, Sendable { case login = 1, unlock = 2 }
    public static let askByte: UInt8 = 7

    private enum State {
        case beforeHold
        case live(Event, mintedAt: UInt64, binding: Data)
        case loginProofSent(at: UInt64)
        case missedLogin
        case finished
    }

    private static let lifetime: UInt64 = 30_000_000_000
    private static let timeToOpen: UInt64 = 90_000_000_000
    private let continuousNanoseconds: @Sendable () -> UInt64
    private let randomBytes: @Sendable () -> Data?
    private let lock = NSLock()
    private var state = State.beforeHold
    private var lastReading: UInt64?

    /// Both sources are synchronous and sampled under the state lock. The random source supplies 22 fresh bytes.
    public init(continuousNanoseconds: @escaping @Sendable () -> UInt64, randomBytes: @escaping @Sendable () -> Data?) {
        self.continuousNanoseconds = continuousNanoseconds
        self.randomBytes = randomBytes
    }

    /// The window decision is made once at entry. A locked start inside it can still get an unlock grant later.
    public func enterHold(_ hold: Hold, window: Window, session: Session) -> Bool {
        lock.withLock {
            guard case .beforeHold = state else { return false }
            state = .finished
            guard hold == .cold, window == .inside, let now = advance() else { return false }
            switch session {
            case .unlocked: return mint(.login, at: now)
            case .locked: state = .missedLogin
            case .unknown: break
            }
            return false
        }
    }

    /// The caller supplies an observed lock-to-unlock transition and its console session reading.
    public func observedUnlock(session: Session) -> Bool {
        lock.withLock {
            guard let now = advance(), case .missedLogin = state, session == .unlocked else { return false }
            return mint(.unlock, at: now)
        }
    }

    /// Take at the proof send. Concurrent or stale senders cannot take a spent or superseded binding.
    public func takeForProof(_ event: Event) -> Data? {
        lock.withLock {
            guard let now = advance(), case .live(let current, _, let binding) = state, current == event else { return nil }
            state = event == .login ? .loginProofSent(at: now) : .finished
            return binding
        }
    }

    public func endHold() {
        lock.withLock { state = .finished }
    }

    /// Drop expired bytes before a send or an unlock decision. Subtracting elapsed time also works near UInt64.max.
    private func advance() -> UInt64? {
        let now = continuousNanoseconds()
        if let lastReading, now < lastReading {
            state = .finished
            return nil
        }
        lastReading = now
        switch state {
        case let .live(event, mintedAt, _) where now - mintedAt >= Self.lifetime:
            state = event == .login ? .missedLogin : .finished
        case let .loginProofSent(at) where now - at >= Self.timeToOpen:
            state = .missedLogin
        default: break
        }
        return now
    }

    private func mint(_ event: Event, at now: UInt64) -> Bool {
        guard let random = randomBytes(), random.count == 22 else {
            state = .finished
            return false
        }
        var binding = Data([Self.askByte, event.rawValue])
        withUnsafeBytes(of: now.bigEndian) { binding.append(contentsOf: $0) }
        binding.append(random)
        state = .live(event, mintedAt: now, binding: binding)
        return true
    }
}
