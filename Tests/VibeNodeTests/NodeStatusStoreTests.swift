import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// The node's status as a stream, and a session's whole value (the live plan's B2, the live wire contract's §5): the
/// `node` collection's one entry is `status`'s result without its sessions and leads (their own collections) and with
/// the web's state, sent when a look finds it changed; a session's value is `status`'s eight fields, unchanged, and the
/// contract's twelve more.
struct NodeStatusStoreTests {
    private let scratch = Scratch()

    // MARK: a session's value

    private static func session() -> Session {
        var session = Session(tty: "pts/4", agent: .claude, pid: 4242, startedAt: Date(timeIntervalSince1970: 1_800_000_000),
                              cwd: "/home/u/acme-site/sub", project: "acme-site", task: "Login fix", status: .working,
                              statusSince: Date(timeIntervalSince1970: 1_800_000_100), detail: "Thinking", hasHooks: true,
                              inTerminalApp: false)
        session.hostID = UUID(uuidString: "3F6C2C1E-8A5B-4C1D-9E0F-2B7A6D5C4E3F")
        session.teamRole = .lead
        session.activity = "Run unit tests"
        session.activitySince = Date(timeIntervalSince1970: 1_800_000_200)
        session.startFolder = "/home/u/acme-site"
        session.transcriptPath = "/home/u/.claude/projects/x/abc.jsonl"
        session.backgroundJobs = [BackgroundJob(pid: 1, command: "sleep 1", startedAt: Date()), BackgroundJob(pid: 2, command: "sleep 2", startedAt: Date())]
        return session
    }

    @Test func aSessionsLiveValueHasStatussEightFieldsUnchanged() throws {
        let session = Self.session()
        let status = try #require(Requests.value(session).object)
        let live = try #require(session.liveValue.object)
        #expect(status.count == 8)
        for (name, value) in status { #expect(live[name] == value, "\(name)") }
        #expect(Set(live.keys).subtracting(status.keys) == ["shownStatus", "project", "task", "detail", "activity", "activitySince",
                                                            "startedAt", "hasHooks", "leadAsks", "startFolder", "backgroundJobs",
                                                            "hasTranscript", "name", "pausedUntil", "agentSession", "pid", "lead",
                                                            "boardTask"])
        #expect(live["id"] == .string("local:3f6c2c1e-8a5b-4c1d-9e0f-2b7a6d5c4e3f"))
        #expect(live["project"] == .string("acme-site") && live["task"] == .string("Login fix") && live["detail"] == .string("Thinking"))
        #expect(live["activity"] == .string("Run unit tests"))
        #expect(live["activitySince"] == .date(Date(timeIntervalSince1970: 1_800_000_200)))
        #expect(live["startedAt"] == .date(Date(timeIntervalSince1970: 1_800_000_000)))
        #expect(live["hasHooks"] == .bool(true) && live["leadAsks"] == .bool(false))
        #expect(live["startFolder"] == .string("/home/u/acme-site"))
        #expect(live["backgroundJobs"] == .int(2) && live["hasTranscript"] == .bool(true))
        #expect(live["shownStatus"] == .string("working"))
    }

    /// The user's node, 2026-12-05 (relayed by the lead): workers reached 320,000 to 340,000 tokens of context in 30
    /// minutes and nothing showed it. A Claude session's card carries its context from its transcript's last answer
    /// (input and cache read and written), left out while none is read.
    @Test func aSessionsCardCarriesItsContextFromItsLastAnswer() throws {
        let scratch = Scratch()
        let file = scratch.url("transcript.jsonl")
        let lines = [#"{"type":"user","timestamp":"2026-12-05T09:59:00.000Z","message":{"role":"user","content":"go on"}}"#,
                     #"{"type":"assistant","timestamp":"2026-12-05T10:00:00.000Z","message":{"role":"assistant","content":[],"usage":{"input_tokens":12,"cache_read_input_tokens":330000,"cache_creation_input_tokens":4000,"output_tokens":90}}}"#]
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
        var session = Self.session()
        session.contextTokens = LeadRotation.tail(path: file.path)?.contextTokens
        #expect(session.liveValue["contextTokens"] == .int(334_012))
        #expect(WireSchema.check(session.liveValue(prompt: nil, draft: nil), as: "session", strict: true) == nil)
        session.contextTokens = nil
        #expect(session.liveValue["contextTokens"] == nil)
    }

    // MARK: the inspector's facts (2026-11-21)

    @Test func aTeamsSessionNamesItsBoardByTheFolderTheHostStartedItIn() {
        let lead = Self.session()
        #expect(lead.liveValue["pid"] == .int(4242))
        #expect(lead.liveValue["lead"] == .string(NodeIds.project(root: "/home/u/acme-site")) && lead.liveValue["boardTask"] == .null)
        var worker = Self.session()
        worker.teamRole = .worker
        worker.startFolder = "/home/u/acme-site/.vibeswitcher/worktrees/login-fix/"
        #expect(worker.liveValue["lead"] == .string(NodeIds.project(root: "/home/u/acme-site")))
        #expect(worker.liveValue["boardTask"] == .string("login-fix"))
        // A worker whose folder isn't a lead's worktree, and a session with no role, are on no board.
        worker.startFolder = "/home/u/elsewhere"
        #expect(worker.liveValue["lead"] == .null && worker.liveValue["boardTask"] == .null)
        var plain = Self.session()
        plain.teamRole = nil
        #expect(plain.liveValue["lead"] == .null && plain.liveValue["boardTask"] == .null)
    }

    @Test func theHostsRecordGivesTheCommandMaskedAndTheSize() throws {
        let session = Self.session()
        var host = HostSession(id: try #require(session.hostID), tty: "pts/4", childPID: 4000, cwd: "/home/u/acme-site",
                               command: "ANTHROPIC_API_KEY=sk-ant-api03-abcdefghijklmnopqrstuvwxyz0123456789 claude --model opus",
                               label: "Claude", agent: "claude", title: "", startedAt: Date(timeIntervalSince1970: 1_800_000_000), cols: 132, rows: 40, exit: nil)
        let live = session.liveValue(prompt: nil, draft: nil, host: host, branch: "agent/login-fix")
        #expect(live["branch"] == .string("agent/login-fix"))
        #expect(live["size"] == .object(["cols": .int(132), "rows": .int(40)]))
        let command = try #require(live["command"]?.string)
        #expect(!command.contains("sk-ant-api03") && command.hasSuffix("claude --model opus"), "\(command)")
        host.command = nil
        #expect(session.liveValue(prompt: nil, draft: nil, host: host)["command"] == .null)
        // A session the host doesn't run: no command, no size, and no branch unless one was read.
        let alone = session.liveValue(prompt: nil, draft: nil)
        for name in ["command", "size", "branch"] { #expect(alone[name] == .null, "\(name)") }
    }

    @Test func shownStatusIsTheLeadsAsk() {
        var lead = Self.session()
        lead.status = .done
        lead.leadAsks = true
        #expect(lead.liveValue["status"] == .string("done"))
        #expect(lead.liveValue["shownStatus"] == .string("needs-you"))
        #expect(lead.liveValue["leadAsks"] == .bool(true))
        // A worker waiting on its lead shows as working.
        var worker = Self.session()
        worker.teamRole = .worker
        worker.status = .needsInput
        #expect(worker.liveValue["status"] == .string("needs-you") && worker.liveValue["shownStatus"] == .string("working"))
    }

    @Test func aSessionWithNoTranscriptSaysSo() {
        var session = Self.session()
        session.transcriptPath = nil
        session.hostID = nil
        session.startFolder = nil
        session.activity = nil
        session.activitySince = nil
        session.task = nil
        session.detail = nil
        session.backgroundJobs = []
        let live = session.liveValue
        #expect(live["hasTranscript"] == .bool(false))
        #expect(live["id"] == .string("local:pts/4") && live["hosted"] == .bool(false))
        // Every field is there, null when it holds nothing (the contract: present unless marked optional).
        for name in ["startFolder", "activity", "activitySince", "task", "detail"] { #expect(live[name] == .null, "\(name)") }
        #expect(live["backgroundJobs"] == .int(0))
    }

    // MARK: the node

    private struct NoHost: HostDialer {
        func connect(queue: DispatchQueue, patience: TimeInterval) throws -> HostConnection { throw HostLink.Failure("no host in this test") }
    }

    @Test func twoUntakenWakesShowOneNoticeUntilTheNextOrdinaryPrompt() async throws {
        let root = scratch.url("node")
        let project = scratch.url("projects").appendingPathComponent("project").path
        let tty = "ttys940"
        let pid: Int32 = 4242
        try BoardStore(root: project).update {
            $0.leadTTY = tty
            $0.leadPid = pid
        }
        let queue = DispatchQueue(label: "wake-notice")
        let link = HostLink(dialer: NoHost(), root: root, queue: queue)
        let notes = Locked<[String]>([])
        let engine = LeadEngine(root: root, nodeRoot: nil, link: link, clock: nil) { line in
            notes.mutate { $0.append(line) }
        }
        let requests = Requests(link: link, sessions: nil, rule: CardWorld.rule, root: root,
                                hostSocket: scratch.url("unused.sock").path, commit: "test", hostPID: 1)
        requests.engine = engine
        let item = SteerMessage(text: "The worker on parser is blocked.", from: .system("worker parser"), agentPid: pid, at: 1)
        try SteerInbox.post(item, tty: tty, root: root)
        for time in [10.0, 11 + LeadWake.heldFor] {
            #expect(SteerInbox.wake(tty: tty, agentPid: pid, root: root, now: time) { _ in true } != nil)
        }
        let notice = "The lead of project isn't taking its 1 report. Type any prompt to the lead to receive it."
        func refreshNotices() async -> (page: [String], status: [String]) {
            await offPool {
                queue.sync { engine.wake(root: project) }
                engine.reads.queue.sync {}
                return queue.sync {
                    let page = requests.statusNotices(reminders: [], forPage: true)
                    let status = requests.statusNotices(reminders: [], forPage: false)
                    return (page.filter { $0.contains("isn't taking") }, status.filter { $0.contains("isn't taking") })
                }
            }
        }
        for _ in 0..<3 {
            let notices = await refreshNotices()
            #expect(notices.page == [notice])
            #expect(notices.status == [notice])
        }
        #expect(notes.value.filter { $0.contains("isn't taking") }.count == 1)
        let prompt = ["hook_event_name": "UserPromptSubmit", "prompt": "what are we working on?"]
        let reply = try #require(SteerReply.answer(prompt, tty: tty, agentPid: pid, root: root) { _ in true })
        #expect(String(decoding: reply, as: UTF8.self).contains(item.text))
        #expect(SteerInbox.pending(tty: tty, root: root).isEmpty)
        #expect(SteerReply.answer(prompt, tty: tty, agentPid: pid, root: root) { _ in true } == nil)
        let cleared = await refreshNotices()
        #expect(cleared.page.isEmpty && cleared.status.isEmpty)
    }

    @Test func theNodesValueIsStatusWithoutSessionsAndLeads() async throws {
        let queue = DispatchQueue(label: "engine")
        let link = HostLink(dialer: NoHost(), root: scratch.url("link-root"), queue: queue)
        let requests = Requests(link: link, sessions: nil, rule: VoiceRule(mode: .weaker, scopes: [], uid: getuid(), says: "a test's"),
                                root: scratch.url("node-root"), hostSocket: "/nonexistent/host.sock", commit: "abc123", hostPID: 1)
        let web: NodeWire.Value = .object(["state": .string("listening"), "port": .int(47830), "tokens": .int(1), "connections": .int(2)])
        let store = NodeStatusStore(requests: requests, web: { web })
        queue.sync { store.look() }

        // The page's `status` (`forPage`: the notices a value of its own carries for the page left out, C3 and C4).
        var expected = try #require(queue.sync { requests.statusValue(forPage: true) }.object)
        #expect(expected["reopenOffer"] == .null && expected["promptAudits"] == .array([]))
        #expect(expected["sessions"] != nil && expected["leads"] != nil)
        expected["sessions"] = nil
        expected["leads"] = nil
        // The command line's own: what blocks a build switch now (`switch` reads it before its code).
        #expect(expected["switchBlockers"] == .array([]) && expected["switchParks"] == .array([]))
        expected["switchBlockers"] = nil
        expected["switchParks"] = nil
        expected["web"] = web
        #expect(store.changes.values == [NodeIds.node: .object(expected)])
        #expect(NodeStatusStore.webOff == .object(["state": .string("off"), "port": .null, "tokens": .int(0), "connections": .int(0)]))
    }

    // MARK: the machine (2026-11-29)

    @Test func theNodesValueNamesItsMachineInertAndCut() async throws {
        let queue = DispatchQueue(label: "engine")
        let link = HostLink(dialer: NoHost(), root: scratch.url("link-root"), queue: queue)
        let requests = Requests(link: link, sessions: nil, rule: VoiceRule(mode: .weaker, scopes: [], uid: getuid(), says: "a test's"),
                                root: scratch.url("node-root"), hostSocket: "/nonexistent/host.sock", commit: "abc123", hostPID: 1)
        let value = NodeStatusStore.value(status: queue.sync { requests.statusValue(forPage: true) }, web: NodeStatusStore.webOff)
        // This machine's own host name and system, in the `node` value the page reads, and as the schema says.
        let machine = try #require(value["machine"]?.object)
        #expect(machine["name"] == NodeMachine.current.map { .string($0.name) })
        #expect(machine["system"] == .string(NodeMachine.system))
        #if os(macOS)
        #expect(NodeMachine.system == "macos")
        #else
        #expect(NodeMachine.system == "linux")
        #endif
        #expect(WireSchema.check(.object(machine), as: "node.machine", strict: true) == nil)

        // The name as shown: a Mac's `.local` and a trailing dot dropped, trimmed.
        #expect(NodeMachine.value(hostName: "My-MacBook-Pro.local", system: "macos") == .init(name: "My-MacBook-Pro", system: "macos"))
        #expect(NodeMachine.shownName(" build-server.example.com. ") == "build-server.example.com")
        // Inert: a control, an escape or a direction override shown as a mark, never acting.
        let odd = try #require(NodeMachine.shownName("evil\u{1B}[31mhost\u{202E}gnp.exe"))
        #expect(!odd.unicodeScalars.contains { $0 == "\u{1B}" || $0 == "\u{202E}" } && odd.contains("\u{FFFD}"), "\(odd)")
        // Cut at 64 characters, with an ellipsis.
        let long = try #require(NodeMachine.shownName(String(repeating: "a", count: 300)))
        #expect(long.count == NodeMachine.nameLimit + 1 && long.hasSuffix("…"))
        // Nothing to show: no machine at all (the page then falls back in words).
        #expect(NodeMachine.value(hostName: "  ", system: "linux") == nil && NodeMachine.value(hostName: nil, system: "linux") == nil)
        #expect(NodeMachine.value(hostName: ".local", system: "linux") == nil)
        // A system this build doesn't know isn't sent as one the schema refuses.
        #expect(NodeMachine.value(hostName: "box", system: "plan9")?.system == "linux")
    }

    /// A store on a status that says what `said` holds, watching `watched`, and what it sent.
    private final class Node: @unchecked Sendable {
        let queue = DispatchQueue(label: "engine")
        let said = Locked<[String: NodeWire.Value]>(["node": .string("local"), "notices": .array([]), "accepted": .array([]),
                                                      "sessions": .array([]), "leads": .array([])])
        let watched = Changes<Int>()
        let store: NodeStatusStore
        let got = Got<NodeWire.Value>()
        private var subscription: Subscription?

        init(clock: NodeClock? = nil) {
            store = NodeStatusStore(queue: queue, status: { [said] in .object(said.value) })
            subscription = store.changes.subscribe { [got] in got.add($0) }
            queue.sync { [self] in
                store.watch(watched)
                store.start(clock: clock)
            }
        }
    }

    @Test func aNewNoticeIsADelta() async throws {
        // The start's look is the first delta.
        let node = Node()
        #expect(await eventually { node.got.deltas.count == 1 })
        #expect(node.got.deltas[0].id == NodeIds.node)
        #expect(node.got.deltas[0].value?["sessions"] == nil && node.got.deltas[0].value?["web"] == NodeStatusStore.webOff)

        // A notice comes while a store the node watches changes: that change is the look, no call from anyone.
        node.said.mutate { $0["notices"] = .array([.string("the host restarted")]) }
        node.watched.send("card", 1)
        #expect(await eventually { node.got.deltas.count == 2 })
        #expect(node.got.deltas[1].value?["notices"] == .array([.string("the host restarted")]))
    }

    @Test func aLookThatFindsNothingNewSendsNothing() async throws {
        let node = Node()
        // The start's look, taken before the next (the store folds what its subscriber hasn't taken yet).
        #expect(await eventually { node.got.deltas.count == 1 })
        node.queue.sync {
            node.store.look()
            node.store.look()
        }
        node.watched.send("a", 1)
        node.watched.send("a", 2)
        node.queue.sync { node.store.look() }
        // A marker: once its delta is in, any before it would have been.
        node.said.mutate { $0["notices"] = .array([.string("marker")]) }
        node.queue.sync { node.store.look() }
        #expect(await eventually { node.got.deltas.count >= 2 })
        node.queue.sync {}
        #expect(node.got.deltas.count == 2, "\(node.got.deltas)")
        #expect(node.got.deltas[1].value?["notices"] == .array([.string("marker")]))
    }

    @Test func anAcceptedRequestIsADelta() async throws {
        let node = Node()
        node.queue.sync { node.store.look() }
        #expect(await eventually { node.got.deltas.count == 1 })
        let accepted: NodeWire.Value = .object(["kind": .string("answer"), "action": .string("6f1d2a34-9b8c-4e7d-a1f0-3c5b7d9e2f46"),
                                                "subject": .string("local:card:x"), "at": .date(Date(timeIntervalSince1970: 1_800_000_000)),
                                                "pid": .int(41822), "cgroup": .null, "commandLine": .array([.string("vibeswitcher")])])
        node.said.mutate { $0["accepted"] = .array([accepted]) }
        // `Requests` keeps an accepted request and acts on it (`acting`), where the integration looks.
        node.queue.sync { node.store.look() }
        #expect(await eventually { node.got.deltas.count == 2 })
        #expect(node.got.deltas[1].value?["accepted"] == .array([accepted]))
    }

    @Test func eachRefreshLooks() async throws {
        let time = DrivenTime()
        let clock = time.clock()
        let node = Node(clock: clock)
        // The start's look, taken before the next (the store folds what its subscriber hasn't taken yet).
        #expect(await eventually { node.got.deltas.count == 1 })
        node.said.mutate { $0["notices"] = .array([.string("seen at a refresh")]) }
        // The start's look found none; the first refresh finds it.
        time.run(until: Double(NodeStatusStore.refreshEvery) + 0.5)
        #expect(await eventually { node.got.deltas.count == 2 })
        #expect(node.got.deltas[1].value?["notices"] == .array([.string("seen at a refresh")]))
        node.queue.sync { node.store.stop() }
        node.said.mutate { $0["notices"] = .array([]) }
        time.run(until: Double(NodeStatusStore.refreshEvery) * 3 + 0.5)
        node.queue.sync {}
        #expect(node.got.deltas.count == 2, "a stopped store looks no more")
        withExtendedLifetime(clock) {}
    }
}
