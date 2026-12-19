import Foundation
import VibeCore

/// The errands' admission counts (the errands design's slice 1, "Admission and notices"), across `ask.user` and
/// `ui.show`: 10 admitted per session, 20 per project, 40 per node in a rolling 24 hours by the engine's clock; at most 3
/// open per session, and 2 open `ui.show` per project. Debited once, at admission, and kept whatever the card becomes
/// (answered, declined, cancelled, expired). Notices don't touch them. Kept across a server restart (`ErrandKeep`, under
/// the vault's digest); a host restart starts them over.
public struct ErrandAdmission: Equatable, Sendable {
    /// One admission: when, by which session, in which project.
    public struct Admitted: Equatable, Sendable {
        public var at: Date
        public var session: String
        public var project: String
    }

    public static let perSession = 10
    public static let perProject = 20
    public static let perNode = 40
    public static let openPerSession = 3
    public static let openShowsPerProject = 2
    public static let window: TimeInterval = 24 * 3600

    public private(set) var admitted: [Admitted] = []

    public init(admitted: [Admitted] = []) { self.admitted = admitted }

    /// Why one more errand of `kind` from `session` in `project` is refused `busy` at `now`, naming which count; nil when
    /// it is admitted. `open`: the cards open now. From the counts alone, the same whoever is watching.
    public func refusal(kind: ErrandAsk.Kind, session: String, project: String, open: [ErrandCard], now: Date) -> String? {
        let recent = admitted.filter { now.timeIntervalSince($0.at) < Self.window }
        if open.filter({ $0.asker.session == session }).count >= Self.openPerSession {
            return "this session has \(Self.openPerSession) errands open, the most it may"
        }
        if kind == .uiShow, open.filter({ $0.asker.project == project && $0.ask.kind == .uiShow }).count >= Self.openShowsPerProject {
            return "this project has \(Self.openShowsPerProject) ui.show errands open, the most it may"
        }
        if recent.filter({ $0.session == session }).count >= Self.perSession {
            return "this session asked \(Self.perSession) errands in the last 24 hours, the most it may"
        }
        if recent.filter({ $0.project == project }).count >= Self.perProject {
            return "this project asked \(Self.perProject) errands in the last 24 hours, the most it may"
        }
        if recent.count >= Self.perNode {
            return "this node took \(Self.perNode) errands in the last 24 hours, the most it may"
        }
        return nil
    }

    /// One admission debited.
    public mutating func debit(session: String, project: String, at: Date) {
        admitted.append(Admitted(at: at, session: session, project: project))
        prune(now: at)
    }

    /// Admissions older than the window forgotten.
    public mutating func prune(now: Date) {
        admitted.removeAll { now.timeIntervalSince($0.at) >= Self.window }
    }
}
