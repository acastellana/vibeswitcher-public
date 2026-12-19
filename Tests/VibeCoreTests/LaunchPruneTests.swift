import Foundation
import Testing
@testable import VibeCore

/// The node's launch folders don't pile up (`LeadVault.Book.pruneLaunches`): each launch writes a folder of its own
/// (`launch-<UUID>`), and a day after its reservation closed as sealed the vault removes it, in the look gate, while
/// no session the host runs names it and everything in it is as sealed. Without it the folders grew by one a launch
/// until their read was cut at `ConfigSeal.maxEntries`, and every look held them again (bundle 1's blind check).
extension MacSealVaultTests {
    /// A launch of the node's placed into the launch folders and sealed by the lead's look: its folder.
    func sealedLaunch(app: LeadVault, lead: LeadVault, root: String) throws -> String {
        let name = LeadVault.newLaunchName()
        let folder = app.runFolder(root: root, name: name)
        var prepared = LeadLaunch.Prepared(command: "", promptFile: folder.path + "/prompt.md", mcpFile: folder.path + "/mcp.json",
                                           settingsFile: folder.path + "/settings.json")
        prepared.files = [prepared.promptFile: Data("prompt\n".utf8), prepared.settingsFile: Data("{}\n".utf8),
                          prepared.mcpFile: Data("{}\n".utf8)]
        #expect(try LeadVault(folder: app.folder, ask: lead.ask).placeLaunch(prepared, root: root, name: name))
        try #require(try lead.checkConfig(root: root).held.isEmpty)
        return folder.path
    }

    /// The clock a day and a second past now.
    static func aDayOn(_ book: LeadVault.Book) {
        let later = Date().timeIntervalSince1970 + LeadVault.Book.launchPruneAge + 1
        book.launchClock = { later }
    }

    /// A day on, a sealed launch's folder goes at the next look, and its going holds nothing (then or after); before a
    /// day, it stays.
    @Test(MacSealListTests.mac) func aSealedLaunchFolderGoesADayOn() throws {
        let (app, lead, book, root, _, _) = try nodeLaunchFixture()
        book.liveCommandsOf = { [] }
        let folder = try sealedLaunch(app: app, lead: lead, root: root)
        #expect(try lead.checkConfig(root: root).held.isEmpty)
        #expect(FileManager.default.fileExists(atPath: folder), "not a day yet")
        Self.aDayOn(book)
        #expect(try lead.checkConfig(root: root).held.isEmpty, "its going is no change")
        #expect(!FileManager.default.fileExists(atPath: folder))
        #expect(try lead.checkConfig(root: root).held.isEmpty)
    }

    /// What keeps a sealed launch folder a day on: a session the host runs whose command names it (a Claude session
    /// reads its `--settings`), a host that didn't tell its sessions (or one it doesn't know), or a launch folder held.
    @Test(MacSealListTests.mac, arguments: ["named", "untold", "held"]) func aLaunchFolderStaysWhileItMayBeRead(_ why: String) throws {
        let (app, lead, book, root, _, _) = try nodeLaunchFixture()
        let folder = try sealedLaunch(app: app, lead: lead, root: root)
        switch why {
        case "named": book.liveCommandsOf = { ["claude --settings '\(folder)/settings.json'"] }
        case "untold": book.liveCommandsOf = { nil }
        default:
            book.liveCommandsOf = { [] }
            try write("{}\n", app.runFolder(root: root, name: "worker-x").appendingPathComponent("settings.json").path)
            #expect(try lead.checkConfig(root: root).held == [Self.launchRow])
        }
        Self.aDayOn(book)
        _ = try lead.checkConfig(root: root)
        #expect(FileManager.default.fileExists(atPath: folder))
    }

    /// A launch folder whose files moved since they were sealed stays while that holds, for the user to see; once
    /// accepted (the record has them as they are now) it goes. A launch folder no reservation named, however old,
    /// never goes.
    @Test(MacSealListTests.mac) func onlyAReservedLaunchAsSealedGoes() throws {
        let (app, lead, book, root, _, _) = try nodeLaunchFixture()
        book.liveCommandsOf = { [] }
        let folder = try sealedLaunch(app: app, lead: lead, root: root)
        let planted = app.runFolder(root: root, name: LeadVault.newLaunchName()).appendingPathComponent("settings.json").path
        try write("{}\n", planted)
        try write("{\"hooks\": {}}\n", folder + "/settings.json")
        #expect(try lead.checkConfig(root: root).held == [Self.launchRow])
        Self.aDayOn(book)
        #expect(try lead.checkConfig(root: root).held == [Self.launchRow])
        #expect(FileManager.default.fileExists(atPath: folder + "/settings.json"), "held: nothing goes")
        _ = try app.checkConfig(root: root)
        #expect(try lead.checkConfig(root: root).held.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: folder), "accepted as it is, then gone")
        #expect(FileManager.default.fileExists(atPath: planted))
        #expect(try lead.checkConfig(root: root).held.isEmpty)
    }

    /// The launch folders' record keeps what went (`LinuxSealList.cameOrWent`): past the read's cut in gone entries, a
    /// folder as small as ever reads as no change, so the prune buys the headroom it's for.
    @Test func aRecordPastTheCutInGoneLaunchesIsNoChange() throws {
        let key = ConfigSeal.keyPrefix + LinuxSealList.runName
        var old: [String: String] = [:]
        for index in 0...(ConfigSeal.maxEntries / 4) {
            let name = "k/launch-\(index)"
            old[name] = "aaaaaaaaaaaaaaaa d 0"
            for file in ["prompt.md", "mcp.json", "settings.json"] { old[name + "/" + file] = "bbbbbbbbbbbbbbbb f 0" }
        }
        #expect(old.count > ConfigSeal.maxEntries)
        let new = ["k": "cccccccccccccccc d 0"]
        old["k"] = new["k"]
        let recorded = [key: "was", ConfigSeal.keysKey(of: key): ConfigSeal.encode(old)]
        let now = [key: "now", ConfigSeal.keysKey(of: key): ConfigSeal.encode(new)]
        let kept = try #require(LinuxSealList.cameOrWent(key: key, recorded: recorded, now: now))
        #expect(ConfigSeal.decode(kept).count == old.count)
    }
}
