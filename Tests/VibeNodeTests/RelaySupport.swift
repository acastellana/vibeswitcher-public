import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// The relay's two ends for the tests: a browser's tab on the endpoint's Serve entry (its `/ws`, upgraded once the
/// relay comes) and the user's node, either by hand (`HandNode`: its control connection and the relay streams it opens,
/// to send what a real node wouldn't) or real (`RealNode`: `RelayedReaders` on a real hub, through the screen a
/// relayed reader is served by).
extension TwoNodeWorld {
    /// A tab of the endpoint's page: an admitted `/ws`, answered `101` once the node's stream came. Its messages as a
    /// browser sends them (masked), at most `NodeWire.maxLine` either way so a test can send past the caps.
    final class Tab: @unchecked Sendable {
        let link: SocketLinkTransport
        init(_ link: SocketLinkTransport) { self.link = link }

        /// The next message, or nil at the end (the hang guard is an issue of its own).
        func next(sourceLocation: SourceLocation = #_sourceLocation) async -> String? {
            let got = await offPool { [link] in link.receive(within: hangGuard) }
            switch got {
            case .frame(.text(let text)): return text
            case .frame(.binary): Issue.record("a binary frame", sourceLocation: sourceLocation); return nil
            case .timedOut: Issue.record("no message and no end within the hang guard", sourceLocation: sourceLocation); return nil
            case .closed: return nil
            }
        }

        /// Every message until the end.
        func rest() async -> [String] {
            var all: [String] = []
            while let text = await next() { all.append(text) }
            return all
        }

        func send(_ text: String) -> Bool { link.send(.text(text)) }
        func close() { link.close() }
    }

    /// The endpoint's answer to an admitted `/ws` on `fd`: its head (`HTTP/1.1 101 …`) and the bytes after it.
    static func upgraded(_ fd: Int32) async -> (head: String, rest: [UInt8])? {
        await offPool { () -> (head: String, rest: [UInt8])? in
            var got: [UInt8] = []
            let end: [UInt8] = [13, 10, 13, 10]
            while true {
                if let at = (0...max(0, got.count - 4)).first(where: { got.count >= 4 && Array(got[$0..<$0 + 4]) == end }) {
                    return (String(decoding: got[..<at], as: UTF8.self), Array(got[(at + 4)...]))
                }
                guard got.count < 8192, let chunk = SocketIO.read(fd, upTo: 4096, within: hangGuard), !chunk.isEmpty else { return nil }
                got += chunk
            }
        }
    }

    /// A tab on `fd` (an admitted reader's `/ws`), once its `101` came; nil when the endpoint answered anything else.
    static func tab(_ fd: Int32) async -> Tab? {
        guard let (head, rest) = await upgraded(fd), head.hasPrefix("HTTP/1.1 101 ") else {
            Sys.close(fd)
            return nil
        }
        return Tab(SocketLinkTransport(fd: fd, client: true, rest: rest, receiving: NodeWire.maxLine + 1024, sending: NodeWire.maxLine + 1024))
    }

    /// The node by hand: a greeted control connection, and the relay streams it opens.
    final class HandNode: @unchecked Sendable {
        let control: EndpointControlTests.Raw
        let run: URL

        init(_ linuxhost: Linuxhost) async throws {
            run = linuxhost.run
            control = try EndpointControlTests.Raw(linuxhost.control)
            control.send(EndpointControlTests.hello)
            let hello = await control.next()
            try #require(hello == EndpointControlTests.hello, "greeted: \(hello ?? "nothing")")
        }

        /// The next `relay.wanted` (or `revoke`, with `revokes`), passing over every other message; nil at the end.
        func next(revokes: Bool = false) async -> EndpointControl.FromEndpoint? {
            while let line = await control.anyLine() {
                let message = EndpointControl.FromEndpoint(line: Data(line.utf8))
                switch message {
                case .relayWanted? where !revokes, .revoke? where revokes: return message
                default: continue
                }
            }
            return nil
        }

        /// The next `relay.wanted`'s device and relay id.
        func wanted() async -> (device: String, relay: String)? {
            guard case .relayWanted(let device, let relay)? = await next() else { return nil }
            return (device, relay)
        }

        /// A connection to `relay.sock`, not yet named.
        func dial(sending: Int = NodeWire.maxLine + 1024) throws -> SocketLinkTransport {
            let path = run.appendingPathComponent(NodeEndpoint.relayName).path
            var address = try #require(Platform.Sockets.unixAddress(path))
            let made = Platform.Sockets.makeSocket(type: Platform.Sockets.stream)
            try #require(made >= 0)
            let connected = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Foundation.connect(made, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            guard connected == 0 else {
                Sys.close(made)
                throw Platform.Errno(code: errno)
            }
            return SocketLinkTransport(fd: made, client: true, receiving: NodeWire.maxLine + 1024, sending: sending, writeSeconds: hangGuard)
        }

        /// A relay stream naming `relay`.
        func stream(_ relay: String) throws -> SocketLinkTransport {
            let link = try dial()
            #expect(link.send(.text(EndpointControl.relayNaming(relay))))
            return link
        }
    }

    /// A tab from `device` through `node` by hand: admitted, its relay named, upgraded. With the node's stream.
    func relayedTab(from device: Device, on linuxhost: Linuxhost, node: HandNode) async throws -> (tab: Tab, stream: SocketLinkTransport, relay: String)? {
        guard let fd = try await reader(from: device, on: linuxhost) else { return nil }
        guard let (wanted, relay) = await node.wanted() else {
            Sys.close(fd)
            return nil
        }
        #expect(wanted == device.id)
        let stream = try node.stream(relay)
        guard let tab = await Self.tab(fd) else {
            stream.close()
            return nil
        }
        return (tab, stream, relay)
    }

    /// Whether `stream` (the node's end) ends with nothing more sent to it.
    static func ends(_ stream: SocketLinkTransport) async -> Bool {
        await offPool { () -> Bool in
            if case .closed = stream.receive(within: hangGuard) { return true }
            return false
        }
    }
}

/// The user's node, real: `RelayedReaders` on a hub with one `sessions` stream (`ReaderWorld`'s), through a screen whose
/// every connection is a `serve.reader`, its control connection the node's own client.
final class RealNode: @unchecked Sendable {
    let hub = ReaderWorld()
    let relays: RelayedReaders
    let client: EndpointControlClient
    let screen: WebRequestScreen

    /// `wrap`: what serves the streams, given the screen (the screen itself by default).
    init(_ linuxhost: TwoNodeWorld.Linuxhost, wrap: (WebRequestScreen) -> WebSocketHandler = { $0 }) throws {
        let hub = self.hub
        screen = WebRequestScreen(hub.hub, terminals: false, admissionOf: { _ in RelayedReaders.admission })
        let hello = NodeWire.Value.object([
            "v": .int(1), "kind": .string("hello"), "node": .string("linuxhost"), "epoch": .string("epoch-1"),
            "auth": .object(["token": .string("never-sent")]), "kinds": .array([.string("send")]),
        ])
        relays = RelayedReaders(path: linuxhost.run.appendingPathComponent(NodeEndpoint.relayName).path,
                                serving: .init(handler: wrap(screen), queue: hub.queue, hello: { NodeWire.message(hello) }, codes: hub.codes))
        client = EndpointControlClient(path: linuxhost.control, store: PeerStore(mask: { $0 }), relays: relays)
        try #require(client.start(), "the node's control connection")
    }

    func stop() {
        client.stop()
        relays.stop()
    }
}
