import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

struct MixedApproveTests {
    @Test func helpExplainsHowToAcceptMovesOutsideTheBatch() async throws {
        let scratch = Scratch()
        let shown = try await run(commandLine, ["--help"], environment: ["HOME": scratch.url("home").path])
        let line = try #require(shown.output.split(separator: "\n").first { $0.contains("vibeswitcher approve [") })
        #expect(line.contains("one code") && line.contains("its own command") && line.contains("base accept"))
    }

    @Test func defaultApprovalNamesAnyBaseMoveStillOpenAfterAcceptingConfig() async throws {
        let scratch = Scratch()
        let world = try await CardWorld.make(scratch, macApp: true)
        defer { world.stop() }
        let home = world.host.home.path
        world.queue.sync {
            world.requests.home = home
            if Platform.CodeIdentity.isAvailable { world.requests.actionRecord = MemoryVaultV2().client }
        }
        let vault = world.world.link.vault
        let workflow = LeadWorkflow.load(from: ConfigHoldStore.workflowPath(root: home))
        try await offPool {
            try vault.setGuardedSettings(ConfigHoldStore.recordedHashes(workflow), root: home)
            _ = try vault.setReviewFloor(LeadReviewFloor.starting(from: workflow), root: home)
        }
        let settings = world.host.home.appendingPathComponent(".claude/settings.json")
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #"{"env":{"A":"1"}}"#.write(to: settings, atomically: true, encoding: .utf8)
        _ = try #require(await world.ask("config.held", ["folder": .string(home)]))
        try #"{"env":{"A":"2"}}"#.write(to: settings, atomically: true, encoding: .utf8)
        let repo = world.repo
        try await offPool { try vault.setGuardedSettings([ConfigHoldStore.baseBranchKey: LeadVault.hash("")], root: repo) }
        let shown = try #require(await world.ask("base.show", ["folder": .string(repo)], action: nil))
        let base = try #require(shown.result?["card"]?["id"]?.string, "\(shown)")
        let listed = try #require(await world.ask("approve.list", action: nil)?.result)
        let configItems = try #require(listed["items"]?.array?.filter { $0["kind"]?.string == "config.accept" })
        try #require(configItems.count == 1 && world.card(base)?.isOpen == true, "\(listed)")
        let batch = try #require(listed["batch"])
        let code = try #require(listed["code"])
        let approved = try #require(await world.ask("approve", ["batch": batch, "code": code]))
        try #require(approved.result?["done"]?.array?.contains { $0["kind"]?.string == "config.accept" } == true, "\(approved)")
        try #require(world.card(base)?.isOpen == true, "the base has no recorded starting head and needs its own accept")
        #expect(listed["own"]?.array?.contains { $0["command"]?.string == "vibeswitcher base accept \(base)" &&
                    $0["text"]?.string?.contains("folder was outside this batch's repository scan") == true } == true,
                "config accepted and base still open without its command: \(listed)")
    }
}
