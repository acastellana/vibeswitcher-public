import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// A tailnet of two devices for two scratch nodes on one machine (the two-node design's "End to end"): linuxhost's
/// endpoint and a dialer in the Mac role, scratch trust files under a test `base` (the descriptor walk's `base` and
/// `owner` seams), a fixture Tailscale for `status`, `whois`, what it serves and its operator, and the serve gate's
/// seams: the test's own connection plays Serve (a PROXY v2 header first) and its row in the kernel's table is the
/// test's to give.
final class TwoNodeWorld: @unchecked Sendable {
    struct Device: Sendable, Equatable {
        var id: String
        var name: String
        var address: String
    }

    static let userID = 1234
    static let login = "owner@example.test"
    /// The owner's account on linuxhost (`VS_OWNER_UID`) and on the Mac: numbers only, no account is made.
    static let linuxUID: uid_t = 1000
    static let macUID: uid_t = 501
    /// A second spoke's account (the PC's Linux node, dialling linuxhost as the Mac does): its own trust file.
    static let pcUID: uid_t = 502

    let linux = Device(id: "nLinux11CNTRL", name: "linuxhost.tail1234.ts.net", address: "100.64.0.1")
    let mac = Device(id: "nMac2222CNTRL", name: "mac.tail1234.ts.net", address: "100.64.0.2")
    let phone = Device(id: "nPhone33CNTRL", name: "phone.tail1234.ts.net", address: "100.64.0.3")
    let pc = Device(id: "nPc44444CNTRL", name: "pc.tail1234.ts.net", address: "100.64.0.4")
    let scratch = Scratch()
    let base: URL
    let macKey = NodeKey()
    let pcKey = NodeKey()

    /// A node that dials linuxhost: its device, its account (whose trust file it reads) and its key.
    struct Spoke: Sendable {
        var device: Device
        var uid: uid_t
        var key: NodeKey
    }

    var macSpoke: Spoke { Spoke(device: mac, uid: Self.macUID, key: macKey) }
    var pcSpoke: Spoke { Spoke(device: pc, uid: Self.pcUID, key: pcKey) }

    private let lock = NSLock()
    private var rows: [UInt16: Int] = [:]
    private var backend: UInt16 = 0
    private var statuses: [TrustFile.Side: String] = [:]
    private var whoises: [String: String] = [:]
    private var serve = ""
    private var prefs = "{}"
    private var portStart: Int? = 1024
    private var controlUID = TwoNodeWorld.linuxUID
    private var counts: [String: Int] = [:]
    /// Each spoke's own summary, by its device's stable id.
    private var summaries: [String: NodeSummary] = [:]
    /// A spoke's own `tailscale status` but the Mac's (`statuses[.mac]`), by its device's stable id.
    private var spokeStatuses: [String: String] = [:]
    /// Spokes beyond the Mac and the PC (`extraSpoke`), in linuxhost's status too.
    private var extras: [Device] = []
    private var sockets: [Int32] = []
    private var started: [Linuxhost] = []
    private var dialling: [Dialling] = []
    /// Who is at the other end of a dialling endpoint's control socket.
    private var spokeControlUID = TwoNodeWorld.pcUID
    private var statusGate: Gate?
    private var origin: OriginCustody = .held

    init() throws {
        base = scratch.url("two-nodes")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        statuses[.linux] = Self.status(own: linux, peers: [mac, phone, pc])
        statuses[.mac] = Self.status(own: mac, peers: [linux, phone])
        spokeStatuses[pc.id] = Self.status(own: pc, peers: [linux, mac, phone])
        whoises["linux/\(mac.address)"] = Self.whois(mac)
        whoises["linux/\(phone.address)"] = Self.whois(phone)
        whoises["linux/\(pc.address)"] = Self.whois(pc)
        whoises["mac/\(linux.address)"] = Self.whois(linux)
        serve = Self.serving(linux.name, port: NodeLinks.originPort)
    }

    deinit { sockets.forEach { Sys.close($0) } }

    /// Every endpoint this world started, stopped (a suite's teardown): a running endpoint's threads hold it, and
    /// through its facts this world, whose scratch folders would then stay behind. The list goes too, since it holds
    /// the endpoints that hold this.
    func stopAll() {
        let (all, spokes) = lock.withLock { () -> ([Linuxhost], [Dialling]) in
            defer { (started, dialling) = ([], []) }
            return (started, dialling)
        }
        spokes.forEach { $0.stop() }
        all.forEach { $0.stop() }
    }

    // MARK: What Tailscale says

    static func status(own: Device, peers: [Device], tagged: Set<String> = [], user: [String: Int] = [:]) -> String {
        func device(_ device: Device) -> String {
            let tags = tagged.contains(device.id) ? #","Tags":["tag:server"]"# : ""
            return #"{"ID":"\#(device.id)","UserID":\#(user[device.id] ?? userID),"DNSName":"\#(device.name).","TailscaleIPs":["\#(device.address)","fd7a:115c:a1e0::1"],"Online":true\#(tags)}"#
        }
        let table = peers.enumerated().map { #""nodekey:\#($0.offset)":\#(device($0.element))"# }.joined(separator: ",")
        return #"{"BackendState":"Running","Self":\#(device(own)),"User":{"\#(userID)":{"LoginName":"\#(login)"},"77":{"LoginName":"other@example.test"}},"Peer":{\#(table)},"CurrentTailnet":{"MagicDNSEnabled":true}}"#
    }

    static func whois(_ device: Device, tagged: Bool = false, login: String = TwoNodeWorld.login) -> String {
        #"{"Node":{"StableID":"\#(device.id)","Name":"\#(device.name).","Tags":\#(tagged ? #"["tag:server"]"# : "null")},"UserProfile":{"LoginName":"\#(login)"}}"#
    }

    static func serving(_ name: String, port: UInt16) -> String {
        #"{"TCP":{"\#(port)":{"TCPForward":"127.0.0.1:\#(NodeLinks.backendPort)","TerminateTLS":"\#(name)","ProxyProtocol":2}}}"#
    }

    /// The n-th spoke (3 and up; the Mac and the PC are the first two): a device of its own in linuxhost's `status`
    /// and `whois`, its own account and key. Linuxhost's status is written again, with every spoke in it.
    func extraSpoke(_ n: Int) -> Spoke {
        let device = Device(id: "nSpoke\(n)0CNTRL", name: "spoke\(n).tail1234.ts.net", address: "100.64.0.\(10 + n)")
        lock.withLock {
            extras.append(device)
            whoises["linux/\(device.address)"] = Self.whois(device)
            statuses[.linux] = Self.status(own: linux, peers: [mac, phone, pc] + extras)
        }
        return Spoke(device: device, uid: Self.pcUID + uid_t(n), key: NodeKey())
    }

    func set(status: String, on side: TrustFile.Side) { lock.withLock { statuses[side] = status } }
    func set(whois: String?, of address: String, on side: TrustFile.Side) { lock.withLock { whoises["\(side == .linux ? "linux" : "mac")/\(address)"] = whois } }
    func set(serving: String) { lock.withLock { serve = serving } }
    func set(prefs text: String) { lock.withLock { prefs = text } }
    func set(spokeControlUID value: uid_t) { lock.withLock { spokeControlUID = value } }
    func set(portStart value: Int?) { lock.withLock { portStart = value } }
    func set(controlUID value: uid_t) { lock.withLock { controlUID = value } }
    func set(origin value: OriginCustody) { lock.withLock { origin = value } }
    func set(macSummary value: NodeSummary?) { set(summary: value, of: mac) }
    func set(summary value: NodeSummary?, of device: Device) { lock.withLock { summaries[device.id] = value } }
    func count(_ name: String) -> Int { lock.withLock { counts[name, default: 0] } }
    private func counted(_ name: String) { lock.withLock { counts[name, default: 0] += 1 } }

    private static func value(_ text: String?) -> NodeWire.Value? {
        text.flatMap { NodeWire.decode(NodeWire.Value.self, Data($0.utf8)) }
    }

    func status(_ side: TrustFile.Side) -> NodeWire.Value? {
        if side == .linux, let gate = lock.withLock({ statusGate }) { gate.pass() }
        return Self.value(lock.withLock { statuses[side] })
    }

    /// Holds linuxhost's `tailscale status` calls, each until the test lets it go: the n-th call (from 1) signals
    /// `entered(n)` and waits for `release(n)`.
    final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var calls = 0
        private var entries: [Int: DispatchSemaphore] = [:]
        private var releases: [Int: DispatchSemaphore] = [:]

        private func semaphore(_ table: ReferenceWritableKeyPath<Gate, [Int: DispatchSemaphore]>, _ n: Int) -> DispatchSemaphore {
            lock.withLock {
                if let made = self[keyPath: table][n] { return made }
                let made = DispatchSemaphore(value: 0)
                self[keyPath: table][n] = made
                return made
            }
        }

        func pass() {
            let n = lock.withLock { () -> Int in
                calls += 1
                return calls
            }
            semaphore(\.entries, n).signal()
            semaphore(\.releases, n).wait()
        }

        /// Whether the n-th call came (within the hang guard).
        func entered(_ n: Int) async -> Bool {
            let entry = semaphore(\.entries, n)
            return await offPool { patiently(entry, hangGuard) == .success }
        }

        func release(_ n: Int) { semaphore(\.releases, n).signal() }
    }

    func set(statusGate gate: Gate?) { lock.withLock { statusGate = gate } }

    func whois(_ side: TrustFile.Side, _ source: String) -> NodeWire.Value? {
        counted(side == .linux ? "whois" : "mac-whois")
        let address = source.split(separator: ":").first.map(String.init) ?? ""
        return Self.value(lock.withLock { whoises["\(side == .linux ? "linux" : "mac")/\(address)"] })
    }

    /// Linuxhost's facts: every read through the code a real `tailscale`'s answers go through.
    var facts: EndpointFacts {
        EndpointFacts(
            status: { [self] in status(.linux) },
            whois: { [self] in whois(.linux, $0) },
            route: { [self] name, port in
                let (serve, prefs) = lock.withLock { (self.serve, self.prefs) }
                let exact = Tailnet.serveExact(statusJSON: Data(serve.utf8), mode: .tlsTerminatedTCP, name: name, port: Int(port),
                                               backendPort: Int(NodeLinks.backendPort))
                if case .notExact = exact { return exact }
                guard let read = Self.value(prefs), case .none = Tailnet.anyOperator(prefs: read) else { return .notExact("an operator") }
                return .exact
            },
            table: { [self] in
                lock.withLock {
                    var text = "  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n"
                    for (index, row) in rows.sorted(by: { $0.key < $1.key }).enumerated() {
                        let local = ServeProof.hex(.init("127.0.0.1", row.key)) ?? "", remote = ServeProof.hex(.init("127.0.0.1", backend)) ?? ""
                        text += "   \(index): \(local) \(remote) 01 00000000:00000000 00:00000000 00000000 \(row.value) 0 0 1 0000000000000000\n"
                    }
                    return text
                }
            },
            unprivilegedPortStart: { [self] in lock.withLock { portStart } },
            tailscaleOperator: { [self] in Self.value(lock.withLock { prefs }).map { Tailnet.anyOperator(prefs: $0) } ?? .named(nil) },
            origin: { [self] _ in lock.withLock { origin } },
            peerUID: { [self] _ in lock.withLock { controlUID } })
    }

    // MARK: Trust files

    static func asRoot(_ path: String, _ owner: uid_t) -> uid_t { 0 }

    func trustPath(_ side: TrustFile.Side, uid: uid_t? = nil) -> URL {
        TrustFile.components(side: side, uid: uid ?? (side == .linux ? Self.linuxUID : Self.macUID)).reduce(base) { $0.appendingPathComponent($1) }
    }

    /// Writes a spoke's trust file (the Mac's side of the format, under the spoke's account).
    func write(_ file: TrustFile?, spoke: Spoke) throws { try write(file, to: trustPath(.mac, uid: spoke.uid)) }

    /// Writes the trust file a Linux spoke's endpoint reads (Linux's side of the format, under the spoke's account).
    func write(_ file: TrustFile?, endpointOf spoke: Spoke) throws { try write(file, to: trustPath(.linux, uid: spoke.uid)) }

    /// Writes `side`'s trust file as the helper does: whole, by a rename.
    func write(_ file: TrustFile?, _ side: TrustFile.Side) throws { try write(file, to: trustPath(side)) }

    private func write(_ file: TrustFile?, to path: URL) throws {
        guard let file else {
            try? FileManager.default.removeItem(at: path)
            return
        }
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let temp = path.appendingPathExtension("new")
        try Data(file.text.utf8).write(to: temp)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: temp.path)
        guard rename(temp.path, path.path) == 0 else { throw Platform.Errno(code: errno) }
    }

    func linuxTrust(generation: UInt64 = 1, peers: [NodePin], reads: Bool = false, blocks: [String] = [], hintFolded: UInt64 = 0,
                    ownerID: Int = TwoNodeWorld.userID, ownerLogin: String = TwoNodeWorld.login) -> TrustFile {
        TrustFile(generation: generation, ownerID: ownerID, ownerLogin: ownerLogin, reads: reads, peers: peers, blocks: blocks, hintFolded: hintFolded)
    }

    func macTrust(generation: UInt64 = 1, peers: [NodePin]) -> TrustFile {
        TrustFile(generation: generation, ownerID: Self.userID, ownerLogin: Self.login, peers: peers)
    }

    func macPin(key: NodeKey? = nil, id: String? = nil) throws -> NodePin {
        try #require(NodePin(fingerprint: (key ?? macKey).fingerprint, stableID: id ?? mac.id, name: mac.name))
    }

    /// Linuxhost's pin of a spoke: its key, its stable id and its name.
    func pin(of spoke: Spoke) throws -> NodePin {
        try #require(NodePin(fingerprint: spoke.key.fingerprint, stableID: spoke.device.id, name: spoke.device.name))
    }

    func linuxPin(fingerprint: String, id: String? = nil) throws -> NodePin {
        try #require(NodePin(fingerprint: fingerprint, stableID: id ?? linux.id, name: linux.name))
    }

    // MARK: Linuxhost's endpoint

    final class Linuxhost: @unchecked Sendable {
        let endpoint: NodeEndpoint
        let listener: Int32
        let port: UInt16
        let state: URL
        let run: URL
        private let lock = NSLock()
        private var seen: [NodeEndpoint.Outcome] = []
        private var ended = false

        init(endpoint: NodeEndpoint, listener: Int32, port: UInt16, state: URL, run: URL) {
            self.endpoint = endpoint
            self.listener = listener
            self.port = port
            self.state = state
            self.run = run
        }

        func took(_ outcome: NodeEndpoint.Outcome) { lock.withLock { seen.append(outcome) } }
        var outcomes: [NodeEndpoint.Outcome] { lock.withLock { seen } }
        var control: String { run.appendingPathComponent(NodeEndpoint.controlName).path }
        var pinLine: String? { (try? String(contentsOf: run.appendingPathComponent(NodeEndpoint.pinName), encoding: .utf8))?.trimmingCharacters(in: .newlines) }

        /// Whether a connection was closed at `step` with words holding `why`.
        func closed(at step: EndpointAdmission.Step, _ why: String = "") -> Bool {
            outcomes.contains { $0.closedAt == step && (why.isEmpty || $0.why.contains(why)) }
        }

        /// Links admitted (an admitted reader is counted by `reader(from:on:)`).
        var admitted: Int { outcomes.filter { $0.closedAt == nil && $0.route == .link }.count }
        /// The last admission decision on a reader's request (not an admitted reader's end).
        var lastDecision: NodeEndpoint.Outcome? { outcomes.last { $0.closedAt != .reader && $0.route != .link } }

        /// Ends the endpoint. `keepListener`: as systemd's socket unit does across a service restart, the listening
        /// socket stays open (and queues) for the endpoint started `again`.
        /// Once: a second stop (the suite's teardown after the test's own) does nothing, so the listener's
        /// descriptor is never closed twice.
        func stop(keepListener: Bool = false) {
            guard lock.withLock({ () -> Bool in
                defer { ended = true }
                return !ended
            }) else { return }
            endpoint.stop()
            if !keepListener { Sys.close(listener) }
        }
    }

    /// A scratch endpoint on a loopback port of its own (`again`: the listener and the folders of one stopped before
    /// with `keepListener`).
    func linuxhost(again: Linuxhost? = nil, _ configure: (inout NodeEndpoint.Config) -> Void = { _ in }) throws -> Linuxhost {
        let state = try again?.state ?? { () throws -> URL in
            let folder = scratch.url("endpoint-state")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            return folder
        }()
        let run = try again?.run ?? scratch.shortFolder("endpoint")
        let listening = try again.map { (fd: $0.listener, port: $0.port) } ?? Platform.TCP.listenOnLoopback().get()
        lock.withLock { backend = listening.port }
        var config = NodeEndpoint.Config(listener: listening.fd, ownerUID: Self.linuxUID, stateFolder: state.path, runFolder: run.path, facts: facts)
        config.trustBase = base.path
        config.trustOwner = Self.asRoot
        config.links = true
        config.reads = true
        // Weak: the endpoint (in its config) holds this, and the linuxhost holds the endpoint; held strongly, the two
        // were a cycle, and no world was ever freed (nor its scratch folders removed).
        let box = WeakBox<Linuxhost>()
        config.onOutcome = { box.value?.took($0) }
        configure(&config)
        let endpoint = try NodeEndpoint(config)
        let made = Linuxhost(endpoint: endpoint, listener: listening.fd, port: listening.port, state: state, run: run)
        box.value = made
        lock.withLock { started.append(made) }
        try endpoint.start()
        return made
    }

    /// The linuxhost started last: what a dialler in a case with no other holder dials.
    var lastLinuxhost: Linuxhost? { lock.withLock { started.last } }

    // MARK: A spoke's endpoint (dial mode)

    final class Dialling: @unchecked Sendable {
        let endpoint: EndpointDial
        let state: URL
        let run: URL
        private let lock = NSLock()
        private var seen: [EndpointDial.Outcome] = []

        init(endpoint: EndpointDial, state: URL, run: URL) {
            self.endpoint = endpoint
            self.state = state
            self.run = run
        }

        func took(_ outcome: EndpointDial.Outcome) { lock.withLock { seen.append(outcome) } }
        var outcomes: [EndpointDial.Outcome] { lock.withLock { seen } }
        func linked(_ peer: String) -> Bool { outcomes.contains(.linked(peer: peer)) }
        var everLinked: Bool { outcomes.contains { if case .linked = $0 { return true } else { return false } } }
        func refused(_ why: String) -> Bool { outcomes.contains { if case .refused(let words) = $0 { return words.contains(why) } else { return false } } }
        var control: String { run.appendingPathComponent(NodeEndpoint.controlName).path }
        var pinLine: String? { (try? String(contentsOf: run.appendingPathComponent(NodeEndpoint.pinName), encoding: .utf8))?.trimmingCharacters(in: .newlines) }
        func stop() { endpoint.stop() }
    }

    /// A scratch endpoint in dial mode on the PC, not started yet (`again`: the folders of one stopped before): its key
    /// is there to pin. Its connection plays Serve, as the Mac's does in `dialer`.
    func dialling(to linuxhost: @escaping @Sendable () -> Linuxhost?, again: Dialling? = nil,
                  _ configure: (inout EndpointDial.Config) -> Void = { _ in }) throws -> Dialling {
        let state = try again?.state ?? { () throws -> URL in
            let folder = scratch.url("spoke-state")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            return folder
        }()
        let run = try again?.run ?? scratch.shortFolder("spoke")
        let device = pc
        // Linuxhost's facts are none of a spoke's: each is the closed answer.
        let facts = EndpointFacts(
            status: { [self] in Self.value(lock.withLock { spokeStatuses[device.id] }) }, whois: { [self] in whois(.mac, $0) },
            route: { _, _ in .notExact("a spoke serves nothing") }, table: { "" }, unprivilegedPortStart: { nil }, tailscaleOperator: { .named(nil) },
            origin: { _ in .inDoubt("a spoke has none") }, peerUID: { [self] _ in lock.withLock { spokeControlUID } })
        var config = EndpointDial.Config(ownerUID: pcSpoke.uid, stateFolder: state.path, runFolder: run.path, facts: facts)
        config.trustBase = base.path
        config.trustOwner = Self.asRoot
        config.links = true
        config.connect = { [self] in dial(linuxhost(), from: device, $0, $1, $2) }
        config.dialer = { $0.backoff = { _ in 0.05 } }
        let box = WeakBox<Dialling>()
        config.onOutcome = { box.value?.took($0) }
        configure(&config)
        let made = Dialling(endpoint: try EndpointDial(config), state: state, run: run)
        box.value = made
        lock.withLock { dialling.append(made) }
        return made
    }

    /// Linuxhost's pin of a dialling endpoint on the PC.
    func pin(of dialling: Dialling) throws -> NodePin {
        try #require(NodePin(fingerprint: dialling.endpoint.fingerprint, stableID: pc.id, name: pc.name))
    }

    /// A dialler's `connect`: to `linuxhost`'s backend as Serve makes it, then the upgrade.
    private func dial(_ linuxhost: Linuxhost?, from device: Device, _ address: String, _ name: String, _ port: UInt16) -> Result<NodeLinkDialer.Dialed, NodeEndpoint.Refusal> {
        counted("dials")
        guard let linuxhost, let fd = try? connect(to: linuxhost, from: device) else { return .failure(.init("linuxhost isn't there")) }
        guard let rest = NodeLinkUpgrade.client(fd: fd, host: "\(name):\(port)") else {
            Sys.close(fd)
            return .failure(.init("the upgrade wasn't answered 101"))
        }
        return .success(.init(transport: SocketLinkTransport(fd: fd, client: true, rest: rest), remote: .init(address, port)))
    }

    final class Box<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var held: T?
        var value: T? {
            get { lock.withLock { held } }
            set { lock.withLock { held = newValue } }
        }
    }

    final class WeakBox<T: AnyObject>: @unchecked Sendable {
        private let lock = NSLock()
        private weak var held: T?
        var value: T? {
            get { lock.withLock { held } }
            set { lock.withLock { held = newValue } }
        }
    }

    // MARK: Serve's part: a connection with its row and its PROXY header

    static func proxyHeader(from source: String, port: UInt16, to destination: String = "100.64.0.1", _ destinationPort: UInt16 = NodeLinks.originPort) -> [UInt8] {
        func octets(_ address: String) -> [UInt8] { address.split(separator: ".").compactMap { UInt8($0) } }
        return ProxyHeader.signature + [0x21, 0x11, 0x00, 0x0C] + octets(source) + octets(destination)
            + [UInt8(port >> 8), UInt8(port & 0xFF), UInt8(destinationPort >> 8), UInt8(destinationPort & 0xFF)]
    }

    /// A connection to the endpoint's backend as tailscaled makes one: its row in the table before it connects (`uid`:
    /// whose the row says it is; nil: no row), then the PROXY header naming `device` (nil: none sent).
    func connect(to linuxhost: Linuxhost, uid: Int? = 0, from device: Device?) throws -> Int32 {
        let fd = socket(AF_INET, Platform.Sockets.stream, 0)
        try #require(fd >= 0)
        Platform.Sockets.noSigPipe(socket: fd)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        var bound = address
        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        try #require(withUnsafePointer(to: &bound) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) } } == 0)
        let port = try #require(Platform.TCP.localPort(fd))
        if let uid { lock.withLock { rows[port] = uid } }
        var remote = address
        remote.sin_port = linuxhost.port.bigEndian
        // Not an expectation: a dialer whose linuxhost is down finds the port closed, and that is its case to handle.
        guard withUnsafePointer(to: &remote, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Foundation.connect(fd, $0, size) } }) == 0 else {
            let code = errno
            Sys.close(fd)
            throw Platform.Errno(code: code)
        }
        if let device { _ = SocketIO.write(fd, Data(Self.proxyHeader(from: device.address, port: port))) }
        return fd
    }

    /// A reader's request as the endpoint's own page sends it: `GET /ws` (an upgrade from this origin's page), or an
    /// asset by top-level navigation (`/`) or by the page (any other path).
    func readerRequest(_ target: String = "/ws") -> Data {
        var head = "GET \(target) HTTP/1.1\r\nHost: \(linux.name):\(NodeLinks.originPort)\r\n"
        if target == "/ws" {
            head += "Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n"
            head += "Origin: https://\(linux.name):\(NodeLinks.originPort)\r\nSec-Fetch-Site: same-origin\r\n"
        } else if target == "/" {
            head += "Sec-Fetch-Site: none\r\nSec-Fetch-Mode: navigate\r\n"
        } else {
            head += "Sec-Fetch-Site: same-origin\r\n"
        }
        return Data((head + "\r\n").utf8)
    }

    /// A reader's request from `device`, and the endpoint's decision on it (its first outcome that isn't an admitted
    /// reader's end): the connection when it was admitted as `device`'s reader, nil (closed) otherwise.
    func reader(from device: Device, on linuxhost: Linuxhost, _ target: String = "/ws") async throws -> Int32? {
        let before = linuxhost.outcomes.filter { $0.closedAt != .reader }.count
        let fd = try connect(to: linuxhost, from: device)
        _ = SocketIO.write(fd, readerRequest(target))
        guard await eventually({ linuxhost.outcomes.filter { $0.closedAt != .reader }.count > before }) else {
            Sys.close(fd)
            return nil
        }
        let decided = linuxhost.outcomes.filter { $0.closedAt != .reader }[before]
        guard decided.closedAt == nil, decided.why == NodeEndpoint.readerAdmittedWords, decided.device == device.id else {
            Sys.close(fd)
            return nil
        }
        return fd
    }

    /// Whether `fd` is still open with nothing sent on it, now (no wait).
    static func isOpen(_ fd: Int32) -> Bool {
        var watched = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        return poll(&watched, 1, 0) == 0
    }

    /// Whether the endpoint closed `fd` having sent nothing.
    static func closedUnread(_ fd: Int32) -> Bool {
        var watched = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&watched, 1, Int32(hangGuard * 1000)) > 0 else { return false }
        var byte: UInt8 = 0
        // The end of the stream, or a reset (the endpoint closed with this side's bytes unread): no byte either way.
        return read(fd, &byte, 1) <= 0
    }

    /// The `/node` upgrade on a Serve connection from `device`: the link's transport from the dialling side.
    /// `sending`: the largest message the dialling side may send (past the endpoint's cap, for the cases about it).
    func upgrade(to linuxhost: Linuxhost, from device: Device, extra: [(String, String)] = [],
                 sending: Int = SocketLinkTransport.mostBytes) throws -> SocketLinkTransport? {
        let fd = try connect(to: linuxhost, from: device)
        guard let rest = NodeLinkUpgrade.client(fd: fd, host: "\(linux.name):\(NodeLinks.originPort)", extra: extra) else {
            Sys.close(fd)
            return nil
        }
        return SocketLinkTransport(fd: fd, client: true, rest: rest, sending: sending)
    }

    /// A link by hand, through `ready`: for the cases that then send what a real node wouldn't. `spoke`: the Mac's
    /// unless named.
    func link(to linuxhost: Linuxhost, key: NodeKey? = nil, from spoke: Spoke? = nil, extra: [(String, String)] = [],
              sending: Int = SocketLinkTransport.mostBytes) throws -> SocketLinkTransport? {
        let spoke = spoke ?? macSpoke
        guard let transport = try upgrade(to: linuxhost, from: spoke.device, extra: extra, sending: sending) else { return nil }
        guard try prove(transport, to: linuxhost, key: key ?? spoke.key, as: spoke.device) else {
            transport.close()
            return nil
        }
        return transport
    }

    /// The dialling half of the proofs on an upgraded connection: the Mac's unless `device` names another spoke.
    func prove(_ transport: SocketLinkTransport, to linuxhost: Linuxhost, key: NodeKey? = nil, as device: Device? = nil) throws -> Bool {
        let key = key ?? macKey
        let pinned = try linuxPin(fingerprint: linuxhost.endpoint.fingerprint)
        return NodeLinkHandshake.dial(over: transport, spki: key.spki, sign: { key.sign($0) }, origin: NodeLinks.origin(name: linux.name),
                                      ownStableID: (device ?? mac).id, pinned: pinned, deadline: Date().addingTimeInterval(hangGuard))
    }

    // MARK: The Mac's role

    final class Attempts: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [String] = []
        func took(_ why: String?) { lock.withLock { seen.append(why ?? "linked") } }
        var all: [String] { lock.withLock { seen } }
        func refused(_ why: String) -> Bool { all.contains { $0.contains(why) } }
    }

    /// A dialer in the Mac role towards `linuxhost` (or another spoke's: `spoke`, its own key, trust file, status and
    /// summary): its connection plays Serve.
    func dialer(to linuxhost: @escaping @Sendable () -> Linuxhost?, as spoke: Spoke? = nil, key: NodeKey? = nil, store: PeerStore? = nil,
                attempts: Attempts = Attempts(),
                _ configure: (inout NodeLinkDialer.Config) -> Void = { _ in }) -> (dialer: NodeLinkDialer, store: PeerStore, attempts: Attempts) {
        let spoke = spoke ?? macSpoke
        let key = key ?? spoke.key
        let device = spoke.device
        let store = store ?? PeerStore(mask: { Redaction.secrets(in: $0) })
        let trust = TrustReader(side: .mac, uid: spoke.uid, base: base.path, owner: Self.asRoot)
        var config = NodeLinkDialer.Config(
            trust: trust,
            status: { [self] in device == mac ? status(.mac) : Self.value(lock.withLock { spokeStatuses[device.id] }) },
            whois: { [self] in whois(.mac, $0) },
            connect: { [self] in dial(linuxhost(), from: device, $0, $1, $2) },
            spki: key.spki, sign: { key.sign($0) }, summary: { [self] in lock.withLock { summaries[device.id] } }, store: store)
        config.links = true
        config.backoff = { _ in 0.05 }
        config.onAttempt = { attempts.took($0) }
        configure(&config)
        return (NodeLinkDialer(config), store, attempts)
    }

    // MARK: Summaries

    static func summary(_ titles: [String], seq: Int = 1, state: NodeSummary.State = .working, question: String? = nil,
                        mask: (String) -> String = { Redaction.secrets(in: $0) }) -> NodeSummary {
        NodeSummary.make(seq: seq, sources: titles.enumerated().map {
            .init(id: "s\($0.offset)", project: "p1", title: $0.element, state: state, question: question, activity: 1_700_000_000 + $0.offset, kind: .plain)
        }, mask: mask).summary
    }
}

extension PeerStore {
    var titles: [String] { card(now: Date())?.sessions?.map(\.title) ?? [] }
    /// The titles in the card of `id` alone.
    func titles(of id: String) -> [String] { card(of: id, now: Date())?.sessions?.map(\.title) ?? [] }
}
