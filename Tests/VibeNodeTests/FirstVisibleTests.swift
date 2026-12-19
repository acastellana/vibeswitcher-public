import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// What the page shows of a first project on a fresh node (the first-use findings of 2026-11-29), no new power: each
/// finding kept by a test here or in the web tests (WebApp/tests/firstproject.test.mjs).
struct FirstVisibleTests {
    private let scratch = Scratch()

    /// After a restart the last accept's snapshot on disk is one nothing vouches for: a rule's value it names is said as
    /// only that ("was X at your last accept, per a snapshot nothing vouches for"), never as the old value, and the rule
    /// is neither changed nor the same; from a snapshot this host's vault sealed, as before.
    @Test func afterARestartASnapshotsValueIsSaidAsOnlyThat() {
        let project = AcceptedSnapshot.Project(configAt: 1_764_400_000, guarded: ["max_workers": "4", "test_command": "make test"])
        // Unvouched: unknown, the snapshot's value apart.
        #expect(ConfigHoldStore.changed(rail: "max_workers", value: "6", in: project, vouched: false) == (.unknown, nil))
        #expect(ConfigHoldStore.snapshotSays(rail: "max_workers", value: "6", in: project, vouched: false) == "4")
        #expect(ConfigHoldStore.snapshotSays(rail: "init_command", value: "make setup", in: project, vouched: false) == "", "unset then")
        #expect(ConfigHoldStore.snapshotSays(rail: "test_command", value: "make test", in: project, vouched: false) == nil, "the same: nothing to say")
        let said = AcceptedSnapshot.since(rail: "max_workers", value: "6", in: project, vouched: false) ?? ""
        #expect(said.hasPrefix("was “4” at your last accept") && said.hasSuffix("per a snapshot nothing vouches for"), "\(said)")
        #expect(!said.contains("changed since"), "never the vouched words")
        let unset = AcceptedSnapshot.since(rail: "init_command", value: "make setup", in: project, vouched: false) ?? ""
        #expect(unset.hasPrefix("not set at your last accept") && unset.hasSuffix("per a snapshot nothing vouches for"), "\(unset)")
        #expect(AcceptedSnapshot.since(rail: "test_command", value: "make test", in: project, vouched: false)?.hasPrefix(AcceptedSnapshot.unvouchedPrefix) == true)
        // Vouched: changed from the old value, the same, as before; nothing apart.
        #expect(ConfigHoldStore.changed(rail: "max_workers", value: "6", in: project, vouched: true) == (.changed, "4"))
        #expect(ConfigHoldStore.changed(rail: "test_command", value: "make test", in: project, vouched: true) == (.same, nil))
        #expect(ConfigHoldStore.snapshotSays(rail: "max_workers", value: "6", in: project, vouched: true) == nil)
        #expect(AcceptedSnapshot.since(rail: "max_workers", value: "6", in: project, vouched: true)?.hasPrefix("changed since your last accept") == true)
    }

    /// A held file that can't be read now is marked (absent, or there but not opening) and its card line never says it
    /// is the same as or changed from the last accept: two unreadable reads hash alike.
    @Test func aHeldFileThatCantBeReadIsMarked() throws {
        let home = scratch.url("home").path
        let root = scratch.url("home/projects/x").path
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: home + "/.claude", withIntermediateDirectories: true)
        let settings = home + "/.claude/settings.json"
        let names = ConfigSeal.watched(home: home, root: root, macList: MacSealList.namedByTheNode).filter { $0.path == settings }.map(\.name)
        let name = try #require(names.first, "settings.json is watched")
        #expect(ConfigHoldStore.indeterminate([name], root: root, home: home) == [name: "absent"])
        try Data("{}".utf8).write(to: URL(fileURLWithPath: settings))
        #expect(ConfigHoldStore.indeterminate([name], root: root, home: home).isEmpty)
        chmod(settings, 0)
        defer { chmod(settings, 0o600) }
        #expect(ConfigHoldStore.indeterminate([name], root: root, home: home) == [name: "unreadable"])
    }

    /// The card's wire carries what the page reads: each item's `shown` (and its line counts), `indeterminate`, and a
    /// rule's `snapshotSays`, all in the schema.
    @Test func theCardsWireCarriesWhatThePageShows() {
        var item = ConfigHoldStore.Item(name: "~/.claude/skills", hash: "abc")
        item.shown = .partial
        item.linesShown = 300
        item.linesChanged = 412
        item.indeterminate = "absent"
        var rail = ConfigHoldStore.Rail(key: "max_workers", value: "6")
        rail.changed = .unknown
        rail.snapshotSays = "4"
        var card = CardStore.Card(root: "/home/u/projects/x", kind: .configHeld)
        card.config = ConfigHoldStore.Shown(items: [item], guarded: [rail])
        let value = card.value
        #expect(WireSchema.check(value, as: "card", strict: true) == nil, "\(WireSchema.check(value, as: "card", strict: true) ?? "")")
        guard case .object(let fields) = value, case .object(let config)? = fields["config"], case .array(let items)? = config["items"],
              case .object(let one)? = items.first, case .array(let rails)? = config["guarded"], case .object(let r)? = rails.first else {
            Issue.record("no config on the card"); return
        }
        #expect(one["shown"] == .string("partial") && one["linesShown"] == .int(300) && one["linesChanged"] == .int(412))
        #expect(one["indeterminate"] == .string("absent"))
        #expect(r["snapshotSays"] == .string("4"))
    }
}

/// The terminal's `lead --allow` (the command a page's start shows; a page's own add returns with the passkey), and what
/// a lead's start says it needs first, with that command (F2, F7 of 2026-11-29).
struct FirstVisibleStartTests {
    private let scratch = Scratch()

    /// A git repository made at `path` by the trusted git (`LeadInit.git`), its resolved path.
    private func repo(_ path: String) throws -> String {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        let made = LeadInit.git(["init", "-q", path], in: "/", home: scratch.url("git-home").path, scratch: gitScratch())
        try #require(made.ok, "git init: \(made.error)")
        return path
    }

    private func gitScratch() -> URL {
        let folder = scratch.url("git-scratch")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func add(_ folder: String, _ list: URL, _ home: String, sealed: ((([String]) -> Void))? = nil) -> Result<String, NodeAllowList.Refusal> {
        NodeAllowList.add(folder, list: list, home: home, scratch: gitScratch()) { paths, write in sealed?(paths); try write() }
    }

    /// The terminal's `lead --allow` (the independent review of 2026-11-29 judged this writer): one line, a repository's top as git
    /// says, read back by the host's parser as exactly that folder, sealed as the node's own write; never the home, a
    /// folder outside it, the setup's folders, an empty `.git`, a worktree, a bare repository, or a name with a line
    /// break, a `#` or a space at either end.
    @Test func theNodeAddsOnlyARepositorysTopInsideTheHomeOneLineSealedAsItsOwn() throws {
        let home = scratch.url("home").path
        let list = URL(fileURLWithPath: home + "/.vibeswitcher/v2/projects")
        try FileManager.default.createDirectory(atPath: home + "/.vibeswitcher/v2", withIntermediateDirectories: true)
        let project = try repo(home + "/projects/x")
        #expect(!NodeAllowList.allows(project, list: list), "no list: nothing allowed on the user's node")
        #expect(NodeAllowList.allows(project, list: nil), "no list kept (the Mac, a scratch node): anything")
        var sealed: [[String]] = []
        let added = add(project, list, home) { sealed.append($0) }
        let line = try #require(NodeAllowList.line(project))
        #expect(added == .success(line))
        #expect(sealed == [[list.path]], "written through the vault's appWrite, so the node's own write holds nothing")
        #expect(try String(contentsOf: list, encoding: .utf8) == line + "\n")
        #expect(AllowListText.entries(in: try String(contentsOf: list, encoding: .utf8), resolve: NodeAllowList.realPath) == [line], "the host reads it back")
        #expect(NodeAllowList.allows(project, list: list))
        // Once more: nothing written again; another repository: one more line, the first kept.
        _ = add(project, list, home) { sealed.append($0) }
        #expect(sealed.count == 1)
        let other = try repo(home + "/projects/y")
        _ = add(other, list, home)
        #expect(try String(contentsOf: list, encoding: .utf8) == line + "\n" + NodeAllowList.line(other)! + "\n")
        // Never: the home, a folder outside it, a folder with no .git, the setup's folders, a missing one.
        try FileManager.default.createDirectory(atPath: home + "/plain", withIntermediateDirectories: true)
        let outside = try repo(scratch.url("elsewhere").path)
        let claude = try repo(home + "/.claude/thing")
        // An empty .git folder (git reads no repository there), a worktree's folder, a bare repository, a folder in one.
        try FileManager.default.createDirectory(atPath: home + "/empty/.git", withIntermediateDirectories: true)
        let bare = home + "/bare.git"
        #expect(LeadInit.git(["init", "-q", "--bare", bare], in: "/", home: home, scratch: gitScratch()).ok)
        let inside = project + "/sub"
        try FileManager.default.createDirectory(atPath: inside, withIntermediateDirectories: true)
        // Names the host would read otherwise: a line break (a second path), a space at the end (a neighbour), a `#`.
        let neighbour = try repo(home + "/projects/z")
        let broken = try repo(home + "/projects/z\n" + home + "/projects/y")
        let spaced = try repo(neighbour + " ")
        let hashed = try repo(home + "/projects/a#b")
        for refused in [home, outside, home + "/plain", claude, home + "/.vibeswitcher", home + "/missing", home + "/empty", bare, inside, broken, spaced, hashed] {
            #expect(NodeAllowList.addRefusal(refused, home: home, scratch: gitScratch()) != nil, "\(refused.debugDescription)")
            if case .success = add(refused, list, home) { Issue.record("added \(refused.debugDescription)") }
        }
        #expect(!NodeAllowList.allows(neighbour, list: list), "the neighbour isn't allowed by a spaced name's line")
        _ = try repo(home)
        #expect(NodeAllowList.addRefusal(home, home: home, scratch: gitScratch()) != nil, "the home itself, even as a repository")
        // A list that isn't a regular file: nothing added.
        let linkHome = scratch.url("home2").path
        try FileManager.default.createDirectory(atPath: linkHome + "/.vibeswitcher/v2", withIntermediateDirectories: true)
        let linked = URL(fileURLWithPath: linkHome + "/.vibeswitcher/v2/projects")
        try FileManager.default.createDirectory(at: linked, withIntermediateDirectories: true)
        let theirs = try repo(linkHome + "/p")
        guard case .failure = add(theirs, linked, linkHome) else { Issue.record("added to a list that is a folder"); return }
    }

    /// The independent review of 2026-11-29: the line the node writes reads back in the host's own parser as exactly the folder; the
    /// host's `ProjectAllowList.repositories` is that parser (`AllowListText`), so the two can't disagree.
    @Test func aLineReadsBackAsExactlyTheFolder() {
        let same: (String) -> String? = { $0 }
        #expect(AllowListText.lineRefusal("/home/u/p", resolve: same) == nil)
        for odd in ["/home/u/p\n/home/u/q", "/home/u/p ", " /home/u/p", "/home/u/p\t", "/home/u/a#b", "/home/u/p\u{2028}/x", "/home/u/p\r", "relative"] {
            #expect(AllowListText.lineRefusal(odd, resolve: same) != nil, "\(odd.debugDescription)")
        }
        #expect(AllowListText.entries(in: "# a comment\n\n  /a  \n/b\u{2028}/c\nrelative\n", resolve: same) == ["/a", "/b", "/c"])
    }

    /// F2 and F7: a start says first what it needs, each with the one terminal command that does it (the real folder in
    /// it, `~` for the home: F14): a folder in no repository needs `--init`; one off the list (the user's node on Linux)
    /// needs `--allow`, judged as if its repository were made; both at once; a line the node won't add is refused before
    /// anything is made; a terminal's `--allow` adds it and goes on. Nothing is made by the start itself.
    @Test func aStartSaysWhatItNeedsWithTheTerminalsCommand() throws {
        let home = scratch.url("home").path
        let list = URL(fileURLWithPath: home + "/.vibeswitcher/v2/projects")
        try FileManager.default.createDirectory(atPath: home + "/.vibeswitcher/v2", withIntermediateDirectories: true)
        let folder = home + "/projects/x"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let none: ([String], () throws -> Void) throws -> Void = { _, _ in Issue.record("written") }
        func needs(_ folder: String, allow: Bool = false, list: URL?, write: @escaping ([String], () throws -> Void) throws -> Void = none) -> Requests.LeadNeeds {
            Requests.leadNeeds(folder, initialized: false, allow: allow, list: list, home: home, scratch: gitScratch(), appWrite: write)
        }
        // The Mac or a scratch node (no list): only the repository.
        guard case .needs(let words, let command) = needs(folder, list: nil) else { Issue.record("no needs"); return }
        #expect(command == "vibeswitcher lead ~/projects/x --init", "\(command)")
        #expect(words.contains("isn't a git repository yet") && words.contains("`\(command)`"), "\(words)")
        #expect(!FileManager.default.fileExists(atPath: folder + "/.git"), "nothing made")
        // The user's node: both, in one command.
        guard case .needs(_, let both) = needs(folder, list: list) else { Issue.record("no needs"); return }
        #expect(both == "vibeswitcher lead ~/projects/x --init --allow", "\(both)")
        // A repository off the list: the line; with the terminal's --allow it is added (sealed as the node's write) and goes on.
        _ = try repo(folder)
        guard case .needs(let listWords, let line) = needs(folder, list: list) else { Issue.record("no needs"); return }
        #expect(line == "vibeswitcher lead ~/projects/x --allow" && listWords.contains("project allow-list"), "\(line) \(listWords)")
        var sealed: [[String]] = []
        #expect(needs(folder, allow: true, list: list) { paths, write in sealed.append(paths); try write() } == .go)
        #expect(sealed == [[list.path]])
        #expect(needs(folder, list: list) == .go, "on the list now")
        // A folder the node won't add (the agents' setup): refused before anything is made, whoever asks.
        let setup = home + "/.claude/thing"
        try FileManager.default.createDirectory(atPath: setup, withIntermediateDirectories: true)
        for allow in [false, true] {
            guard case .refused(let why) = needs(setup, allow: allow, list: list) else { Issue.record("not refused"); continue }
            #expect(why.contains("the node won't add it"), "\(why)")
        }
        #expect(!FileManager.default.fileExists(atPath: setup + "/.git"))
        // A name with spaces is quoted in the command.
        let spaced = home + "/my project"
        try FileManager.default.createDirectory(atPath: spaced, withIntermediateDirectories: true)
        guard case .needs(_, let quoted) = needs(spaced, list: nil) else { Issue.record("no needs"); return }
        #expect(quoted == "vibeswitcher lead ~/'my project' --init", "\(quoted)")
    }
}
