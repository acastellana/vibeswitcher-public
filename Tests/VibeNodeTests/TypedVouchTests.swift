import Foundation
import Testing
@testable import VibeNode

/// What a typed code vouches for (`TypedVouch`, the one check `NodeClient.change` makes before a state change goes out;
/// `CLIChangeLintTests` keeps `change` to it): the prompt's own action by its word, and a switch's or an update's
/// `build.seal` (`also:`) only for the commit the prompt named and the prompt's own switch (PR #8's review, 2026-11-30).
@Suite struct TypedVouchTests {
    static let (a, b) = (String(repeating: "a", count: 40), String(repeating: "b", count: 40))
    let switchAction = UUID().uuidString.lowercased()
    let sealAction = UUID().uuidString.lowercased()

    var vouch: TypedVouch {
        TypedVouch(words: [NodeIds.code(action: switchAction)], seal: .init(action: sealAction, commit: Self.b, switchAction: switchAction))
    }

    func seal(commit: String = b, from: String = a, switchAction: String? = nil) -> [String: NodeWire.Value] {
        ["commit": .string(commit), "from": .string(from), "switchAction": .string(switchAction ?? self.switchAction)]
    }

    @Test func theSealGoesOutForThePromptedCommitAndSwitchAlone() {
        #expect(vouch.vouches(kind: WireKinds.BuildSeal.kind, args: seal(), action: sealAction))
        // Another commit, another switch's action, none given: refused.
        #expect(!vouch.vouches(kind: WireKinds.BuildSeal.kind, args: seal(commit: Self.a, from: Self.b), action: sealAction))
        #expect(!vouch.vouches(kind: WireKinds.BuildSeal.kind, args: seal(switchAction: UUID().uuidString.lowercased()), action: sealAction))
        #expect(!vouch.vouches(kind: WireKinds.BuildSeal.kind, args: nil, action: sealAction))
        #expect(!vouch.vouches(kind: WireKinds.BuildSeal.kind, args: ["commit": .string(Self.b)], action: sealAction))
        // Any other kind under the seal's action: refused, whatever its arguments.
        for kind in Requests.recorded.subtracting([WireKinds.BuildSeal.kind]).sorted() + ["build.switch", "stop", "set"] {
            #expect(!vouch.vouches(kind: kind, args: seal(), action: sealAction), "\(kind)")
        }
    }

    @Test func thePromptsOwnActionGoesOutByItsWordAndNothingElse() {
        #expect(vouch.vouches(kind: WireKinds.BuildSwitch.kind, args: ["commit": .string(Self.b)], action: switchAction))
        #expect(!vouch.vouches(kind: WireKinds.BuildSwitch.kind, args: ["commit": .string(Self.b)], action: UUID().uuidString.lowercased()))
        // A prompt that named no follow-up vouches for no seal.
        let plain = TypedVouch(words: [NodeIds.code(action: switchAction)])
        #expect(!plain.vouches(kind: WireKinds.BuildSeal.kind, args: seal(), action: sealAction))
    }

    /// The seal's action is vouched for by its id, never by its word: another action with the same four letters goes
    /// out under neither, as the seal or as anything else.
    /// Two action ids found once (an offline search) to share the code ZNMX: no search at run time.
    static let (sealTwinA, sealTwinB) = ("5ea1ac71-0000-4000-8000-000000000000", "5ea1ac71-0000-4000-8000-0000000782b7")

    @Test func anActionWithTheSealsWordIsntVouched() throws {
        try #require(NodeIds.code(action: Self.sealTwinA) == NodeIds.code(action: Self.sealTwinB))
        let twinned = TypedVouch(words: [NodeIds.code(action: switchAction)],
                                 seal: .init(action: Self.sealTwinA, commit: Self.b, switchAction: switchAction))
        #expect(twinned.vouches(kind: WireKinds.BuildSeal.kind, args: seal(), action: Self.sealTwinA))
        #expect(!twinned.vouches(kind: WireKinds.BuildSeal.kind, args: seal(), action: Self.sealTwinB))
        #expect(!twinned.vouches(kind: "stop", args: nil, action: Self.sealTwinB))
    }
}
