import Foundation
import Testing
@testable import VibeCore

/// The lead's records kept outside the project (`records_dir:` an absolute path or `~/…`): every writer writes in that
/// folder, the records commit lands in the folder's own git repository, and nothing of them reaches the project's base
/// branch; a merge that adds anything under docs/lead is refused there. Every repository and folder here is a scratch one.
@Suite(.serialized)
struct LeadRecordsOutsideTests: LeadTeamFixture {
    let temp = Scratch()
    let vault: LeadVault
    init() { vault = Self.newVault(in: temp) }

    func repo() throws -> String {
        let url = temp.url("project")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let root = url.resolvingSymlinksInPath().path
        for args in [["init", "-q", "-b", "main"], ["config", "user.email", "t@t"], ["config", "user.name", "T"]] { Git.run(args, in: root) }
        try "one\n".write(toFile: root + "/a.txt", atomically: true, encoding: .utf8)
        Git.run(["add", "a.txt"], in: root)
        Git.run(["commit", "-q", "-m", "first"], in: root)
        return root
    }

    /// An empty scratch folder for the records, outside every repository, its path with symlinks resolved.
    func folder(_ name: String = "lead-records") throws -> String {
        let url = temp.url(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath().path
    }

    func head(_ ref: String, _ root: String) -> String { Git.run(["rev-parse", ref], in: root).output }

    func read(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }

    func workflow(_ root: String, _ text: String) throws {
        try FileManager.default.createDirectory(atPath: root + "/.vibeswitcher", withIntermediateDirectories: true)
        try text.write(toFile: root + "/.vibeswitcher/workflow.md", atomically: true, encoding: .utf8)
    }

    func subjects(_ range: String, _ root: String) -> [String] {
        Git.run(["log", "--format=%s", range], in: root).output.split(separator: "\n").map(String.init)
    }

    /// A commit on top of main (main itself unmoved) that writes `file` with `text`.
    func candidate(_ root: String, _ file: String, _ text: String) throws -> String {
        Git.run(["checkout", "-q", "-b", "side-\(UUID().uuidString.prefix(6))"], in: root)
        let path = root + "/" + file
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        Git.run(["add", file], in: root)
        Git.run(["commit", "-q", "-m", "add \(file)"], in: root)
        let made = head("HEAD", root)
        Git.run(["checkout", "-q", "main"], in: root)
        return made
    }

    func audited(_ lead: LeadToolset, _ runtime: FakeRuntime, root: String, slug: String, file: String) throws {
        _ = lead.call("add_task", ["title": slug, "goal": "g", "acceptance": ["a"]])
        _ = lead.call("start_worker", ["task": slug])
        let worktree = Worktrees.path(root: root, slug: slug)
        let path = worktree + "/" + file
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try "\(slug)\n".write(toFile: path, atomically: true, encoding: .utf8)
        Git.run(["add", file], in: worktree)
        Git.run(["commit", "-q", "-m", "add \(file)"], in: worktree)
        _ = try seat("worker-\(slug)", runtime).call("report", doneReport("added"))
        _ = lead.call("audit", ["task": slug])
        _ = try seat("verify-\(slug)", runtime).call("submit_audit", ["completion": "complete", "integrity": "clean", "summary": "checked"])
    }

    // MARK: The records commit goes to the records repository

    /// record_decision, a progress line and a merge: the base holds the merge's code and nothing of the records; the
    /// records folder's own repository (made by the first commit) holds one records commit, with the usual subject.
    @Test func outsideRecordsCommitInTheirOwnRepositoryNeverOnTheBase() throws {
        let root = try repo()
        let records = try folder()
        let runtime = FakeRuntime()
        let lead = try lead(root, runtime)
        let set = lead.call("configure", ["records_dir": records])
        #expect(!set.isError, "\(set.text)")
        let before = head("main", root)
        let decided = lead.call("record_decision", ["decision": "Keep the records outside", "why": "the public cutover"])
        #expect(!decided.isError, "\(decided.text)")
        try BoardStore(root: root).appendProgress("A progress line before the merge")
        try audited(lead, runtime, root: root, slug: "add-b", file: "b.txt")
        let merged = lead.call("merge", ["task": "add-b"])
        #expect(!merged.isError, "\(merged.text)")

        // The base: the merge's code, no records commit, nothing under docs/lead.
        #expect(Git.run(["cat-file", "-e", "main:b.txt"], in: root).ok)
        #expect(!subjects("\(before)..main", root).contains { LeadRecords.isSubject($0) }, "\(subjects("\(before)..main", root))")
        #expect(Git.run(["log", "--format=%H", "main", "--", "docs/lead"], in: root).output.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: root + "/docs/lead"))

        // The records repository: one commit, the usual subject, the decision and the progress line in it.
        let log = subjects("HEAD", records)
        #expect(log.count == 1, "\(log)")
        #expect(log.first.map { LeadRecords.isSubject($0) && $0.contains("decision") } == true, "\(log)")
        #expect(Git.run(["show", "HEAD:decisions.md"], in: records).output.contains("Keep the records outside"))
        #expect(Git.run(["show", "HEAD:progress.md"], in: records).output.contains("A progress line before the merge"))
        // The merge's own line waits on disk there, for the next commit.
        #expect(read(records + "/progress.md").contains("Merged add-b"))
        #expect(!FileManager.default.fileExists(atPath: root + "/.vibeswitcher/decisions.md"))
    }

    // MARK: The project refuses docs/lead once the records are outside

    @Test func aLandingAddingToDocsLeadIsRefusedOnlyWhenTheRecordsAreOutside() throws {
        let root = try repo()
        let records = try folder()
        let from = head("main", root)
        let adds = try candidate(root, "docs/lead/progress.md", "# Progress\n\n- a line\n")
        let addsV2 = try candidate(root, "docs/lead-v2/notes.md", "notes\n")
        let elsewhere = try candidate(root, "docs/other.md", "other\n")
        let check = { (candidate: String, records: String?) in
            Worktrees.landingRefusal(Worktrees.Landing(route: "merge(x)", records: records), candidate: candidate, from: from, base: "main", root: root)
        }
        // In the tree (the default): records only grow, and growing is allowed.
        try workflow(root, "---\nrecords_dir: docs/lead\n---\n")
        #expect(check(adds, "docs/lead") == nil)
        // Outside: anything under docs/lead* is refused, naming it; the rest lands.
        try workflow(root, "---\nrecords_dir: \(records)\n---\n")
        let refused = check(adds, nil)
        #expect(refused?.contains("docs/lead/progress.md") == true, "\(refused ?? "nil")")
        #expect(refused?.contains("main wasn't moved") == true, "\(refused ?? "nil")")
        #expect(check(addsV2, nil)?.contains("docs/lead-v2/notes.md") == true)
        #expect(check(elsewhere, nil) == nil)
        // Taking docs/lead out of the project is the cutover itself: it lands.
        let tracked = try candidate(root, "docs/lead/decisions.md", "# Decisions\n\n")
        Git.run(["merge", "-q", "--ff-only", tracked], in: root)
        let base = head("main", root)
        Git.run(["checkout", "-q", "-b", "cutover"], in: root)
        Git.run(["rm", "-q", "-r", "docs/lead"], in: root)
        Git.run(["commit", "-q", "-m", "records leave the project"], in: root)
        let removal = head("HEAD", root)
        Git.run(["checkout", "-q", "main"], in: root)
        #expect(Worktrees.landingRefusal(Worktrees.Landing(route: "merge(x)", records: nil), candidate: removal, from: base, base: "main", root: root) == nil)
    }

    /// The same through a merge: a worker's branch adding docs/lead/notes.md doesn't land while the records are
    /// outside, and does with them in the tree.
    @Test(arguments: [true, false])
    func aMergeAddingToDocsLead(outside: Bool) throws {
        let root = try repo()
        let records = try folder()
        let runtime = FakeRuntime()
        let lead = try lead(root, runtime)
        if outside { #expect(!lead.call("configure", ["records_dir": records]).isError) }
        let before = head("main", root)
        try audited(lead, runtime, root: root, slug: "add-notes", file: "docs/lead/notes.md")
        let merged = lead.call("merge", ["task": "add-notes"])
        if outside {
            #expect(merged.isError)
            #expect(merged.text.contains("docs/lead/notes.md"), "\(merged.text)")
            #expect(head("main", root) == before)
        } else {
            #expect(!merged.isError, "\(merged.text)")
            #expect(Git.run(["cat-file", "-e", "main:docs/lead/notes.md"], in: root).ok)
        }
    }

    // MARK: records_dir outside, read

    @Test func theWorkflowReadsAFolderOutsideTheProject() {
        let home = "/Users/someone"
        #expect(LeadWorkflow.outsideRecordsFolder("~/.vibeswitcher/records/main", home: home) == "/Users/someone/.vibeswitcher/records/main")
        #expect(LeadWorkflow.outsideRecordsFolder(" /srv//records/ ", home: home) == "/srv/records")
        for bad in ["docs/lead", "", "~", "~/", "/", "/a/../b", "~other/x", "./x"] {
            #expect(LeadWorkflow.outsideRecordsFolder(bad, home: home) == nil, "\(bad)")
        }
        let outside = LeadWorkflow.parse("---\nrecords_dir: /srv/records\n---")
        #expect(outside.recordsDir == nil)
        #expect(outside.recordsOutside == "/srv/records")
        #expect(LeadVault.guardedValue("records_dir", in: outside) == "/srv/records")
        // The default, and a folder in the tree, as ever.
        for text in ["", "---\nrecords_dir: docs/lead\n---", "---\nrecords_dir:\n---"] {
            #expect(LeadWorkflow.parse(text).recordsOutside == nil)
        }
        #expect(LeadWorkflow.parse("").recordsDir == "docs/lead")
    }

    // MARK: Fail closed

    @Test func anUnusualFolderIsRefusedWithWordsAndNothingIsWritten() throws {
        let root = try repo()
        // Inside another project's repository.
        let other = try repo()
        let inOther = other + "/notes/lead"
        #expect(LeadRecords.outsideProblem(inOther, project: root)?.contains("holds other files") == true)
        // Inside this project, given absolute; or around it.
        #expect(LeadRecords.outsideProblem(root + "/notes/lead", project: root)?.contains("inside the project") == true)
        #expect(LeadRecords.outsideProblem((root as NSString).deletingLastPathComponent, project: root)?.contains("is inside it") == true)
        // A symlink out of the home.
        let home = try folder("home")
        let away = try folder("away")
        try FileManager.default.createSymbolicLink(atPath: home + "/records", withDestinationPath: away)
        #expect(LeadRecords.outsideProblem(home + "/records/main", project: root, home: home)?.contains("symlink") == true)
        #expect(LeadRecords.outsideProblem(home + "/own/main", project: root, home: home) == nil)
        // Not writable.
        let locked = try folder("locked")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked) }
        #expect(LeadRecords.outsideProblem(locked + "/records", project: root)?.contains("isn't writable") == true)
        // A file where the folder would be.
        let file = try folder("file") + "/records"
        try "x\n".write(toFile: file, atomically: true, encoding: .utf8)
        #expect(LeadRecords.outsideProblem(file, project: root)?.contains("is a file") == true)
        // A repository of records alone takes another project's folder: section 3's records/main beside records/v2.
        let shared = try folder("records-clone")
        for args in [["init", "-q", "-b", "main"], ["config", "user.email", "t@t"], ["config", "user.name", "T"]] { Git.run(args, in: shared) }
        try FileManager.default.createDirectory(atPath: shared + "/v2", withIntermediateDirectories: true)
        try "# Progress\n\n".write(toFile: shared + "/v2/progress.md", atomically: true, encoding: .utf8)
        Git.run(["add", "v2/progress.md"], in: shared)
        Git.run(["commit", "-q", "-m", "v2"], in: shared)
        #expect(LeadRecords.outsideProblem(shared + "/main", project: root) == nil)

        // Through the tools: refused, and nothing written anywhere.
        let lead = try lead(root, FakeRuntime())
        #expect(lead.call("configure", ["records_dir": inOther]).isError)
        #expect(lead.call("configure", ["records_dir": locked + "/records"]).isError)
        try workflow(root, "---\nrecords_dir: \(inOther)\n---\n")
        let refused = lead.call("record_decision", ["decision": "Somewhere odd", "why": "w"])
        #expect(refused.isError)
        #expect(refused.text.contains("holds other files"), "\(refused.text)")
        #expect(throws: LeadRecords.OutsideRefusal.self) { try BoardStore(root: root).appendProgress("a line") }
        #expect(!FileManager.default.fileExists(atPath: inOther))
        #expect(Git.run(["status", "--porcelain", "--untracked-files=all"], in: other).output.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: root + "/docs/lead"))
        #expect(!FileManager.default.fileExists(atPath: root + "/.vibeswitcher/decisions.md"))
        #expect(lead.records.flush(base: "main") != .unchanged)
        #expect(!FileManager.default.fileExists(atPath: inOther))
    }

    // MARK: The other writers

    /// archive_decisions and redact_record write in the outside folder too, and their commit lands in its repository:
    /// the redaction accepted there by the same landing check, named in the message.
    @Test func archiveAndRedactionWriteAndCommitOutside() throws {
        let root = try repo()
        // The repository carries the lint (as this one does), so its records are held to it.
        try FileManager.default.createDirectory(atPath: root + "/Tests/CoreTests", withIntermediateDirectories: true)
        try "// the lint\n".write(toFile: root + "/Tests/CoreTests/PrivateNamesLintTests.swift", atomically: true, encoding: .utf8)
        Git.run(["add", "Tests"], in: root)
        Git.run(["commit", "-q", "-m", "lint"], in: root)
        let records = try folder()
        let lead = try lead(root, FakeRuntime())
        #expect(!lead.call("configure", ["records_dir": records]).isError)
        let before = head("main", root)
        _ = lead.call("record_decision", ["decision": "Superseded one", "why": "w"])
        _ = lead.call("record_decision", ["decision": "Kept one", "why": "w"])
        try lead.store.appendProgress("Dismissed F2: it was \(LeadRecordTextTests.privateName)'s parser")
        guard case .recorded = lead.records.flush(base: "main") else { Issue.record("not recorded"); return }
        let heading = try #require(read(records + "/decisions.md").components(separatedBy: "\n").first { $0.hasSuffix("Superseded one") })
        let archived = lead.call("archive_decisions", ["entries": [String(heading.dropFirst(3))], "reason": "superseded"])
        #expect(!archived.isError, "\(archived.text)")
        #expect(archived.text.contains(records + "/decisions-archive.md"), "\(archived.text)")
        #expect(read(records + "/decisions-archive.md").contains("Superseded one"))
        let bad = try #require(read(records + "/progress.md").components(separatedBy: "\n").first { $0.contains(LeadRecordTextTests.privateName) })
        let redacted = lead.call("redact_record", ["file": "progress.md", "line": LeadRecordTextTests.privateName,
                                                   "text": bad.replacingOccurrences(of: LeadRecordTextTests.privateName, with: "project-b")])
        #expect(!redacted.isError, "\(redacted.text)")
        #expect(redacted.text.contains("records' own repository"), "\(redacted.text)")
        let progress = Git.run(["show", "HEAD:progress.md"], in: records).output
        #expect(!progress.contains(LeadRecordTextTests.privateName))
        #expect(progress.contains("project-b's parser"))
        #expect(Git.run(["show", "HEAD:decisions-archive.md"], in: records).output.contains("Superseded one"))
        #expect(Git.run(["log", "-1", "--format=%B"], in: records).output.contains("redact_record"))
        #expect(LeadRedaction.pending(lead.store).isEmpty)
        #expect(head("main", root) == before)
    }

    // MARK: The product inventory stays on the base

    @Test func theInventoryCommitsOnTheBaseAloneWithTheRecordsOutside() throws {
        let root = try repo()
        let script = "#!/bin/bash\n# inputs: a.txt\nout=\"$2/docs/process\"\nmkdir -p \"$out\"\n{ echo '# Inventory'; cat \"$2/a.txt\"; } > \"$out/product-inventory.md\"\n"
        try FileManager.default.createDirectory(atPath: root + "/scripts", withIntermediateDirectories: true)
        try script.write(toFile: root + "/" + ProductInventory.script, atomically: true, encoding: .utf8)
        Git.run(["add", ProductInventory.script], in: root)
        Git.run(["commit", "-q", "-m", "the inventory's script"], in: root)
        let records = try folder()
        let lead = try lead(root, FakeRuntime())
        #expect(!lead.call("configure", ["records_dir": records]).isError)
        let before = head("main", root)
        _ = lead.call("record_decision", ["decision": "Inventory stays", "why": "it's product documentation"])
        let outcome = lead.records.flush(base: "main")
        // The base: one commit, the inventory alone, its own subject.
        #expect(Git.run(["rev-list", "--count", "\(before)..main"], in: root).output == "1")
        #expect(Git.run(["diff-tree", "--no-commit-id", "--name-only", "-r", "main"], in: root).output == ProductInventory.output)
        #expect(subjects("-1", root) == [LeadRecords.inventorySubject])
        #expect(Git.run(["show", "main:\(ProductInventory.output)"], in: root).output.contains("one"))
        #expect(outcome == .committed(head("main", root)))
        // The records repository: one commit, the decision in it.
        #expect(subjects("HEAD", records).count == 1)
        #expect(Git.run(["show", "HEAD:decisions.md"], in: records).output.contains("Inventory stays"))
        // Nothing more to do: the next flush commits nothing.
        #expect(lead.records.flush(base: "main") == .unchanged)
    }

    // MARK: The move

    /// records_dir set to the folder before the move: what was written there since stays, with the tree's history and
    /// lines, in the move's commit.
    @Test func theMoveKeepsWhatTheFolderHeldAlready() throws {
        let root = try repo()
        let lead = try lead(root, FakeRuntime())
        _ = lead.call("record_decision", ["decision": "In the tree", "why": "w"])
        guard case .committed = lead.records.flush(base: "main") else { Issue.record("records commit"); return }
        let target = try folder("switched-first")
        #expect(!lead.call("configure", ["records_dir": target]).isError)
        #expect(!lead.call("record_decision", ["decision": "Written outside first", "why": "w"]).isError)
        #expect(!FileManager.default.fileExists(atPath: target + "/.git"))
        let moved = lead.call("move_records", ["to": target])
        #expect(!moved.isError, "\(moved.text)")
        #expect(moved.text.contains("history carried"), "\(moved.text)")
        let decisions = Git.run(["show", "HEAD:decisions.md"], in: target).output
        for line in ["In the tree", "Written outside first"] { #expect(decisions.contains(line), "\(decisions)") }
        #expect(read(target + "/decisions.md").contains("Written outside first"))
        #expect(Git.run(["status", "--porcelain"], in: target).output.isEmpty)
    }


    @Test func theMoveCarriesTheHistoryOnceAndRefusesWhatItMayNot() throws {
        let root = try repo()
        let lead = try lead(root, FakeRuntime())
        // In the tree: two records commits on main, then a line not committed yet.
        _ = lead.call("record_decision", ["decision": "First", "why": "w"])
        guard case .committed = lead.records.flush(base: "main") else { Issue.record("first records commit"); return }
        try lead.store.appendProgress("Second line")
        guard case .committed = lead.records.flush(base: "main") else { Issue.record("second records commit"); return }
        // The other Mac's decision, merged in as merge_remote makes it: a true merge touching docs/lead.
        Git.run(["checkout", "-q", "-b", "other-mac", "main~1"], in: root)
        let theirs = read(root + "/docs/lead/decisions.md") + "## 2026-01-01 00:00 The other Mac's decision\n\nw\n\n"
        try theirs.write(toFile: root + "/docs/lead/decisions.md", atomically: true, encoding: .utf8)
        Git.run(["commit", "-q", "-am", "Lead: 1 decision"], in: root)
        Git.run(["checkout", "-q", "main"], in: root)
        #expect(Git.run(["merge", "-q", "--no-ff", "--no-edit", "other-mac"], in: root).ok)
        try lead.store.appendProgress("Written since")
        let log = { (format: String) in
            Git.run(["log", "--first-parent", "--format=\(format)", "main", "--", "docs/lead"], in: root).output.split(separator: "\n").map(String.init)
        }
        let history = log("%s"), sources = log("%H")
        let main = head("main", root)
        let workflowBefore = read(root + "/.vibeswitcher/workflow.md")
        #expect(history.count == 3)
        // The project's git folder as it is: the move writes nothing there (no ref, cache or object).
        let gitFolder = { () -> [String] in
            let enumerator = FileManager.default.enumerator(atPath: root + "/.git")
            return (enumerator?.allObjects as? [String] ?? []).sorted().map { name in
                let size = (try? FileManager.default.attributesOfItem(atPath: root + "/.git/" + name)[.size] as? Int) ?? -1
                return "\(name) \(size)"
            }
        }
        let projectGit = gitFolder()

        let target = try folder("moved")
        let moved = lead.call("move_records", ["to": target])
        #expect(!moved.isError, "\(moved.text)")
        #expect(moved.text.contains("3 commits of docs/lead's history carried"), "\(moved.text)")
        #expect(gitFolder() == projectGit)
        // Its history, then the lines written since.
        let carried = subjects("HEAD", target)
        #expect(Array(carried.dropFirst()) == history, "\(carried)")
        // Each step's tree is docs/lead's at the commit it stands for; the last, main's, byte for byte.
        let steps = Git.run(["log", "--format=%T", "HEAD~1"], in: target).output.split(separator: "\n").map(String.init)
        #expect(steps == sources.map { Git.run(["rev-parse", "\($0):docs/lead"], in: root).output }, "\(steps)")
        #expect(steps.first == Git.run(["rev-parse", "main:docs/lead"], in: root).output)
        #expect(carried.first.map { LeadRecords.isSubject($0) } == true)
        #expect(Git.run(["log", "-1", "--format=%an <%ae>", "HEAD~1"], in: target).output == Git.run(["log", "-1", "--format=%an <%ae>", "main"], in: root).output)
        for name in ["decisions.md", "progress.md"] {
            #expect(read(target + "/" + name) == read(root + "/docs/lead/" + name), "\(name)")
        }
        #expect(Git.run(["status", "--porcelain"], in: target).output.isEmpty)
        // It needs nothing of the project's objects: no alternates, none borrowed, and git verifies it whole.
        #expect(!FileManager.default.fileExists(atPath: target + "/.git/objects/info/alternates"))
        let fsck = Git.run(["fsck", "--full", "--strict"], in: target)
        #expect(fsck.ok, "\(fsck.error)")
        // The project is as it was.
        #expect(head("main", root) == main)
        #expect(FileManager.default.fileExists(atPath: root + "/docs/lead/progress.md"))
        #expect(read(root + "/.vibeswitcher/workflow.md") == workflowBefore)

        // Again: nothing to do.
        let again = lead.call("move_records", ["to": target])
        #expect(!again.isError && again.text.contains("Nothing to move"), "\(again.text)")
        #expect(subjects("HEAD", target) == carried)
        // An entry written in the tree since goes in once.
        try lead.store.appendProgress("Later still")
        #expect(!lead.call("move_records", ["to": target]).isError)
        #expect(subjects("HEAD", target).count == carried.count + 1)
        #expect(read(target + "/progress.md").components(separatedBy: "Later still").count == 2)
        #expect(read(target + "/progress.md").components(separatedBy: "Written since").count == 2)

        // A subfolder of a repository with no history of its own: a plain copy and a first commit.
        let clone = try folder("clone")
        for args in [["init", "-q", "-b", "main"], ["config", "user.email", "t@t"], ["config", "user.name", "T"]] { Git.run(args, in: clone) }
        let plain = lead.call("move_records", ["to": clone + "/main"])
        #expect(!plain.isError, "\(plain.text)")
        #expect(plain.text.contains("plain copy"), "\(plain.text)")
        #expect(subjects("HEAD", clone).count == 1)
        #expect(Git.run(["show", "HEAD:main/decisions.md"], in: clone).output.contains("First"))
        #expect(Git.run(["show", "HEAD:main/progress.md"], in: clone).output.contains("Later still"))

        // The switch, as the cutover makes it: records_dir to the folder, a decision, a flush. Its own repository takes
        // it; the base doesn't move; nothing is left uncommitted there.
        #expect(!lead.call("configure", ["records_dir": target]).isError)
        #expect(!lead.call("record_decision", ["decision": "After the switch", "why": "w"]).isError)
        let switched = head("main", root)
        let flushed = lead.records.flush(base: "main")
        guard case .recorded = flushed else { Issue.record("\(flushed)"); return }
        #expect(head("main", root) == switched)
        #expect(Git.run(["show", "HEAD:decisions.md"], in: target).output.contains("After the switch"))
        #expect(Git.run(["status", "--porcelain"], in: target).output.isEmpty)
        #expect(!lead.call("configure", ["records_dir": "docs/lead"]).isError)

        // Refused, nothing written: inside the project, in another project's repository.
        let inside = lead.call("move_records", ["to": root + "/elsewhere"])
        #expect(inside.isError && inside.text.contains("inside the project"), "\(inside.text)")
        #expect(!FileManager.default.fileExists(atPath: root + "/elsewhere"))
        let other = try repo()
        let otherProject = lead.call("move_records", ["to": other + "/records"])
        #expect(otherProject.isError && otherProject.text.contains("holds other files"), "\(otherProject.text)")
        #expect(Git.run(["status", "--porcelain", "--untracked-files=all"], in: other).output.isEmpty)
        // docs/lead holding anything but records: the records' repository would refuse its own writers, so nothing moves.
        try "notes\n".write(toFile: root + "/docs/lead/notes.txt", atomically: true, encoding: .utf8)
        Git.run(["add", "docs/lead/notes.txt"], in: root)
        Git.run(["commit", "-q", "-m", "notes"], in: root)
        let fresh = temp.url("fresh").path
        let mixed = lead.call("move_records", ["to": fresh])
        #expect(mixed.isError && mixed.text.contains("notes.txt"), "\(mixed.text)")
        #expect(!FileManager.default.fileExists(atPath: fresh))
    }
}
