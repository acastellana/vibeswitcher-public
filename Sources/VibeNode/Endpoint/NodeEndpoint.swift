import Foundation
import VibeCore

/// Linuxhost's end of the two-node design, the body of `vibeswitcher-endpoint` (the design's "Linuxhost's end"; a spoke's
/// end is `EndpointDial`, which shares the key, the pin line and the control socket's rules with this one): the
/// node key, the reserved listener and every network-facing connection, the one admission order, the link's acceptor,
/// the turned-off hint and the control socket the user's node talks to. Blocking I/O, a thread per connection (at most
/// 32) with a deadline on every wait. Nothing a connection, a frame or a control message holds ends the process: it
/// closes that connection only.
public final class NodeEndpoint: @unchecked Sendable {
    public struct Config: Sendable {
        /// The listening socket systemd passed (`inheritedListener`); a scratch endpoint binds its own.
        public var listener: Int32
        /// `VS_OWNER_UID`: the one account whose trust file is read and whose control connections are taken.
        public var ownerUID: uid_t
        /// The Serve entry's public port (47832, or what `serve-history` records).
        public var originPort: UInt16 = NodeLinks.originPort
        /// `/var/lib/vibeswitcher-endpoint`: the key and the hint.
        public var stateFolder: String
        /// `/run/vibeswitcher-endpoint`: the pin line and the control socket.
        public var runFolder: String
        /// The trust file's root (`/`), and who must own it and its folders (root): the tests' seams.
        public var trustBase = "/"
        public var trustOwner: @Sendable (String, uid_t) -> uid_t = { $1 }
        public var facts: EndpointFacts
        /// Whether `/node` is taken at all: the kill switch (`NodeLinks.usersNode`); a scratch endpoint's tests turn it on.
        public var links = NodeLinks.usersNode
        /// Whether readers are admitted at all: the seamless reads switch (`SeamlessReads.usersNode`), false until
        /// contract E's flip. Off, a reader is refused at step 7 as under `reads off`, whatever the trust file says; a
        /// scratch endpoint's tests turn it on.
        public var reads = SeamlessReads.usersNode
        /// The paths step 4 classifies as the page's when there is no `web` folder: a test's, whose admitted asset
        /// requests then answer 404. With `web`, the page's own targets replace it (none when its folder is refused).
        public var manifest: Set<String> = []
        /// The endpoint's own page files (`EndpointPage.Folder.production` in `vibeswitcher-endpoint`; a test's scratch
        /// folder): read once at the start (`EndpointPage.load`), and served from what was read.
        public var web: EndpointPage.Folder?
        /// The request head's seconds, the handshake's, and how often the low-port rule, the trust file and a live link
        /// are looked at again.
        public var headSeconds: TimeInterval = 5
        public var handshakeSeconds: TimeInterval = NodeLinkRules.handshakeSeconds
        public var recheckSeconds: TimeInterval = 30
        /// How long an admitted reader's `/ws` is held, unanswered, for the node's relay stream: its relay id is good
        /// that long and once. With no stream by then it is answered "linuxhost's node isn't running". A test holds it
        /// for the hang guard to see a revocation end a reader still waiting.
        public var readerHoldSeconds: TimeInterval = 5
        /// How long one relayed message's write may wait for the other end (the browser, the node) to read it: past
        /// that the relay closes. Each direction holds at most one message at a time, so a slow end stalls its own
        /// stream, never grows a queue here.
        public var relayWriteSeconds: TimeInterval = 10
        /// Every connection's outcome, for the tests and the journal (nothing a client sent is in it).
        public var onOutcome: (@Sendable (Outcome) -> Void)?

        public init(listener: Int32, ownerUID: uid_t, stateFolder: String, runFolder: String, facts: EndpointFacts) {
            self.listener = listener
            self.ownerUID = ownerUID
            self.stateFolder = stateFolder
            self.runFolder = runFolder
            self.facts = facts
        }
    }

    /// How a connection on the Serve entry ended its admission.
    public struct Outcome: Equatable, Sendable {
        /// Where it was closed; nil: admitted (a link, after `ready`).
        public var closedAt: EndpointAdmission.Step?
        public var route: EndpointAdmission.Route?
        public var why: String
        /// A reader's device (its stable id), once step 6 named it; an admitted link's pinned peer.
        public var device: String? = nil
    }

    public struct Refusal: Error, Equatable, Sendable {
        public let why: String
        public init(_ why: String) { self.why = why }
    }

    public static let mostConnections = 32
    public static let mostIncompleteHeads = 8
    public static let mostPendingLinks = 2
    /// The most links admitted at once: one per pinned peer, and a trust file pins at most `TrustFile.mostPeers`.
    public static let mostLinks = TrustFile.mostPeers
    /// The readers' route budget: every connection the links, pending and admitted, can't need. Readers never starve
    /// a pinned peer's link.
    public static let mostReaders = mostConnections - mostPendingLinks - mostLinks
    public static let mostLookups = 4
    public static let mostHeadBytes = 8 * 1024
    /// The most a page file's answer takes to write (the largest is under 1 MiB).
    public static let pageSeconds: TimeInterval = 30
    public static let keyName = "node-key"
    public static let hintName = "serve-closed"
    public static let pinName = "pin"
    public static let controlName = "control.sock"
    /// The relay socket the user's node dials for each `relay.wanted`, beside the control socket.
    public static let relayName = "relay.sock"
    /// The most `relay.sock` connections still to name their relay, and what a browser's message and a node's may be.
    public static let mostNamingRelays = 8
    public static let mostFromBrowser = SocketLinkTransport.mostBytes
    public static let mostFromNode = NodeWire.maxLine
    static let mostNaming = 128
    /// A reader admitted at step 7 (its outcome; nothing is answered to it yet).
    public static let readerAdmittedWords = "admitted as a reader"
    /// What an admitted reader's `/ws` is told when no relay stream came for it, or the node's stream ended: the page
    /// shows it (its `bye`'s reason).
    public static let nodeDownWords = "linuxhost's node isn't running"
    /// A relayed reader's end by its browser.
    public static let readerClosedWords = "the reader closed it"
    /// Step 7's words for a reader the grant or a closing refuses.
    public static let readsOffWords = "reads are off"
    public static let blockedWords = "the device is blocked in the trust file"
    public static let stoppedWords = "the device stopped reading"

    /// The one descriptor systemd passed (`LISTEN_FDS=1`, for this process): a listening TCP socket bound to
    /// `127.0.0.1:847`, or why the endpoint doesn't start.
    public static func inheritedListener(environment: [String: String] = ProcessInfo.processInfo.environment, pid: pid_t = getpid(),
                                         fd: Int32 = 3, port: UInt16 = NodeLinks.backendPort) -> Result<Int32, Refusal> {
        guard environment["LISTEN_FDS"] == "1" else { return .failure(Refusal("systemd passed \(environment["LISTEN_FDS"] ?? "no") sockets, not exactly one")) }
        guard environment["LISTEN_PID"] == String(pid) else { return .failure(Refusal("the passed socket isn't for this process")) }
        guard Platform.TCP.isListening(fd) else { return .failure(Refusal("the passed descriptor isn't a listening TCP socket")) }
        guard Platform.TCP.localAddress(fd) == NodeLinks.backendAddress, Platform.TCP.localPort(fd) == port else {
            return .failure(Refusal("the passed socket isn't bound to \(NodeLinks.backendAddress):\(port)"))
        }
        return .success(fd)
    }

    private let config: Config
    private let key: NodeKey
    /// The endpoint's own page, as read at the start; nil: none (no `web`, or its folder refused: `pageRefusal`).
    private let page: EndpointPage?
    /// The exact targets handed to step 4 as the page's.
    private let manifest: Set<String>
    /// Why the `web` folder serves no page, or nil.
    public let pageRefusal: String?
    private let trust: TrustReader
    private let slots = EndpointAdmission.Slots(lookups: NodeEndpoint.mostLookups)
    public let hint: ServeHintStore
    private let lock = NSLock()
    private let wake = NSCondition()
    private var stopped = false
    /// The accept loops running (the listener's and the control socket's): `stop` returns once both have ended.
    private var loops = 0
    /// Every thread of this endpoint still running: `stop` waits for them (within `stopSeconds`). Under `threadEnds`, not
    /// `wake`: a thread's end isn't a reason for the recheck to look again.
    private var running = 0
    private let threadEnds = NSCondition()
    /// The connections still reading their PROXY header and request head, which `stop` shuts down so their reads end.
    private var admitting: Set<Int32> = []
    private var healthy = false
    /// The reads' order: each look takes a ticket with its reads (the port rule and the trust file, under `reading`),
    /// and a look whose reads are older than those already applied leaves health and policy alone. Without it, a
    /// look that read the file before a removal, then waited on `tailscale status`, put the removed pin back after
    /// the later look had taken it away (the blind check).
    private let reading = NSLock()
    private var tickets = 0
    private var applied = 0
    /// Every message to the control connections, in the order their contents were taken: a greeting's state and a
    /// later `tell` can't cross.
    private let telling = NSLock()
    /// The policy generation: every admission starts under one and ends if it moved.
    private var epoch = 0
    private var policy: TrustFile?
    private var pending: [ObjectIdentifier: SocketLinkTransport] = [:]
    /// The admitted links, one per pinned peer, by its stable id: a new link closes only the same peer's old one.
    private var live: [String: Live] = [:]
    /// Each pinned peer's state, in the trust file's order; one with no peer when none is pinned.
    private var states = [EndpointControl.PeerState(generation: 0, peer: "", name: "", reachable: false, since: 0, refused: false)]
    /// Each linked peer's last summary, by its stable id: gone with the policy it came under.
    private var peerSummaries: [String: Data] = [:]
    private var ownSummary: NodeSummary?
    private var controls: [ObjectIdentifier: ControlConnection] = [:]
    private var controlListener: Int32 = -1
    private var relayListener: Int32 = -1
    /// Each relay id a waiting reader's `relay.wanted` named, to that reader: taken out at its one use, or when the
    /// reader stops waiting.
    private var relays: [String: ObjectIdentifier] = [:]
    /// The `relay.sock` connections still to name their relay, which `stop` closes.
    private var naming: [ObjectIdentifier: SocketLinkTransport] = [:]
    private var pinLine = ""
    /// Whether readers are admitted, as the last look found it (`look`): checked again at each admission.
    private var grant = EndpointAdmission.ReaderGrant.closed(.notSetUp, why: "the endpoint hasn't looked at its trust file yet")
    /// Every reader's connection from its route's budget (step 5) to its end: pending (no device yet) or admitted.
    private var readers: [ObjectIdentifier: Reader] = [:]

    /// An admitted link: its session, the PROXY header's source it came from, and the pin it proved.
    private struct Live {
        let session: NodeLinkSession
        let source: ServeProof.Endpoint
        let peer: NodePin
    }

    /// The state of the pinned peer `id`, changed: its link went up or down. Under `lock`.
    private func change(_ id: String, reachable: Bool, refused: Bool = false) {
        guard let index = states.firstIndex(where: { $0.peer == id }) else { return }
        states[index].reachable = reachable
        states[index].refused = refused
        states[index].since = Int(config.facts.now().timeIntervalSince1970)
    }

    /// A reader's connection. Its thread owns the descriptor and takes it out of `readers` before closing it, so a
    /// revocation (`end`, under `lock`) only ever shuts down a descriptor that is still this connection's.
    private final class Reader {
        let fd: Int32
        /// Its device and name, once admitted.
        var device: String?
        var name: String?
        var admitted = false
        /// Why the endpoint ended it (a revocation, a changed policy, the stop): set before its shutdown.
        var ended: String?
        /// Its `/ws`'s relay: the id its `relay.wanted` named, the pipe's end that wakes its wait when the node's stream
        /// comes, that stream, and the browser's side once answered `101`. A revocation closes both sides.
        var relay: String?
        var wake: Int32 = -1
        var stream: SocketLinkTransport?
        var browser: SocketLinkTransport?

        init(fd: Int32) { self.fd = fd }
    }

    /// Loads (or, the first time, makes) the node key, and refuses to start without one it can read.
    public init(_ config: Config) throws {
        self.config = config
        key = try Self.loadKey(in: config.stateFolder)
        hint = ServeHintStore(path: config.stateFolder + "/" + Self.hintName)
        if let web = config.web {
            switch EndpointPage.load(web) {
            case .success(let loaded): (page, pageRefusal) = (loaded, nil)
            case .failure(let refusal): (page, pageRefusal) = (nil, refusal.why)
            }
            manifest = page?.targets ?? []
        } else {
            (page, pageRefusal, manifest) = (nil, nil, config.manifest)
        }
        trust = TrustReader(side: .linux, uid: config.ownerUID, base: config.trustBase, owner: config.trustOwner)
    }

    /// The node key in the state folder, made there the first time; refused when it isn't this account's alone
    /// (`NodeKeyFile`). `EndpointDial`'s too.
    static func loadKey(in stateFolder: String) throws -> NodeKey {
        switch NodeKeyFile.load(stateFolder + "/" + keyName) {
        case .success(let key): return key
        case .failure(let refusal): throw Refusal("the node key: \(refusal.why)")
        }
    }

    public var fingerprint: String { key.fingerprint }

    // MARK: Start and stop

    /// Binds the control socket, reads the policy, and serves on threads of its own until `stop`.
    public func start() throws {
        let fd = try Self.bindUnix(Self.controlName, in: config.runFolder, "the control socket")
        let relayFD: Int32
        do {
            relayFD = try Self.bindUnix(Self.relayName, in: config.runFolder, "the relay socket")
        } catch {
            Sys.close(fd)
            unlink(config.runFolder + "/" + Self.controlName)
            throw error
        }
        controlListener = fd
        relayListener = relayFD
        wake.lock()
        loops = 3
        wake.unlock()
        look()
        thread("endpoint-accept") { [self] in accepting(config.listener) { [self] in serve($0) } }
        thread("endpoint-control") { [self] in accepting(fd) { [self] in control($0) } }
        thread("endpoint-relay") { [self] in accepting(relayFD) { [self] in relay($0) } }
        thread("endpoint-recheck") { [self] in
            while true {
                // The whole interval, whatever wakes the condition before it ends; `stop` alone cuts it short.
                let due = Steady.now().addingTimeInterval(config.recheckSeconds)
                wake.lock()
                while !stopped, Steady.left(until: due) > 0 { Steady.wait(wake, seconds: Steady.left(until: due)) }
                let ended = stopped
                wake.unlock()
                if ended { return }
                look()
            }
        }
    }

    /// A Unix socket in the run folder, `0666`: any account connects, and only the owner's connections are taken (the
    /// peer's credentials). `EndpointDial`'s control socket too.
    static func bindUnix(_ name: String, in runFolder: String, _ what: String) throws -> Int32 {
        let path = runFolder + "/" + name
        unlink(path)
        guard let address = Platform.Sockets.unixAddress(path) else { throw Refusal("\(what)'s path is too long") }
        let fd = Platform.Sockets.makeSocket(type: Platform.Sockets.stream)
        guard fd >= 0 else { throw Refusal("no socket for \(what) (errno \(errno))") }
        let failed = Platform.Sockets.bindOwnerOnly(fd, to: address, path: path, mode: 0o666)
        guard failed == nil, chmod(path, 0o666) == 0, listen(fd, 16) == 0 else {
            Sys.close(fd)
            throw Refusal("\(what) can't be bound (errno \(errno))")
        }
        return fd
    }

    /// Ends every connection and thread, and returns once nothing of this endpoint accepts any more. The listener
    /// itself is its owner's (systemd's; a test's) and stays open: what queues on it meanwhile is the next endpoint's.
    public func stop() {
        wake.lock()
        stopped = true
        wake.broadcast()
        while loops > 0 { Steady.wait(wake, seconds: 0.2) }
        wake.unlock()
        let (sessions, waiting, open) = lock.withLock { () -> ([NodeLinkSession], [SocketLinkTransport], [ControlConnection]) in
            // Shut down, not closed: the connection's thread owns the descriptor and closes it once its read ends.
            admitting.forEach { _ = shutdown($0, Int32(SHUT_RDWR)) }
            readers.values.forEach { end($0, "the endpoint is stopping") }
            return (live.values.map(\.session), Array(pending.values) + Array(naming.values), Array(controls.values))
        }
        sessions.forEach { $0.close() }
        waiting.forEach { $0.close() }
        open.forEach { $0.close() }
        if controlListener >= 0 { unlink(config.runFolder + "/" + Self.controlName) }
        if relayListener >= 0 { unlink(config.runFolder + "/" + Self.relayName) }
        // The connections' threads end with their sockets; a lookup under way ends within the head's deadline.
        let deadline = Steady.now().addingTimeInterval(Self.stopSeconds)
        threadEnds.lock()
        while running > 0, Steady.left(until: deadline) > 0 { Steady.wait(threadEnds, seconds: Steady.left(until: deadline)) }
        threadEnds.unlock()
    }

    /// The longest `stop` waits for the endpoint's threads: past a lookup's and a head's deadline (5 s each).
    static let stopSeconds: TimeInterval = 12

    private var isStopped: Bool {
        wake.lock()
        defer { wake.unlock() }
        return stopped
    }

    private func thread(_ name: String, _ body: @escaping @Sendable () -> Void) {
        threadEnds.lock()
        running += 1
        threadEnds.unlock()
        let thread = Thread { [self] in
            body()
            threadEnds.lock()
            running -= 1
            threadEnds.broadcast()
            threadEnds.unlock()
        }
        thread.name = name
        thread.stackSize = 512 * 1024
        thread.start()
    }

    private func accepting(_ listener: Int32, _ handle: @escaping @Sendable (Int32) -> Void) {
        while !isStopped {
            var watched = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
            guard poll(&watched, 1, 100) > 0 else { continue }
            let fd = Platform.Sockets.accept(listener)
            guard fd >= 0 else { continue }
            Platform.Sockets.noSigPipe(socket: fd)
            handle(fd)
        }
        if listener == controlListener || listener == relayListener { Sys.close(listener) }
        wake.lock()
        loops -= 1
        wake.broadcast()
        wake.unlock()
    }

    // MARK: The policy

    /// The low-port rule, the trust file and the live link, looked at again: at start, every 30 s, and at `reload`.
    func look() {
        let (nowHealthy, read, ticket) = reading.withLock { () -> (Bool, TrustFile?, Int) in
            let start = config.facts.unprivilegedPortStart()
            tickets += 1
            return (start.map { $0 > Int(NodeLinks.backendPort) } ?? false, try? trust.read().get(), tickets)
        }
        let own = Tailnet.ownNode(config.facts.status())
        // The readers' grant under these reads, asked of Tailscale and the Serve record only while it is still open.
        // With the seamless reads switch off (until contract E's flip), closed as under `reads off`, whatever the file says.
        let decided = !config.reads ? EndpointAdmission.ReaderGrant.closed(.off, why: Self.readsOffWords)
            : EndpointAdmission.grant(trust: read, own: own, hintAllClosed: false, operator: config.facts.tailscaleOperator,
                                      route: { [config] in config.facts.route($0, config.originPort) },
                                      origin: { [config] in config.facts.origin(config.originPort) })
        var closing: [NodeLinkTransport] = []
        var ending: [NodeLinkSession] = []
        var pin: String?
        lock.lock()
        let current = ticket > applied
        if current {
            applied = ticket
            healthy = nowHealthy
        }
        // A file that can't be read, or whose generation fell, is no policy: everything admitted under the last ends.
        if !current {
            // Older reads than those applied: nothing of the policy or the health changes.
        } else if read != policy {
            policy = read
            epoch += 1
            closing = Array(pending.values)
            ending = live.values.map(\.session)
            live = [:]
            // The links under the last policy are over: their summaries go with them, and each next link brings its own.
            peerSummaries = [:]
            let since = Int(config.facts.now().timeIntervalSince1970), generation = read?.generation ?? 0
            let peers = read?.peers ?? []
            states = peers.map {
                .init(generation: generation, peer: $0.stableID, name: $0.name, reachable: false, since: since, refused: false, pinned: peers.map(\.stableID))
            }
            if states.isEmpty { states = [.init(generation: generation, peer: "", name: "", reachable: false, since: since, refused: false)] }
        } else if !nowHealthy {
            // The low-port rule fell: the live links and the pending ones end, and the node is told they're unreachable.
            closing = Array(pending.values)
            ending = live.values.map(\.session)
            live.keys.forEach { change($0, reachable: false) }
            live = [:]
        }
        if current {
            grant = decided
            sweepReaders()
        }
        if let own, let line = NodePin(fingerprint: key.fingerprint, stableID: own.stableID, name: own.name)?.line, line != pinLine {
            pinLine = line
            pin = line
        }
        let folded = current ? read?.hintFolded : nil
        lock.unlock()
        closing.forEach { $0.close() }
        ending.forEach { $0.close() }
        if let folded { _ = hint.prune(folded: folded) }
        if let pin { Self.publish(pin: pin, in: config.runFolder) }
        tellState()
        tellReaders()
        recheckLive()
    }

    // MARK: The readers

    /// Ends `reader` (a shutdown; its thread closes it), once, with `why`. Under `lock`.
    private func end(_ reader: Reader, _ why: String) {
        guard reader.ended == nil else { return }
        reader.ended = why
        _ = shutdown(reader.fd, Int32(SHUT_RDWR))
        // Its relay too: the browser's side (the same socket, shut down above), and the node's stream.
        reader.browser?.close()
        reader.stream?.close()
        if let relay = reader.relay { relays[relay] = nil }
    }

    /// After a look, under `lock`: with the grant closed or the low-port rule fallen, every reader ends, pending ones
    /// included; under a grant, each admitted reader its device's `block` line or the hint now closes.
    private func sweepReaders() {
        guard healthy, case .granted(let trust) = grant else {
            let why: String
            if case .closed(_, let words, _) = grant, healthy { why = words } else { why = "this machine lets an unprivileged account bind the backend's port" }
            readers.values.forEach { end($0, why) }
            return
        }
        for reader in readers.values where reader.admitted {
            guard let device = reader.device else { continue }
            if let why = EndpointAdmission.deviceRefusal(device, trust: trust, hintCloses: hint.closes(device)) { end(reader, why) }
        }
    }

    /// `reads.close` from the node: the hint first (it holds across a restart), then at once, every live reader of
    /// `device`, or with `off` every reader, pending admissions included. Never a link or a pin.
    private func closeReads(_ device: String?) {
        _ = hint.close(device.map { .device($0) } ?? .off)
        lock.withLock {
            for reader in readers.values {
                if let device {
                    if reader.admitted, reader.device == device { end(reader, NodeEndpoint.stoppedWords) }
                } else {
                    end(reader, "\(NodeEndpoint.readsOffWords): turned off from the page")
                }
            }
        }
        tellReaders()
    }

    /// The readers' state now. Under `lock`.
    private func readersReport() -> EndpointControl.ReadersReport {
        var report: EndpointControl.ReadersReport
        switch grant {
        // Granted, but with the low-port rule fallen every connection is refused: the origin's custody is in doubt.
        case .granted: report = .init(reads: hint.allClosed ? .off : healthy ? .on : .custody, generation: policy?.generation ?? 0)
        case .closed(let reads, _, let name): report = .init(reads: reads, operatorName: name, generation: policy?.generation ?? 0)
        }
        var reading: [String: String?] = [:]
        for reader in readers.values where reader.admitted && reader.ended == nil {
            if let device = reader.device { reading[device] = reader.name }
        }
        report.reading = reading.keys.sorted().map { .init(id: $0, name: reading[$0] ?? nil) }
        let hinted = hint.snapshot.entries.compactMap { entry -> String? in
            if case .device(let id) = entry.kind { return id }
            return nil
        }
        report.closed = Set((policy?.blocks ?? []) + hinted).sorted()
        return report
    }

    /// The readers' state to every greeted control connection, under `telling` as the peer's state is.
    private func tellReaders() {
        telling.withLock {
            let (report, open) = lock.withLock { (readersReport(), controls.values.filter(\.greeted)) }
            open.forEach { $0.send(.readersState(report)) }
        }
    }

    /// The pin line, public (`0644`), replaced whole. `EndpointDial`'s too.
    static func publish(pin line: String, in runFolder: String) {
        let path = runFolder + "/" + Self.pinName
        let temp = path + ".new"
        unlink(temp)
        let fd = open(temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return }
        let written = SocketIO.writeFile(fd, Data((line + "\n").utf8)) && fchmod(fd, 0o644) == 0 && fsync(fd) == 0
        Sys.close(fd)
        if written { rename(temp, path) } else { unlink(temp) }
    }

    /// Each live link's 30 s look: `status`, `whois`, the owner, tags, the route and its pin still hold, or it closes.
    private func recheckLive() {
        lock.withLock { live }.forEach { recheck($0.key, $0.value) }
    }

    private func recheck(_ id: String, _ current: Live) {
        let checked = slots.lookup(within: config.recheckSeconds) { identity(of: current.source) }
        var holds = false
        if case .success(let found)? = checked, found.peer.stableID == id, found.trust.peer(stableID: id) == current.peer { holds = true }
        guard !holds else { return }
        let ended = lock.withLock { () -> Bool in
            guard live[id]?.session === current.session else { return false }
            live[id] = nil
            change(id, reachable: false)
            return true
        }
        current.session.close()
        if ended { tellState() }
    }

    private struct Identity {
        var own: TailnetOwn
        var peer: TailnetLinkPeer
        var trust: TrustFile
        var epoch: Int
    }

    /// Step 6, of the PROXY header's `src`: untagged, the owner's login byte for byte, the device present in this
    /// machine's own `status`, the trust file's owner this machine's, and the one Serve entry with no operator, now.
    private func identity(of source: ServeProof.Endpoint) -> Result<Identity, Refusal> {
        let (trust, epoch) = lock.withLock { (policy, self.epoch) }
        guard let trust else { return .failure(Refusal("no trust file this endpoint can read")) }
        let status = config.facts.status()
        guard let own = Tailnet.ownNode(status) else { return .failure(Refusal("this machine's Tailscale status can't be read")) }
        guard trust.isOwner(id: own.userID, login: own.login) else { return .failure(Refusal("the trust file's owner isn't this machine's Tailscale owner")) }
        let peer = Tailnet.peer(whois: config.facts.whois(source.description))
        if let why = Tailnet.linkPeerRefusal(peer, own: own, status: status, now: config.facts.now()) { return .failure(Refusal(why)) }
        if case .notExact(let why) = config.facts.route(own.name, config.originPort) { return .failure(Refusal(why)) }
        guard let peer else { return .failure(Refusal("Tailscale names no device for this connection")) }
        return .success(Identity(own: own, peer: peer, trust: trust, epoch: epoch))
    }

    // MARK: Admission

    private func closed(_ fd: Int32, at step: EndpointAdmission.Step, _ why: String) { closed(fd, at: step, nil, why) }

    private func closed(_ fd: Int32, at step: EndpointAdmission.Step, _ route: EndpointAdmission.Route?, _ why: String) {
        Sys.close(fd)
        config.onOutcome?(Outcome(closedAt: step, route: route, why: why))
    }

    /// One connection on the Serve entry, on the accept thread through step 1, then on a thread of its own.
    private func serve(_ fd: Int32) {
        guard lock.withLock({ healthy }) else { return closed(fd, at: .health, "this machine lets an unprivileged account bind the backend's port") }
        // 1. Row: the daemon's own connection, by the kernel's table.
        guard let peerAddress = Platform.TCP.peerAddress(fd), let peerPort = Platform.TCP.peerPort(fd),
              let localAddress = Platform.TCP.localAddress(fd), let localPort = Platform.TCP.localPort(fd),
              ServeProof.proves(table: config.facts.table(), peer: .init(peerAddress, peerPort), backend: .init(localAddress, localPort)) else {
            return closed(fd, at: .row, "no single established row of uid 0 for this connection")
        }
        // 3's counts, taken here in the order the connections came: 32 connections, 8 of them with incomplete heads.
        guard slots.take("connections", atMost: Self.mostConnections) else { return closed(fd, at: .head, "too many connections") }
        guard slots.take("heads", atMost: Self.mostIncompleteHeads) else {
            slots.give("connections")
            return closed(fd, at: .head, "too many incomplete heads")
        }
        lock.withLock { _ = admitting.insert(fd) }
        thread("endpoint-connection") { [self] in
            admit(fd)
            slots.give("connections")
        }
    }

    private func admit(_ fd: Int32) {
        // 2 and 3. The first PROXY header and the request head, within 8 KiB and 5 s, among at most 8 incomplete heads.
        let deadline = Steady.now().addingTimeInterval(config.headSeconds)
        var bytes: [UInt8] = []
        var source: ServeProof.Endpoint?
        var head = HTTPHead()
        var limits = WebLimits()
        limits.maxHeaderBytes = Self.mostHeadBytes
        var request: WebRequest?
        var rest: [UInt8] = []
        var failure: (EndpointAdmission.Step, String)?
        reading: while request == nil {
            guard let chunk = SocketIO.read(fd, upTo: 4096, within: Steady.left(until: deadline)), !chunk.isEmpty else {
                failure = (source == nil ? .proxy : .head, "the request head didn't come whole in time")
                break
            }
            var fresh = chunk
            if source == nil {
                bytes.append(contentsOf: chunk)
                switch ProxyHeader.parse(bytes) {
                case .more: continue reading
                case .malformed:
                    failure = (.proxy, "no PROXY v2 header of a Tailscale address first")
                    break reading
                case .header(let from, let length):
                    source = from
                    fresh = Array(bytes[length...])
                }
            }
            switch head.take(fresh, limits: limits) {
            case .more: continue
            case .refused:
                failure = (.head, "not a request head this endpoint reads")
                break reading
            case .request(let got, let after):
                request = got
                rest = after
            }
        }
        slots.give("heads")
        // Before any close: `stop` shuts down only descriptors still in this set, never one closed and reused.
        let ending = lock.withLock { () -> Bool in
            admitting.remove(fd)
            return isStoppedUnlocked
        }
        if let failure { return closed(fd, at: failure.0, failure.1) }
        if ending { return closed(fd, at: .head, "the endpoint is stopping") }
        guard let request, let source else { return closed(fd, at: .head, "no request") }

        // 4. Classify, by the head alone.
        guard let route = EndpointAdmission.classify(request, manifest: manifest) else {
            return closed(fd, at: .classify, "neither the link nor a reader's request")
        }
        // 5. The route's budget, before any lookup.
        let budget = route == .link ? "links" : "readers"
        let most = route == .link ? Self.mostPendingLinks : Self.mostReaders
        guard slots.take(budget, atMost: most) else { return closed(fd, at: .budget, route, "the route's budget is taken") }
        // A link's slot is a pending one: given back when its proofs end, admitted or not.
        var held = true
        func release() {
            if held { slots.give(budget) }
            held = false
        }
        defer { release() }
        guard route == .link else { return reader(fd, request: request, source: source, route: route) }
        // 6. `whois` and `status`, at most four at once, the rest waiting within the head's own deadline.
        guard let looked = slots.lookup(within: config.headSeconds, { identity(of: source) }) else {
            return closed(fd, at: .budget, route, "no identity lookup came free in time")
        }
        guard case .success(let identity) = looked else {
            if case .failure(let refusal) = looked { return closed(fd, at: .identity, route, refusal.why) }
            return
        }
        // 7. The route's policy.
        guard config.links else { return closed(fd, at: .policy, route, "node links are off in this build") }
        guard let pinned = identity.trust.peer(stableID: identity.peer.stableID) else {
            return closed(fd, at: .policy, route, "the device isn't a pinned peer")
        }
        guard case .success(let wsKey) = WebSocketHandshake.key(of: request),
              SocketIO.write(fd, WebSocketHandshake.opening(key: wsKey, subprotocol: nil), within: config.headSeconds) else {
            return closed(fd, at: .policy, route, "not a WebSocket upgrade this endpoint answers")
        }
        link(fd, rest: rest, source: source, identity: identity, pinned: pinned, proved: release)
    }

    /// A reader's steps 6 and 7, then (admitted) what it gets: an asset, the endpoint's own page file (T3c), and `/ws`
    /// is relayed to the user's node (`relayed`). From its budget to its end it is in `readers`, where a closing or a
    /// changed policy ends it at once, its relay with it, and the node is told (`revoke`, after the browser's side is closed).
    private func reader(_ fd: Int32, request: WebRequest, source: ServeProof.Endpoint, route: EndpointAdmission.Route) {
        let me = Reader(fd: fd)
        let key = ObjectIdentifier(me)
        let registered = lock.withLock { () -> Bool in
            guard !isStoppedUnlocked else { return false }
            readers[key] = me
            return true
        }
        guard registered else { return closed(fd, at: .head, route, "the endpoint is stopping") }
        let ending = readerSteps(me, request: request, source: source, route: route)
        let (ended, wasAdmitted, relay) = lock.withLock { () -> (String?, Bool, String?) in
            readers[key] = nil
            if let relay = me.relay { relays[relay] = nil }
            return (me.ended, me.admitted, me.relay)
        }
        Sys.close(fd)
        // Informational: a revoked relay's browser side is closed already (above, and at the revocation's shutdown).
        if ended != nil, let relay { tell(.revoke(relay: relay)) }
        if let ending {
            // A reader ended by a revocation says so, whatever its own steps were doing when it came.
            let why = ending.closedAt == .reader ? ended ?? ending.why : ending.why
            config.onOutcome?(Outcome(closedAt: ending.closedAt, route: route, why: why, device: ending.device))
        }
        if wasAdmitted { tellReaders() }
    }

    /// Steps 6 and 7 for a reader, and its admission; the outcome its end records (nil: none after the admission's).
    private func readerSteps(_ me: Reader, request: WebRequest, source: ServeProof.Endpoint, route: EndpointAdmission.Route) -> Outcome? {
        // 6. `whois` and `status`, at most four at once, the rest waiting within the head's own deadline.
        guard let looked = slots.lookup(within: config.headSeconds, { identity(of: source) }) else {
            return Outcome(closedAt: .budget, route: route, why: "no identity lookup came free in time")
        }
        let identity: Identity
        switch looked {
        case .failure(let refusal): return Outcome(closedAt: .identity, route: route, why: refusal.why)
        case .success(let found): identity = found
        }
        let device = identity.peer.stableID
        func refused(_ why: String) -> Outcome { Outcome(closedAt: .policy, route: route, why: why, device: device) }
        // 7. The reader's policy: its own page's request, the grant (step 6 has just proved the owner, the Serve entry
        // and no operator), then its device.
        if let why = EndpointAdmission.readerRefusal(request, route: route, name: identity.own.name, port: config.originPort) { return refused(why) }
        guard config.reads else { return refused(Self.readsOffWords) }
        let decided = EndpointAdmission.grant(trust: identity.trust, own: identity.own, hintAllClosed: hint.allClosed, operator: { .none },
                                              route: { _ in .exact }, origin: { [config] in config.facts.origin(config.originPort) })
        guard case .granted(let trust) = decided else {
            if case .closed(_, let why, _) = decided { return refused(why) }
            return refused(Self.readsOffWords)
        }
        if let why = EndpointAdmission.deviceRefusal(device, trust: trust, hintCloses: hint.closes(device)) { return refused(why) }
        // Admitted under the lock, against everything that can have moved since: a closing of this connection, the
        // policy, the last look's grant, the hint, the stop.
        let refusal = lock.withLock { () -> String? in
            if let ended = me.ended { return ended }
            guard epoch == identity.epoch else { return "the policy changed" }
            guard !isStoppedUnlocked else { return "the endpoint is stopping" }
            if case .closed(_, let why, _) = grant { return why }
            guard healthy else { return "this machine lets an unprivileged account bind the backend's port" }
            if hint.allClosed { return "\(Self.readsOffWords): turned off from the page" }
            if hint.closes(device) { return Self.stoppedWords }
            me.device = device
            me.name = identity.peer.name
            me.admitted = true
            return nil
        }
        if let refusal { return refused(refusal) }
        config.onOutcome?(Outcome(closedAt: nil, route: route, why: Self.readerAdmittedWords, device: device))
        tellReaders()
        guard route == .readerSocket else {
            // The endpoint's own page file, from what it read at its start, never the node's: the file, or 404 for a
            // worker's script; each with the page's headers. A revocation meanwhile shuts the connection, and the write ends.
            _ = SocketIO.write(me.fd, page?.answer(request) ?? EndpointPage.notFound, within: Self.pageSeconds)
            return nil
        }
        return Outcome(closedAt: .reader, route: route, why: relayed(me, request: request, device: device), device: device)
    }

    // MARK: The relay

    /// One message to every greeted control connection, in order with the other tells.
    private func tell(_ message: EndpointControl.FromEndpoint) {
        telling.withLock {
            let open = lock.withLock { controls.values.filter(\.greeted) }
            open.forEach { $0.send(message) }
        }
    }

    /// An admitted reader's `/ws`: `relay.wanted` to the node, then held unanswered until the node's stream names its
    /// relay on `relay.sock` (`relay`), at most `readerHoldSeconds`; then `101` and the frames pumped both ways until
    /// either end, or a revocation, ends them. With no stream in time, or when the node's stream ends, the browser is
    /// told "linuxhost's node isn't running". Why it ended.
    private func relayed(_ me: Reader, request: WebRequest, device: String) -> String {
        guard case .success(let key) = WebSocketHandshake.key(of: request) else { return "not a WebSocket upgrade this endpoint answers" }
        var pipeEnds: [Int32] = [-1, -1]
        guard Sys.pipeClosedOnExec(&pipeEnds) == 0 else { return "no pipe to wait on (errno \(errno))" }
        _ = fcntl(pipeEnds[1], F_SETFL, fcntl(pipeEnds[1], F_GETFL) | O_NONBLOCK)
        defer {
            Sys.close(pipeEnds[0])
            Sys.close(pipeEnds[1])
        }
        let id = EndpointControl.relayID()
        let wanted = lock.withLock { () -> String? in
            if let ended = me.ended { return ended }
            me.relay = id
            me.wake = pipeEnds[1]
            relays[id] = ObjectIdentifier(me)
            return nil
        }
        if let ended = wanted { return ended }
        tell(.relayWanted(device: device, relay: id))
        // Held: bytes the browser sends before its `101` are dropped; its end, or the endpoint's shutdown of it, ends
        // the wait, as the node's stream does (its pipe).
        let deadline = Steady.now().addingTimeInterval(config.readerHoldSeconds)
        var browserGone = false
        waiting: while Steady.left(until: deadline) > 0 {
            if lock.withLock({ me.ended != nil || me.stream != nil }) { break }
            var watched = [pollfd(fd: me.fd, events: Int16(POLLIN), revents: 0), pollfd(fd: pipeEnds[0], events: Int16(POLLIN), revents: 0)]
            let ready = poll(&watched, 2, Int32(min(Steady.left(until: deadline), 1) * 1000))
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            if watched[1].revents != 0 {
                var drained = [UInt8](repeating: 0, count: 16)
                _ = Foundation.read(pipeEnds[0], &drained, drained.count)
            }
            if watched[0].revents & Int16(POLLNVAL | POLLERR) != 0 { break }
            if watched[0].revents != 0 {
                var dropped = [UInt8](repeating: 0, count: 4096)
                let got = Foundation.read(me.fd, &dropped, dropped.count)
                if got < 0, errno == EINTR || errno == EAGAIN { continue }
                if got <= 0 {
                    browserGone = true
                    break waiting
                }
            }
        }
        // The id's one use is over, whatever came: a stream naming it later is refused.
        let (stream, ended) = lock.withLock { () -> (SocketLinkTransport?, String?) in
            relays[id] = nil
            me.wake = -1
            return (me.stream, me.ended)
        }
        if let ended {
            stream?.close()
            return ended
        }
        if browserGone {
            stream?.close()
            return Self.readerClosedWords
        }
        let opening = WebSocketHandshake.opening(key: key, subprotocol: nil)
        guard let stream else {
            // No stream in time: the page is told why, then closed.
            let bye = WebSocketFrame.encode(.text, NodeWebListener.bye(code: "node-down", reason: Self.nodeDownWords))
            _ = SocketIO.write(me.fd, opening + bye + WebSocketFrame.close(code: WebSocketClose.goingAway, reason: "node-down"), within: config.headSeconds)
            return Self.nodeDownWords
        }
        let browserFD = fcntl(me.fd, F_DUPFD_CLOEXEC, 0)
        guard browserFD >= 0 else {
            stream.close()
            return "no descriptor for the browser's side (errno \(errno))"
        }
        let browser = SocketLinkTransport(fd: browserFD, client: false, receiving: Self.mostFromBrowser, sending: Self.mostFromNode,
                                          writeSeconds: config.relayWriteSeconds)
        let answered = lock.withLock { () -> String? in
            if let ended = me.ended { return ended }
            me.browser = browser
            return nil
        }
        if let answered {
            stream.close()
            browser.close()
            return answered
        }
        guard SocketIO.write(me.fd, opening, within: config.headSeconds) else {
            stream.close()
            browser.close()
            return Self.readerClosedWords
        }
        return pump(me, browser: browser, stream: stream)
    }

    /// The frames both ways, one message at a time each way: the browser's to the node on this thread, the node's to the
    /// browser on another. Text only: a binary frame, a close frame, a fragment or a message past its direction's cap
    /// ends both. Why it ended: the side that ended first (the node's: the page is told it isn't running).
    private func pump(_ me: Reader, browser: SocketLinkTransport, stream: SocketLinkTransport) -> String {
        let done = DispatchSemaphore(value: 0)
        let first = FirstEnd()
        thread("endpoint-relay-out") { [self] in
            defer { done.signal() }
            outward: while true {
                switch stream.receive(within: 5) {
                case .frame(.text(let text)):
                    // Never after a revocation: its shutdown came first, or this write fails on the shut socket.
                    if lock.withLock({ me.ended != nil }) { break outward }
                    if !browser.send(.text(text)) {
                        first.claim(node: false)
                        break outward
                    }
                case .frame(.binary):
                    first.claim(node: true)
                    break outward
                case .timedOut: if lock.withLock({ me.ended != nil }) { break outward }
                case .closed:
                    first.claim(node: true)
                    break outward
                }
            }
            stream.close()
            // The node's stream ended first (not the browser, not a revocation): the page is told why, then closed.
            if first.node == true, lock.withLock({ me.ended == nil }) {
                _ = browser.send(.text(String(decoding: NodeWebListener.bye(code: "node-down", reason: Self.nodeDownWords), as: UTF8.self)))
            }
            browser.close()
        }
        inward: while true {
            switch browser.receive(within: 5) {
            case .frame(.text(let text)):
                if !stream.send(.text(text)) {
                    first.claim(node: true)
                    break inward
                }
            case .frame(.binary), .closed:
                first.claim(node: false)
                break inward
            case .timedOut: if lock.withLock({ me.ended != nil }) { break inward }
            }
        }
        // The browser's side ended (or the node's, seen writing to it): the node's stream ends with it. When the node's
        // ended first, the other thread tells the page before closing the browser's side.
        stream.close()
        if first.node != true { browser.close() }
        _ = done.wait(timeout: .now() + Self.stopSeconds)
        browser.close()
        return first.node == true ? Self.nodeDownWords : Self.readerClosedWords
    }

    /// Which side of a relay ended first, across its two threads.
    private final class FirstEnd: @unchecked Sendable {
        private let lock = NSLock()
        private var side: Bool?
        func claim(node: Bool) { lock.withLock { if side == nil { side = node } } }
        /// True: the node's; false: the browser's; nil: neither yet (a revocation's or the stop's).
        var node: Bool? { lock.withLock { side } }
    }

    /// One `relay.sock` connection: the owner's account only (the socket's own credentials, as the control socket),
    /// at most `mostNamingRelays` naming at once, its first message naming a relay a waiting reader's `relay.wanted`
    /// gave, within the head's seconds. Anything else closes it.
    private func relay(_ fd: Int32) {
        guard config.facts.peerUID(fd) == config.ownerUID else {
            Sys.close(fd)
            return
        }
        // The descriptor is the transport's from here: closed with it.
        // Its naming is all it may send until a reader takes it: at most `mostNaming` bytes.
        let stream = SocketLinkTransport(fd: fd, client: false, receiving: Self.mostNaming, sending: Self.mostFromBrowser,
                                         writeSeconds: config.relayWriteSeconds)
        let id = ObjectIdentifier(stream)
        let taken = lock.withLock { () -> Bool in
            guard !isStoppedUnlocked, naming.count < Self.mostNamingRelays else { return false }
            naming[id] = stream
            return true
        }
        guard taken else { return stream.close() }
        thread("endpoint-relay-naming") { [self] in
            let first = stream.receive(within: config.headSeconds)
            let attached = lock.withLock { () -> Bool in
                naming[id] = nil
                guard !isStoppedUnlocked, case .frame(.text(let text)) = first, let relay = EndpointControl.relayNamed(text),
                      let key = relays.removeValue(forKey: relay), let reader = readers[key], reader.relay == relay, reader.ended == nil,
                      reader.stream == nil, reader.wake >= 0 else { return false }
                stream.widen(receiving: Self.mostFromNode)
                reader.stream = stream
                // Under the lock: the waiting reader closes its pipe only after it has let go of `wake` here.
                var byte: UInt8 = 1
                _ = Foundation.write(reader.wake, &byte, 1)
                return true
            }
            if !attached { stream.close() }
        }
    }

    /// The link's proofs, then its frames, on the connection's thread.
    private func link(_ fd: Int32, rest: [UInt8], source: ServeProof.Endpoint, identity: Identity, pinned: NodePin, proved: () -> Void) {
        let transport = SocketLinkTransport(fd: fd, client: false, rest: rest)
        let id = ObjectIdentifier(transport)
        let peer = pinned.stableID
        let refusal = lock.withLock { () -> String? in
            guard epoch == identity.epoch else { return "the policy changed" }
            // Stopped: `stop` has taken the pending links already, so this one would wait out its proofs' deadline.
            guard !isStoppedUnlocked else { return "the endpoint is stopping" }
            pending[id] = transport
            return nil
        }
        if let refusal {
            transport.close()
            config.onOutcome?(Outcome(closedAt: .handshake, route: .link, why: refusal))
            return
        }
        let proofs = NodeLinkHandshake.accept(
            over: transport, key: key, origin: NodeLinks.origin(name: identity.own.name, port: config.originPort), ownStableID: identity.own.stableID,
            pinned: pinned, deadline: Steady.now().addingTimeInterval(config.handshakeSeconds),
            stillCurrent: { [self] in lock.withLock { epoch == identity.epoch } })
        let session = NodeLinkSession(transport: transport)
        defer { proved() }
        // A new admitted link closes the same peer's old one, whose frames stop counting; another peer's stays. One per
        // pinned peer, so never more than `mostLinks`.
        let (admitted, old, summary) = lock.withLock { () -> (Bool, NodeLinkSession?, NodeSummary?) in
            pending[id] = nil
            guard proofs, epoch == identity.epoch, healthy, !isStoppedUnlocked, live[peer] != nil || live.count < Self.mostLinks else {
                return (false, nil, nil)
            }
            let old = live[peer]?.session
            live[peer] = Live(session: session, source: source, peer: pinned)
            change(peer, reachable: true)
            return (true, old, ownSummary)
        }
        guard admitted else {
            transport.close()
            config.onOutcome?(Outcome(closedAt: .handshake, route: .link, why: "the link's proofs didn't complete"))
            return
        }
        old?.close()
        // The slot a pending link held is free from here: the admitted link is counted by `live`.
        proved()
        config.onOutcome?(Outcome(closedAt: nil, route: .link, why: "linked", device: peer))
        tellState()
        if let summary { session.offer(summary) }
        var refused = false
        session.run { [self] taken in
            switch taken {
            case .success(let summary):
                let bytes = summary.encoded
                // Kept and sent under `telling`: a link that ended meanwhile sends nothing after its state.
                telling.withLock {
                    let open = lock.withLock { () -> [ControlConnection] in
                        guard live[peer]?.session === session else { return [] }
                        peerSummaries[peer] = bytes
                        return controls.values.filter(\.greeted)
                    }
                    open.forEach { $0.send(.peerSummary(peer: peer, bytes)) }
                }
            case .failure:
                refused = true
            }
        }
        let ended = lock.withLock { () -> Bool in
            guard live[peer]?.session === session else { return false }
            live[peer] = nil
            change(peer, reachable: false, refused: refused)
            return true
        }
        if ended { tellState() }
    }

    private var isStoppedUnlocked: Bool { stopped }

    // MARK: The control socket

    /// How long one message to a control connection may wait for its node to read it, on that connection's own
    /// writer: a node reads its control socket on a thread of its own that does nothing else (`EndpointControlClient`),
    /// so only a node that stopped reading misses it. Past it the connection is closed, and its node is told nothing
    /// more until it connects and greets again. It costs that connection alone: no other waits on it.
    static let controlWriteSeconds: TimeInterval = 1
    /// The most a control connection's messages not yet written may hold: the greeting's burst at its largest (`hello`,
    /// a state and a summary for each of `mostLinks` pinned peers, and the readers' report, each line at most 64 KiB:
    /// about `mostLinks` lines' worth) with two lines' room over it for what is told meanwhile. One more closes the
    /// connection: a node that reads, but slower than it is told, is dropped, never queued for without bound.
    static let controlQueueBytes = (mostLinks + 2) * EndpointControl.mostBytes

    /// A control connection. `send` only queues (under the connection's own lock, never the socket's), so `telling`
    /// is held for no write and one slow connection delays no other; the connection's writer (`write`, a thread of its
    /// own) writes the queue in order, each message within `controlWriteSeconds` on the non-blocking descriptor
    /// (`control`). A message missed, or a queue past `controlQueueBytes`, closes it (`close`). Before, every send was
    /// a blocking write under `telling`, and a connection that greeted and stopped reading held it for ever (the relay's
    /// audit, F2). The descriptor is the connection's reading thread's: it closes it once the writer has ended (`finish`).
    /// Internal for EndpointControlTests' greeting case, which queues on one with no writer running.
    final class ControlConnection: @unchecked Sendable {
        let fd: Int32
        private let condition = NSCondition()
        private var outbox: [Data] = []
        private var queued = 0
        /// False once closed: nothing more is queued or written.
        private var open = true
        /// Set by `finish`: nothing more is queued; the writer writes what is, within one deadline, and ends.
        private var finishing = false
        private var writerEnded = false
        var greeted = false

        init(fd: Int32) { self.fd = fd }

        func send(_ message: EndpointControl.FromEndpoint) {
            let line = message.line + Data([0x0A])
            condition.withLock {
                guard open, !finishing else { return }
                guard queued + line.count <= NodeEndpoint.controlQueueBytes else { return closeLocked() }
                outbox.append(line)
                queued += line.count
                condition.broadcast()
            }
        }

        /// At once: the queue dropped, the socket shut down both ways (its reading thread then ends).
        func close() { condition.withLock { closeLocked() } }

        private func closeLocked() {
            open = false
            outbox.removeAll()
            queued = 0
            // Once the writer has ended, the reading thread may have closed the descriptor (its number perhaps another's
            // now): it is past needing a shutdown.
            if !writerEnded { _ = shutdown(fd, Int32(SHUT_RDWR)) }
            condition.broadcast()
        }

        /// The writer, on a thread of its own until the connection is closed or finished.
        func write() {
            var flushBy: Date?
            while true {
                condition.lock()
                while open, outbox.isEmpty, !finishing { condition.wait() }
                guard open, let line = outbox.first else {
                    writerEnded = true
                    condition.broadcast()
                    condition.unlock()
                    return
                }
                if finishing, flushBy == nil { flushBy = Steady.now().addingTimeInterval(NodeEndpoint.controlWriteSeconds) }
                condition.unlock()
                let within = flushBy.map { Steady.left(until: $0) } ?? NodeEndpoint.controlWriteSeconds
                let sent = within > 0 && SocketIO.write(fd, line, within: within)
                condition.withLock {
                    guard open else { return }
                    if sent {
                        outbox.removeFirst()
                        queued -= line.count
                    } else {
                        closeLocked()
                    }
                }
            }
        }

        /// The reading thread's end: what is queued (a `mismatch`) written within one more deadline, then the writer
        /// waited for, so the descriptor is closed after its last write.
        func finish() {
            condition.withLock {
                finishing = true
                condition.broadcast()
                while !writerEnded { condition.wait() }
            }
        }
    }

    /// Every pinned peer's state as it is when sent: taken under `telling`, so the last states a node hears are the newest.
    private func tellState() {
        telling.withLock {
            let (current, open) = lock.withLock { (states, controls.values.filter(\.greeted)) }
            for connection in open { current.forEach { connection.send(.peerState($0)) } }
        }
    }

    /// The most control connections at once.
    static let mostControls = 8

    /// `fd` as a control connection, or nil (closed): only the owner's account, by the socket's own credentials, and at
    /// most `mostControls` (`open` are already). `EndpointDial`'s too.
    static func taken(_ fd: Int32, owner: uid_t, peerUID: (Int32) -> uid_t?, open: Int) -> ControlConnection? {
        // Non-blocking, or not taken: a write's deadline holds only so (`ControlConnection`).
        guard peerUID(fd) == owner, open < mostControls, case let flags = fcntl(fd, F_GETFL), flags >= 0,
              fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
            Sys.close(fd)
            return nil
        }
        return ControlConnection(fd: fd)
    }

    /// Whether the connection's first line is a `hello` of this protocol's version, answered with this end's; another
    /// version is told so, and anything else ends it. `EndpointDial`'s too.
    static func greets(_ connection: ControlConnection, _ lines: EndpointControl.Lines, stopped: () -> Bool) -> Bool {
        let deadline = Platform.Clock.steadyDate().addingTimeInterval(5)
        guard let first = lines.next(stopped: stopped, deadline: deadline), case .hello(let version)? = EndpointControl.FromNode(line: first) else { return false }
        let same = version == NodeLinks.controlVersion
        connection.send(same ? .hello(version: version) : .mismatch(version: NodeLinks.controlVersion))
        return same
    }

    /// One control connection: the owner's account only, by the socket's own credentials; `hello` first; then the
    /// node's messages until one this build doesn't write, which closes it.
    private func control(_ fd: Int32) {
        guard let connection = Self.taken(fd, owner: config.ownerUID, peerUID: config.facts.peerUID, open: lock.withLock { controls.count }) else { return }
        lock.withLock { controls[ObjectIdentifier(connection)] = connection }
        thread("endpoint-control-writer") { connection.write() }
        thread("endpoint-control-connection") { [self] in
            let lines = EndpointControl.Lines(fd: fd)
            // Its slot is held until its writer has ended: a connection's two threads count against the cap of 8.
            defer {
                connection.finish()
                lock.withLock { controls[ObjectIdentifier(connection)] = nil }
                Sys.close(fd)
            }
            guard Self.greets(connection, lines, stopped: { self.isStopped }) else { return }
            // Greeted and sent under `telling`: no `tell` taken before this state can reach the node after it.
            telling.withLock {
                let (current, summaries, readers) = lock.withLock { () -> ([EndpointControl.PeerState], [(String, Data)], EndpointControl.ReadersReport) in
                    connection.greeted = true
                    return (states, states.compactMap { state in peerSummaries[state.peer].map { (state.peer, $0) } }, readersReport())
                }
                current.forEach { connection.send(.peerState($0)) }
                summaries.forEach { connection.send(.peerSummary(peer: $0.0, $0.1)) }
                connection.send(.readersState(readers))
            }
            while let line = lines.next(stopped: { self.isStopped }) {
                guard let message = EndpointControl.FromNode(line: line) else { return }
                switch message {
                case .hello: return
                case .ownSummary(let bytes):
                    // Re-validated here: the closed schema and its caps, in the one spelling.
                    guard case .success(let summary) = NodeSummary.decode(bytes) else { return }
                    let sessions = lock.withLock { () -> [NodeLinkSession] in
                        ownSummary = summary
                        return live.values.map(\.session)
                    }
                    sessions.forEach { $0.offer(summary) }
                case .readsClose(let device):
                    closeReads(device)
                case .reload:
                    look()
                }
            }
        }
    }
}

extension SocketIO {
    /// All of `bytes` to a file's descriptor.
    static func writeFile(_ fd: Int32, _ bytes: Data) -> Bool {
        var sent = 0
        let all = [UInt8](bytes)
        while sent < all.count {
            let wrote = all[sent...].withUnsafeBytes { Foundation.write(fd, $0.baseAddress, $0.count) }
            if wrote < 0, errno == EINTR { continue }
            guard wrote > 0 else { return false }
            sent += wrote
        }
        return true
    }
}
