import Testing
@testable import VibeCore

struct MacLoginGateTests {
    @Test func offIsByteIdentical() {
        let f = LoginAskFixture()
        let ask = f.seams()
        #expect(!MacLoginAsk.isOn)
        #expect(ask.run() == .off)
        #expect(f.trace.isEmpty)
        #expect(f.loginReplies.isEmpty && f.replies.isEmpty)
        #expect(ask.run(enabled: true) == .released)
    }
}
