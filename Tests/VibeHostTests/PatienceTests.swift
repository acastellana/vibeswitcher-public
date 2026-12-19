import Foundation
import Testing
import VibeCore

/// `Patience` (TestSupport.swift): a hang guard spent only by the time a wait spends waiting. A test process frozen
/// for ten minutes (macOS CI, 2026-11-29) resumed every wait in the same instant, and a wait on a deadline gave up
/// before what it waited on had run; one on a `Patience` is charged a second at most for the freeze.
struct PatienceTests {
    /// A clock the test moves: awake seconds.
    final class Clock: @unchecked Sendable {
        var now: TimeInterval = 1_000
    }

    @Test func aFreezeCostsASecondAtMost() {
        let clock = Clock()
        var patience = Patience(30, time: MacTime(wall: Date.init, awake: { clock.now }))
        let first = patience.lasts()
        #expect(first)
        clock.now += 637
        let resumed = patience.lasts()
        #expect(resumed, "a 637 s freeze spent the patience: \(patience.left) left")
        #expect(patience.left >= 29 - 0.001)
    }

    @Test func looksSpendItAndItEnds() {
        let clock = Clock()
        var patience = Patience(1, time: MacTime(wall: Date.init, awake: { clock.now }))
        var looks = 0
        while patience.lasts() {
            looks += 1
            clock.now += 0.25
        }
        #expect(looks == 4)
        let after = patience.lasts()
        #expect(!after)
    }

    @Test func aClockThatGoesBackChargesNothing() {
        let clock = Clock()
        var patience = Patience(1, time: MacTime(wall: Date.init, awake: { clock.now }))
        clock.now -= 50
        let back = patience.lasts()
        #expect(back)
        #expect(patience.left == 1)
    }

    /// `ready(_:)` says a descriptor has input as soon as it has, and gives up once the patience is out.
    @Test func readyWaitsForInputAndEnds() throws {
        var pair: [Int32] = [-1, -1]
        try #require(pipe(&pair) == 0)
        defer { close(pair[0]); close(pair[1]) }
        var short = Patience(0.2)
        let early = short.ready(pair[0])
        #expect(!early, "nothing written, yet ready")
        var byte: UInt8 = 1
        #expect(write(pair[1], &byte, 1) == 1)
        var patience = Patience()
        let written = patience.ready(pair[0])
        #expect(written)
    }

    /// `wait(on:)` ends as soon as the condition's state holds, and gives up once the patience is out.
    @Test func waitOnAConditionEnds() {
        let condition = NSCondition()
        var patience = Patience(0.2)
        condition.lock()
        var slices = 0
        while patience.wait(on: condition) { slices += 1 }
        condition.unlock()
        #expect(slices >= 1)
        #expect(patience.left <= 0)
    }

    /// `eventually` built on it: a freeze longer than the hang guard between two looks, and the wait goes on at the resume.
    @Test func aWaitTheProcessIsFrozenThroughGoesOnAtTheResume() async {
        var awake: TimeInterval = 0, looks = 0
        let time = MacTime(wall: Date.init, awake: { awake })
        let met = await eventually(time: time) {
            looks += 1
            awake += 0.05
            if looks == 1 { awake += hangGuard + 1 }
            return looks == 3
        }
        #expect(met, "the wait gave up after \(looks) looks")
    }
}
