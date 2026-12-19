import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// The Mac's root-owned copy of Tailscale (the two-node design's T0; `TailnetMacCopy`), on scratch folders: a copy's
/// bundle and a daemon's folder made of the test's own files, which the `status` seam shows as root's (the folders
/// above the scratch folder too). Nothing here runs a `tailscale`: the program's answer is a fixture.
struct TailnetPlaceTests {
    private let scratch = Scratch()

    final class World: @unchecked Sendable {
        let base: URL
        let app: URL
        let daemon: URL
        private let lock = NSLock()
        /// Paths the seam shows as the user's own (not root's).
        private var users: Set<String> = []

        init(_ scratch: Scratch) throws {
            base = scratch.url("tailscale-copy")
            app = base.appendingPathComponent("libexec/vibeswitcher/Tailscale.app")
            daemon = base.appendingPathComponent("Library/Tailscale")
            let files = FileManager.default
            for folder in [app.appendingPathComponent("Contents/MacOS"), app.appendingPathComponent("Contents/Frameworks/Sparkle.framework/Versions/B"), daemon] {
                try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
            }
            try write("#!/bin/sh\n", "Contents/MacOS/Tailscale", mode: 0o755)
            try write("sparkle\n", "Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle", mode: 0o755)
            try version("1.104.7")
            try files.createSymbolicLink(atPath: daemon.appendingPathComponent("ipnport").path, withDestinationPath: "50109")
            try Data("token\n".utf8).write(to: daemon.appendingPathComponent("sameuserproof-50109"))
            try files.setAttributes([.posixPermissions: 0o640], ofItemAtPath: daemon.appendingPathComponent("sameuserproof-50109").path)
        }

        func write(_ text: String, _ path: String, mode: Int) throws {
            // Closed on exec: one of these files is the program the copy runs.
            try writeClosedOnExec(text, to: app.appendingPathComponent(path), mode: mode_t(mode))
        }

        func version(_ text: String) throws {
            try write(#"<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>\#(text)</string></dict></plist>"#,
                      "Contents/Info.plist", mode: 0o644)
        }

        func usersOwn(_ path: String) { lock.withLock { _ = users.insert(path) } }

        /// The copy as the node looks at it: every folder above the scratch folder root's `0755`; below it, the files
        /// as they are, the test's own uid shown as root's unless the path was given to `usersOwn`.
        var copy: TailnetMacCopy {
            let base = base.path
            return TailnetMacCopy(app: app.path, daemonFolder: daemon.path, status: { [self] path in
                if path == "/" || (base.hasPrefix(path + "/")) { return (0, S_IFDIR | 0o755, false) }
                guard var found = Platform.Tools.fileStatus(path) else { return nil }
                if found.owner == getuid(), !lock.withLock({ users.contains(path) }) { found.owner = 0 }
                return found
            })
        }
    }

    static let status = NodeWire.Value.object(["Version": .string("1.104.7-t8f1c2d3e4-g0a1b2c3d4"), "BackendState": .string("Running")])

    /// `status` and `whois` run through the copy's own program, and nothing else, when the copy is root's alone and
    /// the daemon's port files are root's.
    @Test func statusAndWhoisRunThroughTheCopy() throws {
        let world = try World(scratch)
        #expect(world.copy.refusal() == nil, "\(world.copy.refusal() ?? "")")
        var ran: [[String]] = []
        let status = Tailnet.macStatus(world.copy) { program, arguments in
            ran.append([program] + arguments)
            return Self.status
        }
        #expect((try? status.get()) == Self.status)
        _ = Tailnet.macWhois("100.64.0.1:47832", world.copy) { program, arguments in
            ran.append([program] + arguments)
            return .object([:])
        }
        let program = world.app.path + "/Contents/MacOS/Tailscale"
        #expect(ran == [[program, "status", "--json"], [program, "whois", "--json", "100.64.0.1:47832"]], "\(ran)")
        #expect(MacNodeSetup.tailscaleProgram == MacNodeSetup.tailscaleCopy + "/Contents/MacOS/Tailscale" && Tailnet.places.first == MacNodeSetup.tailscaleProgram)
    }

    /// The daemon is found only by root's own port files: `ipnport` missing, not a link, not root's, naming no port, or
    /// its token missing, writable by its group or not root's, and nothing is run.
    @Test func noRootOwnedIpnportNoAnswer() throws {
        func refused(_ change: (World) throws -> Void, _ words: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
            let world = try World(scratch)
            try change(world)
            var ran = 0
            let answer = Tailnet.macStatus(world.copy) { _, _ in
                ran += 1
                return Self.status
            }
            guard case .failure(let refusal) = answer else { return _ = Issue.record("answered", sourceLocation: sourceLocation) }
            #expect(ran == 0 && refusal.description.contains(words) && refusal.description.contains(MacNodeSetup.tailscaleCopyLine), "\(refusal)", sourceLocation: sourceLocation)
            #expect(Tailnet.macWhois("100.64.0.1:47832", world.copy) { _, _ in .object([:]) } == nil, sourceLocation: sourceLocation)
        }
        let files = FileManager.default
        try refused({ try files.removeItem(at: $0.daemon.appendingPathComponent("ipnport")) }, "ipnport is missing or not root's")
        try refused({
            try files.removeItem(at: $0.daemon.appendingPathComponent("ipnport"))
            try Data("50109".utf8).write(to: $0.daemon.appendingPathComponent("ipnport"))
        }, "ipnport is missing or not root's")
        try refused({ $0.usersOwn($0.daemon.appendingPathComponent("ipnport").path) }, "ipnport is missing or not root's")
        try refused({
            try files.removeItem(at: $0.daemon.appendingPathComponent("ipnport"))
            try files.createSymbolicLink(atPath: $0.daemon.appendingPathComponent("ipnport").path, withDestinationPath: "../x")
        }, "ipnport is missing or not root's")
        try refused({ try files.removeItem(at: $0.daemon.appendingPathComponent("sameuserproof-50109")) }, "sameuserproof-50109 is missing or not root's")
        try refused({ try files.setAttributes([.posixPermissions: 0o660], ofItemAtPath: $0.daemon.appendingPathComponent("sameuserproof-50109").path) },
                    "sameuserproof-50109 is missing or not root's")
        try refused({ $0.usersOwn($0.daemon.appendingPathComponent("sameuserproof-50109").path) }, "sameuserproof-50109 is missing or not root's")
        try refused({ try files.setAttributes([.posixPermissions: 0o775], ofItemAtPath: $0.daemon.path) }, "isn't a folder of root's alone")
        try refused({ $0.usersOwn($0.daemon.path) }, "isn't a folder of root's alone")
    }

    /// The copy is root's alone or nothing runs: its program, the library it loads, its version's file and every
    /// folder above them.
    @Test func theCopyIsRootsAloneOrNothingRuns() throws {
        func refused(_ change: (World) throws -> Void, sourceLocation: SourceLocation = #_sourceLocation) throws {
            let world = try World(scratch)
            try change(world)
            let why = world.copy.refusal()
            #expect(why?.contains("root's alone") == true, "\(why ?? "taken")", sourceLocation: sourceLocation)
            guard case .failure = Tailnet.macProgram(world.copy) else { return _ = Issue.record("taken", sourceLocation: sourceLocation) }
        }
        let files = FileManager.default
        func mode(_ world: World, _ path: String, _ mode: Int) throws { try files.setAttributes([.posixPermissions: mode], ofItemAtPath: world.app.appendingPathComponent(path).path) }
        try refused { try mode($0, "Contents/MacOS/Tailscale", 0o775) }
        try refused { $0.usersOwn($0.app.appendingPathComponent("Contents/MacOS/Tailscale").path) }
        try refused { try mode($0, "Contents/MacOS", 0o757) }
        try refused { $0.usersOwn($0.app.path) }
        try refused { try mode($0, "Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle", 0o766) }
        try refused { $0.usersOwn($0.app.appendingPathComponent("Contents/Frameworks/Sparkle.framework").path) }
        try refused { try files.removeItem(at: $0.app.appendingPathComponent("Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle")) }
        try refused { try mode($0, "Contents/Info.plist", 0o664) }
        try refused {
            // The program a link to the app in /Applications: never followed.
            try files.removeItem(at: $0.app.appendingPathComponent("Contents/MacOS/Tailscale"))
            try files.createSymbolicLink(atPath: $0.app.appendingPathComponent("Contents/MacOS/Tailscale").path, withDestinationPath: "/bin/sh")
        }
    }

    /// A copy that fails its check is never passed over for another place (the app in `/Applications`, a `tailscale` on
    /// the path); with no copy at all, the other root-only places are as before.
    @Test func aCopyThatFailsIsNeverPassedOver() throws {
        let world = try World(scratch)
        let root: Platform.Tools.FileStatus = (0, S_IFDIR | 0o755, false)
        let table: [String: Platform.Tools.FileStatus] = ["/": root, "/usr": root, "/usr/bin": root, "/usr/bin/tailscale": (0, S_IFREG | 0o755, true)]
        let places = [world.copy.program, "/usr/bin/tailscale"]
        func found(_ copy: TailnetMacCopy) -> Result<String, WebTokens.Refusal> {
            Tailnet.trustedProgram(copy: copy, places: places, exists: { table[$0] != nil || FileManager.default.fileExists(atPath: $0) }, status: { table[$0] })
        }
        #expect((try? found(world.copy).get()) == world.copy.program)
        try FileManager.default.removeItem(at: world.daemon.appendingPathComponent("ipnport"))
        guard case .failure(let refusal) = found(world.copy) else { return _ = Issue.record("another place was taken") }
        #expect(refusal.description.contains("ipnport"), "\(refusal)")
        // No copy at all: the Linux package's, as before.
        try FileManager.default.removeItem(at: world.app)
        #expect((try? found(world.copy).get()) == "/usr/bin/tailscale")
    }

    /// Tailscale updates itself, never the copy: a copy whose version isn't the running daemon's links nothing and says
    /// the line to run again.
    @Test func aCopyOfAnotherVersionLinksNothing() throws {
        let world = try World(scratch)
        func status(_ version: String?) -> Result<NodeWire.Value, WebTokens.Refusal> {
            Tailnet.macStatus(world.copy) { _, _ in .object(version.map { ["Version": .string($0)] } ?? [:]) }
        }
        for same in ["1.104.7", "1.104.7-t8f1c2d3e4-g0a1b2c3d4"] {
            guard case .success = status(same) else { Issue.record("\(same) refused"); continue }
        }
        for other in ["1.106.0-t8f1c2d3e4-g0a1b2c3d4", "1.104.70", "1.104", "", nil] {
            guard case .failure(let refusal) = status(other) else { Issue.record("\(other ?? "no version") taken"); continue }
            #expect(refusal.description.contains(MacNodeSetup.tailscaleCopyLine), "\(refusal)")
        }
        guard case .failure(let refusal) = status("1.106.0-t8f1c2d3e4") else { return _ = Issue.record("taken") }
        #expect(refusal.description.contains("the running one is 1.106.0-t8f1c2d3e4, the root-owned copy is 1.104.7"), "\(refusal)")
        // A program that doesn't answer (the copy no longer reaches the daemon): the same line.
        let unanswered = Tailnet.macStatus(world.copy) { _, _ in nil }
        guard case .failure(let silent) = unanswered else { return _ = Issue.record("taken") }
        #expect(silent.description.contains("didn't answer") && silent.description.contains(MacNodeSetup.tailscaleCopyLine))
        // A copy whose version can't be read.
        try world.version("1.104.7 beta")
        guard case .failure(let unread) = status("1.104.7") else { return _ = Issue.record("taken") }
        #expect(unread.description.contains("names no version"))
    }
}
