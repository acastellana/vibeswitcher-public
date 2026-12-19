import Foundation
import VibeCore

/// The pinned peers' cards as this node holds them (the two-node design, "The peer's rows stay in the peer's card"): each
/// peer's rows under its own pinned node id, in memory only, never in the local stores, never merged with another's,
/// never used for routing. A spoke holds one card (its hub's); linuxhost holds one per pinned peer, at most
/// `mostCards`. Every text is masked by this node's own `Redaction` and its own live codes when it is stored and again
/// each time it is given out. Thread-safe.
public final class PeerStore: @unchecked Sendable {
    /// What `network.peer` gives.
    public struct Card: Equatable, Sendable {
        /// The pinned stable id and name: from the pin, never from the link.
        public var id: String
        public var name: String
        /// `https://<pinned name>:<port>/`, on a spoke only (the Mac, or a Linux spoke by its endpoint's state → the hub).
        public var open: String?
        public var reachable: Bool
        /// Seconds since 1970: linked since, or unreachable since.
        public var since: Int
        /// The words under the card, if any: `NodeSummary.refusedWords`, or what the endpoint needs.
        public var note: String?
        /// The peer's sessions, read-only; nil: unknown (the link is down).
        public var sessions: [NodeSummary.Session]?
        public var sessionsCut: Bool
        /// The peer's projects (with their leads), open cards, load and facts, read-only; nil like `sessions`.
        public var projects: [NodeSummary.Project]? = nil
        public var projectsCut = false
        public var cards: [NodeSummary.Card]? = nil
        public var cardsCut = false
        public var load: NodeSummary.Load? = nil
        public var node: NodeSummary.Node? = nil
    }

    /// After this long down, only the card.
    public static let forgetAfter: TimeInterval = 24 * 3600
    /// The most cards held: a trust file's most peers. Each holds at most one summary (`NodeSummary.mostBytes`).
    public static let mostCards = TrustFile.mostPeers

    /// One pinned peer's card: its pin, and what its link brought.
    private struct Held {
        var pin: NodePin
        var open: String?
        var summary: NodeSummary?
        var reachable = false
        var since: Int
        var note: String?
    }

    private let lock = NSLock()
    private let mask: @Sendable (String) -> String
    /// The cards, in the pins' order, each stable id once.
    private var held: [Held] = []

    /// `mask`: this node's own masks (`Redaction.secrets(in:)` and its live pairing codes), asked at each use.
    public init(mask: @escaping @Sendable (String) -> String) { self.mask = mask }

    /// The one pinned peer now (nil: none), a spoke's: every other card goes. A peer removed or replaced: its rows are
    /// purged.
    public func pinned(_ pin: NodePin?, open: String? = nil, now: Date) {
        lock.withLock {
            guard let pin else {
                held = []
                return
            }
            var card = held.first { $0.pin == pin } ?? Held(pin: pin, since: Int(now.timeIntervalSince1970))
            card.open = open
            held = [card]
        }
    }

    /// One of several pinned peers (linuxhost's): its card made when new, its rows purged when its pin changed, the
    /// others' untouched. False, and nothing kept, when `mostCards` other peers hold cards already. `open`: its Open link
    /// now (a spoke's endpoint names the hub's origin), nil for none.
    @discardableResult
    public func pin(_ pin: NodePin, open: String? = nil, now: Date) -> Bool {
        lock.withLock {
            if let index = held.firstIndex(where: { $0.pin.stableID == pin.stableID }) {
                if held[index].pin != pin { held[index] = Held(pin: pin, since: Int(now.timeIntervalSince1970)) }
                held[index].open = open
                return true
            }
            guard held.count < Self.mostCards else { return false }
            held.append(Held(pin: pin, open: open, since: Int(now.timeIntervalSince1970)))
            return true
        }
    }

    /// Only these stable ids are pinned now: every other card goes, rows and all.
    public func keep(only ids: [String]) {
        lock.withLock { held.removeAll { !ids.contains($0.pin.stableID) } }
    }

    /// The stable ids with a card, in the pins' order.
    public var pinnedIDs: [String] { lock.withLock { held.map(\.pin.stableID) } }

    /// A summary the link took whole: only into the card of the id it came under, masked here before it is kept.
    public func took(_ summary: NodeSummary, from id: String) {
        update(id) {
            $0.summary = summary.masked(mask)
            $0.note = nil
        }
    }

    /// A summary was refused: the previous one stays, and nothing of the refused bytes is kept.
    public func refused(from id: String) { update(id) { $0.note = NodeSummary.refusedWords } }

    public func linked(_ id: String, now: Date) { reach(id, true, now) }
    public func unlinked(_ id: String, now: Date) { reach(id, false, now) }

    /// What the link's other half (linuxhost's endpoint) can't do for this node: said on every card.
    public func needs(_ words: String?) {
        lock.withLock { for index in held.indices { held[index].note = words } }
    }

    private func reach(_ id: String, _ up: Bool, _ now: Date) {
        update(id) {
            guard $0.reachable != up else { return }
            $0.reachable = up
            $0.since = Int(now.timeIntervalSince1970)
            if up, $0.note == NodeSummary.refusedWords { $0.note = nil }
        }
    }

    /// `change` on the card of `id` alone; nothing when it has none.
    private func update(_ id: String, _ change: (inout Held) -> Void) {
        lock.withLock {
            guard let index = held.firstIndex(where: { $0.pin.stableID == id }) else { return }
            change(&held[index])
        }
    }

    /// The first pinned peer's card now (a spoke's one card), its texts masked again; nil when no peer is pinned.
    public func card(now: Date) -> Card? { cards(now: now).first }

    /// The card of the pinned peer `id` now; nil when it isn't pinned.
    public func card(of id: String, now: Date) -> Card? { cards(now: now).first { $0.id == id } }

    /// Every pinned peer's card now, in the pins' order, each its own rows only.
    public func cards(now: Date) -> [Card] {
        lock.withLock {
            held.indices.map { index in
                var card = held[index]
                let known = card.reachable ? card.summary?.masked(mask) : nil
                if !card.reachable, now.timeIntervalSince1970 - Double(card.since) > Self.forgetAfter { card.summary = nil }
                held[index] = card
                return Card(id: card.pin.stableID, name: card.pin.name, open: card.open, reachable: card.reachable, since: card.since,
                            note: card.note, sessions: known?.sessions, sessionsCut: known?.sessionsCut ?? false, projects: known?.projects,
                            projectsCut: known?.projectsCut ?? false, cards: known?.cards, cardsCut: known?.cardsCut ?? false,
                            load: known?.load, node: known?.node)
            }
        }
    }
}

/// Linuxhost's node's side of `control.sock`: it sends `hello`, its own masked summary, closings and `reload`, and takes
/// each pinned peer's summary and state into its `PeerStore`, each under the stable id it names. Never anything else:
/// the endpoint holds the key and every network-facing connection.
public final class EndpointControlClient: @unchecked Sendable {
    private let path: String
    private let store: PeerStore
    private let lock = NSLock()
    /// Held by a send from before it takes `fd` to its end, and by the reading thread to close it: a descriptor is never
    /// written, or shut down by a send, after it is closed (and perhaps another's); `stop` shuts it down under `lock`.
    private let writing = NSLock()
    private var fd: Int32 = -1
    private var stopped = false
    private var generation: UInt64?
    /// Where `relay.wanted` and `revoke` go (linuxhost's `RelayedReaders`); nil, they are dropped and the endpoint
    /// answers its reader "linuxhost's node isn't running".
    private let relays: RelayedReaders?

    public init(path: String, store: PeerStore, relays: RelayedReaders? = nil) {
        self.path = path
        self.store = store
        self.relays = relays
    }

    /// Connects, says `hello`, and reads on a thread of its own until the endpoint closes it or `stop`. False when the
    /// endpoint isn't there or doesn't speak this node's control protocol (the store then says what to run).
    public func start() -> Bool {
        guard var address = Platform.Sockets.unixAddress(path) else { return false }
        let made = Platform.Sockets.makeSocket(type: Platform.Sockets.stream)
        guard made >= 0 else { return false }
        Platform.Sockets.noSigPipe(socket: made)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(made, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        // Non-blocking once connected: a write's deadline holds only so. Blocking, a send after the socket said it had
        // room waited until every byte was taken: an endpoint that stopped reading held the node's look for ever.
        let flags = connected == 0 ? fcntl(made, F_GETFL) : -1
        let lines = EndpointControl.Lines(fd: made)
        let greetDeadline = Platform.Clock.steadyDate().addingTimeInterval(5)
        guard connected == 0, flags >= 0, fcntl(made, F_SETFL, flags | O_NONBLOCK) == 0, write(made, .hello(version: NodeLinks.controlVersion)),
              let first = lines.next(stopped: { self.isStopped }, idle: 5, deadline: greetDeadline), let answer = EndpointControl.FromEndpoint(line: first) else {
            Sys.close(made)
            return false
        }
        guard answer == .hello(version: NodeLinks.controlVersion) else {
            if case .mismatch = answer { store.needs(EndpointControl.mismatchWords) }
            Sys.close(made)
            return false
        }
        lock.withLock { fd = made }
        let thread = Thread { [self] in
            while let line = lines.next(stopped: { self.isStopped }) {
                guard let message = EndpointControl.FromEndpoint(line: line) else { break }
                take(message)
            }
            lock.withLock { fd = -1 }
            let now = Date()
            store.pinnedIDs.forEach { store.unlinked($0, now: now) }
            writing.withLock { Sys.close(made) }
        }
        thread.name = "endpoint-control-client"
        thread.start()
        return true
    }

    private func take(_ message: EndpointControl.FromEndpoint) {
        switch message {
        // The readers' state is the loopback page's panel's (contract D's adapter takes it from here).
        case .hello, .mismatch, .readersState: break
        case .relayWanted(let device, let relay): relays?.wanted(device: device, relay: relay)
        case .revoke(let relay): relays?.revoked(relay: relay)
        case .peerState(let state):
            let now = Date()
            let moved = lock.withLock { () -> Bool in
                defer { generation = state.generation }
                return generation != nil && generation != state.generation
            }
            // Under a new generation every old link is over: their rows go, and each next link brings its own.
            if moved { store.pinned(nil, now: now) }
            // Every state names all the pinned peers: a card of any other goes, here and across a reconnection.
            store.keep(only: state.pinned)
            guard let pin = NodePin(fingerprint: String(repeating: "0", count: 64), stableID: state.peer, name: state.name),
                  store.pin(pin, open: state.origin.map { $0 + "/" }, now: now) else { return }
            if state.reachable { store.linked(state.peer, now: now) } else { store.unlinked(state.peer, now: now) }
            if state.refused { store.refused(from: state.peer) }
        case .peerSummary(let id, let bytes):
            // Decoded again here: this node trusts the endpoint's bytes no more than a peer's. Kept only in the card of
            // the peer it names, and only while that peer has one.
            switch NodeSummary.decode(bytes) {
            case .success(let summary): store.took(summary, from: id)
            case .failure: store.refused(from: id)
            }
        }
    }

    private var isStopped: Bool { lock.withLock { stopped } }

    private func write(_ fd: Int32, _ message: EndpointControl.FromNode) -> Bool {
        SocketIO.write(fd, message.line + Data([0x0A]), within: 5)
    }

    /// Sends one message; false when there is no connection, or when the endpoint didn't take it within the write's
    /// deadline: then the connection ends (a line cut short is no line), and the next look connects again.
    @discardableResult
    public func send(_ message: EndpointControl.FromNode) -> Bool {
        writing.withLock {
            let open = lock.withLock { fd }
            guard open >= 0 else { return false }
            if write(open, message) { return true }
            _ = shutdown(open, Int32(SHUT_RDWR))
            return false
        }
    }

    public func stop() {
        // Under `lock`: the reading thread takes `fd` away there before it closes the descriptor.
        lock.withLock {
            stopped = true
            if fd >= 0 { _ = shutdown(fd, Int32(SHUT_RDWR)) }
        }
    }
}
