import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// Two scratch nodes on one machine (the two-node design, "End to end"): linuxhost's endpoint with its node on the
/// control socket, and a dialer in the Mac role whose connection plays Serve (the PROXY header and the 4-tuple row are
/// the serve gate's seams), scratch trust files, a fixture Tailscale. Each case waits on its event: a card, an
/// outcome, a closed socket.
final class TwoNodeE2ETests: @unchecked Sendable {
    static let hello = EndpointControlTests.hello

    let world: TwoNodeWorld
    let current = TwoNodeWorld.Box<TwoNodeWorld.Linuxhost>()

    init() throws {
        world = try TwoNodeWorld()
    }

    /// Whatever endpoint a case left running is stopped, so the world (and its scratch) goes with the case.
    deinit { world.stopAll() }

    /// Linuxhost's node: its store and its control connection to the endpoint.
    final class Node: @unchecked Sendable {
        let store = PeerStore(mask: { Redaction.secrets(in: $0) })
        let control: EndpointControlClient

        convenience init(_ linuxhost: TwoNodeWorld.Linuxhost) throws { try self.init(control: linuxhost.control) }

        init(control path: String) throws {
            control = EndpointControlClient(path: path, store: store)
            try #require(control.start())
        }

        func say(_ titles: [String]) { control.send(.ownSummary(TwoNodeWorld.summary(titles).encoded)) }
    }

    /// Both sides pinned (linuxhost's file names the Mac's key, the Mac's names the endpoint's), the endpoint up.
    private func pinned(_ configure: (inout NodeEndpoint.Config) -> Void = { _ in }) throws -> TwoNodeWorld.Linuxhost {
        try world.write(world.linuxTrust(peers: [world.macPin()]), .linux)
        let linuxhost = try world.linuxhost(configure)
        current.value = linuxhost
        try world.write(world.macTrust(peers: [world.linuxPin(fingerprint: linuxhost.endpoint.fingerprint)]), .mac)
        return linuxhost
    }

    private func mac(key: NodeKey? = nil, store: PeerStore? = nil, _ configure: (inout NodeLinkDialer.Config) -> Void = { _ in })
        -> (dialer: NodeLinkDialer, store: PeerStore, attempts: TwoNodeWorld.Attempts) {
        world.dialer(to: { [current] in current.value }, key: key, store: store, configure)
    }

    /// Linuxhost pins the Mac and the PC (the hub of the user's three machines), each spoke pins linuxhost.
    private func hub(_ configure: (inout NodeEndpoint.Config) -> Void = { _ in }) throws -> TwoNodeWorld.Linuxhost {
        try world.write(world.linuxTrust(peers: [world.macPin(), world.pin(of: world.pcSpoke)]), .linux)
        let linuxhost = try world.linuxhost(configure)
        current.value = linuxhost
        let pinned = try world.linuxPin(fingerprint: linuxhost.endpoint.fingerprint)
        try world.write(world.macTrust(peers: [pinned]), .mac)
        try world.write(world.macTrust(peers: [pinned]), spoke: world.pcSpoke)
        return linuxhost
    }

    private func pc() -> (dialer: NodeLinkDialer, store: PeerStore, attempts: TwoNodeWorld.Attempts) {
        world.dialer(to: { [current] in current.value }, as: world.pcSpoke)
    }

    // MARK: Several spokes on one hub

    /// Two spokes pinned on one endpoint: each link stays up, and each spoke's rows land in its own card. A dialer's
    /// attempt is recorded only when a link ends (or a dial fails), and linuxhost's outcomes count every admission.
    @Test func twoSpokesKeepTheirOwnCards() async throws {
        let linuxhost = try hub()
        defer { linuxhost.stop() }
        let node = try Node(linuxhost)
        world.set(summary: TwoNodeWorld.summary(["mac: the review"]), of: world.mac)
        world.set(summary: TwoNodeWorld.summary(["pc: the build", "pc: the tests"]), of: world.pc)
        let mac = mac(), pc = pc()
        mac.dialer.start()
        defer { mac.dialer.stop() }
        #expect(await eventually { mac.store.card(now: Date())?.reachable == true }, "\(mac.attempts.all)")
        pc.dialer.start()
        defer { pc.dialer.stop() }
        #expect(await eventually { pc.store.card(now: Date())?.reachable == true }, "\(pc.attempts.all)")
        #expect(await eventually { node.store.titles(of: world.mac.id) == ["mac: the review"] }, "the Mac's card: \(node.store.titles(of: world.mac.id))")
        #expect(await eventually { node.store.titles(of: world.pc.id) == ["pc: the build", "pc: the tests"] },
                "the PC's card: \(node.store.titles(of: world.pc.id))")
        // Each card is its own, by its pin.
        #expect(node.store.card(of: world.mac.id, now: Date())?.name == world.mac.name)
        #expect(node.store.card(of: world.pc.id, now: Date())?.name == world.pc.name)
        #expect(node.store.card(of: world.mac.id, now: Date())?.reachable == true && node.store.card(of: world.pc.id, now: Date())?.reachable == true)
        // Neither link closed meanwhile: two admissions in all, and no attempt ended on either spoke.
        #expect(linuxhost.admitted == 2, "\(linuxhost.outcomes)")
        #expect(mac.attempts.all.isEmpty && pc.attempts.all.isEmpty, "mac: \(mac.attempts.all), pc: \(pc.attempts.all)")
        // And linuxhost's own summary reaches both.
        node.say(["linuxhost: the hub"])
        #expect(await eventually { mac.store.titles == ["linuxhost: the hub"] && pc.store.titles == ["linuxhost: the hub"] })
        #expect(linuxhost.admitted == 2 && mac.attempts.all.isEmpty && pc.attempts.all.isEmpty)
    }

    /// Linuxhost removes the Mac and keeps the PC: the Mac's card and rows go and its next link is refused; the PC's card
    /// stays the PC's alone, its rows back with its next link (a new policy ends every link, as with one peer).
    @Test func removingOnePinPurgesOnlyItsCard() async throws {
        let linuxhost = try hub()
        defer { linuxhost.stop() }
        let node = try Node(linuxhost)
        world.set(summary: TwoNodeWorld.summary(["mac: the review"]), of: world.mac)
        world.set(summary: TwoNodeWorld.summary(["pc: the build"]), of: world.pc)
        let mac = mac(), pc = pc()
        mac.dialer.start()
        defer { mac.dialer.stop() }
        pc.dialer.start()
        defer { pc.dialer.stop() }
        #expect(await eventually { node.store.titles(of: world.mac.id) == ["mac: the review"] && node.store.titles(of: world.pc.id) == ["pc: the build"] })
        try world.write(world.linuxTrust(generation: 2, peers: [world.pin(of: world.pcSpoke)]), .linux)
        node.control.send(.reload)
        #expect(await eventually { node.store.card(of: world.mac.id, now: Date()) == nil }, "the Mac's card and rows are gone")
        #expect(await eventually { linuxhost.closed(at: .policy, "isn't a pinned peer") }, "and the Mac's next link is refused")
        #expect(await eventually { node.store.titles(of: world.pc.id) == ["pc: the build"] }, "the PC's rows come back with its next link")
        let cards = node.store.cards(now: Date())
        #expect(cards.map(\.id) == [world.pc.id] && cards.first?.name == world.pc.name)
        #expect(!String(describing: cards).contains("mac:"), "nothing of the Mac's is in the PC's card")
    }

    /// The Mac's link sends what a node mustn't (a frame past the transport's cap, a summary past the schema's, a flood
    /// of summaries) or stalls in its handshake, or stays silent once linked: each ends only the Mac's link. The PC's
    /// link stays up throughout, its summaries land in its own card, and linuxhost's own reaches it.
    @Test func oneSpokeMisbehavingLeavesTheOtherUntouched() async throws {
        let linuxhost = try hub { $0.handshakeSeconds = 3 }
        defer { linuxhost.stop() }
        let node = try Node(linuxhost)
        let pc = try #require(try world.link(to: linuxhost, from: world.pcSpoke))
        defer { pc.close() }
        func summary(_ title: String, seq: Int = 1) -> Data { TwoNodeWorld.summary([title], seq: seq).encoded }
        #expect(pc.send(.binary(summary("pc: steady"))))
        #expect(await eventually { node.store.titles(of: world.pc.id) == ["pc: steady"] })
        let row = #"{"id":"s9","project":"p1","title":"mac: too much","state":"working","question":null,"activity":5,"kind":"plain"}"#
        let big = Data(#"{"v":2,"seq":2,"sessions":{"cut":false,"rows":["#.utf8)
            + Data((0..<((NodeSummary.mostBytes + 1500) / (row.utf8.count + 1))).map { _ in row }.joined(separator: ",").utf8) + Data(("]}," + Self.rest).utf8)
        #expect(big.count > NodeSummary.mostBytes && big.count <= SocketLinkTransport.mostBytes)
        let misbehaving: [[NodeLinkFrame]] = [
            [.binary(Data(repeating: UInt8(ascii: "{"), count: SocketLinkTransport.mostBytes + 1))],
            [.binary(big)],
            (1...4).map { .binary(summary("mac: flood \($0)", seq: $0)) },
        ]
        for frames in misbehaving {
            let mac = try #require(try world.link(to: linuxhost, sending: 2 * SocketLinkTransport.mostBytes))
            defer { mac.close() }
            for frame in frames { _ = mac.send(frame) }
            #expect(await offPool { () -> Bool in
                while true {
                    switch mac.receive(within: hangGuard) {
                    case .closed: return true
                    case .timedOut: return false
                    case .frame: continue
                    }
                }
            }, "the Mac's link ends")
        }
        // A handshake that stalls: closed at its deadline, the PC's link untouched.
        let stalled = try #require(try world.upgrade(to: linuxhost, from: world.mac))
        defer { stalled.close() }
        #expect(await eventually { linuxhost.closed(at: .handshake, "proofs didn't complete") })
        // A Mac linked and silent, reading nothing: linuxhost's own summary still reaches the PC, and the PC's next its card.
        let silent = try #require(try world.link(to: linuxhost))
        defer { silent.close() }
        node.say(["linuxhost: the hub"])
        #expect(await offPool { () -> Bool in
            while true {
                switch pc.receive(within: hangGuard) {
                case .frame(.binary(let bytes)): return String(decoding: bytes, as: UTF8.self).contains("linuxhost: the hub")
                case .frame: continue
                case .closed, .timedOut: return false
                }
            }
        }, "linuxhost's summary reaches the PC")
        #expect(pc.send(.binary(summary("pc: still steady", seq: 2))))
        #expect(await eventually { node.store.titles(of: world.pc.id) == ["pc: still steady"] })
        #expect(node.store.card(of: world.pc.id, now: Date())?.reachable == true && node.store.card(of: world.pc.id, now: Date())?.note == nil)
        #expect(linuxhost.outcomes.filter { $0.closedAt == nil && $0.device == world.pc.id }.count == 1, "the PC's one link, never replaced")
        #expect(!node.store.titles(of: world.pc.id).contains { $0.hasPrefix("mac:") })
    }

    /// Four pinned peers' links (the trust file's most), every reader slot taken, and two links pending: all fit in the
    /// endpoint's 32 connections. A reader past its budget is refused there, never a link for room.
    @Test func everyPinnedPeersLinkHasRoomBesideTheReaders() async throws {
        let spokes = [world.macSpoke, world.pcSpoke, world.extraSpoke(3), world.extraSpoke(4)]
        try world.write(world.linuxTrust(peers: spokes.map { try world.pin(of: $0) }, reads: true), .linux)
        let linuxhost = try world.linuxhost { $0.readerHoldSeconds = hangGuard }
        defer { linuxhost.stop() }
        let node = try Node(linuxhost)
        #expect(NodeEndpoint.mostLinks == spokes.count && NodeEndpoint.mostReaders == 26)
        var links: [SocketLinkTransport] = []
        defer { links.forEach { $0.close() } }
        for spoke in spokes { links.append(try #require(try world.link(to: linuxhost, from: spoke))) }
        #expect(await eventually { linuxhost.admitted == NodeEndpoint.mostLinks })
        var readers: [Int32] = []
        defer { readers.forEach { Sys.close($0) } }
        for _ in 0..<NodeEndpoint.mostReaders { readers.append(try #require(try await world.reader(from: world.phone, on: linuxhost))) }
        // Both pending links still reach their handshake: every connection is in use now (26 + 4 + 2 = 32). They go in
        // before the refused reader below, whose connection slot is given back only after its outcome is told.
        let first = try #require(try world.upgrade(to: linuxhost, from: world.mac))
        let second = try #require(try world.upgrade(to: linuxhost, from: world.pc))
        defer { first.close(); second.close() }
        let refused = linuxhost.outcomes.filter { $0.closedAt == .budget || $0.closedAt == .head }.count
        #expect(try await world.reader(from: world.phone, on: linuxhost) == nil, "a reader past the budget is refused")
        #expect(linuxhost.outcomes.filter { $0.closedAt == .budget || $0.closedAt == .head }.count == refused + 1)
        // A pending link that proves itself replaces its own peer's link only.
        #expect(try world.prove(first, to: linuxhost))
        #expect(await eventually { linuxhost.admitted == NodeEndpoint.mostLinks + 1 })
        #expect(await offPool { links[0].receive(within: hangGuard) } == .closed, "the Mac's old link is closed")
        // Every other peer's link stays: each one's summary still lands in its own card.
        for (spoke, link) in zip(spokes, links).dropFirst() {
            #expect(link.send(.binary(TwoNodeWorld.summary(["\(spoke.device.name): still here"]).encoded)))
            #expect(await eventually { node.store.titles(of: spoke.device.id) == ["\(spoke.device.name): still here"] }, "\(spoke.device.id)")
        }
    }

    // MARK: A spoke's endpoint (dial mode)

    /// Linuxhost and a spoke's endpoint on the PC, each pinned on the other (`trust`: the spoke's file instead, given
    /// linuxhost's pin), both started.
    private func dialled(_ configure: (inout EndpointDial.Config) -> Void = { _ in }, trust: ((NodePin) throws -> TrustFile)? = nil)
        throws -> (linuxhost: TwoNodeWorld.Linuxhost, spoke: TwoNodeWorld.Dialling) {
        let spoke = try world.dialling(to: { [current] in current.value }, configure)
        try world.write(world.linuxTrust(peers: [world.pin(of: spoke)]), .linux)
        let linuxhost = try world.linuxhost()
        current.value = linuxhost
        let pin = try world.linuxPin(fingerprint: linuxhost.endpoint.fingerprint)
        try world.write(trust?(pin) ?? world.linuxTrust(peers: [pin]), endpointOf: world.pcSpoke)
        try spoke.endpoint.start()
        return (linuxhost, spoke)
    }

    /// Two endpoints, one in each mode, and a node on each one's control socket: the spoke's dials, and each node gets
    /// the other's summary in the card of the peer it pinned.
    @Test func aDiallingEndpointLinksToLinuxhost() async throws {
        let (linuxhost, spoke) = try dialled()
        let node = try Node(linuxhost)
        node.say(["linuxhost: the hub"])
        #expect(await eventually { spoke.linked(self.world.linux.id) }, "\(spoke.outcomes)")
        let own = try Node(control: spoke.control)
        #expect(await eventually { own.store.titles == ["linuxhost: the hub"] }, "\(own.store.cards(now: Date()))")
        #expect(own.store.card(now: Date())?.reachable == true && own.store.pinnedIDs == [world.linux.id])
        own.say(["pc: the build"])
        #expect(await eventually { node.store.titles(of: self.world.pc.id) == ["pc: the build"] })
        // A change on either side arrives whole, on the one link.
        node.say(["linuxhost: the hub", "linuxhost: more"])
        own.say(["pc: the tests"])
        #expect(await eventually { own.store.titles.count == 2 && node.store.titles(of: self.world.pc.id) == ["pc: the tests"] })
        #expect(linuxhost.admitted == 1, "\(linuxhost.outcomes)")
        // What `nodes show` prints on the spoke is what linuxhost pinned.
        #expect(try spoke.pinLine == world.pin(of: spoke).line)
        // Linuxhost's end: the spoke says so, then links again.
        linuxhost.stop(keepListener: true)
        #expect(await eventually { own.store.card(now: Date())?.reachable == false })
        #expect(own.store.card(now: Date())?.sessions == nil, "down: the sessions are unknown")
        let again = try world.linuxhost(again: linuxhost)
        current.value = again
        let nodeAgain = try Node(again)
        nodeAgain.say(["linuxhost: back"])
        #expect(await eventually { own.store.titles == ["linuxhost: back"] && nodeAgain.store.titles(of: self.world.pc.id) == ["pc: the tests"] }, "\(spoke.outcomes.suffix(3))")
    }

    @Test func aDiallingEndpointKeepsItsKeyAcrossARestart() async throws {
        let (linuxhost, first) = try dialled()
        #expect(await eventually { first.linked(self.world.linux.id) }, "\(first.outcomes)")
        let (fingerprint, pin) = (first.endpoint.fingerprint, first.pinLine)
        first.stop()
        #expect(FileManager.default.fileExists(atPath: first.control) == false, "stopped: no control socket")
        // Started again on the same folders, with no pin written on either side.
        let second = try world.dialling(to: { [current] in current.value }, again: first)
        #expect(second.endpoint.fingerprint == fingerprint)
        try second.endpoint.start()
        #expect(await eventually { second.linked(self.world.linux.id) }, "\(second.outcomes)")
        #expect(second.pinLine == pin && pin != nil)
        // Linuxhost records an admission after its `ready`, which the spoke may have taken first.
        #expect(await eventually { linuxhost.outcomes.filter { $0.closedAt == nil && $0.device == self.world.pc.id }.count == 2 }, "\(linuxhost.outcomes)")
        #expect(!linuxhost.closed(at: .policy))
        #expect(await eventually { first.outcomes.last == .unlinked(peer: self.world.linux.id) }, "\(first.outcomes)")
    }

    /// In a process of its own, so every descriptor is this case's: once linked, the dialling endpoint has added one
    /// listening socket, its control socket, and no port.
    @Test func aDiallingEndpointOpensNoListener() async throws {
        await #expect(processExitsWith: .success) {
            /// The sockets listening now: each port, and each Unix socket's descriptor.
            func listening() -> (ports: [UInt16], unix: Int) {
                var ports: [UInt16] = [], unix = 0
                for fd in Int32(0)..<1024 {
                    if Platform.TCP.isListening(fd) { ports.append(Platform.TCP.localPort(fd) ?? 0) }
                    var address = sockaddr_un()
                    var size = socklen_t(MemoryLayout<sockaddr_un>.size), other = size, peer = sockaddr_un()
                    let named = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &size) } } == 0
                    let connected = withUnsafeMutablePointer(to: &peer) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getpeername(fd, $0, &other) } } == 0
                    if named, !connected, address.sun_family == sa_family_t(AF_UNIX) { unix += 1 }
                }
                return (ports, unix)
            }
            let world = try TwoNodeWorld()
            let spoke = try world.dialling(to: { world.lastLinuxhost })
            try world.write(world.linuxTrust(peers: [world.pin(of: spoke)]), .linux)
            let linuxhost = try world.linuxhost()
            try world.write(world.linuxTrust(peers: [world.linuxPin(fingerprint: linuxhost.endpoint.fingerprint)]), endpointOf: world.pcSpoke)
            let before = listening()
            #expect(before.ports == [linuxhost.port] && before.unix == 2, "linuxhost's port, and its control and relay sockets: \(before)")
            try spoke.endpoint.start()
            #expect(await eventually { spoke.linked(world.linux.id) }, "\(spoke.outcomes)")
            let after = listening()
            #expect(after.ports == before.ports, "no port: \(after.ports)")
            #expect(after.unix == before.unix + 1, "the control socket alone")
            #expect(try FileManager.default.contentsOfDirectory(atPath: spoke.run.path).sorted() == [NodeEndpoint.controlName, NodeEndpoint.pinName])
            world.stopAll()
        }
    }

    @Test func theSpokesCardForTheHubHasItsOpenLink() async throws {
        let (linuxhost, spoke) = try dialled { $0.originPort = 47900 }
        let node = try Node(linuxhost), own = try Node(control: spoke.control)
        #expect(await eventually { own.store.card(now: Date()) != nil })
        #expect(own.store.card(now: Date())?.open == "https://\(world.linux.name):47900/")
        // Linuxhost's card of the spoke has none: a spoke has no origin.
        #expect(await eventually { node.store.card(of: self.world.pc.id, now: Date()) != nil })
        #expect(node.store.card(of: world.pc.id, now: Date())?.open == nil)
        // The hub removed on the spoke: its card goes, and nothing dials.
        try world.write(world.linuxTrust(generation: 2, peers: []), endpointOf: world.pcSpoke)
        own.control.send(.reload)
        #expect(await eventually { own.store.card(now: Date()) == nil && spoke.refused("no peer is pinned") })
    }

    /// No peer, or several, in the spoke's trust file: nothing is dialled, and the node's cards say what is pinned, with
    /// no link to open and nothing reachable. One peer alone again, and it links.
    @Test func aSpokeDialsOnlyWhenExactlyOnePeerIsPinned() async throws {
        let (linuxhost, spoke) = try dialled(trust: { [world] _ in world.linuxTrust(peers: []) })
        let own = try Node(control: spoke.control)
        #expect(await eventually { spoke.refused("no peer is pinned") }, "\(spoke.outcomes)")
        #expect(world.count("dials") == 0 && own.store.cards(now: Date()).isEmpty)
        let pin = try world.linuxPin(fingerprint: linuxhost.endpoint.fingerprint)
        // Linuxhost first, then another: the first isn't guessed.
        try world.write(world.linuxTrust(generation: 2, peers: [pin, world.macPin()]), endpointOf: world.pcSpoke)
        own.control.send(.reload)
        #expect(await eventually { spoke.refused("more than one peer is pinned") }, "\(spoke.outcomes)")
        #expect(await eventually { own.store.pinnedIDs == [self.world.linux.id, self.world.mac.id] })
        #expect(own.store.cards(now: Date()).allSatisfy { !$0.reachable && $0.open == nil })
        #expect(world.count("dials") == 0 && linuxhost.outcomes.isEmpty, "\(linuxhost.outcomes)")
        try world.write(world.linuxTrust(generation: 3, peers: [pin]), endpointOf: world.pcSpoke)
        own.control.send(.reload)
        #expect(await eventually { spoke.linked(self.world.linux.id) }, "\(spoke.outcomes.suffix(3))")
        #expect(await eventually { own.store.card(now: Date())?.reachable == true && own.store.pinnedIDs == [self.world.linux.id] })
        // A second peer pinned under a live link ends it, and nothing dials again.
        try world.write(world.linuxTrust(generation: 4, peers: [pin, world.macPin()]), endpointOf: world.pcSpoke)
        own.control.send(.reload)
        #expect(await eventually { spoke.outcomes.contains(.unlinked(peer: self.world.linux.id)) })
        #expect(await eventually { own.store.cards(now: Date()).count == 2 && own.store.cards(now: Date()).allSatisfy { !$0.reachable && $0.open == nil } })
        #expect(await eventually { linuxhost.admitted == 1 })
    }

    /// The spoke takes only the pinned key from the pinned device, by its own look at Tailscale: each of these is right
    /// but for one thing, and none links.
    @Test func aDiallingEndpointTakesOnlyThePinnedKeyOfThePinnedDevice() async throws {
        let (linuxhost, spoke) = try dialled(trust: { [world] _ in try world.linuxTrust(peers: [world.linuxPin(fingerprint: NodeKey().fingerprint)]) })
        let own = try Node(control: spoke.control)
        #expect(await eventually { spoke.refused("proofs didn't complete") }, "another key: \(spoke.outcomes)")
        // The pinned key under another stable id: the name isn't that device's.
        try world.write(world.linuxTrust(generation: 2, peers: [world.linuxPin(fingerprint: linuxhost.endpoint.fingerprint, id: "nOther99CNTRL")]), endpointOf: world.pcSpoke)
        own.control.send(.reload)
        #expect(await eventually { spoke.refused("no longer belongs to the pinned device") }, "\(spoke.outcomes.suffix(3))")
        // The pin whole, and `whois` of the connection naming another device.
        world.set(whois: TwoNodeWorld.whois(world.phone), of: world.linux.address, on: .mac)
        try world.write(world.linuxTrust(generation: 3, peers: [world.linuxPin(fingerprint: linuxhost.endpoint.fingerprint)]), endpointOf: world.pcSpoke)
        own.control.send(.reload)
        #expect(await eventually { spoke.refused("names another device") }, "\(spoke.outcomes.suffix(3))")
        // A trust file of another Tailscale owner. `whois` is put right only once that file is in force: before, the pin
        // was whole and the next dial would have linked.
        try world.write(world.linuxTrust(generation: 4, peers: [world.linuxPin(fingerprint: linuxhost.endpoint.fingerprint)], ownerID: 77), endpointOf: world.pcSpoke)
        own.control.send(.reload)
        #expect(await eventually { spoke.refused("the trust file's owner isn't") }, "\(spoke.outcomes.suffix(3))")
        world.set(whois: TwoNodeWorld.whois(world.linux), of: world.linux.address, on: .mac)
        #expect(!spoke.everLinked && linuxhost.admitted == 0 && own.store.titles.isEmpty)
        #expect(await eventually { own.store.card(now: Date())?.reachable == false })
        // All of it right: it links.
        try world.write(world.linuxTrust(generation: 5, peers: [world.linuxPin(fingerprint: linuxhost.endpoint.fingerprint)]), endpointOf: world.pcSpoke)
        own.control.send(.reload)
        #expect(await eventually { spoke.linked(self.world.linux.id) }, "\(spoke.outcomes.suffix(3))")
    }

    /// The control socket in dial mode: the owner's account alone, and nothing but what linuxhost's endpoint says there
    /// (a state, a summary, the readers' report: closed, since nobody reads from a spoke). The key's file is the
    /// endpoint's account's alone, and one anybody else can read starts nothing.
    @Test func aDiallingEndpointGivesItsKeyToNobodyAndItsStateToTheOwnerAlone() async throws {
        let (linuxhost, spoke) = try dialled()
        try Node(linuxhost).say(["linuxhost: the hub"])
        world.set(spokeControlUID: TwoNodeWorld.pcUID + 1)
        let stranger = try EndpointControlTests.Raw(spoke.control)
        stranger.send(Self.hello)
        #expect(await stranger.anyLine() == nil, "closed with nothing answered")
        world.set(spokeControlUID: TwoNodeWorld.pcUID)
        let raw = try EndpointControlTests.Raw(spoke.control)
        raw.send(Self.hello)
        let key = try String(contentsOf: spoke.state.appendingPathComponent(NodeEndpoint.keyName), encoding: .utf8).trimmingCharacters(in: .newlines)
        var kinds: Set<String> = []
        // To the hub's summary and the readers' report, in whichever order they come; then its answer to a closing.
        while !kinds.isSuperset(of: ["summary", "readers"]), let line = await raw.anyLine() {
            #expect(!line.contains(key) && !line.contains(spoke.endpoint.fingerprint))
            switch EndpointControl.FromEndpoint(line: Data(line.utf8)) {
            case .hello: kinds.insert("hello")
            case .peerState(let state): #expect(state.peer == world.linux.id)
            case .peerSummary(let peer, _):
                #expect(peer == world.linux.id)
                kinds.insert("summary")
            case .readersState(let report):
                #expect(report == .init(reads: .off, generation: 1))
                kinds.insert("readers")
            default: Issue.record("not a message of linuxhost's: \(line)")
            }
        }
        #expect(kinds == ["hello", "summary", "readers"])
        raw.send(#"{"kind":"reads.close","all":true}"#)
        #expect(await raw.report() == .init(reads: .off, generation: 1))
        raw.send(#"{"kind":"admit","device":"nAbC"}"#)
        #expect(await raw.next { _ in false } == nil, "an unknown kind closes it")
        let older = try EndpointControlTests.Raw(spoke.control)
        older.send(#"{"kind":"hello","version":1}"#)
        #expect(await older.anyLine() == #"{"kind":"mismatch","version":\#(NodeLinks.controlVersion)}"#)
        // The key's file.
        let path = spoke.state.appendingPathComponent(NodeEndpoint.keyName).path
        var found = stat()
        #expect(lstat(path, &found) == 0 && found.st_mode & 0o7777 == 0o600 && found.st_uid == geteuid())
        spoke.stop()
        #expect(chmod(path, 0o640) == 0)
        #expect(throws: NodeEndpoint.Refusal.self) { try self.world.dialling(to: { nil }, again: spoke) }
        // Nothing of the state folder but the key: no hint, no listener's record.
        #expect(try FileManager.default.contentsOfDirectory(atPath: spoke.state.path) == [NodeEndpoint.keyName])
    }

    /// What the program starts as, before it reads anything else: an unknown mode refuses, and dial mode refuses any
    /// socket it is handed. `vibeswitcher-endpoint` itself, with no owner named, so it never starts whatever it decides.
    @Test func anUnknownModeOrAnInheritedSocketStartsNothing() async throws {
        #expect(EndpointMode.named(in: [:]) == .success(.accept) && EndpointMode.named(in: [EndpointMode.variable: "dial"]) == .success(.dial))
        for value in ["", "Dial", "dial ", "accept", "serve", "1"] {
            guard case .failure(let refusal) = EndpointMode.named(in: [EndpointMode.variable: value]) else { Issue.record("\(value) is a mode"); continue }
            #expect(refusal.why.contains(EndpointMode.variable) && (value.isEmpty || value == "dial " || !refusal.why.contains(value + " ")))
        }
        #expect(EndpointDial.inheritedRefusal(environment: [:], descriptors: []) == nil)
        for passed in ["LISTEN_FDS", "LISTEN_PID", "LISTEN_FDNAMES"] {
            #expect(EndpointDial.inheritedRefusal(environment: [passed: "0"], descriptors: [])?.why.contains(passed) == true)
        }
        let listening = try Platform.TCP.listenOnLoopback().get()
        defer { Sys.close(listening.fd) }
        #expect(EndpointDial.inheritedRefusal(environment: [:], descriptors: [0, listening.fd])?.why.contains("descriptor \(listening.fd)") == true)

        func started(_ environment: [String: String]) async throws -> (status: Int32, said: String) {
            let said = world.scratch.url("said-\(UUID().uuidString)")
            try Data().write(to: said)
            let program = builtProducts.appendingPathComponent("vibeswitcher-endpoint").path
            let status = try await offPool {
                Result { try runToEnd(program, [], environment: environment, output: .path(said.path, flags: O_WRONLY | O_APPEND)) }
            }.get()
            return (status, try String(contentsOf: said, encoding: .utf8))
        }
        // The control: with neither, it goes on to the next thing it needs.
        for environment in [[:], [EndpointMode.variable: "dial"]] {
            let plain = try await started(environment)
            #expect(plain.status == 78 && plain.said.contains("VS_OWNER_UID"), "\(plain)")
        }
        let unknown = try await started([EndpointMode.variable: "dail"])
        #expect(unknown.status == 78 && unknown.said.contains(EndpointMode.variable) && !unknown.said.contains("VS_OWNER_UID"), "\(unknown)")
        let handed = try await started([EndpointMode.variable: "dial", "LISTEN_FDS": "1", "LISTEN_PID": "1"])
        #expect(handed.status == 78 && handed.said.contains("LISTEN_FDS") && !handed.said.contains("VS_OWNER_UID"), "\(handed)")
    }

    /// With the build's own switch a spoke's endpoint has its key, its pin line and its control socket (what pinning
    /// needs), and dials nothing, at its start or when told to look again.
    @Test func withTheSwitchOffASpokeDialsNothing() async throws {
        let (linuxhost, spoke) = try dialled { $0.links = NodeLinks.usersNode }
        #expect(!NodeLinks.usersNode)
        let own = try Node(control: spoke.control)
        #expect(await eventually { own.store.pinnedIDs == [self.world.linux.id] })
        #expect(try spoke.pinLine == world.pin(of: spoke).line)
        #expect(!spoke.endpoint.dials, "no dialling thread")
        try world.write(world.linuxTrust(generation: 2, peers: []), endpointOf: world.pcSpoke)
        own.control.send(.reload)
        #expect(await eventually { own.store.pinnedIDs.isEmpty }, "the reload was taken")
        #expect(!spoke.endpoint.dials && world.count("dials") == 0 && spoke.outcomes.isEmpty && linuxhost.outcomes.isEmpty)
    }

    // MARK: Pin, link, restart, unpin

    @Test func pinThenLinkShowsTheSessionsOnBothSides() async throws {
        let linuxhost = try pinned()
        defer { linuxhost.stop() }
        // What `nodes show` prints on linuxhost is what the Mac pinned.
        #expect(linuxhost.pinLine == "node \(linuxhost.endpoint.fingerprint) \(world.linux.id) \(world.linux.name)")
        let node = try Node(linuxhost)
        node.say(["linuxhost: the build"])
        world.set(macSummary: TwoNodeWorld.summary(["mac: the review", "mac: the notes"]))
        let mac = mac()
        mac.dialer.start()
        defer { mac.dialer.stop() }
        #expect(await eventually { mac.store.titles == ["linuxhost: the build"] }, "\(mac.attempts.all)")
        #expect(await eventually { node.store.titles == ["mac: the review", "mac: the notes"] })
        let card = try #require(mac.store.card(now: Date()))
        #expect(card.id == world.linux.id && card.name == world.linux.name && card.reachable)
        #expect(card.open == "https://\(world.linux.name):\(NodeLinks.originPort)/", "the Open link is the pin's, Mac to linuxhost only")
        #expect(node.store.card(now: Date())?.open == nil)
        // A change on either side arrives as a whole new summary.
        node.say(["linuxhost: the build", "linuxhost: a second session"])
        #expect(await eventually { mac.store.titles.count == 2 })
        world.set(macSummary: TwoNodeWorld.summary(["mac: only one now"]))
        mac.dialer.changed()
        #expect(await eventually { node.store.titles == ["mac: only one now"] })
    }

    /// The wider summary (T2): each side's projects, open cards, load and facts reach the other's card, masked again
    /// there by the receiver's own masks; and the peer's rows stay on the card.
    @Test func projectsCardsLoadAndTheNodeCrossTheLink() async throws {
        let linuxhost = try pinned()
        defer { linuxhost.stop() }
        let node = try Node(linuxhost)
        let token = "ghp" + "_" + String(repeating: "aB3dE6gH9", count: 4)
        let linuxFacts = NodeSummary.Facts(projects: [.init(id: "p1", name: "wallet", folder: "dev/wallet", lead: .running, team: 3, cards: 1)],
                                           cards: [.init(project: "p1", title: "Rotate the key", column: "running")],
                                           load: .init(load1: 231, load5: 187, cores: 16, memory: 38, running: 2),
                                           node: .init(system: .linux, commit: "8fbe8aed3", started: 1_700_000_000))
        node.control.send(.ownSummary(NodeSummary.make(seq: 1, sources: [.init(id: "s1", project: "p1", title: "linuxhost: the build", state: .working, activity: 1, kind: .lead)],
                                                       facts: linuxFacts, mask: { $0 }).bytes))
        // The Mac's sender let a token through (its mask is the identity here): linuxhost's node masks it with its own.
        let macFacts = NodeSummary.Facts(projects: [.init(id: "m1", name: "notes", folder: "notes", lead: .held, team: 0, cards: 1)],
                                         cards: [.init(project: "m1", title: "use \(token) now", column: "planned")],
                                         load: .init(load1: 90, load5: 120, cores: 10, memory: 61, running: 1), node: .init(system: .macos, commit: "abcdef1", started: 5))
        world.set(macSummary: NodeSummary.make(seq: 1, sources: [], facts: macFacts, mask: { $0 }).summary)
        let mac = mac()
        mac.dialer.start()
        defer { mac.dialer.stop() }
        #expect(await eventually { mac.store.card(now: Date())?.projects?.count == 1 }, "\(mac.attempts.all)")
        let macCard = try #require(mac.store.card(now: Date()))
        #expect(macCard.projects == linuxFacts.projects && macCard.cards == linuxFacts.cards)
        #expect(macCard.load == linuxFacts.load && macCard.node == linuxFacts.node && macCard.sessions?.map(\.title) == ["linuxhost: the build"])
        #expect(await eventually { node.store.card(now: Date())?.cards?.count == 1 })
        let linuxCard = try #require(node.store.card(now: Date()))
        #expect(linuxCard.projects == macFacts.projects && linuxCard.load == macFacts.load && linuxCard.node == macFacts.node)
        #expect(linuxCard.cards?.first?.title.contains("ghp" + "_aB3") == false && linuxCard.cards?.first?.title.hasPrefix("use ") == true)
        // Down, all of it is unknown: never the last rows.
        mac.dialer.stop()
        #expect(await eventually { node.store.card(now: Date())?.reachable == false })
        let down = try #require(node.store.card(now: Date()))
        #expect(down.projects == nil && down.cards == nil && down.load == nil && down.node == nil)
    }

    @Test func restartEachSideAndTheSessionsReturn() async throws {
        var linuxhost = try pinned()
        var node = try Node(linuxhost)
        node.say(["linuxhost: one"])
        world.set(macSummary: TwoNodeWorld.summary(["mac: one"]))
        var mac = mac()
        mac.dialer.start()
        #expect(await eventually { mac.store.titles == ["linuxhost: one"] && node.store.titles == ["mac: one"] })
        // Linuxhost's endpoint restarts (the same key, the same port): the Mac greys, dials again, and the sessions return.
        let fingerprint = linuxhost.endpoint.fingerprint
        linuxhost.stop(keepListener: true)
        #expect(await eventually { mac.store.card(now: Date())?.reachable == false })
        #expect(mac.store.card(now: Date())?.sessions == nil, "down: the sessions are unknown")
        linuxhost = try world.linuxhost(again: linuxhost)
        current.value = linuxhost
        #expect(linuxhost.endpoint.fingerprint == fingerprint)
        node = try Node(linuxhost)
        node.say(["linuxhost: one"])
        #expect(await eventually { mac.store.titles == ["linuxhost: one"] && node.store.titles == ["mac: one"] }, "\(mac.attempts.all.suffix(3))")
        // The Mac's side restarts: a new dialer and a new store.
        mac.dialer.stop()
        #expect(await eventually { node.store.card(now: Date())?.reachable == false })
        mac = self.mac()
        mac.dialer.start()
        defer { mac.dialer.stop(); linuxhost.stop() }
        #expect(await eventually { mac.store.titles == ["linuxhost: one"] && node.store.titles == ["mac: one"] })
    }

    /// The socket unit holds the listener while the service restarts: a connection made meanwhile waits in its queue
    /// and is the new endpoint's, admitted in the one order as any other.
    @Test func aQueuedConnectionSurvivesAnEndpointRestart() async throws {
        let first = try pinned()
        first.stop(keepListener: true)
        // Serve's connection, its PROXY header and the upgrade's request, with no endpoint accepting.
        let fd = try world.connect(to: first, from: world.mac)
        let key = "dGhlIHNhbXBsZSBub25jZQ=="
        #expect(SocketIO.write(fd, NodeLinkUpgrade.request(host: "\(world.linux.name):\(NodeLinks.originPort)", key: key)))
        let linuxhost = try world.linuxhost(again: first)
        current.value = linuxhost
        defer { linuxhost.stop() }
        // The new endpoint answers it: 101, then its challenge.
        let answered = await offPool { () -> Bool in
            var bytes: [UInt8] = []
            var patience = Patience()
            while patience.ready(fd), let chunk = SocketIO.read(fd, upTo: 4096, within: 1), !chunk.isEmpty {
                bytes.append(contentsOf: chunk)
                if String(decoding: bytes, as: UTF8.self).contains(#"{"t":"challenge""#) { break }
            }
            let text = String(decoding: bytes, as: UTF8.self)
            return text.hasPrefix("HTTP/1.1 101 ") && text.contains(#"{"t":"challenge""#)
        }
        Sys.close(fd)
        #expect(answered)
        #expect(await eventually { linuxhost.closed(at: .handshake) }, "and it ends as any link whose proofs never come")
    }

    @Test func unpinClosesAndPurges() async throws {
        let linuxhost = try pinned()
        defer { linuxhost.stop() }
        let node = try Node(linuxhost)
        node.say(["linuxhost: one"])
        world.set(macSummary: TwoNodeWorld.summary(["mac: one"]))
        let mac = mac()
        mac.dialer.start()
        defer { mac.dialer.stop() }
        #expect(await eventually { mac.store.titles == ["linuxhost: one"] && node.store.titles == ["mac: one"] })
        // Linuxhost removes the Mac: under the new generation the link closes and the node's card and rows are gone.
        try world.write(world.linuxTrust(generation: 2, peers: []), .linux)
        node.control.send(.reload)
        #expect(await eventually { node.store.card(now: Date()) == nil })
        #expect(await eventually { mac.store.card(now: Date())?.reachable == false })
        #expect(await eventually { linuxhost.closed(at: .policy, "isn't a pinned peer") }, "the Mac's next dial finds no pin")
        // The Mac removes linuxhost: nothing is left of it there either, and nothing dials.
        try world.write(world.macTrust(generation: 2, peers: []), .mac)
        mac.dialer.reload()
        #expect(await eventually { mac.store.card(now: Date()) == nil })
        #expect(await eventually { mac.attempts.refused("no peer is pinned") })
    }

    @Test func unpinDuringAPendingHandshakeClosesIt() async throws {
        let linuxhost = try pinned()
        defer { linuxhost.stop() }
        let node = try Node(linuxhost)
        // The upgrade is answered and the challenge sent; the Mac's `hello` never comes.
        let pending = try #require(try world.upgrade(to: linuxhost, from: world.mac))
        guard case .frame(.text(let challenge)) = await offPool({ pending.receive(within: hangGuard) }) else {
            Issue.record("no challenge")
            return
        }
        #expect(NodeLinkMessage(text: challenge).map { if case .challenge = $0 { return true } else { return false } } == true)
        try world.write(world.linuxTrust(generation: 2, peers: []), .linux)
        node.control.send(.reload)
        #expect(await offPool { pending.receive(within: hangGuard) } == .closed, "the pending handshake ends with the pin")
        #expect(await eventually { linuxhost.closed(at: .handshake) })
        #expect(linuxhost.admitted == 0)
    }

    @Test func aPinChangeBetweenTheProofsAndReadyAdmitsNothing() async throws {
        let linuxhost = try pinned()
        defer { linuxhost.stop() }
        // The handshake by hand, the pin replaced (the same peer, a new generation) before the Mac's proof arrives.
        let transport = try #require(try world.upgrade(to: linuxhost, from: world.mac))
        defer { transport.close() }
        guard case .frame(.text(let first)) = await offPool({ transport.receive(within: hangGuard) }), case .challenge(let theirs)? = NodeLinkMessage(text: first) else {
            Issue.record("no challenge")
            return
        }
        let mine = Data(repeating: 7, count: TwoNodeTranscript.challengeBytes)
        #expect(transport.send(.text(NodeLinkMessage.hello(spki: world.macKey.spki, challenge: mine).text)))
        guard case .frame(.text(let second)) = await offPool({ transport.receive(within: hangGuard) }), case .proofLinux(let spki, _)? = NodeLinkMessage(text: second) else {
            Issue.record("no proof")
            return
        }
        try world.write(world.linuxTrust(generation: 2, peers: [world.macPin()]), .linux)
        linuxhost.endpoint.look()
        let inputs = TwoNodeTranscript.Inputs(origin: NodeLinks.origin(name: world.linux.name), challengeLinux: theirs, challengeMac: mine,
                                              macSPKI: world.macKey.spki, linuxSPKI: spki, macStableID: world.mac.id, linuxStableID: world.linux.id)
        let proof = try #require(TwoNodeTranscript.proof(by: .mac, inputs, key: world.macKey))
        _ = transport.send(.text(NodeLinkMessage.proofMac(signature: proof).text))
        #expect(await offPool { transport.receive(within: hangGuard) } == .closed, "no `ready` under the old generation")
        #expect(linuxhost.admitted == 0)
    }

    // MARK: Who is refused

    @Test func aWrongKeyIsRefusedByBothSides() async throws {
        let linuxhost = try pinned()
        defer { linuxhost.stop() }
        let node = try Node(linuxhost)
        // A Mac whose key isn't the pinned one: linuxhost ends the handshake at its `hello`.
        let other = mac(key: NodeKey())
        other.dialer.start()
        #expect(await eventually { linuxhost.closed(at: .handshake) })
        #expect(await eventually { other.attempts.refused("proofs didn't complete") })
        other.dialer.stop()
        #expect(linuxhost.admitted == 0 && node.store.titles.isEmpty)
        // A Mac that pinned another key for linuxhost refuses linuxhost's proof and sends none of its own.
        try world.write(world.macTrust(generation: 2, peers: [world.linuxPin(fingerprint: NodeKey().fingerprint)]), .mac)
        let wary = mac()
        wary.dialer.start()
        defer { wary.dialer.stop() }
        #expect(await eventually { wary.attempts.refused("proofs didn't complete") })
        #expect(linuxhost.admitted == 0)
        #expect(wary.store.card(now: Date())?.reachable == false)
    }

    @Test func aSignatureUnderTheVerifiersOwnRoleOrASelfKeyIsRefused() async throws {
        let linuxhost = try pinned()
        defer { linuxhost.stop() }
        // The Mac's proof signed under the Linux role: the same key, the same transcript, the wrong label.
        let transport = try #require(try world.upgrade(to: linuxhost, from: world.mac))
        guard case .frame(.text(let first)) = await offPool({ transport.receive(within: hangGuard) }), case .challenge(let theirs)? = NodeLinkMessage(text: first) else {
            Issue.record("no challenge")
            return
        }
        let mine = Data(repeating: 9, count: TwoNodeTranscript.challengeBytes)
        _ = transport.send(.text(NodeLinkMessage.hello(spki: world.macKey.spki, challenge: mine).text))
        guard case .frame(.text(let second)) = await offPool({ transport.receive(within: hangGuard) }), case .proofLinux(let spki, _)? = NodeLinkMessage(text: second) else {
            Issue.record("no proof")
            return
        }
        let inputs = TwoNodeTranscript.Inputs(origin: NodeLinks.origin(name: world.linux.name), challengeLinux: theirs, challengeMac: mine,
                                              macSPKI: world.macKey.spki, linuxSPKI: spki, macStableID: world.mac.id, linuxStableID: world.linux.id)
        let wrongRole = try #require(TwoNodeTranscript.proof(by: .linux, inputs, key: world.macKey))
        _ = transport.send(.text(NodeLinkMessage.proofMac(signature: wrongRole).text))
        #expect(await offPool { transport.receive(within: hangGuard) } == .closed)
        // A second `hello` in place of the proof ends it too.
        let again = try #require(try world.upgrade(to: linuxhost, from: world.mac))
        _ = await offPool { again.receive(within: hangGuard) }
        _ = again.send(.text(NodeLinkMessage.hello(spki: world.macKey.spki, challenge: mine).text))
        _ = await offPool { again.receive(within: hangGuard) }
        _ = again.send(.text(NodeLinkMessage.hello(spki: world.macKey.spki, challenge: mine).text))
        #expect(await offPool { again.receive(within: hangGuard) } == .closed)
        #expect(await eventually { linuxhost.outcomes.filter { $0.closedAt == .handshake }.count == 2 })
        #expect(linuxhost.admitted == 0)
    }

    @Test func aWrongStableIDIsRefused() async throws {
        // Linuxhost pinned the Mac's key under another stable id: the device `whois` names is no pinned peer.
        try world.write(world.linuxTrust(peers: [world.macPin(id: "nOther99CNTRL")]), .linux)
        let linuxhost = try world.linuxhost()
        current.value = linuxhost
        defer { linuxhost.stop() }
        try world.write(world.macTrust(peers: [world.linuxPin(fingerprint: linuxhost.endpoint.fingerprint)]), .mac)
        let mac = mac()
        mac.dialer.start()
        #expect(await eventually { linuxhost.closed(at: .policy, "isn't a pinned peer") })
        mac.dialer.stop()
        // The Mac pinned linuxhost's key under another stable id: its name doesn't belong to that id, so nothing dials.
        try world.write(world.macTrust(generation: 2, peers: [world.linuxPin(fingerprint: linuxhost.endpoint.fingerprint, id: "nOther99CNTRL")]), .mac)
        let before = world.count("dials")
        let wary = self.mac()
        wary.dialer.start()
        defer { wary.dialer.stop() }
        #expect(await eventually { wary.attempts.refused("nothing is dialled") })
        #expect(world.count("dials") == before)
        #expect(linuxhost.admitted == 0)
    }

    @Test func aTaggedPeerIsRefusedBeforeTheFirstSummary() async throws {
        let linuxhost = try pinned()
        defer { linuxhost.stop() }
        let node = try Node(linuxhost)
        node.say(["linuxhost: never sent to a tagged device"])
        world.set(macSummary: TwoNodeWorld.summary(["mac: never taken"]))
        // The right key, id and name, and a tag: refused at the identity step, before the upgrade is answered.
        world.set(whois: TwoNodeWorld.whois(world.mac, tagged: true), of: world.mac.address, on: .linux)
        let mac = mac()
        mac.dialer.start()
        #expect(await eventually { linuxhost.closed(at: .identity, "tagged") })
        mac.dialer.stop()
        #expect(linuxhost.admitted == 0 && node.store.titles.isEmpty && mac.store.titles.isEmpty)
        // The Mac refuses a tagged linuxhost the same way: after the connect, before its `hello`.
        world.set(whois: TwoNodeWorld.whois(world.mac), of: world.mac.address, on: .linux)
        world.set(whois: TwoNodeWorld.whois(world.linux, tagged: true), of: world.linux.address, on: .mac)
        let wary = self.mac()
        wary.dialer.start()
        defer { wary.dialer.stop() }
        #expect(await eventually { wary.attempts.refused("tagged") })
        #expect(linuxhost.admitted == 0 && wary.store.titles.isEmpty)
    }

    @Test func aTagThatComesLaterClosesTheLinkAtTheNextLook() async throws {
        let linuxhost = try pinned()
        defer { linuxhost.stop() }
        let node = try Node(linuxhost)
        world.set(macSummary: TwoNodeWorld.summary(["mac: one"]))
        let mac = mac { $0.backoff = { _ in 30 } }
        mac.dialer.start()
        defer { mac.dialer.stop() }
        #expect(await eventually { node.store.titles == ["mac: one"] })
        world.set(whois: TwoNodeWorld.whois(world.mac, tagged: true), of: world.mac.address, on: .linux)
        node.control.send(.reload)
        #expect(await eventually { node.store.card(now: Date())?.reachable == false }, "the 30 s look closes it")
        #expect(node.store.card(now: Date())?.sessions == nil)
    }

    @Test func aNameMovedToAnotherStableIDIsNotDialled() async throws {
        let linuxhost = try pinned()
        defer { linuxhost.stop() }
        // In the Mac's status linuxhost's name now belongs to another device.
        let impostor = TwoNodeWorld.Device(id: "nImpost9CNTRL", name: world.linux.name, address: "100.64.0.9")
        world.set(status: TwoNodeWorld.status(own: world.mac, peers: [impostor]), on: .mac)
        let mac = mac()
        mac.dialer.start()
        #expect(await eventually { mac.attempts.refused("nothing is dialled") })
        #expect(world.count("dials") == 0 && world.count("mac-whois") == 0)
        // The name on two devices, the pinned one among them, isn't dialled either.
        world.set(status: TwoNodeWorld.status(own: world.mac, peers: [world.linux, impostor]), on: .mac)
        mac.dialer.reload()
        #expect(await eventually { mac.attempts.all.filter { $0.contains("nothing is dialled") }.count >= 3 })
        mac.dialer.stop()
        #expect(world.count("dials") == 0)
        #expect(linuxhost.outcomes.isEmpty)
    }

    @Test func anAddressThatChangesMidHandshakeRefuses() async throws {
        let linuxhost = try pinned()
        defer { linuxhost.stop() }
        let node = try Node(linuxhost)
        world.set(macSummary: TwoNodeWorld.summary(["mac: never taken"]))
        let moved = TwoNodeWorld.Device(id: world.linux.id, name: world.linux.name, address: "100.64.0.7")
        // The dial's first `whois` is of the connected socket: by then the handshake is under way, and `status` moves.
        let mac = mac {
            let whois = $0.whois
            $0.whois = { [world] source in
                defer { world.set(status: TwoNodeWorld.status(own: world.mac, peers: [moved]), on: .mac) }
                return whois(source)
            }
        }
        mac.dialer.start()
        defer { mac.dialer.stop() }
        #expect(await eventually { mac.attempts.refused("address changed during the handshake") })
        #expect(mac.store.card(now: Date())?.reachable == false && mac.store.titles.isEmpty)
        // Linuxhost had admitted it; the Mac closed before any summary of its own, so linuxhost's node holds no row.
        #expect(await eventually { node.store.card(now: Date())?.reachable == false })
        #expect(node.store.titles.isEmpty)
    }

    @Test func aConnectionToAnotherAddressThanStatusListsRefuses() async throws {
        let linuxhost = try pinned()
        defer { linuxhost.stop() }
        let mac = mac {
            let connect = $0.connect
            $0.connect = { address, name, port in
                connect(address, name, port).map { .init(transport: $0.transport, remote: .init("100.64.0.9", port)) }
            }
        }
        mac.dialer.start()
        defer { mac.dialer.stop() }
        #expect(await eventually { mac.attempts.refused("isn't to the address Tailscale lists") })
        #expect(linuxhost.admitted == 0)
    }

    // MARK: What a link carries

    /// A link by hand that sends `frames` after `ready`, and what linuxhost's node then shows.
    private func afterReady(_ frames: [NodeLinkFrame], first: [String] = ["mac: the good one"]) async throws -> (card: PeerStore.Card?, closed: Bool) {
        let linuxhost = try pinned()
        defer { linuxhost.stop() }
        let node = try Node(linuxhost)
        let link = try #require(try world.link(to: linuxhost))
        defer { link.close() }
        #expect(link.send(.binary(TwoNodeWorld.summary(first).encoded)))
        #expect(await eventually { node.store.titles == first })
        for frame in frames { _ = link.send(frame) }
        let closed = await offPool { () -> Bool in
            while true {
                switch link.receive(within: hangGuard) {
                case .closed: return true
                case .timedOut: return false
                case .frame: continue
                }
            }
        }
        _ = await eventually { node.store.card(now: Date())?.reachable == false }
        return (node.store.card(now: Date()), closed)
    }

    /// The envelope after the sessions with every other section empty (the schema's version 2).
    private static let rest = #""projects":{"cut":false,"rows":[]},"cards":{"cut":false,"rows":[]},"#
        + #""load":{"load1":0,"load5":0,"cores":0,"memory":0,"running":0},"node":{"started":0}}"#

    private func summaryBytes(seq: Int, _ row: String) -> Data {
        Data((#"{"v":2,"seq":\#(seq),"sessions":{"cut":false,"rows":[\#(row)]},"# + Self.rest).utf8)
    }

    @Test func oversizedMalformedAndUnknownFieldSummariesAreRefusedWhole() async throws {
        let row = #"{"id":"s9","project":"p1","title":"mac: the bad one","state":"working","question":null,"activity":5,"kind":"plain"}"#
        let unknownField = #"{"id":"s9","project":"p1","title":"mac: the bad one","state":"working","question":null,"activity":5,"kind":"plain","cwd":"/Users/x"}"#
        let longTitle = #"{"id":"s9","project":"p1","title":"\#(String(repeating: "a", count: NodeSummary.titleBytes + 1))","state":"working","question":null,"activity":5,"kind":"plain"}"#
        let oversized = Data(#"{"v":2,"seq":2,"sessions":{"cut":false,"rows":["#.utf8)
            + Data((0..<((NodeSummary.mostBytes + 1500) / (row.utf8.count + 1))).map { _ in row }.joined(separator: ",").utf8) + Data(("]}," + Self.rest).utf8)
        #expect(oversized.count > NodeSummary.mostBytes && oversized.count <= SocketLinkTransport.mostBytes)
        let bad: [Data] = [oversized, Data("{not json".utf8), summaryBytes(seq: 2, unknownField), summaryBytes(seq: 2, longTitle),
                           Data(#"{"v":1,"seq":2,"sessions":{"cut":false,"rows":[]}}"#.utf8),
                           Data((#"{"v":2,"seq":2,"sessions":{"cut":false,"rows":[]},"links":{"cut":false,"rows":[]},"# + Self.rest).utf8),
                           Data((#"{"v":2,"seq":2,"sessions":{"cut":false,"rows":[]},"# + Self.rest.replacingOccurrences(of: #""projects":{"cut":false,"rows":[]}"#,
                                with: #""projects":{"cut":false,"rows":[{"id":"p1","name":"the bad one","folder":"../etc","lead":"none","team":0,"cards":0}]}"#)).utf8),
                           summaryBytes(seq: 2, row.replacingOccurrences(of: "s9", with: "../s9")),
                           summaryBytes(seq: 2, row.replacingOccurrences(of: "\"working\"", with: "\"sleeping\"")),
                           summaryBytes(seq: 1, row)]
        for bytes in bad {
            let after = try await afterReady([.binary(bytes)])
            #expect(after.closed, "an invalid summary closes the link")
            let card = try #require(after.card)
            #expect(card.note == NodeSummary.refusedWords, "the card says a summary was refused")
            #expect(card.sessions == nil && !card.reachable)
            #expect(String(describing: card).contains("the bad one") == false, "nothing of the refused bytes is kept")
        }
    }

    @Test func thePreviousSummaryStaysWhenOneIsRefused() async throws {
        let linuxhost = try pinned()
        defer { linuxhost.stop() }
        let raw = try EndpointControlTests.Raw(linuxhost.control)
        raw.send(Self.hello)
        _ = await raw.next()
        _ = await raw.next()
        let link = try #require(try world.link(to: linuxhost))
        defer { link.close() }
        #expect(await raw.next()?.contains(#""reachable":true"#) == true)
        let good = TwoNodeWorld.summary(["mac: the good one"]).encoded
        _ = link.send(.binary(good))
        #expect(await raw.next() == String(decoding: EndpointControl.FromEndpoint.peerSummary(peer: world.mac.id, good).line, as: UTF8.self))
        _ = link.send(.binary(Data((#"{"v":2,"seq":2,"sessions":{"cut":false,"rows":[]},"extra":1,"# + Self.rest).utf8)))
        // The endpoint tells its node only that one was refused and the link is down: no bytes of it, and no new summary.
        let state = try #require(await raw.next())
        #expect(state.contains(#""reachable":false"#) && state.contains(#""refused":true"#) && !state.contains("extra"))
    }

    @Test func aHundredWaitingRowsOfQuotesFitByTheLastTrim() async throws {
        let linuxhost = try pinned()
        defer { linuxhost.stop() }
        let node = try Node(linuxhost)
        // Every byte of every text escapes to two: the envelope fits only by dropping waiting rows.
        let quotes = String(repeating: "\"", count: 400)
        let made = NodeSummary.make(seq: 1, sources: (0..<100).map {
            .init(id: "w\($0)", project: "p1", title: quotes, state: .waiting, question: quotes, activity: 1_700_000_000 + $0, kind: .lead)
        }, mask: { $0 })
        #expect(made.bytes.count <= NodeSummary.mostBytes && made.summary.sessionsCut)
        #expect(made.summary.sessions.count < 100 && made.summary.sessions.count > 50)
        world.set(macSummary: made.summary)
        let mac = mac()
        mac.dialer.start()
        defer { mac.dialer.stop() }
        #expect(await eventually { node.store.card(now: Date())?.sessions?.count == made.summary.sessions.count })
        let card = try #require(node.store.card(now: Date()))
        #expect(card.sessionsCut)
        #expect(card.sessions?.allSatisfy { $0.title.utf8.count == NodeSummary.titleBytes && $0.question?.utf8.count == NodeSummary.questionBytes } == true)
        // The newest waiting rows are the ones kept.
        #expect(card.sessions?.contains { $0.id == "w99" } == true && card.sessions?.contains { $0.id == "w0" } == false)
    }

    @Test func aLowerGenerationClosesTheLink() async throws {
        try world.write(world.linuxTrust(generation: 5, peers: [world.macPin()]), .linux)
        let linuxhost = try world.linuxhost()
        current.value = linuxhost
        defer { linuxhost.stop() }
        try world.write(world.macTrust(generation: 5, peers: [world.linuxPin(fingerprint: linuxhost.endpoint.fingerprint)]), .mac)
        let node = try Node(linuxhost)
        world.set(macSummary: TwoNodeWorld.summary(["mac: one"]))
        let mac = mac()
        mac.dialer.start()
        defer { mac.dialer.stop() }
        #expect(await eventually { node.store.titles == ["mac: one"] })
        // A rolled-back file on linuxhost, the same peer in it: no trust at all while this endpoint runs.
        try world.write(world.linuxTrust(generation: 4, peers: [world.macPin()]), .linux)
        node.control.send(.reload)
        #expect(await eventually { node.store.card(now: Date()) == nil }, "the peer and its rows are gone")
        #expect(await eventually { linuxhost.closed(at: .identity, "no trust file") }, "and the Mac's next dial is refused")
        let admitted = linuxhost.admitted
        // The same on the Mac: its own file rolled back closes its side and dials nothing.
        try world.write(world.linuxTrust(generation: 6, peers: [world.macPin()]), .linux)
        node.control.send(.reload)
        #expect(await eventually { linuxhost.admitted == admitted + 1 }, "a higher generation links again")
        try world.write(world.macTrust(generation: 3, peers: [world.linuxPin(fingerprint: linuxhost.endpoint.fingerprint)]), .mac)
        mac.dialer.reload()
        #expect(await eventually { mac.store.card(now: Date()) == nil })
        #expect(await eventually { mac.attempts.all.last == "no peer is pinned" })
    }

    @Test func identityHeadersAreIgnored() async throws {
        let linuxhost = try pinned()
        defer { linuxhost.stop() }
        let claims = [("Tailscale-User-Login", TwoNodeWorld.login), ("Tailscale-User-Name", "Owner"), ("X-Forwarded-For", world.mac.address),
                      ("X-Vibeswitcher-Node", world.mac.id), ("Authorization", "Bearer " + world.macKey.fingerprint), ("Cookie", "node=\(world.mac.id)")]
        // The phone, claiming to be the Mac in every header: `whois` of the PROXY `src` decides, and it is no peer.
        let fd = try world.connect(to: linuxhost, from: world.phone)
        defer { Sys.close(fd) }
        _ = SocketIO.write(fd, NodeLinkUpgrade.request(host: "\(world.linux.name):\(NodeLinks.originPort)", key: "dGhlIHNhbXBsZSBub25jZQ==", extra: claims))
        #expect(await offPool { TwoNodeWorld.closedUnread(fd) })
        #expect(await eventually { linuxhost.closed(at: .policy, "isn't a pinned peer") })
        // The Mac with the same headers, and a Host that isn't linuxhost's, links as it would without them.
        let link = try #require(try world.link(to: linuxhost, extra: claims))
        defer { link.close() }
        #expect(await eventually { linuxhost.admitted == 1 })
    }

    @Test func onlySummaryAndPingAreTaken() async throws {
        for frame in [NodeLinkFrame.text(#"{"t":"sessions.list"}"#), .text(NodeLinkMessage.ready.text), .text(#"{"t":"ping","x":1}"#),
                      .text(NodeLinkMessage.hello(spki: world.macKey.spki, challenge: Data(repeating: 1, count: 32)).text), .text("ping")] {
            let after = try await afterReady([frame])
            #expect(after.closed, "\(frame) closes the link")
            #expect(after.card?.note == nil, "no summary was refused: the link just ended")
        }
        // A ping is taken; a second within 5 s closes the link.
        let after = try await afterReady([.text(NodeLinkMessage.ping.text), .text(NodeLinkMessage.ping.text)])
        #expect(after.closed)
        // Three summaries within a second close it too: sent back to back after the first was taken, so the first
        // being slow to land can't spread them over more than a second.
        let burst = try await afterReady([.binary(TwoNodeWorld.summary(["two"]).encodedWith(seq: 2)), .binary(TwoNodeWorld.summary(["three"]).encodedWith(seq: 3)),
                                          .binary(TwoNodeWorld.summary(["four"]).encodedWith(seq: 4))])
        #expect(burst.closed)
    }

    @Test func nothingIsSentBeforeReady() async throws {
        let linuxhost = try pinned()
        defer { linuxhost.stop() }
        let node = try Node(linuxhost)
        node.say(["linuxhost: one"])
        // A summary sent in place of `hello`: the link ends, and linuxhost sent nothing but its challenge.
        let transport = try #require(try world.upgrade(to: linuxhost, from: world.mac))
        guard case .frame(.text(let first)) = await offPool({ transport.receive(within: hangGuard) }) else {
            Issue.record("no challenge")
            return
        }
        #expect(first.hasPrefix(#"{"t":"challenge""#))
        _ = transport.send(.binary(TwoNodeWorld.summary(["mac: too early"]).encoded))
        #expect(await offPool { transport.receive(within: hangGuard) } == .closed)
        #expect(await eventually { linuxhost.closed(at: .handshake) })
        #expect(node.store.titles.isEmpty)
    }

    // MARK: Masks

    @Test func theReceiversPairingCodeIsMasked() async throws {
        let linuxhost = try pinned()
        defer { linuxhost.stop() }
        let node = try Node(linuxhost)
        // The Mac's live pairing code, which linuxhost can't know: it travels in a title, and the Mac's own mask takes it.
        let code = "4827-1593"
        node.say(["pair with \(code) on the phone"])
        let live = TwoNodeWorld.Box<String>()
        live.value = code
        let store = PeerStore(mask: { text in
            let masked = Redaction.secrets(in: text)
            return live.value.map { masked.replacingOccurrences(of: $0, with: "••••") } ?? masked
        })
        let mac = mac(store: store)
        mac.dialer.start()
        defer { mac.dialer.stop() }
        #expect(await eventually { !store.titles.isEmpty })
        #expect(store.titles == ["pair with •••• on the phone"])
        // A code that becomes live after the row was stored is masked at the next emission too.
        live.value = "phone"
        #expect(store.titles == ["pair with •••• on the ••••"])
    }

    @Test func aCodeAndATokenStraddlingTheCapAreMasked() async throws {
        let linuxhost = try pinned()
        defer { linuxhost.stop() }
        let node = try Node(linuxhost)
        let token = "ghp" + "_" + String(repeating: "aB3dE6gH9", count: 4)
        let code = "4827-1593"
        // Each starts just inside the title's cap and ends outside it: cut first, a fragment of each would travel.
        let title = String(repeating: "t", count: NodeSummary.titleBytes - 6) + token
        let question = String(repeating: "q", count: NodeSummary.questionBytes - 4) + code + "\nsecond line " + token
        let made = NodeSummary.make(seq: 1, sources: [.init(id: "s1", title: title, state: .waiting, question: question, activity: 9, kind: .plain)],
                                    mask: { Redaction.secrets(in: $0).replacingOccurrences(of: code, with: "••••") })
        world.set(macSummary: made.summary)
        let mac = mac()
        mac.dialer.start()
        defer { mac.dialer.stop() }
        #expect(await eventually { !node.store.titles.isEmpty })
        let row = try #require(node.store.card(now: Date())?.sessions?.first)
        #expect(!row.title.contains("ghp") && !row.title.contains("aB3"))
        #expect(row.question?.contains("4827") == false && row.question?.contains("second line") == false)
        #expect(row.title.utf8.count <= NodeSummary.titleBytes && (row.question?.utf8.count ?? 0) <= NodeSummary.questionBytes)
    }

    @Test func aRemoteSessionIDEqualToALocalOneChangesNothingLocal() async throws {
        let linuxhost = try pinned()
        defer { linuxhost.stop() }
        let node = try Node(linuxhost)
        // Linuxhost's own session `s0`, and the Mac's `s0` with another title and state.
        let local = TwoNodeWorld.summary(["linuxhost: mine"])
        node.control.send(.ownSummary(local.encoded))
        world.set(macSummary: TwoNodeWorld.summary(["mac: the same id"], state: .ended))
        let mac = mac()
        mac.dialer.start()
        defer { mac.dialer.stop() }
        #expect(await eventually { node.store.titles == ["mac: the same id"] && mac.store.titles == ["linuxhost: mine"] })
        #expect(node.store.card(now: Date())?.sessions?.first?.id == local.sessions.first?.id)
        // The peer's row lives only in the peer's card, under the pinned id; linuxhost's own summary still says its own.
        #expect(node.store.card(now: Date())?.id == world.mac.id)
        node.control.send(.ownSummary(local.encoded))
        world.set(macSummary: TwoNodeWorld.summary(["mac: the same id, renamed"], state: .ended))
        mac.dialer.changed()
        #expect(await eventually { node.store.titles == ["mac: the same id, renamed"] })
        #expect(mac.store.titles == ["linuxhost: mine"], "the local row was never the remote one's")
        // A summary under an id the pin doesn't name is dropped by the store itself.
        node.store.took(TwoNodeWorld.summary(["from nowhere"]), from: "nOther99CNTRL")
        #expect(node.store.titles == ["mac: the same id, renamed"])
    }

    // MARK: Budgets and the boundary

    @Test func pendingHandshakesNeverTakeReadersSlots() async throws {
        let linuxhost = try pinned { $0.manifest = ["/"] }
        defer { linuxhost.stop() }
        let first = try #require(try world.upgrade(to: linuxhost, from: world.mac))
        let second = try #require(try world.upgrade(to: linuxhost, from: world.mac))
        defer { first.close(); second.close() }
        // A third pending link finds the link route's budget taken, before any lookup.
        let lookups = world.count("whois")
        let third = try world.connect(to: linuxhost, from: world.mac)
        defer { Sys.close(third) }
        _ = SocketIO.write(third, NodeLinkUpgrade.request(host: "\(world.linux.name):\(NodeLinks.originPort)", key: "dGhlIHNhbXBsZSBub25jZQ=="))
        #expect(await offPool { TwoNodeWorld.closedUnread(third) })
        #expect(await eventually { linuxhost.closed(at: .budget) })
        #expect(world.count("whois") == lookups)
        // Readers still get theirs: each reaches its route's policy (closed there while reads are off), none is turned away for room.
        var readers: [Int32] = []
        defer { readers.forEach { Sys.close($0) } }
        let page = "GET / HTTP/1.1\r\nHost: \(world.linux.name):\(NodeLinks.originPort)\r\nSec-Fetch-Site: none\r\nSec-Fetch-Mode: navigate\r\n\r\n"
        for _ in 0..<6 {
            let fd = try world.connect(to: linuxhost, from: world.phone)
            _ = SocketIO.write(fd, Data(page.utf8))
            readers.append(fd)
        }
        #expect(await eventually { linuxhost.outcomes.filter { $0.closedAt == .policy && $0.why == NodeEndpoint.readsOffWords }.count == 6 })
        #expect(linuxhost.outcomes.filter { $0.closedAt == .budget }.count == 1)
        // And a pending link that then proves itself is admitted while the other still waits.
        #expect(try world.prove(first, to: linuxhost))
        #expect(await eventually { linuxhost.admitted == 1 })
    }

    @Test func aNewAdmittedLinkClosesTheOld() async throws {
        let linuxhost = try pinned()
        defer { linuxhost.stop() }
        let node = try Node(linuxhost)
        let old = try #require(try world.link(to: linuxhost))
        defer { old.close() }
        _ = old.send(.binary(TwoNodeWorld.summary(["mac: from the old link"]).encoded))
        #expect(await eventually { node.store.titles == ["mac: from the old link"] })
        let new = try #require(try world.link(to: linuxhost))
        defer { new.close() }
        #expect(await offPool { old.receive(within: hangGuard) } == .closed, "the old link is closed")
        _ = new.send(.binary(TwoNodeWorld.summary(["mac: from the new link"]).encoded))
        #expect(await eventually { node.store.titles == ["mac: from the new link"] })
        #expect(node.store.card(now: Date())?.reachable == true, "the old link's end doesn't mark the new one down")
    }

    @Test func aConnectionWhoseRowIsNotRootsIsClosedUnread() async throws {
        let linuxhost = try pinned()
        defer { linuxhost.stop() }
        // The user's own direct connection to the backend, with a PROXY header it wrote itself.
        let fd = try world.connect(to: linuxhost, uid: Int(TwoNodeWorld.linuxUID), from: world.mac)
        defer { Sys.close(fd) }
        _ = SocketIO.write(fd, NodeLinkUpgrade.request(host: "\(world.linux.name):\(NodeLinks.originPort)", key: "dGhlIHNhbXBsZSBub25jZQ=="))
        #expect(await offPool { TwoNodeWorld.closedUnread(fd) })
        #expect(await eventually { linuxhost.closed(at: .row) })
        #expect(world.count("whois") == 0 && linuxhost.admitted == 0)
    }

    @Test func theKeyNeverLeavesTheEndpointsFolder() async throws {
        let linuxhost = try pinned()
        defer { linuxhost.stop() }
        let key = linuxhost.state.appendingPathComponent(NodeEndpoint.keyName)
        let attributes = try FileManager.default.attributesOfItem(atPath: key.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let stored = try String(contentsOf: key, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        // Everything the endpoint publishes or says to its node: the pin line and the control messages hold no key.
        let raw = try EndpointControlTests.Raw(linuxhost.control)
        raw.send(Self.hello)
        let said = [await raw.next(), await raw.next()].compactMap { $0 }.joined()
        #expect(!said.contains(stored) && linuxhost.pinLine?.contains(stored) == false)
        let pin = linuxhost.run.appendingPathComponent(NodeEndpoint.pinName)
        #expect((try FileManager.default.attributesOfItem(atPath: pin.path)[.posixPermissions] as? NSNumber)?.intValue == 0o644)
    }
}

extension NodeSummary {
    /// This summary's bytes under another `seq`.
    func encodedWith(seq: Int) -> Data {
        var copy = self
        copy.seq = seq
        return copy.encoded
    }
}
