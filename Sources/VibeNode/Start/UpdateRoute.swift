import Foundation
import VibeCore

/// Which way `vibeswitcher update` installs on this system (2026-12-05: on the Mac it was refused, "on the Mac, run
/// scripts/install-node-mac.sh for the new build", and the user needed a 600-character paste).
public enum UpdateRoute: Equatable, Sendable {
    /// install-node.sh in a scope of the user's systemd manager (`UpdateInstall`).
    case systemd
    /// install-node-mac.sh in the user's own terminal (`MacInstall`, `vibeswitcher update`'s Mac path): its
    /// administrator step asks sudo's password there.
    case mac

    public static func route(manager: Platform.Service.Manager) -> UpdateRoute {
        manager == .launchd ? .mac : .systemd
    }
}
