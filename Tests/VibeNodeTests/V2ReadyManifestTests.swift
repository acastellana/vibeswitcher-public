import Foundation
import Testing
import VibeCore

/// `scripts/e2e/v2-ready.sh`'s manifest (`scripts/e2e/v2-ready.tsv`, one row per line of the bar) and its reader
/// (`scripts/e2e/v2-ready.cjs`): every filter a works or untested line names matches a test the sources hold, as
/// `PerfRunTests` holds `perf_tests` to the tagged benches, so the acceptance run can't pass a line on a test that was
/// renamed away; a not built line names no test that exists (the manifest would lag the code); and a run's results fold
/// into the lines as section 5 of the readiness report designs them. Nothing is built or run but node on the reader.
@Suite(.enabled(if: PageCheckBrowser.hasNode, "needs node on PATH, as scripts/test.sh does"))
struct V2ReadyManifestTests {
    let scratch = Scratch()
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let reader = repo.appendingPathComponent("scripts/e2e/v2-ready.cjs").path
    static let manifest = repo.appendingPathComponent("scripts/e2e/v2-ready.tsv")

    /// The reader run with `arguments`: its status and what it printed.
    func reader(_ arguments: [String], only: String? = nil) throws -> (status: Int32, output: String) {
        let said = scratch.url("v2-ready.out")
        _ = FileManager.default.createFile(atPath: said.path, contents: nil)
        var environment = ["PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"]
        environment["V2_READY_ONLY"] = only
        let status = try runToEnd("/usr/bin/env", ["node", Self.reader] + arguments,
                                  environment: environment,
                                  output: .path(said.path, flags: O_WRONLY | O_TRUNC), limit: 120)
        return (status, (try? String(contentsOf: said, encoding: .utf8)) ?? "")
    }

    /// The real manifest with `line`'s row changed by `change`, written to a scratch file.
    func changedManifest(_ id: String, _ change: (String) -> String) throws -> URL {
        let text = try String(contentsOf: Self.manifest, encoding: .utf8)
        var found = false
        let changed = text.components(separatedBy: "\n").map { row -> String in
            guard row.hasPrefix(id + "\t") else { return row }
            found = true
            return change(row)
        }
        try #require(found, "no row \(id) in the manifest")
        let file = scratch.url("v2-ready.tsv")
        try Data(changed.joined(separator: "\n").utf8).write(to: file)
        return file
    }

    /// `--only` with an id no line has is refused (exit 64, naming it), never an empty bar that passes (the blind check's
    /// finding: `--only B99` ran the web tests alone and printed a bar of no lines, exit 0).
    @Test func anOnlyIdNoLineHasIsRefused() throws {
        for command in [["plan", Self.manifest.path, "linux", Self.repo.path], ["fold", Self.manifest.path, "linux", Self.repo.path, "-", "-", "-"]] {
            let refused = try reader(command, only: "B02,B99")
            #expect(refused.status == 64 && refused.output.contains("--only B99: no line of the manifest has that id"), "\(command[0]): \(refused)")
        }
        let planned = try reader(["plan", Self.manifest.path, "linux", Self.repo.path], only: "B02")
        #expect(planned.status == 0, "an id the manifest has is taken: \(planned)")
    }

    @Test func everyFilterOfTheManifestMatchesATest() throws {
        let checked = try reader(["check", Self.manifest.path, Self.repo.path])
        #expect(checked.status == 0, "\(checked.output)")
        #expect(checked.output.contains("every filter matches a test"), "\(checked.output)")
        // The bar's every line is there, in its order: B01 first, the speed lines last.
        let ids = try String(contentsOf: Self.manifest, encoding: .utf8).components(separatedBy: "\n")
            .filter { !$0.hasPrefix("#") && !$0.isEmpty }.map { String($0.prefix { $0 != "\t" }) }
        #expect(ids.first == "B01" && ids.last == "S08" && ids.count >= 80, "\(ids)")
        for id in ["B25", "B37", "B39", "P04", "S01", "S02", "S03", "S05"] { #expect(ids.contains(id), "\(id) missing") }
    }

    @Test func aFilterThatMatchesNoTestFailsTheCheckNamingIt() throws {
        // A renamed test: B01's acceptance case under a name no test has.
        let renamed = try changedManifest("B01") { $0.replacingOccurrences(of: "NodeAcceptanceTests/a1Status", with: "NodeAcceptanceTests/a1StatusRenamed") }
        let checked = try reader(["check", renamed.path, Self.repo.path])
        #expect(checked.status == 1, "\(checked.output)")
        #expect(checked.output.contains("B01") && checked.output.contains("NodeAcceptanceTests/a1StatusRenamed matches no test"), "\(checked.output)")
        // One alternative of a group missing is enough: B04's (a4New|a18Presets|a31Codex) with a typo in one.
        let typo = try changedManifest("B04") { $0.replacingOccurrences(of: "a18Presets", with: "a18Preset") }
        let typoChecked = try reader(["check", typo.path, Self.repo.path])
        #expect(typoChecked.status == 1 && typoChecked.output.contains("NodeAcceptanceTests/a18Preset matches no test"), "\(typoChecked.output)")
        // A suite's name that is only a prefix of another's matches nothing: `Send` is no suite.
        let prefix = try changedManifest("B10") { $0.replacingOccurrences(of: "SendTests/theCommandLineTypesIntoASession", with: "Send") }
        let prefixChecked = try reader(["check", prefix.path, Self.repo.path])
        #expect(prefixChecked.status == 1 && prefixChecked.output.contains("Send matches no test"), "\(prefixChecked.output)")
        // A web file that isn't there.
        let web = try changedManifest("B02") { $0.replacingOccurrences(of: "keys.test.mjs", with: "keyz.test.mjs") }
        let webChecked = try reader(["check", web.path, Self.repo.path])
        #expect(webChecked.status == 1 && webChecked.output.contains("no web test WebApp/tests/keyz.test.mjs"), "\(webChecked.output)")
    }

    @Test func aNotBuiltLineNamingATestThatExistsFailsTheCheck() throws {
        // P04 (masking on the tailnet page) marked not built, but naming a test that exists: the manifest lags.
        let lagging = try changedManifest("P04") { row in
            var cells = row.components(separatedBy: "\t")
            cells[3] = "ChatCredentialsTests"
            return cells.joined(separator: "\t")
        }
        let checked = try reader(["check", lagging.path, Self.repo.path])
        #expect(checked.status == 1 && checked.output.contains("P04") && checked.output.contains("the manifest lags"), "\(checked.output)")
    }

    /// A run's event stream as Swift Testing writes it (version 0): each test's record, then its events.
    func events(_ outcomes: [(id: String, outcome: String)]) -> String {
        var lines: [String] = []
        func line(_ object: [String: Any]) {
            lines.append(String(decoding: try! JSONSerialization.data(withJSONObject: object.merging(["version": 0]) { $1 }), as: UTF8.self))
        }
        for (id, outcome) in outcomes {
            let full = "\(id)()/Some.swift:1:1"
            line(["kind": "test", "payload": ["id": full, "kind": "function"]])
            if outcome == "skipped" {
                line(["kind": "event", "payload": ["kind": "testSkipped", "testID": full]])
                continue
            }
            line(["kind": "event", "payload": ["kind": "testStarted", "testID": full]])
            if outcome == "failed" {
                line(["kind": "event", "payload": ["kind": "issueRecorded", "testID": full, "issue": ["isKnown": false]]])
            }
            line(["kind": "event", "payload": ["kind": "testEnded", "testID": full]])
        }
        return lines.joined(separator: "\n") + "\n"
    }

    @Test func aRunsResultsFoldIntoOneLinePerBarLine() throws {
        let manifest = scratch.url("fold.tsv")
        try Data("""
        # a scratch manifest
        B01\tsessions\tworks\tNodeAcceptanceTests/a1Status\twalk\tkeys.test.mjs\t-
        B02\tsend\tworks\tSendTests/theCommandLineTypesIntoASession\t-\t-\t-
        B03\ta board of hundreds\tnot built\tBoardTests/aHugeBoardIsBounded\t-\t-\tgap B6
        B04\tanswer from the page\tworks\t-\t-\tsessionacts.test.mjs\t-
        B05\tthe phone acts\tdropped\t-\t-\t-\t2026-11-27 21:44:14 Q2
        B06\ta Mac line\tworks\t-\tBesideAppTests\t-\t-
        B07\tskipped here\tworks\tTellTests\t-\t-\t-
        B99\ta line no walk test names\tworks\t-\twalk\t-\t-
        S01\tfirst load\tworks\t-\t-\t-\tbudget 500 ms

        """.utf8).write(to: manifest)
        let stream = scratch.url("events.jsonl")
        try Data(events([("VibeNodeTests.NodeAcceptanceTests/a1Status", "passed"),
                         ("VibeNodeTests.MacAcceptanceWalkTests/b01Status", "passed"),
                         ("VibeNodeTests.SendTests/theCommandLineTypesIntoASession", "failed"),
                         ("VibeNodeTests.BoardTests/aHugeBoardIsBounded", "passed"),
                         ("VibeNodeTests.TellTests/aTellReachesTheRunningLeadOnceAsTheUsersAndIsRecorded", "skipped")]).utf8).write(to: stream)
        // The web tests as scripts/test.sh says them: Tests/Web's count, then WebApp/tests', one file failed.
        let webFiles = try FileManager.default.contentsOfDirectory(atPath: Self.repo.appendingPathComponent("WebApp/tests").path)
            .filter { $0.hasSuffix(".test.mjs") }.count
        let console = scratch.url("console.log")
        try Data("""
        web tests: 3 of 3 passed
        WEB TEST FAILED: WebApp/tests/sessionacts.test.mjs (exit 1)
        web tests: \(webFiles - 1) of \(webFiles) passed; failed: WebApp/tests/sessionacts.test.mjs

        """.utf8).write(to: console)
        let bench = scratch.url("verdicts.tsv")
        try Data("first-load\tnode\t210\t320\t500\tpass\tabc12345\n".utf8).write(to: bench)

        let linux = try reader(["fold", manifest.path, "linux", Self.repo.path, stream.path, console.path, bench.path, "abc12345"])
        let lines = linux.output.components(separatedBy: "\n")
        func line(_ id: String) -> String { lines.first { $0.hasPrefix(id + " ") } ?? "no line \(id):\n\(linux.output)" }
        #expect(line("B01").contains(" pass ") && line("B01").contains("2 passed"), "\(line("B01"))")
        #expect(line("B02").contains(" fail ") && line("B02").contains("SendTests/theCommandLineTypesIntoASession"), "\(line("B02"))")
        // A not built line whose tests now pass fails the run: the manifest can't lag the code.
        #expect(line("B03").contains("pass (manifest says not built)"), "\(line("B03"))")
        #expect(line("B04").contains(" fail ") && line("B04").contains("sessionacts.test.mjs"), "\(line("B04"))")
        #expect(line("B05").contains(" dropped ") && line("B05").contains("21:44:14"), "\(line("B05"))")
        #expect(line("B06").contains(" skip "), "\(line("B06"))")
        // Skipped is not passed: a line whose only test skipped here fails, naming it.
        #expect(line("B07").contains(" fail ") && line("B07").contains("skipped here"), "\(line("B07"))")
        #expect(line("S01").contains(" pass ") && line("S01").contains("p95 320 / 500"), "\(line("S01"))")
        #expect(linux.status == 1, "\(linux.output)")
        #expect(lines.contains { $0.hasPrefix("bar (linux): 2 pass · 4 fail · 1 dropped · 2 skip") }, "\(linux.output)")

        // On the Mac a line the walk must cover takes its walk test's result (B01's, with its web file), and is not built
        // while MacAcceptanceWalkTests has no test of it (B99, a line the bar never has); a --mock bench
        // verdict is the page's alone, never the line's pass.
        try Data("first-load\tmock\t40\t60\t500\tpass\tabc12345\n".utf8).write(to: bench)
        let mac = try reader(["fold", manifest.path, "mac", Self.repo.path, stream.path, console.path, bench.path, "abc12345"])
        let macLines = mac.output.components(separatedBy: "\n")
        let b01 = macLines.first { $0.hasPrefix("B01 ") } ?? mac.output
        #expect(b01.contains(" pass ") && b01.contains("2 passed"), "\(b01)")
        let b99 = macLines.first { $0.hasPrefix("B99 ") } ?? mac.output
        #expect(b99.contains(" not built ") && b99.contains("MacAcceptanceWalkTests/b99"), "\(b99)")
        let s01 = macLines.first { $0.hasPrefix("S01 ") } ?? mac.output
        #expect(s01.contains(" untested ") && s01.contains("page-only"), "\(s01)")
        #expect(mac.status == 1, "\(mac.output)")
    }
}
