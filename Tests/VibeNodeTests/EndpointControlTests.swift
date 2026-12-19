import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// The endpoint's control socket (the two-node design, "How the user's node talks to it, and what crosses"): only the
/// owner's account by the socket's own credentials (behind a seam here: CI can't make accounts), `hello` first with
/// the protocol's version, newline-delimited JSON in one spelling, and an unknown kind closing the connection.
final class EndpointControlTests: @unchecked Sendable {
    /// This build's greeting.
    static let hello = #"{"kind":"hello","version":\#(NodeLinks.controlVersion)}"#

    let world: TwoNodeWorld
    let linuxhost: TwoNodeWorld.Linuxhost

    init() throws {
        world = try TwoNodeWorld()
        try world.write(world.linuxTrust(peers: [world.macPin()]), .linux)
        linuxhost = try world.linuxhost()
    }

    /// Whatever endpoint a case left running is stopped, so the world (and its scratch) goes with the case.
    deinit { world.stopAll() }

    /// A raw connection to `control.sock`.
    final class Raw: @unchecked Sendable {
        let fd: Int32
        let lines: EndpointControl.Lines

        init(_ path: String) throws {
            var address = try #require(Platform.Sockets.unixAddress(path))
            let made = Platform.Sockets.makeSocket(type: Platform.Sockets.stream)
            fd = made
            lines = EndpointControl.Lines(fd: made)
            try #require(made >= 0)
            let connected = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(made, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            try #require(connected == 0)
        }

        deinit { Sys.close(fd) }

        func send(_ text: String) { _ = SocketIO.write(fd, Data((text + "\n").utf8)) }

        /// The next line that isn't a `readers.state` (those are pushed whenever the readers change, and the cases
        /// about other messages pass over them), or nil at the connection's end.
        func next(sourceLocation: SourceLocation = #_sourceLocation) async -> String? {
            while true {
                let line = await anyLine(sourceLocation: sourceLocation)
                guard let line, line.hasPrefix(#"{"kind":"readers.state""#) else { return line }
            }
        }

        /// The next line that `holds`, passing over every other line; nil at the connection's end.
        func next(sourceLocation: SourceLocation = #_sourceLocation, where holds: (String) -> Bool) async -> String? {
            while let line = await anyLine(sourceLocation: sourceLocation) {
                if holds(line) { return line }
            }
            return nil
        }

        /// The next `readers.state` that `holds`, passing over every other line; nil at the connection's end.
        func report(sourceLocation: SourceLocation = #_sourceLocation,
                    _ holds: (EndpointControl.ReadersReport) -> Bool = { _ in true }) async -> EndpointControl.ReadersReport? {
            while let line = await anyLine(sourceLocation: sourceLocation) {
                if case .readersState(let report)? = EndpointControl.FromEndpoint(line: Data(line.utf8)), holds(report) { return report }
            }
            return nil
        }

        /// The next line, or nil at the connection's end. Silence until the hang guard is an issue of its own, not an
        /// end: a nil here means the endpoint closed the connection (the blind check: "closes it" passed on silence).
        func anyLine(sourceLocation: SourceLocation = #_sourceLocation) async -> String? {
            let (line, silent) = await offPool { [self] () -> (String?, Bool) in
                var patience = Patience()
                var ranOut = false
                let line = lines.next(stopped: {
                    ranOut = !patience.lasts()
                    return ranOut
                }).map { String(decoding: $0, as: UTF8.self) }
                return (line, line == nil && ranOut)
            }
            if silent { Issue.record("no line and no end within the hang guard", sourceLocation: sourceLocation) }
            return line
        }
    }

    @Test func theOwnersHelloIsAnsweredWithTheStateAndThePeersLastSummary() async throws {
        let raw = try Raw(linuxhost.control)
        raw.send(Self.hello)
        #expect(await raw.next() == Self.hello)
        let state = try #require(await raw.next())
        let read = try #require(EndpointControl.FromEndpoint(line: Data(state.utf8)))
        guard case .peerState(let peer) = read else {
            Issue.record("not a peer.state: \(state)")
            return
        }
        #expect(peer.generation == 1 && peer.peer == world.mac.id && peer.name == world.mac.name && !peer.reachable && !peer.refused)
    }

    @Test func aConnectionOfAnotherUidIsRefused() async throws {
        world.set(controlUID: TwoNodeWorld.linuxUID + 1)
        let raw = try Raw(linuxhost.control)
        raw.send(Self.hello)
        #expect(await raw.next() == nil, "closed with nothing answered")
    }

    @Test func anUnknownKindClosesIt() async throws {
        for line in [#"{"kind":"admit","device":"nAbC"}"#, #"{"kind":"reload","extra":1}"#, #"{"kind":"reload"} "#, "not json", Self.hello] {
            let raw = try Raw(linuxhost.control)
            raw.send(Self.hello)
            #expect(await raw.next() == Self.hello)
            #expect(await raw.next()?.contains("peer.state") == true)
            raw.send(line)
            let after = await raw.next()
            #expect(after == nil, "\(line) closes the connection, with nothing more said: \(after ?? "")")
        }
        // Nothing but `hello` is taken first.
        let raw = try Raw(linuxhost.control)
        raw.send(#"{"kind":"reload"}"#)
        #expect(await raw.next() == nil)
    }

    @Test func aProtocolMismatchSaysTheEndpointNeedsUpdating() async throws {
        let raw = try Raw(linuxhost.control)
        raw.send(#"{"kind":"hello","version":\#(NodeLinks.controlVersion + 1)}"#)
        #expect(await raw.next() == #"{"kind":"mismatch","version":\#(NodeLinks.controlVersion)}"#)
        #expect(await raw.next() == nil, "and nothing more is taken")
        // A node of the protocol before `readers.state` (version 1) is told the same.
        let older = try Raw(linuxhost.control)
        older.send(#"{"kind":"hello","version":1}"#)
        #expect(await older.next() == #"{"kind":"mismatch","version":\#(NodeLinks.controlVersion)}"#)
        #expect(await older.next() == nil)
        // The node's side of the same answer: its card says what to run.
        #expect(EndpointControl.mismatchWords.hasPrefix("the endpoint needs updating"))
        #expect(EndpointControl.mismatchWords.contains("sudo -k /usr/local/libexec/vibeswitcher-endpoint-update"))
        let store = PeerStore(mask: { $0 })
        store.pinned(try world.macPin(), now: Date())
        store.needs(EndpointControl.mismatchWords)
        #expect(store.card(now: Date())?.note == EndpointControl.mismatchWords)
    }

    /// The control version is pinned here: 4, since `peer.summary` names its peer's stable id and each `peer.state` every
    /// pinned one (several peers on one endpoint). A node of version 3 (the relay's) is told the endpoint needs updating.
    @Test func aVersion3NodeIsToldToUpdate() async throws {
        #expect(NodeLinks.controlVersion == 4, "version 4: peer.summary names its peer's stable id, peer.state every pinned one")
        let raw = try Raw(linuxhost.control)
        raw.send(#"{"kind":"hello","version":3}"#)
        #expect(await raw.next() == #"{"kind":"mismatch","version":4}"#)
        #expect(await raw.next() == nil, "and nothing more is taken")
        // A version-3 line of a summary, with no peer, isn't one this build reads.
        let summary = TwoNodeWorld.summary(["t"]).encoded
        #expect(EndpointControl.FromEndpoint(line: Data(#"{"kind":"peer.summary","summary":"#.utf8) + summary + Data("}".utf8)) == nil)
    }

    /// A node that comes back to its endpoint keeps no card of a peer no longer pinned: every state names them all.
    @Test func aCardOfAPeerNoLongerPinnedGoesWhenTheNodeConnects() async throws {
        let store = PeerStore(mask: { $0 })
        #expect(store.pin(try world.pin(of: world.pcSpoke), now: Date()), "a card from before, of a peer since removed")
        let client = EndpointControlClient(path: linuxhost.control, store: store)
        try #require(client.start())
        defer { client.stop() }
        #expect(await eventually { store.pinnedIDs == [world.mac.id] })
        // A summary under an id the store holds no card of is dropped, never filed elsewhere.
        store.took(TwoNodeWorld.summary(["pc: stray"]), from: world.pc.id)
        #expect(store.cards(now: Date()).allSatisfy { $0.sessions == nil })
    }

    /// The bounds: one link and one card per pinned peer, a trust file's most; the readers' budget leaves room for every
    /// link and both pending ones; the largest summary under the longest id fits a control line.
    @Test func thePeersAreBounded() throws {
        #expect(NodeEndpoint.mostLinks == TrustFile.mostPeers && PeerStore.mostCards == TrustFile.mostPeers && TrustFile.mostPeers == 4)
        #expect(NodeEndpoint.mostReaders + NodeEndpoint.mostPendingLinks + NodeEndpoint.mostLinks == NodeEndpoint.mostConnections)
        #expect(NodeEndpoint.mostReaders == 26)
        let longest = EndpointControl.FromEndpoint.peerSummary(peer: String(repeating: "n", count: 40), Data(repeating: 0x20, count: NodeSummary.mostBytes)).line
        #expect(longest.count + 1 <= EndpointControl.mostBytes)
        // A store takes a fifth card from no one.
        let store = PeerStore(mask: { $0 })
        for n in 1...4 { #expect(store.pin(try #require(NodePin(fingerprint: String(repeating: "\(n)", count: 64), stableID: "nPeer\(n)CNTRL", name: "p\(n).tail1234.ts.net")), now: Date())) }
        #expect(!store.pin(try #require(NodePin(fingerprint: String(repeating: "5", count: 64), stableID: "nPeer5CNTRL", name: "p5.tail1234.ts.net")), now: Date()))
        #expect(store.pinnedIDs == (1...4).map { "nPeer\($0)CNTRL" })
        // Nor does a state name more than four, or the same id twice, or leave its own peer out.
        func state(_ peer: String, _ pinned: [String]) -> Data {
            let list = pinned.map { #""\#($0)""# }.joined(separator: ",")
            return Data(#"{"kind":"peer.state","generation":1,"peer":"\#(peer)","name":"\#(peer.isEmpty ? "" : "p.tail1234.ts.net")","reachable":false,"since":0,"refused":false,"pinned":[\#(list)]}"#.utf8)
        }
        #expect(EndpointControl.FromEndpoint(line: state("nPeer1CNTRL", (1...4).map { "nPeer\($0)CNTRL" })) != nil)
        // The longest state (a 253-byte name, four 40-character ids) is still one line this build reads.
        let name = String(repeating: "a", count: 60) + "." + String(repeating: "b", count: 60) + "." + String(repeating: "c", count: 60) + "."
            + String(repeating: "d", count: 54) + ".tail1234.ts.net"
        let ids = (1...4).map { String(repeating: "n", count: 39) + "\($0)" }
        let longestState = EndpointControl.PeerState(generation: 1_000_000, peer: ids[0], name: name, reachable: true, since: Int(Int32.max), refused: true, pinned: ids)
        #expect(name.utf8.count == 253 && TrustFile.isName(name))
        #expect(EndpointControl.FromEndpoint(line: EndpointControl.FromEndpoint.peerState(longestState).line) == .peerState(longestState))
        for bad in [state("nPeer1CNTRL", (1...5).map { "nPeer\($0)CNTRL" }), state("nPeer1CNTRL", ["nPeer1CNTRL", "nPeer1CNTRL"]),
                    state("nPeer1CNTRL", ["nPeer2CNTRL"]), state("", ["nPeer2CNTRL"]), state("nPeer1CNTRL", ["nPeer1CNTRL", "a\\\"b"])] {
            #expect(EndpointControl.FromEndpoint(line: bad) == nil, "\(String(decoding: bad, as: UTF8.self))")
        }
        // A summary is read only under a stable id, in the one spelling.
        let summary = TwoNodeWorld.summary(["t"]).encoded
        let good = EndpointControl.FromEndpoint.peerSummary(peer: "nPeer1CNTRL", summary)
        #expect(EndpointControl.FromEndpoint(line: good.line) == good)
        for peer in ["", #"nPe"er1CNTRL"#, String(repeating: "n", count: 41), "n-er1CNTRL", "nPeer1CNTRL\" "] {
            let line = Data(#"{"kind":"peer.summary","peer":"\#(peer)","summary":"#.utf8) + summary + Data("}".utf8)
            #expect(EndpointControl.FromEndpoint(line: line) == nil, "\(peer)")
        }
    }

    /// A spoke's endpoint names the hub's origin in its one state, last: read only as the pinned name's own https origin
    /// with a port, since the node's page opens it. Without one the line is the bytes it was.
    @Test func aStatesOriginIsThePinnedNamesOwn() throws {
        func line(_ origin: String, peer: String = "nPeer1CNTRL", pinned: String = #""nPeer1CNTRL""#) -> Data {
            Data(#"{"kind":"peer.state","generation":1,"peer":"\#(peer)","name":"\#(peer.isEmpty ? "" : "p.tail1234.ts.net")","reachable":false,"since":0,"refused":false,"pinned":[\#(pinned)]\#(origin)}"#.utf8)
        }
        let plain = EndpointControl.PeerState(generation: 1, peer: "nPeer1CNTRL", name: "p.tail1234.ts.net", reachable: false, since: 0, refused: false)
        var named = plain
        named.origin = "https://p.tail1234.ts.net:47832"
        #expect(EndpointControl.FromEndpoint.peerState(plain).line == line("") && EndpointControl.FromEndpoint(line: line("")) == .peerState(plain))
        let good = line(#","origin":"https://p.tail1234.ts.net:47832""#)
        #expect(EndpointControl.FromEndpoint.peerState(named).line == good && EndpointControl.FromEndpoint(line: good) == .peerState(named))
        for bad in ["https://evil.tail1234.ts.net:47832", "http://p.tail1234.ts.net:47832", "https://p.tail1234.ts.net", "https://p.tail1234.ts.net:0",
                    "https://p.tail1234.ts.net:047832", "https://p.tail1234.ts.net:99999", "https://p.tail1234.ts.net:+847", "https://p.tail1234.ts.net:47832/", "https://u" + "@" + "p.tail1234.ts.net:47832",
                    "javascript:1", ""] {
            #expect(EndpointControl.FromEndpoint(line: line(#","origin":"\#(bad)""#)) == nil, "\(bad)")
        }
        for bad in [line(#","origin":null"#), line(#","origin":47832"#), line(#","origin":"https://:47832""#, peer: "", pinned: ""),
                    line(#","origin":"https://p.tail1234.ts.net:47832""#, pinned: #""nPeer1CNTRL","nPeer2CNTRL""#)] {
            #expect(EndpointControl.FromEndpoint(line: bad) == nil, "\(String(decoding: bad, as: UTF8.self))")
        }
        // The longest such state is still one line this build reads.
        let name = [60, 60, 60, 54].enumerated().map { String(repeating: "abcd"[String.Index(utf16Offset: $0.offset, in: "abcd")], count: $0.element) }.joined(separator: ".") + ".tail1234.ts.net"
        let longest = EndpointControl.PeerState(generation: UInt64(Int64.max), peer: String(repeating: "n", count: 40), name: name, reachable: false, since: Int(Int32.max),
                                                refused: false, origin: NodeLinks.origin(name: name, port: .max))
        #expect(name.utf8.count == 253 && EndpointControl.FromEndpoint(line: EndpointControl.FromEndpoint.peerState(longest).line) == .peerState(longest))
    }

    @Test func anOwnSummaryOutsideTheSchemaIsRefused() async throws {
        let link = try #require(try world.link(to: linuxhost))
        defer { link.close() }
        #expect(await eventually { linuxhost.admitted == 1 })
        let good = TwoNodeWorld.summary(["a session on linuxhost"]).encoded
        for bad in [#"{"v":1,"seq":1,"sessions":{"cut":false,"rows":[]},"projects":[]}"#,
                    #"{"v":1,"seq":1,"sessions":{"cut":false,"rows":[{"id":"s0","project":"p1","title":"t","state":"working","question":null,"activity":1,"kind":"plain","path":"/etc"}]}}"#,
                    #"{"v":2,"seq":1,"sessions":{"cut":false,"rows":[]}}"#, "[]"] {
            let raw = try Raw(linuxhost.control)
            raw.send(Self.hello)
            _ = await raw.next()
            _ = await raw.next()
            raw.send(#"{"kind":"own.summary","summary":\#(bad)}"#)
            // The link's admission tells every greeted connection its state after the outcome this case waited on,
            // so a late `peer.state` may come first; nothing else does.
            var after = await raw.next()
            while let line = after, line.hasPrefix(#"{"kind":"peer.state""#) { after = await raw.next() }
            #expect(after == nil, "refused, and the connection closed: \(bad)")
        }
        // The link got none of them: the first summary it carries is the one inside the schema.
        let raw = try Raw(linuxhost.control)
        raw.send(Self.hello)
        _ = await raw.next()
        _ = await raw.next()
        raw.send(String(decoding: EndpointControl.FromNode.ownSummary(good).line, as: UTF8.self))
        let got = await offPool { link.receive(within: hangGuard) }
        guard case .frame(.binary(let bytes)) = got, case .success(let summary) = NodeSummary.decode(bytes) else {
            Issue.record("no summary on the link: \(got)")
            return
        }
        #expect(summary.sessions.map(\.title) == ["a session on linuxhost"])
    }

    /// The peer's state in a greeting: `hello`, then the state line.
    private func greetedState() async throws -> EndpointControl.PeerState {
        let raw = try Raw(linuxhost.control)
        raw.send(Self.hello)
        _ = await raw.next()
        let line = try #require(await raw.next())
        guard case .peerState(let state)? = EndpointControl.FromEndpoint(line: Data(line.utf8)) else {
            Issue.record("not a peer.state: \(line)")
            throw CancellationError()
        }
        return state
    }

    /// Two looks at once (the 30 s recheck and a `reload`): the one that read the file before a removal, then waited
    /// on `tailscale status`, finishes last, and must not put the removed pin back (the blind check).
    @Test func aLookOfOlderReadsNeverPutsARemovedPinBack() async throws {
        let gate = TwoNodeWorld.Gate()
        world.set(statusGate: gate)
        let endpoint = linuxhost.endpoint
        // The first look reads generation 1 (the Mac pinned) and waits in `status`.
        async let first: Void = offPool { endpoint.look() }
        #expect(await gate.entered(1))
        // The Mac is removed; the second look reads generation 2 and waits in `status` too.
        try world.write(world.linuxTrust(generation: 2, peers: []), .linux)
        async let second: Void = offPool { endpoint.look() }
        #expect(await gate.entered(2))
        // The newer look applies first, then the older one.
        gate.release(2)
        await second
        gate.release(1)
        await first
        world.set(statusGate: nil)
        let state = try await greetedState()
        #expect(state.generation == 2 && state.peer.isEmpty, "the policy is the removal's: \(state)")
        // And the removed Mac is refused at the policy.
        #expect(try world.link(to: linuxhost) == nil)
        #expect(await eventually { linuxhost.closed(at: .policy, "isn't a pinned peer") })
    }

    /// The low-port rule falls under a live link: the link ends, and the node hears that it did (the blind check: the
    /// state went on saying reachable).
    @Test func aLoweredPortRuleTellsTheNodeTheLinkEnded() async throws {
        let link = try #require(try world.link(to: linuxhost))
        defer { link.close() }
        #expect(await eventually { linuxhost.admitted == 1 })
        #expect(try await greetedState().reachable)
        world.set(portStart: 80)
        let endpoint = linuxhost.endpoint
        await offPool { endpoint.look() }
        #expect(try await greetedState().reachable == false)
        #expect(await offPool { () -> Bool in
            while true {
                switch link.receive(within: hangGuard) {
                case .closed: return true
                case .timedOut: return false
                case .frame: continue
                }
            }
        }, "the live link ended")
    }

    @Test func readsCloseGoesToTheHintAndNothingReopens() async throws {
        let raw = try Raw(linuxhost.control)
        raw.send(Self.hello)
        _ = await raw.next()
        _ = await raw.next()
        raw.send(#"{"kind":"reads.close","device":"nPhone33CNTRL"}"#)
        #expect(await eventually { linuxhost.endpoint.hint.closes("nPhone33CNTRL") })
        #expect(!linuxhost.endpoint.hint.allClosed)
        raw.send(#"{"kind":"reads.close","all":true}"#)
        #expect(await eventually { linuxhost.endpoint.hint.allClosed })
        raw.send(#"{"kind":"reads.open"}"#)
        #expect(await raw.next() == nil, "there is no reopen message")
        #expect(linuxhost.endpoint.hint.allClosed)
    }

    /// An endpoint whose admitted readers are held (T3b's relay comes later), under a trust file with `reads on`.
    private func reading() throws -> TwoNodeWorld.Linuxhost {
        try world.write(world.linuxTrust(generation: 2, peers: [world.macPin()], reads: true), .linux)
        return try world.linuxhost {
            $0.readerHoldSeconds = hangGuard
            $0.recheckSeconds = hangGuard
        }
    }

    @Test func readsCloseForOneDeviceClosesThatDevicesLiveConnectionsAndNoOthers() async throws {
        let linuxhost = try reading()
        let phone = try #require(try await world.reader(from: world.phone, on: linuxhost), "admitted: \(linuxhost.outcomes)")
        let phoneAgain = try #require(try await world.reader(from: world.phone, on: linuxhost))
        let mac = try #require(try await world.reader(from: world.mac, on: linuxhost))
        defer { [phone, phoneAgain, mac].forEach { Sys.close($0) } }
        let raw = try Raw(linuxhost.control)
        raw.send(Self.hello)
        let before = await raw.report { $0.reading.count == 2 }
        #expect(before?.reads == .on && before?.reading.map(\.id) == [world.mac.id, world.phone.id].sorted() && before?.closed == [])
        raw.send(#"{"kind":"reads.close","device":"\#(world.phone.id)"}"#)
        let after = await raw.report { $0.closed == [self.world.phone.id] }
        #expect(after?.reads == .on && after?.reading.map(\.id) == [world.mac.id], "\(String(describing: after))")
        // Closed before the report was sent: both of the phone's connections, at once, and the Mac's not.
        #expect(await offPool { TwoNodeWorld.closedUnread(phone) && TwoNodeWorld.closedUnread(phoneAgain) })
        #expect(TwoNodeWorld.isOpen(mac), "another device's reader is untouched")
        // Each reader's own thread records its outcome after the socket is shut (`end` only shuts it): waited on.
        let phoneID = world.phone.id
        #expect(await eventually {
            linuxhost.outcomes.filter { $0.closedAt == .reader && $0.device == phoneID && $0.why.contains(NodeEndpoint.stoppedWords) }.count == 2
        })
        // And the phone isn't admitted again; the Mac still is.
        #expect(try await world.reader(from: world.phone, on: linuxhost) == nil)
        #expect(linuxhost.closed(at: .policy, NodeEndpoint.stoppedWords))
        let macAgain = try #require(try await world.reader(from: world.mac, on: linuxhost))
        Sys.close(macAgain)
    }

    @Test func offClosesEveryReaderPendingAdmissionsIncluded() async throws {
        let linuxhost = try reading()
        let phone = try #require(try await world.reader(from: world.phone, on: linuxhost))
        defer { Sys.close(phone) }
        let raw = try Raw(linuxhost.control)
        raw.send(Self.hello)
        #expect(await raw.report { $0.reading.count == 1 } != nil)
        // The Mac's reader is pending: its `status` (step 6) is held.
        let gate = TwoNodeWorld.Gate()
        world.set(statusGate: gate)
        let pending = try world.connect(to: linuxhost, from: world.mac)
        defer { Sys.close(pending) }
        _ = SocketIO.write(pending, world.readerRequest("/ws"))
        #expect(await gate.entered(1))
        raw.send(#"{"kind":"reads.close","all":true}"#)
        let off = await raw.report { $0.reads == .off }
        #expect(off?.reading == [] && off?.closed == [], "\(String(describing: off))")
        // Both closed before the pending lookup ends.
        #expect(await offPool { TwoNodeWorld.closedUnread(phone) })
        #expect(await offPool { TwoNodeWorld.closedUnread(pending) }, "the pending admission is closed at once")
        gate.release(1)
        world.set(statusGate: nil)
        #expect(await eventually { linuxhost.closed(at: .policy, NodeEndpoint.readsOffWords) }, "and never admitted: \(linuxhost.outcomes)")
        #expect(!linuxhost.outcomes.contains { $0.closedAt == nil && $0.device == world.mac.id })
        #expect(try await world.reader(from: world.phone, on: linuxhost) == nil)
    }

    /// The helper folds a closing into the file (`block`, `hint-folded`); the endpoint's reload applies the file and
    /// prunes the hint at or below the watermark; `--unblock` then reopens the device.
    @Test func aReloadAppliesTheFoldAndPrunesTheHint() async throws {
        let linuxhost = try reading()
        let first = try #require(try await world.reader(from: world.phone, on: linuxhost), "admitted under reads on: \(linuxhost.outcomes)")
        defer { Sys.close(first) }
        let raw = try Raw(linuxhost.control)
        raw.send(Self.hello)
        raw.send(#"{"kind":"reads.close","device":"\#(world.phone.id)"}"#)
        #expect(await raw.report { $0.closed == [self.world.phone.id] } != nil)
        let folded = try #require(linuxhost.endpoint.hint.snapshot.entries.last?.n)
        try world.write(world.linuxTrust(generation: 3, peers: [world.macPin()], reads: true, blocks: [world.phone.id], hintFolded: folded), .linux)
        raw.send(#"{"kind":"reload"}"#)
        let applied = await raw.report { $0.generation == 3 }
        #expect(applied?.reads == .on && applied?.closed == [world.phone.id], "the block now: \(String(describing: applied))")
        #expect(linuxhost.endpoint.hint.snapshot.entries.isEmpty)
        #expect(try await world.reader(from: world.phone, on: linuxhost) == nil)
        #expect(linuxhost.closed(at: .policy, NodeEndpoint.blockedWords))
        try world.write(world.linuxTrust(generation: 4, peers: [world.macPin()], reads: true, hintFolded: folded), .linux)
        raw.send(#"{"kind":"reload"}"#)
        #expect(await raw.report { $0.generation == 4 && $0.closed.isEmpty } != nil)
        let phone = try #require(try await world.reader(from: world.phone, on: linuxhost), "unblocked: admitted again")
        Sys.close(phone)
    }

    // MARK: A connection that stops reading (the relay's audit, F2)

    /// A summary bigger than a control socket's buffer: a connection that doesn't read can't take it whole.
    static func bigSummary(seq: Int = 1) -> Data {
        var summary = TwoNodeWorld.summary((0..<NodeSummary.mostSessions).map { "session \($0) " + String(repeating: "x", count: 140) })
        summary.seq = seq
        return summary.encoded
    }

    /// Whether the endpoint has closed `fd`'s other end (its bytes may still be unread): a look, no wait.
    static func hungUp(_ fd: Int32) -> Bool {
        var watched = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        return poll(&watched, 1, 0) > 0 && watched.revents & Int16(POLLHUP | POLLERR) != 0
    }

    /// A greeted connection that never reads, its socket filled: the endpoint closes it, and every other connection
    /// goes on being told, the threads that tell (the link's, another connection's) returning. Before, a send that
    /// couldn't finish waited for ever under `telling`, and nothing was told to anyone again.
    @Test func aConnectionThatStopsReadingIsClosedAndTheOthersAreStillTold() async throws {
        let link = try #require(try world.link(to: linuxhost))
        defer { link.close() }
        #expect(await eventually { linuxhost.admitted == 1 })
        let stalled = try Raw(linuxhost.control)
        stalled.send(Self.hello)
        let raw = try Raw(linuxhost.control)
        raw.send(Self.hello)
        #expect(await raw.next() == Self.hello)
        // The link's thread tells both its peer's summary, which the stalled connection can't take whole.
        #expect(link.send(.binary(Self.bigSummary())))
        #expect(await raw.next(where: { $0.hasPrefix(#"{"kind":"peer.summary""#) }) != nil, "the reading connection is told")
        // Then the readers' state, from the reading connection's own thread, until the stalled one is closed: its
        // socket full (a Linux socket takes far more than the summary), its send can't finish.
        var round = 0
        var patience = Patience()
        while !Self.hungUp(stalled.fd), patience.lasts() {
            let device = "nStalled\(round % 60)" + String(repeating: "C", count: 28)
            round += 1
            raw.send(#"{"kind":"reads.close","device":"\#(device)"}"#)
            guard await raw.report({ $0.closed.contains(device) }) != nil else { break }
        }
        #expect(Self.hungUp(stalled.fd), "closed after \(round) closings")
        // What it was sent before then is still there to read, then its end.
        var lines = 0
        while await stalled.anyLine() != nil { lines += 1 }
        #expect(lines >= 1)
        // The endpoint goes on: the reading connection is told the link's next summary and the next closing.
        #expect(link.send(.binary(Self.bigSummary(seq: 2))))
        #expect(await raw.next(where: { $0.hasPrefix(#"{"kind":"peer.summary""#) }) != nil)
        raw.send(#"{"kind":"reads.close","device":"nAfterwards1CNTRL"}"#)
        #expect(await raw.report { $0.closed.contains("nAfterwards1CNTRL") } != nil)
        // And a new connection is greeted.
        let again = try Raw(linuxhost.control)
        again.send(Self.hello)
        #expect(await again.next() == Self.hello)
    }

    /// A stalled connection doesn't hold up a closing: once its send is under way, another connection's closings
    /// still close the readers at once, one admitted meanwhile too (whose thread is telling the node it wants a relay).
    /// Before, the first closing's report waited for ever under `telling` on the connection's own thread, and the
    /// second closing was never read.
    @Test func aConnectionThatStopsReadingDoesntHoldUpAClosing() async throws {
        let linuxhost = try reading()
        let link = try #require(try world.link(to: linuxhost))
        defer { link.close() }
        #expect(await eventually { linuxhost.admitted == 1 })
        let phone = try #require(try await world.reader(from: world.phone, on: linuxhost), "admitted: \(linuxhost.outcomes)")
        defer { Sys.close(phone) }
        let stalled = try Raw(linuxhost.control)
        stalled.send(Self.hello)
        let raw = try Raw(linuxhost.control)
        raw.send(Self.hello)
        #expect(await raw.report { $0.reading.count == 1 } != nil)
        // The stalled connection's send is under way: the summary, which it can't take whole.
        #expect(link.send(.binary(Self.bigSummary())))
        #expect(await raw.next(where: { $0.hasPrefix(#"{"kind":"peer.summary""#) }) != nil)
        let mac = try #require(try await world.reader(from: world.mac, on: linuxhost), "admitted: \(linuxhost.outcomes)")
        defer { Sys.close(mac) }
        raw.send(#"{"kind":"reads.close","device":"\#(world.phone.id)"}"#)
        #expect(await offPool { TwoNodeWorld.closedUnread(phone) }, "the phone's reader is closed")
        raw.send(#"{"kind":"reads.close","device":"\#(world.mac.id)"}"#)
        #expect(await offPool { TwoNodeWorld.closedUnread(mac) }, "and the Mac's, admitted while the send was under way")
        #expect(await raw.report { $0.closed == [self.world.mac.id, self.world.phone.id].sorted() && $0.reading.isEmpty } != nil)
        // Each reader's own thread records its outcome after the socket is shut (`end` only shuts it): waited on.
        #expect(await eventually {
            linuxhost.outcomes.filter { $0.closedAt == .reader && $0.why.contains(NodeEndpoint.stoppedWords) }.count == 2
        })
        withExtendedLifetime(stalled) {}
    }

    /// The node's side: an endpoint that greets and then stops reading can't hold the node's send (its look's
    /// thread) for ever. The send fails, and the connection is closed.
    @Test func theNodesSendToAnEndpointThatStopsReadingEnds() async throws {
        let path = try world.scratch.shortFolder("ctlstall").appendingPathComponent("control.sock").path
        let listener = try UnixSocket.listen(path: path)
        defer { Sys.close(listener) }
        // The endpoint's side: `hello` answered, then nothing read.
        async let accepted = offPool { () -> Int32 in
            var patience = Patience()
            guard patience.ready(listener) else { return -1 }
            let fd = Platform.Sockets.accept(listener)
            guard fd >= 0, EndpointControl.Lines(fd: fd).next(stopped: { !patience.lasts() }) != nil else { return fd }
            _ = SocketIO.write(fd, Data((Self.hello + "\n").utf8))
            return fd
        }
        let client = EndpointControlClient(path: path, store: PeerStore(mask: { $0 }))
        #expect(await offPool { client.start() })
        let endpointSide = await accepted
        try #require(endpointSide >= 0)
        defer {
            client.stop()
            Sys.close(endpointSide)
        }
        let summary = Self.bigSummary()
        let ended = await offPool { () -> Bool in
            let done = DispatchSemaphore(value: 0)
            let sender = Thread {
                while client.send(.ownSummary(summary)) {}
                done.signal()
            }
            sender.start()
            var patience = Patience()
            if patience.wait(for: done) { return true }
            // Hung: let it go, so the case ends.
            _ = shutdown(endpointSide, Int32(SHUT_RDWR))
            return false
        }
        #expect(ended, "the node's send returned")
        #expect(!client.send(.reload), "and the connection is closed")
    }

    /// The greeting at its largest is queued whole: `hello`, a state and a summary at `NodeSummary.mostBytes` for each
    /// of `NodeEndpoint.mostLinks` pinned peers, and a readers' report near `ReadersReport.mostBytes`, all queued
    /// before the connection's writer takes a byte. Before, the queue's cap was 4 × 64 KiB, sized for one peer's
    /// greeting, and a node greeted with every peer's summary at its cap was dropped (and dropped again at each look).
    @Test func theLargestGreetingIsQueuedWholeBeforeTheWriterRuns() async throws {
        var pair: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, Platform.Sockets.stream, 0, &pair) == 0)
        defer { pair.forEach { Sys.close($0) } }
        let flags = fcntl(pair[0], F_GETFL)
        try #require(flags >= 0 && fcntl(pair[0], F_SETFL, flags | O_NONBLOCK) == 0)
        let connection = NodeEndpoint.ControlConnection(fd: pair[0])
        let peers = (0..<NodeEndpoint.mostLinks).map { "nPeer\($0)" + String(repeating: "C", count: 34) }
        let name = (0..<3).map { _ in String(repeating: "a", count: 63) }.joined(separator: ".") + ".tail1234.ts.net"
        var report = EndpointControl.ReadersReport(reads: .on, generation: 1)
        report.reading = (0..<26).map { .init(id: "nReader\($0)" + String(repeating: "C", count: 30), name: name) }
        var closed = 0
        while true {
            report.closed.append("nClosed\(closed)" + String(repeating: "C", count: 30))
            closed += 1
            guard EndpointControl.FromEndpoint.readersState(report).line.count <= EndpointControl.ReadersReport.mostBytes else {
                report.closed.removeLast()
                break
            }
        }
        var greeting: [EndpointControl.FromEndpoint] = [.hello(version: NodeLinks.controlVersion)]
        greeting += peers.map { .peerState(.init(generation: 1, peer: $0, name: name, reachable: true, since: 1_700_000_000, refused: false, pinned: peers)) }
        greeting += peers.map { .peerSummary(peer: $0, Data(repeating: UInt8(ascii: " "), count: NodeSummary.mostBytes)) }
        greeting.append(.readersState(report))
        let bytes = greeting.reduce(0) { $0 + $1.line.count + 1 }
        #expect(bytes > 4 * EndpointControl.mostBytes, "the largest greeting: \(bytes) bytes")
        greeting.forEach { connection.send($0) }
        #expect(!Self.hungUp(pair[1]), "a greeting of \(bytes) bytes closed the connection")
        // Its writer then writes every line of it, in order.
        let writer = Thread { connection.write() }
        writer.start()
        let reader = pair[1], count = greeting.count
        let read = await offPool { () -> [Data] in
            let lines = EndpointControl.Lines(fd: reader)
            var read: [Data] = []
            var patience = Patience()
            while read.count < count, let line = lines.next(stopped: { !patience.lasts() }) { read.append(line) }
            return read
        }
        #expect(read == greeting.map(\.line))
        connection.close()
    }

    @Test func theMessagesAreOneSpellingEach() {
        let summary = TwoNodeWorld.summary(["t"]).encoded
        let node: [EndpointControl.FromNode] = [.hello(version: 1), .ownSummary(summary), .readsClose(device: "nAbC1"), .readsClose(device: nil), .reload]
        for message in node { #expect(EndpointControl.FromNode(line: message.line) == message) }
        let state = EndpointControl.PeerState(generation: 7, peer: "nMac2222CNTRL", name: "mac.tail1234.ts.net", reachable: true, since: 1_700_000_000, refused: false)
        let endpoint: [EndpointControl.FromEndpoint] = [.hello(version: 2), .mismatch(version: 2), .peerSummary(peer: "nMac2222CNTRL", summary), .peerState(state),
                                                        .peerState(.init(generation: 0, peer: "", name: "", reachable: false, since: 0, refused: false))]
        for message in endpoint { #expect(EndpointControl.FromEndpoint(line: message.line) == message) }
        // `readers.state` (version 2): the one spelling each, and nothing that isn't an id, a name or an account name.
        let reports: [EndpointControl.ReadersReport] = [
            .init(reads: .on, generation: 3, reading: [.init(id: "nPhone33CNTRL", name: "phone.tail1234.ts.net"), .init(id: "nMac2222CNTRL")],
                  closed: ["nOther44CNTRL"]),
            .init(reads: .operatorSet, operatorName: "user", generation: 2), .init(reads: .operatorSet, generation: 2),
            .init(reads: .notSetUp, generation: 0), .init(reads: .off, generation: 9, closed: ["nPhone33CNTRL"]),
        ]
        for report in reports { #expect(EndpointControl.FromEndpoint(line: EndpointControl.FromEndpoint.readersState(report).line) == .readersState(report)) }
        #expect(String(decoding: EndpointControl.FromEndpoint.readersState(reports[1]).line, as: UTF8.self)
            == #"{"kind":"readers.state","reads":"operator","operator":"user","generation":2,"reading":[],"closed":[]}"#)
        for bad in [#"{"kind":"readers.state","reads":"maybe","generation":1,"reading":[],"closed":[]}"#,
                    #"{"kind":"readers.state","reads":"on","generation":1,"reading":[{"id":"a\"b"}],"closed":[]}"#,
                    #"{"kind":"readers.state","reads":"on","operator":"user","generation":1,"reading":[],"closed":[]}"#,
                    #"{"kind":"readers.state","generation":1,"reads":"on","reading":[],"closed":[]}"#,
                    #"{"kind":"readers.state","reads":"on","generation":1,"reading":[],"closed":[{"id":"x"}]}"#] {
            #expect(EndpointControl.FromEndpoint(line: Data(bad.utf8)) == nil, "\(bad)")
        }
        // A name or an operator that isn't one is never written.
        let odd = EndpointControl.ReadersReport(reads: .operatorSet, operatorName: "a\"b", generation: 1, reading: [.init(id: "nPhone33CNTRL", name: "x\"y")])
        #expect(String(decoding: EndpointControl.FromEndpoint.readersState(odd).line, as: UTF8.self)
            == #"{"kind":"readers.state","reads":"operator","generation":1,"reading":[{"id":"nPhone33CNTRL"}],"closed":[]}"#)
        #expect(EndpointControl.FromNode(line: Data(repeating: UInt8(ascii: "a"), count: EndpointControl.mostBytes + 1)) == nil)
        #expect(EndpointControl.FromNode(line: Data(#"{"version":1,"kind":"hello"}"#.utf8)) == nil, "another spelling")
    }
}
