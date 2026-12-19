import Foundation
import Testing
@testable import VibeCore

/// The cutover of a project whose records leave it, as `v2`'s lead makes it: the records committed under docs/lead and
/// docs/lead-v2 on its base, `move_records`, `records_dir` set outside, both folders taken out by a merge. After it every
/// writer of a record writes in the outside folder, its commits land there, and no commit on the base touches
/// docs/lead*. Every repository and folder here is a scratch one.
@Suite(.serialized)
struct LeadRecordsCutoverTests: LeadTeamFixture {
    let temp = Scratch()
    let vault: LeadVault
    init() { vault = Self.newVault(in: temp) }

    static let base = "v2-phase1-join"
    static let inTree = ["docs/lead", "docs/lead-v2"]

    func read(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }
    func head(_ root: String) -> String { Git.run(["rev-parse", Self.base], in: root).output }

    /// A repository on `base` with records committed under both folders, and the lint its records are held to.
    func repo() throws -> String {
        let url = temp.url("project")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let root = url.resolvingSymlinksInPath().path
        for args in [["init", "-q", "-b", Self.base], ["config", "user.email", "t@t"], ["config", "user.name", "T"]] { Git.run(args, in: root) }
        for (path, text) in [("a.txt", "one\n"), ("Tests/CoreTests/PrivateNamesLintTests.swift", "// the lint\n"),
                             ("docs/lead/progress.md", "# Progress\n\n- 2026-12-03 15:26 An early line\n"),
                             ("docs/lead/decisions.md", "# Decisions\n\n## 2026-12-03 18:41:04 An early decision\n\nw\n\n"),
                             ("docs/lead-v2/progress.md", "# Progress\n\n- 2026-11-19 10:00 The older line's\n")] {
            let file = root + "/" + path
            try FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try text.write(toFile: file, atomically: true, encoding: .utf8)
        }
        #expect(Git.run(["add", "-A"], in: root).ok)
        #expect(Git.run(["commit", "-q", "-m", "first"], in: root).ok)
        return root
    }

    /// A branch audited clean, its worktree changed by `change`.
    func audited(_ lead: LeadToolset, _ runtime: FakeRuntime, root: String, slug: String, _ change: (String) throws -> Void) throws {
        _ = lead.call("add_task", ["title": slug, "goal": "g", "acceptance": ["a"]])
        _ = lead.call("start_worker", ["task": slug])
        let worktree = Worktrees.path(root: root, slug: slug)
        try change(worktree)
        #expect(Git.run(["commit", "-q", "-m", slug], in: worktree).ok)
        _ = try seat("worker-\(slug)", runtime).call("report", doneReport("done"))
        _ = lead.call("audit", ["task": slug])
        _ = try seat("verify-\(slug)", runtime).call("submit_audit", ["completion": "complete", "integrity": "clean", "summary": "checked"])
    }

    @Test func afterTheCutoverNoWriterPutsARecordOnTheBase() throws {
        let root = try repo()
        let runtime = FakeRuntime()
        let lead = try lead(root, runtime)
        lead.recordLints = { .all }
        let records = temp.url("records").path + "/v2"
        // A line not committed yet, as there always is one: the move takes it along.
        try lead.store.appendProgress("Written in the tree, not committed")

        // The cutover, as the lead makes it: the older line's folder in one of its own, the lead's, then records_dir.
        let older = lead.call("move_records", ["to": temp.url("records-older").path, "from": "docs/lead-v2"])
        #expect(!older.isError, "\(older.text)")
        let moved = lead.call("move_records", ["to": records])
        #expect(!moved.isError, "\(moved.text)")
        let set = lead.call("configure", ["records_dir": records])
        #expect(!set.isError, "\(set.text)")
        #expect(read(records + "/progress.md").contains("Written in the tree, not committed"))
        #expect(read(records + "/decisions.md").contains("An early decision"))
        // The lead's own configure is recorded as its own: nothing is held for an accept.
        #expect(try vault.changedSettings(lead.workflow, root: root).isEmpty)

        // Both folders taken out, by a merge. The line the tree still has uncommitted stops it, by name: nothing is lost
        // by taking the file back to its commit, the move has it.
        try audited(lead, runtime, root: root, slug: "records-out") { Git.run(["rm", "-q", "-r"] + Self.inTree, in: $0) }
        let before = head(root)
        let stopped = lead.call("merge", ["task": "records-out"])
        #expect(stopped.isError && stopped.text.contains("docs/lead/progress.md"), "\(stopped.text)")
        #expect(head(root) == before)
        #expect(Git.run(["checkout", "--", "docs/lead"], in: root).ok)
        let out = lead.call("merge", ["task": "records-out"])
        #expect(!out.isError, "\(out.text)")
        let cut = head(root)
        #expect(Git.run(["ls-tree", "-r", "--name-only", Self.base, "--"] + Self.inTree, in: root).output.isEmpty)

        // Every writer, then the commit: the text in the outside folder and its repository, nothing in the project.
        func wrote(_ who: String, _ kind: LeadRecords.Kind, _ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(read(records + "/" + kind.name).contains(text), "\(who) wrote in \(kind.name)", sourceLocation: sourceLocation)
            switch lead.records.flush(base: Self.base) {
            // redact_record commits by itself.
            case .recorded, .unchanged: break
            case let other: Issue.record("\(who): \(other)", sourceLocation: sourceLocation)
            }
            #expect(Git.run(["show", "HEAD:\(kind.name)"], in: records).output.contains(text), "\(who) is committed outside", sourceLocation: sourceLocation)
            #expect(head(root) == cut, "\(who) moved the base", sourceLocation: sourceLocation)
            #expect(Git.run(["status", "--porcelain", "--untracked-files=all"], in: root).output.isEmpty, "\(who) wrote in the project", sourceLocation: sourceLocation)
        }
        #expect(!lead.call("record_decision", ["decision": "Decided after", "why": "w"]).isError)
        wrote("record_decision", .decisions, "Decided after")
        #expect(!lead.call("post_update", ["title": "Posted after", "body": "b"]).isError)
        wrote("post_update", .progress, "Update: Posted after")
        #expect(!lead.call("record_incident", ["what": "Broke after", "evidence": "e"]).isError)
        wrote("record_incident", .incidents, "Broke after")
        try lead.store.update { _ = $0.ask("Ship?", options: ["Yes", "No"], priority: nil, whyNow: nil, proposal: "Yes", decideIn: 1, at: 1_000) }
        #expect(try lead.store.runTimers(now: 2_000).count == 1)
        wrote("a question's timer", .decisions, "Ship?")
        let heading = try #require(read(records + "/decisions.md").components(separatedBy: "\n").first { $0.hasSuffix("Decided after") })
        #expect(!lead.call("archive_decisions", ["entries": [String(heading.dropFirst(3))], "reason": "done"]).isError)
        wrote("archive_decisions", .archive, "Decided after")
        let name = LeadRecordTextTests.privateName
        try lead.store.appendProgress("A line naming \(name)")
        let bad = try #require(read(records + "/progress.md").components(separatedBy: "\n").first { $0.contains(name) })
        let redacted = lead.call("redact_record", ["file": "progress.md", "line": name, "text": bad.replacingOccurrences(of: name, with: "project-b")])
        #expect(!redacted.isError, "\(redacted.text)")
        wrote("redact_record", .progress, "A line naming project-b")
        // The month's roll of progress.md: the early line, of a month gone by, leaves for the archive.
        lead.records.flush(base: Self.base, now: Date().addingTimeInterval(40 * 86_400))
        wrote("progress.md's roll", .progressArchive, "Posted after")
        #expect(LeadRecords.Kind.allCases.count == 5, "a new record: its writer belongs in this test")

        // A merge, its flush and its own lines ("Lead: N decisions, M progress lines" was their commit here).
        #expect(!lead.call("record_decision", ["decision": "Decided before a merge", "why": "w"]).isError)
        try audited(lead, runtime, root: root, slug: "add-b") { try "b\n".write(toFile: $0 + "/b.txt", atomically: true, encoding: .utf8); Git.run(["add", "b.txt"], in: $0) }
        let merged = lead.call("merge", ["task": "add-b"])
        #expect(!merged.isError, "\(merged.text)")
        #expect(Git.run(["show", "HEAD:decisions.md"], in: records).output.contains("Decided before a merge"))

        // The base since the cutover holds the merge's code alone: no records commit, nothing of docs/lead*.
        let since = Git.run(["log", "--format=%s", "\(cut)..\(Self.base)"], in: root).output.split(separator: "\n").map(String.init)
        #expect(!since.isEmpty && !since.contains { LeadRecords.isSubject($0) }, "\(since)")
        #expect(Git.run(["log", "--format=%h", "\(cut)..\(Self.base)", "--"] + Self.inTree, in: root).output.isEmpty)
        for folder in Self.inTree { #expect(!FileManager.default.fileExists(atPath: root + "/" + folder)) }
        #expect(read(records + "/progress.md").contains("Merged add-b"))
    }
}
