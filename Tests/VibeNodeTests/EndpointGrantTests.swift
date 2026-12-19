import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// Reads with no terminal (the two-node design, "Reads with no terminal (Linux, T3)"): the endpoint's start state is
/// `.granted(trust)` beside `.closed`, read from the root trust file's `reads on`, and a reader passes step 7 only while
/// the file's owner is what Tailscale says now, no account is Tailscale's operator, the Serve entry is exact, the origin
/// isn't retired, and neither a `block` line nor the hint closes its device. These are the design's
/// `ServeGateTests` names for T3; they live here because `ServeGateTests` tests seamless's in-node gate, not the
/// endpoint. An admitted `/ws` is held unanswered (T3b's relay comes later), so a revocation has a live reader to end.
final class EndpointGrantTests: @unchecked Sendable {
    let world: TwoNodeWorld

    init() throws { world = try TwoNodeWorld() }

    /// Whatever endpoint a case left running is stopped, so the world (and its scratch) goes with the case.
    deinit { world.stopAll() }

    private func linuxhost(again: TwoNodeWorld.Linuxhost? = nil) throws -> TwoNodeWorld.Linuxhost {
        try world.linuxhost(again: again) {
            $0.readerHoldSeconds = hangGuard
            $0.recheckSeconds = hangGuard
        }
    }

    /// The endpoint's `readers.state` that `holds`, from a fresh greeting.
    private func report(_ linuxhost: TwoNodeWorld.Linuxhost, _ holds: @escaping (EndpointControl.ReadersReport) -> Bool) async throws -> EndpointControl.ReadersReport? {
        let raw = try EndpointControlTests.Raw(linuxhost.control)
        raw.send(EndpointControlTests.hello)
        return await raw.report(holds)
    }

    /// Sends a closing on a fresh control connection and waits for the report that shows it (`shows`).
    private func closeReads(_ linuxhost: TwoNodeWorld.Linuxhost, _ line: String, shows: @escaping (EndpointControl.ReadersReport) -> Bool) async throws {
        let raw = try EndpointControlTests.Raw(linuxhost.control)
        raw.send(EndpointControlTests.hello)
        _ = await raw.next()
        raw.send(line)
        #expect(await raw.report(shows) != nil, "the report after \(line)")
    }

    @Test func aGrantedStartOpensWithoutTheTerminal() async throws {
        // The helper wrote `reads on` before the endpoint started: no terminal, no page, no control message.
        try world.write(world.linuxTrust(peers: [], reads: true), .linux)
        let linuxhost = try linuxhost()
        let phone = try #require(try await world.reader(from: world.phone, on: linuxhost), "admitted: \(linuxhost.outcomes)")
        defer { Sys.close(phone) }
        #expect(linuxhost.lastDecision?.route == .readerSocket)
        #expect(TwoNodeWorld.isOpen(phone), "held, with nothing answered: no page or data before T3b and T3c")
        let state = try await report(linuxhost) { $0.reads == .on && $0.reading.map(\.id) == [self.world.phone.id] }
        #expect(state?.generation == 1 && state?.reading.first?.name == world.phone.name)
        // Restarted, the file alone opens it again.
        linuxhost.stop(keepListener: true)
        #expect(await offPool { TwoNodeWorld.closedUnread(phone) }, "the endpoint's stop ends its readers")
        let again = try self.linuxhost(again: linuxhost)
        let after = try #require(try await world.reader(from: world.phone, on: again))
        Sys.close(after)
    }

    @Test func anotherOwnerKeepsItClosed() async throws {
        try world.write(world.linuxTrust(peers: [], reads: true), .linux)
        let linuxhost = try linuxhost()
        let phone = try #require(try await world.reader(from: world.phone, on: linuxhost))
        defer { Sys.close(phone) }
        // Tailscale's owner now isn't the file's: the live reader ends and no new one is admitted.
        world.set(status: TwoNodeWorld.status(own: world.linux, peers: [world.mac, world.phone], user: [world.linux.id: 77]), on: .linux)
        await offPool { linuxhost.endpoint.look() }
        #expect(await offPool { TwoNodeWorld.closedUnread(phone) }, "the live reader ended")
        #expect(try await world.reader(from: world.phone, on: linuxhost) == nil)
        #expect(try await report(linuxhost) { $0.reads == .notSetUp && $0.reading.isEmpty } != nil)
        // Tailscale's owner back, then the file's owner changed: closed the same way.
        world.set(status: TwoNodeWorld.status(own: world.linux, peers: [world.mac, world.phone]), on: .linux)
        await offPool { linuxhost.endpoint.look() }
        let again = try #require(try await world.reader(from: world.phone, on: linuxhost), "the owner's again: admitted")
        defer { Sys.close(again) }
        try world.write(world.linuxTrust(generation: 2, peers: [], reads: true, ownerID: 77, ownerLogin: "other@example.test"), .linux)
        await offPool { linuxhost.endpoint.look() }
        #expect(await offPool { TwoNodeWorld.closedUnread(again) })
        #expect(try await world.reader(from: world.phone, on: linuxhost) == nil)
        #expect(try await report(linuxhost) { $0.reads == .notSetUp } != nil)
    }

    @Test func durableReadsOffWinsAcrossARestart() async throws {
        try world.write(world.linuxTrust(peers: [], reads: true), .linux)
        let linuxhost = try linuxhost()
        let phone = try #require(try await world.reader(from: world.phone, on: linuxhost))
        defer { Sys.close(phone) }
        // Turn off from the page: at once, and before the helper has folded it.
        try await closeReads(linuxhost, #"{"kind":"reads.close","all":true}"#) { $0.reads == .off }
        #expect(await offPool { TwoNodeWorld.closedUnread(phone) }, "the live reader ended at once")
        #expect(try await world.reader(from: world.phone, on: linuxhost) == nil)
        #expect(linuxhost.closed(at: .policy, NodeEndpoint.readsOffWords))
        // A restart with the file still saying `reads on`: the hint holds.
        linuxhost.stop(keepListener: true)
        let second = try self.linuxhost(again: linuxhost)
        #expect(try await world.reader(from: world.phone, on: second) == nil)
        #expect(try await report(second) { $0.reads == .off } != nil)
        // The helper folds it (`reads off`, `hint-folded`), the endpoint reloads and prunes, and restarts: still off.
        let folded = try #require(second.endpoint.hint.snapshot.entries.last?.n)
        try world.write(world.linuxTrust(generation: 2, peers: [], reads: false, hintFolded: folded), .linux)
        await offPool { second.endpoint.look() }
        #expect(second.endpoint.hint.snapshot.entries.isEmpty, "pruned at or below hint-folded")
        second.stop(keepListener: true)
        let third = try self.linuxhost(again: second)
        #expect(try await world.reader(from: world.phone, on: third) == nil)
        #expect(try await report(third) { $0.reads == .off && $0.generation == 2 } != nil)
        // Reopening is the helper's alone: `--reads on`.
        try world.write(world.linuxTrust(generation: 3, peers: [], reads: true, hintFolded: folded), .linux)
        await offPool { third.endpoint.look() }
        let reopened = try #require(try await world.reader(from: world.phone, on: third))
        Sys.close(reopened)
    }

    @Test func theHintHoldsNoNodeTrust() async throws {
        try world.write(world.linuxTrust(peers: [world.macPin()], reads: true), .linux)
        let linuxhost = try linuxhost()
        let link = try #require(try world.link(to: linuxhost))
        defer { link.close() }
        #expect(await eventually { linuxhost.admitted == 1 })
        // The pinned Mac asking for the reader's path is a reader there.
        let mac = try #require(try await world.reader(from: world.mac, on: linuxhost))
        defer { Sys.close(mac) }
        try await closeReads(linuxhost, #"{"kind":"reads.close","device":"\#(world.mac.id)"}"#) { [world] in $0.closed == [world.mac.id] }
        #expect(await offPool { TwoNodeWorld.closedUnread(mac) }, "the Mac's reader ended")
        try await closeReads(linuxhost, #"{"kind":"reads.close","all":true}"#) { $0.reads == .off }
        #expect(try await world.reader(from: world.mac, on: linuxhost) == nil)
        // The link stays, the pin stays, and a new link from the closed device is still taken.
        let raw = try EndpointControlTests.Raw(linuxhost.control)
        raw.send(EndpointControlTests.hello)
        _ = await raw.next()
        let line = try #require(await raw.next())
        guard case .peerState(let state)? = EndpointControl.FromEndpoint(line: Data(line.utf8)) else {
            Issue.record("not a peer.state: \(line)")
            return
        }
        #expect(state.reachable && state.peer == world.mac.id && state.generation == 1)
        let second = try #require(try world.link(to: linuxhost))
        defer { second.close() }
        #expect(await eventually { linuxhost.admitted == 2 })
        #expect(linuxhost.endpoint.hint.snapshot.entries.map(\.kind) == [.device(world.mac.id), .off], "reader closures only")
    }

    @Test func anOperatorKeepsItClosed() async throws {
        try world.write(world.linuxTrust(peers: [], reads: true), .linux)
        let linuxhost = try linuxhost()
        let phone = try #require(try await world.reader(from: world.phone, on: linuxhost))
        defer { Sys.close(phone) }
        world.set(prefs: #"{"OperatorUser":"user"}"#)
        await offPool { linuxhost.endpoint.look() }
        #expect(await offPool { TwoNodeWorld.closedUnread(phone) }, "the live reader ended")
        #expect(try await world.reader(from: world.phone, on: linuxhost) == nil)
        #expect(try await report(linuxhost) { $0.reads == .operatorSet && $0.operatorName == "user" } != nil)
        // Cleared (by `sudo tailscale set --operator=`): open again, with no terminal on the endpoint's side.
        world.set(prefs: "{}")
        await offPool { linuxhost.endpoint.look() }
        let again = try #require(try await world.reader(from: world.phone, on: linuxhost))
        Sys.close(again)
    }

    /// The origin's custody, by the root-owned Serve record: the origin published, and never retired.
    /// The seamless reads switch (`SeamlessReads.usersNode`) is off until contract E's flip: then a reader is refused at
    /// step 7 whatever the trust file says, with the same refusal as `reads off`, and the readers' state says off.
    @Test func theReadsSwitchOffRefusesEveryReaderWhateverTheTrustFileSays() async throws {
        #expect(SeamlessReads.usersNode == false, "off until contract E")
        try world.write(world.linuxTrust(peers: [], reads: true), .linux)
        let off = try world.linuxhost {
            $0.reads = SeamlessReads.usersNode
            $0.readerHoldSeconds = hangGuard
        }
        let admitted = try await world.reader(from: world.phone, on: off)
        if let admitted { Sys.close(admitted) }
        #expect(admitted == nil)
        #expect(off.closed(at: .policy, NodeEndpoint.readsOffWords))
        #expect(!off.outcomes.contains { $0.closedAt == nil }, "nothing admitted")
        // The greeting's report, sent at once: what the endpoint says now.
        let state = try await report(off) { _ in true }
        #expect(state?.reads == .off && state?.reading == [], "\(String(describing: state))")
        // The same file with the switch on (the test seam): admitted.
        off.stop(keepListener: true)
        let on = try world.linuxhost(again: off) {
            $0.reads = true
            $0.readerHoldSeconds = hangGuard
        }
        let phone = try #require(try await world.reader(from: world.phone, on: on), "admitted with the switch on: \(on.outcomes)")
        Sys.close(phone)
    }

    /// The low-port rule falls under a live reader: the reader ends, and the readers' state says the origin's custody is
    /// in doubt, not `on`; restored, it is `on` again.
    @Test func aFallenPortRuleReportsCustodyNotOn() async throws {
        try world.write(world.linuxTrust(peers: [], reads: true), .linux)
        let linuxhost = try linuxhost()
        let phone = try #require(try await world.reader(from: world.phone, on: linuxhost))
        defer { Sys.close(phone) }
        world.set(portStart: 80)
        await offPool { linuxhost.endpoint.look() }
        #expect(await offPool { TwoNodeWorld.closedUnread(phone) }, "the live reader ended")
        // The greeting's report, sent at once after the look: what the endpoint says now.
        let fallen = try await report(linuxhost) { _ in true }
        #expect(fallen?.reads == .custody && fallen?.reading == [], "\(String(describing: fallen))")
        world.set(portStart: 1024)
        await offPool { linuxhost.endpoint.look() }
        #expect(try await report(linuxhost) { _ in true }?.reads == .on)
    }

    @Test func aRetiredOriginOrOneInDoubtKeepsItClosed() async throws {
        try world.write(world.linuxTrust(peers: [], reads: true), .linux)
        let linuxhost = try linuxhost()
        let held = try #require(try await world.reader(from: world.phone, on: linuxhost), "admitted on an origin held: \(linuxhost.outcomes)")
        defer { Sys.close(held) }
        world.set(origin: .retired)
        await offPool { linuxhost.endpoint.look() }
        #expect(await offPool { TwoNodeWorld.closedUnread(held) }, "the live reader ended")
        #expect(try await report(linuxhost) { $0.reads == .retired } != nil)
        // At admission too, before any look: the record is read again for each reader.
        world.set(origin: .held)
        await offPool { linuxhost.endpoint.look() }
        world.set(origin: .retired)
        #expect(try await world.reader(from: world.phone, on: linuxhost) == nil)
        #expect(linuxhost.closed(at: .policy, "retired"))
        world.set(origin: .inDoubt("the Serve record can't be read"))
        #expect(try await world.reader(from: world.phone, on: linuxhost) == nil)
        await offPool { linuxhost.endpoint.look() }
        #expect(try await report(linuxhost) { $0.reads == .custody } != nil)
        world.set(origin: .held)
        await offPool { linuxhost.endpoint.look() }
        let phone = try #require(try await world.reader(from: world.phone, on: linuxhost))
        Sys.close(phone)
    }

    @Test func theServeRecordShowsTheOriginsCustody() {
        func custody(_ lines: [String], _ port: UInt16 = 47832) -> OriginCustody {
            EndpointFacts.custody(of: port, history: Data(lines.map { $0 + "\n" }.joined().utf8))
        }
        let published = ["2026-12-02T10:00:00Z snapshot -", "2026-12-02T10:00:01Z chosen 47832", "2026-12-02T10:00:02Z published 47832 127.0.0.1:847"]
        #expect(custody(published) == .held)
        #expect(custody(published + ["2026-12-02T11:00:00Z unhealthy sysctl: the port rule fell", "2026-12-02T11:01:00Z healthy"]) == .held)
        #expect(custody(published + ["2026-12-02T12:00:00Z retired 47832 custody in doubt"]) == .retired)
        #expect(custody(published + ["2026-12-02T12:00:00Z retired 47832 x", "2026-12-02T12:00:01Z published 47832 127.0.0.1:847"]) == .retired,
                "a retired origin is never served again")
        #expect(custody(published, 47833) != .held, "another port was never published")
        #expect(custody(published + ["2026-12-02T12:00:00Z withdrawn 47832 verified by the guard"]) != .held)
        #expect(custody(published + ["2026-12-02T12:00:00Z withdrawn 47832 unverified the guard"]) != .held)
        #expect(custody(published + ["2026-12-02T12:00:00Z adopted 47832"]) != .held, "a line of a kind this build doesn't know")
        #expect(custody(published + ["garbage"]) != .held)
        #expect(custody([]) != .held)
        #expect(EndpointFacts.custody(of: 47832, history: Data([0xFF, 0x0A])) != .held)
        // Unreadable: in doubt.
        if case .held = EndpointFacts.machineCustody(of: 47832, base: world.scratch.url("none").path) { Issue.record("no record is no custody") }
    }
}
