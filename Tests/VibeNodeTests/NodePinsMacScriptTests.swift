#if os(macOS)
import Foundation
import Testing

struct NodePinsMacScriptTests {
    @Test func administratorCommandsAndCleanup() throws {
        let scratch = Scratch()
        let folder = try scratch.shortFolder("vspins")
        let result = try runToEnd("/bin/bash", [
            packageFolder.appendingPathComponent("Tests/Tools/test-node-pins-mac.sh").path,
            packageFolder.appendingPathComponent("scripts/node-pins-mac.sh").path,
            folder.path,
            // The helper it publishes: the build's own, of this Mac's architecture alone.
            builtProducts.appendingPathComponent("vibeswitcher-trust").path
        ])
        #expect(result == 0)
    }

    /// The installer's list of the build's files for root (`install_files_rows`, the review of 2026-12-05's I2): made
    /// from what the install checked, sorted by path; a copy changed after it was made, a planted file and a link each
    /// refuse it (Tests/Tools/test-install-files-rows.sh).
    @Test func theInstallersListOfTheBuildsFilesIsWhatItLaidOut() throws {
        let scratch = Scratch()
        let folder = try scratch.shortFolder("vsfiles")
        let result = try runToEnd("/bin/bash", [
            packageFolder.appendingPathComponent("Tests/Tools/test-install-files-rows.sh").path,
            packageFolder.appendingPathComponent("scripts/install-node-mac.sh").path, folder.path
        ])
        #expect(result == 0)
    }

    /// The installer's fetch takes gh's token as git's GitHub header from a 0600 file in its own 0700 folder, named in
    /// the fetch's environment (GIT_CONFIG_GLOBAL), never as the header itself in an environment or arguments (it was
    /// /usr/bin/env's, which ps shows); the fetches run in a subshell and the file goes however they end
    /// (Tests/Tools/test-install-node-mac-auth.sh).
    @Test func theInstallersGitHubTokenIsInAPrivateFileGoneOnEveryWayOut() throws {
        let script = packageFolder.appendingPathComponent("scripts/install-node-mac.sh")
        let text = try String(contentsOf: script, encoding: .utf8)
        #expect(!text.contains("GIT_CONFIG_VALUE"), "the header goes in a 0600 file, not git's environment")
        #expect(text.contains(#"GIT_CONFIG_GLOBAL="${install_node_mac_auth:-/dev/null}""#))
        #expect(!text.contains("export token") && !text.contains("export basic"))
        let scratch = Scratch()
        let folder = try scratch.shortFolder("vsauth")
        let result = try runToEnd("/bin/bash", [
            packageFolder.appendingPathComponent("Tests/Tools/test-install-node-mac-auth.sh").path, script.path, folder.path
        ])
        #expect(result == 0)
    }
}
#endif
