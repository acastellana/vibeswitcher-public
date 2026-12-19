import Foundation
import Testing
@testable import VibeCore

/// Round 2 of the task folders' review (I1–I8): what the feature doesn't fully understand it refuses, the folder is
/// moved aside and read again there before it's deleted, and a restore never goes through a link. Scratch
/// repositories only.
extension TaskFolderTests {
    /// What waits in the project's holding place (a folder moved aside, a note beside one).
    func held(_ root: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: (root + "/.vibeswitcher/task-holding"))) ?? []).sorted() }

    @discardableResult
    func git(_ args: [String], in folder: String) -> String {
        let ran = Git.run(args, in: folder)
        #expect(ran.ok, "git \(args.joined(separator: " ")): \(ran.error)")
        return ran.output
    }

    enum Unarchivable: String, CaseIterable {
        case cloneWorktree, bisectRef, skipWorktree, assumeUnchanged, stagedAndModified, stagedThenDeleted, lfs, secondStash, gitFile,
             repositoryInABuildFolder, linkBecameAClone, cloneMidMerge, refNamedHead
    }

    /// Each of these holds work that neither a target nor the archive would have: refused, naming it, nothing gone.
    @Test(arguments: Unarchivable.allCases) func whatItDoesntFullyUnderstandIsRefusedAndNothingGoes(_ what: Unarchivable) throws {
        let (root, lead, _, worktree) = try kept()
        try commit("b.txt", "two\n", in: worktree)
        if what == .linkBecameAClone {
            let outside = temp.url("outside").path
            try FileManager.default.createDirectory(atPath: outside, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: worktree + "/vendor", withDestinationPath: outside)
            git(["add", "vendor"], in: worktree)
            git(["commit", "-q", "-m", "a link"], in: worktree)
        }
        let clone = try nestedClone(in: worktree, root: root)
        let tip = head("refs/heads/agent/one", in: root), cloneTip = head("refs/heads/v2-work", in: clone)
        let says: [String]
        switch what {
        case .cloneWorktree:
            git(["worktree", "add", "-q", "--detach", temp.url("elsewhere").path], in: clone)
            says = ["worktrees of its own"]
        case .bisectRef:
            git(["update-ref", "refs/bisect/bad", "HEAD"], in: worktree)
            says = ["refs/bisect/bad"]
        case .skipWorktree:
            git(["update-index", "--skip-worktree", "v2.txt"], in: clone)
            try write("a local setting\n", "v2.txt", in: clone)
            says = ["v2.txt", "skip-worktree"]
        case .assumeUnchanged:
            git(["update-index", "--assume-unchanged", "b.txt"], in: worktree)
            try write("a local setting\n", "b.txt", in: worktree)
            says = ["b.txt", "assume-unchanged"]
        case .stagedAndModified:
            try write("staged\n", "v2.txt", in: clone)
            git(["add", "v2.txt"], in: clone)
            try write("and edited since\n", "v2.txt", in: clone)
            says = ["v2.txt", "staged"]
        case .stagedThenDeleted:
            try write("staged\n", "new.txt", in: clone)
            git(["add", "new.txt"], in: clone)
            try FileManager.default.removeItem(atPath: clone + "/new.txt")
            says = ["new.txt", "staged"]
        case .lfs:
            try write("a large asset\n", ".git/lfs/objects/ab/cd/abcd", in: clone)
            says = ["LFS"]
        case .secondStash:
            for text in ["first\n", "second\n"] {
                try write(text, "v2.txt", in: clone)
                git(["stash", "-q"], in: clone)
            }
            says = ["2 stash entries"]
        case .gitFile:
            try write("gitdir: /nowhere/.git/worktrees/x\n", "sub/.git", in: worktree)
            says = ["sub", "worktree or submodule"]
        case .repositoryInABuildFolder:
            let dep = worktree + "/node_modules/dep"
            try FileManager.default.createDirectory(atPath: dep, withIntermediateDirectories: true)
            for args in [["init", "-q", "-b", "main"], ["config", "user.email", "t@t"], ["config", "user.name", "T"]] { git(args, in: dep) }
            try commit("dep.txt", "dep\n", in: dep)
            says = ["node_modules/dep", "untracked repository"]
        case .linkBecameAClone:
            try FileManager.default.removeItem(atPath: worktree + "/vendor")
            git(TaskArchive.fileProtocol + ["clone", "-q", root, "vendor"], in: worktree)
            says = ["vendor", "is a repository now"]
        case .cloneMidMerge:
            git(["switch", "-q", "-c", "side"], in: clone)
            try commit("side.txt", "side\n", in: clone)
            git(["switch", "-q", "v2-work"], in: clone)
            try commit("other.txt", "other\n", in: clone)
            git(["merge", "-q", "--no-commit", "--no-ff", "side"], in: clone)
            says = ["merge"]
        case .refNamedHead:
            git(["update-ref", "refs/head", "HEAD"], in: clone)
            says = ["refs/head"]
        }
        let cloneNow = head("refs/heads/v2-work", in: clone)
        let cleaned = lead.call("cleanup", ["task": "one"])
        #expect(cleaned.isError, "\(cleaned.text)")
        for said in says { #expect(cleaned.text.contains(said), "\(cleaned.text)") }
        #expect(exists(worktree) && exists(clone + "/v2.txt"))
        #expect(head("refs/heads/agent/one", in: root) == head("HEAD", in: worktree))
        #expect(head("refs/heads/v2-work", in: clone) == cloneNow)
        #expect(TaskArchive.latest(root: root, slug: "one") == nil)
        #expect(held(root).isEmpty)
        #expect(lead.store.load().task("one")?.worktree != nil)
        // Nor by itself.
        lead.keptLooks.set("one", nil)
        #expect(!lead.keptFolderRemovable(try #require(lead.store.load().task("one"))))
        _ = (tip, cloneTip)
    }

    // MARK: Every ref (I1)

    @Test func aClonesNotesAndOtherRefsAreBundledAndComeBack() throws {
        let (root, lead, _, worktree) = try kept()
        let clone = try nestedClone(in: worktree, root: root, commits: false)
        // A note on a commit the base holds, and a commit only a ref of a tool's own keeps.
        git(["notes", "add", "-m", "decision: keep the old parser", "HEAD"], in: clone)
        git(["switch", "-q", "-c", "gone"], in: clone)
        try commit("kept.txt", "kept\n", in: clone)
        let keptCommit = head("HEAD", in: clone)
        git(["update-ref", "refs/keep/one", keptCommit], in: clone)
        git(["switch", "-q", "main"], in: clone)
        git(["branch", "-q", "-D", "gone"], in: clone)
        let notes = head("refs/notes/commits", in: clone)

        let cleaned = lead.call("cleanup", ["task": "one"])
        #expect(!cleaned.isError && cleaned.text.contains("Archived one"), "\(cleaned.text)")
        #expect(!exists(worktree))
        let archive = try #require(TaskArchive.latest(root: root, slug: "one"))
        #expect(archive.manifest.snapshot.bundled["refs/r1/notes/commits"] == notes)
        #expect(archive.manifest.snapshot.bundled["refs/r1/keep/one"] == keptCommit)
        #expect(archive.manifest.snapshot.bundled["refs/r1/remotes/origin/main"] == head("refs/heads/main", in: root))

        let restored = lead.call("restore_task", ["task": "one"])
        #expect(!restored.isError && restored.text.contains("reads back as archived"), "\(restored.text)")
        #expect(git(["notes", "show", "HEAD"], in: clone) == "decision: keep the old parser")
        #expect(head("refs/keep/one", in: clone) == keptCommit)
        #expect(read(clone + "/a.txt") == "one\n")
    }

    // MARK: Depth, a detached HEAD, a stash (the design's cases no test covered)

    @Test func aCloneInACloneADetachedHeadAndAStashComeBack() throws {
        let (root, lead, _, worktree) = try kept()
        // The worktree's HEAD is detached, on a commit no branch has.
        git(["checkout", "-q", "--detach"], in: worktree)
        try commit("detached.txt", "detached\n", in: worktree)
        let detached = head("HEAD", in: worktree)
        let clone = try nestedClone(in: worktree, root: root)
        git(TaskArchive.fileProtocol + ["clone", "-q", root, ".vibeswitcher/inner"], in: clone)
        let inner = clone + "/.vibeswitcher/inner"
        for args in [["config", "user.email", "t@t"], ["config", "user.name", "T"], ["switch", "-q", "-c", "deep"]] { git(args, in: inner) }
        try commit("deep.txt", "deep\n", in: inner)
        let deep = head("refs/heads/deep", in: inner)
        try write("stashed in the inner clone\n", "deep.txt", in: inner)
        git(["stash", "-q"], in: inner)
        let stash = head("refs/stash", in: inner)

        let cleaned = lead.call("cleanup", ["task": "one"])
        #expect(!cleaned.isError && cleaned.text.contains("Archived one"), "\(cleaned.text)")
        #expect(!exists(worktree))
        let archive = try #require(TaskArchive.latest(root: root, slug: "one"))
        #expect(archive.manifest.snapshot.repositories.map(\.path) == ["", ".vibeswitcher/v2-clone", ".vibeswitcher/v2-clone/.vibeswitcher/inner"])

        let restored = lead.call("restore_task", ["task": "one"])
        #expect(!restored.isError && restored.text.contains("reads back as archived"), "\(restored.text)")
        #expect(head("HEAD", in: worktree) == detached)
        #expect(!Git.run(["symbolic-ref", "--quiet", "HEAD"], in: worktree).ok)
        #expect(read(worktree + "/detached.txt") == "detached\n")
        #expect(head("refs/heads/deep", in: inner) == deep)
        #expect(git(["symbolic-ref", "--short", "HEAD"], in: inner) == "deep")
        #expect(read(inner + "/deep.txt") == "deep\n")
        // The stash is one `git stash` shows, not only a ref.
        #expect(head("refs/stash", in: inner) == stash)
        let list = git(["stash", "list", "--format=%H"], in: inner)
        #expect(list == stash, "\(list)")
    }

    // MARK: Between the last look and the removal (I4)

    @Test func aChangeAfterTheLastLookPutsTheFolderBackAndAMovedBranchStays() throws {
        let (root, lead, _, worktree) = try kept()
        _ = try fill(worktree, root: root)
        let clone = worktree + "/.vibeswitcher/v2-clone"
        // A file saved in the clone once the archive was written and the folder read again.
        lead.folderSettled = { try? "saved late\n".write(toFile: clone + "/late.txt", atomically: true, encoding: .utf8) }
        let late = lead.call("cleanup", ["task": "one"])
        #expect(late.isError && late.text.contains("changed"), "\(late.text)")
        #expect(read(clone + "/late.txt") == "saved late\n")
        #expect(read(worktree + "/REVIEW.md") == "the review\n")
        #expect(held(root).isEmpty)
        // It is the worktree it was: git runs in it, and the repository lists it at its place.
        #expect(Git.run(["status", "--porcelain"], in: worktree).ok)
        #expect(git(["worktree", "list", "--porcelain"], in: root).contains("/.vibeswitcher/worktrees/one\nHEAD \(head("HEAD", in: worktree))\n"))
        #expect(lead.store.load().task("one")?.worktree != nil)

        // A commit landing on its branch in that window.
        var landed = ""
        lead.folderSettled = {
            try? self.commit("c.txt", "three\n", in: worktree)
            landed = self.head("refs/heads/agent/one", in: root)
        }
        let committed = lead.call("cleanup", ["task": "one"])
        #expect(committed.isError && committed.text.contains("changed"), "\(committed.text)")
        #expect(!landed.isEmpty && head("refs/heads/agent/one", in: root) == landed)
        #expect(read(worktree + "/c.txt") == "three\n" && held(root).isEmpty)

        // Its branch moved once the folder was read aside: the folder goes (it's all in the archive), and the branch
        // stays where it was put, never deleted blind.
        let base = head("refs/heads/main", in: root)
        lead.folderSettled = nil
        lead.folderAside = { _ in _ = Git.run(["update-ref", "refs/heads/agent/one", base], in: root) }
        let moved = lead.call("cleanup", ["task": "one"])
        #expect(!moved.isError && moved.text.contains("Archived one"), "\(moved.text)")
        #expect(moved.text.contains("agent/one") && moved.text.contains("stays"), "\(moved.text)")
        #expect(!exists(worktree) && held(root).isEmpty)
        #expect(head("refs/heads/agent/one", in: root) == base)
        let archive = try #require(TaskArchive.latest(root: root, slug: "one"))
        #expect(archive.manifest.snapshot.bundled["refs/r0/heads/agent/one"] == landed)
    }

    @Test func aFolderThatCantGoBackStaysWholeInTheHoldingPlace() throws {
        let (root, lead, _, worktree) = try kept()
        let (tip, cloneTip, _) = try fill(worktree, root: root)
        // Someone is found in it once it's aside, and its place was taken meanwhile.
        lead.workingInside = { folder in
            guard folder.contains("/task-holding/") else { return [] }
            try? FileManager.default.createDirectory(atPath: worktree + "/taken", withIntermediateDirectories: true)
            return ["pid 77: vim notes.md"]
        }
        let cleaned = lead.call("cleanup", ["task": "one"])
        #expect(cleaned.isError && cleaned.text.contains("pid 77: vim notes.md"), "\(cleaned.text)")
        let names = held(root)
        let aside = try #require(names.first { !$0.hasSuffix(".txt") }.map { (root + "/.vibeswitcher/task-holding") + "/" + $0 })
        #expect(cleaned.text.contains(aside), "\(cleaned.text)")
        // Whole, where the note beside it says.
        #expect(read(aside + ".failed.txt")?.contains(aside) == true, "\(names)")
        #expect(read(aside + "/REVIEW.md") == "the review\n")
        #expect(read(aside + "/.vibeswitcher/v2-clone/v2.txt") == "changed, not committed\n")
        #expect(head("refs/heads/v2-work", in: aside + "/.vibeswitcher/v2-clone") == cloneTip)
        #expect(head("refs/heads/agent/one", in: root) == tip)
        #expect(lead.store.load().task("one")?.status == .kept)
    }

    /// The board can't be written once the folder was moved (a full disk): it is put back, not left aside unsaid.
    @Test func aBoardThatCantBeWrittenAfterTheMovePutsTheFolderBack() throws {
        let (root, lead, _, worktree) = try kept()
        try commit("b.txt", "two\n", in: worktree)
        git(["merge", "-q", "--ff-only", "agent/one"], in: root)
        let tip = head("refs/heads/agent/one", in: root)
        // From the look taken under the board's lock, just before the move, nothing can be written beside the board.
        let looks = Looks()
        lead.workingInside = { _ in
            if looks.next() == 2 { chmod(root + "/.vibeswitcher", 0o500) }
            return []
        }
        let cleaned = lead.call("cleanup", ["task": "one"])
        chmod(root + "/.vibeswitcher", 0o700)
        #expect(looks.next() > 2)
        #expect(cleaned.isError && cleaned.text.contains("back at its place"), "\(cleaned.text)")
        #expect(exists(worktree) && read(worktree + "/b.txt") == "two\n" && held(root).isEmpty)
        #expect(head("refs/heads/agent/one", in: root) == tip)
        #expect(Git.run(["status", "--porcelain"], in: worktree).ok)
        // And it goes as before once the board can be written.
        lead.workingInside = { _ in [] }
        let again = lead.call("cleanup", ["task": "one"])
        #expect(!again.isError && again.text.contains("nothing needed archiving"), "\(again.text)")
        #expect(!exists(worktree) && held(root).isEmpty)
    }

    // MARK: A hold set meanwhile (I7)

    @Test func aHoldSetWhileItIsArchivedWinsAndOneSetTooLateSaysSo() throws {
        let (root, lead, _, worktree) = try kept()
        _ = try fill(worktree, root: root)
        var held: MCPToolResult?
        lead.folderSettled = { held = lead.call("update_task", ["task": "one", "keep_folder": true, "reason": "the user runs the app from it"]) }
        let cleaned = lead.call("cleanup", ["task": "one"])
        #expect(held?.isError == false && held?.text.contains("is held") == true, "\(held?.text ?? "")")
        #expect(cleaned.isError && cleaned.text.contains("the user runs the app from it"), "\(cleaned.text)")
        #expect(exists(worktree) && read(worktree + "/REVIEW.md") == "the review\n")
        #expect(!head("refs/heads/agent/one", in: root).isEmpty && self.held(root).isEmpty)

        // Once the folder is aside, a hold is refused: its reply never says a folder stays that is going.
        #expect(!lead.call("update_task", ["task": "one", "keep_folder": false]).isError)
        lead.folderSettled = nil
        var tooLate: MCPToolResult?
        lead.folderAside = { _ in tooLate = lead.call("update_task", ["task": "one", "keep_folder": true, "reason": "too late"]) }
        let again = lead.call("cleanup", ["task": "one"])
        #expect(!again.isError, "\(again.text)")
        #expect(tooLate?.isError == true && tooLate?.text.contains("no folder") == true, "\(tooLate?.text ?? "")")
        #expect(!exists(worktree) && lead.store.load().task("one")?.keepFolder == nil)
    }

    // MARK: A program run from the folder (I6)

    @Test func aProgramRunFromTheFolderCountsAsWorkingThere() throws {
        let folder = temp.url("run-from").resolvingSymlinksInPath().path, elsewhere = temp.url("elsewhere-cwd").resolvingSymlinksInPath().path
        for path in [folder + "/.build/debug", elsewhere] { try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) }
        let program = folder + "/.build/debug/napper"
        try FileManager.default.copyItem(atPath: "/bin/sleep", toPath: program)
        try signedAsItsOwn(program)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = ["300"]
        process.currentDirectoryURL = URL(fileURLWithPath: elsewhere)
        process.environment = ["PATH": "/usr/bin:/bin"]
        try process.run()
        defer { process.terminate() }
        let found = LeadToolset.working(inside: folder)
        #expect(found.contains { $0.hasPrefix("pid \(process.processIdentifier):") && $0.contains("its program is in the folder") }, "\(found)")
        // By its working folder too, once each.
        #expect(LeadToolset.working(inside: elsewhere).filter { $0.hasPrefix("pid \(process.processIdentifier):") }.count == 1)
        #expect(!LeadToolset.working(inside: temp.url("nobody-here").path).contains { $0.hasPrefix("pid \(process.processIdentifier):") })
    }

    // MARK: A real pass (auto_advance)

    @Test func aPassRemovesAKeptFolderOnlyWhenItsWorkIsAllInATarget() throws {
        let (root, lead, runtime, worktree) = try kept()
        lead.power = { nil }
        let advance = LeadAdvance(lead: lead, run: { $0(); return true })
        // Each pass looks afresh (a no is otherwise remembered for ten minutes).
        func pass() {
            lead.keptLooks.set("one", nil)
            advance.pass()
        }
        func stays(_ why: Comment) {
            #expect(exists(worktree) && !head("refs/heads/agent/one", in: root).isEmpty, why)
            #expect(archives(root).isEmpty && held(root).isEmpty, why)
        }
        try commit("b.txt", "two\n", in: worktree)
        git(["merge", "-q", "--ff-only", "agent/one"], in: root)
        // All in the base, but its worker's session is live.
        pass()
        stays("a live session")
        try runtime.kill(try #require(lead.store.load().task("one")?.worker))
        // A file never committed.
        try write("the review\n", "REVIEW.md", in: worktree)
        pass()
        stays("an uncommitted file")
        try FileManager.default.removeItem(atPath: worktree + "/REVIEW.md")
        // A commit no target holds.
        try commit("c.txt", "three\n", in: worktree)
        pass()
        stays("a commit no target holds")
        git(["merge", "-q", "--ff-only", "agent/one"], in: root)
        // A clone whose branches the base holds, with a note of its own.
        let clone = try nestedClone(in: worktree, root: root, commits: false)
        git(["notes", "add", "-m", "decision", "HEAD"], in: clone)
        pass()
        stays("a clone's note")
        git(["update-ref", "-d", "refs/notes/commits"], in: clone)
        // A program run from it.
        lead.workingInside = { _ in ["pid 4400: App (its program is in the folder)"] }
        pass()
        stays("a program run from it")
        lead.workingInside = { _ in [] }
        // Held.
        #expect(!lead.call("update_task", ["task": "one", "keep_folder": true, "reason": "the user's"]).isError)
        pass()
        stays("held")
        #expect(!lead.call("update_task", ["task": "one", "keep_folder": false]).isError)
        // Clean, quiet, all in the base: it goes, with nothing archived.
        let tip = head("refs/heads/agent/one", in: root)
        pass()
        #expect(!exists(worktree) && head("refs/heads/agent/one", in: root).isEmpty)
        #expect(archives(root).isEmpty && held(root).isEmpty)
        #expect(head("refs/heads/main", in: root) == tip)
        let task = try #require(lead.store.load().task("one"))
        #expect(task.status == .kept && task.worktree == nil)
    }

    // MARK: Restore and links (I8)

    @Test func restoreNeverRunsGitThroughALink() throws {
        let (root, lead, _, worktree) = try kept()
        // A repository outside the task, with work of its own, and a tracked link to it.
        let outside = temp.url("outside-repo").resolvingSymlinksInPath().path
        try FileManager.default.createDirectory(atPath: outside, withIntermediateDirectories: true)
        for args in [["init", "-q", "-b", "main"], ["config", "user.email", "t@t"], ["config", "user.name", "T"]] { git(args, in: outside) }
        try commit("precious.txt", "committed\n", in: outside)
        try write("not committed\n", "precious.txt", in: outside)
        let outsideHead = head("HEAD", in: outside)
        try FileManager.default.createSymbolicLink(atPath: worktree + "/vendor", withDestinationPath: outside)
        git(["add", "vendor"], in: worktree)
        git(["commit", "-q", "-m", "a link"], in: worktree)
        let clone = try nestedClone(in: worktree, root: root)
        try write("notes\n", "notes.md", in: clone)
        #expect(!lead.call("cleanup", ["task": "one"]).isError)
        #expect(!exists(worktree))

        // Its manifest says the clone was where the link is.
        let archive = try #require(TaskArchive.latest(root: root, slug: "one"))
        var manifest = archive.manifest
        manifest.snapshot.repositories[1].path = "vendor"
        for index in manifest.snapshot.repositories[1].files.indices {
            manifest.snapshot.repositories[1].files[index].path = "vendor/notes.md"
        }
        try JSONEncoder().encode(manifest).write(to: archive.folder.appendingPathComponent("manifest.json"))

        let restored = lead.call("restore_task", ["task": "one"])
        #expect(restored.isError && restored.text.contains("vendor") && restored.text.contains("link"), "\(restored.text)")
        // Nothing ran or was written outside the task's folder.
        #expect(read(outside + "/precious.txt") == "not committed\n")
        #expect(head("HEAD", in: outside) == outsideHead)
        #expect(head("refs/heads/v2-work", in: outside).isEmpty)
        #expect(!exists(outside + "/notes.md"))
    }
}
