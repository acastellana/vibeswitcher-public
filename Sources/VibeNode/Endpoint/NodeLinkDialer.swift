import Foundation
import VibeCore

/// Where a dialler puts what it learns of its one peer: this node's own cards (`PeerStore`, the Mac's), or a spoke's
/// endpoint, which passes it on to its node (`EndpointDial`). Each event names the pin and the trust file's generation
/// it happened under.
public protocol NodeLinkCards: AnyObject, Sendable {
    /// What the trust file pins as the dialler reads it, before each dial and at each look; nil: nothing to dial.
    func pinned(_ peer: NodeLinkDialer.Pinned?, open: String?, now: Date)
    func linked(_ peer: NodeLinkDialer.Pinned, now: Date)
    func took(_ summary: NodeSummary, from peer: NodeLinkDialer.Pinned)
    func refused(from peer: NodeLinkDialer.Pinned)
    func unlinked(_ peer: NodeLinkDialer.Pinned, now: Date)
}

extension PeerStore: NodeLinkCards {
    public func pinned(_ peer: NodeLinkDialer.Pinned?, open: String?, now: Date) { pinned(peer?.pin, open: open, now: now) }
    public func linked(_ peer: NodeLinkDialer.Pinned, now: Date) { linked(peer.pin.stableID, now: now) }
    public func took(_ summary: NodeSummary, from peer: NodeLinkDialer.Pinned) { took(summary, from: peer.pin.stableID) }
    public func refused(from peer: NodeLinkDialer.Pinned) { refused(from: peer.pin.stableID) }
    public func unlinked(_ peer: NodeLinkDialer.Pinned, now: Date) { unlinked(peer.pin.stableID, now: now) }
}

/// The dialling node's side of a link (the Mac's role, and a Linux spoke's endpoint's; the two-node design, "The Mac
/// accepts"): what it checks before it dials, on the connection it got, and again before the first frame; then the
/// link's summaries into its `NodeLinkCards`. The transport comes through a seam: the production dial path (`MacDial`: TLS
/// for the pinned name by the platform's validation, the root-owned `tailscale`); in the end-to-end tests, a plain
/// socket playing Serve.
public final class NodeLinkDialer: @unchecked Sendable {
    /// A connection the seam made to the pinned node, after its upgrade answered `101` at once.
    public struct Dialed: Sendable {
        public var transport: NodeLinkTransport
        /// The connected socket's remote address and port (`getpeername` on its descriptor).
        public var remote: ServeProof.Endpoint

        public init(transport: NodeLinkTransport, remote: ServeProof.Endpoint) {
            self.transport = transport
            self.remote = remote
        }
    }

    /// The peer this dialler dials, and the trust file's generation that pins it.
    public struct Pinned: Equatable, Sendable {
        public var pin: NodePin
        public var generation: UInt64
    }

    public struct Config: Sendable {
        /// This node's trust file (the Mac's: the peer and no `reads` line).
        public var trust: TrustReader
        /// Whether a trust file of several peers dials nothing (a spoke's endpoint: it has one hub, and doesn't guess
        /// which); false (the Mac), its first peer is dialled.
        public var onlyPeer = false
        /// `tailscale status --json` and `whois --json <address:port>` by the root-owned program.
        public var status: @Sendable () -> NodeWire.Value?
        public var whois: @Sendable (String) -> NodeWire.Value?
        /// Connects to `address` for the origin `name:port` and upgrades `/node`; a refusal says why.
        public var connect: @Sendable (_ address: String, _ name: String, _ port: UInt16) -> Result<Dialed, NodeEndpoint.Refusal>
        /// This node's key: its public half, and a signature by the process that holds it (on the Mac, the checked host).
        public var spki: Data
        public var sign: @Sendable (Data) -> Data?
        public var originPort: UInt16 = NodeLinks.originPort
        /// This node's own current summary, asked when a link opens and at `changed()`.
        public var summary: @Sendable () -> NodeSummary?
        public var store: any NodeLinkCards
        /// Whether anything dials at all: the kill switch.
        public var links = NodeLinks.usersNode
        public var now: @Sendable () -> Date = { Date() }
        public var handshakeSeconds: TimeInterval = NodeLinkRules.handshakeSeconds
        public var recheckSeconds: TimeInterval = 30
        /// The wait before the next dial after `failures` in a row: 1, 2, 4 … 60 s, jittered.
        public var backoff: @Sendable (_ failures: Int) -> TimeInterval = { failures in
            min(60, pow(2, Double(min(failures, 7) - 1))) * Double.random(in: 0.8...1.2)
        }
        /// Each dial's end, for the tests and the log (nothing the peer sent is in it).
        public var onAttempt: (@Sendable (String?) -> Void)?

        public init(trust: TrustReader, status: @escaping @Sendable () -> NodeWire.Value?, whois: @escaping @Sendable (String) -> NodeWire.Value?,
                    connect: @escaping @Sendable (String, String, UInt16) -> Result<Dialed, NodeEndpoint.Refusal>, spki: Data,
                    sign: @escaping @Sendable (Data) -> Data?, summary: @escaping @Sendable () -> NodeSummary?, store: any NodeLinkCards) {
            self.trust = trust
            self.status = status
            self.whois = whois
            self.connect = connect
            self.spki = spki
            self.sign = sign
            self.summary = summary
            self.store = store
        }
    }

    private let config: Config
    private let wake = NSCondition()
    private var stopped = false
    private var kicked = false
    private var live: (session: NodeLinkSession, remote: ServeProof.Endpoint, peer: Pinned)?

    public init(_ config: Config) { self.config = config }

    /// Whether `start` started its threads (off, it starts none): what the kill switch's test reads.
    private var started = false
    var isStarted: Bool {
        wake.lock()
        defer { wake.unlock() }
        return started
    }

    /// Dials and keeps the link on a thread of its own until `stop`. Off (the kill switch): nothing dials.
    public func start() {
        guard config.links else { return }
        wake.lock()
        started = true
        wake.unlock()
        let thread = Thread { [self] in run() }
        thread.name = "node-link-dial"
        thread.start()
        let recheck = Thread { [self] in
            while true {
                wake.lock()
                if !stopped { Steady.wait(wake, seconds: config.recheckSeconds) }
                let ended = stopped
                wake.unlock()
                if ended { return }
                look()
            }
        }
        recheck.name = "node-link-recheck"
        recheck.start()
    }

    public func stop() {
        wake.lock()
        stopped = true
        let session = live?.session
        wake.broadcast()
        wake.unlock()
        session?.close()
    }

    /// After a trust change (`nodes reload`): the pin is read again, a link under the old one closes, a removed peer's
    /// rows are purged, and the next dial doesn't wait.
    public func reload() {
        look()
        wake.lock()
        kicked = true
        wake.broadcast()
        wake.unlock()
    }

    /// This node's summary changed: the live link sends the new one at its pace.
    public func changed() {
        wake.lock()
        let session = live?.session
        wake.unlock()
        if let session, let summary = config.summary() { session.offer(summary) }
    }

    /// The pin and the live link, looked at again: every 30 s and at `reload`.
    private func look() {
        let pinned = try? told().get()
        wake.lock()
        let current = live
        wake.unlock()
        guard let current else { return }
        var holds = false
        if let pinned, pinned.peer == current.peer {
            let status = config.status()
            if let own = Tailnet.ownNode(status), pinned.trust.isOwner(id: own.userID, login: own.login),
               case .success(let address) = Tailnet.dialAddress(status: status, pin: current.peer.pin, now: config.now()), address == current.remote.address,
               let peer = Tailnet.peer(whois: config.whois(current.remote.description)), peer.stableID == current.peer.pin.stableID,
               Tailnet.linkPeerRefusal(peer, own: own, status: status, now: config.now()) == nil {
                holds = true
            }
        }
        if !holds { current.session.close() }
    }

    /// The trust file's peer under its current generation; refused when the file can't be read, names none, or (with
    /// `onlyPeer`) names several. Every read of the pin is this one, so what is refused here is dialled nowhere.
    private func pinned() -> Result<(trust: TrustFile, peer: Pinned), NodeEndpoint.Refusal> {
        guard case .success(let file) = config.trust.read(), let pin = file.peers.first else { return .failure(.init("no peer is pinned")) }
        guard !config.onlyPeer || file.peers.count == 1 else { return .failure(.init("more than one peer is pinned: nothing is dialled")) }
        return .success((file, Pinned(pin: pin, generation: file.generation)))
    }

    /// `pinned`, with the cards told of it.
    private func told() -> Result<(trust: TrustFile, peer: Pinned), NodeEndpoint.Refusal> {
        let pinned = pinned()
        let peer = try? pinned.get().peer
        config.store.pinned(peer, open: peer.map { NodeLinks.origin(name: $0.pin.name, port: config.originPort) + "/" }, now: config.now())
        return pinned
    }

    private func run() {
        var failures = 0
        while true {
            wake.lock()
            let ended = stopped
            kicked = false
            wake.unlock()
            if ended { return }
            let why: String?
            switch told().flatMap({ pinned in dial(pinned).map { ($0, pinned.peer) } }) {
            case .success(let (dialed, peer)):
                why = nil
                failures = 0
                serve(dialed, peer)
            case .failure(let refusal): why = refusal.why
            }
            config.onAttempt?(why)
            if why != nil { failures += 1 }
            wake.lock()
            if !stopped, !kicked, why != nil { Steady.wait(wake, seconds: config.backoff(failures)) }
            wake.unlock()
        }
    }

    /// One dial, through `ready`: every check of "The Mac accepts" and "Before any application frame".
    private func dial(_ pinned: (trust: TrustFile, peer: Pinned)) -> Result<Dialed, NodeEndpoint.Refusal> {
        let status = config.status()
        guard let own = Tailnet.ownNode(status) else { return .failure(.init("this machine's Tailscale status can't be read")) }
        guard pinned.trust.isOwner(id: own.userID, login: own.login) else { return .failure(.init("the trust file's owner isn't this machine's Tailscale owner")) }
        // The pinned name belongs to the pinned stable id and no other peer; the address is the one `status` lists.
        let address: String
        switch Tailnet.dialAddress(status: status, pin: pinned.peer.pin, now: config.now()) {
        case .success(let found): address = found
        case .failure(let refusal): return .failure(.init(refusal.description))
        }
        let dialed: Dialed
        switch config.connect(address, pinned.peer.pin.name, config.originPort) {
        case .success(let made): dialed = made
        case .failure(let refusal): return .failure(refusal)
        }
        var kept = false
        defer { if !kept { dialed.transport.close() } }
        // `whois` of the socket's own remote address: the same stable id, untagged, this owner's.
        guard dialed.remote.address == address else { return .failure(.init("the connection isn't to the address Tailscale lists for the pinned device")) }
        let peer = Tailnet.peer(whois: config.whois(dialed.remote.description))
        guard peer?.stableID == pinned.peer.pin.stableID else { return .failure(.init("Tailscale names another device for this connection")) }
        if let why = Tailnet.linkPeerRefusal(peer, own: own, status: status, now: config.now()) { return .failure(.init(why)) }
        guard NodeLinkHandshake.dial(over: dialed.transport, spki: config.spki, sign: config.sign,
                                     origin: NodeLinks.origin(name: pinned.peer.pin.name, port: config.originPort), ownStableID: own.stableID,
                                     pinned: pinned.peer.pin, deadline: Steady.now().addingTimeInterval(config.handshakeSeconds)) else {
            return .failure(.init("the link's proofs didn't complete"))
        }
        // Still the address `status` lists, and still the pin's generation: a change during the handshake refuses.
        guard case .success(let after) = Tailnet.dialAddress(status: config.status(), pin: pinned.peer.pin, now: config.now()), after == address else {
            return .failure(.init("the pinned device's address changed during the handshake"))
        }
        guard case .success(let again) = self.pinned(), again.peer == pinned.peer else {
            return .failure(.init("the pin changed during the handshake"))
        }
        kept = true
        return .success(dialed)
    }

    /// The admitted link, on the dial thread, until it ends.
    private func serve(_ dialed: Dialed, _ peer: Pinned) {
        let session = NodeLinkSession(transport: dialed.transport)
        wake.lock()
        let ended = stopped
        if !ended { live = (session, dialed.remote, peer) }
        wake.unlock()
        guard !ended else { return session.close() }
        config.store.linked(peer, now: config.now())
        if let summary = config.summary() { session.offer(summary) }
        session.run { [config] taken in
            switch taken {
            case .success(let summary): config.store.took(summary, from: peer)
            case .failure: config.store.refused(from: peer)
            }
        }
        wake.lock()
        live = nil
        wake.unlock()
        config.store.unlinked(peer, now: config.now())
    }
}

/// The `/node` upgrade from the dialling side, on a connected socket: the request, then exactly `101` with the
/// handshake's own accept value at once; a redirect or anything else refuses.
public enum NodeLinkUpgrade {
    public static func request(host: String, key: String, extra: [(String, String)] = []) -> Data {
        var head = "GET \(NodeLinks.path) HTTP/1.1\r\nHost: \(host)\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: \(key)\r\nSec-WebSocket-Version: 13\r\n"
        for field in extra { head += "\(field.0): \(field.1)\r\n" }
        return Data((head + "\r\n").utf8)
    }

    /// Sends the upgrade on `fd` and reads its answer; the bytes after the answer's head, or nil.
    public static func client(fd: Int32, host: String, extra: [(String, String)] = [], within seconds: TimeInterval = 10) -> [UInt8]? {
        let key = Data(NodeLinkHandshake.random(16)).base64EncodedString()
        guard SocketIO.write(fd, request(host: host, key: key, extra: extra), within: seconds) else { return nil }
        let deadline = Steady.now().addingTimeInterval(seconds)
        var bytes: [UInt8] = []
        let end = Array("\r\n\r\n".utf8)
        while true {
            if let found = bytes.firstRange(of: end) {
                let head = String(decoding: bytes[..<found.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                let accept = "sec-websocket-accept: \(WebSocketHandshake.accept(key: key))"
                guard head.first == "HTTP/1.1 101 Switching Protocols", head.dropFirst().contains(where: { $0.lowercased() == accept.lowercased() }) else { return nil }
                return Array(bytes[found.upperBound...])
            }
            guard bytes.count <= 4096, let chunk = SocketIO.read(fd, upTo: 4096, within: Steady.left(until: deadline)), !chunk.isEmpty else { return nil }
            bytes.append(contentsOf: chunk)
        }
    }
}
