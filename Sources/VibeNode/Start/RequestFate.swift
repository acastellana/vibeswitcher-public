import Foundation

/// What the command line knows of one request across the connections it was sent on (`NodeClient.send`'s bookkeeping),
/// and how it ends when its time runs out before an answer (PR #8's review, 2026-11-30: the deadline checked at the top
/// of the loop said "whether it was carried out isn't known" of a request the server had said, each time, it never took).
/// - not taken (`wasNotTaken`): the server's bye said it took no request on that connection, or the line was never
///   written whole (a server takes whole lines only): nothing was done;
/// - answered `not-yet` (`answeredNotYet`): the server refused it before recording it: nothing was done;
/// - lost (`wasLost`): written whole, then the connection ended with no answer: it may have been taken, and done, so it
///   is sent once more (`resent`), and from then on an end with no answer is an outcome that isn't known.
public struct RequestFate: Sendable {
    /// How many times the server didn't take it.
    public private(set) var notTaken = 0
    /// Whether it was sent again after a loss: once it may have been taken, it stays so.
    public private(set) var resent = false
    private var notTakenWhy: String?
    private var notYet: NodeWire.Reply?

    public init() {}

    public mutating func wasNotTaken(_ why: String) {
        notTaken += 1
        notTakenWhy = why
        notYet = nil
    }

    public mutating func answeredNotYet(_ reply: NodeWire.Reply) { notYet = reply }

    public mutating func wasLost() {
        resent = true
        notYet = nil
    }

    /// How a request whose time ran out before an answer ends.
    public enum End {
        /// The server's own `not-yet`, its last answer: the reply, as the command says it.
        case notYet(NodeWire.Reply)
        /// Never taken: why, the last time (`notTakenSaid`).
        case notTaken(String)
        /// It may have been taken: its outcome isn't known (`outcomeUnknown`).
        case unknown
    }

    /// How it ends when its time runs out now: unknown once it may have been taken; else the server's last `not-yet`, or
    /// that it wasn't taken (nothing sent yet counts as not taken: nothing reached the server).
    public var outOfTime: End {
        if resent { return .unknown }
        if let notYet { return .notYet(notYet) }
        return .notTaken(notTakenWhy ?? "no time was left to send it")
    }

    /// What is said of a request the server didn't take: nothing was done.
    public static func notTakenSaid(_ why: String, kind: String) -> String {
        "\(why): the node's server didn't take \(kind) (it never read the request whole), so nothing was done; run the command again"
    }

    /// What is said of a state change that got no reply and may have been taken.
    public static func outcomeUnknown(_ why: String, action: String) -> String {
        "\(why). Action \(action): whether it was carried out isn't known; `vibeswitcher status` shows what is now"
    }
}
