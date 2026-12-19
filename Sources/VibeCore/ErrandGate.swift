import Foundation

/// The errands' gate (the errands design's "The gate"): slice 1 (`ask.user`, `ui.show`, text only) ships off. Two things
/// keep it off, and both must say on before any errand is filed:
///
/// - `reviewed`, a constant false in source: while it is, `vibeswitcher set errands text` is refused in plain words
///   (`notReviewed`) and the server treats a stored `text` as off (fail closed: a vault that holds `text` from a test build
///   turns nothing on). A one-line commit after the independent review flips it; `ErrandGateTests` pins it false until
///   then, and that commit changes the pin with it.
/// - the node setting `errands` (`off`, `text`), kept in the session host's vault (`LeadVaultV2.Request.setErrands`) where
///   no session's write reaches, set from a terminal only (a page may only lower it).
///
/// Tests inject both through a seam (`Errands.gate`), never by editing the constant.
public enum ErrandGate {
    /// Whether this build's errands passed their independent review. False in source until a later one-line commit.
    /// Before this is flipped: ErrandCrashTests' exhaustive walk (VS_ERRAND_CRASH_WALK=1, the v2 nightly) has run green on both platforms.
    public static let reviewed = false

    /// The setting's levels, lowest first.
    public enum Level: String, Sendable, CaseIterable {
        case off, text
    }

    /// What `set errands text` is refused with while `reviewed` is false.
    public static let notReviewed = "errands aren't switched on in this build yet"

    /// The level the server honours: the stored one while the build is `reviewed`, else off. A stored level this build
    /// doesn't know is off too.
    public static func honoured(stored: String?, reviewed: Bool = ErrandGate.reviewed) -> Level {
        guard reviewed, let stored, let level = Level(rawValue: stored) else { return .off }
        return level
    }
}
