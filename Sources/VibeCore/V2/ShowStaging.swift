import Foundation

/// The shows' staging folder (`<root>/shows/`), only ever reached through a descriptor opened on that folder itself
/// (round seven's finding 1): opened without following a link (`O_NOFOLLOW | O_DIRECTORY`), a directory of this user's,
/// private to them (no group or other bit), or refused; and every name in it opened, read, checked (`fstatat` without
/// following) and removed (`unlinkat`) relative to that descriptor, or to one opened the same way on a pair's own folder.
/// A staging folder that is a link to another tree of the user's, or isn't theirs alone, refuses shows: nothing in it,
/// nor through it, is read, written or removed. The filer (`ShowFiling`) and the node's server (`Shows`) both use it.
public enum ShowStaging {
    /// Why the staging folder is refused, in the words the filer and the node's notes say.
    public static let untrustedWords = "this node's folder for shows isn't one it trusts (a link, or not private to its user): shows are refused until it is"

    public enum Opened {
        /// There is nothing at its name (no filer made it yet).
        case absent
        /// Something is there that isn't the user's private directory (a link, a file, another's, readable by others).
        case untrusted
        /// The folder, open: the caller closes it.
        case opened(Int32)
    }

    /// `folder` opened as the staging folder, or why not.
    public static func open(_ folder: URL) -> Opened {
        let fd = openPath(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return errno == ENOENT ? .absent : .untrusted }
        guard isPrivateDirectory(fd) else {
            close(fd)
            return .untrusted
        }
        return .opened(fd)
    }

    /// Whether the open `fd` is a directory of this user's, private to them.
    public static func isPrivateDirectory(_ fd: Int32) -> Bool {
        var info = stat()
        return fstat(fd, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR && info.st_uid == geteuid() && info.st_mode & 0o077 == 0
    }

    /// The folder `name` in the open folder `parent`, opened without following a link, a directory of this user's; nil
    /// otherwise. The caller closes it.
    public static func openFolder(_ parent: Int32, _ name: String) -> Int32? {
        let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid() else {
            close(fd)
            return nil
        }
        return fd
    }

    /// The bytes of the regular file `name` in the open folder `folder`, opened without following a link, at most
    /// `limit`; nil for anything else.
    public static func bounded(_ folder: Int32, _ name: String, limit: Int) -> Data? {
        let fd = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit,
              let data = try? handle.read(upToCount: limit + 1), data.count <= limit else { return nil }
        return data
    }

    /// What `name` in the open folder `folder` is, not following a link: its `stat`, or nil when nothing is there.
    public static func lstatAt(_ folder: Int32, _ name: String) -> stat? {
        var info = stat()
        return fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 ? info : nil
    }

    /// The names in the open folder `fd` (left open), but `.` and `..`; nil when it can't be listed.
    public static func names(_ fd: Int32) -> [String]? {
        let copy = fcntl(fd, F_DUPFD_CLOEXEC, 0)
        guard copy >= 0 else { return nil }
        guard let folder = fdopendir(copy) else {
            close(copy)
            return nil
        }
        defer { closedir(folder) }
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(folder) else { return errno == 0 ? names : nil }
            let name = withUnsafeBytes(of: &entry.pointee.d_name) { field -> String in
                let bytes = field.bindMemory(to: UInt8.self)
                return String(decoding: bytes[..<(bytes.firstIndex(of: 0) ?? bytes.count)], as: UTF8.self)
            }
            if name != ".", name != ".." { names.append(name) }
        }
    }

    /// The entry `name` of the open folder `folder` removed, if `fstatat` through that folder saw anything but a folder
    /// there (a file, a link itself, a FIFO a writer left); never a folder.
    @discardableResult
    public static func unlinkFile(_ folder: Int32, _ name: String) -> Bool {
        guard let info = lstatAt(folder, name), info.st_mode & S_IFMT != S_IFDIR else { return false }
        return unlinkat(folder, name, 0) == 0
    }

    /// Whether `name` is a temporary name of one of request `id`'s two files: `.<id>.json.<UUID>` or `.<id>.seal.<UUID>`
    /// (a writer killed mid-write leaves one).
    public static func isTemporary(_ name: String, id: String) -> Bool {
        for kind in ["json", "seal"] {
            let prefix = ".\(id).\(kind)."
            if name.hasPrefix(prefix), UUID(uuidString: String(name.dropFirst(prefix.count))) != nil { return true }
        }
        return false
    }

    /// The pair folder `name` (request `id`'s) of the open staging folder `root` removed: opened through `root` without
    /// following a link, a directory of this user's; its two files and their temporary names unlinked through it; then
    /// `name` itself, relative to `root`, if nothing else is left in it. Never recursive, never through a link. Whether the
    /// folder is gone.
    @discardableResult
    public static func removePair(root: Int32, name: String, id: String) -> Bool {
        guard let folder = openFolder(root, name) else { return false }
        let temporary = (names(folder) ?? []).filter { isTemporary($0, id: id) }
        for file in ["\(id).json", "\(id).seal"] + temporary { unlinkFile(folder, file) }
        close(folder)
        return unlinkat(root, name, AT_REMOVEDIR) == 0
    }
}

/// `open(2)` with a mode argument Swift accepts on both platforms.
@inline(__always)
private func openPath(_ path: String, _ flags: Int32) -> Int32 { open(path, flags, 0) }
