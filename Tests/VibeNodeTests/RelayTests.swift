import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// A reader's `/ws`, relayed (the two-node design, "Readers: trusted page, relayed data, revocation that holds"): the
/// endpoint holds the browser's connection and pumps its frames to and from a stream the user's node opens on
/// `relay.sock` for one `relay.wanted`. A revocation, the endpoint's end or a frame past its cap ends both sides; the
/// node's end leaves the page told "linuxhost's node isn't running".
final class RelayTests: @unchecked Sendable {
    let world: TwoNodeWorld

    init() throws {
        world = try TwoNodeWorld()
        try world.write(world.linuxTrust(peers: [world.macPin()], reads: true), .linux)
    }

    deinit { world.stopAll() }

    private func linuxhost(again: TwoNodeWorld.Linuxhost? = nil, _ configure: (inout NodeEndpoint.Config) -> Void = { _ in }) throws -> TwoNodeWorld.Linuxhost {
        try world.linuxhost(again: again) {
            $0.readerHoldSeconds = hangGuard
            $0.recheckSeconds = hangGuard
            configure(&$0)
        }
    }

    @Test func theRelayMessagesAreOneSpellingEach() {
        let made = EndpointControl.relayID()
        #expect(EndpointControl.isRelayID(made) && made != EndpointControl.relayID())
        let relay = "0123456789abcdef0123456789abcdef"
        let messages: [EndpointControl.FromEndpoint] = [.relayWanted(device: "nPhone33CNTRL", relay: relay), .revoke(relay: relay)]
        for message in messages { #expect(EndpointControl.FromEndpoint(line: message.line) == message) }
        #expect(String(decoding: EndpointControl.FromEndpoint.revoke(relay: relay).line, as: UTF8.self) == #"{"kind":"revoke","relay":"\#(relay)"}"#)
        for bad in [#"{"kind":"relay.wanted","relay":"\#(relay)","device":"nPhone33CNTRL"}"#,
                    #"{"kind":"relay.wanted","device":"n\"x","relay":"\#(relay)"}"#,
                    #"{"kind":"relay.wanted","device":"nPhone33CNTRL","relay":"\#(relay.uppercased())"}"#,
                    #"{"kind":"revoke","relay":"\#(relay.dropLast())"}"#,
                    #"{"kind":"revoke","relay":"\#(relay)","device":"nPhone33CNTRL"}"#] {
            #expect(EndpointControl.FromEndpoint(line: Data(bad.utf8)) == nil, "\(bad)")
        }
        #expect(EndpointControl.relayNamed(EndpointControl.relayNaming(relay)) == relay)
        for bad in [#"{"relay":"\#(relay)","kind":"relay"}"#, #" {"kind":"relay","relay":"\#(relay)"}"#,
                    #"{"kind":"relay","relay":"\#(relay)x"}"#, #"{"kind":"relay","relay":"\#(relay.uppercased())"}"#, ""] {
            #expect(EndpointControl.relayNamed(bad) == nil, "\(bad)")
        }
        #expect(NodeLinks.controlVersion >= 3, "relay.wanted and revoke are version 3's (EndpointControlTests pins the version itself)")
    }

    @Test func aRelayedTabCarriesFramesBothWays() async throws {
        let linuxhost = try linuxhost()
        let node = try await TwoNodeWorld.HandNode(linuxhost)
        let (tab, stream, _) = try #require(try await world.relayedTab(from: world.phone, on: linuxhost, node: node))
        defer { tab.close(); stream.close() }
        #expect(stream.send(.text(#"{"v":1,"kind":"hello"}"#)))
        #expect(await tab.next() == #"{"v":1,"kind":"hello"}"#)
        #expect(tab.send(#"{"v":1,"id":"1","kind":"subscribe"}"#))
        let up = await offPool { stream.receive(within: hangGuard) }
        guard case .frame(.text(let text)) = up else { Issue.record("not the tab's message: \(up)"); return }
        #expect(text == #"{"v":1,"id":"1","kind":"subscribe"}"#)
        // A message of the node's past the browser's 64 KiB (a big snapshot) reaches the tab whole. (Big texts stay out
        // of the expectations: a failure would print them whole.)
        let big = String(repeating: "a", count: 200 * 1024)
        let sentBig = stream.send(.text(big))
        #expect(sentBig)
        let gotBig = await tab.next()
        let whole = gotBig == big
        #expect(whole, "\(gotBig?.utf8.count ?? -1) bytes")
    }

    @Test func endpointDeathEndsTheBrowserConnection() async throws {
        let linuxhost = try linuxhost()
        let node = try await TwoNodeWorld.HandNode(linuxhost)
        let (tab, stream, _) = try #require(try await world.relayedTab(from: world.phone, on: linuxhost, node: node))
        defer { tab.close(); stream.close() }
        #expect(stream.send(.text("before")))
        #expect(await tab.next() == "before")
        linuxhost.stop()
        // The browser's connection ends with the endpoint (the node never held it), and so does the node's stream.
        #expect(await tab.next() == nil)
        #expect(await TwoNodeWorld.ends(stream))
    }

    @Test func aBlockClosesARelayedConnectionTheNodeKeepsOpen() async throws {
        let linuxhost = try linuxhost()
        let node = try await TwoNodeWorld.HandNode(linuxhost)
        let (tab, stream, relay) = try #require(try await world.relayedTab(from: world.phone, on: linuxhost, node: node))
        defer { tab.close(); stream.close() }
        let (macTab, macStream, _) = try #require(try await world.relayedTab(from: world.mac, on: linuxhost, node: node))
        defer { macTab.close(); macStream.close() }
        // The helper blocks the phone; the endpoint reloads. The node does nothing and keeps its stream open.
        try world.write(world.linuxTrust(generation: 2, peers: [world.macPin()], reads: true, blocks: [world.phone.id]), .linux)
        await offPool { linuxhost.endpoint.look() }
        #expect(await tab.next() == nil, "the browser's connection ends, nothing more sent")
        #expect(await TwoNodeWorld.ends(stream), "the node's stream is cut too")
        // `revoke` tells the node, after the fact.
        #expect(await node.next(revokes: true) == .revoke(relay: relay))
        // A new read from the phone is refused; the Mac's relayed tab goes on.
        #expect(try await world.reader(from: world.phone, on: linuxhost) == nil)
        #expect(linuxhost.closed(at: .policy, NodeEndpoint.blockedWords))
        #expect(macStream.send(.text("still")))
        #expect(await macTab.next() == "still")
    }

    @Test func aRestartedEndpointAdmitsUnderTheNewPolicy() async throws {
        let linuxhost = try linuxhost()
        let node = try await TwoNodeWorld.HandNode(linuxhost)
        let (tab, stream, _) = try #require(try await world.relayedTab(from: world.phone, on: linuxhost, node: node))
        defer { tab.close(); stream.close() }
        linuxhost.stop(keepListener: true)
        #expect(await tab.next() == nil)
        #expect(await TwoNodeWorld.ends(stream))
        // Updated meanwhile: the phone blocked. The restarted endpoint admits afresh under it.
        try world.write(world.linuxTrust(generation: 2, peers: [world.macPin()], reads: true, blocks: [world.phone.id]), .linux)
        let again = try self.linuxhost(again: linuxhost)
        let node2 = try await TwoNodeWorld.HandNode(again)
        #expect(try await world.reader(from: world.phone, on: again) == nil)
        #expect(again.closed(at: .policy, NodeEndpoint.blockedWords))
        let (macTab, macStream, _) = try #require(try await world.relayedTab(from: world.mac, on: again, node: node2))
        defer { macTab.close(); macStream.close() }
        #expect(macStream.send(.text("after the restart")))
        #expect(await macTab.next() == "after the restart")
    }

    @Test func aRelayIDIsGoodOnce() async throws {
        let linuxhost = try linuxhost()
        let node = try await TwoNodeWorld.HandNode(linuxhost)
        let (tab, stream, relay) = try #require(try await world.relayedTab(from: world.phone, on: linuxhost, node: node))
        defer { tab.close(); stream.close() }
        // Named again: refused, closed, and the first stream untouched.
        let second = try node.stream(relay)
        defer { second.close() }
        #expect(await TwoNodeWorld.ends(second))
        #expect(stream.send(.text("first")))
        #expect(await tab.next() == "first")
        // A relay id no reader was given, and a naming in another spelling: refused.
        let made = try node.stream(EndpointControl.relayID())
        defer { made.close() }
        #expect(await TwoNodeWorld.ends(made))
        let odd = try node.dial()
        defer { odd.close() }
        #expect(odd.send(.text(#"{"relay":"\#(relay)","kind":"relay"}"#)))
        #expect(await TwoNodeWorld.ends(odd))
    }

    @Test func aRelayIDIsGoodForABoundedTime() async throws {
        // The hold is short here: past it, the reader is told the node isn't running and its id is no longer good.
        let linuxhost = try linuxhost { $0.readerHoldSeconds = 0.2 }
        let node = try await TwoNodeWorld.HandNode(linuxhost)
        let fd = try #require(try await world.reader(from: world.phone, on: linuxhost))
        let (_, relay) = try #require(await node.wanted())
        let tab = try #require(await TwoNodeWorld.tab(fd), "answered 101, then told why")
        defer { tab.close() }
        let bye = try #require(await tab.next())
        #expect(bye.contains(NodeEndpoint.nodeDownWords) && bye.contains(#""kind":"bye""#), "\(bye)")
        #expect(await tab.next() == nil)
        #expect(await eventually { linuxhost.outcomes.contains { $0.closedAt == .reader && $0.why == NodeEndpoint.nodeDownWords } })
        let late = try node.stream(relay)
        defer { late.close() }
        #expect(await TwoNodeWorld.ends(late), "a relay id past its time is refused")
    }

    @Test func aRelayConnectionFromAnotherUidIsRefused() async throws {
        let linuxhost = try linuxhost()
        let node = try await TwoNodeWorld.HandNode(linuxhost)
        let fd = try #require(try await world.reader(from: world.phone, on: linuxhost))
        let (_, relay) = try #require(await node.wanted())
        // Another account's connection to `relay.sock`, naming the right id: closed by its credentials, unread.
        // (It may be closed before its naming is written: the send's answer is no check.)
        world.set(controlUID: 1001)
        let other = try node.dial()
        defer { other.close() }
        _ = other.send(.text(EndpointControl.relayNaming(relay)))
        #expect(await TwoNodeWorld.ends(other))
        // The id wasn't spent by it: the owner's stream still takes the reader.
        world.set(controlUID: TwoNodeWorld.linuxUID)
        let stream = try node.stream(relay)
        defer { stream.close() }
        let tab = try #require(await TwoNodeWorld.tab(fd))
        defer { tab.close() }
        #expect(stream.send(.text("owner")))
        #expect(await tab.next() == "owner")
    }

    @Test func aFrameOver64KiBFromTheBrowserClosesTheStream() async throws {
        let linuxhost = try linuxhost()
        let node = try await TwoNodeWorld.HandNode(linuxhost)
        let (tab, stream, _) = try #require(try await world.relayedTab(from: world.phone, on: linuxhost, node: node))
        defer { tab.close(); stream.close() }
        // (Big texts stay out of the expectations: a failure would print them whole.)
        let fits = String(repeating: "b", count: SocketLinkTransport.mostBytes)
        let sent = tab.send(fits)
        #expect(sent)
        let got = await offPool { stream.receive(within: hangGuard) }
        guard case .frame(.text(let text)) = got else { Issue.record("not the tab's message"); return }
        let same = text == fits
        #expect(same, "64 KiB exactly is the browser's most: \(text.utf8.count) bytes came")
        // Past it: the endpoint closes at the frame's head, so the rest of the write may fail.
        _ = tab.send(fits + "b")
        #expect(await TwoNodeWorld.ends(stream), "past it: the node's stream ends, unsent")
        #expect(await tab.next() == nil)
    }

    @Test func aNodeFrameOverTheLineClosesTheStream() async throws {
        let linuxhost = try linuxhost()
        let node = try await TwoNodeWorld.HandNode(linuxhost)
        let (tab, stream, _) = try #require(try await world.relayedTab(from: world.phone, on: linuxhost, node: node))
        defer { tab.close(); stream.close() }
        // The endpoint closes at the frame's head, so the rest of the write may fail. (Kept out of an expectation: a
        // failure would print it whole.)
        _ = stream.send(.text(String(repeating: "n", count: NodeWire.maxLine + 1)))
        let rest = await tab.rest()
        let small = rest.allSatisfy { $0.utf8.count < 1024 }
        #expect(small, "nothing of it reaches the tab: \(rest.map(\.count))")
        #expect(await TwoNodeWorld.ends(stream))
    }

    @Test func binaryAndCloseFramesEndTheStream() async throws {
        let linuxhost = try linuxhost()
        let node = try await TwoNodeWorld.HandNode(linuxhost)
        let (tab, stream, _) = try #require(try await world.relayedTab(from: world.phone, on: linuxhost, node: node))
        defer { tab.close(); stream.close() }
        #expect(tab.link.send(.binary(Data([1, 2, 3]))))
        #expect(await TwoNodeWorld.ends(stream))
        #expect(await tab.next() == nil)
        let (macTab, macStream, _) = try #require(try await world.relayedTab(from: world.mac, on: linuxhost, node: node))
        defer { macTab.close(); macStream.close() }
        #expect(macStream.send(.binary(Data([4]))))
        #expect(await TwoNodeWorld.ends(macStream))
        #expect(await macTab.rest().allSatisfy { $0.contains(NodeEndpoint.nodeDownWords) })
    }

    /// The node's stream ends with the tab open: the page is told why, then closed; a new tab with no node waits its
    /// hold and is told the same.
    @Test func theNodesEndLeavesThePageToldItIsntRunning() async throws {
        let linuxhost = try linuxhost()
        let node = try await TwoNodeWorld.HandNode(linuxhost)
        let (tab, stream, _) = try #require(try await world.relayedTab(from: world.phone, on: linuxhost, node: node))
        defer { tab.close() }
        stream.close()
        let bye = try #require(await tab.next())
        #expect(bye.contains(NodeEndpoint.nodeDownWords), "\(bye)")
        #expect(await tab.next() == nil)
        #expect(await eventually { linuxhost.outcomes.contains { $0.closedAt == .reader && $0.why == NodeEndpoint.nodeDownWords } })
    }

    /// A browser that stops reading stalls its own stream: the endpoint holds one message of it at a time, and closes
    /// both sides once a write has waited `relayWriteSeconds`; the node's stream is cut, never queued into.
    @Test func aSlowBrowserIsClosedNotQueued() async throws {
        let linuxhost = try linuxhost { $0.relayWriteSeconds = 0.5 }
        let node = try await TwoNodeWorld.HandNode(linuxhost)
        let (tab, stream, _) = try #require(try await world.relayedTab(from: world.phone, on: linuxhost, node: node))
        defer { tab.close(); stream.close() }
        // The tab reads nothing; the node sends until its stream is cut.
        let chunk = String(repeating: "s", count: 512 * 1024)
        let sent = await offPool { () -> Int in
            var count = 0
            while stream.send(.text(chunk)) { count += 1 }
            return count
        }
        #expect(sent < 64, "cut, not queued: \(sent) messages of 512 KiB were taken")
        #expect(await TwoNodeWorld.ends(stream))
        #expect(await eventually { linuxhost.outcomes.contains { $0.closedAt == .reader && $0.device == self.world.phone.id } })
    }
}
