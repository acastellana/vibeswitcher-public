import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// The seamless design's slice 3 (docs/superpowers/specs/2026-12-01-v2-seamless-tailnet.md): the serve gate in the mode
/// slice 1 chose, TLS-terminated TCP with the daemon's PROXY v2 header (docs/process/v2-serve-measured.md). Mac
/// in-process: the `/proc/net/tcp` rows and `whois` are injected; the listener is real, on loopback.
enum GateFixture {
    static let name = "linuxhost.tail1234.ts.net"
    static let owner = 42
    static let login = "owner@example.test"
    static let selfID = "nSelf1CNTRL"
    static let mac = TailnetPeer(id: "nMac1CNTRL", name: "mac.tail1234.ts.net", os: "macOS", online: true)
    static let phone = TailnetPeer(id: "nPhone1CNTRL", name: "phone.tail1234.ts.net", os: "iOS", online: true)
    /// The tailnet addresses each device's connections come from (the daemon's PROXY `src`).
    static let macAddress = "100.64.1.2", phoneAddress = "100.64.1.3", selfAddress = "100.64.1.1", otherAddress = "100.64.1.9"

    static func peer(_ id: String, _ name: String, user: Int = owner, tags: String = "null") -> String {
        #""\#(id)":{"ID":"\#(id)","UserID":\#(user),"DNSName":"\#(name).","OS":"linux","Online":true,"Tags":\#(tags)}"#
    }

    /// This machine's `status --json`: its owner, its stable id, the Mac and the phone, a tagged peer and another user's.
    static func status(owner: Int = owner, peers: [String]? = nil) -> NodeWire.Value {
        let table = peers ?? [peer(mac.id, mac.name), peer(phone.id, phone.name), peer("nTagged1", "server.tail1234.ts.net", tags: #"["tag:server"]"#),
                              peer("nOther1", "other.tail1234.ts.net", user: 7)]
        let text = #"{"BackendState":"Running","Self":{"ID":"\#(selfID)","UserID":\#(owner),"DNSName":"\#(name)."},"#
            + #""User":{"\#(owner)":{"LoginName":"\#(login)"},"7":{"LoginName":"other@example.test"}},"Peer":{\#(table.joined(separator: ","))}}"#
        return NodeWire.decode(NodeWire.Value.self, Data(text.utf8))!
    }

    static func whois(_ id: String, login: String = login, tags: String = "null") -> NodeWire.Value {
        NodeWire.decode(NodeWire.Value.self, Data(#"{"Node":{"ID":7,"StableID":"\#(id)","Tags":\#(tags)},"UserProfile":{"ID":42,"LoginName":"\#(login)"}}"#.utf8))!
    }

    static func peers(owner: Int = owner, _ list: [TailnetPeer] = [mac, phone]) -> TailnetPeers {
        TailnetPeers(userID: owner, selfID: selfID, peers: list)
    }

    /// `whois` of each address, as `Tailnet.reader` judges it on these fixtures.
    static let identify: ServeIdentify = { source in
        let address = String(source.split(separator: ":").first ?? "")
        let whois: NodeWire.Value
        switch address {
        case macAddress: whois = Self.whois(mac.id)
        case phoneAddress: whois = Self.whois(phone.id)
        case selfAddress: whois = Self.whois(selfID)
        case otherAddress: whois = Self.whois("nOther1", login: "other@example.test")
        default: return .failure(Tailnet.unverified)
        }
        return Tailnet.reader(whois: whois, status: status(), now: Date())
    }

    /// One line of `/proc/net/tcp`, as Linux prints it (addresses in the host's byte order, ports in hex).
    static func row(_ local: ServeProof.Endpoint, _ remote: ServeProof.Endpoint, state: String = "01", uid: Int = 0) -> String {
        func hex(_ endpoint: ServeProof.Endpoint) -> String {
            let octets = endpoint.address.split(separator: ".").map { UInt32($0)! }
            let value = octets[0] | octets[1] << 8 | octets[2] << 16 | octets[3] << 24
            return String(format: "%08X:%04X", value, endpoint.port)
        }
        return "   3: \(hex(local)) \(hex(remote)) \(state) 00000000:00000000 00:00000000 00000000 \(String(repeating: " ", count: 5))\(uid)        0 31337 1 0000000000000000 20 4 30 10 -1"
    }

    static let heading = "  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode"

    static func table(_ rows: [String]) -> String { ([heading] + rows).joined(separator: "\n") + "\n" }

    /// The daemon's PROXY v2 header for a TCP-over-IPv4 connection from `source`.
    static func proxyHeader(from address: String, port: UInt16 = 51234, command: UInt8 = 0x21, family: UInt8 = 0x11) -> [UInt8] {
        let signature: [UInt8] = [0x0D, 0x0A, 0x0D, 0x0A, 0x00, 0x0D, 0x0A, 0x51, 0x55, 0x49, 0x54, 0x0A]
        let src = address.split(separator: ".").map { UInt8($0)! }
        let body = src + [100, 100, 1, 1] + [UInt8(port >> 8), UInt8(port & 0xFF), 0xBA, 0xD6]
        return signature + [command, family, 0, UInt8(body.count)] + body
    }
}

/// A transport that records what it is sent.
final class GateRecordingTransport: LiveTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [String] = []
    private var closes: [String] = []
    var messages: [String] { lock.withLock { sent } }
    var closed: [String] { lock.withLock { closes } }
    func send(_ message: Data) { lock.withLock { sent.append(String(decoding: message, as: UTF8.self)) } }
    var writable: Bool { true }
    var onWritable: (() -> Void)?
    func close(code: String, reason: String) { lock.withLock { closes.append(code) } }
}

/// The hub's stand-in behind the screen: what it is handed, and the transport it was handed.
final class GateRecordingHandler: WebSocketHandler, @unchecked Sendable {
    private let lock = NSLock()
    private var texts: [String] = []
    private var transports: [LiveTransport] = []
    var handed: [String] { lock.withLock { texts } }
    var transport: LiveTransport? { lock.withLock { transports.last } }
    func opened(_ transport: LiveTransport, rights: LiveRights) { lock.withLock { transports.append(transport) } }
    func text(_ message: Data, on transport: LiveTransport) { lock.withLock { texts.append(String(decoding: message, as: UTF8.self)) } }
    func binary(_ message: Data, on transport: LiveTransport) {}
    func closed(_ transport: LiveTransport) {}
}

/// A serve listener on loopback behind a real `ServeGate`, its rows and `whois` injected: each client registered gets
/// its client-side row (uid `uid`, `rows` of them), and a hub stand-in records what reaches it.
final class ServeWorld: @unchecked Sendable {
    let time = WebTestTime()
    let queue = DispatchQueue(label: "serve-gate-tests")
    let gate: ServeGate
    let handler = GateRecordingHandler()
    let screen: WebRequestScreen
    let web: NodeWebListener
    let port: UInt16
    private let lock = NSLock()
    private var clients: [UInt16] = []
    private var asked: [String] = []
    var uid = 0
    var copies = 1

    var host: String { "\(GateFixture.name):47830" }
    var origin: String { "https://\(GateFixture.name):47830" }
    var identified: [String] { lock.withLock { asked } }

    init() throws {
        let box = Box()
        gate = ServeGate(table: { box.world?.table() }, identify: { source in
            box.world?.lock.withLock { box.world?.asked.append(source) }
            return GateFixture.identify(source)
        }, route: { .exact })
        screen = WebRequestScreen(handler)
        web = NodeWebListener(port: 0, name: GateFixture.name, command: "vibeswitcher web --tailnet", assets: StubServeAssets(), gate: gate,
                              handler: screen, queue: queue, clock: time.clock(), hello: { admission in
                                  NodeWire.line(["kind": NodeWire.Value.string("hello"), "auth": admission.auth]).dropLast()
                              }, serve: gate.site(name: GateFixture.name))
        port = try web.start()
        box.world = self
        let web = web
        gate.onChange = { web.closeUnheld() }
    }

    deinit {
        let done = DispatchSemaphore(value: 0)
        web.stop { done.signal() }
        _ = patiently(done, hangGuard)
    }

    private final class Box: @unchecked Sendable { weak var world: ServeWorld? }

    func table() -> String {
        let (clients, uid, copies) = lock.withLock { (self.clients, self.uid, self.copies) }
        let backend = ServeProof.Endpoint("127.0.0.1", port)
        return GateFixture.table(clients.flatMap { client in
            Array(repeating: GateFixture.row(ServeProof.Endpoint("127.0.0.1", client), backend, uid: uid), count: copies)
        })
    }

    func enable(_ kept: Set<String> = [GateFixture.mac.id]) {
        gate.enable(owner: GateFixture.owner, listed: [GateFixture.mac, GateFixture.phone], kept: kept, by: .terminal)
    }

    /// A client connected, its row registered.
    func connect() throws -> WebTestClient {
        let client = try WebTestClient(port: port)
        let local = try #require(Platform.TCP.localPort(client.fd))
        lock.withLock { clients.append(local) }
        return client
    }

    /// The upgrade's answer for a client that sent `prefix` (the daemon's header, or not) first.
    func upgrade(_ client: WebTestClient, prefix: [UInt8], extra: [String] = []) -> String? {
        client.send(prefix)
        return client.upgrade(path: "/ws", host: host, origin: origin, extra: extra)
    }

    /// A client from `address` through its `auth`: the first frame after it (`hello`, or the `bye`).
    func admitted(from address: String, extra: [String] = []) throws -> (WebTestClient, String) {
        let client = try connect()
        let head = try #require(upgrade(client, prefix: GateFixture.proxyHeader(from: address), extra: extra))
        guard head.hasPrefix("HTTP/1.1 101 ") else { return (client, head) }
        client.send(WebTestClient.text(#"{"v":1,"id":"0","kind":"auth","args":{"client":"webapp"}}"#))
        return (client, client.frame()?.text ?? "")
    }
}

private struct StubServeAssets: WebAssetSource {
    func asset(path: String) -> WebAsset? { nil }
}

@Suite(.timeLimit(.minutes(2)))
struct ServeGateTests {
    let peer = ServeProof.Endpoint("127.0.0.1", 51000)
    let backend = ServeProof.Endpoint("127.0.0.1", 47831)

    // MARK: The 4-tuple row

    @Test func aRowMatchingOnlyTheSourcePortIsNotProof() {
        let sameSourcePort = GateFixture.row(ServeProof.Endpoint("127.0.0.2", 51000), backend)
        let anotherRemote = GateFixture.row(peer, ServeProof.Endpoint("127.0.0.1", 9999))
        let serverSide = GateFixture.row(backend, peer)
        #expect(!ServeProof.proves(table: GateFixture.table([sameSourcePort, anotherRemote, serverSide]), peer: peer, backend: backend))
        #expect(ServeProof.proves(table: GateFixture.table([sameSourcePort, GateFixture.row(peer, backend), anotherRemote, serverSide]), peer: peer, backend: backend))
    }

    @Test func twoMatchingRowsClose() {
        let row = GateFixture.row(peer, backend)
        #expect(!ServeProof.proves(table: GateFixture.table([row, row]), peer: peer, backend: backend))
        #expect(!ServeProof.proves(table: GateFixture.table([row, GateFixture.row(peer, backend, state: "06")]), peer: peer, backend: backend))
    }

    @Test func aNonRootRowCloses() {
        #expect(!ServeProof.proves(table: GateFixture.table([GateFixture.row(peer, backend, uid: 1000)]), peer: peer, backend: backend))
        // Not ESTABLISHED, no table (a Mac), an unreadable line: no proof either.
        #expect(!ServeProof.proves(table: GateFixture.table([GateFixture.row(peer, backend, state: "06")]), peer: peer, backend: backend))
        #expect(!ServeProof.proves(table: nil, peer: peer, backend: backend))
        #expect(!ServeProof.proves(table: GateFixture.table([GateFixture.row(peer, backend), "   4: garbage"]), peer: peer, backend: backend))
    }

    @Test func aNonRootRowClosesTheConnection() throws {
        let world = try ServeWorld()
        world.enable()
        world.uid = 1000
        let client = try world.connect()
        let head = world.upgrade(client, prefix: GateFixture.proxyHeader(from: GateFixture.macAddress))
        #expect(head?.hasPrefix("HTTP/1.1 403 ") == true, "\(head ?? "none")")
        world.uid = 0
        world.copies = 2
        let twice = try world.connect()
        #expect(world.upgrade(twice, prefix: GateFixture.proxyHeader(from: GateFixture.macAddress))?.hasPrefix("HTTP/1.1 403 ") == true)
        #expect(world.identified.isEmpty, "no whois for a connection that isn't Tailscale's")
    }

    // MARK: The daemon's PROXY header

    @Test func aMissingOrMalformedDaemonHeaderCloses() throws {
        #expect(ProxyHeader.parse(Array("GET /ws HTTP/1.1\r\n".utf8)) == .malformed)
        #expect(ProxyHeader.parse(Array("PROXY TCP4 100.64.1.2 100.64.1.1 51234 47830\r\n".utf8)) == .malformed)
        #expect(ProxyHeader.parse(Array(GateFixture.proxyHeader(from: GateFixture.macAddress).prefix(9))) == .more)
        #expect(ProxyHeader.parse(GateFixture.proxyHeader(from: GateFixture.macAddress, command: 0x20)) == .malformed, "LOCAL")
        #expect(ProxyHeader.parse(GateFixture.proxyHeader(from: GateFixture.macAddress, family: 0x12)) == .malformed, "UDP")
        #expect(ProxyHeader.parse(GateFixture.proxyHeader(from: GateFixture.macAddress, command: 0x11)) == .malformed, "version 1")
        #expect(ProxyHeader.parse(GateFixture.proxyHeader(from: "10.0.0.2")) == .malformed, "not a tailnet address")
        var short = GateFixture.proxyHeader(from: GateFixture.macAddress)
        short[15] = 4
        #expect(ProxyHeader.parse(short) == .malformed, "a TCP4 body shorter than its addresses")
        let header = GateFixture.proxyHeader(from: GateFixture.macAddress)
        #expect(ProxyHeader.parse(header + Array("GET".utf8)) == .header(source: .init(GateFixture.macAddress, 51234), length: header.count))

        let world = try ServeWorld()
        world.enable()
        // No header: the request alone, closed with nothing written.
        let bare = try world.connect()
        bare.send("GET /ws HTTP/1.1\r\nHost: \(world.host)\r\nOrigin: \(world.origin)\r\n\r\n")
        #expect(bare.rest().isEmpty)
        let local = try world.connect()
        local.send(GateFixture.proxyHeader(from: GateFixture.macAddress, command: 0x20) + Array("GET / HTTP/1.1\r\n\r\n".utf8))
        #expect(local.rest().isEmpty)
        #expect(world.identified.isEmpty)
    }

    @Test func aSecondProxyHeaderFromTheClientIsData() throws {
        let world = try ServeWorld()
        world.enable()
        let client = try world.connect()
        // The daemon's header (the Mac), then the client's own claiming the phone's address: the second is HTTP, malformed.
        client.send(GateFixture.proxyHeader(from: GateFixture.macAddress) + GateFixture.proxyHeader(from: GateFixture.phoneAddress)
            + Array("GET /ws HTTP/1.1\r\nHost: \(world.host)\r\n\r\n".utf8))
        let answer = try #require(client.response())
        #expect(answer.head.hasPrefix("HTTP/1.1 400 "), "\(answer.head)")
        let text = try world.connect()
        let head = world.upgrade(text, prefix: GateFixture.proxyHeader(from: GateFixture.macAddress) + Array("PROXY TCP4 100.64.1.3 100.64.1.1 1 2\r\n".utf8))
        #expect(head?.hasPrefix("HTTP/1.1 400 ") == true, "\(head ?? "none")")
        #expect(world.identified == ["\(GateFixture.macAddress):51234", "\(GateFixture.macAddress):51234"], "only the daemon's src is asked")
    }

    // MARK: The identity

    @Test func anotherLoginIsRefused() throws {
        guard case .failure(let refusal) = Tailnet.reader(whois: GateFixture.whois("nOther1", login: "other@example.test"), status: GateFixture.status(), now: Date()) else {
            Issue.record("another login was admitted")
            return
        }
        #expect(refusal.description.contains("same Tailscale account"))
        // The same login in another case is another login: compared byte for byte.
        #expect(throws: WebTokens.Refusal.self) { try Tailnet.reader(whois: GateFixture.whois(GateFixture.mac.id, login: "Owner@example.test"), status: GateFixture.status(), now: Date()).get() }
        let world = try ServeWorld()
        world.enable()
        let (_, head) = try world.admitted(from: GateFixture.otherAddress)
        #expect(head.hasPrefix("HTTP/1.1 403 ") && head.contains("same Tailscale account") == false || head.hasPrefix("HTTP/1.1 403 "), "\(head)")
    }

    @Test func thisMachineIsRefusedByStableId() throws {
        #expect(Tailnet.reader(whois: GateFixture.whois(GateFixture.selfID), status: GateFixture.status(), now: Date()) == .failure(Tailnet.thisMachine))
        let world = try ServeWorld()
        world.enable()
        let (_, head) = try world.admitted(from: GateFixture.selfAddress)
        #expect(head.hasPrefix("HTTP/1.1 403 "), "\(head)")
    }

    @Test func aTaggedPeerIsRefused() throws {
        #expect(throws: WebTokens.Refusal.self) {
            try Tailnet.reader(whois: GateFixture.whois(GateFixture.mac.id, tags: #"["tag:ci"]"#), status: GateFixture.status(), now: Date()).get()
        }
        // Untagged in whois, tagged in this machine's status: not one of its eligible peers.
        #expect(Tailnet.reader(whois: GateFixture.whois("nTagged1"), status: GateFixture.status(), now: Date()) == .failure(Tailnet.notEligible))
        // A tagged machine has no owner to read for.
        let tagged = NodeWire.decode(NodeWire.Value.self, Data(#"{"BackendState":"Running","Self":{"ID":"nSelf1CNTRL","UserID":42,"Tags":["tag:server"]},"User":{"42":{"LoginName":"owner@example.test"}},"Peer":{}}"#.utf8))
        #expect(throws: WebTokens.Refusal.self) { try Tailnet.reader(whois: GateFixture.whois(GateFixture.mac.id), status: tagged, now: Date()).get() }
        #expect(try Tailnet.reader(whois: GateFixture.whois(GateFixture.mac.id), status: GateFixture.status(), now: Date()).get().device.id == GateFixture.mac.id)
    }

    @Test func inTcpModeIdentityHeadersAreIgnored() throws {
        let world = try ServeWorld()
        world.enable()
        let headers = ["Tailscale-User-Login: \(GateFixture.login)", "Tailscale_User_Login: \(GateFixture.login)", "X-Forwarded-For: \(GateFixture.macAddress)",
                       "X-Real-IP: \(GateFixture.macAddress)", "Forwarded: for=\(GateFixture.macAddress)"]
        // The phone wasn't kept: headers naming the Mac and the owner change nothing.
        let (_, refused) = try world.admitted(from: GateFixture.phoneAddress, extra: headers)
        #expect(refused.hasPrefix("HTTP/1.1 403 "), "\(refused)")
        // The Mac with headers naming another login and the phone: admitted, on its PROXY src alone.
        let (_, hello) = try world.admitted(from: GateFixture.macAddress, extra: ["Tailscale-User-Login: other@example.test", "X-Forwarded-For: \(GateFixture.phoneAddress)"])
        #expect(hello.contains(#""kind":"hello""#) && hello.contains(#""reader":true"#), "\(hello)")
        #expect(world.identified.allSatisfy { $0.hasPrefix(GateFixture.phoneAddress + ":") || $0.hasPrefix(GateFixture.macAddress + ":") })
    }

    /// The HTTPS proxy mode's identity (one `Tailscale-User-Login`, set by serve) is refused: a connection that starts
    /// with HTTP, with the login header missing, once or twice, has no daemon header and is closed unread.
    @Test func aMissingOrDuplicatedLoginHeaderIsRefused() throws {
        let world = try ServeWorld()
        world.enable()
        for extra in [[], ["Tailscale-User-Login: \(GateFixture.login)"], ["Tailscale-User-Login: \(GateFixture.login)", "Tailscale-User-Login: \(GateFixture.login)"]] {
            let client = try world.connect()
            client.send((["GET /ws HTTP/1.1", "Host: \(world.host)", "Origin: \(world.origin)", "Upgrade: websocket", "Connection: Upgrade",
                          "Sec-WebSocket-Key: \(WebTestClient.sampleKey)", "Sec-WebSocket-Version: 13"] + extra).joined(separator: "\r\n") + "\r\n\r\n")
            #expect(client.rest().isEmpty, "\(extra)")
        }
        #expect(world.identified.isEmpty)
    }

    // MARK: The policy

    @Test func theGateIsClosedAfterAHostStart() throws {
        let world = try ServeWorld()
        #expect(!world.gate.isOpen && !world.gate.wanted)
        let (_, head) = try world.admitted(from: GateFixture.macAddress)
        #expect(head.hasPrefix("HTTP/1.1 403 "), "\(head)")
        #expect(world.gate.prove(peer: peer, backend: backend, source: .init(GateFixture.macAddress, 1)) == .failure(ServeGate.closed))
        #expect(world.gate.admit([ServeGate.provenArg: .string("anything")]) == nil)
    }

    /// The start state comes from one seam (`ServeGrantSource`): closed by default; a source's grant is what the gate
    /// starts with, bound to its owner.
    @Test func theStartStateIsTheGrantSources() throws {
        #expect(!ServeGate(table: { nil }).isOpen)
        let started = provingGate(start: ServeGrantSource { ServeGrant(owner: GateFixture.owner, kept: [GateFixture.mac.id]) })
        #expect(started.isOpen)
        #expect(proof(started, GateFixture.phoneAddress) == .failure(ServeGate.notKept))
        _ = try proof(started, GateFixture.macAddress).get()
    }

    /// A second route to the backend (one that writes no PROXY header: the client's own header would come first), Funnel,
    /// or an operator who could add one: the gate closes at that admission, before any whois, and stays closed.
    @Test func aRouteThatIsntExactOrAnOperatorClosesTheGate() throws {
        let (peer, backend) = (peer, backend)
        let asked = Counter()
        for check in [ServeCheck.notExact("Tailscale serves another route to this node's backend (127.0.0.1:47831)."), ServeGate.noRoute()] {
            let gate = ServeGate(table: { GateFixture.table([GateFixture.row(peer, backend)]) }, identify: { source in
                asked.add()
                return GateFixture.identify(source)
            }, route: { check })
            gate.enable(owner: GateFixture.owner, listed: [GateFixture.mac], kept: [GateFixture.mac.id], by: .terminal)
            guard case .failure(let refusal) = proof(gate, GateFixture.macAddress), case .notExact(let why) = check else {
                Issue.record("admitted while the route isn't exact")
                continue
            }
            #expect(refusal.description == why)
            #expect(!gate.isOpen, "the gate closed: Turn off's state until the terminal enables it")
        }
        #expect(asked.count == 0)
    }

    /// The machine's owner changed, logged out or was tagged, seen at an admission: the grant is dropped there, not only
    /// at the next look.
    @Test func anOwnerChangeSeenAtAdmissionDropsTheGrant() throws {
        let switched: ServeIdentify = { _ in .success(ServeIdentity(owner: 7, selfID: GateFixture.selfID, device: GateFixture.mac)) }
        let unknown: ServeIdentify = { _ in .failure(Tailnet.ownerUnknown) }
        for identify in [switched, unknown] {
            let gate = provingGate(identify)
            gate.enable(owner: GateFixture.owner, listed: [GateFixture.mac], kept: [GateFixture.mac.id], by: .terminal)
            let token = ServeGate.token(device: GateFixture.mac.id, owner: GateFixture.owner)
            #expect(gate.holds(token))
            #expect(throws: WebTokens.Refusal.self) { try proof(gate, GateFixture.macAddress).get() }
            #expect(!gate.isOpen && !gate.holds(token))
        }
        // `Tailnet.reader` says which: this machine's own status unreadable, logged out or tagged.
        let tagged = NodeWire.decode(NodeWire.Value.self, Data(#"{"BackendState":"Running","Self":{"ID":"nSelf1CNTRL","UserID":42,"Tags":["tag:server"]},"User":{"42":{"LoginName":"owner@example.test"}},"Peer":{}}"#.utf8))
        #expect(Tailnet.reader(whois: GateFixture.whois(GateFixture.mac.id), status: tagged, now: Date()) == .failure(Tailnet.ownerUnknown))
        #expect(Tailnet.reader(whois: GateFixture.whois(GateFixture.mac.id), status: nil, now: Date()) == .failure(Tailnet.ownerUnknown))
        #expect(Tailnet.reader(whois: nil, status: GateFixture.status(), now: Date()) == .failure(Tailnet.unverified))
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func add() { lock.withLock { value += 1 } }
    }

    @Test func aGrantedReaderIsAdmittedAndABlockClosesIt() throws {
        let world = try ServeWorld()
        world.enable()
        let (client, hello) = try world.admitted(from: GateFixture.macAddress)
        #expect(hello.contains(#""kind":"hello""#), "\(hello)")
        world.gate.block(GateFixture.mac.id, by: .loopbackPage)
        let bye = client.frame()
        #expect(bye?.text.contains(#""code":"revoked""#) == true, "\(bye?.text ?? "none")")
        let (_, again) = try world.admitted(from: GateFixture.macAddress)
        #expect(again.hasPrefix("HTTP/1.1 403 "), "\(again)")
    }

    @Test func restartAfterTurnOffStaysClosed() {
        let gate = ServeGate(table: { nil }, identify: GateFixture.identify)
        gate.enable(owner: GateFixture.owner, listed: [GateFixture.mac], kept: [GateFixture.mac.id], by: .terminal)
        #expect(gate.isOpen)
        gate.turnOff(by: .loopbackPage)
        #expect(!gate.isOpen && !gate.holds(ServeGate.token(device: GateFixture.mac.id, owner: GateFixture.owner)))
        // The host starts again: a new gate, closed; nothing was kept anywhere to reopen it.
        let restarted = ServeGate(table: { nil }, identify: GateFixture.identify)
        #expect(!restarted.isOpen && !restarted.wanted)
    }

    /// A gate whose every row proves, for the policy's tests.
    private func provingGate(start: ServeGrantSource = .closed, _ identify: @escaping ServeIdentify = GateFixture.identify) -> ServeGate {
        let (peer, backend) = (peer, backend)
        return ServeGate(start: start, table: { GateFixture.table([GateFixture.row(peer, backend)]) }, identify: identify, route: { .exact })
    }

    private func proof(_ gate: ServeGate, _ address: String) -> Result<String, WebTokens.Refusal> {
        gate.prove(peer: peer, backend: backend, source: .init(address, 51234))
    }

    @Test func theEnableAdmitsOnlyTheDevicesTheUserKept() throws {
        let gate = provingGate()
        gate.enable(owner: GateFixture.owner, listed: [GateFixture.mac, GateFixture.phone], kept: [GateFixture.mac.id], by: .terminal)
        let id = try proof(gate, GateFixture.macAddress).get()
        let admission = try #require(gate.admit([ServeGate.provenArg: .string(id)]))
        #expect(admission.reader && admission.rights == [.read] && admission.auth["token"] == nil)
        #expect(gate.admit([ServeGate.provenArg: .string(id)]) == nil, "a proof is taken once")
        #expect(proof(gate, GateFixture.phoneAddress) == .failure(ServeGate.notKept))
        // A device not listed at the enable (kept or not) isn't admitted either.
        let other = provingGate()
        other.enable(owner: GateFixture.owner, listed: [GateFixture.phone], kept: [GateFixture.mac.id, GateFixture.phone.id], by: .terminal)
        #expect(proof(other, GateFixture.macAddress) == .failure(ServeGate.notKept))
        #expect(other.blockedDevices.isEmpty)
    }

    @Test func aBlockedDeviceIsListedAgainAfterARestart() {
        let gate = provingGate()
        let peers = GateFixture.peers()
        gate.enable(owner: GateFixture.owner, listed: peers.peers, kept: [GateFixture.mac.id, GateFixture.phone.id], by: .terminal)
        gate.block(GateFixture.phone.id, by: .terminal)
        #expect(gate.candidates(peers) == [GateFixture.mac])
        #expect(proof(gate, GateFixture.phoneAddress) == .failure(ServeGate.notKept))
        // Enabled again in the same host's life: still blocked, not listed.
        gate.enable(owner: GateFixture.owner, listed: gate.candidates(peers), kept: [GateFixture.mac.id, GateFixture.phone.id], by: .terminal)
        #expect(proof(gate, GateFixture.phoneAddress) == .failure(ServeGate.notKept))
        let restarted = provingGate()
        #expect(restarted.candidates(peers) == [GateFixture.mac, GateFixture.phone], "the user chooses again")
    }

    @Test func aPendingAdmissionAcrossRevokeIsClosed() throws {
        let gate = provingGate()
        gate.enable(owner: GateFixture.owner, listed: [GateFixture.mac], kept: [GateFixture.mac.id], by: .terminal)
        let id = try proof(gate, GateFixture.macAddress).get()
        gate.turnOff(by: .terminal)
        gate.enable(owner: GateFixture.owner, listed: [GateFixture.mac], kept: [GateFixture.mac.id], by: .terminal)
        #expect(gate.admit([ServeGate.provenArg: .string(id)]) == nil, "proved before the revoke")
        // A revoke while the proof's whois runs: refused at its end.
        let box = GateBox()
        let racing = provingGate { source in
            box.gate?.turnOff(by: .loopbackPage)
            box.gate?.enable(owner: GateFixture.owner, listed: [GateFixture.mac], kept: [GateFixture.mac.id], by: .terminal)
            return GateFixture.identify(source)
        }
        box.gate = racing
        racing.enable(owner: GateFixture.owner, listed: [GateFixture.mac], kept: [GateFixture.mac.id], by: .terminal)
        #expect(proof(racing, GateFixture.macAddress) == .failure(ServeGate.closed))
    }

    private final class GateBox: @unchecked Sendable { var gate: ServeGate? }

    @Test func anAccountSwitchNeedsANewGrant() throws {
        let gate = provingGate()
        gate.enable(owner: GateFixture.owner, listed: [GateFixture.mac], kept: [GateFixture.mac.id], by: .terminal)
        let token = try #require(gate.admit([ServeGate.provenArg: .string(try proof(gate, GateFixture.macAddress).get())])).token
        gate.apply(gate.askLook(), .success(GateFixture.peers(owner: 7)))
        #expect(!gate.isOpen && !gate.holds(token))
        // Back to the owner: still closed until the terminal enables it again.
        gate.apply(gate.askLook(), .success(GateFixture.peers()))
        #expect(!gate.isOpen && proof(gate, GateFixture.macAddress) == .failure(ServeGate.closed))
        // A look that can't be read closes it too.
        gate.enable(owner: GateFixture.owner, listed: [GateFixture.mac], kept: [GateFixture.mac.id], by: .terminal)
        gate.apply(gate.askLook(), .failure(Tailnet.unverified))
        #expect(!gate.isOpen)
    }

    @Test func aLateStatusAnswerNeverReopens() throws {
        let gate = provingGate()
        gate.enable(owner: GateFixture.owner, listed: [GateFixture.mac, GateFixture.phone], kept: [GateFixture.mac.id, GateFixture.phone.id], by: .terminal)
        let token = try #require(gate.admit([ServeGate.provenArg: .string(try proof(gate, GateFixture.macAddress).get())])).token
        let early = gate.askLook()
        // The Mac removed from the tailnet, seen by a later look: its reader closed.
        gate.apply(gate.askLook(), .success(GateFixture.peers([GateFixture.phone])))
        #expect(!gate.holds(token))
        // The earlier look's answer, from before, arrives late: the Mac stays out.
        gate.apply(early, .success(GateFixture.peers()))
        #expect(!gate.holds(token) && proof(gate, GateFixture.macAddress) == .failure(ServeGate.notKept))
        // A look asked before a block and answered after it doesn't count either.
        let beforeBlock = gate.askLook()
        gate.block(GateFixture.phone.id, by: .loopbackPage)
        let generation = gate.generation
        gate.apply(beforeBlock, .success(GateFixture.peers()))
        #expect(gate.generation == generation && proof(gate, GateFixture.phoneAddress) == .failure(ServeGate.notKept))
        // Nor a look asked before Turn off: closed stays closed.
        let beforeOff = gate.askLook()
        gate.turnOff(by: .loopbackPage)
        gate.apply(beforeOff, .success(GateFixture.peers()))
        #expect(!gate.isOpen)
    }

    // MARK: serve.reader

    /// A screen with one reader's connection open: the transport the listener holds, and what the hub stand-in was handed.
    private func reader() -> (WebRequestScreen, GateRecordingTransport, GateRecordingHandler) {
        let handler = GateRecordingHandler()
        var admission = WebAdmission(rights: ServeGate.rights, auth: .object([:]), token: ServeGate.token(device: GateFixture.mac.id, owner: 42))
        admission.reader = true
        let fixed = admission
        let screen = WebRequestScreen(handler, admissionOf: { _ in fixed })
        let transport = GateRecordingTransport()
        screen.opened(transport, rights: ServeGate.rights)
        return (screen, transport, handler)
    }

    private func send(_ screen: WebRequestScreen, _ transport: GateRecordingTransport, _ kind: String, args: String = "{}") {
        screen.text(Data(#"{"v":1,"id":"r","kind":"\#(kind)","args":\#(args)}"#.utf8), on: transport)
    }

    @Test func aDraftKindIsRefused() {
        let (screen, transport, handler) = reader()
        for kind in KindSpec.all.filter({ $0.sender == .webDraft }).map(\.name) {
            send(screen, transport, kind)
            #expect(transport.messages.last?.contains(#""error""#) == true, "\(kind)")
        }
        #expect(handler.handed.isEmpty)
    }

    @Test func aBlockKindFromAReaderIsRefused() {
        let (screen, transport, handler) = reader()
        // Turn off (`web.revoke`), the enable (`web.open`), and every user's kind: refused before dispatch.
        for kind in ["web.revoke", "web.open"] + KindSpec.all.filter({ $0.sender == .user }).map(\.name) {
            send(screen, transport, kind)
            #expect(transport.messages.last?.contains(#""error""#) == true, "\(kind)")
        }
        #expect(handler.handed.isEmpty)
    }

    @Test func everyKindOffTheAllowlistIsRefused() {
        let (screen, transport, handler) = reader()
        for kind in KindSpec.all.map(\.name) where !Principal.readerKinds.contains(kind) {
            send(screen, transport, kind)
        }
        #expect(handler.handed.isEmpty, "\(handler.handed)")
        // The allowlist as the node's table holds it now: `network.peer` only while node links are on.
        let offered = Principal.readerKinds.filter { KindSpec.spec($0) != nil }
        #expect(Set(Principal.serveReader.kinds) == offered, "hello lists the allowlist alone")
        #expect(!Principal.serveReader.kinds.contains { $0.hasPrefix("term.") })
        // A terminal's kind is unknown to a reader, as on the tailnet today.
        #expect(Principal.serveReader.route("term.open") == .unknown)
        for kind in offered where kind != "subscribe" {
            send(screen, transport, kind)
        }
        #expect(handler.handed.count == offered.count - 1)
    }

    /// The reader allowlist as the seamless design wrote it (`8c393895`), before the two-node design's T2b.
    static let seamlessReaderKinds: Set<String> = ["status", "questions", "board", "board.task", "stats", "session.usage", "chat.page",
                                                   "subscribe", "unsubscribe"]

    /// The two-node design's T2b (Q4 (a)): linuxhost's https page shows the pinned peer's card, so a reader may read
    /// `network.peer`, on both allowlists (the screen's `Principal.readerKinds`, the relayed reader's `ServeReader.reads`),
    /// and nothing else moved. A read: as the node's table declares it, it changes nothing, and a reader's route is a
    /// read's. Offered (a reader's hello) only while the node's table holds it, so off (`NodeLinks.usersNode` false) a
    /// reader's hello and answers are today's.
    @Test func networkPeerIsOnTheReaderAllowlist() throws {
        let kind = WireKinds.NetworkPeer.kind
        #expect(Principal.readerKinds.contains(kind))
        #expect(ServeReader.reads.contains(kind))
        #expect(Principal.readerKinds.subtracting(Self.seamlessReaderKinds) == [kind], "\(Principal.readerKinds)")
        #expect(Self.seamlessReaderKinds.isSubset(of: Principal.readerKinds))
        #expect(Set(ServeReader.reads).subtracting(["subscribe", "unsubscribe", "chat.page"]) == [kind], "\(ServeReader.reads)")
        // As the table declares it while links are on: a read of the user's own that changes nothing, a reader's route
        // a read's, never an acting route.
        let spec = try #require(NodeLinkKinds.specs(on: true).first { $0.name == kind })
        #expect(spec.effect == .read && spec.sender == .webRead, "\(spec)")
        #expect(Principal.readerRoute(kind, spec: spec, shown: kind) == .read)
        // Offered only while the node takes it: off, unknown to a reader as to anyone, and not in a reader's hello.
        let hello = try #require(ReaderWorld().reader.frame(NodeWire.message(NodeWire.Value.object(["v": .int(1), "kind": .string("hello")]))))
        let kinds = try #require(NodeWire.decode(NodeWire.Value.self, hello)?["kinds"]?.array).compactMap(\.string)
        #expect(kinds == ServeReader.reads.filter { KindSpec.spec($0) != nil }, "\(kinds)")
        #expect(kinds.contains(kind) == NodeLinks.usersNode, "\(kinds)")
        #expect(Principal.serveReader.kinds.contains(kind) == NodeLinks.usersNode)
        if !NodeLinks.usersNode { #expect(Principal.serveReader.route(kind) == .unknown) }
        // Every kind a reader may ask is a read in the table, this one included.
        for name in Principal.readerKinds {
            let declared = KindSpec.spec(name) ?? NodeLinkKinds.specs(on: true).first { $0.name == name }
            #expect(declared?.effect == .read, "\(name)")
        }
    }

    @Test func seenAndBriefAreRefused() {
        let (screen, transport, handler) = reader()
        send(screen, transport, "seen", args: #"{"keys":["a"]}"#)
        send(screen, transport, "brief")
        #expect(handler.handed.isEmpty)
        #expect(transport.messages.count == 2 && transport.messages.allSatisfy { $0.contains(#""error""#) })
    }

    @Test func anEventOutsideTheProjectionIsNeverSent() throws {
        let (screen, transport, handler) = reader()
        send(screen, transport, "subscribe", args: #"{"sub":"s1","collection":"sessions"}"#)
        send(screen, transport, "subscribe", args: #"{"sub":"e1","collection":"errandCards"}"#)
        send(screen, transport, "subscribe", args: #"{"sub":"w1","collection":"shows"}"#)
        #expect(handler.handed.count == 1, "only the sessions' subscription reaches the hub")
        #expect(transport.messages.count == 2 && transport.messages.allSatisfy { $0.contains(#""error""#) }, "the other two refused")
        let before = transport.messages
        let projected = try #require(handler.transport)
        #expect(projected !== transport, "the hub holds the projection, never the listener's transport")
        let allowed = [#"{"re":"r","result":{"sub":"s1","mode":"snapshot"}}"#,
                       #"{"v":1,"kind":"snapshot","sub":"s1","collection":"sessions","epoch":"e","seq":1,"entries":[]}"#,
                       #"{"v":1,"kind":"delta","sub":"s1","prev":1,"seq":2,"at":"x","changes":[]}"#]
        let dropped = [#"{"v":1,"kind":"snapshot","sub":"e1","collection":"errandCards","epoch":"e","seq":1,"entries":[]}"#,
                       #"{"v":1,"kind":"delta","sub":"e1","prev":1,"seq":2,"at":"x","changes":[]}"#,
                       #"{"v":1,"kind":"snapshot","sub":"s1","collection":"shows","epoch":"e","seq":1,"entries":[]}"#,
                       #"{"v":1,"kind":"passkey","op":"waiting","register":"x"}"#,
                       #"{"v":1,"kind":"paired","act":"secret"}"#,
                       #"{"v":1,"kind":"notice","text":"a code"}"#, "not json", "[]"]
        for message in dropped + allowed { projected.send(Data(message.utf8)) }
        #expect(transport.messages == before + allowed)
    }
}
