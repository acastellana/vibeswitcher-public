import Foundation
import VibeCore

/// A hosted Claude session whose hooks deliver nothing, said while it lasts (2026-12-10).
///
/// From 2026-12-07 to 2026-12-10 no session the Mac's node started wrote any hook state (`NodeSessionHook` has why), and
/// nothing said so: a session without hooks reads its status from its title, so the list looked alive, while every
/// transcript, every lead's reopen record and every hand-over at a step went without. It was found only when a
/// `lead --resume` was refused ("its hooks never named its transcript").
///
/// The rule: a Claude session this node's host runs (`hostID`), that has taken a prompt (its title showed it working:
/// `TurnWitness`), and has no hook state `grace` after the node first saw that. Its first event (SessionStart) comes
/// before any prompt, so by then one is overdue. `status` carries one notice for all of them while any stands
/// (`notice`), and the log names each once (`logLine`). Codex isn't judged: a Codex started before its hooks were
/// trusted has none by design, and says so in its detail.
public enum HookSilence {
    /// How long after its first prompt was seen a session's hook state is overdue.
    public static let grace: TimeInterval = 120

    /// Whether `session` is silent at `now`: `promptedAt`, when the node first saw it work (nil: never yet).
    public static func isSilent(_ session: Session, promptedAt: Date?, now: Date, grace: TimeInterval = grace) -> Bool {
        guard session.hostID != nil, session.agent == .claude, !session.hasHooks, let promptedAt else { return false }
        return now.timeIntervalSince(promptedAt) >= grace
    }

    /// `status`'s notice for the silent sessions' terminals (`terminals`, sorted here); nil when there are none.
    public static func notice(terminals: [String]) -> String? {
        guard !terminals.isEmpty else { return nil }
        let sorted = terminals.sorted()
        let named = sorted.prefix(3).map { ConfigSeal.inert($0, limit: 20) }.joined(separator: ", ")
            + (sorted.count > 3 ? " and \(sorted.count - 3) more" : "")
        let count = sorted.count == 1 ? "1 Claude session this node runs has" : "\(sorted.count) Claude sessions this node runs have"
        return "\(count) sent no hook state since taking a prompt (\(named)): their hooks don't reach this node, so their status is "
            + "read from their titles and their transcripts aren't known (no `lead --resume`, no hand-over at a step); "
            + "on the Mac a session this build starts carries its hook, so start them again (elsewhere: `vibeswitcher hooks install`); "
            + "`vibeswitcher logs` names each"
    }

    /// The log's line for one silent session, once.
    public static func logLine(terminal: String, pid: Int32, after: TimeInterval, stateFile: String) -> String {
        "sessions: no hook state from the Claude on \(ConfigSeal.inert(terminal, limit: 20)) (pid \(pid)) \(Int(after)) s after its first prompt: "
            + "nothing wrote \(ConfigSeal.inert(stateFile, limit: 300)); its status is its title's, its transcript unknown"
    }

    /// The log's line when a session said silent delivers state after all.
    public static func recoveredLine(terminal: String) -> String {
        "sessions: hook state from the Claude on \(ConfigSeal.inert(terminal, limit: 20)) now"
    }
}
