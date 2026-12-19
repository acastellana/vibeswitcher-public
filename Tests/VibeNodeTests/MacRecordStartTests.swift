import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

struct MacRecordStartTests {
    let scratch = Scratch()

    @Test(arguments: [true, false]) func terminalStartUnlocksTheExistingLoginJob(approved: Bool) throws {
        let stand = MacAgentTests.Stand(try scratch.shortFolder("record-start").path)
        let pid: pid_t = 4242
        let calls = MacAgentTests.Recorder()
        let printed = MacAgentTests.printed(stand.job, place: stand.place, pid: pid)
        var steps = stand.agent(log: calls, printed: { printed }).steps
        var unlocked = false
        let see = steps.see
        steps.see = { path, pid, builds in unlocked ? see(path, pid, builds) : .nothing("record is held") }
        steps.pause = { Issue.record("the model host answered synchronously") }
        let agent = MacAgent(place: stand.place, steps: steps)
        var offers = 0
        let started = agent.start(stand.job, build: stand.row, folder: "/x") { build, recipient in
            offers += 1
            #expect(build == stand.row && recipient == pid)
            unlocked = approved
            return approved ? nil : StartRefusal("key denied", exitCode: 77)
        }
        #expect(offers == 1)
        #expect(((try? started.get()) != nil) == approved)
        #expect(calls.bootouts == 0)
        #expect(!calls.calls.contains { $0.first == "bootstrap" || $0.first == "kickstart" })
    }
}
