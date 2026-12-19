import Foundation

/// What waits on the user, as the lead hears it (2026-12-05). On the user's v2 node a lead's "one line for your
/// Terminal" sat 50 minutes as an update nobody counted, and held config stopped a project again and again until the user
/// happened to look. Now the node tells each lead, with its next prompt, what of its project waits on the user and since
/// when (an FYI each time that changes: `told`), and wakes it once when a wait passes the node's threshold
/// (`wait_alert_minutes`, default 10) to say it again (`late`) rather than assume the user saw it.
public enum UserWaits {
    /// Settings' threshold, in the node's `settings.plist`: past it a wait is late (the page warms, the tab's title and
    /// the left column say so, the page notifies, the lead is told to re-raise it).
    public static let key = "waitAlertMinutes"
    public static let defaultMinutes = 10
    public static let minutesRange = 1...240

    public static func minutes(_ defaults: (any SettingsStore)?) -> Int {
        guard let defaults else { return defaultMinutes }
        let minutes = defaults.integer(forKey: key)
        return minutes == 0 ? defaultMinutes : min(max(minutes, minutesRange.lowerBound), minutesRange.upperBound)
    }

    /// The sender the lead sees (`SteerMessage.Sender.system`): its FYIs need no turn; its late notice does (`wakes`).
    public static let sender = "waiting on the user"

    /// One thing that waits on the user: a to-do, a question or approval (by its short id), or held config.
    public struct Wait: Equatable, Sendable {
        public enum Kind: String, Sendable { case todo, question, approval, held, other }
        public var id: String
        public var kind: Kind
        public var short: String?
        public var text: String
        public var since: Date

        public init(id: String, kind: Kind, short: String? = nil, text: String, since: Date) {
            self.id = id
            self.kind = kind
            self.short = short
            self.text = text
            self.since = since
        }
    }

    /// "12 min", "1 h 5 min", "under a minute": as the page says a wait's length.
    public static func length(since: Date, now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(since) / 60))
        if minutes < 1 { return "under a minute" }
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        if hours < 24 { return minutes % 60 == 0 ? "\(hours) h" : "\(hours) h \(minutes % 60) min" }
        return "\(hours / 24) day\(hours / 24 == 1 ? "" : "s")"
    }

    static func line(_ wait: Wait, now: Date) -> String {
        let what = SteerReply.flat(wait.text).prefix(160)
        let age = length(since: wait.since, now: now)
        switch wait.kind {
        case .todo: return "- your to-do \(wait.short ?? "") “\(what)”: waiting \(age)"
        case .question: return "- your question \(wait.short ?? "") “\(what)”: waiting \(age)"
        case .approval: return "- your approval request \(wait.short ?? "") “\(what)”: waiting \(age)"
        case .held: return "- held config (\(what)): no worker, audit or merge starts until they accept it; waiting \(age)"
        case .other: return "- \(what): it has waited \(age)"
        }
    }

    static let toldHead = "What waits on the user now, with how long it has waited (as of "
    static let lateHead = "Waiting on the user past "

    /// The FYI: what waits now, with ages; or that nothing does any more.
    public static func told(_ waits: [Wait], now: Date, late minutes: Int) -> String {
        guard !waits.isEmpty else { return "Nothing waits on the user now." }
        let stamp = ISO8601DateFormatter().string(from: now)
        return toldHead + stamp + "):\n" + waits.sorted { $0.since < $1.since }.map { line($0, now: now) }.joined(separator: "\n")
            + "\nPast \(minutes) min, say it again rather than assume they saw it: name it first in your next post_update or in your reply to them."
    }

    /// The late notice (wakes the lead): what has waited past the threshold, and what to do.
    public static func late(_ waits: [Wait], now: Date, minutes: Int) -> String {
        lateHead + "\(minutes) min, as far as VibeSwitcher can tell not yet seen:\n"
            + waits.sorted { $0.since < $1.since }.map { line($0, now: now) }.joined(separator: "\n")
            + "\nRe-raise it now: name it first in a post_update (or your reply to them) and say what waits on it; a to-do or a "
            + "question stays open on their page, so don't ask it again as a new one. Then go on with what doesn't wait on it."
    }

    /// Whether a message from `sender` needs a turn: only the late notice.
    public static func wakes(_ text: String) -> Bool { text.hasPrefix(lateHead) }
}
