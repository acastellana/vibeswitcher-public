import Foundation
import Testing
@testable import VibeCore

/// The endpoint's turned-off hint (the two-node design, "Reopening, and who prunes the hint"; the reviews' F4 and round
/// 5's repeated closure): numbers that only rise and are never reused, storage coalesced, an overflow that closes all
/// reads, and a prune under the trust file's watermark that never drops a closing made after the helper read the
/// snapshot. The helper's side here is its rule alone (it folds the entries numbered above `hint-folded` and writes the
/// highest number it read); `TrustHelperTests` runs the helper itself.
struct HintTests {
    private let scratch = Scratch()

    /// What the helper commits as `hint-folded` after reading `snapshot` with `committed` in the file.
    static func folded(_ snapshot: ServeHint, committed: UInt64) -> UInt64 { max(committed, snapshot.entries.map(\.n).max() ?? 0) }

    private func store() throws -> (store: ServeHintStore, path: String) {
        let folder = scratch.url("hint")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent("serve-closed").path
        return (ServeHintStore(path: path), path)
    }

    /// The snapshot is lost (a reset of the endpoint's state) while the trust file keeps `hint-folded 12`: the new
    /// counter would start again at 1, at or below the watermark, and the next reload pruned every closing it gave, so
    /// the device read again. A closing made before the first reload and one made after it both stay closed.
    @Test func aCounterThatStartedAgainBelowTheWatermarkKeepsItsClosings() throws {
        let (store, path) = try store()
        store.close(.device("nPhoneACNTRL"))                      // number 1, from a counter that started again
        store.prune(folded: 12)                                   // the endpoint's look, with the file's watermark
        #expect(store.closes("nPhoneACNTRL"))
        #expect(store.snapshot.entries == [.init(n: 13, kind: .device("nPhoneACNTRL"))] && store.snapshot.next == 14)
        store.close(.device("nTabletBCNTRL"))
        store.prune(folded: 12)
        #expect(store.closes("nPhoneACNTRL") && store.closes("nTabletBCNTRL"))
        #expect(ServeHintStore(path: path).snapshot.entries.map(\.n) == [13, 14], "the lifted numbers are the snapshot's")
        // The helper folds them above 12, and the next prune takes them as any folded entries.
        store.prune(folded: Self.folded(store.snapshot, committed: 12))
        #expect(store.snapshot.entries.isEmpty && store.snapshot.next == 15)
        // A lift past the counter's end closes all reads for good.
        var hint = ServeHint()
        hint.close(.off)
        hint.prune(folded: ServeHint.lastNumber - 1)
        #expect(hint.exhausted && hint.allClosed)
    }

    /// Round 5's ordering: the helper snapshots close 7 for A and prepares an unblock; before the reload a second
    /// close for A arrives. The reload prunes up to 7; the second close has a higher number and A stays closed.
    @Test func close7SnapshotSecondCloseReloadKeepsTheDeviceClosed() throws {
        let (store, path) = try store()
        for _ in 0..<6 { store.close(.off) }                      // numbers 1 to 6: off, repeated
        store.prune(folded: 6)
        store.close(.device("nPhoneACNTRL"))
        #expect(store.snapshot.entries == [.init(n: 7, kind: .device("nPhoneACNTRL"))])
        // The helper reads the snapshot (close 7) and prepares `--unblock nPhoneACNTRL`.
        let read = store.snapshot
        // Before its write is reloaded, the user stops reading from A again.
        store.close(.device("nPhoneACNTRL"))
        // The helper's write lands: hint-folded 7, no block line for A. The endpoint reloads and prunes.
        store.prune(folded: Self.folded(read, committed: 6))
        #expect(store.closes("nPhoneACNTRL"))
        #expect(store.snapshot.entries == [.init(n: 8, kind: .device("nPhoneACNTRL"))])
        // And across a restart.
        #expect(ServeHintStore(path: path).closes("nPhoneACNTRL"))
        // The next helper write folds it (8 is above the watermark 7).
        #expect(store.snapshot.entries.contains { $0.n > 7 })
    }

    /// The same for `off`: turned off again while the helper's `--reads on` is on its way.
    @Test func aRepeatedOffDuringReadsOnSurvivesTheReload() throws {
        let (store, path) = try store()
        store.close(.off)
        let read = store.snapshot                                  // the helper reads off#1 for `--reads on`
        store.close(.off)                                          // Turn off again, before the reload
        store.prune(folded: Self.folded(read, committed: 0))
        #expect(store.allClosed)
        #expect(store.snapshot.entries == [.init(n: 2, kind: .off)])
        #expect(ServeHintStore(path: path).allClosed)
    }

    @Test func anUnblockWithALaterCloseKeepsTheLaterClose() throws {
        let (store, _) = try store()
        store.close(.device("nPhoneACNTRL"))
        let read = store.snapshot
        store.close(.device("nPhoneBCNTRL"))
        store.prune(folded: Self.folded(read, committed: 0))
        #expect(!store.closes("nPhoneACNTRL") && store.closes("nPhoneBCNTRL"))
    }

    /// An entry folded and then unblocked is never folded again: its number is at or below the watermark, whichever of
    /// two edits the endpoint reloads after.
    @Test func twoEditsBeforeReloadDontReinstateAnUnblock() throws {
        let (store, _) = try store()
        store.close(.device("nPhoneACNTRL"))
        let first = Self.folded(store.snapshot, committed: 0)          // edit 1 folds close 1: block A, hint-folded 1
        let second = Self.folded(store.snapshot, committed: first)     // edit 2, `--unblock A`, reads the same snapshot
        #expect(second == 1)
        // Edit 2 folds only numbers above the committed 1: none, so A's block isn't put back.
        #expect(store.snapshot.entries.filter { $0.n > first }.isEmpty)
        store.prune(folded: second)
        #expect(!store.closes("nPhoneACNTRL"))
    }

    @Test func numbersNeverRepeatAfterPruningAndRestart() throws {
        let (store, path) = try store()
        store.close(.device("nPhoneACNTRL"))
        store.close(.off)
        store.prune(folded: 2)
        #expect(store.snapshot.entries.isEmpty && store.snapshot.next == 3)
        // An empty hint keeps its counter, across a restart too.
        let again = ServeHintStore(path: path)
        again.close(.device("nPhoneACNTRL"))
        #expect(again.snapshot.entries == [.init(n: 3, kind: .device("nPhoneACNTRL"))])
        #expect(again.snapshot.next == 4)
    }

    @Test func the65thDeviceIsAnOverflowAndClosesAllReads() throws {
        let (store, path) = try store()
        for index in 0..<64 { store.close(.device("nPhone\(index)CNTRL")) }
        #expect(store.snapshot.entries.count == 64 && !store.allClosed)
        #expect(!store.closes("nNeverClosedCNTRL"))
        store.close(.device("nPhone64CNTRL"))
        // One entry, numbered from the same counter, closing everyone.
        #expect(store.snapshot.entries == [.init(n: 65, kind: .overflow)])
        #expect(store.allClosed && store.closes("nNeverClosedCNTRL"))
        #expect(ServeHintStore(path: path).allClosed)
    }

    /// The overflow is folded as `reads off` and pruned under the watermark like any entry, so `--reads on` after it
    /// sticks.
    @Test func readsOnAfterOverflowSticks() throws {
        let (store, _) = try store()
        for index in 0..<65 { store.close(.device("nPhone\(index)CNTRL")) }
        store.prune(folded: Self.folded(store.snapshot, committed: 0))
        #expect(!store.allClosed && store.snapshot.entries.isEmpty)
        #expect(store.snapshot.next == 66)
    }

    @Test func theCountersLastValueClosesAllReadsForGood() {
        var hint = ServeHint()
        hint.next = ServeHint.lastNumber - 1
        hint.close(.off)
        #expect(hint.entries == [.init(n: ServeHint.lastNumber - 1, kind: .off)] && hint.exhausted)
        hint.close(.device("nPhoneACNTRL"))
        #expect(hint.entries == [.init(n: ServeHint.lastNumber, kind: .overflow)])
        hint.prune(folded: ServeHint.lastNumber)
        #expect(hint.allClosed)
        #expect(ServeHint.decode(hint.encoded) == hint)
    }

    @Test func aSnapshotIsItsOneSpellingOrNothing() throws {
        var hint = ServeHint()
        hint.close(.device("nPhoneACNTRL"))
        hint.close(.off)
        #expect(String(decoding: hint.encoded, as: UTF8.self) == #"{"version":1,"next":3,"entries":[{"n":1,"device":"nPhoneACNTRL"},{"n":2,"off":true}]}"# + "\n")
        #expect(ServeHint.decode(hint.encoded) == hint)
        for bad in [#"{"version":2,"next":3,"entries":[]}"#, #"{"version":1,"next":1,"entries":[{"n":1,"off":true}]}"#,
                    #"{"version":1,"next":3,"entries":[{"n":2,"off":true},{"n":1,"device":"nPhoneACNTRL"}]}"#,
                    #"{"version":1,"next":3,"entries":[{"n":1,"device":"bad id"}]}"#, #"{"version":1,"next":3,"entries":[],"more":1}"#, "{"] {
            #expect(ServeHint.decode(Data((bad + "\n").utf8)) == nil)
        }
    }

    /// A snapshot that can't be read closes all reads and is left as it is.
    @Test func anUnreadableSnapshotClosesAllReads() throws {
        let (_, path) = try store()
        try Data("garbage".utf8).write(to: URL(fileURLWithPath: path))
        let store = ServeHintStore(path: path)
        #expect(store.isUnreadable && store.allClosed && store.closes("nPhoneACNTRL"))
        #expect(!store.close(.off))
        #expect(FileManager.default.contents(atPath: path) == Data("garbage".utf8))
    }
}

/// Round 5's two orderings again with both real halves on one hint file: the endpoint's store (`ServeHintStore`) and
/// the root helper's own bytes (`TrustHelperFixture`), which stops at its prompt while the second closing is made.
@Suite(.enabled(if: TrustHelperFixture.available, "needs /usr/bin/python3"))
struct HintWithTheHelperTests {
    typealias Fixture = TrustHelperFixture

    /// A trust file at generation 2 (one peer, reads on) and the endpoint's store on the helper's hint path.
    private func readsOn() async throws -> (fixture: Fixture, store: ServeHintStore) {
        let fixture = try Fixture()
        let first = try await fixture.run(["--add", Fixture.node(), "--from", "0"])
        try #require(first.status == 0, "\(first.stderr)")
        let second = try await fixture.run(["--reads", "on", "--from", "1"])
        try #require(second.status == 0, "\(second.stderr)")
        return (fixture, ServeHintStore(path: fixture.hint.path))
    }

    /// The watermark the helper committed, as the endpoint reads it at its reload.
    private func folded(_ fixture: Fixture) throws -> UInt64 {
        let text = try #require(fixture.trustText())
        return try TrustFile.parse(Data(text.utf8), side: .linux).get().hintFolded
    }

    @Test func close7SnapshotSecondCloseReloadKeepsTheDeviceClosed() async throws {
        let (fixture, store) = try await readsOn()
        for _ in 0..<6 { #expect(store.close(.device("nPhoneBCNTRL"))) }       // numbers 1 to 6
        #expect(store.close(.device("nPhoneACNTRL")))                           // close 7, for A
        // A write folds both; then the user unblocks A. The helper reads the snapshot (still close 7) and waits at its prompt.
        #expect(try await fixture.run(["--block", "nPhoneCCNTRL", "--from", "2"]).status == 0)
        #expect(try folded(fixture) == 7)
        #expect(store.prune(folded: 7))
        #expect(store.close(.device("nPhoneACNTRL")))                           // close 8: A again, kept for the fold below
        #expect(try await fixture.run(["--reads", "on", "--from", "3"]).status == 0)
        #expect(try folded(fixture) == 8)
        #expect(store.prune(folded: 8) && store.snapshot.entries.isEmpty)
        let unblock = try fixture.start(["--unblock", "nPhoneACNTRL", "--from", "4"])
        let proposal = try #require(await unblock.waitForProposal())
        #expect(TrustHelperRun.proposed(in: proposal)?.contains("block nPhoneACNTRL") == false)
        // Before the `yes` and the reload, the user stops reading from A again: a new number, never the old one.
        #expect(store.close(.device("nPhoneACNTRL")))
        #expect(store.snapshot.entries == [.init(n: 9, kind: .device("nPhoneACNTRL"))])
        #expect(await unblock.answer())
        let run = await unblock.finish()
        #expect(run.status == 0, "\(run.stderr)")
        // The reload prunes up to the helper's watermark (8): the closing made after its snapshot stays, here and across a restart.
        let watermark = try folded(fixture)
        #expect(watermark == 8)
        #expect(store.prune(folded: watermark))
        #expect(store.closes("nPhoneACNTRL"))
        #expect(ServeHintStore(path: fixture.hint.path).closes("nPhoneACNTRL"))
        // And the next write folds it: A is blocked in the file again.
        #expect(try await fixture.run(["--reads", "on", "--from", "5"]).status == 0)
        #expect(fixture.trustText()?.contains("block nPhoneACNTRL\n") == true)
        #expect(try folded(fixture) == 9)
    }

    @Test func aRepeatedOffDuringReadsOnSurvivesTheReload() async throws {
        let (fixture, store) = try await readsOn()
        #expect(store.close(.off))                                               // off, number 1
        // `--reads on` reads the snapshot (off#1) and waits at its prompt.
        let on = try fixture.start(["--reads", "on", "--from", "2"])
        _ = try #require(await on.waitForProposal())
        #expect(store.close(.off))                                               // Turn off again: number 2
        #expect(store.snapshot.entries == [.init(n: 2, kind: .off)])
        #expect(await on.answer())
        let run = await on.finish()
        #expect(run.status == 0, "\(run.stderr)")
        #expect(fixture.trustText()?.contains("reads on\n") == true)
        let watermark = try folded(fixture)
        #expect(watermark == 1)
        // The reload: the second Turn off is above the watermark, so reads stay closed, here and across a restart.
        #expect(store.prune(folded: watermark))
        #expect(store.allClosed)
        #expect(ServeHintStore(path: fixture.hint.path).allClosed)
        // The next write folds it as `reads off`.
        #expect(try await fixture.run(["--block", "nPhoneCCNTRL", "--from", "3"]).status == 0)
        #expect(fixture.trustText()?.contains("reads off\n") == true)
        #expect(try folded(fixture) == 2)
    }
}
