import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// The user's other devices for the Network page's links (`Tailnet.networkPeers` over slice 2's `Tailnet.peers`,
/// `network.peers`; the seamless design's part 3, links only: review I2): only this login's own untagged devices on this
/// tailnet, never a tagged, shared-in, expired, other-login or other-tailnet one; this device as `this`; an unreadable or
/// untrusted status, or MagicDNS off, `known: false` with no list.
@Suite(.timeLimit(.minutes(1)))
struct NetworkPeersTests {
    private let scratch = Scratch()

    /// A `tailscale status --json` as Tailscale writes it: this device (user 42, `devbox`) and its peers by key.
    static func status(self own: String = #"{"ID":"nSELF","DNSName":"devbox.tail1234.ts.net.","OS":"linux","UserID":42,"Online":true}"#,
                       peers: [String], backend: String = "Running", magicDNS: Bool = true) -> String {
        let peerList = peers.enumerated().map { #""nodekey:\#($0.offset)":\#($0.element)"# }.joined(separator: ",")
        return #"{"BackendState":"\#(backend)","CurrentTailnet":{"Name":"owner@example.test","MagicDNSSuffix":"tail1234.ts.net","MagicDNSEnabled":\#(magicDNS)},"Self":\#(own),"Peer":{\#(peerList)},"User":{"42":{"LoginName":"owner@example.test"},"7":{"LoginName":"other@example.test"}}}"#
    }

    static func peer(_ name: String, id: String? = nil, os: String = "linux", user: Int = 42, online: Bool? = true, extra: String = "") -> String {
        let online = online.map { #","Online":\#($0)"# } ?? ""
        return #"{"ID":"\#(id ?? "n" + name)","DNSName":"\#(name).tail1234.ts.net.","OS":"\#(os)","UserID":\#(user)\#(online)\#(extra)}"#
    }

    static func parse(_ json: String) -> WireKinds.NetworkPeers.Result {
        Tailnet.networkPeers(status: NodeWire.decode(NodeWire.Value.self, Data(json.utf8)))
    }

    @Test func onlyOwnUntaggedUnexpiredPeers() throws {
        let result = Self.parse(Self.status(peers: [
            Self.peer("linuxhost"),
            Self.peer("studio", os: "macOS", online: false),
            Self.peer("phone", os: "iOS", online: nil),
            Self.peer("tagged", extra: #","Tags":["tag:server"]"#),
            Self.peer("sharedin", extra: #","ShareeNode":true"#),
            Self.peer("otherlogin", user: 7),
            Self.peer("expired", extra: #","Expired":true"#),
            #"{"ID":"nX","DNSName":"elsewhere.othernet.ts.net.","OS":"linux","UserID":42,"Online":true}"#,
            #"{"ID":"nY","DNSName":"Bad_Name.tail1234.ts.net.","OS":"linux","UserID":42}"#,
            #"{"ID":"nZ","DNSName":"","OS":"linux","UserID":42}"#,
            #"{"ID":"nSELF","DNSName":"devbox-alias.tail1234.ts.net.","OS":"linux","UserID":42}"#,
            #"{"ID":"nNoUser","DNSName":"nouser.tail1234.ts.net.","OS":"linux"}"#,
        ]))
        #expect(result.known)
        #expect(result.this == .init(name: "devbox.tail1234.ts.net", system: "linux", online: true))
        #expect(result.peers == [
            .init(name: "linuxhost.tail1234.ts.net", system: "linux", online: true),
            // Slice 2 reads a missing `Online` as offline.
            .init(name: "phone.tail1234.ts.net", system: "ios", online: false),
            .init(name: "studio.tail1234.ts.net", system: "macos", online: false),
        ], "\(result.peers ?? [])")
    }

    /// An empty tags list, or a null one, is untagged (as `Tailnet.login` takes it); a system it can't show is null.
    @Test func emptyTagsAreUntaggedAndAnUnknownSystemIsNull() {
        let result = Self.parse(Self.status(peers: [
            Self.peer("one", extra: #","Tags":[]"#), Self.peer("two", os: "plan 9", extra: #","Tags":null"#),
        ]))
        #expect(result.peers?.map(\.name) == ["one.tail1234.ts.net", "two.tail1234.ts.net"])
        #expect(result.peers?.last?.system == nil)
    }

    /// The two checks slice 2's read doesn't make, kept for the page: MagicDNS off is not known, and a peer of this
    /// login whose name is on another tailnet's suffix isn't listed.
    @Test func magicDNSOffIsNotKnownAndAnotherTailnetsPeerIsLeftOut() {
        #expect(Self.parse(Self.status(peers: [Self.peer("linuxhost")], magicDNS: false)) == .notKnown)
        let result = Self.parse(Self.status(peers: [
            Self.peer("linuxhost"),
            #"{"ID":"nOther","DNSName":"laptop.tail9999.ts.net.","OS":"linux","UserID":42,"Online":true}"#,
        ]))
        #expect(result.known && result.peers?.map(\.name) == ["linuxhost.tail1234.ts.net"], "\(result)")
    }

    /// Fail closed: no list at all when Tailscale isn't running, MagicDNS is off, this device is tagged or has no user
    /// id or no MagicDNS name, or the answer can't be read.
    @Test func anUnreadableOrUntrustedStatusIsNotKnown() {
        let peers = [Self.peer("linuxhost")]
        let cases: [(String, String?)] = [
            ("stopped", Self.status(peers: peers, backend: "Stopped")),
            ("no MagicDNS", Self.status(peers: peers, magicDNS: false)),
            ("tagged self", Self.status(self: #"{"DNSName":"devbox.tail1234.ts.net.","UserID":42,"Tags":["tag:ci"]}"#, peers: peers)),
            ("no user", Self.status(self: #"{"DNSName":"devbox.tail1234.ts.net."}"#, peers: peers)),
            ("no name", Self.status(self: #"{"DNSName":"devbox.example.com.","UserID":42}"#, peers: peers)),
            ("not JSON", "BackendState: Running"),
            ("nothing", nil),
        ]
        for (label, json) in cases {
            let result = json.map(Self.parse) ?? Tailnet.networkPeers(status: nil)
            #expect(result == .notKnown, "\(label): \(result)")
        }
        let encoded = String(decoding: (try? JSONEncoder().encode(WireKinds.NetworkPeers.Result.notKnown)) ?? Data(), as: UTF8.self)
        #expect(encoded == #"{"known":false}"#, "no list is sent: \(encoded)")
    }

    /// Through a scratch root-only-looking `tailscale` (the trusted path's run, its environment and deadline): its
    /// status read; a failing run is not known.
    @Test func theProgramsStatusIsReadAndAFailingRunIsNotKnown() throws {
        let folder = try scratch.shortFolder("peers")
        let file = folder.appendingPathComponent("tailscale")
        try writeClosedOnExec(#"""
        #!/bin/sh
        cd "${0%/*}" || exit 1
        [ "$1 $2" = 'status --json' ] || exit 2
        [ -e fail ] && exit 1
        exec /bin/cat status.json
        """#, to: file, mode: 0o700)
        try Self.status(peers: [Self.peer("linuxhost")]).write(to: folder.appendingPathComponent("status.json"), atomically: true, encoding: .utf8)
        let program = try #require(Platform.Tools.find("tailscale", path: folder.path))
        #expect(Tailnet.networkPeers(program: program, timeout: Tailnet.patience).peers?.map(\.name) == ["linuxhost.tail1234.ts.net"])
        FileManager.default.createFile(atPath: folder.appendingPathComponent("fail").path, contents: Data())
        #expect(Tailnet.networkPeers(program: program, timeout: Tailnet.patience) == .notKnown)
    }

    /// The page links the user's devices and connects to none of them: the CSP's `connect-src` is still its own node's
    /// socket alone, on loopback and on the tailnet name (review I2: no new connect-src, no wildcard).
    @Test func theCSPIsUnchangedNoNewConnectSrc() {
        for (host, port) in [("127.0.0.1", UInt16(8765)), ("devbox.tail1234.ts.net", UInt16(47830))] {
            let policy = WebSecurityHeaders.policy(port: port, host: host)
            #expect(policy == "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' blob:; font-src 'self'; "
                        + "connect-src 'self' ws://\(host):\(port); manifest-src 'self'; worker-src 'self'; base-uri 'none'; "
                        + "form-action 'none'; frame-ancestors 'none'; require-trusted-types-for 'script'; trusted-types 'none'", "\(policy)")
        }
    }

    /// `network.peers` is a read of the user's own: the terminal or a page whose token reads; never a session's process,
    /// never a page without the read right; it changes nothing and isn't a terminal's alone.
    @Test func theKindIsTheUsersOwnRead() {
        #expect(NodeWire.kinds["network.peers"] == .webRead && !NodeWire.changesState("network.peers"))
        #expect(WebAccess.refusal(for: NodeWire.Request(id: "1", kind: "network.peers"), rights: [.read]) == nil)
        #expect(WebAccess.refusal(for: NodeWire.Request(id: "2", kind: "network.peers"), rights: [])?.error?.code == NodeWire.Code.voice.rawValue)
        #expect(WebAccess.kinds(for: [.read]).contains("network.peers"))
    }
}

/// `network.peers` through the node's requests: a page's read gets the reader's answer; a session's process is refused;
/// asks while a read runs share it.
@Suite(NodeTraits.linuxOnly, .timeLimit(.minutes(5)))
struct NetworkPeersRequestTests {
    private let scratch = Scratch()

    private static let answer = WireKinds.NetworkPeers.Result(known: true, this: .init(name: "devbox.tail1234.ts.net", system: "linux", online: true),
                                                             peers: [.init(name: "linuxhost.tail1234.ts.net", system: "linux", online: true)])

    private func pageRead(_ world: CardWorld, id: String) async -> NodeWire.Reply {
        await withCheckedContinuation { done in
            world.requests.queue.async {
                world.requests.webRead(NodeWire.Request(id: id, kind: "network.peers")) { done.resume(returning: $0) }
            }
        }
    }

    @Test func aPageReadsTheAnswerAndASessionIsRefused() async throws {
        let world = try await CardWorld.make(scratch)
        defer { world.stop() }
        world.requests.queue.sync { world.requests.peersReader = { Self.answer } }
        let read = await pageRead(world, id: "p1")
        #expect(read.re == "p1" && read.result?["known"]?.bool == true, "\(read)")
        #expect(read.result?["peers"]?.array?.first?["name"]?.string == "linuxhost.tail1234.ts.net", "\(read)")
        #expect(read.result?["this"]?["name"]?.string == "devbox.tail1234.ts.net", "\(read)")
        let user = try #require(await world.ask("network.peers", action: nil))
        #expect(user.result?["known"]?.bool == true, "the user's terminal: \(user)")
        var session = CardWorld.user
        session.sessionMarker = true
        let refused = try #require(await world.ask("network.peers", action: nil, from: session))
        #expect(refused.error?.code == NodeWire.Code.voice.rawValue, "\(refused)")
    }

    @Test func asksWhileAReadRunsShareIt() async throws {
        let world = try await CardWorld.make(scratch)
        defer { world.stop() }
        let entered = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        let reads = Counter()
        world.requests.queue.sync {
            world.requests.peersReader = {
                reads.add()
                entered.signal()
                gate.wait()
                return Self.answer
            }
        }
        async let first = pageRead(world, id: "a")
        // The read started (a page's ask reached the reader); bounded, so a route that never reaches it fails, not hangs.
        try #require(await offPool { patiently(entered, 60) } == .success)
        async let second = pageRead(world, id: "b")
        #expect(await eventually { world.requests.queue.sync { world.requests.peersWaiting?.count == 2 } })
        gate.signal()
        let (one, two) = await (first, second)
        #expect(one.re == "a" && two.re == "b")
        #expect(one.result == two.result && one.result?["known"]?.bool == true, "\(one) \(two)")
        #expect(reads.value == 1)
        #expect(world.requests.queue.sync { world.requests.peersWaiting } == nil)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}
