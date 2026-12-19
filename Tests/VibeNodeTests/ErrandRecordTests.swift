import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// The errands' record repaired after a stop (the round-five review's item 5): a whole last line without its line break
/// gets its break and isn't appended again; a line under the right key that says something else doesn't stand for the
/// genuine one; an index that can't be read back is an error (the line stays owed), never an empty index.
@Suite(.timeLimit(.minutes(5)))
struct ErrandRecordTests {
    private let scratch = Scratch()

    /// A card as filed on a world, then the record on its own (a new one on the same root, as after a restart).
    private func card() async throws -> (ErrandWorld, ErrandCard) {
        let world = try await ErrandWorld.make(scratch)
        let asker = try await world.session()
        let card = try await world.filed(world.ask(asker, answer: .text), by: asker)
        world.errands.flushKeep()
        return (world, card)
    }

    private func appended(_ record: ErrandRecord, _ write: (ErrandRecord, @escaping @Sendable (Bool) -> Void) -> Void) async -> Bool? {
        let told = Locked<Bool?>(nil)
        write(record) { told.value = $0 }
        _ = await eventually(timeout: 30) { told.value != nil }
        return told.value
    }

    @Test func aWholeLastLineWithoutItsBreakIsntAppendedAgain() async throws {
        let (world, card) = try await card()
        defer { world.stop() }
        let url = world.errands.record.url
        #expect(world.errands.record.lines().filter { $0.contains("\"asked\"") }.count == 1)
        // A stop between the line and its break: the record ends with the whole object.
        let bytes = try Data(contentsOf: url)
        try bytes.dropLast().write(to: url)
        let record = ErrandRecord(root: world.host.root, note: { _ in })
        record.loadIndex(since: card.admittedAt.addingTimeInterval(-3600))
        #expect(await appended(record) { $0.asked(card, then: $1) } == true)
        let after = try Data(contentsOf: url)
        #expect(after.last == UInt8(ascii: "\n"), "its line break written")
        #expect(record.lines().filter { $0.contains("\"asked:\(card.id)\"") }.count == 1, "\(record.lines())")
        // A torn half line is no line: the next line starts on its own, and the genuine one is appended.
        let torn = after + Data(#"{"event":"settled","key":"settled:"#.utf8)
        try torn.write(to: url)
        var settled = card
        settled.state = .declined
        settled.closedAt = card.admittedAt
        #expect(await appended(record) { $0.settled(settled, act: "act-1", then: $1) } == true)
        let lines = record.lines()
        #expect(lines.filter { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) != nil && $0.contains("\"settled:\(card.id)\"") }.count == 1, "\(lines)")
    }

    @Test func aLineThatSaysSomethingElseUnderTheKeyDoesntStandForIt() async throws {
        let (world, card) = try await card()
        defer { world.stop() }
        let url = world.errands.record.url
        let forged = #"{"act":"forged","at":"2027-01-15T08:00:00Z","event":"settled","id":"\#(card.id)","key":"settled:\#(card.id)","state":"answered","answer":"yes"}"#
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((forged + "\n").utf8))
        try handle.close()
        let record = ErrandRecord(root: world.host.root, note: { _ in })
        record.loadIndex(since: card.admittedAt.addingTimeInterval(-3600))
        var settled = card
        settled.state = .declined
        settled.closedAt = card.admittedAt
        #expect(await appended(record) { $0.settled(settled, act: "act-1", then: $1) } == true)
        #expect(await appended(record) { $0.settled(settled, act: "act-1", then: $1) } == true, "again: done, not appended twice")
        let genuine = record.lines().filter { $0.contains("\"settled:\(card.id)\"") && $0.contains("\"act-1\"") && $0.contains("\"declined\"") }
        #expect(genuine.count == 1, "\(record.lines())")
    }

    @Test func anIndexThatCantBeReadIsAnError() async throws {
        let (world, card) = try await card()
        defer { world.stop() }
        let record = ErrandRecord(root: world.host.root, note: { _ in })
        let failing = Locked(true)
        record.read = { descriptor, buffer, count, offset in failing.value ? -1 : pread(descriptor, buffer, count, offset) }
        record.loadIndex(since: card.admittedAt.addingTimeInterval(-3600))
        #expect(await appended(record) { $0.asked(card, then: $1) } == false, "owed, not done, while the record can't be read back")
        #expect(record.lines().filter { $0.contains("\"asked:\(card.id)\"") }.count == 1, "nothing appended")
        failing.value = false
        #expect(await appended(record) { $0.asked(card, then: $1) } == true)
        #expect(record.lines().filter { $0.contains("\"asked:\(card.id)\"") }.count == 1, "read back: the line was there")
    }
}
