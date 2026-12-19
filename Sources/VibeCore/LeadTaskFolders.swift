import Foundation

/// What the folders under a project's `.vibeswitcher/worktrees/` take on disk, measured off the caller's thread and
/// kept for `every`: status reads what was last measured and never waits on a walk of tens of GB.
final class TaskFolderSizes: @unchecked Sendable {
    static let every: TimeInterval = 600

    struct Measured: Equatable {
        var at: Date
        /// Each folder's bytes, by its name there.
        var bytes: [String: Int64]
    }

    private let lock = NSLock()
    private var measured: Measured?
    private var running = false
    /// A test's seam: called after each measurement is kept.
    var measuredNow: (() -> Void)?

    /// What was last measured (nil: nothing yet), starting a new measurement when there is none or it's `every` old.
    func current(in folder: String, now: Date, size: @escaping @Sendable (String) -> Int64) -> Measured? {
        lock.lock()
        defer { lock.unlock() }
        if !running, measured.map({ now.timeIntervalSince($0.at) >= Self.every }) ?? true {
            running = true
            DispatchQueue.global(qos: .utility).async { [self] in
                var bytes: [String: Int64] = [:]
                for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] {
                    var info = stat()
                    guard lstat(folder + "/" + name, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { continue }
                    bytes[name] = size(folder + "/" + name)
                }
                lock.lock()
                measured = Measured(at: now, bytes: bytes)
                running = false
                let seam = measuredNow
                lock.unlock()
                seam?()
            }
        }
        return measured
    }

    /// What was last measured, without starting a measurement (start_worker's disk check reads status's).
    var latest: Measured? {
        lock.lock()
        defer { lock.unlock() }
        return measured
    }

    /// Forgets what was measured: a cleanup changed it.
    func forget() {
        lock.lock()
        measured = nil
        lock.unlock()
    }
}

/// A task's folder under the worktrees folder, for status's disk lines.
struct HeldFolder: Equatable {
    var task: String
    var bytes: Int64
    /// Nothing more runs in it: merged, folded, abandoned, reverted, or kept with no live session.
    var finished: Bool
    /// Kept (cleanup archives it first), and why its folder is held, if it is.
    var kept = false
    var held: String?

    var text: String {
        "\(task) \(DiskSpace.text(bytes))" + (held.map { " (held: \(LeadToolset.clip($0, 60)))" } ?? (kept ? " (kept: cleanup archives it first)" : ""))
    }

    /// Status's lines: the total, what finished tasks hold with the largest of them, and the warning over `limit`.
    static func lines(_ folders: [HeldFolder], others: Int64, limitGB: Double) -> [String] {
        let total = folders.reduce(others) { $0 + $1.bytes }
        guard total > 0 else { return [] }
        let finished = folders.filter(\.finished).sorted { $0.bytes > $1.bytes }
        let held = finished.reduce(0) { $0 + $1.bytes }
        var line = "Task folders: \(DiskSpace.text(total)) in \(folders.count)"
        if finished.isEmpty {
            line += "; none is a finished task's."
        } else {
            line += "; finished tasks hold \(DiskSpace.text(held)) in \(finished.count) (largest: \(finished.prefix(3).map(\.text).joined(separator: ", ")))."
        }
        var lines = [line]
        if held > DiskSpace.bytes(limitGB) {
            lines.append("Finished tasks' folders hold \(DiskSpace.text(held)), over finished_folders_gb (\(LeadToolset.gb(limitGB)) GB in workflow.md): cleanup them. "
                         + "A kept task's folder is archived first (its branches as one verified bundle, its uncommitted files as one tar; restore_task brings it back), "
                         + "and one whose work is all in the base or an archive_targets branch goes with nothing to archive.")
        }
        return lines
    }
}

extension LeadToolset {
    /// Why `task`'s folder stays (update_task's keep_folder), for cleanup and auto_advance.
    func heldRefusal(_ task: LeadTask) -> Problem? {
        guard let why = task.keepFolder else { return nil }
        return Problem(text: "Not cleaned up: \(task.slug)'s folder is held (keep_folder): \(why). Nothing was touched. "
                       + "update_task(\(task.slug), keep_folder: false) clears the hold.")
    }

    /// update_task's keep_folder, a call of its own: true with a reason holds the task's folder, false clears it.
    func keepFolder(_ slug: String, _ arguments: [String: Any]) throws -> MCPToolResult {
        let others = Set(arguments.keys).subtracting(["task", "keep_folder", "reason"])
        guard others.isEmpty else {
            throw Problem(text: "keep_folder goes in a call of its own, with its reason: not with \(others.sorted().joined(separator: ", ")). Nothing was changed.")
        }
        guard let keep = arguments["keep_folder"] as? Bool else { throw Problem(text: "keep_folder is true or false. Nothing was changed.") }
        let reason = (arguments["reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if keep, reason.isEmpty {
            throw Problem(text: "Say why its folder stays (reason): who works from it, until when. cleanup names it when it refuses. Nothing was changed.")
        }
        try store.update { board in
            guard let index = board.taskIndex(slug) else { throw Problem(text: "No task \(slug) on the board. Nothing was changed.") }
            // Under the board's lock, as a cleanup moves the folder aside under it: a hold is never said of a folder
            // that is going or gone.
            var info = stat()
            if keep, lstat(Worktrees.path(root: root, slug: slug), &info) != 0 {
                throw Problem(text: "\(slug) has no folder to hold at \(Worktrees.path(root: root, slug: slug)): a cleanup is removing it or has removed it"
                              + (board.tasks[index].folderArchive.map { " (its archive is in \($0); restore_task(\(slug)) brings it back)" } ?? "") + ". Nothing was changed.")
            }
            board.tasks[index].keepFolder = keep ? Self.clip(reason, 300) : nil
        }
        try? store.appendProgress(keep ? "Holding \(slug)'s folder: \(reason)" : "No longer holding \(slug)'s folder")
        return MCPToolResult(text: keep ? "\(slug)'s folder is held: cleanup and auto_advance leave it until update_task(\(slug), keep_folder: false). Status marks it."
                                        : "\(slug)'s folder is no longer held.")
    }

    /// The branches a kept task's commits may be in for its folder to go with nothing archived: the base,
    /// workflow.md's archive_targets, and cleanup's own `target`.
    func archiveTargets(_ workflow: LeadWorkflow, also target: String?) -> [String] {
        var seen: Set<String> = []
        return ([workflow.base] + workflow.archiveTargets + (target.map { [$0] } ?? [])).filter { !$0.isEmpty && !Self.isTaskBranch($0) && seen.insert($0).inserted }
    }

    /// A task's own branch or an earlier attempt's (`agent/…`, `archive/…`): never a target. A cleanup deletes it,
    /// this task's or another's, and what only it held would go with it.
    static func isTaskBranch(_ branch: String) -> Bool {
        branch.hasPrefix("agent/") || branch.hasPrefix("archive/")
    }

    /// What a kept task's cleanup did before its folder goes.
    enum KeptFolder {
        /// Nothing needed an archive: a clean tree, every commit in a target. What to say.
        case contained(String)
        case archived(TaskArchive.Archive)
    }

    /// A kept task's folder as it was settled: what it held (`snapshot`, what the archive's manifest lists), and the
    /// targets its commits were looked for in.
    struct SettledFolder {
        var kept: KeptFolder
        var snapshot: TaskArchive.Snapshot
        var targets: [String]
    }

    /// Removes a kept task's settled folder with no window between the last look and the removal:
    /// 1. under the board's lock, the task is read again (still kept, not held meanwhile), nobody works from the
    ///    folder, and one rename moves it to the holding place (`TaskArchive.holding`), where nothing finds it by its path;
    /// 2. there it is read again and must be what was settled (what the archive's manifest lists, or all in a target),
    ///    with nobody working from it: anything else puts it back by the same rename, or, when its place was taken,
    ///    leaves it whole in the holding place with a note beside it saying where it is;
    /// 3. it is deleted (`git worktree remove`, once git was told where it is), and its branch only while that is at
    ///    the commit that was read (`Worktrees.deleteBranch`).
    /// The bytes it freed, and what to say of a branch that stays.
    func removeKeptFolder(_ slug: String, settled: SettledFolder) throws -> (freed: Int64, note: String) {
        let top = Worktrees.path(root: root, slug: slug)
        let stays = "Its folder, branch and work stay as they are."
        let safe = { () -> String in
            if case .archived(let archive) = settled.kept { return " The archive just written is in \(archive.folder.path)." }
            return ""
        }()
        let holding = TaskArchive.holding(root: root)
        do { try VibePaths.ensurePrivate(holding) } catch {
            throw Problem(text: "Not cleaned up: can't make \(holding.path) (\(error.localizedDescription)). \(stays)\(safe)")
        }
        var info = stat()
        guard lstat(holding.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw Problem(text: "Not cleaned up: \(holding.path) isn't a folder. \(stays)\(safe)")
        }
        var aside = holding.appendingPathComponent("\(slug)-\(TaskArchive.stamp(folderClock()))").path
        var again = 2
        while lstat(aside, &info) == 0 || lstat(aside + ".failed.txt", &info) == 0 {
            aside = holding.appendingPathComponent("\(slug)-\(TaskArchive.stamp(folderClock()))-\(again)").path
            again += 1
        }
        // Back where it was, by the same rename; when its place was taken, whole where it is, with a note.
        func back(_ why: String) -> Problem {
            var entry = stat()
            if lstat(top, &entry) != 0, rename(aside, top) == 0 {
                _ = Git.run(["worktree", "repair", top], in: root)
                _ = Git.run(["worktree", "unlock", top], in: root)
                return Problem(text: "Not cleaned up: \(why). \(slug)'s folder is back at its place as it was, with its branch and work.\(safe)")
            }
            let note = aside + ".failed.txt"
            try? VibePaths.writePrivate(Data("\(slug)'s folder is whole in \(aside): \(why). It couldn't be put back at \(top) (something is there). Nothing of it was removed; move it back by hand (`git worktree repair` there tells git; its worktree is locked meanwhile, so no prune takes it: `git worktree unlock`).\n".utf8),
                                        to: URL(fileURLWithPath: note))
            return Problem(text: "Not cleaned up: \(why). \(slug)'s folder couldn't be put back at \(top) (something is there now): it is whole in \(aside), nothing of it removed "
                           + "(noted in \(note)). Have the user move it back; its branch stays.\(safe)")
        }
        // 1. The hold and the state as they are now, and the move, under the board's lock: update_task's keep_folder
        // takes the same lock, so a hold lands before this (and wins) or finds no folder to hold (and says so).
        // git is told not to prune the worktree while its folder is away from where git has it (a prune elsewhere in
        // the project would take its HEAD and index); what follows the move is caught, and the folder put back.
        var moved = false
        do {
          try store.update { board in
            guard let now = board.task(slug), now.status == .kept else {
                throw Problem(text: "Not cleaned up: \(slug) isn't kept any more (\(board.task(slug)?.status.rawValue ?? "off the board")). \(stays)\(safe) cleanup again for what it is now.")
            }
            if let held = heldRefusal(now) { throw Problem(text: held.text + safe) }
            let working = workingInside(top)
            guard working.isEmpty else {
                throw Problem(text: "Not cleaned up: a process works from \(slug)'s folder now (\(working.prefix(3).joined(separator: "; "))). \(stays)\(safe)")
            }
            let locked = Git.run(["worktree", "lock", "--reason", "VibeSwitcher is removing this task's folder", top], in: root)
            guard locked.ok else {
                throw Problem(text: "Not cleaned up: \(slug)'s worktree is locked, or git can't lock it (\(locked.error)). \(stays)\(safe)")
            }
            guard rename(top, aside) == 0 else {
                let why = String(cString: strerror(errno))
                _ = Git.run(["worktree", "unlock", top], in: root)
                throw Problem(text: "Not cleaned up: \(top) couldn't be moved aside (\(why)). \(stays)\(safe)")
            }
            moved = true
          }
        } catch {
            // The move went through and the board's write after it didn't (a full disk).
            guard moved else { throw error }
            throw back("the board couldn't be written once \(slug)'s folder was moved aside (\((error as? Problem)?.text ?? error.localizedDescription))")
        }
        // 2. Read where it is now: a process that was in it came with it, and a write that landed before the move shows.
        let working = workingInside(aside) + workingInside(top)
        guard working.isEmpty else { throw back("a process works from \(slug)'s folder now (\(working.prefix(3).joined(separator: "; ")))") }
        switch TaskArchive.snapshot(root: root, slug: slug, aside: aside) {
        case .failure(let failure): throw back("\(slug)'s folder couldn't be read once more before its removal (\(failure.description))")
        case .success(let now):
            guard now == settled.snapshot else {
                throw back("\(slug)'s folder changed after it was last read (a file, a commit or a ref: \(Self.difference(settled.snapshot, now)))")
            }
            if case .contained = settled.kept {
                let loose = TaskArchive.containment(now, root: root, targets: settled.targets).loose
                guard now.files.isEmpty, loose.isEmpty else { throw back("\(slug)'s work isn't all in a target any more (\(loose.prefix(3).joined(separator: ", ")))") }
            }
        }
        folderAside?(aside)
        // 3. git is told where its worktree is, and removes it. A removal git refuses leaves it whole.
        let repaired = Git.run(["worktree", "repair", aside], in: root)
        guard repaired.ok else { throw back("git couldn't follow \(slug)'s worktree to \(aside) (\(repaired.error))") }
        _ = Git.run(["worktree", "unlock", aside], in: root)
        var freed = removeFolder(aside + "/.build")
        let size = DiskSpace.size(of: aside)
        let removed = Git.run(["worktree", "remove", "--force", aside], in: root, timeout: 900)
        guard removed.ok else {
            if lstat(aside + "/.git", &info) == 0, case .success(let now) = TaskArchive.snapshot(root: root, slug: slug, aside: aside), now == settled.snapshot {
                throw back("git wouldn't remove \(slug)'s worktree (\(removed.error))")
            }
            let note = aside + ".failed.txt"
            try? VibePaths.writePrivate(Data("What is left of \(slug)'s folder is in \(aside): git's removal stopped partway (\(removed.error)). All it held was read there, after the move, as in its archive or a target.\(safe)\n".utf8),
                                        to: URL(fileURLWithPath: note))
            throw Problem(text: "\(slug)'s folder was read once more as all in \(safe.isEmpty ? "a target" : "its archive"), then its removal stopped partway (\(removed.error)): what is left is in \(aside) "
                          + "(noted in \(note)), and its branch stays.\(safe)")
        }
        freed += size
        var note = ""
        let branch = Worktrees.branch(slug)
        if let tip = settled.snapshot.repositories.first?.refs.first(where: { $0.name == "heads/\(branch)" })?.object {
            if !Worktrees.deleteBranch(root: root, slug: slug, at: tip), let now = branchHead(branch) {
                note = " \(branch) moved to \(now.prefix(8)) meanwhile (it was read, and \(safe.isEmpty ? "found in a target" : "archived") at \(tip.prefix(8))): it stays."
            }
        } else if let now = branchHead(branch) {
            note = " \(branch) (at \(now.prefix(8))) wasn't there when the folder was read: it stays."
        }
        return (freed, note)
    }

    /// What differs between two readings of a folder, in a few words.
    static func difference(_ was: TaskArchive.Snapshot, _ now: TaskArchive.Snapshot) -> String {
        let refs = Set(was.bundled.map { "\($0.key) \($0.value)" }).symmetricDifference(now.bundled.map { "\($0.key) \($0.value)" })
            .map { String($0.split(separator: " ")[0]) }
        let before = Dictionary(was.files.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let after = Dictionary(now.files.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let files = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
        let named = (Set(refs).sorted() + files.sorted()).prefix(4).joined(separator: ", ")
        return named.isEmpty ? "where its repositories are, or which branch one is on" : named
    }

    /// A kept task's folder, before it's removed (its sessions ended, or none live): refused, nothing removed, unless
    /// everything it holds is in a target or in an archive written and verified now. `onlyContained`: auto_advance's
    /// call, which archives nothing.
    func settleKeptFolder(_ task: LeadTask, target: String?, onlyContained: Bool) throws -> SettledFolder {
        let slug = task.slug
        let stays = "Its folder, branch and work stay as they are."
        func snapshot() throws -> TaskArchive.Snapshot {
            switch TaskArchive.snapshot(root: root, slug: slug) {
            case .failure(let failure): throw Problem(text: "Not cleaned up: \(slug)'s folder can't be read whole, or holds what this doesn't archive: \(failure.description). \(stays)")
            case .success(let snapshot): return snapshot
            }
        }
        let folder = Worktrees.path(root: root, slug: slug)
        // Someone works from it: a process whose working folder is inside. Never ended here.
        let working = workingInside(folder)
        guard working.isEmpty else {
            throw Problem(text: "Not cleaned up: \(working.count == 1 ? "a process works" : "\(working.count) processes work") from \(slug)'s folder "
                          + "(\(working.prefix(3).joined(separator: "; "))). \(stays) If that's the user's, leave it (update_task(\(slug), keep_folder: true, reason: …) says so); cleanup again once it's gone.")
        }
        let first = try snapshot()
        if let recent = TaskArchive.recent(first, root: root, now: folderClock()) {
            let wait = Int(((TaskArchive.quiet - recent.ago) / 60).rounded(.up))
            throw Problem(text: "Not cleaned up: \(recent.path) in \(slug)'s folder was modified \(Int(recent.ago / 60)) min ago, so someone may be working there. "
                          + "\(stays) cleanup again in \(max(1, wait)) min, when nothing has changed for \(Int(TaskArchive.quiet / 60)).")
        }
        let targets = archiveTargets(workflow, also: target)
        if let target, Self.isTaskBranch(target) {
            throw Problem(text: "Not cleaned up: \(target) is a task's branch, which a cleanup deletes: it can't be where \(slug)'s work landed. \(stays)")
        }
        if let target, !Git.run(["rev-parse", "--verify", "--quiet", "refs/heads/\(target)^{commit}"], in: root).ok {
            throw Problem(text: "Not cleaned up: there's no branch \(target) in this repository to look for \(slug)'s commits in. \(stays)")
        }
        let containment = TaskArchive.containment(first, root: root, targets: targets)
        if containment.loose.isEmpty, first.files.isEmpty {
            let again = try snapshot()
            guard again == first else { throw Problem(text: "Not cleaned up: \(slug)'s folder changed while it was read. \(stays)") }
            let tips = first.repositories.flatMap(\.refs).map(\.commit)
            let named = Set(tips.compactMap { containment.held[$0] }).sorted().joined(separator: ", ")
            return SettledFolder(kept: .contained("nothing needed archiving: its \(tips.count) ref\(tips.count == 1 ? " is" : "s are") all in \(named), and it had no uncommitted or ignored file outside its build folders"),
                                 snapshot: first, targets: targets)
        }
        guard !onlyContained else {
            throw Problem(text: "\(slug)'s folder holds work no target has: only cleanup(\(slug)) archives it. \(stays)")
        }
        let archive: TaskArchive.Archive
        switch TaskArchive.write(root: root, snapshot: first, now: folderClock(), written: archiveWritten) {
        case .failure(let failure): throw Problem(text: "Not cleaned up: \(slug)'s archive failed: \(failure.description). \(stays)")
        case .success(let written): archive = written
        }
        // Once more, now it's written: what would be removed is what was archived.
        let again = try snapshot()
        guard again == first else {
            throw Problem(text: "Not cleaned up: \(slug)'s folder changed while it was archived (the archive in \(archive.folder.path) is of what it held before). \(stays) cleanup again.")
        }
        return SettledFolder(kept: .archived(archive), snapshot: first, targets: targets)
    }

    /// A kept task whose folder auto_advance may remove now, by itself: nothing in it needs an archive, no session
    /// is live in it, nobody works from it, it isn't held and has no members. Looked at once per `TaskFolderSizes.every`
    /// while the answer is no (a walk and a dozen gits per task).
    func keptFolderRemovable(_ task: LeadTask) -> Bool {
        let slug = task.slug
        guard task.status == .kept, task.keepFolder == nil, task.autoAdvance != false else { return false }
        let folder = Worktrees.path(root: root, slug: slug)
        guard FileManager.default.fileExists(atPath: folder) else { return false }
        let now = folderClock()
        if let looked = keptLooks.value(slug), now.timeIntervalSince(looked) < TaskFolderSizes.every { return false }
        let removable: Bool = {
            guard Worktrees.members(root: root, slug: slug, team: Self.memberNames(task)).isEmpty,
                  let sessions = folderSessions(), !sessions.contains(where: { $0.live && Self.isInside($0.cwd, folder: folder) }),
                  workingInside(folder).isEmpty,
                  case .success(let snapshot) = TaskArchive.snapshot(root: root, slug: slug), snapshot.files.isEmpty,
                  TaskArchive.recent(snapshot, root: root, now: now) == nil else { return false }
            return TaskArchive.containment(snapshot, root: root, targets: archiveTargets(workflow, also: nil)).loose.isEmpty
        }()
        keptLooks.set(slug, removable ? nil : now)
        return removable
    }

    /// The processes working from `folder`, each said (its pid and command): the ones whose working folder is in
    /// it, and the ones whose program is (`SessionStrays.runFrom`: an app opened from its build folder).
    static func working(inside folder: String) -> [String] {
        let said = { (found: SessionStrays.Found) in "pid \(found.pid): \(LeadToolset.clip(ProcessTable.commandLine(pid: found.pid).joined(separator: " "), 80))" }
        let inside = SessionStrays.inside(folder: folder)
        let seen = Set(inside.map(\.pid))
        return inside.map(said) + SessionStrays.runFrom(folder: folder).filter { !seen.contains($0.pid) }.map { said($0) + " (its program is in the folder)" }
    }

    /// `path` is `folder` or under it (both standardized).
    static func isInside(_ path: String, folder: String) -> Bool {
        let path = (path as NSString).standardizingPath, folder = (folder as NSString).standardizingPath
        return path == folder || path.hasPrefix(folder + "/")
    }

    /// restore_task: a kept task's folder back from its latest archive.
    func restoreTask(_ slug: String) throws -> MCPToolResult {
        guard let task = store.load().task(slug) else { throw Problem(text: "No task \(slug) on the board.") }
        let restored: TaskArchive.Restored
        do { restored = try TaskArchive.restore(root: root, slug: slug) } catch let failure as TaskArchive.Failure {
            throw Problem(text: "Not restored: \(failure.description).")
        }
        try store.update { board in
            guard let index = board.taskIndex(slug) else { return }
            board.tasks[index].worktree = restored.worktree
        }
        folderSizes.forget()
        try? store.appendProgress("Restored \(slug)'s folder from \(restored.folder.path)")
        let nested = restored.repositories - 1
        return MCPToolResult(text: "Restored \(slug) from \(restored.folder.path): \(Worktrees.branch(slug)) and its worktree at \(restored.head.prefix(8))"
                             + (nested > 0 ? ", \(nested) nested repositor\(nested == 1 ? "y" : "ies") with their branches" : "")
                             + (restored.files > 0 ? ", \(restored.files) uncommitted file\(restored.files == 1 ? "" : "s")" : "") + ". "
                             + (restored.differences.isEmpty ? "It reads back as archived." : "Not as archived: \(restored.differences.joined(separator: "; ")).")
                             + " Not restored: build folders, each clone's own config and remotes, and what was staged comes back unstaged. "
                             + "It is \(Self.shownState(task)); the archive stays where it is.")
    }

    /// Status's lines on the disk the task folders hold (`HeldFolder.lines`), from what was last measured.
    func folderLines(_ workflow: LeadWorkflow, board: LeadBoard, sessions: [LeadSessionInfo]?) -> [String] {
        let size = folderSize
        // The held folders, whatever was measured: each with its reason.
        let holds = board.tasks.filter { $0.keepFolder != nil }.map { "\($0.slug) (\(Self.clip($0.keepFolder ?? "", 80)))" }
        let heldLine = holds.isEmpty ? [] : ["Folders held (keep_folder: cleanup and auto_advance leave them): \(holds.joined(separator: "; "))."]
        guard FileManager.default.fileExists(atPath: worktreesFolder),
              let measured = folderSizes.current(in: worktreesFolder, now: folderClock(), size: { size($0) }) else { return heldLine }
        var folders: [String: HeldFolder] = [:]
        var others: Int64 = 0
        for (name, bytes) in measured.bytes {
            // A member's folder (`<slug>--<name>`) counts with its task's.
            let slug = name.range(of: LeadTeam.joiner).map { String(name[..<$0.lowerBound]) } ?? name
            guard let task = board.task(slug) else {
                others += bytes
                continue
            }
            let folder = Worktrees.path(root: root, slug: slug)
            let live = sessions.map { $0.contains { $0.live && Self.isInside($0.cwd, folder: folder) } } ?? true
            let finished = LeadTeams.isFinished(task) || (task.status == .kept && !live)
            var entry = folders[slug] ?? HeldFolder(task: slug, bytes: 0, finished: finished, kept: task.status == .kept, held: task.keepFolder)
            entry.bytes += bytes
            folders[slug] = entry
        }
        return HeldFolder.lines(Array(folders.values), others: others, limitGB: workflow.finishedFoldersGB) + heldLine
    }
}

/// When auto_advance last found each kept task's folder not removable (`LeadToolset.keptFolderRemovable`).
final class KeptLooks: @unchecked Sendable {
    private let lock = NSLock()
    private var looked: [String: Date] = [:]

    func value(_ slug: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return looked[slug]
    }

    func set(_ slug: String, _ date: Date?) {
        lock.lock()
        looked[slug] = date
        lock.unlock()
    }
}
