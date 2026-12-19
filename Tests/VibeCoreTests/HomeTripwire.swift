import Foundation
import Testing

/// The run's home, held for the whole test process (every target's tests run in this one process, the package's test
/// product): `HOME`, `CFFIXED_USER_HOME` and `VIBESWITCHER_HOME` as scripts/test.sh set them, read as the bundle loads,
/// then looked at again every 2 ms by a thread of its own. The moment one differs (set, changed or unset), the whole
/// process stops at once (`_exit`, exit 70), with one line on stderr saying which variable, what it was and what it is:
/// every test after that would read and write the account's real files. On 2026-11-28 a test called the Mac's checked
/// node start in this process with the checked node switched on (`HostImages.startAsNode`): it made this process's
/// environment the account's (the user database's home), and the rest of the run wrote into the user's real
/// `~/.vibeswitcher/v2/node`. No test sets these in this process (`TestProcessHomeLintTests`); a child the tests start
/// runs with its own (and a test binary run as a helper that resets them on purpose is given
/// `VIBESWITCHER_TEST_TRIPWIRE=off`, by the test that starts it and by nothing else: the scripts that run the tests take
/// a caller's out of every run's environment, scripts/lib/test-environment.sh's `clean_test_environment`).
///
/// In a run the scripts started (`VIBESWITCHER_TEST_RUN`, which `clean_test_environment` sets) it says so as it arms,
/// one line on stderr: "home tripwire armed: " and the HOME it holds. scripts/test.sh
/// fails a run whose output has no such line for the home it gave (every filter, every CI group), and
/// scripts/test-under-load.sh each of its runs. There too, a test process that starts with no `VIBESWITCHER_HOME` has
/// left the scratch before its first test: a child that merely inherits its environment, the node's CLI say, would be
/// the user's node's (`NodeCheck.mode`), which is how the load script ran the tests until 2026-11-29. It stops as it
/// loads, exit 70. Only there: a test binary a test starts as a helper on an environment of the test's own making (a
/// scratch host's server child, `HomeIsolationTests`' installer probe on HOME alone) has no `VIBESWITCHER_TEST_RUN`,
/// is armed on whatever it was given, and says nothing on a stderr its test reads.
///
/// Which test did it: Swift Testing shows the running test only to its own task, so this thread can't name it; the
/// run's output streams, and the line lands right after the "◇ Test … started." lines of the tests running then.
enum HomeTripwire {
    static let names = ["HOME", "CFFIXED_USER_HOME", "VIBESWITCHER_HOME"]
    static let offVariable = "VIBESWITCHER_TEST_TRIPWIRE"
    /// Set (to anything) in the test processes of a run the scripts started.
    static let runVariable = "VIBESWITCHER_TEST_RUN"
    static let exitCode: Int32 = 70

    /// The line an armed test process of a scripted run says, which the scripts look for, whole, with the home they gave.
    static func armedLine(held: [String: String?]) -> String {
        "home tripwire armed: \((held["HOME"] ?? nil) ?? "unset")"
    }

    /// What to say when a scripted run's test process starts with no `VIBESWITCHER_HOME` (`held`: what it started
    /// with); nil when it has one, or the run isn't the scripts'.
    static func incomplete(held: [String: String?], scripted: Bool) -> String? {
        guard scripted, (held["VIBESWITCHER_HOME"] ?? nil) == nil else { return nil }
        return "vibeswitcher tests: TRIPWIRE: VIBESWITCHER_HOME is unset as this test process starts, in a run the scripts started "
            + "(\(runVariable) is set): a child that inherits this environment, the node's CLI say, would be the account's own node's. "
            + "Nothing ran (exit \(exitCode)). What started the tests gives them a scratch VIBESWITCHER_HOME, as scripts/test.sh "
            + "does. See Tests/VibeCoreTests/HomeTripwire.swift."
    }

    /// The variables' values now (nil: unset).
    static func read() -> [String: String?] {
        var values: [String: String?] = [:]
        for name in names { values[name] = getenv(name).map { String(cString: $0) } }
        return values
    }

    /// What to say when `now` isn't `held`, or nil while they agree.
    static func breach(held: [String: String?], now: [String: String?]) -> String? {
        for name in names where held[name] ?? nil != now[name] ?? nil {
            func shown(_ value: String??) -> String { (value ?? nil).map { "\"\($0)\"" } ?? "unset" }
            return "vibeswitcher tests: TRIPWIRE: \(name) left the run's scratch home (was \(shown(held[name])), now \(shown(now[name]))): "
                + "something in this test process changed its own environment, so the tests after it would run on the account's real "
                + "files. The whole run is stopped here (exit \(exitCode)). The test that did it is among those started just before this "
                + "line; look in the folder it now names for what the tests running then wrote, and for children they started. "
                + "See Tests/VibeCoreTests/HomeTripwire.swift."
        }
        return nil
    }

    /// Set while armed (`TripwireTests` checks it is, in a run of scripts/test.sh).
    nonisolated(unsafe) static var armed = false
    /// How many looks the thread has taken (`TripwireTests` checks it goes on looking: `armed` alone is set before the
    /// thread is made).
    static let looks = Looks()
    final class Looks: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var taken: Int { lock.withLock { count } }
        func one() { lock.withLock { count += 1 } }
    }

    /// How long after a look that differs the look that decides is taken, in microseconds.
    static let confirmAfter: UInt32 = 200

    /// What to say when two looks in a row, `first` then `second`, both differ from `held`; nil when either agrees.
    /// One look isn't taken at its word: on Linux before glibc 2.41 `getenv` takes no lock, so a look made while
    /// another thread's `unsetenv` moves the entries down (of any variable: `Platform.ProcessSelf.closeInheritedImage`,
    /// the host's carried-descriptor variable) can pass over a variable that is still set, and would end a whole run
    /// that changed nothing. A real change is still there 200 µs later; the Mac's `getenv` locks, and its second look
    /// says what the first did.
    static func confirmed(held: [String: String?], first: [String: String?], second: () -> [String: String?]) -> String? {
        guard breach(held: held, now: first) != nil else { return nil }
        return breach(held: held, now: second())
    }

    /// `text` on stderr, by `write(2)` itself, in one call where the pipe takes it whole. Not Foundation's `FileHandle`:
    /// its first use in a process raises the soft descriptor limit (200 became 2504 in the reset helper's child, which
    /// `MacCheckedLastTests.theResetClosesWhatItWasGivenAboveALoweredLimit` measures), and this runs as every test
    /// binary loads, a helper's too, before the helper's own first statement.
    static func say(_ text: String) {
        let bytes = Array(text.utf8)
        var done = 0
        while done < bytes.count {
            let wrote = bytes.withUnsafeBytes { write(STDERR_FILENO, $0.baseAddress! + done, bytes.count - done) }
            if wrote < 0, errno == EINTR { continue }
            if wrote <= 0 { break }
            done += wrote
        }
    }

    static func arm() {
        guard getenv(offVariable).map({ String(cString: $0) }) != "off" else { return }
        let held = read()
        let scripted = getenv(runVariable) != nil
        if let said = incomplete(held: held, scripted: scripted) {
            say("\n" + said + "\n")
            _exit(exitCode)
        }
        armed = true
        Thread.detachNewThread {
            while true {
                let said = confirmed(held: held, first: read()) {
                    usleep(confirmAfter)
                    return read()
                }
                if let said {
                    say("\n" + said + "\n")
                    _exit(exitCode)
                }
                looks.one()
                usleep(2_000)
            }
        }
        // Said here, not by the thread after its first look: a process that ends within that moment would have said
        // nothing, and the scripts fail a run without the line. That the thread looks is `itIsArmedInThisRun`'s to show.
        if scripted { say(armedLine(held: held) + "\n") }
    }
}

// As the bundle loads, after the home guard (TestSupport.swift) has refused the account's own folder. The section that
// holds initializers is named by the object format: Mach-O's name is accepted on Linux and never run there, and ELF's
// doesn't compile on the Mac.
#if os(Linux)
@_used @_section(".init_array")
private let armTheHomeTripwire: @convention(c) () -> Void = { HomeTripwire.arm() }
#else
@_used @_section("__DATA,__mod_init_func")
private let armTheHomeTripwire: @convention(c) () -> Void = { HomeTripwire.arm() }
#endif

struct TripwireTests {
    @Test func aChangedSetOrUnsetHomeIsABreachAndTheSameIsNot() throws {
        let held: [String: String?] = ["HOME": "/scratch/run/home", "CFFIXED_USER_HOME": "/scratch/run/home", "VIBESWITCHER_HOME": "/scratch/run/v"]
        #expect(HomeTripwire.breach(held: held, now: held) == nil)
        var moved = held
        moved["HOME"] = "/Users/someone"
        let said = try #require(HomeTripwire.breach(held: held, now: moved))
        #expect(said.contains("HOME left the run's scratch home (was \"/scratch/run/home\", now \"/Users/someone\")"), "\(said)")
        var unset = held
        unset["CFFIXED_USER_HOME"] = .some(nil)
        #expect(HomeTripwire.breach(held: held, now: unset)?.contains("CFFIXED_USER_HOME left") == true)
        var root = held
        root["VIBESWITCHER_HOME"] = "/Users/someone/.vibeswitcher/v2/node"
        #expect(HomeTripwire.breach(held: held, now: root)?.contains("VIBESWITCHER_HOME left") == true)
        // Set where it was unset is a breach too.
        let none: [String: String?] = ["HOME": "/scratch/h", "CFFIXED_USER_HOME": String?.none, "VIBESWITCHER_HOME": String?.none]
        var given = none
        given["VIBESWITCHER_HOME"] = "/elsewhere"
        #expect(HomeTripwire.breach(held: none, now: given) != nil)
    }

    /// A look that differs is decided by the next one: a variable one look passed over and the next finds again (a
    /// `getenv` that raced another thread's `unsetenv` on Linux) is no breach, and the second look isn't taken when the
    /// first agrees; a change both looks see is one, said as the second look read it.
    @Test func oneLookThatDiffersIsDecidedByTheNext() {
        let held: [String: String?] = ["HOME": "/scratch/run/home", "CFFIXED_USER_HOME": "/scratch/run/home", "VIBESWITCHER_HOME": "/scratch/run/v"]
        var passedOver = held
        passedOver["HOME"] = .some(nil)
        var looks = 0
        #expect(HomeTripwire.confirmed(held: held, first: held) { looks += 1; return passedOver } == nil)
        #expect(looks == 0, "a look that agrees needs no second one")
        #expect(HomeTripwire.confirmed(held: held, first: passedOver) { looks += 1; return held } == nil)
        #expect(looks == 1)
        var moved = held
        moved["HOME"] = "/Users/someone"
        let said = HomeTripwire.confirmed(held: held, first: passedOver) { moved }
        #expect(said?.contains("HOME left the run's scratch home (was \"/scratch/run/home\", now \"/Users/someone\")") == true, "\(String(describing: said))")
    }

    /// In a run of scripts/test.sh or scripts/test-under-load.sh (its scratch HOME and VIBESWITCHER_HOME, the scripts'
    /// mark, no `VIBESWITCHER_TEST_TRIPWIRE=off`) the tripwire is armed, holds what the run set, and its thread goes on
    /// looking (`armed` alone is set before the thread is made).
    @Test func itIsArmedInThisRun() async {
        #expect(HomeTripwire.armed)
        #expect(HomeTripwire.breach(held: HomeTripwire.read(), now: HomeTripwire.read()) == nil)
        #expect(getenv(HomeTripwire.runVariable) != nil, "this run isn't one the scripts started: no \(HomeTripwire.runVariable)")
        #expect((HomeTripwire.read()["VIBESWITCHER_HOME"] ?? nil) != nil, "the run has no VIBESWITCHER_HOME")
        let before = HomeTripwire.looks.taken
        #expect(await eventually { HomeTripwire.looks.taken > before }, "the tripwire's thread isn't looking")
    }

    /// A scripted run's test process with no VIBESWITCHER_HOME has left the scratch as it starts; one with it hasn't, and
    /// a process outside a scripted run (a helper on an environment its test made) is held to what it was given.
    @Test func aScriptedRunWithNoVibeSwitcherHomeIsABreachAsItStarts() throws {
        let whole: [String: String?] = ["HOME": "/scratch/run/home", "CFFIXED_USER_HOME": "/scratch/run/home", "VIBESWITCHER_HOME": "/scratch/run/v"]
        var without = whole
        without["VIBESWITCHER_HOME"] = .some(nil)
        #expect(HomeTripwire.incomplete(held: whole, scripted: true) == nil)
        #expect(HomeTripwire.incomplete(held: without, scripted: false) == nil)
        let said = try #require(HomeTripwire.incomplete(held: without, scripted: true))
        #expect(said.hasPrefix("vibeswitcher tests: TRIPWIRE: VIBESWITCHER_HOME is unset"), "\(said)")
        #expect(HomeTripwire.incomplete(held: ["HOME": "/scratch/run/home"], scripted: true) != nil)
        #expect(HomeTripwire.armedLine(held: whole) == "home tripwire armed: /scratch/run/home")
    }
}

private final class TripwireAnchor {}

/// The tripwire end to end, each in a child of its own: the test bundle started the way `swift test` starts it
/// (`HomeIsolationTests.testingHelper`), on a scratch home of the test's, as a run of the scripts is (their mark, no off
/// switch) unless the test says otherwise. Never in this process, and what stands in for the account's home is a
/// scratch folder.
struct TripwireRunTests {
    let temp = Scratch()

    static let probeVariable = "VIBESWITCHER_TRIPWIRE_PROBE"

    /// The child's output, behind "| ": its lines (a TRIPWIRE one, a closing one), shown bare in a failure's message,
    /// would read as this run's own to whatever reads the suite's output.
    static func shown(_ output: String) -> String {
        output.components(separatedBy: "\n").map { "| " + $0 }.joined(separator: "\n")
    }

    /// The bundle's `filter` tests in a child, on a scratch home of its own (returned) and this process's environment
    /// otherwise, after `change`: its status and all it said.
    func child(_ filter: String, _ change: (inout [String: String], String) -> Void = { _, _ in }) async throws -> (status: Int32, output: String, home: String) {
        let bundle = try #require(Bundle(for: TripwireAnchor.self).executablePath)
        let helper = try #require(HomeIsolationTests.testingHelper, "no swiftpm-testing-helper to start the bundle with")
        let home = temp.url("home-" + UUID().uuidString.prefix(8)).path
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = home
        environment["CFFIXED_USER_HOME"] = home
        environment["VIBESWITCHER_HOME"] = home + "/.vibeswitcher"
        environment[HomeTripwire.offVariable] = nil
        environment[HomeTripwire.runVariable] = "1"
        environment[Self.probeVariable] = "1"
        change(&environment, home)
        let (status, output) = try await HomeIsolationTests.run(helper, ["--test-bundle-path", bundle, bundle, "--testing-library", "swift-testing",
                                                                         "--filter", filter], environment: environment)
        return (status, output, home)
    }

    static func lines(_ output: String) -> [String] { output.components(separatedBy: "\n") }

    /// Runs only in a child of these tests: says whether the tripwire is armed there.
    @Test(.enabled(if: ProcessInfo.processInfo.environment[TripwireRunTests.probeVariable] == "1"))
    func probe() {
        print("tripwire probe: the test body ran, armed=\(HomeTripwire.armed)")
    }

    /// A test process of a scripted run says it is armed, once, with the home it holds.
    @Test func aScriptedRunsTestProcessSaysItIsArmed() async throws {
        let run = try await child("TripwireRunTests/probe")
        #expect(run.status == 0, "\(Self.shown(run.output))")
        #expect(Self.lines(run.output).filter { $0 == "home tripwire armed: \(run.home)" }.count == 1, "\(Self.shown(run.output))")
        #expect(run.output.contains("tripwire probe: the test body ran, armed=true"), "\(Self.shown(run.output))")
    }

    /// The off switch is a child's own to set (the one helper that resets its home on purpose): given it, a test
    /// process is unarmed and doesn't say it is armed, which is why the scripts take a caller's out of every run and
    /// fail a run without the line.
    @Test func withTheOffSwitchATestProcessIsUnarmedAndDoesntSayItIsArmed() async throws {
        let run = try await child("TripwireRunTests/probe") { environment, _ in environment[HomeTripwire.offVariable] = "off" }
        #expect(run.status == 0, "\(Self.shown(run.output))")
        #expect(!run.output.contains("home tripwire armed"), "\(Self.shown(run.output))")
        #expect(run.output.contains("tripwire probe: the test body ran, armed=false"), "\(Self.shown(run.output))")
    }

    /// A scripted run's test process with no VIBESWITCHER_HOME stops as it loads: exit 70, the one line, no test body.
    @Test func aScriptedRunWithNoVibeSwitcherHomeStopsBeforeAnyTest() async throws {
        let run = try await child("TripwireRunTests/probe") { environment, _ in environment["VIBESWITCHER_HOME"] = nil }
        #expect(run.status == HomeTripwire.exitCode, "\(Self.shown(run.output))")
        #expect(Self.lines(run.output).filter { $0.hasPrefix("vibeswitcher tests: TRIPWIRE: VIBESWITCHER_HOME is unset") }.count == 1, "\(Self.shown(run.output))")
        #expect(!run.output.contains("tripwire probe: the test body ran"), "\(Self.shown(run.output))")
        #expect(!run.output.contains("home tripwire armed"), "\(Self.shown(run.output))")
    }

    /// A test binary a test starts on an environment of its own making (no mark of the scripts') is armed on what it
    /// was given, VIBESWITCHER_HOME or none, and says nothing on a stderr its test reads.
    @Test func aHelperOutsideAScriptedRunIsArmedAndSaysNothing() async throws {
        let run = try await child("TripwireRunTests/probe") { environment, _ in
            environment[HomeTripwire.runVariable] = nil
            environment["VIBESWITCHER_HOME"] = nil
        }
        #expect(run.status == 0, "\(Self.shown(run.output))")
        #expect(!run.output.contains("home tripwire armed") && !run.output.contains("TRIPWIRE"), "\(Self.shown(run.output))")
        #expect(run.output.contains("tripwire probe: the test body ran, armed=true"), "\(Self.shown(run.output))")
    }

    /// The incident's shape, on a stand-in: a test moves this process's HOME (`TripwireDemo`, in the child) to a scratch
    /// folder standing in for the account's home, and the test after it would write a file into whatever HOME is. The
    /// child stops at once, exit 70, saying which variable left for where, and the stand-in stays empty.
    @Test func aTestThatMovesHomeStopsTheRunBeforeTheNextTestWrites() async throws {
        let stand = temp.url("stand-in-for-the-account-home").path
        try FileManager.default.createDirectory(atPath: stand, withIntermediateDirectories: true)
        let run = try await child("TripwireDemo") { environment, _ in environment[TripwireDemo.variable] = stand }
        #expect(run.status == HomeTripwire.exitCode, "\(Self.shown(run.output))")
        let said = Self.lines(run.output).filter { $0.hasPrefix("vibeswitcher tests: TRIPWIRE: ") }
        #expect(said.count == 1 && said.first?.contains("HOME left the run's scratch home (was \"\(run.home)\", now \"\(stand)\")") == true,
                "\(Self.shown(run.output))")
        #expect(try FileManager.default.contentsOfDirectory(atPath: stand) == [], "the test after it wrote into the stand-in")
        #expect(!run.output.contains("the tripwire didn't stop the run"), "\(Self.shown(run.output))")
    }
}

/// The tripwire end to end (nothing runs without `VIBESWITCHER_TRIPWIRE_DEMO_HOME`, a scratch folder that stands in for
/// the account's home): in a child of `TripwireRunTests.aTestThatMovesHomeStopsTheRunBeforeTheNextTestWrites`, or a whole
/// run by hand, `VIBESWITCHER_TRIPWIRE_DEMO_HOME=<scratch>/fake-real bash scripts/test.sh --filter TripwireDemo`. The
/// first test moves HOME there, as the checked start did; the second, run after it, would write a file into whatever
/// HOME is. Expected: exit 70 with the tripwire's line, and no file in the stand-in.
@Suite(.serialized) struct TripwireDemo {
    static let variable = "VIBESWITCHER_TRIPWIRE_DEMO_HOME"

    @Test func a_aTestMovesThisProcesssHome() throws {
        guard let stand = ProcessInfo.processInfo.environment[Self.variable] else { return }
        setenv("HOME", stand, 1)
        // The tripwire ends the process within a few ms; were it not armed, the run goes on and the next test writes.
        _ = DispatchSemaphore(value: 0).wait(timeout: .now() + 30)
        Issue.record("the tripwire didn't stop the run")
    }

    @Test func b_theNextTestWritesIntoHome() throws {
        guard ProcessInfo.processInfo.environment[Self.variable] != nil else { return }
        let home = try #require(getenv("HOME").map { String(cString: $0) })
        FileManager.default.createFile(atPath: home + "/written-by-the-next-test", contents: Data("x".utf8))
    }
}
