import Foundation
import VibeCore

/// Who may answer for the node: the check the window makes of what is at the node's socket and what serves its page, before it
/// loads the page and before each proof it makes for it (docs/superpowers/specs/2026-12-08-v2-mac-window.md, "Who serves the page").
/// A same-user session can end the node, bind its loopback port and a socket of its own at the node's path; without this the window
/// would load the session's page and sign lasting proofs for it. The rule is the node's own record of its builds: the process at the
/// socket runs one recorded server's code and runs hardened, and the process that listens on the page's port is that very process.
public struct NodePeerRule: Sendable {
    /// Why the process at the socket's other end isn't the node, or nil when it is.
    public var peer: @Sendable (Platform.PeerToken) -> String?
    /// Whether process `pid` listens on `port`.
    public var serves: @Sendable (pid_t, UInt16) -> Bool

    public init(peer: @escaping @Sendable (Platform.PeerToken) -> String?, serves: @escaping @Sendable (pid_t, UInt16) -> Bool) {
        self.peer = peer
        self.serves = serves
    }

    /// Nothing checked: a test's fake node (the test process), and nothing else.
    public static let unchecked = NodePeerRule(peer: { _ in nil }, serves: { _, _ in true })

    /// The app's own: the peer runs the code of a server the node's own record names (`NodePins`, root's to write, the one the node's checks
    /// go by: a build's `server` cdhash, as the install signed and hashed it), hardened, and the pid listens. No certificate is read from
    /// any file: a session can replace a file, not root's record nor another process's running code.
    public static var installed: NodePeerRule { pinned(by: { NodePins.read() }) }

    /// `installed` with the record read by `pins` (a test's own).
    public static func pinned(by pins: @escaping @Sendable () -> Result<NodePins, NodePins.Refused>) -> NodePeerRule {
        NodePeerRule(peer: { token in
            switch pins() {
            case .failure(let why): return "the node's record of its builds can't be used, so this app can't tell the node from another program: \(why.description)"
            case .success(let record):
                guard record.builds.contains(where: { Platform.CodeIdentity.runs(token, cdhash: $0.server) }) else {
                    return "what answers at the node's socket isn't a server of any build the node's record names, so it isn't this node"
                }
                guard Platform.CodeIdentity.isHardened(token) == true else { return "what answers at the node's socket doesn't run hardened, so it isn't this node" }
                return nil
            }
        }, serves: { pid, port in Platform.TCP.listens(pid: pid, port: port) })
    }

    /// The refusal when the process that listens on `port` isn't the one at the socket.
    public static let notServing = "the page's port isn't served by the node that answers at its socket: another program holds it, so nothing is loaded"
}
