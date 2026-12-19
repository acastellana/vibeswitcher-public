import Foundation
import Testing
@testable import VibeCore
@testable import VibeHost

/// The switch-on review's first blocker ("An unchecked host can acquire app authority", REVIEW-switch-on.md at 767a96dc):
/// with the checked-node flag on (`HostImages.isCheckedMacNode`, false in the source: injected here per host through
/// `HostServer.Config.testServerRefusal`), an unchecked host on the account's role and lock ran a `--server` child and
/// handed it the connector whose connections the host marks as the app's from their first byte (`addAppClient`). The
/// refusal is per instance: only a host holding its own checked start (`Config.checkedNode`) runs a server child on the
/// account's locks, flag or not. A fixture home stands for the account's (its app lock `~/.vibeswitcher/host.lock` and
/// the node root's `host.lock`, `Platform.Service.nodeRoot`), never the user's. Mac only (Linux checks its child as
/// `HostImages.load` says).
@Suite(.enabled(if: Platform.CodeIdentity.isAvailable, "the Mac's server child: code identity"), .serialized, hostTestLimit)
struct AccountHostServerChildTests {
    let scratch = Scratch()

    struct Fixture {
        var home: String
        var appLock: String
        var nodeRoot: String
        var nodeLock: String
        var scratchLock: String
        /// The node root's own `bin/vibeswitcher-server`: a copy of `program`.
        var server: String
    }

    func fixture(server program: String = "/usr/bin/true") throws -> Fixture {
        let home = URL(fileURLWithPath: shortScratchRoot).appendingPathComponent("vsah-\(UUID().uuidString.prefix(6))")
        scratch.adopt(home)
        let appRoot = home.appendingPathComponent(".vibeswitcher").path
        let nodeRoot = Platform.Service.nodeRoot(accountHome: home.path)
        let bin = (nodeRoot as NSString).appendingPathComponent("bin")
        for folder in [appRoot, bin, home.appendingPathComponent("home").path] {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        }
        let server = (bin as NSString).appendingPathComponent(BuildInfo.server)
        try FileManager.default.copyItem(atPath: program, toPath: server)
        return Fixture(home: home.path, appLock: (appRoot as NSString).appendingPathComponent("host.lock"), nodeRoot: nodeRoot,
                       nodeLock: (nodeRoot as NSString).appendingPathComponent("host.lock"),
                       scratchLock: home.appendingPathComponent("scratch-host.lock").path, server: server)
    }

    /// A host on `lock` (taken by it: the lock is free), holding `checked` (or no checked start), its server-child refusal
    /// asked with `flag` and the fixture's home; then its `--server` child adopted from `arguments` as `main` adopts it.
    func host(_ fixture: Fixture, lock: String, checked: HostImages.CheckedNode?, flag: Bool, owns: Bool, arguments: [String],
              log: String? = nil, environment: [String: String]? = nil,
              socket: String = scratchSocketPath()) throws -> (host: TestHost, child: ServerChild?) {
        let host = try TestHost(vault: LeadVault.Book(), log: log, appConnector: false, checkedNode: checked, socket: socket, lock: lock) { config in
            config.testServerRefusal = (flag, fixture.home)
            if let environment { config.baseEnvironment = environment }
        }
        let child = ServerChild.adopt(arguments: arguments, ownsLaunchers: owns, nodeRoot: fixture.nodeRoot, config: host.server.config,
                                      server: host.server)
        // The child's start is queued on the host's queue: once it ran, `serverChild` is what it will be.
        _ = host.server.queue.sync { host.server.serverChild }
        return (host, child)
    }

    /// The review's sequence, red before: the flag on, an unchecked host on the account's role (the user's host:
    /// `ownsLaunchers`) taking the account's free app lock, given `--server` the built server (a hardened copy), started
    /// the child and gave it the app's connector, and the child was made the app's connection through it. Now refused
    /// before the child is started: no child, no connector, no app connection.
    @Test func anUncheckedAccountHostRunsNoServerChildWithTheFlagOn() async throws {
        let fixture = try fixture()
        let built = (hostLauncher as NSString).deletingLastPathComponent + "/" + BuildInfo.server
        try #require(FileManager.default.fileExists(atPath: built), "the built server isn't beside the host: \(built)")
        try FileManager.default.removeItem(atPath: fixture.server)
        _ = try ProofImpostor.hardenedCopy(of: built, at: fixture.server, identifier: "dev.vibeswitcher.test.account.server")
        let log = (fixture.home as NSString).appendingPathComponent("host.log")
        let home = (fixture.home as NSString).appendingPathComponent("home")
        // The account host's socket is its root's own (`VibePaths.hostSocket`, this run's scratch root): the server
        // child takes no other (`ServerArguments.isRootsHostSocket`).
        try VibePaths.ensurePrivate(VibePaths.root)
        try #require(!FileManager.default.fileExists(atPath: VibePaths.hostSocket.path), "something is at \(VibePaths.hostSocket.path)")
        let (host, child) = try host(fixture, lock: fixture.appLock, checked: nil, flag: true, owns: true,
                                     arguments: ["vibeswitcher-host", "--server", fixture.server], log: log,
                                     environment: ["HOME": home, "PATH": "/usr/bin:/bin", "TMPDIR": scratchRoot.path],
                                     socket: VibePaths.hostSocket.path)
        defer { child?.stop() }
        let said = { (try? String(contentsOfFile: log, encoding: .utf8)) ?? "" }
        if child != nil {
            // Red: what the unchecked host went on to do, for the record.
            _ = await eventually(timeout: 60) { said().contains("app connection made through connector") || said().contains("refused an app connection") }
            Issue.record("an unchecked host on the account's lock ran a server child with the flag on: \(said())")
        }
        #expect(child == nil)
        #expect(host.server.queue.sync { host.server.serverChild == nil && host.server.appConnectors.isEmpty })
        #expect(said().contains("refused --server: the user's host on the Mac runs no server child"), "\(said())")
        #expect(!said().contains("server child pid") && !said().contains("app connection made through connector"), "\(said())")
    }

    /// The matrix: the flag off and on × a genuine checked node (its node root's lock, its checked start), an unchecked
    /// account host (the user's host on each real role's lock: the app's and the node root's, with and without
    /// `--node`), and a scratch host (its own lock; and on each real role's lock, which it may not take for a child).
    /// Only the checked node gets the checked child (a node host: `isMacNodeHost`, its child the row's server); the
    /// account host is refused alike with the flag off and on (as v1's app host always was: it runs no server child, and
    /// the app never passes `--server`); the scratch host on its own lock runs its child as before, flag or not.
    @Test func onlyTheCheckedNodeGetsTheCheckedChildWhateverTheFlag() throws {
        let fixture = try fixture()
        let own = try #require(Platform.CodeIdentity.ownCdhash())
        let serverCode = try #require(Platform.CodeIdentity.cdhash(atPath: fixture.server))
        let row = NodePins.Build(commit: String(repeating: "a", count: 40), host: own, server: serverCode, cli: Data(repeating: 0xc1, count: 20))
        let nodeArguments = ["vibeswitcher-host", "--node", "--node-root", fixture.nodeRoot, "--server", fixture.server]
        let plain = ["vibeswitcher-host", "--server", fixture.server]
        let start: HostImages.CheckedNode
        switch HostImages.macNodeStart(arguments: nodeArguments, lockPath: fixture.nodeLock, own: own,
                                       pins: .success(NodePins(uid: getuid(), builds: [row])), accountHome: fixture.home) {
        case .failure(let why): Issue.record("the genuine checked start refused: \(why)"); return
        case .success(let made): start = made
        }
        // The app's lock is no checked start's.
        if case .success = HostImages.macNodeStart(arguments: nodeArguments, lockPath: fixture.appLock, own: own,
                                                   pins: .success(NodePins(uid: getuid(), builds: [row])), accountHome: fixture.home) {
            Issue.record("a checked start passed on the app's lock")
        }

        for flag in [false, true] {
            // The genuine checked node: the checked child.
            do {
                let made = try host(fixture, lock: fixture.nodeLock, checked: start, flag: flag, owns: true, arguments: nodeArguments)
                defer { made.child?.stop() }
                #expect(made.child != nil, "flag \(flag): the checked node ran no server child")
                #expect(made.host.server.queue.sync { made.host.server.isMacNodeHost }, "flag \(flag): the checked node isn't a node host")
            }
            // The unchecked account host, on each real role's lock, as `main` would start it and with `--node`.
            for lock in [fixture.appLock, fixture.nodeLock] {
                for arguments in [plain, nodeArguments] {
                    let made = try host(fixture, lock: lock, checked: nil, flag: flag, owns: true, arguments: arguments)
                    defer { made.child?.stop() }
                    #expect(made.child == nil, "flag \(flag), \(lock), \(arguments): an unchecked account host ran a server child")
                    #expect(made.host.server.queue.sync { made.host.server.serverChild == nil && made.host.server.appConnectors.isEmpty
                                && !made.host.server.isMacNodeHost })
                }
                // The same refusal, asked directly: what the flag off says, the flag on says.
                #expect(HostImages.macServerRefusal(lockPath: lock, ownsLaunchers: true, accountHome: fixture.home, checkedMacNode: flag)
                        == HostImages.macServerRefusal(lockPath: lock, ownsLaunchers: true, accountHome: fixture.home, checkedMacNode: false))
                // A host that isn't the user's on a real role's lock: refused too, flag or not.
                let other = try host(fixture, lock: lock, checked: nil, flag: flag, owns: false, arguments: plain)
                defer { other.child?.stop() }
                #expect(other.child == nil, "flag \(flag), \(lock): a host on the account's lock ran a server child")
            }
            // The scratch host on its own lock: its child, unchecked, as before; never a node host.
            do {
                let made = try host(fixture, lock: fixture.scratchLock, checked: nil, flag: flag, owns: false, arguments: plain)
                defer { made.child?.stop() }
                #expect(made.child != nil, "flag \(flag): the scratch host ran no server child")
                #expect(made.host.server.queue.sync { !made.host.server.isMacNodeHost })
            }
        }
    }
}
