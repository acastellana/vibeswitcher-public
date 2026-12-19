import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// The one-glance slice, change 1 (2026-12-05): a held task is sent with its hold (who, why, since), grouped with what
/// waits and worded "On hold", never "Blocked" with what needs attention; a blocked task keeps its blocker.
struct BoardHoldTests {
    static let now = WireVectors.boardNow.timeIntervalSince1970

    static func task(_ slug: String, _ change: (inout LeadTask) -> Void) -> LeadTask {
        var task = LeadTask(id: "t-" + slug, slug: slug, title: slug, contract: LeadContract(goal: slug, acceptance: [], boundaries: [], context: ""), status: .blocked)
        task.createdAt = now - 600
        task.since = now - 60
        change(&task)
        return task
    }

    static func sent(_ task: LeadTask) throws -> [String: NodeWire.Value] {
        var board = LeadBoard()
        board.tasks = [task]
        let value = try #require(BoardValue.task(task, position: 0, board: board, now: Date(timeIntervalSince1970: now)))
        guard case .object(let fields) = value.1 else { Issue.record("not an object"); return [:] }
        return fields
    }

    @Test func aHeldTaskIsSentOnHoldWithWhoAndWhy() throws {
        let why = "The survey found few people would use it."
        let fields = try Self.sent(Self.task("old-browsers") { $0.hold = LeadHold(why: why, since: Self.now - 60) })
        #expect(fields["group"] == .string("waiting"))
        #expect(fields["state"] == .string("On hold"))
        #expect(fields["line"] == .string(why))
        guard case .object(let hold)? = fields["hold"] else { Issue.record("no hold sent: \(String(describing: fields["hold"]))"); return }
        #expect(hold["by"] == .string("lead"))
        #expect(hold["why"] == .string(why))
        #expect(hold["since"] == BoardValue.date(Self.now - 60))
    }

    @Test func aBlockedTaskKeepsItsBlockerAndHasNoHold() throws {
        let fields = try Self.sent(Self.task("keys") { $0.blocker = "Waits on the PC's device keys round." })
        #expect(fields["group"] == .string("attention"))
        #expect(fields["state"] == .string("Blocked"))
        #expect(fields["blocker"] == .string("Waits on the PC's device keys round."))
        #expect(fields["hold"] == .null)
    }
}
