import Foundation
import VibeCore

/// The root a node's sessions work under, set by the host itself (the node on the Mac's design, row 14; the review of
/// b4's I1).
///
/// A node's host whose root isn't the account's own `~/.vibeswitcher` (a scratch node's; on the Mac the user's node's,
/// `~/.vibeswitcher/v2/node`, beside the app's folder) gives every session it starts that root as `VIBESWITCHER_HOME`
/// (`HostServer.Config.sessionRoot`). Without it a session resolves the folder its `HOME` names: on the Mac the app's,
/// so its hook writes the app's state and its tool server talks to the app's host. The host sets it after merging the
/// request, so no caller can leave it out: not the node's own launchers, not a live session asking for a child directly,
/// not the stock tool server starting a worker or a verifier.
///
/// A request that names another root (or an empty one) is refused, saying so: a node's session never starts under a
/// folder other than its node's. A request that names the same root (an older tool server carried it) is taken as the
/// host's own. Either way the name isn't counted among the caller's (`Rooted.callerNames`): the vault's bind with
/// `floor_verifier_different` on accepts only the names a role's launch puts in (`RoleLaunchCheck`), and the root is
/// the host's word, not the launcher's.
public enum SessionRootSpawn {
    /// The environment a session gets on top of the host's base (`HostedSession.environment`), and the names the
    /// caller supplied of it (for `HostedSession.requestEnvironmentNames`).
    public struct Rooted: Equatable {
        public var environment: [String: String]
        public var callerNames: [String]
    }

    /// A request naming another root than its node's.
    public struct Conflict: Error, Equatable, CustomStringConvertible {
        public let asked: String
        public let root: String
        public var description: String {
            "A session of this node starts under its root \(root), not \(asked.isEmpty ? "an empty \(VibePaths.rootVariable)" : asked)."
        }
    }

    /// `environment` (a spawn request's `env`) with `root` set as `VIBESWITCHER_HOME`, or the conflict when it names
    /// another. With no `root` (a host that sets none) the request as it is, every name the caller's.
    public static func apply(_ environment: [String: String], root: String?) -> Result<Rooted, Conflict> {
        guard let root else { return .success(Rooted(environment: environment, callerNames: Array(environment.keys))) }
        if let asked = environment[VibePaths.rootVariable], !same(asked, root) {
            return .failure(Conflict(asked: asked, root: root))
        }
        var rooted = environment
        rooted[VibePaths.rootVariable] = root
        return .success(Rooted(environment: rooted, callerNames: environment.keys.filter { $0 != VibePaths.rootVariable }))
    }

    /// The host's root for its sessions: `root` when the host runs a server child (`hasServer`, a node's host) and
    /// `root` isn't the account's own `~/.vibeswitcher` (`accountHome` from the user database; unknown: still set,
    /// as such a host keeps to its own folder); nil otherwise.
    public static func root(_ root: URL, hasServer: Bool, accountHome: String?) -> String? {
        guard hasServer else { return nil }
        if let accountHome, VibePaths.isAccountRoot(root, accountHome: accountHome) { return nil }
        return root.path
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        guard a.hasPrefix("/") else { return false }
        return URL(fileURLWithPath: a).standardizedFileURL.path == URL(fileURLWithPath: b).standardizedFileURL.path
    }
}
