import Foundation

/// Home-relative paths shared by the node's seal list and the code that judges its rows.
package struct NodeSealRows {
    let root: String
    static let linux = Self(root: ".vibeswitcher")
    static let mac = Self(root: ".vibeswitcher/v2/node")
    package static let current = Self(root: Platform.Service.nodeRootFolder)

    package var presets: String { root + "/presets.json" }
    var run: String { root + "/lead/run" }
    var hooks: String { root + "/lead/git-hooks" }
}

/// The config seal's Linux list (the start plan's S7; the bootstrap path's step 8; ST-D18 to ST-D20): what, besides the
/// Mac's `ConfigSeal.homeFiles`, a worker's shell can change on the node that the next session, the node's unit or its
/// tools run. One hook line in `ConfigSeal.homeWatched(home:)` appends it; it is empty on the Mac
/// (`Platform.CodeIdentity.isAvailable`), so the Mac's seal is today's.
///
/// - The home's entries (`homeEntries`, nvm's node versions and its alias among them) and what the startup files source
///   (`sourced`).
/// - Outside the home, only for the account's own home (the user database's; a scratch home's seal reads nothing
///   outside it): `/run/user/<uid>/systemd/transient`, `user.control` and `user` (the manager's runtime units and
///   drop-ins, on its search path ahead of `~/.local/share/systemd/user`, ST-D20), and while `/mnt/c` is a 9p or drvfs
///   mount, each Windows user's `.wslconfig` and Startup folder.
///   The `transient` folder takes `.entries`: a scope's unit file comes and goes with an app's scope
///   (`transientEntryMayCome`); anything else in it is a change.
/// - Every entry executes: none is in `ConfigSeal.instructions`, so a change waits for the user's accept whoever made it.
///
/// Large folders are read by their metadata (`Kind.listing`, ST-D18), never their contents; the folders every session's
/// start writes into take `Kind.entries` (ST-D19): an entry added or removed is no change (`cameOrWent`), but in the
/// lead's accepted hooks only a fresh repository's baseline comes so (`hookEntryMayCome`), and in the roles' launch
/// folders only exactly what a launch the vault reserved wrote (`launchEntryMayCome`).
public enum LinuxSealList {
    /// The home's entries, by path under it.
    public static let homeEntries: [(String, ConfigSeal.Watched.Kind)] = [
        // What the startup files source here (Step 0's check, the Linux inventory), and swiftly's choice of toolchain.
        (".bash_aliases", .file), (".nvm/nvm.sh", .file), (".nvm/bash_completion", .file),
        // nvm's node versions, all of them (a new one is a change), and its alias: `nvm.sh` uses `alias/default`'s in
        // every new shell, so it picks the node, npm and global CLIs each session runs.
        (".nvm/versions/node", .listing), (".nvm/alias", .listing),
        ("projects/rally/.rally-aliases", .file), (".local/share/swiftly/env.sh", .file),
        (".local/share/swiftly/config.json", .file),
        // First on the PATH of the shells that read `.profile`.
        ("bin", .folder),
        // Each session writes its snapshot here, and sources it before each command (ST-D19).
        (".claude/shell-snapshots", .entries), (".codex/shell-snapshots", .entries),
        // The user manager's units, drop-ins, environment and autostart.
        (".config/systemd/user", .folder), (".config/systemd/user.control", .folder), (".config/systemd/user.conf.d", .folder),
        (".config/environment.d", .folder), (".config/autostart", .folder), (".config/systemd/user.conf", .file),
        (".local/share/systemd/user", .folder),
        // gh's config and token: by metadata, so the token is never read.
        (".config/gh", .listing),
        // The node's allowed projects, its installed builds, the roles' launch files and the lead's accepted hooks.
        (".vibeswitcher/v2/projects", .file),
        // The launch presets (`SessionPresets`, the composer's lane, 2026-11-20): a variable or argument planted in one
        // runs in the session the user later starts from it; while a change is held, no preset starts.
        (NodeSealRows.linux.presets, .file),
        // The user's known Startup shortcuts (`StartupShortcuts`): a line added is a held change.
        (StartupShortcuts.listFile, .file),
        (".vibeswitcher/v2/builds", .listing),
        (NodeSealRows.linux.run, .entries),
        (NodeSealRows.linux.hooks, .entries),
        // On the PATH, and the tools team sessions run: Claude Code, swiftly's toolchains and proxies.
        (".local/bin", .listing),
        (".local/share/claude/versions", .listing),
        (".local/share/swiftly/toolchains", .listing),
        (".local/share/swiftly/bin", .listing),
    ]

    /// The startup files whose `.` and `source` targets are watched (`sourced`).
    public static let startupFiles = [".bashrc", ".profile", ".bash_profile", ".bash_login"]

    /// The Windows users not watched: shared folders, no one's own.
    static let notUsers: Set<String> = ["Public", "Default", "All Users"]

    /// Under a Windows user's folder: the files Windows runs at its sign-in, and WSL's own config.
    static let windowsStartup = "AppData/Roaming/Microsoft/Windows/Start Menu/Programs/Startup"

    /// The list for `home` (the account `uid`'s), empty on the Mac. `mounts` tells whether `/mnt/c` is mounted.
    /// `outside`: where the entries outside the home are read (their names stay `/run/user/…` and `/mnt/c/…`); nil
    /// reads them at `/` for the account's own home (the user database's), and leaves them out for any other.
    public static func watched(home: String, uid: uid_t, mounts: String = "/proc/mounts", outside: String? = nil) -> [ConfigSeal.Watched] {
        guard !Platform.CodeIdentity.isAvailable else { return [] }
        var items = homeEntries.map { entry in item(home: home, relative: entry.0, kind: entry.1) }
        var names = Set(items.map(\.name))
        names.formUnion(ConfigSeal.homeFiles.map { "~/" + $0.0 })
        addSourced(from: startupFiles, home: home, names: &names, to: &items)
        if let root = outside ?? (isAccountHome(home, uid: uid) ? "/" : nil) {
            items += outsideEntries(uid: uid, mounts: mounts, root: root)
        }
        return items
    }

    static func item(home: String, relative: String, kind: ConfigSeal.Watched.Kind) -> ConfigSeal.Watched {
        ConfigSeal.Watched(name: "~/" + relative, path: (home as NSString).appendingPathComponent(relative), kind: kind)
    }

    /// Whether `home` is the account's own (the user database's for `uid`), however it's spelled.
    static func isAccountHome(_ home: String, uid: uid_t) -> Bool {
        guard let own = getpwuid(uid).map({ String(cString: $0.pointee.pw_dir) }) else { return false }
        let resolved = { (path: String) in URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path }
        return resolved(home) == resolved(own)
    }

    /// A startup file read whole at most for what it sources (`addSourced`): past it, the cap is hit (`capName`).
    static let startupLimit = 16 << 20

    /// The most rows `addSourced` adds (each target, and on the Mac its compiled twin), and so the most files it reads
    /// (each read file is one of them, or a startup file); and the most bytes it reads in all. Past any of them, or at a
    /// file past `startupLimit`, it stops and adds the cap's row (`capName`), held as a change (the re-check's N5 and
    /// N4: before, a `.zshrc` of 100,000 `. ~/aN` lines ran for 30 minutes and more, and a file sourced past the 256th
    /// read named nothing, silently). This Mac's zsh files source 2.
    static let maxSourcedRows = 1024
    static let maxSourcedBytes = 32 << 20

    /// The name of the row `addSourced` adds when it stops at a cap (`Kind.capped`): no sourced path can be it (a
    /// target's name holds no space or parenthesis, `sourced`).
    static var capName: String { "~/(sourced files past the seal's cap)" }

    /// What the startup files (`startupFiles`, under `home`) source (`sourced`), and what those source in turn, every
    /// level (the review's R6: a line added to a sourced file is held as that file's change, and its target is then a
    /// row too): each target a `.file` row named as shown, added to `items` once (`names`, which holds the names
    /// already watched); with `twins` (zsh's, the Mac's list), its compiled twin too (`<target>.zwc`,
    /// `MacSealList.twinSuffix`: zsh runs it in place of the target, N1). Each file read once, whole up to
    /// `startupLimit`. Its work is bounded (`maxSourcedRows`, `maxSourcedBytes`, linear in what it reads): at a cap it
    /// stops and adds one `capName` row saying which, so the look that first crosses it holds a change, never a
    /// silent cut; what lies past the cap is then unwatched until the files are under it again.
    static func addSourced(from startupFiles: [String], home: String, names: inout Set<String>, to items: inout [ConfigSeal.Watched],
                           twins: Bool = false) {
        var queue = startupFiles.map { (home as NSString).appendingPathComponent($0) }
        var next = 0, rows = 0, bytes = 0
        var read: Set<String> = []
        var capped: String?
        // Adds `watched` once; false when it would be a row past the cap.
        func add(_ watched: ConfigSeal.Watched) -> Bool {
            guard !names.contains(watched.name) else { return true }
            guard rows < maxSourcedRows else { return false }
            names.insert(watched.name)
            rows += 1
            items.append(watched)
            return true
        }
        reading: while next < queue.count {
            let file = queue[next]
            next += 1
            guard read.insert(file).inserted else { continue }
            var info = stat()
            guard stat(file, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { continue }  // Its own row says what it is.
            guard info.st_size <= Int64(startupLimit) else {
                capped = "a file past \(startupLimit >> 20) MB: " + ConfigSeal.shown(file, home: home)
                break
            }
            guard bytes + Int(info.st_size) <= maxSourcedBytes else {
                capped = "more than \(maxSourcedBytes >> 20) MB read"
                break
            }
            // Read whole, or the cap is hit when it grew past its limit since the `stat`; one that can't be read now
            // (its mode) names nothing, and its own row holds it as unreadable.
            guard let data = ConfigSeal.regularContents(file, limit: min(startupLimit, maxSourcedBytes - bytes)) else {
                guard stat(file, &info) == 0, info.st_size > Int64(min(startupLimit, maxSourcedBytes - bytes)) else { continue }
                capped = "a file not read whole: " + ConfigSeal.shown(file, home: home)
                break
            }
            bytes += data.count
            let (paths, more) = sourced(startupFile: String(decoding: data, as: UTF8.self), home: home, limit: maxSourcedRows)
            for path in paths {
                queue.append(path)
                let watched = ConfigSeal.Watched(name: ConfigSeal.shown(path, home: home), path: path, kind: .file)
                let twin = ConfigSeal.Watched(name: watched.name + MacSealList.twinSuffix, path: path + MacSealList.twinSuffix, kind: .file)
                guard add(watched), !twins || add(twin) else {
                    capped = "more than \(maxSourcedRows) rows"
                    break reading
                }
            }
            if more {
                capped = "more than \(maxSourcedRows) rows"
                break
            }
        }
        if let capped, names.insert(capName).inserted {
            items.append(ConfigSeal.Watched(name: capName, path: "", kind: .capped(capped)))
        }
    }

    /// Each `.` or `source` target in a startup file's `text` written `~/…`, `$HOME/…`, `${HOME}/…` or by `home`'s own
    /// path, quoted or not, as a path under `home`, in order, once each. What a variable other than HOME names (nvm's
    /// `$NVM_DIR`) is left to the static entries; a comment line's, and anything outside the home, are left out.
    public static func sourced(startupFile text: String, home: String) -> [String] {
        sourced(startupFile: text, home: home, limit: .max).paths
    }

    /// `sourced`, at most `limit` targets (`more`: there were more), in time linear in the text (a set of the targets
    /// found, the re-check's N5: a list's `contains` made it the square of its lines).
    static func sourced(startupFile text: String, home: String, limit: Int) -> (paths: [String], more: Bool) {
        let homes = [#"~"#, #"\$HOME"#, #"\$\{HOME\}"#, NSRegularExpression.escapedPattern(for: home)].joined(separator: "|")
        let pattern = #"(?:^|[\s;&|(){}`])\\?(?:\.|source)[ \t]+["']?(?:"# + homes + #")(/[^\s"';&|()<>`$]+)"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return ([], false) }
        var found: [String] = []
        var seen: Set<String> = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(line)
            guard !line.trimmingCharacters(in: .whitespaces).hasPrefix("#") else { continue }
            for match in expression.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                guard let range = Range(match.range(at: 1), in: line) else { continue }
                let path = ((home as NSString).appendingPathComponent(String(line[range])) as NSString).standardizingPath
                guard path.hasPrefix(home + "/"), seen.insert(path).inserted else { continue }
                guard found.count < limit else { return (found, true) }
                found.append(path)
            }
        }
        return (found, false)
    }

    /// The entries outside the home, read under `root` ("/" on the node): the manager's runtime units and drop-ins, and
    /// the Windows files while `/mnt/c` is mounted. Its generator folders aren't: the manager empties them at each reload.
    static func outsideEntries(uid: uid_t, mounts: String, root: String) -> [ConfigSeal.Watched] {
        let at = { (name: String) in root == "/" ? name : (root as NSString).appendingPathComponent(name) }
        // `transient` takes `.entries`: the manager writes a scope's unit file there each time an app registers its
        // own scope (a browser's start), and removes it as the app exits (`transientEntryMayCome`).
        var items = ["transient", "user.control", "user"].map { folder in
            let name = "/run/user/\(uid)/systemd/\(folder)"
            return ConfigSeal.Watched(name: name, path: at(name), kind: folder == "transient" ? .entries : .folder)
        }
        guard windowsMounted(mounts) else { return items }
        let users = "/mnt/c/Users"
        for user in ((try? FileManager.default.contentsOfDirectory(atPath: at(users))) ?? []).sorted() where !notUsers.contains(user) {
            // Folders only: a junction (`Default User`) or a file (`desktop.ini`) is no user's.
            var info = stat()
            guard lstat(at(users + "/" + user), &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { continue }
            let wslconfig = users + "/" + user + "/.wslconfig"
            let startup = users + "/" + user + "/" + windowsStartup
            items.append(ConfigSeal.Watched(name: wslconfig, path: at(wslconfig), kind: .file))
            // By metadata: read over 9p, and a shortcut's contents aren't what a change is told by.
            items.append(ConfigSeal.Watched(name: startup, path: at(startup), kind: .listing))
        }
        return items
    }

    /// Whether the mounts file at `path` (`/proc/mounts`' form) has `/mnt/c` as a 9p or drvfs mount.
    static func windowsMounted(_ path: String) -> Bool {
        guard let data = FileHandle(forReadingAtPath: path).map({ handle in
            defer { handle.closeFile() }
            return handle.readDataToEndOfFile()
        }) else { return false }
        return String(decoding: data, as: UTF8.self).split(separator: "\n").contains { line in
            let fields = line.split(separator: " ")
            return fields.count >= 3 && fields[1] == "/mnt/c" && (fields[2] == "9p" || fields[2] == "drvfs")
        }
    }

    // MARK: Listings (ST-D18)

    /// A listing's hash: the thing at `path` and each entry under it (links never followed, every one, no cap), each
    /// by its relative name, type, mode, size, inode, mtime and ctime with nanoseconds, and a link's target; never a
    /// file's contents. A write changes ctime, which no one can set back. Absent: hashes as absent. A Windows user's
    /// Startup folder the user's known-startup list names shortcuts of: each known shortcut by its line, and the
    /// folder's own line without its times (`StartupShortcuts`). `targets`: each link's line is followed by its
    /// target's (`targetLine`; the Mac's Homebrew rows, `MacSealList.readsLinkTargets`).
    static func listingHash(_ path: String, targets: Bool = false) -> String {
        guard let lines = listingLines(path, targets: targets) else {
            var hasher = SHA256()
            hasher.update(data: Data("absent".utf8))
            return ConfigSeal.hex(hasher.finalize())
        }
        return listingHash(lines: lines)
    }

    /// The hash of a listing's lines (`listingLines`), as `listingHash` makes it.
    static func listingHash(lines: [String]) -> String {
        var hasher = SHA256()
        for text in lines { hasher.update(data: Data((text + "\n").utf8)) }
        return ConfigSeal.hex(hasher.finalize())
    }

    /// The lines `listingHash` hashes, in order; nil when nothing is at `path`.
    static func listingLines(_ path: String, targets: Bool = false) -> [String]? {
        listingParts(path, targets: targets)?.map(\.line)
    }

    /// The per-entry hashes of a listing, for the card (`ConfigSeal.keyHashes`; the review's R8): each top-level entry
    /// by its name, its lines and those of everything under it hashed as one (16 hex digits), and the folder's own line
    /// as "."; so a card says "git added" or "claude changed, 2.1.333 added", one key per top-level entry whatever the
    /// tree's size. `parts`: `listingParts`', the lines the hash (`listingHash`) is of. Past `maxListingKeys` top-level
    /// entries, none (the card names nothing, as before; the hash is whole either way), so a folder padded with entries
    /// doesn't grow the vault's record by one key each.
    static func listingKeys(_ parts: [(top: String, line: String)]) -> [String: String] {
        var grouped: [String: SHA256] = [:]
        var order: [String] = []
        for part in parts {
            let key = part.top.isEmpty ? "." : part.top
            if grouped[key] == nil {
                guard order.count < maxListingKeys else { return [:] }
                order.append(key)
                grouped[key] = SHA256()
            }
            grouped[key]?.update(data: Data((part.line + "\n").utf8))
        }
        var keys: [String: String] = [:]
        for key in order {
            guard let hasher = grouped[key] else { continue }
            keys[key] = String(ConfigSeal.hex(hasher.finalize()).prefix(16))
        }
        return keys
    }

    /// The most top-level entries a listing's card names (`listingKeys`): Homebrew's `bin`, the largest row here, has 1,213.
    static let maxListingKeys = 4096

    /// `listingLines`' lines, each with the top-level entry it's under ("" for the folder's own line); nil when nothing
    /// is at `path`.
    static func listingParts(_ path: String, targets: Bool = false) -> [(top: String, line: String)]? {
        var parts: [(top: String, line: String)] = []
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        var known: [String: StartupShortcuts.Known] = [:]
        if let startup = StartupShortcuts.startupFolder(path), let list = StartupShortcuts.list(root: startup.root),
           list.contains(where: { $0.user == startup.user }), (info.st_mode & S_IFMT) == S_IFDIR {
            known = StartupShortcuts.knownEntries(in: path, user: startup.user, list: list)
            parts.append(("", "listing known-startup d \(info.st_mode & 0o7777)"))
        } else {
            parts.append(("", "listing " + line(info, path: path, relative: "")))
        }
        walk(path, relative: "", known: known, targets: targets) { top, text in parts.append((top, text)) }
        return parts
    }

    /// One entry's line: its name (its length first, so no name can pass for two), type, mode, size, inode, times.
    static func line(_ info: stat, path: String, relative: String) -> String {
        let type: String
        switch info.st_mode & S_IFMT {
        case S_IFDIR: type = "d"
        case S_IFLNK: type = "l"
        case S_IFREG: type = "f"
        default: type = "o"
        }
        let modified = Platform.Files.modified(info), changed = Platform.Files.changed(info)
        var text = "\(type) \(relative.utf8.count):\(relative) \(info.st_mode & 0o7777) \(info.st_size) \(info.st_ino) "
            + "\(modified.tv_sec).\(modified.tv_nsec) \(changed.tv_sec).\(changed.tv_nsec)"
        if type == "l" { text += targetSaid(path) }
        return text
    }

    /// A listing link's target, at the end of its line: " -> <target>", as ever, for one that holds no newline; else
    /// " ->x <its UTF-8 bytes in hex>" (the re-check's N2: a target's newline could spell the lines after it). The two
    /// can't be one: the first has a space after the arrow. So a listing's hash bytes are unchanged but for such a link.
    static func targetSaid(_ path: String) -> String {
        let target = (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) ?? ""
        guard target.utf8.contains(0x0A) else { return " -> " + target }
        return " ->x " + ConfigSeal.hex(Array(target.utf8))
    }

    /// The line of what the link at `path` (`relative` in the listing) leads to, every link on the way followed (one
    /// `stat`): its type, mode, size, device, inode and times, so a file behind the link rewritten in place, or
    /// replaced, changes the listing (the review's R7: a Cellar binary behind `/opt/homebrew/bin`); "unresolved" when
    /// it leads nowhere. Never its contents.
    static func targetLine(path: String, relative: String) -> String {
        var info = stat()
        guard stat(path, &info) == 0 else { return "t \(relative.utf8.count):\(relative) unresolved" }
        return "t " + String(line(info, path: path, relative: relative).dropFirst(2)) + " dev \(info.st_dev)"
    }

    /// Each entry under `folder` in name order, depth first: folders entered, links never followed (with `targets`,
    /// each link's target's line after its own, `targetLine`); a top-level entry `known` names by its known line.
    /// `add` takes each line with the top-level entry it's under.
    private static func walk(_ folder: String, relative: String, known: [String: StartupShortcuts.Known] = [:], targets: Bool = false,
                             top: String = "", _ add: (String, String) -> Void) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else {
            add(top, "unreadable \(relative.utf8.count):\(relative)")
            return
        }
        for name in names.sorted() {
            let path = (folder as NSString).appendingPathComponent(name)
            let shown = relative.isEmpty ? name : relative + "/" + name
            let under = top.isEmpty ? name : top
            if let line = known[name] {
                add(under, line.hashLine)
                continue
            }
            var info = stat()
            guard lstat(path, &info) == 0 else { continue }
            add(under, line(info, path: path, relative: shown))
            if targets, (info.st_mode & S_IFMT) == S_IFLNK { add(under, targetLine(path: path, relative: shown)) }
            if (info.st_mode & S_IFMT) == S_IFDIR { walk(path, relative: shown, targets: targets, top: under, add) }
        }
    }

    // MARK: Entries (ST-D19)

    /// The names of the folders read as `.entries` in the home (the manager's `transient` folder is one too:
    /// `isTransient`).
    static var entriesNames: Set<String> {
        let rows = Platform.CodeIdentity.isAvailable ? MacSealList.homeEntries : homeEntries
        return Set(rows.filter { $0.1 == .entries }.map { "~/" + $0.0 })
    }

    /// Whether `name` is the manager's runtime units folder, `/run/user/<uid>/systemd/transient` (`outsideEntries`).
    static func isTransient(_ name: String) -> Bool {
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 6 && parts[0].isEmpty && parts[1] == "run" && parts[2] == "user" && !parts[3].isEmpty
            && parts[3].allSatisfy(\.isASCII) && parts[3].allSatisfy(\.isNumber) && parts[4] == "systemd" && parts[5] == "transient"
    }

    /// The lead's accepted hooks (`GitGuard.store`): `<repository key>/accepted.json` and `<repository key>/copy/`.
    static var hooksName: String { "~/" + NodeSealRows.current.hooks }

    /// The lead's accepted hooks record (`GitGuard.Accepted`, `<git-hooks>/<repository key>/accepted.json`): its `told`
    /// flag, which the lead's tool server sets once it told the lead of a baseline, isn't a change of what runs.
    static let acceptedRecord = "accepted.json"

    /// The per-path entry a read cut at `ConfigSeal.maxEntries` carries (no relative path starts with "/"): past the
    /// cut an entry is unseen, so a folder read so is judged as ever (`cameOrWent`), never as entries come and gone.
    static let cutEntry = "/cut"

    /// The per-path entry a folder that couldn't be listed carries, followed by its relative path (`/unreadable/` for
    /// the watched folder itself): what's under it is unseen, as past a cut (a worker's `chmod 000` hides it, then puts
    /// the mode back), so it's judged as ever too.
    static let unreadablePrefix = "/unreadable/"

    /// The per-path entry of the watched folder itself (no entry is named "."): its mode, so a change of it is a change in
    /// place.
    static let ownEntry = "."

    /// Whether the per-path entry `path` marks a read that didn't see everything (`cutEntry`, `unreadablePrefix`).
    /// The per-path entry the vault records for a reserved launch folder that wasn't placed, followed by its relative
    /// path (`LeadVault.Book.markUnplaced`): no walk makes one, so the launch folders differ from their record, and as it's
    /// unseen they're judged as ever (held) until your click seals them as they are.
    static let unplacedPrefix = "/unplaced/"

    static func isUnseen(_ path: String) -> Bool { path == cutEntry || path.hasPrefix(unreadablePrefix) || path.hasPrefix(unplacedPrefix) }

    /// A folder of `.entries`, read as `ConfigSeal.readFolder` reads a folder, in one walk that also says when it was cut
    /// (`cutEntry`) or a folder in it couldn't be listed (`unreadablePrefix`); unlike that read, the folder's own mode
    /// (`ownEntry`) and each folder's are in its lines (`walkEntries`); the hooks record's per-path hash is taken as `GitGuard` reads
    /// it, without its `told` flag (`acceptedRecord`), so that alone is no change in place. A scope's file in the
    /// manager's runtime units folder takes `scopeKind` when the bytes the walk hashed have the manager's form, judged in
    /// the walk itself (never on a second read). `afterWalk`: a test's, run between the walk and the entries' marking.
    static func readEntries(_ watched: ConfigSeal.Watched, afterWalk: (() -> Void)? = nil) -> ConfigSeal.FolderRead {
        var hasher = SHA256()
        var info = stat()
        guard lstat(watched.path, &info) == 0 else {
            hasher.update(data: Data("absent".utf8))
            let absent = ConfigSeal.hex(hasher.finalize())
            return ConfigSeal.FolderRead(hash: absent, countingHash: absent, entries: [:])
        }
        var entries: [String: String] = [:]
        var count = 0
        var unreadable: [String] = []
        let add = { (text: String, path: String?, mtime: Int) in
            let line = Data((text + "\n").utf8)
            hasher.update(data: line)
            if let path { entries[path] = entryFingerprint(text) + " \(text.prefix(1)) \(mtime)" }
        }
        // The Mac node's writers create directories. A link to one must not qualify as that directory
        // coming or going, even when the target is empty. Keep watching its contents as before.
        if Platform.CodeIdentity.isAvailable, watched.name == runName || watched.name == hooksName,
           (info.st_mode & S_IFMT) == S_IFLNK {
            let target = try? FileManager.default.destinationOfSymbolicLink(atPath: watched.path)
            add("link " + (target ?? "unreadable"), unreadablePrefix + ownEntry, 0)
        }
        add("d \(ownEntry) \(info.st_mode & 0o7777)", ownEntry, Int(Platform.Files.modified(info).tv_sec))
        var scopes: Set<String>? = isTransient(watched.name) ? [] : nil
        let cut = walkEntries(watched.path, relative: "", count: &count, unreadable: &unreadable, scopes: &scopes, add)
        afterWalk?()
        for path in scopes ?? [] where ConfigSeal.entryKind(entries[path]) == "f" {
            var words = (entries[path] ?? "").split(separator: " ").map(String.init)
            words[1] = scopeKind
            entries[path] = words.joined(separator: " ")
        }
        if cut { entries[cutEntry] = ConfigSeal.hex(SHA256.hash(data: Data("cut".utf8)).prefix(8)) + " o 0" }
        for relative in unreadable {
            entries[unreadablePrefix + relative] = ConfigSeal.hex(SHA256.hash(data: Data("unreadable \(relative)".utf8)).prefix(8)) + " o 0"
        }
        let hash = ConfigSeal.hex(hasher.finalize())
        var read = ConfigSeal.FolderRead(hash: hash, countingHash: hash, entries: entries)
        guard watched.name == hooksName else { return read }
        for (path, entry) in read.entries {
            let parts = path.split(separator: "/")
            guard parts.count == 2, parts[1] == Substring(acceptedRecord), ConfigSeal.entryKind(entry) == "f" else { continue }
            let file = (watched.path as NSString).appendingPathComponent(path)
            var info = stat()
            guard lstat(file, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
                  let data = ConfigSeal.regularContents(file, limit: 1 << 20, followLink: false),
                  var record = try? JSONDecoder().decode(GitGuard.Accepted.self, from: data) else { continue }
            // What GitGuard reads (a key given twice: its decoder's choice, not another parser's), told left out.
            record.told = nil
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            guard let canonical = try? encoder.encode(record) else { continue }
            let line = "f \(path) \(info.st_mode & 0o777) told-free " + ConfigSeal.hex(SHA256.hash(data: canonical))
            var words = entry.split(separator: " ").map(String.init)
            words[0] = ConfigSeal.hex(SHA256.hash(data: Data(line.utf8)).prefix(8))
            read.entries[path] = words.joined(separator: " ")
        }
        return read
    }

    /// One folder under a watched one and what it holds, as the watched folder's read lists them (its own line, then
    /// each entry under it, by `relative` and on, `entryFingerprint`), for `LeadVault.Book.pruneLaunches` to compare
    /// with the record; nil when it isn't a folder, or something in it can't be listed, or the walk was cut.
    static func folderEntries(_ folder: String, relative: String) -> [String: String]? {
        var info = stat()
        guard lstat(folder, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return nil }
        var entries = [relative: entryFingerprint(folderEntryLine(relative, mode: info.st_mode))]
        var count = 0, unreadable: [String] = [], scopes: Set<String>? = nil
        let cut = walkEntries(folder, relative: relative, count: &count, unreadable: &unreadable, scopes: &scopes) { text, path, _ in
            if let path { entries[path] = entryFingerprint(text) }
        }
        return cut || !unreadable.isEmpty ? nil : entries
    }

    /// `ConfigSeal.readFolder`'s walk: each entry under `folder` in name order (`.DS_Store` left out), one line each,
    /// links read and never followed, at most `ConfigSeal.maxEntries`; true when it was cut there. A folder's line also
    /// carries its mode (`st_mode & 0o7777`, as `listingHash`'s), and each folder that can't be listed is added to
    /// `unreadable`. With `scopes` (the manager's runtime units folder), each top-level scope's regular file
    /// (`isScopeFile`) of at most `scopeLimit` bytes is read whole once (no link followed): its line's digest is of
    /// those bytes, and it's added to `scopes` when those same bytes have the manager's form (`hasScopeForm`).
    private static func walkEntries(_ folder: String, relative: String, count: inout Int, unreadable: inout [String],
                                    scopes: inout Set<String>?, _ line: (String, String?, Int) -> Void) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else {
            line("unreadable \(relative)", nil, 0)
            unreadable.append(relative)
            return false
        }
        for name in names.sorted() where name != ".DS_Store" {
            count += 1
            guard count <= ConfigSeal.maxEntries else {
                line("cut", nil, 0)
                return true
            }
            let path = (folder as NSString).appendingPathComponent(name)
            let shown = relative.isEmpty ? name : relative + "/" + name
            var info = stat()
            guard lstat(path, &info) == 0 else { continue }
            let mtime = Int(Platform.Files.modified(info).tv_sec)
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                line(folderEntryLine(shown, mode: info.st_mode), shown, mtime)
                if walkEntries(path, relative: shown, count: &count, unreadable: &unreadable, scopes: &scopes, line) { return true }
            case S_IFLNK:
                line("l \(shown) -> " + ((try? FileManager.default.destinationOfSymbolicLink(atPath: path)) ?? ""), shown, mtime)
            case S_IFREG:
                let digest: String
                if scopes != nil, relative.isEmpty, isScopeFile(name),
                   let data = ConfigSeal.regularContents(path, limit: scopeLimit, followLink: false) {
                    digest = ConfigSeal.hex(SHA256.hash(data: data))
                    if hasScopeForm(data) { scopes?.insert(shown) }
                    line(fileEntryLine(shown, mode: info.st_mode, digest: digest), shown, mtime)
                    continue
                }
                switch ConfigSeal.contentsDigest(path, followLink: false) {
                case .digest(let hex): digest = hex
                case .other: digest = "other"
                case .unreadable: digest = "unreadable"
                // Past the look's bound for a file (main's `ConfigSeal.readLimit`): told by its metadata.
                case .big(let big): digest = big
                }
                line(fileEntryLine(shown, mode: info.st_mode, digest: digest), shown, mtime)
            default:
                line("o \(shown)", shown, mtime)
            }
        }
        return false
    }

    /// For the vault's look (`LeadVault`'s `judge`): when `key` names a folder of `.entries` that `recorded` has sealed
    /// and that changed by entries added or removed only (none of the ones in both changed in place, by their
    /// `FolderRead.entries` hashes; in the accepted hooks, only what `hookEntryMayCome` lets come; in the launch folders,
    /// only what `launchEntryMayCome` lets come, by the reservations `now` names under `launchesKey`), the per-path hashes
    /// to record with `now`'s hash: `now`'s, with the removed ones kept, so one that comes back changed is a change. nil
    /// otherwise, and for a read that didn't see everything on either side (`isUnseen`: cut, or a folder unreadable):
    /// judged as ever.
    static func cameOrWent(key: String, recorded: [String: String], now: [String: String], home: String = VibePaths.home) -> String? {
        let name = ConfigSeal.name(ofKey: key)
        guard entriesNames.contains(name) || isTransient(name), let was = recorded[key], let hash = now[key], was != hash,
              let before = recorded[ConfigSeal.keysKey(of: key)], let after = now[ConfigSeal.keysKey(of: key)] else { return nil }
        let old = ConfigSeal.decode(before), new = ConfigSeal.decode(after)
        guard !old.keys.contains(where: isUnseen), !new.keys.contains(where: isUnseen) else { return nil }
        for (path, entry) in old {
            if let current = new[path], ConfigSeal.entryHash(current) != ConfigSeal.entryHash(entry) { return nil }
        }
        // A compiled twin (`*.zwc`, any case) coming or going is judged as ever, so held: zsh's `source` of a session's
        // snapshot runs `<snapshot>.zwc` in its place (the re-check's N1), and no session's start writes one.
        for path in Set(old.keys).symmetricDifference(new.keys) where MacSealList.isTwin(path) { return nil }
        if name == hooksName {
            for (path, entry) in new where old[path] == nil {
                guard hookEntryMayCome(path, entry: entry, old: old, new: new, home: home) else { return nil }
            }
        }
        if name == runName {
            let allowed = ConfigSeal.decode(now[launchesKey] ?? "")
            for (path, entry) in new where old[path] == nil {
                guard launchEntryMayCome(path, entry: entry, allowed: allowed) else { return nil }
            }
        }
        var kept = old.merging(new) { $1 }
        if isTransient(name) {
            for (path, entry) in new where old[path] == nil {
                guard transientEntryMayCome(path, entry: entry) else { return nil }
            }
            // A scope gone is kept as a tombstone of its last hash (`tombstone`), so one back under its name changed is
            // held (the first loop above), for `tombstoneLooks` looks; then it goes, so the folder doesn't keep every
            // app's start for good. A look that would keep more than `maxTombstones` is judged as ever.
            var tombstones = 0
            for (path, entry) in old where new[path] == nil && isScopeFile(path) {
                kept[path] = tombstone(entry)
                if kept[path] != nil { tombstones += 1 }
            }
            guard tombstones <= maxTombstones else { return nil }
        }
        return ConfigSeal.encode(kept)
    }

    /// Whether `path`, an entry of the manager's runtime units folder (`transient`) that wasn't there, comes as no
    /// change: a scope's unit file at its top, which the manager writes when an app registers a scope of its own (a
    /// browser's `app-<id>-<pid>.scope`, measured on the node 2026-11-17) and removes when the scope goes, and only in
    /// the form the manager writes for one (`scopeKind`, `hasScopeForm`: its header, and no dependency or trigger the
    /// manager would act on at its next reload). A scope is never started from its file (the manager makes scopes
    /// only through its API). Anything else (a file in another form, a service, a timer, a drop-in folder, a link, a
    /// file deeper down, a scope's file changed in place) holds, as the folder's change did. What bounds the rest (the
    /// step 8 sweep's review): the worker could make a scope with `OnFailure=` through the manager's API (`systemd-run
    /// --user --scope -p OnFailure=…`), which writes a file of that form that holds here, or none the seal reads if the
    /// scope is gone by the next look; `/run` is emptied at reboot.
    static func transientEntryMayCome(_ path: String, entry: String) -> Bool {
        isScopeFile(path) && ConfigSeal.entryKind(entry) == scopeKind
    }

    /// The per-path entry's kind (in place of `f`) of a top-level scope's file in the manager's runtime units folder
    /// whose contents, the very bytes the walk hashed, have the form the manager writes for a scope (`hasScopeForm`,
    /// judged in `walkEntries`).
    static let scopeKind = "s"

    /// A scope's file read whole at most (the manager's are a few hundred bytes).
    static let scopeLimit = 64 << 10

    /// The first line the manager writes in each transient unit's file (`unit_make_transient`, systemd 255; read on
    /// the node 2026-11-17).
    static let transientHeader = "# This is a transient unit file, created programmatically via the systemd API. Do not edit."

    /// The keys, by section, the manager writes in a scope's file for the properties an app may give a scope it makes
    /// through the manager's API (systemd 255's `bus_unit_set_transient_property` and `bus_scope_set_property`, with
    /// systemd.resource-control(5)'s resource-control keys and systemd.kill(5)'s): what describes the scope, its slice
    /// (a slice runs nothing), its delegation, its limits and accounting, how it's stopped, and the ordering lines
    /// (`After=`, `Before=`, which start and stop nothing). Never a dependency or a trigger (`Wants=`, `Requires=`,
    /// `Requisite=`, `Upholds=`, `BindsTo=`, `PartOf=`, `Conflicts=`, `OnFailure=`, `OnSuccess=`, `PropagatesStopTo=`,
    /// `StopPropagatedFrom=`, `JoinsNamespaceOf=`, `RequiresMountsFor=`), an action (`FailureAction=`, `SuccessAction=`,
    /// `JobTimeoutAction=`), a condition, or a key that loads a program or names a path (`BPFProgram=`,
    /// `IPIngressFilterPath=`, `IPEgressFilterPath=`, `NFTSet=`, `SocketBind*=`).
    static let scopeKeys: [String: Set<String>] = [
        "Unit": ["Description", "Documentation", "SourcePath", "DefaultDependencies", "CollectMode", "SurviveFinalKillSignal",
                 "After", "Before"],
        "Scope": [
            "Slice", "Delegate", "DelegateControllers", "DelegateSubgroup", "OOMPolicy", "RuntimeMaxSec", "RuntimeRandomizedExtraSec",
            "KillMode", "KillSignal", "RestartKillSignal", "SendSIGHUP", "SendSIGKILL", "FinalKillSignal", "WatchdogSignal",
            "CPUAccounting", "CPUWeight", "StartupCPUWeight", "CPUShares", "StartupCPUShares", "CPUQuota", "CPUQuotaPeriodSec",
            "AllowedCPUs", "StartupAllowedCPUs", "AllowedMemoryNodes", "StartupAllowedMemoryNodes",
            "MemoryAccounting", "MemoryMin", "MemoryLow", "StartupMemoryLow", "MemoryHigh", "StartupMemoryHigh", "MemoryMax",
            "StartupMemoryMax", "MemorySwapMax", "StartupMemorySwapMax", "MemoryZSwapMax", "StartupMemoryZSwapMax",
            "MemoryZSwapWriteback", "MemoryLimit", "TasksAccounting", "TasksMax",
            "IOAccounting", "IOWeight", "StartupIOWeight", "IODeviceWeight", "IOReadBandwidthMax", "IOWriteBandwidthMax",
            "IOReadIOPSMax", "IOWriteIOPSMax", "IODeviceLatencyTargetSec", "BlockIOAccounting", "BlockIOWeight",
            "StartupBlockIOWeight", "BlockIODeviceWeight", "BlockIOReadBandwidth", "BlockIOWriteBandwidth",
            "IPAccounting", "IPAddressAllow", "IPAddressDeny", "DevicePolicy", "DeviceAllow", "DisableControllers",
            "ManagedOOMSwap", "ManagedOOMMemoryPressure", "ManagedOOMMemoryPressureLimit", "ManagedOOMPreference",
            "MemoryPressureWatch", "MemoryPressureThresholdSec",
        ],
    ]

    /// Whether `data` has the form the manager writes for a scope: UTF-8 with no carriage return or NUL (which its
    /// reader ends a line at), `transientHeader` first, then only empty lines, `[Unit]` or `[Scope]`, and `Key=value`
    /// lines of `scopeKeys` for the section they're in, the key as written (no whitespace around it), no line
    /// continued (a trailing backslash) and no other comment.
    static func hasScopeForm(_ data: Data) -> Bool {
        guard !data.contains(0x0D), !data.contains(0), let text = String(data: data, encoding: .utf8) else { return false }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last == "" { lines.removeLast() }
        guard lines.first == Substring(transientHeader) else { return false }
        var section: String?
        for line in lines.dropFirst() {
            if line.isEmpty { continue }
            guard !line.hasSuffix("\\") else { return false }
            if line.hasPrefix("[") {
                guard line == "[Unit]" || line == "[Scope]" else { return false }
                section = String(line.dropFirst().dropLast())
                continue
            }
            guard let section, let equals = line.firstIndex(of: "="), scopeKeys[section]?.contains(String(line[..<equals])) == true else { return false }
        }
        return true
    }

    /// How many looks that record the manager's runtime units folder a scope gone stays as a tombstone of its last
    /// hash (`cameOrWent`).
    static let tombstoneLooks = 64

    /// The most tombstones the folder's record keeps: a look that would keep more is judged as ever.
    static let maxTombstones = 1024

    /// The per-path entry's kind of a scope gone (`tombstone`): its hash, and the looks it has left in place of a time.
    static let goneKind = "g"

    /// What a look that doesn't see a scope keeps of its recorded `entry`: a tombstone of its hash with
    /// `tombstoneLooks` looks left when it was there, one look fewer when it was a tombstone, nil past its last.
    static func tombstone(_ entry: String) -> String? {
        let words = entry.split(separator: " ").map(String.init)
        guard words.count == 3 else { return nil }
        let left = words[1] == goneKind ? (Int(words[2]) ?? 0) - 1 : tombstoneLooks
        return left > 0 ? "\(words[0]) \(goneKind) \(left)" : nil
    }

    /// A top-level name `<unit>.scope`, not hidden.
    static func isScopeFile(_ path: String) -> Bool {
        !path.contains("/") && !path.hasPrefix(".") && path.hasSuffix(".scope") && path.count > ".scope".count
    }

    /// The vault's look: each `.entries` key of `now` not `held` whose change is entries added or removed only
    /// (`cameOrWent`) is recorded in `recorded` as it is, its removed entries kept, and its per-path hashes in `hashes`
    /// set the same, so what the rest of the look seals from `hashes` keeps them too.
    static func recordCameOrWent(_ now: [String: String], hashes: inout [String: String], recorded: inout [String: String], held: Set<String>, home: String) {
        for key in now.keys where !held.contains(key) {
            guard let kept = cameOrWent(key: key, recorded: recorded, now: hashes, home: home) else { continue }
            recorded[key] = now[key]
            recorded[ConfigSeal.keysKey(of: key)] = kept
            hashes[ConfigSeal.keysKey(of: key)] = kept
        }
    }

    /// Whether `path`, an entry of the accepted hooks that wasn't there (`old`, as sealed), comes as no change. Git takes
    /// the lead's hooks from `<key>/copy/hooks` (`GitGuard.command`'s core.hooksPath): a file there that isn't a shim
    /// would run as the lead's tool server. So only GitGuard's baseline of a repository the seal hasn't seen comes (its
    /// folders, its copies in `run`, which a shim runs as branch code, its shims, and its record), and only whole: with
    /// its record in the same look (`new`), as GitGuard puts a store in place by one rename (`GitGuard.staging`); and
    /// the record of one already there (a store sealed without one, whose copy a baseline then swaps, as it was, and
    /// whose record it adds). Anything else added under a repository's folder waits for the user.
    static func hookEntryMayCome(_ path: String, entry: String, old: [String: String], new: [String: String], home: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let kind = ConfigSeal.entryKind(entry)
        if path == ownEntry { return kind == "d" }  // The folder itself, made.
        guard let store = parts.first, !store.isEmpty, !parts.contains("") else { return false }
        if parts.count == 2, parts[1] == acceptedRecord { return kind == "f" }
        guard !old.keys.contains(where: { $0 == store || $0.hasPrefix(store + "/") }) else { return false }
        guard ConfigSeal.entryKind(new[store + "/" + acceptedRecord]) == "f" else { return false }
        let rest = Array(parts.dropFirst())
        switch rest.count {
        case 0: return kind == "d"
        case 1: return rest[0] == "copy" && kind == "d"
        case 2: return rest[0] == "copy" && (rest[1] == "hooks" || rest[1] == "run") && kind == "d"
        default:
            guard rest[0] == "copy" else { return false }
            if rest[1] == "run" { return true }
            return rest[1] == "hooks" && rest.count == 3 && kind == "f"
                && shimHashes(store: store, hook: rest[2], path: path, home: home).contains(ConfigSeal.entryHash(entry) ?? "")
        }
    }

    /// The per-path hashes (`FolderRead.entries`') a shim GitGuard writes at `path` for `hook` of repository `store`
    /// would have: `GitGuard.shim` running that hook's copy (`GitGuard.runCopy`, under the node root,
    /// as written or with its links resolved), mode 0700. Whatever a shim runs, it runs as branch code.
    static func shimHashes(store: String, hook: String, path: String, home: String) -> Set<String> {
        let node = Platform.CodeIdentity.isAvailable
            ? URL(fileURLWithPath: Platform.Service.nodeRoot(accountHome: home), isDirectory: true)
            : VibePaths.root
        let roots = [node, node.resolvingSymlinksInPath()]
        return Set(roots.map { root in
            let runs = root.appendingPathComponent("lead/git-hooks/\(store)", isDirectory: true).appendingPathComponent("copy", isDirectory: true)
                .appendingPathComponent("run", isDirectory: true).appendingPathComponent(hook).path
            let digest = ConfigSeal.hex(SHA256.hash(data: Data(GitGuard.shim(running: runs).utf8)))
            return ConfigSeal.hex(SHA256.hash(data: Data("f \(path) \(0o700) \(digest)\n".utf8)).prefix(8))
        })
    }

    // MARK: Launch folders

    /// The roles' launch folders (`LeadVault.runFolder`: `run/<repository key>/<name>/`).
    static var runName: String { "~/" + NodeSealRows.current.run }

    /// Where the vault's look puts the launch folders it reserved (`withLaunches`), beside the hashes it made itself:
    /// each entry a reserved launch may bring, by its path under the launch folders, and the per-path hash it must
    /// have (`ConfigSeal.encode`; a repository's folder: `anyFolder`). A vault key (`#`), so never a watched thing,
    /// never sealed.
    static let launchesKey = ConfigSeal.keyPrefix + "#launches"

    /// `launchesKey`'s value for a repository's folder (`<key>`): any folder comes, whatever its mode.
    static let anyFolder = "d"

    /// What `LeadLaunch.prepare` and `prepareCodex` write in a launch folder (on Linux `prepare` then gives some inline,
    /// and never writes them).
    static let launchFiles: Set<String> = ["prompt.md", "mcp.json", "settings.json", "codex-config.json"]

    /// A launch folder's name: this, then a fresh UUID (`LeadVault.newLaunchName`). Each launch of the node writes
    /// its own, once (`LeadVault.placeLaunch`).
    static let launchPrefix = "launch-"

    /// Whether `name` is a launch folder's name as `LeadVault.newLaunchName` makes one.
    static func isLaunchName(_ name: String) -> Bool {
        name.hasPrefix(launchPrefix) && UUID(uuidString: String(name.dropFirst(launchPrefix.count))) != nil
            && name == launchPrefix + String(name.dropFirst(launchPrefix.count)).uppercased()
    }

    /// A regular file's line in a walk (`walkEntries`).
    static func fileEntryLine(_ path: String, mode: mode_t, digest: String) -> String {
        "f \(path) \(mode & 0o777) \(digest)"
    }

    /// A folder's line in a walk (`walkEntries`).
    static func folderEntryLine(_ path: String, mode: mode_t) -> String {
        "d \(path) \(mode & 0o7777)"
    }

    /// The per-path hash of a walk's line (`FolderRead.entries`' first word).
    static func entryFingerprint(_ line: String) -> String {
        ConfigSeal.hex(SHA256.hash(data: Data((line + "\n").utf8)).prefix(8))
    }

    /// The entries the launch folder `name` of repository `key` brings when the node placed it as reserved
    /// (`LeadVault.placeLaunch`): the folder (0700) and each file (0600) with the digest of its contents
    /// (`WalletStamp.digest`), by their per-path hashes.
    static func reservedEntries(key: String, name: String, files: [String: String]) -> [String: String] {
        let folder = key + "/" + name
        var entries = [folder: entryFingerprint(folderEntryLine(folder, mode: 0o700))]
        for (file, digest) in files {
            entries[folder + "/" + file] = entryFingerprint(fileEntryLine(folder + "/" + file, mode: 0o600, digest: digest))
        }
        return entries
    }

    /// The vault's hook (`LeadVault`'s `sealConfig`): `hashes` with the launches `teams` reserved and still open at
    /// `now` under `launchesKey` when it holds the node's launch folders' hash, and without that key otherwise, whoever
    /// sent it.
    static func withLaunches(_ hashes: [String: String], teams: [String: LeadVault.Book.Team], now: Double) -> [String: String] {
        var hashes = hashes
        hashes[launchesKey] = nil
        guard hashes[ConfigSeal.keyPrefix + runName] != nil else { return hashes }
        hashes[launchesKey] = ConfigSeal.encode(launches(teams, now: now))
        return hashes
    }

    /// Each entry the launch folders the vault reserved and are still open at `now` may bring (`reservedEntries`), and
    /// each of their repositories' folders (`anyFolder`). Only these: no launch comes by its role's name, and no
    /// folder by its form alone. A reservation is the node's, made by the app or the repository's lead before the
    /// launch writes a byte (`LeadVault.placeLaunch`), and it goes once its entries were sealed
    /// (`LeadVault.Book.closeLaunches`).
    static func launches(_ teams: [String: LeadVault.Book.Team], now: Double) -> [String: String] {
        var allowed: [String: String] = [:]
        for (key, team) in teams {
            for (name, reserved) in team.launchFolders ?? [:] where reserved.isOpen(at: now) {
                allowed[key] = anyFolder
                allowed.merge(reservedEntries(key: key, name: name, files: reserved.files)) { $1 }
            }
        }
        return allowed
    }

    /// Whether `path`, an entry of the launch folders that wasn't there, comes as no change: the folder itself, a
    /// repository's folder that holds an open reservation, or exactly an entry a reservation names with the hash it
    /// names (`launches`: the folder, mode 0700; each file, mode 0600, with the bytes the launch wrote). Anything else
    /// (a launch folder no reservation names, a role's name, another file in a reserved folder, one with other bytes
    /// or mode, a link, anything deeper) holds the team, as a `.folder`'s change would, and so does any entry changed
    /// in place (`cameOrWent`'s first rule).
    static func launchEntryMayCome(_ path: String, entry: String, allowed: [String: String]) -> Bool {
        let kind = ConfigSeal.entryKind(entry)
        if path == ownEntry { return kind == "d" }  // The folder itself, made.
        guard let expected = allowed[path] else { return false }
        if expected == anyFolder { return kind == "d" && !path.contains("/") }
        return ConfigSeal.entryHash(entry) == expected
    }
}
