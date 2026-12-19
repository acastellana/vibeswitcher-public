import Foundation
import VibeCore

/// The wait of a pending switch's command line (`vibeswitcher switch --when-quiet`, `update`): it looks at what holds a
/// switch (`status`'s `switchBlockers`: each live worker and verifier) every `every` seconds until none does, or until
/// the approval's window ends. Says what it waits on when that changes, never more often. Its clock, pause and look are
/// injected: a test moves them itself.
public enum QuietWait {
    public enum End: Equatable, Sendable {
        /// No worker or verifier runs now: switch.
        case quiet
        /// The window ended first.
        case expired
        /// A look failed (the node went away, a refusal): why.
        case stopped(String)
    }

    /// How often the command line looks by default.
    public static let every: TimeInterval = 5

    /// Waits until `look` names no session, or `deadline` passes. `look`: the sessions holding a switch now, or why it
    /// couldn't be asked; `pause`: waits that long (a test advances its clock); `now`: the clock; `say`: a line.
    /// `patience`: how long looks may fail in a row (the node's server restarting, say) before the wait stops, unless
    /// `final` says a failure ends it at once (the approval ended or replaced); 0, the first failure stops it.
    public static func run(until deadline: Date, every: TimeInterval = QuietWait.every, patience: TimeInterval = 0,
                           final: (StartRefusal) -> Bool = { _ in false }, look: () -> Result<[String], StartRefusal>,
                           pause: (TimeInterval) -> Void, now: () -> Date, say: (String) -> Void) -> End {
        var said: [String]?
        var failingSince: Date?
        while true {
            let blockers: [String]
            switch look() {
            case .failure(let why):
                let since = failingSince ?? now()
                if patience <= 0 || final(why) || now().timeIntervalSince(since) >= patience || now() >= deadline { return .stopped(why.text) }
                if failingSince == nil { say("the node didn't answer (\(why.text)): looking again for up to \(Int(patience)) s") }
                failingSince = since
                pause(max(0.05, min(every, deadline.timeIntervalSince(now()))))
                continue
            case .success(let seen): blockers = seen
            }
            failingSince = nil
            if blockers.isEmpty { return .quiet }
            if now() >= deadline { return .expired }
            if said != blockers {
                say("waiting for a quiet moment (until \(PendingSwitches.clock(deadline))): " + blockers.joined(separator: "; "))
                said = blockers
            }
            pause(max(0.05, min(every, deadline.timeIntervalSince(now()))))
        }
    }

    /// How long the command line's wait goes on looking while the node doesn't answer.
    public static let patience: TimeInterval = 60
}
