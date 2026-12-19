import Foundation
import Testing
@testable import VibeCore

/// The one-glance slice, change 1 (2026-12-05): a task the lead puts aside is held, by the lead, with its reason in its
/// words; a blocked task keeps what it waits on. Before, update_task(status: blocked, reason) dropped the reason, and the
/// user's three set-aside tasks read "Blocked: waits on something not said".
extension LeadToolsetTests {
    @Test func heldKeepsWhoAndWhyInTheLeadsWords() throws {
        let root = try repo()
        let lead = try lead(root, FakeRuntime())
        _ = call(lead, "add_task", ["title": "Old browsers", "goal": "g", "acceptance": ["a"]])
        let why = "The survey found few people would use it. Put aside until the checkout ships."
        let said = call(lead, "update_task", ["task": "old-browsers", "status": "held", "reason": why])
        #expect(!said.isError, "\(said.text)")
        let task = try #require(BoardStore(root: root).load().task("old-browsers"))
        #expect(task.status == .blocked)
        #expect(task.hold?.by == "lead")
        #expect(task.hold?.why == why)
        #expect(task.blocker == nil)
        // A new reason while held is the hold's, from the same time.
        let since = task.hold?.since
        #expect(!call(lead, "update_task", ["task": "old-browsers", "reason": "Until the checkout ships."]).isError)
        let again = try #require(BoardStore(root: root).load().task("old-browsers"))
        #expect(again.hold?.why == "Until the checkout ships.")
        #expect(again.hold?.since == since)
        // Planned again: nothing holds it.
        #expect(!call(lead, "update_task", ["task": "old-browsers", "status": "planned"]).isError)
        #expect(BoardStore(root: root).load().task("old-browsers")?.hold == nil)
    }

    @Test func heldNeedsAReason() throws {
        let root = try repo()
        let lead = try lead(root, FakeRuntime())
        _ = call(lead, "add_task", ["title": "Old browsers", "goal": "g", "acceptance": ["a"]])
        let said = call(lead, "update_task", ["task": "old-browsers", "status": "held"])
        #expect(said.isError)
        #expect(said.text.contains("On hold by the lead"))
        #expect(BoardStore(root: root).load().task("old-browsers")?.status == .planned)
    }

    @Test func blockedKeepsWhatItWaitsOnAndHoldsNothing() throws {
        let root = try repo()
        let lead = try lead(root, FakeRuntime())
        _ = call(lead, "add_task", ["title": "Keys", "goal": "g", "acceptance": ["a"]])
        _ = call(lead, "update_task", ["task": "keys", "status": "held", "reason": "Later."])
        #expect(!call(lead, "update_task", ["task": "keys", "status": "blocked", "reason": "Waits on the PC's device keys round."]).isError)
        let task = try #require(BoardStore(root: root).load().task("keys"))
        #expect(task.status == .blocked)
        #expect(task.hold == nil)
        #expect(task.blocker == "Waits on the PC's device keys round.")
    }
}

/// Brief me, now one click from the top of the project, counts what the lead put aside as on hold, never as blocked:
/// the top line says "3 tasks on hold" and the briefing beside it must not say "3 blocked" (blind check, 2026-12-05).
struct HeldBriefingTests {
    @Test func aBriefingCountsHeldTasksApartFromBlocked() {
        let helpers = BriefingTests()
        var board = LeadBoard()
        var held = ["old-browsers", "pdf", "themes"].map { helpers.task($0, $0, .blocked) }
        for index in held.indices { held[index].hold = LeadHold(why: "Put aside until the checkout ships.") }
        board.tasks = held + [helpers.task("webhooks", "Webhooks", .blocked), helpers.task("sync", "Sync", .running)]
        let source = Briefing.Source(name: "example-site", progress: helpers.log([(minutesAgo: 5, text: "Put old-browsers on hold: Put aside until the checkout ships.")]), board: board)
        let project = Briefing.compose(project: source, sessions: [], lastBriefed: nil, now: Date().timeIntervalSince1970).projects[0]
        #expect((project.running, project.blocked, project.onHold) == (1, 1, 3))
        #expect(Briefing.counts(project) == "1 running, 1 blocked, 3 on hold by the lead")
    }
}
