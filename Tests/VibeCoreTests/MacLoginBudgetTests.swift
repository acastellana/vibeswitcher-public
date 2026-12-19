import Foundation
import Testing
@testable import VibeCore

struct MacLoginBudgetTests {
    private typealias Budget = MacLoginBudget
    private typealias Identity = Budget.Identity

    // Each test owns a store. New hosts and CLIs see the same persisted bytes.
    private final class Store: Budget.KeyStore {
        var items: [String: Data] = [:]
        var reads: [String] = []
        var writes: [String] = []
        var denyRead = false
        var denyWrite = false
        var beforeWrite: (() -> Void)?

        func read(account: String) -> Budget.Read {
            reads.append(account)
            if denyRead { return .denied }
            return items[account].map(Budget.Read.found) ?? .absent
        }

        func write(_ value: Data, account: String, replacing previous: Data?) -> Bool {
            writes.append(account)
            let hook = beforeWrite
            beforeWrite = nil
            hook?()
            guard !denyWrite, items[account] == previous else { return false }
            items[account] = value
            return true
        }
    }

    private let store = Store()
    private let cli = Data(0..<20)
    private let olderCLI = Data(20..<40)
    private let account = "asks.0001020304050607"
    private let olderAccount = "asks.1415161718191a1b"
    private let boot = UUID(uuidString: "D7DD7364-43B9-4B45-BF45-D27F08D40DE2")!
    private var login: Identity { Identity(bootSession: boot, hostASID: 42) }

    private func budget(ownCLI: Data? = nil) throws -> Budget {
        try #require(Budget(ownCLI: ownCLI ?? cli, installedCLI: cli, store: store))
    }

    private func record(count: Int, approved: Int) -> Data {
        Data("v2 D7DD7364-43B9-4B45-BF45-D27F08D40DE2 0000000042 \(count) \(approved)".utf8)
    }

    @Test func theBudgetSurvivesAHostRestart() throws {
        store.items[account] = record(count: 0, approved: 0)
        let cli = try budget()
        #expect(cli.spend(.login, for: login))
        let restartedHost = Identity(bootSession: boot, hostASID: 42)
        #expect(!cli.spend(.login, for: restartedHost))
        #expect(cli.spend(.unlock, for: restartedHost))
    }

    @Test func theBudgetSurvivesACLIRestart() throws {
        store.items[account] = record(count: 1, approved: 0)
        #expect(try budget().spend(.unlock, for: login))
        #expect(try !budget().spend(.unlock, for: login))
    }

    @Test func aMissingItemCountsAsSpent() throws {
        let cli = try budget()
        #expect(!cli.spend(.login, for: login))
        #expect(!cli.spend(.unlock, for: login))
        #expect(store.reads == [account, account])
        #expect(store.writes.isEmpty)
    }

    @Test func anUnreadableItemCountsAsSpent() throws {
        store.items[account] = record(count: 0, approved: 0)
        store.denyRead = true
        #expect(try !budget().spend(.unlock, for: login))
        #expect(store.writes.isEmpty)
        store.denyRead = false
        #expect(try budget().spend(.unlock, for: login))
    }

    @Test func aMalformedItemCountsAsSpent() throws {
        let cli = try budget()
        let otherBoot = "11111111-2222-3333-4444-555555555555"
        let prefix = "v2 \(otherBoot)"
        let bad = [
            "v1 \(otherBoot) 0000000042 0 0", "v2 \(otherBoot.dropLast())Z 0000000042 0 0",
            "\(prefix) 42 0 0", "\(prefix) +000000042 0 0", "\(prefix) 4294967296 0 0",
            "\(prefix) 0000000042 3 0", "\(prefix) 0000000042 0 2", "\(prefix) 0000000042 0 0\n",
            "\(prefix)  0000000042 0 0", "\(prefix) 0000000042 0",
        ].map { Data($0.utf8) } + [Data([0xff]), Data()]
        for bytes in bad {
            store.items[account] = bytes
            #expect(!cli.spend(.unlock, for: login))
            #expect(store.items[account] == bytes)
        }
        #expect(store.reads.count == bad.count)
        #expect(store.writes.isEmpty)
    }

    @Test func anotherBuildsItemCountsAsSpent() throws {
        store.items[olderAccount] = record(count: 0, approved: 0)
        #expect(try !budget().spend(.login, for: login))
        #expect(store.reads == [account])
        #expect(store.writes.isEmpty)
    }

    @Test func aNewLoginIdentityResets() throws {
        let cli = try budget()
        let reboot = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        for identity in [Identity(bootSession: reboot, hostASID: 42), Identity(bootSession: boot, hostASID: 43)] {
            store.items[account] = record(count: 2, approved: 1)
            #expect(cli.spend(.login, for: identity))
            #expect(!cli.spend(.login, for: identity))
            #expect(cli.spend(.unlock, for: identity))
            #expect(!cli.spend(.unlock, for: identity))
        }
    }

    @Test func aClockChangeIsNotANewLogin() throws {
        // Clock and boottime may step. The entire identity the budget receives is
        // the unchanged boot UUID and the ASID from the host's trailer.
        store.items[account] = record(count: 0, approved: 0)
        let cli = try budget()
        #expect(cli.spend(.login, for: login))
        let afterClockStep = Identity(bootSession: boot, hostASID: 42)
        #expect(!cli.spend(.login, for: afterClockStep))
        #expect(store.items[account] == record(count: 1, approved: 0))
    }

    @Test func theSpendIsWrittenBeforeTheDialog() throws {
        store.items[account] = record(count: 0, approved: 0)
        let cli = try budget()
        var atDialog: Data?
        if cli.spend(.login, for: login) { atDialog = store.items[account] }
        #expect(atDialog == record(count: 1, approved: 0))
    }

    @Test func aFailedWriteRaisesNoDialog() throws {
        store.items[account] = record(count: 0, approved: 0)
        store.denyWrite = true
        #expect(try !budget().spend(.login, for: login))
        #expect(store.writes == [account])
        #expect(store.items[account] == record(count: 0, approved: 0))
    }

    @Test func aLoginGrantAfterADeclineRaisesNoDialog() throws {
        store.items[account] = record(count: 0, approved: 0)
        let cli = try budget()
        #expect(cli.spend(.login, for: login))
        #expect(!cli.spend(.login, for: login))
        #expect(store.writes == [account])
    }

    @Test func anUnlockGrantAfterADeclineAsks() throws {
        store.items[account] = record(count: 0, approved: 0)
        let cli = try budget()
        #expect(cli.spend(.login, for: login))
        #expect(cli.spend(.unlock, for: login))
        #expect(store.items[account] == record(count: 2, approved: 0))
    }

    @Test func atMostTwoPerLogin() throws {
        store.items[account] = record(count: 0, approved: 0)
        let cli = try budget()
        // The first grant may have expired before spending.
        #expect(cli.spend(.unlock, for: login))
        #expect(cli.spend(.unlock, for: login))
        #expect(!cli.spend(.unlock, for: login))
        #expect(!cli.spend(.login, for: login))
    }

    @Test func rollingBackTheItemCanBuyAnotherPrompt() throws {
        let cli = try budget()
        let before = record(count: 0, approved: 0)
        store.items[account] = before
        #expect(cli.spend(.login, for: login))
        #expect(!cli.spend(.login, for: login))
        store.items[account] = before
        #expect(cli.spend(.login, for: login))
        #expect(store.items[account] == record(count: 1, approved: 0))
    }

    @Test func anApprovedLoginAsksNoMore() throws {
        store.items[account] = record(count: 0, approved: 0)
        let cli = try budget()
        #expect(cli.spend(.login, for: login))
        #expect(cli.markApproved(for: login))
        #expect(store.items[account] == record(count: 1, approved: 1))
        #expect(try !budget().spend(.unlock, for: login))
        #expect(try !budget().spend(.login, for: login))
    }

    @Test func aTypedStartCountsAsApproved() throws {
        let cli = try budget()
        #expect(cli.recordTypedStart(for: login))
        #expect(store.items[account] == record(count: 0, approved: 1))
        #expect(!cli.spend(.login, for: login))
        #expect(!cli.spend(.unlock, for: login))

        store.items[account] = record(count: 2, approved: 0)
        #expect(cli.recordTypedStart(for: login))
        #expect(store.items[account] == record(count: 2, approved: 1))
    }

    @Test func aConcurrentSpendPreservesTypedApproval() throws {
        store.items[account] = record(count: 0, approved: 0)
        let typed = try budget()
        let loginAsk = try budget()
        store.beforeWrite = { #expect(loginAsk.spend(.login, for: login)) }
        #expect(typed.recordTypedStart(for: login))
        #expect(store.items[account] == record(count: 1, approved: 1))
        #expect(!loginAsk.spend(.unlock, for: login))
    }

    @Test func theTypedStartTakesTheHostsAsid() throws {
        let terminalSession = Identity(bootSession: boot, hostASID: 99)
        store.items[account] = Data("v2 \(boot.uuidString) 0000000099 1 0".utf8)
        let cli = try budget()
        #expect(cli.recordTypedStart(for: login))
        #expect(store.items[account] == record(count: 0, approved: 1))
        #expect(!cli.spend(.unlock, for: login))
        #expect(cli.spend(.login, for: terminalSession))
    }

    @Test func onlyTheInstalledBuildsItemIsRead() throws {
        store.items[account] = record(count: 0, approved: 0)
        store.items[olderAccount] = record(count: 2, approved: 0)
        let older = try budget(ownCLI: olderCLI)
        #expect(!older.spend(.login, for: login))
        #expect(store.reads.isEmpty)
        #expect(try budget().spend(.login, for: login))
        #expect(store.reads == [account])
        #expect(older.recordTypedStart(for: login))
        #expect(store.writes == [account, olderAccount])
        #expect(store.items[olderAccount] == record(count: 2, approved: 1))
        #expect(store.items[account] == record(count: 1, approved: 0))
    }

    @Test func overlappingSpendsCannotBuyTheSameDialog() throws {
        store.items[account] = record(count: 1, approved: 0)
        let first = try budget()
        let second = try budget()
        var otherSpend = false
        store.beforeWrite = { otherSpend = second.spend(.unlock, for: login) }
        #expect(!first.spend(.unlock, for: login))
        #expect(otherSpend)
        #expect(store.items[account] == record(count: 2, approved: 0))
    }
}
