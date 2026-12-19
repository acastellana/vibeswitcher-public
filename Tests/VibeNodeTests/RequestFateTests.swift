import Foundation
import Testing
@testable import VibeNode

/// How a request whose time ran out ends (`RequestFate`, `NodeClient.send`'s bookkeeping across its connections): never
/// "isn't known" for one the server said, each time, it didn't take (PR #8's review, 2026-11-30).
@Suite struct RequestFateTests {
    /// The server's idle bye, which says it took no request on its connection (`NodeServer.tookNoRequest`).
    static func idleBye() throws -> String {
        let reason = try #require(NodeServer.idleReason(accepted: 0, lastRequest: nil, subscribed: false, now: 2, idle: NodeServer.Idle(hello: 1, quiet: 120)))
        try #require(NodeServer.tookNoRequest(NodeWire.Bye(reason: reason, code: "busy")))
        return "the node's server closed the connection: \(reason)"
    }

    /// Two "took no request" byes, then the deadline: not taken, nothing done, never an outcome that isn't known (which
    /// `NodeClient.change` would journal as `unanswered`).
    @Test func twoTookNoRequestByesPastTheDeadlineAreNotTaken() throws {
        var fate = RequestFate()
        let bye = try Self.idleBye()
        fate.wasNotTaken(bye)
        fate.wasNotTaken(bye)
        #expect(fate.notTaken == 2 && !fate.resent)
        guard case .notTaken(let why) = fate.outOfTime else { Issue.record("\(fate.outOfTime)"); return }
        let said = RequestFate.notTakenSaid(why, kind: "set")
        #expect(said.contains(bye) && said.contains("didn't take set") && said.contains("nothing was done"), "\(said)")
        #expect(!said.contains("isn't known"), "\(said)")
    }

    /// The server's own `not-yet`, its last answer when the time ran out: that reply, as the command says it.
    @Test func aNotYetPastTheDeadlineIsTheNotYet() throws {
        var fate = RequestFate()
        fate.wasNotTaken(try Self.idleBye())
        let notYet = NodeWire.Reply(re: "1", error: .init(.notYet, "the node is starting"))
        fate.answeredNotYet(notYet)
        guard case .notYet(let reply) = fate.outOfTime else { Issue.record("\(fate.outOfTime)"); return }
        #expect(reply.error?.code == NodeWire.Code.notYet.rawValue && reply.error?.message == "the node is starting")
    }

    /// Lost once (written whole, then no answer): it may have been taken, so whatever comes after (a bye that took
    /// nothing on the resend's connection, a `not-yet`), the end is an outcome that isn't known.
    @Test func aLostRequestPastTheDeadlineIsUnknownWhateverFollows() throws {
        var fate = RequestFate()
        fate.wasLost()
        fate.wasNotTaken(try Self.idleBye())
        fate.answeredNotYet(NodeWire.Reply(re: "2", error: .init(.notYet, "not yet")))
        guard case .unknown = fate.outOfTime else { Issue.record("\(fate.outOfTime)"); return }
        #expect(RequestFate.outcomeUnknown("no answer", action: "x").contains("isn't known"))
    }
}
