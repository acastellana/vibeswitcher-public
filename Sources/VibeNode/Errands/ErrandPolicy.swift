import Foundation
import VibeCore

/// Who may ask (the errands design's slice 1), from the host's stamp alone: `ask.user` by a session of role `user` the user
/// opened (`isYours`); `ui.show` by the same, or by a lead (showing a worker's text). Everything else is refused `role`. A
/// lead keeps its own `ask_user` for questions; a worker or verifier reaches the user through its lead.
public enum ErrandPolicy {
    /// Why `stamp` may not ask an errand of `kind`, or nil.
    public static func refusal(_ kind: ErrandAsk.Kind, stamp: ErrandStamp) -> String? {
        let users = stamp.role == .user && stamp.isYours
        switch (kind, stamp.role) {
        case (_, .worker), (_, .verifier):
            return "a \(stamp.role.rawValue) doesn't ask the user: tell your lead, which asks the user itself"
        case (.askUser, .lead):
            return "a lead asks the user with its own ask_user, not ask.user"
        case (_, .user) where !users:
            return "only a session the user opened, and nobody else typed into last, asks the user"
        default:
            return nil
        }
    }
}
