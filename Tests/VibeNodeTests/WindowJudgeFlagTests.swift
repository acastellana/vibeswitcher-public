import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// The window flag on the dialog's own caller check (`ApprovalVoice.judge`, build 13): it takes `window.pair` from the pinned
/// window app, and nothing else: any other kind with the flag set, and `window.pair` without it, is held to the command line.
struct WindowJudgeFlagTests {
    private static let pid: pid_t = 9_000_778
    private static let pin = Data(repeating: 0xab, count: 20)
    private static let own = Data(repeating: 0x5e, count: 20)

    /// The voice of a node whose record pins one build (its command line `ApprovalVoiceTests.commandLine`), the window pin `pin`,
    /// and a peer `pid` running `peerRuns` and no other code.
    private static func voice(_ person: ApprovalVoiceTests.Person, pin: Data?, peerRuns: Data) -> ApprovalVoice {
        let record = NodePins(uid: getuid(), builds: [.init(commit: String(repeating: "a", count: 40), host: Data(repeating: 2, count: 20), server: own,
                                                            cli: ApprovalVoiceTests.commandLine)])
        return ApprovalVoice(authenticator: person, commandLine: ApprovalVoiceTests.commandLine, coalition: ApprovalVoiceTests.nodeCoalition,
                             runs: { token, code in token.pid == Self.pid && code == peerRuns }, hardened: { _ in true },
                             pins: { .success(record) }, own: own, windowPin: { pin })
    }

    private static let facts = ApprovalVoiceTests.facts(pid: pid, uid: getuid(), ancestry: [pid, 800], terminal: .none, coalition: ApprovalVoiceTests.terminalCoalition)

    private func judge(_ voice: ApprovalVoice, _ kind: String, window: Bool) -> Voice {
        voice.judge(kind: kind, card: "a card", peer: ApprovalVoiceTests.token(Self.pid), facts: Self.facts, live: ApprovalVoiceTests.live, uid: getuid(), window: window)
    }

    @Test func thePinnedAppsWindowPairIsAskedAtTheDialog() {
        let person = ApprovalVoiceTests.Person(.approved)
        #expect(judge(Self.voice(person, pin: Self.pin, peerRuns: Self.pin), "window.pair", window: true) == .user)
        #expect(person.asked.count == 1, "\(person.asked)")
    }

    @Test func theFlagOpensNoOtherKindAndTheKindAloneOpensNothing() {
        let person = ApprovalVoiceTests.Person(.approved)
        let voice = Self.voice(person, pin: Self.pin, peerRuns: Self.pin)
        for kind in ["approve", "update", "set", "build.switch", "config.accept", "hooks.install", "journal.ack", "lead", "status", "window.pair.x", "WINDOW.PAIR"] {
            // Held to the command line: refused as no build's command line (a switch says which line of the record it failed).
            guard case .notUser(let why) = judge(voice, kind, window: true) else { Issue.record("\(kind) with the window flag was taken"); continue }
            #expect(why.hasPrefix(ApprovalVoice.notTheCommandLine), "\(kind) with the window flag: \(why)")
        }
        #expect(judge(voice, "window.pair", window: false) == .notUser(ApprovalVoice.notTheCommandLine), "window.pair without the flag")
        #expect(person.asked.isEmpty, "\(person.asked)")
    }

    @Test func withTheFlagAStrangerOrNoPinIsRefusedAndTheCommandLineIsNotTheWindow() {
        let person = ApprovalVoiceTests.Person(.approved)
        let stranger = judge(Self.voice(person, pin: Self.pin, peerRuns: Data(repeating: 1, count: 20)), "window.pair", window: true)
        let cli = judge(Self.voice(person, pin: Self.pin, peerRuns: ApprovalVoiceTests.commandLine), "window.pair", window: true)
        let unpinned = judge(Self.voice(person, pin: nil, peerRuns: Self.pin), "window.pair", window: true)
        for said in [stranger, cli] {
            guard case .notUser(let why) = said else { Issue.record("taken: \(said)"); continue }
            #expect(why.contains("isn't the window app this node was told of"), "\(why)")
        }
        guard case .notUser(let why) = unpinned else { Issue.record("taken with no pin"); return }
        #expect(why.contains("no window app is named"), "\(why)")
        #expect(person.asked.isEmpty)
    }
}
