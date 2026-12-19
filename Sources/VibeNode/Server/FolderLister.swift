import Foundation
import VibeCore

/// The sub-folders of one folder of the node's home, for the page's folder picker (`folder.list`; the v2 design's
/// "Browsing the node's folders", whose rules these are, numbered as there). A new read surface on the user's disk,
/// so it does little and fails closed:
///
/// - **Folders only, one level.** It opens directories (`O_DIRECTORY`), reads their entries' names and types, and
///   asks metadata (`fstatat`, `fstat`): of each entry, and of one `.git` per listed sub-folder. No file is opened,
///   read or named, and nothing here calls `read`.
/// - **The text first (rule 1).** The folder asked must be the root or the root and plain components; anything else
///   is refused before any call touches the disk (`components`).
/// - **The root judged at each call (rule 2):** a folder, the node's uid's, not `/` by device and inode.
/// - **Walked, never resolved, and only where a listing shows it (rule 3).** `children` decides a folder's listable
///   sub-folders for the reply and the walk alike. A component is entered only when its parent lists it with exactly
///   its bytes and nothing closes it; it is opened from the parent's descriptor with `O_NOFOLLOW`, and what was
///   opened must be what was judged. No link below the root is followed, inside or out.
/// - **Sealed and hidden (rule 4):** a sealed place (the node's state folder; the Mac's `~/Library` and consent
///   folders) is told by device and inode, a hidden one by the dot its name starts with on the disk; neither is
///   listed or entered. **A mount (rule 5)** is listed closed and never entered.
/// - **Two answers (rule 6):** `notListed` for everything refused, with the same words whether or not the thing is
///   there; `unreadable` for a folder its parent listed that the system won't open. (The request adds its own two:
///   too slow, too many at once.)
///
/// The same code on Linux and the Mac; what differs is data (`Platform.HomeFolders`).
public enum FolderLister {
    /// The most of everything.
    public struct Bounds: Sendable, Equatable {
        /// Sub-folders a reply lists.
        public var folders = 500
        /// Directory entries looked at in one folder.
        public var scanned = 20_000
        /// Characters of a name shown.
        public var nameCharacters = 120
        /// Bytes of one component of the folder asked, and of the whole of it.
        public var componentBytes = 255
        public var pathBytes = 4096
        public init() {}
    }

    /// Why the page can't enter a listed sub-folder.
    public enum Closed: String, Sendable, Equatable {
        /// It isn't shown exactly as it is on the disk (cut, a control or format character, not UTF-8).
        case name
        /// It is on another filesystem than the home.
        case mount
    }

    public struct Folder: Sendable, Equatable {
        /// Its name as shown: inert, cut at `Bounds.nameCharacters`.
        public var name: String
        /// It holds something named `.git`.
        public var repository: Bool
        public var closed: Closed?
    }

    public struct Listing: Sendable, Equatable {
        public var root: String
        public var folder: String
        public var folders: [Folder]
        /// The list is cut: more sub-folders than `Bounds.folders`, or more entries than `Bounds.scanned`.
        public var more: Bool
    }

    public enum Refusal: Error, Sendable, Equatable {
        /// Not a folder the page lists: outside the root, a `..`, hidden, sealed, a mount, a link, a file, missing, a
        /// name not shown exactly, or any error but the next. One answer for all of them.
        case notListed
        /// A folder its parent listed, which the system refuses to open (`EACCES`, `EPERM`).
        case unreadable
    }

    /// What one listing is asked: the folder (nil or empty: the root), the root (the node's home), the sealed places
    /// (full paths; the ones that aren't there seal nothing) and the uid the root must be owned by.
    public struct Ask: Sendable, Equatable {
        public var folder: String?
        public var root: String
        public var sealed: [String]
        public var uid: uid_t
        public var bounds = Bounds()
        public init(folder: String?, root: String, sealed: [String], uid: uid_t = getuid()) {
            self.folder = folder
            self.root = root
            self.sealed = sealed
            self.uid = uid
        }
    }

    /// A file's identity: its device and inode.
    public struct Identity: Hashable, Sendable {
        public var device: UInt64
        public var inode: UInt64
        init(_ info: stat) {
            device = UInt64(truncatingIfNeeded: info.st_dev)
            inode = UInt64(truncatingIfNeeded: info.st_ino)
        }
    }

    /// One entry of a folder as `readdir` gave it: its name's bytes, and whether its type rules a folder out.
    public struct Entry: Sendable, Equatable {
        public var name: [UInt8]
        public var notFolder: Bool
        public init(name: [UInt8], notFolder: Bool) {
            self.name = name
            self.notFolder = notFolder
        }
    }

    /// The system's calls, as the lister makes them: a test counts them (nothing was opened), or changes the disk
    /// between two (a folder swapped for a link).
    public struct Calls: Sendable {
        /// The root, opened by its path (its own links followed): a descriptor, or -1 and `errno`.
        public var openRoot: @Sendable (String) -> Int32
        /// A component, opened from its parent's descriptor, a link never followed: a descriptor, or -1 and why (the
        /// error read right after the call, before anything else can change it).
        public var openChild: @Sendable (Int32, [UInt8]) -> (fd: Int32, error: Int32)
        /// What a descriptor is.
        public var status: @Sendable (Int32) -> stat?
        /// What the entry at a path below a descriptor is, its last part never followed.
        public var statusAt: @Sendable (Int32, [UInt8]) -> stat?
        /// What a full path is, links followed (the sealed places, and `/`).
        public var statusOf: @Sendable (String) -> stat?
        /// At most `limit` entries of a folder (`.` and `..` left out), and whether there were more; nil when it can't
        /// be listed.
        public var entries: @Sendable (Int32, Int) -> (entries: [Entry], more: Bool)?
        public var close: @Sendable (Int32) -> Void

        public init(openRoot: @escaping @Sendable (String) -> Int32, openChild: @escaping @Sendable (Int32, [UInt8]) -> (fd: Int32, error: Int32),
                    status: @escaping @Sendable (Int32) -> stat?, statusAt: @escaping @Sendable (Int32, [UInt8]) -> stat?,
                    statusOf: @escaping @Sendable (String) -> stat?,
                    entries: @escaping @Sendable (Int32, Int) -> (entries: [Entry], more: Bool)?, close: @escaping @Sendable (Int32) -> Void) {
            self.openRoot = openRoot
            self.openChild = openChild
            self.status = status
            self.statusAt = statusAt
            self.statusOf = statusOf
            self.entries = entries
            self.close = close
        }

        /// The system's own.
        public static let system = Calls(
            openRoot: { Sys.open($0, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NONBLOCK) },
            openChild: { parent, name in
                (name.map { CChar(bitPattern: $0) } + [0]).withUnsafeBufferPointer { path in
                    let fd = openat(parent, path.baseAddress!, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
                    return (fd, fd < 0 ? errno : 0)
                }
            },
            status: { fd in
                var info = stat()
                return fstat(fd, &info) == 0 ? info : nil
            },
            statusAt: { parent, path in
                var info = stat()
                return fstatat(parent, path.map { CChar(bitPattern: $0) } + [0], &info, Platform.HomeFolders.entryFlags) == 0 ? info : nil
            },
            statusOf: { path in
                var info = stat()
                return stat(path, &info) == 0 ? info : nil
            },
            entries: { fd, limit in systemEntries(fd, limit: limit) },
            close: { Sys.close($0) })
    }

    /// At most `limit` entries of the open folder `fd` (left open), read through a descriptor of its own.
    private static func systemEntries(_ fd: Int32, limit: Int) -> (entries: [Entry], more: Bool)? {
        let copy = fcntl(fd, F_DUPFD_CLOEXEC, 0)
        guard copy >= 0 else { return nil }
        guard let folder = fdopendir(copy) else {
            Sys.close(copy)
            return nil
        }
        defer { closedir(folder) }
        var entries: [Entry] = []
        while true {
            errno = 0
            guard let entry = readdir(folder) else { return errno == 0 ? (entries, false) : nil }
            let name = withUnsafeBytes(of: &entry.pointee.d_name) { field -> [UInt8] in
                let bytes = field.bindMemory(to: UInt8.self)
                return Array(bytes[..<(bytes.firstIndex(of: 0) ?? bytes.count)])
            }
            if name == [0x2E] || name == [0x2E, 0x2E] { continue }
            guard entries.count < limit else { return (entries, true) }
            let type = Int32(entry.pointee.d_type)
            entries.append(Entry(name: name, notFolder: type != Int32(DT_DIR) && type != Int32(DT_UNKNOWN)))
        }
    }

    // MARK: Rule 1: the text

    /// `name` as the page shows it: inert, cut at `limit` characters; bytes that aren't UTF-8 shown as the mark.
    public static func shown(_ name: [UInt8], limit: Int) -> String {
        ConfigSeal.inert(String(decoding: name, as: UTF8.self), limit: limit)
    }

    /// Whether `name` is shown exactly as it is on the disk: UTF-8, and its own inert form within the limit.
    static func shownExactly(_ name: [UInt8], limit: Int) -> Bool {
        Array(shown(name, limit: limit).utf8) == name
    }

    /// The components of `folder` below `root`, by its text alone (rule 1), or nil for a text the page never lists:
    /// not the root or below it, an empty component (a doubled or a last `/`), `.` or `..`, a hidden one, one that
    /// isn't shown exactly, one too long, a whole too long. Nothing on the disk is asked.
    public static func components(of folder: String?, root: String, bounds: Bounds = Bounds()) -> [[UInt8]]? {
        guard root.hasPrefix("/"), root != "/" else { return nil }
        guard let folder, !folder.isEmpty, folder != root else { return [] }
        let (asked, base) = (Array(folder.utf8), Array(root.utf8) + [0x2F])
        guard asked.count <= bounds.pathBytes, asked.count > base.count, Array(asked[..<base.count]) == base else { return nil }
        let parts = asked[base.count...].split(separator: 0x2F, omittingEmptySubsequences: false).map(Array.init)
        for part in parts {
            guard !part.isEmpty, part.count <= bounds.componentBytes, part[0] != 0x2E, shownExactly(part, limit: bounds.nameCharacters) else { return nil }
        }
        return parts
    }

    // MARK: Rules 3 to 5: what a folder lists

    /// A sub-folder a listing shows: its name's bytes, what it is, and why the page can't enter it (nil: it can).
    struct Child: Equatable {
        var name: [UInt8]
        var identity: Identity
        var closed: Closed?
    }

    /// The listable sub-folders of the open folder `fd`, for the reply and for the walk alike, and whether the scan
    /// stopped at its bound: each entry that `statusAt` says is a real folder (a link is itself, so never one), not
    /// hidden by its name on the disk, not sealed; one on another device than `device` is `mount`, one not shown
    /// exactly `name`. nil when the folder can't be listed.
    static func children(_ fd: Int32, device: UInt64, sealed: Set<Identity>, bounds: Bounds, calls: Calls) -> (children: [Child], more: Bool)? {
        guard let read = calls.entries(fd, bounds.scanned) else { return nil }
        var children: [Child] = []
        for entry in read.entries where !entry.notFolder && entry.name.first != 0x2E {
            guard let info = calls.statusAt(fd, entry.name), info.st_mode & S_IFMT == S_IFDIR else { continue }
            let identity = Identity(info)
            guard !sealed.contains(identity) else { continue }
            let closed: Closed? = identity.device != device ? .mount : shownExactly(entry.name, limit: bounds.nameCharacters) ? nil : .name
            children.append(Child(name: entry.name, identity: identity, closed: closed))
        }
        return (children, read.more)
    }

    // MARK: The listing

    /// The sub-folders of `ask.folder`, or why not. Reads the disk: never on the requests' queue.
    public static func list(_ ask: Ask, calls: Calls = .system) -> Result<Listing, Refusal> {
        let bounds = ask.bounds
        // Rule 1: by its text, before the disk is asked anything.
        guard let parts = components(of: ask.folder, root: ask.root, bounds: bounds) else { return .failure(.notListed) }

        // Rule 2: the root, judged by what was opened.
        var fd = calls.openRoot(ask.root)
        guard fd >= 0 else { return .failure(.notListed) }
        defer { calls.close(fd) }
        guard let top = calls.status(fd), top.st_mode & S_IFMT == S_IFDIR, top.st_uid == ask.uid,
              let slash = calls.statusOf("/"), Identity(top) != Identity(slash) else { return .failure(.notListed) }
        let device = Identity(top).device
        // Rule 4: the sealed places as they are now (a root that is itself sealed lists nothing).
        let sealed = Set(ask.sealed.compactMap { calls.statusOf($0).map(Identity.init) })
        guard !sealed.contains(Identity(top)) else { return .failure(.notListed) }

        // Rule 3: each component only where its parent lists it, exactly, and nothing closes it.
        for part in parts {
            guard let listed = children(fd, device: device, sealed: sealed, bounds: bounds, calls: calls),
                  let child = listed.children.first(where: { $0.name == part }), child.closed == nil else { return .failure(.notListed) }
            let (next, error) = calls.openChild(fd, part)
            guard next >= 0 else { return .failure(error == EACCES || error == EPERM ? .unreadable : .notListed) }
            calls.close(fd)
            fd = next
            // What was opened is what was judged: a folder swapped since is refused, never followed.
            guard let opened = calls.status(fd), opened.st_mode & S_IFMT == S_IFDIR, Identity(opened) == child.identity else { return .failure(.notListed) }
        }

        guard let listed = children(fd, device: device, sealed: sealed, bounds: bounds, calls: calls) else { return .failure(.notListed) }
        let sorted = listed.children.map { (child: $0, shown: shown($0.name, limit: bounds.nameCharacters)) }
            .sorted { first, second in
                let (one, other) = ((first.shown.lowercased(), first.shown), (second.shown.lowercased(), second.shown))
                return one != other ? one < other : first.child.name.lexicographicallyPrecedes(second.child.name)
            }
        let folders = sorted.prefix(bounds.folders).map { one -> Folder in
            // One metadata lookup of `.git`, itself never followed, only for a sub-folder the page can enter.
            let repository = one.child.closed == nil && calls.statusAt(fd, one.child.name + Array("/.git".utf8)) != nil
            return Folder(name: one.shown, repository: repository, closed: one.child.closed)
        }
        return .success(Listing(root: ask.root, folder: parts.isEmpty ? ask.root : (ask.folder ?? ask.root), folders: folders,
                                more: listed.more || sorted.count > bounds.folders))
    }

    // MARK: Rule 4's data

    /// The sealed places of a node whose home is `home` and whose state folder is `nodeRoot`: the state folder; on the
    /// Mac `~/Library` and, until a keyboard session has measured them, the folders macOS asks its own consent for.
    public static func sealed(home: String, nodeRoot: String) -> [String] {
        [nodeRoot] + Platform.HomeFolders.sealedNames.map { home + "/" + $0 }
    }
}
