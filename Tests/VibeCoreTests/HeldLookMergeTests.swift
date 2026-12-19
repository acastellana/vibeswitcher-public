import Foundation
import Testing
@testable import VibeCore

/// A merge whose look at the agents' config (`LeadVault.checkConfig`) a busy session host answers only after a round
/// trip's 5 s: the lead's call waits for it (`HostCall.lookTimeout`, 30 s) and the merge goes on to its tests, where
/// it was refused, untested ("the session host couldn't say whether the agents' config is as sealed"). The host is a
/// scratch one (`HeldHost`) answering from the test's vault; it holds the look's reply until a plain request sent
/// after the look was held has given up at its 5 s, so the look was held past 5 s, then lets it go: no fixed sleep.
struct HeldLookMergeTests: LeadTeamFixture {
    let fixture = MergeBatchTests()
    var vault: LeadVault { fixture.vault }

    /// The lead's look before a merge (not the one after its tests, nor a branch run's end).
    static func isLeadsLook(_ request: LeadVault.Request) -> Bool {
        if case .setGuarded(_, let hashes) = request { return hashes[ConfigSeal.checkKey] != nil }
        return false
    }

    /// The request that shows a round trip's wait has passed: held as well, never answered before it gives up.
    static let probe = LeadVault.Request.whoami(root: "/held-look-probe")

    @Test func aMergeWhoseLookTheHostAnswersPastFiveSecondsGoesOnToItsTests() async throws {
        let (root, runtime, setup) = try fixture.team()
        try fixture.audited(setup, runtime, root: root, "add-x", ["x.txt": "x\n"], review: "none")
        let book = self.book
        nonisolated(unsafe) let runtime2 = runtime
        let looks = Counter()
        // Holds the first look (the merge's, before its tests) and the probe; answers everything else at once.
        let host = try HeldHost(in: fixture.temp, hold: { request in
            if request == Self.probe { return true }
            return Self.isLeadsLook(request) && looks.next() == 1
        }, answer: { request in
            book.answer(request, from: runtime2.currentAgent()?.session.map { .session($0) } ?? .unknown)
        })
        // The lead's tool server as it asks the host: each vault call over the socket, with HostCall's own waits.
        let socket = host.path
        let lead = LeadToolset(root: root, runtime: runtime, vault: LeadVault(folder: vault.folder) { try HostCall.vault($0, socket: socket) })
        lead.testLock = fixture.testLock
        lead.power = { nil }
        lead.macLimits = { MacLimits(maxSessions: 12) }
        lead.roomWaits = fixture.roomWaits
        lead.usageStore = fixture.usageStore
        lead.auditSampleSeed = { unsampledSeed }

        async let merged = offPool { lead.call("merge", ["task": "add-x"]) }
        #expect(await eventually { host.held >= 1 }, "the merge never asked for its look")
        // A plain request, sent once the look is held, waits its round trip's 5 s and gives up: by then the look has
        // been held past 5 s. Then the host answers the look.
        let probed = await offPool { () -> String in
            do { _ = try HostCall.vault(Self.probe, socket: socket); return "answered" } catch { return "\(error)" }
        }
        host.release()
        #expect(probed.contains("didn't answer in time"), "\(probed)")
        let result = await merged
        #expect(!result.isError, "\(result.text)")
        #expect(!result.text.contains("couldn't say whether the agents' config is as sealed"), "\(result.text)")
        #expect(fixture.ran().count == 1, "the merge didn't run its tests: \(result.text)")
        #expect(fixture.landed(root).contains("add-x's work"), "\(fixture.landed(root))")
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func next() -> Int {
            lock.lock()
            defer { lock.unlock() }
            count += 1
            return count
        }
    }
}
