import Foundation
import VibeCore

/// The command line's reading of the build that runs, for a switch on the Mac's user's node (the Mac spec's "S2. A
/// switch between two pinned builds, and the build that runs"): the host's by token and code (`MacAgent.runningHost(
/// afterASwitch: true)`), never `status`'s host notes, which Mac hosts don't carry. Elsewhere the notes, as before.
extension SwitchFollowUp {
    /// The build the command line takes as running before a switch: `verified` (the Mac's user's node: the host by token
    /// and code, or why it isn't known as the node's) when given, else `notes` (`status`'s host notes, Linux's and a
    /// scratch node's, unchanged).
    public static func running(notes: String?, verified: Result<String, StartRefusal>?) -> Result<String?, StartRefusal> {
        guard let verified else { return .success(notes) }
        return verified.map { $0 }
    }

    /// Whether `NodeClient` may send `kind` again after its reply was lost (its own rule, `resendable`, decides the rest).
    /// On the Mac's user's node (`codeIdentity`) a `build.switch` isn't: the server that took it is ended before the
    /// host's exec (a checked host ends its server child first), so its reply is lost by design, and the new build's
    /// server would put a second dialog up and answer only that the action's outcome isn't known. The verified look at
    /// the host decides instead (`afterLostReply`).
    public static func resendsAfterLoss(_ kind: String, codeIdentity: Bool) -> Bool {
        !(codeIdentity && kind == WireKinds.BuildSwitch.kind)
    }

    /// The command line that can run a switch to `commit`, or the rollback to it, on the Mac's user's node: that build's
    /// own (only it can hand its image the record's key, B1), at its place in the user's builds.
    public static func targetsCommandLine(prefix: String, commit: String, rollback: Bool) -> String {
        let path = NodeFolders.join(NodeFolders.join(prefix, commit), "bin/vibeswitcher")
        return rollback ? "\(path) rollback" : "\(path) switch \(commit)"
    }
}
