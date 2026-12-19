import Foundation
import Testing
@testable import VibeCore
@testable import VibeHost

/// The launch folders' prune through a real session host (holds-3's review, B): the host tells the vault the commands
/// of the sessions it runs (`HostServer.launchCommands`), and a session started with no command (a Shell) names no
/// launch folder, so one kept open doesn't keep every folder (until their read was cut again). A session whose command
/// names a folder still keeps it. Linux's host only: the Mac's tells them as a node's host alone.
@Suite(.serialized, hostTestLimit) struct LaunchPruneHostTests {
    let temp = Scratch()

    @Test(.enabled(if: !Platform.CodeIdentity.isAvailable, "Linux's host tells its sessions to the prune")) func aShellOpenDoesntKeepTheLaunchFolders() async throws {
        let book = LeadVault.Book()
        book.configHome = temp.url("config-home").resolvingSymlinksInPath().path
        try FileManager.default.createDirectory(atPath: book.configHome, withIntermediateDirectories: true)
        let root = temp.url("repo").resolvingSymlinksInPath().path
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        let host = try TestHost(vault: book)
        let app = try TestClient(host)
        let vault = LeadVault(folder: URL(fileURLWithPath: book.configHome + "/.vibeswitcher/lead", isDirectory: true)) { request in
            guard let reply = app.vault(request) else { throw LeadVault.Refused("no answer") }
            return reply
        }
        _ = try vault.checkConfig(root: root)
        func place(_ text: String) throws -> String {
            let name = LeadVault.newLaunchName()
            let folder = vault.runFolder(root: root, name: name).path
            var prepared = LeadLaunch.Prepared(command: "", promptFile: folder + "/prompt.md", mcpFile: folder + "/mcp.json",
                                               settingsFile: folder + "/settings.json")
            prepared.files = [folder + "/prompt.md": Data(text.utf8)]
            try #require(try vault.placeLaunch(prepared, root: root, name: name))
            return folder
        }
        let gone = try place("a long prompt\n")
        let named = try place("another\n")
        #expect(try vault.checkConfig(root: root).held.isEmpty, "both sealed")
        let shell = try await app.spawn(nil, cwd: root)
        let reading = try await app.spawn("sleep 600 # '\(named)/prompt.md'", cwd: root)
        #expect(shell.command == nil && reading.command != nil)
        let later = Date().timeIntervalSince1970 + LeadVault.Book.launchPruneAge + 1
        book.launchClock = { later }
        #expect(app.latest(shell.id)?.isLive ?? shell.isLive, "the Shell still open at the look")
        #expect(try vault.checkConfig(root: root).held.isEmpty, "its going is no change")
        #expect(app.latest(shell.id)?.isLive ?? shell.isLive, "and after it")
        #expect(!FileManager.default.fileExists(atPath: gone), "a Shell open names no launch folder")
        #expect(FileManager.default.fileExists(atPath: named + "/prompt.md"), "a live session's command names it")
        #expect(try vault.checkConfig(root: root).held.isEmpty)
    }

    /// The host's word for a session with no command: none named, never "unknown".
    @Test func aSessionWithNoCommandNamesNone() {
        #expect(HostServer.launchCommands([nil, "claude --settings '/x/launch-1/settings.json'", nil]) == ["claude --settings '/x/launch-1/settings.json'"])
        #expect(HostServer.launchCommands([nil]) == [])
    }
}
