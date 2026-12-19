import Foundation
import Testing

/// scripts/test.sh and the home tripwire (Tests/VibeCoreTests/HomeTripwire.swift), which stops a test process whose
/// HOME, CFFIXED_USER_HOME or VIBESWITCHER_HOME leaves the run's scratch home (2026-11-28: a test reset the test
/// process's home to the account's, and the rest of the run wrote into the user's real ~/.vibeswitcher/v2/node). The
/// script's part: the tripwire can't be off for a run without a word. A caller's `VIBESWITCHER_TEST_TRIPWIRE=off`
/// never reaches the tests; a run of Swift tests none of whose test processes said "home tripwire armed: <the run's
/// home>" fails, whatever its filter; and a run the tripwire stopped fails with 70, says TRIPWIRE in its last line,
/// and is never retried. Driven as `TestScriptRetryTests` drives the script: a copy of the scripts, a fake `swift`
/// that replays canned runs. No real suite runs, and no home but the script's scratch ones is named.
struct TestScriptTripwireTests {
    typealias Retry = TestScriptRetryTests
    let scripts = TestScriptRetryTests()

    /// What the tripwire writes as it stops a test process, for a fake run's console.
    static let stopped = "vibeswitcher tests: TRIPWIRE: HOME left the run's scratch home (was \"/scratch/run/home\", now \"/stand-in/for/the/account\"): the whole run is stopped here (exit 70)."

    static func lastLine(_ output: String) -> String { output.split(separator: "\n").last.map(String.init) ?? "" }

    /// The off switch exported in the caller's shell doesn't reach swift test: the run's test processes are armed
    /// anyway, carry the scripts' mark, and have a scratch VIBESWITCHER_HOME under the run's home.
    @Test func aCallersOffSwitchNeverReachesTheTests() async throws {
        let (status, output, ran) = try await scripts.script([], runs: [Retry.run(passing: [Retry.steadyID])], extra: ["VIBESWITCHER_TEST_TRIPWIRE": "off"])
        #expect(status == 0, "\(Retry.shown(output))")
        try #require(ran.count == 1, "\(Retry.shown(output))")
        #expect(ran[0].tripwire == "unset", "the tests were given VIBESWITCHER_TEST_TRIPWIRE=\(ran[0].tripwire)")
        #expect(ran[0].mark == "1", "the tests weren't given VIBESWITCHER_TEST_RUN: \(ran[0].mark)")
        #expect(ran[0].root == ran[0].home + "/.vibeswitcher", "\(ran[0])")
    }

    /// The retry's run too: a clean environment of its own.
    @Test func theRetrysRunIsArmedToo() async throws {
        let first = Retry.run(passing: [Retry.steadyID], failing: [(Retry.flakyID, "Expectation failed: the old build")])
        let (status, output, ran) = try await scripts.script(["--retry-failed"], runs: [first, Retry.run(passing: [Retry.flakyID])],
                                                             extra: ["VIBESWITCHER_TEST_TRIPWIRE": "off"])
        #expect(status == 0, "\(Retry.shown(output))")
        try #require(ran.count == 2, "\(Retry.shown(output))")
        #expect(ran.map(\.tripwire) == ["unset", "unset"] && ran.map(\.mark) == ["1", "1"], "\(ran)")
        #expect(ran[1].root == ran[1].home + "/.vibeswitcher", "\(ran[1])")
    }

    /// A run whose test processes never said the tripwire is armed fails, naming the home nothing held: a full run, a
    /// filtered one (most runs: a worker's affected tests, the lints, a CI group), the benches'.
    @Test(arguments: [[], ["--filter", "LintTests/"], ["--filter", "^(VibeHostTests)\\."], ["--perf"]])
    func aRunWhoseOutputLacksTheArmedLineFails(arguments: [String]) async throws {
        var silent = Retry.run(passing: [Retry.steadyID])
        silent.armed = false
        let (status, output, ran) = try await scripts.script(arguments, runs: [silent])
        try #require(ran.count == 1, "\(Retry.shown(output))")
        #expect(status == 1, "\(Retry.shown(output))")
        #expect(Retry.lines(output, from: "HOME TRIPWIRE NOT ARMED: ").count == 1
                && output.contains("HOME TRIPWIRE NOT ARMED: no test process of this run said \"home tripwire armed: \(ran[0].home)\""), "\(Retry.shown(output))")
        // The same run, armed, passes and says nothing of it.
        let armed = try await TestScriptRetryTests().script(arguments, runs: [Retry.run(passing: [Retry.steadyID])])
        #expect(armed.status == 0 && !armed.output.contains("TRIPWIRE"), "\(Retry.shown(armed.output))")
    }

    /// Armed on another home isn't armed on this run's: a line for a home the script didn't give (a child's, a longer
    /// path that starts alike) doesn't count, and one behind a test's own unfinished line does.
    @Test func onlyALineForTheRunsOwnHomeCounts() async throws {
        var other = Retry.run(passing: [Retry.steadyID])
        other.armed = false
        other.console += "home tripwire armed: /elsewhere/home\n"
        let (status, output, ran) = try await scripts.script([], runs: [other])
        #expect(status == 1 && output.contains("HOME TRIPWIRE NOT ARMED"), "\(Retry.shown(output))")
        // The fake can't know its home before it runs: what the script accepts is checked on its own functions.
        let home = try #require(ran.first?.home)
        func armed(_ console: String) async throws -> Int32 {
            let file = scripts.temp.url("console-" + UUID().uuidString.prefix(8))
            try console.write(to: file, atomically: true, encoding: .utf8)
            let check = "eval \"$(sed -n '/^armed_on() {/,/^}/p' \"$1\")\"; armed_on \"$2\" \"$3\""
            return try await HomeIsolationTests.run("/bin/bash", ["-c", check, "bash", Retry.repo.appendingPathComponent("scripts/test.sh").path, file.path, home],
                                                    environment: ["PATH": "/usr/bin:/bin"]).status
        }
        #expect(try await armed("◇ Test run started.\nhome tripwire armed: \(home)\n") == 0)
        #expect(try await armed("a test's unfinished linehome tripwire armed: \(home)\r\n") == 0)
        #expect(try await armed("home tripwire armed: \(home)/r/home\n") != 0)
        #expect(try await armed("home tripwire armed: \(home) (or so a test says)\n") != 0)
        #expect(try await armed("") != 0)
    }

    /// A console that isn't valid UTF-8 is read whole, as the script reads it (pipefail, the account's UTF-8 locale):
    /// another process's line written into the middle of a test's "✔" (e2, the line, then 9c 94: SwiftPM's deprecation
    /// warning in the full run of 154f0e00) made `tr` stop with "Illegal byte sequence". pipefail then failed armed_on
    /// though the armed line was there (HOME TRIPWIRE NOT ARMED on a green run), and tripwire_lines lost every line
    /// after that byte (a stopped run's TRIPWIRE line among them).
    @Test func aConsoleThatIsntUTF8IsReadWhole() async throws {
        let home = "/scratch/vs-test.x/home"
        var console = Data("◇ Test run started.\n".utf8)
        console.append(0xE2)
        console.append(Data("warning: a deprecated option\n".utf8))
        console.append(contentsOf: [0x9C, 0x94])
        console.append(Data(" Test a() passed after 0.1 seconds.\nhome tripwire armed: \(home)\n\(Self.stopped)\n".utf8))
        #expect(String(data: console, encoding: .utf8) == nil, "the console must hold a byte sequence UTF-8 refuses")
        let file = scripts.temp.url("console-" + UUID().uuidString.prefix(8))
        try console.write(to: file)
        func ran(_ function: String, _ arguments: [String]) async throws -> (status: Int32, output: String) {
            let check = "set -uo pipefail; eval \"$(sed -n '/^\(function)() {/,/^}/p' \"$1\")\"; shift; \(function) \"$@\""
            return try await HomeIsolationTests.run("/bin/bash", ["-c", check, "bash", Retry.repo.appendingPathComponent("scripts/test.sh").path] + arguments,
                                                    environment: ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8"])
        }
        let armed = try await ran("armed_on", [file.path, home])
        #expect(armed.status == 0, "the armed line after the broken byte wasn't seen: \(Retry.shown(armed.output))")
        let tripped = try await ran("tripwire_lines", [file.path])
        #expect(tripped.output.contains(Self.stopped), "the TRIPWIRE line after the broken byte was lost: \(Retry.shown(tripped.output))")
    }

    /// The retry's own run must say it too, on the retry's own home.
    @Test func aRetryThatIsntArmedFailsTheRun() async throws {
        let first = Retry.run(passing: [Retry.steadyID], failing: [(Retry.flakyID, "Expectation failed: the old build")])
        var again = Retry.run(passing: [Retry.flakyID])
        again.armed = false
        let (status, output, ran) = try await scripts.script(["--retry-failed"], runs: [first, again])
        try #require(ran.count == 2, "\(Retry.shown(output))")
        #expect(status == 1, "\(Retry.shown(output))")
        #expect(output.contains("HOME TRIPWIRE NOT ARMED: no test process of this run said \"home tripwire armed: \(ran[1].home)\""), "\(Retry.shown(output))")
    }

    /// A build that failed started no test process: the run fails for the build, and nothing is said of the tripwire.
    @Test func aFailedBuildSaysNothingOfTheTripwire() async throws {
        let (status, output, ran) = try await scripts.script([], runs: [], build: 1)
        #expect(status != 0 && ran.isEmpty, "\(Retry.shown(output))")
        #expect(!output.contains("TRIPWIRE"), "\(Retry.shown(output))")
    }

    /// The tripwire's stop in the run's last moments: every test ended and recorded, the run's end written, one test
    /// failed, and then the test process exits 70. swift test shows that as failing tests alone, and --retry-failed
    /// used to retry the one test into a pass (the review's note on its judge). It is not retried: the run fails with
    /// 70, saying TRIPWIRE once, in its last line.
    @Test func aTripwireStopAfterTheRunsEndIsNotRetriedAndIsTheLastLine() async throws {
        var first = Retry.run(passing: [Retry.steadyID], failing: [(Retry.flakyID, "Expectation failed: the old build")])
        first.console += "\n" + Self.stopped + "\n"
        let (status, output, ran) = try await scripts.script(["--retry-failed"], runs: [first, Retry.run(passing: [Retry.flakyID])])
        #expect(ran.count == 1, "a second swift test ran: \(Retry.shown(output))")
        #expect(status == 70, "\(Retry.shown(output))")
        #expect(output.contains("retry-failed: not retried: the home tripwire stopped the run"), "\(Retry.shown(output))")
        #expect(!output.contains("flaky (passed on retry)"), "\(Retry.shown(output))")
        #expect(Retry.lines(output, from: "TRIPWIRE: ").count == 1, "\(Retry.shown(output))")
        #expect(Self.lastLine(output).hasPrefix("TRIPWIRE: the home tripwire stopped a test process of this run")
                && Self.lastLine(output).contains("HOME left the run's scratch home"), "\(Retry.shown(output))")
    }

    /// Mid-run, with and without the option: the run never ended, swift test exits as for any failure, and the script
    /// reports it the same way, once, with no retry.
    @Test(arguments: [["--retry-failed"], [], ["--filter", "TripwireDemo"]])
    func aTripwireStopMidRunFailsWith70AndIsTheLastLine(arguments: [String]) async throws {
        var first = Retry.run(passing: [Retry.steadyID], ended: false)
        first.console += "\n" + Self.stopped + "\n"
        first.status = 1
        let (status, output, ran) = try await scripts.script(arguments, runs: [first, Retry.run(passing: [Retry.steadyID])])
        #expect(ran.count == 1, "a second swift test ran: \(Retry.shown(output))")
        #expect(status == 70, "\(Retry.shown(output))")
        #expect(Retry.lines(output, from: "TRIPWIRE: ").count == 1 && Self.lastLine(output).hasPrefix("TRIPWIRE: "), "\(Retry.shown(output))")
        // Stopped, not unarmed: the one thing said is the stop.
        #expect(!output.contains("HOME TRIPWIRE NOT ARMED"), "\(Retry.shown(output))")
    }

    /// The retry's judge alone refuses a console with the tripwire's line, the first run's and the retry's: whatever
    /// else the two say.
    @Test func theJudgeRefusesAConsoleWithTheTripwiresLine() async throws {
        let run = Retry.run(passing: [Retry.steadyID], failing: [(Retry.flakyID, "Expectation failed: the old build")])
        let passed = Retry.run(passing: [Retry.flakyID])
        let folder = scripts.temp.url("judge")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func write(_ name: String, _ text: String) throws -> String {
            let file = folder.appendingPathComponent(name)
            try text.write(to: file, atomically: true, encoding: .utf8)
            return file.path
        }
        let judge = Retry.repo.appendingPathComponent("scripts/lib/retry-failed.mjs").path
        // node from PATH, as scripts/test.sh finds it (and refuses to run without).
        let node = "/usr/bin/env"
        let environment = ["PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"]
        let events = try write("first.events", try #require(run.events)), ids = folder.appendingPathComponent("failed").path
        let clean = try await HomeIsolationTests.run(node, ["node", judge, "first", events, try write("first.console", run.console), "10", ids], environment: environment)
        #expect(clean.status == 0, "\(Retry.shown(clean.output))")
        let tripped = try await HomeIsolationTests.run(node, ["node", judge, "first", events, try write("tripped.console", run.console + "\n" + Self.stopped + "\n"), "10", ids],
                                                       environment: environment)
        #expect(tripped.status == 1 && tripped.output.hasPrefix("TRIPWIRE: the home tripwire stopped a test process, which is never retried"),
                "\(Retry.shown(tripped.output))")
        let retryEvents = try write("retry.events", try #require(passed.events))
        let retried = try await HomeIsolationTests.run(node, ["node", judge, "retry", retryEvents, try write("retry.console", passed.console), ids], environment: environment)
        #expect(retried.status == 0, "\(Retry.shown(retried.output))")
        let retryTripped = try await HomeIsolationTests.run(node, ["node", judge, "retry", retryEvents, try write("retry-tripped.console", passed.console + "\n" + Self.stopped + "\n"), ids],
                                                            environment: environment)
        #expect(retryTripped.status == 1 && retryTripped.output.hasPrefix("TRIPWIRE: "), "\(Retry.shown(retryTripped.output))")
    }

    /// GitHub's Mac runner passes a failed scripts/test.sh only when nothing but a listed node test failed
    /// (scripts/ci/macos-tests.sh's judge): never one the tripwire stopped, nor one it wasn't armed in.
    @Test func theMacRunnersJudgeNeverPassesATripwireFailure() async throws {
        let folder = scripts.temp.url("mac-judge")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // One the runner may be let off (the phone's own, Tests/Web, never are).
        let web = try #require(try FileManager.default.contentsOfDirectory(atPath: Retry.repo.appendingPathComponent("Tests/SecurityAudit").path)
            .filter { $0.hasSuffix(".test.mjs") }.sorted().first, "no node test to list")
        let skips = folder.appendingPathComponent("skips.txt")
        try "Tests/SecurityAudit/\(web)  a listed node test, for this check\n".write(to: skips, atomically: true, encoding: .utf8)
        func judged(_ extra: [String]) async throws -> (status: Int32, output: String) {
            let log = folder.appendingPathComponent("log-" + UUID().uuidString.prefix(8))
            let lines = ["✔ Test run with 224 tests in 54 suites passed after 3.1 seconds.", "WEB TEST FAILED: Tests/SecurityAudit/\(web) (exit 1)"] + extra
            try (lines.joined(separator: "\n") + "\n").write(to: log, atomically: true, encoding: .utf8)
            return try await HomeIsolationTests.run("/bin/bash", [Retry.repo.appendingPathComponent("scripts/ci/macos-tests.sh").path],
                                                    environment: ["PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin",
                                                                  "SKIPS": skips.path, "JUDGE": log.path])
        }
        let listed = try await judged([])
        #expect(listed.status == 0 && listed.output.contains("judge: only listed node tests failed"), "\(Retry.shown(listed.output))")
        for line in [Self.stopped, "TRIPWIRE: the home tripwire stopped a test process of this run, which fails (exit 70) and is never retried: HOME left",
                     "HOME TRIPWIRE NOT ARMED: no test process of this run said \"home tripwire armed: /scratch/vs-test.x/home\": nothing held the run's"] {
            let refused = try await judged([line])
            #expect(refused.status == 1 && refused.output.contains("judge: a failure that isn't a listed node test"), "\(line): \(Retry.shown(refused.output))")
        }
    }
}
