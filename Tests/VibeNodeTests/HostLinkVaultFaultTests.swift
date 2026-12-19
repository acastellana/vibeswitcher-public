import Foundation
import Testing
import VibeCore
import VibeNode

/// The server's link to its host with its vault calls broken while the link itself lives (2026-12-05, 17 hours: every
/// fresh connection a vault call made was closed before the host answered it, every state change "not recorded in the
/// host's vault", `stop` included). A stand-in host (`StubHost`) answers as a host does, then drops each vault call's
/// connection unanswered, as the live node's did; the link's clock is the test's. The link must say it is broken once
/// the calls have all failed for its window (and at least its count of them), so the server exits and its host starts a
/// fresh one; a fault that an answer follows, a short burst, and a slow host must not. Mac and Linux.
@Suite(.timeLimit(.minutes(5)))
struct HostLinkVaultFaultTests {
    let scratch = Scratch()

    struct Rig {
        let stub: StubHost
        let link: HostLink
        let clock: ManualClock
        let broken: Locked<[String]>
    }

    func rig() async throws -> Rig {
        let stub = try StubHost(scratch)
        stub.keepsRecord = true
        // One clock for the watch's window and the link's reads of the vault after a fault (`Timing.vaultProbe`):
        // moving it fires each read due.
        let clock = ManualClock()
        var timing = HostLink.Timing()
        timing.now = { clock.now }
        timing.vaultProbe = clock.schedule
        let link = HostLink(dialer: stub.dialer, root: scratch.url("link-root"), queue: DispatchQueue(label: "engine"), timing: timing, sweep: { _ in })
        let broken = Locked<[String]>([])
        link.onVaultBroken = { why in broken.mutate { $0.append(why) } }
        link.start()
        try #require(await eventually { link.queue.sync { link.state == .connected } }, "the link was never welcomed")
        return Rig(stub: stub, link: link, clock: clock, broken: broken)
    }

    /// One state change's record, as `Requests` asks it: true when the host answered it (kept or refused).
    func record(_ link: HostLink) async -> Bool {
        await offPool { (try? link.vaultV2.recordUserAction(UUID().uuidString.lowercased(), kind: "set", subject: nil, digest: "d")) != nil }
    }

    /// The host drops every vault call's connection unanswered from some point on, the link welcomed throughout: past
    /// the window and the count, the link says it is broken, once, naming why; before either, it doesn't.
    @Test func vaultCallsThatAllFailPastTheWindowBreakTheLink() async throws {
        let rig = try await rig()
        defer { rig.stub.quit() }
        #expect(await record(rig.link), "the host answered nothing before the break")
        rig.stub.dropsVault = true
        // Three calls inside the window: not yet. The link's own connection stays welcomed meanwhile, as on the Mac.
        for _ in 0..<3 {
            #expect(await record(rig.link) == false)
            rig.clock.advance(5)
        }
        #expect(rig.broken.value.isEmpty, "broken inside the window: \(rig.broken.value)")
        // Nor does status say it can't record (review N1: a stop then would unload what a retry would have recorded).
        #expect(rig.link.vaultCalls.unanswered == nil, "\(String(describing: rig.link.vaultCalls.unanswered))")
        #expect(rig.link.queue.sync { rig.link.state == .connected })
        // Past the window: the next failing call breaks it, status says so, and later ones say nothing more.
        rig.clock.advance(20)
        #expect(await record(rig.link) == false)
        #expect(rig.link.vaultCalls.unanswered?.contains("none answered") == true, "\(String(describing: rig.link.vaultCalls.unanswered))")
        let told = await eventually(timeout: 30) { !rig.broken.value.isEmpty }
        #expect(told, "the link never said it was broken")
        #expect(rig.broken.value.first?.contains("answered none of this server's last") == true, "\(rig.broken.value)")
        #expect(await record(rig.link) == false)
        rig.clock.advance(60)
        #expect(await record(rig.link) == false)
        #expect(rig.broken.value.count == 1, "\(rig.broken.value)")
    }

    /// Faults with an answer between them, or two faults however long apart, never break the link; a host that answers
    /// again clears what `status` says.
    @Test func anAnswerBetweenFaultsOrTooFewOfThemKeepTheLink() async throws {
        let rig = try await rig()
        defer { rig.stub.quit() }
        let failing = Locked(true)
        rig.stub.onRecord = { _ in failing.value ? .unanswered : .keep }
        for _ in 0..<2 {
            #expect(await record(rig.link) == false)
            rig.clock.advance(40)
        }
        #expect(rig.broken.value.isEmpty, "two faults broke it: \(rig.broken.value)")
        #expect(rig.link.vaultCalls.unanswered == nil, "two faults said in status as a server that can't record")
        failing.value = false
        #expect(await record(rig.link))
        #expect(rig.link.vaultCalls.unanswered == nil)
        failing.value = true
        for _ in 0..<3 {
            #expect(await record(rig.link) == false)
            rig.clock.advance(14)
        }
        #expect(rig.broken.value.isEmpty, "a fresh streak inside its window broke it: \(rig.broken.value)")
    }

    /// Faults while the link itself was lost and welcomed again (a switch's handover, a host restarting) are the host
    /// going and coming back, which the link follows itself: the watch starts again at the new welcome, and only a
    /// streak after it, past its window, breaks the link.
    @Test func aNewWelcomeStartsTheWatchAgain() async throws {
        let rig = try await rig()
        defer { rig.stub.quit() }
        rig.stub.dropsVault = true
        // Short of the first read (10 s on): only these calls count.
        for _ in 0..<3 {
            #expect(await record(rig.link) == false)
            rig.clock.advance(3)
        }
        func hellos() -> Int { rig.stub.requests.filter { if case .hello = $0 { return true }; return false }.count }
        let before = hellos()
        rig.stub.dropConnections()
        #expect(await eventually { hellos() > before && rig.link.queue.sync { rig.link.state == .connected } }, "the link never came back")
        #expect(rig.link.vaultCalls.current == nil, "the streak outlived the new welcome")
        // One more fault past the old streak's window: a streak of one, not broken.
        #expect(await record(rig.link) == false)
        #expect(rig.broken.value.isEmpty, "\(rig.broken.value)")
        // The new streak past its own window and count: broken.
        for _ in 0..<3 {
            rig.clock.advance(15)
            #expect(await record(rig.link) == false)
        }
        #expect(await eventually(timeout: 30) { rig.broken.value.count == 1 }, "\(rig.broken.value)")
    }

    /// One state change that fails and none after it (a quiet node: 2026-12-05's stretch overnight): the link reads the
    /// vault itself every `vaultProbeEvery`, so the window and the count are reached with no other call, and the link
    /// is broken; a read that is answered ends the reads.
    @Test func aSingleFailedCallIsFollowedByReadsThatBreakTheLink() async throws {
        let rig = try await rig()
        defer { rig.stub.quit() }
        rig.stub.dropsVault = true
        #expect(await record(rig.link) == false)
        for step in 1...3 {
            // Each read is armed on the test's clock once the call before it failed: moved only then.
            #expect(await eventually { rig.clock.armed.count >= step }, "read \(step) was never armed")
            rig.clock.advance(10)
            #expect(await eventually { (rig.link.vaultCalls.current?.calls ?? 0) > step || !rig.broken.value.isEmpty },
                    "read \(step) never came: \(String(describing: rig.link.vaultCalls.current))")
        }
        #expect(await eventually { rig.broken.value.count == 1 }, "never broken by its own reads: \(String(describing: rig.link.vaultCalls.current))")
        // Answered again: the reads stop with the streak.
        let other = try await self.rig()
        defer { other.stub.quit() }
        other.stub.dropsVault = true
        #expect(await record(other.link) == false)
        other.stub.dropsVault = false
        #expect(await eventually { other.clock.armed.count >= 1 })
        other.clock.advance(10)
        #expect(await eventually { other.link.vaultCalls.current == nil }, "an answered read didn't end the streak")
        other.clock.advance(60)
        #expect(other.broken.value.isEmpty)
    }

    /// The watch's own rules: a slow call neither counts nor clears, a refusal as no one counts.
    @Test func slowCallsNeitherCountNorClearAndNoOnesRefusalCounts() {
        let clock = ManualClock()
        let watch = VaultCallWatch(window: 30, calls: 3, now: { clock.now })
        let told = Locked<[String]>([])
        watch.onBroken = { why in told.mutate { $0.append(why) } }
        watch.record(.fault("closed"))
        clock.advance(31)
        watch.record(.slow)
        watch.record(.slow)
        #expect(told.value.isEmpty && watch.current?.calls == 1)
        watch.record(.fault("closed"))
        #expect(told.value.isEmpty)
        watch.record(.fault("no one"))
        #expect(told.value.count == 1 && told.value[0].contains("(no one)"), "\(told.value)")
    }
}
