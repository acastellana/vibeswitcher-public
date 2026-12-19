import Foundation
import VibeCore

/// Root's list of a Mac build's files (the review of 2026-12-05, I2): the install's administrator step
/// (`scripts/node-pins-mac.sh --files`, as root) writes, beside the node's record of its builds' code, one file per build,
/// `node-<uid>.files/<commit>`: every file the install laid out in `<builds>/<commit>` (`bin/*`, `build-info`,
/// `Resources/**`) with its sha256, as the install computed them before the password was asked (the products from the
/// copies it signed and checked, the scripts from the checkout it verified), never by listing the folder, which any
/// process of the user's can write. A session can't write root's list, so a file of the build swapped or added while
/// the password was asked, or at any time since, no longer matches it.
///
/// - The node's own install is recorded (`build.installed`) only when the build's folder holds exactly root's list:
///   no list, one that can't be read, a path outside the build, a file added, one missing, or one whose sha256 differs,
///   and nothing is sealed (the builds folder's card shows once, as before).
/// - `vibeswitcher update` runs `current`'s install-node-mac.sh (its `--check-only` too) only when `current`'s folder
///   holds exactly root's list; a `current` installed before root kept lists (the one hop from a build without this)
///   has none, and runs on the trust it had before: the builds folder must be the one the user last accepted.
public enum BuildFiles {
    public static let format = "format 1"
    public static let header = "# VibeSwitcher build files: written by the install's administrator step (scripts/node-pins-mac.sh); read by the node's checks"
    public static let maxBytes = 64 * 1024
    public static let maxFiles = 256

    /// Root's list for `commit`: the record's folder (`NodePins.installedPath`), then `node-<uid>.files`, then `commit`.
    /// nil where there is no record (Linux) or `commit` isn't one.
    public static func installedPath(commit: String, uid: uid_t = getuid()) -> [String]? {
        guard NodeUnit.isCommit(commit), var parts = NodePins.installedPath(uid: uid), !parts.isEmpty else { return nil }
        parts[parts.count - 1] = "node-\(uid).files"
        return parts + [commit]
    }

    /// What root keeps for a build: no list (none was ever written for it), its list (relative path → sha256), or why
    /// what is there can't be taken.
    public enum Read: Equatable, Sendable {
        case absent
        case list([String: String])
        case refused(String)
    }

    /// Root's list for `commit` read from `components` below `base` (`installedPath`, from `/`), checked as only root's
    /// to write (`Keep.Files.readRootRecord`: every folder from `base` down and the file root's alone, no link followed;
    /// `owner` a test's fact), then parsed (`parse`).
    public static func read(commit: String, uid: uid_t = getuid(), components: [String]? = nil, base: String = "/",
                            owner: (String, uid_t) -> uid_t = { $1 }) -> Read {
        guard let components = components ?? installedPath(commit: commit, uid: uid), components.count >= 2 else {
            return .refused("this system keeps no list of a build's files")
        }
        switch Keep.Files.readRootRecord(components, base: base, maxBytes: maxBytes, owner: owner) {
        case .failure(let why):
            // The list's folder or the list missing: none was written (a build installed before them); else refused.
            let named = components.reduce(base == "/" ? "" : base) { $0 + "/" + $1 }
            let folder = String(named[..<(named.lastIndex(of: "/") ?? named.endIndex)])
            if why.description == "\(named): missing" || why.description == "\(folder): missing" { return .absent }
            return .refused("root's list of \(commit.prefix(12))'s files can't be taken: \(why.description)")
        case .success(let data):
            switch parse(data, uid: uid, commit: commit) {
            case .success(let list): return .list(list)
            case .failure(let why): return .refused("root's list of \(commit.prefix(12))'s files \(why.text)")
            }
        }
    }

    /// The list `data` holds: the header, `format 1`, `uid <uid>`, `commit <commit>`, then one line per file,
    /// `<sha256> <relative path>` (64 lowercase hex digits; a path of letters, digits, `.`, `_`, `+`, `-` in parts
    /// joined by `/`, none of them `.` or `..`, at most 255 bytes), 1 to `maxFiles`, no path twice. Anything else: why.
    /// Why a list isn't taken (said after "root's list of COMMIT's files").
    public struct Refused: Error, Equatable {
        public var text: String
        public init(_ text: String) { self.text = text }
    }

    public static func parse(_ data: Data, uid: uid_t, commit: String) -> Result<[String: String], Refused> {
        guard let text = String(data: data, encoding: .utf8), text.hasSuffix("\n") else { return .failure(Refused("isn't lines of text")) }
        let lines = text.dropLast().split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.count >= 5, lines[0] == header, lines[1] == format, lines[2] == "uid \(uid)", lines[3] == "commit \(commit)" else {
            return .failure(Refused("doesn't start with its header, format, uid \(uid) and commit \(commit)"))
        }
        let rows = lines.dropFirst(4)
        guard rows.count <= maxFiles else { return .failure(Refused("names more than \(maxFiles) files")) }
        var list: [String: String] = [:]
        for row in rows {
            let words = row.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard words.count == 2, isDigest(words[0]) else { return .failure(Refused("has a line that isn't a file's (\(ConfigSeal.inert(row, limit: 120)))")) }
            guard isRelativePath(words[1]) else { return .failure(Refused("names a path outside the build (\(ConfigSeal.inert(words[1], limit: 120)))")) }
            guard list[words[1]] == nil else { return .failure(Refused("names \(words[1]) twice")) }
            list[words[1]] = words[0]
        }
        return .success(list)
    }

    static func isDigest(_ word: String) -> Bool {
        word.utf8.count == 64 && word.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    /// A path inside a build: parts of `[A-Za-z0-9._+-]`, none `.` or `..`, joined by `/`, no leading or trailing `/`.
    static func isRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, path.utf8.count <= 255 else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.allSatisfy { part in
            !part.isEmpty && part != "." && part != ".." && part.utf8.allSatisfy {
                (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) || [0x2E, 0x5F, 0x2B, 0x2D].contains($0)
            }
        }
    }

    /// Why the build folder `folder` doesn't hold exactly `list` (every regular file under it, by its path relative to
    /// it, with its sha256; nothing but folders and regular files, no link), or nil when it does.
    public static func refusal(folder: String, list: [String: String]) -> String? {
        var found: [String: String] = [:]
        func walk(_ relative: String) -> String? {
            let path = relative.isEmpty ? folder : NodeFolders.join(folder, relative)
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return "\(relative.isEmpty ? "the build's folder" : relative) can't be read" }
            for name in names.sorted() {
                let shown = relative.isEmpty ? name : relative + "/" + name
                var info = stat()
                guard lstat(NodeFolders.join(path, name), &info) == 0 else { return "\(ConfigSeal.inert(shown, limit: 120)) can't be read" }
                switch info.st_mode & S_IFMT {
                case S_IFDIR: if let why = walk(shown) { return why }
                case S_IFREG:
                    guard list[shown] != nil else { return "\(ConfigSeal.inert(shown, limit: 120)) is in the build but not in root's list" }
                    guard let digest = sha256(NodeFolders.join(path, name)) else { return "\(ConfigSeal.inert(shown, limit: 120)) can't be read" }
                    found[shown] = digest
                default: return "\(ConfigSeal.inert(shown, limit: 120)) isn't a regular file or a folder"
                }
            }
            return nil
        }
        if let why = walk("") { return why }
        for (path, digest) in list.sorted(by: { $0.key < $1.key }) {
            guard let had = found[path] else { return "\(path) of root's list isn't in the build" }
            guard had == digest else { return "\(path) isn't the file root's list records (sha256 \(had), not \(digest))" }
        }
        return nil
    }

    /// The sha256 of the file at `path`, in lowercase hex; nil when it can't be read.
    static func sha256(_ path: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            // nil (or nothing) at the file's end; a read that fails: unreadable.
            let chunk: Data?
            do { chunk = try handle.read(upToCount: 1 << 20) } catch { return nil }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// For the node's own install (`build.installed`): why `<prefix>/<commit>` isn't exactly root's list for it (`read`:
    /// root's), or nil when it is. No list is a refusal here: an install that wrote none isn't one this check vouches for.
    public static func installRefusal(prefix: String, commit: String, read: Read) -> String? {
        switch read {
        case .absent: return "root keeps no list of \(commit.prefix(12))'s files (its install's administrator step writes one)"
        case .refused(let why): return why
        case .list(let list):
            return refusal(folder: NodeFolders.join(prefix, commit), list: list).map { "\(commit.prefix(12))'s folder isn't what root's list records: \($0)" }
        }
    }

    /// For `vibeswitcher update` before it runs `current`'s install-node-mac.sh: why `current`'s folder can't be run from
    /// (`refusal`), or a line to say (`note`) for a `current` root keeps no list of (installed before them: it runs on the
    /// trust it had, the builds folder the one the user last accepted).
    public static func currentCheck(folder: String, commit: String, read: Read) -> (refusal: String?, note: String?) {
        switch read {
        case .absent:
            return (nil, "\(commit.prefix(12)) was installed before root kept a list of a build's files: its install-node-mac.sh runs as the builds folder you last accepted holds it")
        case .refused(let why): return (why, nil)
        case .list(let list):
            return (refusal(folder: folder, list: list).map { "\(commit.prefix(12))'s folder isn't what root's list records: \($0)" }, nil)
        }
    }
}
