import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// A held card's words on what looks like the user's own install or start (2026-12-06: after the user's install of
/// build 7 and the node's restart, a hold of four things, the builds folder and the node's launch agent file among
/// them, stopped the project with nothing saying they were the user's own minutes before). Said only from what the
/// thing itself shows, as a likeness ("looks like"): a builds folder whose one change is the new build its `installs`
/// record names; a launch agent file byte for byte what `start` writes. Still held, still the user's Accept. A changed
/// binary in the builds folder (a trojaned node, whatever the record says), another agent beside the plist, or a plist
/// `start` doesn't write says nothing more (the blind check of 2026-12-06). And only of the build this node runs, said
/// whole with its day (the security review's I2: a planted build with its own record, `current` link and a template
/// plist earned the words, its 8 digits and an hour the writer's to choose).
struct HeldProvenanceTests {
    private let commit = "4cae9b9aea9721b28bb1d448a3281e48cdf7de53"
    private let installed = ISO8601DateFormatter().date(from: "2026-12-06T06:56:21Z")!

    private var facts: HeldWhat.Facts {
        var facts = HeldWhat.Facts()
        facts.lastInstall = (commit, installed)
        facts.runningBuild = commit
        return facts
    }

    private func item(_ name: String, _ files: [(String, ConfigSeal.HeldFile.Change)] = [], at: Date? = nil) -> ConfigHoldStore.Item {
        ConfigHoldStore.Item(name: name, changedAt: at, files: files.map { ConfigSeal.HeldFile(path: $0.0, change: $0.1) })
    }

    @Test func aNewBuildTheInstallRecordNamesLooksLikeTheUsersInstall() {
        let added = item("~/.vibeswitcher/v2/builds", [("\(commit)/bin/vibeswitcher-host", .added), ("\(commit)/\(BuildInfo.fileName)", .added)])
        let what = HeldWhat.described(added, facts: facts).what
        #expect(what.contains("the builds folder's record names build \(commit) installed on \(HeldWhat.clock(installed)), the build this node runs: looks like your install"), "\(what)")
        #expect(HeldWhat.clock(installed).count == "2026-12-06 06:56".count, "the day said, not only the hour")
        // A node binary of an installed build replaced: never said to be the install, whatever the record names.
        let trojan = item("~/.vibeswitcher/v2/builds", [("\(commit)/bin/vibeswitcher-node", .changed)])
        #expect(!HeldWhat.described(trojan, facts: facts).what.contains("install"), "\(HeldWhat.described(trojan, facts: facts).what)")
        // A new build the record doesn't name last, or no record: only `describe`'s own likeness.
        var other = facts
        other.lastInstall = ("8218ead046ef479c60c3b7e554013759ef2bd009", installed)
        #expect(!HeldWhat.described(added, facts: other).what.contains("your install"))
        #expect(!HeldWhat.described(added, facts: HeldWhat.Facts()).what.contains("your install"))
    }

    /// The security review's I2, its sequence: a process of the user's makes a build of its own, appends it to `installs`,
    /// relinks `current` and writes the plist byte for byte from the template for it. Not the build this node runs: no
    /// likeness on either row. And a plist start's for another build of the folder, not the one `installs` names last.
    @Test func aPlantedBuildIsNeverSaidToLookLikeTheUsers() {
        let planted = "1234567890abcdef1234567890abcdef12345678"
        var forged = facts
        forged.lastInstall = (planted, installed)
        forged.currentBuild = planted
        forged.listingsPlain = true
        forged.plistIsStarts = planted
        let listing = ConfigHoldStore.Item(name: "~/.vibeswitcher/v2/builds", change: ". changed, \(planted) added, current changed, installs changed")
        #expect(!HeldWhat.described(listing, facts: forged).what.contains("looks like"), "\(HeldWhat.described(listing, facts: forged).what)")
        let shaped = item("~/.vibeswitcher/v2/builds", [("\(planted)/bin/vibeswitcher-host", .added), ("\(planted)/\(BuildInfo.fileName)", .added)])
        // (`describe`'s own shape words, build 7's, stay: what it says of the folder's change, not whose it is.)
        #expect(!HeldWhat.described(shaped, facts: forged).what.contains("your install"), "\(HeldWhat.described(shaped, facts: forged).what)")
        #expect(!HeldWhat.described(item("~/" + MacSealList.plist), facts: forged).what.contains("looks like"))
        var none = facts
        none.runningBuild = nil
        #expect(!HeldWhat.described(item("~/.vibeswitcher/v2/builds", [("\(commit)/bin/vibeswitcher-host", .added)]), facts: none).what.contains("looks like"),
                "no build this node runs, nothing vouched")
    }

    /// The Mac's rows are listings: their change in words, read back strictly; never where a name could forge them.
    @Test func aListingsWordsAreReadBackStrictly() {
        var plain = facts
        plain.currentBuild = commit
        plain.listingsPlain = true
        plain.plistIsStarts = commit
        func listing(_ name: String, _ change: String) -> ConfigHoldStore.Item { ConfigHoldStore.Item(name: name, change: change) }
        let install = listing("~/.vibeswitcher/v2/builds", ". changed, \(commit) added, current changed, installs changed")
        #expect(HeldWhat.described(install, facts: plain).what.contains("looks like your install"))
        #expect(!HeldWhat.described(listing("~/.vibeswitcher/v2/builds", "\(commit) changed, installs changed"), facts: plain).what.contains("your install"),
                "the build's own entry changed, not added")
        #expect(!HeldWhat.described(listing("~/.vibeswitcher/v2/builds", "\(commit) added, planted added"), facts: plain).what.contains("your install"))
        var elsewhere = plain
        elsewhere.currentBuild = "8218ead046ef479c60c3b7e554013759ef2bd009"
        #expect(!HeldWhat.described(install, facts: elsewhere).what.contains("your install"), "current names another build")
        var comma = plain
        comma.listingsPlain = false
        #expect(!HeldWhat.described(install, facts: comma).what.contains("your install"), "a name with a comma could forge the words")
        #expect(HeldWhat.described(listing("~/Library/LaunchAgents", "dev.vibeswitcher.node.plist changed"), facts: plain).what.contains("looks like your start"))
        #expect(!HeldWhat.described(listing("~/Library/LaunchAgents", "dev.vibeswitcher.node.plist changed, com.example.agent.plist added"), facts: plain)
            .what.contains("your start"))
    }

    @Test func aLaunchAgentFileStartWritesLooksLikeTheUsersStart() {
        var start = facts
        start.plistIsStarts = commit
        let at = installed.addingTimeInterval(300)
        let plist = HeldWhat.described(item("~/" + MacSealList.plist, at: at), facts: start).what
        #expect(plist.contains("byte for byte the launch agent file `vibeswitcher start` writes for build \(commit), the build this node runs: looks like your start"),
                "\(plist)")
        #expect(!plist.contains("changed at"), "no time of the writer's choosing beside it")
        let folder = item("~/Library/LaunchAgents", [("dev.vibeswitcher.node.plist", .changed)], at: at)
        #expect(HeldWhat.described(folder, facts: start).what.contains("looks like your start"))
        let beside = item("~/Library/LaunchAgents", [("dev.vibeswitcher.node.plist", .changed), ("com.example.agent.plist", .added)], at: at)
        #expect(!HeldWhat.described(beside, facts: start).what.contains("your start"), "another agent beside it: said as it is")
        #expect(!HeldWhat.described(item("~/" + MacSealList.plist, at: at), facts: facts).what.contains("your start"), "not start's bytes")
    }

    /// The facts read from a home: the builds folder's `installs` record's last line; and whether the launch agent file is
    /// byte for byte start's for the build that record names last (not once one key of it changed, nor for another build).
    @Test func theFactsAreReadFromTheRecordAndTheFilesBytes() throws {
        let scratch = Scratch()
        let home = scratch.url("home").path
        let builds = NodeFolders.defaultPrefix(accountHome: home)
        try FileManager.default.createDirectory(atPath: (builds as NSString).appendingPathComponent(commit), withIntermediateDirectories: true)
        try "8218ead046ef479c60c3b7e554013759ef2bd009 2026-12-05T22:45:36Z\n\(commit) 2026-12-06T06:56:21Z\n"
            .write(toFile: (builds as NSString).appendingPathComponent("installs"), atomically: true, encoding: .utf8)
        let job = try NodeAgent.Job.node(prefix: builds, commit: commit, home: home, dataRoot: NodeFolders.nodeRoot(accountHome: home), atLogin: true).get()
        let bytes = try NodeAgent.plist(job).get()
        let plist = NodeAgent.path(home: home)
        try FileManager.default.createDirectory(atPath: (plist as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try bytes.write(to: URL(fileURLWithPath: plist))
        let read = HeldWhat.facts(home: home)
        #expect(read.lastInstall?.commit == commit && read.lastInstall?.at == installed)
        #expect(read.plistIsStarts == commit)
        var changed = job
        changed.programArguments.append("--also")
        try NodeAgent.plist(changed).get().write(to: URL(fileURLWithPath: plist))
        #expect(HeldWhat.facts(home: home).plistIsStarts == nil, "a program argument start doesn't write")
        // Start's bytes for an older build of the folder: not the one `installs` names last.
        let older = "8218ead046ef479c60c3b7e554013759ef2bd009"
        try FileManager.default.createDirectory(atPath: (builds as NSString).appendingPathComponent(older), withIntermediateDirectories: true)
        let olderJob = try NodeAgent.Job.node(prefix: builds, commit: older, home: home, dataRoot: NodeFolders.nodeRoot(accountHome: home), atLogin: true).get()
        try NodeAgent.plist(olderJob).get().write(to: URL(fileURLWithPath: plist))
        #expect(HeldWhat.facts(home: home).plistIsStarts == nil, "start's file for another build")
        #expect(HeldWhat.facts(home: home, running: commit).runningBuild == commit)
    }

    /// On the real path (2026-12-06's incident, the advisor's check): a scratch host's home sealed, then what an install
    /// and a start write there (a new build's folder, the `installs` line, `current` relinked; the launch agent file
    /// start writes for that build), then the card `config held` draws: each item says it looks like the user's own.
    @Test func aRealInstallAndStartSayItOnTheCard() async throws {
        let scratch = Scratch()
        let world = try await CardWorld.make(scratch, macApp: true)
        defer { world.stop() }
        let home = world.host.home.path
        // The Mac node's list watched, as a checked Mac node's host does (`HostServer.isMacNodeHost`).
        world.host.book.watchesMacList = true
        // Everything the home watches accepted as it is: its card drawn and accepted (the accept's own act, as `config
        // accept` runs it once the user's action is recorded), until nothing is held.
        // The home's card as `config held` answers it (one with nothing held isn't kept: its value only).
        func held() async throws -> NodeWire.Value {
            let reply = try #require(await world.ask("config.held", ["folder": .string(home)]))
            return try #require(reply.result?["card"], "\(reply)")
        }
        func sealAll() async throws {
            for _ in 0..<3 {
                let card = try await held()
                guard card["open"]?.bool == true, let id = card["id"]?.string else { return }
                let done = Locked<String?>(nil)
                world.queue.async { world.engine.configAccept(card: id) { done.value = (try? $0.get()) == nil ? "\($0)" : "" } }
                _ = await eventually(timeout: 120) { done.value != nil }
                try #require(done.value == "", "\(done.value ?? "no answer")")
            }
        }
        let builds = NodeFolders.defaultPrefix(accountHome: home)
        let old = "8218ead046ef479c60c3b7e554013759ef2bd009"
        try FileManager.default.createDirectory(atPath: (builds as NSString).appendingPathComponent(old), withIntermediateDirectories: true)
        try "\(old) 2026-12-05T22:45:36Z\n".write(toFile: (builds as NSString).appendingPathComponent("installs"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: (builds as NSString).appendingPathComponent("current"), withDestinationPath: old)
        let plist = NodeAgent.path(home: home)
        try FileManager.default.createDirectory(atPath: (plist as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let dataRoot = NodeFolders.nodeRoot(accountHome: home)
        try NodeAgent.plist(try NodeAgent.Job.node(prefix: builds, commit: old, home: home, dataRoot: dataRoot, atLogin: true).get()).get()
            .write(to: URL(fileURLWithPath: plist))
        try await sealAll()

        // The install of the new build, then `start` writing its agent.
        try FileManager.default.createDirectory(atPath: (builds as NSString).appendingPathComponent(commit + "/bin"), withIntermediateDirectories: true)
        try "binary".write(toFile: (builds as NSString).appendingPathComponent(commit + "/bin/vibeswitcher-host"), atomically: true, encoding: .utf8)
        let installs = (builds as NSString).appendingPathComponent("installs")
        try ("\(old) 2026-12-05T22:45:36Z\n\(commit) 2026-12-06T06:56:21Z\n").write(toFile: installs, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(atPath: (builds as NSString).appendingPathComponent("current"))
        try FileManager.default.createSymbolicLink(atPath: (builds as NSString).appendingPathComponent("current"), withDestinationPath: commit)
        try NodeAgent.plist(try NodeAgent.Job.node(prefix: builds, commit: commit, home: home, dataRoot: dataRoot, atLogin: true).get()).get()
            .write(to: URL(fileURLWithPath: plist))

        // The card as an engine of the build this node runs draws it (`Options.runningBuild`; a node's own reads its build
        // folder's record).
        var options = LeadEngine.Options()
        options.answersTrust = false
        options.home = home
        options.runningBuild = commit
        let running = LeadEngine(root: world.host.root, nodeRoot: nil, link: world.world.link, clock: nil, options: options)
        func drawnBy(_ engine: LeadEngine) async throws -> [String] {
            let drawn = Locked<Result<WireKinds.ConfigHeld.Result, LeadEngine.CardFailure>?>(nil)
            world.queue.async { engine.configHeld(root: home, diff: nil) { drawn.value = $0 } }
            _ = await eventually(timeout: 120) { drawn.value != nil }
            let card = try #require(try drawn.value?.get().card, "\(String(describing: drawn.value))")
            return (card["config"]?["items"]?.array ?? []).map { "\($0["name"]?.string ?? ""): \($0["what"]?.string ?? "-")" }
        }
        let said = try await drawnBy(running)
        let buildsSaid = said.first { $0.hasPrefix("~/.vibeswitcher/v2/builds:") }
        #expect(buildsSaid?.contains("record names build \(commit) installed on \(HeldWhat.clock(installed)), the build this node runs: looks like your install") == true, "\(said)")
        // The Mac's rows (the launch agent file and its folder) are the Mac list's alone (`MacSealList.watched` is empty
        // elsewhere: the security review's I3), so their words are seen on a Mac only.
        #if os(macOS)
        let plistSaid = said.filter { $0.hasPrefix("~/" + MacSealList.plist + ":") || $0.hasPrefix("~/Library/LaunchAgents:") }
        #expect(!plistSaid.isEmpty && plistSaid.allSatisfy { $0.contains("looks like your start") }, "\(said)")
        #endif
        // An engine of another build (a planted one the record and `current` name): no likeness.
        var other = options
        other.runningBuild = old
        let elsewhere = try await drawnBy(LeadEngine(root: world.host.root, nodeRoot: nil, link: world.world.link, clock: nil, options: other))
        #expect(!elsewhere.contains { $0.contains("looks like") }, "\(elsewhere)")

        // A build's binary replaced afterwards: its folder's entry changed, never said to be an install.
        try await sealAll()
        try "trojan".write(toFile: (builds as NSString).appendingPathComponent(commit + "/bin/vibeswitcher-host"), atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: (builds as NSString).appendingPathComponent(commit))
        let again = try await drawnBy(running)
        #expect(!again.contains { $0.contains("looks like your install") }, "\(again)")
    }
}
