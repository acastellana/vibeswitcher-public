import Foundation
import VibeCore

/// What the endpoint reads of its machine, each through a seam: Tailscale by the root-owned `tailscale` (`status`,
/// `whois`, what it serves, its operator), the kernel's table of TCP sockets, the low-port rule, and who is at the
/// other end of a Unix socket. Production: `machine(program:)`. A test gives a fixture `tailscale` and its own rows.
public struct EndpointFacts: Sendable {
    /// `tailscale status --json`, nil when it can't be read.
    public var status: @Sendable () -> NodeWire.Value?
    /// `tailscale whois --json <address:port>`.
    public var whois: @Sendable (_ source: String) -> NodeWire.Value?
    /// Whether Tailscale serves exactly the endpoint's one entry for `name` on `port`, with no other route to the
    /// backend and no operator (C13).
    public var route: @Sendable (_ name: String, _ port: UInt16) -> ServeCheck
    /// `/proc/net/tcp`.
    public var table: ServeProof.Table
    /// `net.ipv4.ip_unprivileged_port_start`, nil when it can't be read.
    public var unprivilegedPortStart: @Sendable () -> Int?
    /// The uid at the other end of a Unix socket (`SO_PEERCRED`).
    public var peerUID: @Sendable (Int32) -> uid_t?
    public var now: @Sendable () -> Date
    /// Tailscale's operator (`debug prefs`): what the readers' state names when one is set (C13). Admission doesn't
    /// read it alone: `route` refuses an operator too.
    public var tailscaleOperator: @Sendable () -> TailscaleOperator
    /// The origin's custody on `port`, by the root-owned Serve record (`/etc/vibeswitcher/serve-history`): readers are
    /// admitted only on an origin the record shows published and never retired.
    public var origin: @Sendable (_ port: UInt16) -> OriginCustody

    public init(status: @escaping @Sendable () -> NodeWire.Value?, whois: @escaping @Sendable (String) -> NodeWire.Value?,
                route: @escaping @Sendable (String, UInt16) -> ServeCheck, table: @escaping ServeProof.Table,
                unprivilegedPortStart: @escaping @Sendable () -> Int?, tailscaleOperator: @escaping @Sendable () -> TailscaleOperator,
                origin: @escaping @Sendable (UInt16) -> OriginCustody,
                peerUID: @escaping @Sendable (Int32) -> uid_t? = { Platform.Sockets.peerUID($0) }, now: @escaping @Sendable () -> Date = { Date() }) {
        self.status = status
        self.whois = whois
        self.route = route
        self.table = table
        self.unprivilegedPortStart = unprivilegedPortStart
        self.tailscaleOperator = tailscaleOperator
        self.origin = origin
        self.peerUID = peerUID
        self.now = now
    }

    /// Where the updater keeps the Serve record: root's, `0644`, appended to and never rewritten.
    public static let historyComponents = ["etc", "vibeswitcher", "serve-history"]
    /// The most of the record read: past it, the origin's custody is in doubt.
    public static let mostHistoryBytes = 1 << 20

    /// The origin's custody on `port` by the record's `bytes` (the updater's grammar, `vibeswitcher-endpoint-update`'s
    /// header): `held` only when every line is one of the record's kinds, the port's last `published`, `withdrawn` or
    /// `retired` event is `published`, and no `retired <port>` line is there at all. Anything else is in doubt.
    public static func custody(of port: UInt16, history bytes: Data) -> OriginCustody {
        guard bytes.allSatisfy({ $0 == 0x0A || (0x20...0x7E).contains($0) }), let text = String(data: bytes, encoding: .utf8) else {
            return .inDoubt("the Serve record isn't printable text")
        }
        let kinds: Set<Substring> = ["snapshot", "chosen", "published", "unhealthy", "healthy", "withdrawn", "retired"]
        let subject = Substring(String(port))
        var last: Substring?
        var retired = false
        for line in text.split(separator: "\n") {
            let words = line.split(separator: " ")
            guard words.count >= 2, kinds.contains(words[1]) else { return .inDoubt("the Serve record has a line this build doesn't read") }
            guard words.count >= 3, words[2] == subject else { continue }
            switch words[1] {
            case "retired": retired = true
            case "published", "withdrawn": last = words[1]
            default: break
            }
        }
        if retired { return .retired }
        guard last == "published" else { return .inDoubt("the Serve record doesn't show port \(port) published now") }
        return .held
    }

    /// The custody of `port` by this machine's record, read by the root walk; in doubt when it can't be read.
    public static func machineCustody(of port: UInt16, base: String = "/", owner: (String, uid_t) -> uid_t = { $1 }) -> OriginCustody {
        switch Platform.Files.readRootRecord(historyComponents, base: base, maxBytes: mostHistoryBytes, owner: owner) {
        case .failure(let why): return .inDoubt("the Serve record can't be read: \(why.description)")
        case .success(let bytes): return custody(of: port, history: bytes)
        }
    }

    /// Where the kernel says the first port an unprivileged account may bind.
    public static let portStartPath = "/proc/sys/net/ipv4/ip_unprivileged_port_start"

    /// This machine's, through the `tailscale` only root can change (`Tailnet.trustedProgram`); nil when there is none.
    public static func machine() -> EndpointFacts? {
        guard case .success(let program) = Tailnet.trustedProgram() else { return nil }
        return machine(program: program)
    }

    /// This machine's, through `program` (a `tailscale` only root can change), `Tailnet.environment` and `Tailnet.patience`.
    public static func machine(program: String) -> EndpointFacts {
        EndpointFacts(
            status: { Tailnet.answer(program, ["status", "--json"], timeout: Tailnet.patience) },
            whois: { Tailnet.answer(program, ["whois", "--json", $0], timeout: Tailnet.patience) },
            route: { name, port in
                let exact = Tailnet.serveExact(program: program, timeout: Tailnet.patience, mode: .tlsTerminatedTCP, name: name, port: Int(port),
                                               backendPort: Int(NodeLinks.backendPort))
                if case .notExact = exact { return exact }
                if case .named(let who) = Tailnet.anyOperator(program: program, timeout: Tailnet.patience) {
                    return .notExact("an account on this computer can change what Tailscale serves (its operator: \(who ?? "unreadable"))")
                }
                return .exact
            },
            table: ServeProof.procTable,
            unprivilegedPortStart: {
                (try? String(contentsOfFile: portStartPath, encoding: .utf8)).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            },
            tailscaleOperator: { Tailnet.anyOperator(program: program, timeout: Tailnet.patience) },
            origin: { machineCustody(of: $0) })
    }
}

/// The custody of the endpoint's origin, as the Serve record shows it.
public enum OriginCustody: Equatable, Sendable {
    /// Published, and never retired.
    case held
    /// Retired: never served again (the updater moves the setup to a new port).
    case retired
    /// The record can't be read, or doesn't show the origin published now: why.
    case inDoubt(String)
}

/// The endpoint's one admission order (the two-node design, "Admission, in one order"; the reviews' F3): every
/// connection on the Serve entry passes these steps in this order, and a failure at any of them closes the connection
/// unread, with no answer.
public enum EndpointAdmission {
    public enum Step: String, Sendable, Equatable {
        /// The endpoint's own check of the low-port rule fails: it serves nothing.
        case health
        /// 1: exactly one `ESTABLISHED` client-side row for the reversed 4-tuple, uid 0.
        case row
        /// 2: the first PROXY v2 header, its `src` a Tailscale address.
        case proxy
        /// 3: the request head within 8 KiB and 5 s; at most 32 connections, 8 of them with incomplete heads.
        case head
        /// 4: by the head alone: the link, a reader, or closed.
        case classify
        /// 5: the route's budget.
        case budget
        /// 6: `whois` of the PROXY `src` and this machine's `status`.
        case identity
        /// 7: the route's policy.
        case policy
        /// The link's proofs, after the upgrade.
        case handshake
        /// After a reader's admission: its connection ended (not yet served, revoked, or closed by the browser).
        case reader
    }

    public enum Route: Equatable, Sendable {
        /// Exactly `GET /node` with `Upgrade: websocket` and no `Origin`.
        case link
        /// A path in the page's file manifest.
        case readerAsset
        /// `GET /ws` with `Upgrade: websocket`.
        case readerSocket
    }

    /// Step 4. `manifest`: the exact targets of the endpoint's own page files (`EndpointPage.targets`; none when its
    /// folder is refused). Nothing else in the head is
    /// read: no header is identity, and a `/node` request with an `Origin` is refused.
    public static func classify(_ request: WebRequest, manifest: Set<String>) -> Route? {
        let upgrade = WebSocketHandshake.isAsked(by: request)
        if request.target == NodeLinks.path {
            return upgrade && request.headers.all("origin").isEmpty ? .link : nil
        }
        if request.target == "/ws" { return upgrade ? .readerSocket : nil }
        if !upgrade, manifest.contains(request.target) { return .readerAsset }
        return nil
    }

    /// Whether readers are admitted at all (the two-node design, "Reads with no terminal"): the start state is
    /// `.granted(trust)` beside `.closed`. One decision for step 7, the endpoint's look and its `readers.state`.
    public enum ReaderGrant: Equatable, Sendable {
        case granted(TrustFile)
        /// Closed: what the readers' state says, why, and the operator's name when one is set.
        case closed(EndpointControl.ReadersReport.Reads, why: String, operatorName: String? = nil)
    }

    /// The grant: `reads on` in a trust file this endpoint read, whose `owner` is what Tailscale says now (`own`), with
    /// no closing of all reads in the hint, no Tailscale operator (C13), the Serve entry exact, and the origin held.
    /// Anything that can't be read closes it. The facts are asked in this order, and only while it is still open.
    public static func grant(trust: TrustFile?, own: TailnetOwn?, hintAllClosed: Bool, operator: () -> TailscaleOperator,
                             route: (_ name: String) -> ServeCheck, origin: () -> OriginCustody) -> ReaderGrant {
        guard let trust else { return .closed(.notSetUp, why: "no trust file this endpoint can read") }
        guard let own else { return .closed(.custody, why: "this machine's Tailscale status can't be read") }
        guard trust.isOwner(id: own.userID, login: own.login) else {
            return .closed(.notSetUp, why: "the trust file's owner isn't this machine's Tailscale owner")
        }
        guard trust.reads == true else { return .closed(.off, why: NodeEndpoint.readsOffWords) }
        guard !hintAllClosed else { return .closed(.off, why: "\(NodeEndpoint.readsOffWords): turned off from the page") }
        if case .named(let name) = `operator`() {
            return .closed(.operatorSet, why: "an account on this computer is Tailscale's operator", operatorName: name)
        }
        if case .notExact(let why) = route(own.name) { return .closed(.notExact, why: why) }
        switch origin() {
        case .held: return .granted(trust)
        case .retired: return .closed(.retired, why: "the origin is retired: it is never served again")
        case .inDoubt(let why): return .closed(.custody, why: why)
        }
    }

    /// Step 7 for one device under a grant: why it is closed (a `block` line, or the hint), or nil.
    public static func deviceRefusal(_ device: String, trust: TrustFile, hintCloses: Bool) -> String? {
        if trust.blocks.contains(device) { return NodeEndpoint.blockedWords }
        if hintCloses { return NodeEndpoint.stoppedWords }
        return nil
    }

    /// Step 7 for a reader, beside the grant and the device checks: why the request isn't from the endpoint's own page,
    /// or nil. `Host` exactly `<name>:<port>`; for `GET /ws`, `Origin` exactly `https://<name>:<port>` and
    /// `Sec-Fetch-Site: same-origin`; for an asset, `Sec-Fetch-Site: same-origin`, or `none` only for the top-level
    /// navigation (`Sec-Fetch-Mode: navigate`) to the page itself. So another website, or a page cached under the
    /// retired 47830, opened on an admitted phone can't open the read view. (Unlike the node listener's comparator,
    /// `NodeWebListener.swift:183-188`, an absent `Sec-Fetch-Site` is refused: round 5's review.)
    public static func readerRefusal(_ request: WebRequest, route: Route, name: String, port: UInt16) -> String? {
        let host = "\(name):\(port)"
        guard request.headers.all("host") == [host] else { return "the request isn't for this origin" }
        let site = request.headers.all("sec-fetch-site")
        switch route {
        case .link: return "not a reader's request"
        case .readerSocket:
            guard request.headers.all("origin") == ["https://\(host)"], site == ["same-origin"] else { return "the socket isn't opened by this origin's page" }
        case .readerAsset:
            if site == ["same-origin"] { return nil }
            guard site == ["none"], request.headers.all("sec-fetch-mode") == ["navigate"], request.target == "/" else {
                return "the file isn't asked for by this origin's page"
            }
        }
        return nil
    }

    /// The slots the steps count (a thread-safe counter set): 32 connections, 8 incomplete heads, 2 pending links, 4
    /// identity lookups in flight (the rest wait within their own deadline).
    final class Slots: @unchecked Sendable {
        private let lock = NSLock()
        private var used: [String: Int] = [:]
        private let lookups: DispatchSemaphore

        init(lookups: Int) { self.lookups = DispatchSemaphore(value: lookups) }

        func take(_ name: String, atMost: Int) -> Bool {
            lock.withLock {
                guard used[name, default: 0] < atMost else { return false }
                used[name, default: 0] += 1
                return true
            }
        }

        func give(_ name: String) { lock.withLock { used[name, default: 0] -= 1 } }
        func count(_ name: String) -> Int { lock.withLock { used[name, default: 0] } }

        /// Runs `work` in a lookup slot, waiting for one at most `seconds`; nil when none came free.
        func lookup<T>(within seconds: TimeInterval, _ work: () -> T) -> T? {
            guard lookups.wait(timeout: .now() + seconds) == .success else { return nil }
            defer { lookups.signal() }
            return work()
        }
    }
}
