import Foundation
import Testing
import VibeCore

struct AwakeWaitTests {
    @Test func aWaitTheMacSleepsThroughGoesOnAtTheWake() async {
        var wall = Date(timeIntervalSinceReferenceDate: 0), awake: TimeInterval = 0, looks = 0
        let time = MacTime(wall: { wall }, awake: { awake })
        let met = await SandboxIsolationTests().eventually(time: time) {
            looks += 1
            awake += 0.05
            if looks == 1 { wall += hangGuard + 1 }
            return looks == 3
        }
        #expect(met, "the sandbox wait gave up after \(looks) looks")
    }

    /// `until` on a `Patience`: a test process frozen past the hang guard between two looks (macOS CI, 2026-11-29: 637 s)
    /// goes on looking at the resume.
    @Test @MainActor func aWaitTheProcessIsFrozenThroughGoesOnAtTheResume() async {
        var awake: TimeInterval = 0, looks = 0
        let time = MacTime(wall: Date.init, awake: { awake })
        let met = await until(time: time) {
            looks += 1
            awake += 0.05
            if looks == 1 { awake += hangGuard + 1 }
            return looks == 3
        }
        #expect(met, "the wait gave up after \(looks) looks")
    }
}
