import Foundation
import Testing
@testable import VibeCore

/// Set when `refuseTheAccountRoot` has run (a test in each target checks it did).
var homeGuardRan = false

/// Runs as the test bundle loads (a Mach-O initializer, like a C constructor), before any test: a run whose VibeSwitcher
/// folder is the user's own ~/.vibeswitcher stops here, with one message and no test run. Tests write there (logs,
/// state, the lead's files); a run on a scratch HOME alone used to reach the user's app.log (E-30 + R10). A scratch
/// home under the user's home (a worktree's .build/scratchhome) runs: only that one folder is refused.
@_used @_section("__DATA,__mod_init_func")
private let refuseTheAccountRoot: @convention(c) () -> Void = {
    homeGuardRan = true
    guard let refusal = VibePaths.testRefusal() else { return }
    FileHandle.standardError.write(Data((refusal + "\n").utf8))
    exit(78)
}

/// Runs as the test bundle loads too: no test reads the Mac's own free disk space (see `DiskSpace.TestRun`). The run
/// reads 1 TB free where a test gives no reading of its own; a read of the volume itself fails the test it's in (the
/// run, when it's in none: a reader on another thread), naming the path.
@_used @_section("__DATA,__mod_init_func")
private let fakeTheDisk: @convention(c) () -> Void = {
    DiskSpace.testRun = DiskSpace.TestRun(free: 1_000 * DiskSpace.gigabyte) { path in
        Issue.record(Comment(rawValue: "A test read the Mac's own free disk space (the volume holding \(path)), so its result "
                             + "hangs on how full the disk is: give it a reading where it's read (see DiskSpace.TestRun)."))
    }
}

#if os(Linux)
// The section that holds initializers is named by the object format: Mach-O's name, above, is accepted on Linux and
// never run there, and ELF's doesn't compile on the Mac. So on Linux the same two run from ELF's. A write to a pipe or
// socket whose reader has gone is then an error (EPIPE) for the test that made it, not the end of the whole run: the
// Mac's code asks that of each descriptor (SO_NOSIGPIPE, F_SETNOSIGPIPE), which Linux doesn't have.
@_used @_section(".init_array")
private let refuseTheAccountRootOnLinux: @convention(c) () -> Void = {
    signal(SIGPIPE, SIG_IGN)
    refuseTheAccountRoot()
    BranchRun.unlaunchedFixture = { $0 }
}
@_used @_section(".init_array")
private let fakeTheDiskOnLinux: @convention(c) () -> Void = { fakeTheDisk() }
#endif

#if os(Linux)
/// Every `Process()` in this target, on Linux: Foundation's, started with no signal blocked. A test's task runs on a
/// thread of libdispatch's there, which blocks every signal it can, and a child started from one inherits that: TERM,
/// INT and HUP wait at its door for good (a `sleep` ends only by KILL, a script's trap never runs, vs-heavy never hears
/// it's to stop). The code under test starts its own through `Platform.Spawn`, which gives a child an empty mask.
final class Process: Foundation.Process, @unchecked Sendable {
    override func run() throws {
        var none = sigset_t(), before = sigset_t()
        sigemptyset(&none)
        pthread_sigmask(SIG_SETMASK, &none, &before)
        defer { pthread_sigmask(SIG_SETMASK, &before, nil) }
        try super.run()
    }
}
#endif

/// One test at a time, of those in any test target that change what SIGURG, SIGWINCH or SIGUSR2 do in the test
/// process or send one to it: VibePlatformTests' `SignalTestLock` (its TestSupport.swift says why), on the same file,
/// `signal-tests.lock` in the run's VibeSwitcher folder. A flock belongs to the open file description, so the two
/// targets' opens exclude each other in one process, and need no module in common.
enum SignalTestLock {
    static var path: String { VibePaths.root.appendingPathComponent("signal-tests.lock").path }

    /// Runs `body` holding the lock, waited for on a thread of its own (never on Swift's cooperative pool).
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

#if canImport(Darwin)
// The Mac's alone: Linux ignores SIGPIPE in the run instead (above), and the probe reads Mach-O and Mach threads.
/// Runs as the test bundle loads too: SIGPIPE is caught, so a write to a pipe or socket whose reader has gone (without
/// F_SETNOSIGPIPE or SO_NOSIGPIPE) fails with EPIPE instead of ending the whole run. On 2026-11-18 a full run's test
/// process died of one 62 s in ("exited with unexpected signal code 13"), every test after it unrun and none named.
/// Caught, not ignored, as in the app (which leaves it at its default): what a test starts gets SIGPIPE at its default,
/// a caught signal being reset by exec where an ignored one is inherited. Every target's tests run in one process:
/// each installs a handler, this one the SIGPIPE probe's (`EPipeProbe`, which names the writer), the others theirs only
/// where none is yet, so whichever runs first the probe's is the one. The run still fails on one, naming it
/// (`brokenPipesFailTheRun`, VibeCoreTests).
@_used @_section("__DATA,__mod_init_func")
private let catchBrokenPipes: @convention(c) () -> Void = { EPipeProbe.install() }

/// Each SIGPIPE the run gets fails it, as an issue in no test, the run going on: the app leaves SIGPIPE at its default,
/// so the write that raised it (one of the app's whose reader had gone, unguarded) would end the app. A kqueue's
/// EVFILT_SIGNAL hears it however it's handled, ignored too. A pipe's SIGPIPE goes to the process, not the thread that
/// wrote, and this runs after the writer has returned: the issue says what the probe's snapshot, taken in the handler,
/// found writing (`EPipeProbe.snapshotLines`); the probe's write hook records the writer from its own thread too.
@_used @_section("__DATA,__mod_init_func")
private let failOnBrokenPipes: @convention(c) () -> Void = { _ = brokenPipesFailTheRun }

private let brokenPipesFailTheRun: DispatchSourceSignal = {
    let source = DispatchSource.makeSignalSource(signal: SIGPIPE, queue: DispatchQueue(label: "broken-pipes"))
    source.setEventHandler {
        let writer = EPipeProbe.snapshotLines()
        Issue.record(Comment(rawValue: (["SIGPIPE: a write to a pipe or socket whose reader had gone, without F_SETNOSIGPIPE or "
                             + "SO_NOSIGPIPE (\(source.data) since the last). The run caught it; the app, at SIGPIPE's default, "
                             + "would have died of it. Give the writer F_SETNOSIGPIPE or SO_NOSIGPIPE."] + writer).joined(separator: "\n")))
        EPipeProbe.counts.withLock { EPipeProbe.reported += 1 }
    }
    source.resume()
    return source
}()
#endif

/// How long a wait may go on before the test calls it hung. Every wait ends as soon as what it waits for happens;
/// This counts awake time through `MacTime`, so a sleep cannot exhaust a wait at the wake.
/// This is only a guard, sized for a Mac running several suites at once (load 100+), never a measure of speed.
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
    private let time: MacTime
    init(_ seconds: TimeInterval = hangGuard, time: MacTime = .real) {
        left = seconds
        self.time = time
        last = time.awake()
    }
    /// Charges the time since the last look (at most `most`): whether any patience is left.
    mutating func lasts() -> Bool {
        let now = time.awake()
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

/// The lead's records folder in the tree as the workflow has it (`records_dir`, `LeadWorkflow.defaultRecordsDir`): the
/// tests that pin the records' paths take it from here, so they follow the workflow's default.
let leadRecordsDir = LeadWorkflow.defaultRecordsDir

// Swift Testing runs each test as a task on Swift's cooperative pool, one thread a core. A test that blocks its thread
// (a semaphore, a group, a sleep, a process's exit, a build) holds one of those few threads for as long as it waits,
// and a dozen such tests hold them all: every other test, async ones included, and any task the code under test
// starts, waits behind them. On 2026-11-05 a full run at load 119 sat near 0 % CPU for 5 minutes that way, until the
// hang guards expired, and 8 tests in other suites failed. So a test's waits are awaited (`eventually`, `pause`), and
// a blocking call that can take long goes through `offPool`.

/// Polls `condition` every 20 ms until it holds, or until `timeout` (a hang guard) passes; at once when the test is
/// cancelled (past its time limit). Awaited, so the test gives back its pool thread between looks (see `offPool`);
/// `condition` runs on the caller's actor, as the caller's own code would.
func eventually(timeout: TimeInterval = hangGuard, time: MacTime = .real, isolation: isolated (any Actor)? = #isolation,
                _ condition: () -> Bool) async -> Bool {
    var patience = Patience(timeout, time: time)
    while patience.lasts(), !Task.isCancelled {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return condition()
}

/// Runs `work`, a blocking call (a semaphore's or a group's wait, a process's `waitUntilExit`, a build), on a thread of
/// its own and awaits what it returns: the test's task gives back its thread of the cooperative pool meanwhile. `work`
/// must end on its own (each wait in it bounded): cancelling the test doesn't stop it.
func offPool<T>(_ work: @escaping () -> T) async -> T {
    await withCheckedContinuation { (done: CheckedContinuation<T, Never>) in
        let thread = Thread { done.resume(returning: work()) }
        thread.name = "offPool"
        thread.start()
    }
}

/// `offPool` for a `work` that throws: what it throws, the caller's await throws.
func offPool<T>(_ work: @escaping () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { (done: CheckedContinuation<T, Error>) in
        let thread = Thread { done.resume(with: Result { try work() }) }
        thread.name = "offPool"
        thread.start()
    }
}

/// `eventually` for a condition that itself awaits (a request and its reply, each look a round trip).
func eventuallyAsync(timeout: TimeInterval = hangGuard, time: MacTime = .real, isolation: isolated (any Actor)? = #isolation,
                     _ condition: () async -> Bool) async -> Bool {
    var patience = Patience(timeout, time: time)
    while patience.lasts(), !Task.isCancelled {
        if await condition() { return true }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return await condition()
}

/// `process.waitUntilExit()`, bounded, for a test's sync code (a helper, a `defer`): whether it was seen to end. A child
/// gone from the process table (no zombie left) while its `Process` still says it runs was reaped by someone else,
/// and `waitUntilExit` never returns for it: a full run sat at 0 % CPU until vs-heavy's timeout so (2026-11-06,
/// LongHistoryTests' scratch host; then MCPHandoverTests' tool server). Past 2 s gone, or `timeout`, it records an
/// issue naming the process and returns.
@discardableResult
func waitForEnd(_ process: Process, within timeout: TimeInterval = hangGuard,
                record: (Comment) -> Void = { Issue.record($0) }) -> Bool {
    defer { letGo(process) }
    let pid = process.processIdentifier
    var patience = Patience(timeout)
    var goneSince: TimeInterval?
    while process.isRunning {
        if kill(pid, 0) != 0, errno == ESRCH {
            if let since = goneSince { if MacTime.real.awake() - since > 2 { break } } else { goneSince = MacTime.real.awake() }
        } else {
            goneSince = nil
        }
        guard patience.waited(0.01) else { break }
    }
    guard process.isRunning else { return true }
    let command = ([process.executableURL?.path ?? "?"] + (process.arguments ?? [])).joined(separator: " ")
    record(Comment(rawValue: "pid \(pid) (\(command.prefix(200))) never seen to end"
                         + (goneSince != nil ? ": gone, reaped by someone else" : " in \(Int(timeout)) s")))
    #if os(Linux)
    // Foundation on Linux traps when asked how a process ended that it hasn't seen end, which the caller usually asks
    // next, and that ends the whole run, every test after it unrun: so there it's killed and waited for (10 s more).
    kill(pid, SIGKILL)
    var killed = Patience(10)
    while process.isRunning, killed.waited(0.01) {}
    #endif
    return false
}

/// `waitForEnd(_:within:)` for an async test (a `defer` too): the wait on a thread of its own (`offPool`), never on one
/// of Swift's cooperative pool, and its issue, when the process wasn't seen to end, recorded on the test's task.
@discardableResult
func waitForEnd(_ process: Process, within timeout: TimeInterval = hangGuard) async -> Bool {
    let (ended, issue) = await offPool { () -> (Bool, Comment?) in
        var issue: Comment?
        let ended = waitForEnd(process, within: timeout, record: { issue = $0 })
        return (ended, issue)
    }
    if let issue { Issue.record(issue) }
    return ended
}

/// Lets go of `process`, which has ended (one still running is left as it is). Foundation on Linux keeps a `Process` that
/// ran, and every `Pipe` given to it, until its `waitUntilExit`: the source it adds to the run loop it was started from
/// and the process hold each other, and only that call drops the source. Seeing it ended (`isRunning`, a
/// `terminationHandler`) isn't enough: on 2026-12-04 a full run ended with 1700 pipes held so (`PipeWatch`). Called once
/// it has ended, it returns at once. The Mac keeps nothing.
func letGo(_ process: Process) {
    #if os(Linux)
    // One that never ran (no pid) has nothing to give back.
    if process.processIdentifier > 0, !process.isRunning { process.waitUntilExit() }
    #endif
}

/// Whether `process` (the test's own child) ended within `timeout` (a hang guard): `waitUntilExit`, awaited and bounded,
/// looked at every 10 ms on a thread of its own (`offPool`), a cancelled test's too. Past it, false, and the process is
/// killed and waited for (10 s more), so that what the caller reads of it next (`terminationStatus`) is there.
func exited(_ process: Process, within timeout: TimeInterval = hangGuard) async -> Bool {
    await offPool {
        var patience = Patience(timeout)
        defer { letGo(process) }
        while process.isRunning, patience.waited(0.01) {}
        guard process.isRunning else { return true }
        kill(process.processIdentifier, SIGKILL)
        var killed = Patience(10)
        while process.isRunning, killed.waited(0.01) {}
        return false
    }
}

/// A fixed pause of `seconds` (to show that something does *not* happen meanwhile, never to wait for something that
/// does), awaited: the pool thread is free while it lasts. Ends early when the test is cancelled.
func pause(_ seconds: TimeInterval) async {
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
}

/// The folder the build's products are in (the hook, the tool server), beside the test bundle. The Mac's bundle is a
/// folder there; Linux's is one executable, and Foundation calls the folder that is in its bundle.
let builtProducts: URL = {
    #if os(Linux)
    return Bundle(for: Scratch.self).bundleURL
    #else
    return Bundle(for: Scratch.self).bundleURL.deletingLastPathComponent()
    #endif
}()

/// Where tests put their scratch files: `$TMPDIR` when it's set, else the user's temporary folder (Foundation's
/// `temporaryDirectory` ignores `$TMPDIR` on macOS). scripts/test-under-load.sh points it at a private folder per run
/// and fails when a run leaves anything there, so every scratch file a test makes goes here and is removed by it.
let scratchRoot: URL = {
    guard let tmp = ProcessInfo.processInfo.environment["TMPDIR"], !tmp.isEmpty else { return FileManager.default.temporaryDirectory }
    return URL(fileURLWithPath: tmp, isDirectory: true)
}()

/// Scratch paths under `scratchRoot` that are removed, with everything in them, when this goes. A suite keeps one as
/// a stored property: Swift Testing makes a suite instance for each test, so what a test made goes away after it.
final class Scratch: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [URL] = []

    /// A new path `scratchRoot/<prefix>-<uuid>` (not created), removed with this.
    func url(_ prefix: String) -> URL {
        adopt(scratchRoot.appendingPathComponent("\(prefix)-\(UUID().uuidString)"))
    }

    /// Removes `url` with this too (something the code under test made beside a scratch path).
    @discardableResult
    func adopt(_ url: URL) -> URL {
        lock.lock()
        paths.append(url)
        lock.unlock()
        return url
    }

    deinit {
        for url in paths { try? FileManager.default.removeItem(at: url) }
    }
}

/// A script (a fake command) at `url`, mode 0755: its text written to a scratch file (never run) and copied to `url` by
/// a child, `cp`. A script written by this process is open for writing here while it's written, and a child another
/// test starts meanwhile can inherit that descriptor and keep it for as long as it lives; Linux won't run a file open
/// for writing anywhere ("Text file busy", ETXTBSY). A fake xcode-select so failed under scripts/test-under-load.sh,
/// which then named the toolchain's Testing.framework instead (LoadHarnessTests, linux CI 43840361847, 4 cores). `cp`
/// is started with `Platform.Spawn` and reaped by a bounded `waitpid(WNOHANG)`, never Foundation's `waitUntilExit`,
/// which hung for good on the Mac's CI after its child was gone. Its folder must be there.
func installScript(_ text: String, at url: URL, mode: Int = 0o755) throws {
    try installScript(text, atPath: url.path, mode: mode)
}

/// `installScript` at a path.
func installScript(_ text: String, atPath path: String, mode: Int = 0o755) throws {
    // The text in a scratch file of its own, gone after the copy: none is left beside the script (a hooks folder).
    let source = scratchRoot.appendingPathComponent("script-\(UUID().uuidString).txt").path
    try text.write(toFile: source, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(atPath: source) }
    var copy = Platform.Spawn(executable: "/bin/cp", arguments: ["/bin/cp", source, path])
    copy.stdin = .path("/dev/null", flags: O_RDONLY)
    guard case .success(let pid) = copy.start() else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: path]) }
    var status: Int32 = 0
    var reaped: pid_t = 0
    var patience = Patience()
    repeat {
        reaped = waitpid(pid, &status, WNOHANG)
    } while (reaped == 0 || (reaped < 0 && errno == EINTR)) && patience.waited(0.001)
    if reaped == 0 {
        kill(pid, SIGKILL)
        _ = waitpid(pid, &status, 0)
    }
    // Exited 0: no signal, no status.
    guard reaped == pid, status == 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: path]) }
    try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
}

/// Where scratch sockets and the folders holding them go: `scratchRoot` when its path is short (scripts/test.sh's
/// is), else /tmp, since a Unix socket's path is limited to 104 bytes. Always in a `Scratch.shortFolder`, removed with
/// its Scratch (as VibeSwitcherTests' and VibeHostTests').
let shortScratchRoot: String = scratchRoot.path.utf8.count <= 32 ? scratchRoot.path : "/tmp"

extension Scratch {
    /// A new folder `shortScratchRoot/<prefix>-<8 hex>` for a socket, made now and removed with this, socket and all.
    func shortFolder(_ prefix: String) throws -> String {
        let folder = adopt(URL(fileURLWithPath: "\(shortScratchRoot)/\(prefix)-\(UUID().uuidString.prefix(8))"))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.path
    }
}

extension Scratch {
    /// A UserDefaults of a test's own, empty, kept in `defaults.plist` in a new folder `scratchRoot/<prefix>-<uuid>`
    /// that goes with this. Its suite is named by that path, not by a domain: cfprefsd writes a named suite
    /// (`UserDefaults(suiteName: "x.y")`) to the real ~/Library/Preferences whatever HOME and CFFIXED_USER_HOME say,
    /// and leaves the file there after `removePersistentDomain`, so 8,012 dev.vibeswitcher.tests.<UUID>.plist and
    /// 11,000 more piled up by 2026-10-24. scripts/test.sh fails a run that adds one again (`check_preferences`).
    #if canImport(Darwin)
    func defaults(_ prefix: String) -> UserDefaults {
        UserDefaults(suiteName: url(prefix).appendingPathComponent("defaults").path)!
    }
    #else
    /// Linux's: the platform's store in that same file (`Platform.settings(domain:)`, a domain that is a path).
    func defaults(_ prefix: String) -> any SettingsStore {
        Platform.settings(domain: url(prefix).appendingPathComponent("defaults").path)!
    }
    #endif
}

#if os(Linux)
/// The label of the queue the caller runs on, under the name Swift on the Mac gives the C call: Swift's Dispatch on
/// Linux has `DispatchQueue.label` and nothing for the current queue. libdispatch's own function, by its symbol
/// (`queue` nil: the current queue, DISPATCH_CURRENT_QUEUE_LABEL).
@_silgen_name("dispatch_queue_get_label")
func __dispatch_queue_get_label(_ queue: OpaquePointer?) -> UnsafePointer<CChar>
#endif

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

/// Who owns a path, for the "root's alone" checks under test (`Platform.Tools.OwnerReading`), as the machine has it
/// outside a box: the kernel's answer unchanged there. In a branch run's box (`Platform.Tools.boxOwners`, the kernel's
/// `uid_map`) only this account is mapped, so root's files read as the overflow uid, and `/` and the links in it, which
/// the box's keeper makes (`SandboxPlanner`), as this account's: those, and nothing else of this account's, read as
/// root's here. Modes, links and what is there stay the check's own reading. Production has no such reading: in a box it
/// refuses, which the tests of `ownerAsRead` hold it to. One helper, the same in each test target's TestSupport.swift
/// that needs it.
let ownersOutsideTheBox: Platform.Tools.OwnerReading = { path, read in
    guard let box = Platform.Tools.boxOwners else { return read }
    let keepers = ["/", "/bin", "/lib", "/lib64", "/sbin"]
    return read == box.overflow || (read == box.own && keepers.contains(path)) ? 0 : read
}
