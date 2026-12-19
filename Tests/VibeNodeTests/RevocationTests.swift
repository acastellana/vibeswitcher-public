import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// Revocation that holds (the two-node design, "Readers: trusted page, relayed data, revocation that holds"): it means
/// exactly three things, the live stream ends, new network reads are refused, and no later frame arrives. What the tab
/// already has is the stated offline limit. (`aCached47830PageGetsNothingNew` is contract C's, where the page exists.)
final class RevocationTests: @unchecked Sendable {
    let world: TwoNodeWorld

    init() throws {
        world = try TwoNodeWorld()
        try world.write(world.linuxTrust(peers: [world.macPin()], reads: true), .linux)
    }

    deinit { world.stopAll() }

    @Test func anOpenTabGetsNothingNew() async throws {
        let linuxhost = try world.linuxhost {
            $0.readerHoldSeconds = hangGuard
            $0.recheckSeconds = hangGuard
        }
        let node = try await TwoNodeWorld.HandNode(linuxhost)
        let (tab, stream, relay) = try #require(try await world.relayedTab(from: world.phone, on: linuxhost, node: node))
        defer { tab.close(); stream.close() }
        #expect(stream.send(.text("before")))
        #expect(await tab.next() == "before")
        // Stop reading from this device, from the page: the endpoint closes the tab at once.
        node.control.send(#"{"kind":"reads.close","device":"\#(world.phone.id)"}"#)
        #expect(await node.next(revokes: true) == .revoke(relay: relay), "told after the browser's side is closed")
        // The node, which kept its stream, sends one more: it never arrives, and the stream is cut.
        _ = stream.send(.text("after"))
        #expect(await tab.rest() == [], "the live stream ends, and no later frame arrives")
        #expect(await TwoNodeWorld.ends(stream))
        // A new read is refused.
        #expect(try await world.reader(from: world.phone, on: linuxhost) == nil)
        #expect(linuxhost.closed(at: .policy, NodeEndpoint.stoppedWords))
    }
}
