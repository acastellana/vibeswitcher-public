import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode
@testable import vibeswitcher_cli

/// The Mac's rule's decision on the server (`Requests.approvalJudgment`) and its dialog (`approvalCard`), on both systems
/// and with no host: a fake person (`ApprovalVoiceTests.Person`), never a dialog. What runs on the Mac's CI runner of
/// the Touch ID path; the whole request on a scratch host is `ApprovalRequestsTests` (Linux).
struct ApprovalJudgmentTests {
    private let scratch = Scratch()

    private struct NoHost: HostDialer {
        func connect(queue: DispatchQueue, patience: TimeInterval) throws -> HostConnection { throw HostLink.Failure("no host in this test") }
    }

    static let pid: pid_t = 9_000_901
    static let commandLine = Data(repeating: 0xc1, count: 20)
    static let user = PeerFacts(pid: pid, uid: getuid(), cgroup: nil, ancestry: [.init(pid: pid, startTicks: 5)], terminal: .named("ttytest-mac"),
                                sessionMarker: false, underRunner: false, coalition: ApprovalVoiceTests.terminalCoalition)

    /// A `Requests` on the Mac's rule with `person`, over a link with no host, with an engine to hold cards.
    private func requests(_ person: any ApprovalVoice.Authenticator, commandLinePeer: Bool = true, hardened: Bool = true,
                          welcomed: Bool = true) -> Requests {
        let queue = DispatchQueue(label: "approval-judgment")
        let root = scratch.url("root-\(UUID().uuidString.prefix(6))")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let link = HostLink(dialer: NoHost(), root: root, queue: queue)
        let requests = Requests(link: link, sessions: nil, rule: VoiceRule(mode: .approval, scopes: [], uid: getuid(), says: VoiceRule.approvalSays),
                                root: root, hostSocket: scratch.url("h.sock").path, commit: "test", hostPID: 1)
        requests.engine = LeadEngine(root: root, nodeRoot: nil, link: link, clock: nil)
        requests.approval = ApprovalVoice(authenticator: person, commandLine: Self.commandLine, coalition: ApprovalVoiceTests.nodeCoalition, runs: { token, code in
            commandLinePeer && code == Self.commandLine && token.pid == Self.pid
        }, hardened: { _ in hardened })
        requests.approvalLinkWelcomed = { welcomed }
        return requests
    }

    private func judge(_ requests: Requests, _ kind: String, _ args: [String: NodeWire.Value] = [:],
                       action: String? = UUID().uuidString.lowercased(), facts: PeerFacts = user) async -> (done: Bool, refused: NodeWire.Reply?) {
        let result = Locked<(Bool, NodeWire.Reply?)>((false, nil))
        let request = NodeWire.Request(id: UUID().uuidString, kind: kind, args: args, action: action)
        let token = ApprovalVoiceTests.token(Self.pid)
        requests.queue.async { requests.approvalJudgment(request, from: facts, token: token) { result.value = (true, $0) } }
        _ = await eventually(timeout: 60) { result.value.0 }
        return result.value
    }

    /// A card put into the engine's store.
    private func put(_ card: CardStore.Card, _ requests: Requests) {
        requests.queue.sync { requests.engine?.cards.put(card) }
    }

    /// The dialog's text for a request of `kind` (its word from `action`).
    private func dialog(_ requests: Requests, _ kind: String, _ args: [String: NodeWire.Value], action: String) -> Result<String, Requests.ApprovalTextRefusal> {
        requests.queue.sync { requests.approvalCard(NodeWire.Request(id: "d", kind: kind, args: args, action: action)) }
    }

    @Test func aReadPassesWithoutAskingAndAStateChangeOnlyOnceApprovedWithItsWord() async {
        let person = ApprovalVoiceTests.Person(.approved)
        let requests = requests(person)
        let read = await judge(requests, "status", action: nil)
        #expect(read.done && read.refused == nil && person.asked.isEmpty)
        let action = UUID().uuidString.lowercased()
        let set = await judge(requests, "set", ["key": .string("lead_mail"), "value": .string("off")], action: action)
        #expect(set.done && set.refused == nil, "\(String(describing: set.refused))")
        #expect(person.asked == ["change a VibeSwitcher setting: \(NodeIds.code(action: action)) · set lead_mail to “off”; for the whole node"], "\(person.asked)")
    }

    /// An action being done now, asked again (the command line's poll after a lost reply): said so with no second
    /// dialog; once done, its kept answer, still with none. One action, one dialog.
    @Test func anActionBeingDoneIsNeverAskedForTwice() async {
        let person = ApprovalVoiceTests.Person(.approved)
        let requests = requests(person)
        let action = UUID().uuidString.lowercased()
        let args: [String: NodeWire.Value] = ["key": .string("lead_mail"), "value": .string("off")]
        let first = await judge(requests, "set", args, action: action)
        #expect(first.done && first.refused == nil && person.asked.count == 1)
        let firstRequest = NodeWire.Request(id: "first", kind: "set", args: args, action: action)
        requests.queue.sync { requests.doing[action] = Requests.argsDigest(firstRequest) }
        for _ in 0..<4 {
            let poll = await judge(requests, "set", args, action: action)
            #expect(poll.refused?.error?.message == Requests.beingDoneNow(action: action), "\(String(describing: poll.refused))")
        }
        // The same action id with other arguments: that it was recorded with others, and no dialog.
        let other = await judge(requests, "set", ["key": .string("lead_mail"), "value": .string("on")], action: action)
        #expect(other.refused?.error?.message == Requests.otherArguments(action: action), "\(String(describing: other.refused))")
        requests.queue.sync {
            requests.doing[action] = nil
            requests.keep(.init(re: "first", result: .object(["key": .string("lead_mail")])), for: action, request: firstRequest)
        }
        let after = await judge(requests, "set", args, action: action)
        #expect(after.refused?.ok == true && after.refused?.result?["key"]?.string == "lead_mail", "\(String(describing: after.refused))")
        let otherAfter = await judge(requests, "set", ["key": .string("lead_mail"), "value": .string("on")], action: action)
        #expect(otherAfter.refused?.error?.message == Requests.otherArguments(action: action))
        #expect(person.asked.count == 1, "\(person.asked)")
    }

    @Test func declinedUnavailableOrNotTheCommandLineIsRefused() async {
        for answer: Platform.Approval.Outcome in [.declined("cancelled at the Mac"), .unavailable("over ssh")] {
            let refused = await judge(requests(ApprovalVoiceTests.Person(answer)), "session.end", ["session": .string("local:abcd")]).refused
            #expect(refused?.error?.code == NodeWire.Code.voice.rawValue, "\(String(describing: refused))")
        }
        let person = ApprovalVoiceTests.Person(.approved)
        let stranger = await judge(requests(person, commandLinePeer: false), "session.end", ["session": .string("local:abcd")]).refused
        #expect(stranger?.error?.message.contains("isn't the installed command line") == true)
        let soft = await judge(requests(person, hardened: false), "session.end", ["session": .string("local:abcd")]).refused
        #expect(soft?.error?.message.contains("Hardened Runtime") == true)
        // Under the session host: refused before asking (the guard rails).
        let underSession = PeerFacts(pid: Self.pid, uid: getuid(), cgroup: nil, ancestry: [.init(pid: Self.pid, startTicks: 5), .init(pid: 1, startTicks: 1)],
                                     terminal: .named("ttytest-mac"), sessionMarker: nil, underRunner: false)
        let hosted = await judge(requests(person), "session.end", ["session": .string("local:abcd")], facts: underSession).refused
        #expect(hosted?.error?.message.contains("session host") == true, "\(String(describing: hosted))")
        let noAction = await judge(requests(person), "session.end", ["session": .string("local:abcd")], action: nil).refused
        #expect(noAction?.error?.code == NodeWire.Code.badArgs.rawValue)
        // Before the host's welcome: `not-yet`, before any dialog (a retry would otherwise ask twice).
        let early = await judge(requests(person, welcomed: false), "session.end", ["session": .string("local:abcd")]).refused
        #expect(early?.error?.code == NodeWire.Code.notYet.rawValue, "\(String(describing: early))")
        // A card the server doesn't hold, or a field the kind doesn't take: refused before asking.
        let card = await judge(requests(person), "answer", ["card": .string("local:card:x"), "code": .string("ABCD"), "text": .string("yes")]).refused
        #expect(card != nil)
        let stray = await judge(requests(person), "session.end", ["session": .string("local:abcd"), "text": .string("; key value")]).refused
        #expect(stray?.error?.message.contains("carries a field it doesn't take") == true, "\(String(describing: stray))")
        #expect(person.asked.isEmpty)
    }

    /// One dialog at a time; the "busy" refusal never tells the person to answer the dialog on screen (it may be an
    /// agent's: its word tells); after a dialog that came to nothing, none for a moment.
    @Test func oneAtATimeTruthfullyAndQuietAfterADecline() async throws {
        let person = ApprovalRequestsTests.SlowPerson()
        let requests = requests(person)
        let first = Locked<(Bool, NodeWire.Reply?)>((false, nil))
        let request = NodeWire.Request(id: "first", kind: "session.end", args: ["session": .string("local:abcd")], action: UUID().uuidString.lowercased())
        let token = ApprovalVoiceTests.token(Self.pid)
        requests.queue.async { requests.approvalJudgment(request, from: Self.user, token: token) { first.value = (true, $0) } }
        try #require(await offPool { patiently(person.asking, 60) == .success })
        let second = await judge(requests, "session.end", ["session": .string("local:efgh")])
        let busy = second.refused?.error?.message ?? ""
        #expect(busy.contains("wasn't asked") && busy.contains("if your terminal didn't print it, it isn't yours, cancel it"), "\(busy)")
        #expect(!busy.contains("answer"), "\(busy)")
        #expect(await judge(requests, "status", action: nil).refused == nil)
        person.release.signal()
        #expect(await eventually(timeout: 60) { first.value.0 && first.value.1 == nil })

        let declining = self.requests(ApprovalVoiceTests.Person(.declined("cancelled at the Mac")))
        let now = Locked(Date(timeIntervalSince1970: 1_800_000_000))
        declining.queue.sync { declining.approvalNow = { now.value } }
        _ = await judge(declining, "session.end", ["session": .string("local:abcd")])
        let quiet = await judge(declining, "session.end", ["session": .string("local:abcd")]).refused
        #expect(quiet?.error?.message.contains("none is shown for 10 s") == true, "\(String(describing: quiet))")
        now.value = now.value.addingTimeInterval(Requests.approvalCooldown + 1)
        let later = await judge(declining, "session.end", ["session": .string("local:abcd")]).refused
        #expect(later?.error?.message.contains("declined at the Mac") == true, "\(String(describing: later))")
    }

    /// The caller's checks come before the dialog's one place: a stranger gets its own refusal, never "busy".
    @Test func theCallerChecksComeBeforeTheOnePlace() async throws {
        let person = ApprovalRequestsTests.SlowPerson()
        let requests = requests(person)
        requests.queue.sync {
            requests.approval?.runs = { token, code in code == Self.commandLine && token.pid == Self.pid }
        }
        let token = ApprovalVoiceTests.token(Self.pid)
        let first = Locked(false)
        let request = NodeWire.Request(id: "first", kind: "session.end", args: ["session": .string("local:abcd")], action: UUID().uuidString.lowercased())
        requests.queue.async { requests.approvalJudgment(request, from: Self.user, token: token) { _ in first.value = true } }
        try #require(await offPool { patiently(person.asking, 60) == .success })
        let strangerFacts = PeerFacts(pid: 9_000_999, uid: getuid(), cgroup: nil, ancestry: [.init(pid: 9_000_999, startTicks: 5)], terminal: .named("ttytest-mac"),
                                      sessionMarker: nil, underRunner: false)
        let result = Locked<NodeWire.Reply?>(nil)
        let other = NodeWire.Request(id: "other", kind: "session.end", args: ["session": .string("local:abcd")], action: UUID().uuidString.lowercased())
        requests.queue.async { requests.approvalJudgment(other, from: strangerFacts, token: ApprovalVoiceTests.token(9_000_999)) { result.value = $0 } }
        #expect(await eventually(timeout: 60) { result.value != nil })
        #expect(result.value?.error?.message.contains("isn't the installed command line") == true, "\(String(describing: result.value))")
        person.release.signal()
        #expect(await eventually(timeout: 60) { first.value })
    }

    /// An action the server answered already is answered as it was kept, with no dialog: a kind whose result is kept,
    /// its result, for `session.rename` and `session.end` alike (a repeat of a done action is a success).
    @Test func aReplayedActionIsAnsweredWithoutAsking() async {
        let person = ApprovalVoiceTests.Person(.approved)
        let requests = requests(person)
        let action = UUID().uuidString.lowercased()
        let renamed: [String: NodeWire.Value] = ["session": .string("local:abcd"), "name": .string("x")]
        let first = NodeWire.Request(id: "old", kind: "session.rename", args: renamed, action: action)
        requests.queue.sync { requests.keep(.init(re: "old", result: .object(["said": .string("done before")])), for: action, request: first) }
        let replay = await judge(requests, "session.rename", renamed, action: action)
        #expect(replay.refused?.result?["said"]?.string == "done before" && replay.refused?.re != "old")
        let ended = UUID().uuidString.lowercased()
        let end = NodeWire.Request(id: "old", kind: "session.end", args: ["session": .string("local:abcd")], action: ended)
        requests.queue.sync { requests.keep(.init(re: "old", result: .object(["said": .string("done before")])), for: ended, request: end) }
        let endReplay = await judge(requests, "session.end", ["session": .string("local:abcd")], action: ended)
        #expect(endReplay.refused?.ok == true && endReplay.refused?.result?["said"]?.string == "done before", "\(String(describing: endReplay.refused))")
        #expect(person.asked.isEmpty)
    }

    // MARK: The dialog's text (the review's HIGH finding)

    /// A long lead question never hides the answer: the word and the answer first, the lead's words after, marked and cut.
    @Test func aLongLeadQuestionNeverHidesTheAnswer() throws {
        let requests = requests(ApprovalVoiceTests.Person(.approved))
        var card = CardStore.Card(root: "/Users/u/shop", kind: .question)
        card.question = LeadQuestion(id: "q1", text: String(repeating: "Please read all of this carefully. ", count: 20) + "Ship it?", options: ["yes", "no"])
        put(card, requests)
        let action = UUID().uuidString.lowercased()
        let text = try dialog(requests, "answer", ["card": .string(card.id), "code": .string(card.code), "text": .string("no"), "version": .int(1)], action: action).get()
        #expect(text.hasPrefix("\(NodeIds.code(action: action)) · answer “no” in shop; the lead asks “Please read"), "\(text)")
        #expect(text.count <= Requests.approvalBudget && text.hasSuffix("…"), "\(text)")
        // An answer too long to show whole: nothing is asked.
        let long = dialog(requests, "answer", ["card": .string(card.id), "code": .string(card.code), "text": .string(String(repeating: "y", count: 200))], action: action)
        #expect((try? long.get()) == nil)
    }

    /// An approval's answer shows the commit and the tasks it approves, before the lead's words.
    @Test func anApprovalShowsTheCommitAndTasksFirst() throws {
        let requests = requests(ApprovalVoiceTests.Person(.approved))
        var card = CardStore.Card(root: "/Users/u/shop", kind: .approval)
        card.question = LeadQuestion(id: "q2", text: String(repeating: "x", count: 300), options: ["Approve", "Hold"])
        card.approval = .init(commit: String(repeating: "c", count: 40), tasks: ["login-fix"])
        put(card, requests)
        let action = UUID().uuidString.lowercased()
        let text = try dialog(requests, "answer", ["card": .string(card.id), "code": .string(card.code), "text": .string("Approve")], action: action).get()
        #expect(text.hasPrefix("\(NodeIds.code(action: action)) · answer “Approve” to merging cccccccccccc (task login-fix) in shop;"), "\(text)")
    }

    /// A shell card's Run names the command and the folder, under "run an agent's command in your login shell".
    @Test func aShellCardShowsItsCommandAndFolder() throws {
        let requests = requests(ApprovalVoiceTests.Person(.approved))
        let request = ShellRequest(session: "3f6c2c1e-8a5b-4c1d-9e0f-2b7a6d5c4e3f", cwd: "/Users/u/shop", command: "make install", label: "", createdAt: Date())
        var card = CardStore.Card(root: "/Users/u/shop", kind: .plugin)
        card.plugin = ShellPlugin.card(request, asker: "Claude")
        put(card, requests)
        let action = UUID().uuidString.lowercased()
        let text = try dialog(requests, "answer", ["card": .string(card.id), "code": .string(card.code), "text": .string("run")], action: action).get()
        #expect(text == "\(NodeIds.code(action: action)) · run an agent's command in your login shell: “make install” in shop (/Users/u/shop)", "\(text)")
        var long = CardStore.Card(root: "/Users/u/shop", kind: .plugin)
        long.plugin = ShellPlugin.card(ShellRequest(session: request.session, cwd: "/Users/u/shop", command: String(repeating: "a", count: 150),
                                                    label: "", createdAt: Date()), asker: "Claude")
        put(long, requests)
        #expect((try? dialog(requests, "answer", ["card": .string(long.id), "code": .string(long.code), "text": .string("run")], action: action).get()) == nil)
    }

    /// A config card with many held items says how many, and how many guard rails changed, before any name.
    @Test func aManyItemConfigCardSaysHowMany() throws {
        let requests = requests(ApprovalVoiceTests.Person(.approved))
        var card = CardStore.Card(root: "/Users/u/shop", kind: .configHeld)
        card.config = .init(items: (1...30).map { .init(name: "~/.claude/agents/agent-\($0).md") },
                            guarded: [.init(key: "sandbox", value: "off"), .init(key: "max_workers", value: "4", sinceAccept: "the same as at your last accept")])
        put(card, requests)
        let action = UUID().uuidString.lowercased()
        let text = try dialog(requests, "config.accept", ["card": .string(card.id), "code": .string(card.code)], action: action).get()
        #expect(text.hasPrefix("\(NodeIds.code(action: action)) · accept 30 held items and 1 guard rail changed in shop; held: ~/.claude/agents/agent-1.md"), "\(text)")
        #expect(text.count <= Requests.approvalBudget)
    }

    /// No argument key is shown, a value can't pass itself off as a field, and words sent are marked, whole.
    @Test func valuesAreMarkedWholeAndNoKeyIsShown() throws {
        let requests = requests(ApprovalVoiceTests.Person(.approved))
        let action = UUID().uuidString.lowercased()
        let send = try dialog(requests, "send", ["session": .string("local:3f6c2c1e-8a5b-4c1d-9e0f-2b7a6d5c4e3f"),
                                                  "text": .string("fine; session other\n\u{1B}[2Jok")], action: action).get()
        #expect(send.hasPrefix("\(NodeIds.code(action: action)) · type into session 3f6c2c1e: “fine; session other ⏎ "), "\(send)")
        #expect(!send.contains("\u{1B}") && !send.contains("text "), "\(send)")
        #expect(try dialog(requests, "stop", [:], action: action).get() == "\(NodeIds.code(action: action)) · stop the node, ending 0 live sessions")
    }

    // MARK: The second review (2026-11-21)

    /// The dialog reads a shell card's answer exactly as the core does before the plugin acts (`PluginCard.action`): "run"
    /// with a line break around it is run, and shown as run; anything but run or decline is refused, never shown as a
    /// decline.
    @Test func aShellAnswerIsReadOnceForTheDialogAndTheRun() throws {
        let shown = ShellPlugin.card(ShellRequest(session: "3f6c2c1e-8a5b-4c1d-9e0f-2b7a6d5c4e3f", cwd: "/Users/u/shop", command: "make install",
                                                  label: "", createdAt: Date()), asker: "Claude")
        #expect(shown.action("run\n")?.word == "run" && shown.action(" Run\t\n")?.word == "run" && shown.action("DECLINE")?.word == "decline")
        #expect(shown.action("maybe") == nil && shown.action("ru n") == nil && shown.action("") == nil)
        let requests = requests(ApprovalVoiceTests.Person(.approved))
        var card = CardStore.Card(root: "/Users/u/shop", kind: .plugin)
        card.plugin = shown
        put(card, requests)
        let action = UUID().uuidString.lowercased()
        func text(_ answer: String) -> String? {
            try? dialog(requests, "answer", ["card": .string(card.id), "code": .string(card.code), "text": .string(answer)], action: action).get()
        }
        for answer in ["run\n", " Run\t\n", "RUN"] { #expect(text(answer)?.contains("run an agent's command in your login shell: “make install”") == true, "\(answer)") }
        #expect(text("decline\n")?.contains("decline an agent's shell request") == true)
        for answer in ["maybe", "yes", "run it"] { #expect(text(answer) == nil, "\(answer)") }
    }

    /// A decisive value is never cut: too long for the dialog, nothing is asked. Every field a preset edit changes is shown.
    @Test func decisiveValuesAreWholeOrNothingIsAsked() throws {
        let requests = requests(ApprovalVoiceTests.Person(.approved))
        let action = UUID().uuidString.lowercased()
        let long = String(repeating: "x", count: 180)
        #expect((try? dialog(requests, "set", ["key": .string("policy"), "value": .string(long)], action: action).get()) == nil)
        #expect((try? dialog(requests, "send", ["session": .string("local:abcd"), "text": .string(long)], action: action).get()) == nil)
        #expect((try? dialog(requests, "presets.edit", ["op": .string("add"), "name": .string("dev"), "args": .string(long)], action: action).get()) == nil)
        #expect((try? dialog(requests, "presets.edit", ["op": .string("add"), "name": .string("dev"), "env": .object(["TOKEN": .string(long)])], action: action).get()) == nil)
        let preset = try dialog(requests, "presets.edit", ["op": .string("edit"), "name": .string("dev"), "kind": .string("shell"), "rename": .string("web"),
                                                            "args": .string("npm run dev"), "env": .object(["PORT": .string("5173")]),
                                                            "unset": .array([.string("DEBUG")]), "default": .bool(true), "keepShell": .bool(true)], action: action).get()
        #expect(preset == "\(NodeIds.code(action: action)) · “edit” the launch preset “dev” (“shell”) renamed “web”: runs “npm run dev” with “PORT”=“5173” unsetting “DEBUG” as the folder's default, a shell kept after it", "\(preset)")
        let set = try dialog(requests, "set", ["key": .string("lead_mail"), "value": .string("off")], action: action).get()
        #expect(set.contains("set lead_mail to “off”"))
    }

    /// A replayed action id is answered only to a caller that passes the checks: an action id alone gets nothing.
    @Test func aReplayIsAnsweredOnlyToACallerThatPasses() async {
        let person = ApprovalVoiceTests.Person(.approved)
        let requests = requests(person, commandLinePeer: false)
        let action = UUID().uuidString.lowercased()
        requests.queue.sync { requests.replies[action] = .init(re: "old", result: .object(["said": .string("done before")])) }
        let replay = await judge(requests, "session.end", ["session": .string("local:abcd")], action: action)
        #expect(replay.refused?.result == nil && replay.refused?.error?.message.contains("isn't the installed command line") == true, "\(String(describing: replay.refused))")
        #expect(person.asked.isEmpty)
    }

    // MARK: Confirming a page (the user's report of 2026-12-03: "web.confirm has no dialog the Mac can show")

    /// `web.confirm`'s dialog: its word, then what it confirms whole: the page showing exactly these words as the user's,
    /// what that page may then do and for how long, the words inert and on one line. A stray field, no words, or words too
    /// long to show whole ask nothing.
    @Test func aPagesConfirmationShowsItsWordsAndWhatThePageMayDo() throws {
        let requests = requests(ApprovalVoiceTests.Person(.approved))
        let action = UUID().uuidString.lowercased()
        let code = "0123456789abcdef"
        let text = try dialog(requests, "web.confirm", ["code": .string(code), "phrase": .string("umber melon maple")], action: action).get()
        #expect(text == "\(NodeIds.code(action: action)) · confirm the page showing “umber melon maple” as yours: it watches this node's terminals, "
            + "and acts as you as web_acts allows, until it is reloaded or 12 hours pass", "\(text)")
        #expect(text.count <= Requests.approvalBudget)
        // The words as the server compares them (lowercased, one space between), inert: a line break or an escape can't
        // draw anything in the dialog.
        let typed = try dialog(requests, "web.confirm", ["code": .string(code), "phrase": .string("  Umber\tMELON \n maple ")], action: action).get()
        #expect(typed.contains("the page showing “umber melon maple” as yours"), "\(typed)")
        let escaped = try dialog(requests, "web.confirm", ["code": .string(code), "phrase": .string("umber\u{1B}[2J melon\u{202E} maple")], action: action).get()
        #expect(!escaped.contains("\u{1B}") && !escaped.contains("\u{202E}") && escaped.contains("melon"), "\(escaped)")
        // Nothing asked: a field web.confirm doesn't take, no code, no words, words too long to show whole.
        let stray = dialog(requests, "web.confirm", ["code": .string(code), "phrase": .string("umber melon maple"), "rights": .string("act")], action: action)
        #expect(stray.failureWhy?.contains("carries a field it doesn't take") == true, "\(stray)")
        #expect((try? dialog(requests, "web.confirm", ["phrase": .string("umber melon maple")], action: action).get()) == nil)
        for words in ["", " \n\t "] {
            #expect((try? dialog(requests, "web.confirm", ["code": .string(code), "phrase": .string(words)], action: action).get()) == nil, "\(words)")
        }
        let long = dialog(requests, "web.confirm", ["code": .string(code), "phrase": .string(String(repeating: "maple ", count: 12))], action: action)
        #expect(long.failureWhy?.contains("too long to show whole") == true, "\(long)")
        // Any page's three words fit: the longest the phrase can be (`PagePairing.words`) is shown whole.
        let longest = PagePairing.words.sorted { $0.count > $1.count }.prefix(3).joined(separator: " ")
        let fits = try dialog(requests, "web.confirm", ["code": .string(code), "phrase": .string(longest)], action: action).get()
        #expect(fits.contains("“\(longest)”") && fits.count <= Requests.approvalBudget, "\(fits)")
    }

    // MARK: The other state changes the command line sends with no dialog before (the lead's call (c), 2026-12-03)

    /// `answer.replace`: the card's text, as `cardParts` has it: the new answer whole, before the lead's words.
    @Test func aReplacedAnswerShowsTheNewWordsFirst() throws {
        let requests = requests(ApprovalVoiceTests.Person(.approved))
        var card = CardStore.Card(root: "/Users/u/shop", kind: .question)
        card.question = LeadQuestion(id: "q3", text: "Ship it?", options: ["yes", "no"])
        put(card, requests)
        let action = UUID().uuidString.lowercased()
        let text = try dialog(requests, "answer.replace", ["card": .string(card.id), "code": .string(card.code), "text": .string("no")], action: action).get()
        #expect(text == "\(NodeIds.code(action: action)) · change your answer to “no” in shop, before the lead has the first; the lead asks “Ship it?”", "\(text)")
        #expect((try? dialog(requests, "answer.replace", ["card": .string(card.id), "code": .string(card.code), "text": .string(String(repeating: "n", count: 200))],
                             action: action).get()) == nil)
    }

    /// `web.passkey.add`: the passkey by the id's start the user typed and the page that made it, what it may then do and
    /// until when; nothing asked with no registration received, a contested one, no id typed, or a stray field.
    @Test func keepingAPasskeyShowsWhichAndWhatItApproves() throws {
        let requests = requests(ApprovalVoiceTests.Person(.approved))
        let action = UUID().uuidString.lowercased()
        let register = UUID().uuidString.lowercased()
        var registration = PasskeyRegistration(challenge: [], user: [], until: Date().addingTimeInterval(300), page: "p", phrase: "umber melon maple", offer: .null)
        requests.queue.sync { requests.passkeyRegistrations[register] = registration }
        let args: [String: NodeWire.Value] = ["register": .string(register), "typed": .string("a2V5b3")]
        #expect(dialog(requests, "web.passkey.add", args, action: action).failureWhy?.contains("no page registered a passkey") == true, "none received yet")
        registration.received = (id: "a2V5b3Rlc3Q", publicKey: "cHVi")
        requests.queue.sync { requests.passkeyRegistrations[register] = registration }
        let text = try dialog(requests, "web.passkey.add", args, action: action).get()
        #expect(text == "\(NodeIds.code(action: action)) · keep the passkey whose id starts “a2V5b3”, made on the page showing “umber melon maple”: "
            + "it approves each act from a page on this node at web_acts confirm, until it is forgotten", "\(text)")
        // The id as typed, inert: an escape draws nothing.
        let escaped = try dialog(requests, "web.passkey.add", ["register": .string(register), "typed": .string("a2\u{1B}[2J")], action: action).get()
        #expect(!escaped.contains("\u{1B}"), "\(escaped)")
        #expect(dialog(requests, "web.passkey.add", ["register": .string("other")], action: action).failureWhy?.contains("no page registered") == true)
        #expect(dialog(requests, "web.passkey.add", ["register": .string(register)], action: action).failureWhy?.contains("first characters") == true)
        #expect(dialog(requests, "web.passkey.add", ["register": .string(register), "typed": .string(String(repeating: "a", count: 160))], action: action)
            .failureWhy?.contains("too long to show whole") == true)
        #expect(dialog(requests, "web.passkey.add", args.merging(["key": .string("x")]) { $1 }, action: action).failureWhy?.contains("doesn't take") == true)
        registration.contested = "another page or tab asked for the registration"
        requests.queue.sync { requests.passkeyRegistrations[register] = registration }
        #expect(dialog(requests, "web.passkey.add", args, action: action).failureWhy?.contains("contested") == true)
    }

    /// `web.passkey.forget`: which (the id's start, or every one) and how many that is now; nothing asked when none matches.
    @Test func forgettingAPasskeySaysWhichAndHowMany() throws {
        let requests = requests(ApprovalVoiceTests.Person(.approved))
        let action = UUID().uuidString.lowercased()
        #expect(dialog(requests, "web.passkey.forget", ["id": .string("a2V5")], action: action).failureWhy?.contains("no passkey's id starts with “a2V5”") == true)
        let acting = ActingPages(vault: MemoryVaultV2().client)
        _ = try acting.addPasskey(id: "a2V5", publicKey: "cHVi")
        _ = try acting.addPasskey(id: "a2V6", publicKey: "cHVi")
        acting.settled()
        requests.queue.sync { requests.actingPages = acting }
        let word = NodeIds.code(action: action)
        #expect(try dialog(requests, "web.passkey.forget", ["id": .string("a2V5")], action: action).get()
            == "\(word) · forget the passkey whose id starts “a2V5” for acting from the page: it approves no act any more")
        #expect(try dialog(requests, "web.passkey.forget", ["id": .string("a2V")], action: action).get()
            == "\(word) · forget the passkeys (2) whose id starts “a2V” for acting from the page: they approve no act any more")
        #expect(try dialog(requests, "web.passkey.forget", ["id": .string("all")], action: action).get()
            == "\(word) · forget every passkey (2) for acting from the page: they approve no act any more")
        #expect(dialog(requests, "web.passkey.forget", ["id": .string("zz")], action: action).failureWhy?.contains("no passkey's id starts") == true)
        #expect(dialog(requests, "web.passkey.forget", [:], action: action).failureWhy?.contains("needs an id or all") == true)
    }

    /// An errand card on `requests`' own errands: a question of `options` (text when empty) from session "Asker" in repo.
    private func errandCard(_ requests: Requests, question: String = "Ship the parser now?", options: [String] = ["Ship it", "Wait"]) -> ErrandCard {
        let errands = requests.queue.sync {
            if let errands = requests.errands { return errands }
            let made = Errands(queue: requests.queue, root: scratch.url("errands-\(UUID().uuidString.prefix(6))"), nodeName: "testnode", note: { _ in })
            requests.errands = made
            return made
        }
        let id = ErrandCard.newID()
        let session = UUID().uuidString.lowercased()
        let card = ErrandCard(id: id, code: NodeIds.code(card: id), request: UUID().uuidString.lowercased(),
                              ask: ErrandAsk(id: UUID().uuidString.lowercased(), session: session, created: Date(), kind: .askUser, question: question,
                                             options: options, answer: options.isEmpty ? .text : .choice),
                              asker: .init(session: session, startedAt: 1, role: .user, project: "local:project:x", name: "Asker", place: "repo"),
                              admittedAt: Date())
        requests.queue.sync { errands.cards.put(card) }
        return card
    }

    /// The errand acts: the session the act goes to, what is sent whole (the user's words) or the option by its index
    /// with its words marked as the session's, the session's question after, marked and cut, saying so; nothing asked
    /// for a card this node doesn't hold, an option it doesn't have, words too long to show whole, or a stray field.
    @Test func anErrandActShowsTheSessionAndWhatIsSent() throws {
        let requests = requests(ApprovalVoiceTests.Person(.approved))
        let action = UUID().uuidString.lowercased()
        let word = NodeIds.code(action: action)
        let choice = errandCard(requests)
        let base: [String: NodeWire.Value] = ["card": .string(choice.id), "code": .string(choice.code), "version": .int(1)]
        #expect(try dialog(requests, "errand.answer", base.merging(["choice": .int(1)]) { $1 }, action: action).get()
            == "\(word) · answer the session Asker (repo) with option 1, its words “Wait”; it asks “Ship the parser now?”")
        #expect(try dialog(requests, "errand.decline", base, action: action).get()
            == "\(word) · decline the question of the session Asker (repo); it asks “Ship the parser now?”")
        #expect(try dialog(requests, "errand.mute", ["card": .string(choice.id), "code": .string(choice.code)], action: action).get()
            == "\(word) · mute the questions of the session Asker (repo) for 24 hours; it asks “Ship the parser now?”")
        #expect(dialog(requests, "errand.answer", base.merging(["choice": .int(5)]) { $1 }, action: action).failureWhy?.hasSuffix("nothing was asked") == true)
        let text = errandCard(requests, question: String(repeating: "Read all of this first. ", count: 20) + "Which name?", options: [])
        let words = try dialog(requests, "errand.answer", ["card": .string(text.id), "code": .string(text.code), "version": .int(1),
                                                           "text": .string("call it\n\u{1B}[2Jparse")], action: action).get()
        #expect(words.hasPrefix("\(word) · answer the session Asker (repo) with “call it ⏎ \u{FFFD}[2Jparse”; it asks “Read all of this first."), "\(words)")
        #expect(words.hasSuffix("…") && words.count <= Requests.approvalBudget && !words.contains("\u{1B}"), "\(words)")
        #expect(dialog(requests, "errand.answer", ["card": .string(text.id), "code": .string(text.code), "version": .int(1),
                                                    "text": .string(String(repeating: "x", count: 180))], action: action).failureWhy?.contains("too long to show whole") == true)
        #expect(dialog(requests, "errand.decline", ["card": .string("local:errand:nope"), "code": .string("ABCD")], action: action).failureWhy?.contains("no such errand card") == true)
        #expect(dialog(requests, "errand.mute", ["card": .string(choice.id), "code": .string(choice.code), "folder": .string("/")], action: action)
            .failureWhy?.contains("doesn't take") == true)
    }

    /// Before an errand act's dialog, its own check (`errandRefusal`), after the caller's: with errands off, refused
    /// and nobody asked; a caller that isn't the command line gets the caller's refusal, never the card's.
    @Test func anErrandActsCheckComesBeforeItsDialog() async throws {
        let person = ApprovalVoiceTests.Person(.approved)
        let requests = requests(person)
        let card = errandCard(requests)
        for kind in ["errand.answer", "errand.decline", "errand.mute"] {
            let off = await judge(requests, kind, ["card": .string(card.id), "code": .string(card.code), "version": .int(1), "choice": .int(0)]
                .filter { kind == "errand.answer" || $0.key != "choice" }).refused
            #expect(off?.error?.code == NodeWire.Code.off.rawValue, "\(kind): \(String(describing: off))")
        }
        let stranger = await judge(self.requests(person, commandLinePeer: false), "errand.decline",
                                   ["card": .string(card.id), "code": .string("ZZZZ"), "version": .int(1)]).refused
        #expect(stranger?.error?.message.contains("isn't the installed command line") == true, "\(String(describing: stranger))")
        #expect(person.asked.isEmpty, "\(person.asked)")
    }

    /// An errand act the errands' committed state says this action id did already (its reply lost, the command line
    /// sending it again, `NodeClient.send`): no second dialog (one action, one dialog); it goes on to its record, whose
    /// retry (`errandRetry`) judges its arguments and caller and tells it as done. Another action id on the closed card is
    /// refused by its check, with no dialog either.
    @Test func anErrandActDoneAlreadyIsNeverAskedForAgain() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        let card = try await world.filed(world.ask(asker), by: asker)
        let action = UUID().uuidString.lowercased()
        let args: [String: NodeWire.Value] = ["card": .string(card.id), "code": .string(card.code), "version": .int(1), "choice": .int(0)]
        let first = await world.socket("errand.answer", args, action: action)
        #expect(first?.ok == true, "\(String(describing: first))")
        let person = ApprovalVoiceTests.Person(.approved)
        let requests = world.requests
        requests.queue.sync {
            requests.approval = ApprovalVoice(authenticator: person, commandLine: Self.commandLine, coalition: ApprovalVoiceTests.nodeCoalition,
                                              runs: { token, code in code == Self.commandLine && token.pid == Self.pid }, hardened: { _ in true })
            requests.approvalLinkWelcomed = { true }
        }
        let again = await judge(requests, "errand.answer", args, action: action)
        #expect(again.done && again.refused == nil, "on to its record's retry: \(String(describing: again.refused))")
        let other = await judge(requests, "errand.answer", args)
        #expect(other.refused?.error?.code == NodeWire.Code.gone.rawValue, "\(String(describing: other.refused))")
        #expect(person.asked.isEmpty, "\(person.asked)")
    }

    /// `vibeswitcher status --ack` on the Mac (`journal.ack` to the node's server) has a dialog: the owner's report of
    /// 2026-12-08 ("'status --ack' in Terminal.app is refused: 'journal.ack has no dialog the Mac can show'"). It names,
    /// in whole words, exactly what it clears: the node's restart by its time (or that none stands), and what stays (each
    /// project's notice until a lead starts there); a stray field refuses it, as for every kind.
    @Test func anAckShowsWhatItMarksSeen() throws {
        let requests = requests(ApprovalVoiceTests.Person(.approved))
        let action = UUID().uuidString.lowercased()
        let word = NodeIds.code(action: action)
        #expect(try dialog(requests, "journal.ack", [:], action: action).get()
            == "\(word) · acknowledge `vibeswitcher status`: no node restart line stands now; recorded in the node's vault as yours")
        let at = Date(timeIntervalSince1970: 1_796_000_000)
        requests.queue.sync { requests.engine?.hostRestart = EngineState.Restart(at: at.timeIntervalSince1970, before: 1_795_000_000, gone: ["/Users/you/app", "/Users/you/web"]) }
        #expect(try dialog(requests, "journal.ack", [:], action: action).get()
            == "\(word) · clear the line of the node's restart at \(NodeWire.dateText(at)) from `vibeswitcher status`; recorded in the node's vault as yours; "
            + "each project's notice (2) stays until a lead starts there")
        #expect(dialog(requests, "journal.ack", ["card": .string("x")], action: action).failureWhy
            == "journal.ack carries a field it doesn't take (card): nothing was asked")
        #expect(dialog(requests, "journal.ack", [:], action: "not-a-uuid").failureWhy?.contains("has no action id") == true)
    }

    /// `journal.ack`'s act, called on `queue` as `voiced` calls it once recorded.
    private func ack(_ requests: Requests, action: String) async -> NodeWire.Reply? {
        let reply = Locked<NodeWire.Reply?>(nil)
        let request = NodeWire.Request(id: UUID().uuidString, kind: "journal.ack", args: [:], action: action)
        requests.queue.async { requests.journalAck(request) { answer in reply.mutate { $0 = answer } } }
        _ = await eventually(timeout: 60) { reply.value != nil }
        return reply.value
    }

    /// The restart line `status` prints from the server's `restart` (no journal to ask, as on the Mac).
    private func restartLine(_ requests: Requests) -> [String] {
        let restart = requests.queue.sync { requests.engine?.restartValue }
        return StatusCommand.restartLines(restart, ended: "how it ended isn't known", explained: nil, acknowledged: false)
    }

    /// A `journal.ack` approved at the Mac's dialog (the fake person, never Touch ID) clears `status`'s restart line: the
    /// server keeps the acknowledged restart's time, its `restart` says `acknowledged`, and the line is gone; a later
    /// restart shows again. A declined or unavailable dialog never reaches the act, and nothing is marked.
    @Test func anAckApprovedAtTheDialogClearsTheRestartLineUntilTheNextRestart() async throws {
        let at = Date(timeIntervalSince1970: 1_796_000_000)
        let restart = EngineState.Restart(at: at.timeIntervalSince1970, before: 1_795_000_000, gone: ["/Users/you/app"])
        for answer: Platform.Approval.Outcome in [.declined("cancelled at the Mac"), .unavailable("no session to show the dialog in")] {
            let person = ApprovalVoiceTests.Person(answer)
            let requests = requests(person)
            requests.queue.sync { requests.engine?.hostRestart = restart }
            let judged = await judge(requests, "journal.ack")
            #expect(judged.done && judged.refused?.error?.code == NodeWire.Code.voice.rawValue, "\(judged)")
            #expect(person.asked.count == 1)
            #expect(requests.queue.sync { requests.engine?.hostRestart?.acknowledged } == nil)
            #expect(restartLine(requests).count == 1)
        }

        let person = ApprovalVoiceTests.Person(.approved)
        let requests = requests(person)
        requests.queue.sync { requests.engine?.hostRestart = restart }
        #expect(requests.queue.sync { requests.engine?.restartValue["acknowledged"]?.bool } == false)
        #expect(restartLine(requests).count == 1 && restartLine(requests)[0].contains("vibeswitcher status --ack"), "\(restartLine(requests))")
        let action = UUID().uuidString.lowercased()
        let judged = await judge(requests, "journal.ack", action: action)
        #expect(judged.done && judged.refused == nil, "\(judged)")
        let asked = try #require(person.asked.first)
        #expect(asked.contains("clear the line of the node's restart at \(NodeWire.dateText(at)) from `vibeswitcher status`"), "\(asked)")
        let reply = try #require(await ack(requests, action: action))
        let result = try #require(try? (reply.result ?? .null).wire(WireKinds.JournalAck.Result.self), "\(reply)")
        #expect(result.recorded == "vault" && result.counts == true && result.said == JournalAck.clearedSaid(restartAt: at), "\(result)")
        #expect(requests.queue.sync { requests.engine?.hostRestart?.acknowledged } == at.timeIntervalSince1970)
        #expect(requests.queue.sync { requests.engine?.restartValue["acknowledged"]?.bool } == true)
        #expect(restartLine(requests).isEmpty, "\(restartLine(requests))")
        // The project's notice stays: it clears when a lead starts there, not by an ack.
        #expect(requests.queue.sync { requests.engine?.leadRestartNotices.count } == 1)

        // A later restart is a new one: not acknowledged, its line shown again.
        requests.queue.sync { requests.engine?.hostRestarted(at: at.timeIntervalSince1970 + 600, before: at.timeIntervalSince1970) }
        #expect(requests.queue.sync { requests.engine?.hostRestart?.acknowledged } == nil)
        #expect(requests.queue.sync { requests.engine?.restartValue["acknowledged"]?.bool } == false)
        #expect(restartLine(requests).count == 1)
    }

    /// Only the Mac's dialog counts, and only for the restart it named: an act whose action no dialog approved (no
    /// judgment, or a page's mark on it) marks nothing; a host restart that came while the dialog was open isn't the one
    /// approved, so nothing is marked and the reply says to ack again; an approval is taken once. Under any other rule (a
    /// typed code) the ack marks nothing either (`GuardedKindsTests`). With no restart standing, an approved ack says so.
    @Test func onlyTheRestartTheDialogNamedIsAcknowledged() async throws {
        let requests = requests(ApprovalVoiceTests.Person(.approved))
        let first = Date(timeIntervalSince1970: 1_796_000_000)
        requests.queue.sync { requests.engine?.hostRestart = EngineState.Restart(at: first.timeIntervalSince1970, before: 1_795_000_000, gone: []) }
        let counts = { (reply: NodeWire.Reply) in (try? (reply.result ?? .null).wire(WireKinds.JournalAck.Result.self)) }
        // No dialog approved this action: nothing marked.
        let unasked = try #require(await ack(requests, action: UUID().uuidString.lowercased()))
        #expect(counts(unasked)?.counts == false && counts(unasked)?.said == JournalAck.serverSaid, "\(unasked)")
        // Approved, then marked from a page: nothing marked.
        let paged = UUID().uuidString.lowercased()
        #expect(await judge(requests, "journal.ack", action: paged).refused == nil)
        requests.queue.sync { requests.pageMarks[paged] = "a page" }
        let fromPage = try #require(await ack(requests, action: paged))
        #expect(counts(fromPage)?.counts == false, "\(fromPage)")
        requests.queue.sync { requests.pageMarks[paged] = nil }
        #expect(requests.queue.sync { requests.engine?.hostRestart?.acknowledged } == nil)

        // Approved for the first restart; the host restarts again before the act: the new one isn't marked.
        let raced = UUID().uuidString.lowercased()
        #expect(await judge(requests, "journal.ack", action: raced).refused == nil)
        requests.queue.sync { requests.engine?.hostRestarted(at: first.timeIntervalSince1970 + 600, before: first.timeIntervalSince1970) }
        let changed = try #require(await ack(requests, action: raced))
        #expect(counts(changed)?.counts == false && counts(changed)?.said == JournalAck.restartChangedSaid, "\(changed)")
        #expect(requests.queue.sync { requests.engine?.hostRestart?.acknowledged } == nil)
        #expect(restartLine(requests).count == 1)
        // The approval was taken: the same action's act again marks nothing.
        let again = try #require(await ack(requests, action: raced))
        #expect(counts(again)?.counts == false && counts(again)?.said == JournalAck.serverSaid, "\(again)")

        // The dialog said no restart stood, and one came before the act: nothing marked either.
        requests.queue.sync { requests.engine?.hostRestart = nil }
        let none = UUID().uuidString.lowercased()
        #expect(await judge(requests, "journal.ack", action: none).refused == nil)
        let reply = try #require(await ack(requests, action: none))
        #expect(counts(reply)?.counts == true && counts(reply)?.said == JournalAck.clearedSaid(restartAt: nil), "\(reply)")
        let late = UUID().uuidString.lowercased()
        #expect(await judge(requests, "journal.ack", action: late).refused == nil)
        requests.queue.sync { requests.engine?.hostRestart = EngineState.Restart(at: first.timeIntervalSince1970 + 1200, before: first.timeIntervalSince1970, gone: []) }
        let came = try #require(await ack(requests, action: late))
        #expect(counts(came)?.counts == false && counts(came)?.said == JournalAck.restartChangedSaid, "\(came)")
        #expect(requests.queue.sync { requests.engine?.hostRestart?.acknowledged } == nil)
    }

    /// Every state change in the user's voice either has the Mac's dialog or is pinned here with why it has none: a kind
    /// added without one fails this list instead of being refused on the Mac ("has no dialog the Mac can show"), as
    /// web.confirm was.
    @Test func everyUserStateChangeHasADialogOrAPinnedReason() throws {
        let requests = requests(ApprovalVoiceTests.Person(.approved))
        let action = UUID().uuidString.lowercased()
        let kinds = KindSpec.all.filter { $0.sender == .user && $0.changesState }.map(\.name)
        // Probed with no arguments: a kind with a dialog refuses for a missing argument or shows one; one without says so.
        let none = kinds.filter { kind in
            dialog(requests, kind, [:], action: action).failureWhy == "\(kind) has no dialog the Mac can show"
        }
        #expect(Set(none) == Set(Self.noMacDialog.keys), "kinds with no dialog: \(none.sorted())")
        #expect(Set(kinds).subtracting(none) == Self.macDialog, "kinds with a dialog: \(Set(kinds).subtracting(none).sorted())")
        // `lead`'s second dialog, the Mac's `lead --init` (`firstCommit`, LeadInitApprovalTests): its plan, never the plain
        // lead's words, and nothing to ask without the plan read first.
        let args: [String: NodeWire.Value] = ["folder": .string("/Users/you/app"), "firstCommit": .string(String(repeating: "a", count: 64))]
        #expect(dialog(requests, "lead", args, action: action).failureWhy == "the first commit's plan wasn't read before the dialog: nothing was asked")
        let plan = LeadInit.Plan(folder: "/Users/you/app", branch: "main", files: ["a.txt"], leftOut: [], addsGitignore: false,
                                 identity: .init(name: "The User", email: "user@example.invalid"), device: 1, inode: 1, fingerprints: [:])
        let shown = requests.queue.sync { requests.approvalCard(NodeWire.Request(id: "d", kind: "lead", args: args, action: action), firstCommit: plan) }
        #expect((try? shown.get()).map { "\($0)" }?.contains("make a git repository in /Users/you/app with a first commit of") == true, "\(shown)")
    }

    /// The user's state changes the Mac's dialog shows.
    static let macDialog: Set<String> = [
        "stop", "lead", "lead.end", "project.new", "answer", "answer.replace", "hold", "config.accept", "base.accept", "base.keep",
        "hooks.install", "hooks.remove", "build.switch", "build.seal", "build.pending", "build.installed", "web.open", "web.revoke", "web.passkey.add", "web.passkey.forget",
        "web.confirm", "web.typing.on", "tell", "tell.retract", "send", "session.new", "session.end", "session.reply", "set", "push",
        "push.decline", "session.reopen", "readers.close", "prompt-audit", "session.rename", "session.pause", "session.resume",
        "session.close-shells", "presets.edit", "approve", "plugin.on", "plugin.off", "plugin.add", "plugin.remove", "errand.answer",
        "errand.decline", "errand.mute", "window.pair", "journal.ack",
    ]

    /// The user's state changes with no Mac dialog, and why: each is refused on the Mac before anything is asked (a page's
    /// act never asks the dialog, `pageVoice`, so only the command line's are). The macOS design keeps the server's dialog
    /// for every state change the command line sends; these wait, deliberately, for their own.
    static let noMacDialog: [String: String] = [
        "update": "a guarded change: its dialog is the device-keys design's slices 14–15's (GuardedKindsTests)",
        "claude.autoupdate": "a guarded change: its dialog is the device-keys design's slices 14–15's (GuardedKindsTests)",
    ]
}

private extension Result where Failure == Requests.ApprovalTextRefusal {
    var failureWhy: String? { if case .failure(let refusal) = self { return refusal.why } else { return nil } }
}
