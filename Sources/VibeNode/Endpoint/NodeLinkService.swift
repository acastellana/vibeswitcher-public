import Foundation
import VibeCore

/// A node's server's half of node links (the two-node design, "What runs where"): the pinned peer's card
/// (`PeerStore`), this node's own summary of its sessions, and what `network.peer` answers.
///
/// - **On the Mac** this server dials (`NodeLinkDialer` over `MacDial`): the checked host holds the node key and signs
///   each link's proof (`LeadVaultV2Client.nodeKey`, `.nodeSign`); the trust file is the root-owned one beside the pins
///   record; Tailscale is asked only through the root-owned copy (`Tailnet.macStatus`, `macWhois`: T0).
/// - **On linuxhost** the endpoint holds the key and the link: this server talks to its control socket
///   (`EndpointControlClient`), gives it its own summary, and takes the peer's from it.
///
/// Nothing is made, started or asked unless `start` is called, and the user's node calls it only while
/// `NodeLinks.usersNode` is on (`ServerStart`).
public final class NodeLinkService: @unchecked Sendable {
    public struct Mac: Sendable {
        /// The node key's public half, from the checked host: made there at this first ask.
        public var key: @Sendable () -> Result<Data, LeadVaultV2Client.Refused>
        public var sign: @Sendable (Data) -> Data?
        public var trust: TrustReader
        /// This Mac's Tailscale status, through the root-owned copy or refused with the line to run.
        public var status: @Sendable () -> Result<NodeWire.Value, WebTokens.Refusal>
        public var whois: @Sendable (String) -> NodeWire.Value?
        public var connect: @Sendable (_ address: String, _ name: String, _ port: UInt16) -> Result<NodeLinkDialer.Dialed, NodeEndpoint.Refusal>
        /// A test's changes to the dialer (its clock, its backoff, its port).
        public var dialer: (@Sendable (inout NodeLinkDialer.Config) -> Void)?

        public init(key: @escaping @Sendable () -> Result<Data, LeadVaultV2Client.Refused>, sign: @escaping @Sendable (Data) -> Data?, trust: TrustReader,
                    status: @escaping @Sendable () -> Result<NodeWire.Value, WebTokens.Refusal>, whois: @escaping @Sendable (String) -> NodeWire.Value?,
                    connect: @escaping @Sendable (String, String, UInt16) -> Result<NodeLinkDialer.Dialed, NodeEndpoint.Refusal>,
                    dialer: (@Sendable (inout NodeLinkDialer.Config) -> Void)? = nil) {
            self.key = key
            self.sign = sign
            self.trust = trust
            self.status = status
            self.whois = whois
            self.connect = connect
            self.dialer = dialer
        }

        /// The user's Mac: the host's vault, the root-owned trust file, the root-owned Tailscale copy, TLS to linuxhost.
        public static func usersNode(vault: LeadVaultV2Client) -> Mac {
            Mac(key: { Result { try vault.nodeKey() }.mapError { $0 as? LeadVaultV2Client.Refused ?? .init("\($0)") } },
                sign: { try? vault.nodeSign($0) },
                trust: TrustReader(side: .mac, uid: getuid()),
                status: { Tailnet.macStatus() }, whois: { Tailnet.macWhois($0) },
                connect: { MacDial.connect($0, $1, $2) })
        }
    }

    public struct Linuxhost: Sendable {
        /// The endpoint's control socket, its relay socket and its public pin file (`/run/vibeswitcher-endpoint`).
        public var control: String
        public var relay: String
        public var pinFile: String
        public var trust: TrustReader

        /// `relay`: by default the relay socket beside `control`.
        public init(control: String, pinFile: String, trust: TrustReader, relay: String? = nil) {
            self.control = control
            self.relay = relay ?? (control as NSString).deletingLastPathComponent + "/" + NodeEndpoint.relayName
            self.pinFile = pinFile
            self.trust = trust
        }

        public static let runFolder = "/run/vibeswitcher-endpoint"

        public static func usersNode() -> Linuxhost {
            Linuxhost(control: runFolder + "/" + NodeEndpoint.controlName, pinFile: runFolder + "/" + NodeEndpoint.pinName, trust: TrustReader(side: .linux, uid: getuid()))
        }
    }

    public enum Side: Sendable {
        case mac(Mac)
        case linuxhost(Linuxhost)
    }

    public struct Config: Sendable {
        public var side: Side
        /// This node's sessions now, their texts whole: masked and shortened here (`NodeSummary.make`).
        public var sessions: @Sendable () -> [NodeSummary.Source]
        /// This node's projects, their open cards, its load and its facts now, their texts whole (`NodeLinkService.facts`).
        public var facts: @Sendable () -> NodeSummary.Facts = { NodeSummary.Facts() }
        /// This node's live pairing codes, asked at each use.
        public var codes: @Sendable () -> [String]
        public var now: @Sendable () -> Date = { Date() }
        /// How often the sessions are looked at for a change to send, and what failed is tried again: seconds.
        public var pace: TimeInterval = 5
        /// How often linuxhost's node gives its endpoint an unchanged summary again: seconds.
        public var refresh: TimeInterval = 30
        public var note: @Sendable (String) -> Void = { _ in }
        /// Linuxhost's: what serves a relayed reader (`RelayedReaders`); nil, no `relay.wanted` is answered and the
        /// endpoint tells its readers linuxhost's node isn't running.
        public var relayed: RelayedReaders.Serving?
        /// The trust file's path, to tell "nobody is pinned yet" (no file) from a file that gives no trust. A test's
        /// scratch world sets its own.
        public var trustFile: String

        public init(side: Side, sessions: @escaping @Sendable () -> [NodeSummary.Source], codes: @escaping @Sendable () -> [String]) {
            self.side = side
            self.sessions = sessions
            self.codes = codes
            let file: TrustFile.Side
            switch side {
            case .mac: file = .mac
            case .linuxhost: file = .linux
            }
            trustFile = TrustFile.components(side: file, uid: getuid()).reduce("") { $0 + "/" + $1 }
        }
    }

    public let store: PeerStore
    private let config: Config
    private let wake = NSCondition()
    private var stopped = false
    private var started = false
    private var seq = 0
    /// The Mac's: the key's public half once the host gave it, why it didn't, and the dialer made with it.
    private var spki: Data?
    private var keyRefusal: String?
    private var dialer: NodeLinkDialer?
    /// Linuxhost's: the control connection now.
    private var control: EndpointControlClient?
    /// The summary as last given to the link, to tell a change by (`changeKey`).
    private var sent: NodeSummary?
    /// Linuxhost's: when the unchanged summary is given again.
    private var refreshAt: Date?
    /// Linuxhost's relayed readers, when `relayed` says what serves them.
    public let relays: RelayedReaders?

    public init(_ config: Config) {
        self.config = config
        let codes = config.codes
        store = PeerStore(mask: { Redaction.secrets(in: PairingMask.mask($0, codes: codes())) })
        if case .linuxhost(let linuxhost) = config.side, let serving = config.relayed {
            relays = RelayedReaders(path: linuxhost.relay, serving: serving, note: config.note)
        } else {
            relays = nil
        }
    }

    /// This node's sessions as the link carries them, from the server's own list.
    public static func sources(_ sessions: [Session], prompts: [String: SessionPrompt]) -> [NodeSummary.Source] {
        sessions.map { session in
            let node = NodeSessions.id(of: session)
            // The node's id without its `local:` (the peer shows it under the pinned node's id), in the summary's letters.
            let id = String(node.dropFirst(NodeIds.node.count + 1)).map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") ? $0 : "-" }
            let project = session.teamProject.map { NodeIds.project(root: $0.root) }.flatMap { $0.split(separator: ":").last.map(String.init) }
            let state: NodeSummary.State
            switch session.shownStatus {
            case .needsInput: state = .waiting
            case .working, .background: state = .working
            case .done, .idle, .unknown: state = .idle
            }
            let kind: NodeSummary.Kind = session.teamRole == .lead ? .lead : session.isTeamMember ? .worker : .plain
            let title = session.customName ?? session.task.map { "\(session.project): \($0)" } ?? session.project
            return NodeSummary.Source(id: String(id), project: project.flatMap { NodeSummary.isID($0) ? $0 : nil }, title: title, state: state,
                                      question: state == .waiting ? prompts[node]?.menu.question : nil,
                                      activity: Int((session.activitySince ?? session.statusSince).timeIntervalSince1970), kind: kind)
        }
    }

    /// This node's projects (each with a lead here: their boards, by root), their open cards in the board's order, its
    /// load and its facts, as the link carries them: the texts whole (`NodeSummary.make` masks and cuts them). A
    /// project's folder is given relative to `home`; one outside it is given empty, which the summary leaves out.
    public static func facts(leads: [LeadStore.Lead], boards: [String: LeadBoard], sessions: [Session], home: String,
                             load: NodeSummary.Load, node: NodeSummary.Node) -> NodeSummary.Facts {
        let home = (home as NSString).standardizingPath
        var facts = NodeSummary.Facts(load: load, node: node)
        facts.load.running = sessions.filter { [.needsInput, .working, .background].contains($0.shownStatus) }.count
        for lead in leads.sorted(by: { $0.root < $1.root }) {
            let root = (lead.root as NSString).standardizingPath
            guard let id = lead.project.split(separator: ":").last.map(String.init), NodeSummary.isID(id) else { continue }
            let board = boards[lead.root] ?? boards[root]
            let open = (board?.tasks ?? []).filter { openColumns.contains($0.status) }
            let folder = root.hasPrefix(home + "/") ? String(root.dropFirst(home.count + 1)) : ""
            let team = sessions.filter { $0.teamProject.map { ($0.root as NSString).standardizingPath } == root }.count
            let state: NodeSummary.Lead = lead.session != nil ? .running : board?.leadSession != nil ? .held : .none
            facts.projects.append(.init(id: id, name: (root as NSString).lastPathComponent, folder: folder, lead: state, team: team, cards: open.count))
            facts.cards += open.map { NodeSummary.Card(project: id, title: $0.title, column: $0.status.rawValue) }
        }
        return facts
    }

    /// A board's open cards: those still to be done or decided (merged, kept, folded, given up and reverted ones aren't).
    static let openColumns: Set<LeadTask.Status> = [.planned, .running, .review, .blocked, .failed]

    /// This machine's load now (the sessions running are counted by `facts`): its load averages in hundredths, its
    /// cores and the memory used in percent; 0 where the system doesn't say.
    public static func machineLoad() -> NodeSummary.Load {
        let averages = MacLoad.averages()
        let memory = Platform.Host.memoryAvailable().map { $0.total > 0 ? Int(100 - min($0.available * 100 / $0.total, 100)) : 0 } ?? 0
        func hundredths(_ value: Double?) -> Int { value.map { $0.isFinite ? Int(min(max($0, 0), 1e9) * 100) : 0 } ?? 0 }
        return NodeSummary.Load(load1: hundredths(averages?.one), load5: hundredths(averages?.five), cores: ProcessInfo.processInfo.activeProcessorCount,
                                memory: memory)
    }

    private func mask(_ text: String) -> String { Redaction.secrets(in: PairingMask.mask(text, codes: config.codes())) }

    /// What tells a change: the summary but its number, with the load to the whole point of average and to 10% of
    /// memory (a load that moves a little isn't a change to send; it goes with the next one).
    static func changeKey(_ summary: NodeSummary) -> NodeSummary {
        var key = summary
        key.seq = 0
        key.load.load1 /= 100
        key.load.load5 /= 100
        key.load.memory /= 10
        return key
    }

    private func made(seq: Int) -> (summary: NodeSummary, bytes: Data) {
        NodeSummary.make(seq: seq, sources: config.sessions(), facts: config.facts(), mask: mask)
    }

    /// This node's summary now, under the next number.
    private func summary() -> (summary: NodeSummary, bytes: Data) {
        let next = wake.withLock { () -> Int in
            seq += 1
            return seq
        }
        return made(seq: next)
    }

    private var isStopped: Bool { wake.withLock { stopped } }

    /// Starts the link's work on a thread of its own. Once.
    public func start() {
        let first = wake.withLock { () -> Bool in
            defer { started = true }
            return !started && !stopped
        }
        guard first else { return }
        let thread = Thread { [self] in run() }
        thread.name = "node-link-service"
        thread.start()
    }

    public func stop() {
        wake.lock()
        stopped = true
        let (dialer, control) = (dialer, control)
        wake.broadcast()
        wake.unlock()
        dialer?.stop()
        control?.stop()
        relays?.stop()
    }

    private func run() {
        while !isStopped {
            switch config.side {
            case .mac(let mac): look(mac)
            case .linuxhost(let linuxhost): look(linuxhost)
            }
            wake.lock()
            if !stopped { Steady.wait(wake, seconds: config.pace) }
            wake.unlock()
        }
    }

    /// The Mac's look: the key from the host until it gives one, then the dialer; from then on a changed summary.
    private func look(_ mac: Mac) {
        if wake.withLock({ dialer }) == nil {
            switch mac.key() {
            case .failure(let refused):
                let first = wake.withLock { () -> Bool in
                    defer { keyRefusal = refused.description }
                    return keyRefusal != refused.description
                }
                if first { config.note("node links: no node key from the session host: \(refused.description)") }
                return
            case .success(let key):
                var dial = NodeLinkDialer.Config(trust: mac.trust, status: { try? mac.status().get() }, whois: mac.whois, connect: mac.connect, spki: key,
                                                 sign: mac.sign, summary: { [weak self] in self?.offered() }, store: store)
                dial.links = true
                dial.now = config.now
                mac.dialer?(&dial)
                let made = NodeLinkDialer(dial)
                let keep = wake.withLock { () -> Bool in
                    guard !stopped else { return false }
                    spki = key
                    keyRefusal = nil
                    dialer = made
                    return true
                }
                guard keep else { return }
                config.note("node links: this Mac's node key is \(NodeKey.fingerprint(spki: key).prefix(8))…; dialling by the trust file")
                made.start()
            }
            return
        }
        if changed() { wake.withLock { dialer }?.changed() }
    }

    /// The summary the dialer offers, remembered as sent.
    private func offered() -> NodeSummary? {
        let made = summary().summary
        wake.withLock { sent = Self.changeKey(made) }
        return made
    }

    /// Whether this node's rows aren't the ones last given to the link.
    private func changed() -> Bool {
        let now = Self.changeKey(made(seq: 0).summary)
        return wake.withLock { sent != now }
    }

    /// Linuxhost's look: this node's summary given to the endpoint when it is new or changed, and again every
    /// `refresh` seconds (the endpoint's own pace sends it on; a send that fails is how a control connection that
    /// ended is found), and the control connection made again when it is gone.
    private func look(_ linuxhost: Linuxhost) {
        let (current, due) = wake.withLock { (control, refreshAt.map { Steady.left(until: $0) <= 0 } ?? true) }
        if current != nil, !due, !changed() { return }
        let made = summary()
        func given() {
            wake.withLock {
                sent = Self.changeKey(made.summary)
                refreshAt = Steady.now().addingTimeInterval(config.refresh)
            }
        }
        if let current, current.send(.ownSummary(made.bytes)) { return given() }
        current?.stop()
        let client = EndpointControlClient(path: linuxhost.control, store: store, relays: relays)
        guard client.start() else {
            wake.withLock { control = nil }
            return
        }
        let keep = wake.withLock { () -> Bool in
            guard !stopped else { return false }
            control = client
            return true
        }
        guard keep else { return client.stop() }
        if client.send(.ownSummary(made.bytes)) { given() }
    }

    /// After a trust change: the Mac's dialer reads the pin again and dials or closes by it; linuxhost's endpoint is
    /// told to. False when there was nobody to tell (the 30 s look does it then).
    @discardableResult
    public func reload() -> Bool {
        let (dialer, control) = wake.withLock { (dialer, control) }
        switch config.side {
        case .mac:
            guard let dialer else { return false }
            dialer.reload()
            return true
        case .linuxhost:
            return control?.send(.reload) ?? false
        }
    }

    /// What `network.peer` answers. Blocking (a trust file read; on the Mac, Tailscale's status): off any request queue.
    public func answer(reload asked: Bool) -> WireKinds.NetworkPeer.Result {
        if asked { reload() }
        var result = WireKinds.NetworkPeer.Result()
        let trust: TrustReader
        switch config.side {
        case .mac(let mac):
            trust = mac.trust
            let (key, refusal) = wake.withLock { (spki, keyRefusal) }
            switch mac.status() {
            case .failure(let refused): result.needs = refused.description
            case .success(let status):
                if let key, let own = Tailnet.ownNode(status), let pin = NodePin(fingerprint: NodeKey.fingerprint(spki: key), stableID: own.stableID, name: own.name) {
                    result.pin = pin.line
                    result.compare = pin.compareLine
                } else if key != nil {
                    result.needs = "Tailscale on this Mac names no device of yours with a MagicDNS name: check `tailscale status`."
                }
            }
            if key == nil, result.needs == nil { result.needs = refusal ?? "The session host hasn't given this node's key yet." }
        case .linuxhost(let linuxhost):
            trust = linuxhost.trust
            if let pin = (try? String(contentsOfFile: linuxhost.pinFile, encoding: .utf8)).flatMap({ $0.hasSuffix("\n") ? NodePin(line: String($0.dropLast())) : nil }) {
                result.pin = pin.line
                result.compare = pin.compareLine
            } else {
                result.needs = "No pin line at \(linuxhost.pinFile): the endpoint isn't set up or isn't running (`systemctl status vibeswitcher-endpoint`)."
            }
        }
        switch trust.read() {
        case .success(let file): result.generation = Int(clamping: file.generation)
        case .failure(let why):
            // No file at all: nobody is pinned yet, which is no fault. Anything else is said.
            var found = stat()
            if !(lstat(config.trustFile, &found) != 0 && errno == ENOENT) { result.trust = why.description }
        }
        let peers = store.cards(now: config.now()).map { WireKinds.NetworkPeer.Peer($0) }
        result.peer = peers.first
        result.peers = peers
        return result
    }
}
