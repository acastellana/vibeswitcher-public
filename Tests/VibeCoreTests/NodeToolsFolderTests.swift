import Foundation
import Testing
@testable import VibeCore

/// `NodeToolsFolder`: the tools' folder a Linux node's sessions get through its builds folder's `current`, taken only
/// for a `current` as the installer and the switch write it; and a `current` moved by anything else, a session's shell
/// among them, is a change the config seal holds.
struct NodeToolsFolderTests {
    let scratch = Scratch()
    static let a = String(repeating: "a", count: 40)
    static let b = String(repeating: "b", count: 40)
    static let c = String(repeating: "c", count: 40)

    /// A builds folder (its links followed) with builds A and B, each with a `Resources/bin/vs-heavy`; `current`
    /// names A, as an install leaves it.
    func builds(in home: String? = nil) throws -> String {
        let made = home.map { $0 + "/.vibeswitcher/v2/builds" } ?? scratch.url("builds-\(UUID().uuidString.prefix(6))").path
        try FileManager.default.createDirectory(atPath: made, withIntermediateDirectories: true)
        let prefix = SandboxPolicy.resolved(made)
        for commit in [Self.a, Self.b] { try tools(in: prefix + "/" + commit) }
        try FileManager.default.createSymbolicLink(atPath: prefix + "/current", withDestinationPath: Self.a)
        return prefix
    }

    func tools(in build: String) throws {
        try FileManager.default.createDirectory(atPath: build + "/Resources/bin", withIntermediateDirectories: true)
        try installScript("#!/bin/sh\n", at: URL(fileURLWithPath: build + "/Resources/bin/" + TestLock.command))
    }

    func repoint(_ prefix: String, to text: String) throws {
        try? FileManager.default.removeItem(atPath: prefix + "/current")
        try FileManager.default.createSymbolicLink(atPath: prefix + "/current", withDestinationPath: text)
    }

    /// Taken for any installed build's host while `current` is a relative link to a commit's folder of the prefix
    /// holding `vs-heavy`: the entry `<prefix>/current/Resources/bin`, whichever build `current` names. Not taken (nil:
    /// the host keeps its build's own folder) for a host whose folder isn't named for a commit, nor with no `current`,
    /// a folder in its place, an absolute link, a link out of the prefix or through another link, or to a build without
    /// the tools.
    @Test func theEntryIsTakenOnlyForACurrentAsTheInstallerWritesIt() throws {
        let prefix = try builds()
        let entry = prefix + "/current/Resources/bin"
        #expect(NodeToolsFolder.entry(prefix: prefix) == entry)
        #expect(NodeToolsFolder.following(nodeRoot: prefix + "/" + Self.a) == entry)
        #expect(NodeToolsFolder.following(nodeRoot: prefix + "/" + Self.b) == entry)
        try repoint(prefix, to: Self.b)
        #expect(NodeToolsFolder.following(nodeRoot: prefix + "/" + Self.a) == entry)

        // A host not on an installed build's folder.
        try tools(in: prefix + "/build")
        #expect(NodeToolsFolder.following(nodeRoot: prefix + "/build") == nil)
        #expect(NodeToolsFolder.following(nodeRoot: prefix + "/missing") == nil)

        let elsewhere = scratch.url("elsewhere-\(UUID().uuidString.prefix(6))").path
        try tools(in: elsewhere + "/" + Self.c)
        try FileManager.default.createSymbolicLink(atPath: prefix + "/" + Self.c, withDestinationPath: elsewhere + "/" + Self.c)
        let refused: [(String, () throws -> Void)] = [
            ("no current", { try FileManager.default.removeItem(atPath: prefix + "/current") }),
            ("a folder", { try FileManager.default.removeItem(atPath: prefix + "/current"); try self.tools(in: prefix + "/current") }),
            ("an absolute link", { try self.repoint(prefix, to: prefix + "/" + Self.a) }),
            ("a link out of the prefix", { try self.repoint(prefix, to: "../" + Self.a) }),
            ("a commit's name that is itself a link elsewhere", { try self.repoint(prefix, to: Self.c) }),
            ("a build without the tools", {
                try FileManager.default.removeItem(atPath: prefix + "/" + Self.b + "/Resources/bin/" + TestLock.command)
                try self.repoint(prefix, to: Self.b)
            }),
        ]
        for (what, make) in refused {
            try make()
            #expect(NodeToolsFolder.following(nodeRoot: prefix + "/" + Self.a) == nil, "\(what)")
            try? FileManager.default.removeItem(atPath: prefix + "/current")
            try tools(in: prefix + "/" + Self.b)
            try repoint(prefix, to: Self.a)
            #expect(NodeToolsFolder.following(nodeRoot: prefix + "/" + Self.a) == entry, "after \(what)")
        }
    }

    /// A session's shell can repoint `current` (it runs as the account, which owns the builds folder), and that is a
    /// change of the builds folder's seal row (`~/.vibeswitcher/v2/builds`, a `.listing`): its fingerprint changes, and
    /// the one entry the card names (the folder's own times aside) is `current`, whether it now names another build or the same one again (a new link,
    /// a new inode). A change no sealed switch made holds every new worker, verifier and merge until the user accepts it.
    @Test func aRepointOfCurrentOutsideASwitchIsAChangeOfTheBuildsFoldersSeal() async throws {
        let home = SandboxPolicy.resolved(scratch.url("home-\(UUID().uuidString.prefix(6))").path)
        let prefix = try builds(in: home)
        #expect(LinuxSealList.homeEntries.contains { $0.0 == ".vibeswitcher/v2/builds" && $0.1 == .listing })
        if !Platform.CodeIdentity.isAvailable {
            let row = LinuxSealList.watched(home: home, uid: getuid()).first { $0.name == "~/.vibeswitcher/v2/builds" }
            #expect(row?.kind == .listing && row?.path == home + "/.vibeswitcher/v2/builds", "\(String(describing: row))")
        }
        let row = ConfigSeal.Watched(name: "~/.vibeswitcher/v2/builds", path: prefix, kind: .listing)
        for target in [Self.b, Self.b] {
            let before = try #require(ConfigSeal.fingerprint(row))
            let keys = LinuxSealList.listingKeys(try #require(LinuxSealList.listingParts(prefix)))
            // As a session's shell would: `ln -sfn` over it.
            let status = try await offPool { () throws -> Int32 in
                let ln = Process()
                ln.executableURL = URL(fileURLWithPath: "/bin/ln")
                ln.arguments = ["-sfn", target, prefix + "/current"]
                try ln.run()
                ln.waitUntilExit()
                return ln.terminationStatus
            }
            #expect(status == 0)
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: prefix + "/current") == target)
            #expect(ConfigSeal.fingerprint(row) != before, "\(target)")
            let now = LinuxSealList.listingKeys(try #require(LinuxSealList.listingParts(prefix)))
            #expect(Set(now.keys) == Set(keys.keys))
            // The folder's own line (".", its times) aside.
            #expect(now.keys.filter { $0 != "." && now[$0] != keys[$0] }.sorted() == ["current"], "\(now) \(keys)")
        }
    }
}
