import Foundation
import Testing
@testable import VibeCore

/// The roadmap symptoms the user saw on 2026-12-05, red before goals as outcomes: written against the API the base
/// already had, so they compile and fail on it.
struct LeadGoalSymptomsTests: LeadTeamFixture {
    let temp = Scratch()
    let vault: LeadVault
    init() { vault = Self.newVault(in: temp) }

    func repo() throws -> String {
        let url = temp.url("symptoms")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let root = url.resolvingSymlinksInPath().path
        for args in [["init", "-q", "-b", "main"], ["config", "user.email", "t@t"], ["config", "user.name", "T"]] { Git.run(args, in: root) }
        try "one\n".write(toFile: root + "/a.txt", atomically: true, encoding: .utf8)
        Git.run(["add", "a.txt"], in: root)
        Git.run(["commit", "-q", "-m", "first"], in: root)
        return root
    }

    static func task(_ slug: String, _ status: LeadTask.Status) -> LeadTask {
        LeadTask(id: slug, slug: slug, title: slug, contract: LeadContract(goal: "g", acceptance: [], boundaries: [], context: ""), status: status)
    }

    // MARK: The symptoms of 2026-12-05

    /// "One credited result" had been achieved 25 minutes earlier (its task merged) and the roadmap still showed it open:
    /// 'done means' was prose nobody checked. Now the node sees its last open task merge and asks the lead, at its next
    /// step, whether the goal is reached (once for that merge).
    @Test func aGoalWhoseLastTaskMergedIsPutToTheLeadAsReached() throws {
        let root = try repo()
        let lead = try lead(root, FakeRuntime())
        #expect(!lead.call("add_goal", ["title": "One credited result on the site", "done": "A result merged and credited"]).isError)
        #expect(!lead.call("add_task", ["title": "Prove it", "goal": "g", "acceptance": ["a"], "goal_id": "one-credited-result-on"]).isError)
        _ = try BoardStore(root: root).update { board in
            let at = board.taskIndex("prove-it")!
            board.tasks[at].status = .done
            board.tasks[at].merged = LeadMergeRecord(commit: "c", tested: true)
        }
        let told = lead.call("board", [:]).text
        #expect(told.contains("one-credited-result-on") && told.contains("reached"), "the lead is asked whether the goal is reached: \(told)")
    }

    /// A finished task waiting to merge read "past its worst case by 73 min": its worker was done; only the merge waited.
    @Test func aFinishedTaskWaitingToMergeIsNeverPastItsWorstCase() {
        let now = 1_800_000_000.0
        var board = LeadBoard()
        var ready = Self.task("ready", .review)
        ready.add(LeadEstimate(likelyMin: 20, worstMin: 40, at: now - 113 * 60, by: .worker))
        ready.evidence = LeadEvidence(completion: .complete, integrity: .clean, summary: "ok", at: now - 69 * 60)
        board.tasks = [ready]
        let landing = LeadForecast.forecast(board, workers: 3, now: now).tasks["ready"]
        #expect(landing?.basis != .overdue, "\(String(describing: landing))")
        let said = landing.flatMap { LeadForecast.text($0, now: now) } ?? ""
        #expect(!said.contains("worst case"), "\(said)")
    }
}
