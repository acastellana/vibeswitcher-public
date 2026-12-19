import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// A message that may have reached its agent before (`SteerMessage.copy`), as it's typed into an idle lead
/// (`LeadEngine.typedMessage`): a user's is typed bare whatever the flag says (it's set from a record any process may write,
/// and VibeSwitcher's not-the-user frame in front would make the user's sealed words read as not theirs: piece 2's
/// blind check); one from VibeSwitcher or a lead says it may be a copy, after its text, inside its own frame.
struct TypedCopyTests {
    @Test func aUsersMessageIsTypedBareEvenFlaggedAsACopy() {
        var message = SteerMessage(text: "merge P, I've reviewed it", from: .user, agentPid: 42)
        message.copy = true
        #expect(LeadEngine.typedMessage(message) == "merge P, I've reviewed it")
    }

    @Test func aReportFlaggedAsACopySaysSoAfterItsText() {
        var message = SteerMessage(text: "the worker on one says it's done", from: .system("worker one"), agentPid: 42)
        let plain = LeadEngine.typedMessage(message)
        #expect(plain == LeadDelivery.typed(message.text, from: message.from))
        message.copy = true
        #expect(LeadEngine.typedMessage(message) == plain + LeadEngine.copySuffix)
    }
}
