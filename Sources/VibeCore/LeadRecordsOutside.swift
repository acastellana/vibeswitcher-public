import Foundation

/// The lead's records kept outside the project (`records_dir:` an absolute path or `~/…`, `LeadWorkflow.recordsOutside`),
/// so they stop being committed into the project (its public tree): every writer writes in that folder (`BoardStore.recordPath`),
/// and the records commit lands in the folder's own git repository (made with `git init` on first use), with the same
/// subject as in the tree, never on the project's base branch. Anything unusual about the folder refuses with words and
/// writes nothing (`outsideProblem`): in the project or in another repository that holds more than records, a symlink out
/// of the home, not writable. `move` is the one-time step that copies the in-tree records, with their history, there.
extension LeadRecords {
    /// Why nothing is written in, or committed from, the records folder outside the project.
    public struct OutsideRefusal: Error, CustomStringConvertible, Equatable {
        public let text: String
        public init(text: String) { self.text = text }
        public var description: String { text }
    }

    /// Where the outside records are committed: the repository's top, its branch (HEAD's), the folder's path in it
    /// (`""` when it's the top) and the branch's head (`""` before its first commit).
    struct OutsideRepository: Equatable {
        var top: String
        var branch: String
        var dir: String
        var head: String
    }

    /// Why the folder `folder` (absolute, from `LeadWorkflow.outsideRecordsFolder`) may not hold the records of the
    /// project at `project`; nil when it may. Refused: a folder inside the project; given in `home` but out of it
    /// through a symlink; a file, or not writable (nor the folder it would be made in); inside a git repository that's
    /// the project's or holds anything but the lead's records (another project's); a repository git can't read.
    public static func outsideProblem(_ folder: String, project: String, home: String = VibePaths.home) -> String? {
        let fm = FileManager.default
        let start = "The lead's records aren't written in \(folder) (records_dir)"
        guard folder.hasPrefix("/"), !folder.split(separator: "/").contains("..") else {
            return "\(start): it isn't an absolute path."
        }
        // The deepest part of it that exists, and where its symlinks lead.
        var existing = folder
        var rest: [String] = []
        while !fm.fileExists(atPath: existing), existing != "/" {
            rest.insert((existing as NSString).lastPathComponent, at: 0)
            existing = (existing as NSString).deletingLastPathComponent
        }
        let real = ([resolved(existing)] + rest).joined(separator: "/").replacingOccurrences(of: "//", with: "/")
        func inside(_ path: String, _ folder: String) -> Bool { path == folder || path.hasPrefix(folder == "/" ? "/" : folder + "/") }
        let projectReal = resolved(project)
        if inside(folder, project) || inside(real, projectReal) {
            return "\(start): it's inside the project (\(project)), whose tree they're leaving; a folder in the repository is given relative (docs/lead)."
        }
        // Nor around it: its repository, made on first use, would take in the project and every folder beside it.
        if inside(project, folder) || inside(projectReal, real) {
            return "\(start): the project (\(project)) is inside it; give a folder of the records' own."
        }
        let homeReal = resolved(home)
        if inside(folder, home) || inside(folder, homeReal), !inside(real, homeReal) {
            return "\(start): it's in your home, but a symlink takes it out of it (to \(real))."
        }
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: existing, isDirectory: &isFolder), isFolder.boolValue else {
            return "\(start): \(existing) is a file, not a folder."
        }
        guard access(existing, W_OK) == 0 else { return "\(start): \(existing) isn't writable." }
        if rest.isEmpty {
            for kind in Kind.allCases {
                let file = (folder as NSString).appendingPathComponent(kind.name)
                if fm.fileExists(atPath: file), access(file, W_OK) != 0 { return "\(start): \(file) isn't writable." }
            }
        }
        // Its repository, if it's in one: its own (the records' alone), never the project's or another project's.
        let top = Git.run(["rev-parse", "--show-toplevel"], in: existing)
        guard top.ok, !top.output.isEmpty else {
            let said = top.error.lowercased()
            if said.contains("not a git repository") { return nil }
            return "\(start): git couldn't tell whether \(existing) is in a repository (\(top.error.isEmpty ? "status \(top.status)" : top.error))."
        }
        let common = Git.run(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: existing)
        let projectCommon = Git.run(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: project)
        if common.ok, projectCommon.ok, resolved(common.output) == resolved(projectCommon.output) {
            return "\(start): it's in the project's own repository (\(top.output))."
        }
        let tracked = Git.run(["ls-files", "-z"], in: top.output)
        guard tracked.ok else { return "\(start): git couldn't list what the repository \(top.output) holds (\(tracked.error))." }
        let names = Set(Kind.allCases.map(\.name))
        let others = tracked.output.split(separator: "\0").map(String.init).filter { !names.contains(($0 as NSString).lastPathComponent) }
        if let first = others.first {
            return "\(start): it's inside the git repository \(top.output), which holds other files than the lead's records (\(first)\(others.count > 1 ? " and \(others.count - 1) more" : "")): another project's, or not one of records alone. Give a folder in no repository (its own is made on first use) or in a repository of records only."
        }
        return nil
    }

    /// `path` with its symlinks resolved (`realpath`), or as it is when that fails.
    static func resolved(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }

    /// The repository the records in `folder` are committed in; nil when there's none yet and `create` is false.
    /// With `create`, a folder in no repository is made one (`git init`, in the folder itself), given the project's
    /// identity when git has none for it, so its commits are the user's as the project's are.
    static func outsideRepository(_ folder: String, project: String, create: Bool) -> Swift.Result<OutsideRepository?, OutsideRefusal> {
        let fm = FileManager.default
        if create, !fm.fileExists(atPath: folder) {
            // Made first, so a folder in a repository of records (records/main in its clone) is found in it.
            do { try fm.createDirectory(atPath: folder, withIntermediateDirectories: true) } catch {
                return .failure(OutsideRefusal(text: "The records folder \(folder) couldn't be made (\(error))."))
            }
        }
        var top = fm.fileExists(atPath: folder) ? Git.run(["rev-parse", "--show-toplevel"], in: folder) : nil
        if top?.ok != true || top?.output.isEmpty == true {
            guard create else { return .success(nil) }
            let made = Git.run(["init", "-q"], in: folder)
            guard made.ok else { return .failure(OutsideRefusal(text: "git init in \(folder) failed: \(Worktrees.said(made))")) }
            if !Git.run(["var", "GIT_COMMITTER_IDENT"], in: folder).ok {
                for key in ["user.name", "user.email"] {
                    let value = Git.run(["config", "--get", key], in: project)
                    if value.ok, !value.output.isEmpty { Git.run(["config", key, value.output], in: folder) }
                }
            }
            top = Git.run(["rev-parse", "--show-toplevel"], in: folder)
        }
        guard let top, top.ok, !top.output.isEmpty else {
            return .failure(OutsideRefusal(text: "git can't read the records' repository at \(folder): \(top.map(Worktrees.said) ?? "")"))
        }
        let branch = Git.run(["symbolic-ref", "--quiet", "--short", "HEAD"], in: top.output)
        guard branch.ok, !branch.output.isEmpty else {
            return .failure(OutsideRefusal(text: "The records' repository \(top.output) isn't on a branch (HEAD is detached): nothing is committed there until it is."))
        }
        let prefix = Git.run(["rev-parse", "--show-prefix"], in: folder)
        guard prefix.ok else { return .failure(OutsideRefusal(text: "git can't tell where \(folder) is in \(top.output): \(Worktrees.said(prefix))")) }
        let dir = prefix.output.hasSuffix("/") ? String(prefix.output.dropLast()) : prefix.output
        let head = Git.run(["rev-parse", "--verify", "--quiet", "refs/heads/\(branch.output)"], in: top.output).output
        return .success(OutsideRepository(top: top.output, branch: branch.output, dir: dir, head: head))
    }

    /// Whether any record in `folder` differs from its repository's branch (or there's no commit of it yet).
    func outsideChanged(_ folder: String) -> Bool {
        let fm = FileManager.default
        let present = Kind.allCases.filter { fm.fileExists(atPath: (folder as NSString).appendingPathComponent($0.name)) }
        guard !present.isEmpty else { return false }
        guard case .success(let found) = Self.outsideRepository(folder, project: root, create: false), let repo = found, !repo.head.isEmpty else { return true }
        return present.contains { kind in
            let path = Self.path(repo.dir, kind.name)
            let here = Git.run(["hash-object", "--path=\(path)", "--", (folder as NSString).appendingPathComponent(kind.name)], in: repo.top).output
            let there = Git.run(["rev-parse", "--verify", "--quiet", "refs/heads/\(repo.branch):\(path)"], in: repo.top).output
            return here.isEmpty || here != there
        }
    }

    /// The flush with the records kept outside the project: they're committed in their own repository (same subject,
    /// same landing check: records only grow there), and the product inventory, when it's due, on `base` in a commit
    /// of its own (`commitOnBase` with no records). The base's commit, when there's one, is the outcome (a merge goes
    /// on from it); else the records repository's (`recorded`).
    func commitOutside(_ folder: String, base: String, now: Date, holdingBaseLock: Bool, inventory withInventory: Bool) -> Outcome {
        let records = commitRecordsOutside(folder)
        lastOutside = records
        guard withInventory else { return records }
        let inventory = commitOnBase(nil, base: base, now: now, holdingBaseLock: holdingBaseLock, inventory: true)
        switch (records, inventory) {
        case (.failed(let one), .failed(let other)): return .failed("\(one) And the product inventory: \(other)")
        case (_, .committed), (_, .failed), (_, .waiting): return inventory
        default: return records
        }
    }

    /// The records in `folder` committed in its repository (made now when there's none), when they changed.
    private func commitRecordsOutside(_ folder: String) -> Outcome {
        if let problem = Self.outsideProblem(folder, project: root) { return .failed(problem) }
        do { try store.withRecordsLock { try Self.migrate(store) } } catch { return .failed("moving the old logs from .vibeswitcher failed (\(error)).") }
        guard outsideChanged(folder) else { return .unchanged }
        let repo: OutsideRepository
        switch Self.outsideRepository(folder, project: root, create: true) {
        case .failure(let refusal): return .failed(refusal.text)
        case .success(nil): return .unchanged
        case .success(let found?): repo = found
        }
        let snapshot: [String: Data]
        do {
            snapshot = try store.withRecordsLock {
                Kind.allCases.reduce(into: [:]) { taken, kind in
                    taken[Self.path(repo.dir, kind.name)] = FileManager.default.contents(atPath: (folder as NSString).appendingPathComponent(kind.name))
                }
            }
        } catch { return .failed("\(error)") }
        let redactions = LeadRedaction.pending(store).filter { redaction in
            snapshot[redaction.file].map { String(decoding: $0, as: UTF8.self).components(separatedBy: "\n")
                .contains { $0.trimmingCharacters(in: .whitespacesAndNewlines) == redaction.new } } ?? false
        }
        let result = Worktrees.commitFiles(root: repo.top, branch: repo.branch, paths: Self.paths(repo.dir), contents: snapshot,
                                           message: Self.message(repo.dir, redactions: redactions,
                                                                 adding: Self.added(snapshot, dir: repo.dir, head: repo.head, root: repo.top)),
                                           from: repo.head.isEmpty ? nil : repo.head, lockWait: lockWait, lockPause: lockPause,
                                           unborn: repo.head.isEmpty,
                                           landing: Worktrees.Landing(route: "records commit", records: repo.dir, probe: landingProbe, redactions: redactions))
        switch result {
        case .unchanged: return .unchanged
        case .failed(let why): return .failed("in the records' repository \(repo.top): \(why)")
        case .committed(let commit, _):
            LeadRedaction.settle(redactions, store)
            return .recorded(commit)
        }
    }

    /// Where a record's committed copy and its file on disk are, for a redaction (`LeadRedaction`): its path in the
    /// repository that commits it, that repository and branch, and the file. In the tree: `dir` in the project, on
    /// `base`; outside: the folder's own repository and branch.
    struct RecordPlace {
        var path: String
        var repository: String
        var branch: String
        var file: String
    }

    static func place(_ name: String, in store: BoardStore, base: String) -> RecordPlace? {
        if let outside = store.recordsOutside {
            let found = (try? outsideRepository(outside, project: store.root, create: false).get()) ?? nil
            let path = path(found?.dir ?? "", name)
            return RecordPlace(path: path, repository: found?.top ?? outside, branch: found?.branch ?? base,
                               file: (outside as NSString).appendingPathComponent(name))
        }
        guard let dir = store.recordsDir else { return nil }
        return RecordPlace(path: path(dir, name), repository: store.root, branch: base, file: store.recordPath(name))
    }

    // MARK: The move

    /// How a refusal of the replay's own check starts (a step whose tree isn't `source`'s at the commit it stands for,
    /// or a history whose last tree isn't `base`'s): the move stops on it, never a partial history presented as whole,
    /// where a failure of git falls back to a plain copy.
    static let mismatch = "The history wasn't carried, and nothing was moved: "

    /// What `move` did.
    public struct Moved: Equatable, Sendable {
        /// The commits of the in-tree folder's history carried over (0: a plain copy).
        public var history: Int
        /// The commit of the lines not in that history (written since its last records commit, or all of them in a plain copy); nil when none.
        public var commit: String?
        /// Nothing was new: the folder already had everything (a second run).
        public var already: Bool
        public var text: String
    }

    /// The one-time move of a project that switches its records out of the tree: the in-tree folder `dir`'s records
    /// (`docs/lead` by default) copied, with their history, into `to` (an absolute path or `~/…`), committed in its
    /// repository. History is carried when the folder is the top of a repository with no commit yet (or of none, made
    /// now): each first-parent commit of `base` that changed `dir`, in order, becomes one there with `dir`'s tree, its author, dates
    /// and message (what `git subtree split --prefix=<dir>` makes, kept linear); otherwise, or when that fails, a plain
    /// copy. Then the lines the working files have beyond it are committed in one records commit. Idempotent: a second
    /// run finds everything there and commits nothing; entries written in the tree since are merged in, once each.
    /// Nothing in the project changes: `dir` stays, and so does workflow.md (the lead changes both at the cutover).
    /// Refused with words, nothing written, when `to` may not hold the records (`outsideProblem`) or `dir` holds none.
    public static func move(_ store: BoardStore, from dir: String = LeadWorkflow.defaultRecordsDir, base: String, to target: String,
                            home: String = VibePaths.home) throws -> Moved {
        let root = store.root
        guard let folder = LeadWorkflow.outsideRecordsFolder(target, home: home) else {
            throw OutsideRefusal(text: "Nothing moved: \(target) isn't a folder outside the project (an absolute path or ~/…, not the home itself).")
        }
        guard let source = LeadWorkflow.recordsFolder(dir) else {
            throw OutsideRefusal(text: "Nothing moved: \(dir) isn't a folder in the repository (docs/lead).")
        }
        if let problem = outsideProblem(folder, project: root, home: home) { throw OutsideRefusal(text: "Nothing moved. " + problem) }
        let fm = FileManager.default
        let inTree = { (kind: Kind) -> String? in
            let file = ((root as NSString).appendingPathComponent(source) as NSString).appendingPathComponent(kind.name)
            if let text = try? String(contentsOfFile: file, encoding: .utf8) { return text }
            let committed = Git.run(["cat-file", "blob", "refs/heads/\(base):\(path(source, kind.name))"], in: root)
            return committed.ok ? committed.output + "\n" : nil
        }
        // Read under the records' lock, never half an entry.
        let sources = try store.withRecordsLock { Kind.allCases.reduce(into: [Kind: String]()) { found, kind in found[kind] = inTree(kind) } }
        guard !sources.isEmpty else { throw OutsideRefusal(text: "Nothing moved: \(source) holds none of the lead's records, here or on \(base).") }
        // The records repository holds records alone (`outsideProblem` refuses one that doesn't): nothing else goes in.
        let listed = Git.run(["ls-tree", "-r", "--name-only", "refs/heads/\(base)", "--", source], in: root)
        let names = Set(Kind.allCases.map(\.name))
        let others = listed.output.split(separator: "\n").map(String.init).filter { !names.contains(($0 as NSString).lastPathComponent) }
        guard listed.ok, others.isEmpty else {
            throw OutsideRefusal(text: "Nothing moved: " + (listed.ok
                ? "\(source) on \(base) holds other files than the lead's records (\(others.prefix(3).joined(separator: ", "))\(others.count > 3 ? ", …" : "")), and the records' repository holds records alone: move those elsewhere first."
                : "git couldn't list \(source) on \(base) (\(Worktrees.said(listed)))."))
        }

        // What this run makes (the folder, its repository), taken away again when it stops: the target as it was.
        // Only what didn't exist before: a new folder whole, or a `.git` made in a folder that had none.
        let gitFolder = (folder as NSString).appendingPathComponent(".git")
        let hadFolder = fm.fileExists(atPath: folder), hadGit = fm.fileExists(atPath: gitFolder)
        var finished = false
        defer {
            if !finished, !hadGit { try? fm.removeItem(atPath: hadFolder ? gitFolder : folder) }
        }
        var repo: OutsideRepository
        switch outsideRepository(folder, project: root, create: true) {
        case .failure(let refusal): throw OutsideRefusal(text: "Nothing moved. " + refusal.text)
        case .success(nil): throw OutsideRefusal(text: "Nothing moved: no repository for \(folder).")
        case .success(let found?): repo = found
        }
        // What the folder holds already (written there before the move: records_dir set first), kept: the history's
        // checkout below replaces its files, and these lines go back in with the tree's.
        let held = Kind.allCases.reduce(into: [Kind: String]()) { found, kind in
            found[kind] = try? String(contentsOfFile: (folder as NSString).appendingPathComponent(kind.name), encoding: .utf8)
        }
        // The history, into an empty repository whose top the folder is.
        var history = 0
        var why = ""
        if repo.head.isEmpty, repo.dir.isEmpty {
            switch replay(source, base: base, project: root, into: repo) {
            case .success(let carried):
                history = carried.count
                if let last = carried.last {
                    repo.head = last
                    // Its index and files as the branch has them, byte for byte; the lines beyond go in below.
                    Git.run(["read-tree", repo.branch], in: repo.top)
                    Git.run(["checkout-index", "-a", "-f"], in: repo.top)
                }
            case .failure(let failed):
                if failed.text.hasPrefix(Self.mismatch) { throw failed }
                why = failed.text
            }
        } else {
            why = repo.head.isEmpty ? "the folder isn't its repository's top (\(repo.top))" : "the repository has commits already (\(repo.top))"
        }
        // The working files: the folder's own, with the tree's entries it lacks; the tree's as they are when it has none.
        var snapshot: [String: Data] = [:]
        for kind in Kind.allCases {
            guard let tree = sources[kind] ?? held[kind] else { continue }
            let file = (folder as NSString).appendingPathComponent(kind.name)
            let committed = repo.head.isEmpty ? nil : Git.run(["cat-file", "blob", "\(repo.head):\(path(repo.dir, kind.name))"], in: repo.top)
            let current = (try? String(contentsOfFile: file, encoding: .utf8)) ?? committed.flatMap { $0.ok ? $0.output + "\n" : nil }
            var merged = current.map { combined(tree, into: $0, kind: kind) } ?? tree
            if history > 0, let own = held[kind] { merged = combined(own, into: merged, kind: kind) }
            if merged != current || !fm.fileExists(atPath: file) {
                try fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
                try merged.write(toFile: file, atomically: true, encoding: .utf8)
            }
            snapshot[path(repo.dir, kind.name)] = Data(merged.utf8)
        }
        let result = Worktrees.commitFiles(root: repo.top, branch: repo.branch, paths: paths(repo.dir), contents: snapshot,
                                           message: message(repo.dir, adding: added(snapshot, dir: repo.dir, head: repo.head, root: repo.top)),
                                           from: repo.head.isEmpty ? nil : repo.head, unborn: repo.head.isEmpty,
                                           landing: Worktrees.Landing(route: "records move", records: repo.dir))
        let commit: String?
        switch result {
        case .failed(let failed):
            throw OutsideRefusal(text: (hadGit && history > 0 ? "The records' history is in \(repo.top), but their latest lines couldn't be committed there"
                                        : "Nothing was moved: the records' latest lines couldn't be committed in \(repo.top)")
                                 + " (\(failed)); the files there keep every line they had.")
        case .unchanged: commit = nil
        case .committed(let made, _): commit = made
        }
        finished = true
        let already = history == 0 && commit == nil
        let carried = history > 0 ? "\(history) commit\(history == 1 ? "" : "s") of \(source)'s history carried" : "a plain copy (no history: \(why.isEmpty ? "none to carry" : why))"
        let text = already
            ? "Nothing to move: \(folder) has every line of \(source) already (\(repo.top), \(repo.branch))."
            : "Moved \(source) into \(folder) (\(repo.top), \(repo.branch)): \(carried)"
                + (commit.map { ", and the lines not in it committed at \($0.prefix(8))" } ?? "") + ". "
                + "\(source) stays in the project and workflow.md is unchanged: at the cutover set records_dir: \(target) and take \(source) out of the project."
        return Moved(history: history, commit: commit, already: already, text: text)
    }

    /// `text` (the tree's record) brought into `current` (the folder's): unchanged when it has every line already;
    /// else the entries it lacks, once each (`merged`), or for the decisions' archive its batches it lacks, after its own.
    static func combined(_ text: String, into current: String, kind: Kind) -> String {
        let lines = { (text: String) in Set(text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }) }
        guard !lines(text).isSubset(of: lines(current)) else { return current }
        guard kind == .archive else { return merged(old: text, into: current, kind: kind) }
        let batches = text.components(separatedBy: "\n# Archived ").dropFirst().map { "# Archived " + $0 }
        let missing = batches.filter { !current.contains($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return current + (current.hasSuffix("\n\n") ? "" : current.hasSuffix("\n") ? "\n" : "\n\n") + missing.joined(separator: "\n")
    }

    /// Each first-parent commit of `base` that changed `source`, oldest first, made again in `repo` (empty) with `source`'s tree:
    /// the same author, committer, dates and message, one parent each, on its branch. The project's objects are read
    /// through `GIT_ALTERNATE_OBJECT_DIRECTORIES` and packed into the records repository before the branch is set, so
    /// it needs nothing of the project after; nothing is written in the project. The commits made, in order.
    static func replay(_ source: String, base: String, project root: String, into repo: OutsideRepository) -> Swift.Result<[String], OutsideRefusal> {
        let objects = Git.run(["rev-parse", "--path-format=absolute", "--git-path", "objects"], in: root)
        guard objects.ok, !objects.output.isEmpty else { return .failure(OutsideRefusal(text: "the project's objects couldn't be found (\(Worktrees.said(objects)))")) }
        let borrow = ["GIT_ALTERNATE_OBJECT_DIRECTORIES": objects.output]
        // First parent only: the other Mac's commits arrive as the merge that brought them, so no line leaves and
        // comes back on the way (records only grow, here too).
        let log = Git.run(["log", "-z", "--reverse", "--first-parent", "--date=raw",
                           "--format=%H%n%an%n%ae%n%ad%n%cn%n%ce%n%cd%n%B", "refs/heads/\(base)", "--", source], in: root, timeout: 600)
        guard log.ok else { return .failure(OutsideRefusal(text: "git log of \(source) failed (\(Worktrees.said(log)))")) }
        var made: [String] = []
        var lastTree = ""
        for entry in log.output.split(separator: "\0", omittingEmptySubsequences: true) {
            let fields = entry.split(separator: "\n", maxSplits: 7, omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 7 else { return .failure(OutsideRefusal(text: "git log of \(source) gave a commit it couldn't read")) }
            let tree = Git.run(["rev-parse", "--verify", "--quiet", "\(fields[0]):\(source)"], in: root).output
            // Gone at this commit (taken out, then back), or no change of its own: nothing to make.
            guard !tree.isEmpty, tree != lastTree else { continue }
            let message = fields.count > 7 ? fields[7].trimmingCharacters(in: .newlines) : ""
            let env = borrow.merging(["GIT_AUTHOR_NAME": fields[1], "GIT_AUTHOR_EMAIL": fields[2], "GIT_AUTHOR_DATE": fields[3],
                                      "GIT_COMMITTER_NAME": fields[4], "GIT_COMMITTER_EMAIL": fields[5], "GIT_COMMITTER_DATE": fields[6]]) { $1 }
            let commit = Git.run(["-c", "commit.gpgsign=false", "commit-tree", tree] + (made.last.map { ["-p", $0] } ?? [])
                                 + ["-m", message.isEmpty ? "(no message)" : message], in: repo.top, env: env)
            guard commit.ok, !commit.output.isEmpty else { return .failure(OutsideRefusal(text: "git commit-tree failed (\(Worktrees.said(commit)))")) }
            // Each step's tree is the source commit's, checked as git made it.
            let madeTree = Git.run(["rev-parse", "--verify", "--quiet", "\(commit.output)^{tree}"], in: repo.top, env: env).output
            guard madeTree == tree else {
                return .failure(OutsideRefusal(text: Self.mismatch + "the commit made for \(fields[0].prefix(8)) has tree \(madeTree.prefix(8)), not \(source)'s \(tree.prefix(8))."))
            }
            made.append(commit.output)
            lastTree = tree
        }
        guard let last = made.last else { return .failure(OutsideRefusal(text: "\(source) has no history on \(base)")) }
        let wanted = Git.run(["rev-parse", "--verify", "--quiet", "refs/heads/\(base):\(source)"], in: root).output
        guard wanted == lastTree else {
            return .failure(OutsideRefusal(text: Self.mismatch + "the history ends at \(source)'s tree \(lastTree.prefix(8)), not at \(base)'s \(wanted.prefix(8))."))
        }
        // Its own copy of every object it holds (packed from a ref of the move's, the project's borrowed), then the
        // branch: never a branch whose objects are the project's.
        let moving = "refs/vibeswitcher-move/records"
        defer { Git.run(["update-ref", "-d", moving], in: repo.top) }
        let held = Git.run(["update-ref", moving, last], in: repo.top, env: borrow)
        let packed = held.ok ? Git.run(["repack", "-a", "-d", "-q"], in: repo.top, env: borrow, timeout: 600) : held
        let alone = packed.ok ? Git.run(["rev-list", "--objects", last], in: repo.top, timeout: 600) : packed
        guard alone.ok else {
            return .failure(OutsideRefusal(text: "its objects couldn't be copied into the records' repository (\(Worktrees.said(alone)))"))
        }
        // Through the landing check, as every move of a branch: records only grow, here from nothing.
        if case .failed(let why) = Worktrees.startBranch(root: repo.top, branch: repo.branch, at: last,
                                                        landing: Worktrees.Landing(route: "records move", records: repo.dir)) {
            return .failure(OutsideRefusal(text: why))
        }
        return .success(made)
    }
}
