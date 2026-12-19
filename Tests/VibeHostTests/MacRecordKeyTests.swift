import Foundation
import Testing
@testable import VibeCore
@testable import VibeHost

struct MacRecordKeyTests {
    let row = NodePins.Build(commit: String(repeating: "a", count: 40), host: Data(repeating: 1, count: 20),
                             server: Data(repeating: 2, count: 20), cli: Data(repeating: 3, count: 20))
    let bytes = Data(repeating: 42, count: 32)
    func code(_ hash: Data) -> Platform.ChildProof.Code { .init(cdhash: hash, status: 0x10001) }
    func grant(created: Bool = false, switching: Bool = false, consent: Bool = false) throws -> MacRecordKey.Grant {
        try #require(MacRecordKey.Grant(item: .init(bytes: bytes, created: created), build: row, switching: switching, allowMissing: consent))
    }
    @Test func handoutRequiresTheActualPinnedSender() {
        #expect(MacRecordKey.take(bytes, sameUser: true, author: code(row.cli), cli: row.cli)?.data == bytes)
        #expect(MacRecordKey.take(bytes, sameUser: true, author: nil, cli: row.cli) == nil)
        #expect(MacRecordKey.take(bytes, sameUser: true, author: code(row.host), cli: row.cli) == nil)
        #expect(MacRecordKey.take(bytes, sameUser: false, author: code(row.cli), cli: row.cli) == nil)
        #expect(MacRecordKey.take(bytes, sameUser: true, author: .init(cdhash: row.cli, status: 1), cli: row.cli) == nil)
        #expect(MacRecordKey.take(Data(), sameUser: true, author: code(row.cli), cli: row.cli) == nil)
    }
    @Test func onlyTheProvenJobGetsOneRelease() throws {
        var grant = try grant()
        func offer(_ pid: pid_t, _ job: pid_t?, _ hash: Data) -> Data? {
            grant.release(.open, pid: pid, parent: 1, job: job, sameUser: true, code: code(hash))
        }
        #expect(offer(22, nil, row.host) == nil)
        #expect(offer(22, 23, row.host) == nil)
        #expect(offer(22, 22, row.server) == nil)
        #expect(offer(22, 22, row.host) == bytes)
        #expect(offer(22, 22, row.host) == nil)
    }
    @Test func switchRequiresProbeThenExactReceiver() throws {
        var grant = try grant(switching: true)
        func offer(_ use: MacRecordKey.Use, _ pid: pid_t, _ parent: pid_t) -> Data? {
            grant.release(use, pid: pid, parent: parent, job: 22, sameUser: true, code: code(row.host))
        }
        #expect(offer(.receiver, 22, 1) == nil)
        #expect(offer(.probe, 23, 24) == nil)
        #expect(offer(.probe, 23, 22) == bytes)
        #expect(offer(.receiver, 22, 1) == nil)
        #expect(offer(.confirm, 24, 22) == nil)
        #expect(offer(.confirm, 23, 22) == bytes)
        #expect(offer(.receiver, 23, 22) == nil)
        #expect(offer(.create, 22, 1) == nil)
        #expect(offer(.receiver, 22, 1) == bytes)
        #expect(offer(.receiver, 22, 1) == nil)
    }
    /// The Mac spec's "S2": an approval for build B is served only by B's switch grant. B's grant releases to no other
    /// build's host; a start's grant serves no handover use; B's target takes no key authored by C's command line, nor
    /// B's command line's key as C's target.
    @Test func anApprovalForBIsServedByBsSwitchGrantAlone() throws {
        let c = NodePins.Build(commit: String(repeating: "c", count: 40), host: Data(repeating: 4, count: 20),
                               server: Data(repeating: 5, count: 20), cli: Data(repeating: 6, count: 20))
        let switching = try grant(switching: true)
        #expect(switching.release(.probe, pid: 23, parent: 22, job: 22, sameUser: true, code: code(c.host)) == nil)
        let start = try grant()
        #expect(start.release(.probe, pid: 23, parent: 22, job: 22, sameUser: true, code: code(row.host)) == nil)
        #expect(start.release(.receiver, pid: 22, parent: 1, job: 22, sameUser: true, code: code(row.host)) == nil)
        #expect(MacRecordKey.take(bytes, sameUser: true, author: code(c.cli), cli: row.cli) == nil)
        #expect(MacRecordKey.take(bytes, sameUser: true, author: code(row.cli), cli: c.cli) == nil)
        // B's own, in order, still serves.
        #expect(switching.release(.probe, pid: 23, parent: 22, job: 22, sameUser: true, code: code(row.host)) == bytes)
    }
    @Test func firstStartCanBeSpentOnlyOnce() throws {
        var generated = 0
        var added = 0
        func read(_ lookup: Platform.RecordItemLookup, canAdd: Bool) -> Bool? {
            lookup.resolve(make: { generated += 1; return bytes }, add: { _ in added += 1; return canAdd })?.created
        }
        #expect(read(.denied, canAdd: true) == nil)
        #expect(read(.found(Data()), canAdd: true) == nil)
        #expect(read(.found(bytes), canAdd: true) == false)
        #expect(generated == 0 && added == 0)
        #expect(read(.absent, canAdd: false) == nil)
        #expect(read(.absent, canAdd: true) == true)
        #expect(generated == 2 && added == 2)
        func creation(_ created: Bool, _ consent: Bool) throws -> [Data?] {
            var grant = try grant(created: created, consent: consent)
            return (0..<2).map { _ in grant.release(.create, pid: 22, parent: 1, job: 22, sameUser: true, code: code(row.host)) }
        }
        #expect(try creation(true, false) == [bytes, nil])
        #expect(try creation(false, false) == [nil, nil])
        #expect(try creation(false, true) == [bytes, nil])
    }
    @Test func disabledNodeNeverAsks() {
        var reads = 0
        var approvals = 0
        func attempt(_ checked: Bool, _ tty: Bool, _ yes: Bool) -> MacRecordKey.Item? {
            MacRecordKey.authorize(checked: checked, terminal: tty, consent: { approvals += 1; return yes }, read: {
                reads += 1
                return .init(bytes: bytes, created: false)
            })
        }
        // Off (injected through `checked:`, whatever the compiled value): no consent asked, no key read.
        #expect(attempt(false, true, true) == nil)
        #expect(attempt(true, false, true) == nil)
        #expect(approvals == 0 && reads == 0)
        #expect(attempt(true, true, false) == nil)
        #expect(approvals == 1 && reads == 0)
        #expect(attempt(true, true, true)?.bytes == bytes)
        #expect(approvals == 2 && reads == 1)
        #expect(MacRecordKey.authorize(checked: true, terminal: true, consent: { true }, read: { nil }) == nil)
        // The compiled value, as `MacAgentCommand.recordOffer` passes it: off, nothing asked; on, asked and read once.
        let compiled = attempt(HostImages.isCheckedMacNode, true, true)
        #expect((compiled?.bytes == bytes) == HostImages.isCheckedMacNode)
        #expect(approvals == (HostImages.isCheckedMacNode ? 3 : 2) && reads == (HostImages.isCheckedMacNode ? 2 : 1))
    }
}
