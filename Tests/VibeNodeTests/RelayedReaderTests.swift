import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// `ServeMaskTests` and the reader's allowlist, end to end over a relayed stream: a tab on the endpoint's Serve entry,
/// the endpoint's relay, and the user's node real (`RelayedReaders` on a hub, its screen's `serve.reader`, `ServeReader`).
final class RelayedReaderTests: @unchecked Sendable {
    let world: TwoNodeWorld
    let linuxhost: TwoNodeWorld.Linuxhost
    let node: RealNode
    let peer = LinksOnPeer()

    init() throws {
        world = try TwoNodeWorld()
        try world.write(world.linuxTrust(peers: [world.macPin()], reads: true), .linux)
        linuxhost = try world.linuxhost {
            $0.readerHoldSeconds = hangGuard
            $0.recheckSeconds = hangGuard
        }
        let peer = self.peer
        node = try RealNode(linuxhost) { peer.serving($0) }
    }

    deinit {
        node.stop()
        world.stopAll()
    }

    /// A tab from the phone, relayed to the real node, past its `hello`.
    private func tab() async throws -> TwoNodeWorld.Tab {
        let fd = try #require(try await world.reader(from: world.phone, on: linuxhost))
        let tab = try #require(await TwoNodeWorld.tab(fd), "upgraded once the node's stream came")
        let hello = try #require(await tab.next())
        let fields = try #require(NodeWire.decode(NodeWire.Value.self, Data(hello.utf8))?.object, "\(hello)")
        #expect(fields["kind"] == .string("hello"))
        #expect(fields["auth"] == nil && !hello.contains("never-sent"), "a hello's auth is never a reader's: \(hello)")
        #expect(fields["kinds"] == .array(ServeReader.reads.filter { KindSpec.spec($0) != nil }.map(NodeWire.Value.string)), "\(hello)")
        return tab
    }

    /// The tab's messages until one that `holds`.
    private func until(_ tab: TwoNodeWorld.Tab, _ holds: ([String: NodeWire.Value]) -> Bool) async -> [String: NodeWire.Value]? {
        while let text = await tab.next() {
            if let fields = NodeWire.decode(NodeWire.Value.self, Data(text.utf8))?.object, holds(fields) { return fields }
        }
        return nil
    }

    @Test func aSecretInAPushedUpdateIsMaskedOverTheRelay() async throws {
        let tab = try await tab()
        defer { tab.close() }
        #expect(tab.send(#"{"v":1,"id":"1","kind":"subscribe","args":{"sub":"a","collection":"sessions"}}"#))
        #expect(await until(tab) { $0["kind"] == .string("snapshot") && $0["sub"] == .string("a") } != nil)
        node.hub.store.send("s1", .object(["title": .string("pushed \(ServeMaskTests.secret)"), "id": .string("s1")]))
        let delta = try #require(await until(tab) { $0["kind"] == .string("delta") })
        let text = String(decoding: NodeWire.message(NodeWire.Value.object(delta)), as: UTF8.self)
        #expect(!text.contains(ServeMaskTests.secret), "\(text)")
        #expect(text.contains("pushed"), "\(text)")
    }

    /// The pinned peer's card over the relay (the two-node design's T2b): the page asks `network.peer` as Network and
    /// All nodes are shown, again on its timer and when its connection comes back; each answer reaches the tab through
    /// the node's `ServeReader`, projected to the card and masked, and a change to the card comes masked too.
    @Test func aPeersCardChangeIsMaskedOverTheRelay() async throws {
        let tab = try await tab()
        defer { tab.close() }
        peer.answer = ServeMaskTests.peerResult(ServeMaskTests.secret)
        #expect(tab.send(#"{"v":1,"id":"p1","kind":"network.peer","args":{}}"#))
        let first = try #require(await until(tab) { $0["re"] == .string("p1") })
        let firstText = String(decoding: NodeWire.message(NodeWire.Value.object(first)), as: UTF8.self)
        #expect(first["ok"] == .bool(true) && first["result"]?["peer"]?["sessions"]?.array?.first?["title"]?.string?.hasPrefix("deploy with ") == true, "\(firstText)")
        #expect(!firstText.contains(ServeMaskTests.secret) && first["result"]?["pin"] == nil && first["result"]?["needs"] == nil, "\(firstText)")

        // The peer's card changed: a new title, a question waiting; the page's next ask gets it, masked.
        let other = "ghp_" + "Z9y8X7w6V5u4T3s2R1q0P9o8N7m6L5k4J3i2"
        peer.answer = ServeMaskTests.peerResult(other, title: "now rotating")
        #expect(tab.send(#"{"v":1,"id":"p2","kind":"network.peer","args":{}}"#))
        let changed = try #require(await until(tab) { $0["re"] == .string("p2") })
        let changedText = String(decoding: NodeWire.message(NodeWire.Value.object(changed)), as: UTF8.self)
        #expect(changed["result"]?["peer"]?["sessions"]?.array?.first?["title"]?.string?.hasPrefix("now rotating ") == true, "\(changedText)")
        #expect(!changedText.contains(other) && !changedText.contains(ServeMaskTests.secret), "\(changedText)")
        #expect(changed["result"]?["peers"]?.array?.count == 2, "each pinned peer's card, not only one: \(changedText)")
    }

    /// Off (`NodeLinks.usersNode` false, as on the user's nodes), the node's table doesn't hold `network.peer`: a reader
    /// asking it over the relay is answered as any kind the node doesn't take, and its hello never lists it.
    @Test func aPeerReadIsUnknownWhileLinksAreOff() async throws {
        guard !NodeLinks.usersNode else { return }
        let tab = try await tab()
        defer { tab.close() }
        #expect(tab.send(#"{"v":1,"id":"p1","kind":"network.peer","args":{}}"#))
        let reply = try #require(await until(tab) { $0["re"] == .string("p1") })
        #expect(reply["ok"] == .bool(false) && reply["error"]?["code"] == .string(NodeWire.Code.unknownKind.rawValue), "\(reply)")
        #expect(peer.asked == 0, "the screen's table answered it, not the stand-in")
    }

    @Test func aKindOffTheAllowlistIsRefusedOverTheRelay() async throws {
        let tab = try await tab()
        defer { tab.close() }
        for (id, kind) in [("1", "send"), ("2", "term.open"), ("3", "chat.image"), ("4", "settings")] {
            #expect(tab.send(#"{"v":1,"id":"\#(id)","kind":"\#(kind)","args":{"session":"s1","text":"x"}}"#))
            let reply = try #require(await until(tab) { $0["re"] == .string(id) }, "\(kind)")
            #expect(reply["ok"] == .bool(false), "\(kind): \(reply)")
        }
        // A collection outside a reader's reads, under a kind it may ask.
        #expect(tab.send(#"{"v":1,"id":"5","kind":"subscribe","args":{"sub":"e","collection":"errandCards"}}"#))
        let refused = try #require(await until(tab) { $0["re"] == .string("5") })
        #expect(refused["ok"] == .bool(false), "\(refused)")
        // Anything but a request ends the stream, fail closed.
        #expect(tab.send(#"["not","a","request"]"#))
        #expect(await until(tab) { _ in false } == nil)
        #expect(await eventually { self.node.relays.open.isEmpty })
    }

    /// A real snapshot past the browser's 64 KiB reaches the tab whole: the node's frames are capped at the node's
    /// own line, not the listener's.
    @Test func aSnapshotPast64KiBReachesTheTabWhole() async throws {
        let long = String(repeating: "x", count: 1024)
        for index in 0..<120 { node.hub.store.send("s\(index)", .object(["title": .string("\(index) \(long)"), "id": .string("s\(index)")])) }
        try await node.hub.settled(120)
        let tab = try await tab()
        defer { tab.close() }
        #expect(tab.send(#"{"v":1,"id":"1","kind":"subscribe","args":{"sub":"a","collection":"sessions"}}"#))
        let snapshot = try #require(await until(tab) { $0["kind"] == .string("snapshot") })
        let bytes = NodeWire.message(NodeWire.Value.object(snapshot)).count
        #expect(bytes > SocketLinkTransport.mostBytes, "\(bytes) bytes")
        #expect(snapshot["entries"]?.array?.count == 120)
    }

    /// A tab that floods its requests while the hub is busy: the node reads one, handles it, then reads the next, so
    /// the endpoint's one message at a time holds back to the browser; nothing piles on the hub's queue.
    @Test func aFloodOfRequestsWaitsForTheHubNotQueuedOnIt() async throws {
        let tab = try await tab()
        defer { tab.close() }
        let held = DispatchSemaphore(value: 0)
        node.hub.queue.async { held.wait() }
        for index in 0..<50 {
            #expect(tab.send(#"{"v":1,"id":"\#(index)","kind":"subscribe","args":{"sub":"s\#(index)","collection":"sessions"}}"#))
        }
        // The node has read one while the hub is held.
        let readOne = await eventually { self.node.relays.mostUnhandled >= 1 }
        #expect(readOne)
        held.signal()
        #expect(await until(tab) { $0["kind"] == .string("snapshot") && $0["sub"] == .string("s49") } != nil, "every request handled")
        #expect(node.relays.mostUnhandled == 1, "read one at a time, never queued on the hub")
    }

    /// The tab's end ends the node's stream and the hub's connection with it.
    @Test func theTabsEndEndsTheNodesStream() async throws {
        let tab = try await tab()
        #expect(node.relays.open.count == 1)
        tab.close()
        #expect(await eventually { self.node.relays.open.isEmpty })
    }
}

/// The node's requests as they answer `network.peer` while node links are on (`Requests.networkPeer`, a read on the
/// reader's transport): the table holds the kind only then, and this build is off, so the screen would answer it as
/// unknown. With `answer` set, a `network.peer` request the reader let go on is answered with it, on the transport it
/// came on (the node's `ServeReader`, as the hub's requests answer one); every other message, and this one while
/// `answer` is nil, goes to the real screen.
final class LinksOnPeer: @unchecked Sendable {
    private let lock = NSLock()
    private var held: NodeWire.Value?
    private var count = 0

    /// What `network.peer` answers now; nil: the screen's.
    var answer: NodeWire.Value? {
        get { lock.withLock { held } }
        set { lock.withLock { held = newValue } }
    }

    /// How many `network.peer` requests it answered.
    var asked: Int { lock.withLock { count } }

    func serving(_ screen: WebRequestScreen) -> WebSocketHandler { Handler(screen: screen, peer: self) }

    private func take(_ message: Data) -> NodeWire.Reply? {
        guard case .request(let request) = NodeWire.unwrap(message), request.kind == WireKinds.NetworkPeer.kind else { return nil }
        return lock.withLock {
            guard let held else { return nil }
            count += 1
            return NodeWire.Reply(re: request.id, result: held)
        }
    }

    private final class Handler: WebSocketHandler, @unchecked Sendable {
        let screen: WebRequestScreen
        let peer: LinksOnPeer

        init(screen: WebRequestScreen, peer: LinksOnPeer) {
            self.screen = screen
            self.peer = peer
        }

        func opened(_ transport: LiveTransport, rights: LiveRights) { screen.opened(transport, rights: rights) }

        func text(_ message: Data, on transport: LiveTransport) {
            if let reply = peer.take(message) { return transport.send(NodeWire.message(reply)) }
            screen.text(message, on: transport)
        }

        func binary(_ message: Data, on transport: LiveTransport) { screen.binary(message, on: transport) }

        func closed(_ transport: LiveTransport) { screen.closed(transport) }
    }
}
