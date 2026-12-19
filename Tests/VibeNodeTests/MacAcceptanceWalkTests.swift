import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// The Mac acceptance walk (v2 readiness B7, REPORT-v2-readiness.md §4): the core of the bar's lines B01 to B30 on a
/// scratch node run by this Mac's launchd (`MacWalkNode`), as `NodeAcceptanceTests` walks them on Linux, which the Mac
/// can't run (a scratch host there has no connector, `NodeTraits.linuxOnly`). Each case is one bar line, named by it,
/// and prints it (`MacWalk.line`) for `v2-ready.sh --mac`.
///
/// Each case does the line twice:
/// 1. **For real** on the launchd node: each request the command line sends, sent from a process on a pty of its own
///    (`MacWalkNode.wire`: the built command line refuses every scratch node on the Mac before sending), to the built
///    host and its Hardened Runtime server child, with `FakeClaude` for every agent. That node's server is a scratch
///    server, under the weaker rule. A line whose action the node must record first, which a scratch launchd node can't
///    (`aScratchLaunchdNodeRecordsAUsersAction`), prints "not walkable" with the server's refusal and walks only 2.
/// 2. **The dialog the user's node puts up for that step**, through the Mac rule's seam (`MacRuleSeam`): the same kind,
///    its arguments encoded as the command line encodes them, judged by the server's own `Requests` on the Mac's rule
///    with a fake person. A real dialog (LocalAuthentication) can't be shown in a test (`ApprovalLintTests`), and no
///    scratch server can take the Mac's rule on this build: so this half says what the user would be asked, or that
///    the request is refused there before anything is asked.
///
/// The real half is checked before the seam's, and neither `#require`s the other: a line whose dialog is missing still
/// shows that its flow works. Never the user's node, LaunchAgents, app, Keychain or sessions; no `.app` folder is made.
@Suite(.serialized, .enabled(if: Platform.CodeIdentity.isAvailable, "the Mac's launchd; Linux's walk is NodeAcceptanceTests"),
       .timeLimit(.minutes(15)))
struct MacAcceptanceWalkTests {
    private let scratch = Scratch()

    // MARK: Sessions

    @Test("B01: status lists the node, its host under launchd, its server, the sessions and the cards")
    func b01Status() async throws {
        MacWalk.line("B01", "sees every session and what needs them: status", seam: "status is a read, answered with no dialog")
        let node = try await MacWalkNode(scratch)
        defer { node.stop() }
        let asked = try await node.wire("status", nil)
        let status = try #require(asked.reply?.result?.object, "\(asked.shown)\n\(node.said)")
        for field in ["node", "server", "host", "sessions", "leads", "cards"] { #expect(status[field] != nil, "\(field): \(status.keys.sorted())") }
        // The server's build as it reads it (`--node-root`'s build-info): on the Mac's scratch node it says "unknown" (a
        // finding of the walk's, not a line of the bar's), so only that it says one.
        #expect(status["server"]?["commit"]?.string?.isEmpty == false, "\(String(describing: status["server"]))")
        // The host status names is the launchd job's process.
        let job = try #require(node.printed()?.pid, "the scratch job isn't running: \(node.said)")
        #expect(status["host"]?["pid"]?.int == Int(job), "launchd's pid \(job): \(String(describing: status["host"]))")
        // None of its host's: it has started none. Those it lists besides (`hosted: false`) are the user's own Terminal
        // sessions, which a scratch node's server lists on the Mac (a finding: on Linux it lists only its host's); the
        // walk never names one (`MacWalkNode.refuseUnstarted`).
        let listed = status["sessions"]?.array ?? []
        #expect(!listed.contains { $0["hosted"]?.bool == true }, "\(listed.count) listed")
        let others = listed.filter { $0["hosted"]?.bool != true }.count
        if others > 0 { print("mac-walk finding: this scratch node's status lists \(others) session(s) its host didn't start (the user's own)") }

        let seam = try MacRuleSeam(scratch)
        let judged = await seam.judge("status", nil)
        #expect(judged.refused == nil && judged.asked == nil, "\(judged)")
    }

    @Test("B04: new starts a Claude session in a folder, listed in status")
    func b04New() async throws {
        MacWalk.line("B04", "starts a session: new FOLDER", seam: "session.new asks “start a session for you: CODE · start “claude” in FOLDER”")
        let node = try await MacWalkNode(scratch)
        defer { node.stop() }
        let folder = node.root.appendingPathComponent("work")
        switch try await node.recordProbe() {
        case .records:
            let (session, _) = try await Self.newClaude(node, folder: folder)
            #expect(session.cwd == folder.path || session.cwd == folder.resolvingSymlinksInPath().path, "\(session.cwd)")
        case let probe:
            MacWalk.notWalkable("B04", probe.description)
        }

        let seam = try MacRuleSeam(scratch)
        let judged = await seam.judge(WireKinds.SessionNew.self, .init(folder: folder.path, agent: "claude"))
        #expect(judged.refused == nil, "the Mac refuses it: \(judged.refused ?? "")")
        #expect(judged.asked?.contains("start “claude” in work") == true, "\(String(describing: judged.asked))")
    }

    // MARK: Chat, sending and answering

    @Test("B10: send types a message into the session, and the agent takes it")
    func b10Send() async throws {
        MacWalk.line("B10", "sends a message: send SESSION TEXT", seam: "send asks “type into SESSION: “TEXT””")
        let node = try await MacWalkNode(scratch)
        defer { node.stop() }
        var id = NodeIds.session(host: UUID())
        switch try await node.recordProbe() {
        case .records:
            let (session, files) = try await Self.newClaude(node)
            id = NodeIds.session(host: session.id)
            let sent = try await node.change(WireKinds.Send.self, .init(session: id, text: "say hello in three words"))
            #expect(sent.reply?.ok == true, "\(sent.shown)\n\(node.said)")
            _ = try await EngineEndToEndTests.prompt(files) { $0 == "say hello in three words" }
        case let probe:
            MacWalk.notWalkable("B10", probe.description)
        }

        let seam = try MacRuleSeam(scratch)
        let judged = await seam.judge(WireKinds.Send.self, .init(session: id, text: "say hello in three words"))
        #expect(judged.refused == nil, "the Mac refuses it: \(judged.refused ?? "")")
        #expect(judged.asked?.contains("type into") == true && judged.asked?.contains("“say hello in three words”") == true, "\(String(describing: judged.asked))")
    }

    @Test("B11: a session's folder-trust prompt shows as its prompt, and reply answers it")
    func b11Reply() async throws {
        MacWalk.line("B11", "answers a session's own prompt: reply SESSION CHOICE", seam: "session.reply asks “answer SESSION's question with option N”")
        let node = try await MacWalkNode(scratch)
        defer { node.stop() }
        var args = WireKinds.SessionReply.Args(session: NodeIds.session(host: UUID()), choice: 2, question: "Do you trust the files in this folder?",
                                               options: ["Yes, I trust this folder", "No, exit"])
        switch try await node.recordProbe() {
        case .records:
            let (session, files) = try await Self.newClaude(node)
            let id = NodeIds.session(host: session.id)
            try EngineEndToEndTests.tell(files, ["op": "trust"])
            var prompt: NodeWire.Value?
            try #require(await node.eventuallyStatus { status in
                prompt = Self.listed(status, id)?["prompt"]
                return (prompt?["options"]?.array ?? []).contains { $0.string?.contains("Yes, I trust this folder") == true }
            }, "\(node.said)")
            args = WireKinds.SessionReply.Args(session: id, choice: 2, question: prompt?["question"]?.string,
                                                   options: prompt?["options"]?.array?.compactMap(\.string))
            let trusted = try await node.change(WireKinds.SessionReply.self, args)
            #expect(trusted.reply?.ok == true && trusted.reply?.result?["choice"]?.int == 2, "\(trusted.shown)\n\(node.said)")
            #expect(await eventually(timeout: 60) { EngineEndToEndTests.state(files)["trusted"] as? Bool == true }, "\(EngineEndToEndTests.state(files))")
        case let probe:
            MacWalk.notWalkable("B11", probe.description)
        }

        let seam = try MacRuleSeam(scratch)
        let judged = await seam.judge(WireKinds.SessionReply.self, args)
        #expect(judged.refused == nil, "the Mac refuses it: \(judged.refused ?? "")")
        #expect(judged.asked?.contains("question with option 2") == true, "\(String(describing: judged.asked))")
    }

    // MARK: The lead and the board

    @Test("B17: lead with a goal starts the project's lead, which gets the goal")
    func b17LeadWithAGoal() async throws {
        MacWalk.line("B17", "starts a project lead with a goal: lead FOLDER --goal TEXT", seam: "lead asks “start a lead in PROJECT with the goal “GOAL””")
        let node = try await MacWalkNode(scratch, holdFirstLook: true)
        defer { node.stop() }
        let repo = try await Self.repository(node)
        let goal = "add a subtract function with a test"
        switch try await node.recordProbe() {
        case .records:
            let lead = try await Self.startLead(node, repo, goal: goal)
            #expect((EngineEndToEndTests.state(lead.tools)["prompt"] as? String)?.contains(goal) == true, "\(EngineEndToEndTests.state(lead.tools))")
            #expect(await node.eventuallyStatus { ($0["leads"]?.array ?? []).contains { $0["root"]?.string == repo.path } }, "\(node.said)")
        case let probe:
            MacWalk.notWalkable("B17", probe.description)
        }

        let seam = try MacRuleSeam(scratch)
        let judged = await seam.judge(WireKinds.Lead.self, Self.leadArgs(repo, goal: goal))
        #expect(judged.refused == nil, "the Mac refuses it: \(judged.refused ?? "")")
        #expect(judged.asked?.contains("start a lead in") == true && judged.asked?.contains("with the goal “\(goal)”") == true, "\(String(describing: judged.asked))")
    }

    @Test("B20: tell reaches the running lead as the user's")
    func b20Tell() async throws {
        MacWalk.line("B20", "messages the lead: tell FOLDER TEXT", seam: "tell asks “tell the lead of PROJECT: “TEXT””")
        let node = try await MacWalkNode(scratch, holdFirstLook: true)
        defer { node.stop() }
        let repo = try await Self.repository(node)
        switch try await node.recordProbe() {
        case .records:
            let lead = try await Self.startLead(node, repo, goal: "ship it")
            let told = try await node.change(WireKinds.Tell.self, .init(folder: repo.path, text: "Keep the tests fast"))
            #expect(told.reply?.ok == true, "\(told.shown)\n\(node.said)")
            let took = try await EngineEndToEndTests.prompt(lead.tools) { $0.hasSuffix("Keep the tests fast") }
            #expect(!took.hasPrefix(LeadDelivery.prefix), "as the user's: \(took)")
        case let probe:
            MacWalk.notWalkable("B20", probe.description)
        }

        let seam = try MacRuleSeam(scratch)
        let judged = await seam.judge(WireKinds.Tell.self, .init(folder: repo.path, text: "Keep the tests fast"))
        #expect(judged.refused == nil, "the Mac refuses it: \(judged.refused ?? "")")
        #expect(judged.asked?.contains("tell the lead of") == true && judged.asked?.contains("“Keep the tests fast”") == true, "\(String(describing: judged.asked))")
    }

    @Test("B21: the lead's question is a card, and answer reaches the lead as the user's")
    func b21Answer() async throws {
        MacWalk.line("B21", "answers the lead's question: answer CARD TEXT", seam: "answer asks “answer “TEXT” in PROJECT; the lead asks …”")
        let node = try await MacWalkNode(scratch, holdFirstLook: true)
        defer { node.stop() }
        let repo = try await Self.repository(node)
        let question = "Name it subtract or minus?"
        switch try await node.recordProbe() {
        case .records:
            let lead = try await Self.startLead(node, repo, goal: "add a subtract function with a test")
            try lead.tools.call("ask_user", ["question": question, "options": ["subtract", "minus"]])
            let card = try await node.card(question: question)
            let answered = try await node.change(WireKinds.Answer.self, .init(card: card.id, code: NodeIds.code(card: card.id), text: "minus", version: card.version))
            #expect(answered.reply?.ok == true, "\(answered.shown)\n\(node.said)")
            let typed = try await EngineEndToEndTests.prompt(lead.tools) { $0.hasSuffix("minus") }
            #expect(!typed.hasPrefix(LeadDelivery.prefix), "as the user's: \(typed)")
        case let probe:
            MacWalk.notWalkable("B21", probe.description)
        }

        let seam = try MacRuleSeam(scratch)
        var shown = CardStore.Card(root: repo.path, kind: .question)
        shown.question = LeadQuestion(id: "q-walk", text: question, options: ["subtract", "minus"])
        seam.put(shown)
        let judged = await seam.judge(WireKinds.Answer.self, .init(card: shown.id, code: shown.code, text: "minus", version: 1))
        #expect(judged.refused == nil, "the Mac refuses it: \(judged.refused ?? "")")
        #expect(judged.asked?.contains("answer “minus” in") == true && judged.asked?.contains(question) == true, "\(String(describing: judged.asked))")
    }

    @Test("B22: an approval card's answer approves the commit it names")
    func b22ApprovalCard() async throws {
        MacWalk.line("B22", "approves a sensitive merge: answer CARD Approve", seam: "answer asks “answer “Approve …” to merging COMMIT (task T) in PROJECT”")
        let node = try await MacWalkNode(scratch, holdFirstLook: true)
        defer { node.stop() }
        let repo = try await Self.repository(node)
        let commit = try await scratchGit(repo.path, ["rev-parse", "HEAD"])
        let approval = LeadWorkflow.approval(of: commit)
        let asking = "Merge write-the-parser at \(commit.prefix(8))?"
        switch try await node.recordProbe() {
        case .records:
            let lead = try await Self.startLead(node, repo, goal: "ship the parser")
            // The lead's ask with the approval's word, as A15 asks it; the audit and the merge gate before it are
            // NodeAcceptanceTests.a15ApprovalCard's (Linux).
            try lead.tools.call("ask_user", ["question": asking, "options": [approval, "Not yet"], "priority": "blocking"])
            let card = try await node.card(question: asking)
            let answered = try await node.change(WireKinds.Answer.self, .init(card: card.id, code: NodeIds.code(card: card.id), text: approval, version: card.version))
            #expect(answered.reply?.ok == true, "\(answered.shown)\n\(node.said)")
            _ = try await EngineEndToEndTests.prompt(lead.tools) { $0.hasSuffix(approval) }
        case let probe:
            MacWalk.notWalkable("B22", probe.description)
        }

        let seam = try MacRuleSeam(scratch)
        var held = CardStore.Card(root: repo.path, kind: .approval)
        held.question = LeadQuestion(id: "q-approve", text: asking, options: [approval, "Not yet"])
        held.approval = .init(commit: commit, tasks: ["write-the-parser"])
        seam.put(held)
        let judged = await seam.judge(WireKinds.Answer.self, .init(card: held.id, code: held.code, text: approval, version: 1))
        #expect(judged.refused == nil, "the Mac refuses it: \(judged.refused ?? "")")
        #expect(judged.asked?.contains("to merging \(commit.prefix(12)) (task write-the-parser)") == true, "\(String(describing: judged.asked))")
    }

    @Test("B23: the lead's push request is pushed by push, the remote shown without credentials")
    func b23Push() async throws {
        MacWalk.line("B23", "clicks Push on a push request: push FOLDER", seam: "push asks “push BRANCH at COMMIT (N commits) to REMOTE for PROJECT”")
        let node = try await MacWalkNode(scratch, holdFirstLook: true)
        defer { node.stop() }
        let repo = try await Self.repository(node)
        var request: String?
        switch try await node.recordProbe() {
        case .records:
            let origin = node.root.appendingPathComponent("origin.git").path
            for arguments in [["init", "-q", "--bare", "-b", "main", origin], ["-C", repo.path, "remote", "add", "origin", origin],
                              ["-C", repo.path, "push", "-q", "origin", "main"]] {
                _ = try await scratchGit(repo.path, arguments)
            }
            let lead = try await Self.startLead(node, repo, goal: "ship it")
            let first = try await scratchGit(repo.path, ["rev-parse", "HEAD"])
            let commit = try await NodeAcceptanceTests.commitOnMain(repo, "Second")
            try await node.acceptBase(repo, from: first)
            let fetched = try await ScratchRunTests.reply(lead.tools, try ScratchRunTests.send(lead.tools, "fetch_remote", [:]))
            #expect(!fetched.contains("Refused"), "\(fetched)")
            let asked = try await ScratchRunTests.reply(lead.tools, try ScratchRunTests.send(lead.tools, "push_remote", [:]))
            #expect(asked.lowercased().contains("push request"), "\(asked)")
            try #require(await node.eventuallyStatus { status in
                request = (status["leads"]?.array ?? []).compactMap { $0["push"]?["id"]?.string }.first
                return request != nil
            }, "\(asked)\n\(node.said)")
            let pushed = try await node.change(WireKinds.Push.self, .init(folder: repo.path, request: request))
            #expect(pushed.reply?.ok == true && pushed.reply?.result?["ok"]?.bool == true, "\(pushed.shown)\n\(node.said)")
            let said = pushed.reply?.result?["said"]?.string ?? ""
            #expect(said.contains(origin) && !said.contains("@"), "the remote shown, no credentials: \(said)")
            #expect(Git.run(["--git-dir", origin, "rev-parse", "refs/heads/main"], in: repo.path).output == commit)
        case let probe:
            MacWalk.notWalkable("B23", probe.description)
        }

        let seam = try MacRuleSeam(scratch)
        let judged = await seam.judge(WireKinds.Push.self, .init(folder: repo.path, request: request))
        #expect(judged.refused == nil, "the Mac refuses it: \(judged.refused ?? "")")
        #expect(judged.asked?.contains("push ") == true && judged.asked?.contains(repo.lastPathComponent) == true, "\(String(describing: judged.asked))")
    }

    @Test("B26: approve lists the held config as one batch, and one code accepts it")
    func b26Approve() async throws {
        MacWalk.line("B26", "approves in one batch: approve", seam: "approve asks “accept N held config cards …”")
        let node = try await MacWalkNode(scratch, holdFirstLook: true)
        defer { node.stop() }
        switch try await node.recordProbe() {
        case .records:
            // The home's first accept is the user's own step (it records the guard rails); a change since goes in the batch.
            try await node.acceptConfig(node.home)
            let settings = node.home.appendingPathComponent(".claude/settings.json")
            try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
            try #"{"env":{"WALK":"1"}}"#.write(to: settings, atomically: true, encoding: .utf8)
            let listed = try await node.wire("approve.list", ["only": .array([.string("config")])])
            let batch = try #require(listed.reply?.result?["batch"]?.string, "no batch: \(listed.shown)\n\(node.said)")
            let code = try #require(listed.reply?.result?["code"]?.string, "\(listed.shown)")
            #expect(listed.reply?.result?["items"]?.array?.count == 1, "\(listed.shown)")
            let approved = try await node.change(WireKinds.Approve.self, .init(batch: batch, code: code))
            #expect(approved.reply?.ok == true && approved.reply?.result?["done"]?.array?.count == 1, "\(approved.shown)\n\(node.said)")
            let again = try await node.wire("approve.list", ["only": .array([.string("config")])])
            #expect((again.reply?.result?["items"]?.array ?? []).isEmpty, "\(again.shown)")
        case let probe:
            MacWalk.notWalkable("B26", probe.description)
        }

        let seam = try MacRuleSeam(scratch)
        let item = Requests.ApproveItem(kind: "config.accept", args: ["card": .string("local:card:walk")], subject: "your home folder's config", card: nil)
        let shown = Requests.ApproveBatch(id: UUID().uuidString.lowercased(), items: [item], at: Platform.Clock.steadyDate())
        seam.list(shown)
        let judged = await seam.judge(WireKinds.Approve.self, .init(batch: shown.id, code: "WALK"))
        #expect(judged.refused == nil, "the Mac refuses it: \(judged.refused ?? "")")
        #expect(judged.asked?.contains("1 held config card") == true, "\(String(describing: judged.asked))")
    }

    // MARK: The record

    /// What every recorded line (B04, B10, B11, B17, B20, B21, B22, B23, B26) stands on: the user's action recorded by
    /// the node before it is done. Red on d9b8c0bc: a Mac host keeps that record (`vaultV2`) only as a checked node's
    /// (`HostServer.isMacNodeHost`, behind `MacRecordKey.isCheckedMacNode`, off), which a scratch host never is, so a
    /// scratch launchd node refuses every one of them ("not recorded in the host's vault"), and those lines print
    /// "not walkable" and walk only their dialog.
    @Test("B04-B26: a scratch launchd node records a user's action (what every recorded line needs)")
    func aScratchLaunchdNodeRecordsAUsersAction() async throws {
        MacWalk.line("B04-B26", "a user's action recorded before it is done", seam: "none: the record is the host's")
        let node = try await MacWalkNode(scratch)
        defer { node.stop() }
        let probe = try await node.recordProbe()
        switch probe {
        case .underARunner:
            MacWalk.notWalkable("B04-B26", probe.description)
        case .unrecognised:
            Issue.record("\(probe)")
        case .records, .noRecord:
            // Red on d9b8c0bc; a failure the day a scratch Mac host keeps the record (the walk's real halves then run).
            withKnownIssue("finding: a scratch Mac host keeps no record of the user's actions (vaultV2 only for a checked node host, HostServer.isMacNodeHost; the checked start is off, MacRecordKey.isCheckedMacNode)") {
                #expect(probe == .records, "\(probe)")
            }
        }
    }

    // MARK: The page's pairing

    @Test("B14: the loopback page pairs, and its pairing is confirmed from the terminal")
    func b14PageConfirm() async throws {
        MacWalk.line("B14", "watches a session's terminal on the loopback page whose pairing was confirmed: web, then its confirm",
                     seam: "web.confirm asks “confirm a web page's pairing …”")
        let node = try await MacWalkNode(scratch, hostArguments: LiveScratch.webArguments)
        defer { node.stop() }
        let client = try node.client()
        let opened = try #require(WireClient.reply(client.request("web.open")), "no reply to web.open: \(node.said)")
        let url = try #require(opened.result?["url"]?.string, "\(opened)")
        let port = try #require(url.split(separator: ":").last.flatMap { UInt16($0.prefix { $0.isNumber }) }, "\(url)")
        let code = try #require(url.components(separatedBy: "#pair=").last, "\(url)")
        let page = try await LivePage.dialed(port: port)
        _ = try page.send("auth", ["pair": .string(code), "client": .string("walk")])
        let hello = try #require(try await page.next())
        #expect(hello["kind"]?.string == "hello", "\(hello)")
        let id = PagePairing.codeID(digest: WebTokens.digest(code))
        let pairing = try #require(WireClient.reply(client.request("web.pairing", args: ["code": .string(id)], action: nil)), "\(node.said)")
        let phrase = try #require(pairing.result?["phrase"]?.string, "the page hasn't taken the code: \(pairing)")
        let confirmed = try #require(WireClient.reply(client.request("web.confirm", args: ["code": .string(id), "phrase": .string(phrase)])), "\(node.said)")
        #expect(confirmed.ok, "\(confirmed)")

        // The user's node: the terminal's confirm is a state change the Mac's rule must show a dialog for.
        let seam = try MacRuleSeam(scratch)
        let judged = await seam.judge(WireKinds.WebConfirm.self, .init(code: id, phrase: phrase))
        // Red on d9b8c0bc, which had no dialog for it (4c5a386c9 made it).
        #expect(judged.refused == nil, "the Mac refuses the page's confirm: \(judged.refused ?? "")")
        #expect(judged.asked != nil, "no dialog was asked")
    }

    // MARK: The switch

    @Test("B44: a switch hands the launchd node over to another build in place, and the plist follows it")
    func b44Switch() async throws {
        MacWalk.line("B44", "switches builds in place, the host kept: switch COMMIT (sessions kept is not walkable here: a session needs session.new, which a scratch launchd node refuses)", seam: "build.switch asks “switch the node to build COMMIT”")
        let stand = try ScratchSwitch(scratch)
        defer { stand.tearDown() }
        let start = await offPool { stand.agent.start(stand.jobA, build: stand.a, folder: stand.folderA) }
        if try MacWalk.started("B44", start, on: .this) {
            let pid = try #require(stand.printed()?.pid, "no pid: \(stand.log)")
            stand.loaded.append(pid)
            #expect(await stand.handOver(to: stand.folderB + "/bin/" + BuildInfo.host) == .ok, "\(stand.log)")
            #expect(await eventually { stand.hostRuns(stand.b.host) }, "the host never ran B: \(stand.log)")
            #expect(stand.printed()?.pid == pid, "the switch changed the job's pid")
            let rewritten = await offPool { stand.agent.switched(to: stand.b, folder: stand.folderB) }
            #expect((try? rewritten.get())?.contains(stand.b.commit) == true, "\(rewritten)")
            let status = await offPool { stand.agent.status() }
            #expect((try? status.get())?.contains("build \(stand.b.commit)") == true, "\(status)")
            _ = await offPool { stand.agent.stop() }
        }

        let seam = try MacRuleSeam(scratch)
        seam.requests.switchHeld = { nil }
        let judged = await seam.judge(WireKinds.BuildSwitch.self, .init(commit: stand.b.commit))
        #expect(judged.refused == nil, "the Mac refuses it: \(judged.refused ?? "")")
        #expect(judged.asked?.contains("switch the node to build \(stand.b.commit.prefix(12))") == true, "\(String(describing: judged.asked))")
    }

    // MARK: Every dialog

    /// Every state change of the user's voice (each `.user` kind that changes state) has a dialog on the Mac: one
    /// without is refused there for good ("KIND has no dialog the Mac can show"), whatever the user does.
    @Test("B04-B26: every state change the user's voice makes has a dialog the Mac can show")
    func everyUsersStateChangeHasAMacDialog() async throws {
        MacWalk.line("B04-B26", "every state change of the user's (command line or acting page)", seam: "no kind refused for want of a dialog")
        let seam = try MacRuleSeam(scratch)
        let kinds = KindSpec.all.filter { $0.sender == .user && $0.changesState }.map(\.name).sorted()
        #expect(kinds.count > 20, "\(kinds)")
        let missing = kinds.filter { kind in
            let request = NodeWire.Request(id: "walk", kind: kind, args: [:], action: UUID().uuidString.lowercased())
            guard case .failure(let refusal) = seam.requests.queue.sync(execute: { seam.requests.approvalCard(request) }) else { return false }
            return refusal.why.hasSuffix("has no dialog the Mac can show")
        }
        // A kind newly without a dialog fails outright; the nine d9b8c0bc lacks are a known issue, a failure the day every
        // one of them has its dialog (journal.ack has had its own since the owner's report of 2026-12-08).
        let known: Set<String> = ["answer.replace", "claude.autoupdate", "errand.answer", "errand.decline", "errand.mute",
                                  "update", "web.confirm", "web.passkey.add", "web.passkey.forget"]
        #expect(Set(missing).isSubset(of: known), "newly without a Mac dialog: \(Set(missing).subtracting(known).sorted())")
        withKnownIssue("finding: user state changes with no dialog the Mac can show (ApprovalCard.approvalParts): \(known.sorted().joined(separator: ", "))") {
            #expect(missing.isEmpty, "no dialog on the Mac for \(missing.count): \(missing.joined(separator: ", "))")
        }
    }

    // MARK: The walk's own guard

    /// The walk names no session it didn't start: a scratch node's `status` lists the user's own Terminal sessions on
    /// the Mac, and a request naming one of them is refused before it is sent (`MacWalkNode.refuseUnstarted`).
    @Test("the walk refuses to name a session it didn't start")
    func theWalkNamesOnlyItsOwnSessions() throws {
        let own = NodeIds.session(host: UUID()), users = "local:ttys003"
        for (key, value) in [("session", NodeWire.Value.string(users)), ("terminal", .string(users)), ("sessions", .array([.string(own), .string(users)]))] {
            #expect(throws: HostCall.Failure.self) { try MacWalkNode.refuseUnstarted("send", [key: value], created: [own]) }
        }
        try MacWalkNode.refuseUnstarted("send", ["session": .string(own), "text": .string("hi")], created: [own])
        try MacWalkNode.refuseUnstarted("status", nil, created: [])
    }

    // MARK: The lines

    /// Each of the bar's lines B01 to B30, walked here (its case) or why not; printed, for `v2-ready.sh --mac`.
    @Test("B01-B30: the walk's lines")
    func theWalksLines() {
        for (id, said) in Self.lines { print("mac-walk \(id) \(said)") }
        let walked = Set(Self.lines.filter { $0.1.hasPrefix("walked: ") }.map(\.0))
        #expect(walked == ["B01", "B14", "B44"], "\(walked.sorted())")
        let dialogs = Set(Self.lines.filter { $0.1.hasPrefix("not walkable yet: ") }.map(\.0))
        #expect(dialogs == ["B04", "B10", "B11", "B17", "B20", "B21", "B22", "B23", "B26"], "\(dialogs.sorted())")
    }

    static let lines: [(String, String)] = [
        ("B01", "walked: MacAcceptanceWalkTests/b01Status"),
        ("B02", "not walked here: the page's keys (the page's own keys.test.mjs), no node step"),
        ("B03", "not walked here: the page's palette, no node step"),
        ("B04", "not walkable yet: its action is refused on a scratch launchd node, which keeps no record of the user's actions (aScratchLaunchdNodeRecordsAUsersAction); MacAcceptanceWalkTests/b04New walks its dialog through the approval seam, and its real half once a scratch host keeps the record"),
        ("B05", "outside the walk's core: end, pause, rename (NodeAcceptanceTests.a8RenamePauseEnd, Linux)"),
        ("B06", "outside the walk's core: resume, reopen (NodeAcceptanceTests.a9Resume, a20, a33, Linux)"),
        ("B07", "outside the walk's core: inspector, stats, brief (NodeAcceptanceTests.a27Brief, a28Stats, Linux)"),
        ("B08", "not walked here: the page's chat reading (ScratchNodeTests.aPageFollowsASessionsChat, Linux)"),
        ("B09", "not walked here: the page's find bar and export, no node step"),
        ("B10", "not walkable yet: its action is refused on a scratch launchd node, which keeps no record of the user's actions (aScratchLaunchdNodeRecordsAUsersAction); MacAcceptanceWalkTests/b10Send walks its dialog through the approval seam, and its real half once a scratch host keeps the record"),
        ("B11", "not walkable yet: its action is refused on a scratch launchd node, which keeps no record of the user's actions (aScratchLaunchdNodeRecordsAUsersAction); MacAcceptanceWalkTests/b11Reply walks its dialog through the approval seam, and its real half once a scratch host keeps the record"),
        ("B12", "not walked here: the page's Run, no node step"),
        ("B13", "not walkable: dictation is the browser's speech recognition, no node step"),
        ("B14", "walked: MacAcceptanceWalkTests/b14PageConfirm (the pairing and its confirm; the terminal's frames are TerminalRelayTests', Linux)"),
        ("B15", "not walkable: typing into a terminal from the page is web.typing.on, a dialog on the Mac; its dialog is in everyUsersStateChangeHasAMacDialog"),
        ("B16", "not built"),
        ("B17", "not walkable yet: its action is refused on a scratch launchd node, which keeps no record of the user's actions (aScratchLaunchdNodeRecordsAUsersAction); MacAcceptanceWalkTests/b17LeadWithAGoal walks its dialog through the approval seam, and its real half once a scratch host keeps the record"),
        ("B18", "not walkable: the Mac's lead --init refusal is the command line's when the server's hello says the Mac's rule (Lead.swift), and no scratch server can take that rule on this build (NodeSystem.approvalMeasured off, no test flag)"),
        ("B19", "outside the walk's core: BesideAppTests (Mac)"),
        ("B20", "not walkable yet: its action is refused on a scratch launchd node, which keeps no record of the user's actions (aScratchLaunchdNodeRecordsAUsersAction); MacAcceptanceWalkTests/b20Tell walks its dialog through the approval seam, and its real half once a scratch host keeps the record"),
        ("B21", "not walkable yet: its action is refused on a scratch launchd node, which keeps no record of the user's actions (aScratchLaunchdNodeRecordsAUsersAction); MacAcceptanceWalkTests/b21Answer walks its dialog through the approval seam, and its real half once a scratch host keeps the record"),
        ("B22", "not walkable yet: its action is refused on a scratch launchd node, which keeps no record of the user's actions (aScratchLaunchdNodeRecordsAUsersAction); MacAcceptanceWalkTests/b22ApprovalCard walks its dialog through the approval seam, and its real half once a scratch host keeps the record"),
        ("B23", "not walkable yet: its action is refused on a scratch launchd node, which keeps no record of the user's actions (aScratchLaunchdNodeRecordsAUsersAction); MacAcceptanceWalkTests/b23Push walks its dialog through the approval seam, and its real half once a scratch host keeps the record"),
        ("B24", "outside the walk's core: the board (NodeAcceptanceTests.a12bGoalsHeadTheBoard, Linux)"),
        ("B25", "outside the walk's core: a board of hundreds (BoardTests.aHugeBoardIsBounded)"),
        ("B26", "not walkable yet: its action is refused on a scratch launchd node, which keeps no record of the user's actions (aScratchLaunchdNodeRecordsAUsersAction); MacAcceptanceWalkTests/b26Approve walks its dialog through the approval seam, and its real half once a scratch host keeps the record"),
        ("B27", "outside the walk's core: mail and summaries (NodeAcceptanceTests.a29Mail, Linux)"),
        ("B28", "not walkable: a lead's rotation needs a real Claude's context use (IdleHandoverTests, Linux)"),
        ("B29", "outside the walk's core: Codex workers (CodexMacNodeTests, Mac)"),
        ("B30", "outside the walk's core: main's lead fixes (their own suites, both)"),
        ("B44", "walked: MacAcceptanceWalkTests/b44Switch (the bar's B43-B44: the in-place handover on launchd)"),
    ]

    // MARK: Helpers

    /// A scratch repository under the node's root with one commit and a workflow.md whose test command passes.
    static func repository(_ node: MacWalkNode, name: String = "repo") async throws -> URL {
        let repo = node.root.appendingPathComponent(name)
        try await scratchRepository(repo)
        try EngineEndToEndTests.workflow(repo)
        return repo
    }

    /// `session.new` in `folder` as `new FOLDER` sends it: the session it started, its fake up and listed.
    static func newClaude(_ node: MacWalkNode, folder: URL? = nil, sourceLocation: SourceLocation = #_sourceLocation) async throws -> (HostSession, FakeClaude.Files) {
        let folder = folder ?? node.root.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let started = try await node.change(WireKinds.SessionNew.self, .init(folder: folder.path, agent: "claude"))
        let id = try #require(started.reply?.result?["session"]?.string, "\(started.shown)\n\(node.said)", sourceLocation: sourceLocation)
        node.created.insert(id)
        let session = try #require(try node.sessions().first { NodeIds.session(host: $0.id) == id && $0.isLive }, "\(id): \(node.said)",
                                   sourceLocation: sourceLocation)
        let files = node.fake.files(terminal: session.tty)
        try #require(await eventually(timeout: 60) { EngineEndToEndTests.state(files)["pid"] != nil }, "\(node.said)", sourceLocation: sourceLocation)
        try #require(await node.eventuallyStatus { listed($0, id) != nil }, "\(node.said)", sourceLocation: sourceLocation)
        return (session, files)
    }

    /// `lead FOLDER --goal GOAL`'s arguments, as the command line encodes them.
    static func leadArgs(_ repo: URL, goal: String) -> WireKinds.Lead.Args { .init(folder: repo.path, goal: goal, takeHead: false, replace: false) }

    /// A lead the user started: config and base accepted, then `lead` with its goal; its fake up, its tool server
    /// connected, and between turns (its Stop hook written).
    static func startLead(_ node: MacWalkNode, _ repo: URL, goal: String,
                          sourceLocation: SourceLocation = #_sourceLocation) async throws -> NodeAcceptanceTests.Lead {
        try await node.acceptConfig(repo)
        try await node.acceptBase(repo, from: Git.run(["rev-parse", "main"], in: repo.path).output)
        let started = try await node.change(WireKinds.Lead.self, leadArgs(repo, goal: goal))
        try #require(started.reply?.ok == true, "\(started.shown)\n\(node.said)", sourceLocation: sourceLocation)
        var found: HostSession?
        try #require(await eventually(timeout: 60) {
            found = (try? node.sessions())?.first { $0.isLive && $0.label.hasPrefix("Lead · ") }
            return found != nil
        }, "\(started.shown)\n\(node.said)", sourceLocation: sourceLocation)
        let session = try #require(found)
        let tools = node.fake.files(terminal: session.tty)
        try #require(await eventually(timeout: 60) { EngineEndToEndTests.state(tools)["pid"] != nil }, "\(node.said)", sourceLocation: sourceLocation)
        let pid = try #require((EngineEndToEndTests.state(tools)["pid"] as? Int).map(Int32.init), sourceLocation: sourceLocation)
        try tools.call("status", [:])
        try #require(await eventually(timeout: 120) { tools.calls().count == 1 }, "\(node.said)", sourceLocation: sourceLocation)
        try node.hook(["hook_event_name": "Stop"], tty: session.tty, pid: pid)
        return NodeAcceptanceTests.Lead(session: session, tools: tools, pid: pid)
    }

    static func short(_ session: HostSession) -> String { String(session.id.uuidString.lowercased().prefix(8)) }

    static func listed(_ status: [String: NodeWire.Value], _ id: String) -> NodeWire.Value? {
        status["sessions"]?.array?.first { $0["id"]?.string == id }
    }
}
