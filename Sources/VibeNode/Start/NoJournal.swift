import Foundation

/// What a node's command line says where it has no journal and no manager to ask (`NodeContext`'s `journalctl` and
/// `systemctl` are nil).
public enum NoJournal {
    /// A scratch node without its test's stand-ins under `<root>/v2/test/`: it never asks the user's journal or manager.
    public static let noStandIn = "scratch node: no journal, no manager"

    /// The user's node on a system that has neither (the Mac: its node runs under launchd, and its server's and host's
    /// log is a file, `vibeswitcher logs`). Nothing is wrong there, and it isn't a scratch node.
    public static let noneHere = "this system has no journal and no manager (the node's log: `vibeswitcher logs`)"

    /// Why there is nothing to ask, for a scratch node (`scratch`) or the user's.
    public static func reason(scratch: Bool) -> String { scratch ? noStandIn : noneHere }

    /// `status`'s own line for a journal it couldn't read (`reason`), after its restart lines. `journalctl`: the tool
    /// the context reads the journal with, nil where it has none. None for the user's node on a system with no journal:
    /// that isn't something to look at (the default `status` lists every journal line but its informational ones under
    /// "needs a look"). A scratch node without its stand-in says so, and so does a journal that didn't answer.
    public static func statusLines(reason: String, scratch: Bool, journalctl: String?) -> [String] {
        scratch || journalctl != nil ? ["journal: \(reason)"] : []
    }
}
