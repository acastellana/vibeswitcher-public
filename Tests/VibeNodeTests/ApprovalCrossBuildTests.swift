import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// The switch-on review's bullet 2 (row 7 across builds; the Mac spec's "S2"): with build A serving and build B
/// installed, two rows of one root-owned record with different command lines, B's command line's `build.switch` to B
/// reaches A's dialog and, approved, the handover; and since 2026-12-05 every other kind from B's command line is taken
/// as A's own is (the installed command line between install and switch). Nothing else widens: a switch to a commit
/// other than its own row's, a command line in no row or in another uid's record, an unreadable record or one without
/// A's own row, are refused before any dialog. The record, the peers' code and the person are injected; no
/// dialog is ever shown.
struct ApprovalCrossBuildTests {
    typealias V = ApprovalVoiceTests

    /// A build's row: its host, server and command line, each its own made-up cdhash.
    static func row(_ byte: UInt8, _ digit: Character) -> NodePins.Build {
        NodePins.Build(commit: String(repeating: digit, count: 40), host: Data(repeating: byte, count: 20),
                       server: Data(repeating: byte + 1, count: 20), cli: Data(repeating: byte + 2, count: 20))
    }
    static let a = row(0xa0, "a"), b = row(0xb0, "b"), c = row(0xc0, "c")
    static let record = NodePins(uid: V.uid, builds: [a, b, c])
    static let card = "1234 · switch the node to build bbbbbbbbbbbb"

    /// A's server's voice (its anchor A's command line, read at its start), the peer pid 900 running `peer`'s code.
    static func voice(_ person: V.Person, peer: Data?, pins: Result<NodePins, NodePins.Refused> = .success(record),
                      own: Data? = a.server) -> ApprovalVoice {
        ApprovalVoice(authenticator: person, commandLine: a.cli, coalition: V.nodeCoalition, runs: { token, code in
            token.pid == 900 && code == peer
        }, hardened: { _ in true }, pins: { pins }, own: own)
    }

    static func to(_ build: NodePins.Build) -> [String: NodeWire.Value] { ["commit": .string(build.commit)] }

    static func judged(_ voice: ApprovalVoice, kind: String = "build.switch", args: [String: NodeWire.Value]? = to(b),
                       card: String? = card) -> Voice {
        voice.judge(kind: kind, card: card, args: args, peer: V.token(900), facts: V.facts(), live: V.live, uid: V.uid)
    }

    /// Red before S2: A's server refused B's command line as "not the installed command line", so no handover was ever
    /// approved. Now asked, naming the target, and approved it is the user's.
    @Test func bsCommandLineSwitchingToBIsAskedAndApproved() {
        let person = V.Person(.approved)
        #expect(Self.judged(Self.voice(person, peer: Self.b.cli)) == .user)
        #expect(person.asked == ["switch your node to another build: \(Self.card)"], "\(person.asked)")
        // The silent checks pass on their own, before the dialog's place.
        #expect(Self.voice(person, peer: Self.b.cli).callerRefusal(kind: "build.switch", args: Self.to(Self.b), peer: V.token(900),
                                                                   facts: V.facts(), live: V.live, uid: V.uid) == nil)
        // Declined: not the user's.
        let declined = V.Person(.declined("cancelled at the Mac"))
        #expect(Self.judged(Self.voice(declined, peer: Self.b.cli)) == .notUser("declined at the Mac (cancelled at the Mac)"))
    }

    /// A command line in no row, in another uid's record, or with the record unreadable, without A's own row, or naming
    /// two rows: refused, nobody asked.
    @Test func aCommandLineNoRowVouchesForIsRefusedBeforeAnyDialog() {
        let person = V.Person(.approved)
        func refusal(_ voice: ApprovalVoice) -> String? {
            if case .notUser(let why) = Self.judged(voice) { return why }
            return nil
        }
        let stranger = refusal(Self.voice(person, peer: Data(repeating: 0x11, count: 20)))
        #expect(stranger?.contains("no build's command line in the node's record") == true, "\(stranger ?? "passed")")
        let otherUid = refusal(Self.voice(person, peer: Self.b.cli, pins: .success(NodePins(uid: 502, builds: [Self.a, Self.b]))))
        #expect(otherUid?.contains("uid 502's") == true, "\(otherUid ?? "passed")")
        let unreadable = refusal(Self.voice(person, peer: Self.b.cli, pins: .failure(NodePins.Refused("is uid 502's, not 501's"))))
        #expect(unreadable?.contains("the node's record can't be read") == true && unreadable?.contains("uid 502's") == true, "\(unreadable ?? "passed")")
        let ownGone = refusal(Self.voice(person, peer: Self.b.cli, pins: .success(NodePins(uid: V.uid, builds: [Self.b, Self.c]))))
        #expect(ownGone?.contains("this server's own build isn't in the node's record") == true, "\(ownGone ?? "passed")")
        let ownUnread = refusal(Self.voice(person, peer: Self.b.cli, own: nil))
        #expect(ownUnread?.contains("this server's own build isn't in the node's record") == true, "\(ownUnread ?? "passed")")
        // A record whose rows share a command line (the parser refuses one; a record built otherwise is refused too).
        var twin = Self.c
        twin.cli = Self.b.cli
        let ambiguous = refusal(Self.voice(person, peer: Self.b.cli, pins: .success(NodePins(uid: V.uid, builds: [Self.a, Self.b, twin]))))
        #expect(ambiguous?.contains("more than one build") == true, "\(ambiguous ?? "passed")")
        #expect(person.asked.isEmpty, "\(person.asked)")
    }

    /// Red before 2026-12-05 (build e57d93a64 installed on a node running 64903bd1a): the install moved `current` to B,
    /// and the user's everyday `vibeswitcher`, B's, was refused by A's server for every kind but the switch: "not the
    /// user's voice: it isn't the installed command line (its code isn't the build's)", so each command needed A's full
    /// path. Now B's command line, a build the root-owned record pins, is taken for every kind as A's own is: a read is
    /// the user's at once, a state change still goes to the dialog. A command line in no row stays refused.
    @Test func theInstalledCommandLineIsTakenBetweenInstallAndSwitch() {
        let person = V.Person(.approved)
        let voice = Self.voice(person, peer: Self.b.cli)
        let kinds = NodeWire.taken.filter { NodeWire.kinds[$0] == .user && $0 != "build.switch" }.sorted()
        #expect(kinds.contains("build.seal") && kinds.contains("stop") && kinds.contains("approve.list"), "\(kinds)")
        for kind in kinds + ["status"] {
            let judged = Self.judged(voice, kind: kind, args: Self.to(Self.b), card: "something")
            #expect(judged != .notUser("it isn't the installed command line (its code isn't the build's)"), "\(kind)")
            #expect(judged == .user, "\(kind): \(judged)")
        }
        let changes = kinds.filter { NodeWire.changesState($0) }
        #expect(!changes.isEmpty && person.asked.count == changes.count, "each state change asked at the dialog: \(person.asked)")
        let stranger = Self.voice(V.Person(.approved), peer: Data(repeating: 0x11, count: 20))
        #expect(Self.judged(stranger, kind: "approve.list", args: nil, card: nil)
                == .notUser(ApprovalVoice.notTheCommandLine))
    }

    /// B's command line may ask only for B: a switch to C or back to A, or with no commit, is refused, nobody asked.
    @Test func bsCommandLineMayAskOnlyForItsOwnBuild() {
        let person = V.Person(.approved)
        let voice = Self.voice(person, peer: Self.b.cli)
        for args: [String: NodeWire.Value]? in [Self.to(Self.c), Self.to(Self.a), nil, ["commit": .string("main")], ["commit": .int(1)]] {
            guard case .notUser(let why) = Self.judged(voice, args: args) else { Issue.record("passed with \(String(describing: args))"); continue }
            #expect(why.contains("build \(Self.b.commit)'s command line") && why.contains("only a switch to \(Self.b.commit)"), "\(why)")
        }
        // A switch's other arguments (the update's acceptance of the builds folder) aren't B's command line's to send.
        for extra: [String: NodeWire.Value] in [["buildsAfter": .string("x")], ["buildsBeforeListing": .array([.string("x")])]] {
            guard case .notUser(let why) = Self.judged(voice, args: Self.to(Self.b).merging(extra) { $1 }) else { Issue.record("passed with \(extra)"); continue }
            #expect(why.contains("a switch's commit from and nothing else"), "\(why)")
        }
        #expect(person.asked.isEmpty, "\(person.asked)")
    }

    /// The server's own build's command line is taken as before, for every kind; another build's line ran first.
    @Test func theServersOwnCommandLineIsTakenAsBefore() {
        let person = V.Person(.approved)
        let voice = Self.voice(person, peer: Self.a.cli, pins: .failure(NodePins.Refused("unread")))
        #expect(Self.judged(voice) == .user)
        #expect(Self.judged(voice, kind: "set", args: ["key": .string("lead_mail"), "value": .string("off")], card: "set lead_mail") == .user)
        #expect(Self.judged(voice, kind: "status", args: nil, card: nil) == .user)
        // The silent lines still run for a cross-build caller: a session's terminal refuses it.
        let cross = Self.voice(person, peer: Self.b.cli)
        #expect(cross.judge(kind: "build.switch", card: Self.card, args: Self.to(Self.b), peer: V.token(900), facts: V.facts(terminal: .named("/dev/ttys009")),
                            live: V.live, uid: V.uid) == .notUser("its terminal /dev/ttys009 is a live session's"))
        #expect(person.asked.count == 2)
    }
}
