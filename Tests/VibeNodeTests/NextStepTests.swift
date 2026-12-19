import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// `NextStep` (the install study's C7 and D4): from the node's state, the one next thing to do as a complete line, every
/// value filled in, and its reason. A table over the states, each with its expected line; no line holds a placeholder;
/// the refusals with a known remedy end with the same line.
struct NextStepTests {
    private let scratch = Scratch()
    static let home = "/home/someone"
    static let builds = "/home/someone/.vibeswitcher/v2/builds"
    static let a = String(repeating: "a", count: 40)
    static let b = String(repeating: "b", count: 40)
    static let c = "0123456789abcdef0123456789abcdef01234567"

    /// A node that runs build A, nothing waiting.
    static func running(_ change: (inout NextStep.Facts) -> Void = { _ in }) -> NextStep.Facts {
        var facts = NextStep.Facts(home: home)
        facts.buildsFolder = builds
        facts.build = a
        facts.checkedAt = "2026-12-03T10:00:00.000Z"
        change(&facts)
        return facts
    }

    /// Each state, its facts and the line it must give.
    static var table: [(state: String, facts: NextStep.Facts, line: String)] {
        [
            ("prerequisites missing", running { $0.missing = [.init(name: "git", fix: "sudo apt-get install -y git"), .init(name: "node", fix: "nvm install --lts")] },
             "next: sudo apt-get install -y git  (the node needs git, which isn't installed (and 1 more: `vibeswitcher doctor` lists them))"),
            ("no build, from a checkout", running { $0.installed = false; $0.running = false; $0.checkout = "/home/someone/src/vibeswitcher"; $0.checkoutCommit = c },
             "next: cd /home/someone/src/vibeswitcher && /usr/bin/env -i HOME=/home/someone PATH=/usr/bin:/bin /bin/bash /home/someone/src/vibeswitcher/scripts/install-node.sh \(c)"
                + "  (no build is installed under \(builds): this installs 0123456789ab, the checkout's commit, after checking that you pushed it to v2 as a tip and no full CI run on it failed)"),
            ("no build on the Mac, from a checkout", running { $0.system = .macos; $0.installed = false; $0.running = false; $0.checkout = "/Users/someone/src/vs"; $0.checkoutCommit = c },
             "next: cd /Users/someone/src/vs && /usr/bin/env -i HOME=/home/someone PATH=/usr/bin:/bin /bin/bash -p /Users/someone/src/vs/scripts/install-node-mac.sh \(c)"
                + "  (no build is installed under \(builds): this installs 0123456789ab, the checkout's commit, after checking that you pushed it to v2 as a tip and no full CI run on it failed)"),
            ("no build, no checkout", running { $0.installed = false; $0.running = false },
             "next: git clone --branch v2 https://github.com/\(UpdateWatch.repository).git /home/someone/vibeswitcher-v2"
                + "  (no build is installed under \(builds), and this command line doesn't run from a checkout to install one from)"),
            ("stopped", running { $0.running = false }, "next: vibeswitcher start  (the node isn't running)"),
            ("stopped on the Mac", running { $0.system = .macos; $0.running = false },
             "next: \(builds)/current/bin/vibeswitcher start  (the node isn't running)"),
            ("the Mac's job loaded at login, never unlocked", running { $0.system = .macos; $0.running = false; $0.macRecordLocked = b },
             "next: \(builds)/\(b)/bin/vibeswitcher start  (launchd started the node's job at login and its host waits for its record to be unlocked (Touch ID, in Terminal))"),
            ("the installer names a hop", running { $0.installerRefusal = hopRefusal; $0.offer = .init(commit: c, aheadBy: 9) },
             "next: vibeswitcher update \(b)  (the installed build's installer doesn't accept what 0123456789ab links: bbbbbbbbbbbb is the step between, then 0123456789ab)"),
            ("the installer names runbook 2c", running { $0.installerRefusal = runbookRefusal },
             "next: https://github.com/\(UpdateWatch.repository)/blob/v2/docs/process/v2-server-runbook.md  (no commit between the installed build and 0123456789ab can carry the library change: the runbook's section 2c is the route)"),
            ("held builds folder", running { $0.held = .init(card: "local:card:held-1", folder: home, builds: true, items: 3); $0.offer = .init(commit: b, aheadBy: 2) },
             "next: vibeswitcher config accept local:card:held-1  (the builds folder (\(builds)) has a change you haven't accepted, so no update or switch runs until you do; "
                + "this card's accept takes 2 other held items too)"),
            ("held config elsewhere", running { $0.held = .init(card: "local:card:held-2", folder: "/home/someone/app", builds: false, items: 1) },
             "next: vibeswitcher config accept local:card:held-2  (held config in /home/someone/app holds the lead's work until you accept it)"),
            ("a blocking question with options", running { $0.question = .init(card: "local:card:q-1", project: "app", root: "/home/someone/app", text: "Ship it now?", options: ["yes", "wait a day"], drafted: false) },
             "next: vibeswitcher answer local:card:q-1 yes  (app's lead waits on your answer to \u{201C}Ship it now?\u{201D} (its options: yes | wait a day; the one you pick goes in its place))"),
            ("a blocking question drafted on the page", running { $0.question = .init(card: "local:card:q-2", project: "app", root: "/home/someone/app", text: "Which port?", options: [], drafted: true) },
             "next: vibeswitcher answer local:card:q-2  (app's lead waits on your answer to \u{201C}Which port?\u{201D} (the answer drafted on its page is shown before the code))"),
            ("a blocking question, no options, no draft", running { $0.question = .init(card: "local:card:q-3", project: "app", root: "/home/someone/app", text: "Which port?", options: [], drafted: false) },
             "next: vibeswitcher questions /home/someone/app  (app's lead waits on your answer to \u{201C}Which port?\u{201D} (this shows it whole; answer it with `vibeswitcher answer local:card:q-3` and your words in quotes, or draft the answer on its page))"),
            ("an offer on the Mac", running { $0.system = .macos; $0.offer = .init(commit: b, aheadBy: 1) },
             "next: https://github.com/\(UpdateWatch.repository)/blob/v2/docs/process/v2-mac-switch-on.md  (bbbbbbbbbbbb is a tip you pushed to v2, 1 commit ahead: on the Mac it's installed by install-node-mac.sh from your checkout, then its own start (part 4))"),
            ("an offer with a team working", running { $0.offer = .init(commit: b, aheadBy: 3); $0.teams = ["ttypts4 (Worker · fix-login)"] },
             "next: vibeswitcher update \(b)  (bbbbbbbbbbbb is a tip you pushed to v2, 3 commits ahead; run it once ttypts4 (Worker · fix-login) has ended: no switch runs while a worker or verifier does)"),
            ("an offer free to install", running { $0.offer = .init(commit: b, aheadBy: 1) },
             "next: vibeswitcher update \(b)  (bbbbbbbbbbbb is a tip you pushed to v2, 1 commit ahead: this installs it, switches to it and accepts both, one code)"),
            ("up to date", running(),
             "next: nothing to do (build aaaaaaaaaaaa runs, and no newer tip you pushed to v2 is installable (checked 2026-12-03T10:00:00.000Z); nothing waits on you)"),
        ]
    }

    /// The installer's refusals of a library-set change (v2-bug-a-node's `scripts/install-node.sh`), as it says them.
    static let hopRefusal = "install-node: \(c)'s build links libssl.so.3, which the installed build \(a)'s installer doesn't accept (exact): "
        + "install \(b) first (`vibeswitcher update \(b)`), whose installer accepts it, then \(c) (docs/process/v2-server-runbook.md, 2d)"
    static let runbookRefusal = "install-node: \(c)'s build links libssl.so.3, which the installed build \(a)'s installer doesn't accept (exact), "
        + "and no commit of v2 between them both links what it accepts and accepts that: see docs/process/v2-server-runbook.md, 2c"

    @Test func eachStateGivesItsLine() {
        for row in Self.table {
            #expect(NextStep.now(row.facts).line == row.line, "\(row.state)")
        }
    }

    /// No line holds a placeholder: COMMIT, CARD, FOLDER, TEXT, WORD or `<…>`, nor an unfilled value.
    @Test func noLineHoldsAPlaceholder() {
        let placeholders = try! Regex("\\b(COMMIT|CARD|FOLDER|TEXT|WORD|PATH_TO|HASH)\\b|<[^>]*>|/path/to|\\$PWD|\\.\\.\\.")
        for row in Self.table {
            let step = NextStep.now(row.facts)
            #expect(step.line.firstMatch(of: placeholders) == nil, "\(row.state): \(step.line)")
            #expect(step.values.values.allSatisfy { !$0.isEmpty } || step.kind == .nothing, "\(row.state): \(step.values)")
        }
        // Every kind is in the table.
        #expect(Set(Self.table.map { NextStep.now($0.facts).kind }) == Set(NextStep.Kind.allCases))
    }

    /// The order: what comes first wins over what comes after.
    @Test func theFirstStateInOrderWins() {
        let all = Self.running {
            $0.held = .init(card: "local:card:held-1", folder: Self.home, builds: true, items: 1)
            $0.question = .init(card: "local:card:q-1", project: "app", root: "/home/someone/app", text: "?", options: [], drafted: true)
            $0.offer = .init(commit: Self.b, aheadBy: 1)
        }
        #expect(NextStep.now(all).kind == .held)
        var stopped = all
        stopped.running = false
        #expect(NextStep.now(stopped).kind == .start)
        stopped.installed = false
        #expect(NextStep.now(stopped).kind == .clone)
        stopped.missing = [.init(name: "claude", fix: ToolInstall.claudeCodeCommand)]
        #expect(NextStep.now(stopped).line.hasPrefix("next: \(ToolInstall.claudeCodeCommand)  ("))
        // An offer the node runs already is no step.
        #expect(NextStep.now(Self.running { $0.offer = .init(commit: Self.a, aheadBy: nil) }).kind == .nothing)
    }

    /// The step travels as a value (`status`'s `next`, the page's banner) and comes back the same.
    @Test func theStepIsTheSameValueEverywhere() throws {
        for row in Self.table {
            let step = NextStep.now(row.facts)
            #expect(NextStep.Step(step.value) == step, "\(row.state)")
            #expect(WireSchema.check(step.value, as: "node.next", strict: true) == nil, "\(row.state)")
        }
        #expect(NextStep.Step(nil) == nil && NextStep.Step(.null) == nil)
    }

    /// What leads and sessions wrote (a team's label, a project's folder name) reaches the terminal inert: no escape
    /// sequence acts.
    @Test func theLineIsInert() {
        let step = NextStep.now(Self.running { $0.offer = .init(commit: Self.b, aheadBy: 1); $0.teams = ["ttypts4 (Worker \u{1B}]52;c;aGk=\u{07})"] })
        #expect(!step.line.unicodeScalars.contains { $0.value == 0x1B || $0.value == 0x07 } && !step.reason.unicodeScalars.contains { $0.value == 0x1B }, "\(step.line)")
    }

    // MARK: Refusals

    /// Three refusals with a known remedy end with the step's line, as each says it: the held builds folder (`update`'s),
    /// the switch's rule while a team waits on a blocking question, and the Mac's job loaded at login whose record was
    /// never unlocked. A refusal no step remedies, or one whose remedy isn't the step, ends as it was.
    @Test func aRefusalWithAKnownRemedyEndsWithTheLine() throws {
        let held = try #require(UpdateInstall.buildsRefusal(heldNames: [SwitchSeal.buildsName], looked: [], now: []))
        let heldStep = NextStep.now(Self.table.first { $0.state == "held builds folder" }!.facts)
        #expect(NextStep.closing(refusal: "update: " + held.text, step: heldStep) == "next: vibeswitcher config accept local:card:held-1  (" + heldStep.reason + ")")

        let blocked = "update can't run now: " + SwitchRequest.blockedText(["ttypts4 (Worker · fix-login)"]) + ". Nothing was asked, installed or switched."
        let question = NextStep.now(Self.table.first { $0.state == "a blocking question with options" }!.facts)
        #expect(NextStep.closing(refusal: blocked, step: question) == question.line)
        #expect(question.line.hasPrefix("next: vibeswitcher answer local:card:q-1 "))

        let locked = "the node is locked, waiting for Touch ID: its host has not opened for requests. Run vibeswitcher start in Terminal to unlock its record"
        let unlock = NextStep.now(Self.table.first { $0.state == "the Mac's job loaded at login, never unlocked" }!.facts)
        #expect(NextStep.closing(refusal: locked, step: unlock) == unlock.line)
        #expect(unlock.line.hasPrefix("next: \(Self.builds)/\(Self.b)/bin/vibeswitcher start"))

        // Not its remedy, or no remedy at all: nothing added.
        #expect(NextStep.closing(refusal: held.text, step: question) == nil)
        #expect(NextStep.closing(refusal: "usage: vibeswitcher doctor [--next]", step: heldStep) == nil)
        #expect(NextStep.remedies(refusal: "card local:card:x has no draft").isEmpty)
    }

    @Test func theInstallersRefusalIsRead() {
        #expect(NextStep.installerRefusal(Self.hopRefusal) == .hop(Self.b, target: Self.c))
        #expect(NextStep.installerRefusal(Self.runbookRefusal) == .runbook(target: Self.c, section: "2c"))
        #expect(NextStep.installerRefusal("install-node: CI: v2 linux's latest run is in_progress") == nil)
    }

    // MARK: Facts

    /// The server's facts from its cards: the held card that holds the builds folder first, the first blocking question
    /// (a lesser one isn't), the update watch's offer and what a switch waits on.
    @Test func theServersFactsComeFromItsCards() {
        var other = CardStore.Card(id: "local:card:held-a", root: "/home/someone/app", kind: .configHeld, at: Date(timeIntervalSince1970: 1))
        other.config = .init(items: [.init(name: "~/app/.claude/settings.json")])
        var builds = CardStore.Card(id: "local:card:held-b", root: Self.home, kind: .configHeld, at: Date(timeIntervalSince1970: 2))
        builds.config = .init(items: [.init(name: SwitchSeal.buildsName), .init(name: "~/.claude/settings.json")])
        var minor = CardStore.Card(id: "local:card:q-minor", root: "/home/someone/app", kind: .question, at: Date(timeIntervalSince1970: 3))
        minor.question = LeadQuestion(text: "Later?", options: [], priority: .whenever)
        var blocking = CardStore.Card(id: "local:card:q-block", root: "/home/someone/app", kind: .question, at: Date(timeIntervalSince1970: 4))
        blocking.question = LeadQuestion(text: "Now?", options: ["yes", "no"], priority: .blocking)
        let update: NodeWire.Value = .object(["commit": .string(Self.b), "aheadBy": .int(2), "checkedAt": .string("2026-12-03T10:00:00.000Z")])
        let facts = NextStep.serverFacts(home: Self.home, system: .linux, buildsFolder: Self.builds, build: Self.a, cards: [minor, other, blocking, builds],
                                         update: update, teams: ["ttypts4 (Worker · fix-login)"])
        #expect(facts.held == .init(card: "local:card:held-b", folder: Self.home, builds: true, items: 2))
        #expect(facts.question == .init(card: "local:card:q-block", project: "app", root: "/home/someone/app", text: "Now?", options: ["yes", "no"], drafted: false))
        #expect(facts.offer == .init(commit: Self.b, aheadBy: 2) && facts.teams.count == 1 && facts.installed && facts.running)
        #expect(NextStep.now(facts).command == "vibeswitcher config accept local:card:held-b")
    }

    /// A card of the builds folder alone (`config held --only`, what a refused `update` shows) is named before a whole
    /// card that lists the folder too, whichever was drawn first; a card alone of something else isn't the builds folder's.
    @Test func theBuildsFoldersOwnCardIsNamedBeforeTheWholeOne() {
        func card(_ id: String, at: TimeInterval, _ names: [String], only: String? = nil) -> CardStore.Card {
            var card = CardStore.Card(id: "local:card:\(id)", root: Self.home, kind: .configHeld, at: Date(timeIntervalSince1970: at))
            card.config = .init(items: names.map { .init(name: $0) })
            card.config?.only = only
            return card
        }
        func held(_ cards: [CardStore.Card]) -> NextStep.Facts.Held? {
            NextStep.serverFacts(home: Self.home, system: .linux, buildsFolder: Self.builds, build: Self.a, cards: cards, update: nil, teams: []).held
        }
        let builds = SwitchSeal.buildsName, settings = "~/.claude/settings.json"
        let other = card("other", at: 1, [settings], only: settings)
        let whole = card("whole", at: 2, [settings, builds])
        var alone = card("alone", at: 3, [builds], only: builds)
        #expect(held([other, whole, alone]) == .init(card: alone.id, folder: Self.home, builds: true, items: 1))
        alone.closed = "accepted"
        #expect(held([other, whole, alone]) == .init(card: whole.id, folder: Self.home, builds: true, items: 2))
    }

    /// The command line's facts with no node: the checkout it runs from, by its files, and its HEAD's commit (detached,
    /// a branch's loose ref, a packed one, and a worktree's `.git` file).
    @Test func theCheckoutAndItsCommitAreReadFromFiles() throws {
        // One scratch folder holds both checkouts, so all of it goes with the test.
        let base = scratch.url("checkouts")
        let checkout = base.appendingPathComponent("vibeswitcher")
        let git = checkout.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: git.appendingPathComponent("refs/heads"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: checkout.appendingPathComponent("scripts"), withIntermediateDirectories: true)
        try Data().write(to: checkout.appendingPathComponent("scripts/install-node.sh"))
        let read: (String) -> String? = { try? String(contentsOfFile: $0, encoding: .utf8) }
        let exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
        let program = checkout.appendingPathComponent(".build/release/vibeswitcher").path
        #expect(NextStep.checkoutHolding(program, exists: exists) == checkout.path)
        #expect(NextStep.checkoutHolding("/usr/bin/vibeswitcher", exists: exists) == nil)

        try (Self.c + "\n").write(to: git.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        #expect(NextStep.head(of: checkout.path, read: read) == Self.c)
        try "ref: refs/heads/v2\n".write(to: git.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        try "# pack-refs\n\(Self.b) refs/heads/v2\n".write(to: git.appendingPathComponent("packed-refs"), atomically: true, encoding: .utf8)
        #expect(NextStep.head(of: checkout.path, read: read) == Self.b)
        try (Self.a + "\n").write(to: git.appendingPathComponent("refs/heads/v2"), atomically: true, encoding: .utf8)
        #expect(NextStep.head(of: checkout.path, read: read) == Self.a)

        // A worktree: `.git` a file naming its folder, the branch in the common folder.
        let tree = base.appendingPathComponent("tree")
        let own = git.appendingPathComponent("worktrees/tree")
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: true)
        try "gitdir: \(own.path)\n".write(to: tree.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        try "ref: refs/heads/v2\n".write(to: own.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        try "../..\n".write(to: own.appendingPathComponent("commondir"), atomically: true, encoding: .utf8)
        #expect(NextStep.head(of: tree.path, read: read) == Self.a)
    }

    /// With no node: `NodeDoctor`'s probes give the missing prerequisites (in its order) and whether a build is installed;
    /// the doctor's own "a build installed" row names no COMMIT any more, and git's line is the Mac's on the Mac.
    @Test func theLocalFactsAreTheDoctorsChecks() {
        let probes = NodeDoctor.Probes(home: Self.home, claude: { (nil, "no claude") }, git: { nil }, executable: { _ in false }, exists: { _ in false },
                                       read: { _ in nil }, systemd: { .systemd }, nodeRunning: { false }, hooksInstalled: { false })
        let facts = NextStep.localFacts(probes, system: .linux, executable: nil, running: false)
        #expect(facts.missing.map(\.name) == ["claude", "git", "swift", "node"] && !facts.installed && !facts.running)
        #expect(NextStep.now(facts).command == ToolInstall.claudeCodeCommand)
        // The Mac's start takes neither swiftly's swift nor nvm's node: only claude and git are its prerequisites.
        #expect(NextStep.localFacts(probes, system: .macos, executable: nil, running: false).missing.map(\.name) == ["claude", "git"])
        let mac = NodeDoctor.checks(probes, system: .macos)
        #expect(mac.first { $0.name == "git" }?.fix == "xcode-select --install")
        #expect(mac.allSatisfy { !($0.fix ?? "").contains("COMMIT") })
    }

    // MARK: One source, through the command line

    /// No node: `doctor --next` says the step from what the command line reads itself, and `status`'s refusal (no server
    /// answers) shows that same step, then the same receipt and copyable command.
    @Test func withNoNodeDoctorNextAndStatussRefusalSayTheSameLine() async throws {
        let folder = try scratch.shortFolder("vsnx")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("vibeswitcher/v2"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("home"), withIntermediateDirectories: true)
        let environment = scratchEnvironment(folder)
        let next = try await run(commandLine, ["doctor", "--next"], environment: environment)
        let line = try #require(next.output.split(separator: "\n").last.map(String.init), "\(next.output)\(next.errors)")
        #expect(next.status == 1 && line.hasPrefix("next: ") && !line.contains("COMMIT") && !line.contains("CARD"), "\(next.output)\(next.errors)")
        let status = try await run(commandLine, ["status"], environment: environment)
        let lines = status.errors.split(separator: "\n").map(String.init)
        // The advice is printed once, as the receipt's command (no "next:" line above it): the same command `doctor --next` names.
        let command = try #require(line.dropFirst("next: ".count).components(separatedBy: "  (").first, "\(line)")
        #expect(status.status == 69 && lines.last == command && !lines.contains { $0.hasPrefix("next: ") }, "\(status.errors)\n\(line)")
        let receipt = next.errors.split(separator: "\n").suffix(2).map(String.init)
        #expect(receipt.count == 2 && receipt.first?.hasPrefix("Needs you: ") == true)
        #expect(Array(lines.suffix(2)) == receipt)
        // The reason the `next:` line gives is in the receipt's line (the line before it said it as "next: COMMAND  (REASON)"),
        // in both runs: round 2 dropped this comparison with the "next:" line.
        let reason = try #require(line.range(of: "  (").map { String(line[$0.upperBound...].dropLast()) }, "\(line)")
        #expect(!reason.isEmpty && receipt.first?.contains(reason) == true, "\(receipt)\n\(reason)")
        #expect(lines.dropLast().last?.contains(reason) == true, "\(status.errors)\n\(reason)")
    }

    /// A running node: `status`'s first line, `doctor --next` and the `next` of `status --json` (the page's banner's
    /// value) are the same step.
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(5))) func aRunningNodeSaysOneStepEverywhere() async throws {
        let node = try await ScratchNode(scratch)
        defer { node.stop() }
        let short = try await node.run(["status"])
        let first = try #require(short.output.split(separator: "\n").first.map(String.init), "\(short.output)")
        #expect(first.hasPrefix("next: "), "\(short.output)")
        let doctor = try await node.run(["doctor", "--next"])
        let said = try #require(doctor.output.split(separator: "\n").last.map(String.init), "\(doctor.output)\(doctor.errors)")
        let json = try await node.run(["status", "--json"])
        let value = try #require(NodeWire.decode(NodeWire.Value.self, Data(json.output.utf8)), "\(json.output)")
        // `doctor --next` and the page's value are the server's step, word for word.
        #expect(NextStep.Step(value["next"])?.line == said, "\(json.output)")
        // `status` prints it too. When the server says "nothing waits on you" and the same output lists what waits (its
        // count leaves out approvals, non-blocking questions, pushes and notices; this node has its hooks to look at), round 5
        // prints this command line's own `next:` line, the receipt's command and reason, not the server's line edited
        // (round 4 string-replaced the phrase, which left an older or reworded server's line printed above a "Needs you").
        let listed = short.output.contains("waiting on you: ") || short.output.contains("the hooks are out of date") || short.output.contains("needs a look: ")
        if listed {
            let command = try #require(short.errors.split(separator: "\n").last.map(String.init), "\(short.errors)")
            #expect(first.hasPrefix("next: \(command)  ("), "\(short.output)\n\(short.errors)")
            #expect(!first.contains("nothing waits on you") && !first.contains("nothing to do"), "\(short.output)")
        } else {
            #expect(first == said, "\(short.output)\n\(said)")
        }
    }
}
