import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// `network.peer` through the node's requests (the two-node design, "The pages"). **Off** (no `NodeLinkService`: the
/// kill switch), it is answered exactly as a kind this server doesn't take, to the user and to a page alike; with a
/// service, the user's own read gets this node's half of the pinning, a session's process is refused, and asks before
/// a read begins share it (a reload among them makes it one).
@Suite(NodeTraits.linuxOnly, .timeLimit(.minutes(5)))
struct NetworkPeerRequestTests {
    private let scratch = Scratch()
    private static let pin = "node \(String(repeating: "4f1c9a2e7b3d5a60", count: 4)) nHOMEstable22CNTRL linuxhost.tail1234.ts.net"

    /// Linuxhost's service over a pin file and a scratch folder with no trust file and no endpoint: nothing dials.
    private func service() throws -> NodeLinkService {
        let folder = try scratch.shortFolder("peer")
        let pinFile = folder.appendingPathComponent(NodeEndpoint.pinName)
        try Data((Self.pin + "\n").utf8).write(to: pinFile)
        let side = NodeLinkService.Linuxhost(control: folder.appendingPathComponent(NodeEndpoint.controlName).path, pinFile: pinFile.path,
                                            trust: TrustReader(side: .linux, uid: getuid(), base: folder.path, owner: { _, _ in 0 }))
        var config = NodeLinkService.Config(side: .linuxhost(side), sessions: { [] }, codes: { [] })
        config.trustFile = TrustFile.components(side: .linux, uid: getuid()).reduce(folder.path) { $0 + "/" + $1 }
        return NodeLinkService(config)
    }

    private func pageRead(_ world: CardWorld, id: String, kind: String = "network.peer", args: [String: NodeWire.Value] = [:]) async -> NodeWire.Reply {
        await withCheckedContinuation { done in
            world.requests.queue.async {
                world.requests.webRead(NodeWire.Request(id: id, kind: kind, args: args)) { done.resume(returning: $0) }
            }
        }
    }

    @Test func offItIsAKindThisServerDoesNotTake() async throws {
        let world = try await CardWorld.make(scratch)
        defer { world.stop() }
        #expect(world.requests.queue.sync { world.requests.nodeLink == nil })
        let user = try #require(await world.ask("network.peer", action: nil))
        let other = try #require(await world.ask("network.nosuch", action: nil))
        #expect(user.error?.code == NodeWire.Code.unknownKind.rawValue, "\(user)")
        #expect(user.error?.code == other.error?.code)
        #expect(user.error?.message == other.error?.message.replacingOccurrences(of: "network.nosuch", with: "network.peer"), "\(user) \(other)")
        let page = await pageRead(world, id: "p0")
        #expect(page.error?.code == NodeWire.Code.unknownKind.rawValue && page.result == nil, "\(page)")
        #expect(world.requests.queue.sync { world.requests.peerPending == nil })
    }

    @Test func theUsersReadGetsThisNodesHalfAndASessionIsRefused() async throws {
        let world = try await CardWorld.make(scratch)
        defer { world.stop() }
        let link = try service()
        world.requests.queue.sync { world.requests.nodeLink = link }
        let read = await pageRead(world, id: "p1")
        #expect(read.re == "p1" && read.result?["pin"]?.string == Self.pin, "\(read)")
        #expect(read.result?["compare"]?.string?.hasPrefix("compare: 4f1c 9a2e") == true, "\(read)")
        #expect(read.result?["generation"] == nil && read.result?["trust"] == nil && read.result?["peer"] == nil, "no trust file: nobody pinned, no fault: \(read)")
        let reloaded = await pageRead(world, id: "p2", args: ["reload": .bool(true)])
        #expect(reloaded.result?["pin"]?.string == Self.pin, "a reload the endpoint doesn't take still answers: \(reloaded)")
        let bad = await pageRead(world, id: "p3", args: ["reload": .string("yes")])
        #expect(bad.error != nil && bad.result == nil, "\(bad)")
        let user = try #require(await world.ask("network.peer", action: nil))
        #expect(user.result?["pin"]?.string == Self.pin, "the user's terminal: \(user)")
        var session = CardWorld.user
        session.sessionMarker = true
        let refused = try #require(await world.ask("network.peer", action: nil, from: session))
        #expect(refused.error?.code == NodeWire.Code.voice.rawValue, "\(refused)")
    }

    /// Two nodes pinned (linuxhost's): the answer's `peers` holds each one's card in the pins' order, with its own rows
    /// only, and `peer` stays one card, the first. Nobody pinned: an empty list and no `peer`.
    @Test func twoPinnedPeersAnswerTwoCards() async throws {
        let world = try await CardWorld.make(scratch)
        defer { world.stop() }
        let link = try service()
        world.requests.queue.sync { world.requests.nodeLink = link }
        let nobody = await pageRead(world, id: "n")
        #expect(nobody.result?["peers"] == .array([]) && nobody.result?["peer"] == nil, "\(nobody)")

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let mac = try #require(NodePin(fingerprint: String(repeating: "a1", count: 32), stableID: "nMACstable11CNTRL", name: "devbox.tail1234.ts.net"))
        let studio = try #require(NodePin(fingerprint: String(repeating: "b2", count: 32), stableID: "nSTUDIOstable33CNTRL", name: "studio.tail1234.ts.net"))
        for (pin, title) in [(mac, "dark mode"), (studio, "render queue")] {
            #expect(link.store.pin(pin, now: now))
            link.store.linked(pin.stableID, now: now)
            let session = NodeSummary.Source(id: "aaaa1001", title: title, state: .working, activity: 1_799_999_800, kind: .plain)
            link.store.took(NodeSummary.make(seq: 1, sources: [session], mask: { $0 }).summary, from: pin.stableID)
        }
        let both = await pageRead(world, id: "b")
        let cards = try #require(both.result?["peers"]?.array, "\(both)")
        #expect(cards.map { $0["id"]?.string } == [mac.stableID, studio.stableID], "\(cards)")
        #expect(cards.map { $0["name"]?.string } == [mac.name, studio.name], "\(cards)")
        #expect(cards.map { $0["sessions"]?.array?.map { $0["title"]?.string } } == [["dark mode"], ["render queue"]], "each its own rows: \(cards)")
        #expect(both.result?["peer"] == cards.first, "`peer` stays one card, the first: \(both)")

        // One gone (a spoke's store, or a peer unpinned): one card, the same one in both.
        link.store.keep(only: [studio.stableID])
        let one = await pageRead(world, id: "o")
        #expect(one.result?["peers"]?.array?.map { $0["id"]?.string } == [studio.stableID], "\(one)")
        #expect(one.result?["peer"] == one.result?["peers"]?.array?.first, "\(one)")
    }

    @Test func asksBeforeAReadBeginsShareItAndAReloadAmongThemMakesItOne() async throws {
        let world = try await CardWorld.make(scratch)
        defer { world.stop() }
        let link = try service()
        world.requests.queue.sync { world.requests.nodeLink = link }
        // The reads' queue held: both asks are waiting before the one read begins.
        let hold = DispatchSemaphore(value: 0)
        let held = DispatchSemaphore(value: 0)
        world.requests.peerReads.async {
            held.signal()
            hold.wait()
        }
        try #require(await offPool { patiently(held, 60) } == .success)
        async let first = pageRead(world, id: "a")
        #expect(await eventually { world.requests.queue.sync { world.requests.peerPending?.waiting.count == 1 } })
        async let second = pageRead(world, id: "b", args: ["reload": .bool(true)])
        #expect(await eventually { world.requests.queue.sync { world.requests.peerPending?.waiting.count == 2 } })
        #expect(world.requests.queue.sync { world.requests.peerPending?.reload } == true)
        hold.signal()
        let (one, two) = await (first, second)
        #expect(one.re == "a" && two.re == "b")
        #expect(one.result == two.result && one.result?["pin"]?.string == Self.pin, "\(one) \(two)")
        #expect(world.requests.queue.sync { world.requests.peerPending == nil })
    }
}
