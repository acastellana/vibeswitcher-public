import Foundation
import VibeCore

/// A checked Mac node's host that waits for its record's key with no `start` to bring it (2026-12-06: "what happens if I
/// restart the Mac"; 2026-12-10, the owner: after a restart "the login .command opened Terminal but nobody was there to
/// Touch ID it … it should just boot it itself"). Once per host (launchd starts one per login), once it has waited
/// `delay()`, and only on the user's own node (its node lock, `main`):
///
/// - with the node's agent set to start at login (`vibeswitcher start --at-login`: its file's `RunAtLoad`), the host
///   itself asks, about 10 s after login: it runs this build's own `vibeswitcher start` on a pseudo-terminal it makes (no
///   Terminal window, no command file), whose Touch ID dialog names the record and the build, and posts a notification
///   giving the word that dialog starts with (what the terminal would have shown). The record's key leaves exactly as for
///   a `start` typed in Terminal: that pinned command line's `MacRecordKey.authorize` (presence: LocalAuthentication),
///   its Keychain read, `Grant.release` to this job's pinned host. The host never reads the key itself.
/// - cancelled, or not answered within the dialog's 60 s: a dialog of the host's own, with no time limit, "the node is
///   locked, waiting for Touch ID", Unlock with Touch ID / Not now. Unlock asks again; Not now (or a dialog that can't be
///   shown) posts a notification and the dialog comes back `reminder` later. One at a time: never two asks, nor an ask
///   and the dialog, at once.
/// - a `vibeswitcher start` typed meanwhile wins: the key it brings ends the wait (`ended`), the host's dialog is
///   closed, and nothing is asked again. A host-run start still on its Touch ID dialog is left to end by itself (60 s at
///   most): it may be past its approval and in its Keychain read, and a process in a keychain call is never killed.
/// - not set to start at login (a host a `start` kickstarted, that start having ended first): a notification after
///   `patienceAfterStart`, saying the one line to run.
public final class LoginWait: @unchecked Sendable {
    /// How the host's own "locked" dialog was answered.
    public enum Answer: Equatable, Sendable {
        /// Unlock with Touch ID: ask again.
        case unlock
        /// Not now: it comes back `reminder` later.
        case later
        /// It couldn't be shown, or was closed (the wait ended): as `later`.
        case unshown
    }

    /// What the host does outside itself, injected (a test opens no dialog, runs no command and posts no notification).
    public struct Steps: Sendable {
        /// The agent's file says the node starts at login.
        public var atLogin: @Sendable () -> Bool
        /// Runs `command` (this build's `start`) on a pseudo-terminal of the host's own, no window; `line` gets each line
        /// it writes there. Returns when it has ended: whether it exited 0.
        public var ask: @Sendable (_ command: [String], _ line: @escaping @Sendable (String) -> Void) -> Bool
        /// The host's own dialog saying `text`: returns once answered (no time limit) or closed by `close`.
        public var offer: @Sendable (_ text: String) -> Answer
        /// Closes the dialog `offer` shows, if it is up (and any `offer` that starts after it, unshown).
        public var close: @Sendable () -> Void
        /// A notification posted with this text.
        public var notify: @Sendable (_ text: String) -> Void
        /// A line for the host's log.
        public var log: @Sendable (String) -> Void
        /// Runs `work` `seconds` from now (the host's: a global queue; a test's: its own list, run when it says).
        public var after: @Sendable (_ seconds: TimeInterval, _ work: @escaping @Sendable () -> Void) -> Void
        /// Puts up the host's panel saying `text` (the word the Touch ID dialog starts with) without waiting; it stays
        /// until `hideWord`.
        public var showWord: @Sendable (_ text: String) -> Void
        /// Takes that panel down.
        public var hideWord: @Sendable () -> Void
        /// The command line the host would run is this build's pinned one, as it is now (its file's code is the record's
        /// row's `cli`); else nothing is run.
        public var pinned: @Sendable () -> Bool

        public init(atLogin: @escaping @Sendable () -> Bool,
                    ask: @escaping @Sendable (_ command: [String], _ line: @escaping @Sendable (String) -> Void) -> Bool,
                    offer: @escaping @Sendable (_ text: String) -> Answer, close: @escaping @Sendable () -> Void,
                    notify: @escaping @Sendable (String) -> Void, log: @escaping @Sendable (String) -> Void,
                    after: @escaping @Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void = { seconds, work in
                        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: work)
                    },
                    showWord: @escaping @Sendable (String) -> Void = { _ in }, hideWord: @escaping @Sendable () -> Void = {},
                    pinned: @escaping @Sendable () -> Bool) {
            self.atLogin = atLogin
            self.ask = ask
            self.offer = offer
            self.close = close
            self.notify = notify
            self.log = log
            self.after = after
            self.showWord = showWord
            self.hideWord = hideWord
            self.pinned = pinned
        }

        /// The Mac's: the agent's file at `plist` (label `label`); the command run on a pseudo-terminal through the host's
        /// session launcher (`PTYSpawn`, `launcher()`) with `environment`; `osascript`'s `display dialog` and
        /// `display notification`, the notification with a 30 s limit.
        public static func mac(plist: String, label: String, launcher: @escaping @Sendable () -> String, environment: [String],
                               pinned: @escaping @Sendable () -> Bool, log: @escaping @Sendable (String) -> Void) -> Steps {
            let dialog = HostDialog()
            let panel = WordPanel()
            return Steps(atLogin: { LoginWait.startsAtLogin(plist: plist, label: label) },
                         ask: { command, line in TerminalRun.run(launcher: launcher(), command: command, environment: environment, line: line) },
                         offer: { dialog.show($0) }, close: { dialog.close() },
                         notify: { text in DispatchQueue.global().async { LoginWait.post(text) } }, log: log,
                         showWord: { panel.show($0) }, hideWord: { panel.hide() }, pinned: pinned)
        }
    }

    /// The Mac's notification: `osascript`'s `display notification`, with a 30 s limit.
    @Sendable public static func post(_ text: String) {
        _ = Shell.run(executable: "/usr/bin/osascript", args: ["-e", "display notification \(quoted(text)) with title \"VibeSwitcher\""],
                      in: "/", env: ["PATH": "/usr/bin:/bin"], timeout: 30)
    }

    /// `text` as an AppleScript string.
    static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// What the notifications say, first.
    public static let waiting = "VibeSwitcher's node waits for your Touch ID"
    /// The host's own dialog.
    public static let locked = "VibeSwitcher's node is locked, waiting for your Touch ID to open its record. Nothing of it runs until then."
    /// Its buttons, the default last.
    public static let unlockButton = "Unlock with Touch ID"
    public static let laterButton = "Not now"
    /// The node's agent's label (`NodeAgent.label`).
    public static let label = "dev.vibeswitcher.node"
    /// How long a host waits for its key before it asks: 10 s after the host starts at login, the time for the session
    /// to settle, since the owner is at the Mac then and a start already asking is rare at login; a `start` that comes
    /// sooner ends the wait first (`ended`).
    public static let patience: TimeInterval = 10
    /// A host not set to start at login was kickstarted by a `start` that may still be on its Touch ID ask (60 s at most):
    /// it waits past that, as before.
    public static let patienceAfterStart: TimeInterval = 120
    /// How long after Not now (or a dialog that couldn't be shown) the host's dialog comes back.
    public static let reminder: TimeInterval = 15 * 60
    /// How long after its start gave way to a typed one the host's dialog comes back, if that start's key hasn't come:
    /// past the typed start's own dialog (60 s).
    public static let afterYield: TimeInterval = 75

    /// The start's environment: the account's home and name (from the user database, not the host's environment), a
    /// fixed PATH, a plain terminal. Nothing else: no variable of the job's reaches it.
    public static func environment(home: String, user: String) -> [String] {
        ["HOME=\(home)", "USER=\(user)", "LOGNAME=\(user)", "PATH=/usr/bin:/bin:/usr/sbin:/sbin", "TERM=dumb"]
    }

    /// Whether a start's wait status (`waitpid`'s) says it gave way to a typed start: its exit status, or ended by the
    /// typed start's signal before its dialog.
    public static func gaveWay(status: Int32) -> Bool {
        let signalled = status & 0x7f
        if signalled == 0 { return (status >> 8) & 0xff == LoginAsk.yieldedExit }
        return signalled == LoginAsk.cancelSignal
    }

    /// The panel's words while the Touch ID dialog is up.
    public static func wordPanel(word: String, commit: String) -> String {
        "VibeSwitcher's node is asking for your Touch ID to open its record (build \(commit.prefix(12))). "
            + "The Touch ID dialog starts with \(word): approve only that one. This panel goes when the dialog does."
    }

    /// How long this host waits before it tells: `patience` when the node starts at login, else `patienceAfterStart`.
    public func delay() -> TimeInterval { steps.atLogin() ? Self.patience : Self.patienceAfterStart }

    /// This build's command line (`<build>/bin/vibeswitcher`) and commit.
    public let cli: String
    public let commit: String
    private let steps: Steps
    private let lock = NSLock()
    private var told = false
    /// An ask or the dialog is under way (`unlocking`): nothing else starts one.
    private var busy = false
    /// The dialog is up (or about to be): what `ended` closes.
    private var offering = false
    private var done = false
    private var asks = 0

    public init(cli: String, commit: String, steps: Steps) {
        self.cli = cli
        self.commit = commit
        self.steps = steps
    }

    /// What the host runs to ask: this build's `start`, nothing else.
    public var command: [String] { [cli, "start"] }

    /// The line the notifications give to run.
    var line: String { ShellWord.singleQuoted(cli) + " start" }

    /// How many asks were started (a test's count).
    public var asked: Int { lock.withLock { asks } }

    /// Whether the agent's file at `plist` is `label`'s with `RunAtLoad` true. False when it can't be read.
    public static func startsAtLogin(plist: String, label: String) -> Bool {
        let fd = open(plist, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return false }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard let data = try? handle.read(upToCount: 64 * 1024),
              let read = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
              read["Label"] as? String == label else { return false }
        return read["RunAtLoad"] as? Bool ?? false
    }

    /// The record's key came (or the host gave up waiting): the dialog, if up, is closed, and nothing more is asked or
    /// told.
    public func ended() {
        let up: Bool = lock.withLock {
            done = true
            return offering
        }
        if up { steps.close() }
    }

    /// Arms the tell: after `after` seconds (`steps.after`), unless `ended` came first.
    public func arm(after: TimeInterval) {
        steps.after(after) { [self] in _ = tell() }
    }

    /// Tells, once: at login the host's own ask (then its dialog, as long as the wait lasts), else the notification.
    /// What it did ("asked" or "notification"), or nil when it had told already or the wait had ended. At login it returns
    /// once the ask and any dialog after it are over (the key came, or Not now).
    @discardableResult
    public func tell() -> String? {
        let go: Bool = lock.withLock {
            guard !told, !done else { return false }
            told = true
            return true
        }
        guard go else { return nil }
        if steps.atLogin() {
            return unlocking(from: .ask) ? "asked" : nil
        }
        steps.notify("\(Self.waiting): run \(line) in Terminal.")
        steps.log("the node's record waits for its key: a notification was posted")
        return "notification"
    }

    /// The dialog again (`reminder` after Not now): false when an ask or the dialog is under way, or the wait ended.
    @discardableResult
    public func bringBack() -> Bool { unlocking(from: .offer) }

    private enum Step { case ask, offer }

    /// The at-login loop, one at a time: the ask, and while the wait lasts the dialog after it, then the ask again on
    /// Unlock. Returns false at once when another is under way or the wait ended.
    private func unlocking(from first: Step) -> Bool {
        let go: Bool = lock.withLock {
            guard !done, !busy else { return false }
            busy = true
            return true
        }
        guard go else { return false }
        defer { lock.withLock { busy = false } }
        var next = first
        while true {
            switch next {
            case .ask:
                guard (lock.withLock { () -> Bool in
                    guard !done else { return false }
                    asks += 1
                    return true
                }) else { return true }
                guard steps.pinned() else {
                    steps.notify("\(Self.waiting): run \(line) in Terminal.")
                    steps.log("the node's record waits for its key: \(cli) isn't this build's pinned command line now, so the host ran nothing; a notification was posted")
                    return true
                }
                steps.log("the node's record waits for its key: this build's start runs on the host's own terminal, asking for Touch ID")
                let said = Said()
                let opened = steps.ask(command) { [self] text in
                    steps.log("start: \(text)")
                    if text.contains(LoginAsk.yieldedLine) { said.yield() }
                    // Each dialog's own word on the panel (a start can ask twice: a missing record's creation); the
                    // notification once (the host's posts it off this reader: the start's lines keep coming).
                    if let word = Self.word(in: text) {
                        steps.showWord(Self.wordPanel(word: word, commit: commit))
                        if said.first() {
                            steps.notify("\(Self.waiting) to open its record (build \(commit.prefix(12))). Its dialog starts with \(word): approve only that one.")
                        }
                    }
                }
                steps.hideWord()
                guard (lock.withLock { !done }) else { return true }
                if said.yielded {
                    // A typed start asks instead: its key ends the wait; if it doesn't come, the dialog after its own.
                    steps.log("the node's record still waits for its key: its start gave way to a vibeswitcher start typed meanwhile")
                    steps.after(Self.afterYield) { [self] in _ = bringBack() }
                    return true
                }
                steps.log("the node's record still waits for its key: the start \(opened ? "ended" : "didn't unlock it (cancelled, not answered, or refused)"); the host's dialog is shown")
                next = .offer
            case .offer:
                guard (lock.withLock { () -> Bool in
                    guard !done else { return false }
                    offering = true
                    return true
                }) else { return true }
                let answer = steps.offer(Self.locked)
                let over: Bool = lock.withLock {
                    offering = false
                    return done
                }
                if over { return true }
                if answer == .unlock {
                    next = .ask
                    continue
                }
                steps.notify("\(Self.waiting): the node stays locked. Its dialog comes back in \(Int(Self.reminder / 60)) minutes, or run \(line) in Terminal.")
                steps.log("the node's record still waits for its key: the host's dialog was \(answer == .later ? "put off" : "not shown"); it comes back in \(Int(Self.reminder)) s")
                steps.after(Self.reminder) { [self] in _ = bringBack() }
                return true
            }
        }
    }

    /// The word a start's line says its Touch ID dialog starts with (`TypedWord.approvalNote`), or nil.
    static func word(in line: String) -> String? {
        let marker = "Its dialog starts with "
        guard let start = line.range(of: marker)?.upperBound else { return nil }
        let word = line[start...].prefix { $0 != ":" && $0 != " " }
        return word.isEmpty || word.count > 64 ? nil : String(word)
    }

    /// Whether the word was given yet (once per ask), and whether the start gave way to a typed one.
    private final class Said: @unchecked Sendable {
        private let lock = NSLock()
        private var given = false
        private var gaveWay = false
        func first() -> Bool { lock.withLock { defer { given = true }; return !given } }
        func yield() { lock.withLock { gaveWay = true } }
        var yielded: Bool { lock.withLock { gaveWay } }
    }
}

/// The host's own "locked" dialog on the Mac: `osascript`'s `display dialog`, no time limit, closed by `close` (the
/// osascript ended: it is in no keychain call).
final class HostDialog: @unchecked Sendable {
    private let lock = NSLock()
    private var pid: pid_t?
    private var closed = false

    func show(_ text: String) -> LoginWait.Answer {
        let script = "display dialog \(LoginWait.quoted(text)) with title \"VibeSwitcher node\" buttons {\(LoginWait.quoted(LoginWait.laterButton)), "
            + "\(LoginWait.quoted(LoginWait.unlockButton))} default button \(LoginWait.quoted(LoginWait.unlockButton)) with icon caution"
        var fds: [Int32] = [-1, -1]
        guard Sys.pipeClosedOnExec(&fds) == 0 else { return .unshown }
        var spawn = Platform.Spawn(executable: "/usr/bin/osascript", arguments: ["/usr/bin/osascript", "-e", script])
        spawn.environment = ["PATH=/usr/bin:/bin"]
        spawn.directory = "/"
        spawn.stdin = .path("/dev/null", flags: O_RDONLY)
        spawn.stdout = .descriptor(fds[1])
        spawn.stderr = .path("/dev/null", flags: O_WRONLY)
        // Nothing else of the host's: no lock, socket or terminal.
        spawn.keep = []
        let started = spawn.start()
        Sys.close(fds[1])
        defer { Sys.close(fds[0]) }
        guard case .success(let child) = started else { return .unshown }
        let shut: Bool = lock.withLock {
            pid = child
            return closed
        }
        if shut { kill(child, SIGTERM) }
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while true {
            let got = read(fds[0], &buffer, buffer.count)
            if got > 0 { output.append(contentsOf: buffer[0..<got]) } else if got < 0, errno == EINTR { continue } else { break }
        }
        var status: Int32 = 0
        while waitpid(child, &status, 0) < 0, errno == EINTR {}
        lock.withLock { pid = nil }
        let said = String(decoding: output, as: UTF8.self)
        guard status == 0 else { return .unshown }
        return said.contains("button returned:\(LoginWait.unlockButton)") ? .unlock : .later
    }

    func close() {
        let up: pid_t? = lock.withLock {
            closed = true
            return pid
        }
        if let up { kill(up, SIGTERM) }
    }
}

/// The host's panel naming the word the Touch ID dialog starts with, while that dialog is up: `osascript`'s `display
/// dialog` with one button and no time limit, put up without waiting, taken down by `hide` (the osascript ended). It
/// asks nothing and starts nothing: its button only closes it.
final class WordPanel: @unchecked Sendable {
    private let lock = NSLock()
    private var shown = 0
    private var pid: pid_t?

    func show(_ text: String) {
        // One panel: a new word replaces the one up.
        let (turn, old): (Int, pid_t?) = lock.withLock {
            shown += 1
            defer { pid = nil }
            return (shown, pid)
        }
        if let old { kill(old, SIGTERM) }
        DispatchQueue.global().async { [self] in
            let script = "display dialog \(LoginWait.quoted(text)) with title \"VibeSwitcher node\" buttons {\"OK\"} default button \"OK\""
            var spawn = Platform.Spawn(executable: "/usr/bin/osascript", arguments: ["/usr/bin/osascript", "-e", script])
            spawn.environment = ["PATH=/usr/bin:/bin"]
            spawn.directory = "/"
            spawn.stdin = .path("/dev/null", flags: O_RDONLY)
            spawn.stdout = .path("/dev/null", flags: O_WRONLY)
            spawn.stderr = .path("/dev/null", flags: O_WRONLY)
            // Nothing else of the host's: no lock, socket or terminal.
            spawn.keep = []
            guard case .success(let child) = spawn.start() else { return }
            let current: Bool = lock.withLock {
                guard shown == turn else { return false }
                pid = child
                return true
            }
            if !current { kill(child, SIGTERM) }
            var status: Int32 = 0
            while waitpid(child, &status, 0) < 0, errno == EINTR {}
            lock.withLock { if pid == child { pid = nil } }
        }
    }

    func hide() {
        let up: pid_t? = lock.withLock {
            shown += 1
            defer { pid = nil }
            return pid
        }
        if let up { kill(up, SIGTERM) }
    }
}

/// A command run on a pseudo-terminal of the host's own (`PTYSpawn`: its controlling terminal, in a session of its
/// own), no window: what it writes there read line by line, then its exit.
enum TerminalRun {
    static func run(launcher: String, command: [String], environment: [String], line: @Sendable (String) -> Void) -> Bool {
        guard let program = command.first else { return false }
        var size = winsize(ws_row: 24, ws_col: 160, ws_xpixel: 0, ws_ypixel: 0)
        var failure: Int32 = 0
        guard let child = PTYSpawn.spawn(launcher: launcher, executable: program, args: command, env: environment, directory: "/",
                                         size: &size, failure: &failure) else {
            line("couldn't be started (errno \(failure))")
            return false
        }
        defer { Sys.close(child.masterFD) }
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        func flush(_ bytes: Data) {
            let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if !text.isEmpty { line(text) }
        }
        while true {
            let got = read(child.masterFD, &buffer, buffer.count)
            if got > 0 {
                pending.append(contentsOf: buffer[0..<got])
                while let end = pending.firstIndex(of: 10) {
                    flush(pending[pending.startIndex..<end])
                    pending.removeSubrange(pending.startIndex...end)
                }
            } else if got < 0, errno == EINTR {
                continue
            } else {
                break
            }
        }
        flush(pending)
        var status: Int32 = 0
        while waitpid(child.pid, &status, 0) < 0, errno == EINTR {}
        // A start that gave way to a typed one, whose line the terminal may have dropped as it ended: its exit status, or
        // the signal itself (taken before its dialog, where it ends the start).
        if LoginWait.gaveWay(status: status) { line(LoginAsk.yieldedLine) }
        return status == 0
    }
}
