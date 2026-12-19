import Foundation
import Testing

/// scripts/ci/shard.sh's split of a core job, read with Swift's own regular expressions, which swift test reads --skip
/// with: every suite, a new one and a free function too, runs in exactly one shard, whatever scripts/ci/suite-times.txt
/// holds, on both runners.
struct CIShardLintTests {
    static let repo = CITestMapLintTests.repo
    let scratch = Scratch()

    /// shard.sh's answer, with TIMES set to `times` (a file's text) when given.
    func shard(_ arguments: [String], times: String? = nil) throws -> String {
        var environment: [String: String] = [:]
        if let times {
            let file = scratch.url("times-\(UUID().uuidString.prefix(8)).txt")
            try times.write(to: file, atomically: true, encoding: .utf8)
            environment["TIMES"] = file.path
        }
        let script = Self.repo.appendingPathComponent("scripts/ci/shard.sh").path
        return try DependencyLockLintTests.run("/bin/bash", [script] + arguments, environment: environment).trimmingCharacters(in: .newlines)
    }

    /// The ids of a test in every suite the core targets declare, as swift test names them (Target.Suite/test()).
    static func suiteIDs() throws -> [String] {
        let files = try CITestMapLintTests.testFiles().filter { $0.target == "VibeCoreTests" || $0.target == "VibeNodeTests" }
        return Set(files.flatMap { file in CITestMapLintTests.suites(in: file.code).map { "\(file.target).\($0)/aTest()" } }).sorted()
    }

    /// The ids no shard runs, and those more than one does, with these shards' skips.
    func misplaced(_ ids: [String], skips: [String]) throws -> (none: [String], several: [String]) {
        let patterns = try skips.map { try Regex($0) }
        var none: [String] = [], several: [String] = []
        for id in ids {
            let running = patterns.filter { id.firstMatch(of: $0) == nil }.count
            if running == 0 { none.append(id) } else if running > 1 { several.append(id) }
        }
        return (none, several)
    }

    /// The shards (numbered from 1) whose skip lets `id` run.
    func runs(_ id: String, in skips: [String]) throws -> [Int] {
        try runs(id, in: skips.map { try Regex($0) })
    }

    func runs(_ id: String, in patterns: [Regex<AnyRegexOutput>]) -> [Int] {
        patterns.enumerated().filter { id.firstMatch(of: $0.element) == nil }.map { $0.offset + 1 }
    }

    @Test func everySuiteRunsInExactlyOneShard() throws {
        let extra = ["VibeCoreTests.ASuiteNoListNamesTests/aTest()", "VibeNodeTests.aFreeFunction()", "VibeCoreTests.OuterTests/Inner/aTest()"]
        let ids = try Self.suiteIDs() + extra
        #expect(ids.count > 300, "the sources' suites weren't found: \(ids.count)")
        for os in ["linux", "macos"] {
            for n in [1, 2, 4, 5] {
                let skips = try (1...n).map { try shard(["skip", os, "\($0)", "\(n)"]) }
                let (none, several) = try misplaced(ids, skips: skips)
                #expect(none.isEmpty && several.isEmpty, "\(os), \(n) shards: in none \(none.prefix(5)), in several \(several.prefix(5))")
                // What no list names runs in shard 1.
                #expect(try runs("VibeCoreTests.ASuiteNoListNamesTests/aTest()", in: skips) == [1])
            }
        }
    }

    /// The shard that runs a suite's tests doesn't skip the suite itself: swift test matches --skip against a suite
    /// declared with @Suite by its own id too (Target.Suite, no `/`), and a skipped suite takes its tests with it. On
    /// 2026-11-30 a pattern ending in `/` skipped MergeRunMacSleepTests whole in the shard that listed it, and so in
    /// every shard (a run of shard 2 had none of its tests). Nor a nested suite's id (Target.Outer/Inner).
    @Test func aSuitesOwnShardDoesntSkipTheSuite() throws {
        let tests = try Self.suiteIDs()
        for os in ["linux", "macos"] {
            for n in [2, 4] {
                let skips = try (1...n).map { try Regex(try shard(["skip", os, "\($0)", "\(n)"])) }
                var wrong: [String] = []
                for test in tests {
                    let suite = String(test.dropLast("/aTest()".count))
                    for k in runs(test, in: skips) {
                        for id in [suite, suite + "/Inner"] where id.firstMatch(of: skips[k - 1]) != nil {
                            wrong.append("shard \(k) skips \(id)")
                        }
                    }
                }
                #expect(wrong.isEmpty, "\(os), \(n) shards: \(wrong.prefix(5))")
            }
        }
    }

    /// A suite named by one list doesn't take a suite whose name starts with it (RestartTests, RestartResumeTests).
    @Test func aSuiteIsNamedWholeNotByItsStart() throws {
        let times = "VibeNodeTests.RestartTests  100  100\nVibeNodeTests.Other  90  90\nVibeCoreTests.Third  80  80\n"
        let skips = try (1...3).map { try shard(["skip", "linux", "\($0)", "3"], times: times) }
        #expect(try shard(["list", "linux", "1", "3"], times: times) == "VibeNodeTests.RestartTests")
        #expect(try runs("VibeNodeTests.RestartTests/aTest()", in: skips) == [1])
        #expect(try runs("VibeNodeTests.Other/aTest()", in: skips) == [2])
        #expect(try runs("VibeNodeTests.OtherTests/aTest()", in: skips) == [1], "a longer name is another suite, no list's: shard 1")
        #expect(try runs("VibeCoreTests.Third/Nested/aTest(x:)", in: skips) == [3])
    }

    /// A file it can't read, or with nothing for the runner, still splits completely: shard 1 runs everything.
    @Test func aTimesFileItCantUseLeavesEverythingToShardOne() throws {
        let ids = try Self.suiteIDs()
        for times in ["", "# nothing\n", "garbage line\nVibeCoreTests.X ten 3\n", "VibeCoreTests.X  -  -\n"] {
            let skips = try (1...4).map { try shard(["skip", "linux", "\($0)", "4"], times: times) }
            let (none, several) = try misplaced(ids, skips: skips)
            #expect(none.isEmpty && several.isEmpty, "\(times.debugDescription): \(none.prefix(3)) \(several.prefix(3))")
            #expect(try runs(ids[0], in: skips) == [1], "\(times.debugDescription)")
            // Nothing to leave to the others: shard 1's skip matches no id, theirs every id.
            #expect(skips == ["^$", "^", "^", "^"], "\(times.debugDescription): \(skips)")
        }
    }

    /// The same file, the same split: each shard of a run computes it alone.
    @Test func theSplitIsTheSameEachTime() throws {
        for os in ["linux", "macos"] {
            let first = try (1...4).map { try shard(["list", os, "\($0)", "4"]) }
            let again = try (1...4).map { try shard(["list", os, "\($0)", "4"]) }
            #expect(first == again)
            #expect(first.allSatisfy { !$0.isEmpty }, "\(os): a shard with no suite of its own")
        }
    }

    /// The checked-in times: every line read (a suite, then seconds or - for each runner), and a split of 4 within a
    /// third of even on each runner.
    @Test func theTimesFileIsReadAndBalances() throws {
        let text = try String(contentsOf: Self.repo.appendingPathComponent("scripts/ci/suite-times.txt"), encoding: .utf8)
        let lines = text.split(separator: "\n").filter { !$0.hasPrefix("#") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let bad = lines.filter { $0.range(of: #"^[A-Za-z_][A-Za-z0-9_]*\.[A-Za-z_][A-Za-z0-9_]*\s+([0-9]+(\.[0-9]+)?|-)\s+([0-9]+(\.[0-9]+)?|-)$"#, options: .regularExpression) == nil }
        #expect(bad.isEmpty, "lines shard.sh can't read: \(bad.prefix(5))")
        #expect(lines.count > 100)
        for os in ["linux", "macos"] {
            let shown = try shard(["show", os, "4"])
            let seconds = shown.split(separator: "\n").compactMap { line -> Double? in
                guard let range = line.range(of: #"[0-9]+\.[0-9] s"#, options: .regularExpression) else { return nil }
                return Double(line[range].dropLast(2))
            }
            #expect(seconds.count == 4, "\(shown)")
            if let most = seconds.max(), let least = seconds.min(), most > 0 {
                #expect(least / most > 0.67, "\(os): \(shown)")
            }
        }
    }
}
