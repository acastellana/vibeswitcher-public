import Foundation

/// The shows' gate (the errands design's slice 1a, "show, in memory"): a session's text shown to the user, held in the
/// server's memory for 30 minutes. It ships off, and is independent of the errands' gate (`ErrandGate`): neither opens the
/// other. Two things keep it off, and both must say on before a show is taken:
///
/// - `reviewed`, a constant: while false, `vibeswitcher set show text` is refused in plain words (`notReviewed`) and the
///   server treats a stored `text` as off. The switch-on commit after the code's independent review set it true;
///   `ShowGateTests` pins it, and the unreviewed behaviour is still tested through the seams.
/// - the node setting `show` (`off`, `text`), kept in the session host's vault (`LeadVaultV2.Request.setShows`) where no
///   session's write reaches, raised from a terminal only (a page may only lower it).
///
/// Tests inject both through seams (`Shows.reviewed`, `Shows.stored`), never by editing the constant.
public enum ShowGate {
    /// Whether this build's shows passed their independent review: true since the join's switch-on commit (the review
    /// REVIEW-errands-show-onecommit.md, once the join's Linux Show/Errand peer and filesystem tests passed; the user's
    /// decision). Shows stay off until the user runs `vibeswitcher set show text`.
    public static let reviewed = true

    /// The setting's levels, lowest first.
    public enum Level: String, Sendable, CaseIterable {
        case off, text
    }

    /// What `set show text` is refused with while `reviewed` is false.
    public static let notReviewed = "showing sessions' text isn't switched on in this build yet"

    /// The level the server honours: the stored one while the build is `reviewed`, else off. A level this build doesn't
    /// know is off too.
    public static func honoured(stored: String?, reviewed: Bool = ShowGate.reviewed) -> Level {
        guard reviewed, let stored, let level = Level(rawValue: stored) else { return .off }
        return level
    }
}
