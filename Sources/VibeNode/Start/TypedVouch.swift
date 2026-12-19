import Foundation

/// What a typed code's prompt vouches for (the command line's `Typed`, which only `TypedWord.said` makes, holds one):
/// the words it showed, so an action whose word (`NodeIds.code(action:)`) is among them may go out; and, for a switch's
/// or an update's prompt, the one follow-up the same code accepts under an action of its own (`seal`): `build.seal` of
/// exactly the commit the prompt named, for exactly the prompt's own switch (PR #8's review, 2026-11-30: the seal was
/// sent under a fresh action no prompt showed, so `NodeClient.change` refused it and every update ended in `approve`).
/// The seal's action is vouched for by its id, never by its word: no other request whose word happens to match goes out
/// under it, and no other kind, commit or switch goes out under the seal's action.
public struct TypedVouch: Sendable, Equatable {
    /// The follow-up a switch's prompt vouches for too: `build.seal` under `action`, sealing `commit` (the prompt's
    /// target) for the switch whose action is `switchAction` (the prompt's own).
    public struct Seal: Sendable, Equatable {
        public let action: String
        public let commit: String
        public let switchAction: String
        public init(action: String, commit: String, switchAction: String) {
            self.action = action
            self.commit = commit
            self.switchAction = switchAction
        }
    }

    public let words: Set<String>
    public let seal: Seal?
    /// A pending switch's approval (`build.pending`, `PendingSwitches`): the prompt that approved it vouches for its
    /// follow-ups too (`build.installed`, `build.switch`, `build.seal`), each under an action of its own, naming exactly
    /// that approval (`pending`) and its commit; the server takes them under the same binding.
    public let pending: Pending?

    public struct Pending: Sendable, Equatable {
        public let action: String
        public let commit: String
        public init(action: String, commit: String) {
            self.action = action
            self.commit = commit
        }
    }

    public init(words: Set<String>, seal: Seal? = nil, pending: Pending? = nil) {
        self.words = words
        self.seal = seal
        self.pending = pending
    }

    /// Whether `kind` with `args` may go out under `action`: the seal's action only as that seal (`build.seal`, its
    /// commit and its switch's action as the prompt named them); any other action only when the prompt showed its word.
    public func vouches(kind: String, args: [String: NodeWire.Value]?, action: String) -> Bool {
        if let seal, action == seal.action {
            return kind == WireKinds.BuildSeal.kind && args?["commit"]?.string == seal.commit
                && args?["switchAction"]?.string == seal.switchAction
        }
        if let pending, args?["pending"] != nil {
            return PendingSwitches.boundKinds.contains(kind) && args?["pending"]?.string == pending.action
                && args?["commit"]?.string == pending.commit
        }
        return words.contains(NodeIds.code(action: action))
    }
}
