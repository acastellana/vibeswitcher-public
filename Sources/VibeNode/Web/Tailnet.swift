import Foundation
import VibeCore

/// Where the node's page is on the user's tailnet (the remote access note, docs/superpowers/specs/2026-11-20-v2-remote-access.md):
/// this machine's Tailscale IPv4 address, which the tailnet listener binds, and its MagicDNS name, the page's one
/// origin there. Never the address as a name: a phone whose Tailscale is off routes 100.64.0.0/10 to its carrier, and
/// a page bookmarked by address would send its token there; a tailnet's `ts.net` name doesn't resolve without Tailscale.
public struct TailnetPlace: Equatable, Sendable {
    /// The numeric IPv4 address bound: in 100.64.0.0/10, on one of this machine's interfaces.
    public var address: String
    /// The MagicDNS name, lowercase, with no final dot: `<machine>.<tailnet>.ts.net`.
    public var name: String

    public init(address: String, name: String) {
        self.address = address
        self.name = name
    }
}

/// Finding the `TailnetPlace` from `tailscale status --json`. Nothing here changes the network or Tailscale's settings,
/// and nothing installs Tailscale: when it isn't there, or isn't running, the answer says so.
///
/// - **The program.** Only a `tailscale` only root can change, at one of `places` (`Platform.Tools.onlyRootCanChange`,
///   as git is found): a worker's `~/.local/bin/tailscale` could otherwise name another network's address. It is run
///   with `environment` alone and for `patience` seconds at most.
/// - **The answer.** `BackendState` `Running`; MagicDNS on; `Self.DNSName` a `ts.net` name of letters, digits, `-`
///   and `.`; the first IPv4 address of `Self.TailscaleIPs` in Tailscale's range (`Platform.TCP.isTailscaleAddress`);
///   and that address on one of this machine's interfaces now.
public enum Tailnet {
    /// Where a `tailscale` is looked for, in this order: the Mac's root-owned copy of the app (the two-node design's
    /// T0, `TailnetMacCopy`: when it is there, it alone is run), Linux's packages, Homebrew's, the Mac app's.
    public static let places = [MacNodeSetup.tailscaleProgram, "/usr/bin/tailscale", "/usr/sbin/tailscale", "/usr/local/bin/tailscale",
                                "/opt/homebrew/bin/tailscale", "/Applications/Tailscale.app/Contents/MacOS/Tailscale"]
    /// The environment `tailscale` runs with: nothing inherited. `TAILSCALE_BE_CLI`: the Mac app's one program is both
    /// its window and its command line, and started with no terminal it opens the window (Sources/VibeSwitcher/Tailscale.swift).
    public static let environment = ["PATH=/usr/bin:/bin:/usr/sbin:/sbin", "LANG=C", "TAILSCALE_BE_CLI=1"]
    /// Seconds `tailscale status --json` has.
    public static let patience: TimeInterval = 5
    /// The longest name taken (DNS's limit).
    static let longestName = 253

    /// Finds the place: a `TailnetPlace`, or why there is none.
    public typealias Finder = @Sendable () -> Result<TailnetPlace, WebTokens.Refusal>

    /// This machine's place, asked of its `tailscale` now. Blocks up to `patience` seconds: never on the engine's queue.
    public static func find() -> Result<TailnetPlace, WebTokens.Refusal> {
        let program: String
        switch trustedProgram() {
        case .failure(let refusal): return .failure(refusal)
        case .success(let found): program = found
        }
        guard let output = Platform.Tools.output([program, "status", "--json"], timeout: patience, environment: environment) else {
            return .failure(.init("`\(program) status --json` didn't answer within \(Int(patience)) s: is Tailscale running? Start it and log in"))
        }
        return place(statusJSON: Data(output.utf8), interfaces: Platform.TCP.interfaceAddresses())
    }

    static func trustedProgram() -> Result<String, WebTokens.Refusal> {
        trustedProgram(copy: TailnetMacCopy(), places: places, exists: { FileManager.default.fileExists(atPath: $0) }, status: { Platform.Tools.fileStatus($0) })
    }

    /// The program every read runs: where the Mac's root-owned copy is there (anything at its place), that copy,
    /// checked now, or nothing: a copy that fails its check is never passed over for another place. Else the first of
    /// `places` only root can change.
    static func trustedProgram(copy: TailnetMacCopy, places: [String], exists: (String) -> Bool,
                               status: (String) -> Platform.Tools.FileStatus?) -> Result<String, WebTokens.Refusal> {
        if copy.isThere { return macProgram(copy) }
        return program(places: places.filter { $0 != copy.program }, exists: exists, status: status)
    }

    /// Called off the engine queue with the numeric endpoint from the accepted socket: the login it verified
    /// (Tailscale's numeric user id, as decimal text), or why it couldn't.
    public typealias LoginCheck = @Sendable (_ endpoint: String) -> Result<String, WebTokens.Refusal>

    /// This machine's own Tailscale login now (its numeric user id, as decimal text), or why it has none. Off the
    /// engine's queue.
    public typealias OwnLogin = @Sendable () -> Result<String, WebTokens.Refusal>

    static let unverified = WebTokens.Refusal("Tailscale couldn't verify this connection. Check that both devices are signed in and try again.")

    public static let checkLogin: LoginCheck = { endpoint in
        guard case .success(let program) = trustedProgram() else { return .failure(unverified) }
        return login(endpoint: endpoint, program: program, timeout: patience)
    }

    /// This machine's login asked of the root-only `tailscale` (`ownLogin`'s production answer).
    public static let ownLogin: OwnLogin = {
        guard case .success(let program) = trustedProgram() else { return .failure(unverified) }
        return own(program: program, timeout: patience)
    }

    /// Ask for the peer and current machine account on each connection. An account switch must apply even if the
    /// listener stays bound. Login names only come from the local daemon, and never appear in the response. The answer
    /// is the machine's numeric user id (the peer's login name the same): what a tailnet token is kept with
    /// (`WebAccess.bindsLogin`).
    static func login(endpoint: String, program: String, timeout: TimeInterval) -> Result<String, WebTokens.Refusal> {
        guard let peer = answer(program, ["whois", "--json", endpoint], timeout: timeout), untagged(peer["Node"]),
              let peerLogin = loginName(peer["UserProfile"]),
              let own = own(answer(program, ["status", "--json"], timeout: timeout)) else { return .failure(unverified) }
        guard peerLogin.utf8.elementsEqual(own.login.utf8) else {
            return .failure(.init("Sign in to the same Tailscale account as this computer to open this page."))
        }
        return .success(String(own.id))
    }

    /// The machine's own login now, from `status --json` alone: the numeric id, or why there is none.
    static func own(program: String, timeout: TimeInterval) -> Result<String, WebTokens.Refusal> {
        guard let own = own(answer(program, ["status", "--json"], timeout: timeout)) else { return .failure(unverified) }
        return .success(String(own.id))
    }

    /// `status --json`'s own login: running, this device untagged, its user's numeric id and login name.
    static func own(_ status: NodeWire.Value?) -> (id: Int, login: String)? {
        guard let status, status["BackendState"]?.string == "Running", let device = status["Self"], untagged(device),
              let id = device["UserID"]?.int, id > 0, let login = loginName(status["User"]?[String(id)]) else { return nil }
        return (id, login)
    }

    static func answer(_ program: String, _ arguments: [String], timeout: TimeInterval) -> NodeWire.Value? {
        guard let ran = NodeStarter.run(program, arguments, environment: environment, timeout: timeout), ran.status == 0 else { return nil }
        return NodeWire.decode(NodeWire.Value.self, Data(ran.output.utf8))
    }

    static func untagged(_ node: NodeWire.Value?) -> Bool {
        guard let fields = node?.object else { return false }
        // Tailscale omits an empty tags list, or encodes its nil slice as null.
        let tags = fields["Tags"]
        return tags == nil || tags == .null || tags == .array([])
    }

    static func loginName(_ profile: NodeWire.Value?) -> String? {
        guard let login = profile?["LoginName"]?.string, !login.isEmpty,
              login.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        return login
    }

    /// The first of `places` that exists and only root can change. None exists: Tailscale isn't installed. One exists
    /// that a process of the user's could change: refused, naming it.
    static func program(places: [String], exists: (String) -> Bool, status: (String) -> Platform.Tools.FileStatus?) -> Result<String, WebTokens.Refusal> {
        let present = places.filter(exists)
        if let trusted = present.first(where: { Platform.Tools.onlyRootCanChange($0, status: status) }) { return .success(trusted) }
        guard let first = present.first else {
            return .failure(.init("Tailscale isn't installed here (no `tailscale` at \(places.joined(separator: ", "))): VibeSwitcher doesn't install it; install it and log in, then run this again"))
        }
        return .failure(.init("\(first) is a link, or a process of yours could change it: only a `tailscale` that only root can change, in folders only root can change, is run"))
    }

    /// The place `tailscale status --json` names, when `interfaces` (this machine's addresses) hold its address.
    static func place(statusJSON: Data, interfaces: [String]) -> Result<TailnetPlace, WebTokens.Refusal> {
        guard let status = (try? JSONSerialization.jsonObject(with: statusJSON)) as? [String: Any] else {
            return .failure(.init("`tailscale status --json` gave no status this build can read"))
        }
        let state = status["BackendState"] as? String ?? "unknown"
        guard state == "Running" else {
            return .failure(.init("Tailscale isn't connected (its state: \(ConfigSeal.inert(state, limit: 40))): open Tailscale and log in"))
        }
        guard let own = status["Self"] as? [String: Any] else { return .failure(.init("`tailscale status --json` names no device for this machine")) }
        let tailnet = status["CurrentTailnet"] as? [String: Any]
        guard tailnet?["MagicDNSEnabled"] as? Bool == true else {
            return .failure(.init("MagicDNS is off on this tailnet: the page is reached only by this machine's tailnet name, never its address (a phone with Tailscale off would send its token to the carrier's network); turn MagicDNS on in Tailscale's admin console › DNS"))
        }
        guard let name = Self.name(own["DNSName"] as? String) else {
            return .failure(.init("Tailscale gives this machine no MagicDNS name (`*.ts.net`)"))
        }
        let addresses = own["TailscaleIPs"] as? [String] ?? []
        guard let address = addresses.first(where: { $0.contains(".") && Platform.TCP.isTailscaleAddress($0) }) else {
            return .failure(.init("Tailscale gives this machine no IPv4 address in 100.64.0.0/10"))
        }
        guard interfaces.contains(address) else {
            return .failure(.init("\(address), this machine's Tailscale address, is on none of its interfaces: is Tailscale up here?"))
        }
        return .success(TailnetPlace(address: address, name: name))
    }

    /// A MagicDNS name as the page's origin takes it: lowercase, its final dot dropped, ending `.ts.net`, labels of
    /// letters, digits and `-` only. Nil for anything else.
    public static func name(_ given: String?) -> String? {
        guard var name = given?.lowercased() else { return nil }
        if name.hasSuffix(".") { name.removeLast() }
        guard name.utf8.count <= longestName, name.hasSuffix(".ts.net") else { return nil }
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 3, labels.allSatisfy({ label in
            !label.isEmpty && label.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
                && label.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
        }) else { return nil }
        return name
    }
}

/// How `tailscale serve` hands a reader's connection to the node's backend (the seamless design's part 2, slice 1's
/// measurement): an HTTPS proxy (`--https`, serve terminates TLS and speaks HTTP to the backend) or TLS-terminated TCP
/// with a PROXY header (`--tls-terminated-tcp --proxy-protocol=2`). Slice 1 chose TLS-terminated TCP; the HTTPS proxy is
/// off (it pools backend connections across devices), and its entry is never exact.
public enum ServeMode: String, CaseIterable, Sendable {
    case httpsProxy
    case tlsTerminatedTCP
}

/// What `Tailnet.serveExact` found: the node's one serve entry, exactly, and no other way to the backend; or why not,
/// in words for the loopback page.
public enum ServeCheck: Equatable, Sendable {
    case exact
    case notExact(String)
}

/// One of the user's other devices, as the root-only `tailscale status --json` names it: signed in to this machine's
/// own login, untagged, not shared in, its key unexpired. No login name and no address.
public struct TailnetPeer: Equatable, Sendable {
    /// Tailscale's stable node id (`ID`, e.g. `nAbc123CNTRL`): what a block and the 30 s look go by.
    public var id: String
    /// Its MagicDNS name, as `Tailnet.name` takes it.
    public var name: String
    /// Its system, as Tailscale reports it, made inert (`ConfigSeal.inert`).
    public var os: String
    public var online: Bool

    public init(id: String, name: String, os: String, online: Bool) {
        self.id = id
        self.name = name
        self.os = os
        self.online = online
    }
}

/// `Tailnet.peers`' answer: this machine's own login and stable id, and its eligible peers, sorted by name.
public struct TailnetPeers: Equatable, Sendable {
    /// This machine's owner: Tailscale's numeric user id.
    public var userID: Int
    /// This machine's stable node id: a reader whose device is this one is refused by it (slice 3).
    public var selfID: String
    public var peers: [TailnetPeer]
    /// This machine's MagicDNS name, as `Tailnet.name` takes it (nil: it has none), its system made inert as a peer's,
    /// and whether Tailscale sees it online: what the Network page names as this node (`network.peers`' `this`).
    public var selfName: String?
    public var selfOS: String
    public var selfOnline: Bool
    /// Whether MagicDNS is on for this tailnet (`CurrentTailnet.MagicDNSEnabled` true): off, `network.peers` isn't known.
    public var magicDNS: Bool

    public init(userID: Int, selfID: String, peers: [TailnetPeer], selfName: String? = nil, selfOS: String = "",
                selfOnline: Bool = false, magicDNS: Bool = false) {
        self.userID = userID
        self.selfID = selfID
        self.peers = peers
        self.selfName = selfName
        self.selfOS = selfOS
        self.selfOnline = selfOnline
        self.magicDNS = magicDNS
    }
}

/// Who Tailscale's operator is (`tailscale debug prefs`' `OperatorUser`). Any answer but `.none` is an operator: an
/// operator account could add a route to the backend (C13), and an answer that can't be read can't show there is none.
public enum TailscaleOperator: Equatable, Sendable {
    /// `OperatorUser` present and empty.
    case none
    /// An account is the operator: its name, made inert, or nil when the answer couldn't be read (no trusted program,
    /// no answer within `patience`, a failing exit, not JSON, `OperatorUser` absent or not text).
    case named(String?)

    public var isAnOperator: Bool { self != .none }
}

/// The seamless design's Tailscale reads (slice 2): every one through the root-only `tailscale` (`trustedProgram`),
/// with `environment` alone and `patience` seconds at most, and every unknown, unreadable or unparsable answer failing
/// closed. Nothing here changes Tailscale: the commands run are `status --json`, `serve status --json` and `debug prefs`.
extension Tailnet {
    /// The port the node's https origin is served on, `https://<name>:47830` (443 is linuxhost's own).
    public static let servePort = 47830
    /// The backend's port, on 127.0.0.1, held by the root socket unit (part 1).
    public static let serveBackendPort = 47831
    /// The backend as the setup line names it, and as `serve status --json` must hold it: a TLS-terminated TCP forward's.
    static let serveForwardTarget = "127.0.0.1:\(serveBackendPort)"
    /// The PROXY protocol version the TCP mode's entry asks for.
    static let serveProxyProtocol = 2
    /// `serve status --json`'s top-level fields (Tailscale's `ipn.ServeConfig`). Any other is a field this build can't
    /// read routes from: not exact.
    static let serveConfigFields: Set<String> = ["TCP", "Web", "Services", "AllowFunnel", "Foreground"]

    /// The machine's eligible peers now (`TailnetPeers`), or why there are none to name. Off the engine's queue.
    public static func peers(now: Date = Date()) -> Result<TailnetPeers, WebTokens.Refusal> {
        peers(program: try? trustedProgram().get(), timeout: patience, now: now)
    }

    /// Whether Tailscale serves the node's one entry for `mode` on `port` of `name`, exactly, with no other route to
    /// the backend in any spelling and no Funnel on it. Off the engine's queue.
    public static func serveExact(mode: ServeMode, name: String, port: Int = servePort, backendPort: Int = serveBackendPort) -> ServeCheck {
        serveExact(program: try? trustedProgram().get(), timeout: patience, mode: mode, name: name, port: port, backendPort: backendPort)
    }

    /// Tailscale's operator now: `.none` only when `OperatorUser` is read and empty. Off the engine's queue.
    public static func anyOperator() -> TailscaleOperator {
        anyOperator(program: try? trustedProgram().get(), timeout: patience)
    }

    static func peers(program: String?, timeout: TimeInterval, now: Date) -> Result<TailnetPeers, WebTokens.Refusal> {
        guard let program, let status = answer(program, ["status", "--json"], timeout: timeout) else { return .failure(unverified) }
        return peers(status: status, now: now)
    }

    static func serveExact(program: String?, timeout: TimeInterval, mode: ServeMode, name: String, port: Int = servePort,
                           backendPort: Int = serveBackendPort) -> ServeCheck {
        guard let program else { return .notExact("No `tailscale` only root can change was found, so what it serves can't be read.") }
        guard let ran = NodeStarter.run(program, ["serve", "status", "--json"], environment: environment, timeout: timeout), ran.status == 0 else {
            return .notExact("`tailscale serve status --json` failed or didn't answer within \(Int(timeout.rounded(.up))) s.")
        }
        return serveExact(statusJSON: Data(ran.output.utf8), mode: mode, name: name, port: port, backendPort: backendPort)
    }

    static func anyOperator(program: String?, timeout: TimeInterval) -> TailscaleOperator {
        guard let program, let prefs = answer(program, ["debug", "prefs"], timeout: timeout) else { return .named(nil) }
        return anyOperator(prefs: prefs)
    }

    /// `debug prefs`' operator: absent (Tailscale omits it when empty: slice 1's §7, after `set --operator=`) or empty
    /// is none; text is that account; anything else (null, not text, prefs not an object) is an operator, unnamed.
    static func anyOperator(prefs: NodeWire.Value) -> TailscaleOperator {
        guard let fields = prefs.object else { return .named(nil) }
        guard let value = fields["OperatorUser"] else { return .none }
        guard let user = value.string else { return .named(nil) }
        return user.isEmpty ? .none : .named(ConfigSeal.inert(user, limit: 64))
    }

    /// The peers `status --json` names, when this machine is running, untagged and has a stable id and an owner: each
    /// peer of the same numeric user id, untagged, not shared in, not expired (`Expired`, or `KeyExpiry` before `now`),
    /// with a stable id and a MagicDNS name. A peer with this machine's id, or whose id another peer also has, is left
    /// out; so is any whose fields aren't of the types Tailscale gives.
    static func peers(status: NodeWire.Value, now: Date) -> Result<TailnetPeers, WebTokens.Refusal> {
        guard let own = own(status), let selfID = stableID(status["Self"]?["ID"]) else { return .failure(unverified) }
        guard let table = fieldsOf(status["Peer"]) else { return .failure(unverified) }
        var found: [TailnetPeer] = []
        for peer in table.values {
            guard let id = stableID(peer["ID"]), id != selfID, peer["UserID"]?.int == own.id, untagged(peer),
                  isFalse(peer["ShareeNode"]), isFalse(peer["Expired"]), unexpired(peer["KeyExpiry"], now: now),
                  let name = name(peer["DNSName"]?.string) else { continue }
            let os = peer["OS"]?.string ?? ""
            found.append(TailnetPeer(id: id, name: name, os: ConfigSeal.inert(os, limit: 40), online: peer["Online"]?.bool ?? false))
        }
        // An id two peers claim is ambiguous, whatever the other one is: neither is named.
        let counts = Dictionary(table.values.compactMap { stableID($0["ID"]) }.map { ($0, 1) }, uniquingKeysWith: +)
        let peers = found.filter { counts[$0.id] == 1 }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        let device = status["Self"]
        return .success(TailnetPeers(userID: own.id, selfID: selfID, peers: peers, selfName: name(device?["DNSName"]?.string),
                                     selfOS: ConfigSeal.inert(device?["OS"]?.string ?? "", limit: 40),
                                     selfOnline: device?["Online"]?.bool ?? false,
                                     magicDNS: status["CurrentTailnet"]?["MagicDNSEnabled"]?.bool == true))
    }

    /// A map Tailscale omits when empty (absent or null is empty); anything but an object is unreadable (nil).
    private static func fieldsOf(_ value: NodeWire.Value?) -> [String: NodeWire.Value]? {
        guard let value, value != .null else { return [:] }
        return value.object
    }

    /// A flag Tailscale omits when false: absent, null or false.
    private static func isFalse(_ value: NodeWire.Value?) -> Bool {
        value == nil || value == .null || value == .bool(false)
    }

    /// No key expiry (absent or null), or one after `now`. Unreadable is expired.
    private static func unexpired(_ value: NodeWire.Value?, now: Date) -> Bool {
        guard let value, value != .null else { return true }
        guard let text = value.string, let date = rfc3339(text) else { return false }
        return date > now
    }

    private static func rfc3339(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    /// A stable node id: 1 to 64 ASCII letters and digits.
    private static func stableID(_ value: NodeWire.Value?) -> String? {
        guard let id = value?.string, (1...64).contains(id.utf8.count),
              id.unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.alphanumerics.contains($0) }) else { return nil }
        return id
    }

    /// `serveExact` on `serve status --json`'s text. Exact means all of:
    /// - the text parses as a JSON object of `ipn.ServeConfig`'s top-level fields only (`serveConfigFields`);
    /// - the backend's port appears exactly once, in the decoded strings (keys and values, in any spelling: any host,
    ///   any scheme, leading zeros, a bare port) and in the raw text alike (so neither a duplicated key nor an escape
    ///   hides a second), and that once is the entry's target;
    /// - the entry is exactly the setup line's, TLS-terminated TCP with PROXY v2 (`TCP[port]`
    ///   `{"TCPForward":serveForwardTarget,"TerminateTLS":name,"ProxyProtocol":2}`, as slice 1 recorded it, and no web entry);
    ///   `mode` the HTTPS proxy (off since slice 1) is never exact;
    /// - nothing else is on `port`: no web entry for another name, no Funnel (`AllowFunnel`), no foreground serve.
    ///
    /// Other ports, other names and services that don't reach the backend (linuxhost's 443) are left as they are.
    /// `backendPort`: the backend the entry forwards to, on 127.0.0.1 (seamless 5's 47831; the two-node endpoint's 847).
    static func serveExact(statusJSON: Data, mode: ServeMode, name: String, port: Int = servePort,
                           backendPort: Int = serveBackendPort) -> ServeCheck {
        // Slice 1 chose TLS-terminated TCP with PROXY v2: serve's HTTPS proxy pools backend connections across devices,
        // so its entry is never this node's (docs/process/v2-serve-measured.md §2).
        guard mode == .tlsTerminatedTCP else {
            return .notExact("Tailscale serves this node over its HTTPS proxy, which is off: the setup line's entry is TLS-terminated TCP with PROXY.")
        }
        let unreadable = ServeCheck.notExact("Tailscale's serve configuration couldn't be read, so this node can't tell it serves only its own entry.")
        guard let name = Self.name(name), (1...65535).contains(port), (1...65535).contains(backendPort), port != backendPort,
              let text = String(data: statusJSON, encoding: .utf8),
              let config = NodeWire.decode(NodeWire.Value.self, statusJSON), let fields = config.object else { return unreadable }
        guard Set(fields.keys).isSubset(of: serveConfigFields) else { return unreadable }
        let mentions = BackendMentions(port: backendPort)
        let routes = mentions.decoded(in: config)
        guard routes == 1, mentions.raw(in: text) == 1 else {
            return .notExact(routes == 0 ? "Tailscale doesn't serve this node's entry on port \(port)."
                : "Tailscale serves another route to this node's backend (127.0.0.1:\(backendPort)).")
        }
        guard let tcp = fieldsOf(fields["TCP"]), let web = fieldsOf(fields["Web"]), let funnel = fieldsOf(fields["AllowFunnel"]),
              let foreground = fieldsOf(fields["Foreground"]) else { return unreadable }
        let hostPort = "\(name):\(port)"
        // The entry slice 1 recorded (`TCPForward`, `TerminateTLS`, `ProxyProtocol` 2) and no web entry on the port.
        let entry = tcp[String(port)] == .object(["TCPForward": .string("127.0.0.1:\(backendPort)"), "TerminateTLS": .string(name),
                                                  "ProxyProtocol": .int(serveProxyProtocol)])
            && web[hostPort] == nil
        guard entry else {
            return .notExact("Tailscale's entry on port \(port) isn't the one the setup line sets for this node.")
        }
        // Anything else on the port: a listener port that isn't a number can't be ruled out.
        let otherWeb = web.keys.filter { $0 != hostPort }
        guard tcp.keys.allSatisfy({ key in Int(key).map { $0 != port || key == String(port) } ?? false }), otherWeb.allSatisfy({ hostPortPort($0).map { $0 != port } ?? false }) else {
            return .notExact("Tailscale serves something else on port \(port).")
        }
        for (key, allowed) in funnel where allowed != .bool(false) {
            guard let on = hostPortPort(key), on != port else {
                return .notExact("Tailscale Funnel is on for port \(port): the public internet could reach it.")
            }
        }
        for session in foreground.values {
            guard touchesPort(session, port) == false else { return .notExact("A foreground `tailscale serve` uses port \(port).") }
        }
        return .exact
    }

    /// The port of a `host:port` key, nil if it has none.
    private static func hostPortPort(_ key: String) -> Int? {
        guard let colon = key.lastIndex(of: ":"), let port = Int(key[key.index(after: colon)...]), (0...65535).contains(port) else { return nil }
        return port
    }

    /// Whether a foreground serve configuration has anything on `port`, or anything this build can't read (true then).
    private static func touchesPort(_ config: NodeWire.Value, _ port: Int) -> Bool {
        guard let fields = config.object, Set(fields.keys).isSubset(of: serveConfigFields),
              let tcp = fieldsOf(fields["TCP"]), let web = fieldsOf(fields["Web"]), let funnel = fieldsOf(fields["AllowFunnel"]),
              let foreground = fieldsOf(fields["Foreground"]) else { return true }
        let listened = tcp.keys.map { Int($0) } + web.keys.map(hostPortPort) + funnel.keys.map(hostPortPort)
        return listened.contains { $0 == nil || $0 == port } || foreground.values.contains { touchesPort($0, port) }
    }

    /// How often a backend's port is named: in a string, `:<port>` not followed by a digit (`127.0.0.1:47831`,
    /// `[::1]:47831`, `tcp://localhost:047831/`, and `127.0.0.1:+47831`: Go's port parser takes a leading `+`), or the
    /// whole string the bare port; in raw JSON text, `:<port>` or a string that is the bare port.
    private struct BackendMentions {
        let inText: NSRegularExpression, bare: NSRegularExpression, bareInRaw: NSRegularExpression

        init(port: Int) {
            inText = try! NSRegularExpression(pattern: ":\\+?0*\(port)(?![0-9])")
            bare = try! NSRegularExpression(pattern: "^\\+?0*\(port)$")
            bareInRaw = try! NSRegularExpression(pattern: "\"\\+?0*\(port)\"")
        }

        private func matches(_ expression: NSRegularExpression, _ text: String) -> Int {
            expression.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
        }

        /// In the decoded configuration's strings, keys included.
        func decoded(in value: NodeWire.Value) -> Int {
            func named(_ text: String) -> Int { matches(inText, text) + matches(bare, text) }
            switch value {
            case .string(let text): return named(text)
            case .array(let items): return items.reduce(0) { $0 + decoded(in: $1) }
            case .object(let fields): return fields.reduce(0) { $0 + named($1.key) + decoded(in: $1.value) }
            case .null, .bool, .int, .double: return 0
            }
        }

        func raw(in text: String) -> Int { matches(inText, text) + matches(bareInRaw, text) }
    }
}
