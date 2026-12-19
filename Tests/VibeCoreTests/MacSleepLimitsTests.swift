import Foundation
import Testing
@testable import VibeCore

/// The other waits a sleeping Mac could trip, after the merge's run (`MergeRunMacSleepTests`): a wait for a slot of the
/// Mac-wide lock and vs-heavy's --timeout and --stall count the time the Mac was awake, not the wall clock. (The wait for
/// the Mac's load is in `MacLoadTests`.) Only the clocks are the test's; each step waits on an event (the wait has read
/// the clock since the Mac "slept", the command's mark), never on a time. Every lock here is a scratch one.
///
/// Each test has 10 minutes of its own (counted from its start, not from when it was queued): a wait that fell back to
/// real time fails then and ends, its wait cancelled, instead of passing after its 30 real minutes.
@Suite(.timeLimit(.minutes(10)))
struct MacSleepLimitsTests {
    typealias Mac = MergeRunMacSleepTests.Mac
    let temp = Scratch()

    /// The wait has read the clock a few times more since now, or ended: whatever it would do at this time, it has done.
    func hasLooked(_ mac: Mac) async -> Bool {
        let then = mac.readings
        return await eventually { mac.readings >= then + 5 || mac.hasEnded }
    }

    /// A wait for a slot of `lock`, up to `timeout`, on `mac`'s clocks, off the pool: what became of it.
    func waitForSlot(_ lock: TestLock, timeout: TimeInterval, mac: Mac) -> Task<String, Never> {
        let time = mac.time, cancel = ShellCancel()
        return Task.detached {
            let outcome = await withTaskCancellationHandler {
                await offPool { () -> String in
                    switch lock.acquire(as: "merge of b", timeout: timeout, cancel: cancel, every: 0.02, time: time) {
                    case .held(let held, _, _):
                        held.release()
                        return "held"
                    case .busy: return "busy"
                    case .cancelled: return "cancelled"
                    case .failed(let why): return why
                    }
                }
            } onCancel: { cancel.cancel() }
            mac.runEnded()
            return outcome
        }
    }

    /// The incident's shape for the lock: the Mac sleeps 2 hours through a 30-minute wait. Awake again, the wait goes on
    /// and takes the slot when it's let go.
    @Test func aWaitForASlotTheMacSleepsThroughIsNotOver() async throws {
        let lock = TestLock(directory: temp.url("locks").path), mac = Mac()
        guard case .held(let holder, _, _) = lock.acquire(as: "merge of a", timeout: hangGuard, cancel: nil) else { Issue.record("not taken"); return }
        defer { holder.release() }
        let waiter = waitForSlot(lock, timeout: 30 * 60, mac: mac)
        #expect(await eventually { lock.waiters().count == 1 }, "the wait never joined the line")
        mac.sleep(2 * 60 * 60)
        #expect(await hasLooked(mac))
        holder.release()
        let outcome = await MergeRunMacSleepTests.ended(waiter)
        #expect(outcome == "held", "\(outcome)")
    }

    /// The limit still holds: a wait that really had its 30 awake minutes ends busy.
    @Test func aWaitForASlotPastItsLimitInAwakeTimeIsBusy() async throws {
        let lock = TestLock(directory: temp.url("locks").path), mac = Mac()
        guard case .held(let holder, _, _) = lock.acquire(as: "merge of a", timeout: hangGuard, cancel: nil) else { Issue.record("not taken"); return }
        defer { holder.release() }
        let waiter = waitForSlot(lock, timeout: 30 * 60, mac: mac)
        #expect(await eventually { lock.waiters().count == 1 }, "the wait never joined the line")
        mac.stayAwake(31 * 60)
        let outcome = await MergeRunMacSleepTests.ended(waiter)
        #expect(outcome == "busy", "\(outcome)")
    }

    /// The wait reads its start before it takes its number in line: whoever sees it waiting (this suite's tests move
    /// the clock as soon as `waiters()` shows it) moves the clock after its start, not into it. Read after, a move that
    /// landed in between went into the start, and `aWaitForASlotPastItsLimitInAwakeTimeIsBusy`'s wait, given 31 awake
    /// minutes past its 30, waited 30 more real ones (v2 linux, core, 2026-11-29: the run's last 19.5 of 37 minutes).
    /// Forced here: the clock's first look asks whether the wait is in line yet. No time is waited for.
    @Test func aWaitSeenInLineHasReadItsStart() async throws {
        let lock = TestLock(directory: temp.url("locks").path)
        guard case .held(let holder, _, _) = lock.acquire(as: "merge of a", timeout: hangGuard, cancel: nil) else { Issue.record("not taken"); return }
        defer { holder.release() }
        let first = FirstLook()
        let time = MacTime(wall: { Date() }, awake: {
            first.note { lock.waiters().count }
            return MacTime.real.awake()
        })
        // A limit of nothing: it looks at its slots once and is busy.
        let outcome = lock.acquire(as: "merge of b", timeout: 0, cancel: nil, time: time)
        guard case .busy = outcome else { Issue.record("\(outcome)"); return }
        #expect(first.value == 0, "the wait was in line (\(String(describing: first.value))) before it read its start")
    }

    /// The wait reads its start before it takes its number in line: the awake clock's jump, landing the moment the
    /// wait is in line (as `aWaitForASlotPastItsLimitInAwakeTimeIsBusy` moves it once it sees it there), counts toward
    /// its limit. Read after the number, the start took the jump in and the wait ran out its 30 real minutes.
    @Test func aWaitsStartIsReadBeforeItJoinsTheLine() async throws {
        let lock = TestLock(directory: temp.url("locks").path), mac = Mac()
        guard case .held(let holder, _, _) = lock.acquire(as: "merge of a", timeout: hangGuard, cancel: nil) else { Issue.record("not taken"); return }
        defer { holder.release() }
        mac.stayAwake(31 * 60) { !lock.waiters().isEmpty }
        let waiter = waitForSlot(lock, timeout: 30 * 60, mac: mac)
        #expect(await mac.hasLookedSinceTheJump())
        // Still waiting past its limit: the slot is let go, to see what it made of it.
        if !mac.hasEnded { holder.release() }
        let outcome = await waiter.value
        #expect(outcome == "busy", "\(outcome)")
    }

    // MARK: vs-heavy

    /// A stand-in for the Mac's two clocks, as vs-heavy reads it (VIBESWITCHER_HEAVY_CLOCK): the wall clock runs on while
    /// the Mac sleeps, the awake clock doesn't. vs-heavy's readings are counted, so a test knows it has looked since.
    final class HeavyClock: @unchecked Sendable {
        let path: String
        private let lock = NSLock()
        private var wall: TimeInterval = 100_000, awake: TimeInterval = 50_000

        init(path: String) throws {
            self.path = path
            try write(wall, awake)
        }

        private func write(_ wall: TimeInterval, _ awake: TimeInterval) throws {
            try "\(wall) \(awake)\n".write(toFile: path, atomically: true, encoding: .utf8)
        }

        /// The Mac sleeps for `seconds`.
        func sleep(_ seconds: TimeInterval) throws { try lock.withLock { wall += seconds; try write(wall, awake) } }
        /// The Mac stays awake for `seconds`, in a moment.
        func stayAwake(_ seconds: TimeInterval) throws { try lock.withLock { wall += seconds; awake += seconds; try write(wall, awake) } }
        /// How many times vs-heavy has read it.
        var reads: Int { ((try? FileManager.default.attributesOfItem(atPath: path + ".reads"))?[.size] as? Int) ?? 0 }
    }

    /// A clock in this test's scratch, the readings vs-heavy notes beside it removed with it.
    func heavyClock() throws -> HeavyClock {
        let path = temp.url("clock").path
        temp.adopt(URL(fileURLWithPath: path + ".reads"))
        return try HeavyClock(path: path)
    }

    /// vs-heavy's clocks served a reading at a time: VIBESWITCHER_HEAVY_CLOCK is a FIFO, so each reading waits for this
    /// side, which answers with the clocks as they are at that moment. `jump` awake (and wall) seconds are added from
    /// the first reading that finds `event()` true: the jump lands right after the event, before vs-heavy's next reading.
    final class ServedHeavyClock: @unchecked Sendable {
        let path: String
        private let lock = NSLock()
        private let jump: TimeInterval, event: () -> Bool
        private var stopped = false, readsAtJump: Int?

        init(path: String, jump: TimeInterval, when event: @escaping () -> Bool) throws {
            self.path = path
            self.jump = jump
            self.event = event
            guard mkfifo(path, 0o600) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let thread = Thread { [self] in serve() }
            thread.name = "ServedHeavyClock"
            thread.start()
        }

        /// How many times vs-heavy has read it.
        var reads: Int { ((try? FileManager.default.attributesOfItem(atPath: path + ".reads"))?[.size] as? Int) ?? 0 }

        /// Answers each reading as it comes: one open of the FIFO for writing per reading (it can't open until a reader
        /// has). A line written as a reader is closing is lost with it; the next reading gets one made when it asks.
        private func serve() {
            while !lock.withLock({ stopped }) {
                let fd = open(path, O_WRONLY | O_NONBLOCK | O_CLOEXEC)
                guard fd >= 0 else {
                    guard errno == ENXIO || errno == EINTR else { return }
                    usleep(1_000)
                    continue
                }
                // A reader that closed first makes the write fail (EPIPE), never a SIGPIPE.
                Platform.Sockets.noSigPipe(fd)
                let shift: TimeInterval = lock.withLock {
                    if readsAtJump == nil, event() { readsAtJump = reads }
                    return readsAtJump == nil ? 0 : jump
                }
                let line = "\(100_000 + shift) \(50_000 + shift)\n"
                _ = line.withCString { write(fd, $0, strlen($0)) }
                close(fd)
            }
        }

        /// `run` ended, or vs-heavy has read the clock so often since the jump that it judged its limit by it. A reading may
        /// find nothing (this side opened the FIFO for the reading before, which took both lines), and vs-heavy then goes
        /// by its real clock for that one: of 5 readings, the one that judges the limit was such a one in 5 of 6 runs under
        /// load (2026-12-04), and the command was let go before the next. It judges it at every other reading.
        func hasLookedSinceTheJump(_ run: Process) async -> Bool {
            await eventually { !run.isRunning || lock.withLock({ readsAtJump }).map { reads >= $0 + 200 } ?? false }
        }

        func stop() { lock.withLock { stopped = true } }
    }

    /// vs-heavy's supervisor under `run` (the perl that forks the command) has started a process.
    static func supervisorHasForked(_ run: Process) -> Bool {
        SessionStrays.children(of: run.processIdentifier)
            .filter { ProcessTable.readArguments(pid: $0).contains("-MPOSIX=:sys_wait_h") }
            .contains { !SessionStrays.children(of: $0).isEmpty }
    }

    /// vs-heavy reads its start before it forks the command: the awake clock's jump, landing the moment the command's
    /// process exists (as a test that waits for the command's start and then moves the clock), counts toward --timeout.
    /// Read after the fork, the start took the jump in and the run went on for its 30 real minutes.
    @Test func vsHeavysStartIsReadBeforeItForksTheCommand() async throws {
        let (command, _, go) = gated()
        let locks = temp.url("heavy-locks").path, output = temp.url("heavy.out").path, clockPath = temp.url("served-clock").path
        temp.adopt(URL(fileURLWithPath: clockPath + ".reads"))
        // The run is the clock's to watch from its first reading: made before the run, told of it after.
        let box = RunBox()
        let clock = try ServedHeavyClock(path: clockPath, jump: 31 * 60) { box.run.map(Self.supervisorHasForked) ?? false }
        defer { clock.stop() }
        let run = try TestLockTests.runVsHeavy(["--as", "forked", "--timeout", "30m", "--stall", "off"] + command, lockDirectory: locks, output: output,
                                               environment: [TestLock.sampleVariable: "60", "VIBESWITCHER_HEAVY_LOAD": "4.2", "VIBESWITCHER_HEAVY_CLOCK": clockPath])
        box.run = run
        defer { kill(run.processIdentifier, SIGKILL); waitForEnd(run) }
        #expect(await clock.hasLookedSinceTheJump(run))
        // Still running past its limit: let it finish, to see what it made of it.
        if run.isRunning { FileManager.default.createFile(atPath: go, contents: nil) }
        #expect(await exited(run), "pid \(run.processIdentifier) still running")
        #expect(run.terminationStatus == 124 && text(output).contains("vs-heavy: forked: ran past 30 min (--timeout)"), "\(text(output))")
    }

    /// The process a test starts, for a closure made before it.
    final class RunBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Process?
        var run: Process? {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }

    /// vs-heavy has read the clock a few times more since now, or ended.
    func hasLooked(_ clock: HeavyClock, _ run: Process) async -> Bool {
        let then = clock.reads
        return await eventually { clock.reads >= then + 5 || !run.isRunning }
    }

    /// A command that says it has started (`started` appears), stays quiet in one process until `go` appears, then exits 0.
    func gated() -> (arguments: [String], started: String, go: String) {
        let started = temp.url("started").path, go = temp.url("go").path
        let wait = "my $go = shift; select(undef, undef, undef, 0.02) until -e $go"
        let script = "touch \(RecentProjects.shellQuote(started)); exec /usr/bin/perl -e '\(wait)' \(RecentProjects.shellQuote(go))"
        return (["/bin/sh", "-c", script], started, go)
    }

    /// vs-heavy with `arguments` on `clock`, at a load under load_threshold, its looks a minute apart on that clock.
    func heavy(_ arguments: [String], clock: HeavyClock) throws -> (run: Process, output: String, locks: String) {
        let locks = temp.url("heavy-locks").path, output = temp.url("heavy.out").path
        let run = try TestLockTests.runVsHeavy(arguments, lockDirectory: locks, output: output,
                                               environment: [TestLock.sampleVariable: "60", "VIBESWITCHER_HEAVY_LOAD": "4.2", "VIBESWITCHER_HEAVY_CLOCK": clock.path])
        return (run, output, locks)
    }

    func text(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }
    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    /// --timeout: the Mac sleeps 3 hours through a 30-minute limit. Awake again, the run goes on and passes.
    @Test func vsHeavysTimeoutDoesntCountTheMacSleeping() async throws {
        let clock = try heavyClock(), (command, started, go) = gated()
        let (run, output, _) = try heavy(["--timeout", "30m", "--stall", "off"] + command, clock: clock)
        defer { kill(run.processIdentifier, SIGKILL); await waitForEnd(run) }
        #expect(await eventually { exists(started) }, "the command never started")
        try clock.sleep(3 * 60 * 60)
        #expect(await hasLooked(clock, run))
        FileManager.default.createFile(atPath: go, contents: nil)
        #expect(await exited(run), "pid \(run.processIdentifier) still running")
        #expect(run.terminationStatus == 0 && !text(output).contains("ran past"), "\(text(output))")
    }

    /// --stall: dark wakes 170 s apart (shorter than half a stall, so no look counts as late) aren't silence: a run with
    /// no awake time to make progress in isn't stopped.
    @Test func vsHeavysStallDoesntCountDarkWakes() async throws {
        let clock = try heavyClock(), (command, started, go) = gated()
        let (run, output, _) = try heavy(["--timeout", "8h", "--stall", "10m"] + command, clock: clock)
        defer { kill(run.processIdentifier, SIGKILL); await waitForEnd(run) }
        #expect(await eventually { exists(started) }, "the command never started")
        for _ in 0..<8 {
            try clock.sleep(170)
            #expect(await hasLooked(clock, run))
        }
        FileManager.default.createFile(atPath: go, contents: nil)
        #expect(await exited(run), "pid \(run.processIdentifier) still running")
        #expect(run.terminationStatus == 0 && !text(output).contains("no progress"), "\(text(output))")
    }

    /// The limits still hold: a run that really had its 30 awake minutes is stopped at --timeout, exit 124.
    @Test func vsHeavysTimeoutStillStopsARunPastItInAwakeTime() async throws {
        let clock = try heavyClock(), (command, started, _) = gated()
        let (run, output, locks) = try heavy(["--as", "long", "--timeout", "30m", "--stall", "off"] + command, clock: clock)
        defer { kill(run.processIdentifier, SIGKILL); await waitForEnd(run) }
        #expect(await eventually { exists(started) }, "the command never started")
        try clock.stayAwake(31 * 60)
        #expect(await exited(run), "pid \(run.processIdentifier) still running")
        #expect(run.terminationStatus == 124 && text(output).contains("vs-heavy: long: ran past 30 min (--timeout)"), "\(text(output))")
        #expect(TestLock(directory: locks).holders().isEmpty)
    }

    /// And a run with 10 awake minutes of silence is stopped at --stall, saying so in awake time: steps too short for a
    /// look to count as late.
    @Test func vsHeavysStallStillStopsARunSilentInAwakeTime() async throws {
        let clock = try heavyClock(), (command, started, _) = gated()
        let (run, output, _) = try heavy(["--as", "quiet", "--timeout", "8h", "--stall", "10m"] + command, clock: clock)
        defer { kill(run.processIdentifier, SIGKILL); await waitForEnd(run) }
        #expect(await eventually { exists(started) }, "the command never started")
        for _ in 0..<4 {
            try clock.stayAwake(170)
            #expect(await hasLooked(clock, run))
        }
        #expect(await exited(run), "pid \(run.processIdentifier) still running")
        #expect(run.terminationStatus == 125 && text(output).contains("vs-heavy: quiet: no progress for 11 min ("), "\(text(output))")
    }

    /// vs-heavy reads its start before it forks COMMAND: a test that waits for COMMAND's mark, then moves the clock,
    /// moves it after the start, not into it. Read after the fork, a move landing in between went into the start and
    /// --timeout waited its 30 minutes in real time. Forced here: the clock is a pipe vs-heavy opens at each look, and
    /// its first opening asks whether vs-heavy's supervisor has a child (COMMAND) yet. No time is waited for.
    @Test func vsHeavyHasReadItsStartBeforeCommandStarts() async throws {
        let clock = try PipedClock(path: temp.url("piped-clock").path)
        temp.adopt(URL(fileURLWithPath: clock.path + ".reads"))
        let (command, started, go) = gated()
        let locks = temp.url("heavy-locks").path, output = temp.url("heavy.out").path
        let run = try TestLockTests.runVsHeavy(["--as", "long", "--timeout", "30m", "--stall", "off"] + command, lockDirectory: locks, output: output,
                                               environment: [TestLock.sampleVariable: "60", "VIBESWITCHER_HEAVY_LOAD": "4.2", "VIBESWITCHER_HEAVY_CLOCK": clock.path])
        let server = clock.serve(run.processIdentifier)
        // The pipe answered until vs-heavy has ended: unanswered, its next look would wait on it for good.
        defer {
            server.cancel()
            kill(run.processIdentifier, SIGKILL)
            await waitForEnd(run)
        }
        #expect(await eventually { exists(started) }, "the command never started")
        #expect(await eventually { clock.commandAtFirstLook != nil }, "vs-heavy never looked at the clock")
        let ordered = clock.commandAtFirstLook == false
        #expect(ordered, "vs-heavy read its start after COMMAND had started")
        if ordered {
            clock.stayAwake(31 * 60)
        } else {
            // Its start may hold the move: the run is let end instead of waited out.
            FileManager.default.createFile(atPath: go, contents: nil)
        }
        #expect(await exited(run), "pid \(run.processIdentifier) still running")
        if ordered {
            #expect(run.terminationStatus == 124 && text(output).contains("vs-heavy: long: ran past 30 min (--timeout)"), "\(text(output))")
        }
    }

    /// The first value a clock's look gives `note`, kept.
    final class FirstLook: @unchecked Sendable {
        private let lock = NSLock()
        private var first: Int??

        func note(_ value: () -> Int?) { lock.withLock { if first == nil { first = .some(value()) } } }
        var value: Int? { lock.withLock { first ?? nil } }
    }

    /// vs-heavy's stand-in clock (VIBESWITCHER_HEAVY_CLOCK) as a named pipe: vs-heavy's open waits for `serve` to
    /// answer it with "WALL AWAKE", so the first look can ask, before vs-heavy goes on, whether vs-heavy's supervisor
    /// (the run's one child, the perl that forks COMMAND) has a child of its own yet.
    final class PipedClock: @unchecked Sendable {
        let path: String
        private let lock = NSLock()
        private var wall: TimeInterval = 100_000, awake: TimeInterval = 50_000
        private var atFirstLook: Bool?

        init(path: String) throws {
            self.path = path
            guard mkfifo(path, 0o600) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }

        /// The Mac stays awake for `seconds`, from the next look on.
        func stayAwake(_ seconds: TimeInterval) { lock.withLock { wall += seconds; awake += seconds } }
        /// Whether COMMAND had started at vs-heavy's first look; nil until it looked.
        var commandAtFirstLook: Bool? { lock.withLock { atFirstLook } }
        /// Answers each look of the vs-heavy whose pid is `run` until cancelled. Each look opens the pipe to read;
        /// a writer's open that doesn't block finds one waiting, or none yet (ENXIO), and the next try comes after an
        /// awaited slice.
        func serve(_ run: Int32) -> Task<Void, Never> {
            Task.detached { [self] in
                while !Task.isCancelled {
                    let fd = open(path, O_WRONLY | O_NONBLOCK)
                    guard fd >= 0 else {
                        try? await Task.sleep(nanoseconds: 5_000_000)
                        continue
                    }
                    if commandAtFirstLook == nil {
                        let supervisors = await offPool { PipedClock.children(of: run) }
                        let forked = await offPool { supervisors.contains { !PipedClock.children(of: $0).isEmpty } }
                        lock.withLock { atFirstLook = forked }
                    }
                    // An open can find the look before still reading (it has its line, and closes after): this write
                    // then fails with EPIPE, a raised SIGPIPE on the Mac unless asked not to, and the next look is
                    // answered at its own open.
                    #if canImport(Darwin)
                    _ = fcntl(fd, F_SETNOSIGPIPE, 1)
                    #endif
                    let line = lock.withLock { "\(wall) \(awake)\n" }
                    _ = line.withCString { write(fd, $0, strlen($0)) }
                    close(fd)
                }
            }
        }

        /// The pids whose parent is `pid`, from pgrep (BSD's and procps' take -P alike).
        static func children(of pid: Int32) -> [Int32] {
            let pgrep = Process()
            pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
            pgrep.arguments = ["-P", "\(pid)"]
            let out = Pipe()
            pgrep.standardOutput = out
            pgrep.standardError = FileHandle.nullDevice
            guard (try? pgrep.run()) != nil else { return [] }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            waitForEnd(pgrep)
            return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { Int32($0) }
        }
    }
}
