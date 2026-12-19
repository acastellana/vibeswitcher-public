import Foundation

/// The host's own Touch ID ask at login (`LoginWait`: this build's `vibeswitcher start`, run by the host on a terminal of
/// its own) and a `vibeswitcher start` typed meanwhile never both hold a Touch ID dialog: the typed one wins.
///
/// - Every Mac `start` claims the ask before its dialog (`take`): `asking` in the node's root, "pid P ticks T", made
///   exclusively (a fresh file linked into place: the first wins), and released after (`release`, only by its maker).
///   A record whose process no longer runs as recorded is stale and taken over.
/// - A typed start that finds the host's own start holding it (a child of the node's job, as recorded, running a
///   pinned command line's code) sends it `cancelSignal` and waits for it to end, then claims. That start, on its
///   dialog, takes the signal as "cancel" (`Cancelling`): the dialog goes, nothing is read, it says `yieldedLine` and ends.
///   Before its dialog the signal ends it (nothing read yet); after, it is ignored (never killed in its Keychain read):
///   the typed start waits for it to end, and then finds the node open, or asks.
/// - The host's own start that finds a typed start holding it doesn't ask: it says `yieldedLine` and ends. Either way the
///   host (`LoginWait`) then waits for the typed start's key instead of showing its own dialog.
///
/// What the record lets another process of the user's do: send that signal to the host's start (which only declines:
/// the node stays locked, as if the owner pressed Cancel), or hold the record so the host's start doesn't ask (the same).
/// It releases nothing and widens nothing.
public enum LoginAsk {
    /// The record's name in the node's root.
    public static let name = "asking"
    /// What a start that gave way says on its terminal (the host reads it).
    public static let yieldedLine = "cancelled: a vibeswitcher start typed meanwhile asks instead"
    /// The exit status of a start that gave way (the host reads it too: the line can be lost when the start ends first).
    public static let yieldedExit: Int32 = 75
    /// The signal a typed start sends.
    public static let cancelSignal = SIGUSR1

    /// Claims the ask for `me` in `root`: true when this made the record (none was there).
    public static func claim(root: String, me: Platform.Processes.Link) -> Bool {
        let path = (root as NSString).appendingPathComponent(name)
        let temporary = path + ".\(me.pid)"
        unlink(temporary)
        let fd = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        let text = "pid \(me.pid) ticks \(me.startTicks)\n"
        let wrote = text.withCString { Sys.write(fd, $0, strlen($0)) } == text.utf8.count
        Sys.close(fd)
        defer { unlink(temporary) }
        return wrote && link(temporary, path) == 0
    }

    /// Releases `me`'s claim: the record removed when it names `me`.
    public static func release(root: String, me: Platform.Processes.Link) {
        guard let held = recorded(root: root), held.pid == me.pid, held.ticks == me.startTicks else { return }
        unlink((root as NSString).appendingPathComponent(name))
    }

    /// The record in `root`: pid and start, or nil (none, a link, another user's, unreadable).
    public static func recorded(root: String, uid: uid_t = getuid()) -> (pid: pid_t, ticks: UInt64)? {
        let fd = open((root as NSString).appendingPathComponent(name), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { Sys.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == uid else { return nil }
        var bytes = [UInt8](repeating: 0, count: 128)
        let got = bytes.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        guard got > 0 else { return nil }
        let words = String(decoding: bytes[0..<got], as: UTF8.self).split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
        guard words.count == 4, words[0] == "pid", words[2] == "ticks", let pid = pid_t(words[1]), pid > 0,
              let ticks = UInt64(words[3]) else { return nil }
        return (pid, ticks)
    }

    /// What `yield` looks at and does, injected (a test signals nothing real).
    public struct Steps {
        public var link: (pid_t) -> Platform.Processes.Link?
        public var code: (pid_t) -> Data?
        public var signal: (pid_t) -> Void
        public var pause: () -> Void
        public var now: () -> Date

        public init(link: @escaping (pid_t) -> Platform.Processes.Link?, code: @escaping (pid_t) -> Data?, signal: @escaping (pid_t) -> Void,
                    pause: @escaping () -> Void, now: @escaping () -> Date) {
            self.link = link
            self.code = code
            self.signal = signal
            self.pause = pause
            self.now = now
        }

        public static let system = Steps(link: Platform.Processes.link, code: { Platform.CodeIdentity.running($0)?.cdhash },
                                         signal: { _ = kill($0, LoginAsk.cancelSignal) }, pause: { usleep(50_000) }, now: Platform.Clock.steadyDate)
    }

    /// How a start's claim went.
    public enum Turn: Equatable, Sendable {
        /// This start holds the ask; `gaveWay`: the host's own start was cancelled for it first.
        case claimed(gaveWay: Bool)
        /// Another start holds it: for the host's own start, a typed start (it doesn't ask); for a typed start, another
        /// typed start (the owner's own two: it asks anyway).
        case held
    }

    /// A start's claim before its dialog: `me`, `hostsOwn` when it is the host's own start at login (a child of `job`).
    /// A typed start cancels the host's own start holding the ask and waits for it to end (`limit` seconds at most).
    public static func take(root: String, me: Platform.Processes.Link, job: pid_t, pinned: [Data], hostsOwn: Bool,
                            limit: TimeInterval = 15, steps: Steps = .system) -> Turn {
        var gaveWay = false
        for _ in 0..<4 {
            if claim(root: root, me: me) { return .claimed(gaveWay: gaveWay) }
            guard let (pid, ticks) = recorded(root: root) else {
                // Gone meanwhile, or not a record of ours (a link, another user's, unreadable): removed, and claimed again.
                unlink((root as NSString).appendingPathComponent(name))
                continue
            }
            guard let link = steps.link(pid), link.startTicks == ticks else {
                // Its process ended without releasing it: stale.
                unlink((root as NSString).appendingPathComponent(name))
                continue
            }
            let holdersHosts = job > 0 && link.parent == job && pid != me.pid && steps.code(pid).map(pinned.contains) == true
            guard !hostsOwn, holdersHosts else { return .held }
            steps.signal(pid)
            gaveWay = true
            let deadline = steps.now().addingTimeInterval(limit)
            while let still = steps.link(pid), still.startTicks == ticks, steps.now() < deadline { steps.pause() }
        }
        return .held
    }

    /// A start's Touch ID ask that `cancelSignal` cancels while it is up (and only then): `during` runs the ask with a cancel
    /// hook; the signal is ignored before and after. Returns what `ask` returned and whether the signal came.
    public final class Cancelling: @unchecked Sendable {
        private let lock = NSLock()
        private var hooks: [() -> Void] = []
        private var fired = false

        public init() {}

        /// Registers what cancels the ask; run at once when the signal already came.
        public func onCancel(_ hook: @escaping () -> Void) {
            let now: Bool = lock.withLock {
                if fired { return true }
                hooks.append(hook)
                return false
            }
            if now { hook() }
        }

        /// The signal came: every hook runs, once.
        public func cancel() {
            let run: [() -> Void] = lock.withLock {
                guard !fired else { return [] }
                fired = true
                defer { hooks = [] }
                return hooks
            }
            run.forEach { $0() }
        }

        public var cancelled: Bool { lock.withLock { fired } }

        /// Runs `ask` with `cancelSignal` taken as `cancel` meanwhile (a dispatch source; the signal ignored before, so it never
        /// ends the process, and left ignored after).
        public static func around<T>(_ ask: (Cancelling) -> T) -> (T, cancelled: Bool) {
            let cancelling = Cancelling()
            _ = signal(LoginAsk.cancelSignal, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: LoginAsk.cancelSignal, queue: .global())
            source.setEventHandler { cancelling.cancel() }
            source.resume()
            let result = ask(cancelling)
            source.cancel()
            return (result, cancelling.cancelled)
        }
    }
}
