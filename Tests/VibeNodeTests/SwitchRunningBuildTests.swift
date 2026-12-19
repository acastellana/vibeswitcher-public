import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// The switch-on review's bullet 3 on the command line's side (the Mac spec's "S2"): on the Mac's user's node the
/// build that runs is the host's by token and code (`MacAgent.runningHost(afterASwitch: true)`, handed in as
/// `verified`), never `status`'s host notes, which nothing there writes and any process could forge in a stand-in; a
/// lost `build.switch` reply isn't sent again there (the server that took it ends before the exec); elsewhere nothing
/// changes.
struct SwitchRunningBuildTests {
    static let a = ApprovalCrossBuildTests.a.commit
    static let b = ApprovalCrossBuildTests.b.commit

    /// Red before S2: the Mac's command line read the notes alone, nil there, so no "already", no rollback, and no
    /// recovery after a lost reply.
    @Test func theMacsRunningBuildIsTheVerifiedOneAndANoteChangesNothing() {
        #expect(SwitchFollowUp.running(notes: nil, verified: .success(Self.b)) == .success(Self.b))
        // A forged or stale note: nothing reads it where the host is verified.
        #expect(SwitchFollowUp.running(notes: Self.b, verified: .success(Self.a)) == .success(Self.a))
        #expect(SwitchFollowUp.running(notes: "forged", verified: .success(Self.a)) == .success(Self.a))
        // Unverifiable: a refusal, whatever a note says.
        let unknown = StartRefusal("a job labelled dev.vibeswitcher.node runs pid 7, which isn't the node's host: …", exitCode: 77)
        #expect(SwitchFollowUp.running(notes: Self.b, verified: .failure(unknown)) == .failure(unknown))
        // Linux and a scratch node: the notes, as before.
        #expect(SwitchFollowUp.running(notes: Self.b, verified: nil) == .success(Self.b))
        #expect(SwitchFollowUp.running(notes: nil, verified: nil) == .success(nil))
    }

    /// Red before S2: on the Mac a lost `build.switch` was sent again to the new server, which asked the person a
    /// second time and answered that its outcome isn't known, so the command line failed with the replacement running.
    @Test func aLostSwitchIsNotSentAgainOnTheMac() {
        #expect(!SwitchFollowUp.resendsAfterLoss("build.switch", codeIdentity: true))
        #expect(SwitchFollowUp.resendsAfterLoss("build.switch", codeIdentity: false))
        for kind in ["set", "stop", "build.seal", "status"] {
            #expect(SwitchFollowUp.resendsAfterLoss(kind, codeIdentity: true), "\(kind)")
        }
    }

    /// After a lost reply the verified look decides: the host's pid unchanged on the target is handed over (the plist's
    /// follow-up runs); on the old build, another pid, or not verified, a refusal saying the host may have switched.
    @Test func aLostReplyIsJudgedByTheVerifiedHost() {
        let same = SwitchFollowUp.afterLostReply("the connection closed", commit: Self.b, hostPid: 31589,
                                                 hostCheck: { .success(.init(pid: 31589, build: Self.b)) })
        #expect((try? same.get()) == .init(pid: 31589, build: Self.b))
        for seen: Result<SwitchFollowUp.Host, StartRefusal> in [.success(.init(pid: 31589, build: Self.a)), .success(.init(pid: 1, build: Self.b)),
                                                                .failure(StartRefusal("isn't the node's host", exitCode: 77))] {
            guard case .failure(let refused) = SwitchFollowUp.afterLostReply("the connection closed", commit: Self.b, hostPid: 31589, hostCheck: { seen }) else {
                Issue.record("followed up on \(seen)"); continue
            }
            #expect(refused.text.contains("the host may have switched"), "\(refused.text)")
        }
    }
}
