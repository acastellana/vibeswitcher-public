import Foundation
import Testing
@testable import VibeCore

/// Goals as outcomes the lead owns (2026-12-05, the user's "how could we improve the roadmap to make it more dynamic?"):
/// the symptoms they saw that day, red before this change, then the lead's goal tools (add, revise, reorder, split,
/// measure, reach with evidence, hold, drop) and each goal's history.
struct LeadGoalOutcomesTests: LeadTeamFixture {
    let temp = Scratch()
    let vault: LeadVault
    init() { vault = Self.newVault(in: temp) }

    func repo() throws -> String {
        let url = temp.url("outcomes")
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
}

extension LeadGoalOutcomesTests {
    // MARK: The lead's goal tools and their history

    @Test func theLeadAddsRevisesReordersMeasuresReachesHoldsAndDropsGoalsEachKeptInItsHistory() throws {
        let root = try repo()
        let lead = try lead(root, FakeRuntime())
        let goals = { GoalStore(root: root).load() }
        #expect(!lead.call("add_goal", ["title": "One credited result on the site", "done": "A result merged and credited", "next": "Proving the first result"]).isError)
        let next = lead.call("add_goal", ["title": "Three credited results", "done": "Three results credited", "state": "next"])
        #expect(!next.isError && next.text.contains("next"), "\(next.text)")
        #expect(!lead.call("add_goal", ["title": "Pay out on a second network", "done": "A payout lands"]).isError)
        #expect(goals().goals.map(\.state) == [.active, .planned, .active])
        #expect(goals().goal("one-credited-result-on")?.next == "Proving the first result")
        #expect(goals().goal("three-credited-results")?.history?.first?.kind == .added)

        // Revised: its outcome, done and next line, each kept.
        #expect(!lead.call("update_goal", ["goal": "one-credited-result-on", "next": "Waiting on the site to credit it"]).isError)
        let revised = goals().goal("one-credited-result-on")
        #expect(revised?.next == "Waiting on the site to credit it" && revised?.history?.last?.kind == .revised
                && revised?.history?.last?.text == "next: Waiting on the site to credit it", "\(String(describing: revised?.history))")

        // Reordered: the active and next ones, each once.
        #expect(lead.call("order_goals", ["goals": ["pay-out-on-a"]]).isError, "every active and next goal, once")
        #expect(!lead.call("order_goals", ["goals": ["pay-out-on-a", "three-credited-results", "one-credited-result-on"]]).isError)
        #expect(goals().goals.map(\.id) == ["pay-out-on-a", "three-credited-results", "one-credited-result-on"])

        // Measured: a goal's, replaced by its name; the project's; whole numbers only.
        #expect(!lead.call("measure", ["goal": "one-credited-result-on", "name": "credited results", "value": 0, "target": 1]).isError)
        let atTarget = lead.call("measure", ["goal": "one-credited-result-on", "name": "Credited results", "value": 1])
        #expect(!atTarget.isError && atTarget.text.contains("at its target") && atTarget.text.contains("state: reached"), "\(atTarget.text)")
        #expect(goals().goal("one-credited-result-on")?.measures == [LeadMeasure(name: "Credited results", value: 1, target: 1, at: goals().goal("one-credited-result-on")!.measures![0].at)])
        #expect(goals().goal("one-credited-result-on")?.history?.last?.text == "Credited results 1 of 1")
        #expect(!lead.call("measure", ["name": "points", "value": 640]).isError)
        #expect(goals().measures?.map(\.text) == ["points 640"])
        #expect(lead.call("measure", ["name": "points", "value": 6.5]).isError, "a whole number")
        #expect(!lead.call("set_project_goal", ["line": "Results credited on the site, every week"]).isError)
        #expect(goals().aim == "Results credited on the site, every week")

        // Reached: with its evidence only; the reply names the next planned goal.
        let bare = lead.call("update_goal", ["goal": "one-credited-result-on", "state": "reached"])
        #expect(bare.isError && bare.text.contains("evidence"), "\(bare.text)")
        let reached = lead.call("update_goal", ["goal": "one-credited-result-on", "state": "reached", "evidence": "PR merged, 640 points"])
        #expect(!reached.isError && reached.text.contains("three-credited-results"), "the next planned goal is named: \(reached.text)")
        let done = goals().goal("one-credited-result-on")
        #expect(done?.state == .reached && done?.evidence == "PR merged, 640 points" && done?.closedAt != nil && done?.stateAt == done?.closedAt)
        #expect(done?.history?.last?.kind == .reached && done?.history?.last?.text == "PR merged, 640 points")

        // On hold and dropped: with a reason only.
        #expect(lead.call("update_goal", ["goal": "pay-out-on-a", "state": "hold"]).isError, "a hold needs its reason")
        #expect(!lead.call("update_goal", ["goal": "pay-out-on-a", "state": "on hold", "reason": "Waits on the user's say"]).isError)
        #expect(goals().goal("pay-out-on-a")?.reason == "Waits on the user's say" && goals().goal("pay-out-on-a")?.history?.last?.kind == .hold)
        #expect(!lead.call("update_goal", ["goal": "pay-out-on-a", "state": "dropped", "reason": "The network closed its program"]).isError)
        let dropped = goals().goal("pay-out-on-a")
        #expect(dropped?.state == .dropped && dropped?.reason == "The network closed its program" && dropped?.closedAt != nil)
        #expect(dropped?.history?.map(\.kind) == [.added, .hold, .dropped])
        #expect(lead.call("update_goal", ["goal": "three-credited-results", "state": "finished"]).isError, "an unknown state")

        // A task can't be given to a reached or dropped goal; a held or next one takes it.
        let toReached = lead.call("add_task", ["title": "More", "goal": "g", "acceptance": ["a"], "goal_id": "one-credited-result-on"])
        #expect(toReached.isError && toReached.text.contains("is reached"), "\(toReached.text)")
        #expect(!lead.call("add_task", ["title": "Plan three", "goal": "g", "acceptance": ["a"], "goal_id": "three-credited-results"]).isError)

        // status says the active goals with their measures and next line, and how many are next, held, reached, dropped.
        let status = LeadGoals.statusLine(BoardStore(root: root).load(), goals())
        #expect(status.hasPrefix("Project goal: Results credited on the site, every week. Goals: none active (1 next, 1 reached, 1 dropped)."), "\(status)")
    }

    @Test func aGoalIsSplitWithItsTasksAndOneHoldingTooManyIsPutToTheLeadOnceADay() throws {
        let root = try repo()
        let lead = try lead(root, FakeRuntime())
        #expect(!lead.call("add_goal", ["title": "Ship the release", "done": "It is out"]).isError)
        for index in 1...12 { #expect(!lead.call("add_task", ["title": "Part \(index)", "goal": "g", "acceptance": ["a"], "goal_id": "ship-the-release"]).isError) }
        #expect(!lead.call("board", [:]).text.contains("split_goal"), "a dozen is fine")
        // Past about a dozen open tasks: the lead is told to split it at its next step, once a day.
        let told = lead.call("add_task", ["title": "Part 13", "goal": "g", "acceptance": ["a"], "goal_id": "ship-the-release"]).text
        #expect(told.contains("holds 13 open tasks") && told.contains("split_goal"), "\(told)")
        #expect(!lead.call("board", [:]).text.contains("holds 13 open tasks"), "once a day")

        let split = lead.call("split_goal", ["goal": "ship-the-release", "title": "The installer works", "done": "It installs on a clean Mac",
                                             "tasks": ["part-1", "part-2", "part-3"]])
        #expect(!split.isError && split.text.contains("ship-the-release keeps 10 open"), "\(split.text)")
        let goals = GoalStore(root: root).load()
        #expect(goals.goals.map(\.id) == ["ship-the-release", "the-installer-works"], "the new goal right after the one split")
        #expect(BoardStore(root: root).load().tasks.filter { $0.goalID == "the-installer-works" }.map(\.slug) == ["part-1", "part-2", "part-3"])
        #expect(goals.goal("ship-the-release")?.history?.last?.kind == .split && goals.goal("the-installer-works")?.history?.first?.kind == .split)
        #expect(lead.call("split_goal", ["goal": "ship-the-release", "title": "X", "done": "Y", "tasks": ["no-such-task"]]).isError)
    }

    /// A goals file written before 2026-12-05 (open and done, no reason, next, evidence, measures or history) still
    /// reads, as active and reached.
    @Test func anOldGoalsFileStillReads() throws {
        let old = #"{"goals":[{"createdAt":1800000000,"done":"Pricing is live","id":"launch","state":"open","title":"Launch"},"#
            + #"{"closedAt":1800000100,"createdAt":1800000000,"done":"It retries","id":"uploads","state":"done","title":"Uploads"}],"nudgedAt":1800000000}"#
        let file = try JSONDecoder().decode(LeadGoalsFile.self, from: Data(old.utf8))
        #expect(file.goals.map(\.state) == [.active, .reached] && file.goals.allSatisfy { $0.history == nil && $0.measures == nil } && file.aim == nil)
        // And back: the states as before.
        let encoded = String(decoding: try JSONEncoder().encode(file), as: UTF8.self)
        #expect(encoded.contains(#""state":"open""#) && encoded.contains(#""state":"done""#))
    }

    /// The lead's instructions say how to keep goals true.
    @Test func theLeadsInstructionsSayToKeepGoalsTrue() {
        let prompt = PromptSizeTests.render(.lead)
        for rule in ["keep 3 to 6 active", "an outcome in one sentence", "revise them when the plan changes", "mark one reached the moment done holds, with the evidence",
                     "set the next", "split one past about a dozen open tasks (split_goal)"] {
            #expect(prompt.contains(rule), "\(rule)")
        }
    }
}

extension LeadGoalOutcomesTests {
    // MARK: Why a task runs over (the lead's addition, 2026-12-05)

    /// A task at work past its worst case is put to the lead once (per estimate) with what the node sees of why (its
    /// worker stalled: stuck; back at work after a failed audit: rework), and the lead is asked for the cause of the rest
    /// from the fixed set; with only causes the node saw, nothing is asked.
    @Test func aTaskPastItsWorstCaseIsPutToTheLeadForWhyAndTheNodeSaysWhatItSees() throws {
        let now = 1_800_000_000.0
        var board = LeadBoard()
        var slow = Self.task("slow", .running)
        slow.add(LeadEstimate(likelyMin: 20, worstMin: 40, at: now - 113 * 60, by: .worker))
        var again = Self.task("again", .running)
        again.add(LeadEstimate(likelyMin: 20, worstMin: 40, at: now - 113 * 60, by: .worker))
        again.attempts = 2
        again.setback = LeadSetback(stage: .review, reason: "an Important finding", at: now - 3000)
        board.tasks = [slow, again]
        let told = try #require(LeadForecast.overdueLine(board, result: LeadForecast.forecast(board, workers: 3, now: now)))
        #expect(told.line.contains("slow (by 73 min)"), "\(told.line)")
        #expect(told.line.contains("again (by 73 min; the node sees: rework, back at work after its audit failed)"), "\(told.line)")
        #expect(told.line.contains("update_task(task, overrun: user|hold|slot|task|limit|scope|stuck|rework|estimate, overrun_why: what is in the way)"), "\(told.line)")
        #expect(LeadForecast.seen(slow, at: now) == nil, "only the lead can say why this one runs over")
        var asked = LeadQuestion(text: "Which machine runs the bench?", options: [], at: now - 600)
        asked.task = "slow"
        #expect(LeadForecast.seen(slow, questions: [asked], at: now)?.cause == .user, "a question about it waits on the user")
        board.tasks = [again]
        let seenOnly = try #require(LeadForecast.overdueLine(board, result: LeadForecast.forecast(board, workers: 3, now: now)))
        #expect(!seenOnly.line.contains("overrun:"), "\(seenOnly.line)")
    }

    /// update_task records the cause and the lead's line; a cause outside the set, or none line, is refused whole.
    @Test func theLeadRecordsWhyATaskRunsOver() throws {
        let root = try repo()
        let lead = try lead(root, FakeRuntime())
        #expect(!lead.call("add_task", ["title": "Cache the inputs", "goal": "g", "acceptance": ["a"]]).isError)
        #expect(lead.call("update_task", ["task": "cache-the-inputs", "overrun": "late", "overrun_why": "x"]).isError, "a cause from the set")
        #expect(lead.call("update_task", ["task": "cache-the-inputs", "overrun": "stuck"]).isError, "with its line")
        let said = lead.call("update_task", ["task": "cache-the-inputs", "overrun": "stuck", "overrun_why": "The cache misses on large proofs"])
        #expect(!said.isError && said.text.contains("cache-the-inputs runs over: stuck"), "\(said.text)")
        let task = BoardStore(root: root).load().tasks.first { $0.slug == "cache-the-inputs" }
        #expect(task?.overrun?.cause == .stuck && task?.overrun?.by == "lead" && task?.overrun?.why == "The cache misses on large proofs")
    }
}
