import Foundation
import Testing
@testable import VibeCore
@testable import VibeHost

/// A look at the agents' config from a process other than the app (a lead's tool server's gate, the CLI): the host
/// hashes every watched file for it, so on a loaded machine it outlasts a round trip's 5 s. Until 2026-11-30 it had
/// those 5 s (`HostCall.vaultTimeout`) and a merge or a worker's start was refused with "the session host couldn't say
/// whether the agents' config is as sealed (The session host didn't answer in time.)" while the host was still
/// hashing (the server check: NodeAcceptanceTests A15, BranchCodeHostTests' hook merge). Here the host's look is held
/// until the test lets it go, and the round trip's patience is 0.2 s: the look waits for its answer, other requests
/// keep the round trip's.
@Suite(.serialized) struct HostCallLookTests {
    let root = "/Users/you/dev/host-call-look-repo"
    /// The look `LeadVault.checkConfig` asks for (alone: its reads of the record around it are round trips).
    var look: LeadVault.Request { .setGuarded(root: root, hashes: [ConfigSeal.checkKey: "1"]) }

    /// A held reply: `hashLook` marks that it was entered, then waits until the test lets it go (bounded by
    /// `hangGuard`); what the call said, once it returns.
    final class Hold: @unchecked Sendable {
        private let lock = NSLock()
        private var isEntered = false, isReleased = false, outcome: String?
        var entered: Bool { lock.lock(); defer { lock.unlock() }; return isEntered }
        var said: String? { lock.lock(); defer { lock.unlock() }; return outcome }
        func release() { lock.lock(); isReleased = true; lock.unlock() }
        func returned(_ text: String) { lock.lock(); outcome = text; lock.unlock() }
        func look() -> [String: String] {
            lock.lock(); isEntered = true; lock.unlock()
            _ = eventuallyBlocking { self.lock.lock(); defer { self.lock.unlock() }; return self.isReleased }
            return [:]
        }
    }

    @Test func aLookWaitsPastTheRoundTripsPatienceForTheHostsAnswer() async throws {
        let hold = Hold()
        let book = LeadVault.Book()
        book.hashLook = { _, _, _ in hold.look() }
        let host = try TestHost(vault: book)
        let vault = LeadVault.host(socket: host.socket, roundTrip: 0.2)
        defer { hold.release() }
        Thread.detachNewThread { [look] in
            do { _ = try vault.call(look); hold.returned("answered") } catch { hold.returned("\(error)") }
        }
        // The host is hashing: the look is held there.
        #expect(await eventually { hold.entered }, "the host never looked")
        // Ten times the round trip's patience goes by with the look still held: the call is still waiting for it.
        let gaveUp = await eventually(timeout: 2) { hold.said != nil }
        #expect(!gaveUp, "the look gave up while the host was still hashing: \(hold.said ?? "")")
        hold.release()
        #expect(await eventually { hold.said != nil })
        #expect(hold.said?.contains("didn't answer") == false, "\(hold.said ?? "no outcome")")
    }

    /// Anything else keeps the round trip's patience: a host that holds a request ends the call within it, and its
    /// error says at which step it gave up and after how long.
    @Test func otherRequestsKeepTheRoundTripsPatienceAndSayWhereTheyStopped() throws {
        #expect(HostCall.vaultTimeout(for: .whoami(root: root), roundTrip: 0.2, look: 30) == 0.2)
        #expect(HostCall.vaultTimeout(for: .setGuarded(root: root, hashes: [ConfigSeal.checkKey: "1"]), roundTrip: 0.2, look: 30) == 30)
        #expect(HostCall.vaultTimeout(for: .setGuarded(root: root, hashes: [ConfigSeal.runEndKey: "id"]), roundTrip: 0.2, look: 30) == 30)
        #expect(HostCall.vaultTimeout(for: .setGuarded(root: root, hashes: [ConfigSeal.runKey: "id"]), roundTrip: 0.2, look: 30) == 0.2)
        // The hook's 1 s and 1 s stay 1 s; a look never waits less than a round trip.
        #expect(HostCall.vaultTimeout(for: .setGuarded(root: root, hashes: [ConfigSeal.checkKey: "1"]), roundTrip: 1, look: 1) == 1)
        #expect(HostCall.vaultTimeout(for: .setGuarded(root: root, hashes: [ConfigSeal.checkKey: "1"]), roundTrip: 5, look: 1) == 5)
    }

    @Test func aHeldLookStillEndsAtItsOwnPatienceSayingWhereItStopped() async throws {
        let hold = Hold()
        let book = LeadVault.Book()
        book.hashLook = { _, _, _ in hold.look() }
        let host = try TestHost(vault: book)
        defer { hold.release() }
        let vault = LeadVault.host(socket: host.socket, roundTrip: 0.2, look: 0.5)
        let said = await offPool { () -> String in
            do { _ = try vault.call(look); return "answered" } catch { return "\(error)" }
        }
        #expect(said.contains("didn't answer in time (no answer to the request after") && said.contains("of 0.5 s)"), "\(said)")
    }
}
