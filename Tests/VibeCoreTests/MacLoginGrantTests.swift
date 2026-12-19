import Foundation
import Testing
@testable import VibeCore

struct MacLoginGrantTests {
    private let second: UInt64 = 1_000_000_000
    private let time = Locked<UInt64>(1_000_000_000)
    private let random = Locked<Data?>(Data(0x10...0x25))

    private func host() -> MacLoginGrant {
        MacLoginGrant(continuousNanoseconds: { time.get() }, randomBytes: { random.get() })
    }

    private func enter(_ grant: MacLoginGrant, _ session: MacLoginGrant.Session = .unlocked) -> Bool {
        grant.enterHold(.cold, window: .inside, session: session)
    }

    @Test func noHoldNoGrant() {
        let grant = host()
        #expect(grant.takeForProof(.login) == nil)
        #expect(!grant.observedUnlock(session: .unlocked))
        #expect(grant.takeForProof(.unlock) == nil)

        #expect(enter(grant))
        grant.endHold()
        #expect(grant.takeForProof(.login) == nil)
        time.set(200 * second)
        #expect(!grant.observedUnlock(session: .unlocked))
    }

    @Test func theBindingIsTheVector() {
        let grant = host()
        #expect(enter(grant))
        #expect(grant.takeForProof(.login) == Data([
            0x07, 0x01, 0x00, 0x00, 0x00, 0x00, 0x3b, 0x9a, 0xca, 0x00,
            0x10, 0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17, 0x18, 0x19,
            0x1a, 0x1b, 0x1c, 0x1d, 0x1e, 0x1f, 0x20, 0x21, 0x22, 0x23,
            0x24, 0x25
        ]))
    }

    @Test func theAskByteIsSeven() {
        #expect(MacLoginGrant.askByte == 7)
    }

    @Test func aGrantIsSpentWhenItsProofIsSent() {
        let grant = host()
        #expect(enter(grant))
        let proofs = Locked(0)
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            if grant.takeForProof(.login) != nil { proofs.change { $0 += 1 } }
        }
        #expect(proofs.get() == 1)
        #expect(grant.takeForProof(.login) == nil)
    }

    @Test func anUntakenGrantExpires() {
        // Even near UInt64.max the lifetime is an elapsed interval, without deadline overflow.
        let start = UInt64.max - 30 * second
        time.set(start)
        let before = host()
        let at = host()
        #expect(enter(before))
        #expect(enter(at))
        time.set(UInt64.max - 1)
        #expect(before.takeForProof(.login) != nil)
        time.set(UInt64.max)
        #expect(at.takeForProof(.login) == nil)
    }

    @Test func aNewGrantVoidsTheOld() {
        let grant = host()
        #expect(enter(grant))
        time.set(31 * second)
        random.set(Data(repeating: 0xef, count: 22))
        #expect(grant.observedUnlock(session: .unlocked))
        #expect(grant.takeForProof(.login) == nil)
        #expect(grant.takeForProof(.unlock) == Data([7, 2, 0, 0, 0, 7, 0x37, 0xbe, 0x76, 0]) + Data(repeating: 0xef, count: 22))
        #expect(grant.takeForProof(.unlock) == nil)
    }

    @Test func theGrantsLifeRunsThroughSleep() {
        let grant = host()
        #expect(enter(grant))
        time.set(3_601 * second) // First clock sample after an hour asleep, with no timer callbacks.
        #expect(grant.takeForProof(.login) == nil)
    }

    @Test func atMostTwoGrantsPerHold() {
        let grant = host()
        #expect(enter(grant))
        #expect(!enter(grant))
        #expect(grant.takeForProof(.login) != nil)
        time.set(91 * second)
        #expect(grant.observedUnlock(session: .unlocked))
        #expect(grant.takeForProof(.unlock) != nil)
        time.set(181 * second)
        #expect(!grant.observedUnlock(session: .unlocked))
        #expect(!enter(grant))
        #expect(grant.takeForProof(.unlock) == nil)
    }

    @Test func aHoldOutsideTheLoginWindowMintsNothing() {
        let grant = host()
        #expect(!grant.enterHold(.cold, window: .outside, session: .unlocked))
        #expect(grant.takeForProof(.login) == nil)
        #expect(!enter(grant))
        #expect(!grant.observedUnlock(session: .unlocked))
    }

    @Test func noGrantWhileTheSessionReadsLocked() {
        let grant = host()
        #expect(!enter(grant, .locked))
        #expect(grant.takeForProof(.login) == nil)
        #expect(!grant.observedUnlock(session: .locked))
        #expect(grant.takeForProof(.unlock) == nil)
    }

    @Test func anUnknownSessionReadingMintsNothing() {
        let grant = host()
        #expect(!enter(grant, .unknown))
        #expect(grant.takeForProof(.login) == nil)
        #expect(!grant.observedUnlock(session: .unlocked))

        let locked = host()
        #expect(!enter(locked, .locked))
        #expect(!locked.observedUnlock(session: .unknown))
        #expect(locked.takeForProof(.unlock) == nil)
    }

    @Test func aReplacementImagesHoldMintsNothing() {
        let grant = host()
        #expect(!grant.enterHold(.replacement, window: .inside, session: .unlocked))
        #expect(grant.takeForProof(.login) == nil)
        #expect(!enter(grant))
        #expect(!grant.observedUnlock(session: .unlocked))
    }

    @Test func anUnlockGrantOnlyAfterAMissedAsk() {
        let failed = host()
        let untaken = host()
        let locked = host()
        let opened = host()
        #expect(enter(failed))
        #expect(enter(untaken))
        #expect(!enter(locked, .locked))
        #expect(enter(opened))

        time.set(25 * second)
        #expect(failed.takeForProof(.login) != nil)
        #expect(opened.takeForProof(.login) != nil)
        opened.endHold()
        time.set(31 * second - 1)
        #expect(!untaken.observedUnlock(session: .unlocked))
        time.set(31 * second)
        #expect(untaken.observedUnlock(session: .unlocked))
        #expect(untaken.takeForProof(.unlock) != nil)

        time.set(115 * second - 1) // 90 s from spending, independently of minting.
        #expect(!failed.observedUnlock(session: .unlocked))
        time.set(115 * second)
        #expect(failed.observedUnlock(session: .unlocked))
        #expect(failed.takeForProof(.unlock) != nil)
        #expect(locked.observedUnlock(session: .unlocked))
        #expect(locked.takeForProof(.unlock) != nil)
        #expect(!opened.observedUnlock(session: .unlocked))
    }

    @Test func invalidMintInputsFailClosed() {
        for bytes: Data? in [nil, Data(repeating: 0, count: 21), Data(repeating: 0, count: 23)] {
            random.set(bytes)
            let grant = host()
            #expect(!enter(grant))
            #expect(grant.takeForProof(.login) == nil)
            #expect(!grant.observedUnlock(session: .unlocked))
        }

        random.set(Data(0x10...0x25))
        let grant = host()
        #expect(enter(grant))
        time.set(0)
        #expect(grant.takeForProof(.login) == nil)
        time.set(200 * second)
        #expect(!grant.observedUnlock(session: .unlocked))
        #expect(grant.takeForProof(.login) == nil)
    }
}
