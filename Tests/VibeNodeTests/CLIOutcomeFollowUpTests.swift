import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode
@testable import vibeswitcher_cli

@Suite struct CLIOutcomeFollowUpTests {
    private let scratch = Scratch()

    @Test func macVoiceRefusalsGiveTheQuotedRetry() {
        let arguments = ["vibeswitcher", "base", "accept", "card with spaces"]
        for reason in [ApprovalVoice.carriesSession, ApprovalVoice.environmentUnread, ApprovalVoice.inNodeCoalition(42)] {
            let step = CLIOutcome.keyboardStep("vibeswitcher: voice: not the user's voice: " + reason, argv: arguments, terminal: "in Terminal.app on this Mac")
            #expect(step?.reason == "Run this in Terminal.app on this Mac.")
            #expect(step?.command == "vibeswitcher base accept 'card with spaces'")
        }
        #expect(CLIOutcome.keyboardStep("not the user's voice: declined at the Mac", argv: arguments, terminal: "") == nil)
    }

    @Test func questionsHandTheOpenCardBackToTheUser() {
        let closed: NodeWire.Value = .object(["id": .string("closed"), "open": .bool(false), "kind": .string("question")])
        let card: NodeWire.Value = .object(["id": .string("local:card:q-3"), "open": .bool(true), "kind": .string("question"),
                                           "draft": .object(["text": .string("my answer")])])
        for json in [false, true] {
            var commands: [String] = []
            let status = QuestionsCommand.show(.init(cards: [closed, card], more: 0), raw: .null, json: json, all: true) { _, command in
                commands.append(command)
            }
            #expect(status == 0)
            #expect(commands == ["vibeswitcher answer local:card:q-3"])
        }
    }

    @Test func aSealThatStillWaitsNamesTheTerminal() {
        var next: [(String, String)] = []
        UpdateCommand.sayAccepted(sealed: [], refusals: ["the unit is still held"]) { next.append(($0, $1)) }
        #expect(next.count == 1)
        #expect(next.first?.0.contains(CLIOutcome.terminal) == true)
        #expect(next.first?.1 == "vibeswitcher approve")
    }

    /// The location sentence never runs into a reason that has no final punctuation.
    @Test func theLocationIsASeparateSentence() {
        #expect(CLIOutcome.sentence("the builds folder has a change you haven't accepted, so nothing runs until you do",
                                    then: "Run this in this terminal.")
                == "the builds folder has a change you haven't accepted, so nothing runs until you do. Run this in this terminal.")
        #expect(CLIOutcome.sentence("Review the card.", then: "Run this here.") == "Review the card. Run this here.")
        #expect(CLIOutcome.sentence("Is it ready?", then: "Run this here.") == "Is it ready? Run this here.")
        #expect(CLIOutcome.sentence("No place", then: nil) == "No place")
    }

    /// Every step that has a command says where to run it: the clone, hop and runbook steps too, not only the ones that
    /// start or unlock a node.
    @Test func everyStepWithACommandNamesWhereToRunIt() throws {
        for kind in [NextStep.Kind.prerequisite, .clone, .install, .start, .unlock, .hop, .runbook, .held, .question, .offerWaits, .offer] {
            let step = NextStep.Step(kind: kind, command: "do-it now", reason: "no build is installed here")
            let made = try #require(CLIOutcome.made(from: step), "\(kind)")
            #expect(made.reason == "no build is installed here. Run this " + CLIOutcome.terminal + ".", "\(kind): \(made.reason)")
            #expect(made.command == "do-it now")
        }
        #expect(CLIOutcome.made(from: NextStep.Step(kind: .nothing, command: nil, reason: "nothing waits on you")) == nil)
    }

    /// A `status` result with `cards`, the server's `next` step (`.nothing` as the server says it when nothing blocks the
    /// lead) and the notices.
    private func status(cards: WireKinds.Status.CardCounts? = nil, next: NextStep.Step? = NextStep.Step(kind: .nothing, command: nil, reason: "build abc runs; nothing waits on you"),
                        notices: [String] = []) -> WireKinds.Status.Result {
        var result = WireKinds.Status.Result()
        result.cards = cards
        result.next = next?.value
        result.notices = notices
        return result
    }

    private let place = " " + CLIOutcome.terminal + "."

    /// The receipt follows what waits on the person, not the `next:` line: the server's next step counts neither
    /// approvals nor non-blocking questions, and `status`'s own "waiting on you" line does. (Round 3 pinned `nil` here
    /// while an approval waited: "Done: status completed." under "waiting on you: 1 to answer".)
    @Test func theReceiptFollowsWhatWaitsOnThePersonNotTheNextLine() throws {
        // Nothing open: nothing waits, nothing is asked, and the `next:` line keeps saying so.
        let quiet = status(cards: .init(questions: 0, approvals: 0, config: 0, base: 0))
        #expect(StatusCommand.nextNeed(quiet) == nil && StatusCommand.waits(quiet).isEmpty)
        #expect(StatusCommand.nextLine(quiet)?.contains("nothing waits on you") == true)
        #expect(StatusCommand.waitingLine(quiet.cards) == nil)

        // One approval, one non-blocking question (the server says `nothing` for both): asked, with the command that shows them.
        for (cards, reason) in [(WireKinds.Status.CardCounts(questions: 0, approvals: 1, config: 0, base: 0), "Review the open approvals" + place),
                                (WireKinds.Status.CardCounts(questions: 1, approvals: 0, config: 0, base: 0), "Review the open questions" + place),
                                (WireKinds.Status.CardCounts(questions: 1, approvals: 2, config: 0, base: 0), "Review the open questions and approvals" + place)] {
            let open = status(cards: cards)
            let asked = try #require(StatusCommand.nextNeed(open), "\(cards)")
            #expect(asked == .init(reason: reason, command: "vibeswitcher questions"), "\(cards): \(asked)")
            // The body's own line says the same thing the receipt does, and the server's "nothing waits on you" is not printed
            // above it: `next:` is this command line's own line, the receipt's step (round 5: the server's line is no longer edited).
            #expect(StatusCommand.waitingLine(cards)?.contains("to answer: `vibeswitcher questions`") == true)
            let line = try #require(StatusCommand.nextLine(open))
            #expect(line == "next: vibeswitcher questions  (\(asked.reason))", "\(line)")
        }

        // A blocking question (the server's `question` step, whose command may answer with its first option): the receipt
        // shows the questions instead of pasting an answer.
        let blocking = status(cards: .init(questions: 1, approvals: 0, config: 0, base: 0),
                              next: .init(kind: .question, command: "vibeswitcher answer local:card:q-1 yes", reason: "app's lead waits on your answer"))
        #expect(StatusCommand.nextNeed(blocking)?.command == "vibeswitcher questions")

        // Held config: one held change, the card's own command (the page's and the `next:` line's, which `waitingLine` says too);
        // several, the batch's `approve` (it shows them whole and settles them with one code).
        let held = status(cards: .init(questions: 0, approvals: 0, config: 1, base: 0),
                          next: .init(kind: .held, command: "vibeswitcher config accept local:card:h-1", reason: "held config in /home/x/app holds the lead's work until you accept it"))
        #expect(StatusCommand.nextNeed(held) == .init(reason: "Review the held change" + place, command: "vibeswitcher config accept local:card:h-1"))
        let several = status(cards: .init(questions: 0, approvals: 0, config: 2, base: 0),
                             next: .init(kind: .held, command: "vibeswitcher config accept local:card:h-1", reason: "held config in /home/x/app holds the lead's work until you accept it"))
        #expect(StatusCommand.nextNeed(several) == .init(reason: "Review the held changes" + place, command: "vibeswitcher approve"))
        let own = status(cards: .init(questions: 0, approvals: 0, config: 1, base: 0,
                                      own: [.init(folder: "/home/x/app", kind: "config", settle: "vibeswitcher config held /home/x/app")]))
        #expect(StatusCommand.nextNeed(own) == .init(reason: "Review the card" + place, command: "vibeswitcher config held /home/x/app"))
        #expect(StatusCommand.waitingLine(own.cards)?.contains("`vibeswitcher config held /home/x/app`") == true)

        // A held step with no card counts behind it (an older server) is still asked.
        let older = status(next: .init(kind: .held, command: "vibeswitcher config accept local:card:h-1", reason: "held config holds the lead's work"))
        #expect(StatusCommand.nextNeed(older)?.command == "vibeswitcher config accept local:card:h-1")

        // The hooks out of date: the `needs a look` item's own command.
        let hooks = status(cards: .init(questions: 0, approvals: 0, config: 0, base: 0),
                           notices: ["the hooks are out of date: x: " + HooksRequest.installCommand + " (or `vibeswitcher approve`, with what else waits)"])
        #expect(StatusCommand.nextNeed(hooks) == .init(reason: "Reinstall the out-of-date hooks" + place, command: "vibeswitcher hooks install"))
        // Any other notice is something to look at (round 5: round 4 pinned `nil` here, "Done" over a notice that is printed
        // under "needs a look"): the receipt sends the person to `status --long`, which shows them all.
        let other = StatusCommand.nextNeed(status(notices: ["the node's server can't record anything; `vibeswitcher stop` unloads it"]))
        #expect(other == .init(reason: "1 thing needs a look. Run this" + place, command: "vibeswitcher status --long"), "\(String(describing: other))")

        // The server's step about a newer build is asked as it was.
        let offer = status(next: .init(kind: .offer, command: "vibeswitcher update " + String(repeating: "a", count: 40), reason: "aaaaaaaaaaaa is a tip you pushed to v2"))
        #expect(StatusCommand.nextNeed(offer)?.command == "vibeswitcher update " + String(repeating: "a", count: 40))
        #expect(StatusCommand.nextNeed(offer)?.reason.hasSuffix("Run this" + place) == true)
    }

    /// Two different things open: all named, one command that lists them (`approve` lists the held changes it settles and,
    /// under "Not in this batch", the questions, approvals and pushes that are the person's own).
    @Test func twoDifferentThingsAreBothNamed() throws {
        let both = status(cards: .init(questions: 0, approvals: 1, config: 1, base: 0))
        let asked = try #require(StatusCommand.nextNeed(both))
        #expect(asked.reason == "2 things wait on you: 1 held change to accept; 1 approval to answer. Run this " + CLIOutcome.terminal + " to see them.")
        #expect(asked.command == "vibeswitcher approve")
        // A newer build and an approval: the server's step is one of the two, not dropped.
        let offer = status(cards: .init(questions: 0, approvals: 1, config: 0, base: 0),
                           next: .init(kind: .offer, command: "vibeswitcher update " + String(repeating: "b", count: 40), reason: "a tip"))
        let two = try #require(StatusCommand.nextNeed(offer))
        #expect(two.reason.hasPrefix("2 things wait on you: 1 approval to answer; the `next:` step above."), "\(two.reason)")
        // `approve` lists no update offer, so it isn't promised: `status --long` says both.
        #expect(two.command == "vibeswitcher status --long")
    }

    /// Whatever the body's "waiting on you" line says waits, the receipt asks: no count of cards the line names is
    /// left with "Done".
    @Test func theBodysWaitingLineAndTheReceiptNeverDisagree() {
        for questions in 0...2 { for approvals in 0...2 { for config in 0...1 { for base in 0...1 {
            let cards = WireKinds.Status.CardCounts(questions: questions, approvals: approvals, config: config, base: base)
            for next in [NextStep.Step(kind: .nothing, command: nil, reason: "nothing waits on you"),
                         NextStep.Step(kind: .question, command: "vibeswitcher questions /x", reason: "waits")] {
                let result = status(cards: cards, next: next)
                // Never "Done" under a "waiting on you" line; and with the server saying nothing waits, asked only when a line says so
                // (a server's own step with no card behind it, an older server's, is asked too).
                #expect(StatusCommand.waitingLine(cards) == nil || StatusCommand.nextNeed(result) != nil, "\(cards) \(next.kind)")
                if next.kind == .nothing { #expect((StatusCommand.waitingLine(cards) != nil) == (StatusCommand.nextNeed(result) != nil), "\(cards)") }
                if StatusCommand.waitingLine(cards) != nil, next.kind == .nothing {
                    #expect(StatusCommand.nextLine(result)?.contains("nothing waits on you") == false, "\(cards)")
                }
            }
        } } } }
    }

    /// What the person typed to run it stays when the bare name would not run: `./vibeswitcher` from its own folder.
    @Test func aRelativeProgramKeepsItsPathWhereTheBareNameWouldNotResolve() throws {
        let folder = scratch.url("bin")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let empty = scratch.url("empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        // Not on the PATH (a folder with none, a missing one, no PATH at all): the path the person used.
        for path in [empty.path, "/no/such/folder:" + empty.path, "", nil] as [String?] {
            #expect(CLIOutcome.executable("./vibeswitcher", path: path) == "./vibeswitcher", "\(path ?? "nil")")
            #expect(CLIOutcome.executable("build/bin/vibeswitcher-cli", path: path) == "build/bin/vibeswitcher-cli")
        }
        // A file there that is not executable doesn't resolve either.
        try writeClosedOnExec("#!/bin/sh\n", to: folder.appendingPathComponent("vibeswitcher"), mode: 0o644)
        #expect(CLIOutcome.executable("./vibeswitcher", path: folder.path) == "./vibeswitcher")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.appendingPathComponent("vibeswitcher").path)
        // On the PATH: the bare name, which works from anywhere.
        #expect(CLIOutcome.executable("./vibeswitcher", path: empty.path + ":" + folder.path) == "vibeswitcher")
        #expect(CLIOutcome.executable("../x/vibeswitcher", path: folder.path) == "vibeswitcher")
        // Always as it was: a bare name, and an absolute selected build.
        #expect(CLIOutcome.executable("vibeswitcher", path: empty.path) == "vibeswitcher")
        #expect(CLIOutcome.executable("vibeswitcher-cli", path: nil) == "vibeswitcher")
        #expect(CLIOutcome.executable("/opt/b/bin/vibeswitcher", path: folder.path) == "/opt/b/bin/vibeswitcher")
    }

    /// The red line of a usage failure names what was wrong: the unknown command, or an option the command's own usage
    /// doesn't list; a help flag is never "the bad option".
    @Test func aUsageFailureNamesTheCommandOrTheOption() {
        let usage = "usage: vibeswitcher status [--json] [--long] | status --health"
        #expect(CLIOutcome.invalid(command: "frobnicate", arguments: ["--json"], usage: usage, unknown: "frobnicate")
                == "Unknown command \u{2018}frobnicate\u{2019}. See the usage above.")
        #expect(CLIOutcome.invalid(command: "status", arguments: ["--json", "--bogus"], usage: usage, unknown: nil)
                == "Invalid arguments to \u{2018}status\u{2019}: \u{2018}--bogus\u{2019} is not one of its options. See the usage above.")
        #expect(CLIOutcome.invalid(command: "status", arguments: ["--long", "-h"], usage: usage, unknown: nil)
                == "Invalid arguments to \u{2018}status\u{2019}. See the usage above.")
        #expect(CLIOutcome.invalid(command: "status", arguments: ["extra"], usage: usage, unknown: nil)
                == "Invalid arguments to \u{2018}status\u{2019}. See the usage above.")
        #expect(CLIOutcome.invalid(command: nil, arguments: [], usage: usage, unknown: nil) == "Invalid command or arguments. See the usage above.")
        // Whole option words, not substrings of the usage text (round 5): `--lo` is no option of `--long`, `--he` none of `--health`.
        for prefix in ["--lo", "--he", "--js", "--json2"] {
            #expect(CLIOutcome.invalid(command: "status", arguments: [prefix], usage: usage, unknown: nil)
                    == "Invalid arguments to \u{2018}status\u{2019}: \u{2018}\(prefix)\u{2019} is not one of its options. See the usage above.", "\(prefix)")
        }
        // A dash-leading argument that is no flag is a legitimate argument whose failure is something else: not "an option".
        for argument in ["-5", "-notes", "-", "--", "-folder-with-dash", "-1.5"] {
            #expect(CLIOutcome.invalid(command: "status", arguments: [argument], usage: usage, unknown: nil)
                    == "Invalid arguments to \u{2018}status\u{2019}. See the usage above.", "\(argument)")
        }
        // A single-dash letter flag the usage doesn't list is named; one it lists is not; `--opt=value` is judged by its name.
        #expect(CLIOutcome.invalid(command: "status", arguments: ["-x"], usage: usage, unknown: nil).contains("\u{2018}-x\u{2019} is not one of its options"))
        #expect(CLIOutcome.invalid(command: "errand", arguments: ["-f"], usage: "usage: vibeswitcher errand [-f] NAME", unknown: nil)
                == "Invalid arguments to \u{2018}errand\u{2019}. See the usage above.")
        #expect(CLIOutcome.invalid(command: "status", arguments: ["--long=1"], usage: usage, unknown: nil)
                == "Invalid arguments to \u{2018}status\u{2019}. See the usage above.")
        #expect(CLIOutcome.invalid(command: "status", arguments: ["--bogus=1"], usage: usage, unknown: nil).contains("\u{2018}--bogus=1\u{2019} is not one of its options"))
        #expect(CLIOutcome.optionWords(in: usage) == ["--json", "--long", "--health"])
        #expect(CLIOutcome.optionWords(in: "usage: vibeswitcher approve [--only config,base,hooks] [--long]") == ["--only", "--long"])
    }

    /// `status` names a push request open, in its own line and in the receipt: `push FOLDER` (round 5: it was in neither).
    @Test func anOpenPushRequestIsInTheBodyAndTheReceipt() throws {
        var result = status()
        // The push as a lead's value carries it (`LeadStore.Lead.pushValue`).
        let push: NodeWire.Value = .object(["id": .string("ffeb1649"), "commit": .string("050a5bc6" + String(repeating: "0", count: 32)), "short": .string("050a5bc6"),
                                            "branch": .string("main"), "remote": .string("origin"), "target": .string("origin/main"), "ahead": .int(4)])
        result.leads = [.object(["root": .string("/home/x/my app"), "project": .string("app"), "push": push]),
                        .object(["root": .string("/home/x/other")])]
        #expect(StatusCommand.pushRoots(result) == ["/home/x/my app"])
        let line = try #require(StatusCommand.waitingLine(result.cards, pushes: StatusCommand.pushRoots(result)))
        #expect(line == "waiting on you: a push asked for in my app: `vibeswitcher push '/home/x/my app'`", "\(line)")
        let asked = try #require(StatusCommand.nextNeed(result))
        #expect(asked == .init(reason: "Review the requested push" + place, command: "vibeswitcher push '/home/x/my app'"), "\(asked)")
        #expect(StatusCommand.nextLine(result)?.hasPrefix("next: vibeswitcher push '/home/x/my app'  (Review the requested push") == true)
        // The server also says the request as a notice once it has looked again (seen live): the same thing, not a second one.
        var noticed = result
        let theLead = try #require(result.leads?.first)
        let own = try #require(PushText.notice(of: theLead))
        #expect(own == "my app's lead asked you to push main at 050a5bc6 (4 commits) to origin/main (request ffeb1649): `vibeswitcher push '/home/x/my app'` pushes it, `vibeswitcher decline-push '/home/x/my app'` declines it", "\(own)")
        noticed.notices = [own]
        #expect(StatusCommand.nextNeed(noticed) == asked, "\(String(describing: StatusCommand.nextNeed(noticed)))")
        // Only that sentence: a notice that quotes the command (a dialog a worker drew) is a thing to look at of its own.
        var quoting = result
        quoting.notices = ["a dialog says: run `vibeswitcher push '/home/x/my app'` now"]
        #expect(StatusCommand.nextNeed(quoting)?.command == "vibeswitcher status --long", "\(String(describing: StatusCommand.nextNeed(quoting)))")
        // With a card, `approve` lists both; with a notice too, `status --long` says all three.
        result.cards = .init(questions: 0, approvals: 1, config: 0, base: 0)
        #expect(StatusCommand.nextNeed(result)?.command == "vibeswitcher approve")
        result.notices = ["the node is stopping"]
        #expect(StatusCommand.nextNeed(result)?.command == "vibeswitcher status --long")
        #expect(StatusCommand.nextNeed(result)?.reason.hasPrefix("3 things wait on you: 1 approval to answer; a push request in my app; 1 thing to look at.") == true)
    }

    /// The server's "nothing waits on you" is never printed above a "Needs you" (an older or reworded server too), and is
    /// printed as it is when nothing waits.
    @Test func theServersNothingLineIsNotEditedItIsReplacedByOurOwn() throws {
        for reason in ["build abc runs; nothing waits on you", "all is quiet", "the node itself needs nothing"] {
            let quiet = status(next: .init(kind: .nothing, command: nil, reason: reason))
            #expect(StatusCommand.nextLine(quiet) == "next: nothing to do (\(reason))")
            let noisy = status(next: .init(kind: .nothing, command: nil, reason: reason), notices: ["the lead of app stopped: its last turn ended on an API error (x)"])
            let line = try #require(StatusCommand.nextLine(noisy))
            #expect(!line.contains(reason) && line.hasPrefix("next: vibeswitcher status --long  (1 thing needs a look."), "\(line)")
        }
    }

    /// With the journal's and the mode's lines the receipt is asked from the same lines `needs a look` shows.
    @Test func theJournalAndTheModeAreWhatNeedsALook() throws {
        let quiet = status()
        #expect(StatusCommand.nextNeed(quiet, modeLines: [], journal: ["journal: no journal to read here", "journal: the node's last start at x: y",
                                                                       "the node's unit last ended: success, status 0"]) == nil)
        let restart = StatusCommand.restartLines(.object(["at": .string("2026-12-08 10:00"), "before": .string("b"), "reset": .string("r")]),
                                                 ended: "e", explained: nil, acknowledged: false, long: false)
        #expect(StatusCommand.nextNeed(quiet, journal: restart)?.command == "vibeswitcher status --long")
        // The mode's line is shown, not waited on (a standing condition of a node started detached).
        #expect(StatusCommand.nextNeed(quiet, modeLines: [NodeTexts.weakerRule]) == nil)
        #expect(StatusCommand.nextNeed(quiet, modeLines: [NodeTexts.weakerRule], journal: restart)?.reason.hasPrefix("1 thing needs a look.") == true)
    }

    /// A step with nothing to paste says so in its own line (Codex's /hooks is typed inside Codex).
    @Test func aStepWithNoCommandSaysThereIsNone() {
        #expect(HooksCommand.codexTrustReason.contains("no command to paste") && HooksCommand.codexTrustReason.contains("type /hooks"))
    }

    @Test func colourNeedsStderrOnATerminalAndNoOptOut() {
        #expect(CLIOutcome.colored(stderrIsTerminal: true, noColor: nil, term: "xterm"))
        #expect(CLIOutcome.colored(stderrIsTerminal: true, noColor: "", term: nil))
        #expect(!CLIOutcome.colored(stderrIsTerminal: true, noColor: "1", term: "xterm"))
        #expect(!CLIOutcome.colored(stderrIsTerminal: true, noColor: nil, term: "dumb"))
        #expect(!CLIOutcome.colored(stderrIsTerminal: false, noColor: nil, term: "xterm"))
    }

    @Test func theRedLineDropsTheRefusalPrefixAndAnAbsoluteBuildStays() {
        #expect(CLIOutcome.plain("vibeswitcher: refused: update: held") == "update: held")
        #expect(CLIOutcome.plain("something else") == "something else")
        // `./vibeswitcher` is the bare name only where the bare name resolves on the PATH (round 4; its own test, with a
        // PATH given: aRelativeProgramKeepsItsPathWhereTheBareNameWouldNotResolve).
        #expect(CLIOutcome.executable("/opt/b/bin/vibeswitcher") == "/opt/b/bin/vibeswitcher")
        #expect(CLIOutcome.executable("vibeswitcher-cli") == "vibeswitcher")
    }
}
