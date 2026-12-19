import Foundation

/// Typing into the watched terminals from this machine's page, phase 1 (the v2 design's "Typing from the page, phase
/// 1"; phase 2's remembered setting retires it): one Bool in this process's memory behind one lock.
///
/// - Off at every start: a new node process makes a new one. It is never read from or written to the vault, a file,
///   the journal, the host or the page's storage, so a restart or an update leaves it off.
/// - Except under a lasting pairing (`web_pairing lasting`, the user's one act for it, with their voice): while the
///   vault keeps a lasting key (`lasting`, `ActingPages.keepsLasting`) typing is on as well, across restarts and
///   updates (the vault is where it is kept), until the setting is turned off or `web --revoke` takes the keys. On by
///   that alone, it is on for the lasting browser's pairings alone: each frame's check is told so (`lastingOnly`,
///   `ActingPages.typesNow`), and a check that can't tell (`handOff(if:)`, `allows(_:)`) passes nothing then.
/// - Only a terminal sets it (`web.typing.on`, `web.typing.off`, the user's voice on the node's socket: `Requests`).
/// - A frame is handed to the host link only inside `handOff`, under the same lock, and only while the switch is on and
///   the frame's live check passes then. So once `set(false)` returns, no frame is handed off; one handed off before it
///   may still land (the one non-promise).
public final class PageTyping: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    private var changed: (@Sendable (Bool) -> Void)?
    private var lastingOn: (@Sendable () -> Bool)?
    /// What `changed` was last told (`refresh` tells it again only when that moved).
    private var told = false

    public init() {}

    /// Whether the switch is on now (the terminal's, or a lasting pairing's).
    public var isOn: Bool { lock.withLock { effective } }

    private var effective: Bool { on || (lastingOn?() ?? false) }

    /// Whether a lasting pairing keeps typing on (`NodeLive`: the vault keeps a lasting key). Asked under this lock, so
    /// it must not take it. Set once, at wiring.
    public var lasting: (@Sendable () -> Bool)? {
        get { lock.withLock { lastingOn } }
        set { lock.withLock { lastingOn = newValue } }
    }

    /// Whether a lasting pairing keeps typing on now (the terminal's off doesn't end it).
    public var lastingKeepsOn: Bool { lock.withLock { lastingOn?() ?? false } }

    /// The lasting pairing changed (a key kept, a revoke, the setting off, the vault's first answer): the open streams
    /// told when typing's state moved.
    public func refresh() {
        let tell = lock.withLock { () -> ((@Sendable (Bool) -> Void), Bool)? in
            let now = effective
            guard now != told, let changed else { return nil }
            told = now
            return (changed, now)
        }
        tell.map { $0.0($0.1) }
    }

    /// Called after each change, with the switch as it is then, outside the lock (`NodeLive`: each open terminal stream
    /// told whether its page types now). Set once, at wiring.
    public var onChange: (@Sendable (Bool) -> Void)? {
        get { lock.withLock { changed } }
        set { lock.withLock { changed = newValue } }
    }

    /// The terminal's on or off. Off waits for a hand-off under way to finish: once this returns, none starts.
    public func set(_ value: Bool) {
        let tell = lock.withLock { () -> ((@Sendable (Bool) -> Void)?, Bool) in
            on = value
            told = effective
            return (changed, told)
        }
        tell.0?(tell.1)
    }

    /// `handOff` run under the lock when the switch is on and `allowed` says yes now (asked under the lock too); whether
    /// it ran. `allowed` and `handOff` must not set the switch. On by a lasting pairing alone, nothing: `allowed` can't
    /// tell the lasting browser's pairing from another (`handOff(judging:)` can).
    public func handOff(if allowed: () -> Bool, _ handOff: () -> Void) -> Bool {
        self.handOff(judging: { !$0 && allowed() }, handOff)
    }

    /// `handOff` run under the lock when `allowed` says yes now, asked under the lock with whether the switch is on by a
    /// lasting pairing alone (`true`: the terminal's switch is off, so only a lasting browser's own pairing may type;
    /// `false`: the terminal's on, as ever). Not asked while neither is on. `allowed` and `handOff` must not set the switch.
    public func handOff(judging allowed: (_ lastingOnly: Bool) -> Bool, _ handOff: () -> Void) -> Bool {
        lock.withLock {
            guard let lastingOnly = gate, allowed(lastingOnly) else { return false }
            handOff()
            return true
        }
    }

    /// Under the lock: nil while off; `true` when on by a lasting pairing alone; `false` when the terminal's switch is on.
    private var gate: Bool? { on ? false : (lastingOn?() ?? false) ? true : nil }

    /// Waits for a hand-off under way to finish (`ActingPages.published`): called after a lowering is published, before
    /// its request answers, so a frame judged on the old state has been handed off by then and every later one is judged
    /// on the new.
    public func barrier() { lock.withLock {} }

    /// Whether a frame judged by `allowed` would be handed off now (what a page is told it may do), under the lock. On by
    /// a lasting pairing alone, no (`allows(judging:)` can tell).
    public func allows(_ allowed: () -> Bool) -> Bool {
        allows(judging: { !$0 && allowed() })
    }

    /// Whether a frame judged by `allowed` (told whether the switch is on by a lasting pairing alone, as `handOff(judging:)`)
    /// would be handed off now, under the lock.
    public func allows(judging allowed: (_ lastingOnly: Bool) -> Bool) -> Bool {
        lock.withLock { gate.map(allowed) ?? false }
    }

    /// The open streams told again whatever moved (a lasting browser's pairing proven or ended while typing's on stays on:
    /// which page types changed, not the switch).
    public func retell() {
        let tell = lock.withLock { () -> ((@Sendable (Bool) -> Void), Bool)? in
            told = effective
            return changed.map { ($0, told) }
        }
        tell.map { $0.0($0.1) }
    }
}
