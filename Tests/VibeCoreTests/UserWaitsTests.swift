import Foundation
import Testing
@testable import VibeCore

/// What waits on the user, as the lead hears it (`UserWaits`, 2026-12-05): with its next prompt, what waits and for how
/// long (an FYI that needs no turn), and, once a wait passes the node's threshold, a notice that wakes it to re-raise it.
struct UserWaitsTests {
    let temp = Scratch()
    let opened = Date(timeIntervalSince1970: 1_796_472_360)

    @Test func theLeadIsToldWhatWaitsAndHowLongWithoutATurnOfItsOwn() {
        let waits = [
            UserWaits.Wait(id: "c2", kind: .held, text: "~/.vibeswitcher/v2/node/lead/run", since: opened.addingTimeInterval(360)),
            UserWaits.Wait(id: "c1", kind: .todo, short: "6a0c1e8e", text: "READY TO SUBMIT 1 of 2: publish the extension", since: opened),
        ]
        let now = opened.addingTimeInterval(12 * 60)
        let text = UserWaits.told(waits, now: now, late: 10)
        let lines = text.components(separatedBy: "\n")
        #expect(lines[1] == "- your to-do 6a0c1e8e “READY TO SUBMIT 1 of 2: publish the extension”: waiting 12 min", "oldest first")
        #expect(lines[2] == "- held config (~/.vibeswitcher/v2/node/lead/run): no worker, audit or merge starts until they accept it; waiting 6 min")
        #expect(text.contains("Past 10 min, say it again rather than assume they saw it"))
        #expect(!SteerMessage(text: text, from: .system(UserWaits.sender), agentPid: 1).wakesLead, "an FYI: it comes with the next prompt")
        #expect(UserWaits.told([], now: now, late: 10) == "Nothing waits on the user now.")
        #expect(!SteerMessage(text: UserWaits.told([], now: now, late: 10), from: .system(UserWaits.sender), agentPid: 1).wakesLead)
    }

    @Test func pastTheThresholdTheLeadIsWokenToReRaiseIt() {
        let todo = UserWaits.Wait(id: "c1", kind: .todo, short: "6a0c1e8e", text: "Publish the extension", since: opened)
        let text = UserWaits.late([todo], now: opened.addingTimeInterval(65 * 60), minutes: 10)
        #expect(text.hasPrefix("Waiting on the user past 10 min"))
        #expect(text.contains("waiting 1 h 5 min"))
        #expect(text.contains("Re-raise it now: name it first in a post_update"))
        #expect(SteerMessage(text: text, from: .system(UserWaits.sender), agentPid: 1).wakesLead)
        // The words alone wake nothing from another sender's kind (each sender has its own rule) but its own.
        #expect(!UserWaits.wakes("What waits on the user now"))
    }

    @Test func theThresholdIsTheNodesSettingWithinItsRange() {
        #expect(UserWaits.minutes(nil) == 10)
        let store = temp.defaults("user-waits")
        #expect(UserWaits.minutes(store) == 10)
        store.set(30, forKey: UserWaits.key)
        #expect(UserWaits.minutes(store) == 30)
        store.set(100_000, forKey: UserWaits.key)
        #expect(UserWaits.minutes(store) == UserWaits.minutesRange.upperBound)
    }
}
