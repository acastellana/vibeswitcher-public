import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// Every setting from the page (docs/superpowers/specs/2026-11-29-v2-settings-in-page-design.md): each setting's class
/// is its own (`NodeSettings.Setting.page`), the page's catalog (the mock the page and its screenshots read) is the
/// node's, key for key and rule for rule, and a plain setting (class a) is a page's to set, max_workers among them.
@Suite(.timeLimit(.minutes(5)))
struct SettingsInPageTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private let scratch = Scratch()

    /// The mock's catalog (WebApp/js/mock.js `settingsResult`) holds every setting of the node's, and its rule for each:
    /// `PAGE_SETS` is exactly the node's class (a), so the page tests and the screenshots draw what a node sends.
    @Test func thePagesCatalogIsTheNodes() throws {
        let mock = try String(contentsOf: Self.repo.appendingPathComponent("WebApp/js/mock.js"), encoding: .utf8)
        for setting in NodeSettings.all {
            #expect(mock.contains("('\(setting.key)', "), "\(setting.key) isn't in the mock's catalog")
        }
        let start = try #require(mock.range(of: "const PAGE_SETS = new Set(["))
        let end = try #require(mock.range(of: "]);", range: start.upperBound..<mock.endIndex))
        let listed = Set(mock[start.upperBound..<end.lowerBound].split(separator: ",").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \n'")) }.filter { !$0.isEmpty })
        let sets = Set(NodeSettings.all.filter { $0.page == .sets }.map(\.key))
        #expect(listed == sets, "the mock's PAGE_SETS \(listed.sorted()) isn't the node's class (a) \(sets.sorted())")
    }

    /// max_workers (a guard rail) is class (a): the user made a held change of it a trusted page's one click (S13 row
    /// 3′), so the user's own set of it from a page is taken as every plain setting's is; what stays a terminal's is
    /// still refused.
    @Test func maxWorkersIsAPagesToSetAndTheRestStayAsTheyWere() async throws {
        let world = try await CardWorld.make(scratch)
        defer { world.stop() }
        let acting = ActingPages(vault: MemoryVaultV2().client)
        _ = try acting.set(level: "trust")
        world.queue.sync { world.requests.actingPages = acting }
        let request = { (key: String, value: String) in
            NodeWire.Request(id: "1", kind: "set", args: ["folder": .string(world.repo), "key": .string(key), "value": .string(value)], action: UUID().uuidString)
        }
        #expect(world.queue.sync { world.requests.pageSetRefusal(request("max_workers", "6")) } == nil)
        #expect(NodeSettings.setting("max_workers")?.guardRail == true, "still recorded in the vault as the user's rail")
        for (key, value) in [("verifier_model", "opus"), ("floor_merge_policy", "auto"), ("security_audit_model", "opus"), ("lead_mail", "off"), ("policy", "x")] {
            #expect(world.queue.sync { world.requests.pageSetRefusal(request(key, value)) } != nil, "\(key)")
        }
    }
}
