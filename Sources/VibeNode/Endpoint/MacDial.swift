import Foundation
import VibeCore

/// The production dial path (the two-node design, "The Mac accepts"): `NodeLinkDialer.Config.connect` on a real
/// Mac, and on a Linux spoke's endpoint (`EndpointDial`). It connects to the address the dialer took from this machine's own Tailscale `status` for the pinned device,
/// completes TLS for the **pinned name** by the platform's own validation (`Platform.TLS`: the system's trust
/// evaluation under its TLS server policy for that name; no header, no name the peer sends, is identity), then sends
/// the `/node` upgrade, which must answer `101` at once: a redirect, or anything else, refuses. What it gives back
/// names the connected socket's own remote endpoint, which the dialer hands to `whois` before any frame.
public enum MacDial {
    /// What a test changes: nothing a caller of the installed node reaches.
    struct Seams: Sendable {
        /// Where the connection is really made for the address and port dialled (a test's loopback server standing
        /// for linuxhost's Serve entry). The default: there.
        var reach: @Sendable (String, UInt16) -> (address: String, port: UInt16) = { ($0, $1) }
        /// The only trust anchors (DER), in place of the system's: a test's scratch authority.
        var anchors: [Data]?
        /// Whether the dialled address must be a Tailscale address (100.64.0.0/10): always, outside a test.
        var tailnetOnly = true
        var seconds: TimeInterval = 10
    }

    /// The dialer's `connect`.
    public static func connect(_ address: String, _ name: String, _ port: UInt16) -> Result<NodeLinkDialer.Dialed, NodeEndpoint.Refusal> {
        connect(address, name, port, seams: Seams())
    }

    static func connect(_ address: String, _ name: String, _ port: UInt16, seams: Seams) -> Result<NodeLinkDialer.Dialed, NodeEndpoint.Refusal> {
        guard TrustFile.isName(name) else { return .failure(.init("the pinned name isn't a Tailscale name")) }
        guard !seams.tailnetOnly || Platform.TCP.isTailscaleAddress(address) else {
            return .failure(.init("the pinned device's address isn't a Tailscale address: nothing is dialled"))
        }
        let to = seams.reach(address, port)
        let stream: Platform.TLS.Stream
        switch Platform.TLS.connect(address: to.address, port: to.port, serverName: name, anchors: seams.anchors, within: seams.seconds) {
        case .failure(let failure): return .failure(.init("no TLS connection to \(name) under a certificate for that name: \(failure.why)"))
        case .success(let made): stream = made
        }
        guard let rest = NodeLinkUpgrade.client(fd: stream.fd, host: "\(name):\(port)", within: seams.seconds) else {
            Sys.close(stream.fd)
            return .failure(.init("\(name) didn't answer the link's upgrade with 101 at once"))
        }
        return .success(.init(transport: SocketLinkTransport(fd: stream.fd, client: true, rest: rest), remote: .init(stream.address, stream.port)))
    }
}
