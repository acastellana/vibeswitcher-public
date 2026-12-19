import Foundation
import VibeCore

/// How the node knows a connection on its serve backend is root's tailscaled's, on this exact connection (the seamless
/// design's part 1, I3; slice 1's measurement, docs/process/v2-serve-measured.md §5): at accept, the accepted socket's
/// peer and local addresses, and **exactly one** row of `/proc/net/tcp` whose local address and port are the peer's
/// and whose remote address and port are the backend's, `ESTABLISHED`, with uid 0. No row, two rows, another state or
/// another uid: not proof. A row that matches only the source port (another address) is not that row.
///
/// The server-side row (local = the backend) carries the listener's uid, root's too under the socket unit, so only the
/// client-side direction is read. On a system without `/proc/net/tcp` (a Mac) there is no proof: serve reads are
/// Linux only.
public enum ServeProof {
    /// A TCP endpoint as the accepted socket says it: a numeric address and a port.
    public struct Endpoint: Equatable, Hashable, Sendable, CustomStringConvertible {
        public var address: String
        public var port: UInt16

        public init(_ address: String, _ port: UInt16) {
            self.address = address
            self.port = port
        }

        /// `address:port`, or `[address]:port` for IPv6: what `tailscale whois` takes.
        public var description: String { address.contains(":") ? "[\(address)]:\(port)" : "\(address):\(port)" }
    }

    /// The text of `/proc/net/tcp` now, or nil when it can't be read.
    public typealias Table = @Sendable () -> String?

    /// The kernel's table of IPv4 TCP sockets (the backend is `127.0.0.1`).
    public static let procTable: Table = { try? String(contentsOfFile: "/proc/net/tcp", encoding: .utf8) }

    /// What the listener asks of a serve connection once it has read the daemon's PROXY header: the peer's and the
    /// backend's endpoints from the accepted socket, and the header's `src`. Its answer: an opaque proof id the gate
    /// admits once (`ServeGate.provenArg`), or why not. Off the listener's queue.
    public typealias Check = @Sendable (_ peer: Endpoint, _ backend: Endpoint, _ source: Endpoint) -> Result<String, WebTokens.Refusal>

    /// Whether `table` holds exactly one row from `peer` to `backend`, `ESTABLISHED`, uid 0.
    public static func proves(table: String?, peer: Endpoint, backend: Endpoint) -> Bool {
        guard let table, let local = hex(peer), let remote = hex(backend) else { return false }
        var found: [(state: Substring, uid: Substring)] = []
        for (index, line) in table.split(separator: "\n").enumerated() {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            if index == 0, fields.first == "sl" { continue }
            // `sl local rem st tx:rx tr:when retrnsmt uid ...`: a line this build can't read is no proof at all.
            guard fields.count >= 8, fields[0].hasSuffix(":") else { return false }
            if fields[1] == local, fields[2] == remote { found.append((fields[3], fields[7])) }
        }
        guard found.count == 1, let row = found.first else { return false }
        return row.state == "01" && row.uid == "0"
    }

    /// `endpoint` as `/proc/net/tcp` prints it: the IPv4 address's four bytes as one number in this machine's byte order
    /// (`%08X` of the network-order word), a colon, the port in hex (`%04X`).
    static func hex(_ endpoint: Endpoint) -> String? {
        let parts = endpoint.address.split(separator: ".", omittingEmptySubsequences: false)
        let octets = parts.compactMap { part in part.allSatisfy(\.isASCII) ? UInt8(part) : nil }
        guard parts.count == 4, octets.count == 4 else { return nil }
        let word = octets.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        return String(format: "%08X:%04X", word, endpoint.port)
    }
}

/// The PROXY protocol's version 2 header that tailscaled writes first on each connection of a TLS-terminated TCP entry
/// with `--proxy-protocol=2` (slice 1's §3): its `src` is the client device's tailnet address and port. Only the first
/// header counts: a client's own PROXY line arrives after it, as stream data, and is read as HTTP (a malformed request).
public enum ProxyHeader {
    public enum Parsed: Equatable, Sendable {
        /// Not all of it has come yet.
        case more
        /// Not a PROXY v2 header of a proxied TCP connection: the connection is closed.
        case malformed
        /// The header, and how many bytes it took: what follows is the client's.
        case header(source: ServeProof.Endpoint, length: Int)
    }

    /// The longest header taken (its 16 fixed bytes and a body with TLVs): more is malformed.
    public static let longest = 16 + 512

    /// The header at the start of `bytes`.
    public static func parse(_ bytes: [UInt8]) -> Parsed {
        // Every byte that has come is checked against the signature as it comes: a client's plain HTTP closes at once.
        for (index, byte) in bytes.prefix(signature.count).enumerated() where byte != signature[index] { return .malformed }
        guard bytes.count >= 16 else { return .more }
        // Version 2, command PROXY (LOCAL is the daemon's own health check: no client to name); TCP over IPv4 or IPv6.
        guard bytes[12] == 0x21, bytes[13] == 0x11 || bytes[13] == 0x21 else { return .malformed }
        let body = Int(bytes[14]) << 8 | Int(bytes[15])
        let addresses = bytes[13] == 0x11 ? 12 : 36
        guard body >= addresses, 16 + body <= longest else { return .malformed }
        guard bytes.count >= 16 + body else { return .more }
        let source: String
        let port: UInt16
        if bytes[13] == 0x11 {
            source = bytes[16..<20].map(String.init).joined(separator: ".")
            port = UInt16(bytes[24]) << 8 | UInt16(bytes[25])
        } else {
            source = ipv6(Array(bytes[16..<32]))
            port = UInt16(bytes[48]) << 8 | UInt16(bytes[49])
        }
        // tailscaled's `src` is a tailnet device: anything else isn't its header.
        guard Platform.TCP.isTailscaleAddress(source), port != 0 else { return .malformed }
        return .header(source: ServeProof.Endpoint(source, port), length: 16 + body)
    }

    static let signature: [UInt8] = [0x0D, 0x0A, 0x0D, 0x0A, 0x00, 0x0D, 0x0A, 0x51, 0x55, 0x49, 0x54, 0x0A]

    /// Sixteen bytes as the shortest IPv6 text (`inet_ntop`).
    static func ipv6(_ bytes: [UInt8]) -> String {
        var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        let written = bytes.withUnsafeBytes { raw in inet_ntop(AF_INET6, raw.baseAddress, &text, socklen_t(text.count)) }
        guard written != nil else { return "" }
        return String(cString: text)
    }
}
