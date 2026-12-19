import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// The held-config card's data (`ConfigHoldStore`; the app's `ConfigHoldsTests`, ported: the engine plan's E6): a held
/// folder's paths and time come from what the vault holds, never the folder's own modification time; `config held
/// --diff` names a change and shows its difference; an accept seals only what its card showed; and what the card shows
/// reaches the terminal inert.
struct ConfigHoldStoreTests {
    private let scratch = Scratch()

    /// A vault that answers with `record` and refuses everything else.
    private func vault(answering record: [String: String]) -> LeadVault {
        LeadVault(folder: scratch.url("vault")) { request in
            guard case .guarded = request else { throw LeadVault.Refused("none") }
            return .guarded(record)
        }
    }

    @Test func aHeldFoldersPathsAndTimeAreWhatTheVaultHolds() throws {
        let key = ConfigSeal.keyPrefix + "~/.claude/skills"
        let line = "\(key)\tH\tr\ta/SKILL.md changed, b/run.sh added and 3 more\t1700000500"
        let shown = try ConfigHoldStore.held(root: "/r", vault: vault(answering: [ConfigSeal.heldKey: line]), home: scratch.url("home").path).get()
        #expect(shown.items.map(\.name) == ["~/.claude/skills"])
        #expect(shown.items.first?.change == "a/SKILL.md changed, b/run.sh added and 3 more")
        #expect(shown.items.first?.changedAt == Date(timeIntervalSince1970: 1_700_000_500))
        #expect(shown.items.first?.size == nil)
        #expect(shown.items.first?.hash == "H")
        #expect(shown.hashes == [key: "H"])
    }

    /// A folder's own time is never shown: only a file's.
    @Test func changedAtReadsFilesNeverAFoldersOwnTime() throws {
        let home = scratch.url("home").path
        try FileManager.default.createDirectory(atPath: home + "/.claude/skills", withIntermediateDirectories: true)
        try "x\n".write(toFile: home + "/.zshrc", atomically: true, encoding: .utf8)
        let times = ConfigHoldStore.changedAt(["~/.claude/skills", "~/.zshrc"], root: "/r", home: home)
        #expect(times["~/.claude/skills"] == nil)
        #expect(times["~/.zshrc"] != nil)
    }

    /// A plugin's or a settings file's scripts carry no time: their path's time isn't when the code that changed was.
    @Test func changedAtGivesAPluginOrASettingsScriptsNoTime() throws {
        let home = scratch.url("home").path
        let install = home + "/.claude/plugins/cache/m/p/1"
        try FileManager.default.createDirectory(atPath: install, withIntermediateDirectories: true)
        try #"{"enabledPlugins":{"p@m":true}}"#.write(toFile: home + "/.claude/settings.json", atomically: true, encoding: .utf8)
        try #"{"version":2,"plugins":{"p@m":[{"scope":"user","installPath":"\#(install)"}]}}"#
            .write(toFile: home + "/.claude/plugins/installed_plugins.json", atomically: true, encoding: .utf8)
        let times = ConfigHoldStore.changedAt(["~/.claude/settings.json's scripts", "~/.claude/plugins: p@m", "~/.claude/settings.json"], root: "/r", home: home)
        #expect(times["~/.claude/settings.json's scripts"] == nil)
        #expect(times["~/.claude/plugins: p@m"] == nil)
        #expect(times["~/.claude/settings.json"] != nil)
    }

    // MARK: The card's detail

    /// A vault's whole loop: a real book on a scratch home, a lead and a worker, and the sync's folder sealed.
    private func team() throws -> (home: String, root: String, app: LeadVault, asLead: LeadVault, skill: String, manifest: String) {
        let home = scratch.url("home").resolvingSymlinksInPath().path
        let folder = scratch.url("vault")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let root = ((home as NSString).appendingPathComponent("repo") as NSString).standardizingPath
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        let account = home + "/.claude/skills/synced/acct-1"
        try FileManager.default.createDirectory(atPath: account + "/built-in-browser", withIntermediateDirectories: true)
        let skill = account + "/built-in-browser/SKILL.md", manifest = account + "/manifest.json"
        try "name: browser\nold\nend\n".write(toFile: skill, atomically: true, encoding: .utf8)
        try #"{"round":1}"#.write(toFile: manifest, atomically: true, encoding: .utf8)
        let book = LeadVault.Book()
        book.configHome = home
        let app = book.vault(folder: folder, as: { .app })
        try app.bind(try app.startLead(root: root, branch: "main"), root: root, session: "lead-session")
        #expect(try app.checkConfig(root: root).held.isEmpty)
        let lead = book.vault(folder: folder, as: { .session("lead-session") })
        try lead.bind(try lead.issue(role: .worker, root: root, task: "sandbox-task"), root: root, session: "worker-session")
        return (home, root, app, lead, skill, manifest)
    }

    /// The S6 review: an app write the host didn't take when it was made (`sealAppWrites` kept it in the pending list)
    /// is asked again at the next look before the vault looks, as the app's `ConfigHolds.look` does
    /// (`retrySealingAppWrites`). So hooks that `hooks install` wrote while the host didn't answer are not held as a
    /// change made outside a session.
    @Test func aLookSealsTheAppsOwnWritesTheHostDidntTake() throws {
        let team = try team()
        let settings = team.home + "/.claude/settings.json"
        // The same vault folder, its host not answering when the write is made.
        let away = LeadVault(folder: team.app.folder) { _ in throw LeadVault.Refused("The session host didn't answer.") }
        try away.appWrite([settings], home: team.home) {
            try HookInstaller.install(agent: .claude, at: URL(fileURLWithPath: settings), hookBinary: team.home + "/.vibeswitcher/bin/vibeswitcher-hook")
        }
        away.sealAppWrites()

        let shown = try ConfigHoldStore.held(root: team.root, vault: team.app, home: team.home).get()
        #expect(shown.items.isEmpty, "\(shown.items.map(\.name))")
        #expect(try team.asLead.checkConfig(root: team.root).held.isEmpty)
    }

    /// The reported change on the card: named by skill with its time, and its difference (`config held --diff NAME`).
    @Test func theHeldListNamesTheChangeAndCanShowItsDifference() throws {
        let team = try team()
        try "name: browser\nnew\nend\n".write(toFile: team.skill, atomically: true, encoding: .utf8)
        try #"{"round":2}"#.write(toFile: team.manifest, atomically: true, encoding: .utf8)
        #expect(try team.asLead.checkConfig(root: team.root).held == ["~/.claude/skills"])

        let shown = try ConfigHoldStore.held(root: team.root, vault: team.app, home: team.home, look: false).get()
        let item = try #require(shown.items.first { $0.name == "~/.claude/skills" })
        let file = try #require(item.files.first)
        #expect(ConfigSeal.fileLabel(file, in: "~/.claude/skills") == "skill built-in-browser, SKILL.md")
        #expect(file.at != nil)
        #expect(item.hash.count == 12)
        let difference = try #require(ConfigHoldStore.difference(shown, name: "~/.claude/skills", home: team.home))
        #expect(difference.contains("- old"), "\(difference)")
        #expect(difference.contains("+ new"), "\(difference)")
        #expect(ConfigHoldStore.difference(shown, name: "~/.nothing", home: team.home) == nil)
    }

    /// The review of the first-visible branch, its fourth finding: the command a card shows for what it can't show
    /// (`config held FOLDER --long`) printed an inventory (names, hashes, file labels, rules) and no line of the change.
    /// Now it prints every held thing's difference whole: a long line past the page's 300 characters in full, a mode
    /// change as a row, the lines as they are when the reader is the user's terminal (masked for anyone else: a page is
    /// never a terminal), files past the card's list and things with no earlier copy named with where to look; paged for
    /// the wire, every part asked by the command line. The page's form still cuts and says so.
    @Test func theTerminalsLongFormPrintsWhatThePageCantShow() throws {
        let team = try team()
        let long = String(repeating: "a", count: 340)
        let token = "ghp_" + String(repeating: "Ab1", count: 12)
        // The sealed text is the team's first ("name: browser\nold\nend\n"): the long line and the masked one are added.
        try "name: browser\n\(long)y\ncolour=blue key \(token)\nend\n".write(toFile: team.skill, atomically: true, encoding: .utf8)
        #expect(chmod(team.skill, 0o755) == 0)
        #expect(try team.asLead.checkConfig(root: team.root).held == ["~/.claude/skills"])
        let shown = try ConfigHoldStore.held(root: team.root, vault: team.app, home: team.home, look: false).get()
        let name = "~/.claude/skills"
        // The page's: cut, masked, and saying so, with the command.
        let page = try #require(ConfigHoldStore.difference(shown, name: name, home: team.home, root: team.root)).joined(separator: "\n")
        #expect(page.contains("…") && !page.contains(long + "y"), "\(page)")
        #expect(!page.contains(token) && page.contains("masked as secret"), "\(page)")
        #expect(page.contains("mode 644 → 755"), "\(page)")
        #expect(page.contains("`vibeswitcher config held \(ShellWord.quote(team.root)) --long` prints it whole"), "\(page)")
        // The terminal's long form: whole lines, the mode row, the lines as they are.
        let all = try #require(ConfigHoldStore.longLines(shown, root: team.root, home: team.home, unmasked: true))
        let terminal = all.joined(separator: "\n")
        #expect(all.first == name + ":", "\(all)")
        #expect(terminal.contains("- old") && terminal.contains("+ " + long + "y"), "\(terminal)")
        #expect(terminal.contains("+ colour=blue key " + token), "\(terminal)")
        #expect(terminal.contains("mode 644 → 755"), "\(terminal)")
        // Anyone else's long form: whole lines, masked.
        let masked = try #require(ConfigHoldStore.longLines(shown, root: team.root, home: team.home, unmasked: false)).joined(separator: "\n")
        #expect(masked.contains("+ " + long + "y") && !masked.contains(token), "\(masked)")
        #expect(ConfigHoldStore.longLines(shown, only: name, root: team.root, home: team.home, unmasked: true) == all, "--diff NAME --long: that one")
        #expect(ConfigHoldStore.longLines(shown, only: "~/.nothing", root: team.root, home: team.home, unmasked: true) == nil)
        // What has no earlier copy, and files past the card's list: named, with where to look.
        var settings = ConfigHoldStore.Item(name: ".claude/settings.json", change: "hooks.PostToolUse added")
        #expect(ConfigHoldStore.notCompared(settings, root: "/srv/site") ==
                "  no earlier copy of .claude/settings.json is kept, so no line-by-line difference can be shown; the change, as recorded: "
                + "hooks.PostToolUse added; look at it yourself: /srv/site/.claude/settings.json")
        settings.change = nil
        var listed = try #require(shown.items.first { $0.name == name })
        listed.moreFiles = 3
        let more = try #require(ConfigHoldStore.difference(.init(items: [listed]), name: name, home: team.home, root: team.root, full: true)).joined(separator: "\n")
        #expect(more.contains("… 3 more changed files of ~/.claude/skills aren't listed on the card, so none of their lines is shown here: "
                              + "look at them yourself in ~/.claude/skills"), "\(more)")
        // The command line prints them after the card, in the card's order.
        let card: NodeWire.Value = .object(["config": .object(["items": .array([.object(["name": .string(name)])])])])
        _ = card
        let printed = CardText.wholeLines(all)
        #expect(printed.contains("  ~/.claude/skills:") && printed.contains("    + " + long + "y"), "\(printed)")
        #expect(CardText.wholeLines([]).isEmpty, "no --long: as before")
        // Only the user's terminal reads it unmasked; a page never is one.
        #expect(!Requests.isTerminal(NodeLive.webPeer))
        #expect(Requests.isTerminal(PeerFacts(pid: 4242, uid: getuid(), cgroup: nil, ancestry: nil, terminal: .none, sessionMarker: nil, underRunner: nil)))
    }

    /// The round-four re-check (item 4): the terminal's long form showed a tab changed to a space, two different control
    /// characters, and a trailing space as the same visible lines, and a permission-only change without its bits. Now each
    /// altered character is a printable escape (`\t`, `\u{7}`, a trailing `\u{20}`, `\\` for a backslash), a removed and
    /// an added line that would still read alike (a composed and a decomposed spelling) are both escaped whole, and the
    /// mode's old and new bits are printed whether or not the text changed.
    @Test func theTerminalsLongFormEscapesWhatReadsAlikeAndPrintsModes() throws {
        let team = try team()
        let name = "~/.claude/skills"
        let accepted = ["name: browser", "a b", "bell\u{07}", "edge", "path /srv/caf\u{E9}", "nb\u{A0}sp", "back\\tslash", "end"]
        try (accepted.joined(separator: "\n") + "\n").write(toFile: team.skill, atomically: true, encoding: .utf8)
        #expect(try team.asLead.checkConfig(root: team.root).held == [name])
        #expect(try team.app.checkConfig(root: team.root).resealed == [name], "accepted")
        var now = accepted
        now[1] = "a\tb"
        now[2] = "bell\u{08}"
        now[3] = "edge "
        now[4] = "path /srv/cafe\u{301}"
        now[5] = "nb sp"
        try (now.joined(separator: "\n") + "\n").write(toFile: team.skill, atomically: true, encoding: .utf8)
        #expect(try team.asLead.checkConfig(root: team.root).held == [name])
        let shown = try ConfigHoldStore.held(root: team.root, vault: team.app, home: team.home, look: false).get()
        for unmasked in [true, false] {
            let all = try #require(ConfigHoldStore.longLines(shown, root: team.root, home: team.home, unmasked: unmasked))
            let terminal = all.joined(separator: "\n")
            for (before, after) in [("a b", "a\\tb"), ("bell\\u{7}", "bell\\u{8}"), ("edge", "edge\\u{20}"),
                                    ("path /srv/caf\\u{E9}", "path /srv/cafe\\u{301}"), ("nb\\u{A0}sp", "nb sp")] {
                #expect(all.contains("  - " + before) && all.contains("  + " + after), "\(before) → \(after): \(terminal)")
            }
            #expect(all.contains("    back\\\\tslash"), "a backslash itself escaped, so `\\t` is only a tab: \(terminal)")
            // No removed line reads as any added one.
            let removed = Set(all.filter { $0.hasPrefix("  - ") }.map { $0.dropFirst(4) }), added = Set(all.filter { $0.hasPrefix("  + ") }.map { $0.dropFirst(4) })
            #expect(removed.count == 5 && added.count == 5, "\(removed) / \(added)")
            #expect(removed.isDisjoint(with: added), "\(removed) / \(added)")
            #expect(all.allSatisfy { ConfigSeal.inert($0, limit: .max) == $0 }, "printable")
        }
        // A permission-only change: its bits, old and new, though the text is the same.
        #expect(try team.app.checkConfig(root: team.root).resealed == [name], "accepted")
        var info = stat()
        #expect(lstat(team.skill, &info) == 0)
        let before = info.st_mode & 0o777
        #expect(chmod(team.skill, 0o700) == 0)
        #expect(try team.asLead.checkConfig(root: team.root).held == [name])
        let modeOnly = try ConfigHoldStore.held(root: team.root, vault: team.app, home: team.home, look: false).get()
        let terminal = try #require(ConfigHoldStore.longLines(modeOnly, root: team.root, home: team.home, unmasked: true)).joined(separator: "\n")
        #expect(terminal.contains("mode \(String(before, radix: 8)) → 700"), "\(terminal)")
    }

    /// The blind check of round 4: the terminal's long form stopped at 300 changed lines (the rest a count) and at the
    /// 3000 compared lines (a sentence). Now it prints every changed line (and, ConfigSealRenderedTests, a change too long
    /// to compare as both texts whole); the page's form keeps its 300 and says how many more.
    @Test func theTerminalsLongFormHasNoLineCap() throws {
        let team = try team()
        let name = "~/.claude/skills"
        try ("name: browser\n" + (1...400).map { "line \($0)\n" }.joined()).write(toFile: team.skill, atomically: true, encoding: .utf8)
        #expect(try team.asLead.checkConfig(root: team.root).held == [name])
        let shown = try ConfigHoldStore.held(root: team.root, vault: team.app, home: team.home, look: false).get()
        let page = try #require(ConfigHoldStore.difference(shown, name: name, home: team.home, root: team.root))
        #expect(page.contains { $0.hasPrefix("  … ") && $0.hasSuffix(" more changed lines") }, "the page's 300, then a count")
        let whole = try #require(ConfigHoldStore.longLines(shown, root: team.root, home: team.home, unmasked: true))
        #expect((1...400).allSatisfy { whole.contains("  + line \($0)") }, "every changed line")
        #expect(!whole.contains { $0.contains("more changed lines") })
    }

    /// The blind check of round 4: one item past the wire's line couldn't be printed at all. The long form is paged:
    /// each part within its budget, a line past `pieceBytes` carried in pieces, and every part together is every line.
    @Test func theLongFormIsPagedSoNothingIsLeftOutForBeingLong() {
        let huge = String(repeating: "x", count: ConfigHoldStore.pieceBytes * 2 + 10)
        let lines = ["a:", "  + one", "  + " + huge] + (1...2000).map { "  + line \($0) " + String(repeating: "y", count: 500) }
        let budget = 1 << 19
        let first = ConfigHoldStore.page(lines, part: 0, budget: budget)
        #expect(first.parts > 1)
        var gathered: [String] = []
        for part in 0..<first.parts {
            let piece = ConfigHoldStore.page(lines, part: part, budget: budget)
            #expect(piece.parts == first.parts)
            #expect(piece.lines.reduce(0) { $0 + $1.utf8.count + 16 } <= budget, "part \(part) within its budget")
            gathered += piece.lines
        }
        #expect(gathered.filter { $0.hasPrefix("  (continued) ") }.count == 2, "the huge line in three pieces")
        let rejoined = gathered.map { $0.hasPrefix("  (continued) ") ? String($0.dropFirst("  (continued) ".count)) : $0 }
        #expect(rejoined.joined() == lines.joined(), "every byte, in order")
        #expect(ConfigHoldStore.page(lines, part: first.parts, budget: budget).lines.isEmpty, "no such part")
        #expect(ConfigHoldStore.page([], part: 0, budget: budget).parts == 1)
    }

    /// The E6 review: `config held` (EN-D5: it changes nothing) lists a held change and leaves it held; its look seals
    /// nothing, also what a look held before and hasn't moved since.
    @Test func lookingAtTheHeldListSealsNothing() throws {
        let team = try team()
        try "name: browser\nnew\nend\n".write(toFile: team.skill, atomically: true, encoding: .utf8)
        #expect(try team.asLead.checkConfig(root: team.root).held == ["~/.claude/skills"])

        let shown = try ConfigHoldStore.held(root: team.root, vault: team.app, home: team.home).get()
        #expect(shown.items.map(\.name) == ["~/.claude/skills"])
        #expect(ConfigSeal.held(in: try team.app.guardedRecord(root: team.root)) == ["~/.claude/skills"])
        // Looked at again: still held, and the card drawn then still seals it.
        let again = try ConfigHoldStore.held(root: team.root, vault: team.app, home: team.home).get()
        #expect(again.items.map(\.name) == ["~/.claude/skills"])
        #expect(again.hashes == shown.hashes)
        guard case .sealed(let names, _, _) = try ConfigHoldStore.accept(again, root: team.root, vault: team.app).get() else {
            Issue.record("the card drawn didn't seal")
            return
        }
        #expect(names == ["~/.claude/skills"])
    }

    /// The E6 review (the app's refresh calling `ConfigHolds.look`): what the vault holds for a project with a lead running
    /// becomes a card at the engine's look, which `status` counts, once; the look reads the record only, so the change
    /// stays held for the user's accept.
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(5))) func whatTheVaultHoldsBecomesACardAtTheEnginesLook() async throws {
        let book = LeadVault.Book()
        let world = try await CardWorld.make(scratch) { host in
            book.configHome = host.home.path
            return book.vault(folder: self.scratch.url("vault"), as: { .app })
        }
        defer { world.stop() }
        let home = world.host.home.path
        let skill = home + "/.claude/skills/mine/SKILL.md"
        try FileManager.default.createDirectory(atPath: (skill as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try "name: mine\nold\n".write(toFile: skill, atomically: true, encoding: .utf8)
        let app = book.vault(folder: scratch.url("vault"), as: { .app })
        try app.bind(try app.startLead(root: world.repo, branch: "main"), root: world.repo, session: "lead-session")
        #expect(try app.checkConfig(root: world.repo).held.isEmpty)
        let lead = book.vault(folder: scratch.url("vault"), as: { .session("lead-session") })
        try lead.bind(try lead.issue(role: .worker, root: world.repo, task: "t"), root: world.repo, session: "worker-session")
        try "name: mine\nnew\n".write(toFile: skill, atomically: true, encoding: .utf8)
        #expect(try lead.checkConfig(root: world.repo).held == ["~/.claude/skills"])

        _ = try await world.sleepingLead()
        let configCards = { world.queue.sync { world.engine.cards.list(project: world.project).filter { $0.kind == .configHeld } } }
        #expect(await eventually(timeout: 60) {
            world.queue.async { world.engine.look() }
            return configCards().first?.config?.items.map(\.name) == ["~/.claude/skills"]
        }, "\(configCards())")
        let card = try #require(configCards().first)
        world.queue.async { world.engine.look() }
        await world.drained()
        #expect(configCards().map(\.id) == [card.id])
        #expect(ConfigSeal.held(in: try app.guardedRecord(root: world.repo)) == ["~/.claude/skills"])
        let status = try #require(await world.ask("status"))
        #expect(status.result?["cards"]?["config"]?.int == 1, "\(status)")
    }

    /// The node's frictions (2026-11-20): `config held` asked again with nothing changed answers the same open card (its
    /// id, so its code), so a held and an accept from two separate calls meet; once something held changes, a new card,
    /// the earlier one closed as superseded; and an accept of the kept card seals.
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(5))) func configHeldWithNothingChangedAnswersTheSameCard() async throws {
        let book = LeadVault.Book()
        let world = try await CardWorld.make(scratch) { host in
            book.configHome = host.home.path
            return book.vault(folder: self.scratch.url("vault"), as: { .app })
        }
        defer { world.stop() }
        let skill = world.host.home.path + "/.claude/skills/mine/SKILL.md"
        try FileManager.default.createDirectory(atPath: (skill as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try "name: mine\nold\n".write(toFile: skill, atomically: true, encoding: .utf8)
        let app = book.vault(folder: scratch.url("vault"), as: { .app })
        try app.bind(try app.startLead(root: world.repo, branch: "main"), root: world.repo, session: "lead-session")
        #expect(try app.checkConfig(root: world.repo).held.isEmpty)
        let lead = book.vault(folder: scratch.url("vault"), as: { .session("lead-session") })
        try "name: mine\nnew\n".write(toFile: skill, atomically: true, encoding: .utf8)
        #expect(try lead.checkConfig(root: world.repo).held == ["~/.claude/skills"])

        let held = { () async throws -> String in
            let reply = try #require(await world.ask("config.held", ["folder": .string(world.repo)]))
            return try #require(reply.result?["card"]?["id"]?.string, "\(reply)")
        }
        let first = try await held()
        #expect(try await held() == first)
        #expect(try await held() == first)
        let configCards = { world.queue.sync { world.engine.cards.list(project: world.project, all: true).filter { $0.kind == .configHeld } } }
        #expect(configCards().map(\.id) == [first])

        try "name: mine\nnewer\n".write(toFile: skill, atomically: true, encoding: .utf8)
        #expect(try lead.checkConfig(root: world.repo).held == ["~/.claude/skills"])
        let second = try await held()
        #expect(second != first)
        #expect(world.card(first)?.closed == "superseded by a newer card")
        #expect(try await held() == second)
        let accepted = try #require(await world.ask("config.accept", ["card": .string(second), "code": .string(NodeIds.code(card: second))]))
        #expect(accepted.ok && accepted.result?["sealed"]?.array?.compactMap(\.string) == ["~/.claude/skills"], "\(accepted)")
        #expect(world.card(second)?.closed == "accepted")
    }

    /// The security follow-ups' item 20: `config held`'s look shows the vault nothing, so it never ends a root's held
    /// first look (a voice asks it, no typed code), even with nothing held; `config accept` of the card that showed
    /// nothing does (`acceptMark`), and the floor the card proposed is recorded. Nothing held while the first look
    /// holds: everything recorded before the vault held it.
    @Test func onlyAnAcceptEndsAFirstLookThatHoldsNothing() throws {
        let home = scratch.url("home").resolvingSymlinksInPath().path
        let root = ((home as NSString).appendingPathComponent("repo") as NSString).standardizingPath
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        let floor = LeadReviewFloor(sensitivePaths: ["src/vault/"], auditFinders: 2)
        let book = LeadVault.Book()
        book.configHome = home
        let app = book.vault(folder: scratch.url("vault"), as: { .app })
        try app.bind(try app.startLead(root: root, branch: "main"), root: root, session: "lead-session")
        #expect(try app.checkConfig(root: root).held.isEmpty)
        book.holdsFirstLook = true

        var card = try ConfigHoldStore.held(root: root, vault: app, home: home).get()
        #expect(card.items.isEmpty && card.hashes.isEmpty)
        #expect(try app.setReviewFloor(floor, root: root, onlyIfUnset: true) == nil)
        card.floor = floor
        card.rails = [:]
        #expect(try ConfigHoldStore.accept(card, root: root, vault: app).get() == .sealed(names: [], floor: floor))
        #expect(try app.reviewFloor(root: root) == floor)
    }

    /// An accept seals what the card showed: a file that changed after the card was drawn, even one a look has held
    /// since, isn't sealed, and it says so; a card drawn again seals it.
    @Test func acceptOnAListDrawnBeforeAChangeSealsNothing() throws {
        let team = try team()
        try "name: browser\nnew\nend\n".write(toFile: team.skill, atomically: true, encoding: .utf8)
        #expect(try team.asLead.checkConfig(root: team.root).held == ["~/.claude/skills"])
        let card = try ConfigHoldStore.held(root: team.root, vault: team.app, home: team.home, look: false).get()

        try "name: browser\nnewer\nend\n".write(toFile: team.skill, atomically: true, encoding: .utf8)
        _ = try team.asLead.checkConfig(root: team.root)
        let stale = try ConfigHoldStore.accept(card, root: team.root, vault: team.app).get()
        #expect(stale == .changedSince(held: ["~/.claude/skills"]))
        #expect(ConfigSeal.held(in: try team.app.guardedRecord(root: team.root)) == ["~/.claude/skills"])

        let drawn = try ConfigHoldStore.held(root: team.root, vault: team.app, home: team.home, look: false).get()
        guard case .sealed(let names, _, _) = try ConfigHoldStore.accept(drawn, root: team.root, vault: team.app).get() else {
            Issue.record("the card drawn again didn't seal")
            return
        }
        #expect(names == ["~/.claude/skills"])
        #expect(ConfigSeal.held(in: try team.app.guardedRecord(root: team.root)).isEmpty)
    }

    /// A card of one held thing alone (`Shown.only`, `config held --only`: `vibeswitcher update`'s builds folder, the
    /// seamless-install report's D1): it lists and seals that thing alone, records no rule or floor, and its accept
    /// leaves every other held thing held as it was; one that changed again since its card isn't sealed.
    @Test func aCardOfOneHeldThingSealsItAloneAndLeavesTheRestHeld() throws {
        let team = try team()
        try "name: browser\nnew\nend\n".write(toFile: team.skill, atomically: true, encoding: .utf8)
        try #"{"env":{"A":"1"}}"#.write(toFile: team.home + "/.claude/settings.json", atomically: true, encoding: .utf8)
        let held = try team.asLead.checkConfig(root: team.root).held
        try #require(held.contains("~/.claude/skills") && held.count >= 2, "\(held)")
        let floor = try team.app.reviewFloor(root: team.root)
        let rails = try team.app.guardedSettings(root: team.root)

        let whole = try ConfigHoldStore.held(root: team.root, vault: team.app, home: team.home, look: false).get()
        #expect(ConfigHoldStore.onlyOne(whole, name: "~/.nothing") == nil)
        let stale = try #require(ConfigHoldStore.onlyOne(whole, name: "~/.claude/skills"))
        #expect(stale.items.map(\.name) == ["~/.claude/skills"], "\(stale.items.map(\.name))")
        #expect(!stale.hashes.isEmpty && stale.hashes.keys.allSatisfy { ConfigSeal.name(ofKey: $0) == "~/.claude/skills" }, "\(stale.hashes)")
        #expect(stale.rails.isEmpty && stale.floor == nil && stale.guarded.isEmpty && stale.only == "~/.claude/skills" && stale.pageMayAccept == false)

        // Changed again after its card: nothing sealed, everything still held.
        try "name: browser\nnewer\nend\n".write(toFile: team.skill, atomically: true, encoding: .utf8)
        _ = try team.asLead.checkConfig(root: team.root)
        guard case .changedSince = try ConfigHoldStore.accept(stale, root: team.root, vault: team.app).get() else {
            Issue.record("a card of one thing drawn before its change sealed it")
            return
        }
        #expect(ConfigSeal.held(in: try team.app.guardedRecord(root: team.root)).contains("~/.claude/skills"))

        // Drawn again: it alone is sealed; the rest stays held; no rule or floor recorded.
        let drawn = try #require(ConfigHoldStore.onlyOne(try ConfigHoldStore.held(root: team.root, vault: team.app, home: team.home, look: false).get(),
                                                         name: "~/.claude/skills"))
        // The card a terminal reads names it as that thing alone (the accept's words come from it).
        var card = CardStore.Card(root: team.root, kind: .configHeld)
        card.config = drawn
        #expect(card.value["config"]?["only"]?.string == "~/.claude/skills", "\(card.value)")
        #expect(CardText.lines(card.value, detail: .plain).contains { $0.contains("this card is that change alone") }, "\(CardText.lines(card.value, detail: .plain))")
        #expect(try ConfigHoldStore.accept(drawn, root: team.root, vault: team.app).get() == .sealed(names: ["~/.claude/skills"], floor: nil))
        let after = ConfigSeal.held(in: try team.app.guardedRecord(root: team.root))
        #expect(after == held.filter { $0 != "~/.claude/skills" }, "\(after), held before: \(held)")
        #expect(try team.app.reviewFloor(root: team.root) == floor)
        #expect(try team.app.guardedSettings(root: team.root) == rails)
    }

    // MARK: A card of one held thing alone, beside the whole one

    /// Accepting the home's whole card settles the builds folder's own card too (what a refused `update` drew): it closes,
    /// with nothing accepted by it, and the next step no longer names the folder.
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(5))) func acceptingTheWholeCardClosesTheBuildsFoldersOwn() async throws {
        let world = try await CardWorld.make(scratch)
        defer { world.stop() }
        let home = world.host.home.path
        try await world.holdBuildsAndSettings()
        let whole = try await world.configHeld(home)
        let alone = try await world.configHeld(home, only: SwitchSeal.buildsName)
        #expect(whole.config?.items.map(\.name).contains(SwitchSeal.buildsName) == true && alone.config?.only == SwitchSeal.buildsName, "\(whole) \(alone)")
        #expect(try await world.nextStep().command == "vibeswitcher config accept \(alone.id)")

        try await world.configAccept(whole)
        #expect(try await world.heldNow(home).isEmpty)
        #expect(world.card(whole.id)?.closed == "accepted")
        #expect(world.card(alone.id)?.closed == "nothing held any more")
        let next = try await world.nextStep()
        #expect(next.kind != .held, "\(next)")
    }

    /// Accepting the builds folder's own card leaves the whole one open while other config is held, and that held.
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(5))) func acceptingTheBuildsFoldersOwnCardLeavesTheWholeOneOpen() async throws {
        let world = try await CardWorld.make(scratch)
        defer { world.stop() }
        let home = world.host.home.path
        try await world.holdBuildsAndSettings()
        // Accepted once, so the folder owes nothing but what is held.
        try await world.configAccept(try await world.configHeld(home))
        try await world.holdBuildsAndSettings()
        let whole = try await world.configHeld(home)
        let alone = try await world.configHeld(home, only: SwitchSeal.buildsName)
        let settings = try await world.configHeld(home, only: "~/.claude/settings.json")

        try await world.configAccept(alone)
        #expect(world.card(alone.id)?.closed == "accepted")
        let held = try await world.heldNow(home)
        #expect(held.contains("~/.claude/settings.json") && !held.contains(SwitchSeal.buildsName), "\(held)")
        #expect(world.card(whole.id)?.isOpen == true && world.card(settings.id)?.isOpen == true)
        #expect(world.card(whole.id)?.config == whole.config, "what the whole card shows changed")
    }

    /// With the builds folder the only thing held, accepting its own card (the next step a refused `update` names) leaves
    /// nothing for the whole one, which closes too: the next step no longer names the folder.
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(5))) func acceptingTheOnlyHeldThingsOwnCardClosesTheWholeOne() async throws {
        let world = try await CardWorld.make(scratch)
        defer { world.stop() }
        let home = world.host.home.path
        try await world.holdBuildsAndSettings()
        try await world.configAccept(try await world.configHeld(home))
        try world.plantInBuilds("again")
        let whole = try await world.configHeld(home)
        let alone = try await world.configHeld(home, only: SwitchSeal.buildsName)
        #expect(whole.isOpen && whole.config?.items.map(\.name) == [SwitchSeal.buildsName], "\(whole)")
        #expect(try await world.nextStep().command == "vibeswitcher config accept \(alone.id)")

        try await world.configAccept(alone)
        #expect(world.card(alone.id)?.closed == "accepted")
        #expect(world.card(whole.id)?.closed == "nothing held any more")
        let next = try await world.nextStep()
        #expect(next.kind != .held, "\(next)")
    }

    /// The whole card stays open with nothing held when its folder owes more than that: its rules never recorded, or a
    /// last accept the vault can't vouch for now.
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(5))) func aWholeCardThatOwesMoreStaysOpen() async throws {
        let unvouched = Locked(false)
        let world = try await CardWorld.make(scratch) { host in
            LeadVault(folder: self.scratch.url("vault")) { request in
                if case .verify = request, unvouched.value { throw LeadVault.Refused("not now") }
                return host.book.answer(request, from: .app)
            }
        }
        defer { world.stop() }
        let home = world.host.home.path
        try await world.holdBuildsAndSettings()
        try await world.sealAll(home)
        try world.plantInBuilds("again")
        var whole = try await world.configHeld(home)
        #expect(whole.config?.items.map(\.name) == [SwitchSeal.buildsName] && whole.config?.recordsRules == true, "\(whole)")
        try await world.configAccept(try await world.configHeld(home, only: SwitchSeal.buildsName))
        #expect(try await world.heldNow(home).isEmpty)
        #expect(world.card(whole.id)?.isOpen == true, "closed with its rules never recorded")

        // Its rules recorded by its accept; then the vault can't vouch for that accept.
        try await world.configAccept(whole)
        try world.plantInBuilds("once more")
        whole = try await world.configHeld(home)
        let alone = try await world.configHeld(home, only: SwitchSeal.buildsName)
        unvouched.value = true
        try await world.configAccept(alone)
        #expect(try await world.heldNow(home).isEmpty)
        #expect(world.card(whole.id)?.isOpen == true, "closed with a last accept nothing vouches for")
    }

    /// A project accepted before the home's card waits on that card (`secondAccepts`): its accept is what tells the
    /// project's lead to go ahead, so the home's card stays open for it though its one thing was accepted alone.
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(5))) func aWholeCardAnotherProjectWaitsOnStaysOpen() async throws {
        let world = try await CardWorld.make(scratch)
        defer { world.stop() }
        let home = world.host.home.path
        try await world.holdBuildsAndSettings()
        try await world.configAccept(try await world.configHeld(home))
        try world.plantInBuilds("again")
        let whole = try await world.configHeld(home)
        let waiting = { world.queue.sync { world.engine.secondAccepts[world.repo] } }
        try await world.configAccept(try await world.configHeld(world.repo))
        #expect(waiting()?.waits == [SwitchSeal.buildsName] && waiting()?.told == false, "\(String(describing: waiting()))")

        try await world.configAccept(try await world.configHeld(home, only: SwitchSeal.buildsName))
        #expect(world.card(whole.id)?.isOpen == true, "closed with a project's lead never told")
        try await world.configAccept(whole)
        #expect(waiting()?.told == true, "\(String(describing: waiting()))")
    }

    /// The same for the folder's own lead: a whole card's accept is what tells it to go ahead, so a project's card stays
    /// open while it has a lead, though its one thing was accepted alone.
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(5))) func aWholeCardItsOwnLeadWaitsOnStaysOpen() async throws {
        let world = try await CardWorld.make(scratch)
        defer { world.stop() }
        let settings = world.repo + "/.claude/settings.json", name = ".claude/settings.json (main checkout)"
        try FileManager.default.createDirectory(atPath: world.repo + "/.claude", withIntermediateDirectories: true)
        try #"{"env":{"A":"1"}}"#.write(toFile: settings, atomically: true, encoding: .utf8)
        _ = try await world.sleepingLead()
        try #require(await eventually(timeout: 60) { world.queue.sync { world.engine.leads.leads[world.project] != nil } })
        try await world.sealAll(world.repo)
        try await world.configAccept(try await world.configHeld(world.repo))
        try #"{"env":{"A":"2"}}"#.write(toFile: settings, atomically: true, encoding: .utf8)
        let whole = try await world.configHeld(world.repo)
        #expect(whole.config?.items.map(\.name) == [name], "\(whole)")

        try await world.configAccept(try await world.configHeld(world.repo, only: name))
        #expect(try await world.heldNow(world.repo).isEmpty)
        #expect(world.card(whole.id)?.isOpen == true, "closed with the project's lead never told")
    }

    /// Only a card whose thing its own folder's record no longer holds is closed, whichever folder's card was accepted: a
    /// project's accept that leaves the home's things held closes its own alone, not the home's, nor another project's of
    /// a thing of the same name; one that takes the builds folder closes the home's card of it.
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(5))) func aCardWhoseThingIsStillHeldStaysOpen() async throws {
        let world = try await CardWorld.make(scratch)
        defer { world.stop() }
        let (home, name) = (world.host.home.path, ".claude/settings.json (main checkout)")
        let folder = world.host.folder.appendingPathComponent("other", isDirectory: true)
        try await scratchRepository(folder)
        let other = folder.resolvingSymlinksInPath().path
        let write = { (root: String, value: String) in
            try FileManager.default.createDirectory(atPath: root + "/.claude", withIntermediateDirectories: true)
            try "{\"env\":{\"A\":\"\(value)\"}}".write(toFile: root + "/.claude/settings.json", atomically: true, encoding: .utf8)
        }
        for root in [world.repo, other] {
            try write(root, "1")
            try await world.sealAll(root)
        }
        try await world.holdBuildsAndSettings()
        for root in [world.repo, other] { try write(root, "2") }
        let whole = try await world.configHeld(home)
        let builds = try await world.configHeld(home, only: SwitchSeal.buildsName)
        let others = try await world.configHeld(other, only: name)
        let mine = try await world.configHeld(world.repo, only: name)
        var project = try await world.configHeld(world.repo)
        #expect(project.config?.items.map(\.name) == [name] && project.config?.sharedHome != nil, "\(project)")

        try await world.configAccept(project)
        #expect(world.card(mine.id)?.closed == "nothing held any more")
        #expect(world.card(builds.id)?.isOpen == true && world.card(others.id)?.isOpen == true && world.card(whole.id)?.isOpen == true)
        #expect(try await world.heldNow(other).contains(name))
        #expect(try await world.heldNow(home).contains(SwitchSeal.buildsName))

        // With no whole card of the home's open, the project's own lists the home's things and its accept takes them.
        world.queue.sync { world.engine.cards.change(whole.id) { $0.closed = "put aside" } }
        project = try await world.configHeld(world.repo)
        #expect(project.config?.items.map(\.name).contains(SwitchSeal.buildsName) == true, "\(project)")
        try await world.configAccept(project)
        #expect(world.card(builds.id)?.closed == "nothing held any more")
        #expect(world.card(others.id)?.isOpen == true)
    }

    /// `config held --only` of a thing no longer held closes its open card; the whole card isn't touched.
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(5))) func askedAloneWithNothingHeldItsCardCloses() async throws {
        let world = try await CardWorld.make(scratch)
        defer { world.stop() }
        let (home, vault) = (world.host.home.path, world.host.vault)
        try await world.holdBuildsAndSettings()
        let whole = try await world.configHeld(home)
        let alone = try await world.configHeld(home, only: SwitchSeal.buildsName)
        // Sealed by no card (as a switch seals it).
        let shown = try #require(alone.config)
        _ = try await offPool { try ConfigHoldStore.accept(shown, root: home, vault: vault).get() }
        #expect(world.card(alone.id)?.isOpen == true)

        let reply = try #require(await world.ask("config.held", ["folder": .string(home), "only": .string(SwitchSeal.buildsName)]))
        #expect(reply.result?["card"]?["open"]?.bool == false, "\(reply)")
        #expect(world.card(alone.id)?.closed == "nothing held any more")
        #expect(world.card(whole.id)?.isOpen == true)
    }

    /// Fails closed: when the vault can't say after the accept what is held, or keeps no record of the thing, the whole
    /// card's accept closes no other card.
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(5))) func aRecordThatCantBeReadClosesNoCard() async throws {
        enum Answer: CaseIterable { case refused, noRecord, empty }
        // `after`: what the vault answers of its record once the accept made its last call (the seal of its snapshot).
        let (after, now) = (Locked<Answer?>(nil), Locked<Answer?>(nil))
        let world = try await CardWorld.make(scratch) { host in
            LeadVault(folder: self.scratch.url("vault")) { request in
                if case .guarded = request {
                    switch now.value {
                    case nil: break
                    case .refused: throw LeadVault.Refused("not now")
                    case .noRecord: return .guarded(nil)
                    case .empty: return .guarded([:])
                    }
                }
                if case .seal = request, let unreadable = after.value { now.value = unreadable }
                return host.book.answer(request, from: .app)
            }
        }
        defer { world.stop() }
        let home = world.host.home.path
        for unreadable in Answer.allCases {
            try await world.holdBuildsAndSettings()
            let whole = try await world.configHeld(home)
            let alone = try await world.configHeld(home, only: SwitchSeal.buildsName)
            after.value = unreadable
            try await world.configAccept(whole)
            #expect(now.value == unreadable, "the record could still be read")
            (after.value, now.value) = (nil, nil)
            #expect(world.card(whole.id)?.closed == "accepted")
            #expect(try await world.heldNow(home).isEmpty)
            #expect(world.card(alone.id)?.isOpen == true, "\(unreadable)")
        }
    }

    /// The presets file waits for the user's own accept though the seal holds nothing of it (`withPresetsToAccept`): its
    /// own card stays open when another card is accepted, until an accept takes the file.
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(5))) func thePresetsFilesOwnCardWaitsForItsAccept() async throws {
        let world = try await CardWorld.make(scratch)
        defer { world.stop() }
        let home = world.host.home.path, presets = SessionPresets.sealName
        try "[]".write(to: world.host.root.appendingPathComponent("presets.json"), atomically: true, encoding: .utf8)
        try await world.holdBuildsAndSettings()
        let alone = try await world.configHeld(home, only: presets)
        let builds = try await world.configHeld(home, only: SwitchSeal.buildsName)
        #expect(alone.isOpen, "\(alone)")

        try await world.configAccept(builds)
        let held = try await world.heldNow(home)
        #expect(!held.contains(presets), "\(held)")
        #expect(world.card(alone.id)?.isOpen == true)

        let whole = try await world.configHeld(home)
        #expect(whole.config?.items.contains { $0.name == presets } == true, "\(whole)")
        try await world.configAccept(whole)
        #expect(world.card(alone.id)?.closed == "nothing held any more")
    }

    /// The security follow-ups' item 18: "the same as at your last accept" comes only from a snapshot this host's vault
    /// sealed at the accept. Rewritten (any process of the user's can write the file), or read after a host restart (a
    /// vault that never sealed it), the snapshot never says a held thing or a guard rail is the same.
    @Test func aSnapshotThisHostsVaultDidntSealNeverSaysTheSame() throws {
        let team = try team()
        let workflow = ConfigHoldStore.workflowPath(root: team.root)
        try FileManager.default.createDirectory(atPath: (workflow as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try "---\ntest_command: make check\n---\n".write(toFile: workflow, atomically: true, encoding: .utf8)
        try "name: browser\nnew\nend\n".write(toFile: team.skill, atomically: true, encoding: .utf8)
        _ = try team.asLead.checkConfig(root: team.root)
        let node = scratch.url("node")
        try FileManager.default.createDirectory(at: node, withIntermediateDirectories: true)
        let card = try ConfigHoldStore.held(root: team.root, vault: team.app, home: team.home, look: false).get()
        guard case .sealed = try ConfigHoldStore.accept(card, root: team.root, vault: team.app, snapshotRoot: node).get() else {
            Issue.record("the card didn't seal")
            return
        }
        let snapshot = try #require(AcceptedSnapshot.load(root: node).projects[team.root])
        func rail(_ project: AcceptedSnapshot.Project?, _ vault: LeadVault) throws -> String? {
            try ConfigHoldStore.held(root: team.root, vault: vault, home: team.home, look: false, snapshot: project).get()
                .guarded.first { $0.key == "test_command" }?.sinceAccept
        }
        // As accepted, sealed by this host's vault: the same.
        #expect(try rail(snapshot, team.app)?.hasPrefix("the same as at your last accept") == true)
        // Rewritten (another watched thing put in as accepted): never the same.
        var rewritten = snapshot
        rewritten.hashes[ConfigSeal.keyPrefix + "~/.claude/settings.json"] = "planted"
        let said = try rail(rewritten, team.app)
        #expect(said != nil && said?.hasPrefix("the same") == false, "\(String(describing: said))")
        // After a host restart: a vault that never sealed it.
        let restarted = LeadVault.Book()
        restarted.configHome = team.home
        let fresh = restarted.vault(folder: scratch.url("vault-after-restart"), as: { .app })
        let afterRestart = try rail(snapshot, fresh)
        #expect(afterRestart != nil && afterRestart?.hasPrefix("the same") == false, "\(String(describing: afterRestart))")
    }

    /// The close-out review of item 18: a snapshot this host's vault sealed at an earlier accept doesn't speak for a later
    /// one. A worker that kept it, put it back, and set a guard rail back to what it was then gets no "the same as at
    /// your last accept" for a value the user has since replaced.
    @Test func anEarlierSealedSnapshotDoesntSpeakForALaterAccept() throws {
        let team = try team()
        let workflow = ConfigHoldStore.workflowPath(root: team.root)
        try FileManager.default.createDirectory(atPath: (workflow as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let node = scratch.url("node")
        try FileManager.default.createDirectory(at: node, withIntermediateDirectories: true)
        func accept(_ command: String) throws -> AcceptedSnapshot.Project? {
            try "---\ntest_command: \(command)\n---\n".write(toFile: workflow, atomically: true, encoding: .utf8)
            let card = try ConfigHoldStore.held(root: team.root, vault: team.app, home: team.home, look: false).get()
            guard case .sealed = try ConfigHoldStore.accept(card, root: team.root, vault: team.app, snapshotRoot: node).get() else { return nil }
            return AcceptedSnapshot.load(root: node).projects[team.root]
        }
        let first = try #require(try accept("make check"))
        let second = try #require(try accept("make test"))
        func rail(_ project: AcceptedSnapshot.Project) throws -> String? {
            try ConfigHoldStore.held(root: team.root, vault: team.app, home: team.home, look: false, snapshot: project).get()
                .guarded.first { $0.key == "test_command" }?.sinceAccept
        }
        // The last accept's snapshot, as it is: the same.
        #expect(try rail(second)?.hasPrefix("the same as at your last accept") == true)
        // The first accept's, put back, with the rail set back to its value then: not the same.
        try "---\ntest_command: make check\n---\n".write(toFile: workflow, atomically: true, encoding: .utf8)
        let said = try rail(first)
        #expect(said != nil && said?.hasPrefix("the same") == false, "\(String(describing: said))")
    }

    /// `config held`'s lines (2026-11-19, and the security review's finding on them): short, every held thing and guard
    /// rail on one line with its hash or value; a word only saying a line is as it was is a mark on exactly that line
    /// (`*` the same, vouched; `?` not known to be), each mark's word said once after the lines; a word that says
    /// something else stays on its line; a line with no word says no earlier accept is known for it, never a mark; the
    /// unsealed snapshot's warning stays. `long` puts every word on its line, as before.
    @Test func heldLinesMarkExactlyTheLinesTheirSharedWordCovers() throws {
        let when = "2026-11-19T10:00:00Z"
        let unknown = AcceptedSnapshot.unvouched(when)
        let same = "the same as at your last accept (\(when))"
        let changed = "changed since your last accept (\(when)), from “make check”"
        var card = CardStore.Card(root: "/r", kind: .configHeld)
        card.config = ConfigHoldStore.Shown(
            items: [ConfigHoldStore.Item(name: "~/.claude/settings.json", hash: "abc123", change: "env", sinceAccept: unknown),
                    ConfigHoldStore.Item(name: "~/.zshrc", hash: "def456", outside: true)],
            guarded: [ConfigHoldStore.Rail(key: "merge_policy", value: "ask_all", sinceAccept: same),
                      ConfigHoldStore.Rail(key: "max_workers", value: "3", sinceAccept: unknown),
                      ConfigHoldStore.Rail(key: "test_command", value: "make test", sinceAccept: changed),
                      ConfigHoldStore.Rail(key: "base_branch", value: "main")],
            lastAccept: Date(timeIntervalSince1970: 1_790_000_000))
        let short = CardText.lines(card.value, long: false)
        #expect(short.contains("    ~/.claude/settings.json, hash abc123: env ?"), "\(short)")
        #expect(short.contains("    ~/.zshrc, hash def456 (changed outside a team session); no earlier accept known"), "\(short)")
        #expect(short.contains("    merge_policy: ask_all *"), "\(short)")
        #expect(short.contains("    max_workers: 3 ?"), "\(short)")
        #expect(short.contains("    test_command: make test; " + changed), "\(short)")
        #expect(short.contains("    base_branch: main; no earlier accept known"), "\(short)")
        #expect(short.contains("  * marks a line that is " + same), "\(short)")
        #expect(short.contains("  ? marks a line that " + unknown), "\(short)")
        #expect(short.filter { $0.contains(AcceptedSnapshot.unvouchedPrefix) }.count == 1, "\(short)")
        #expect(short.filter { $0.contains(same) && !$0.contains(AcceptedSnapshot.unvouchedPrefix) }.count == 1, "\(short)")
        #expect(short.contains { $0.hasPrefix("  compared with your last accept") && $0.contains("unsealed snapshot") }, "\(short)")

        let long = CardText.lines(card.value, long: true)
        #expect(long.contains("    merge_policy: ask_all; " + same), "\(long)")
        #expect(long.contains("    ~/.claude/settings.json, hash abc123: env; " + unknown + " " + AcceptedSnapshot.unvouchedWhy), "\(long)")
        #expect(long.filter { $0.contains(AcceptedSnapshot.unvouchedPrefix) }.count == 2, "\(long)")
        #expect(!long.contains { $0.contains("marks a line") }, "\(long)")

        // No line carries a mark: no closing word.
        card.config?.items = []
        card.config?.guarded = [ConfigHoldStore.Rail(key: "test_command", value: "make test", sinceAccept: changed)]
        let plain = CardText.lines(card.value, long: false)
        #expect(!plain.contains { $0.contains("marks a line") }, "\(plain)")
        #expect(plain.contains { $0.hasPrefix("  compared with your last accept") }, "\(plain)")
    }

    /// The app's `theCardDrawsChangedFileTextVerbatim`: what the card shows of a changed file (its name, what changed,
    /// its files) reaches the terminal with control and bidirectional characters stripped (`ConfigSeal.inert`).
    @Test func heldTextIsPrintedInert() throws {
        let evil = "\u{1B}]0;owned\u{07}\u{1B}[2J\u{202E}gpj.exe"
        var card = CardStore.Card(root: "/r", kind: .configHeld)
        card.config = ConfigHoldStore.Shown(items: [ConfigHoldStore.Item(name: "~/.claude/skills\(evil)", hash: "abc\(evil)", change: "a/\(evil) changed")],
                                            baseBranch: "main\(evil)")
        let text = (CardText.lines(card.value, long: false) + CardText.lines(card.value)).joined(separator: "\n")
        #expect(text.contains("~/.claude/skills") && text.contains("changed"), "\(text)")
        let forbidden = text.unicodeScalars.filter { $0.value < 0x20 && $0 != "\n" || $0.value == 0x7F || (0x202A...0x202E).contains($0.value) }
        #expect(forbidden.isEmpty, "\(forbidden.map { String($0.value, radix: 16) })")
    }
}
