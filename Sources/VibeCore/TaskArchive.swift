import Foundation

/// What a task's folder holds beyond the base, saved before the folder goes (a kept task's cleanup): its commits as
/// one self-contained git bundle, its uncommitted files as one tar, and a manifest, under the project's
/// `.vibeswitcher/task-archive/<slug>/<stamp>/`. Design: docs/superpowers/specs/2026-11-29-v2-task-folders-design.md.
/// Nothing here removes a task's folder: `LeadToolset.cleanup` does, only after `write` verified what it wrote and a
/// second `snapshot` equals the first. What this removes is the scratch it made inside its own archive folder.
public enum TaskArchive {
    public struct Failure: Error, Equatable, CustomStringConvertible {
        public var description: String
        public init(_ description: String) { self.description = description }
    }

    /// A ref of one of the task's repositories: `heads/<branch>`, `tags/<tag>`, `head` (a detached HEAD) or `stash`.
    public struct Ref: Codable, Equatable, Sendable {
        public var name: String
        /// What it points at (a tag's own object for an annotated tag).
        public var object: String
        /// The commit it leads to.
        public var commit: String
    }

    /// An uncommitted file, by its path from the worktree's top.
    public struct File: Codable, Equatable, Sendable {
        public var path: String
        /// "modified", "staged", "staged and modified", "untracked" or "unmerged" (`Worktrees.Uncommitted`), or "ignored".
        public var state: String
        /// Listed by git and not on disk: a tracked file that was deleted. Nothing of it goes in the tar.
        public var gone: Bool
        public var bytes: Int64
        public var modified: Double
    }

    /// One of the task's repositories: the worktree (`path` empty) or one nested in it.
    public struct Repository: Codable, Equatable, Sendable {
        public var path: String
        /// The branch HEAD is on; nil: detached (its commit is the ref `head`), or no commit yet.
        public var head: String?
        public var refs: [Ref]
        public var files: [File]
    }

    public struct Snapshot: Codable, Equatable, Sendable {
        public var slug: String
        public var repositories: [Repository]

        public var files: [File] { repositories.flatMap(\.files) }
        /// Each ref as the bundle names it, with what it points at: `refs/r<n>/<name>`.
        public var bundled: [String: String] {
            var all: [String: String] = [:]
            for (index, repository) in repositories.enumerated() {
                for ref in repository.refs { all["refs/r\(index)/\(ref.name)"] = ref.object }
            }
            return all
        }
    }

    /// Folders whose repositories are a build's dependency checkouts, not the task's work: never walked.
    static let buildFolders: Set<String> = [".build", "node_modules"]
    /// How long nothing may have been modified in a folder before it's removed (`recent`).
    public static let quiet: TimeInterval = 300

    // MARK: What the folder holds

    /// What the task's folder holds now. A failure when it can't all be read, or when it holds something this
    /// neither archives nor can judge (`unarchivable`, a ref of the worktree's own, a file git was told not to look
    /// at, a staged version that is in no file): nothing is then archived or removed.
    /// `aside`: the folder once it was moved to the holding place (`holding`), read there.
    public static func snapshot(root: String, slug: String, aside: String? = nil) -> Result<Snapshot, Failure> {
        let top = aside ?? Worktrees.path(root: root, slug: slug)
        let real = { (path: String) in URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
        guard aside != nil || Worktrees.strayFolder(root: root, slug: slug) == nil, FileManager.default.fileExists(atPath: top + "/.git") else {
            return .failure(Failure("\(top) isn't a worktree of this repository"))
        }
        let toplevel = Git.run(["rev-parse", "--show-toplevel"], in: top)
        guard toplevel.ok, real(toplevel.output) == real(top) else {
            return .failure(Failure("\(top) isn't a worktree of this repository" + (toplevel.ok ? "" : " (\(toplevel.error))")))
        }
        if aside == nil, let interrupted = Worktrees.interrupted(root: root, slug: slug) {
            return .failure(Failure("its worktree stopped partway through a \(interrupted.kind.rawValue): finish or abort it first"))
        }
        // The worktree's own git folder (under the project's `.git/worktrees/`): what goes with it.
        let own = Git.run(["rev-parse", "--path-format=absolute", "--git-dir"], in: top)
        guard own.ok, !own.output.isEmpty else { return .failure(Failure("can't find the worktree's git folder (\(own.error))")) }
        if let under = underWay(in: own.output) {
            return .failure(Failure("its worktree stopped partway through a \(under): finish or abort it first"))
        }
        // Every ref the worktree sees is the project's, which stays, but the ones git keeps per worktree.
        let view = Git.run(["for-each-ref", "--format=%(refname)"], in: top)
        guard view.ok else { return .failure(Failure("can't read the worktree's refs (\(view.error))")) }
        if let ref = view.output.split(separator: "\n").map(String.init).first(where: { name in perWorktree.contains { name.hasPrefix($0) } }) {
            return .failure(Failure("the worktree has a ref of its own, \(ref), which goes with its folder and this doesn't archive: finish what made it (a bisect, a rebase) or delete it first"))
        }
        let nested: [String]
        switch self.nested(in: top) {
        case .failure(let failure): return .failure(failure)
        case .success(let found): nested = found
        }
        var repositories: [Repository] = []
        // The worktree: the task's branch, and the branch or commit its HEAD is on when that's another.
        do {
            var refs: [Ref] = []
            let branch = Worktrees.branch(slug)
            let add = { (name: String) -> Failure? in
                let tip = Git.run(["rev-parse", "--verify", "--quiet", "refs/heads/\(name)^{commit}"], in: root)
                guard tip.ok, !tip.output.isEmpty else { return Failure("can't read \(name) (\(tip.error))") }
                refs.append(Ref(name: "heads/\(name)", object: tip.output, commit: tip.output))
                return nil
            }
            if Git.run(["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)"], in: root).ok, let failure = add(branch) { return .failure(failure) }
            var head: String?
            let symbolic = Git.run(["symbolic-ref", "--quiet", "--short", "HEAD"], in: top)
            let commit = Git.run(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], in: top)
            if symbolic.ok, !symbolic.output.isEmpty {
                head = symbolic.output
                if symbolic.output != branch, commit.ok, let failure = add(symbolic.output) { return .failure(failure) }
            } else if commit.ok, !commit.output.isEmpty {
                refs.append(Ref(name: "head", object: commit.output, commit: commit.output))
            } else {
                return .failure(Failure("can't read the worktree's HEAD (\(commit.error))"))
            }
            repositories.append(Repository(path: "", head: head, refs: refs, files: []))
        }
        for path in nested {
            let folder = top + "/" + path
            if let failure = unarchivable(path, in: folder) { return .failure(failure) }
            // Every ref it has, whatever its namespace (notes, a tool's own, its remotes'): all go in the bundle.
            let listed = Git.run(["for-each-ref", "--format=%(refname) %(objectname) %(*objectname)"], in: folder)
            guard listed.ok else { return .failure(Failure("can't read the refs of \(path) (\(listed.error))")) }
            var refs: [Ref] = []
            for line in listed.output.split(separator: "\n") {
                let parts = line.split(separator: " ").map(String.init)
                guard parts.count >= 2, parts[0].hasPrefix("refs/") else { return .failure(Failure("can't read the refs of \(path): \(line)")) }
                let name = String(parts[0].dropFirst("refs/".count))
                // The name a detached HEAD is bundled under.
                guard name.lowercased() != "head" else {
                    return .failure(Failure("\(path) has a ref named \(parts[0]), which this can't tell from its HEAD: rename or delete it first"))
                }
                refs.append(Ref(name: name, object: parts[1], commit: parts.count > 2 ? parts[2] : parts[1]))
            }
            let stash = Git.run(["rev-parse", "--verify", "--quiet", "refs/stash"], in: folder)
            if stash.ok, !stash.output.isEmpty {
                // Only the newest entry is a ref; the ones under it are in its reflog alone, which no bundle carries.
                let entries = Git.run(["log", "-g", "--format=%H", "refs/stash"], in: folder)
                guard entries.ok else { return .failure(Failure("can't read the stash of \(path) (\(entries.error))")) }
                let count = entries.output.split(separator: "\n").count
                guard count <= 1 else {
                    return .failure(Failure("\(path) holds \(count) stash entries, and only the newest can be saved: have the others applied, committed or dropped first"))
                }
            }
            var head: String?
            let symbolic = Git.run(["symbolic-ref", "--quiet", "--short", "HEAD"], in: folder)
            if symbolic.ok, !symbolic.output.isEmpty {
                head = symbolic.output
            } else {
                let commit = Git.run(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], in: folder)
                guard commit.ok, !commit.output.isEmpty else { return .failure(Failure("can't read the HEAD of \(path) (\(commit.error))")) }
                refs.append(Ref(name: "head", object: commit.output, commit: commit.output))
            }
            repositories.append(Repository(path: path, head: head, refs: refs, files: []))
        }
        // Each repository's uncommitted files. A nested repository shows in its parent as one untracked folder.
        let known = Set(nested)
        for index in repositories.indices {
            let path = repositories[index].path
            let folder = path.isEmpty ? top : top + "/" + path
            // A file git was told not to look at shows in no status, whatever was written to it since.
            let flagged = Git.run(["ls-files", "-v", "-z"], in: folder)
            guard flagged.ok else { return .failure(Failure("can't read the index of \(path.isEmpty ? "the worktree" : path) (\(flagged.error))")) }
            for entry in flagged.output.split(separator: "\0", omittingEmptySubsequences: true) {
                guard let tag = entry.first, entry.count > 2 else { continue }
                let file = (path.isEmpty ? "" : path + "/") + entry.dropFirst(2)
                if tag == "S" || tag == "s" {
                    return .failure(Failure("\(file) is marked skip-worktree, so git doesn't say whether it was edited: `git update-index --no-skip-worktree` it (and commit or keep what it holds) first"))
                }
                if tag.isLowercase {
                    return .failure(Failure("\(file) is marked assume-unchanged, so git doesn't say whether it was edited: `git update-index --no-assume-unchanged` it (and commit or keep what it holds) first"))
                }
            }
            let status = Git.run(["status", "--porcelain=v2", "-z", "--untracked-files=all", "--ignored=matching"], in: folder)
            guard status.ok else { return .failure(Failure("can't read the uncommitted files of \(path.isEmpty ? "the worktree" : path) (\(status.error))")) }
            for entry in Worktrees.uncommitted(porcelain: status.output) {
                let inTop = path.isEmpty ? entry.path : path + "/" + entry.path
                // The index holds a version of it that is in no commit and no file: the tar would save the file's alone.
                if entry.state == "staged and modified" || entry.state == "unmerged" {
                    return .failure(Failure("\(inTop) is \(entry.state == "unmerged" ? "unmerged" : "staged and was changed or deleted since"): what is staged is in no commit and no file, "
                                            + "and this doesn't archive it. Commit it, or stage or unstage it whole, first"))
                }
                if entry.path.hasSuffix("/") {
                    guard known.contains(String(inTop.dropLast())) else {
                        return .failure(Failure("\(inTop) is an untracked repository this doesn't archive (inside a build folder, or not a plain clone)"))
                    }
                    continue
                }
                var info = stat()
                guard lstat(top + "/" + inTop, &info) == 0 else {
                    // git's output comes trimmed: a name ending in white space, last in the list, would read as gone.
                    let parent = ((top + "/" + inTop) as NSString).deletingLastPathComponent, name = (inTop as NSString).lastPathComponent
                    let alike = ((try? FileManager.default.contentsOfDirectory(atPath: parent)) ?? [])
                        .contains { $0 != name && $0.trimmingCharacters(in: .whitespacesAndNewlines) == name }
                    guard entry.state != "untracked", !alike else { return .failure(Failure("can't read the uncommitted file \(inTop)")) }
                    repositories[index].files.append(File(path: inTop, state: entry.state, gone: true, bytes: 0, modified: 0))
                    continue
                }
                if info.st_mode & S_IFMT == S_IFDIR {
                    guard known.contains(inTop) else { return .failure(Failure("\(inTop) is a changed submodule: this doesn't archive it")) }
                    // What git tracks there (a file, a link) was replaced by a clone: a restore would check that out
                    // first, and the clone can't be made over it.
                    return .failure(Failure("\(inTop) is tracked as a file or a link, and is a repository now: this doesn't archive it. Move the repository, or commit the change, first"))
                }
                repositories[index].files.append(File(path: inTop, state: entry.state, gone: false, bytes: Int64(info.st_size),
                                                      modified: Self.modified(info)))
            }
            // What git ignores is the task's too, outside the build folders and the nested repositories: a .env, a
            // local settings file, a log beside a clone.
            for entry in status.output.split(separator: "\0", omittingEmptySubsequences: true) where entry.hasPrefix("! ") {
                let listed = String(entry.dropFirst(2))
                let inTop = path.isEmpty ? listed : path + "/" + listed
                switch ignored(under: inTop.hasSuffix("/") ? String(inTop.dropLast()) : inTop, top: top, nested: known) {
                case .failure(let failure): return .failure(failure)
                case .success(let found): repositories[index].files += found
                }
            }
            // A rename lists both names, a file staged and deleted twice: once each.
            var seen: Set<String> = []
            repositories[index].files = repositories[index].files.filter { seen.insert($0.path).inserted }.sorted { $0.path < $1.path }
        }
        return .success(Snapshot(slug: slug, repositories: repositories))
    }

    /// The ignored files at `path` (from the worktree's top) and under it: not in a build folder, a git folder or a
    /// nested repository (those are read as repositories). Links aren't followed.
    static func ignored(under path: String, top: String, nested: Set<String>) -> Result<[File], Failure> {
        let name = (path as NSString).lastPathComponent
        guard !buildFolders.contains(name), name != ".git", !nested.contains(path),
              !path.split(separator: "/").contains(where: { buildFolders.contains(String($0)) }) else { return .success([]) }
        var info = stat()
        guard lstat(top + "/" + path, &info) == 0 else { return .failure(Failure("can't read the ignored file \(path)")) }
        guard info.st_mode & S_IFMT == S_IFDIR else {
            return .success([File(path: path, state: "ignored", gone: false, bytes: Int64(info.st_size), modified: modified(info))])
        }
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: top + "/" + path) } catch {
            return .failure(Failure("can't read \(path) (\(error.localizedDescription))"))
        }
        var found: [File] = []
        for name in names.sorted() {
            switch ignored(under: path + "/" + name, top: top, nested: nested) {
            case .failure(let failure): return .failure(failure)
            case .success(let files): found += files
            }
        }
        return .success(found)
    }

    private static func modified(_ info: stat) -> Double {
        let at = Platform.Files.modified(info)
        return Double(at.tv_sec) + Double(at.tv_nsec) / 1e9
    }

    /// Refs git keeps per worktree (in its own git folder, which goes with it), not in the repository.
    static let perWorktree = ["refs/bisect/", "refs/worktree/", "refs/rewritten/"]

    /// What a git folder shows is under way there (a merge, a rebase, a bisect), if anything.
    static func underWay(in git: String) -> String? {
        let marks = [("MERGE_HEAD", "merge"), ("CHERRY_PICK_HEAD", "cherry-pick"), ("REVERT_HEAD", "revert"), ("rebase-merge", "rebase"),
                     ("rebase-apply", "rebase"), ("BISECT_LOG", "bisect")]
        var info = stat()
        return marks.first { lstat(git + "/" + $0.0, &info) == 0 }?.1
    }

    /// Why a nested repository's own git folder holds more than its refs and files, which is all this saves: linked
    /// worktrees of its own (their HEADs and indexes are theirs), Git LFS objects, something under way.
    static func unarchivable(_ path: String, in folder: String) -> Failure? {
        let git = folder + "/.git"
        if let names = try? FileManager.default.contentsOfDirectory(atPath: git + "/worktrees"), !names.isEmpty {
            return Failure("\(path) has worktrees of its own (\(names.sorted().prefix(3).joined(separator: ", "))), whose commits and files this doesn't archive: remove them (`git worktree remove`, then `git worktree prune`) first")
        }
        if let stored = FileManager.default.enumerator(atPath: git + "/lfs/objects") {
            for case let name as String in stored {
                var info = stat()
                if lstat(git + "/lfs/objects/" + name, &info) == 0, info.st_mode & S_IFMT != S_IFDIR {
                    return Failure("\(path) holds Git LFS objects of its own (.git/lfs/objects), which no bundle carries: push them (`git lfs push --all`) and `git lfs prune`, or move the clone out, first")
                }
            }
        }
        if let under = underWay(in: git) {
            return Failure("\(path) stopped partway through a \(under): finish or abort it first")
        }
        return nil
    }

    /// The repositories nested in `top` (folders holding a `.git` folder), by their path from it, parents first.
    /// Links aren't followed, and build folders (`buildFolders`) aren't walked. A failure for a folder that can't be
    /// read, or a `.git` that is a file (a worktree or submodule of a repository elsewhere: its branches aren't here).
    static func nested(in top: String) -> Result<[String], Failure> {
        var found: [String] = []
        var failure: Failure?
        func walk(_ relative: String) {
            guard failure == nil else { return }
            let folder = relative.isEmpty ? top : top + "/" + relative
            let names: [String]
            do { names = try FileManager.default.contentsOfDirectory(atPath: folder).sorted() } catch {
                failure = Failure("can't read \(folder) (\(error.localizedDescription))")
                return
            }
            for name in names where name != ".git" && !buildFolders.contains(name) {
                let child = relative.isEmpty ? name : relative + "/" + name
                var info = stat()
                guard lstat(top + "/" + child, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { continue }
                var git = stat()
                if lstat(top + "/" + child + "/.git", &git) == 0 {
                    guard git.st_mode & S_IFMT == S_IFDIR else {
                        failure = Failure("\(child) is a worktree or submodule of a repository elsewhere: this doesn't archive it")
                        return
                    }
                    found.append(child)
                }
                walk(child)
            }
        }
        walk("")
        if let failure { return .failure(failure) }
        return .success(found)
    }

    /// A repository's git folder: `.git`, or where a worktree's `.git` file says.
    static func gitFolder(of folder: String) -> String {
        let git = folder + "/.git"
        guard let text = try? String(contentsOfFile: git, encoding: .utf8), text.hasPrefix("gitdir:") else { return git }
        let named = text.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
        return named.hasPrefix("/") ? named : folder + "/" + named
    }

    /// What was last modified in the task's folder within `quiet` of `now`, if anything: a repository's folder, its
    /// git folder's HEAD, index or logs/HEAD (a commit, a checkout, an add), or an uncommitted file. By modification
    /// time alone: no other process is looked at.
    public static func recent(_ snapshot: Snapshot, root: String, now: Date, quiet: TimeInterval = quiet) -> (path: String, ago: TimeInterval)? {
        let top = Worktrees.path(root: root, slug: snapshot.slug)
        var newest: (path: String, at: Double)?
        let look = { (path: String, shown: String) in
            var info = stat()
            guard lstat(path, &info) == 0 else { return }
            let at = modified(info)
            if at > (newest?.at ?? 0) { newest = (shown, at) }
        }
        for repository in snapshot.repositories {
            let folder = repository.path.isEmpty ? top : top + "/" + repository.path
            let shown = repository.path.isEmpty ? "the worktree" : repository.path
            look(folder, shown)
            let git = gitFolder(of: folder)
            for name in ["HEAD", "index", "logs/HEAD"] { look(git + "/" + name, "\(shown)'s git folder (\(name))") }
            for file in repository.files where !file.gone { look(top + "/" + file.path, file.path) }
        }
        guard let newest else { return nil }
        let ago = now.timeIntervalSince1970 - newest.at
        return ago < quiet ? (newest.path, max(0, ago)) : nil
    }

    // MARK: Contained in a target

    public struct Containment: Equatable, Sendable {
        /// Each commit a target holds, with that target.
        public var held: [String: String]
        /// The refs no target holds: "agent/a at 1a2b3c4d", "clone's heads/v2-x at …".
        public var loose: [String]
    }

    /// Which of the snapshot's commits `targets` (branches of the project's repository) hold. A commit the project's
    /// repository doesn't have is in none of its branches.
    public static func containment(_ snapshot: Snapshot, root: String, targets: [String]) -> Containment {
        let targets = targets.filter { Git.run(["rev-parse", "--verify", "--quiet", "refs/heads/\($0)^{commit}"], in: root).ok }
        var result = Containment(held: [:], loose: [])
        var checked: [String: String?] = [:]
        for repository in snapshot.repositories {
            for ref in repository.refs {
                let target: String?
                if let known = checked[ref.commit] { target = known } else {
                    let here = Git.run(["cat-file", "-e", "\(ref.commit)^{commit}"], in: root).ok
                    target = here ? targets.first { Git.run(["merge-base", "--is-ancestor", ref.commit, "refs/heads/\($0)"], in: root).ok } : nil
                    checked[ref.commit] = .some(target)
                }
                if let target { result.held[ref.commit] = target } else {
                    let name = ref.name.hasPrefix("heads/") ? String(ref.name.dropFirst("heads/".count)) : ref.name
                    result.loose.append((repository.path.isEmpty ? "" : "\(repository.path)'s ") + "\(name) at \(ref.commit.prefix(8))")
                }
            }
        }
        return result
    }

    // MARK: Writing and verifying

    public struct Manifest: Codable, Equatable, Sendable {
        public var version = 1
        public var task: String
        public var at: Double
        public var snapshot: Snapshot
        /// The bundle's file here; nil: the task had no commit.
        public var bundle: String?
        /// The tar's file here; nil: no uncommitted file.
        public var files: String?
        public var restore: String
    }

    public struct Archive: Equatable, Sendable {
        public var folder: URL
        public var manifest: Manifest
        public var bundleBytes: Int64

        public var refs: Int { manifest.snapshot.bundled.count }
        public var saved: [File] { manifest.snapshot.files.filter { !$0.gone } }

        /// "3 refs in <folder>/branches.bundle (18 MB, verified) and 2 uncommitted files in <folder>/uncommitted.tar.gz".
        public var text: String {
            var parts: [String] = []
            if let bundle = manifest.bundle {
                parts.append("\(refs) ref\(refs == 1 ? "" : "s") in \(folder.appendingPathComponent(bundle).path) (\(DiskSpace.text(bundleBytes)), verified)")
            }
            if let files = manifest.files {
                let named = saved.prefix(5).map(\.path).joined(separator: ", ") + (saved.count > 5 ? " and \(saved.count - 5) more" : "")
                parts.append("\(saved.count) uncommitted file\(saved.count == 1 ? "" : "s") in \(folder.appendingPathComponent(files).path) (\(named))")
            }
            let gone = manifest.snapshot.files.filter(\.gone)
            if !gone.isEmpty { parts.append("\(gone.count) deleted file\(gone.count == 1 ? "" : "s") noted in its manifest") }
            return parts.joined(separator: ", ")
        }
    }

    /// Where a project's archives are, and a task's.
    public static func folder(root: String) -> URL { URL(fileURLWithPath: root).appendingPathComponent(".vibeswitcher/task-archive", isDirectory: true) }
    public static func folder(root: String, slug: String) -> URL { folder(root: root).appendingPathComponent(slug, isDirectory: true) }

    /// Where a task's folder waits between its last look and its deletion (`LeadToolset.removeKeptFolder`): beside
    /// the archive and the worktrees, on their volume and as deep as they are, so one rename moves it.
    public static func holding(root: String) -> URL { URL(fileURLWithPath: root).appendingPathComponent(".vibeswitcher/task-holding", isDirectory: true) }

    static func stamp(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "yyyyMMdd-HHmmss"
        return format.string(from: date)
    }

    static let bundleName = "branches.bundle", filesName = "uncommitted.tar.gz", manifestName = "manifest.json"
    static let fileProtocol = ["-c", "protocol.file.allow=always"]
    static var tar: String { ["/usr/bin/tar", "/bin/tar"].first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/tar" }

    /// Saves what `snapshot` lists into a new archive folder and verifies it: the bundle by `git bundle verify` and by
    /// fetching it into an empty repository, where every ref must be at its object; the tar by unpacking it and
    /// comparing each file with the folder's. Its manifest is written last: an archive without one isn't one, and a
    /// failed one is marked (`failed.txt`). `written`: a test's seam, called between the writing and the verifying.
    public static func write(root: String, snapshot: Snapshot, now: Date = Date(), written: ((URL) -> Void)? = nil) -> Result<Archive, Failure> {
        let top = Worktrees.path(root: root, slug: snapshot.slug)
        let files = FileManager.default
        var folder = self.folder(root: root, slug: snapshot.slug).appendingPathComponent(stamp(now), isDirectory: true)
        var again = 2
        while files.fileExists(atPath: folder.path) {
            folder = self.folder(root: root, slug: snapshot.slug).appendingPathComponent("\(stamp(now))-\(again)", isDirectory: true)
            again += 1
        }
        do { try VibePaths.ensurePrivate(folder) } catch {
            return .failure(Failure("can't make \(folder.path) (\(error.localizedDescription))"))
        }
        let scratch = ["gather", "check", "check-files", "files.list"].map { folder.appendingPathComponent($0) }
        defer { for url in scratch { try? files.removeItem(at: url) } }
        func failed(_ what: String) -> Result<Archive, Failure> {
            try? VibePaths.writePrivate(Data((what + "\n").utf8), to: folder.appendingPathComponent("failed.txt"))
            return .failure(Failure(what + " (what was written is in \(folder.path), marked failed)"))
        }
        let expected = snapshot.bundled
        var manifest = Manifest(task: snapshot.slug, at: now.timeIntervalSince1970, snapshot: snapshot, bundle: nil, files: nil,
                                restore: "restore_task(\(snapshot.slug)); or by hand, in any clone: git fetch <this folder>/\(bundleName) 'refs/*:refs/restored/*', "
                                    + "and tar -xzf <this folder>/\(filesName) for the uncommitted files")
        var bundleBytes: Int64 = 0
        if !expected.isEmpty {
            let gather = scratch[0].path, check = scratch[1].path
            let bundle = folder.appendingPathComponent(bundleName).path
            // Plain repositories, not bare ones: the guard's git runs only where a `.git` says which repository it's in.
            for bare in [gather, check] {
                let made = Git.run(["init", "-q", bare], in: folder.path)
                guard made.ok else { return failed("couldn't make a scratch repository (\(made.error))") }
            }
            let fetch = fileProtocol + ["fetch", "-q", "--no-tags", "--no-write-fetch-head", "--no-auto-maintenance"]
            for (index, repository) in snapshot.repositories.enumerated() where !repository.refs.isEmpty {
                let into = "refs/r\(index)/"
                var pulls: [(from: String, specs: [String])] = []
                if repository.path.isEmpty {
                    let heads = repository.refs.filter { $0.name != "head" }.map { "+refs/\($0.name):\(into)\($0.name)" }
                    if !heads.isEmpty { pulls.append((root, heads)) }
                    if repository.refs.contains(where: { $0.name == "head" }) { pulls.append((top, ["+HEAD:\(into)head"])) }
                } else {
                    // Every ref it has: what comes is compared, ref for ref, with what the snapshot listed.
                    var specs: [String] = []
                    if repository.refs.contains(where: { $0.name != "head" }) { specs.append("+refs/*:\(into)*") }
                    if repository.refs.contains(where: { $0.name == "head" }) { specs.append("+HEAD:\(into)head") }
                    pulls.append((top + "/" + repository.path, specs))
                }
                for pull in pulls {
                    let fetched = Git.run(fetch + [pull.from] + pull.specs, in: gather, timeout: 900)
                    guard fetched.ok else { return failed("couldn't read the commits of \(repository.path.isEmpty ? "the worktree" : repository.path) (\(fetched.error))") }
                }
            }
            let made = Git.run(["bundle", "create", "-q", bundle, "--all"], in: gather, timeout: 900)
            guard made.ok else { return failed("git bundle create failed (\(made.error))") }
            written?(folder)
            let verified = Git.run(["bundle", "verify", "-q", bundle], in: gather, timeout: 900)
            guard verified.ok else { return failed("the bundle didn't verify (\(verified.error))") }
            let unpacked = Git.run(fileProtocol + ["fetch", "-q", "--no-tags", "--no-write-fetch-head", "--no-auto-maintenance", bundle, "+refs/*:refs/*"],
                                   in: check, timeout: 900)
            guard unpacked.ok else { return failed("the bundle didn't unpack into an empty repository (\(unpacked.error))") }
            let listed = Git.run(["for-each-ref", "--format=%(refname) %(objectname)"], in: check)
            guard listed.ok else { return failed("the unpacked bundle couldn't be read (\(listed.error))") }
            var held: [String: String] = [:]
            for line in listed.output.split(separator: "\n") {
                let parts = line.split(separator: " ").map(String.init)
                if parts.count == 2 { held[parts[0]] = parts[1] }
            }
            guard held == expected else {
                let missing = expected.filter { held[$0.key] != $0.value }.keys.sorted()
                let extra = held.filter { expected[$0.key] != $0.value }.keys.sorted()
                return failed("the bundle doesn't hold the task's refs as they are"
                              + (missing.isEmpty ? "" : ": missing or elsewhere \(missing.prefix(5).joined(separator: ", "))")
                              + (extra.isEmpty ? "" : "; not the task's \(extra.prefix(5).joined(separator: ", "))"))
            }
            manifest.bundle = bundleName
            bundleBytes = ((try? files.attributesOfItem(atPath: bundle))?[.size] as? NSNumber)?.int64Value ?? 0
        }
        let saved = snapshot.files.filter { !$0.gone }
        if !saved.isEmpty {
            let list = scratch[3], check = scratch[2], packed = folder.appendingPathComponent(filesName)
            // "./" before each: no name reads as an option, and none is bsdtar's "-C".
            do { try VibePaths.writePrivate(Data(saved.map { "./" + $0.path + "\0" }.joined().utf8), to: list) } catch {
                return failed("couldn't write the list of files (\(error.localizedDescription))")
            }
            let made = Shell.run(executable: tar, args: ["-czf", packed.path, "-C", top, "--null", "-T", list.path], in: folder.path, timeout: 900)
            guard made.ok else { return failed("tar failed (\(made.error))") }
            written?(folder)
            do { try VibePaths.ensurePrivate(check) } catch {
                return failed("couldn't make a scratch folder (\(error.localizedDescription))")
            }
            let unpacked = Shell.run(executable: tar, args: ["-xzf", packed.path, "-C", check.path], in: folder.path, timeout: 900)
            guard unpacked.ok else { return failed("the tar didn't unpack (\(unpacked.error))") }
            for file in saved {
                guard same(top + "/" + file.path, check.path + "/" + file.path) else {
                    return failed("the tar's \(file.path) isn't the folder's")
                }
            }
            manifest.files = filesName
        }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try VibePaths.writePrivate(try encoder.encode(manifest), to: folder.appendingPathComponent(manifestName))
        } catch {
            return failed("couldn't write the manifest (\(error.localizedDescription))")
        }
        return .success(Archive(folder: folder, manifest: manifest, bundleBytes: bundleBytes))
    }

    /// Two files are the same: both links to the same place, or both plain files with the same bytes.
    static func same(_ a: String, _ b: String) -> Bool {
        var first = stat(), second = stat()
        guard lstat(a, &first) == 0, lstat(b, &second) == 0, first.st_mode & S_IFMT == second.st_mode & S_IFMT else { return false }
        if first.st_mode & S_IFMT == S_IFLNK {
            let files = FileManager.default
            guard let one = try? files.destinationOfSymbolicLink(atPath: a), let other = try? files.destinationOfSymbolicLink(atPath: b) else { return false }
            return one == other
        }
        guard first.st_mode & S_IFMT == S_IFREG, first.st_size == second.st_size else { return false }
        return FileManager.default.contentsEqual(atPath: a, andPath: b)
    }

    // MARK: Restoring

    /// The task's latest archive: the newest folder holding a manifest.
    public static func latest(root: String, slug: String) -> (folder: URL, manifest: Manifest)? {
        let folder = self.folder(root: root, slug: slug)
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted().reversed()
        for name in names {
            let url = folder.appendingPathComponent(name, isDirectory: true)
            guard let data = try? Data(contentsOf: url.appendingPathComponent(manifestName)),
                  let manifest = try? JSONDecoder().decode(Manifest.self, from: data), manifest.task == slug else { continue }
            return (url, manifest)
        }
        return nil
    }

    public struct Restored: Equatable, Sendable {
        public var folder: URL
        public var worktree: String
        public var head: String
        public var repositories: Int
        public var files: Int
        /// What isn't as it was archived, if anything.
        public var differences: [String]
    }

    /// A path of the manifest's is one inside the worktree: relative, with no `..`.
    static func inside(_ path: String) -> Bool {
        !path.hasPrefix("/") && !path.split(separator: "/", omittingEmptySubsequences: false).contains { $0 == ".." || $0 == "." || $0.isEmpty }
    }

    /// The first component of `path` (from `top`) that is there and isn't a folder: a link, or a file. nil when each
    /// one that exists is a folder, or `path` is empty.
    static func link(in path: String, under top: String) -> String? {
        var walked = ""
        for part in path.split(separator: "/") {
            walked += (walked.isEmpty ? "" : "/") + part
            var info = stat()
            guard lstat(top + "/" + walked, &info) == 0 else { return nil }
            guard info.st_mode & S_IFMT == S_IFDIR else { return walked }
        }
        return nil
    }

    /// Puts the task's folder back from its latest archive: `agent/<slug>` at its commit, the worktree on it, each
    /// nested repository with its branches and HEAD, the uncommitted files over them, the deleted ones deleted.
    /// Refused, nothing changed, when something is at the worktree's path or the branch is there at another commit.
    public static func restore(root: String, slug: String) throws -> Restored {
        guard let (folder, manifest) = latest(root: root, slug: slug) else {
            throw Failure("there's no archive of \(slug) under \(self.folder(root: root).path)")
        }
        let snapshot = manifest.snapshot
        let top = Worktrees.path(root: root, slug: slug)
        let files = FileManager.default
        var info = stat()
        guard lstat(top, &info) != 0 else { throw Failure("\(top) is there: nothing was restored over it") }
        guard let worktree = snapshot.repositories.first, worktree.path.isEmpty,
              snapshot.repositories.dropFirst().allSatisfy({ inside($0.path) }), snapshot.files.allSatisfy({ inside($0.path) }) else {
            throw Failure("the manifest in \(folder.path) isn't one this wrote")
        }
        let bundle = manifest.bundle.map { folder.appendingPathComponent($0).path }
        let fetch = fileProtocol + ["fetch", "-q", "--no-tags", "--no-write-fetch-head", "--no-auto-maintenance", "--update-head-ok"]
        // The project's repository: the task's branch (and the other branch its HEAD was on), only where it's missing.
        let branch = Worktrees.branch(slug)
        var missing: [Ref] = []
        for ref in worktree.refs where ref.name.hasPrefix("heads/") {
            let name = String(ref.name.dropFirst("heads/".count))
            let now = Git.run(["rev-parse", "--verify", "--quiet", "refs/heads/\(name)"], in: root)
            if now.ok, !now.output.isEmpty {
                guard now.output == ref.object else {
                    throw Failure("\(name) is at \(now.output.prefix(8)), not at \(ref.object.prefix(8)) as archived: nothing was restored")
                }
            } else {
                missing.append(ref)
            }
        }
        if !missing.isEmpty {
            guard let bundle else { throw Failure("the archive in \(folder.path) holds no bundle") }
            let fetched = Git.run(fetch + [bundle] + missing.map { "refs/r0/\($0.name):refs/\($0.name)" }, in: root, timeout: 900)
            guard fetched.ok else { throw Failure("couldn't take \(branch) from \(bundle) (\(fetched.error))") }
        }
        var differences: [String] = []
        let onto: [String]
        if let head = worktree.head, worktree.refs.contains(where: { $0.name == "heads/\(head)" }) {
            onto = [top, head]
        } else if let detached = worktree.refs.first(where: { $0.name == "head" }) {
            if let bundle {
                let kept = "refs/heads/restored/\(slug)/head"
                _ = Git.run(fetch + [bundle, "+refs/r0/head:\(kept)"], in: root, timeout: 900)
            }
            onto = ["--detach", top, detached.object]
        } else {
            throw Failure("the manifest in \(folder.path) names no commit for the worktree")
        }
        try BoardStore(root: root).ensureExcluded()
        let added = Git.run(["worktree", "add", "-q"] + onto, in: root, timeout: 900)
        guard added.ok else { throw Failure("git worktree add failed (\(added.error))") }
        let back = "\(top) and its branch are back, without what follows that in the archive"
        // Each nested repository, parents first.
        for (index, repository) in snapshot.repositories.enumerated().dropFirst() {
            let path = top + "/" + repository.path
            // Never through a link (one the checkout just made, where the manifest says a clone was): git would
            // run, and reset, in whatever it leads to.
            if let link = link(in: repository.path, under: top) {
                throw Failure("\(link) in the worktree is a link or a file, where the archive has the repository \(repository.path): nothing is made through it. \(back)")
            }
            // git makes the folders down to it.
            let made = Git.run(["init", "-q", path], in: top)
            guard made.ok else { throw Failure("git init failed in \(path) (\(made.error))") }
            let from = "refs/r\(index)/"
            if !repository.refs.isEmpty {
                guard let bundle else { throw Failure("the archive in \(folder.path) holds no bundle") }
                // Every ref as it was; its detached HEAD comes as refs/head, which goes once HEAD is on its commit.
                let fetched = Git.run(fetch + [bundle, "+\(from)*:refs/*"], in: path, timeout: 900)
                guard fetched.ok else { throw Failure("couldn't take \(repository.path)'s refs from \(bundle) (\(fetched.error))") }
                // The stash as `git stash` keeps it: with its reflog entry, which a fetched ref doesn't get.
                if let stash = repository.refs.first(where: { $0.name == "stash" }) {
                    let subject = Git.run(["log", "-1", "--format=%s", stash.object], in: path).output
                    let dropped = Git.run(["update-ref", "-d", "refs/stash"], in: path)
                    let stored = Git.run(["stash", "store", "-m", subject.isEmpty ? "restored stash" : subject, stash.object], in: path)
                    guard dropped.ok, stored.ok else { throw Failure("couldn't put back the stash of \(repository.path) (\(dropped.error)\(stored.error))") }
                }
            }
            if let head = repository.head {
                let pointed = Git.run(["symbolic-ref", "HEAD", "refs/heads/\(head)"], in: path)
                guard pointed.ok else { throw Failure("couldn't put \(repository.path) on \(head) (\(pointed.error))") }
                if repository.refs.contains(where: { $0.name == "heads/\(head)" }) {
                    let reset = Git.run(["reset", "-q", "--hard"], in: path, timeout: 900)
                    guard reset.ok else { throw Failure("couldn't check out \(head) in \(repository.path) (\(reset.error))") }
                }
            } else if let detached = repository.refs.first(where: { $0.name == "head" }) {
                let out = Git.run(["checkout", "-q", "--detach", detached.object], in: path, timeout: 900)
                guard out.ok else { throw Failure("couldn't check out \(detached.object.prefix(8)) in \(repository.path) (\(out.error))") }
            }
            if repository.refs.contains(where: { $0.name == "head" }) { _ = Git.run(["update-ref", "-d", "refs/head"], in: path) }
        }
        // The files, likewise never through a link: each one's folders are folders, and a link where a file goes
        // is replaced, not followed.
        for file in snapshot.files {
            if let link = link(in: (file.path as NSString).deletingLastPathComponent, under: top) {
                throw Failure("\(link) in the worktree is a link or a file, where the archive has the folder of \(file.path): nothing is written through it. \(back)")
            }
            var entry = stat()
            if !file.gone, lstat(top + "/" + file.path, &entry) == 0, entry.st_mode & S_IFMT == S_IFLNK { unlink(top + "/" + file.path) }
        }
        // The uncommitted files over them, and the deleted ones deleted (only plain files inside the new worktree).
        if let packed = manifest.files {
            let unpacked = Shell.run(executable: tar, args: ["-xzf", folder.appendingPathComponent(packed).path, "-C", top], in: top, timeout: 900)
            guard unpacked.ok else { throw Failure("the uncommitted files didn't unpack (\(unpacked.error)); the branches are back") }
        }
        for file in snapshot.files where file.gone {
            var entry = stat()
            if lstat(top + "/" + file.path, &entry) == 0, [S_IFREG, S_IFLNK].contains(entry.st_mode & S_IFMT) { unlink(top + "/" + file.path) }
        }
        // What's there now against what was archived: the refs, and which files are uncommitted.
        switch self.snapshot(root: root, slug: slug) {
        case .failure(let failure): differences.append("the restored folder couldn't be read back (\(failure.description))")
        case .success(let now):
            // What came back beside them (a detached HEAD's commit as the branch archived-head too) isn't a difference.
            let was = snapshot.bundled, held = now.bundled
            let off = was.keys.filter { was[$0] != held[$0] }.sorted()
            if !off.isEmpty { differences.append("refs that aren't as archived: \(off.prefix(5).joined(separator: ", "))") }
            let before = Set(snapshot.files.map(\.path)), after = Set(now.files.map(\.path))
            if before != after {
                differences.append("uncommitted files that aren't as archived: \(before.symmetricDifference(after).sorted().prefix(5).joined(separator: ", "))")
            }
        }
        let head = Git.run(["rev-parse", "HEAD"], in: top).output
        return Restored(folder: folder, worktree: top, head: head, repositories: snapshot.repositories.count,
                        files: snapshot.files.filter { !$0.gone }.count, differences: differences)
    }
}
