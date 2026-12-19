import Foundation
import Testing
@testable import VibeCore

/// The held-merges report's cause comes from the checks merge itself refuses on before its tests
/// (`LeadToolset.checkMergeHolds`), so every kind of such a refusal is worded and none reads as "nothing VibeSwitcher
/// sees" (see LeadMergeHoldTests for the symptom).
@Suite(.serialized)
struct LeadMergeHoldKindsTests: LeadTeamFixture {
    let temp = Scratch()
    let vault: LeadVault
    init() { vault = Self.newVault(in: temp) }

    static let t0 = LeadPipelineTests.t0

    func repo() throws -> String {
        let url = temp.url("lead")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let root = url.resolvingSymlinksInPath().path
        for args in [["init", "-q", "-b", "main"], ["config", "user.email", "t@t"], ["config", "user.name", "T"]] { Git.run(args, in: root) }
        try "one\n".write(toFile: root + "/a.txt", atomically: true, encoding: .utf8)
        Git.run(["add", "a.txt"], in: root)
        Git.run(["commit", "-q", "-m", "first"], in: root)
        try FileManager.default.createDirectory(atPath: root + "/.vibeswitcher", withIntermediateDirectories: true)
        try "---\nmax_workers: 3\n---\n".write(toFile: root + "/.vibeswitcher/workflow.md", atomically: true, encoding: .utf8)
        return root
    }

    /// The other holds merge refuses on before its tests reach the report the same way: the battery limit and
    /// workflow.md's guard rails changed since configure.
    @Test func theBatteryLimitAndChangedSettingsAreNamedByTheSameCheck() throws {
        let root = try repo()
        let lead = try lead(root, FakeRuntime())
        lead.testLock = nil
        lead.mergeStats = { nil }
        lead.recordLints = { .all }
        lead.power = { nil }
        let workflow = lead.workflow
        #expect(lead.mergeHold(workflow, not: "No merge starts") == nil)

        var held = PowerState(onBattery: true, percent: 4)
        held.heldUnder = 10
        lead.power = { held }
        let battery = try #require(lead.mergeHold(workflow, not: "No merge starts"))
        #expect(battery.kind == .battery && battery.said.hasPrefix("No merge starts: the Mac is on battery at 4 %"), "\(battery)")
        lead.power = { nil }

        // A session of the team rewrites workflow.md's test command.
        #expect(!lead.call("configure", ["test_command": "true"]).isError)
        let file = root + "/.vibeswitcher/workflow.md"
        try String(contentsOfFile: file, encoding: .utf8).replacingOccurrences(of: "test_command: true", with: "test_command: evil")
            .write(toFile: file, atomically: true, encoding: .utf8)
        let settings = try #require(lead.mergeHold(lead.workflow, not: "No merge starts"))
        #expect(settings.kind == .settings && settings.said.contains("test_command is now `evil`"), "\(settings)")
        var clock = Self.t0
        lead.pipelineClock = { clock }
        try lead.store.update { board in board.tasks.append(LeadPipelineTests.ready("add-b", at: Self.t0)) }
        clock = Self.t0.addingTimeInterval(25 * 60)
        let text = lead.watchPipeline().text ?? ""
        #expect(text.contains("Cause: workflow.md changed since configure.") && text.contains("set it back with configure"), "\(text)")
        #expect(!text.contains("nothing VibeSwitcher sees"), "\(text)")
    }

    /// Every kind of hold has its own cause and the report says the merge's refusal for it, never "nothing".
    @Test func everyKindOfHoldIsWorded() {
        let board = LeadPipelineTests.board([LeadPipelineTests.ready("add-b", at: Self.t0)])
        var causes: Set<String> = []
        for kind in LeadPipeline.MergeHold.allCases {
            let said = "No merge starts: what merge says of \(kind.rawValue)."
            let look = LeadPipeline.look(board, signals: .init(head: "h", mergeHold: .init(kind: kind, said: said)), base: "main",
                                         now: Self.t0.addingTimeInterval(30 * 60))
            let cause = try? #require(look.cause)
            #expect(cause != .unknown && cause == kind.cause, "\(kind)")
            #expect(look.text?.contains("Cause: \(kind.cause.rawValue). \(said)") == true, "\(String(describing: look.text))")
            causes.insert(kind.cause.rawValue)
        }
        #expect(causes.count == LeadPipeline.MergeHold.allCases.count)
    }

    /// The battery hold, told already, stays quiet (no report, no look armed) though the seal is broken too: a Mac
    /// nearly out of charge isn't woken every 30 min for the second hold. Once AC power returns, the seal is named.
    @Test func theBatteryHoldStaysQuietWithAnotherHoldBesideIt() {
        var board = LeadPipelineTests.board([LeadPipelineTests.ready("add-b", at: Self.t0)])
        board.pipeline = LeadPipeline.Told(at: Self.t0.addingTimeInterval(20 * 60).timeIntervalSince1970, since: Self.t0.timeIntervalSince1970,
                                           cause: LeadPipeline.Cause.battery.rawValue)
        var signals = LeadPipeline.Signals(head: "h", mergeHold: .init(kind: .seal, said: "No merge starts: ~/.claude/skills changed."))
        signals.batteryHold = (4, 10)
        let both = LeadPipeline.look(board, signals: signals, base: "main", now: Self.t0.addingTimeInterval(90 * 60))
        #expect(both.cause == .battery && !both.tell && both.next == nil && !both.holdEnded)
        signals.batteryHold = nil
        let after = LeadPipeline.look(board, signals: signals, base: "main", now: Self.t0.addingTimeInterval(95 * 60))
        #expect(after.cause == .seal && after.holdEnded && after.text?.contains("~/.claude/skills changed") == true)
    }

    /// One source: every check merge refuses on before its tests (a `try …(… not: "Not merged…")` in merge's code)
    /// is one the report runs (`LeadToolset.mergeHoldChecks`), or is listed here with why it needs no wording of its
    /// own. A new refusal added to merge fails this until the report words it.
    @Test func everyRefusalMergeMakesBeforeItsTestsIsOneTheReportChecks() throws {
        // Only fail when the session host doesn't answer, which the report's look at the config (merge's first check
        // too) says first, as "the agents' config couldn't be checked".
        let hostOnly: Set<String> = ["fetchedTip", "markBranchRun"]
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/VibeCore")
        let pattern = try NSRegularExpression(pattern: #"try (\w+)\([^\n()]*not: "Not merged"#)
        var called: Set<String> = []
        for file in ["LeadToolset.swift", "LeadMergeBatch.swift"] {
            let text = try String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8)
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                called.insert(String(text[try #require(Range(match.range(at: 1), in: text))]))
            }
        }
        #expect(called.isSuperset(of: ["checkConfig", "checkBattery", "checkSettings"]), "\(called.sorted())")
        let unworded = called.subtracting(LeadToolset.mergeHoldChecks).subtracting(hostOnly)
        #expect(unworded.isEmpty, "merge refuses on \(unworded.sorted()) before its tests, which the held-merges report doesn't check: add it to LeadToolset.checkMergeHolds (and a LeadPipeline.MergeHold kind)")
        // And each check the report runs marks its refusals with a kind: an unmarked one would read as no hold.
        let toolset = try String(contentsOf: sources.appendingPathComponent("LeadToolset.swift"), encoding: .utf8)
        for check in LeadToolset.mergeHoldChecks {
            let body = try #require(toolset.range(of: "    func \(check)(").map { toolset[$0.lowerBound...] })
            let end = try #require(body.range(of: "\n    }\n"))
            let throwing = body[..<end.lowerBound].components(separatedBy: "\n").filter { $0.contains("throw Problem(") }
            #expect(!throwing.isEmpty && throwing.allSatisfy { $0.contains("hold: .") }, "\(check): \(throwing)")
        }
    }
}
