import Foundation

extension LeadVaultV2 {
    /// A pending switch's approval as the vault holds it (`vibeswitcher switch --when-quiet`, `update`; the node's
    /// server's `PendingSwitches`). The approval is the server's record of the user's `build.pending` (its arguments'
    /// digest, when); its end and its use are records of their own under its action id, written only through the
    /// checked requests (`Request.pendingStep`, `Request.endPending`), each judged here under the vault's lock against
    /// what the vault holds at that instant. So whatever a server holds in memory or reads from its file, a step under an
    /// approval goes only while the vault holds it open, and a use and an end are one order: the first one recorded wins
    /// (the re-review of round 3's N1: a cancel or a replacement answered while a switch under the approval was in
    /// flight, and the switch then handed over).
    public enum Pending {
        /// The approval's own record's kind (the server's request).
        public static let approvalKind = "build.pending"
        /// An approval's end (subject: how it ended: cancelled, replaced, switched, failed, expired, dropped, a cancel).
        public static let endedKind = "build.pending.ended"
        /// An approval's handover asked (subject: its commit): recorded once, in the same act as its check.
        public static let usedKind = "build.pending.used"
        static let checkedKinds: Set<String> = [endedKind, usedKind]

        /// An approval's window unless it says (`within`), and the longest it may say; the shortest it may say.
        public static let defaultWindow: TimeInterval = 6 * 60 * 60
        public static let longestWindow: TimeInterval = 24 * 60 * 60
        public static let shortestWindow: TimeInterval = 60

        /// What an end digests: its commit's, or none known (a stray the server found with no record of its own).
        public static func endDigest(_ commit: String) -> String { digest("build.pending.ended " + commit) }
        public static let endUnknownDigest = digest("build.pending.ended")
        /// What a use digests.
        public static func usedDigest(_ commit: String) -> String { digest("build.pending.used " + commit) }

        /// The ends an approval may have once its handover was asked: the switch it made, or one that didn't complete.
        public static let endsAfterUse: Set<String> = ["switched", "failed"]
        /// How an end refused for a use recorded first begins (the server tells it from the vault's other refusals).
        public static let usedAlready = "its switch was asked already"

        /// What goes under an approval.
        public enum Step: String, Sendable {
            /// The install's record (`build.installed`): while it is open.
            case install
            /// Anything else done for its switch before the use (the idle workers parked for it): while it is open.
            case prepare
            /// The handover's use (`build.switch`): while it is open, recorded as used in the same act.
            case use
            /// The seal after the switch (`build.seal`, the new build's server): once used, ended by nothing but its switch.
            case seal
        }

        /// The commit `args` (an approval's arguments, a JSON object) names, when it names one.
        public static func commit(_ args: String) -> String? {
            guard let commit = object(args)?["commit"] as? String, commit.count == 40,
                  commit.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else { return nil }
            return commit
        }

        static func object(_ args: String) -> [String: Any]? {
            (try? JSONSerialization.jsonObject(with: Data(args.utf8))) as? [String: Any]
        }

        /// Why `step` can't go under `approval` with `actions` as the vault holds them at `now`; nil: it goes.
        static func refusal(of step: Step, approval: String, args: String, in actions: [UserAction], now: Double) -> String? {
            guard let approved = actions.last(where: { $0.action == approval && $0.kind == approvalKind }) else {
                return "No approval \(approval) of a pending switch is recorded (never made, or gone past the record's keep): approve one with `vibeswitcher switch --when-quiet COMMIT`."
            }
            guard digest(args) == approved.digest else {
                return "The approval recorded under \(approval) carried other arguments (another build or window): a different build needs its own approval."
            }
            guard approved.outcome?.done != false else { return "That approval was refused when it was asked: nothing goes under it." }
            guard let commit = commit(args) else { return "The approval's arguments name no commit." }
            let within = (object(args)?["within"] as? NSNumber)?.doubleValue
            let window = within ?? defaultWindow
            guard window >= shortestWindow, window <= longestWindow else { return "The approval's window (\(Int(window)) s) isn't one an approval may have." }
            let ended = actions.last { $0.action == approval && $0.kind == endedKind }
            let used = actions.last { $0.action == approval && $0.kind == usedKind }
            let short = commit.prefix(12)
            switch step {
            case .install, .prepare, .use:
                if let ended { return "The pending switch to \(short) ended (\(ended.subject ?? "ended")): approve it again to switch." }
                if used != nil { return "The switch to \(short) under this approval was asked already: approve it again to switch (`vibeswitcher switch --when-quiet \(commit)`)." }
                guard now < approved.at + window else { return "The pending switch to \(short)'s window ended: approve it again to switch." }
                return nil
            case .seal:
                guard used != nil else { return "The switch to \(short) under this approval was never asked: nothing is sealed under it." }
                if let ended, ended.subject != "switched" { return "The pending switch to \(short) ended (\(ended.subject ?? "ended")): nothing is sealed under it." }
                return nil
            }
        }
    }
}

extension LeadVaultV2.Book {
    /// `action` kept, newest last, the oldest let go past `actionsKept`: `recorded(first: true)`; one of its action and
    /// kind kept already: `recorded(first: false)`, nothing kept.
    mutating func append(_ action: LeadVaultV2.UserAction) -> LeadVaultV2.Reply {
        if actions.contains(where: { $0.action == action.action && $0.kind == action.kind }) { return .recorded(first: false) }
        actions.append(action)
        if actions.count > LeadVaultV2.actionsKept {
            actions.removeFirst(actions.count - LeadVaultV2.actionsKept)
            let kept = Set(actions.map(\.action))
            spent = spent.filter { kept.contains($0.key) }
        }
        return .recorded(first: true)
    }
}
