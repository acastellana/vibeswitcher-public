import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// The production dial path (`MacDial`, `Platform.TLS`; the two-node design, "Darwin, through the production
/// dial path"), the Mac's and a Linux spoke's endpoint's, on both platforms: a local TLS server standing for linuxhost's Serve entry, its certificate from a scratch authority that
/// is the dial's only anchor (injected: no Keychain item is read or written), in front of a scratch endpoint. A
/// wrong-name certificate refuses, an untrusted one refuses, a redirect refuses, the good one connects; `whois` is
/// asked of the connected socket's own remote endpoint before any summary; the link returns after linuxhost restarts;
/// a peer with the wrong key is refused; a close from linuxhost is honoured. Nothing here dials a Tailscale address:
/// the `reach` seam turns each dial to the loopback server.
@Suite(.enabled(if: MacDialFixture.available, "needs /usr/bin/python3 and /usr/bin/openssl"))
final class MacDialTests: @unchecked Sendable {
    let world: TwoNodeWorld
    let fixture: MacDialFixture
    let current = TwoNodeWorld.Box<TwoNodeWorld.Linuxhost>()

    init() throws {
        world = try TwoNodeWorld()
        fixture = try MacDialFixture(name: world.linux.name)
    }

    deinit {
        fixture.stopAll()
        world.stopAll()
    }

    /// Linuxhost's node: its store and its control connection to the endpoint.
    final class Node: @unchecked Sendable {
        let store = PeerStore(mask: { Redaction.secrets(in: $0) })
        let control: EndpointControlClient

        init(_ linuxhost: TwoNodeWorld.Linuxhost) throws {
            control = EndpointControlClient(path: linuxhost.control, store: store)
            try #require(control.start())
        }

        func say(_ titles: [String]) { control.send(.ownSummary(TwoNodeWorld.summary(titles).encoded)) }
    }

    /// Both sides pinned, the endpoint up.
    private func pinned() throws -> TwoNodeWorld.Linuxhost {
        try world.write(world.linuxTrust(peers: [world.macPin()]), .linux)
        let linuxhost = try world.linuxhost()
        current.value = linuxhost
        try world.write(world.macTrust(peers: [world.linuxPin(fingerprint: linuxhost.endpoint.fingerprint)]), .mac)
        return linuxhost
    }

    /// Serve's part behind the TLS server: each connection goes on to the scratch endpoint with its row and its PROXY
    /// header, as tailscaled's does.
    private func serveShim() throws -> MacDialFixture.Shim {
        try fixture.shim { [world, current] client in
            guard let linuxhost = current.value, let backend = try? world.connect(to: linuxhost, from: world.mac) else { Sys.close(client); return }
            MacDialFixture.splice(client, backend)
        }
    }

    /// The seams of a dial to `proxy`: the loopback server in place of the Tailscale address, the scratch authority the
    /// only anchor.
    private func seams(_ proxy: MacDialFixture.Proxy, anchors: [Data]? = nil) -> MacDial.Seams {
        var seams = MacDial.Seams()
        let port = proxy.port
        seams.reach = { _, _ in ("127.0.0.1", port) }
        seams.anchors = anchors ?? [fixture.authority.der]
        seams.tailnetOnly = true
        seams.seconds = hangGuard
        return seams
    }

    final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [(endpoint: String, before: Bool)] = []
        private var waits: [Int] = []
        func took(_ endpoint: String, before: Bool) { lock.withLock { seen.append((endpoint, before)) } }
        func waited(_ failures: Int) { lock.withLock { waits.append(failures) } }
        var all: [(endpoint: String, before: Bool)] { lock.withLock { seen } }
        var backoffs: [Int] { lock.withLock { waits } }
    }

    /// A dialer in the Mac role whose `connect` is the production dial path, turned to `proxy`. The dialer is told the
    /// address it asked for with the connected socket's own port: this test's `whois` fixture knows linuxhost by its
    /// Tailscale address, and the loopback server stands at another.
    private func mac(_ proxy: @escaping @Sendable () -> MacDialFixture.Proxy?, asked: Asked = Asked(), node: Node? = nil, linuxhost: TwoNodeWorld.Linuxhost? = nil)
        -> (dialer: NodeLinkDialer, store: PeerStore, attempts: TwoNodeWorld.Attempts) {
        let store = PeerStore(mask: { Redaction.secrets(in: $0) })
        return world.dialer(to: { [current] in current.value }, store: store) { [self] config in
            config.connect = { [self] address, name, port in
                guard let proxy = proxy() else { return .failure(.init("no server")) }
                return MacDial.connect(address, name, port, seams: seams(proxy)).map { .init(transport: $0.transport, remote: .init(address, $0.remote.port)) }
            }
            config.whois = { [world] endpoint in
                // Asked before anything of the link: nothing admitted, no summary either way.
                asked.took(endpoint, before: (linuxhost?.admitted ?? 0) == 0 && store.titles.isEmpty && (node?.store.titles.isEmpty ?? true))
                return world.whois(.mac, endpoint)
            }
            config.backoff = { failures in
                asked.waited(failures)
                return 0.05
            }
        }
    }

    // MARK: The certificate

    @Test func theGoodCertificateConnectsAndNamesTheSocketsOwnRemoteEndpoint() async throws {
        let linuxhost = try pinned()
        defer { linuxhost.stop() }
        let shim = try serveShim()
        let proxy = try await fixture.proxy(fixture.leaf(for: world.linux.name), backend: shim.port)
        let dialed = try MacDial.connect(world.linux.address, world.linux.name, NodeLinks.originPort, seams: seams(proxy)).get()
        defer { dialed.transport.close() }
        // The remote endpoint is the connected socket's own, not the address or port that was asked for.
        #expect(dialed.remote == ServeProof.Endpoint("127.0.0.1", proxy.port))
        // The upgrade was answered by the endpoint itself: its challenge is the first frame.
        guard case .frame(.text(let first)) = dialed.transport.receive(within: hangGuard) else { return _ = Issue.record("no challenge") }
        #expect(first.hasPrefix(#"{"t":"challenge","#), "\(first.prefix(40))")
    }

    @Test func aWrongNameCertificateRefuses() async throws {
        let shim = try fixture.shim { Sys.close($0) }
        // The scratch authority's own certificate, for another of its devices' names.
        let proxy = try await fixture.proxy(fixture.leaf(for: "other.tail1234.ts.net"), backend: shim.port)
        guard case .failure(let refusal) = MacDial.connect(world.linux.address, world.linux.name, NodeLinks.originPort, seams: seams(proxy)) else {
            return _ = Issue.record("a certificate for another name was taken")
        }
        #expect(refusal.why.contains("no TLS connection to \(world.linux.name) under a certificate for that name"), "\(refusal.why)")
        #expect(shim.accepted == 0, "nothing went past TLS")
        // The same server under its own name connects: the name is what refused.
        guard case .success(let made) = MacDial.connect(world.linux.address, "other.tail1234.ts.net", NodeLinks.originPort, seams: seams(proxy)).mapError({ $0 }) else {
            #expect(shim.accepted == 1, "the right name reaches the server (which answers no upgrade here)")
            return
        }
        made.transport.close()
    }

    @Test func anUntrustedCertificateRefuses() async throws {
        let shim = try fixture.shim { Sys.close($0) }
        // The right name, from an authority that isn't the dial's anchor.
        let stranger = try fixture.makeAuthority("stranger")
        let proxy = try await fixture.proxy(fixture.leaf(for: world.linux.name, by: stranger), backend: shim.port)
        guard case .failure(let refusal) = MacDial.connect(world.linux.address, world.linux.name, NodeLinks.originPort, seams: seams(proxy)) else {
            return _ = Issue.record("an untrusted certificate was taken")
        }
        #expect(refusal.why.contains("no TLS connection to \(world.linux.name)"), "\(refusal.why)")
        #expect(shim.accepted == 0, "nothing went past TLS")
        // No anchor at all refuses too: an empty set never means "any".
        guard case .failure = MacDial.connect(world.linux.address, world.linux.name, NodeLinks.originPort, seams: seams(proxy, anchors: [Data("not a certificate".utf8)])) else {
            return _ = Issue.record("taken with no anchor")
        }
    }

    @Test func aRedirectRefuses() async throws {
        for answer in ["HTTP/1.1 302 Found\r\nLocation: https://elsewhere.tail1234.ts.net:47832/node\r\nContent-Length: 0\r\n\r\n",
                       "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n",
                       "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: AAAAAAAAAAAAAAAAAAAAAAAAAAA=\r\n\r\n"] {
            let shim = try fixture.shim(MacDialFixture.answering(answer))
            let proxy = try await fixture.proxy(fixture.leaf(for: world.linux.name), backend: shim.port)
            guard case .failure(let refusal) = MacDial.connect(world.linux.address, world.linux.name, NodeLinks.originPort, seams: seams(proxy)) else {
                Issue.record("\(answer.prefix(20)) was taken as the upgrade")
                continue
            }
            #expect(refusal.why == "\(world.linux.name) didn't answer the link's upgrade with 101 at once", "\(refusal.why)")
            #expect(shim.accepted == 1, "TLS was fine: the answer is what refused")
        }
    }

    @Test func onlyATailscaleAddressIsDialled() {
        for address in ["127.0.0.1", "192.168.1.10", "8.8.8.8", "100.128.0.1", "linuxhost.tail1234.ts.net", ""] {
            guard case .failure(let refusal) = MacDial.connect(address, world.linux.name, NodeLinks.originPort) else { Issue.record("\(address) was dialled"); continue }
            #expect(refusal.why.contains("isn't a Tailscale address"), "\(refusal.why)")
        }
        guard case .failure(let refusal) = MacDial.connect("100.64.0.1", "linuxhost.example.com", NodeLinks.originPort) else { return _ = Issue.record("dialled") }
        #expect(refusal.why.contains("isn't a Tailscale name"))
    }

    // MARK: Through a spoke's endpoint

    /// The endpoint in dial mode on the production dial path: its link comes up through TLS for the pinned name, and a
    /// certificate for another name links nothing.
    @Test func aDiallingEndpointLinksThroughTheProductionDialPath() async throws {
        let shim = try fixture.shim { [world, current] client in
            guard let linuxhost = current.value, let backend = try? world.connect(to: linuxhost, from: world.pc) else { Sys.close(client); return }
            MacDialFixture.splice(client, backend)
        }
        let serving = TwoNodeWorld.Box<MacDialFixture.Proxy>()
        serving.value = try await fixture.proxy(fixture.leaf(for: "other.tail1234.ts.net"), backend: shim.port)
        // Weak: the world holds the endpoint, and this suite the world. Held strongly, the suite was never freed, and its
        // TLS servers outlived the run.
        let spoke = try world.dialling(to: { nil }) {
            $0.connect = { [weak self] address, name, port in
                guard let self, let proxy = serving.value else { return .failure(.init("no server")) }
                return MacDial.connect(address, name, port, seams: seams(proxy)).map { .init(transport: $0.transport, remote: .init(address, $0.remote.port)) }
            }
        }
        try world.write(world.linuxTrust(peers: [world.pin(of: spoke)]), .linux)
        let linuxhost = try world.linuxhost()
        current.value = linuxhost
        try world.write(world.linuxTrust(peers: [world.linuxPin(fingerprint: linuxhost.endpoint.fingerprint)]), endpointOf: world.pcSpoke)
        try spoke.endpoint.start()
        #expect(await eventually { spoke.refused("no TLS connection to \(self.world.linux.name) under a certificate for that name") }, "\(spoke.outcomes)")
        #expect(shim.accepted == 0 && !spoke.everLinked)
        serving.value = try await fixture.proxy(fixture.leaf(for: world.linux.name), backend: shim.port)
        #expect(await eventually { spoke.linked(self.world.linux.id) }, "\(spoke.outcomes.suffix(3))")
        let node = try Node(linuxhost), own = try TwoNodeE2ETests.Node(control: spoke.control)
        node.say(["linuxhost: the hub"])
        own.say(["pc: the build"])
        #expect(await eventually { own.store.titles == ["linuxhost: the hub"] && node.store.titles(of: self.world.pc.id) == ["pc: the build"] })
        spoke.stop()
    }

    // MARK: Through the dialer

    @Test func whoisIsAskedOfTheConnectedSocketsRemoteEndpointBeforeAnySummary() async throws {
        let linuxhost = try pinned()
        defer { linuxhost.stop() }
        let node = try Node(linuxhost)
        node.say(["linuxhost: the build"])
        world.set(macSummary: TwoNodeWorld.summary(["mac: the review"]))
        let shim = try serveShim()
        let proxy = try await fixture.proxy(fixture.leaf(for: world.linux.name), backend: shim.port)
        let asked = Asked()
        let mac = mac({ proxy }, asked: asked, node: node, linuxhost: linuxhost)
        mac.dialer.start()
        defer { mac.dialer.stop() }
        #expect(await eventually { mac.store.titles == ["linuxhost: the build"] && node.store.titles == ["mac: the review"] }, "\(mac.attempts.all)")
        // The first `whois` named the connected socket's own remote port (the TLS server's), and came before anything
        // of the link was admitted or shown.
        let first = try #require(asked.all.first)
        #expect(first.endpoint == "\(world.linux.address):\(proxy.port)", "\(asked.all)")
        #expect(first.before, "whois came after a summary")
        let card = try #require(mac.store.card(now: Date()))
        #expect(card.reachable && card.open == "https://\(world.linux.name):\(NodeLinks.originPort)/")
    }

    @Test func theLinkReturnsAfterLinuxhostRestarts() async throws {
        var linuxhost = try pinned()
        var node = try Node(linuxhost)
        node.say(["linuxhost: one"])
        world.set(macSummary: TwoNodeWorld.summary(["mac: one"]))
        let shim = try serveShim()
        let leaf = try fixture.leaf(for: world.linux.name)
        let serving = TwoNodeWorld.Box<MacDialFixture.Proxy>()
        serving.value = try await fixture.proxy(leaf, backend: shim.port)
        let port = try #require(serving.value?.port)
        let mac = mac({ serving.value })
        mac.dialer.start()
        defer { mac.dialer.stop() }
        #expect(await eventually { mac.store.titles == ["linuxhost: one"] && node.store.titles == ["mac: one"] }, "\(mac.attempts.all)")
        // Linuxhost goes down whole: its Serve entry and its endpoint. The card greys, the sessions are unknown.
        let fingerprint = linuxhost.endpoint.fingerprint
        serving.value?.stop()
        serving.value = nil
        linuxhost.stop(keepListener: true)
        #expect(await eventually { mac.store.card(now: Date())?.reachable == false })
        #expect(mac.store.card(now: Date())?.sessions == nil, "down: the sessions are unknown")
        #expect(await eventually { mac.attempts.refused("no server") || mac.attempts.refused("no TLS connection") })
        // It comes back (the same key, the same port): the Mac dials again by itself and the sessions return.
        linuxhost = try world.linuxhost(again: linuxhost)
        current.value = linuxhost
        #expect(linuxhost.endpoint.fingerprint == fingerprint)
        node = try Node(linuxhost)
        node.say(["linuxhost: one", "linuxhost: two"])
        serving.value = try await fixture.proxy(leaf, backend: shim.port, port: port)
        #expect(await eventually { mac.store.titles == ["linuxhost: one", "linuxhost: two"] && node.store.titles == ["mac: one"] }, "\(mac.attempts.all.suffix(3))")
        #expect(mac.store.card(now: Date())?.reachable == true)
        linuxhost.stop()
    }

    @Test func aPeerWithTheWrongKeyIsRefused() async throws {
        let linuxhost = try pinned()
        defer { linuxhost.stop() }
        let node = try Node(linuxhost)
        node.say(["linuxhost: one"])
        world.set(macSummary: TwoNodeWorld.summary(["mac: one"]))
        let shim = try serveShim()
        let proxy = try await fixture.proxy(fixture.leaf(for: world.linux.name), backend: shim.port)
        // The Mac pinned another key for linuxhost: a valid certificate and the right device aren't the pinned node.
        try world.write(world.macTrust(peers: [world.linuxPin(fingerprint: NodeKey().fingerprint)]), .mac)
        let mac = mac({ proxy })
        mac.dialer.start()
        defer { mac.dialer.stop() }
        #expect(await eventually { mac.attempts.refused("proofs didn't complete") }, "\(mac.attempts.all)")
        #expect(await eventually { linuxhost.closed(at: .handshake) })
        // Nothing of the Mac's went to it, nothing of its is shown.
        #expect(linuxhost.admitted == 0 && node.store.titles.isEmpty)
        let card = try #require(mac.store.card(now: Date()))
        #expect(!card.reachable && card.sessions == nil)
        #expect(!mac.attempts.all.contains("linked"))
    }

    /// Linuxhost closes the link (its owner removed this Mac): the Mac takes the close as the link's end, shows the
    /// sessions as unknown, and asks again only at its backoff's pace, each refusal a longer wait.
    @Test func aCloseFromLinuxhostIsHonoured() async throws {
        let linuxhost = try pinned()
        defer { linuxhost.stop() }
        let node = try Node(linuxhost)
        node.say(["linuxhost: one"])
        world.set(macSummary: TwoNodeWorld.summary(["mac: one"]))
        let shim = try serveShim()
        let proxy = try await fixture.proxy(fixture.leaf(for: world.linux.name), backend: shim.port)
        let asked = Asked()
        let mac = mac({ proxy }, asked: asked)
        mac.dialer.start()
        defer { mac.dialer.stop() }
        #expect(await eventually { mac.store.titles == ["linuxhost: one"] && node.store.titles == ["mac: one"] }, "\(mac.attempts.all)")
        #expect(asked.backoffs.isEmpty, "a link that holds waits for nothing")
        try world.write(world.linuxTrust(generation: 2, peers: []), .linux)
        node.control.send(.reload)
        // The close arrives through TLS as the stream's end: the card greys and the rows are no longer shown.
        #expect(await eventually { mac.store.card(now: Date())?.reachable == false })
        let card = try #require(mac.store.card(now: Date()))
        #expect(card.sessions == nil && card.name == self.world.linux.name, "down: unknown, the card stays (the Mac's own pin holds)")
        #expect(await eventually { linuxhost.closed(at: .policy, "isn't a pinned peer") }, "the next dial is refused at linuxhost's policy")
        // Each refused dial waits longer than the one before: 1, 2, 3 failures in a row.
        #expect(await eventually { asked.backoffs.count >= 3 })
        #expect(Array(asked.backoffs.prefix(3)) == [1, 2, 3], "\(asked.backoffs)")
        #expect(!mac.attempts.all.dropFirst().contains("linked"))
    }
}

/// What `MacDialTests` stands linuxhost's Serve entry on: a scratch authority and its certificates (made by the system's
/// `openssl`, plain files in a `Scratch`), a TLS-terminating server (the system's `python3`, its standard `ssl`), and a
/// plain listener behind it.
final class MacDialFixture: @unchecked Sendable {
    static let python = "/usr/bin/python3"
    static let openssl = "/usr/bin/openssl"
    static let available = FileManager.default.isExecutableFile(atPath: python) && FileManager.default.isExecutableFile(atPath: openssl)

    struct Authority: Sendable {
        var certificate: URL
        var key: URL
        var der: Data
    }

    struct Leaf: Sendable {
        var certificate: URL
        var key: URL
    }

    let scratch = Scratch()
    let folder: URL
    let authority: Authority
    private let script: URL
    private let lock = NSLock()
    private var made = 0
    private var proxies: [Proxy] = []
    private var shims: [Shim] = []

    init(name: String) throws {
        folder = scratch.url("tls")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        script = folder.appendingPathComponent("terminator.py")
        try Data(Self.terminator.utf8).write(to: script)
        authority = try Self.makeAuthority("authority", in: folder)
    }

    func stopAll() {
        let (servers, listeners) = lock.withLock { (proxies, shims) }
        servers.forEach { $0.stop() }
        listeners.forEach { $0.stop() }
    }

    private func next(_ word: String) -> String {
        lock.withLock {
            made += 1
            return "\(word)-\(made)"
        }
    }

    private static func openssl(_ arguments: [String]) throws {
        let status = try runToEnd(openssl, arguments, output: .path("/dev/null", flags: O_WRONLY))
        guard status == 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "openssl \(arguments.first ?? "") exited \(status)"]) }
    }

    /// A PEM certificate's bytes.
    private static func der(_ pem: URL) throws -> Data {
        let lines = try String(contentsOf: pem, encoding: .utf8).split(separator: "\n").filter { !$0.hasPrefix("-----") }
        return try #require(Data(base64Encoded: lines.joined()))
    }

    /// Keys are made with the curve named (`ec_param_enc:named_curve`): this openssl's default writes the curve's
    /// parameters out, which no TLS library takes for a certificate.
    private static func makeAuthority(_ label: String, in folder: URL) throws -> Authority {
        let key = folder.appendingPathComponent("\(label).key"), certificate = folder.appendingPathComponent("\(label).pem")
        try openssl(["req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-pkeyopt", "ec_param_enc:named_curve", "-nodes", "-keyout", key.path, "-out", certificate.path,
                     "-days", "30", "-sha256", "-subj", "/CN=scratch \(label)", "-addext", "basicConstraints=critical,CA:TRUE", "-addext", "keyUsage=critical,keyCertSign"])
        return Authority(certificate: certificate, key: key, der: try der(certificate))
    }

    func makeAuthority(_ label: String) throws -> Authority { try Self.makeAuthority(next(label), in: folder) }

    /// A TLS server certificate for `name` from `by` (the fixture's own authority unless given).
    func leaf(for name: String, by: Authority? = nil) throws -> Leaf {
        let by = by ?? authority
        let label = next("leaf")
        let key = folder.appendingPathComponent("\(label).key"), request = folder.appendingPathComponent("\(label).csr")
        let certificate = folder.appendingPathComponent("\(label).pem"), extensions = folder.appendingPathComponent("\(label).cnf")
        try Data("subjectAltName=DNS:\(name)\nextendedKeyUsage=serverAuth\nbasicConstraints=CA:FALSE\nkeyUsage=digitalSignature\n".utf8).write(to: extensions)
        try Self.openssl(["req", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-pkeyopt", "ec_param_enc:named_curve", "-nodes", "-keyout", key.path, "-out", request.path, "-subj", "/CN=\(name)"])
        try Self.openssl(["x509", "-req", "-in", request.path, "-CA", by.certificate.path, "-CAkey", by.key.path, "-CAserial", folder.appendingPathComponent("\(label).srl").path,
                          "-CAcreateserial", "-out", certificate.path, "-days", "30", "-sha256", "-extfile", extensions.path])
        return Leaf(certificate: certificate, key: key)
    }

    // MARK: The TLS server

    /// Terminates TLS on a loopback port and passes each connection's bytes to and from the plain `backend` port, one
    /// thread a connection, as Serve's TLS-terminated TCP forward does. It writes its port to a file once it listens.
    static let terminator = """
    import os, select, socket, ssl, sys, threading
    certificate, key, backend, port, said = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), sys.argv[5]
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(certificate, key)
    listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    listener.bind(("127.0.0.1", port))
    listener.listen(16)
    with open(said + ".new", "w") as out:
        out.write(str(listener.getsockname()[1]))
    os.rename(said + ".new", said)

    def serve(raw):
        back = None
        try:
            tls = context.wrap_socket(raw, server_side=True)
        except (ssl.SSLError, OSError):
            raw.close()
            return
        try:
            back = socket.create_connection(("127.0.0.1", backend))
            while True:
                ready = [tls] if tls.pending() else select.select([tls, back], [], [])[0]
                if tls in ready:
                    data = tls.recv(65536)
                    if not data:
                        break
                    back.sendall(data)
                if back in ready:
                    data = back.recv(65536)
                    if not data:
                        break
                    tls.sendall(data)
        except (ssl.SSLError, OSError):
            pass
        finally:
            for one in (tls, back):
                try:
                    if one is not None:
                        one.close()
                except OSError:
                    pass

    while True:
        raw, _ = listener.accept()
        threading.Thread(target=serve, args=(raw,), daemon=True).start()

    """

    final class Proxy: @unchecked Sendable {
        let port: UInt16
        private let pid: pid_t
        private let lock = NSLock()
        private var ended = false

        init(port: UInt16, pid: pid_t) {
            self.port = port
            self.pid = pid
        }

        /// Ends the server (by its pid) and collects it. Once.
        func stop() {
            guard lock.withLock({ () -> Bool in
                defer { ended = true }
                return !ended
            }) else { return }
            Sys.kill(pid, SIGKILL)
            _ = collected(pid, within: 10)
        }
    }

    /// A TLS server with `leaf`'s certificate in front of the plain `backend` port; on `port` when given (a restart).
    func proxy(_ leaf: Leaf, backend: UInt16, port: UInt16 = 0) async throws -> Proxy {
        let said = folder.appendingPathComponent(next("port"))
        var spawn = Platform.Spawn(executable: Self.python, arguments: [Self.python, "-I", script.path, leaf.certificate.path, leaf.key.path, String(backend), String(port), said.path])
        spawn.stdin = .path("/dev/null", flags: O_RDONLY)
        spawn.stdout = .path("/dev/null", flags: O_WRONLY)
        // Not the test process's: `swift test` waits for every holder of that pipe, so a server left behind hung the run.
        spawn.stderr = .path("/dev/null", flags: O_WRONLY)
        let pid = try await startRetrying(spawn)
        let listening = await eventually { FileManager.default.fileExists(atPath: said.path) }
        guard listening, let text = try? String(contentsOf: said, encoding: .utf8), let found = UInt16(text) else {
            Sys.kill(pid, SIGKILL)
            _ = await offPool { collected(pid, within: 10) }
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "the TLS server never listened"])
        }
        let made = Proxy(port: found, pid: pid)
        lock.withLock { proxies.append(made) }
        return made
    }

    // MARK: The plain listener behind it

    final class Shim: @unchecked Sendable {
        let port: UInt16
        private let listener: Int32
        private let lock = NSLock()
        private var count = 0
        private var stopped = false

        init(_ serve: @escaping @Sendable (Int32) -> Void) throws {
            let made = try Platform.TCP.listenOnLoopback().get()
            listener = made.fd
            port = made.port
            let thread = Thread { [self] in
                while true {
                    let client = Platform.Sockets.accept(listener)
                    let ended = lock.withLock { () -> Bool in
                        if !stopped, client >= 0 { count += 1 }
                        return stopped
                    }
                    if ended {
                        if client >= 0 { Sys.close(client) }
                        Sys.close(listener)
                        return
                    }
                    guard client >= 0 else { continue }
                    let one = Thread { serve(client) }
                    one.start()
                }
            }
            thread.name = "mac-dial-shim"
            thread.start()
        }

        /// Connections accepted so far: what got past TLS.
        var accepted: Int { lock.withLock { count } }

        /// Ends the accept loop: a connection of its own wakes it. Once.
        func stop() {
            guard lock.withLock({ () -> Bool in
                defer { stopped = true }
                return !stopped
            }) else { return }
            if case .success(let fd) = Platform.TCP.connect(family: .ipv4, address: "127.0.0.1", port: port) { Sys.close(fd) }
        }
    }

    func shim(_ serve: @escaping @Sendable (Int32) -> Void) throws -> Shim {
        let made = try Shim(serve)
        lock.withLock { shims.append(made) }
        return made
    }

    /// Reads a request's head from `fd` (to its blank line, at most 8 KiB).
    static func readHead(_ fd: Int32) {
        var bytes: [UInt8] = []
        let end = Array("\r\n\r\n".utf8)
        while bytes.firstRange(of: end) == nil, bytes.count < 8192, let chunk = SocketIO.read(fd, upTo: 4096, within: hangGuard), !chunk.isEmpty {
            bytes.append(contentsOf: chunk)
        }
    }

    /// A backend that takes a request's head, answers `text` and closes (on the shim's own thread).
    static func answering(_ text: String) -> @Sendable (Int32) -> Void {
        { client in
            readHead(client)
            _ = SocketIO.write(client, Data(text.utf8))
            Sys.close(client)
        }
    }

    /// Passes bytes between `a` and `b` both ways until either ends, then closes both.
    static func splice(_ a: Int32, _ b: Int32) {
        let done = DispatchGroup()
        for (from, to) in [(a, b), (b, a)] {
            done.enter()
            let thread = Thread {
                var buffer = [UInt8](repeating: 0, count: 64 * 1024)
                while true {
                    let count = read(from, &buffer, buffer.count)
                    if count < 0, errno == EINTR { continue }
                    guard count > 0, SocketIO.write(to, Data(buffer[0..<count])) else { break }
                }
                _ = shutdown(from, Int32(SHUT_RDWR))
                _ = shutdown(to, Int32(SHUT_RDWR))
                done.leave()
            }
            thread.start()
        }
        done.notify(queue: .global()) {
            Sys.close(a)
            Sys.close(b)
        }
    }
}
