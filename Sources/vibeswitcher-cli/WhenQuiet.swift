import Foundation
import VibeCore
import VibeNode

/// `vibeswitcher switch --when-quiet COMMIT` and `update`'s switch (`PendingSwitches`, 2026-12-05): the one approval of a
/// switch made at the node's first quiet moment, then the wait for that moment (`QuietWait`), each look a fresh `status`.
/// On the Mac the command line that waits is the target build's own, holding the node's record key's offer for the
/// handover (`MacAgentCommand.recordOffer`), so it stays until the switch; closing its window doesn't end it (SIGHUP is
/// ignored once approved, and its lines then go nowhere): the page shows the switch either way.
enum WhenQuiet {
    /// The approval `update` hands to the target build's command line it runs for the wait (the Mac: only that build's
    /// command line can hand its image the record's key): the pending switch's action id. The server binds every
    /// follow-up to it, and takes them only from a command line the voice rule takes.
    static let handedOverName = "VIBESWITCHER_PENDING_SWITCH"

    /// The pending switch `status` shows: its state, commit and window.
    struct Shown {
        var state: String
        var commit: String
        var expires: Date?
        var line: String
    }

    static func shown(_ status: WireKinds.Status.Result) -> Shown? {
        guard let value = status.pendingSwitch, let state = value["state"]?.string, let commit = value["commit"]?.string else { return nil }
        return Shown(state: state, commit: commit, expires: value["expires"]?.string.flatMap(NodeWire.date), line: value["line"]?.string ?? state)
    }

    /// The approval handed over by `update` (`handedOverName`), when the server shows it open for `target`.
    static func handedOver(target: String, status: WireKinds.Status.Result) -> (action: String, typed: Typed, expires: Date?)? {
        guard let action = ProcessInfo.processInfo.environment[handedOverName]?.lowercased(), UUID(uuidString: action) != nil,
              let shown = shown(status), shown.commit == target, ["approved", "installed"].contains(shown.state) else { return nil }
        unsetenv(handedOverName)
        return (action, Typed.pendingOnly(action: action, commit: target), shown.expires)
    }

    /// Asks the one approval: the prompt (the typed code, or the Mac's dialog through the server), then `build.pending`.
    static func approve(_ client: NodeClient, target: String, within: TimeInterval?, what: String) -> Result<(action: String, typed: Typed, expires: Date?), StartRefusal> {
        let action = UUID().uuidString.lowercased()
        let said = TypedWord.said(approval: client.approvalRule, action: action, pending: true, commit: target, what: what)
        guard case .success(let typed) = said else { return .failure(StartRefusal(said.refusal)) }
        let args = WireKinds.BuildPending.Args(commit: target, within: within.map { Int($0) })
        switch client.change(WireKinds.BuildPending.self, args, action: action, typed: typed, timeout: 90) {
        case .failure(let failure): return .failure(StartRefusal(failure.message, exitCode: 1))
        case .refused(let reply): return .failure(StartRefusal(ConfigSeal.inert(reply.error?.message ?? "refused", limit: 600)))
        case .success(let result, _):
            Say.out(ConfigSeal.inert(result.said ?? "approved", limit: 400))
            return .success((action, typed, result.expires.flatMap(NodeWire.date)))
        }
    }

    /// `switch COMMIT --cancel-pending`: the open pending switch to `target` ended, at the prompt (the Mac's dialog).
    static func cancel(_ client: NodeClient, target: String) -> Int32 {
        let action = UUID().uuidString.lowercased()
        let said = TypedWord.said(approval: client.approvalRule, action: action,
                                  what: "This cancels the pending switch to build \(target.prefix(12)): nothing switches, and every lead is told.")
        guard case .success(let typed) = said else { return Say.refused(said.refusal) }
        switch client.change(WireKinds.BuildPending.self, .init(commit: target, within: nil, cancel: true), action: action, typed: typed, timeout: 90) {
        case .failure(let failure): return Say.failed(failure)
        case .refused(let reply): return Say.replyError(reply)
        case .success(let result, _):
            Say.out(ConfigSeal.inert(result.said ?? "cancelled", limit: 400))
            return 0
        }
    }

    /// Waits for a quiet moment until `expires` (each look a fresh connection's `status`), saying what it waits on.
    /// `target`: the build its approval is for; an approval ended or replaced (by one for another build) ends the wait, so a
    /// replaced waiter doesn't go on holding what the new one needs.
    static func wait(_ context: NodeContext, target: String, expires: Date, every: TimeInterval = QuietWait.every) -> QuietWait.End {
        // A failure that says the approval ended (or was replaced) ends the wait at once; one that only says the node
        // didn't answer is looked past for `QuietWait.patience`.
        var ended = false
        return QuietWait.run(until: expires, every: every, patience: QuietWait.patience, final: { _ in ended }, look: {
            ended = false
            switch NodeClient.connect(context, warn: false) {
            case .failure(let failure): return .failure(StartRefusal(failure.message))
            case .success(let client):
                switch client.read(WireKinds.Status.self, WireNoArgs()) {
                case .failure(let failure): return .failure(StartRefusal(failure.message))
                case .refused(let reply): return .failure(StartRefusal(reply.error?.message ?? "refused"))
                case .success(let status, _):
                    if let shown = shown(status), !["approved", "installed", "switching"].contains(shown.state) {
                        ended = true
                        return .failure(StartRefusal(shown.line))
                    }
                    if let shown = shown(status), shown.commit != target {
                        ended = true
                        return .failure(StartRefusal("the approval was replaced by one for build \(ConfigSeal.inert(String(shown.commit.prefix(12)), limit: 64))"))
                    }
                    return .success((status.switchBlockers ?? []).map { ConfigSeal.inert($0, limit: 120) })
                }
            }
        }, pause: { Thread.sleep(forTimeInterval: $0) }, now: Date.init, say: { Say.out($0) })
    }

    /// Once approved, the wait outlives its terminal window: a hangup doesn't end it.
    static func outliveTheWindow() { signal(SIGHUP, SIG_IGN) }

    /// Whether a switch's refusal is the rule on switches (a worker began meanwhile): then it waits again.
    static func isBlocked(_ message: String?) -> Bool { message?.contains("no switch of builds while a worker or verifier runs") == true }
}
