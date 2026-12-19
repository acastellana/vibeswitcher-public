import Foundation
import VibeCore

/// The Mac's root helper, `vibeswitcher-trust` (the two-node design, "The root helper"; Linux's is the Python script
/// scripts/endpoint/vibeswitcher-trust, and this does what that does, less the reader grant, the blocks and the hint,
/// which a Mac's trust file doesn't have): the one program that changes this Mac's trust file,
/// `/Library/Application Support/VibeSwitcher/node-<uid>.trust`.
///
///     sudo -k '/Library/Application Support/VibeSwitcher/vibeswitcher-trust' --add 'node <64 hex> <stable id> <name>' --from 0
///     sudo -k '/Library/Application Support/VibeSwitcher/vibeswitcher-trust' --remove <stable id> --from 1
///
/// **Its input is its arguments and sudo's `SUDO_UID`, nothing else**: no file of the user's is read, no environment
/// variable chooses a path. As root it checks the arguments' grammar before anything is opened; opens the folder chain
/// by descriptor (`O_NOFOLLOW`, `openat`), each folder root's, writable by neither group nor others, no ACL; takes
/// `flock` on the root-only lock file `.trust.lock` in that folder, waiting at most 10 s; reads the file (**only an
/// absent file is generation 0**; an unreadable or malformed one refuses the edit; the generation must be exactly
/// `--from`); at first creation derives the `owner` itself from the root-owned Tailscale's `status --json` `Self`;
/// builds the whole new file at `from + 1` (kept even when no peer is left); shows on the terminal the exact bytes,
/// their SHA-256 and, for a pin, the disclosure; and only on `yes` writes a temporary file in the folder, `fsync`s it,
/// renames it over, `fsync`s the folder, prints `written: generation N, <digest>`, and **ends: it runs nothing after
/// writing.** The caller (`vibeswitcher nodes pin`) asks the node to read the file again, unprivileged.
public enum MacTrustHelper {
    public static let name = "vibeswitcher-trust"
    public static let lockName = ".trust.lock"
    static let temporaryName = ".trust.new"
    /// The disclosure printed at pin approval (the design's words, both sides').
    public static let disclosure = "Pinning linuxhost sends it this Mac's session titles, first lines of waiting questions, relative project folders, card titles and load. Any program of your account on linuxhost can read them, even with browser reads off; once linuxhost's reads are on, so can programs on your devices that read linuxhost, including other accounts on those devices. Blocking a device on the Mac doesn't block it on linuxhost. A secret typed into a title can travel. Removing the pin stops future sends; it can't recall what was sent."
    static let prompt = "Type yes to write it: "

    public struct Refused: Error, Equatable, Sendable {
        public let why: String
        public init(_ why: String) { self.why = why }
    }

    /// What production fixes and a test gives: in the node's build these are the defaults, and nothing a caller of the
    /// installed program controls reaches any of them.
    public struct Seams: Sendable {
        /// The top of the folder chain: `Library/Application Support/VibeSwitcher/` below it.
        public var base = "/"
        /// The uid this program must run as, and how a file's owner is read (a test's own uid standing for root's).
        public var rootUID: uid_t = 0
        public var owner: @Sendable (String, uid_t) -> uid_t = { $1 }
        /// nil: sudo's `SUDO_UID`.
        public var sudoUID: String?
        /// This Mac's Tailscale status by the root-owned copy (`Tailnet.macStatus`): the owner at first creation.
        public var status: @Sendable () -> Result<NodeWire.Value, WebTokens.Refusal> = { Tailnet.macStatus() }
        /// Where the proposal is shown and the answer read.
        public var ttyIn = "/dev/tty"
        public var ttyOut = "/dev/tty"
        /// Seconds to wait for another change's lock.
        public var lockWait: TimeInterval = 10

        public init() {}
    }

    public enum Operation: Equatable, Sendable {
        case add(NodePin)
        case remove(String)
    }

    static let usage = Refused("usage: \(name) --add '<node line>' | --remove <stable id>, then --from <generation>")

    /// `(operation, from)`: the grammar, checked before anything is opened.
    static func parse(_ arguments: [String]) -> Result<(operation: Operation, from: UInt64), Refused> {
        guard arguments.count == 4, arguments[2] == "--from", let start = number(arguments[3]), start < UInt64(Int64.max) else {
            return .failure(usage)
        }
        switch arguments[0] {
        case "--add":
            // Exactly the displayed line: `node`, then the three fields in the trust file's grammar, single spaces.
            guard let pin = NodePin(line: arguments[1]) else {
                return .failure(.init("--add takes the line `nodes show` prints: `node <64 lowercase hex> <stable id> <name>`"))
            }
            return .success((.add(pin), start))
        case "--remove":
            guard TrustFile.isStableID(arguments[1]) else { return .failure(.init("a stable id is 4 to 40 letters and digits")) }
            return .success((.remove(arguments[1]), start))
        default:
            return .failure(usage)
        }
    }

    /// A decimal number as the trust file writes one: digits, no leading zero (but `0` itself), at most 2^63 - 1
    /// (`TrustFile`'s and the Linux helper's one bound).
    static func number(_ text: String) -> UInt64? {
        guard (1...19).contains(text.utf8.count), text.utf8.allSatisfy({ (48...57).contains($0) }),
              text == "0" || text.utf8.first != UInt8(ascii: "0"), let value = UInt64(text), value <= UInt64(Int64.max) else { return nil }
        return value
    }

    private static func errorWords(_ code: Int32) -> String { String(cString: strerror(code)) }

    /// Why `fd` (opened as `path`) isn't root's alone, or nil. `only`: no group or other access at all (the lock).
    private static func rootsAlone(_ fd: Int32, _ path: String, folder: Bool, only: Bool = false, seams: Seams) -> Refused? {
        var info = stat()
        guard fstat(fd, &info) == 0 else { return Refused("\(path) can't be read (\(errorWords(errno)))") }
        let mode = UInt32(info.st_mode)
        guard mode & UInt32(S_IFMT) == UInt32(folder ? S_IFDIR : S_IFREG) else { return Refused("\(path) is not a \(folder ? "folder" : "regular file")") }
        guard seams.owner(path, info.st_uid) == 0 else { return Refused("\(path) is not owned by root") }
        guard mode & UInt32(only ? 0o077 : 0o022) == 0 else {
            return Refused("\(path) is \(only ? "open to" : "writable by") its group or others (mode \(String(mode & 0o7777, radix: 8)))")
        }
        switch Keep.Files.hasExtendedACL(fd) {
        case false?: return nil
        case true?: return Refused("\(path) carries an access control list")
        case nil: return Refused("the access control list of \(path) can't be read")
        }
    }

    /// The trust file's folder, opened by descriptor from `base` down, each step root's alone.
    private static func openFolder(_ components: [String], seams: Seams) -> Result<(fd: Int32, path: String), Refused> {
        var held = open(seams.base, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard held >= 0 else { return .failure(.init("\(seams.base) can't be opened (\(errorWords(errno)))")) }
        var walked = seams.base == "/" ? "" : seams.base
        if let why = rootsAlone(held, seams.base, folder: true, seams: seams) {
            _ = close(held)
            return .failure(why)
        }
        for name in components {
            walked += "/" + name
            let next = openat(held, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            let code = errno
            _ = close(held)
            guard next >= 0 else {
                return .failure(.init(code == ENOENT ? "\(walked) is missing: the node's install makes it (scripts/install-node-mac.sh)"
                                          : "\(walked) can't be opened as a folder, or is a link (\(errorWords(code)))"))
            }
            held = next
            if let why = rootsAlone(held, walked, folder: true, seams: seams) {
                _ = close(held)
                return .failure(why)
            }
        }
        return .success((held, walked))
    }

    /// The lock: a root-only regular file in the folder, held until the change ends (`change` gives it back).
    private static func takeLock(_ folder: Int32, _ path: String, seams: Seams) -> Result<Int32, Refused> {
        let lock = openat(folder, lockName, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard lock >= 0 else { return .failure(.init("\(path)/\(lockName) can't be opened (\(errorWords(errno)))")) }
        if let why = rootsAlone(lock, path + "/" + lockName, folder: false, only: true, seams: seams) {
            _ = close(lock)
            return .failure(why)
        }
        let deadline = Platform.Clock.steadyDate().addingTimeInterval(seams.lockWait)
        while flock(lock, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR, Platform.Clock.steadyDate() < deadline else {
                _ = close(lock)
                return .failure(.init("another change holds the trust"))
            }
            usleep(50_000)
        }
        return .success(lock)
    }

    /// The trust file's bytes; nil when there is none.
    private static func readTrust(_ folder: Int32, _ leaf: String, _ path: String, seams: Seams) -> Result<Data?, Refused> {
        let fd = openat(folder, leaf, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            return errno == ENOENT ? .success(nil) : .failure(.init("\(path) can't be opened, or is a link (\(errorWords(errno))): it isn't edited"))
        }
        defer { _ = close(fd) }
        if let why = rootsAlone(fd, path, folder: false, seams: seams) { return .failure(.init(why.why + ": it isn't edited")) }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count <= TrustFile.mostBytes {
            let count = read(fd, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { return .failure(.init("\(path) can't be read (\(errorWords(errno))): it isn't edited")) }
            if count == 0 { break }
            data.append(contentsOf: buffer[0..<count])
        }
        return .success(data)
    }

    private static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        var sent = 0
        let bytes = [UInt8](data)
        while sent < bytes.count {
            let wrote = bytes[sent...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if wrote < 0, errno == EINTR { continue }
            guard wrote > 0 else { return false }
            sent += wrote
        }
        return true
    }

    /// Shows the proposal on the terminal and reads the answer: true only for exactly `yes`.
    private static func ask(_ proposal: Data, seams: Seams) -> Result<Bool, Refused> {
        let same = seams.ttyIn == seams.ttyOut
        let out = same ? open(seams.ttyOut, O_RDWR | O_NOCTTY | O_CLOEXEC) : open(seams.ttyOut, O_WRONLY | O_APPEND | O_CREAT | O_NOCTTY | O_CLOEXEC, 0o600)
        guard out >= 0 else { return .failure(.init("no terminal to show the change on (\(errorWords(errno)))")) }
        defer { _ = close(out) }
        guard writeAll(out, proposal) else { return .failure(.init("the terminal can't be written (\(errorWords(errno)))")) }
        // Opened only now: a test's file is answered after the proposal is there to read.
        let source = same ? out : open(seams.ttyIn, O_RDONLY | O_NOCTTY | O_CLOEXEC)
        guard source >= 0 else { return .failure(.init("the terminal can't be read (\(errorWords(errno)))")) }
        defer { if source != out { _ = close(source) } }
        var answer: [UInt8] = []
        while answer.count < 16, answer.last != 0x0A {
            var byte: UInt8 = 0
            let got = read(source, &byte, 1)
            if got < 0, errno == EINTR { continue }
            guard got >= 0 else { return .failure(.init("the terminal can't be read (\(errorWords(errno)))")) }
            if got == 0 { break }
            answer.append(byte)
        }
        return .success(answer == Array("yes\n".utf8) || answer == Array("yes".utf8))
    }

    /// One change, whole: the line said once it is written.
    public static func change(_ arguments: [String], seams: Seams = Seams()) -> Result<String, Refused> {
        guard geteuid() == seams.rootUID else { return .failure(.init("run it with sudo: only root changes the trust")) }
        let uidText = seams.sudoUID ?? ProcessInfo.processInfo.environment["SUDO_UID"] ?? ""
        guard (1...10).contains(uidText.utf8.count), uidText.utf8.allSatisfy({ (48...57).contains($0) }), uidText.utf8.first != UInt8(ascii: "0"),
              let uid = uid_t(uidText) else {
            return .failure(.init("run it with sudo from your own account (SUDO_UID names whose trust this is)"))
        }
        let operation: Operation, start: UInt64
        switch parse(arguments) {
        case .failure(let why): return .failure(why)
        case .success(let parsed): (operation, start) = parsed
        }
        let components = TrustFile.components(side: .mac, uid: uid)
        guard let leaf = components.last else { return .failure(usage) }
        let folder: Int32, folderPath: String
        switch openFolder(Array(components.dropLast()), seams: seams) {
        case .failure(let why): return .failure(why)
        case .success(let opened): (folder, folderPath) = opened
        }
        defer { _ = close(folder) }
        let path = folderPath + "/" + leaf
        let lock: Int32
        switch takeLock(folder, folderPath, seams: seams) {
        case .failure(let why): return .failure(why)
        case .success(let held): lock = held
        }
        // Held to this function's end: the next change waits for the rename. Given back itself (`LOCK_UN`), not by the
        // close alone: `flock` holds while any copy of the descriptor is open, and a program being started just then
        // by another thread of this process (a test's: the installed program has one thread, and the one program it
        // starts under the lock, Tailscale's status at first creation, has ended by here) keeps a copy until its
        // `exec`, so the lock outlived this function and the next change found it held.
        defer {
            _ = flock(lock, LOCK_UN)
            _ = close(lock)
        }

        var trust: TrustFile
        switch readTrust(folder, leaf, path, seams: seams) {
        case .failure(let why): return .failure(why)
        case .success(nil):
            guard start == 0 else { return .failure(.init("\(path) is absent (generation 0), not at generation \(start)")) }
            // First creation: the owner, derived here as root from the root-owned Tailscale's own answer.
            let status: NodeWire.Value
            switch seams.status() {
            case .failure(let refusal): return .failure(.init("this Mac's Tailscale owner can't be read, so no first file is written: \(refusal.description)"))
            case .success(let answer): status = answer
            }
            guard let own = Tailnet.ownNode(status), (1...254).contains(own.login.utf8.count), own.login.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) else {
                return .failure(.init("this Mac's Tailscale status names no owner (signed in, running, untagged?), so no first file is written"))
            }
            trust = TrustFile(generation: 0, ownerID: own.userID, ownerLogin: own.login)
        case .success(let data?):
            switch TrustFile.parse(data, side: .mac) {
            case .failure(let why): return .failure(.init("\(path) is malformed (\(why.description)): it isn't edited"))
            case .success(let file): trust = file
            }
            guard trust.generation == start else { return .failure(.init("\(path) is at generation \(trust.generation), not \(start)")) }
        }

        switch operation {
        case .add(let pin):
            guard trust.peers.count < TrustFile.mostPeers else { return .failure(.init("at most \(TrustFile.mostPeers) peers")) }
            guard !trust.peers.contains(where: { $0.fingerprint == pin.fingerprint || $0.stableID == pin.stableID || $0.name == pin.name }) else {
                return .failure(.init("that key, stable id or name is pinned already: remove it first"))
            }
            trust.peers.append(pin)
        case .remove(let id):
            guard trust.peers.contains(where: { $0.stableID == id }) else { return .failure(.init("no peer has the stable id \(id)")) }
            trust.peers.removeAll { $0.stableID == id }
        }
        trust.generation = start + 1
        let new = Data(trust.text.utf8)
        guard new.count <= TrustFile.mostBytes else { return .failure(.init("the new file would pass \(TrustFile.mostBytes) bytes")) }
        guard case .success(let back) = TrustFile.parse(new, side: .mac), back == trust else {
            return .failure(.init("the new file doesn't read back as it was built"))
        }
        let digest = BuildInfo.sha256(of: new)

        var proposal = Data("\(name): \(path), generation \(start) -> \(start + 1)\n----- the new file, exactly -----\n".utf8)
        proposal.append(new)
        proposal.append(Data("----- end (\(new.count) bytes) -----\nsha256 \(digest)\n".utf8))
        if case .add = operation { proposal.append(Data("\n\(disclosure)\n".utf8)) }
        proposal.append(Data("\n\(prompt)".utf8))
        switch ask(proposal, seams: seams) {
        case .failure(let why): return .failure(why)
        case .success(false): return .failure(.init("not `yes`"))
        case .success(true): break
        }

        _ = unlinkat(folder, temporaryName, 0)
        let fd = openat(folder, temporaryName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return .failure(.init("a temporary file can't be made in \(folderPath) (\(errorWords(errno)))")) }
        guard fchmod(fd, 0o644) == 0, writeAll(fd, new), fsync(fd) == 0 else {
            let code = errno
            _ = close(fd)
            _ = unlinkat(folder, temporaryName, 0)
            return .failure(.init("the new file couldn't be written (\(errorWords(code)))"))
        }
        _ = close(fd)
        guard renameat(folder, temporaryName, folder, leaf) == 0 else {
            let code = errno
            _ = unlinkat(folder, temporaryName, 0)
            return .failure(.init("the new file couldn't be renamed over \(path) (\(errorWords(code)))"))
        }
        _ = fsync(folder)
        return .success("written: generation \(start + 1), \(digest)")
    }

    /// The program: one change, then one line. The last thing it does is print: nothing runs after the write.
    public static func main(_ arguments: [String], seams: Seams = Seams()) -> Int32 {
        switch change(arguments, seams: seams) {
        case .failure(let refused):
            Platform.Stdio.error("\(name): \(refused.why): nothing changed\n")
            return 1
        case .success(let said):
            _ = Platform.Stdio.output(said + "\n")
            return 0
        }
    }

    /// The helper's last line, read by its caller: the generation written and the new file's SHA-256.
    public static func written(_ line: String) -> (generation: UInt64, digest: String)? {
        let prefix = "written: generation "
        guard line.hasPrefix(prefix) else { return nil }
        let parts = line.dropFirst(prefix.count).components(separatedBy: ", ")
        guard parts.count == 2, let generation = number(parts[0]), generation > 0, TrustFile.isFingerprint(parts[1]) else { return nil }
        return (generation, parts[1])
    }
}
