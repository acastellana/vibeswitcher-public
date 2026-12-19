import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// The endpoint's one admission order (the two-node design, "Admission, in one order"; the reviews' F3): row, PROXY,
/// bounded head, classify, route budget, `whois` and `status`, route policy. Each case sends what tailscaled's
/// connection would, waits for the endpoint's outcome and for its close, and reads that nothing was answered.
final class AdmissionOrderTests: @unchecked Sendable {
    let world: TwoNodeWorld
    let linuxhost: TwoNodeWorld.Linuxhost

    init() throws {
        world = try TwoNodeWorld()
        try world.write(world.linuxTrust(peers: [world.macPin()]), .linux)
        // No node here: an admitted `/ws` is answered at once that linuxhost's node isn't running.
        linuxhost = try world.linuxhost {
            $0.manifest = ["/", "/app.js"]
            $0.readerHoldSeconds = 0
        }
    }

    /// Whatever endpoint a case left running is stopped, so the world (and its scratch) goes with the case.
    deinit { world.stopAll() }

    private func request(_ target: String, upgrade: Bool, headers: [(String, String)] = []) -> Data {
        var head = "GET \(target) HTTP/1.1\r\nHost: \(world.linux.name):\(NodeLinks.originPort)\r\n"
        if upgrade { head += "Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n" }
        for field in headers { head += "\(field.0): \(field.1)\r\n" }
        return Data((head + "\r\n").utf8)
    }

    /// Sends `bytes` on a Serve connection from `device` and waits for the endpoint to close it unread.
    private func closes(_ bytes: Data, from device: TwoNodeWorld.Device, uid: Int? = 0, at step: EndpointAdmission.Step, _ why: String = "") async throws {
        let fd = try world.connect(to: linuxhost, uid: uid, from: device)
        defer { Sys.close(fd) }
        _ = SocketIO.write(fd, bytes)
        #expect(await offPool { TwoNodeWorld.closedUnread(fd) }, "closed with nothing answered")
        #expect(await eventually { linuxhost.closed(at: step, why) }, "closed at \(step) (\(why)): \(linuxhost.outcomes)")
    }

    /// Sends an admitted reader's `/ws` from `device` and waits for its answer: `101`, then the `bye` that says
    /// linuxhost's node isn't running (no node relays here), then the end.
    private func toldNodeDown(from device: TwoNodeWorld.Device) async throws {
        let fd = try world.connect(to: linuxhost, from: device)
        _ = SocketIO.write(fd, world.readerRequest("/ws"))
        let tab = try #require(await TwoNodeWorld.tab(fd), "answered 101")
        defer { tab.close() }
        let bye = try #require(await tab.next())
        #expect(bye.contains(NodeEndpoint.nodeDownWords), "\(bye)")
        #expect(await tab.next() == nil)
        #expect(await eventually { linuxhost.closed(at: .reader, NodeEndpoint.nodeDownWords) }, "\(linuxhost.outcomes)")
    }

    @Test func aRowOfUid1000IsRefusedAtStep1() async throws {
        try await closes(request("/node", upgrade: true), from: world.mac, uid: 1000, at: .row)
        #expect(world.count("whois") == 0)
    }

    @Test func aConnectionWithNoRowIsRefusedAtStep1() async throws {
        try await closes(request("/node", upgrade: true), from: world.mac, uid: nil, at: .row)
        #expect(linuxhost.outcomes.count == 1)
    }

    @Test func aClientsOwnBytesBeforeThePROXYHeaderAreRefusedAtStep2() async throws {
        let fd = try world.connect(to: linuxhost, from: nil)
        defer { Sys.close(fd) }
        _ = SocketIO.write(fd, request("/node", upgrade: true))
        #expect(await offPool { TwoNodeWorld.closedUnread(fd) })
        #expect(await eventually { linuxhost.closed(at: .proxy) })
    }

    @Test func aPROXYHeaderOfAnAddressOffTheTailnetIsRefusedAtStep2() async throws {
        let outside = TwoNodeWorld.Device(id: "nOut", name: "out.example.test", address: "192.168.1.9")
        try await closes(request("/node", upgrade: true), from: outside, at: .proxy)
    }

    @Test func aHeadOver8KiBIsRefusedAtStep3() async throws {
        try await closes(request("/node", upgrade: true, headers: [("X-Fill", String(repeating: "a", count: 9000))]), from: world.mac, at: .head)
        #expect(world.count("whois") == 0)
    }

    @Test func theNinthIncompleteHeadIsRefusedAtStep3() async throws {
        var open: [Int32] = []
        defer { open.forEach { Sys.close($0) } }
        for _ in 0..<NodeEndpoint.mostIncompleteHeads {
            let fd = try world.connect(to: linuxhost, from: world.mac)
            _ = SocketIO.write(fd, Data("GET /node HTTP/1.1\r\n".utf8))
            open.append(fd)
        }
        // Each of the eight is counted once its PROXY header and first line are in: the ninth then finds no slot.
        let ninth = try world.connect(to: linuxhost, from: world.mac)
        defer { Sys.close(ninth) }
        #expect(await offPool { TwoNodeWorld.closedUnread(ninth) })
        #expect(await eventually { linuxhost.closed(at: .head, "incomplete heads") })
    }

    @Test func anUnknownPathIsRefusedAtStep4() async throws {
        try await closes(request("/admin", upgrade: false), from: world.mac, at: .classify)
        #expect(world.count("whois") == 0, "no lookup before classification")
    }

    @Test func aNodeRequestWithAnOriginHeaderIsRefusedAtStep4() async throws {
        try await closes(request("/node", upgrade: true, headers: [("Origin", "https://\(world.linux.name):\(NodeLinks.originPort)")]), from: world.mac, at: .classify)
        try await closes(request("/node", upgrade: false), from: world.mac, at: .classify)
        try await closes(request("/node?x=1", upgrade: true), from: world.mac, at: .classify)
        #expect(world.count("whois") == 0)
    }

    @Test func aThirdPendingLinkIsRefusedAtStep5BeforeAnyWhois() async throws {
        // Two links whose upgrade is answered and whose proofs never come: pending.
        let first = try #require(try world.upgrade(to: linuxhost, from: world.mac))
        let second = try #require(try world.upgrade(to: linuxhost, from: world.mac))
        defer { first.close(); second.close() }
        let before = world.count("whois")
        #expect(before == 2)
        try await closes(request("/node", upgrade: true), from: world.mac, at: .budget)
        #expect(world.count("whois") == before, "the third pending link is closed before any lookup")
    }

    @Test func anUnpinnedReaderWithReadsOffIsClosedAtItsRoutesPolicy() async throws {
        // The phone is no peer: it passes the identity step as a reader and is closed by the grant (`reads off`).
        let site = [("Origin", "https://\(world.linux.name):\(NodeLinks.originPort)"), ("Sec-Fetch-Site", "same-origin")]
        try await closes(request("/ws", upgrade: true, headers: site), from: world.phone, at: .policy, NodeEndpoint.readsOffWords)
        #expect(linuxhost.outcomes.last?.route == .readerSocket)
        #expect(world.count("whois") == 1)
        try await closes(request("/", upgrade: false, headers: [("Sec-Fetch-Site", "none"), ("Sec-Fetch-Mode", "navigate")]), from: world.phone, at: .policy,
                         NodeEndpoint.readsOffWords)
        #expect(linuxhost.outcomes.last?.route == .readerAsset)
    }

    /// With `reads on`, an eligible phone that is no peer is admitted as a reader at step 7: its `/ws` is admitted (and,
    /// with no node to relay it, told linuxhost's node isn't running) and the page's file answers 404 (no page before T3c).
    @Test func anUnpinnedEligiblePhoneIsAdmittedAsAReader() async throws {
        try world.write(world.linuxTrust(generation: 2, peers: [world.macPin()], reads: true), .linux)
        await offPool { [linuxhost] in linuxhost.endpoint.look() }
        try await toldNodeDown(from: world.phone)
        let admitted = linuxhost.outcomes.filter { $0.closedAt == nil && $0.route == .readerSocket }
        #expect(admitted.map(\.device) == [world.phone.id] && admitted.first?.why == NodeEndpoint.readerAdmittedWords)
        #expect(linuxhost.admitted == 0, "no link")
        let fd = try world.connect(to: linuxhost, from: world.phone)
        defer { Sys.close(fd) }
        _ = SocketIO.write(fd, world.readerRequest("/"))
        let answer = await offPool { () -> String in
            var got: [UInt8] = []
            while let chunk = SocketIO.read(fd, upTo: 4096, within: hangGuard), !chunk.isEmpty { got += chunk }
            return String(decoding: got, as: UTF8.self)
        }
        #expect(answer.hasPrefix("HTTP/1.1 404 "), "\(answer)")
        #expect(linuxhost.outcomes.contains { $0.closedAt == nil && $0.route == .readerAsset && $0.device == world.phone.id })
    }

    @Test func aBlockedDeviceIsRefusedAtStep7WithReadsOn() async throws {
        try world.write(world.linuxTrust(generation: 2, peers: [world.macPin()], reads: true, blocks: [world.phone.id]), .linux)
        await offPool { [linuxhost] in linuxhost.endpoint.look() }
        try await closes(world.readerRequest("/ws"), from: world.phone, at: .policy, NodeEndpoint.blockedWords)
        #expect(linuxhost.outcomes.last?.route == .readerSocket)
        // Another device of the owner's, not blocked, is admitted under the same file.
        try await toldNodeDown(from: world.mac)
        #expect(linuxhost.outcomes.contains { $0.closedAt == nil && $0.device == world.mac.id })
        #expect(!linuxhost.outcomes.contains { $0.closedAt == nil && $0.device == world.phone.id })
    }

    @Test func aSocketWithAForeignOriginIsRefused() async throws {
        let foreign = [("Origin", "https://evil.example.test"), ("Sec-Fetch-Site", "cross-site")]
        try await closes(request("/ws", upgrade: true, headers: foreign), from: world.phone, at: .policy, "isn't opened by this origin's page")
        // The retired origin's page, and a request with no Sec-Fetch-Site at all.
        let retired = [("Origin", "https://\(world.linux.name):47830"), ("Sec-Fetch-Site", "same-site")]
        try await closes(request("/ws", upgrade: true, headers: retired), from: world.phone, at: .policy, "isn't opened by this origin's page")
        #expect(linuxhost.outcomes.filter { $0.why == NodeEndpoint.readsOffWords }.isEmpty)
    }

    @Test func theReadersRequestMustBeItsOwnPages() {
        let name = world.linux.name, port = NodeLinks.originPort
        func refusal(_ target: String, _ route: EndpointAdmission.Route, _ headers: [(String, String)]) -> String? {
            EndpointAdmission.readerRefusal(WebRequest(target: target, headers: WebHeaders(headers)), route: route, name: name, port: port)
        }
        let host = ("Host", "\(name):\(port)")
        #expect(refusal("/ws", .readerSocket, [host, ("Origin", "https://\(name):\(port)"), ("Sec-Fetch-Site", "same-origin")]) == nil)
        #expect(refusal("/ws", .readerSocket, [host, ("Origin", "https://\(name):\(port)")]) != nil, "an absent Sec-Fetch-Site is refused")
        #expect(refusal("/ws", .readerSocket, [("Host", "\(name):47830"), ("Origin", "https://\(name):\(port)"), ("Sec-Fetch-Site", "same-origin")]) != nil)
        #expect(refusal("/app.js", .readerAsset, [host, ("Sec-Fetch-Site", "same-origin")]) == nil)
        #expect(refusal("/", .readerAsset, [host, ("Sec-Fetch-Site", "none"), ("Sec-Fetch-Mode", "navigate")]) == nil)
        #expect(refusal("/app.js", .readerAsset, [host, ("Sec-Fetch-Site", "none"), ("Sec-Fetch-Mode", "navigate")]) != nil)
        #expect(refusal("/", .readerAsset, [host, ("Sec-Fetch-Site", "cross-site"), ("Sec-Fetch-Mode", "navigate")]) != nil)
        #expect(refusal("/", .readerAsset, [host]) != nil)
    }

    @Test func aTaggedDeviceIsRefusedAtStep6() async throws {
        world.set(whois: TwoNodeWorld.whois(world.mac, tagged: true), of: world.mac.address, on: .linux)
        try await closes(request("/node", upgrade: true), from: world.mac, at: .identity, "tagged")
    }

    @Test func anotherAccountsDeviceIsRefusedAtStep6() async throws {
        world.set(whois: TwoNodeWorld.whois(world.mac, login: "other@example.test"), of: world.mac.address, on: .linux)
        try await closes(request("/node", upgrade: true), from: world.mac, at: .identity, "another account")
    }

    @Test func anOperatorOrASecondRouteToTheBackendIsRefusedAtStep6() async throws {
        world.set(prefs: #"{"OperatorUser":"user"}"#)
        try await closes(request("/node", upgrade: true), from: world.mac, at: .identity)
        world.set(prefs: "{}")
        world.set(serving: #"{"TCP":{"47832":{"TCPForward":"127.0.0.1:847","TerminateTLS":"\#(world.linux.name)","ProxyProtocol":2},"9000":{"TCPForward":"127.0.0.1:847"}}}"#)
        try await closes(request("/node", upgrade: true), from: world.mac, at: .identity, "another route")
    }

    @Test func aLinkFromADeviceThatIsNoPinnedPeerIsRefusedAtStep7() async throws {
        try await closes(request("/node", upgrade: true), from: world.phone, at: .policy, "isn't a pinned peer")
    }

    @Test func thePinIsReadOnlyOnTheExactOriginlessNodePath() async throws {
        // The pinned Mac asking for a reader's path is a reader there, never a peer: closed as every reader is while
        // reads are off.
        let site = [("Origin", "https://\(world.linux.name):\(NodeLinks.originPort)"), ("Sec-Fetch-Site", "same-origin")]
        try await closes(request("/ws", upgrade: true, headers: site), from: world.mac, at: .policy, NodeEndpoint.readsOffWords)
        #expect(linuxhost.admitted == 0)
    }

    @Test func aLoweredPortRuleClosesEveryConnectionUnread() async throws {
        world.set(portStart: 80)
        linuxhost.endpoint.look()
        try await closes(request("/node", upgrade: true), from: world.mac, at: .health)
        world.set(portStart: nil)
        linuxhost.endpoint.look()
        try await closes(request("/node", upgrade: true), from: world.mac, at: .health)
        #expect(world.count("whois") == 0)
    }

    @Test func withTheSwitchOffNodeIsRefused() async throws {
        linuxhost.stop()
        let off = try world.linuxhost { $0.links = NodeLinks.usersNode }
        defer { off.stop() }
        #expect(!NodeLinks.usersNode)
        let fd = try world.connect(to: off, from: world.mac)
        defer { Sys.close(fd) }
        _ = SocketIO.write(fd, request("/node", upgrade: true))
        #expect(await offPool { TwoNodeWorld.closedUnread(fd) })
        #expect(await eventually { off.closed(at: .policy, "off in this build") })
    }

    @Test func theInheritedListenerIsExactlyOneListeningSocketOnTheBackend() throws {
        let listening = try Platform.TCP.listenOnLoopback().get()
        defer { Sys.close(listening.fd) }
        let pid = getpid()
        func check(_ environment: [String: String], fd: Int32 = listening.fd, port: UInt16 = listening.port) -> Bool {
            if case .success = NodeEndpoint.inheritedListener(environment: environment, pid: pid, fd: fd, port: port) { return true }
            return false
        }
        #expect(check(["LISTEN_FDS": "1", "LISTEN_PID": String(pid)]))
        #expect(!check(["LISTEN_FDS": "2", "LISTEN_PID": String(pid)]))
        #expect(!check(["LISTEN_PID": String(pid)]))
        #expect(!check(["LISTEN_FDS": "1", "LISTEN_PID": String(pid + 1)]))
        #expect(!check(["LISTEN_FDS": "1", "LISTEN_PID": String(pid)], port: listening.port &+ 1), "another port")
        // A connected socket, a Unix socket and a file aren't the listener.
        let connected = try Platform.TCP.connect(family: .ipv4, address: "127.0.0.1", port: listening.port).get()
        defer { Sys.close(connected) }
        #expect(!check(["LISTEN_FDS": "1", "LISTEN_PID": String(pid)], fd: connected))
        let unix = Platform.Sockets.makeSocket(type: Platform.Sockets.stream)
        defer { Sys.close(unix) }
        #expect(!check(["LISTEN_FDS": "1", "LISTEN_PID": String(pid)], fd: unix))
    }
}
