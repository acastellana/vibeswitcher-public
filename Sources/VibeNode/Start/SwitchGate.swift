import Foundation
import VibeCore

/// What `vibeswitcher switch` does about the workers and verifiers that run now (the rule on switches, decision 6),
/// before any code is asked: with none, it goes on; with some, it refuses, unless `--when-quiet` asked for the switch at
/// the node's first quiet moment (2026-12-05: on a node that always has workers, `switch` was refused "no switch of
/// builds while a worker or verifier runs" with no way to say "switch when quiet"), when it is approved now and waits.
public enum SwitchGate: Equatable, Sendable {
    case go
    case waitForQuiet
    case refused(String)

    public static func decide(command: String, target: String, blockers: [String], whenQuiet: Bool, rollback: Bool) -> SwitchGate {
        guard !blockers.isEmpty else { return .go }
        if whenQuiet, !rollback { return .waitForQuiet }
        return .refused("\(command) can't run now: " + SwitchRequest.blockedText(blockers) + ". Nothing was asked or switched."
                        + (rollback ? "" : " `vibeswitcher switch --when-quiet \(target)` approves it now, and the node switches at its first quiet moment"))
    }
}
