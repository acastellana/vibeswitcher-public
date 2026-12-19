import Foundation
import Testing
@testable import VibeCore

/// verifier_model bound by its name (the independent review of 2026-11-29, rounds 1 and 2): the review floor keeps only
/// whether the verifier differs from the workers' model, so two verifier choices hashed alike; as a guard rail its own
/// hash is recorded. A record kept before it was guarded takes it at its default (unset), never as the file says at the
/// next settings check or configure; and the audit checks it before it picks who reviews. On fake sessions only.
struct VerifierModelGuardTests: LeadTeamFixture {
    let temp = Scratch()
    let vault: LeadVault
    init() { vault = Self.newVault(in: temp) }

    /// Two verifier choices record two hashes; the floor still can't tell them (its format unchanged).
    @Test func twoVerifierChoicesRecordTwoHashes() {
        var opus = LeadWorkflow(), sonnet = LeadWorkflow()
        opus.verifierModel = "opus"
        sonnet.verifierModel = "sonnet"
        #expect(LeadReviewFloor.starting(from: opus) == LeadReviewFloor.starting(from: sonnet), "the floor can't tell them")
        #expect(LeadVault.guardedHashes(opus)["verifier_model"] != LeadVault.guardedHashes(sonnet)["verifier_model"])
        #expect(LeadVault.guardedHashes(LeadWorkflow())["verifier_model"] == LeadVault.hash(""), "unset reads empty")
    }

    /// A record's hashes, as a test's vault keeps them (asked on the test's own thread).
    private final class Record: @unchecked Sendable {
        var value: [String: String]
        init(_ value: [String: String]) { self.value = value }
    }

    /// A vault whose record holds `record`, taking what is recorded into it.
    private func memoryVault(_ record: Record) -> LeadVault {
        LeadVault(folder: temp.url("memory-vault")) { request in
            switch request {
            case .guarded: return .guarded(record.value.isEmpty ? nil : record.value)
            case .setGuarded(_, let hashes):
                record.value.merge(hashes) { $1 }
                return .approved(true)
            default: throw LeadVault.Refused("none")
            }
        }
    }

    /// An old record (every rail recorded but the later-guarded ones): a worker's verifier_model written before the
    /// upgrade is recorded at unset by the next settings check, and said as changed (held); unset, nothing changes. A
    /// fresh vault (nothing recorded) takes the file as it is, as before: there is nothing for an edit to slip past.
    @Test func anOldRecordTakesTheVerifierAtItsDefault() throws {
        let old = LeadVault.guardedHashes(LeadWorkflow()).filter { !LeadVault.laterGuardedKeys.contains($0.key) }
        var edited = LeadWorkflow()
        edited.verifierModel = "sonnet"
        let record = Record(old)
        let changed = try memoryVault(record).changedSettings(edited, root: "/r")
        #expect(changed.map(\.key) == ["verifier_model"], "\(changed)")
        #expect(record.value["verifier_model"] == LeadVault.hash(""), "recorded at unset, not as the file says")
        let untouched = Record(old)
        #expect(try memoryVault(untouched).changedSettings(LeadWorkflow(), root: "/r").isEmpty)
        let fresh = Record([:])
        #expect(try memoryVault(fresh).changedSettings(edited, root: "/r").isEmpty)
        #expect(fresh.value["verifier_model"] == LeadVault.hash("sonnet"))
    }

    /// configure of another key on an old record never records a worker's verifier_model as the lead's: it is recorded
    /// at unset, and only a configure of verifier_model itself records the lead's choice.
    @Test func configuringAnotherKeyLeavesTheVerifierAtItsDefault() {
        let old = LeadVault.guardedHashes(LeadWorkflow()).filter { !LeadVault.laterGuardedKeys.contains($0.key) }
        var before = LeadWorkflow()
        before.verifierModel = "sonnet"
        let given = ["max_workers": LeadVault.hash("3")]
        let hashes = LeadVault.configureHashes(before: before, given: given, recorded: old)
        #expect(hashes["verifier_model"] == LeadVault.hash(""), "\(hashes)")
        #expect(hashes["max_workers"] == LeadVault.hash("3"))
        let set = LeadVault.configureHashes(before: before, given: ["verifier_model": LeadVault.hash("sonnet")], recorded: old)
        #expect(set["verifier_model"] == LeadVault.hash("sonnet"))
        // Every later-guarded key so, and only those: an ordinary unrecorded rail is taken as the file had it.
        for key in LeadVault.laterGuardedKeys { #expect(hashes[key] == LeadVault.defaultHash(key), "\(key)") }
    }

    private func repo() throws -> String {
        let url = temp.url("verifier")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let root = url.resolvingSymlinksInPath().path
        for args in [["init", "-q", "-b", "main"], ["config", "user.email", "t@t"], ["config", "user.name", "T"]] { Git.run(args, in: root) }
        try commit("a.txt", "one\n", in: root)
        return root
    }

    private func commit(_ file: String, _ text: String, in dir: String) throws {
        let path = dir + "/" + file
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        Git.run(["add", file], in: dir)
        Git.run(["commit", "-q", "-m", "change \(file)"], in: dir)
    }

    /// The audit checks verifier_model before it picks a model (`auditPick` reads it): a worker's edit of it after the
    /// lead configured the project is refused, naming it, and no verifier starts.
    @Test func anAuditNeverPicksAnUnacceptedVerifier() throws {
        let root = try repo()
        let runtime = FakeRuntime()
        let lead = try lead(root, runtime)
        #expect(!lead.call("configure", ["merge_policy": "auto", "test_command": "test -f b.txt"]).isError)
        #expect(!lead.call("add_task", ["title": "Add b", "goal": "b.txt exists", "acceptance": ["test -f b.txt"], "review": "audit"]).isError)
        let started = lead.call("start_worker", ["task": "add-b"])
        #expect(!started.isError, "\(started.text)")
        try commit("b.txt", "bee\n", in: Worktrees.path(root: root, slug: "add-b"))
        let report = try seat("worker-add-b", runtime).call("report", doneReport("added b.txt"))
        #expect(!report.isError, "\(report.text)")
        // A worker writes another verifier into workflow.md.
        let path = root + "/.vibeswitcher/workflow.md"
        let current = FileManager.default.contents(atPath: path) ?? Data()
        try LeadWorkflow.write(LeadWorkflow.updating(current, with: [("verifier_model", "sonnet")]), to: path)
        #expect(LeadWorkflow.load(from: path).verifierModel == "sonnet")
        let audit = lead.call("audit", ["task": "add-b"])
        #expect(audit.isError && audit.text.hasPrefix("Not audited, no verifier started: workflow.md's verifier_model is now `sonnet`"), "\(audit.text)")
        #expect(!runtime.spawned.contains { $0.label.hasPrefix("Verifier:") })
    }
}
