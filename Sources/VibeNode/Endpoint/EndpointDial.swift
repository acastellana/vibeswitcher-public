import Foundation
import VibeCore

/// What `vibeswitcher-endpoint` runs as, by its unit's `VS_ENDPOINT_MODE`: linuxhost's end (`NodeEndpoint`, with none
/// set), or a spoke's, which only dials (`dial`).
public enum EndpointMode: Equatable, Sendable {
    case accept
    case dial

    public static let variable = "VS_ENDPOINT_MODE"

    /// The mode `environment` names; any value but `dial` (an empty one too) refuses: the endpoint doesn't guess.
    public static func named(in environment: [String: String]) -> Result<EndpointMode, NodeEndpoint.Refusal> {
        guard let value = environment[variable] else { return .success(.accept) }
        guard value == "dial" else { return .failure(.init("\(variable) isn't `dial`, the one mode it names")) }
        return .success(.dial)
    }
}

/// A spoke's end of the two-node design, the body of `vibeswitcher-endpoint` in dial mode: a Linux node that dials the
/// one hub its trust file pins, as the Mac dials linuxhost. The same custody as linuxhost's endpoint (`NodeEndpoint`): the
/// node key in this account's own state folder, where the owner's account can't read or replace it; the public pin
/// line; the control socket, taken from the owner's account only and speaking the same protocol. The link is
/// `NodeLinkDialer`'s, its proofs signed here. It has no listener, no origin, no readers and no relay socket: nothing
/// connects to it but the owner's node.
public final class EndpointDial: @unchecked Sendable {
    public struct Config: Sendable {
        /// `VS_OWNER_UID`: the one account whose trust file is read and whose control connections are taken.
        public var ownerUID: uid_t
        /// `/var/lib/vibeswitcher-endpoint`: the key.
        public var stateFolder: String
        /// `/run/vibeswitcher-endpoint`: the pin line and the control socket.
        public var runFolder: String
        /// The trust file's root (`/`), and who must own it and its folders (root): the tests' seams.
        public var trustBase = "/"
        public var trustOwner: @Sendable (String, uid_t) -> uid_t = { $1 }
        /// Tailscale's `status` and `whois`, and who is at the other end of the control socket; the rest is linuxhost's.
        public var facts: EndpointFacts
        /// Connects to the hub and upgrades `/node`: TLS for the pinned name by this platform's own validation
        /// (`Platform.TLS`), to a Tailscale address only.
        public var connect: @Sendable (_ address: String, _ name: String, _ port: UInt16) -> Result<NodeLinkDialer.Dialed, NodeEndpoint.Refusal> = {
            MacDial.connect($0, $1, $2)
        }
        /// The hub's https port (its endpoint's origin).
        public var originPort: UInt16 = NodeLinks.originPort
        /// Whether anything dials at all: the kill switch (`NodeLinks.usersNode`). Off, the key, the pin line and the
        /// control socket are there as ever, and nothing is dialled. A scratch endpoint's tests turn it on.
        public var links = NodeLinks.usersNode
        /// How often the trust file, this machine's name and a live link are looked at again.
        public var recheckSeconds: TimeInterval = 30
        /// A test's change to the dialler (its backoff).
        var dialer: (@Sendable (inout NodeLinkDialer.Config) -> Void)?
        /// Each link's start and end and each refused dial, for the tests and the journal (nothing the hub sent is in it).
        public var onOutcome: (@Sendable (Outcome) -> Void)?

        public init(ownerUID: uid_t, stateFolder: String, runFolder: String, facts: EndpointFacts) {
            self.ownerUID = ownerUID
            self.stateFolder = stateFolder
            self.runFolder = runFolder
            self.facts = facts
        }
    }

    public enum Outcome: Equatable, Sendable {
        /// Both ends' proofs completed with this pinned peer: the link is up.
        case linked(peer: String)
        case unlinked(peer: String)
        /// A dial that didn't become a link, or nothing to dial: why.
        case refused(String)

        /// The journal's words.
        public var words: String {
            switch self {
            case .linked(let peer): return "linked to \(peer)"
            case .unlinked(let peer): return "the link to \(peer) ended"
            case .refused(let why): return "not linked: \(why)"
            }
        }
    }

    /// Why an endpoint in dial mode doesn't start with what it was handed at exec, or nil: systemd's socket variables,
    /// whatever they say, or a listening TCP socket among `descriptors`. A spoke has nothing to listen for, so one of
    /// either is linuxhost's unit, or another's socket.
    public static func inheritedRefusal(environment: [String: String] = ProcessInfo.processInfo.environment,
                                        descriptors: [Int32] = Array(0..<1024)) -> NodeEndpoint.Refusal? {
        if let passed = environment.keys.filter({ $0.hasPrefix("LISTEN_") }).min() {
            return .init("\(passed) is set: in dial mode it takes no socket from systemd")
        }
        if let fd = descriptors.first(where: { Platform.TCP.isListening($0) }) {
            return .init("descriptor \(fd) is a listening socket: in dial mode it takes none")
        }
        return nil
    }

    /// The link that is up, and what it brought.
    private struct Link {
        let peer: NodeLinkDialer.Pinned
        let since: Int
        var summary: Data?
        var refused = false
    }

    private let config: Config
    private let key: NodeKey
    private let trust: TrustReader
    private var dialer: NodeLinkDialer?

    /// Each read of the trust file with its applying, so an older read is never applied over a newer one.
    private let reading = NSLock()
    /// A look at this machine's name with the pin line's writing.
    private let publishing = NSLock()
    private var pinLine = ""
    /// Every message to the control connections, in the order their contents were taken (`NodeEndpoint.telling`). Taken
    /// before `lock`, never under it.
    private let telling = NSLock()

    private let lock = NSLock()
    private var policy: TrustFile?
    /// The link now, whatever the policy says meanwhile: it is the policy's peer's only while both say the same
    /// (`current`), so an ended policy shows no link, and no order of a look and a link leaves the state behind.
    private var link: Link?
    /// With no link: since when, and whether the last one ended on a refused summary.
    private var since = 0
    private var refused = false
    private var ownSummary: NodeSummary?
    private var controls: [ObjectIdentifier: NodeEndpoint.ControlConnection] = [:]
    private var controlListener: Int32 = -1

    private let wake = NSCondition()
    private var stopped = false
    private let accepting = DispatchGroup()
    private let running = DispatchGroup()

    /// Loads (or, the first time, makes) the node key, and refuses to start without one it can read.
    public init(_ config: Config) throws {
        self.config = config
        key = try NodeEndpoint.loadKey(in: config.stateFolder)
        trust = TrustReader(side: .linux, uid: config.ownerUID, base: config.trustBase, owner: config.trustOwner)
    }

    public var fingerprint: String { key.fingerprint }
    /// Whether the dialler runs at all: what the kill switch's test reads.
    var dials: Bool { dialer?.isStarted ?? false }

    // MARK: Start and stop

    /// Binds the control socket, reads the policy, and dials (unless links are off) on threads of its own until `stop`.
    public func start() throws {
        let fd = try NodeEndpoint.bindUnix(NodeEndpoint.controlName, in: config.runFolder, "the control socket")
        controlListener = fd
        var dial = NodeLinkDialer.Config(trust: trust, status: config.facts.status, whois: config.facts.whois, connect: config.connect, spki: key.spki,
                                         sign: { [key] in key.sign($0) }, summary: { [weak self] in self?.summaryNow }, store: Cards(self))
        dial.onlyPeer = true
        dial.originPort = config.originPort
        dial.now = config.facts.now
        dial.recheckSeconds = config.recheckSeconds
        dial.onAttempt = { [weak self] why in if let why { self?.config.onOutcome?(.refused(why)) } }
        config.dialer?(&dial)
        // Last: nothing but this endpoint's own switch lets it dial.
        dial.links = config.links
        let dialer = NodeLinkDialer(dial)
        self.dialer = dialer
        look()
        thread("endpoint-control", in: accepting) { [self] in takeControls(fd) }
        thread("endpoint-recheck") { [self] in
            while pause(config.recheckSeconds) { if look() { dialer.reload() } }
        }
        dialer.start()
    }

    /// Ends the link, every control connection and every thread of this endpoint's own.
    public func stop() {
        wake.withLock {
            stopped = true
            wake.broadcast()
        }
        dialer?.stop()
        accepting.wait()
        lock.withLock { Array(controls.values) }.forEach { $0.close() }
        if controlListener >= 0 { unlink(config.runFolder + "/" + NodeEndpoint.controlName) }
        _ = running.wait(timeout: .now() + NodeEndpoint.stopSeconds)
    }

    private var isStopped: Bool { wake.withLock { stopped } }

    /// The whole of `seconds`, whatever wakes the condition before; false once stopped.
    private func pause(_ seconds: TimeInterval) -> Bool {
        let due = Steady.now().addingTimeInterval(seconds)
        return wake.withLock {
            while !stopped, Steady.left(until: due) > 0 { Steady.wait(wake, seconds: Steady.left(until: due)) }
            return !stopped
        }
    }

    private func thread(_ name: String, in group: DispatchGroup? = nil, _ body: @escaping @Sendable () -> Void) {
        let group = group ?? running
        group.enter()
        let thread = Thread {
            body()
            group.leave()
        }
        thread.name = name
        thread.stackSize = 512 * 1024
        thread.start()
    }

    private func takeControls(_ listener: Int32) {
        while !isStopped {
            var watched = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
            guard poll(&watched, 1, 100) > 0 else { continue }
            let fd = Platform.Sockets.accept(listener)
            guard fd >= 0 else { continue }
            Platform.Sockets.noSigPipe(socket: fd)
            control(fd)
        }
        Sys.close(listener)
    }

    // MARK: The policy

    /// The trust file and this machine's name, looked at again: at start, every `recheckSeconds`, and at `reload`.
    /// Whether the policy changed.
    @discardableResult
    private func look() -> Bool {
        let changed = read()
        publishing.withLock {
            guard let own = Tailnet.ownNode(config.facts.status()),
                  let line = NodePin(fingerprint: key.fingerprint, stableID: own.stableID, name: own.name)?.line, line != pinLine else { return }
            pinLine = line
            NodeEndpoint.publish(pin: line, in: config.runFolder)
        }
        return changed
    }

    /// The trust file read and applied, and the node told when it changed. A file that can't be read, or whose
    /// generation fell, is no policy: no peer, and the link under the last one shows nowhere.
    @discardableResult
    private func read() -> Bool {
        let changed = reading.withLock { () -> Bool in
            let now = try? trust.read().get()
            return lock.withLock {
                guard now != policy else { return false }
                policy = now
                since = Int(config.facts.now().timeIntervalSince1970)
                refused = false
                return true
            }
        }
        // With the summary: a node drops every row it held under another generation.
        if changed { tell { $0 } }
        return changed
    }

    /// The link, while it is the one peer's under the policy's own generation. Under `lock`.
    private var current: Link? {
        guard let link, let policy, policy.peers == [link.peer.pin], policy.generation == link.peer.generation else { return nil }
        return link
    }

    /// Each pinned peer's state, as linuxhost's endpoint gives them, and the linked one's last summary. The one peer this
    /// endpoint dials has its origin. Under `lock`.
    private func report() -> (states: [EndpointControl.FromEndpoint], summary: [EndpointControl.FromEndpoint]) {
        let generation = policy?.generation ?? 0, peers = policy?.peers ?? [], up = current
        let states = peers.map { peer in
            EndpointControl.PeerState(generation: generation, peer: peer.stableID, name: peer.name, reachable: up != nil, since: up?.since ?? since,
                                      refused: up == nil && refused, pinned: peers.map(\.stableID),
                                      origin: peers.count == 1 ? NodeLinks.origin(name: peer.name, port: config.originPort) : nil)
        }
        let none = EndpointControl.PeerState(generation: generation, peer: "", name: "", reachable: false, since: since, refused: false)
        return ((states.isEmpty ? [none] : states).map { .peerState($0) },
                up.flatMap { link in link.summary.map { [.peerSummary(peer: link.peer.pin.stableID, $0)] } } ?? [])
    }

    private typealias Report = (states: [EndpointControl.FromEndpoint], summary: [EndpointControl.FromEndpoint])

    /// What `pick` takes of the report as it is when sent, to every greeted control connection.
    private func tell(_ pick: (Report) -> Report) {
        telling.withLock {
            let (now, open) = lock.withLock { (pick(report()), controls.values.filter(\.greeted)) }
            for connection in open { (now.states + now.summary).forEach { connection.send($0) } }
        }
    }

    // MARK: The link

    /// The dialler's cards: this endpoint, held weakly (it holds the dialler).
    private final class Cards: NodeLinkCards {
        private weak let endpoint: EndpointDial?
        init(_ endpoint: EndpointDial) { self.endpoint = endpoint }
        // The dialler has just read the file, and may link under it: the policy here is never older than that.
        func pinned(_ peer: NodeLinkDialer.Pinned?, open: String?, now: Date) { endpoint?.read() }
        func linked(_ peer: NodeLinkDialer.Pinned, now: Date) { endpoint?.linked(peer, now) }
        func took(_ summary: NodeSummary, from peer: NodeLinkDialer.Pinned) { endpoint?.took(summary.encoded) }
        func refused(from peer: NodeLinkDialer.Pinned) { endpoint?.tookNone() }
        func unlinked(_ peer: NodeLinkDialer.Pinned, now: Date) { endpoint?.unlinked(peer, now) }
    }

    private var summaryNow: NodeSummary? { lock.withLock { ownSummary } }

    private func linked(_ peer: NodeLinkDialer.Pinned, _ now: Date) {
        lock.withLock { link = Link(peer: peer, since: Int(now.timeIntervalSince1970)) }
        tell { ($0.states, []) }
        config.onOutcome?(.linked(peer: peer.pin.stableID))
    }

    /// The hub's summary, whole and in the closed schema (the link decoded it): the node masks it with its own masks.
    private func took(_ bytes: Data) {
        lock.withLock { link?.summary = bytes }
        tell { ([], $0.summary) }
    }

    private func tookNone() { lock.withLock { link?.refused = true } }

    private func unlinked(_ peer: NodeLinkDialer.Pinned, _ now: Date) {
        lock.withLock {
            if let current {
                since = Int(now.timeIntervalSince1970)
                refused = current.refused
            }
            link = nil
        }
        tell { ($0.states, []) }
        config.onOutcome?(.unlinked(peer: peer.pin.stableID))
    }

    // MARK: The control socket

    /// One control connection, as linuxhost's endpoint takes it: the owner's account only, `hello` first, the state and
    /// the hub's last summary, then the node's messages until one this build doesn't write, which closes it.
    private func control(_ fd: Int32) {
        guard let connection = NodeEndpoint.taken(fd, owner: config.ownerUID, peerUID: config.facts.peerUID, open: lock.withLock { controls.count }) else { return }
        lock.withLock { controls[ObjectIdentifier(connection)] = connection }
        thread("endpoint-control-writer") { connection.write() }
        thread("endpoint-control-connection") { [self] in
            let lines = EndpointControl.Lines(fd: fd)
            defer {
                connection.finish()
                lock.withLock { controls[ObjectIdentifier(connection)] = nil }
                Sys.close(fd)
            }
            guard NodeEndpoint.greets(connection, lines, stopped: { self.isStopped }) else { return }
            telling.withLock {
                let now = lock.withLock { () -> Report in
                    connection.greeted = true
                    return report()
                }
                (now.states + now.summary).forEach { connection.send($0) }
                connection.send(.readersState(noReaders))
            }
            while let line = lines.next(stopped: { self.isStopped }) {
                guard let message = EndpointControl.FromNode(line: line) else { return }
                switch message {
                case .hello: return
                case .ownSummary(let bytes):
                    // Re-validated here: the closed schema and its caps, in the one spelling.
                    guard case .success(let summary) = NodeSummary.decode(bytes) else { return }
                    lock.withLock { ownSummary = summary }
                    dialer?.changed()
                // Nobody reads from a spoke: there is nothing to close, and the same report says so.
                case .readsClose: telling.withLock { connection.send(.readersState(noReaders)) }
                case .reload:
                    look()
                    dialer?.reload()
                }
            }
        }
    }

    /// A spoke has no readers, whatever its trust file says of reads.
    private var noReaders: EndpointControl.ReadersReport { .init(reads: .off, generation: lock.withLock { policy?.generation ?? 0 }) }
}
