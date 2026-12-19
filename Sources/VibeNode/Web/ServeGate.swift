import Foundation
import VibeCore

/// Who turns the serve gate on or off, blocks a device or lets it back: the terminal (`vibeswitcher web --tailnet`, the
/// user's voice, its typed code) or the loopback page (the machine's own browser, acting). There is no reader's case:
/// a serve connection holds no `ServeVoice`, so no reader changes who may read (I1, I5).
public enum ServeVoice: Sendable, Equatable {
    case terminal
    case loopbackPage
}

/// A serve reader's device, as the root-only `tailscale` names it: `whois` of the daemon's PROXY `src`, checked against
/// this machine's own `status --json` (`Tailnet.reader`).
public struct ServeIdentity: Equatable, Sendable {
    /// This machine's owner: Tailscale's numeric user id.
    public var owner: Int
    /// This machine's stable node id.
    public var selfID: String
    /// The reader's device: one of the machine's eligible peers (its own login, untagged, not shared in, unexpired).
    public var device: TailnetPeer

    public init(owner: Int, selfID: String, device: TailnetPeer) {
        self.owner = owner
        self.selfID = selfID
        self.device = device
    }
}

/// Who may read, as the gate holds it: the owner it is bound to (Tailscale's numeric user id) and the devices the user
/// kept, by stable id.
public struct ServeGrant: Equatable, Sendable {
    public var owner: Int
    public var kept: Set<String>

    public init(owner: Int, kept: Set<String>) {
        self.owner = owner
        self.kept = kept
    }
}

/// Where a gate's grant comes from at the host's start: the one seam for it. Today `closed` (nothing until
/// `vibeswitcher web --tailnet`, I5); later a durable source the uid can't forge (a design of its own), never a file the
/// uid can write.
public struct ServeGrantSource: Sendable {
    public var start: @Sendable () -> ServeGrant?

    public init(start: @escaping @Sendable () -> ServeGrant?) {
        self.start = start
    }

    /// Closed at every host start.
    public static let closed = ServeGrantSource { nil }
}

/// `whois` of a PROXY `src` (`ip:port`), off the listener's queue: the reader's identity, or why there is none.
public typealias ServeIdentify = @Sendable (_ source: String) -> Result<ServeIdentity, WebTokens.Refusal>

extension Tailnet {
    /// Words for a reader when this machine's own login can't be read now (logged out, tagged, `status` unreadable): the
    /// gate drops its grant on it.
    static let ownerUnknown = WebTokens.Refusal("This computer's Tailscale account couldn't be read, so reading from your other devices is off until `vibeswitcher web --tailnet` again.")
    /// Words for a reader whose device is this machine (its own page is read on its loopback).
    static let thisMachine = WebTokens.Refusal("This is the computer that runs this node: open its page on this computer instead (`vibeswitcher web`).")
    /// Words for a reader whose device isn't one of the machine's eligible peers (tagged, shared in, expired, another
    /// user's) but signed in to the same login.
    static let notEligible = WebTokens.Refusal("This device can't read this node: it must be one of your own devices, untagged, signed in to this computer's Tailscale account.")

    /// The reader at `source` (the daemon's PROXY `src`) asked of the root-only `tailscale`: `whois --json` of it, and
    /// this machine's `status --json`.
    public static let identifyReader: ServeIdentify = { source in
        guard case .success(let program) = trustedProgram() else { return .failure(unverified) }
        let whois = answer(program, ["whois", "--json", source], timeout: patience)
        let status = answer(program, ["status", "--json"], timeout: patience)
        return reader(whois: whois, status: status, now: Date())
    }

    /// The seamless design's three facts (part 2, I3), from `whois` of the reader and this machine's `status`: the peer's
    /// login equal, byte for byte, to this machine's owner's (then bound to the owner's numeric id); the peer untagged and
    /// eligible (one of `peers(status:now:)`: the owner's id, untagged, not shared in, unexpired); and the peer not this
    /// machine, by stable node id. Anything unknown, unreadable or ambiguous is refused.
    static func reader(whois: NodeWire.Value?, status: NodeWire.Value?, now: Date) -> Result<ServeIdentity, WebTokens.Refusal> {
        // This machine's own login first: unreadable, logged out or tagged is the owner unknown (the gate drops its grant).
        guard let status, case .success(let peers) = peers(status: status, now: now), let own = own(status)?.login else {
            return .failure(ownerUnknown)
        }
        guard let whois else { return .failure(unverified) }
        guard let node = whois["Node"], untagged(node), let id = node["StableID"]?.string, !id.isEmpty,
              let login = loginName(whois["UserProfile"]) else { return .failure(unverified) }
        guard login.utf8.elementsEqual(own.utf8) else {
            return .failure(.init("Sign in to the same Tailscale account as this computer to open this page."))
        }
        guard id != peers.selfID else { return .failure(thisMachine) }
        guard let device = peers.peers.first(where: { $0.id == id }) else { return .failure(notEligible) }
        return .success(ServeIdentity(owner: peers.userID, selfID: peers.selfID, device: device))
    }
}

/// Whether the node's route is the only one (the seamless design's part 1, I3, C13): Tailscale serves exactly the node's
/// one entry, no other route to the backend in any spelling and no Funnel, and no account is Tailscale's operator. Off the
/// listener's queue; asked at each admission (and by the 30 s look's caller).
public typealias ServeRoute = @Sendable () -> ServeCheck

/// The serve gate (the seamless design's part 2, slice 3): who may read the node's page over `tailscale serve`, in
/// TLS-terminated TCP mode with the daemon's PROXY v2 header (slice 1's choice). A serve connection is admitted, once,
/// at its WebSocket's `auth`, on facts proved for that connection alone, never on a token or anything the client says:
///
/// 1. **The connection is root's tailscaled's**: exactly one `ESTABLISHED` client-side row of `/proc/net/tcp`, uid 0
///    (`ServeProof.proves`).
/// 2. **The device** is the daemon's PROXY v2 header's `src` (the first header only: a client's own PROXY line comes
///    after it, as data), named by the root-only `tailscale whois` (`Tailnet.reader`): the owner's login byte for
///    byte, untagged, unexpired, not this machine by stable id. Every HTTP identity and forwarding header is ignored:
///    the listener never reads them.
/// 3. **The policy**: the gate is open (closed at every host start: it lives in this process's memory alone, never in a
///    file), its grant bound to the owner's numeric id, the device one the user kept ticked at the enable, not blocked,
///    and eligible at the last 30 s look.
///
/// A serialised **policy generation** is bumped by every change. A proof records the generation it started under; it
/// is refused if that changed before its admission, so a pending admission across a revoke is closed. A look's answer
/// counts only when no change came since it was asked, so a late answer never undoes a block or reopens anything.
///
/// An admission is `serve.reader` (`Principal.serveReader`): reads on its allowlist only, its outbound frames projected
/// (`ServeProjection`). Thread-safe.
public final class ServeGate: WebGate, @unchecked Sendable {
    /// The argument the listener puts in an `auth`'s, whatever the page sent: the proof id its connection was proved
    /// under (`ServeProof.Check`), absent on any other listener.
    public static let provenArg = "_serve"
    /// What a reader may do: read, nothing else (no draft, no watch, no act).
    public static let rights: LiveRights = [.read]
    /// `hello`'s `peer.why` on a reader's connection.
    public static let readerWhy = "one of your devices, over Tailscale: it reads only"
    /// What a reader whose gate is closed is told.
    public static let closed = WebTokens.Refusal("Reading from your other devices is off on this computer: run `vibeswitcher web --tailnet` in its terminal.")
    /// What a device the user didn't keep, or blocked, is told.
    public static let notKept = WebTokens.Refusal("This device isn't allowed to read this node now: the computer's owner can allow it with `vibeswitcher web --tailnet`.")
    /// The proofs waiting for their `auth` kept at most (a connection's lifetime before its `auth` is a few seconds).
    static let proofsKept = 64

    /// A proof waiting for its connection's `auth`.
    private struct Proof {
        var device: String
        var owner: Int
        var generation: Int
        var at: Date
    }

    /// A look asked of `tailscale status`: its number and the generation it was asked under.
    public struct Look: Equatable, Sendable {
        public let number: Int
        public let generation: Int
    }

    private let lock = NSLock()
    private let table: ServeProof.Table
    private let identify: ServeIdentify
    private let route: ServeRoute
    private let now: @Sendable () -> Date
    private let note: @Sendable (String) -> Void
    private var grant: ServeGrant?
    private var blocked: Set<String> = []
    /// The devices eligible at the last look (or the enable's listing), by stable id.
    private var eligible: Set<String> = []
    private var policy = 0
    private var proofs: [String: Proof] = [:]
    private var looksAsked = 0, lookApplied = 0
    private var changeHook: (@Sendable () -> Void)?

    /// A gate is made at the host's start and lives in its memory alone, its grant what `start` gives (`closed`: none,
    /// until the terminal's enable). `table`: `/proc/net/tcp` (a test's own). `identify`: `whois` through the root-only
    /// `tailscale` (a test's own).
    /// `route`: whether Tailscale serves the node's one entry exactly, with no other route to the backend and no operator
    /// (`tailnetRoute`; unset, never: a gate that can't tell admits nothing).
    public init(start: ServeGrantSource = .closed, table: @escaping ServeProof.Table = ServeProof.procTable,
                identify: @escaping ServeIdentify = Tailnet.identifyReader, route: @escaping ServeRoute = ServeGate.noRoute,
                now: @escaping @Sendable () -> Date = { Date() }, note: @escaping @Sendable (String) -> Void = { _ in }) {
        self.route = route
        self.table = table
        self.identify = identify
        self.now = now
        self.note = note
        let started = start.start()
        grant = started
        // A started grant's devices are eligible until the first look says otherwise.
        eligible = started?.kept ?? []
    }

    /// Called after every change of the policy, off the caller's lock: the listener closes each connection the gate no
    /// longer `holds` (`NodeWebListener.closeUnheld`).
    public var onChange: (@Sendable () -> Void)? {
        get { lock.withLock { changeHook } }
        set { lock.withLock { changeHook = newValue } }
    }

    /// The policy generation now.
    public var generation: Int { lock.withLock { policy } }

    /// Whether reads are on: granted, and not turned off since.
    public var isOpen: Bool { lock.withLock { grant != nil } }

    /// The devices blocked for this host's life.
    public var blockedDevices: Set<String> { lock.withLock { blocked } }

    // MARK: The terminal's and the loopback page's

    /// The devices `web --tailnet` lists for the user to tick: every eligible peer not blocked for this host's life.
    public func candidates(_ peers: TailnetPeers) -> [TailnetPeer] {
        let blocked = lock.withLock { blocked }
        return peers.peers.filter { !blocked.contains($0.id) }
    }

    /// `web --tailnet`: reads on, bound to `owner` (the machine's numeric user id as the terminal read it), for the devices
    /// of `listed` the user left ticked (`kept`); each one listed and left out stays blocked for this host's life.
    public func enable(owner: Int, listed: [TailnetPeer], kept: Set<String>, by voice: ServeVoice) {
        change {
            let ids = Set(listed.map(\.id)).subtracting(blocked)
            let keep = kept.intersection(ids)
            blocked.formUnion(ids.subtracting(keep))
            grant = ServeGrant(owner: owner, kept: keep)
            eligible = ids
            note("serve: reads on for \(keep.count) device(s), by the \(voice == .terminal ? "terminal" : "loopback page")")
        }
    }

    /// Turn off (the loopback page, or `web --revoke`): every reader closed, pending admissions too; closed until the
    /// terminal enables it again. Blocks stay.
    public func turnOff(by voice: ServeVoice) {
        change {
            grant = nil
            proofs = [:]
            note("serve: reads off, by the \(voice == .terminal ? "terminal" : "loopback page")")
        }
    }

    /// Stop reading from `device`: its connections closed, refused until `unblock` or the host ends.
    public func block(_ device: String, by voice: ServeVoice) {
        change {
            blocked.insert(device)
            grant?.kept.remove(device)
        }
    }

    /// `device` may read again (kept, while reads are on).
    public func unblock(_ device: String, by voice: ServeVoice) {
        change {
            blocked.remove(device)
            grant?.kept.insert(device)
        }
    }

    // MARK: The 30 s look

    /// A look at `tailscale status` about to be asked: its answer goes to `apply` with this.
    public func askLook() -> Look {
        lock.withLock {
            looksAsked += 1
            return Look(number: looksAsked, generation: policy)
        }
    }

    /// The machine's eligible peers as `look` found them. Counted only when no change came since it was asked and no
    /// newer look counted. The machine's owner gone, changed, tagged, or unreadable: the grant is dropped (a new
    /// enable needed). Otherwise each device no longer eligible is closed.
    public func apply(_ look: Look, _ answer: Result<TailnetPeers, WebTokens.Refusal>) {
        change(when: { look.generation == policy && look.number > lookApplied }) {
            lookApplied = look.number
            guard case .success(let peers) = answer, let grant, peers.userID == grant.owner else {
                if grant != nil { note("serve: reads off: this machine's Tailscale account changed, logged out or couldn't be read") }
                grant = nil
                proofs = [:]
                return
            }
            eligible = Set(peers.peers.map(\.id))
        }
    }

    // MARK: A connection's proof, off the listener's queue

    /// A serve connection's proof (`ServeProof.Check`): the 4-tuple row, then the reader's identity, then the policy, the
    /// generation unchanged from its start to its end. An opaque proof id its `auth` is admitted with, once.
    public func prove(peer: ServeProof.Endpoint, backend: ServeProof.Endpoint, source: ServeProof.Endpoint) -> Result<String, WebTokens.Refusal> {
        let started = lock.withLock { policy }
        guard isOpen else { return .failure(Self.closed) }
        // The daemon's header is the first only while the node's entry is the one route to the backend: another route
        // (or an operator who could add one) lets a client's own header come first. Not exact: the gate closes.
        if case .notExact(let why) = route() {
            close(because: "serve: reads off: \(why)")
            return .failure(.init(why))
        }
        guard ServeProof.proves(table: table(), peer: peer, backend: backend) else {
            note("serve: a connection to the backend that isn't Tailscale's was closed")
            return .failure(Tailnet.unverified)
        }
        let identity: ServeIdentity
        switch identify(source.description) {
        case .failure(let refusal):
            // This machine's own login unreadable, logged out or tagged: the grant goes, as at the look.
            if refusal == Tailnet.ownerUnknown { close(because: "serve: reads off: this machine's Tailscale account couldn't be read") }
            return .failure(refusal)
        case .success(let found): identity = found
        }
        // The machine's owner isn't the grant's any more (an account switch): a new grant is needed.
        if lock.withLock({ grant.map { $0.owner != identity.owner } ?? false }) {
            close(because: "serve: reads off: this machine's Tailscale account changed")
            return .failure(Self.closed)
        }
        let at = now()
        return lock.withLock {
            guard policy == started else { return .failure(Self.closed) }
            if let refusal = refusalLocked(identity) { return .failure(refusal) }
            proofs = proofs.filter { at.timeIntervalSince($0.value.at) < 60 }
            if proofs.count >= Self.proofsKept, let oldest = proofs.min(by: { $0.value.at < $1.value.at })?.key { proofs[oldest] = nil }
            let id = WebTokens.randomText(bytes: 16)
            proofs[id] = Proof(device: identity.device.id, owner: identity.owner, generation: started, at: at)
            return .success(id)
        }
    }

    /// The grant dropped (every reader closed, pending proofs too), `why` noted.
    private func close(because why: String) {
        change(when: { grant != nil }) {
            grant = nil
            proofs = [:]
            note(why)
        }
    }

    /// Why the policy refuses `identity` now, or nil. Under `lock`.
    private func refusalLocked(_ identity: ServeIdentity) -> WebTokens.Refusal? {
        guard let grant else { return Self.closed }
        guard identity.owner == grant.owner else { return Self.closed }
        guard identity.device.id != identity.selfID else { return Tailnet.thisMachine }
        guard admitsLocked(identity.device.id, owner: identity.owner) else { return Self.notKept }
        return nil
    }

    /// Whether `device` of `owner` reads now: granted to that owner, kept, not blocked, eligible. Under `lock`.
    private func admitsLocked(_ device: String, owner: Int) -> Bool {
        guard let grant, grant.owner == owner else { return false }
        return grant.kept.contains(device) && !blocked.contains(device) && eligible.contains(device)
    }

    /// One change of the policy, when `applies`: the generation bumped, then `onChange` off the lock.
    private func change(when applies: () -> Bool = { true }, _ body: () -> Void) {
        let hook = lock.withLock { () -> (@Sendable () -> Void)?? in
            guard applies() else { return .none }
            body()
            policy += 1
            return .some(changeHook)
        }
        if case .some(let hook) = hook { hook?() }
    }

    // MARK: WebGate

    /// A serve connection's `auth`: its proof, taken once, still under the generation it started with and still
    /// admitted. No token is issued: the admission lives in the listener's memory for this connection alone.
    public func admit(_ args: [String: NodeWire.Value]) -> WebAdmission? {
        guard let id = args[Self.provenArg]?.string else { return refused() }
        let token: String? = lock.withLock {
            guard let proof = proofs.removeValue(forKey: id), proof.generation == policy, admitsLocked(proof.device, owner: proof.owner) else { return nil }
            return Self.token(device: proof.device, owner: proof.owner)
        }
        guard let token else { return refused() }
        var admission = WebAdmission(rights: Self.rights, auth: .object(["rights": .array([.string("read")]), "reader": .bool(true)]), token: token)
        admission.reader = true
        return admission
    }

    /// The gate is wanted while it is open.
    public var wanted: Bool { isOpen }

    /// Whether the reader admitted under `token` still reads: its device admitted now (asked before its first reply and
    /// at each sweep).
    public func holds(_ token: String) -> Bool {
        guard let (device, owner) = Self.device(of: token) else { return false }
        return lock.withLock { admitsLocked(device, owner: owner) }
    }

    public func holds(_ token: String, login: String?) -> Bool { holds(token) }

    /// A reader's token: never sent (no `auth.token`), only the listener's key for its connection, naming its device and
    /// owner, and random so two connections differ.
    static func token(device: String, owner: Int) -> String { "serve.\(owner).\(device).\(WebTokens.randomText(bytes: 8))" }

    static func device(of token: String) -> (String, Int)? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "serve", let owner = Int(parts[1]) else { return nil }
        return (String(parts[2]), owner)
    }

    private func refused() -> WebAdmission? {
        note("serve: a reader's auth was refused")
        return nil
    }

    /// A gate given no route check admits nothing.
    public static let noRoute: ServeRoute = { .notExact("This node can't tell what Tailscale serves.") }

    /// The production route check for the node's MagicDNS `name`: `Tailnet.serveExact` in TLS-terminated TCP mode, then
    /// `Tailnet.anyOperator` (the C13 refusal's words when there is one).
    public static func tailnetRoute(name: String) -> ServeRoute {
        {
            if case .notExact(let why) = Tailnet.serveExact(mode: .tlsTerminatedTCP, name: name) { return .notExact(why) }
            if case .named(let who) = Tailnet.anyOperator() {
                return .notExact("Reading from your other devices is off: an account on this computer can change what Tailscale serves (Tailscale's operator: \(who ?? "unreadable")). Clear it with `sudo /usr/bin/tailscale set --operator=` if nothing else needs it.")
            }
            return .exact
        }
    }

    /// The listener's serve options for this gate: its origin's name and port, and this gate's proof.
    public func site(name: String, port: UInt16 = UInt16(Tailnet.servePort)) -> NodeWebListener.ServeSite {
        NodeWebListener.ServeSite(name: name, port: port, prove: { [weak self] peer, backend, source in
            self?.prove(peer: peer, backend: backend, source: source) ?? .failure(ServeGate.closed)
        })
    }
}
