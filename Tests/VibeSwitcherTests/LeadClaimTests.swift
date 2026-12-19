import Foundation
import Testing
@testable import VibeCore
@testable import VibeHost
@testable import VibeSwitcher

/// The lead claim the app takes, the one v2's node takes (`LeadClaims` on the v2 branches): an `flock` on
/// `<account>/.vibeswitcher/lead-claims/<LeadVault.key(project)>.lock`, so the app and the node never both lead one
/// project. A scratch host keeps the leads' sessions (`/bin/sleep`, never Claude), the claims sit in a scratch folder,
/// and the other VibeSwitcher is a second process (perl's flock, as the node's own `flock(2)`).
@MainActor
struct LeadClaimTests {
    let relaunch = LeadRelaunchTests()
    var temp: Scratch { relaunch.temp }

    // MARK: The node's path, key and lock

    /// The path and key as the node's `LeadClaims` makes them (`standardFolder`, `file`: `LeadVault.key`, the first 20
    /// hex of the SHA-256 of the canonical root), pinned on literal values (`printf %s ROOT | shasum -a 256 | cut -c1-20`)
    /// so neither side can drift.
    @Test func thePathAndKeyAreTheNodes() {
        let folder = AppLeadClaims.standardFolder(accountHome: "/Users/nobody")
        #expect(folder.path == "/Users/nobody/.vibeswitcher/lead-claims")
        let claims = AppLeadClaims(folder: folder)
        #expect(claims.file("/Users/nobody/dev/claim-pin").path == "/Users/nobody/.vibeswitcher/lead-claims/cebc841e88e9da8f1dcc.lock")
        // However the root is written.
        #expect(claims.file("/Users/nobody/dev/./claim-pin/").path == "/Users/nobody/.vibeswitcher/lead-claims/cebc841e88e9da8f1dcc.lock")
        #expect(claims.file("/Users/nobody/dev/other-pin").lastPathComponent == "7efaf99dde3a1dd6597f.lock")
        // The app on a scratch root (a test, the sandbox) never uses the account's folder.
        #expect(AppLeadClaims.appFolder.path == VibePaths.root.appendingPathComponent("lead-claims").path)
    }

    /// The file is the node's: private folder, 0600, and held against a second process (EWOULDBLOCK) until let go.
    @Test func aTakenClaimRefusesASecondProcessUntilLetGo() async throws {
        let claims = AppLeadClaims(folder: temp.url("claims"))
        let root = temp.url("repo").path
        #expect(claims.take(root) == nil)
        #expect(claims.take(root) == nil, "taken again by its holder")
        let file = claims.file(root).path
        #expect(try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int == 0o600)
        #expect(try FileManager.default.attributesOfItem(atPath: claims.folder.path)[.posixPermissions] as? Int == 0o700)
        #expect(try Self.attempt(file) == "EWOULDBLOCK")
        claims.release(root)
        #expect(claims.projects.isEmpty)
        // Waited for, as in `aStartHoldsTheClaimWhileItsLeadRunsAndLetsItGoAfter` (a fork elsewhere in this process).
        #expect(await until { (try? Self.attempt(file)) == "taken" })
    }

    /// A claim file that can't be opened: refused, failing closed (a directory in its place, a symlink).
    @Test func aClaimFileThatCantBeOpenedRefuses() throws {
        let folder = temp.url("claims")
        let claims = AppLeadClaims(folder: folder)
        let (dirRoot, linkRoot) = (temp.url("a").path, temp.url("b").path)
        try VibePaths.ensurePrivate(folder)
        try FileManager.default.createDirectory(at: claims.file(dirRoot), withIntermediateDirectories: false)
        let target = temp.url("target")
        try Data().write(to: target)
        try FileManager.default.createSymbolicLink(at: claims.file(linkRoot), withDestinationURL: target)
        for root in [dirRoot, linkRoot] {
            let why = try #require(claims.take(root))
            #expect(why.hasPrefix("The lead's claim on \((root as NSString).lastPathComponent) couldn't be taken"), "\(why)")
        }
        #expect(claims.projects.isEmpty)
    }

    /// Two projects' claims are two files: neither blocks the other.
    @Test func twoProjectsDontBlockEachOther() throws {
        let folder = temp.url("claims")
        let (one, two) = (AppLeadClaims(folder: folder), AppLeadClaims(folder: folder))
        let (first, second) = (temp.url("one").path, temp.url("two").path)
        #expect(one.take(first) == nil)
        #expect(two.take(second) == nil)
        // The same project's claim is refused (a second holder in this process stands in for another one).
        #expect(two.take(first)?.contains("Another VibeSwitcher (v2's node) leads \((first as NSString).lastPathComponent)") == true)
    }

    // MARK: The app's lead start

    /// Another VibeSwitcher (a second process) holds the claim: the start is refused with the words, before anything of
    /// it: no grant, no session.
    @Test func aStartIsRefusedWhileAnotherProcessHoldsTheClaim() async throws {
        let world = try relaunch.world()
        defer { world.stop() }
        let (host, controller, alerts) = app(world)
        let holder = try await Self.holder(controller.leadClaims.file(world.root).path)
        defer { holder.terminate() }
        host.connectIfRunning()
        #expect(await until { host.state == .connected })

        controller.startLead(in: world.root)
        #expect(await until { !alerts.list.isEmpty })
        let alert = try #require(alerts.list.first)
        #expect(alert.title == "The lead didn't start.")
        #expect(alert.text.contains("Another VibeSwitcher (v2's node) leads \(world.project)"), "\(alert.text)")
        #expect(host.sessions.isEmpty)
        #expect(world.vault.current(.lead, root: world.root, task: nil) == nil)
        #expect(controller.leadClaims.projects.isEmpty)
    }

    /// The claim free: the start goes on and holds it while the lead runs (a second process can't take it); it's let go
    /// when the lead ends, and the second process takes it then.
    @Test func aStartHoldsTheClaimWhileItsLeadRunsAndLetsItGoAfter() async throws {
        let world = try relaunch.world()
        defer { world.stop() }
        let (host, controller, alerts) = app(world)
        host.connectIfRunning()
        #expect(await until { host.state == .connected })

        controller.startLead(in: world.root)
        #expect(await until { host.sessions.contains { $0.isLive } })
        let lead = try #require(host.sessions.first)
        #expect(lead.label == "Lead · \(world.project)")
        #expect(await relaunch.settled(lead.id, in: world))
        #expect(alerts.list.isEmpty, "\(alerts.list)")
        let file = controller.leadClaims.file(world.root).path
        #expect(controller.leadClaims.projects == [world.root])
        #expect(try Self.attempt(file) == "EWOULDBLOCK")
        // Held through the refreshes while it runs (a whole pass of them, back on the main thread).
        let passes = controller.claimPasses
        #expect(await until { controller.refresh(); return controller.claimPasses > passes })
        #expect(host.sessions.first?.isLive == true, "the lead ran on")
        #expect(try Self.attempt(file) == "EWOULDBLOCK")

        host.kill(lead.id)
        #expect(await until { controller.refresh(); return controller.leadClaims.projects.isEmpty })
        // Waited for: the test's in-process host forks its sessions, and a child forked a moment before keeps the
        // descriptor until it execs (O_CLOEXEC); the app's real host is another process.
        #expect(await until { (try? Self.attempt(file)) == "taken" })
        #expect(alerts.onMain.count == 0, "the claims touched the disk on the main thread")
    }

    /// A relaunch (the app quit, its lead running on in the host): the new app takes its live lead's claim again, never
    /// refused by itself, and a start then shows that lead.
    @Test func aRelaunchTakesItsLiveLeadsClaimAgain() async throws {
        let world = try relaunch.world()
        defer { world.stop() }
        let (lead, _) = try await relaunch.leadStarted(in: world)
        let (host, controller, alerts) = app(world)
        var told: [String] = []
        controller.tellUser = { title, body in told.append(title + " " + body) }
        host.connectIfRunning()
        #expect(await until { controller.leadClaims.projects == [world.root] })
        #expect(try Self.attempt(controller.leadClaims.file(world.root).path) == "EWOULDBLOCK")
        var selected: [UUID] = []
        controller.select = { selected.append($0) }
        controller.startLead(in: world.root)
        #expect(await until { selected == [lead.id] })
        #expect(alerts.list.isEmpty && told.isEmpty, "\(alerts.list) \(told)")
        #expect(alerts.onMain.count == 0, "the claims touched the disk on the main thread")
    }

    /// A relaunch that finds its live lead's claim held by another process says so on that project, once; it's taken
    /// once the other lets it go.
    @Test func aRelaunchFindingTheClaimHeldElsewhereSaysSo() async throws {
        let world = try relaunch.world()
        defer { world.stop() }
        _ = try await relaunch.leadStarted(in: world)
        let (host, controller, alerts) = app(world)
        var told: [String] = []
        controller.tellUser = { title, body in told.append(title + " " + body) }
        let holder = try await Self.holder(controller.leadClaims.file(world.root).path)
        defer { holder.terminate() }
        host.connectIfRunning()
        #expect(await until { controller.refresh(); return !told.isEmpty })
        #expect(told.first?.contains("The lead of \(world.project) runs without its claim") == true, "\(told)")
        #expect(told.first?.contains("Another VibeSwitcher (v2's node) leads \(world.project)") == true, "\(told)")
        #expect(Breadcrumbs.shared.lines.contains { $0.contains("lead: runs without its claim: Another VibeSwitcher (v2's node) leads \(world.project)") })
        // A whole later pass, back on the main thread, tells it no more.
        let passes = controller.claimPasses
        #expect(await until { controller.refresh(); return controller.claimPasses > passes + 1 })
        #expect(told.count == 1, "told again: \(told)")
        #expect(controller.leadClaims.projects.isEmpty)

        holder.terminate()
        holder.waitUntilExit()
        #expect(await until { controller.refresh(); return controller.leadClaims.projects == [world.root] })
        #expect(alerts.onMain.count == 0, "the claims touched the disk on the main thread")
    }

    // MARK: Helpers

    final class Alerts {
        var list: [(title: String, text: String)] = []
        /// How many times the claims touched the disk on the main thread (never: it waits on a busy disk).
        let onMain = Counter()
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func add() { lock.withLock { value += 1 } }
        var count: Int { lock.withLock { value } }
    }

    /// The relaunch suite's app on `world`'s host, its claims in a scratch folder and its alerts recorded.
    func app(_ world: LeadRelaunchTests.World) -> (HostClient, LeadController, Alerts) {
        // A lead that runs on: the flags the start appends are a comment to its shell.
        let (host, controller) = relaunch.relaunched(world, command: "exec /bin/sleep 600 #")
        controller.preflight = { _ in nil }
        controller.leadClaims = AppLeadClaims(folder: temp.url("claims"))
        let alerts = Alerts()
        let onMain = alerts.onMain
        controller.leadClaims.touching = { if Thread.isMainThread { onMain.add() } }
        controller.confirm = { title, text, buttons in alerts.list.append((title, text)); return buttons.count - 1 }
        return (host, controller, alerts)
    }

    /// A second process holding `path`'s claim (perl's flock, as the node's), once it says so.
    static func holder(_ path: String) async throws -> Process {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = ["-MFcntl=:flock", "-e", #"open(F, ">>", $ARGV[0]) or die; flock(F, LOCK_EX|LOCK_NB) or die; $| = 1; print "held\n"; sleep 600"#, path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let said = await offPool { String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self) }
        #expect(said == "held\n", "the holder didn't take the claim")
        return process
    }

    /// A second process's attempt on `path` (`LOCK_EX | LOCK_NB`): "taken", "EWOULDBLOCK", or what else failed.
    static func attempt(_ path: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = ["-MFcntl=:flock", "-e",
                             #"open(F, ">>", $ARGV[0]) or die "open: $!"; if (flock(F, LOCK_EX|LOCK_NB)) { print "taken" } elsif ($!{EWOULDBLOCK}) { print "EWOULDBLOCK" } else { print "other: $!" }"#,
                             path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: out, as: UTF8.self)
    }
}
