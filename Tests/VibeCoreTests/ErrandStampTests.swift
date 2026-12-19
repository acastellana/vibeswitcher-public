import Foundation
import Testing
@testable import VibeCore

/// The session host's errand stamp (`ErrandStamp`, `LeadVault.Request.sealErrand`): only for the caller's own session;
/// its role and project the vault's team record's, never the filer's; and never taken for a wallet stamp, nor a wallet
/// stamp for it.
struct ErrandStampTests {
    private let scratch = Scratch()

    private static let digest = String(repeating: "a", count: 64)

    private func book() -> LeadVault.Book { LeadVault.Book() }

    private func facts(cwd: String = "/work/scratch-folder") -> ErrandStamp.HostFacts {
        ErrandStamp.HostFacts(startedAt: Date(timeIntervalSince1970: 1_800_000_123.25), cwd: cwd, isYours: true)
    }

    @Test func theRoleIsTheVaultsNotTheFilers() throws {
        let book = book()
        let folder = scratch.url("vault")
        let root = "/repos/parser"
        let (lead, worker, user) = (UUID().uuidString, UUID().uuidString, UUID().uuidString)
        let app = book.vault(folder: folder, as: { .app })
        try app.bind(try app.startLead(root: root, branch: "main"), root: root, session: lead)
        let leadVault = book.vault(folder: folder, as: { .session(lead) })
        try leadVault.bind(try leadVault.issue(role: .worker, root: root, task: "t"), root: root, session: worker)
        // The worker files from a folder of its own: its project is still its team's, its role the vault's.
        let workerStamp = try book.vault(folder: folder, as: { .session(worker) }, errand: { self.facts(cwd: "/elsewhere") })
            .sealErrand(session: worker, digest: Self.digest)
        #expect(workerStamp.role == .worker)
        #expect(workerStamp.project == ErrandStamp.project(root: root))
        #expect(workerStamp.startedAt == 1_800_000_123.25)
        let leadStamp = try book.vault(folder: folder, as: { .session(lead) }, errand: { self.facts() }).sealErrand(session: lead, digest: Self.digest)
        #expect(leadStamp.role == .lead && leadStamp.project == ErrandStamp.project(root: root))
        let userStamp = try book.vault(folder: folder, as: { .session(user) }, errand: { self.facts(cwd: "/work/mine/") }).sealErrand(session: user, digest: Self.digest)
        #expect(userStamp.role == .user && userStamp.project == ErrandStamp.project(root: "/work/mine"))
        // Only for the caller's own session, and only with the host's facts.
        #expect(throws: (any Error).self) { try book.vault(folder: folder, as: { .session(user) }, errand: { self.facts() }).sealErrand(session: worker, digest: Self.digest) }
        #expect(throws: (any Error).self) { try book.vault(folder: folder, as: { .app }, errand: { self.facts() }).sealErrand(session: user, digest: Self.digest) }
        #expect(throws: (any Error).self) { try book.vault(folder: folder, as: { .session(user) }).sealErrand(session: user, digest: Self.digest) }
        // Every field is sealed: an edited role, project, start or isYours doesn't verify.
        let verify = book.vault(folder: folder, as: { .app })
        #expect(try verify.verifyErrand([workerStamp]) == [true])
        var edited = workerStamp
        edited.role = .user
        var moved = workerStamp
        moved.project = ErrandStamp.project(root: "/other")
        var restarted = workerStamp
        restarted.startedAt += 1
        var claimed = userStamp
        claimed.isYours.toggle()
        #expect(try verify.verifyErrand([edited, moved, restarted, claimed]) == [false, false, false, false])
    }

    @Test func anErrandStampIsNoWalletStamp() throws {
        let book = book()
        let folder = scratch.url("vault")
        let session = UUID().uuidString.lowercased()
        let stamp = try book.vault(folder: folder, as: { .session(session) }, errand: { self.facts() }).sealErrand(session: session, digest: Self.digest)
        let asWallet = WalletStamp(session: session, digest: Self.digest, seal: stamp.seal)
        #expect(try book.vault(folder: folder, as: { .app }).verifyWallet([asWallet]) == [false])
    }

    @Test func aWalletStampIsNoErrandStamp() throws {
        let book = book()
        let folder = scratch.url("vault")
        let session = UUID().uuidString.lowercased()
        let seal = try book.vault(folder: folder, as: { .session(session) }, userOpened: true).sealWallet(session: session, digest: Self.digest)
        let asErrand = ErrandStamp(session: session, startedAt: 1_800_000_123.25, role: .user, project: ErrandStamp.project(root: "/work/scratch-folder"),
                                   isYours: true, digest: Self.digest, seal: seal)
        #expect(try book.vault(folder: folder, as: { .app }).verifyErrand([asErrand]) == [false])
        // And the domain lines differ by name.
        #expect(String(decoding: ErrandStamp.message(asErrand), as: UTF8.self).hasPrefix("vibeswitcher-errand-stamp-v1\0"))
    }
}
