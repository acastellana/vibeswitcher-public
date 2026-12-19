import Foundation
import Testing

/// A test waits on the event it checks, and a wait's bound is a hang guard counted in the time the wait spent waiting
/// (each target's `Patience`, and `eventually`, `until`, `exited` built on it), never the wall clock, never a fixed sleep.
///
/// 2026-11-29: four CI rounds on v2's join, 40 to 60 minutes each, two of them on this: a read that gave up at a 30 s
/// deadline on `Date()` while the macOS runner froze the test process for ten minutes (TailnetWebTests, 'no head:'), and
/// a stop whose wait for the strays it had just killed was clipped to a deadline its look over every process had
/// already spent on a slow runner (`min(now + 10, deadline)`, NodeTestHostTests). Refused under Tests/, outside comments
/// and string literals:
///  - the wall clock compared: `Date()` or `Date.now` with `<`, `>`, `<=` or `>=`, and `.timeIntervalSinceNow`;
///    in an `#expect` or `#require` that's a stamp checked, not a wait, and isn't refused;
///  - a deadline from now: `Date(timeIntervalSinceNow: N)` with N not negative (a past one is a file's stamp);
///  - a condition's wait to a date, `.wait(until:`: `Patience.wait(on:)` waits in charged slices;
///  - a deadline clipped by a clock read plus a number inside `min(`: the wait after a kill gets its own time;
///  - a semaphore's or a group's wait to a deadline, `.wait(timeout: .now() + N)`: `patiently(_:_:)` waits for the
///    same event in charged slices (TaskFolderTests, macOS CI 2026-11-29: a 60 s wait that failed after 1160 s). A wait
///    that shows something does NOT happen keeps its bound and is allowed by name. Pending: the Mac app's own tests
///    (Tests/VibeSwitcherTests/), a follow-up;
///  - a deadline's time left read off a clock (`deadline - MacTime.real.awake()`), a read's poll bounded by it: a frozen
///    process spends it (NodeServerBoundsTests' Raw.line, v2 linux core 2026-11-29); `Patience.ready(_:)` instead;
///  - a sleep: `Thread.sleep`, `usleep`, `sleep`, `nanosleep`. A poll's slice inside a helper's loop (one that ends on
///    its event, with a `Patience`), and a stand-in that stalls on purpose (the stall is what's tested), are allowed by
///    name below, each with its reason.
///
///  - a deadline on the awake clock compared (`MacTime.real.awake() < deadline`, DispatchTime, steadyDate): it doesn't
///    step, but it runs on while the process is frozen, and the wait gives up at the resume (a `Patience` instead);
///
/// Not refused: `Task.sleep` (an awaited poll slice: `eventually`'s own), and `pause(_:)` (a fixed pause to
/// show that something does *not* happen, never to wait for what does).
struct WallClockWaitLintTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let scratch = Scratch()

    /// A refused form: what it's called, its pattern (Foundation's expressions: Swift's `Regex` has no lookbehind), and
    /// whether an assertion's line (`#expect(`, `#require(`) that doesn't wait is spared.
    static let refused: [(what: String, pattern: String, sparesAssertions: Bool)] = [
        ("the wall clock compared", #"(?<![\w.])Date(\(\)|\.now)\s*[<>]"#, true),
        ("the wall clock compared", #"[<>]=?\s*Date(\(\)|\.now)(?![\w(])"#, true),
        ("the wall clock compared", #"\.timeIntervalSinceNow\b"#, true),
        // Its seconds compared (172e418b's server check: UserSealTests' `Date().timeIntervalSince1970 > at + N`, which
        // the two forms above, Date() or .now right before a < or >, didn't see).
        ("the wall clock compared", #"(?<![\w.])Date(\(\)|\.now)\.timeIntervalSince1970\s*[<>]"#, true),
        ("the wall clock compared", #"[<>]=?\s*Date(\(\)|\.now)\.timeIntervalSince1970\b"#, true),
        ("a deadline from now", #"Date\(timeIntervalSinceNow:(?!\s*-)"#, false),
        ("a condition's wait to a date", #"\.wait\(until:"#, false),
        ("a deadline's time left on a clock", #"\b\w+\s*-\s*(MacTime\.real\.awake\(\)|time\.awake\(\)|Platform\.Clock\.awakeSeconds\(\)|DispatchTime\.now\(\))"#, false),
        ("a deadline clipped after a kill", #"\bmin\([^,()]*(awake\(\)|now\(\)|Date\(\)|\.now\b|systemUptime)[^,]*\+"#, false),
        ("a deadline on a clock compared", #"(MacTime\.real\.awake\(\)|\btime\.awake\(\)|Platform\.Clock\.awakeSeconds\(\)|DispatchTime\.now\(\)|Platform\.Clock\.steadyDate\(\)|\.systemUptime)\s*[<>]"#, true),
        ("a deadline on a clock compared", #"[<>]=?\s*(MacTime\.real\.awake\(\)|\btime\.awake\(\)|Platform\.Clock\.awakeSeconds\(\)|DispatchTime\.now\(\)|Platform\.Clock\.steadyDate\(\))"#, true),
        ("a wait on a deadline", #"\.wait\((wall)?[tT]imeout:\s*(\.now\(\)|DispatchTime\.now\(\)|DispatchWallTime\.now\(\))"#, false),
        ("a sleep", #"Thread\.sleep\("#, false),
        ("a sleep", #"(?<![\w.])(?<!func )(usleep|sleep|nanosleep)\s*\("#, false),
    ]

    /// The uses kept, by file and a text on the line, each with its reason. One that matches nothing any more fails. A
    /// `*` in the path stands for one folder (each target's TestSupport.swift holds the same `Patience`).
    static let allowed: [(path: String, text: String, reason: String)] = [
        // The helpers' own slices: every blocking loop's look goes through these, bounded by a Patience.
        ("Tests/*/TestSupport.swift", "Thread.sleep(forTimeInterval: seconds)", "Patience.waited(_:): the poll slice of a blocking loop that ends on its event, charged to its Patience"),
        ("Tests/*/TestSupport.swift", "_ = condition.wait(until: Date().addingTimeInterval(min(left, Self.most)))", "Patience.wait(on:): one charged slice of a condition's wait"),
        ("Tests/VibeNodeTests/TestSupport.swift", "usleep(pause)", "collected(_:within:)'s waitpid back-off (500 µs doubling to 20 ms), charged to its Patience on the next look"),
        // main's of 2026-11-30 (the merge of 2026-12-01).
        ("Tests/VibeCoreTests/HeldHost.swift", "usleep(5_000)", "the scratch host's accept loop on its nonblocking listener: a 5 ms back-off between looks until it's stopped"),
        ("Tests/VibeCoreTests/HeldHost.swift", "_ = letGo.wait(timeout: .now() + hangGuard)", "a held reply waits for the test's release, the subject; bounded by hangGuard only so a test that forgets can't hang the run"),
        ("Tests/VibeCoreTests/MacSleepLimitsTests.swift", "usleep(1_000)", "the served clock's FIFO: a 1 ms back-off until a reader opens it (ENXIO), until it's stopped"),
        ("Tests/VibeHostTests/SubmitFollowUpHostTests.swift", "_ = await eventually(timeout: 120) { Date() >= past || team.app.latest(verifier.id)?.isLive == false }",
         "holds the follow-up past the host's old 20 s grace, counted from the vault's record of the verdict, a wall-clock time: the subject; it ends early once the session ends"),
        // Stalls that are what the test is about.
        ("Tests/VibeHostTests/ConnectorInTransitTests.swift", "Thread.sleep(forTimeInterval: 1)",
         "a connection left on the connector unreceived for a second: the time in transit is the fault (the Mac breaks such a socket); the test passes however long it is once fixed"),
        ("Tests/VibeSwitcherTests/ClaudeDictationTests.swift", "Thread.sleep(forTimeInterval: 2 * gap)", "the main thread held on purpose: the stall dictation must ride out"),
        ("Tests/VibeSwitcherTests/ClaudeDictationTests.swift", "Thread.sleep(forTimeInterval: seconds)", "a stand-in repeat queue that stalls once when armed: the stall is the case"),
        ("Tests/VibeSwitcherTests/HangWatchdogTests.swift", "usleep(20_000)", "the main thread blocked for the watchdog to report: the block is the subject"),
        ("Tests/VibeSwitcherTests/HostAppMainThreadTests.swift", "Thread.sleep(forTimeInterval: Self.requestTime)", "a request that holds its thread for its time: whether the main thread runs meanwhile is the check"),
        ("Tests/VibeSwitcherTests/WitnessOffMainTests.swift", #"if step == "stalls" { Thread.sleep(forTimeInterval: 5) }"#, "a witness step that stalls: what it must not hold up is the check"),
        ("Tests/VibeNodeTests/WitnessOffEngineQueueTests.swift", #"if step == "stalls" { Thread.sleep(forTimeInterval: 5) }"#, "a witness step that stalls: what it must not hold up is the check"),
        ("Tests/VibeHostTests/HostServerTests.swift", "usleep(300_000)", "a stand-in host busy once it has said hello: the case itself, not a wait"),
        ("Tests/VibeHostTests/HostServerTests.swift", "if write.delay > 0 { usleep(useconds_t(write.delay * 1_000_000)) }", "ComposerText's own pacing between writes, as the app types"),
        ("Tests/VibeHostTests/StyledScreenTests.swift", "if write.delay > 0 { usleep(useconds_t(write.delay * 1_000_000)) }", "ComposerText's own pacing between writes, as the app types"),
        ("Tests/VibeHostTests/StyledScreenTests.swift", "usleep(300_000)", "a clear that takes its time after the interrupt, as a slow terminal does: the case"),
        ("Tests/VibeCoreTests/DevPreviewHardeningTests.swift", "usleep(UInt32(gap * 1_000_000))", "a stand-in server that lingers between its reply and its reset: the gap is the case"),
        ("Tests/VibeCoreTests/MergeLimitsTests.swift", "usleep(200_000)", "a stand-in spawn that takes its time: overlapping spawns are the case"),
        ("Tests/VibeCoreTests/TestLockTests.swift", "Thread.sleep(forTimeInterval: 0.3)", "a holder that keeps the lock a moment: the next in line waiting behind it is the check"),
        ("Tests/VibeCoreTests/TestLockTests.swift", "Thread.sleep(forTimeInterval: seconds)", "`after(_:_:)`: an action started later, on purpose"),
        ("Tests/VibeNodeTests/ProjectNewReviewTests.swift", "usleep(UInt32(50 + (flips % 7) * 40))", "an attacker's swap jittered to land inside the window under test"),
        ("Tests/VibeNodeTests/ProjectNewReviewTests.swift", "usleep(UInt32(50 + (flips % 5) * 30))", "an attacker's swap jittered to land inside the window under test"),
        ("Tests/VibePlatformTests/ConnectorMessagesTests.swift", "usleep(250_000)", "a writer that drips a byte every 250 ms: the slow peer is the case"),
        // Pauses that show something doesn't happen (`pause(_:)`), up to a mark on the awake clock.
        ("Tests/VibeHostTests/EndingASessionTests.swift", "await pause(max(0, ended + 6 - MacTime.real.awake()))", "a pause past the host's 5 s mark, to show what must not end doesn't: no wait for an event"),
        ("Tests/VibeHostTests/ShellTidyHostTests.swift", "await pause(max(0, ended + 6 - MacTime.real.awake()))", "a pause past the host's 5 s mark, to show what must not end doesn't: no wait for an event"),
        // Waits that show something does NOT happen within their bound: the bound is the check.
        ("Tests/VibePlatformTests/FolderWatchTests.swift", "#expect(heard.wait(timeout: .now() + 0.3) == .timedOut", "nothing is told for a write inside a file that was there: 0.3 s of silence is the check"),
        ("Tests/VibePlatformTests/FolderWatchTests.swift", "#expect(stopped.wait(timeout: .now() + 0.3) == .timedOut", "stop() doesn't return while its handler runs: 0.3 s of it not returning is the check"),
        ("Tests/VibeCoreTests/HookBoundsTests.swift", "ended.wait(timeout: .now() + .microseconds(500)) == .success", "a 500 µs slice of a loop measuring when the hook read its input: a pace, its end looked at each slice"),
        ("Tests/VibeCoreTests/HomeTripwire.swift", "_ = DispatchSemaphore(value: 0).wait(timeout: .now() + 30)", "TripwireDemo, run by hand alone: waits for the tripwire to stop the process, which is the demonstration"),
        // Bounds that are a run's own budget, not a wait's.
        ("Tests/VibeNodeTests/ScratchRunTests.swift", "while !merged, stopped == nil, MacTime.real.awake() < deadline {", "a real lead's run (opt-in, by hand), bounded by its 55 minutes since it began: the run's budget, not a wait for one event"),
        ("Tests/VibePlatformTests/ClockTests.swift", "while Platform.Clock.awakeSeconds() <= first, readings < 50_000_000 { readings += 1 }", "the clock's own test: that it moves on, read until it does"),
        // Stand-ins' own paces: no test waits on them, each ends with its stand-in.
        ("Tests/VibePlatformTests/SandboxShimTests.swift", "{ _ in sleep(600); return nil }", "a thread parked so the process has one more: never waited on"),
        ("Tests/VibeHostTests/DroppedHostTests.swift", "guard fd >= 0 else { usleep(5_000); continue }", "a stand-in host's accept loop on a non-blocking socket, until its test is done"),
        ("Tests/VibeHostTests/HostServerTests.swift", "if fd < 0 { usleep(5_000) }", "a stand-in host's accept loop on a non-blocking socket, until its test is done"),
        ("Tests/VibeHostTests/StyledScreenTests.swift", "usleep(5_000)", "a stand-in host's accept loop on a non-blocking socket, until its test is done"),
        ("Tests/VibeHostTests/HandoverLinuxTests.swift", "usleep(500)", "a sampler's pace while the handover runs: what it samples is the check, it waits on nothing"),
        ("Tests/VibeHostTests/ServerChildHelper.swift", "while getppid() == parent { usleep(20_000) }", "the helper child's own pace until it's orphaned (a separate process the host started)"),
        ("Tests/VibeHostTests/ServerChildHelper.swift", "usleep(20_000)", "the helper child's own pace reading the actions file its test appends to, until the host goes"),
        ("Tests/VibeCoreTests/HomeTripwire.swift", "usleep(confirmAfter)", "the home tripwire's second look, a moment after the first saw a change (scripts/test.sh's guard, not a test)"),
        ("Tests/VibeCoreTests/HomeTripwire.swift", "usleep(2_000)", "the home tripwire's pace, for the test process's life (scripts/test.sh's guard, not a test)"),
        ("Tests/VibeCoreTests/MemoryBenchTests.swift", "usleep(5000)", "a stand-in bench run holding until its test releases it, or cancelled"),
    ]

    /// Whether the allowed entry's `pattern` (a path, with `*` for one folder) names `path`.
    static func names(_ pattern: String, _ path: String) -> Bool {
        let parts = pattern.components(separatedBy: "*")
        guard parts.count == 2 else { return pattern == path }
        guard path.hasPrefix(parts[0]), path.hasSuffix(parts[1]), path.count >= parts[0].count + parts[1].count else { return false }
        return !path.dropFirst(parts[0].count).dropLast(parts[1].count).contains("/")
    }

    /// `text` with its comments and string literals blanked (newlines kept, so lines keep their numbers): what they say
    /// names these forms, it doesn't use them. Strings: "…" on a line, """…""" over lines, and raw ones (#"…"#, #"""…"""#).
    static func code(_ text: String) -> String {
        var bytes = Array(text.utf8)
        let quote = UInt8(ascii: "\""), hash = UInt8(ascii: "#"), slash = UInt8(ascii: "/"), star = UInt8(ascii: "*"),
            newline = UInt8(ascii: "\n"), backslash = UInt8(ascii: "\\")
        func blank(_ from: Int, _ to: Int) {
            for at in from..<min(to, bytes.count) where bytes[at] != newline { bytes[at] = UInt8(ascii: " ") }
        }
        func starts(_ at: Int, _ what: [UInt8]) -> Bool {
            at + what.count <= bytes.count && Array(bytes[at..<(at + what.count)]) == what
        }
        var index = 0
        while index < bytes.count {
            let byte = bytes[index], next = index + 1 < bytes.count ? bytes[index + 1] : 0
            if byte == slash, next == slash {
                let end = bytes[index...].firstIndex(of: newline) ?? bytes.count
                blank(index, end)
                index = end
            } else if byte == slash, next == star {
                var end = index + 2
                while end + 1 < bytes.count, !(bytes[end] == star && bytes[end + 1] == slash) { end += 1 }
                blank(index, end + 2)
                index = end + 2
            } else if byte == quote || (byte == hash && (next == quote || next == hash)) {
                var hashes = 0
                while index + hashes < bytes.count, bytes[index + hashes] == hash { hashes += 1 }
                let open = index + hashes
                guard open < bytes.count, bytes[open] == quote else { index += max(hashes, 1); continue }
                let tail = [UInt8](repeating: hash, count: hashes)
                if starts(open, [quote, quote, quote]) {
                    var end = open + 3
                    while end < bytes.count, !starts(end, [quote, quote, quote] + tail) {
                        end += hashes == 0 && bytes[end] == backslash ? 2 : 1
                    }
                    blank(index, end + 3 + hashes)
                    index = end + 3 + hashes
                } else {
                    var end = open + 1
                    while end < bytes.count, bytes[end] != newline, !starts(end, [quote] + tail) {
                        end += hashes == 0 && bytes[end] == backslash ? 2 : 1
                    }
                    blank(index, end + 1 + hashes)
                    index = end + 1 + hashes
                }
            } else {
                index += 1
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Each refused use in `text`: its line, what it is, and the line as written.
    static func findings(in text: String) -> [(line: Int, what: String, text: String)] {
        let original = text.split(separator: "\n", omittingEmptySubsequences: false)
        var found: [(Int, String, String)] = []
        for (number, line) in code(text).split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let line = String(line)
            // An assertion's line is a check, spared some forms; unless it waits (`eventually`, `until`, `polled`): then
            // its condition is a wait like any other (172e418b: UserSealTests' `#require(await eventually { Date()… > … })`).
            let assertion = (line.contains("#expect(") || line.contains("#require("))
                && line.range(of: #"\b(eventually|until|polled)\b"#, options: .regularExpression) == nil
            for rule in refused where !(rule.sparesAssertions && assertion) && line.range(of: rule.pattern, options: .regularExpression) != nil {
                found.append((number + 1, rule.what, String(original[number])))
                break
            }
        }
        return found
    }

    /// The folders a rule doesn't read yet, by the rule: the Mac app's tests, whose semaphore waits are a follow-up.
    static let pending: [String: [String]] = ["a wait on a deadline": ["Tests/VibeSwitcherTests/"],
                                              "a deadline on a clock compared": ["Tests/VibeSwitcherTests/"]]

    /// Each refused use in the Swift files under `tree`/Tests that `allowed` doesn't list, as "PATH:LINE: WHAT", and the
    /// indices of the allowed entries met.
    static func scan(_ tree: URL = repo) throws -> (found: [String], used: Set<Int>) {
        let tests = tree.appendingPathComponent("Tests")
        let files = (FileManager.default.subpaths(atPath: tests.path) ?? []).filter { $0.hasSuffix(".swift") }.sorted()
        var found: [String] = []
        var used = Set<Int>()
        for file in files {
            let path = "Tests/" + file
            for finding in findings(in: try String(contentsOf: tests.appendingPathComponent(file), encoding: .utf8)) {
                if let index = allowed.firstIndex(where: { names($0.path, path) && finding.text.contains($0.text) }) {
                    used.insert(index)
                } else if pending[finding.what, default: []].contains(where: path.hasPrefix) {
                    continue
                } else {
                    found.append("\(path):\(finding.line): \(finding.what)")
                }
            }
        }
        return (found, used)
    }

    @Test func noTestWaitsOnTheWallClockOrASleep() throws {
        let (found, used) = try Self.scan()
        #expect(found.isEmpty, """
            a wait on the wall clock or a sleep in a test: wait on the event with eventually/until/exited, or bound a \
            hand-made loop with a Patience (patience.lasts(), patience.ready(fd), patience.wait(on:)); a stall that is \
            the test's subject goes in WallClockWaitLintTests.allowed with its reason:
            \(found.joined(separator: "\n"))
            """)
        let stale = Self.allowed.indices.filter { !used.contains($0) }.map { "\(Self.allowed[$0].path): \(Self.allowed[$0].text)" }
        #expect(stale.isEmpty, "allowed, and no such line any more: \(stale)")
        #expect(Self.allowed.allSatisfy { !$0.reason.isEmpty })
    }

    /// The rule on a fixture: each refused form found on its line; a hang guard on the awake clock, a `Patience`, a
    /// stamp checked in an assertion, a past date, a fake clock's `sleep`, a comment and a string aren't.
    @Test func theRuleFindsEachForm() {
        let fixture = #"""
            let deadline = Date().addingTimeInterval(30); while Date() < deadline { poll() }
            guard deadline > Date.now else { return nil }
            let left = deadline.timeIntervalSinceNow
            let until = Date(timeIntervalSinceNow: 30)
            while !done, condition.wait(until: deadline) {}
            let killed = min(MacTime.real.awake() + 10, deadline)
            Thread.sleep(forTimeInterval: 0.5)
            usleep(20_000)
            if fd < 0 { sleep(1) }
            let left = deadline - MacTime.real.awake()
            #expect(done.wait(timeout: .now() + 5) == .success)
            var patience = Patience(30); while patience.lasts() { poll() }
            let guardEnd = MacTime.real.awake() + 30
            while MacTime.real.awake() < guardEnd { poll() }
            #expect(record.at <= Date() && boot.timeIntervalSinceNow < 60)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: path)
            func sleep(_ seconds: TimeInterval) { wall += seconds }
            let end = min(at + 4, bytes.count)
            // Thread.sleep(forTimeInterval: 1) in a comment
            log("Date() < deadline, usleep(5) in a string")
            let script = "sleep 60"
            try #require(await eventually { Date().timeIntervalSince1970 > started + 30 })
            #expect(at <= Date().timeIntervalSince1970)
            """#
        #expect(Self.findings(in: fixture).map(\.line) == [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 14, 22])
    }

    /// Strings over lines and raw strings are blanked, and what follows them is still read.
    @Test func multiLineAndRawStringsAreNotCode() {
        let fixture = "let c = \"\"\"\n    usleep(1)\n    \"\"\"\nlet r = #\"Date() < x\"#\nusleep(2)\nlet m = #\"\"\"\n    sleep(3)\n    \"\"\"#\nThread.sleep(forTimeInterval: 1)\n"
        #expect(Self.findings(in: fixture).map(\.line) == [5, 9])
    }

    /// An allowed path's `*` stands for one folder, no more.
    @Test func anAllowedWildcardNamesOneFolder() {
        #expect(Self.names("Tests/*/TestSupport.swift", "Tests/VibeNodeTests/TestSupport.swift"))
        #expect(!Self.names("Tests/*/TestSupport.swift", "Tests/VibeNodeTests/Sub/TestSupport.swift"))
        #expect(!Self.names("Tests/*/TestSupport.swift", "Tests/VibeNodeTests/OtherSupport.swift"))
        #expect(Self.names("Tests/VibeNodeTests/A.swift", "Tests/VibeNodeTests/A.swift"))
    }

    /// A wait planted in a sample tree's Tests is found by the same scan, with its file and line; the allowed entries
    /// don't hide it.
    @Test func aPlantedWallClockWaitIsFound() throws {
        let tree = scratch.url("wall-clock-wait")
        let planted = tree.appendingPathComponent("Tests/VibeNodeTests/Planted.swift")
        try FileManager.default.createDirectory(at: planted.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
            import Foundation
            func readHead() -> Bool {
                let deadline = Date().addingTimeInterval(30)
                while Date() < deadline { if ready() { return true } }
                Thread.sleep(forTimeInterval: 1)
                _ = done.wait(timeout: .now() + 60)
                return false
            }
            """.write(to: planted, atomically: true, encoding: .utf8)
        #expect(try Self.scan(tree).found == ["Tests/VibeNodeTests/Planted.swift:4: the wall clock compared",
                                              "Tests/VibeNodeTests/Planted.swift:5: a sleep",
                                              "Tests/VibeNodeTests/Planted.swift:6: a wait on a deadline"])
        // The Mac app's tests are pending for that rule alone.
        let app = tree.appendingPathComponent("Tests/VibeSwitcherTests/Planted.swift")
        try FileManager.default.createDirectory(at: app.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "func f() {\n    _ = done.wait(timeout: .now() + 60)\n    usleep(5)\n}\n".write(to: app, atomically: true, encoding: .utf8)
        #expect(try Self.scan(tree).found.filter { $0.contains("VibeSwitcherTests") } == ["Tests/VibeSwitcherTests/Planted.swift:3: a sleep"])
    }
}
