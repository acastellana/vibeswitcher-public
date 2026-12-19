import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// This node › Reading from your devices (the seamless design's slice 6; contract D of the seamless report): the two
/// kinds behind the loopback page's panel. `readers.state` reads whether the user's other devices read this node, why
/// not when they don't, who reads and who is closed, with the one line to run where reopening is root's;
/// `readers.close` stops one device reading or turns reads off, at once. Both go through the `ReadersSource` seam (the
/// endpoint's, a fake here); neither is on a serve reader's allowlist, and the state is read by the node's own page
/// alone.
struct ReadersRequestTests {
    static let mac = ReadersState.Device(id: "nMacCNTRL11", name: "studio-mac.tail1234.ts.net", system: "macos")
    static let phone = ReadersState.Device(id: "nPhoneCNTRL2", name: "phone.tail1234.ts.net", system: "ios")

    private func send(_ screen: WebRequestScreen, _ transport: GateRecordingTransport, _ kind: String, args: String = "{}") {
        screen.text(Data(#"{"v":1,"id":"r","kind":"\#(kind)","args":\#(args)}"#.utf8), on: transport)
    }

    /// A screen with one connection open under `admission`.
    private func screen(_ admission: WebAdmission, loopback: Bool) -> (WebRequestScreen, GateRecordingTransport, GateRecordingHandler) {
        let handler = GateRecordingHandler()
        let screen = WebRequestScreen(handler, admissionOf: { _ in admission })
        screen.loopback = loopback
        let transport = GateRecordingTransport()
        screen.opened(transport, rights: admission.rights)
        return (screen, transport, handler)
    }

    // MARK: Who may ask

    /// Both kinds are refused before dispatch for a serve reader: neither is on its allowlist, its hello lists neither,
    /// and nothing reaches the hub.
    @Test func aReaderCantAskOrClose() {
        #expect(Principal.readerKinds.isDisjoint(with: ["readers.state", "readers.close"]))
        #expect(!Principal.serveReader.kinds.contains { $0.hasPrefix("readers.") })
        var admission = WebAdmission(rights: ServeGate.rights, auth: .object([:]), token: "reader")
        admission.reader = true
        let (screen, transport, handler) = screen(admission, loopback: false)
        send(screen, transport, "readers.state")
        send(screen, transport, "readers.close", args: #"{"all":true}"#)
        send(screen, transport, "readers.close", args: #"{"device":"\#(Self.mac.id)"}"#)
        #expect(handler.handed.isEmpty, "\(handler.handed)")
        #expect(transport.messages.count == 3 && transport.messages.allSatisfy { $0.contains(#""code":"voice""#) }, "\(transport.messages)")
        for kind in ["readers.state", "readers.close"] {
            #expect(Principal.serveReader.route(kind) == .refused(.voice, "\(kind) isn't one of the reads a device over Tailscale may ask: it reads only"))
        }
    }

    /// `readers.state` is the node's own page's read (and the user's terminal's): a page that reads on another screen
    /// (the tailnet's) is refused before dispatch, and a page without the read right too.
    @Test func onlyTheNodesOwnPageReadsTheState() {
        #expect(NodeWire.kinds["readers.state"] == .webRead && !NodeWire.changesState("readers.state"))
        #expect(Principal.loopbackKinds == ["readers.state"])
        let admission = WebAdmission(rights: [.read, .draft], auth: .object([:]), token: "page")
        let (own, ownTransport, ownHandler) = screen(admission, loopback: true)
        send(own, ownTransport, "readers.state")
        #expect(ownHandler.handed.count == 1 && ownTransport.messages.isEmpty, "the node's own page's read goes on")
        let (other, otherTransport, otherHandler) = screen(admission, loopback: false)
        send(other, otherTransport, "readers.state")
        #expect(otherHandler.handed.isEmpty, "\(otherHandler.handed)")
        #expect(otherTransport.messages.count == 1 && otherTransport.messages[0].contains(#""code":"voice""#), "\(otherTransport.messages)")
        // Every other read of that page still goes on.
        send(other, otherTransport, "network.peers")
        #expect(otherHandler.handed.count == 1)
        #expect(WebAccess.refusal(for: NodeWire.Request(id: "1", kind: "readers.state"), rights: [])?.error?.code == NodeWire.Code.voice.rawValue)
    }

    /// `readers.close` is a change in the user's voice: recorded, an acting page's (the loopback page's alone), never a
    /// page's that only reads or drafts.
    @Test func closingIsTheUsersVoice() {
        #expect(NodeWire.kinds["readers.close"] == .user && NodeWire.changesState("readers.close"))
        #expect(Requests.recorded.contains("readers.close") && !Requests.carded.contains("readers.close"))
        #expect(Principal.page([.read, .draft], terminals: false).route("readers.close")
                    == .refused(.voice, "readers.close is the user's voice: a web page is never that; run it with `vibeswitcher` in a terminal"))
        #expect(Principal.page([.read, .draft, .act], terminals: false).route("readers.close") == .pageVoice)
        #expect(RequestArguments.taken["readers.close"] == ["device", "all"])
        // A screen that isn't the loopback's has no acting handler: an acting right there acts on nothing.
        let (screen, transport, handler) = screen(WebAdmission(rights: [.read, .draft, .act], auth: .object([:]), token: "page", act: "secret"), loopback: false)
        send(screen, transport, "readers.close", args: #"{"all":true}"#)
        #expect(handler.handed.isEmpty && transport.messages.count == 1 && transport.messages[0].contains(#""code":"acts-ended""#), "\(transport.messages)")
    }

    // MARK: The state

    @Test func theStateNamesTheOperator() {
        let fake = FakeReaders(ReadersState(reads: .operatorSet("someone"), generation: 4))
        let result = Readers.state(gate: .on, source: fake)
        #expect(result.state == "operator" && result.`operator` == "someone", "\(result)")
        #expect(result.line == "sudo /usr/bin/tailscale set --operator=", "the one line that clears it: \(result)")
        #expect(result.readers == nil && result.closed == nil)
        // A name is shown as text the node made inert: nothing of a terminal's or a page's markup survives it.
        fake.answer = ReadersState(reads: .operatorSet("al\u{1B}[31mbert\nroot"))
        let odd = Readers.state(gate: .on, source: fake)
        #expect(odd.`operator`?.unicodeScalars.contains { $0.value < 0x20 } == false, "\(odd)")
    }

    /// Each state the endpoint can be in, as the page is told it; the line is the helper's own for a reopening, the
    /// endpoint's (the setup line, the update line) otherwise, and none where there is nothing to run.
    @Test func eachStateIsToldWithItsLine() {
        let fake = FakeReaders()
        func told(_ reads: ReadersState.Reads, line: String? = nil, generation: UInt64? = 7) -> WireKinds.ReadersState.Result {
            fake.answer = ReadersState(reads: reads, generation: generation, line: line)
            return Readers.state(gate: .on, source: fake)
        }
        #expect(told(.on).state == "on" && told(.on).line == nil)
        #expect(told(.notSetUp, line: "sudo -k sh -c 'setup'").line == "sudo -k sh -c 'setup'" && told(.notSetUp).state == "not-set-up")
        #expect(told(.off).state == "off")
        #expect(told(.off).line == "sudo -k /usr/local/libexec/vibeswitcher-trust --reads on --from 7", "Read again shows the helper's line")
        #expect(told(.off, generation: nil).line == nil, "no generation read: no line that would be refused")
        #expect(told(.notExact).state == "not-exact" && told(.custody).state == "custody")
        #expect(told(.retired, line: "sudo -k sh -c 'setup --port 47833'").state == "retired")
        #expect(told(.retired, line: "sudo -k sh -c 'setup --port 47833'").line == "sudo -k sh -c 'setup --port 47833'")
        #expect(told(.needsUpdate, line: "sudo -k /usr/local/libexec/vibeswitcher-endpoint-update abc123").state == "needs-update")
        // A line that isn't one printable line is never shown to be pasted.
        #expect(told(.notSetUp, line: "sudo true\nrm -rf ~").line == nil)
        #expect(told(.notSetUp, line: String(repeating: "x", count: 5000)).line == nil)
    }

    /// The devices reading and the devices closed, each closed one with its own Unblock line; an entry whose id isn't a
    /// stable id is left out (no line is ever made from it).
    @Test func theDevicesReadingAndClosedAreListed() {
        let fake = FakeReaders(ReadersState(reads: .on, generation: 12, reading: [Self.mac, .init(id: "bad id; rm", name: "x.tail1234.ts.net", system: nil)],
                                            closed: [Self.phone, .init(id: "$(reboot)", name: nil, system: nil)]))
        let result = Readers.state(gate: .on, source: fake)
        #expect(result.state == "on")
        #expect(result.readers == [.init(id: Self.mac.id, name: Self.mac.name, system: "macos", line: nil)], "\(String(describing: result.readers))")
        #expect(result.closed == [.init(id: Self.phone.id, name: Self.phone.name, system: "ios",
                                        line: "sudo -k /usr/local/libexec/vibeswitcher-trust --unblock nPhoneCNTRL2 --from 12")], "\(String(describing: result.closed))")
        // A name that isn't a MagicDNS name is left out, the device still listed by its id.
        fake.answer = ReadersState(reads: .on, generation: nil, reading: [.init(id: Self.mac.id, name: "<b>mac</b>", system: "mac os")], closed: [Self.phone])
        let odd = Readers.state(gate: .on, source: fake)
        #expect(odd.readers == [.init(id: Self.mac.id, name: nil, system: nil, line: nil)])
        #expect(odd.closed?.first?.line == nil, "no generation: no Unblock line")
    }

    @Test func onAMacItSaysNotAvailable() {
        let fake = FakeReaders(ReadersState(reads: .on, reading: [Self.mac]))
        let result = Readers.state(gate: .mac, source: fake)
        #expect(result == .init(state: "mac"), "\(result)")
        #expect(fake.stateReads == 0, "nothing is asked of an endpoint a Mac node doesn't have")
        let closed = Readers.close(.init(device: nil, all: true), gate: .mac, source: fake)
        #expect(closed == .failure(.init(.unsupported, Readers.macWords)) && fake.closings.isEmpty)
        #expect(Readers.macWords == "Reading from your other devices isn't available on a Mac node yet.")
        #expect(Readers.gate(usersNode: true, linux: false) == .mac && Readers.gate(usersNode: false, linux: false) == .mac)
    }

    /// With the kill switch off (`SeamlessReads.usersNode`, until T1 is joined) the panel says "not set up" and both
    /// kinds answer as on a node without the feature: the endpoint isn't asked, whatever it would say.
    @Test func withTheSwitchOffItIsNotSetUp() {
        #expect(Readers.gate(usersNode: false, linux: true) == .off && Readers.gate(usersNode: true, linux: true) == .on)
        // The switch as this build has it: off on every system until slice 7.
        #expect(!SeamlessReads.usersNode && Readers.gate() != .on)
        let fake = FakeReaders(ReadersState(reads: .on, generation: 3, reading: [Self.mac], closed: [Self.phone], line: "sudo true"))
        let off = Readers.state(gate: .off, source: fake)
        let none = Readers.state(gate: .on, source: nil)
        #expect(off == .init(state: "not-set-up") && off == none, "\(off) \(none)")
        #expect(fake.stateReads == 0)
        let closedOff = Readers.close(.init(device: nil, all: true), gate: .off, source: fake)
        let closedNone = Readers.close(.init(device: nil, all: true), gate: .on, source: nil)
        #expect(closedOff == .failure(.init(.off, Readers.offWords)) && closedOff == closedNone)
        #expect(fake.closings.isEmpty)
    }

    // MARK: Closing

    @Test func closeOneDeviceAsksTheEndpointForThatDevice() {
        let fake = FakeReaders(ReadersState(reads: .on, generation: 5, reading: [Self.mac, Self.phone]))
        let closed = Readers.close(.init(device: Self.phone.id, all: nil), gate: .on, source: fake)
        #expect(closed == .success(.init(closed: "device", device: Self.phone.id)), "\(closed)")
        #expect(fake.closings == [Self.phone.id], "that device, and only it")
        let after = Readers.state(gate: .on, source: fake)
        #expect(after.readers?.map(\.id) == [Self.mac.id] && after.closed?.map(\.id) == [Self.phone.id], "\(after)")
        #expect(after.closed?.first?.line == "sudo -k /usr/local/libexec/vibeswitcher-trust --unblock nPhoneCNTRL2 --from 5")
    }

    @Test func turnOffAsksForAll() {
        let fake = FakeReaders(ReadersState(reads: .on, generation: 5, reading: [Self.mac, Self.phone]))
        let closed = Readers.close(.init(device: nil, all: true), gate: .on, source: fake)
        #expect(closed == .success(.init(closed: "all", device: nil)), "\(closed)")
        #expect(fake.closings.count == 1 && fake.closings[0] == nil, "all of them: no device named")
        let after = Readers.state(gate: .on, source: fake)
        #expect(after.state == "off" && after.readers == nil, "\(after)")
        #expect(after.line == "sudo -k /usr/local/libexec/vibeswitcher-trust --reads on --from 5")
    }

    /// What isn't exactly one device's stable id or `all: true` asks the endpoint nothing; the endpoint's own refusal is
    /// the reply's.
    @Test func aClosingThatNamesNothingExactIsRefused() {
        let fake = FakeReaders()
        for args in [WireKinds.ReadersClose.Args(device: nil, all: nil), .init(device: nil, all: false), .init(device: Self.mac.id, all: true),
                     .init(device: "", all: nil), .init(device: "a b", all: nil), .init(device: "x\"},{\"kind\":\"reload", all: nil),
                     .init(device: String(repeating: "a", count: 41), all: nil)] {
            guard case .failure(let failure) = Readers.close(args, gate: .on, source: fake) else { Issue.record("\(args) was taken"); continue }
            #expect(failure.code == NodeWire.Code.badArgs.rawValue, "\(args): \(failure)")
        }
        #expect(fake.closings.isEmpty, "\(fake.closings)")
        fake.refuses = ReadersRefusal("the endpoint isn't running")
        #expect(Readers.close(.init(device: nil, all: true), gate: .on, source: fake) == .failure(.init(.refused, "the endpoint isn't running")))
    }

    /// The reply fixtures the wire's types are held to (Tests/Fixtures/wire-kinds) are what the node writes for these
    /// states, byte for byte.
    @Test func theFixturesAreWhatTheNodeWrites() throws {
        let folder = ServerLintTests.repo.appendingPathComponent("Tests/Fixtures/wire-kinds")
        let on = FakeReaders(ReadersState(reads: .on, generation: 7, reading: [Self.mac], closed: [Self.phone]))
        let wrote = NodeWire.line(NodeWire.Reply(re: "r1", typed: Readers.state(gate: .on, source: on)))
        #expect(String(decoding: wrote, as: UTF8.self) == (try String(contentsOf: folder.appendingPathComponent("readers.state.json"), encoding: .utf8)) + "\n")
        let named = NodeWire.line(NodeWire.Reply(re: "r2", typed: Readers.state(gate: .on, source: FakeReaders(ReadersState(reads: .operatorSet("someone"))))))
        #expect(String(decoding: named, as: UTF8.self) == (try String(contentsOf: folder.appendingPathComponent("readers.state-operator.json"), encoding: .utf8)) + "\n")
        for (file, id, args) in [("readers.close-1", "c1", WireKinds.ReadersClose.Args(device: Self.phone.id, all: nil)), ("readers.close-2", "c2", .init(device: nil, all: true))] {
            let closed = try #require(Readers.close(args, gate: .on, source: FakeReaders()).taken)
            let line = NodeWire.line(NodeWire.Reply(re: id, typed: closed))
            #expect(String(decoding: line, as: UTF8.self) == (try String(contentsOf: folder.appendingPathComponent("changes/\(file).json"), encoding: .utf8)) + "\n", "\(file)")
        }
    }

    // MARK: The endpoint's adapter (`EndpointReaders`)

    /// The endpoint's `readers.state` as the page's shape, each difference T3a's report names: its `reads` is the page's
    /// `state` (the page's `needs-update` and `mac` are the node's), `reading` the page's `readers`, devices with an id
    /// and a name only (no system; a closed device its id only), no line from the endpoint (the node adds them),
    /// `generation` 0 the node's nil, and `closed` always written.
    @Test func theEndpointsReportIsMappedToThePagesShape() {
        let report = EndpointControl.ReadersReport(reads: .on, generation: 7, reading: [.init(id: Self.mac.id, name: Self.mac.name), .init(id: "nPadCNTRL33")],
                                                   closed: [Self.phone.id])
        #expect(EndpointReaders.state(from: report) == ReadersState(reads: .on, generation: 7,
                                                                     reading: [.init(id: Self.mac.id, name: Self.mac.name, system: nil), .init(id: "nPadCNTRL33", name: nil, system: nil)],
                                                                     closed: [.init(id: Self.phone.id, name: nil, system: nil)], line: nil))
        // Every word of the endpoint's is the page's state of the same spelling; needs-update and mac are the node's alone.
        #expect(Set(EndpointControl.ReadersReport.Reads.allCases.map(\.rawValue)) == Set(WireKinds.ReadersState.states).subtracting(["needs-update", "mac"]))
        for reads in EndpointControl.ReadersReport.Reads.allCases {
            let page = Readers.state(gate: .on, source: FakeReaders(EndpointReaders.state(from: .init(reads: reads, generation: 7))))
            #expect(page.state == reads.rawValue, "\(reads)")
        }
        let page = Readers.state(gate: .on, source: FakeReaders(EndpointReaders.state(from: report)))
        #expect(page.readers == [.init(id: Self.mac.id, name: Self.mac.name, system: nil, line: nil), .init(id: "nPadCNTRL33", name: nil, system: nil, line: nil)])
        // The node adds the lines, from the generation: Unblock for a closed device, Read again when off.
        #expect(page.closed == [.init(id: Self.phone.id, name: nil, system: nil, line: Readers.unblock(Self.phone.id, from: 7))])
        let off = Readers.state(gate: .on, source: FakeReaders(EndpointReaders.state(from: .init(reads: .off, generation: 7))))
        #expect(off == .init(state: "off", line: Readers.readAgain(from: 7)))
        // Generation 0, no trust file read: the node's nil, and no helper line at all.
        let none = EndpointReaders.state(from: .init(reads: .off, generation: 0, closed: [Self.phone.id]))
        #expect(none.generation == nil)
        #expect(Readers.state(gate: .on, source: FakeReaders(none)) == .init(state: "off", closed: [.init(id: Self.phone.id, name: nil, system: nil, line: nil)]))
        // `closed: []` is always written by the endpoint: none closed, and the page is told none.
        #expect(String(decoding: EndpointControl.FromEndpoint.readersState(.init(reads: .on, generation: 1)).line, as: UTF8.self).hasSuffix(#""closed":[]}"#))
        #expect(Readers.state(gate: .on, source: FakeReaders(EndpointReaders.state(from: .init(reads: .on, generation: 1)))) == .init(state: "on", readers: []))
    }

    /// An operator set with no name the endpoint could give is a state the page shows without a name.
    @Test func anOperatorWithNoNameIsShownWithoutOne() {
        let unnamed = Readers.state(gate: .on, source: FakeReaders(EndpointReaders.state(from: .init(reads: .operatorSet, generation: 2))))
        #expect(unnamed == .init(state: "operator", line: Readers.clearOperator), "\(unnamed)")
        let named = Readers.state(gate: .on, source: FakeReaders(EndpointReaders.state(from: .init(reads: .operatorSet, operatorName: "someone", generation: 2))))
        #expect(named == .init(state: "operator", operator: "someone", line: Readers.clearOperator))
    }

    /// Stop reading from this device asks the endpoint for that device, and Turn off for all; each confirmed by the
    /// report after it.
    @Test func closingOneAsksTheEndpointForThatDeviceAndOffForAll() async throws {
        let scratch = Scratch()
        let endpoint = try FakeEndpointControl(scratch, report: .init(reads: .on, generation: 3, reading: [.init(id: Self.mac.id, name: Self.mac.name), .init(id: Self.phone.id)]))
        defer { endpoint.stop() }
        let adapter = EndpointReaders(path: endpoint.path, patience: hangGuard)
        let one = await offPool { Readers.close(.init(device: Self.phone.id, all: nil), gate: .on, source: adapter) }
        #expect(one.taken == .init(closed: "device", device: Self.phone.id), "\(one)")
        #expect(endpoint.closings == [Self.phone.id])
        let all = await offPool { Readers.close(.init(device: nil, all: true), gate: .on, source: adapter) }
        #expect(all.taken == .init(closed: "all", device: nil), "\(all)")
        #expect(endpoint.closings == [Self.phone.id, nil])
        let page = await offPool { Readers.state(gate: .on, source: adapter) }
        #expect(page == .init(state: "off", line: Readers.readAgain(from: 3), closed: [.init(id: Self.phone.id, name: nil, system: nil, line: Readers.unblock(Self.phone.id, from: 3))]))
    }

    /// The same against the endpoint itself: a reader admitted, read as on; its closing ends it and goes to the hint;
    /// Turn off closes all.
    @Test func theAdapterReadsAndClosesTheEndpointItself() async throws {
        let world = try TwoNodeWorld()
        defer { world.stopAll() }
        try world.write(world.linuxTrust(generation: 2, peers: [world.macPin()], reads: true), .linux)
        let linuxhost = try world.linuxhost {
            $0.readerHoldSeconds = hangGuard
            $0.recheckSeconds = hangGuard
        }
        let phone = try #require(try await world.reader(from: world.phone, on: linuxhost), "admitted: \(linuxhost.outcomes)")
        defer { Sys.close(phone) }
        let adapter = EndpointReaders(path: linuxhost.control, patience: hangGuard)
        #expect(await eventuallyAsync { await offPool { adapter.state() } == ReadersState(reads: .on, generation: 2, reading: [.init(id: world.phone.id, name: world.phone.name, system: nil)]) })
        #expect(await offPool { adapter.close(device: world.phone.id) } == nil)
        #expect(linuxhost.endpoint.hint.closes(world.phone.id) && !linuxhost.endpoint.hint.allClosed)
        #expect(await offPool { TwoNodeWorld.closedUnread(phone) })
        #expect(await offPool { adapter.state() } == ReadersState(reads: .on, generation: 2, closed: [.init(id: world.phone.id, name: nil, system: nil)]))
        #expect(await offPool { adapter.close(device: nil) } == nil)
        #expect(linuxhost.endpoint.hint.allClosed)
        #expect(await offPool { adapter.state() }.reads == .off)
    }

    /// Fail closed: an endpoint that isn't there or doesn't answer reads as custody; an older control version, or a
    /// report with a field or a word the adapter doesn't know, as needs-update; never as on. A closing then is refused,
    /// and one the endpoint doesn't confirm too.
    @Test func anEndpointThatCantBeReadIsNeverOn() async throws {
        let scratch = Scratch()
        let nowhere = EndpointReaders(path: try scratch.shortFolder("none").appendingPathComponent("control.sock").path, patience: hangGuard)
        #expect(await offPool { nowhere.state() } == ReadersState(reads: .custody))
        #expect(await offPool { nowhere.close(device: nil) } == ReadersRefusal(EndpointReaders.notAnsweringWords))
        let endpoint = try FakeEndpointControl(scratch, report: .init(reads: .on, generation: 3, reading: [.init(id: Self.mac.id)]))
        defer { endpoint.stop() }
        endpoint.greeting = .silent
        #expect(await offPool { EndpointReaders(path: endpoint.path, patience: 0.5).state() } == ReadersState(reads: .custody))
        let adapter = EndpointReaders(path: endpoint.path, patience: hangGuard)
        endpoint.greeting = .mismatch
        #expect(await offPool { adapter.state() } == ReadersState(reads: .needsUpdate))
        #expect(await offPool { adapter.close(device: nil) }?.why.hasPrefix("the endpoint needs updating") == true)
        endpoint.greeting = .hello
        for line in [#"{"kind":"readers.state","reads":"on","generation":3,"reading":[],"closed":[],"since":1}"#,
                     #"{"kind":"readers.state","reads":"open","generation":3,"reading":[],"closed":[]}"#,
                     #"{"kind":"readers.state","reads":"on","generation":3,"reading":[{"id":"nMacCNTRL11","system":"macos"}],"closed":[]}"#] {
            endpoint.raw = line
            #expect(await offPool { adapter.state() } == ReadersState(reads: .needsUpdate), "\(line)")
            #expect(Readers.state(gate: .on, source: FakeReaders(ReadersState(reads: .needsUpdate))).state == "needs-update")
        }
        endpoint.raw = "not json"
        #expect(await offPool { adapter.state() } == ReadersState(reads: .custody))
        #expect(endpoint.closings.isEmpty, "nothing was asked of an endpoint that couldn't be read")
        endpoint.raw = nil
        endpoint.applies = false
        #expect(await offPool { EndpointReaders(path: endpoint.path, patience: 1).close(device: Self.mac.id) } == ReadersRefusal(EndpointReaders.unconfirmedWords))
        #expect(endpoint.closings == [Self.mac.id])
    }

    /// The Mac's dialog for a closing says what closes.
    @Test func theDialogSaysWhatCloses() {
        #expect(ApprovalVoice.action("readers.close") == "stop your other devices reading this node")
        #expect(Requests.approvalArguments["readers.close"] == ["device", "all"])
    }
}

/// The two kinds through a node's requests (a scratch host: Linux only): a page's read gets the state through the seam,
/// a session's process is refused, and a closing in the user's voice is recorded and reaches the endpoint.
@Suite(NodeTraits.linuxOnly, .timeLimit(.minutes(5)))
struct ReadersNodeTests {
    private let scratch = Scratch()

    @Test func theStateIsReadAndAClosingRecorded() async throws {
        let world = try await CardWorld.make(scratch)
        defer { world.stop() }
        let fake = FakeReaders(ReadersState(reads: .on, generation: 2, reading: [ReadersRequestTests.mac]))
        world.requests.queue.sync {
            world.requests.readers = fake
            world.requests.readersGate = .on
        }
        let read: NodeWire.Reply = await withCheckedContinuation { done in
            world.requests.queue.async { world.requests.webRead(NodeWire.Request(id: "p1", kind: "readers.state")) { done.resume(returning: $0) } }
        }
        #expect(read.re == "p1" && read.result?["state"]?.string == "on", "\(read)")
        #expect(read.result?["readers"]?.array?.first?["id"]?.string == ReadersRequestTests.mac.id, "\(read)")
        var session = CardWorld.user
        session.sessionMarker = true
        let refused = try #require(await world.ask("readers.state", action: nil, from: session))
        #expect(refused.error?.code == NodeWire.Code.voice.rawValue, "\(refused)")
        let action = UUID().uuidString.lowercased()
        let closed = try #require(await world.ask("readers.close", ["device": .string(ReadersRequestTests.mac.id)], action: action))
        #expect(closed.ok && closed.result?["closed"]?.string == "device", "\(closed)")
        #expect(fake.closings == [ReadersRequestTests.mac.id])
        #expect(await world.actions().filter { $0.action == action }.map(\.kind) == ["readers.close"])
        let stray = try #require(await world.ask("readers.close", ["all": .bool(true), "why": .string("x")]))
        #expect(stray.error?.code == NodeWire.Code.badArgs.rawValue && fake.closings.count == 1, "\(stray)")
    }
}
