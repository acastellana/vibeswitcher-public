import Foundation
import Testing
@testable import VibeCore

extension LeadAdvanceTests {
    /// What `LeadModelLaunches` takes as a refusal, for the tool server and the node's witness alike: only a session the
    /// tool server started, on that model's family, independently confirmed, and once.
    @Test func onlyAHostStartedVerifiersFirstTurnOnItsOwnModelIsAModelRefusal() throws {
        let root = temp.url("launches").path
        let launches = LeadModelLaunches(root: root)
        launches.record(session: "V1", model: "mythos")
        launches.record(session: "v2", model: "opus")
        launches.record(session: "v3", model: "claude-mythos-5-2")
        var checked: [String] = []
        func check(_ model: String) -> Bool {
            checked.append(model)
            return model == "claude-mythos-5-2"
        }
        #expect(launches.accepted(error: Self.mythosError, session: "worker", confirm: check) == nil)
        #expect(launches.accepted(error: Self.mythosError, session: "v2", confirm: check) == nil)
        #expect(launches.accepted(error: "API Error: Overloaded", session: "v1", confirm: check) == nil)
        #expect(checked.isEmpty)
        // A verifier's transcript can be written by its worker too. A working provider response vetoes that hint.
        #expect(launches.accepted(error: Self.mythosError, session: "v1", confirm: check) == nil)
        #expect(launches.accepted(error: Self.mythosError, session: "V3", confirm: check) == "mythos")
        #expect(launches.accepted(error: Self.mythosError, session: "v3", confirm: check) == nil)
        #expect(checked == ["mythos", "claude-mythos-5-2"])
        // Told once by key.
        #expect(launches.tell("k") && !launches.tell("k"))
    }
    @Test func aNewVerifierSurvivesAFullLegacyLaunchHistory() throws {
        let launches = LeadModelLaunches(root: temp.url("launches").path)
        var legacy = LeadModelLaunches.File()
        for index in 0..<LeadModelLaunches.limit { legacy.launches["z-\(index)"] = "opus" }
        try VibePaths.ensurePrivate(URL(fileURLWithPath: launches.folder))
        try VibePaths.writePrivate(JSONEncoder().encode(legacy), to: launches.file)
        launches.record(session: "a-new-verifier", model: "mythos")
        #expect(launches.accepted(error: Self.mythosError, session: "a-new-verifier", confirm: { _ in true }) == "mythos")
    }

    @Test func anOverlappingStatusWritePreservesTheConfirmedRefusal() async throws {
        let store = usageStore
        let now = Self.fableNow
        let statusHasRead = DispatchSemaphore(value: 0)
        let refusalFinishedOrWaiting = DispatchSemaphore(value: 0)
        let statusDone = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            store.record([.init(name: "seven_day", usedPercent: 12, at: now.timeIntervalSince1970)], now: now) { step in
                if step == .replacing {
                    statusHasRead.signal()
                    #expect(patiently(refusalFinishedOrWaiting, 30) == .success)
                }
            }
            statusDone.signal()
        }
        let read = await offPool { patiently(statusHasRead, 30) }
        try #require(read == .success)
        await offPool {
            store.record([AccountUsage.unavailable("mythos", at: now.timeIntervalSince1970, account: nil)], now: now) { step in
                if step == .waiting { refusalFinishedOrWaiting.signal() }
            }
        }
        refusalFinishedOrWaiting.signal()
        let done = await offPool { patiently(statusDone, 30) }
        try #require(done == .success)
        let readings = store.load()
        #expect(readings.limits.contains { $0.name == "seven_day" })
        #expect(readings.unavailableModels(now: now) == ["mythos"])
    }

}
