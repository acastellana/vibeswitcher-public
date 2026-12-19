import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// A project's lead reopened in its same conversation after a host restart (v2-parity gap 10, `RestartResume.swift`):
/// while a lead runs the node keeps what reopens it in `engine.json`; after the host restarts, `status` offers
/// `vibeswitcher lead ROOT --resume`, refused until the user's accepts, which starts `claude --resume <its conversation>`
/// told which workers ended with the restart. The record is only a hint: one naming a transcript outside the agents'
/// folders, or another project's, starts nothing. The record's checks on their own (`resumable`), then two host restarts
/// on a `ScratchNode` (its root again, as `RestartTests` does).
@Suite(NodeTraits.linuxOnly, .serialized, .timeLimit(.minutes(10)))
struct RestartResumeTests {
    private let scratch = Scratch()

    // MARK: The record's checks

    /// A transcript in Claude's folder for the repository, named by its conversation and started under the lead's name,
    /// is taken; anything else a record can say is refused, saying why.
    @Test func onlyTheLeadsOwnTranscriptIsResumable() throws {
        let home = scratch.url("home")
        let root = scratch.url("parent").appendingPathComponent("repo").path
        let projects = home.appendingPathComponent(".claude/projects")
        let id = UUID().uuidString.lowercased()
        let named = #"{"type":"agent-name","agentName":"lead-repo","sessionId":"x"}"# + "\n"
        func write(_ url: URL, _ text: String = named) throws -> String {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
            return url.path
        }
        func check(_ transcript: String?, conversation: String? = nil) -> Result<(conversation: String, transcript: String), LeadEngine.Refused> {
            LeadEngine.resumable(transcript.map { EngineState.Reopen(session: UUID().uuidString, conversation: conversation, transcript: $0) },
                                 root: root, home: home.path)
        }
        func refusal(_ result: Result<(conversation: String, transcript: String), LeadEngine.Refused>) -> String? {
            if case .failure(let refused) = result { return "\(refused)" }
            return nil
        }
        let own = try write(projects.appendingPathComponent(RecentProjects.claudeSlug(for: root)).appendingPathComponent("\(id).jsonl"))
        let taken = try check(own, conversation: id).get()
        #expect(taken.conversation == id && taken.transcript == URL(fileURLWithPath: own).resolvingSymlinksInPath().path)
        #expect((try? check(own).get())?.conversation == id)

        // No record, or one with no transcript.
        #expect(refusal(LeadEngine.resumable(nil, root: root, home: home.path))?.contains("kept no conversation") == true)
        // Outside the agents' folders, directly or through a link in Claude's folder for the repository.
        let outside = try write(scratch.url("elsewhere").appendingPathComponent("\(id).jsonl"))
        #expect(refusal(check(outside))?.contains("isn't a Claude transcript inside the agents' folders") == true, "\(String(describing: refusal(check(outside))))")
        let linked = projects.appendingPathComponent(RecentProjects.claudeSlug(for: root)).appendingPathComponent("\(UUID().uuidString.lowercased()).jsonl")
        try FileManager.default.createSymbolicLink(atPath: linked.path, withDestinationPath: outside)
        #expect(refusal(check(linked.path))?.contains("inside the agents' folders") == true)
        // Another project's conversation, or a worktree's.
        let other = try write(projects.appendingPathComponent(RecentProjects.claudeSlug(for: root + "-other")).appendingPathComponent("\(id).jsonl"))
        #expect(refusal(check(other))?.contains("isn't in Claude's folder for \(root)") == true, "\(String(describing: refusal(check(other))))")
        // Not named by a conversation id, or not the one the record says.
        let unnamed = try write(projects.appendingPathComponent(RecentProjects.claudeSlug(for: root)).appendingPathComponent("notes.jsonl"))
        #expect(refusal(check(unnamed))?.contains("isn't named by a conversation id") == true)
        // Named as a Codex rollout, among Claude's transcripts for the repository (the security review of b4b85afa): no
        // conversation id from its name, so not resumable, whatever id its name ends in.
        let rolloutNamed = try write(projects.appendingPathComponent(RecentProjects.claudeSlug(for: root)).appendingPathComponent("rollout-2026-11-22T08-00-00-\(id).jsonl"))
        #expect(LeadEngine.conversation(ofTranscript: rolloutNamed) == nil)
        #expect(LeadEngine.conversation(ofCodexRollout: rolloutNamed, home: home.path) == nil)
        #expect(refusal(check(rolloutNamed))?.contains("isn't named by a conversation id") == true)
        #expect(refusal(check(rolloutNamed, conversation: id))?.contains("isn't named by a conversation id") == true)
        #expect(refusal(check(own, conversation: UUID().uuidString))?.contains("isn't the one its transcript holds") == true)
        // Not started under the lead's name (a worker's conversation in the same folder).
        let worker = try write(projects.appendingPathComponent(RecentProjects.claudeSlug(for: root)).appendingPathComponent("\(UUID().uuidString.lowercased()).jsonl"),
                               #"{"type":"agent-name","agentName":"worker-parser"}"# + "\n")
        #expect(refusal(check(worker))?.contains("isn't the conversation of a lead started as lead-repo") == true)
    }

    // MARK: After a host restart

    /// The lead's conversation and its board's running worker recorded, the host restarted: `status` offers the reopen
    /// naming the worker; `lead --resume` is refused until `config accept` and `base accept`; then it starts the lead
    /// with `--resume <its conversation>`, its first message saying the host restarted and which worker ended, on which
    /// branch at which commit; and the project's restart notice is over.
    @Test func aRestartedNodeReopensTheLeadInItsConversation() async throws {
        let conversation = UUID().uuidString.lowercased()
        let (node, repo, firstLead) = try await hostRestarted(conversation: conversation)
        defer { node.stop() }
        let head = Git.run(["rev-parse", "agent/write-the-parser"], in: repo.path).output

        let status = try await node.statusJSON()
        let notice = try #require(((status["notices"] as? [String]) ?? []).first { $0.contains("the lead and team of") && $0.contains("ended with it") }, "\(status)")
        #expect(notice.contains("`vibeswitcher lead \(repo.path) --resume`") && notice.contains(conversation), "\(notice)")
        #expect(notice.contains("write-the-parser (agent/write-the-parser)"), "\(notice)")

        let refused = try await node.runOnTerminal(["lead", repo.path, "--resume"])
        #expect(refused.status == 77 && refused.output.contains("config held"), "\(refused.output)")
        #expect(try node.sessions().contains { $0.isLive && $0.label.hasPrefix("Lead · ") } == false)

        try await node.acceptConfig(repo)
        try await node.acceptBase(repo, from: Git.run(["rev-parse", "main"], in: repo.path).output)
        let reopened = try await node.runOnTerminal(["lead", repo.path, "--resume"])
        #expect(reopened.status == 0 && reopened.output.contains("the lead started") && reopened.output.contains("same conversation"),
                "\(reopened.output)\n\(node.said)")
        let lead = try #require(try node.sessions().first { $0.isLive && $0.label.hasPrefix("Lead · ") }, "\(node.said)")
        let files = node.fake.files(terminal: lead.tty)
        let state = { (try? JSONSerialization.jsonObject(with: Data(contentsOf: files.state))) as? [String: Any] ?? [:] }
        // The new lead's fake: Linux hands the ended lead's pty number out again, and its files stay there until the new
        // fake starts and moves them aside, so a state with any pid may still be the first lead's.
        #expect(await eventually(timeout: 60) { (state()["pid"] as? Int).map { $0 != firstLead } == true }, "\(state())\n\(node.said)")
        #expect(state()["resume"] as? String == conversation, "\(state())")
        let prompt = try #require(state()["prompt"] as? String, "\(state())")
        #expect(prompt.contains("session host restarted") && prompt.contains("reopened you in your same conversation"), "\(prompt)")
        #expect(prompt.contains("write-the-parser (Write the parser) on branch agent/write-the-parser at \(head.prefix(12))"), "\(prompt)")
        #expect(prompt.contains("start_worker"), "\(prompt)")
        let after = try await node.statusJSON()
        #expect(!((after["notices"] as? [String]) ?? []).contains { $0.contains("the lead and team of") && $0.contains("ended with it") }, "\(after)")
    }

    /// A message waiting for the lead when the user stopped and started the node: the lead `lead --resume` reopens in its
    /// same conversation takes it (the board's lead and the reopen record name the same session), and the reply says so
    /// (the real node, 2026-11-23: "the 1 message(s) waiting in its inbox stay there"). A record naming another session
    /// takes nothing, said as before.
    @Test func theReopenedLeadTakesWhatWaitedForTheLeadItReopens() async throws {
        let conversation = UUID().uuidString.lowercased()
        let (node, repo, firstLead) = try await hostRestarted(conversation: conversation) { node, repo in
            let board = BoardStore(root: repo.path).load()
            let tty = try #require(board.leadTTY)
            try SteerInbox.post(SteerMessage(text: "waited across the restart", from: .lead("worker-parser"), agentPid: try #require(board.leadPid)),
                                tty: tty, root: node.root)
        }
        defer { node.stop() }
        // `status` says it waits, with the command that takes it.
        let said = await node.eventuallyStatus { status in
            ((status["notices"] as? [String]) ?? []).contains { $0.contains("1 message(s) wait in the inbox of the lead that ended: `vibeswitcher lead \(repo.path) --resume` takes them") }
        }
        let notices = (try? await node.statusJSON())?["notices"] as? [String] ?? []
        #expect(said, "\(notices)")
        try await node.acceptConfig(repo)
        try await node.acceptBase(repo, from: Git.run(["rev-parse", "main"], in: repo.path).output)
        let reopened = try await node.runOnTerminal(["lead", repo.path, "--resume"])
        #expect(reopened.status == 0 && reopened.output.contains("took the 1 message(s) waiting for the lead it reopens"), "\(reopened.output)\n\(node.said)")
        #expect(await node.eventuallyStatus { !(($0["notices"] as? [String]) ?? []).contains { $0.contains("wait in the inbox of the lead that ended") } })
        #expect(!reopened.output.contains("stay there"), "\(reopened.output)")
        let lead = try #require(try node.sessions().first { $0.isLive && $0.label.hasPrefix("Lead · ") }, "\(node.said)")
        // Delivered to the reopened lead: its fake was typed the message, or holds it in its own inbox.
        let files = node.fake.files(terminal: lead.tty)
        let state = { (try? JSONSerialization.jsonObject(with: Data(contentsOf: files.state))) as? [String: Any] ?? [:] }
        #expect(await eventually(timeout: 60) { (state()["pid"] as? Int).map { $0 != firstLead } == true }, "\(state())")
        // Held for it (the engine types it once the lead can take it) or in its own inbox already, never left behind.
        let received = await node.eventuallyStatus { status in
            let held = ((status["leads"] as? [[String: Any]]) ?? []).contains { ($0["held"] as? Int ?? 0) > 0 }
            let pending = SteerInbox.pending(tty: lead.tty, root: node.root).contains { $0.text.contains("waited across the restart") }
            let typed = ((try? String(contentsOf: files.transcript, encoding: .utf8)) ?? "").contains("waited across the restart")
            return held || pending || typed
        }
        #expect(received, "\(node.said)")
        #expect(SteerInbox.pending(tty: try #require(BoardStore(root: repo.path).load().leadTTY ?? lead.tty), root: node.root)
                    .allSatisfy { !$0.text.contains("waited across the restart") || $0.agentPid != Int32(firstLead) }, "nothing left for the old lead")
    }

    /// The inbox a reopen takes is the node's record's (session, terminal, agent pid), and the board has to name all
    /// three: a board naming the right session with another terminal or pid takes nothing; nor does a terminal a live
    /// hosted session holds, a pid alive now, a terminal another root's record names, or a record older than the binding.
    @Test func aReopenTakesOnlyTheInboxTheNodesRecordNamesAndTheBoardAgrees() {
        let session = UUID().uuidString
        let named = LeadAgent(pid: 42, tty: "ttypts9", session: session)
        var record = EngineState.Reopen(session: session)
        record.tty = "ttypts9"
        record.pid = 42
        let dead = { (_: Int32) in false }
        func reopened(_ board: LeadAgent?, _ record: EngineState.Reopen?, resumed: Bool = true, hosted: [HostSession] = [],
                      records: [String: EngineState.Reopen] = [:], alive: @escaping (Int32) -> Bool = dead) -> LeadAgent? {
            LeadEngine.reopenedLead(board, record: record, resumed: resumed, hosted: hosted, records: records, root: "/r", alive: alive)
        }
        #expect(reopened(named, record) == LeadAgent(pid: 42, tty: "ttypts9", session: session))
        #expect(reopened(named, record, resumed: false) == nil, "only a resume")
        #expect(reopened(LeadAgent(pid: 42, tty: "ttypts3", session: session), record) == nil, "the board names another terminal")
        #expect(reopened(LeadAgent(pid: 77, tty: "ttypts9", session: session), record) == nil, "the board names another pid")
        #expect(reopened(LeadAgent(pid: 42, tty: "ttypts9", session: UUID().uuidString), record) == nil, "the board names another session")
        #expect(reopened(nil, record) == nil)
        var bare = record
        bare.tty = nil
        bare.pid = nil
        #expect(reopened(named, bare) == nil, "a record without the terminal and pid (an older one)")
        let live = HostSession(id: UUID(), tty: "ttypts9", childPID: 100, cwd: "/other", command: nil, label: "Test", agent: nil, title: "",
                               startedAt: Date(), cols: 80, rows: 24, exit: nil)
        #expect(reopened(named, record, hosted: [live]) == nil, "a live hosted session holds the terminal")
        #expect(reopened(named, record, alive: { $0 == 42 }) == nil, "the pid is a live process now")
        var other = EngineState.Reopen(session: UUID().uuidString)
        other.tty = "ttypts9"
        #expect(reopened(named, record, records: ["/r": record, "/other": other]) == nil, "another root's record names the terminal")
        #expect(reopened(named, record, records: ["/r": record]) != nil, "its own record doesn't count against it")
    }

    /// A planted flood: a reopen carries at most 1,000 messages or 4 MiB of text, in order, and says how many stay.
    @Test func aReopenTakesAtMostItsCapAndSaysWhatStays() throws {
        let root = scratch.url("node")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let lead = LeadAgent(pid: 42, tty: "ttypts9", session: UUID().uuidString)
        let unsealed = SteerSeal(seal: { _ in "" }, verify: { _ in nil })
        for index in 0..<(LeadEngine.reopenTakesMost + 30) {
            try SteerInbox.post(SteerMessage(text: "message \(index)", from: .lead("worker"), agentPid: 42), tty: lead.tty, root: root, sealer: unsealed)
        }
        // Another agent's on the same terminal: never taken.
        try SteerInbox.post(SteerMessage(text: "not the lead's", from: .lead("worker"), agentPid: 7), tty: lead.tty, root: root, sealer: unsealed)
        let (taken, left) = LeadEngine.takeWaiting(for: lead, root: root)
        #expect(taken.count == LeadEngine.reopenTakesMost && left == 30, "\(taken.count) \(left)")
        #expect(taken.first?.text.contains("message 0") == true && taken.last?.text.contains("message \(LeadEngine.reopenTakesMost - 1)") == true)
        // By bytes: big ones stop at 4 MiB.
        let big = String(repeating: "x", count: 1_536 << 10)
        let other = LeadAgent(pid: 43, tty: "ttypts8", session: UUID().uuidString)
        for _ in 0..<4 { try SteerInbox.post(SteerMessage(text: big, from: .lead("worker"), agentPid: 43), tty: other.tty, root: root, sealer: unsealed) }
        let (bigTaken, bigLeft) = LeadEngine.takeWaiting(for: other, root: root)
        #expect(bigTaken.count == 2 && bigLeft == 2, "\(bigTaken.count) \(bigLeft)")
        #expect(SteerInbox.pending(tty: lead.tty, root: root).contains { $0.agentPid == 7 })
    }

    /// `engine.json` rewritten while the hosts were down (a worker of the user's uid can): its record names a transcript
    /// outside the agents' folders, under the lead's name and the conversation's. After the accepts `lead --resume` is
    /// refused, saying why, and no lead starts; a fresh `lead` still does. (The other forgeries: `resumable`'s case.)
    @Test func aForgedRecordReopensNothing() async throws {
        let forged = scratch.url("forged")
        let conversation = UUID().uuidString.lowercased()
        let (node, repo, _) = try await hostRestarted(conversation: conversation) { node, repo in
            let outside = forged.appendingPathComponent("\(conversation).jsonl")
            try FileManager.default.createDirectory(at: forged, withIntermediateDirectories: true)
            try #"{"agentName":"lead-repo"}"#.write(to: outside, atomically: true, encoding: .utf8)
            try Self.rewriteRecord(node, repo) { $0["transcript"] = outside.path }
        }
        defer { node.stop() }
        try await node.acceptConfig(repo)
        try await node.acceptBase(repo, from: Git.run(["rev-parse", "main"], in: repo.path).output)
        let outside = try await node.runOnTerminal(["lead", repo.path, "--resume"])
        #expect(outside.status != 0 && outside.output.contains("isn't a Claude transcript inside the agents' folders"), "\(outside.output)\n\(node.said)")
        #expect(try node.sessions().contains { $0.isLive && $0.label.hasPrefix("Lead · ") } == false)


        let fresh = try await node.runOnTerminal(["lead", repo.path])
        #expect(fresh.status == 0 && fresh.output.contains("the lead started"), "\(fresh.output)\n\(node.said)")
    }

    /// The owner's report of 2026-12-10, on a node: a lead whose hook never named its transcript, a worker running, a
    /// message waiting in its inbox, then a host restart. With nothing typed but the first look's accepts, the node
    /// reopens the lead in its same conversation (`claude --resume`), told that the restart ended its worker and on which
    /// branch, and the 123 messages waiting for the old lead reach it, each once, in order.
    @Test func aRestartedNodeReopensItsLeadByItselfWithItsInbox() async throws {
        let conversation = UUID().uuidString.lowercased()
        let old = Locked<(tty: String, pid: Int32)?>(nil)
        let (node, repo, firstLead) = try await hostRestarted(conversation: conversation, byItself: true, hook: false) { node, repo in
            old.value = try Self.postWaiting(node, repo)
        }
        defer { node.stop() }
        // Held: the first look refuses the node's reopen as it would a typed one, and no lead opens until the accepts.
        let waits = await node.eventuallyStatus { status in
            ((status["notices"] as? [String]) ?? []).contains { $0.contains("reopens its lead by itself") && $0.contains("config held") }
        }
        #expect(waits, "\(node.said)")
        #expect(try node.sessions().contains { $0.isLive && $0.label.hasPrefix("Lead · ") } == false)
        try await node.acceptConfig(repo)
        try await node.acceptBase(repo, from: Git.run(["rev-parse", "main"], in: repo.path).output)
        // Nothing typed: the node's own retry starts it once the first look is accepted.
        #expect(await eventually(timeout: 120) { (try? node.sessions().contains { $0.isLive && $0.label.hasPrefix("Lead · ") }) == true }, "\(node.said)")
        let leads = try node.sessions().filter { $0.isLive && $0.label.hasPrefix("Lead · ") }
        #expect(leads.count == 1, "\(leads)")
        let lead = try #require(leads.first)
        let files = node.fake.files(terminal: lead.tty)
        let state = { (try? JSONSerialization.jsonObject(with: Data(contentsOf: files.state))) as? [String: Any] ?? [:] }
        #expect(await eventually(timeout: 60) { (state()["pid"] as? Int).map { $0 != firstLead } == true }, "\(state())\n\(node.said)")
        #expect(state()["resume"] as? String == conversation, "\(state())")
        let prompt = try #require(state()["prompt"] as? String, "\(state())")
        #expect(prompt.contains("reopened you in your same conversation by itself") && prompt.contains("write-the-parser"), "\(prompt)")
        try await Self.expectAllReached(node, lead: lead, newPid: Int32(try #require(state()["pid"] as? Int)), old: try #require(old.value))
        let typed = try await node.runOnTerminal(["lead", repo.path, "--resume"])
        #expect(try node.sessions().filter { $0.isLive && $0.label.hasPrefix("Lead · ") }.count == 1, "a typed --resume after it: still one lead (\(typed.output))")
    }

    /// The lead's conversation can't be taken (its transcript gone while the hosts were down): the node starts a fresh lead
    /// by itself, and the 123 messages waiting for the old one reach it, each once, in order: none stays on the dead
    /// session's inbox.
    @Test func aFreshLeadAfterTheRestartTakesTheOldInboxWhole() async throws {
        let conversation = UUID().uuidString.lowercased()
        let old = Locked<(tty: String, pid: Int32)?>(nil)
        let (node, repo, firstLead) = try await hostRestarted(conversation: conversation, byItself: true, hook: false, holdSecond: false) { node, repo in
            old.value = try Self.postWaiting(node, repo)
            let transcript = node.home.appendingPathComponent(".claude/projects")
                .appendingPathComponent(RecentProjects.claudeSlug(for: repo.resolvingSymlinksInPath().path))
                .appendingPathComponent("\(conversation).jsonl")
            try FileManager.default.removeItem(at: transcript)
        }
        defer { node.stop() }
        #expect(await eventually(timeout: 120) { (try? node.sessions().contains { $0.isLive && $0.label.hasPrefix("Lead · ") }) == true }, "\(node.said)")
        let lead = try #require(try node.sessions().first { $0.isLive && $0.label.hasPrefix("Lead · ") })
        let files = node.fake.files(terminal: lead.tty)
        let state = { (try? JSONSerialization.jsonObject(with: Data(contentsOf: files.state))) as? [String: Any] ?? [:] }
        #expect(await eventually(timeout: 60) { (state()["pid"] as? Int).map { $0 != firstLead } == true }, "\(state())\n\(node.said)")
        // The fake writes `"resume": null` for a fresh conversation (FakeClaude.swift's `resumed`): JSON null, not a missing key.
        #expect(state()["resume"] is NSNull, "a fresh lead: \(state())")
        let notices = try await node.statusJSON()["notices"] as? [String] ?? []
        #expect(notices.contains { $0.contains("started a fresh lead for repo") }, "\(notices)")
        try await Self.expectAllReached(node, lead: lead, newPid: Int32(try #require(state()["pid"] as? Int)), old: try #require(old.value))
    }

    /// 123 messages for the lead the board names, in its inbox, as its workers' posts wait there.
    private static func postWaiting(_ node: ScratchNode, _ repo: URL) throws -> (tty: String, pid: Int32) {
        let board = BoardStore(root: repo.path).load()
        let (tty, pid) = (try #require(board.leadTTY), try #require(board.leadPid))
        for n in 0..<123 {
            try SteerInbox.post(SteerMessage(text: "waited \(n) across the restart", from: .lead("worker-parser"), agentPid: pid), tty: tty, root: node.root)
        }
        return (tty, pid)
    }

    /// Each of `postWaiting`'s messages reached `lead` (in its inbox, for its agent, or taken into its transcript), the
    /// inbox's in the order sent and none twice; the old inbox holds none of them, and nothing is held for the lead.
    private static func expectAllReached(_ node: ScratchNode, lead: HostSession, newPid: Int32, old: (tty: String, pid: Int32)) async throws {
        let files = node.fake.files(terminal: lead.tty)
        // Its tool server up, as Claude Code starts its MCP servers at its start (NodeAcceptanceTests' `started`): the
        // vault binds the lead's role and the board names its agent at its first call, and only a lead the vault binds
        // and the board names is delivered to. The fake starts it only on a call.
        try files.call("status", [:])
        try #require(await eventually(timeout: 120) { !files.calls().isEmpty }, "\(node.said)")
        let wanted = (0..<123).map { "waited \($0) across the restart" }
        let seen = { () -> (inbox: [String], typed: Set<String>) in
            let inbox = SteerInbox.pending(tty: lead.tty, root: node.root).filter { $0.agentPid == newPid }.map(\.text).filter { $0.hasPrefix("waited ") }
            let transcript = (try? String(contentsOf: files.transcript, encoding: .utf8)) ?? ""
            return (inbox, Set(wanted.filter { transcript.contains($0) }))
        }
        let all = await eventually(timeout: 180) {
            let (inbox, typed) = seen()
            return Set(inbox).union(typed).count == wanted.count
        }
        let (inbox, typed) = seen()
        #expect(all, "\(Set(inbox).union(typed).count) of 123 reached\n\(node.said)")
        #expect(inbox == wanted.filter { inbox.contains($0) } && Set(inbox).count == inbox.count, "in order, none twice: \(inbox)")
        #expect(SteerInbox.pending(tty: old.tty, root: node.root).filter { $0.agentPid == old.pid }.isEmpty, "nothing stays on the dead session")
    }

    /// Nothing held after the restart (a host whose first look owes nothing): the lead opens in its same conversation at
    /// the welcome, with nothing typed and nothing accepted.
    @Test func nothingHeldTheNodeReopensItsLeadAtTheWelcome() async throws {
        let conversation = UUID().uuidString.lowercased()
        let (node, _, firstLead) = try await hostRestarted(conversation: conversation, byItself: true, hook: false, holdSecond: false)
        defer { node.stop() }
        #expect(await eventually(timeout: 120) { (try? node.sessions().contains { $0.isLive && $0.label.hasPrefix("Lead · ") }) == true }, "\(node.said)")
        let lead = try #require(try node.sessions().first { $0.isLive && $0.label.hasPrefix("Lead · ") })
        let files = node.fake.files(terminal: lead.tty)
        let state = { (try? JSONSerialization.jsonObject(with: Data(contentsOf: files.state))) as? [String: Any] ?? [:] }
        #expect(await eventually(timeout: 60) { (state()["pid"] as? Int).map { $0 != firstLead } == true }, "\(state())\n\(node.said)")
        #expect(state()["resume"] as? String == conversation, "\(state())")
        #expect(try node.sessions().filter { $0.isLive && $0.label.hasPrefix("Lead · ") }.count == 1)
    }

    // MARK: Helpers

    /// A node whose host restarted with a lead's conversation recorded: a first node on a fresh vault (its config and
    /// base accepted), its lead started, a task with a worker running on its branch, the lead's hook naming its
    /// transcript `<conversation>.jsonl` in Claude's folder for the repository; once `engine.json` holds both, the host
    /// stops, `between` runs, and a second host starts on the same root. The first lead's fake's pid comes back with them.
    /// `byItself`: the node's `restart_reopens_leads` as it is (on); off by default here, so these tests check the
    /// user's own `lead --resume`.
    private func hostRestarted(conversation: String, byItself: Bool = false, hook: Bool = true, holdSecond: Bool = true,
                               between: (ScratchNode, URL) async throws -> Void = { _, _ in }) async throws -> (ScratchNode, URL, Int) {
        let first = try await ScratchNode(scratch, holdFirstLook: true)
        let repo = first.root.appendingPathComponent("repo")
        try await scratchRepository(repo)
        try ScratchNode.workflow(repo, testCommand: "make check")
        try await first.acceptConfig(repo)
        try await first.acceptBase(repo, from: Git.run(["rev-parse", "main"], in: repo.path).output)
        let started = try await first.runOnTerminal(["lead", repo.path, "--goal", "plan the work"])
        try #require(started.status == 0, "\(started.output)\n\(first.said)")
        let lead = try #require(try first.sessions().first { $0.isLive && $0.label.hasPrefix("Lead · ") }, "\(first.said)")
        let files = first.fake.files(terminal: lead.tty)
        let state = { (try? JSONSerialization.jsonObject(with: Data(contentsOf: files.state))) as? [String: Any] ?? [:] }
        try #require(await eventually(timeout: 60) { state()["pid"] != nil }, "\(first.said)")
        let pid = try #require((state()["pid"] as? Int).map(Int32.init))

        // A worker on its task's branch, as the board says.
        let made = Git.run(["branch", "agent/write-the-parser", "main"], in: repo.path)
        try #require(made.ok, "\(made.output)")
        try BoardStore(root: repo.path).update { board in
            var task = LeadTask(slug: "write-the-parser", title: "Write the parser",
                                contract: LeadContract(goal: "A parser.", acceptance: [], boundaries: [], context: ""), status: .running)
            task.worker = UUID().uuidString
            task.branch = "agent/write-the-parser"
            board.tasks.append(task)
        }
        // The lead's transcript, as Claude writes it for `--name lead-repo`, and its hook naming it.
        let transcript = first.home.appendingPathComponent(".claude/projects")
            .appendingPathComponent(RecentProjects.claudeSlug(for: repo.resolvingSymlinksInPath().path))
            .appendingPathComponent("\(conversation).jsonl")
        try FileManager.default.createDirectory(at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (#"{"type":"agent-name","agentName":"lead-repo","sessionId":"\#(conversation)"}"# + "\n")
            .write(to: transcript, atomically: true, encoding: .utf8)
        // Its hook naming it, unless the test says it never ran (the Mac's node on 2026-12-10: no hook state reached it).
        if hook {
            var state = HookState(agent: .claude, tty: lead.tty, lastEvent: "Stop", lastEventAt: Date().timeIntervalSince1970)
            state.agentPid = pid
            state.transcriptPath = transcript.path
            let states = first.root.appendingPathComponent("state")
            try VibePaths.ensurePrivate(states)
            try state.save(to: states.appendingPathComponent("\(lead.tty).json"))
        }
        // The lead's agent on the board, as its tool server's first call writes it.
        try BoardStore(root: repo.path).update { board in
            board.leadPid = pid
            board.leadTTY = lead.tty
        }
        try #require(await eventually(timeout: 90) {
            let record = Self.record(first, repo)
            return record?["conversation"] as? String == conversation && (record?["workers"] as? [Any])?.count == 1
        }, "\(String(describing: try? String(contentsOf: EngineState.url(root: first.root), encoding: .utf8)))\n\(first.said)")
        try #require(await eventually(timeout: 60) { EngineState.load(root: first.root).state.hostStartedAt != nil })
        first.stop()
        if !byItself { NodeSettings.Files(root: first.root).preferences?.set(false, forKey: LeadEngine.reopenSettingKey) }
        try await between(first, repo)
        let second = try await ScratchNode(scratch, holdFirstLook: holdSecond, reusing: first.root)
        return (second, repo, Int(pid))
    }

    /// `engine.json`'s reopen record for `repo`, as written (read as JSON: what the next server reads).
    private static func record(_ node: ScratchNode, _ repo: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: EngineState.url(root: node.root)),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (object["reopen"] as? [String: Any])?[repo.path] as? [String: Any]
    }

    /// `engine.json` with `repo`'s reopen record changed by `change`.
    private static func rewriteRecord(_ node: ScratchNode, _ repo: URL, _ change: (inout [String: Any]) -> Void) throws {
        let url = EngineState.url(root: node.root)
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var reopen = try #require(object["reopen"] as? [String: Any], "\(object)")
        var record = try #require(reopen[repo.path] as? [String: Any], "\(reopen)")
        change(&record)
        reopen[repo.path] = record
        object["reopen"] = reopen
        try JSONSerialization.data(withJSONObject: object).write(to: url)
    }
}
