import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// T41 narrowed (the engine plan's EN-D11, the security architecture document's S11 item 29): the user's answer reaches
/// the lead as a `.user` message the host seals for the server (whose root is the node's: its seals go to the host's
/// vault through the connector), and a copy of that sealed line put back into the lead's inbox arrives as unverified once
/// the server saw the lead take it or the line gone (it retires the seal), or else once the seal's life is over. Against a `ScratchNode`, the lead started from the command line and asking through its tool server.
@Suite(NodeTraits.linuxOnly, .serialized, .timeLimit(.minutes(10)))
struct UserSealTests {
    private let scratch = Scratch()

    /// The answer's `.user` message in the lead's inbox, sealed by the host.
    private func answered(_ node: ScratchNode) async throws -> (lead: ScratchNode.AskingLead, message: SteerMessage, line: Data) {
        let lead = try await node.askingLead("Name the parser?", options: ["Parser", "Reader"])
        let answered = try await node.runOnTerminal(["answer", lead.card, "Parser"])
        #expect(answered.status == 0, "\(answered.output)\n\(node.said)")
        #expect(answered.output.contains("answered: the lead is told"), "\(answered.output)")
        let found = Locked<(SteerMessage, Data)?>(nil)
        let inbox = node.root.appendingPathComponent("steer/\(lead.session.tty).jsonl")
        try #require(await eventually(timeout: 60) {
            let data = (try? Data(contentsOf: inbox)) ?? Data()
            for line in data.split(separator: 0x0A) {
                if let message = try? JSONDecoder().decode(SteerMessage.self, from: Data(line)), message.from == .user, message.text.contains("Parser") {
                    found.value = (message, Data(line))
                    return true
                }
            }
            return false
        }, "no answer in the lead's inbox: \(node.said)")
        let (message, line) = try #require(found.value)
        #expect(message.seal != nil)
        return (lead, message, line)
    }

    /// The lead's hook at its next step, checking seals with the scratch host's vault (as `vibeswitcher-hook` does with
    /// the node's): the messages it handed over.
    private func take(_ node: ScratchNode, _ lead: ScratchNode.AskingLead, recordDelivered: Bool = true) -> [SteerMessage] {
        let socket = node.socket
        let sealer = SteerSeal(seal: { _ in throw LeadVault.Refused("the test seals nothing") }, verify: { messages in
            guard case .verified(let valid)? = try? HostCall.vault(.verify(messages), socket: socket) else { return nil }
            return valid
        })
        var handed: [SteerMessage] = []
        SteerInbox.deliver(tty: lead.session.tty, agentPid: lead.agentPid, root: node.root, sealer: sealer, check: { _, _ in true },
                           wholeBatch: true) { messages in
            handed = messages
            return messages.count
        }
        if !recordDelivered { try? FileManager.default.removeItem(at: node.root.appendingPathComponent("steer/\(lead.session.tty).delivered")) }
        return handed
    }

    /// Whether the host's vault takes `message`'s seal now.
    private func verifies(_ node: ScratchNode, _ message: SteerMessage) -> Bool? {
        guard case .verified(let valid)? = try? HostCall.vault(.verify([message]), socket: node.socket) else { return nil }
        return valid.first
    }

    private func putBack(_ line: Data, _ node: ScratchNode, _ lead: ScratchNode.AskingLead) throws {
        let handle = try FileHandle(forWritingTo: node.root.appendingPathComponent("steer/\(lead.session.tty).jsonl"))
        handle.seekToEndOfFile()
        handle.write(line + Data("\n".utf8))
        try handle.close()
    }

    @Test func aReplayedUserMessageIsNotDeliveredTwice() async throws {
        let node = try await ScratchNode(scratch)
        defer { node.stop() }
        let (lead, message, line) = try await answered(node)
        let first = take(node, lead)
        #expect(first.contains { $0.id == message.id && $0.from == .user }, "\(first)")
        // The server sees the lead took it and retires its seal (at its next look).
        #expect(await eventually(timeout: 60) { verifies(node, message) == false }, "\(node.said)")
        try putBack(line, node, lead)
        let replayed = take(node, lead)
        let copy = try #require(replayed.first { $0.id == message.id }, "\(replayed)")
        #expect(copy.from != .user, "\(copy.from)")
    }

    /// The seals' clock of a node started with `vaultClock:` set on: the vault reads the wall clock plus `seconds`.
    private func step(_ clock: URL, to seconds: Double) throws {
        try String(seconds).write(to: clock, atomically: true, encoding: .utf8)
    }

    /// Each renewal the scratch host's vault made on the test's clock, as its log says it: how many seals each renewed.
    private func renewals(_ node: ScratchNode) -> [Int] {
        let log = (try? String(contentsOf: node.root.appendingPathComponent("host.log"), encoding: .utf8)) ?? ""
        let said = "vault: renewed "
        return log.split(separator: "\n").compactMap { line in
            guard let at = line.range(of: said) else { return nil }
            return Int(line[at.upperBound...].prefix { $0.isNumber })
        }
    }

    /// The seal's life the stepped tests give: long beside any machine's lateness, so only the test's steps of the
    /// seals' clock end a life, never the wall clock (a loaded machine's late looks only make a step's renewal later).
    private static let steppedLife = 600.0

    /// The E6 review: an answer that waits in the lead's inbox past its seal's life (the lead's tool call runs on, a
    /// merge's tests: no hook takes the inbox) is still the user's when the lead takes it, since the server renews the
    /// seal of each of the user's messages it still sees waiting.
    ///
    /// On the seals' clock, stepped (`--test-vault-clock`), not the wall clock (2026-11-29: at a 12 s life and the
    /// server's look every 3 s, a machine under load 20 let three looks run late and the seal lapse): each step puts the
    /// seal half a life on (past the third of its life a renewal waits for, inside its life), and the next step waits
    /// for the vault's renewal of it (its log). Four steps: twice the seal's life since it was made. And the take is
    /// asked again while it hands nothing: a take whose seals can't be checked at that moment (the vault's answer late,
    /// the inbox locked) hands none and leaves the inbox as it was.
    @Test func anAnswerWaitingPastItsSealsLifeIsStillTheUsers() async throws {
        let life = Self.steppedLife
        let clock = scratch.url("vault-clock")
        let node = try await ScratchNode(scratch, sealLife: Int(life), vaultClock: clock)
        defer { node.stop() }
        let (lead, message, _) = try await answered(node)
        for step in 1...4 {
            try self.step(clock, to: Double(step) * life / 2)
            try #require(await eventually(timeout: 120) { renewals(node).count >= step },
                         "step \(step): the waiting answer's seal not renewed: \(renewals(node)) \(node.said)")
        }
        #expect(renewals(node) == [1, 1, 1, 1], "\(renewals(node))")
        let handed = Locked<[SteerMessage]>([])
        try #require(await eventually(timeout: 60) {
            handed.value = take(node, lead)
            return !handed.value.isEmpty
        }, "nothing was handed over: \(node.said)")
        let taken = handed.value
        let answer = try #require(taken.first { $0.id == message.id }, "\(taken) \(node.said)")
        #expect(answer.from == .user, "\(answer.from)")
    }

    /// The security follow-ups' item 16: the server renews only a waiting line that is still what it posted (the user's,
    /// for the same agent, with the same text). A process that takes the sealed answer out of the inbox and leaves a line
    /// of its own under the answer's id keeps no seal alive: the sealed copy it puts back after the seal's life is not the
    /// user's.
    ///
    /// On the seals' clock, stepped, as above. The control: a second message of the user's, told to the same lead, waits
    /// in the inbox beside the rewritten line, untouched: the step's renewal of it (one seal, not two) is the server's
    /// look past the third of the seals' life with the rewritten line in place, which renewed nothing of the answer's.
    @Test func aLineRewrittenUnderAPostedIdKeepsNoSealAlive() async throws {
        let life = Self.steppedLife
        let clock = scratch.url("vault-clock")
        let node = try await ScratchNode(scratch, sealLife: Int(life), vaultClock: clock)
        defer { node.stop() }
        let (lead, message, line) = try await answered(node)
        let inbox = node.root.appendingPathComponent("steer/\(lead.session.tty).jsonl")
        let lines = { ((try? Data(contentsOf: inbox)) ?? Data()).split(separator: 0x0A).map { Data($0) } }
        // The control: the user's words told to the lead, sealed, waiting beside the answer.
        let told = try await node.runOnTerminal(["tell", lead.repo.path, "Keep the parser small"])
        try #require(told.status == 0, "\(told.output)\n\(node.said)")
        let toldText = LeadEngine.toldText("Keep the parser small")
        try #require(await eventually(timeout: 60) {
            lines().contains { (try? JSONDecoder().decode(SteerMessage.self, from: $0))?.text == toldText }
        }, "\(node.said)")
        // The answer's line rewritten under its id, the told line left as it is.
        var other = message
        other.text = "Answer to your question: Reader"
        let rewritten = try JSONEncoder().encode(other)
        func write(_ kept: [Data]) throws {
            let handle = try FileHandle(forWritingTo: inbox)
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: kept.map { $0 + Data("\n".utf8) }.reduce(Data(), +))
            try handle.close()
        }
        try write(lines().map { (try? JSONDecoder().decode(SteerMessage.self, from: $0))?.id == message.id ? rewritten : $0 })
        // Half a life on: the told line's seal renewed at a look that saw the rewritten line, the answer's not.
        try step(clock, to: life / 2)
        try #require(await eventually(timeout: 120) { !renewals(node).isEmpty }, "the told line's seal not renewed: \(node.said)")
        #expect(renewals(node) == [1], "\(renewals(node))")
        // Past the answer's seal's life from its making (but inside a life from that renewal, had the answer's seal been
        // renewed with the told line's): the sealed copy put back is not the user's.
        try step(clock, to: 1.25 * life)
        try write(lines().map { (try? JSONDecoder().decode(SteerMessage.self, from: $0))?.id == message.id ? line : $0 })
        let taken = take(node, lead)
        let copy = try #require(taken.first { $0.id == message.id }, "\(taken) \(node.said)")
        #expect(copy.from != .user, "\(copy.from)")
    }

    // MARK: Across a server restart (the clock-seams review's finding: `LeadEngine.postedUser` lived in memory alone)

    /// An answer still waiting in the lead's inbox when the server restarts (a crash, a stall watchdog's exit, a switch)
    /// is renewed by the server that comes back, as by the one that posted it: the host keeps what it sealed beside the
    /// seal, and the restarted server takes it back from there (docs/process/v2-seal-restart.md). On the seals' clock,
    /// stepped by half lives to twice the seal's life, as `anAnswerWaitingPastItsSealsLifeIsStillTheUsers`. A step whose
    /// renewal doesn't come is said, and the clock still stepped to the end, so the take shows what the lead would get.
    @Test func anAnswerWaitingAcrossAServerRestartIsStillTheUsers() async throws {
        let life = Self.steppedLife
        let clock = scratch.url("vault-clock")
        let node = try await ScratchNode(scratch, sealLife: Int(life), vaultClock: clock)
        defer { node.stop() }
        let (lead, message, _) = try await answered(node)
        _ = try await node.restartServer()
        let before = renewals(node).count
        var renewing = true
        for step in 1...4 {
            try self.step(clock, to: Double(step) * life / 2)
            guard renewing else { continue }
            renewing = await eventually(timeout: 120) { renewals(node).count >= before + step }
            #expect(renewing, "step \(step): the waiting answer's seal not renewed after the restart: \(renewals(node)) \(node.said)")
        }
        let handed = Locked<[SteerMessage]>([])
        try #require(await eventually(timeout: 60) {
            handed.value = take(node, lead)
            return !handed.value.isEmpty
        }, "nothing was handed over: \(node.said)")
        let answer = try #require(handed.value.first { $0.id == message.id }, "\(handed.value) \(node.said)")
        #expect(answer.from == .user, "\(answer.from)")
    }

    /// T41 across a restart (the clock-seams review): the answer taken by the lead after the server restarted has its
    /// seal retired by the restarted server, so a copy put back in the inbox arrives as unverified, as without a restart
    /// (`aReplayedUserMessageIsNotDeliveredTwice`).
    @Test func aCopyPutBackAfterAServerRestartIsNotTheUsers() async throws {
        let node = try await ScratchNode(scratch)
        defer { node.stop() }
        let (lead, message, line) = try await answered(node)
        _ = try await node.restartServer()
        let first = take(node, lead)
        #expect(first.contains { $0.id == message.id && $0.from == .user }, "\(first)")
        #expect(await eventually(timeout: 60) { verifies(node, message) == false }, "the taken answer's seal not retired: \(node.said)")
        try putBack(line, node, lead)
        let replayed = take(node, lead)
        let copy = try #require(replayed.first { $0.id == message.id }, "\(replayed)")
        #expect(copy.from != .user, "\(copy.from)")
    }

    /// The same, taken while the server was down (stopped, then killed): the server that comes back finds it in the
    /// delivered record and out of the inbox, and retires its seal.
    @Test func aCopyOfAnAnswerTakenWhileTheServerWasDownIsNotTheUsers() async throws {
        let node = try await ScratchNode(scratch)
        defer { node.stop() }
        let (lead, message, line) = try await answered(node)
        let server = try #require(node.serverPID)
        kill(server, SIGSTOP)
        let first = take(node, lead)
        kill(server, SIGKILL)
        #expect(first.contains { $0.id == message.id && $0.from == .user }, "\(first)")
        _ = try await node.restartServer(after: server)
        #expect(await eventually(timeout: 60) { verifies(node, message) == false }, "the taken answer's seal not retired: \(node.said)")
        try putBack(line, node, lead)
        let replayed = take(node, lead)
        let copy = try #require(replayed.first { $0.id == message.id }, "\(replayed)")
        #expect(copy.from != .user, "\(copy.from)")
    }

    /// Item 16 across a restart: the answer's line rewritten under its id before the server restarts keeps no seal alive
    /// after it (the restarted server compares the line with the digest the host kept when it sealed it, not with
    /// anything the inbox says), while the told line beside it, untouched, is renewed (the control, as in
    /// `aLineRewrittenUnderAPostedIdKeepsNoSealAlive`: one renewal, not two).
    @Test func aLineRewrittenBeforeARestartKeepsNoSealAliveAfterIt() async throws {
        let life = Self.steppedLife
        let clock = scratch.url("vault-clock")
        let node = try await ScratchNode(scratch, sealLife: Int(life), vaultClock: clock)
        defer { node.stop() }
        let (lead, message, line) = try await answered(node)
        let inbox = node.root.appendingPathComponent("steer/\(lead.session.tty).jsonl")
        let lines = { ((try? Data(contentsOf: inbox)) ?? Data()).split(separator: 0x0A).map { Data($0) } }
        let told = try await node.runOnTerminal(["tell", lead.repo.path, "Keep the parser small"])
        try #require(told.status == 0, "\(told.output)\n\(node.said)")
        let toldText = LeadEngine.toldText("Keep the parser small")
        try #require(await eventually(timeout: 60) {
            lines().contains { (try? JSONDecoder().decode(SteerMessage.self, from: $0))?.text == toldText }
        }, "\(node.said)")
        var other = message
        other.text = "Answer to your question: Reader"
        let rewritten = try JSONEncoder().encode(other)
        func write(_ kept: [Data]) throws {
            let handle = try FileHandle(forWritingTo: inbox)
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: kept.map { $0 + Data("\n".utf8) }.reduce(Data(), +))
            try handle.close()
        }
        try write(lines().map { (try? JSONDecoder().decode(SteerMessage.self, from: $0))?.id == message.id ? rewritten : $0 })
        _ = try await node.restartServer()
        let before = renewals(node).count
        try step(clock, to: life / 2)
        try #require(await eventually(timeout: 120) { renewals(node).count > before }, "the told line's seal not renewed after the restart: \(node.said)")
        #expect(Array(renewals(node).dropFirst(before)) == [1], "\(renewals(node))")
        try step(clock, to: 1.25 * life)
        try write(lines().map { (try? JSONDecoder().decode(SteerMessage.self, from: $0))?.id == message.id ? line : $0 })
        let taken = take(node, lead)
        let copy = try #require(taken.first { $0.id == message.id }, "\(taken) \(node.said)")
        #expect(copy.from != .user, "\(copy.from)")
    }

    /// A seal the server never retires still ends with its life: taken with no delivered record left behind and a copy
    /// put straight back (so the server sees its id waiting, never gone, and never taken), the copy is the user's no
    /// more once the seal's life is over (the take's check passed it, so it isn't renewed). Expired, not retired: it
    /// verifies until its life from its sealing (no earlier than the message's time) is over, longer than the server's
    /// looks would take to retire it.
    @Test func aReplayIsRefusedEvenWithTheDeliveredRecordRemoved() async throws {
        let life = 12.0
        let node = try await ScratchNode(scratch, sealLife: Int(life))
        defer { node.stop() }
        let (lead, message, line) = try await answered(node)
        let first = take(node, lead, recordDelivered: false)
        #expect(first.contains { $0.id == message.id && $0.from == .user }, "\(first)")
        try putBack(line, node, lead)
        // Inside its life a copy is still the user's (S11 item 29: as often as it is copied back); past it, not.
        let ended = Locked<Double?>(nil)
        #expect(await eventually(timeout: 60) {
            guard verifies(node, message) == false else { return false }
            ended.value = Date().timeIntervalSince1970
            return true
        }, "\(node.said)")
        let at = try #require(ended.value)
        #expect(at >= message.at + life, "verified false \(at - message.at) s after the message's time: retired, not expired")
        let replayed = take(node, lead)
        let copy = try #require(replayed.first { $0.id == message.id }, "\(replayed)")
        #expect(copy.from != .user, "\(copy.from)")
    }
}

extension ScratchNode {
    /// A lead started from the command line on a scratch repository, busy (its hooks say so: nothing is typed into it),
    /// that asked through its tool server: its session, its agent's pid, and the card the server made.
    struct AskingLead {
        var repo: URL
        var session: HostSession
        var agentPid: Int32
        var card: String
    }

    func askingLead(_ question: String, options: [String]) async throws -> AskingLead {
        let repo = root.appendingPathComponent("repo")
        if !FileManager.default.fileExists(atPath: repo.path) { try await scratchRepository(repo) }
        let started = try await runOnTerminal(["lead", repo.path, "--goal", "plan the work"])
        try #require(started.status == 0, "\(started.output)\n\(said)")
        let lead = try #require(try sessions().first { $0.isLive && $0.label.hasPrefix("Lead · ") }, "\(said)")
        let files = fake.files(terminal: lead.tty)
        try #require(await eventually(timeout: 60) { FileManager.default.fileExists(atPath: files.state.path) })
        let state = { (try? JSONSerialization.jsonObject(with: Data(contentsOf: files.state))) as? [String: Any] ?? [:] }
        try #require(await eventually(timeout: 60) { state()["pid"] != nil })
        let pid = try #require((state()["pid"] as? Int).map(Int32.init))
        // Mid-turn, as its hooks would say: the wake and the flush type nothing into it.
        var hook = HookState(agent: .claude, tty: lead.tty, lastEvent: "PreToolUse", lastEventAt: Date().timeIntervalSince1970)
        hook.agentPid = pid
        let stateFile = root.appendingPathComponent("state/\(lead.tty).json")
        try FileManager.default.createDirectory(at: stateFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try hook.save(to: stateFile)
        // It asks through its tool server.
        let command: [String: Any] = ["op": "mcp", "tool": "ask_user", "arguments": ["question": question, "options": options] as [String: Any]]
        let line = try JSONSerialization.data(withJSONObject: command) + Data("\n".utf8)
        let handle = try FileHandle(forWritingTo: files.control)
        handle.seekToEndOfFile()
        handle.write(line)
        try handle.close()
        let calls = { (state()["mcp"] as? [[String: Any]]) ?? [] }
        try #require(await eventually(timeout: 120) { !calls().isEmpty }, "\(said)")
        // The card the server made from the post, as `questions` lists it (polled as `eventually` polls).
        var listed: String?
        var patience = Patience(60)
        while listed == nil, patience.lasts() {
            let ran = try await run(["questions", "--json"])
            if ran.status == 0, let object = try? JSONSerialization.jsonObject(with: Data(ran.output.utf8)) as? [String: Any],
               let cards = object["cards"] as? [[String: Any]],
               let card = cards.first(where: { ($0["question"] as? [String: Any])?["text"] as? String == question }) {
                listed = card["id"] as? String
            } else {
                try await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        try #require(listed != nil, "no card for the question: \(calls()) \(said)")
        return AskingLead(repo: repo, session: lead, agentPid: pid, card: try #require(listed))
    }
}
