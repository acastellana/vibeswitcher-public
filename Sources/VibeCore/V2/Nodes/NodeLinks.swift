import Foundation

/// The two-node design's switch (docs/superpowers/specs/2026-12-01-v2-two-nodes.md, "The kill switch"): a Mac that
/// dials one Linux node, each pinned by hand in a root-owned file, over a read-only link (`summary`, `ping`). Until
/// T1's last commit, after its review, everything it covers stays off on the user's nodes: `usersNode` is false. Off,
/// `/node` is refused, nothing dials, `network.peer` answers nothing, and every byte a node sends is today's
/// (`NodeLinksGateTests.offIsByteIdentical`). Real use waits for the Docker gate on linuxhost as well.
public enum NodeLinks {
    /// Node links on the user's nodes: false until T1's last commit switches them on (linuxhost and the Mac).
    public static let usersNode = false

    /// The words every signature of the link is made over first (the transcript's first field).
    public static let transcriptLabel = "vibeswitcher-two-nodes-v1"
    /// The backend the endpoint's socket unit holds on linuxhost: a privileged port on IPv4 loopback, numeric.
    public static let backendAddress = "127.0.0.1"
    public static let backendPort: UInt16 = 847
    /// The https port linuxhost's endpoint is published on when the recorded Serve history shows it never mapped
    /// (`serve-history` holds the one chosen; the endpoint's unit carries it as `VS_ORIGIN_PORT`).
    public static let originPort: UInt16 = 47832
    /// The link's path on that origin.
    public static let path = "/node"
    /// The control protocol's version between linuxhost's node and its endpoint (`hello`). 2: the endpoint's
    /// `readers.state` (T3a), so a node and an endpoint of version 1 are told the endpoint needs updating. 3: the relay's
    /// `relay.wanted` and `revoke`. 4: several pinned peers on one endpoint, `peer.summary` naming its peer's stable id
    /// and each `peer.state` every pinned one.
    public static let controlVersion = 4

    /// The Linux service origin both ends put in the transcript: `https://<name>:<port>`, the name lowercase with no
    /// final dot, the port always written.
    public static func origin(name: String, port: UInt16 = originPort) -> String { "https://\(name):\(port)" }
}
