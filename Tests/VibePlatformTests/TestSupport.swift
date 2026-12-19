import Foundation
import Testing
import VibePlatform

/// How long a wait may go on before the test calls it hung: only a guard, never a measure of speed.
let hangGuard: TimeInterval = 300

/// A hang guard's budget, spent only by the time a wait spends waiting: each look is charged the awake time since the
/// one before, at most `Patience.most`. A test process frozen for minutes (macOS CI on 2026-11-29: every test resumed in
/// the same instant after 637-680 s) or starved by a loaded runner spends a second of it at most, so a wait isn't given
/// up the moment the process resumes, before what it waits on has run; a wait whose event never comes still ends, after
/// `seconds` of looking. A hang guard, never a pace. `WallClockWaitLintTests` keeps wall-clock deadlines (`Date()`
/// compared, `.timeIntervalSinceNow`) out of tests: a wait's bound is one of these.
struct Patience {
    /// The most one look is charged: a look takes a poll's slice (milliseconds) and the condition's own time.
    static let most: TimeInterval = 1
    private(set) var left: TimeInterval
    private var last: TimeInterval
    private let awake: () -> TimeInterval
    init(_ seconds: TimeInterval = hangGuard, awake: @escaping () -> TimeInterval = Platform.Clock.awakeSeconds) {
        left = seconds
        self.awake = awake
        last = awake()
    }
    /// Charges the time since the last look (at most `most`): whether any patience is left.
    mutating func lasts() -> Bool {
        let now = awake()
        left -= min(max(now - last, 0), Self.most)
        last = now
        return left > 0
    }
    /// Waits until `fd` has one of `events` (input, by default), in poll slices of a second at most, each charged as a
    /// look: whether it did before patience ran out (false too on a poll error other than EINTR).
    mutating func ready(_ fd: Int32, for events: Int32 = Int32(POLLIN)) -> Bool {
        while lasts() {
            var waiting = pollfd(fd: fd, events: Int16(events), revents: 0)
            let found = poll(&waiting, 1, Int32((min(left, Self.most) * 1_000).rounded(.up)))
            if found > 0 { return true }
            if found < 0, errno != EINTR { return false }
        }
        return false
    }
    /// Sleeps one poll slice of `seconds`, then charges it as a look: whether patience is left. A blocking loop's
    /// look, `while !done, patience.waited(0.02) {}`, ends on its event (`done`) and is bounded by the patience.
    mutating func waited(_ seconds: TimeInterval) -> Bool {
        Thread.sleep(forTimeInterval: seconds)
        return lasts()
    }
    /// Waits for `semaphore` in charged slices: whether it was signalled before patience ran out. Never
    /// `semaphore.wait(timeout: .now() + N)`, a deadline a frozen or starved process spends (TaskFolderTests on
    /// macOS CI, 2026-11-29: a 60 s wait that failed after 1160 s).
    mutating func wait(for semaphore: DispatchSemaphore) -> Bool {
        wait { semaphore.wait(timeout: $0) }
    }
    /// `wait(for:)` for a group's end.
    mutating func wait(for group: DispatchGroup) -> Bool {
        wait { group.wait(timeout: $0) }
    }
    /// Waits in charged slices, each `slice(deadline)` a wait that ends at its event or that deadline.
    mutating func wait(_ slice: (DispatchTime) -> DispatchTimeoutResult) -> Bool {
        while lasts() {
            if slice(.now() + min(left, Self.most)) == .success { return true }
        }
        return false
    }
    /// One slice of waiting on `condition` (the caller holds its lock), charged as a look: whether patience was left for
    /// it. `while !done, patience.wait(on: condition) {}`.
    mutating func wait(on condition: NSCondition) -> Bool {
        guard lasts() else { return false }
        _ = condition.wait(until: Date().addingTimeInterval(min(left, Self.most)))
        return true
    }
}

/// A pipe's write that was still blocked when its test's patience ran out.
struct StuckPipe: Error, CustomStringConvertible {
    /// What the write returned once the pipe's reader had gone (a failed one); nil when it blocked on even then.
    let ended: String?
    let read: Int
    var description: String {
        "a write to a pipe blocked: \(read) bytes of it were read" + (ended.map { "; it returned \($0) once the reader had gone" }
            ?? "; it was blocked even with the reader gone")
    }
}

/// What `throughPipe`'s write returned, from its thread: read once that has signalled.
private final class Returned<T>: @unchecked Sendable { var value: T? }

/// Runs `write` on a new pipe's writing end, on a thread of its own, while this thread reads the other end until `write`
/// has returned and its end is closed: what it returned, and every byte that came. Blocking: awaited through `offPool`.
///
/// A test that writes to a pipe whose reader is itself, afterwards, counts on the pipe's room, which is nobody's promise:
/// Linux gives 64 KiB until the user's pipes hold `pipe-user-pages-soft` pages between them (16,384: 1,024 such pipes),
/// and from then on a new one has a page or two. A write of 10,000 bytes then blocked for good in `write(2)`, which no time limit
/// ends, and the whole run with it (2026-12-04). Here a write that nothing comes of for `limit` (a `Patience`) has the
/// reading end closed under it, so it returns (EPIPE) and its test fails with a `StuckPipe`.
///
/// `room`: the pipe's, in bytes, where a pipe's can be set (Linux; a page at least). `readingMeanwhile` false reads only
/// once `write` has returned: what such a test did.
func throughPipe<T>(room: Int32? = nil, within limit: TimeInterval = hangGuard, readingMeanwhile: Bool = true,
                    _ write: @escaping (Int32) -> T) throws -> (wrote: T, read: Data) {
    var ends: [Int32] = [-1, -1]
    guard Sys.pipeClosedOnExec(&ends) == 0 else { throw Platform.Errno(code: errno) }
    let (reading, writing) = (ends[0], ends[1])
    Platform.Sockets.noSigPipe(writing)
    #if os(Linux)
    // F_SETPIPE_SZ, which glibc shows only under _GNU_SOURCE.
    if let room, fcntl(writing, 1031, room) < 0 {
        let code = errno
        ends.forEach { Sys.close($0) }
        throw Platform.Errno(code: code)
    }
    #endif
    let returned = Returned<T>(), done = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
        returned.value = write(writing)
        Sys.close(writing)
        done.signal()
    }
    var read = Data()
    /// The reader goes, so the write returns: what it returned.
    func stuck() -> StuckPipe {
        Sys.close(reading)
        var patience = Patience()
        return StuckPipe(ended: patience.wait(for: done) ? returned.value.map { "\($0)" } : nil, read: read.count)
    }
    var patience = Patience(limit)
    if !readingMeanwhile {
        guard patience.wait(for: done) else { throw stuck() }
        done.signal()
    }
    var buffer = [UInt8](repeating: 0, count: 4_096)
    while true {
        guard patience.ready(reading) else { throw stuck() }
        let got = Sys.read(reading, &buffer, buffer.count)
        if got < 0, errno == EINTR { continue }
        guard got > 0 else { break }
        read.append(contentsOf: buffer[..<got])
        patience = Patience(limit)
    }
    // Its end is closed, so it has returned.
    done.wait()
    Sys.close(reading)
    return (returned.value!, read)
}

/// `semaphore.wait(timeout: .now() + seconds)` as a wait on its event: `seconds` of `Patience`, not of the clock (a frozen
/// or starved test process spends a second of it at most). `.success` when it was signalled, `.timedOut` when not.
func patiently(_ semaphore: DispatchSemaphore, _ seconds: TimeInterval) -> DispatchTimeoutResult {
    var patience = Patience(seconds)
    return patience.wait(for: semaphore) ? .success : .timedOut
}

/// `patiently(_:_:)` for a group's end.
func patiently(_ group: DispatchGroup, _ seconds: TimeInterval) -> DispatchTimeoutResult {
    var patience = Patience(seconds)
    return patience.wait(for: group) ? .success : .timedOut
}

/// Set when `refuseTheAccountRoot` has run (`TestHomeGuardTests` checks it did).
var homeGuardRan = false

/// One test at a time, of those in any test target that change what SIGURG, SIGWINCH or SIGUSR2 do in the test
/// process or send one to it (SignalsTests, PipeCommandTests, MCPLogTests): a signal one test sends the process lands
/// in whatever handler another has installed, and a handler one test puts back takes away another's. On Linux every
/// target runs in one process; on the Mac every target a run names. `SignalsTests.everyTestThatHandlesTheseSignalsHoldsTheLock`
/// holds each such test to it.
///
/// A flock on `signal-tests.lock` in the run's VibeSwitcher folder, opened anew for each use: a flock belongs to the
/// open file description, so two opens in one process exclude each other, and VibeCoreTests' `SignalTestLock` (its
/// TestSupport.swift), on the same file, needs no module in common with this one.
enum SignalTestLock {
    /// The lock's file: VibeCore's `VibePaths.root`, as `TestHome.root` reads it, then `signal-tests.lock`.
    static var path: String {
        TestHome.root(variable: { name in getenv(name).map { String(cString: $0) } }, fallbackHome: NSHomeDirectory())
            .appendingPathComponent("signal-tests.lock").path
    }

    /// Runs `body` holding the lock. The wait is on a thread of its own, never on Swift's cooperative pool: tests
    /// waiting there would hold its few threads while the holder's body needs one.
    static func held<T>(isolation: isolated (any Actor)? = #isolation, _ body: () async throws -> T) async rethrows -> T {
        let fd = await taken(path)
        if fd < 0 { Issue.record("SignalTestLock: \(path) couldn't be opened (errno \(-fd)): the test runs without the lock") }
        defer {
            if fd >= 0 {
                flock(fd, LOCK_UN)
                close(fd)
            }
        }
        return try await body()
    }

    /// The descriptor of `path`, flocked; minus errno when it can't be opened.
    static func taken(_ path: String) async -> Int32 {
        await withCheckedContinuation { (done: CheckedContinuation<Int32, Never>) in
            let thread = Thread {
                try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                         withIntermediateDirectories: true)
                let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
                guard fd >= 0 else { return done.resume(returning: -errno) }
                while flock(fd, LOCK_EX) != 0, errno == EINTR {}
                done.resume(returning: fd)
            }
            thread.name = "SignalTestLock"
            thread.start()
        }
    }
}

/// Where VibeSwitcher's folder resolves for this run, and whether the tests may run on it: VibeCore's `VibePaths.root`,
/// `accountHome`, `isAccountRoot` and `testRefusal`, kept in step with them by hand. This target can't import VibeCore
/// (the platform layer is below it), and its bundle is loaded in the same run as the other targets' tests.
enum TestHome {
    /// First of: `VIBESWITCHER_HOME` (the folder itself), `.vibeswitcher` under `CFFIXED_USER_HOME`, under `HOME`,
    /// under `fallbackHome`. A variable counts only when it's an absolute path.
    static func root(variable: (String) -> String?, fallbackHome: String) -> URL {
        func absolute(_ name: String) -> String? {
            guard let path = variable(name), path.hasPrefix("/") else { return nil }
            return path
        }
        if let own = absolute("VIBESWITCHER_HOME") { return URL(fileURLWithPath: own, isDirectory: true) }
        let home = absolute("CFFIXED_USER_HOME") ?? absolute("HOME") ?? fallbackHome
        return URL(fileURLWithPath: home).appendingPathComponent(".vibeswitcher")
    }

    /// The account's own home, from the user database: what neither HOME nor CFFIXED_USER_HOME moves.
    static var accountHome: String {
        getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
    }

    /// Whether `root` is the account's own `~/.vibeswitcher`, however it's spelled (`..`, a trailing slash, a symlink).
    static func isAccountRoot(_ root: URL, accountHome: String) -> Bool {
        let own = URL(fileURLWithPath: accountHome, isDirectory: true).appendingPathComponent(".vibeswitcher")
        return root.standardizedFileURL.path == own.standardizedFileURL.path
            || root.resolvingSymlinksInPath().path == own.resolvingSymlinksInPath().path
    }

    /// Whether `root` is the user's own: the account's `~/.vibeswitcher`, or the user's node's root
    /// (`Platform.Service.nodeRoot`: the same folder on Linux, `~/.vibeswitcher/v2/node` on the Mac), however spelled.
    static func isUsersRoot(_ root: URL, accountHome: String) -> Bool {
        if isAccountRoot(root, accountHome: accountHome) { return true }
        let own = URL(fileURLWithPath: Platform.Service.nodeRoot(accountHome: accountHome), isDirectory: true)
        return root.standardizedFileURL.path == own.standardizedFileURL.path
            || root.resolvingSymlinksInPath().path == own.resolvingSymlinksInPath().path
    }

    /// Why the tests won't run with `root` as VibeSwitcher's folder, or nil when they may.
    static func refusal(root: URL, accountHome: String) -> String? {
        guard isUsersRoot(root, accountHome: accountHome) else { return nil }
        return "Refusing to run the tests: VibeSwitcher's folder resolves to your own \(root.path), which they would "
            + "write into. Run scripts/test.sh (a scratch HOME, CFFIXED_USER_HOME, VIBESWITCHER_HOME and TMPDIR), or set "
            + "VIBESWITCHER_HOME, or HOME and CFFIXED_USER_HOME, to a scratch folder."
    }
}

/// What `refuseTheAccountRoot` does: a run whose VibeSwitcher folder is the user's own ~/.vibeswitcher stops here, with
/// one message and no test run (see VibeCoreTests' TestSupport.swift). On Linux a write to a pipe or socket whose
/// reader has gone is then an error (EPIPE) for the test that made it, not the end of the whole run: the Mac's code
/// asks that of each descriptor (SO_NOSIGPIPE, F_SETNOSIGPIPE), which Linux doesn't have.
private func guardTheHome() {
    homeGuardRan = true
    #if os(Linux)
    signal(SIGPIPE, SIG_IGN)
    #endif
    let root = TestHome.root(variable: { name in getenv(name).map { String(cString: $0) } }, fallbackHome: NSHomeDirectory())
    guard let refusal = TestHome.refusal(root: root, accountHome: TestHome.accountHome) else { return }
    FileHandle.standardError.write(Data((refusal + "\n").utf8))
    exit(78)
}

// Runs as the test bundle loads, before any test (an initializer, like a C constructor). The section that holds
// initializers is named by the object format: Mach-O's name is accepted on Linux and never run there, and ELF's
// doesn't compile on the Mac.
#if os(Linux)
@_used @_section(".init_array")
private let refuseTheAccountRoot: @convention(c) () -> Void = { guardTheHome() }
#else
@_used @_section("__DATA,__mod_init_func")
private let refuseTheAccountRoot: @convention(c) () -> Void = { guardTheHome() }
#endif

/// Whether this test runs in a box whose filter refuses the kernel's socket diagnostics (`NETLINK_SOCK_DIAG`, which
/// unix_diag answers through): both the kernel's facts, this process's `uid_map` (`Platform.Tools.boxOwners`) and the
/// socket's own refusal (EPERM), never a variable. A branch run's box lets only route netlink through, so there the
/// kernel can't be asked which file a socket is bound to; outside a box a kernel without unix_diag still fails the
/// tests that need it.
let boxRefusesUnixDiag: Bool = {
    #if os(Linux)
    guard Platform.Tools.boxOwners != nil else { return false }
    let fd = socket(AF_NETLINK, Int32(SOCK_RAW.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 4)  // NETLINK_SOCK_DIAG
    if fd >= 0 {
        close(fd)
        return false
    }
    return errno == EPERM
    #else
    return false
    #endif
}()

/// Lets the Mac run `path`: a copy a test made of one of the Mac's own programs (`/bin/sleep`, `/bin/cat`, `/bin/bash`),
/// to run it under a name or from a folder of its own. macOS 27 kills such a copy as it starts (SIGKILL, exit 137; its
/// crash report says "Launch Constraint Violation": an Apple platform binary's signature holds it to its own path), so
/// the copy is signed again, ad hoc (`codesign --force --sign -`), as a program of its own. It then runs, a copy of it
/// runs too, and this process may read its environment, as macOS lets no process read a platform binary's. Linux has
/// no such signature: nothing is done there. `codesign` is started with `Platform.Spawn` and reaped by a bounded
/// `waitpid(WNOHANG)`, never Foundation's `waitUntilExit` (as VibeHostTests' `installProgram` reaps its `cp`).
/// One helper, the same in each test target's TestSupport.swift.
func signedAsItsOwn(_ path: String) throws {
    #if os(macOS)
    var sign = Platform.Spawn(executable: "/usr/bin/codesign", arguments: ["/usr/bin/codesign", "--force", "--sign", "-", path])
    sign.stdin = .path("/dev/null", flags: O_RDONLY)
    sign.stdout = .path("/dev/null", flags: O_WRONLY)
    sign.stderr = .path("/dev/null", flags: O_WRONLY)
    let failed = { (why: String) in
        CocoaError(.executableLoad, userInfo: [NSFilePathErrorKey: path, NSLocalizedDescriptionKey: "codesign --sign - \(path): \(why)"])
    }
    let pid: pid_t
    switch sign.start() {
    case .success(let started): pid = started
    case .failure(let failure): throw failed("not started (errno \(failure.code))")
    }
    var status: Int32 = 0
    var reaped: pid_t = 0
    var patience = Patience(120)
    repeat {
        reaped = waitpid(pid, &status, WNOHANG)
    } while (reaped == 0 || (reaped < 0 && errno == EINTR)) && patience.waited(0.001)
    if reaped == 0 {
        kill(pid, SIGKILL)
        _ = waitpid(pid, &status, 0)
        throw failed("still running after 120 s")
    }
    // Exited 0: no signal, no status.
    guard reaped == pid, status == 0 else { throw failed("wait status \(status)") }
    #endif
}
