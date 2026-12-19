import Foundation
import Testing
@testable import VibeCore

/// The held-merges report and status name the hold merge itself refuses on (`LeadToolset.mergeHold`): on 2026-12-03
/// at 23:35 the watch said "Cause: nothing VibeSwitcher sees … merge one by hand to see why" 12 min after merge had
/// refused with "~/.claude/skills changed while the team's sessions ran … held until the user accepts the change in
/// VibeSwitcher". Every home here is the fixture vault's scratch one (`book.configHome`).
@Suite(.serialized)
struct LeadMergeHoldTests: LeadTeamFixture {
    let temp = Scratch()
    let vault: LeadVault
    init() { vault = Self.newVault(in: temp) }

    var home: String { book.configHome }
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

    func write(_ text: String, _ path: String) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    /// A lead with nothing else holding merges: no slot held, load low, AC power.
    func quietLead(_ root: String, _ runtime: FakeRuntime) throws -> LeadToolset {
        let lead = try lead(root, runtime)
        lead.testLock = nil
        lead.mergeStats = { nil }
        lead.recordLints = { .all }
        lead.power = { nil }
        return lead
    }

    /// A worker runs and its shell changes two skills in the scratch home: the seal is broken from the next look on.
    func breakTheSkillsSeal(_ lead: LeadToolset) throws {
        try write("before\n", home + "/.claude/skills/x/SKILL.md")
        let added = lead.call("add_task", ["title": "First", "goal": "b.txt exists", "acceptance": ["test -f b.txt"], "boundaries": ["only b.txt"]])
        #expect(!added.isError, "\(added.text)")
        let slug = try #require(lead.store.load().tasks.last?.slug)
        let started = lead.call("start_worker", ["task": slug])
        #expect(!started.isError, "\(started.text)")
        try write("after\n", home + "/.claude/skills/x/SKILL.md")
        try write("new\n", home + "/.claude/skills/y/run.sh")
    }

    /// The symptom: the skills seal broken, a task ready to merge for 81 min. The report named "nothing VibeSwitcher
    /// sees"; it names the skills change, that the user accepts it in VibeSwitcher and that the lead can't, in the
    /// words merge refuses with.
    @Test func aBrokenSkillsSealIsTheReportsCause() throws {
        let root = try repo()
        let lead = try quietLead(root, FakeRuntime())
        try breakTheSkillsSeal(lead)
        var clock = Self.t0
        lead.pipelineClock = { clock }
        try lead.store.update { board in board.tasks.append(LeadPipelineTests.ready("the-app-s-main-2", at: Self.t0)) }

        clock = Self.t0.addingTimeInterval(81 * 60)
        let look = lead.watchPipeline()
        let text = look.text ?? ""
        #expect(look.tell, "\(text)")
        #expect(!text.contains("nothing VibeSwitcher sees") && !text.contains("merge one by hand"), "\(text)")
        #expect(text.hasPrefix("Merges are held: the-app-s-main-2 has been ready to merge for 81 min with no merge landing. Cause: the agents' config changed."), "\(text)")
        #expect(text.contains("~/.claude/skills changed while the team's sessions ran"), "\(text)")
        #expect(text.contains("held until the user accepts the change in VibeSwitcher") && text.contains("you can't"), "\(text)")
        // The same words merge refuses with, but for what didn't happen.
        let refused = lead.call("merge", ["task": "the-app-s-main-2"])
        #expect(refused.isError)
        let tail = try #require(refused.text.range(of: "~/.claude/skills changed").map { String(refused.text[$0.lowerBound...]) })
        #expect(text.contains(tail), "report: \(text)\nmerge: \(refused.text)")
        let progress = try String(contentsOfFile: lead.store.recordPath("progress.md"), encoding: .utf8)
        #expect(progress.contains("cause: the agents' config changed"), "\(progress)")

        // status says it too, and (the hold standing) which files changed, as the app's notice has them.
        let status = lead.call("status", [:]).text
        #expect(status.contains("Cause: the agents' config changed."), "\(status)")
        #expect(status.contains("Held for the user's Accept: ~/.claude/skills (x/SKILL.md changed, y/run.sh added)"), "\(status)")

        // The user accepts it in the app: nothing holds any more, and neither line says so.
        #expect(try vault.checkConfig(root: root).held.isEmpty)
        let after = lead.call("status", [:]).text
        #expect(!after.contains("Held for the user's Accept") && !after.contains("the agents' config changed"), "\(after)")
        #expect(after.contains("Cause: nothing VibeSwitcher sees."), "\(after)")
    }

    /// status says the hold as soon as a look found it, with no task ready to merge yet: the lead needn't have seen
    /// the refusal.
    @Test func statusSaysTheHoldWhileItStands() throws {
        let root = try repo()
        let lead = try quietLead(root, FakeRuntime())
        #expect(!lead.call("status", [:]).text.contains("Held for the user's Accept"))
        try breakTheSkillsSeal(lead)
        // A gate's look finds it (here the next start's).
        #expect(throws: LeadToolset.Problem.self) { try lead.checkConfig(not: "Not started") }
        let status = lead.call("status", [:]).text
        let line = try #require(status.components(separatedBy: "\n").first { $0.hasPrefix("Held for the user's Accept") })
        #expect(line.contains("~/.claude/skills (x/SKILL.md changed, y/run.sh added)"), "\(line)")
        #expect(line.contains("New workers, verifiers and merges are held until the user accepts the change in VibeSwitcher") && line.contains("you can't"), "\(line)")
        #expect(!status.contains("Merges are held"), "\(status)")
        #expect(try vault.checkConfig(root: root).held.isEmpty)
        #expect(!lead.call("status", [:]).text.contains("Held for the user's Accept"))
    }
}
