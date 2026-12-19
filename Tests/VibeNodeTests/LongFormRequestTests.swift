import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// The review of the first-visible branch, its fourth finding, asked as the command line asks it: `config.held` with
/// `long` from the user's terminal carries every held thing's lines whole (the long line the page cuts at 300, the
/// value it masks, the mode row) in `whole`, every part of it; before, the reply carried the card alone. The arguments
/// are sent untyped, as any client sends them. The engine's cards vault is a scratch `LeadVault.Book`'s, whose home is
/// the scratch host's.
@Suite(.timeLimit(.minutes(5)))
struct LongFormRequestTests {
    private let scratch = Scratch()

    @Test func aTerminalsLongReadCarriesEveryLineWhole() async throws {
        let book = LeadVault.Book()
        let made = Locked<LeadVault?>(nil)
        let world = try await CardWorld.make(scratch) { host in
            book.configHome = host.home.path
            let vault = book.vault(folder: host.root.appendingPathComponent("cards-book", isDirectory: true), as: { .app })
            made.value = vault
            return vault
        }
        defer { world.stop() }
        let app = try #require(made.value)
        let (repo, home) = (world.repo, world.host.home.path)
        let skill = home + "/.claude/skills/mine/SKILL.md"
        try FileManager.default.createDirectory(atPath: (skill as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try "name: mine\nold\nend\n".write(toFile: skill, atomically: true, encoding: .utf8)
        try await offPool {
            try FileManager.default.createDirectory(at: world.host.root.appendingPathComponent("cards-book"), withIntermediateDirectories: true)
            try app.bind(try app.startLead(root: repo, branch: "main"), root: repo, session: "lead-session")
            _ = try app.checkConfig(root: repo)
        }
        let asLead = book.vault(folder: app.folder, as: { .session("lead-session") })
        let long = String(repeating: "a", count: 340)
        let token = "ghp_" + String(repeating: "Ab1", count: 12)
        try "name: mine\n\(long)y\ncolour=blue key \(token)\nend\n".write(toFile: skill, atomically: true, encoding: .utf8)
        #expect(chmod(skill, 0o755) == 0)
        let held = try await offPool { try asLead.checkConfig(root: repo).held }
        #expect(held == ["~/.claude/skills"], "\(held)")
        let reply = try #require(await world.ask("config.held", ["folder": .string(repo), "long": .bool(true)]))
        #expect(reply.ok, "\(reply)")
        var whole = reply.result?["whole"]?.array?.compactMap(\.string) ?? []
        for part in 1..<max(1, reply.result?["parts"]?.int ?? 1) {
            let next = try #require(await world.ask("config.held", ["folder": .string(repo), "long": .bool(true), "part": .int(part)]))
            whole += next.result?["whole"]?.array?.compactMap(\.string) ?? []
        }
        let text = whole.joined(separator: "\n")
        #expect(text.contains("+ " + long + "y"), "the long line whole: \(text)")
        #expect(text.contains("+ colour=blue key " + token), "unmasked for the user's terminal: \(text)")
        #expect(text.contains("mode 644 → 755"), "the mode row: \(text)")
    }

    /// The round-four re-check (item 2): a page's Show what changed gets what its lines show (`shown`) from the same
    /// reading as the lines. The kept copy of the last accept removed after the card was drawn whole: the read's lines say
    /// no earlier copy was kept, and its `shown` says none (the sheet's label and the card's count follow it), never the
    /// card's earlier "whole".
    @Test func aDiffReadSaysWhatItsOwnLinesShow() async throws {
        let book = LeadVault.Book()
        let made = Locked<LeadVault?>(nil)
        let world = try await CardWorld.make(scratch) { host in
            book.configHome = host.home.path
            let vault = book.vault(folder: host.root.appendingPathComponent("cards-book", isDirectory: true), as: { .app })
            made.value = vault
            return vault
        }
        defer { world.stop() }
        let app = try #require(made.value)
        let (repo, home) = (world.repo, world.host.home.path)
        let skill = home + "/.claude/skills/mine/SKILL.md"
        try FileManager.default.createDirectory(atPath: (skill as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try "name: mine\nold\nend\n".write(toFile: skill, atomically: true, encoding: .utf8)
        try await offPool {
            try FileManager.default.createDirectory(at: world.host.root.appendingPathComponent("cards-book"), withIntermediateDirectories: true)
            try app.bind(try app.startLead(root: repo, branch: "main"), root: repo, session: "lead-session")
            _ = try app.checkConfig(root: repo)
        }
        let asLead = book.vault(folder: app.folder, as: { .session("lead-session") })
        try "name: mine\nnew\nend\n".write(toFile: skill, atomically: true, encoding: .utf8)
        let held = try await offPool { try asLead.checkConfig(root: repo).held }
        #expect(held == ["~/.claude/skills"], "\(held)")
        let name = "~/.claude/skills"
        // Drawn whole, and a read now says whole with the lines.
        let drawn = try #require(await world.ask("config.held", ["folder": .string(repo)]))
        let item = drawn.result?["card"]?["config"]?["items"]?.array?.first { $0["name"]?.string == name }
        #expect(item?["shown"]?.string == "whole", "\(String(describing: item))")
        let first = try #require(await world.ask("config.held", ["folder": .string(repo), "diff": .string(name)]))
        #expect(first.result?["shown"]?["shown"]?.string == "whole", "\(first)")
        #expect(first.result?["shown"]?["linesShown"]?.int == 2 && first.result?["shown"]?["linesChanged"]?.int == 2, "\(first)")
        #expect(first.result?["difference"]?.array?.compactMap(\.string).contains("+ new") == true, "\(first)")
        // The kept copy gone: the held file's hash unchanged, the read's lines and its `shown` both say so.
        let copies = home + "/.vibeswitcher/seal-copies"
        let kept = try FileManager.default.contentsOfDirectory(atPath: copies)
        #expect(!kept.isEmpty)
        for file in kept { try FileManager.default.removeItem(atPath: copies + "/" + file) }
        let again = try #require(await world.ask("config.held", ["folder": .string(repo), "diff": .string(name)]))
        let lines = again.result?["difference"]?.array?.compactMap(\.string) ?? []
        #expect(lines.contains { $0.contains("No earlier copy was kept") }, "\(lines)")
        #expect(again.result?["shown"]?["shown"]?.string == "none", "\(again)")
        #expect(again.result?["shown"]?["linesShown"] == nil, "no count for nothing shown")
    }
}
