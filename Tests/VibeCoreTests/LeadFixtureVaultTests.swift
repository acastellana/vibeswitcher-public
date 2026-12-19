import Foundation
import Testing
@testable import VibeCore

/// The team fixture's vault sits where a node's does: its folder is `<book.configHome>/<node root>/lead`, so the launch
/// folders it places files in are the ones the seal walks (`~/<node root>/lead/run`). `Scratch.url` returns a new folder
/// at every call: a fixture that took the vault's folder and the book's `configHome` from two calls had them in two
/// folders, and on Linux every Codex launch was held as not placed.
struct LeadFixtureVaultTests: LeadTeamFixture {
    let temp = Scratch()
    let vault: LeadVault
    init() { vault = Self.newVault(in: temp) }

    @Test func theVaultsFolderIsInsideTheConfigHomeTheSealWalks() {
        let home = book.configHome
        #expect(vault.folder.path == home + "/" + NodeSealRows.current.root + "/lead", "\(vault.folder.path) in \(home)")
        #expect(vault.runFolder(root: "/r", name: "launch-x").path.hasPrefix(home + "/" + NodeSealRows.current.run + "/"))
    }
}
