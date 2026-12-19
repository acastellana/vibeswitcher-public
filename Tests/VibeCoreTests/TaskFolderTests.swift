import Foundation
import Testing
@testable import VibeCore

/// A finished task's folder doesn't outlive its work (docs/superpowers/specs/2026-11-29-v2-task-folders-design.md): a
/// kept task's folder goes once every commit in it is in a target branch or a verified bundle and every uncommitted
/// file in a tar; restore_task brings it back; status says what the folders hold. Scratch repositories only.
struct TaskFolderTests: LeadTeamFixture {
    let temp = Scratch()
    let vault: LeadVault
    init() { vault = Self.newVault(in: temp) }

    func repo() throws -> String {
        let url = temp.url("folders-lead")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let root = url.resolvingSymlinksInPath().path
        for args in [["init", "-q", "-b", "main"], ["config", "user.email", "t@t"], ["config", "user.name", "T"]] { Git.run(args, in: root) }
        try commit(".gitignore", ".build/\n.env\n", in: root)
        try commit("a.txt", "one\n", in: root)
        return root
    }

    func write(_ text: String, _ name: String, in folder: String) throws {
        let path = folder + "/" + name
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    func commit(_ name: String, _ text: String, in folder: String) throws {
        try write(text, name, in: folder)
        #expect(Git.run(["add", name], in: folder).ok)
        let made = Git.run(["commit", "-q", "-m", "add \(name)"], in: folder)
        #expect(made.ok, "\(made.error)")
    }

    func head(_ ref: String, in folder: String) -> String { Git.run(["rev-parse", "--verify", "--quiet", ref], in: folder).output }
    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
    func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

    /// A lead with one kept task, "one", whose worker started (its worktree is there). Nobody works from its folder,
    /// and the folder's clock is an hour on, so what the test just wrote there isn't a recent change.
    func kept() throws -> (root: String, lead: LeadToolset, runtime: FakeRuntime, worktree: String) {
        let root = try repo()
        let runtime = FakeRuntime()
        let lead = try lead(root, runtime)
        lead.scratchRoot = temp.url("scratch")
        lead.sessionTempRoot = temp.url("session-temp")
        lead.freeSpace = { _ in 100 * DiskSpace.gigabyte }
        lead.workingInside = { _ in [] }
        lead.folderClock = { Date().addingTimeInterval(3600) }
        #expect(!lead.call("add_task", ["title": "One", "goal": "g", "acceptance": ["a"]]).isError)
        let started = lead.call("start_worker", ["task": "one"])
        #expect(!started.isError, "\(started.text)")
        let keptIt = lead.call("update_task", ["task": "one", "status": "kept", "reason": "v2 work: nothing of it merges into main"])
        #expect(!keptIt.isError, "\(keptIt.text)")
        return (root, lead, runtime, Worktrees.path(root: root, slug: "one"))
    }

    /// A clone of the project nested in the worktree, as a v2 task has one, on its own branch with a commit of its own.
    @discardableResult
    func nestedClone(in worktree: String, root: String, commits: Bool = true) throws -> String {
        let made = Git.run(TaskArchive.fileProtocol + ["clone", "-q", root, ".vibeswitcher/v2-clone"], in: worktree)
        #expect(made.ok, "\(made.error)")
        let clone = worktree + "/.vibeswitcher/v2-clone"
        for args in [["config", "user.email", "t@t"], ["config", "user.name", "T"]] { Git.run(args, in: clone) }
        if commits {
            #expect(Git.run(["switch", "-q", "-c", "v2-work"], in: clone).ok)
            try commit("v2.txt", "v2\n", in: clone)
        }
        return clone
    }

    func archives(_ root: String) -> [URL] {
        let folder = TaskArchive.folder(root: root, slug: "one")
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted().map { folder.appendingPathComponent($0) }
    }

    // MARK: Contained

    @Test func aKeptTaskWhoseBranchIsInATargetLosesItsFolderWithNothingArchived() throws {
        let (root, lead, _, worktree) = try kept()
        try commit("b.txt", "two\n", in: worktree)
        let tip = head("refs/heads/agent/one", in: root)
        // Its clone holds nothing of its own: only the base's commit.
        try nestedClone(in: worktree, root: root, commits: false)
        // The work landed in a branch that isn't the base.
        #expect(Git.run(["branch", "joined", "agent/one"], in: root).ok)

        let cleaned = lead.call("cleanup", ["task": "one", "target": "joined"])
        #expect(!cleaned.isError, "\(cleaned.text)")
        #expect(cleaned.text.contains("nothing needed archiving"), "\(cleaned.text)")
        #expect(cleaned.text.contains("joined"))
        #expect(!exists(worktree))
        #expect(archives(root).isEmpty)
        #expect(head("refs/heads/agent/one", in: root).isEmpty)
        #expect(head("refs/heads/joined", in: root) == tip)
        #expect(lead.store.load().task("one")?.status == .kept)
    }

    @Test func aTargetNamedInTheWorkflowCountsAndOneThatIsNoBranchIsRefused() throws {
        let (root, lead, _, worktree) = try kept()
        try commit("b.txt", "two\n", in: worktree)
        // Its own branch holds its commit, and goes with the cleanup: never a target, named or in the workflow.
        let own = lead.call("cleanup", ["task": "one", "target": "agent/one"])
        #expect(own.isError && own.text.contains("is a task's branch"), "\(own.text)")
        #expect(!lead.call("configure", ["archive_targets": "agent/one"]).isError)
        #expect(lead.archiveTargets(lead.workflow, also: nil) == ["main"])
        #expect(exists(worktree) && !head("refs/heads/agent/one", in: root).isEmpty)
        let none = lead.call("cleanup", ["task": "one", "target": "no-such-branch"])
        #expect(none.isError && none.text.contains("no branch no-such-branch"), "\(none.text)")
        #expect(exists(worktree))
        #expect(Git.run(["branch", "joined", "agent/one"], in: root).ok)
        #expect(!lead.call("configure", ["archive_targets": "elsewhere, joined"]).isError)
        let cleaned = lead.call("cleanup", ["task": "one"])
        #expect(cleaned.text.contains("nothing needed archiving"), "\(cleaned.text)")
        #expect(!exists(worktree) && archives(root).isEmpty)
    }

    // MARK: Archived

    /// What a v2 task leaves: a commit on its own branch, a clone with a branch, a stash and a changed file, a report
    /// that was never committed, a deleted file, and build output.
    func fill(_ worktree: String, root: String) throws -> (tip: String, cloneTip: String, stash: String) {
        try commit("b.txt", "two\n", in: worktree)
        try write("the review\n", "REVIEW.md", in: worktree)
        try FileManager.default.removeItem(atPath: worktree + "/a.txt")
        try write(String(repeating: "x", count: 50_000), ".build/debug/output.o", in: worktree)
        let clone = try nestedClone(in: worktree, root: root)
        try write("stashed\n", "v2.txt", in: clone)
        #expect(Git.run(["stash", "-q"], in: clone).ok)
        try write("changed, not committed\n", "v2.txt", in: clone)
        try write("notes\n", "docs/notes with spaces.md", in: clone)
        return (head("refs/heads/agent/one", in: root), head("refs/heads/v2-work", in: clone), head("refs/stash", in: clone))
    }

    @Test func anUnjoinedBranchIsBundledVerifiedAndRestoredAtTheSameCommit() throws {
        let (root, lead, runtime, worktree) = try kept()
        let (tip, cloneTip, stash) = try fill(worktree, root: root)
        let clone = worktree + "/.vibeswitcher/v2-clone"

        let cleaned = lead.call("cleanup", ["task": "one"])
        #expect(!cleaned.isError, "\(cleaned.text)")
        // What it archived, said: the bundle, verified, and the uncommitted files by name.
        #expect(cleaned.text.contains("Archived one"), "\(cleaned.text)")
        #expect(cleaned.text.contains("branches.bundle") && cleaned.text.contains("verified"))
        #expect(cleaned.text.contains("REVIEW.md") && cleaned.text.contains("uncommitted.tar.gz"))
        #expect(cleaned.text.contains("restore_task(one)"))
        #expect(!exists(worktree))
        #expect(head("refs/heads/agent/one", in: root).isEmpty)
        // Its worker's session was ended, as cleanup ends them.
        #expect(!runtime.killed.isEmpty)
        let archive = try #require(archives(root).first)
        #expect(archives(root).count == 1)
        let manifest = try JSONDecoder().decode(TaskArchive.Manifest.self, from: Data(contentsOf: archive.appendingPathComponent("manifest.json")))
        #expect(manifest.snapshot.bundled["refs/r0/heads/agent/one"] == tip)
        #expect(manifest.snapshot.bundled["refs/r1/heads/v2-work"] == cloneTip)
        #expect(manifest.snapshot.bundled["refs/r1/stash"] == stash)
        #expect(Set(manifest.snapshot.files.map(\.path)) == ["REVIEW.md", "a.txt", ".vibeswitcher/v2-clone/v2.txt", ".vibeswitcher/v2-clone/docs/notes with spaces.md"])
        // The scratch it verified with is gone; the archive holds the bundle, the tar and the manifest.
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: archive.path)) == ["branches.bundle", "uncommitted.tar.gz", "manifest.json"])
        let task = try #require(lead.store.load().task("one"))
        #expect(task.status == .kept && task.worktree == nil && task.folderArchive == archive.path)

        // The bundle needs no other repository: it unpacks into an empty one with every ref at its commit.
        let empty = temp.url("empty").path
        #expect(Git.run(["init", "-q", empty], in: root).ok)
        #expect(Git.run(TaskArchive.fileProtocol + ["fetch", "-q", archive.appendingPathComponent("branches.bundle").path, "refs/*:refs/restored/*"], in: empty).ok)
        #expect(head("refs/restored/r0/heads/agent/one", in: empty) == tip)
        #expect(head("refs/restored/r1/heads/v2-work", in: empty) == cloneTip)

        // One command brings it back: the branch at the same commit, the clone on its branch, the files as they were.
        let restored = lead.call("restore_task", ["task": "one"])
        #expect(!restored.isError, "\(restored.text)")
        #expect(restored.text.contains("reads back as archived"), "\(restored.text)")
        #expect(head("refs/heads/agent/one", in: root) == tip)
        #expect(head("HEAD", in: worktree) == tip)
        #expect(Git.run(["symbolic-ref", "--short", "HEAD"], in: worktree).output == "agent/one")
        #expect(head("refs/heads/v2-work", in: clone) == cloneTip)
        #expect(Git.run(["symbolic-ref", "--short", "HEAD"], in: clone).output == "v2-work")
        #expect(head("refs/stash", in: clone) == stash)
        #expect(read(worktree + "/b.txt") == "two\n")
        #expect(read(worktree + "/REVIEW.md") == "the review\n")
        #expect(!exists(worktree + "/a.txt"))
        #expect(read(clone + "/v2.txt") == "changed, not committed\n")
        #expect(read(clone + "/docs/notes with spaces.md") == "notes\n")
        // Build output isn't work: it wasn't saved.
        #expect(!exists(worktree + "/.build"))
        #expect(lead.store.load().task("one")?.worktree == worktree)

        // Over a folder that's there, nothing is restored.
        let twice = lead.call("restore_task", ["task": "one"])
        #expect(twice.isError && twice.text.contains("is there"), "\(twice.text)")
    }

    @Test func uncommittedFilesAloneAreSavedToo() throws {
        let (root, lead, _, worktree) = try kept()
        // Its branch has nothing of its own (it's the base's commit): only the report needs saving.
        try write("the review\n", "REVIEW.md", in: worktree)
        // What git ignores is saved too, outside the build folders.
        try write("KEY=scratch\n", ".env", in: worktree)
        try write("a merge's log\n", ".vibeswitcher/merge-failure/test.log", in: worktree)
        try write("built\n", ".build/out.o", in: worktree)
        let link = worktree + "/latest"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "REVIEW.md")
        let cleaned = lead.call("cleanup", ["task": "one"])
        #expect(!cleaned.isError && cleaned.text.contains("4 uncommitted files"), "\(cleaned.text)")
        #expect(!exists(worktree))
        #expect(!lead.call("restore_task", ["task": "one"]).isError)
        #expect(read(worktree + "/REVIEW.md") == "the review\n")
        #expect(read(worktree + "/.env") == "KEY=scratch\n")
        #expect(read(worktree + "/.vibeswitcher/merge-failure/test.log") == "a merge's log\n")
        #expect(!exists(worktree + "/.build"))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link)) == "REVIEW.md")
        #expect(head("HEAD", in: worktree) == head("refs/heads/main", in: root))
    }

    enum Damage: String, CaseIterable { case bundleCut, bundleMissingARef, tarCut, tarOfOtherBytes }

    @Test(arguments: Damage.allCases) func removalIsRefusedWhenTheArchiveDoesntVerify(_ damage: Damage) throws {
        let (root, lead, _, worktree) = try kept()
        let (tip, cloneTip, _) = try fill(worktree, root: root)
        let clone = worktree + "/.vibeswitcher/v2-clone"
        // Between the writing and the verifying, the archive is damaged.
        lead.archiveWritten = { folder in
            let bundle = folder.appendingPathComponent("branches.bundle"), tar = folder.appendingPathComponent("uncommitted.tar.gz")
            switch damage {
            case .bundleCut:
                guard let data = try? Data(contentsOf: bundle) else { return }
                try? data.prefix(data.count / 2).write(to: bundle)
            case .bundleMissingARef:
                // A good bundle, of the worktree's branch alone.
                _ = Git.run(["bundle", "create", "-q", bundle.path, "agent/one"], in: root)
            case .tarCut:
                guard let data = try? Data(contentsOf: tar) else { return }
                try? data.prefix(20).write(to: tar)
            case .tarOfOtherBytes:
                guard FileManager.default.fileExists(atPath: tar.path) else { return }
                let other = folder.appendingPathComponent("other")
                try? FileManager.default.createDirectory(at: other.appendingPathComponent(".vibeswitcher/v2-clone/docs"), withIntermediateDirectories: true)
                for name in ["REVIEW.md", ".vibeswitcher/v2-clone/v2.txt", ".vibeswitcher/v2-clone/docs/notes with spaces.md"] {
                    try? Data("not these bytes\n".utf8).write(to: other.appendingPathComponent(name))
                }
                _ = Shell.run(executable: TaskArchive.tar, args: ["-czf", tar.path, "-C", other.path, "."], in: folder.path)
            }
        }
        let cleaned = lead.call("cleanup", ["task": "one"])
        #expect(cleaned.isError, "\(cleaned.text)")
        #expect(cleaned.text.contains("archive failed"), "\(cleaned.text)")
        // Nothing went: the folder, its branch, the clone's branch, the uncommitted files.
        #expect(head("refs/heads/agent/one", in: root) == tip)
        #expect(head("HEAD", in: worktree) == tip)
        #expect(head("refs/heads/v2-work", in: clone) == cloneTip)
        #expect(read(worktree + "/REVIEW.md") == "the review\n")
        #expect(read(clone + "/v2.txt") == "changed, not committed\n")
        let task = try #require(lead.store.load().task("one"))
        #expect(task.status == .kept && task.worktree != nil && task.folderArchive == nil)
        // What was written is marked failed, and is no archive to restore from.
        let failed = try #require(archives(root).first)
        #expect(exists(failed.appendingPathComponent("failed.txt").path))
        #expect(TaskArchive.latest(root: root, slug: "one") == nil)

        // Undamaged, the same cleanup goes through.
        lead.archiveWritten = nil
        let again = lead.call("cleanup", ["task": "one"])
        #expect(!again.isError && again.text.contains("Archived one"), "\(again.text)")
        #expect(!exists(worktree))
    }

    // MARK: Never removed

    @Test func aHeldFolderStaysUntilTheHoldIsCleared() throws {
        let (_, lead, _, worktree) = try kept()
        let bare = lead.call("update_task", ["task": "one", "keep_folder": true])
        #expect(bare.isError && bare.text.contains("reason"), "\(bare.text)")
        let held = lead.call("update_task", ["task": "one", "keep_folder": true, "reason": "the user's keyboard records are in it"])
        #expect(!held.isError, "\(held.text)")
        for arguments in [["task": "one"], ["task": "one", "force": true]] as [[String: Any]] {
            let cleaned = lead.call("cleanup", arguments)
            #expect(cleaned.isError && cleaned.text.contains("the user's keyboard records are in it"), "\(cleaned.text)")
        }
        let task = try #require(lead.store.load().task("one"))
        #expect(!lead.keptFolderRemovable(task))
        #expect(exists(worktree))
        // Status marks it, whatever was measured.
        #expect(lead.call("status", [:]).text.contains("Folders held (keep_folder: cleanup and auto_advance leave them): one (the user's keyboard records are in it)."))
        #expect(!lead.call("update_task", ["task": "one", "keep_folder": false]).isError)
        #expect(!lead.call("status", [:]).text.contains("Folders held"))
        #expect(!lead.call("cleanup", ["task": "one"]).isError)
        #expect(!exists(worktree))
    }

    @Test func aFolderSomeoneWorksFromOrJustChangedIsRefusedAndNothingIsEnded() throws {
        let (root, lead, _, worktree) = try kept()
        try commit("b.txt", "two\n", in: worktree)
        let tip = head("refs/heads/agent/one", in: root)
        lead.workingInside = { folder in folder == worktree ? ["pid 4321: zsh"] : [] }
        let worked = lead.call("cleanup", ["task": "one"])
        #expect(worked.isError && worked.text.contains("pid 4321: zsh") && worked.text.contains("works from"), "\(worked.text)")
        #expect(exists(worktree) && archives(root).isEmpty)

        // Someone who comes while it's archived is found at the removal: nothing is ended, nothing removed.
        let looks = Looks()
        lead.workingInside = { _ in looks.next() == 1 ? [] : ["pid 4322: npm run dev"] }
        let came = lead.call("cleanup", ["task": "one"])
        #expect(came.isError && came.text.contains("works from one's folder now") && came.text.contains("pid 4322: npm run dev"), "\(came.text)")
        #expect(exists(worktree) && read(worktree + "/b.txt") == "two\n")
        #expect(head("refs/heads/agent/one", in: root) == tip)
        #expect(archives(root).count == 1)

        // Nobody there, but its files changed a moment ago (the clock is a second past its file's last write).
        lead.workingInside = { _ in [] }
        let wrote = try #require(try FileManager.default.attributesOfItem(atPath: worktree + "/b.txt")[.modificationDate] as? Date)
        lead.folderClock = { wrote.addingTimeInterval(1) }
        let recent = lead.call("cleanup", ["task": "one"])
        #expect(recent.isError && recent.text.contains("was modified 0 min ago"), "\(recent.text)")
        #expect(exists(worktree) && archives(root).count == 1)
        #expect(head("refs/heads/agent/one", in: root) == tip)

        // Quiet for long enough, it goes.
        lead.folderClock = { Date().addingTimeInterval(TaskArchive.quiet + 60) }
        #expect(!lead.call("cleanup", ["task": "one"]).isError)
        #expect(!exists(worktree))
    }

    @Test func aTaskThatIsntKeptStillNeedsForceAndAKeptOneWithoutAFolderKeepsItsBranch() throws {
        let (root, lead, _, worktree) = try kept()
        #expect(!lead.call("add_task", ["title": "Two", "goal": "g", "acceptance": ["a"]]).isError)
        #expect(!lead.call("start_worker", ["task": "two"]).isError)
        let running = lead.call("cleanup", ["task": "two"])
        #expect(running.isError && running.text.contains("isn't merged"), "\(running.text)")
        #expect(exists(Worktrees.path(root: root, slug: "two")))

        try commit("b.txt", "two\n", in: worktree)
        #expect(!lead.call("cleanup", ["task": "one"]).isError)
        // Its branch came back (a restore that stopped halfway, a start): a cleanup with no folder leaves it.
        let archive = try #require(TaskArchive.latest(root: root, slug: "one"))
        #expect(Git.run(TaskArchive.fileProtocol + ["fetch", "-q", archive.folder.appendingPathComponent("branches.bundle").path,
                                                    "refs/r0/heads/agent/one:refs/heads/agent/one"], in: root).ok)
        let again = lead.call("cleanup", ["task": "one", "force": true])
        #expect(again.isError && again.text.contains("no folder to remove"), "\(again.text)")
        #expect(!head("refs/heads/agent/one", in: root).isEmpty)
    }

    // MARK: By itself

    @Test func autoAdvanceRemovesAKeptFolderOnlyWhenNothingNeedsArchiving() throws {
        let (root, lead, runtime, worktree) = try kept()
        try commit("b.txt", "two\n", in: worktree)
        var task: LeadTask { lead.store.load().task("one")! }
        // Its worker is still live there: nothing is looked at further.
        #expect(!lead.keptFolderRemovable(task))
        let worker = try #require(task.worker)
        try runtime.kill(worker)
        // Its commit is in no target: never by itself.
        lead.keptLooks.set("one", nil)
        #expect(!lead.keptFolderRemovable(task))
        let refused = try? lead.advanceKeptFolder("one")
        #expect(refused == nil)
        #expect(exists(worktree) && archives(root).isEmpty)

        // Landed in the base, but with a file that was never committed: still not by itself.
        #expect(Git.run(["merge", "-q", "--ff-only", "agent/one"], in: root).ok)
        try write("the review\n", "REVIEW.md", in: worktree)
        lead.keptLooks.set("one", nil)
        #expect(!lead.keptFolderRemovable(task))
        // A no is remembered for ten minutes: the folder isn't walked at every pass.
        try FileManager.default.removeItem(atPath: worktree + "/REVIEW.md")
        #expect(!lead.keptFolderRemovable(task))

        // An ignored file is the task's too.
        lead.keptLooks.set("one", nil)
        try write("KEY=scratch\n", ".env", in: worktree)
        #expect(!lead.keptFolderRemovable(task))
        try FileManager.default.removeItem(atPath: worktree + "/.env")
        // Clean and contained: it goes, with nothing archived.
        lead.keptLooks.set("one", nil)
        #expect(lead.keptFolderRemovable(task))
        let removed = try lead.advanceKeptFolder("one")
        #expect(removed.text.contains("nothing needed archiving"), "\(removed.text)")
        #expect(!exists(worktree) && archives(root).isEmpty)
        #expect(task.status == .kept)
    }

    // MARK: Status

    @Test func statusLinesSayWhatTheFoldersHoldAndWarnOverTheLimit() {
        let gb = DiskSpace.gigabyte
        let folders = [HeldFolder(task: "a", bytes: 12 * gb, finished: true, kept: true),
                       HeldFolder(task: "b", bytes: 3 * gb, finished: true),
                       HeldFolder(task: "c", bytes: 2 * gb, finished: true, kept: true, held: "the user's runbook clone"),
                       HeldFolder(task: "d", bytes: 1 * gb, finished: true),
                       HeldFolder(task: "running", bytes: 30 * gb, finished: false)]
        let lines = HeldFolder.lines(folders, others: 4 * gb, limitGB: 5)
        #expect(lines.count == 2)
        #expect(lines.first == "Task folders: 52.0 GB in 5; finished tasks hold 18.0 GB in 4 "
                + "(largest: a 12.0 GB (kept: cleanup archives it first), b 3.0 GB, c 2.0 GB (held: the user's runbook clone)).", "\(lines)")
        #expect(lines.last?.hasPrefix("Finished tasks' folders hold 18.0 GB, over finished_folders_gb (5 GB in workflow.md): cleanup them.") == true, "\(lines)")
        // Under the limit: the line, no warning. Nothing on disk: nothing said.
        #expect(HeldFolder.lines(folders, others: 0, limitGB: 20).count == 1)
        #expect(HeldFolder.lines([HeldFolder(task: "running", bytes: gb, finished: false)], others: 0, limitGB: 5)
                == ["Task folders: 1.0 GB in 1; none is a finished task's."])
        #expect(HeldFolder.lines([], others: 0, limitGB: 5).isEmpty)
    }

    @Test func statusShowsTheMeasuredFoldersWithoutWaitingOnTheMeasuring() throws {
        let (root, lead, runtime, worktree) = try kept()
        #expect(!lead.call("add_task", ["title": "Two", "goal": "g", "acceptance": ["a"]]).isError)
        #expect(!lead.call("start_worker", ["task": "two"]).isError)
        lead.folderSize = { path in path.hasSuffix("/one") ? 7 * DiskSpace.gigabyte : 2 * DiskSpace.gigabyte }
        let measured = DispatchSemaphore(value: 0)
        lead.folderSizes.measuredNow = { measured.signal() }
        // The first status starts the measuring and says nothing of it yet.
        #expect(!lead.call("status", [:]).text.contains("Task folders:"))
        // Its measuring ends on its own: the wait is for that, bounded by looking, not by the clock (macOS CI on
        // 2026-11-29: a 60 s deadline on a runner where this test took 1160 s).
        var patience = Patience()
        let ended = patience.wait(for: measured)
        #expect(ended)
        // Its worker still runs in it: a kept task's folder isn't a finished one's yet.
        #expect(lead.call("status", [:]).text.contains("Task folders: 9.0 GB in 2; none is a finished task's."))
        try runtime.kill(try #require(lead.store.load().task("one")?.worker))
        let status = lead.call("status", [:]).text
        #expect(status.contains("Task folders: 9.0 GB in 2; finished tasks hold 7.0 GB in 1 (largest: one 7.0 GB (kept: cleanup archives it first))."), "\(status)")
        #expect(status.contains("Finished tasks' folders hold 7.0 GB, over finished_folders_gb (5 GB in workflow.md)"))
        // The limit is the workflow's.
        #expect(!lead.call("configure", ["finished_folders_gb": 8]).isError)
        #expect(!lead.call("status", [:]).text.contains("over finished_folders_gb"))
        // A cleanup changes what's held: measured again, the folder is gone from the line.
        #expect(!lead.call("cleanup", ["task": "one"]).isError)
        #expect(!exists(worktree))
        _ = lead.call("status", [:])
        let measuredAgain = patience.wait(for: measured)
        #expect(measuredAgain)
        #expect(lead.call("status", [:]).text.contains("Task folders: 2.0 GB in 1; none is a finished task's."))
        _ = root
    }

    // MARK: The node's disk and the shared build slots

    /// A clone in `worktree` that claims a slot under `slots`, as `scripts/v2-clone.sh` leaves it: the clone's
    /// `.git/v2-slot` names the slot and the slot's `.owner` names the clone.
    @discardableResult
    func claimedSlot(in worktree: String, slots: URL, k: Int) throws -> (clone: String, slot: String) {
        let clone = worktree + "/.vibeswitcher/v2"
        try FileManager.default.createDirectory(atPath: clone + "/.git", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: slots, withIntermediateDirectories: true)
        let slot = slots.resolvingSymlinksInPath().path + "/slot-\(k)"
        try FileManager.default.createDirectory(atPath: slot, withIntermediateDirectories: true)
        try (slot + "\n").write(toFile: clone + "/.git/v2-slot", atomically: true, encoding: .utf8)
        try (clone + "\n").write(toFile: slot + ".owner", atomically: true, encoding: .utf8)
        return (clone, slot)
    }

    /// The user's node, 2026-12-05 (relayed by the lead): six workers each built v2 in a clone of their own, about
    /// 5 GB each, while the shared build slots sat claimed by finished tasks; the Mac ran out of disk four times in an
    /// afternoon, because start_worker only looked at the disk as it was (over disk_floor_gb), not at what the new
    /// worker would take. Now it refuses a start that would take the disk under its floor by what a worker here takes
    /// (the biggest folder of a task at work), naming the finished tasks' folders to free; and a finished task's slot
    /// is given back, so the next worker builds in it.
    @Test func startWorkerRefusesAStartThatWouldTakeTheDiskUnderItsFloorAndFreesFinishedSlots() async throws {
        let (root, lead, runtime, worktree) = try kept()
        let slots = temp.url("v2-slots")
        let one = try claimedSlot(in: worktree, slots: slots, k: 1)
        #expect(BuildSlots.claims(worktree: worktree).count == 1)
        #expect(!lead.call("add_task", ["title": "Two", "goal": "g", "acceptance": ["a"]]).isError)
        #expect(!lead.call("start_worker", ["task": "two"]).isError)
        #expect(!lead.call("add_task", ["title": "Three", "goal": "g", "acceptance": ["a"]]).isError)
        lead.folderSize = { path in path.hasSuffix("/one") ? 6 * DiskSpace.gigabyte : path.hasSuffix("/two") ? 5 * DiskSpace.gigabyte : 0 }
        let measured = DispatchSemaphore(value: 0)
        lead.folderSizes.measuredNow = { measured.signal() }
        _ = lead.call("status", [:])
        // The wait for the measuring, off the pool (PoolBlockingLintTests).
        let ended = await offPool { var patience = Patience(); return patience.wait(for: measured) }
        #expect(ended)
        try runtime.kill(try #require(lead.store.load().task("one")?.worker))
        // 7 GB free is over the floor (3), but a worker here takes up to 5 GB (two's folder): 2 GB would be left.
        lead.freeSpace = { _ in 7 * DiskSpace.gigabyte }
        let refused = lead.call("start_worker", ["task": "three"])
        #expect(refused.isError)
        #expect(refused.text.contains("Not started: 7.0 GB free on the volume holding the worktrees, and a worker here takes up to 5.0 GB (two's folder now)"), "\(refused.text)")
        #expect(refused.text.contains("under disk_floor_gb (3 GB"), "\(refused.text)")
        #expect(refused.text.contains("Free first: one 6.0 GB"), "\(refused.text)")
        #expect(BoardStore(root: root).load().task("three")?.status == .planned)
        // The slot the kept task's clone claimed went back anyway: it isn't at work.
        #expect(!FileManager.default.fileExists(atPath: one.slot + ".owner"))
        #expect(!FileManager.default.fileExists(atPath: one.clone + "/.git/v2-slot"))
        #expect(BuildSlots.claims(worktree: worktree).isEmpty)
        // With the room, it starts.
        lead.freeSpace = { _ in 20 * DiskSpace.gigabyte }
        #expect(!lead.call("start_worker", ["task": "three"]).isError)
        // A worker restarted in its task's own worktree takes no more: not refused for what a worker takes.
        lead.freeSpace = { _ in 7 * DiskSpace.gigabyte }
        try runtime.kill(try #require(lead.store.load().task("two")?.worker))
        let restarted = lead.call("start_worker", ["task": "two"])
        #expect(!restarted.text.contains("a worker here takes up to"), "\(restarted.text)")
        // A team member's clone (`<slug>--<name>`) gives its slot back too once its task isn't at work.
        let member = Worktrees.path(root: root, slug: "one") + LeadTeam.joiner + "ui"
        let memberClaim = try claimedSlot(in: member, slots: slots, k: 3)
        lead.releaseIdleSlots()
        #expect(!FileManager.default.fileExists(atPath: memberClaim.slot + ".owner"))
    }

    /// A worker's slot goes back as it reports done (its `--run` takes a free one again if it builds once more), and a
    /// project with the slots' script tells its workers to build through them, never in a clone of their own.
    @Test func aWorkersSlotGoesBackAtItsDoneAndTheBriefSaysToBuildInTheSlots() throws {
        let (root, lead, runtime, _) = try kept()
        _ = runtime
        let worktree = Worktrees.path(root: root, slug: "one")
        let claim = try claimedSlot(in: worktree, slots: temp.url("v2-slots"), k: 2)
        #expect(BuildSlots.release(worktree: worktree) == [BuildSlots.Claim(clone: claim.clone, slot: claim.slot)])
        #expect(BuildSlots.claims(worktree: worktree).isEmpty)
        // Without the script nothing is said; with it, the brief says how.
        let task = try #require(lead.store.load().task("one"))
        #expect(BuildSlots.workerText(root: root) == nil)
        #expect(!LeadPrompts.worker(task: task, root: root, workflow: LeadWorkflow()).contains("v2-clone.sh"))
        try FileManager.default.createDirectory(atPath: root + "/scripts", withIntermediateDirectories: true)
        try installScript("#!/bin/bash\n", atPath: root + "/" + BuildSlots.script)
        let brief = LeadPrompts.worker(task: task, root: root, workflow: LeadWorkflow())
        #expect(brief.contains("`bash scripts/v2-clone.sh --run NAME -- <command>` runs every build and test of it in a warm slot"))
        #expect(brief.contains("Never `git clone` and build inside your worktree"))
    }
}

/// How many times something was looked at.
final class Looks: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }
}
