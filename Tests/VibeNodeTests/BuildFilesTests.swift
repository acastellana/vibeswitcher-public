import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// Root's list of a Mac build's files (the review of 2026-12-05, I2; `BuildFiles`): read only as root's (no link
/// followed), taken only as the administrator step writes it, and a build folder judged exactly against it. Every way
/// it fails is a refusal: no list (for the node's own install), one that can't be read or isn't root's, a path outside
/// the build, a file added, one missing, one whose sha256 differs.
@Suite(.timeLimit(.minutes(5)))
struct BuildFilesTests {
    private let scratch = Scratch()
    static let commit = String(repeating: "b", count: 40)

    /// `root` as a test's "/": the record's folder in it (`folder`), the list's components under it.
    struct Root {
        let base: String
        let components: [String]
        var listFolder: String { base + "/" + components.dropLast().joined(separator: "/") }
        var listFile: String { listFolder + "/" + components.last! }
    }

    func root() throws -> Root {
        let base = try scratch.shortFolder("vsbf").path
        let record = BuildFiles.installedPath(commit: Self.commit) ?? ["Library", "Application Support", "VibeSwitcher", "node-\(getuid()).files", Self.commit]
        return Root(base: base, components: record)
    }

    /// The list as the administrator step writes it, for `rows` (path → sha256), written root-like (0644, folders 0755).
    static func text(_ rows: [String: String], uid: uid_t = getuid(), commit: String = commit) -> String {
        ([BuildFiles.header, BuildFiles.format, "uid \(uid)", "commit \(commit)"] + rows.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key)" })
            .joined(separator: "\n") + "\n"
    }

    /// The record's folders (as the pins' administrator step leaves them), and the list's folder when `listFolder`.
    func prepare(_ root: Root, listFolder: Bool) throws {
        var walked = root.base
        for part in root.components.dropLast(listFolder ? 1 : 2) {
            walked += "/" + part
            try? FileManager.default.createDirectory(atPath: walked, withIntermediateDirectories: false)
            chmod(walked, 0o755)
        }
    }

    func write(_ text: String, at root: Root) throws {
        try prepare(root, listFolder: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: root.listFile))
        chmod(root.listFile, 0o644)
    }

    func read(_ root: Root, owner: @escaping (String, uid_t) -> uid_t = { _, _ in 0 }) -> BuildFiles.Read {
        BuildFiles.read(commit: Self.commit, components: root.components, base: root.base, owner: owner)
    }

    /// A build folder of a few files, and its rows (path → sha256).
    func build() throws -> (folder: String, rows: [String: String]) {
        let folder = scratch.url("build").path
        var rows: [String: String] = [:]
        for (path, text) in [("bin/vibeswitcher", "program"), ("build-info", "{}"), ("Resources/install-node-mac.sh", "the install script\n"),
                             ("Resources/lib/scratch.sh", "scratch\n"), ("Resources/bin/vs-wrap", "wrap\n")] {
            let file = folder + "/" + path
            try FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: URL(fileURLWithPath: file))
            rows[path] = try #require(BuildFiles.sha256(file))
        }
        return (folder, rows)
    }

    @Test func rootsListIsReadOnlyAsRootWroteIt() throws {
        let root = try root()
        // No list, nor its folder: none was written.
        try prepare(root, listFolder: false)
        #expect(read(root) == .absent)
        try prepare(root, listFolder: true)
        #expect(read(root) == .absent)
        let (_, rows) = try build()
        try write(Self.text(rows), at: root)
        #expect(read(root) == .list(rows))
        // Not root's: refused, naming whose it is.
        guard case .refused(let notRoots) = read(root, owner: { $1 }) else { Issue.record("a list not root's was taken"); return }
        #expect(notRoots.contains("not root"), "\(notRoots)")
        // Anything the step doesn't write: refused, saying what.
        let sha = String(repeating: "a", count: 64)
        let cases: [(String, String)] = [
            ("# another header\n" + Self.text(rows).split(separator: "\n", maxSplits: 1)[1] + "\n", "doesn't start with its header"),
            (Self.text(rows, uid: getuid() + 1), "doesn't start with its header"),
            (Self.text(rows, commit: String(repeating: "c", count: 40)), "doesn't start with its header"),
            (Self.text(["../x": sha]), "outside the build"),
            (Self.text(["/x": sha]), "outside the build"),
            (Self.text(["bin/./x": sha]), "outside the build"),
            (Self.text(["bin/a b": sha]), "outside the build"),
            (Self.text([:]) + "\(sha) x\n\(sha) x\n", "twice"),
            (Self.text(["x": String(sha.dropLast())]), "isn't a file's"),
            (Self.text(["x": sha.uppercased()]), "isn't a file's"),
            (Self.text(Dictionary(uniqueKeysWithValues: (0...BuildFiles.maxFiles).map { ("f\($0)", sha) })), "more than \(BuildFiles.maxFiles) files"),
            (String(Self.text(rows).dropLast()), "isn't lines of text"),
        ]
        for (text, said) in cases {
            try write(text, at: root)
            guard case .refused(let why) = read(root) else { Issue.record("taken: \(text.prefix(200))"); continue }
            #expect(why.contains(said), "\(said): \(why)")
        }
        // A link in its place: never followed.
        try FileManager.default.removeItem(atPath: root.listFile)
        try FileManager.default.createSymbolicLink(atPath: root.listFile, withDestinationPath: "/etc/hosts")
        guard case .refused(let linked) = read(root) else { Issue.record("a link was followed"); return }
        #expect(linked.contains("symbolic link"), "\(linked)")
    }

    @Test func aBuildIsExactlyItsList() throws {
        let (folder, rows) = try build()
        #expect(BuildFiles.refusal(folder: folder, list: rows) == nil)
        // A file added.
        try Data("x".utf8).write(to: URL(fileURLWithPath: folder + "/Resources/bin/vs-planted"))
        #expect(BuildFiles.refusal(folder: folder, list: rows)?.contains("Resources/bin/vs-planted is in the build but not in root's list") == true)
        try FileManager.default.removeItem(atPath: folder + "/Resources/bin/vs-planted")
        // A file missing.
        var more = rows
        more["Resources/node-pins-mac.sh"] = String(repeating: "a", count: 64)
        #expect(BuildFiles.refusal(folder: folder, list: more)?.contains("Resources/node-pins-mac.sh of root's list isn't in the build") == true)
        // A file changed (the install's script, swapped while the password was asked or since).
        try Data("the install script, swapped\n".utf8).write(to: URL(fileURLWithPath: folder + "/Resources/install-node-mac.sh"))
        #expect(BuildFiles.refusal(folder: folder, list: rows)?.contains("Resources/install-node-mac.sh isn't the file root's list records") == true)
        try Data("the install script\n".utf8).write(to: URL(fileURLWithPath: folder + "/Resources/install-node-mac.sh"))
        // A link: neither a file nor a folder.
        try FileManager.default.createSymbolicLink(atPath: folder + "/Resources/lib/link", withDestinationPath: "/etc/hosts")
        #expect(BuildFiles.refusal(folder: folder, list: rows)?.contains("Resources/lib/link isn't a regular file or a folder") == true)
    }

    /// The node's own install needs a list (none: nothing sealed); `update` runs a `current` installed before lists on
    /// the trust it had, said once, and refuses one whose list can't be taken or doesn't match.
    @Test func noListRefusesTheInstallsRecordAndLetsAnOlderCurrentRun() throws {
        let (folder, rows) = try build()
        #expect(BuildFiles.installRefusal(prefix: "/nonexistent", commit: Self.commit, read: .absent)?.contains("root keeps no list") == true)
        #expect(BuildFiles.installRefusal(prefix: "/nonexistent", commit: Self.commit, read: .refused("unreadable")) == "unreadable")
        let older = BuildFiles.currentCheck(folder: folder, commit: Self.commit, read: .absent)
        #expect(older.refusal == nil && older.note?.contains("installed before root kept a list") == true, "\(older)")
        #expect(BuildFiles.currentCheck(folder: folder, commit: Self.commit, read: .refused("unreadable")).refusal == "unreadable")
        let same = BuildFiles.currentCheck(folder: folder, commit: Self.commit, read: .list(rows))
        #expect(same.refusal == nil && same.note == nil, "\(same)")
        var other = rows
        other["build-info"] = String(repeating: "0", count: 64)
        #expect(BuildFiles.currentCheck(folder: folder, commit: Self.commit, read: .list(other)).refusal?.contains("build-info isn't the file root's list records") == true)
    }
}
