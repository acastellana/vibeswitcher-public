import Foundation
import Testing
@testable import VibeCore

/// A lead started on another build than the node's has its worker and verifier launches refused by the vault until
/// the node restarted it (`LeadVault.Request.holdLeadLaunches`, the node's `BuildRotation.swift`; the review of
/// after-a-switch, I3: being told to start none wasn't a guarantee). The refusal comes at the launch folder's reservation,
/// before any file is placed, and at the grant, with the node's reason; nothing is held, nothing spawned. Only the app
/// holds or lifts it, and a new or rotated lead isn't held.
struct LeadLaunchesHeldTests: LeadTeamFixture {
    let temp = Scratch()
    let vault: LeadVault
    init() { vault = Self.newVault(in: temp) }

    static let reason = "Not started: the node restarts you on build bbbbbbbbbbbb first."

    func repo() throws -> String {
        let url = temp.url("held")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let root = url.resolvingSymlinksInPath().path
        for args in [["init", "-q", "-b", "main"], ["config", "user.email", "t@t"], ["config", "user.name", "T"]] { Git.run(args, in: root) }
        try "one\n".write(toFile: root + "/a.txt", atomically: true, encoding: .utf8)
        Git.run(["add", "a.txt"], in: root)
        Git.run(["commit", "-q", "-m", "first"], in: root)
        return root
    }

    @Test func aHeldLeadsWorkerAndVerifierLaunchesAreRefusedWithTheNodesReasonUntilLifted() throws {
        let root = try repo()
        let runtime = FakeRuntime()
        let lead = try lead(root, runtime)
        lead.power = { nil }
        let session = try #require(runtime.me.session)
        #expect(!lead.call("add_task", ["title": "Fix it", "goal": "g", "acceptance": ["a"]]).isError)
        try vault.holdLeadLaunches(root: root, session: session, reason: Self.reason)

        let refused = lead.call("start_worker", ["task": "fix-it"])
        #expect(refused.isError && refused.text.contains(Self.reason), "\(refused.text)")
        #expect(runtime.spawned.isEmpty, "nothing started")
        #expect(vault.heldConfig(root: root).isEmpty, "nothing held: \(vault.heldConfig(root: root))")
        #expect(BoardStore(root: root).load().task("fix-it")?.worker == nil)
        // The grant itself, as a verifier's launch asks it.
        let fromLead = vault(for: runtime)
        #expect(throws: LeadVault.Refused(Self.reason)) { try fromLead.issue(role: .verifier, root: root, task: "fix-it") }
        // Only the app holds or lifts it.
        #expect(throws: LeadVault.Refused.self) { try fromLead.holdLeadLaunches(root: root, session: session, reason: nil) }
        #expect(throws: LeadVault.Refused.self) { try vault.holdLeadLaunches(root: root, session: "not-the-lead", reason: Self.reason) }

        try vault.holdLeadLaunches(root: root, session: session, reason: nil)
        let started = lead.call("start_worker", ["task": "fix-it"])
        #expect(!started.isError, "\(started.text)")
        #expect(!runtime.spawned.isEmpty)
    }

    /// The node's rotation moves the role to the fresh lead: it isn't held (nor is a lead the app starts anew).
    @Test func aRotatedLeadIsNotHeld() throws {
        let root = try repo()
        let runtime = FakeRuntime()
        _ = try lead(root, runtime)
        let old = try #require(runtime.me.session)
        try vault.holdLeadLaunches(root: root, session: old, reason: Self.reason)
        try vault.rotateLead(root: root, expected: old, session: "fresh-lead")
        let fresh = book.vault(folder: vault.folder, as: { .session("fresh-lead") })
        #expect(throws: Never.self) { _ = try fresh.issue(role: .worker, root: root, task: "fix-it") }
        // The old session holds no role any more: nothing to hold.
        #expect(throws: LeadVault.Refused.self) { try vault.holdLeadLaunches(root: root, session: old, reason: Self.reason) }
    }
}
