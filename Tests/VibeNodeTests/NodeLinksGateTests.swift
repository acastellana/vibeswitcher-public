import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// The two-node design's kill switch (`NodeLinks.usersNode`, "The kill switch"): constant false on the user's nodes
/// until T1's last commit. Off, `/node` is refused, nothing dials, `network.peer` answers nothing, and the bytes a node
/// sends are today's.
struct NodeLinksGateTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    @Test func offIsByteIdentical() async throws {
        #expect(!NodeLinks.usersNode, "the switch stays off in this part")
        // The node's wire: no kind of the link's is in the tables a node answers by, so `network.peer` is answered as
        // any kind this build doesn't know, byte for byte, and the fixture of the tables is today's.
        let tables = try String(contentsOf: Self.repo.appendingPathComponent("Tests/Fixtures/kind-tables.json"), encoding: .utf8)
        #expect(!tables.contains(#""network.peer""#) && !tables.contains("node.peer"))
        #expect(KindSpec.all.allSatisfy { $0.name != "network.peer" })
        // The endpoint with the build's own switch: `/node` from the pinned Mac, every earlier step passing, is refused.
        let world = try TwoNodeWorld()
        try world.write(world.linuxTrust(peers: [world.macPin()]), .linux)
        let linuxhost = try world.linuxhost { $0.links = NodeLinks.usersNode }
        defer { world.stopAll() }
        try world.write(world.macTrust(peers: [world.linuxPin(fingerprint: linuxhost.endpoint.fingerprint)]), .mac)
        let fd = try world.connect(to: linuxhost, from: world.mac)
        defer { Sys.close(fd) }
        _ = SocketIO.write(fd, NodeLinkUpgrade.request(host: "\(world.linux.name):\(NodeLinks.originPort)", key: "dGhlIHNhbXBsZSBub25jZQ=="))
        #expect(await offPool { TwoNodeWorld.closedUnread(fd) }, "no byte is answered: no 101, no challenge")
        #expect(await eventually { linuxhost.closed(at: .policy, "off in this build") })
        // The dialer with the build's own switch: started, it dials nothing and reads nothing.
        let mac = world.dialer(to: { linuxhost }) { $0.links = NodeLinks.usersNode }
        mac.dialer.start()
        // Nothing to wait for when nothing starts: no thread is what can fail here (the blind check: the counts
        // alone held even if start ignored the switch, its thread not yet running when they were read).
        #expect(!mac.dialer.isStarted, "off, the dialer starts no thread")
        mac.dialer.reload()
        mac.dialer.stop()
        #expect(world.count("dials") == 0 && world.count("mac-whois") == 0 && mac.attempts.all.isEmpty)
        #expect(linuxhost.admitted == 0)
    }

    /// The Serve check still reads seamless 5's entry exactly as before: the backend port is a parameter now, 47831 by
    /// default.
    @Test func theServeCheckOfSeamless5IsUnchanged() {
        let name = "linuxhost.tail1234.ts.net"
        let entry = #"{"TCP":{"47830":{"TCPForward":"127.0.0.1:47831","TerminateTLS":"\#(name)","ProxyProtocol":2}}}"#
        #expect(Tailnet.serveExact(statusJSON: Data(entry.utf8), mode: .tlsTerminatedTCP, name: name) == .exact)
        // The endpoint's entry isn't seamless 5's, and seamless 5's isn't the endpoint's.
        let endpoint = TwoNodeWorld.serving(name, port: NodeLinks.originPort)
        #expect(Tailnet.serveExact(statusJSON: Data(endpoint.utf8), mode: .tlsTerminatedTCP, name: name) != .exact)
        #expect(Tailnet.serveExact(statusJSON: Data(endpoint.utf8), mode: .tlsTerminatedTCP, name: name, port: Int(NodeLinks.originPort),
                                   backendPort: Int(NodeLinks.backendPort)) == .exact)
        #expect(Tailnet.serveExact(statusJSON: Data(entry.utf8), mode: .tlsTerminatedTCP, name: name, port: Int(NodeLinks.originPort),
                                   backendPort: Int(NodeLinks.backendPort)) != .exact)
        // A second route to 847, spelled another way, is still another route.
        let two = #"{"TCP":{"47832":{"TCPForward":"127.0.0.1:847","TerminateTLS":"\#(name)","ProxyProtocol":2},"9000":{"TCPForward":"localhost:0847"}}}"#
        #expect(Tailnet.serveExact(statusJSON: Data(two.utf8), mode: .tlsTerminatedTCP, name: name, port: Int(NodeLinks.originPort),
                                   backendPort: Int(NodeLinks.backendPort)) != .exact)
    }
}

/// `vibeswitcher nodes show` on linuxhost: the endpoint's public pin file, printed as it is with the line to compare.
struct NodesShowTests {
    @Test func theEndpointsPinFileIsPrintedVerbatimWithItsCompareLine() throws {
        let key = NodeKey()
        let pin = try #require(NodePin(fingerprint: key.fingerprint, stableID: "nLinux11CNTRL", name: "linuxhost.tail1234.ts.net"))
        let shown = try #require(NodePin.shown(fileText: pin.line + "\n"))
        let lines = shown.split(separator: "\n").map(String.init)
        #expect(lines.count == 2 && lines[0] == pin.line && lines[1] == pin.compareLine)
        #expect(lines[1].hasPrefix("compare: ") && lines[1].replacingOccurrences(of: " ", with: "").hasSuffix(key.fingerprint))
        // Anything that isn't exactly one pin line is not shown as one.
        for text in [nil, "", pin.line, pin.line + "\n\n", pin.line + " extra\n", "node abc nX y\n", pin.line + "\n" + pin.line + "\n"] {
            #expect(NodePin.shown(fileText: text) == nil)
        }
    }
}
