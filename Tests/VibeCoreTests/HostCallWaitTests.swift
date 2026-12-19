import Foundation
import Testing
@testable import VibeCore

/// How long a vault call waits for the session host (`LeadVault.host`): a look at the agents' config
/// (`LeadVault.Request.isLook`) `HostCall.lookTimeout`, anything else a round trip's `HostCall.vaultTimeout`, every
/// call of the hook's `HostCall.hookTimeout`; and what a call that gave up says. The host is a scratch one
/// (`HeldHost`) holding the replies a test picks until it lets them go: each wait is on a call's own end.
struct HostCallWaitTests {
    let temp = Scratch()

    var folder: URL { temp.url("vault") }

    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
        func set() { lock.lock(); value = true; lock.unlock() }
    }

    /// What `work` threw, as text; "answered" when it didn't.
    static func failure(_ work: @escaping () throws -> Void) async -> String {
        await offPool { () -> String in
            do { try work(); return "answered" } catch { return "\(error)" }
        }
    }

    /// The hook's look gives up at its 1 s, while the host still holds it, and says so.
    @Test func aHooksLookStillGivesUpAtOneSecond() async throws {
        let host = try HeldHost(in: temp, hold: { $0.isLook }, answer: { _ in .guarded([:]) })
        defer { host.release() }
        let hook = LeadVault.host(socket: host.path, roundTrip: HostCall.hookTimeout, look: HostCall.hookTimeout, folder: folder)
        let failed = await Self.failure { _ = try hook.checkConfig(root: "/repo") }
        // The 1 s starts once the hello is sent (`HostCall.exchange`), so it covers the host's welcome as well: on a
        // machine slow enough that the welcome takes that second, the call says so, and the look never went out.
        if failed.contains("(no welcome after ") {
            #expect(failed.contains(" s of 1 s)"), "\(failed)")
            #expect(host.held == 0, "a look sent before the host's welcome")
        } else {
            #expect(failed.contains("(no answer to the request after ") && failed.contains(" s of 1 s)"), "\(failed)")
            // Sent, so the host holds it, even if it reads it only after the call gave up.
            #expect(await eventually { host.held == 1 }, "the look was never sent")
        }
        // Every call of the hook's waits that long (its `HostCall.waitAsTheHook()` at its start).
        #expect(HostCall.hookTimeout == 1)
        let hookSource = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Sources/vibeswitcher-hook/main.swift").standardizedFileURL, encoding: .utf8)
        #expect(hookSource.contains("\nHostCall.waitAsTheHook()\n"))
    }

    /// A request that isn't a look still gives up at a round trip's 5 s, while a look sent before it, held as long,
    /// still waits; let go, the look is answered.
    @Test func anotherVaultRequestStillGivesUpAtFiveSecondsWhileALookWaits() async throws {
        let host = try HeldHost(in: temp, hold: { request in
            if case .guarded = request { return true }
            return request.isLook
        })
        defer { host.release() }
        let vault = LeadVault.host(socket: host.path, folder: folder)
        let lookDone = Flag()
        async let look = Self.failure {
            defer { lookDone.set() }
            try vault.setGuardedSettings([ConfigSeal.checkKey: "1"], root: "/repo")
        }
        #expect(await eventually { host.held == 1 }, "the look was never sent")
        let roundTrip = await Self.failure { _ = try vault.guardedRecord(root: "/repo") }
        // As the hook's look: the 5 s covers the host's welcome too, and a request sent may be read after the call ends.
        if roundTrip.contains("(no welcome after ") {
            #expect(roundTrip.contains(" s of 5 s)"), "\(roundTrip)")
            #expect(host.held == 1, "a round trip sent before the host's welcome")
        } else {
            #expect(roundTrip.contains("(no answer to the request after ") && roundTrip.contains(" s of 5 s)"), "\(roundTrip)")
            #expect(await eventually { host.held == 2 }, "the round trip was never sent")
        }
        #expect(!lookDone.isSet, "the look ended with the round trip")
        host.release()
        #expect(await look == "answered")
    }

    /// Which requests are looks: the lead's or the app's, a branch run's end, the app's own writes; nothing else.
    @Test func looksAreTheRequestsTheHostHashesFor() {
        #expect(LeadVault.Request.setGuarded(root: "/r", hashes: [ConfigSeal.checkKey: "1"]).isLook)
        #expect(LeadVault.Request.setGuarded(root: "/r", hashes: [ConfigSeal.runEndKey: "id"]).isLook)
        #expect(LeadVault.Request.setGuarded(root: "/r", hashes: [ConfigSeal.wroteKey: "x"]).isLook)
        #expect(!LeadVault.Request.setGuarded(root: "/r", hashes: [ConfigSeal.runKey: "id"]).isLook)
        #expect(!LeadVault.Request.setGuarded(root: "/r", hashes: ["test_command": "h"]).isLook)
        #expect(!LeadVault.Request.guarded(root: "/r").isLook)
        #expect(HostCall.lookTimeout == 30 && HostCall.vaultTimeout == 5)
    }

    /// A host freed just before another is made never takes the new one's call. The freed one's accept thread used to
    /// poll its listener's number after the host closed it; the next host's listener got that number, and the stale
    /// thread took its call and closed it unanswered: "closed the connection before its welcome", the look never sent
    /// (v2's CI, run 46968274277, aHooksLookStillGivesUpAtOneSecond beside this suite's other hosts being freed).
    @Test func aFreedHostNeverTakesTheNextHostsCall() async throws {
        for round in 1...20 {
            do { _ = try HeldHost(in: temp, hold: { _ in false }) }
            let host = try HeldHost(in: temp, hold: { _ in false }, answer: { _ in .guarded([:]) })
            let reply = await Self.failure { _ = try HostCall.vault(.guarded(root: "/repo"), socket: host.path, timeout: hangGuard) }
            #expect(reply == "answered", "round \(round): \(reply)")
            withExtendedLifetime(host) {}
        }
    }

    /// A call that gives up names the step it stopped at and how long it waited, of how long it allows.
    @Test func aTimedOutCallSaysWhichStepAndHowLong() async throws {
        #expect(HostCall.timedOut(welcomed: true, waited: 30.04, allowed: 30)
                == "The session host didn't answer in time (no answer to the request after 30.0 s of 30 s).")
        #expect(HostCall.timedOut(welcomed: false, waited: 1.01, allowed: 1)
                == "The session host didn't answer in time (no welcome after 1.0 s of 1 s).")
        #expect(HostCall.timedOut(welcomed: true, waited: 5.26, allowed: 5)
                == "The session host didn't answer in time (no answer to the request after 5.3 s of 5 s).")

        // A host that never says its welcome.
        let mute = try HeldHost(in: temp, welcomes: false, hold: { _ in false })
        // Alive until the call is done: its last use is its path, and a host freed before its accept thread takes the
        // connection closes it unanswered ("closed the connection before its welcome", the merge's full run under load).
        defer { withExtendedLifetime(mute) {} }
        let unwelcomed = await Self.failure { _ = try HostCall.vault(.guarded(root: "/repo"), socket: mute.path, timeout: 1) }
        #expect(unwelcomed.hasPrefix("The session host didn't answer in time (no welcome after ") && unwelcomed.hasSuffix(" s of 1 s)."),
                "\(unwelcomed)")

        // One that welcomes the call and never answers its request.
        let held = try HeldHost(in: temp, hold: { _ in true })
        defer { held.release() }
        let unanswered = await Self.failure { _ = try HostCall.vault(.guarded(root: "/repo"), socket: held.path, timeout: 1) }
        #expect(unanswered.hasPrefix("The session host didn't answer in time (no answer to the request after ")
                && unanswered.hasSuffix(" s of 1 s)."), "\(unanswered)")
    }
}
