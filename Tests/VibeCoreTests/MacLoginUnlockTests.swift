import Foundation
import Testing
@testable import VibeCore

/// Both routes run synchronously in memory. The start route records exactly the bytes each sender received.
final class LoginAskFixture {
    typealias Ask = MacLoginAsk
    static let vector = Data([
        0x07, 0x01, 0x00, 0x00, 0x00, 0x00, 0x3b, 0x9a, 0xca, 0x00, 0x10, 0x11, 0x12, 0x13, 0x14, 0x15,
        0x16, 0x17, 0x18, 0x19, 0x1a, 0x1b, 0x1c, 0x1d, 0x1e, 0x1f, 0x20, 0x21, 0x22, 0x23, 0x24, 0x25
    ])
    static let installed = build("a", 1)
    static let previous = build("b", 4)
    static func build(_ commit: Character, _ hash: UInt8) -> NodePins.Build {
        .init(commit: String(repeating: commit, count: 40), host: Data(repeating: hash, count: 20),
              server: Data(repeating: hash + 1, count: 20), cli: Data(repeating: hash + 2, count: 20))
    }
    static let key = Data(repeating: 42, count: 32)
    let login = Ask.Identity(bootSession: UUID(), asid: 100042)
    var binding: Data? = vector
    var sender = Ask.Sender(pid: 32, startTicks: 99, sameUser: true, code: .init(cdhash: installed.host, status: 0x10001))
    var recipient: Ask.Sender?
    var jobPID: pid_t? = 32
    var ticks: UInt64? = 99
    var own = installed
    var file = true
    var spendOK = true
    var answer = Platform.Approval.Outcome.approved
    var record = Platform.RecordItemLookup.found(key)
    var now: UInt64 = 1_000_000_000
    var afterSpend: (LoginAskFixture) -> Void = { _ in }
    var afterDialog: (LoginAskFixture) -> Void = { _ in }
    var onPublish: (LoginAskFixture) -> Void = { _ in }
    var uses: [MacRecordKey.Use] = [.open]
    var deliveryOK = true

    var trace: [String] = []
    var loginReplies: [Data?] = []
    var replies: [Data?] = []
    var spentEvent: Ask.Event?
    var dialogEvent: Ask.Event?
    var spentIdentity: Ask.Identity?
    var approvedIdentity: Ask.Identity?

    func seams() -> Ask {
        Ask(listen: { timeout, receive in
            self.trace.append("listen")
            #expect(timeout == 30)
            if let binding = self.binding {
                self.loginReplies.append(receive(.init(binding: binding, sender: self.sender, identity: self.login)))
            }
        }, pins: {
            self.trace.append("pins")
            return [Self.installed, Self.previous]
        }, ownBuild: {
            self.trace.append("own")
            return self.own
        }, recordJobPID: { use, build in
            #expect(use == .open && build == Self.installed)
            self.trace.append("job")
            return self.jobPID
        }, startTicks: { pid in
            self.trace.append("ticks")
            return pid == self.jobPID ? self.ticks : nil
        }, budget: .init(spend: { event, identity in
            self.trace.append("spend")
            self.spentEvent = event
            self.spentIdentity = identity
            self.afterSpend(self)
            return self.spendOK
        }, markApproved: { identity in
            self.trace.append("approved")
            self.approvedIdentity = identity
        }), authenticate: { event, build, timeout in
            #expect(build == Self.installed && timeout == 60)
            self.trace.append("dialog")
            self.dialogEvent = event
            self.afterDialog(self)
            return self.answer
        }, now: {
            self.trace.append("clock")
            return self.now
        }, readRecord: {
            self.trace.append("read")
            return self.record
        }, recordFileExists: {
            self.trace.append("file")
            return self.file
        }, publish: { release in
            self.trace.append("publish")
            self.onPublish(self)
            for use in self.uses {
                let bytes = release(use, self.recipient ?? self.sender)
                self.replies.append(bytes)
                if bytes != nil && self.deliveryOK { self.trace.append("delivered") }
            }
            return self.trace.contains("delivered")
        })
    }

    func run() -> Ask.Outcome { seams().run(enabled: true) }

    func expectNoDialog() {
        #expect(run() == .refused)
        #expect(!trace.contains("dialog"))
        #expect(!trace.contains("read"))
        #expect(!trace.contains("publish"))
        #expect(approvedIdentity == nil)
    }
}

struct MacLoginUnlockTests {
    typealias F = LoginAskFixture

    @Test func noGrantNoDialog() {
        let f = F()
        f.binding = nil
        f.expectNoDialog()
        #expect(f.trace == ["listen"])
    }

    @Test func theBindingDecodesTheVector() throws {
        // A Data slice may have a nonzero startIndex when taken from a wire packet.
        let packet = Data([0xff]) + F.vector
        let binding = try #require(MacLoginAsk.Binding(packet.dropFirst()))
        #expect(binding.event == .login)
        #expect(binding.minted == 1_000_000_000)
        for malformed in [Data(), F.vector.dropLast(), F.vector + Data([0])] {
            #expect(MacLoginAsk.Binding(malformed) == nil)
        }
    }

    @Test func anOpenChallengeOnTheLoginRouteIsNoGrant() {
        let f = F()
        f.binding?[0] = MacRecordKey.Use.open.rawValue
        f.expectNoDialog()
        #expect(f.trace == ["listen"])
    }

    @Test func theLoginRouteAnswersNothing() {
        // Every possible use byte, including .create and the genuine ask.
        for byte in UInt8.min...UInt8.max {
            let f = F()
            f.binding?[0] = byte
            let outcome = f.run()
            #expect(outcome == (byte == 7 ? .released : .refused))
            #expect(f.loginReplies == [nil])
        }
    }

    @Test func theEventComesOnlyFromTheProof() {
        for (byte, event) in [(UInt8(1), MacLoginAsk.Event.login), (2, .unlock)] {
            let f = F()
            f.binding?[1] = byte
            #expect(f.run() == .released)
            #expect(f.spentEvent == event && f.dialogEvent == event)
            #expect(f.spentIdentity == f.login && f.approvedIdentity == f.login)
        }
    }

    @Test func anUnknownEventIsRefused() {
        for byte: UInt8 in [0, 3, 255] {
            let f = F()
            f.binding?[1] = byte
            f.expectNoDialog()
            #expect(f.trace == ["listen"])
        }
    }

    @Test func aProofReadLateRaisesNoDialog() {
        let f = F()
        f.now += 30_000_000_001
        f.expectNoDialog()
        let future = F()
        future.now -= 1
        future.expectNoDialog()
        let edge = F()
        edge.now += 30_000_000_000
        #expect(edge.run() == .released)
    }

    @Test func theFreshnessCheckFollowsTheSpend() {
        let f = F()
        f.afterSpend = { $0.now += 30_000_000_001 }
        f.expectNoDialog()
        #expect(f.trace.suffix(2) == ["spend", "clock"])
    }

    @Test func anApprovalReadLateReleasesNothing() {
        let f = F()
        f.afterDialog = { $0.now += 75_000_000_001 }
        #expect(f.run() == .refused)
        #expect(f.trace.contains("dialog") && !f.trace.contains("read"))
        #expect(f.replies.isEmpty && f.approvedIdentity == nil)
        let edge = F()
        edge.afterDialog = { $0.now += 75_000_000_000 }
        #expect(edge.run() == .released)
    }

    @Test func theJobClosureRefusesAfterTheDeadline() {
        let f = F()
        f.onPublish = { $0.now += 75_000_000_001 }
        #expect(f.run() == .refused)
        #expect(f.trace.contains("read") && f.replies == [nil])
        #expect(f.approvedIdentity == nil)
    }

    @Test func aGrantFromAnotherBuildsHostRefusesAsASwitch() {
        let f = F()
        f.sender.code = .init(cdhash: F.previous.host, status: 0x10001)
        f.expectNoDialog()
        #expect(f.spentEvent == nil)
        for change: (inout MacLoginAsk.Sender) -> Void in [
            { $0.sameUser = false }, { $0.code?.status = 1 }, { $0.code = nil }
        ] {
            let bad = F()
            change(&bad.sender)
            bad.expectNoDialog()
        }
    }

    @Test func aProofFromAnotherPidIsRefused() {
        let f = F()
        f.sender.pid += 1
        f.expectNoDialog()
        let recycled = F()
        recycled.sender.startTicks += 1
        recycled.expectNoDialog()
    }

    @Test func theReleaseGoesOnlyToTheGrantingProcess() {
        for change: (F) -> Void in [
            { $0.recipient?.pid += 1 }, { $0.recipient?.startTicks += 1 },
            { $0.jobPID = 33; $0.recipient?.pid = 33 }, { $0.ticks = 100; $0.recipient?.startTicks = 100 },
            { $0.file = false }, { $0.jobPID = nil }, { $0.ticks = nil }, { $0.recipient?.code?.cdhash = F.previous.host },
            { $0.recipient?.sameUser = false }, { $0.recipient?.code?.status = 1 }
        ] {
            let f = F()
            f.recipient = f.sender
            f.onPublish = change
            #expect(f.run() == .refused)
            #expect(f.replies == [nil] && f.approvedIdentity == nil)
        }
        let f = F()
        f.uses = [.open, .open]
        #expect(f.run() == .released)
        #expect(f.replies == [F.key, nil])
    }

    @Test func theJobClosureRefusesResumeAndEveryHandoverUse() {
        let f = F()
        f.uses = [.resume, .create, .probe, .confirm, .receiver, .open]
        #expect(f.run() == .released)
        #expect(f.replies == [nil, nil, nil, nil, nil, F.key])
    }

    @Test func aCLIOfAnOlderPinnedBuildRaisesNoDialog() {
        let f = F()
        f.own = F.previous
        f.expectNoDialog()
        #expect(f.trace.contains("own") && f.spentEvent == nil)
    }

    @Test func aMissingRecordFileRaisesNoDialog() {
        let f = F()
        f.file = false
        f.expectNoDialog()
        #expect(f.trace.contains("file") && f.spentEvent == nil)
    }

    @Test func theRecordIsReadOnlyAfterApproval() {
        for lookup: Platform.RecordItemLookup in [.absent, .denied, .found(Data()), .found(Data(repeating: 1, count: 33))] {
            let f = F()
            f.record = lookup
            #expect(f.run() == .refused)
            #expect(f.trace.filter { ["dialog", "read", "publish"].contains($0) } == ["dialog", "read"])
            #expect(f.approvedIdentity == nil)
        }
        let f = F()
        #expect(f.run() == .released)
        #expect(f.trace.filter { ["dialog", "read", "publish"].contains($0) } == ["dialog", "read", "publish"])
    }

    @Test func theSpendComesBeforeTheDialog() {
        let f = F()
        #expect(f.run() == .released)
        #expect(f.trace.filter { ["spend", "dialog"].contains($0) } == ["spend", "dialog"])
    }

    @Test func aSpentBudgetRaisesNoDialog() {
        let f = F()
        f.spendOK = false
        f.expectNoDialog()
        #expect(f.trace.last == "spend")
    }

    @Test func aDeclineReleasesNothing() {
        for answer: Platform.Approval.Outcome in [.declined("cancelled"), .declined("timed out"), .unavailable("locked")] {
            let f = F()
            f.answer = answer
            #expect(f.run() == .refused)
            #expect(f.trace.contains("dialog") && !f.trace.contains("read") && !f.trace.contains("publish"))
            #expect(f.replies.isEmpty && f.approvedIdentity == nil)
        }
    }

    @Test func approvedIsWrittenOnlyAfterTheRelease() {
        let noRequest = F()
        noRequest.uses = []
        #expect(noRequest.run() == .refused)
        #expect(noRequest.trace.contains("publish") && noRequest.approvedIdentity == nil)
        let failed = F()
        failed.deliveryOK = false
        #expect(failed.run() == .refused)
        #expect(failed.replies == [F.key] && failed.approvedIdentity == nil)
        let f = F()
        #expect(f.run() == .released)
        #expect(f.trace.suffix(2) == ["delivered", "approved"])
        #expect(f.approvedIdentity == f.login)
    }
}
