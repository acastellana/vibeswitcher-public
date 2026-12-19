import Foundation
import Testing
@testable import VibeCore

/// A pending switch's approval as the vault judges it (`LeadVaultV2.Pending`, the re-review of round 3's N1): each step
/// under it checked against the vault's own record at that instant, the use recorded in the same act, an end refused
/// once the use came first, and an end's and a use's record written through nothing else.
struct LeadVaultV2PendingTests {
    static let commit = String(repeating: "b", count: 40)
    static let args = #"{"commit":"\#(commit)","within":3600}"#

    /// A book holding an approval of `args` made at `at`, its request done.
    static func approved(_ action: String = "p", args: String = args, at: Double = 1_000) -> LeadVaultV2.Book? {
        var book: LeadVaultV2.Book?
        _ = LeadVaultV2.answer(.recordUserAction(action: action, kind: LeadVaultV2.Pending.approvalKind, subject: nil, digest: LeadVaultV2.digest(args)),
                               from: .app, book: &book, now: at, on: true)
        _ = LeadVaultV2.answer(.finishUserAction(action: action, kind: LeadVaultV2.Pending.approvalKind, outcome: .init(done: true, note: nil)),
                               from: .app, book: &book, now: at, on: true)
        return book
    }

    static func step(_ step: LeadVaultV2.Pending.Step, _ book: inout LeadVaultV2.Book?, action: String = "p", args: String = args, at: Double = 2_000) -> LeadVaultV2.Reply {
        LeadVaultV2.answer(.pendingStep(approval: action, args: args, step: step.rawValue), from: .app, book: &book, now: at, on: true)
    }

    static func end(_ subject: String, _ book: inout LeadVaultV2.Book?, action: String = "p", at: Double = 2_000) -> LeadVaultV2.Reply {
        LeadVaultV2.answer(.endPending(approval: action, subject: subject, digest: LeadVaultV2.Pending.endDigest(commit)), from: .app, book: &book, now: at, on: true)
    }

    static func refused(_ reply: LeadVaultV2.Reply, _ text: String) -> Bool {
        if case .refused(let why) = reply { return why.contains(text) }
        return false
    }

    /// Open: the install's record goes, the use goes once and is recorded; a second use, an install after it, and a cancel
    /// after it are refused (the cancel saying the switch was asked already); the end a use may have is recorded; the
    /// seal goes after the use, and not after an end that says nothing switched.
    @Test func aUseIsOneCompareAndSet() {
        var book = Self.approved()
        #expect(Self.step(.seal, &book).isRefused)
        #expect(Self.step(.install, &book) == .ok)
        #expect(Self.step(.use, &book) == .recorded(first: true))
        #expect(book?.actions.contains { $0.action == "p" && $0.kind == LeadVaultV2.Pending.usedKind && $0.subject == Self.commit } == true)
        #expect(Self.refused(Self.step(.use, &book), "was asked already"))
        #expect(Self.refused(Self.step(.install, &book), "was asked already"))
        for no in ["cancelled", "replaced", "dropped", "expired"] {
            #expect(Self.refused(Self.end(no, &book), LeadVaultV2.Pending.usedAlready), "\(no)")
        }
        #expect(Self.step(.seal, &book) == .ok)
        #expect(Self.end("switched", &book) == .recorded(first: true))
        #expect(Self.end("failed", &book) == .recorded(first: false))
        #expect(Self.step(.seal, &book) == .ok)
    }

    /// Ended first: no use, no install, no seal; the end stands (another one isn't recorded over it).
    @Test func anEndFirstRefusesTheUse() {
        var book = Self.approved()
        #expect(Self.end("cancelled", &book) == .recorded(first: true))
        #expect(Self.refused(Self.step(.use, &book), "ended (cancelled)"))
        #expect(Self.refused(Self.step(.install, &book), "ended (cancelled)"))
        #expect(Self.step(.seal, &book).isRefused)
        #expect(Self.end("replaced", &book) == .recorded(first: false))
        #expect(book?.actions.contains { $0.kind == LeadVaultV2.Pending.usedKind } == false)
    }

    /// Its window by the vault's clock: a use a moment inside it goes; one at its end is refused. Other arguments than the
    /// approval's (another build, another window), an approval never recorded, and one refused when asked: refused.
    @Test func theApprovalIsTheVaultsOwnBoundToItsArgumentsAndWindow() {
        var late = Self.approved()
        #expect(Self.refused(Self.step(.use, &late, at: 1_000 + 3600), "window ended"))
        var inside = Self.approved()
        #expect(Self.step(.use, &inside, at: 1_000 + 3599) == .recorded(first: true))
        var other = Self.approved()
        let otherBuild = #"{"commit":"\#(String(repeating: "c", count: 40))","within":3600}"#
        #expect(Self.refused(Self.step(.use, &other, args: otherBuild), "carried other arguments"))
        #expect(Self.refused(Self.step(.use, &other, args: #"{"commit":"\#(Self.commit)","within":86400}"#), "carried other arguments"))
        #expect(Self.refused(Self.step(.use, &other, action: "q"), "No approval q"))
        var refusedWhenAsked = Self.approved()
        _ = LeadVaultV2.answer(.recordUserAction(action: "r", kind: LeadVaultV2.Pending.approvalKind, subject: nil, digest: LeadVaultV2.digest(Self.args)),
                               from: .app, book: &refusedWhenAsked, now: 1_000, on: true)
        _ = LeadVaultV2.answer(.finishUserAction(action: "r", kind: LeadVaultV2.Pending.approvalKind, outcome: .init(done: false, note: "no")),
                               from: .app, book: &refusedWhenAsked, now: 1_000, on: true)
        #expect(Self.refused(Self.step(.use, &refusedWhenAsked, action: "r"), "was refused"))
        // No window said: the default, by the vault's clock.
        let plain = #"{"commit":"\#(Self.commit)"}"#
        var defaulted = Self.approved(args: plain)
        #expect(Self.refused(Self.step(.use, &defaulted, args: plain, at: 1_000 + LeadVaultV2.Pending.defaultWindow), "window ended"))
    }

    /// An end's and a use's record only through the checked requests: a plain record of either kind is refused, by any
    /// caller; and only the app asks the checked ones.
    @Test func anEndOrAUseIsWrittenOnlyThroughItsCheck() {
        var book = Self.approved()
        for kind in [LeadVaultV2.Pending.endedKind, LeadVaultV2.Pending.usedKind] {
            let plain = LeadVaultV2.answer(.recordUserAction(action: "p", kind: kind, subject: "cancelled", digest: "d"), from: .app, book: &book, on: true)
            #expect(Self.refused(plain, "only through its checked request"), "\(kind)")
        }
        let session = LeadVaultV2.answer(.pendingStep(approval: "p", args: Self.args, step: "use"), from: .session("x"), book: &book, on: true)
        #expect(session.isRefused)
        #expect(Self.step(.use, &book) == .recorded(first: true))
    }
}

extension LeadVaultV2.Reply {
    var isRefused: Bool { if case .refused = self { true } else { false } }
}
