import Foundation

/// The user's own node's host ended by SIGTERM (what launchd sends when the job is booted out: Login Items turned off
/// 'vibeswitcher-host', `launchctl bootout`, `vibeswitcher stop`; 2026-12-08 12:57 it ended both leads with no word):
/// one notification, before the host exits, saying the node was stopped and by whom. Once per host; SIGINT (a
/// terminal's Ctrl-C) says nothing. The notification is injected (`LoginWait.Steps.notify` on the Mac; a test posts
/// nothing); it is given `limit` seconds, so a stuck `osascript` never keeps the host from exiting.
///
/// Silent when the stop is the owner's own command's (`stop`, or `start`, `switch` or `update` unloading the job: each
/// marks it first, `StopMarker`, read here through `marked`) or comes while this host hands over to another build (a
/// switch in place: the host goes on as the new build).
public final class StopNotice: @unchecked Sendable {
    private let notify: @Sendable (String) -> Void
    private let marked: @Sendable () -> Bool
    private let limit: TimeInterval
    private let lock = NSLock()
    private var said = false

    /// `marked`: whether this stop was marked by the owner's own command (the host's: `StopMarker.take` in its node's
    /// root, which takes the marker); asked only for a SIGTERM.
    public init(limit: TimeInterval = 5, marked: @escaping @Sendable () -> Bool = { false }, notify: @escaping @Sendable (String) -> Void) {
        self.limit = limit
        self.marked = marked
        self.notify = notify
    }

    /// What it says: the node was stopped, by what.
    public static func text(sender: String) -> String {
        "VibeSwitcher's node was stopped by \(sender), and its leads ended with it. If you didn't stop it, check System Settings › General › "
            + "Login Items for 'vibeswitcher-host'. Run vibeswitcher start in Terminal to bring it back."
    }

    /// Posts for `number` from `sender` (a description of the process, for the text) when it is SIGTERM, nothing was said
    /// yet, the host isn't `handingOver` and the stop wasn't `marked`; returns whether it posted. Returns when the
    /// notification was posted or `limit` passed.
    @discardableResult
    public func signalled(_ number: Int32, from sender: String, handingOver: Bool = false) -> Bool {
        guard number == SIGTERM else { return false }
        let go: Bool = lock.withLock {
            guard !said else { return false }
            said = true
            return true
        }
        guard go, !handingOver, !marked() else { return false }
        let done = DispatchSemaphore(value: 0)
        let text = Self.text(sender: sender)
        let notify = self.notify
        DispatchQueue.global().async { notify(text); done.signal() }
        _ = done.wait(timeout: .now() + limit)
        return true
    }
}
