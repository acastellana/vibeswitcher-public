import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// The first-use findings of 2026-11-29 (a first project on a fresh node from the page alone), each kept by a test here
/// unless a suite of its own holds it.
struct FirstProjectTests {
    /// F1: New project refused `~/projects/x` ("lead needs folder, an absolute path") though the page's placeholder and
    /// Recent links write `~`. A folder under `~` is the node's home's; `~user`, relative paths and nothing are refused.
    @Test func f1AFolderUnderTildeIsTheNodesHome() {
        let home = "/home/someone"
        #expect(RequestArguments.folder("~/projects/x", home: home) == "/home/someone/projects/x")
        #expect(RequestArguments.folder("~", home: home) == home)
        #expect(RequestArguments.folder("~/", home: home) == home)
        #expect(RequestArguments.folder("/srv/x", home: home) == "/srv/x")
        #expect(RequestArguments.folder("~other/x", home: home) == nil)
        #expect(RequestArguments.folder("projects/x", home: home) == nil)
        #expect(RequestArguments.folder("", home: home) == nil)
        #expect(RequestArguments.folder(nil, home: home) == nil)
        #expect(RequestArguments.folder("~/x", home: "relative") == nil)
    }
}

extension FirstProjectTests {
    /// F8: a lead whose first turn failed ("Please run /login · API Error: 401") read as quiet and done. Its turn is
    /// `apiError` with the error, on the lead's value; `status`'s notices say it.
    @Test func f8FailedTurnShowsItsError() throws {
        let tail = TranscriptTail(state: .turnOver(apiError: "Please run /login · API Error: 401"), at: 1_800_000_000)
        let turn = LeadStore.Turn(LeadActivity.resolve(hook: nil, transcript: tail), tail: tail)
        #expect(turn.state == "apiError")
        #expect(turn.error == "Please run /login · API Error: 401")
        #expect(turn.since == Date(timeIntervalSince1970: 1_800_000_000))
        var lead = LeadStore.Lead(project: NodeIds.project(root: "/home/u/x"), root: "/home/u/x")
        lead.turn = turn
        #expect(lead.value["turn"]?["state"]?.string == "apiError")
        #expect(lead.value["turn"]?["error"]?.string == "Please run /login · API Error: 401")
        #expect(WireSchema.check(lead.value, as: "lead", strict: true) == nil)
        // No turn read yet: no field (an older page sees what it saw before).
        #expect(LeadStore.Lead(project: "p", root: "/r").value["turn"] == nil)
    }

    /// F10: a working lead read as "quiet / Nothing in motion". Its turn is `working`, with what it does: the hooks'
    /// tool detail, else the pending call's first line; agent words cut and made inert.
    @Test func f10AWorkingLeadSaysWhatItDoes() {
        #expect(LeadStore.Turn(.working("Reading Sources/App.swift"), tail: nil) == LeadStore.Turn(state: "working", doing: "Reading Sources/App.swift"))
        var tail = TranscriptTail(state: .toolCall, at: 5)
        tail.pending = PendingPrompt(text: "Bash: swift test\nmore lines", since: 5)
        let fromTail = LeadStore.Turn(.working(nil), tail: tail)
        #expect(fromTail.state == "working" && fromTail.doing == "Bash: swift test")
        #expect(LeadStore.Turn(.working(String(repeating: "x", count: 500)), tail: nil).doing.map { $0.count <= 161 } == true)
        #expect(LeadStore.Turn(.idle(background: nil), tail: nil).state == "idle")
        #expect(LeadStore.Turn(.needsInput("Allow Bash?"), tail: nil).state == "needsInput")
    }

    /// F8: a lead's turn that just failed reaches `status --health`'s last errors (the server's log line is one).
    @Test func f8AFailedTurnIsAHealthError() {
        let line = LeadEngine.failedTurnLine(root: "/home/u/x", turn: .init(state: "apiError", error: "Please run /login · API Error: 401"))
        #expect(NodeHealth.problem(line), "\(line)")
        #expect(line.contains("Please run /login · API Error: 401"))
    }

    /// F22: a project whose lead a host restart ended stays in the leads collection with when, so the page lists it with
    /// Resume and Start fresh (starts it could already make); the field goes on the wire only while set.
    @Test func f22AProjectARestartEndedCarriesWhen() {
        var lead = LeadStore.Lead(project: NodeIds.project(root: "/home/u/x"), root: "/home/u/x")
        #expect(lead.value["endedByRestart"] == nil)
        lead.endedByRestart = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(lead.value["endedByRestart"] == .date(Date(timeIntervalSince1970: 1_800_000_000)))
        #expect(WireSchema.check(lead.value, as: "lead", strict: true) == nil)
    }

    /// 2026-12-06: after the restart onto build 7 the page offered "Start it again in its conversation", and the start
    /// failed: "the node kept no conversation for the lead … (its hooks never named its transcript)". Each project a host
    /// restart ended carries whether the node kept its lead's conversation (`resumable`), as `reopenRefusal` judges it,
    /// so the page offers the reopen only then; a lead started there clears both.
    @Test func aProjectARestartEndedSaysWhetherItsConversationWasKept() {
        let scratch = Scratch()
        let queue = DispatchQueue(label: "resumable-test")
        let root = scratch.url("node")
        let link = HostLink(dialer: ConnectorDialer(path: scratch.url("no-host.sock").path), root: root, queue: queue)
        let engine = LeadEngine(root: root, nodeRoot: nil, link: link, clock: nil)
        let (kept, none) = ("/home/u/kept", "/home/u/none")
        let values = queue.sync { () -> [String: NodeWire.Value] in
            engine.knownLeads = [kept, none]
            engine.reopen[kept] = EngineState.Reopen(session: UUID().uuidString, conversation: "c0ffee", transcript: "/home/u/.claude/projects/-home-u-kept/c0ffee.jsonl")
            engine.reopen[none] = EngineState.Reopen(session: UUID().uuidString)
            engine.hostRestarted(at: 2_000, before: 1_000)
            return Dictionary(uniqueKeysWithValues: [kept, none].map { ($0, engine.leads.lead(root: $0).value) })
        }
        #expect(values[kept]?["resumable"] == .bool(true))
        #expect(values[none]?["resumable"] == .bool(false), "no transcript kept: only a fresh start is offered")
        #expect(queue.sync { (engine.reopenRefusal(root: kept) == nil, engine.reopenRefusal(root: none) != nil) } == (true, true),
                "the offer is the start's own answer")
        for value in values.values { #expect(WireSchema.check(value, as: "lead", strict: true) == nil) }
        // `status` says so of each, short and long (2026-12-06: "leads: 2 (ethpq, vs-trial-a)" while both had ended).
        var running = LeadStore.Lead(project: NodeIds.project(root: "/home/u/live"), root: "/home/u/live")
        running.session = UUID()
        let listed = [values[kept]!, values[none]!, running.value]
        #expect(CardText.shortLeads(listed) == "leads: 3 (live); ended with the restart, not running: kept, none", "\(CardText.shortLeads(listed))")
        #expect(CardText.shortLeads([values[kept]!]) == "leads: 1 (ended with the restart, not running: kept)")
        let long = CardText.statusLines(leads: listed, cards: nil)
        #expect(long.first == "leads: 3 (2 ended with the restart, not running)", "\(long)")
        #expect(long.filter { $0.contains("ended with the restart at ") && $0.contains(", not running:") }.count == 2, "\(long)")
        #expect(long.contains { $0.contains("/home/u/live") && $0.contains("session local:") }, "\(long)")
        let started = queue.sync { () -> NodeWire.Value in
            engine.teamStarted(root: kept)
            return engine.leads.lead(root: kept).value
        }
        #expect(started["endedByRestart"] == nil && started["resumable"] == nil)
    }
}

extension FirstProjectTests {
    /// F15 and F23: `approve` said "Nothing a plain accept settles is waiting on you" directly under an item that waited
    /// (a first accept, set aside for its own command). With no batch, what waits is the headline.
    @Test func f15WhatWaitsIsTheHeadline() {
        let firstAccept = WireKinds.ApproveList.Own(text: "~/projects/x's rules aren't recorded yet", command: "vibeswitcher config held ~/projects/x")
        let waiting = WireKinds.ApproveList.Result(items: [], decide: [], pushes: [], own: [firstAccept])
        #expect(Requests.approveHeadline(waiting) == "1 thing waits on you, each its own step (none goes in one batch):")
        let more = WireKinds.ApproveList.Result(items: [], decide: [.object(["kind": .string("question")])], pushes: [.string("/r")], own: [firstAccept])
        #expect(Requests.approveHeadline(more).hasPrefix("3 things wait on you"))
        #expect(Requests.approveHeadline(.init(items: [], decide: [], pushes: [], own: [])) == "Nothing is waiting on you.")
    }
}

extension FirstProjectTests {
    /// F5: a blank line at the pairing's prompt cancelled silently. It asks again, says why each time, and stops only
    /// after `PairingPrompt.tries` blank lines (or a closed terminal), saying why.
    @Test func f5ABlankLineAsksAgainAndAStopSaysWhy() {
        #expect(PairingPrompt.decide("  Amber  CEDAR fox ", tries: 1) == .take("amber cedar fox"))
        guard case .again(let said) = PairingPrompt.decide("", tries: 1) else { Issue.record("a blank line stopped it"); return }
        #expect(said.contains("Nothing was typed"))
        guard case .again = PairingPrompt.decide("   ", tries: PairingPrompt.tries - 1) else { Issue.record("stopped early"); return }
        guard case .stop(let stopped) = PairingPrompt.decide("", tries: PairingPrompt.tries) else { Issue.record("never stops"); return }
        #expect(stopped.contains("nothing was typed \(PairingPrompt.tries) times"))
        guard case .stop(let closed) = PairingPrompt.decide(nil, tries: 1) else { Issue.record("a closed terminal asked again"); return }
        #expect(closed.contains("terminal closed"))
    }

    /// The independent review's nit: the two prompts went on when `tcflush` failed, reading what was typed ahead as the
    /// answer. An interrupted flush is tried again; any other failure asks nothing.
    @Test func aFlushThatFailsAsksNothing() {
        var calls = 0
        #expect(PairingPrompt.flushTypedAhead { calls += 1; return calls < 3 ? EINTR : 0 })
        #expect(calls == 3, "interrupted twice, then flushed")
        #expect(!PairingPrompt.flushTypedAhead { EIO })
        #expect(!PairingPrompt.flushTypedAhead { ENOTTY })
        #expect(TypedOutcome.unflushed.refusal.contains("nothing was done"))
    }
}

extension FirstProjectTests {
    /// F14: hints named a literal `FOLDER`, which the user typed as given. Where the node knows the folder, the hint names it.
    @Test func f14AHintNamesTheFolderItIsAbout() throws {
        let scratch = Scratch()
        let claude = scratch.url("claude").path
        // Only found, never run: not written as a script (ShebangWriteLint).
        FileManager.default.createFile(atPath: claude, contents: Data("not run\n".utf8), attributes: [.posixPermissions: 0o755])
        let folder = scratch.url("plain").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let found = LeadEngine.repository(folder, preflight: NodePreflight(claudeLink: claude))
        let why = try #require(found.why)
        #expect(why.contains("vibeswitcher lead \(folder) --init") && !why.contains("FOLDER"), "\(why)")
    }

    /// F16: card ids changed between `config held` and `config accept`. `config held` keeps an open card that makes the
    /// same accept whatever its times and words say (and what the page can show of an item); the engine's look keeps a
    /// `config held` card that also shows the presets file it leaves out.
    @Test func f16AnOpenCardStandsForTheSameAccept() {
        let key = ConfigSeal.keyPrefix + "~/.claude/skills"
        let presets = ConfigSeal.keyPrefix + SessionPresets.sealName
        var drawn = ConfigHoldStore.Shown(items: [.init(name: "~/.claude/skills", changedAt: Date(timeIntervalSince1970: 1), hash: "H")], hashes: [key: "H"])
        var later = drawn
        later.items[0].changedAt = Date(timeIntervalSince1970: 2)
        later.items[0].shown = .partial
        later.summary = "a skill changed"
        #expect(drawn != later)
        #expect(ConfigHoldStore.sameAccept(drawn, later), "times and words aside, the same accept: the same card")
        var other = later
        other.hashes[key] = "H2"
        #expect(!ConfigHoldStore.sameAccept(drawn, other), "another hash is another accept")
        var rails = later
        rails.rails = ["max_workers": "x"]
        #expect(!ConfigHoldStore.sameAccept(drawn, rails), "other rules recorded: another accept")
        var floor = later
        floor.floor = LeadReviewFloor()
        #expect(!ConfigHoldStore.sameAccept(drawn, floor), "another floor: another accept")
        // `config held`'s card with the presets file, against the engine's look without it.
        drawn.hashes[presets] = "P"
        #expect(ConfigHoldStore.sealsTheSame(drawn, later, besides: [presets]))
        #expect(!ConfigHoldStore.sealsTheSame(drawn, later, besides: []))
        #expect(!ConfigHoldStore.sealsTheSame(drawn, other, besides: [presets]))
    }

    /// F3: a start that met the vault's first look said five lines of command text while the page said nothing needed the
    /// user. The engine now draws the first look's cards (`drawFirstLook`: on Linux, `LeadStartTests`), and the start
    /// says what waits in plain words, the project's page first, the terminal's commands last, the real folder in them.
    @Test func f3AFirstLookSaysWhatWaitsAndWhere() {
        let both = LeadEngine.FirstLookOwed(project: "x", root: "/home/u/projects/x", branch: "main", held: 3, headOwed: true)
        #expect(both.description == "x's first look waits on you (3 things its config holds and where main starts): its cards are on the project's page; "
                + "accept them in a terminal (`vibeswitcher config held /home/u/projects/x --long`, then `vibeswitcher base show /home/u/projects/x`), then start the lead again")
        let head = LeadEngine.FirstLookOwed(project: "x", root: "/home/u/projects/x", branch: "main", held: 0, headOwed: true)
        #expect(head.description.contains("(where main starts)") && !head.description.contains("config held"))
        let one = LeadEngine.FirstLookOwed(project: "x", root: "/r", branch: "main", held: 1, headOwed: false)
        #expect(one.description.contains("(1 thing its config holds)") && !one.description.contains("base show"))
    }

    /// 2026-12-06: a page's "Start a fresh one" was told "accept them in a terminal (`vibeswitcher config held … --long`),
    /// then start the lead again" while the Accept for those very things was lower on the same page. A page's start is
    /// told in the page's words (the engine's `pageWords`, which `Requests.lead` applies to a page's start): its own
    /// Accept and start, no terminal for what a page accepts, the terminal only for a first head (no page accepts one);
    /// a terminal's start keeps the commands; any other refusal is passed as it is.
    @Test func aPagesStartMetByTheFirstLookPointsAtThePagesOwnAccept() {
        let held = LeadEngine.FirstLookOwed(project: "ethpq", root: "/Users/u/dev/ethpq", branch: "main", held: 4, headOwed: false)
        let page = held.words(onPage: true)
        #expect(page.contains("Accept and start") && page.contains("on this page"), "\(page)")
        #expect(!page.contains("terminal") && !page.contains("vibeswitcher config held") && !page.contains("start the lead again"), "\(page)")
        #expect(held.description.contains("`vibeswitcher config held /Users/u/dev/ethpq --long`"), "the terminal's start keeps its commands")
        let both = LeadEngine.FirstLookOwed(project: "x", root: "/home/u/projects/x", branch: "main", held: 3, headOwed: true)
        let pageBoth = both.words(onPage: true)
        #expect(pageBoth.contains("Accept and start") && pageBoth.contains("`vibeswitcher base show /home/u/projects/x`") && !pageBoth.contains("config held"), "\(pageBoth)")

        let scratch = Scratch()
        let queue = DispatchQueue(label: "page-words-test")
        let root = scratch.url("node")
        let engine = LeadEngine(root: root, nodeRoot: nil, link: HostLink(dialer: ConnectorDialer(path: scratch.url("no-host.sock").path), root: root, queue: queue), clock: nil)
        // Its cards drawn and a page may accept each (`drawFirstLook`'s answer): the page's Accept and start, no terminal.
        var accepts = held
        accepts.pageAccepts = true
        let (told, other) = queue.sync { () -> (LeadEngine.StartOutcome, LeadEngine.StartOutcome) in
            engine.firstLooksOwed[held.root] = accepts
            return (engine.pageWords(.refused(held.description + LeadEngine.goalKept)), engine.pageWords(.refused("the lead of ethpq runs")))
        }
        #expect(told == .refused(page + LeadEngine.goalKept), "the page's words, what followed kept")
        #expect(other == .refused("the lead of ethpq runs"))
        // A card a page may not accept (a first accept, rules not recorded), or none drawn: its terminal line, never Accept and start.
        let notHere = queue.sync { () -> LeadEngine.StartOutcome in
            engine.firstLooksOwed[held.root] = held
            return engine.pageWords(.refused(held.description))
        }
        guard case .refused(let words) = notHere else { Issue.record("not refused"); return }
        #expect(words.contains("its terminal line where this page can't accept it") && !words.contains("Accept and start"), "\(words)")
        #expect(!words.contains("vibeswitcher config held"))
        let started = queue.sync { () -> LeadEngine.StartOutcome in
            engine.teamStarted(root: held.root)
            return engine.pageWords(.refused(held.description))
        }
        #expect(started == .refused(held.description), "a lead started there: nothing owed is remembered")
    }

    /// A running lead on an older Claude Code than the node's link names now (F17's notice, without its link-following):
    /// status and the page say so and what moves it; the same program says nothing.
    @Test func aLeadOnAnOlderClaudeCodeIsSaid() {
        let link = "/home/u/.local/bin/claude"
        let notice = LeadEngine.olderProgramNotice(project: "x", program: "/home/u/.local/share/claude/versions/2.1.183", link: link,
                                                   now: "/home/u/.local/share/claude/versions/2.1.332")
        #expect(notice == "the lead of x and its workers run Claude Code 2.1.183, older than the installed one (\(link) names 2.1.332): start the lead again to move them to it")
        #expect(LeadEngine.olderProgramNotice(project: "x", program: "/v/2.1.332", link: link, now: "/v/2.1.332") == nil)
    }
}
