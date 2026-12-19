import Foundation
import VibeCore

/// The project allow-list as the node's server reads and adds to it (2026-11-29): the host's `ProjectAllowList`
/// (Sources/VibeHost/V2/ProjectAllowList.swift) stays what decides a spawn; this is the node's own reading of the same
/// file, so a lead's start says "not on the allow-list" first, with the terminal's command (F7: it came at the third
/// attempt, after the first look's and the repository's refusals), and a terminal's `lead --allow` adds the line.
///
/// Only the user's node on Linux has a list (`file`, set by `ServerStart`); the Mac and every scratch node have none
/// (nil: every folder allowed here, as the host allows).
///
/// **What the node adds, fail closed** (`addRefusal`), in a terminal's `lead --allow` only (a page's start shows that
/// command; a page's add returns with the passkey, S13): the folder resolved
/// (`realpath`), absolute, inside the account's home and not the home itself; a line the host's own parser
/// (`AllowListText`) reads back as exactly that folder (no line break, control character, `#`, or space at either end);
/// not at, inside or above a folder of the node's or the agents' setup (`protectedFolders`) or anything the config seal
/// watches; a repository's top as git itself says (its own `.git` folder: never a worktree, a bare repository, a folder
/// inside one, or an empty `.git` folder). One line appended, nothing removed or rewritten; the file a regular file or
/// absent (then made, 0600), at most the host's 64 KiB after the add. The node's write is sealed as its own
/// (`LeadVault.appWrite`), so it holds nothing; a hand edit still holds as before.
///
/// *Not yet:* the seal of the node's write samples the file before and after it, so another writer's bytes in between
/// would be sealed as the node's (the review's finding 2; the vault would have to authorize the exact transformation:
/// a follow-up, S13), and the host follows a listed folder later swapped for a link (S11's T25). Both are why a page
/// doesn't add (the independent review of 2026-11-29, round 2, judged this terminal writer).
///
/// *Doesn't promise:* the host reads worktrees as allowed too (`ProjectAllowList.isWorktree`); this reading doesn't, so a
/// lead's start in a worktree (`Requests.inWorktree`) asks nothing of it and leaves the host to judge, as before.
public enum NodeAllowList {
    /// Where the node's list is under the account's home (`ProjectAllowList.nodeListFile`).
    public static let relative = ".vibeswitcher/v2/projects"

    /// The list of a server at `root` for `accountHome`: the user's node on Linux only.
    public static func file(root: URL, accountHome: String) -> URL? {
        guard !Platform.CodeIdentity.isAvailable, NodeFolders.isUsersRoot(root, accountHome: accountHome) else { return nil }
        return URL(fileURLWithPath: accountHome, isDirectory: true).appendingPathComponent(relative)
    }

    /// The folders under the home a line may never be at, inside or above.
    static let protectedFolders = [".vibeswitcher", ".claude", ".codex", ".config", ".local", ".ssh", ".gnupg"]

    /// The repositories `list` names, resolved, as the host reads them (absolute lines; blank, `#` and missing ones
    /// skipped); nil when the file is missing or isn't a regular file.
    static func entries(_ list: URL) -> [String]? {
        guard let text = regular(list.path) else { return nil }
        return AllowListText.entries(in: text, resolve: realPath)
    }

    /// Whether the node reads `folder` as allowed: no list (nil), or resolved it is an entry or inside one. `toBeMade`: a
    /// folder not made yet (`project.new`'s, judged before it makes anything), read as it will be (`resolved`).
    public static func allows(_ folder: String, list: URL?, toBeMade: Bool = false) -> Bool {
        guard let list else { return true }
        guard let resolved = resolved(folder, toBeMade: toBeMade), let entries = entries(list) else { return false }
        return entries.contains { resolved == $0 || isInside(resolved, $0) }
    }

    /// `folder` resolved (`realpath`); for one not made yet (`toBeMade`, while it isn't there) its deepest level that is
    /// there resolved and the rest as written: the folder it will be once made (a level made new is no link). Nil when it
    /// can't be: not a full path, or (to be made) a `.` or `..` in it.
    static func resolved(_ folder: String, toBeMade: Bool) -> String? {
        if let real = realPath(folder) { return real }
        guard toBeMade, folder.hasPrefix("/") else { return nil }
        var there = folder.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !there.contains(where: { $0 == "." || $0 == ".." }) else { return nil }
        var rest: [String] = []
        while let last = there.last, realPath("/" + there.joined(separator: "/")) == nil {
            rest.insert(last, at: 0)
            there.removeLast()
        }
        guard let base = realPath("/" + there.joined(separator: "/")) else { return nil }
        return rest.reduce(base) { $0 == "/" ? "/" + $1 : $0 + "/" + $1 }
    }

    /// Why the node won't add `folder` to the list, in words; nil when it may. `assumingRepository`: judged before its
    /// repository is made (the offer of a folder in none), so git isn't asked; the add itself always asks it. `toBeMade`:
    /// a folder not made yet (`project.new`'s), read as it will be (`resolved`), its repository assumed.
    public static func addRefusal(_ folder: String, home: String, scratch: URL, assumingRepository: Bool = false, toBeMade: Bool = false) -> String? {
        guard folder.hasPrefix("/"), let resolved = resolved(folder, toBeMade: toBeMade) else {
            return "\(ConfigSeal.inert(folder, limit: 200)) isn't a folder on this node"
        }
        guard let ownHome = realPath(home) else { return "the node's home can't be read" }
        guard resolved != ownHome, isInside(resolved, ownHome) else {
            return "only a project folder inside your home is added, never the home itself or a folder outside it"
        }
        // A folder to be made reads back as itself: `realpath` can't find it yet.
        if let why = AllowListText.lineRefusal(resolved, resolve: { toBeMade && $0 == resolved ? $0 : realPath($0) }) {
            return "\(ConfigSeal.inert(shown(resolved, home: ownHome), limit: 200)) can't be a line of the allow-list: \(why)"
        }
        if let why = destinationRefusal(resolved, ownHome: ownHome) { return why }
        if !assumingRepository, !toBeMade, let why = repositoryTopRefusal(resolved, ownHome: ownHome, home: home, scratch: scratch) { return why }
        return nil
    }

    /// Why `resolved` is a place no project goes (at, inside or above a folder of the node's or the agents' setup, or
    /// anything the config seal watches), or nil. Asked before anything is made there (the review's finding 3: a
    /// repository was made, then the add refused).
    static func destinationRefusal(_ resolved: String, ownHome: String) -> String? {
        let guarded = protectedFolders.map { ownHome + "/" + $0 } + ConfigSeal.homeWatched(home: ownHome).map(\.path).filter { !$0.isEmpty }
        guard let near = guarded.first(where: { resolved == $0 || isInside(resolved, $0) || isInside($0, resolved) }) else { return nil }
        return "\(ConfigSeal.inert(shown(resolved, home: ownHome), limit: 200)) holds or is inside the node's or the agents' own setup (\(shown(near, home: ownHome))): add it by hand if you mean it"
    }

    /// Why `resolved` isn't a repository's top folder with its own `.git` folder, as git says (`LeadInit.git`: the
    /// trusted git, nothing inherited, hooks and fsmonitor off), or nil: not bare, its top `resolved`, its git folder
    /// `resolved/.git`, a folder and not a link.
    static func repositoryTopRefusal(_ resolved: String, ownHome: String, home: String, scratch: URL) -> String? {
        let said = "\(ConfigSeal.inert(shown(resolved, home: ownHome), limit: 200)) isn't a repository's top folder with its own .git folder"
        var info = stat()
        guard lstat(resolved + "/.git", &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return said + " (no .git folder in it)" }
        guard (try? VibePaths.ensurePrivate(scratch)) != nil else { return "the node's scratch folder couldn't be made" }
        let ran = LeadInit.git(["rev-parse", "--is-bare-repository", "--show-toplevel", "--absolute-git-dir"], in: resolved, home: home, scratch: scratch)
        let lines = ran.output.split(whereSeparator: \.isNewline).map(String.init)
        guard ran.ok, lines.count == 3, lines[0] == "false", realPath(lines[1]) == resolved, realPath(lines[2]) == resolved + "/.git" else {
            return said + " (git says otherwise: a worktree, a bare repository, a folder inside one, or a .git git doesn't read)"
        }
        return nil
    }

    /// The one line `add` appends for `folder`: its resolved path.
    public static func line(_ folder: String) -> String? { realPath(folder) }

    /// The host's most for the list (`ProjectAllowList.listLimit`).
    static let listLimit = 64 * 1024

    /// Adds `folder` (its resolved path) to `list`, through `appWrite` (the vault's `appWrite`: the node's own write,
    /// sealed): nothing when it is on the list already. The error in words when it may not, or the write failed.
    public static func add(_ folder: String, list: URL, home: String, scratch: URL,
                           appWrite: ([String], () throws -> Void) throws -> Void) -> Result<String, Refusal> {
        if let why = addRefusal(folder, home: home, scratch: scratch) { return .failure(Refusal(why)) }
        guard let line = line(folder) else { return .failure(Refusal("\(folder) isn't a folder on this node")) }
        if allows(folder, list: list) { return .success(line) }
        var info = stat()
        let exists = lstat(list.path, &info) == 0
        if exists, info.st_mode & S_IFMT != S_IFREG { return .failure(Refusal("\(list.path) isn't a regular file: the node adds nothing to it")) }
        let before = exists ? regular(list.path) : ""
        guard let before else { return .failure(Refusal("\(list.path) can't be read: the node adds nothing to it")) }
        let text = before + (before.isEmpty || before.hasSuffix("\n") ? "" : "\n") + line + "\n"
        // Read back as the host reads it: what was there, and this folder after it; within the host's limit.
        guard text.utf8.count <= listLimit else { return .failure(Refusal("\(list.path) would be past the host's 64 KiB with this line: the node adds nothing to it")) }
        guard AllowListText.entries(in: text, resolve: realPath) == AllowListText.entries(in: before, resolve: realPath) + [line] else {
            return .failure(Refusal("the allow-list wouldn't read this line back as the folder: the node adds nothing to it"))
        }
        do {
            try appWrite([list.path]) { try VibePaths.writePrivate(Data(text.utf8), to: list) }
        } catch { return .failure(Refusal("the allow-list couldn't be written (\(error))")) }
        return .success(line)
    }

    public struct Refusal: Error, Equatable, CustomStringConvertible {
        public var description: String
        public init(_ description: String) { self.description = description }
    }

    /// A regular file's text, at most 64 KiB, never through a FIFO or a terminal; nil otherwise.
    static func regular(_ path: String) -> String? {
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { Sys.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= 64 * 1024 else { return nil }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { return nil }
            if count == 0 { break }
            data.append(contentsOf: buffer[0..<count])
            if data.count > 64 * 1024 { return nil }
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Whether `path` is strictly inside `folder` (both resolved), as the host's `HandoverTarget.isInside`.
    static func isInside(_ path: String, _ folder: String) -> Bool {
        folder == "/" ? path != "/" : path.hasPrefix(folder + "/")
    }

    /// `path` resolved (`realpath`), or nil when it can't be.
    static func realPath(_ path: String) -> String? {
        guard let resolved = Foundation.realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    static func shown(_ path: String, home: String) -> String {
        path == home ? "~" : path.hasPrefix(home + "/") ? "~/" + path.dropFirst(home.count + 1) : path
    }
}
