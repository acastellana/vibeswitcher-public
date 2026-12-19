import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode
@testable import vibeswitcher_cli

/// The one rule behind `status`'s receipt (`StatusCommand.waits`): it ends "Done" only when its output has nothing a person
/// should act on or look at. This lists EVERYTHING `status` can report: every field of its result, every kind of card,
/// every kind of the server's next step, every kind of notice, and decides for each whether it waits. A field, a card kind
/// or a step kind added without a line here fails the test (the field list by name, the kinds by an exhaustive `switch`), which is
/// how a receipt that says "Done" over something that waits stops coming back (rounds 3 and 4 each missed a kind).
@Suite struct StatusWaitsTests {
    private let place = " " + CLIOutcome.terminal + "."

    private typealias Result = WireKinds.Status.Result

    /// A status with nothing open: what a quiet node says.
    private func quiet() -> Result {
        var result = Result()
        result.node = "local"
        result.cards = .init(questions: 0, approvals: 0, config: 0, base: 0)
        result.next = NextStep.Step(kind: .nothing, command: nil, reason: "build abc runs; nothing waits on you").value
        result.notices = []
        result.host = .init(startedAt: "2026-12-08 09:00", pid: 1, state: "connected", liveSessions: 0, notes: nil)
        result.leads = []
        return result
    }

    private struct Case {
        var result: Result
        var journal: [String] = []
        var waits: Bool
        /// The command of the one thing that waits (nil: not pinned).
        var command: String?
    }

    private func check(_ name: String, _ made: Case) {
        let need = StatusCommand.nextNeed(made.result, journal: made.journal)
        let found = StatusCommand.waits(made.result, journal: made.journal)
        #expect((need != nil) == made.waits, "\(name): \(String(describing: need))")
        #expect(found.isEmpty == !made.waits, "\(name): \(found)")
        if made.waits, let command = made.command { #expect(need?.command == command, "\(name): \(String(describing: need))") }
        // The body and the receipt never disagree: the next line is the server's own only while nothing waits.
        if let line = StatusCommand.nextLine(made.result, journal: made.journal), let step = NextStep.Step(made.result.next), step.kind == .nothing {
            #expect(made.waits == !line.contains(step.reason), "\(name): \(line)")
        }
    }

    // MARK: every field of the result

    /// Each field of `WireKinds.Status.Result`: informational (the node tells, nobody acts), or what makes it wait and a result with it
    /// set as a server sets it. The names are checked against the type, by reflection.
    private func fields() -> [String: Case] {
        func informational(_ set: (inout Result) -> Void) -> Case { var result = quiet(); set(&result); return Case(result: result, waits: false) }
        func waits(command: String? = nil, journal: [String] = [], _ set: (inout Result) -> Void) -> Case {
            var result = quiet(); set(&result); return Case(result: result, journal: journal, waits: true, command: command)
        }
        let session: NodeWire.Value = .object(["terminal": .string("ttys1"), "agent": .string("claude"), "cwd": .string("/x"), "status": .string("needs you")])
        let restart: NodeWire.Value = .object(["at": .string("2026-12-08 10:00"), "before": .string("2026-12-08 09:00"), "reset": .string("r")])
        return [
            // The node's own facts, as the first lines print them.
            "node": informational { $0.node = "local" },
            "epoch": informational { $0.epoch = "e1" },
            "root": informational { $0.root = "/home/x/.vibeswitcher" },
            "server": informational { $0.server = .init(pid: 4, startedAt: "2026-12-08 09:00", commit: String(repeating: "a", count: 40)) },
            "rule": informational { $0.rule = .init(mode: "strict", says: "the typed code", scopes: ["a"]) },
            "machine": informational { $0.machine = .init(name: "box", system: "linux") },
            "tools": informational { $0.tools = .init(agents: [.init(agent: "claude", found: true, version: "2")], git: true) },
            "codexWorkers": informational { $0.codexWorkers = .init(on: false, why: "no sandbox") },
            "builds": informational { $0.builds = .init(installRoot: "/b", installed: ["a"], rollback: nil, running: "a") },
            "web": informational { $0.web = .object(["state": .string("off")]) },
            "webTailnet": informational { $0.webTailnet = .object(["state": .string("off")]) },
            "usage": informational { $0.usage = .object(["plan": .string("max")]) },
            "boost": informational { $0.boost = .object(["on": .bool(false)]) },
            "keepAwake": informational { $0.keepAwake = .object(["setting": .string("auto")]) },
            "plugins": informational { $0.plugins = .array([.object(["id": .string("wallet")])]) },
            "room": informational { $0.room = .object(["load": .int(1)]) },
            "health": informational { $0.health = .object(["freezes": .int(0)]) },
            // Sessions are listed, never asked: one that needs the user is a reminder once it has waited long enough (a notice).
            "sessions": informational { $0.sessions = [session] },
            // A switch waits on sessions, not on the person: the node's own state.
            "switchBlockers": informational { $0.switchBlockers = ["app's lead is working"] },
            "switchParks": informational { $0.switchParks = ["a worker"] },
            "pendingSwitch": informational { $0.pendingSwitch = .object(["state": .string("waiting")]) },
            // Sessions that ended are for `vibeswitcher resume`, which `status` doesn't print.
            "ended": informational { $0.ended = .array([.object(["session": .string("s")])]) },
            "ending": informational { $0.ending = .array([.object(["session": .string("s")])]) },
            "waits": informational { $0.waits = .object(["alertMinutes": .int(10)]) },
            // Requests already accepted are history; one accepted without a terminal check is a wrong line (below).
            "accepted": informational { $0.accepted = [.object(["kind": .string("config.accept"), "pid": .int(0)])] },
            // The update check is a notice when there is a newer build (`updates.notice`), and the server's `next` offers it.
            "update": informational { $0.update = .object(["checkedAt": .string("2026-12-08 08:00")]) },
            // What counts, each its own wait.
            "cards": waits(command: "vibeswitcher questions") { $0.cards = .init(questions: 1, approvals: 0, config: 0, base: 0) },
            "leads": waits(command: "vibeswitcher push /x/app") { $0.leads = [.object(["root": .string("/x/app"), "push": .object(["id": .string("p")])])] },
            "notices": waits(command: "vibeswitcher status --long") { $0.notices = ["the node is stopping"] },
            "host": waits(command: "vibeswitcher status --long") { $0.host = .init(startedAt: nil, pid: nil, state: "gone: exited", liveSessions: 0, notes: nil) },
            "next": waits(command: "vibeswitcher update " + String(repeating: "a", count: 40)) {
                $0.next = NextStep.Step(kind: .offer, command: "vibeswitcher update " + String(repeating: "a", count: 40), reason: "a tip you pushed").value
            },
            // The restart the journal reads against the person's acknowledgment: one line while it isn't acknowledged.
            "restart": waits(command: "vibeswitcher status --long", journal: StatusCommand.restartLines(restart, ended: "e", explained: nil, acknowledged: false, long: false)) {
                $0.restart = restart
            },
            // What the notices carry for the CLI (the reopen offer, the audits due, the reminders): each is a notice too, so the
            // receipt counts it there; the values are the page's, and are not looked at twice.
            "reopen": informational { $0.reopen = .array([.object(["session": .string("s")])]) },
            "reopenOffer": informational { $0.reopenOffer = .object(["at": .string("2026-12-08 10:00")]) },
            "promptAudits": informational { $0.promptAudits = .array([.object(["root": .string("/x")])]) },
            "reminders": informational { $0.reminders = [.object(["session": .string("s")])] },
        ]
    }

    @Test func everyFieldOfTheStatusResultIsDecided() {
        let table = fields()
        let actual = Set(Mirror(reflecting: Result()).children.compactMap(\.label).map { $0.hasPrefix("_") ? String($0.dropFirst()) : $0 })
        #expect(actual == Set(table.keys),
                "a field was added or removed: decide whether it waits on the person (StatusCommand.waits) and say so here. Not decided: \(actual.subtracting(table.keys).sorted()); gone: \(Set(table.keys).subtracting(actual).sorted())")
        for (name, made) in table.sorted(by: { $0.key < $1.key }) { check("field \(name)", made) }
    }

    /// The fields the notices carry for the command line, each with its notice (the server's, `statusNotices`), count as a wait
    /// through it: the receipt is not "Done" over a reminder, a reopen offer or an audit due.
    @Test func whatTheServerSaysBothWaysIsAskedThroughItsNotice() {
        var result = quiet()
        result.reminders = [.object(["session": .string("s")])]
        result.notices = ["ttys1 has waited on you for 10 minutes"]
        check("reminder", Case(result: result, waits: true, command: "vibeswitcher status --long"))
    }

    // MARK: every kind of card, step and notice

    /// Each card kind: the count field that carries it, or the notice that does (a feature plugin's card has no count).
    @Test func everyKindOfCardIsDecided() {
        for kind in CardStore.Kind.allCases {
            var result = quiet()
            switch kind {
            case .question: result.cards = .init(questions: 1, approvals: 0, config: 0, base: 0)
            case .approval: result.cards = .init(questions: 0, approvals: 1, config: 0, base: 0)
            case .configHeld: result.cards = .init(questions: 0, approvals: 0, config: 1, base: 0)
            case .baseMove: result.cards = .init(questions: 0, approvals: 0, config: 0, base: 1)
            // A plugin's request is counted in no field: its notice ("a <noun> waits for you: ... vibeswitcher answer CARD") says it.
            case .plugin: result.notices = ["a wallet request waits for you: send 1 coin to x: vibeswitcher answer local:card:w-1"]
            }
            check("card kind \(kind)", Case(result: result, waits: true))
        }
        // A held config or base move that `approve` sets aside has its own command; the batch's is `approve`.
        var own = quiet()
        own.cards = .init(questions: 0, approvals: 0, config: 1, base: 1, own: [.init(folder: "/x/a", kind: "config", settle: "vibeswitcher config held /x/a")])
        let found = StatusCommand.waits(own)
        #expect(found.map(\.step.command) == ["vibeswitcher approve", "vibeswitcher config held /x/a"], "\(found)")
    }

    /// Each kind of the server's next step: `nothing` waits on no one, every other kind does, with its own command.
    @Test func everyKindOfNextStepIsDecided() throws {
        for kind in NextStep.Kind.allCases {
            let step: NextStep.Step
            let waits: Bool
            switch kind {
            case .nothing: (step, waits) = (.init(kind: kind, command: nil, reason: "nothing waits on you"), false)
            case .prerequisite, .clone, .install, .start, .unlock, .hop, .runbook, .held, .question, .offerWaits, .offer:
                (step, waits) = (.init(kind: kind, command: "do-it now", reason: "a reason"), true)
            }
            var result = quiet()
            result.next = step.value
            check("step kind \(kind)", Case(result: result, waits: waits, command: waits ? "do-it now" : nil))
        }
    }

    /// Every notice the server writes is something to look at: none carries a structured field that says which is
    /// which, so each entry of `notices` counts (a notice IS what the server wants a person to see). These are the kinds, as
    /// the sources write them (`Requests.statusNotices` and what it gathers); the hooks one has its own command.
    @Test func everyKindOfNoticeIsSomethingToLookAt() {
        let notices = [
            "the node is stopping",
            "the lead of app stopped: its last turn ended on an API error (Please run /login · API Error: 401)",
            "a wallet request waits for you: send 1 coin to x; answer it: vibeswitcher answer local:card:w-1",
            "the project's rules were accepted before: accept this folder's again: vibeswitcher config held /x/app",
            "a team session of app is behind a dialog nothing reads (unknown): look at its terminal",
            "the lead of app has no role in the vault: claim it: vibeswitcher lead /x/app --resume",
            "the node restarted at 2026-12-08 10:00: the lead and team of app ended with it: `vibeswitcher config held /x/app --long`",
            "the node's server can't record anything; `vibeswitcher stop` unloads it",
            "a newer build is available: vibeswitcher update " + String(repeating: "a", count: 40),
            "the server ended stuck 3 times in a row",
            "app: every task is done; the lead has nothing to do",
            "the developer tools changed: git is older",
            "a notice no one has written yet",
        ]
        for notice in notices {
            var result = quiet()
            result.notices = [notice]
            check("notice \(notice.prefix(40))", Case(result: result, waits: true, command: "vibeswitcher status --long"))
        }
        // The hooks out of date: its own command.
        var result = quiet()
        result.notices = ["the hooks are out of date: x: " + HooksRequest.installCommand + " (or `vibeswitcher approve`, with what else waits)"]
        check("hooks", Case(result: result, waits: true, command: HooksRequest.installCommand))
        // Several: counted, and one command that shows them.
        result.notices = (result.notices ?? []) + ["the node is stopping", "an unknown dialog"]
        let two = StatusCommand.nextNeed(result)
        #expect(two?.reason.hasPrefix("2 things wait on you: the hooks are out of date; 2 things to look at.") == true, "\(String(describing: two))")
        #expect(two?.command == "vibeswitcher status --long")
    }

    /// The wrong lines `needs a look` lists besides notices: each is a wait.
    @Test func everyWrongLineIsAWait() {
        var result = quiet()
        result.host = .init(startedAt: nil, pid: nil, state: "connecting", liveSessions: 0, notes: nil)
        check("host not connected", Case(result: result, waits: true, command: "vibeswitcher status --long"))
        result = quiet()
        result.host = .init(startedAt: nil, pid: 1, state: "connected", liveSessions: 0, notes: nil, vaultUnanswered: "3 calls, 5 minutes")
        check("vault unanswered", Case(result: result, waits: true, command: "vibeswitcher status --long"))
        result = quiet()
        result.host = .init(startedAt: nil, pid: 1, state: "connected", liveSessions: 0,
                            notes: .init(startedAt: nil, serverRestarts: 0, replacedPaths: ["/x/p"], refusedAppConnections: 0, lockHeldElsewhere: nil, build: nil, at: nil))
        check("path taken back", Case(result: result, waits: true, command: "vibeswitcher status --long"))
        result = quiet()
        result.rule = .init(mode: "weaker", says: "x", scopes: nil)
        result.accepted = [.object(["kind": .string("config.accept"), "pid": .int(42)])]
        check("accepted without a terminal check", Case(result: result, waits: true, command: "vibeswitcher status --long"))
    }

    /// The mode line: informational, a standing condition shown in the body. A node started detached always has it, and
    /// nothing the person does clears it, so it never makes the receipt "Needs you".
    @Test func theModeLineIsInformationalAStandingConditionShownInTheBody() {
        var result = quiet()
        result.node = "n"
        let mode = [NodeTexts.weakerRule]
        #expect(StatusCommand.waits(result, modeLines: mode).isEmpty)
        #expect(StatusCommand.nextNeed(result, modeLines: mode) == nil)
        // Still printed in the body.
        #expect(StatusCommand.wrongLines(result, modeLines: mode, journal: []) == mode)
        // With one approval: the approval only, in the count and in the reason.
        result.cards = .init(questions: 0, approvals: 1, config: 0, base: 0)
        let need = StatusCommand.nextNeed(result, modeLines: mode)
        #expect(StatusCommand.waits(result, modeLines: mode).count == 1)
        #expect(need == StatusCommand.nextNeed(result), "\(String(describing: need))")
        #expect(need?.command == "vibeswitcher questions")
        #expect(need?.reason.contains("look") == false && need?.reason.contains("things") == false, "\(String(describing: need))")
    }

    // MARK: the nested fields (leads[].turn, sessions[].prompt, the lead itself)

    private static let sessionID = NodeIds.session(host: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!)
    private static let tell = "vibeswitcher tell /x/app continue"

    /// A result with one lead (folder /x/app) whose live session is `sessionID`: its turn, and the prompt on its screen.
    private func led(turn: LeadStore.Turn? = nil, prompt: SessionPrompt? = nil, more: [NodeWire.Value] = []) -> Result {
        var lead = LeadStore.Lead(project: "p", root: "/x/app")
        lead.session = UUID(uuidString: "11111111-2222-3333-4444-555555555555")
        lead.turn = turn
        var result = quiet()
        result.leads = [lead.value]
        var session: [String: NodeWire.Value] = ["id": .string(Self.sessionID), "terminal": .string("ttys1"), "agent": .string("claude"),
                                                 "cwd": .string("/x/app"), "status": .string("idle")]
        session["prompt"] = prompt?.value ?? .null
        result.sessions = [.object(session)] + more
        return result
    }

    private func limitTurn(reset: Date? = Date(timeIntervalSince1970: 2_000_000_000), other: Bool = false, current: Bool = false) -> LeadStore.Turn {
        var turn = LeadStore.Turn(state: "usageLimit")
        turn.limitReset = reset
        turn.otherLogin = other
        turn.currentLoginLimit = current
        return turn
    }

    private func limitPrompt() -> SessionPrompt {
        var menu = ScreenMenu(question: "You've hit your weekly limit · resets Dec 20, 6pm", options: ["Stop and wait for limit to reset", "Add funds"],
                              descriptions: [nil, nil], selected: 0)
        menu.usageLimit = true
        return SessionPrompt(menu: menu, at: Date(timeIntervalSince1970: 1_900_000_000))
    }

    /// A value's stored properties, by reflection. The key lists below see only what a fixture sets: a key the producer
    /// writes only when set (`if let x { fields["x"] = … }`: a Lead's turn, a Turn's limitReset, a prompt's usageLimit) is
    /// missing from `value` unless the fixture sets x. A property added without a line here fails the test: decide whether
    /// the producer writes it, and when, and make the fixture set it.
    private func stored(_ value: Any) -> Set<String> { Set(Mirror(reflecting: value).children.compactMap(\.label)) }

    /// Each field `leads[]` carries, decided; the names are the keys of a lead with every optional set.
    @Test func everyFieldOfALeadIsDecided() {
        var lead = LeadStore.Lead(project: "p", root: "/x/app")
        lead.session = UUID()
        lead.named = "n"; lead.bound = "b"; lead.held = 1; lead.reportsWaiting = 1; lead.notice = "x"; lead.lastStart = "started"; lead.lastStartAt = Date()
        lead.turn = limitTurn(); lead.endedByRestart = Date(); lead.resumable = true
        lead.push = LeadPush.Request(id: "p", commit: "c", remote: "r", branch: "b", url: "u", ahead: 1, subjects: [], askedAt: 0)
        let decided: [String: String] = [
            "project": "informational", "root": "informational", "session": "informational (it names the session whose prompt is read)",
            "named": "informational", "bound": "informational", "replaced": "informational", "held": "informational (messages held for the lead)",
            "reportsWaiting": "informational beside the notice", "notice": "waits through the notices (`statusNotices`), counted there",
            "starting": "informational", "lastStart": "informational", "lastStartAt": "informational",
            "push": "waits: `push FOLDER`", "turn": "waits when usageLimit (below)", "endedByRestart": "informational, the host's restart is a notice",
            "resumable": "informational",
        ]
        #expect(Set(lead.value.object?.keys.map { $0 } ?? []) == Set(decided.keys),
                "a field of leads[] was added or removed: decide whether it waits (StatusCommand.waits) and say so here")
        // Its properties, each written to the wire (under its own name, some only when set) or, reportsUntaken, worded in `notice`.
        #expect(stored(lead) == Set(decided.keys).union(["reportsUntaken"]),
                "a property of Lead was added: if the wire carries it only when set, set it above and decide it in `decided`")
    }

    /// Each field of `leads[].turn`, decided, each by the result it makes (`StatusCommand.limitWaits`, the page's
    /// `leadTurn` and project header): the state waits only as usageLimit; the others only word it.
    @Test func everyFieldOfALeadsTurnIsDecided() {
        var withAll = limitTurn(other: true, current: true)
        withAll.doing = "d"; withAll.error = "e"; withAll.since = Date()
        let table: [String: Case] = [
            // state: usageLimit waits, with the page's own line; the other states are not waits of their own.
            "state": Case(result: led(turn: limitTurn()), waits: true, command: Self.tell),
            // Words only: they never turn a wait on or off, nor change its command.
            "limitReset": Case(result: led(turn: limitTurn(reset: nil)), waits: true, command: Self.tell),
            "otherLogin": Case(result: led(turn: limitTurn(other: true)), waits: true, command: Self.tell),
            "currentLoginLimit": Case(result: led(turn: limitTurn(current: true)), waits: true, command: Self.tell),
            "doing": Case(result: led(turn: { var t = LeadStore.Turn(state: "working"); t.doing = "d"; return t }()), waits: false),
            "error": Case(result: led(turn: { var t = LeadStore.Turn(state: "idle"); t.error = "e"; return t }()), waits: false),
            "since": Case(result: led(turn: { var t = LeadStore.Turn(state: "idle"); t.since = Date(); return t }()), waits: false),
        ]
        #expect(Set(withAll.value.object?.keys.map { $0 } ?? []) == Set(table.keys),
                "a field of leads[].turn was added or removed: decide whether it waits and say so here")
        #expect(stored(withAll) == Set(table.keys), "a property of Turn was added: it may be written only when set; decide it in `table`")
        for (name, made) in table.sorted(by: { $0.key < $1.key }) { check("turn.\(name)", made) }
        for state in ["working", "needsInput", "idle", "apiError", "unknown"] {
            check("turn.state \(state)", Case(result: led(turn: LeadStore.Turn(state: state)), waits: false))
        }
    }

    /// Each field of a session's `prompt`, decided: only `usageLimit` makes the menu a wait of its own; any other question
    /// a session asks reaches the person as a notice once it has waited long enough.
    @Test func everyFieldOfASessionsPromptIsDecided() {
        let limit = limitPrompt()
        var plain = limit
        plain.menu.usageLimit = false
        let table: [String: Case] = [
            "usageLimit": Case(result: led(prompt: limit), waits: true, command: Self.tell),
            "question": Case(result: led(prompt: plain), waits: false),
            "options": Case(result: led(prompt: plain), waits: false),
            "descriptions": Case(result: led(prompt: plain), waits: false),
            "text": Case(result: led(prompt: plain), waits: false),
            "multiSelect": Case(result: led(prompt: plain), waits: false),
            "at": Case(result: led(prompt: plain), waits: false),
        ]
        #expect(Set(limit.value.object?.keys.map { $0 } ?? []) == Set(table.keys),
                "a field of sessions[].prompt was added or removed: decide whether it waits and say so here")
        // The menu's properties: question, options, descriptions, multiSelect (from `checked`) and usageLimit reach the wire (`text`
        // from the options, `at` from the prompt); the rest are the screen's, never sent.
        #expect(stored(limit.menu) == ["question", "options", "descriptions", "checked", "usageLimit",
                                       "selected", "tabs", "hint", "submit", "openTab", "commands", "picker"],
                "a property of ScreenMenu was added: if `SessionPrompt.value` writes it, set it here and decide it in `table`")
        for (name, made) in table.sorted(by: { $0.key < $1.key }) { check("prompt.\(name)", made) }
    }

    /// The receipt and the page say the same thing for a lead at the limit: Needs you, with `tell FOLDER continue`
    /// (`tellLine` in the page's project header), whichever way the limit shows; for the menu of the current login's limit
    /// the page offers only the card, whose line is the reply the receipt gives (option 1 named, the options listed).
    @Test func aLeadAtTheUsageLimitNeedsYouWithThePagesCommand() throws {
        // (a) stopped, no menu.
        let stopped = led(turn: limitTurn())
        let need = try #require(StatusCommand.nextNeed(stopped))
        #expect(need.command == Self.tell && need.reason.contains("usage limit") && need.reason.contains("until"), "\(need)")
        #expect(StatusCommand.waitingLine(stopped.cards, limits: StatusCommand.limitWaits(stopped))?.contains("`\(Self.tell)`") == true)
        // The body's next: line agrees (the server said nothing waits).
        #expect(StatusCommand.nextLine(stopped)?.contains(Self.tell) == true, "\(String(describing: StatusCommand.nextLine(stopped)))")
        // (b) the menu on the lead's terminal, the turn not (or another login's): the page's tell line beside it.
        let menu = led(turn: LeadStore.Turn(state: "idle"), prompt: limitPrompt())
        #expect(StatusCommand.nextNeed(menu)?.command == Self.tell)
        #expect(StatusCommand.nextNeed(led(turn: limitTurn(other: true), prompt: limitPrompt()))?.command == Self.tell)
        // The current login's own limit with its menu open: the card's reply.
        let own = try #require(StatusCommand.nextNeed(led(turn: limitTurn(current: true), prompt: limitPrompt())))
        #expect(own.command.hasPrefix("vibeswitcher reply 11111111 1 --shown-menu "), "\(own.command)")
        #expect(own.command.contains("Stop and wait for limit to reset") && own.reason.contains("1. Stop and wait") && own.reason.contains("2. Add funds"), "\(own)")
        // A session of no lead's showing the menu: the reply alone.
        var other = led().sessions ?? []
        other.append(.object(["id": .string(NodeIds.session(host: UUID())), "terminal": .string("ttys2"), "agent": .string("claude"), "cwd": .string("/y"),
                              "status": .string("needs-you"), "prompt": limitPrompt().value]))
        var elsewhere = led()
        elsewhere.sessions = other
        #expect(StatusCommand.nextNeed(elsewhere)?.command.hasPrefix("vibeswitcher reply ") == true)
        // A team session's menu is painted by a session: its rows are a few, each clipped, and the reason says whose terminal it is.
        var painted = limitPrompt()
        painted.menu.options = (1...12).map { "row\($0) " + String(repeating: "x", count: 300) }
        painted.menu.descriptions = Array(repeating: nil, count: 12)
        elsewhere.sessions = [.object(["id": .string(NodeIds.session(host: UUID())), "terminal": .string("ttys2"), "agent": .string("claude"), "cwd": .string("/y"),
                                       "status": .string("needs-you"), "prompt": painted.value])]
        let teamWait = try #require(StatusCommand.nextNeed(elsewhere))
        #expect(teamWait.reason.contains("team session"), "\(teamWait.reason)")
        #expect(teamWait.reason.count < 600, "the rows are clipped: \(teamWait.reason.count)")
        #expect(teamWait.reason.contains("row1 ") && !teamWait.reason.contains("row12"), "\(teamWait.reason)")
        // The "waiting on you" line prints each command whole: a reply bound to a long menu (its --shown-menu JSON) is copied
        // and run as printed, so a clipped one would not run.
        let wait = try #require(StatusCommand.limitWaits(elsewhere).first)
        #expect(wait.step.command.count > 3_000, "the command carries the whole menu: \(wait.step.command.count)")
        let line = try #require(StatusCommand.waitingLine(elsewhere.cards, limits: StatusCommand.limitWaits(elsewhere)))
        #expect(line.contains("`\(wait.step.command)`"), "the summary clips the command: \(line.count) of \(wait.step.command.count)")
        // A lead a held config stops: that wait is first and alone (the page says the stop, not the limit).
        var held = led(turn: limitTurn())
        held.cards = .init(questions: 0, approvals: 0, config: 1, base: 0, own: [.init(folder: "/x/app", kind: "config", settle: "vibeswitcher config held /x/app")])
        #expect(StatusCommand.waits(held).map(\.step.command) == ["vibeswitcher config held /x/app"])
        // Several waits, the limit one of them: `status --long`, as the rule says for what `approve` doesn't list.
        var two = stopped
        two.cards = .init(questions: 1, approvals: 0, config: 0, base: 0)
        #expect(StatusCommand.nextNeed(two)?.command == "vibeswitcher status --long")
    }

    /// A held config the receipt, the `next:` line and the page all name by the one command: the card's own
    /// `config accept CARD` while one change is held (that is the page's and the server's), `approve` once several are
    /// (it shows them whole and settles them with one code).
    @Test func aHeldConfigIsNamedByTheSameCommandEverywhere() {
        let accept = "vibeswitcher config accept local:card:c1"
        var one = quiet()
        one.cards = .init(questions: 0, approvals: 0, config: 1, base: 0)
        one.next = NextStep.Step(kind: .held, command: accept, reason: "held config holds the lead's work until you accept it").value
        #expect(StatusCommand.nextNeed(one)?.command == accept)
        #expect(StatusCommand.nextLine(one)?.contains(accept) == true)
        #expect(StatusCommand.waitingLine(one.cards, batch: StatusCommand.batchCommand(one))?.contains("`\(accept)`") == true)
        var several = one
        several.cards = .init(questions: 0, approvals: 0, config: 2, base: 0)
        #expect(StatusCommand.nextNeed(several)?.command == "vibeswitcher approve")
        #expect(StatusCommand.nextLine(several)?.contains("vibeswitcher approve") == true && StatusCommand.nextLine(several)?.contains(accept) == false)
    }

    /// Purely informational lines never count, and a result the server fills richly is still quiet.
    @Test func aQuietNodeWithEveryInformationalFieldSetIsDone() {
        var result = quiet()
        for (_, made) in fields() where !made.waits { result = merged(result, made.result) }
        check("everything informational at once", Case(result: result, waits: false))
        #expect(StatusCommand.waitingLine(result.cards, pushes: StatusCommand.pushRoots(result)) == nil)
    }

    /// `base` with every informational field of `other` set (the fields differ one at a time, so each carries its own).
    private func merged(_ base: Result, _ other: Result) -> Result {
        var result = base
        result.server = other.server ?? result.server
        result.rule = other.rule ?? result.rule
        result.machine = other.machine ?? result.machine
        result.tools = other.tools ?? result.tools
        result.codexWorkers = other.codexWorkers ?? result.codexWorkers
        result.builds = other.builds ?? result.builds
        result.web = other.web ?? result.web
        result.webTailnet = other.webTailnet ?? result.webTailnet
        result.usage = other.usage ?? result.usage
        result.boost = other.boost ?? result.boost
        result.keepAwake = other.keepAwake ?? result.keepAwake
        result.plugins = other.plugins ?? result.plugins
        result.room = other.room ?? result.room
        result.health = other.health ?? result.health
        result.sessions = other.sessions ?? result.sessions
        result.switchBlockers = other.switchBlockers ?? result.switchBlockers
        result.switchParks = other.switchParks ?? result.switchParks
        result.pendingSwitch = other.pendingSwitch ?? result.pendingSwitch
        result.ended = other.ended ?? result.ended
        result.ending = other.ending ?? result.ending
        result.waits = other.waits ?? result.waits
        result.update = other.update ?? result.update
        result.reopen = other.reopen ?? result.reopen
        result.reopenOffer = other.reopenOffer ?? result.reopenOffer
        result.promptAudits = other.promptAudits ?? result.promptAudits
        result.reminders = other.reminders ?? result.reminders
        result.epoch = other.epoch ?? result.epoch
        result.root = other.root ?? result.root
        return result
    }
}
