import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode
import VibePlatform

/// The leads a host restart ended, reopened by the node itself (`RestartResume.swift`; the owner's report of 2026-12-10:
/// after the Mac restarted `lead --resume` was refused, "its hooks never named its transcript", the ethpq lead started
/// fresh and its 123 inbox messages stayed on the old session). On an engine with no host (runs on the Mac and Linux):
/// the record names the lead's conversation without its hook; nothing starts while the node is locked, one reopen once
/// it's unlocked, in the same conversation, or fresh with one notice when its transcript doesn't check out; off, nothing.
/// The whole path on a node: `RestartResumeTests` (Linux).
@Suite(.serialized, .timeLimit(.minutes(5)))
struct RestartReopenByItselfTests {
    private let scratch = Scratch()

    /// An engine with no host, its home a scratch folder, and a repository folder for its lead.
    private func world(unlocked: Locked<Bool>? = nil, byItself: Bool? = true,
                       start: ((String, Bool, @escaping (LeadEngine.StartOutcome) -> Void) -> Void)? = nil,
                       before: ((_ root: URL, _ repo: URL) throws -> Void)? = nil) throws -> (LeadEngine, DispatchQueue, URL, URL) {
        let queue = DispatchQueue(label: "reopen-by-itself")
        let root = scratch.url("node")
        let home = scratch.url("home")
        let repo = scratch.url("repo")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try before?(root, repo)
        var options = LeadEngine.Options()
        options.home = home.path
        options.reopensByItself = byItself
        if let unlocked { options.unlockedForTests = { unlocked.value } }
        options.reopenStartForTests = start
        let link = HostLink(dialer: ConnectorDialer(path: scratch.url("no-host.sock").path), root: root, queue: queue)
        let engine = LeadEngine(root: root, nodeRoot: nil, link: link, clock: nil, options: options)
        // No host to post a held message to: no retries that would write after the test.
        engine.heldRetryDelays = []
        return (engine, queue, home, repo)
    }

    /// Every write the engine queued has landed (its queue, then `reads`, where `engine.json` is written, twice over for
    /// what one hands the other): none lands in the scratch after it's removed.
    private func settle(_ engine: LeadEngine, _ queue: DispatchQueue) {
        for _ in 0..<3 {
            queue.sync {}
            engine.reads.queue.sync {}
        }
    }

    /// Claude's transcript of the lead of `repo`, as Claude writes it for `--name lead-repo`.
    private func transcript(home: URL, repo: URL, conversation: String, name: String? = nil) throws -> URL {
        let name = name ?? LeadEngine.leadName(root: repo.path)
        let url = home.appendingPathComponent(".claude/projects")
            .appendingPathComponent(RecentProjects.claudeSlug(for: repo.resolvingSymlinksInPath().path))
            .appendingPathComponent("\(conversation).jsonl")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (#"{"type":"agent-name","agentName":"\#(name)","sessionId":"\#(conversation)"}"# + "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// (1) A lead that ran a turn and whose hook never named its transcript (the Mac's node, 2026-12-10: no hook state
    /// reached its root), then a host restart with no clean shutdown: its record names its conversation, found in
    /// Claude's folder for its root, so `--resume` isn't refused for want of it.
    @Test func aLeadWhoseHookNamedNoTranscriptKeepsItsConversation() async throws {
        let (engine, queue, home, repo) = try world()
        let session = UUID()
        let conversation = UUID().uuidString.lowercased()
        queue.sync {
            engine.noteStarted(root: repo.path, session: session, run: LeadLaunch.Run(model: "opus"), resumed: nil)
            engine.leads.lead(root: repo.path) {
                $0.session = session
                $0.bound = session.uuidString
            }
        }
        // Its first turn written; no hook state anywhere.
        _ = try transcript(home: home, repo: repo, conversation: conversation)
        queue.sync { engine.noteReopen() }
        let kept = await eventually(timeout: 30) { queue.sync { engine.reopen[repo.path]?.conversation } == conversation }
        #expect(kept, "\(String(describing: queue.sync { engine.reopen[repo.path] })) \(queue.sync { engine.leads.lead(root: repo.path) })")
        let refusal = queue.sync { () -> String? in
            engine.knownLeads = [repo.path]
            engine.hostRestarted(at: 2_000, before: 1_000)
            return engine.reopenRefusal(root: repo.path)
        }
        #expect(refusal == nil, "\(refusal ?? "")")
        let record = try #require(queue.sync { engine.reopen[repo.path] })
        #expect((try? LeadEngine.resumable(record, root: repo.path, home: home.path).get())?.conversation == conversation)
        settle(engine, queue)
    }

    /// (2) After the restart the node reopens the lead by itself, but not while it's locked: once unlocked, one start, in
    /// its same conversation; asked again while that start is under way, or after it, nothing more. A root without a record
    /// (no lead the node started ran there) is never started.
    @Test func aRestartReopensTheLeadOnceTheNodeIsUnlockedAndOnce() async throws {
        let unlocked = Locked(false)
        let (engine, queue, home, repo) = try world(unlocked: unlocked)
        let conversation = UUID().uuidString.lowercased()
        let path = try transcript(home: home, repo: repo, conversation: conversation)
        let other = scratch.url("held-only").path
        let starts = Locked<[(root: String, resume: Bool)]>([])
        let finish = Locked<((LeadEngine.StartOutcome) -> Void)?>(nil)
        let start: (String, Bool, @escaping (LeadEngine.StartOutcome) -> Void) -> Void = { root, resume, done in
            starts.mutate { $0.append((root, resume)) }
            finish.value = done
        }
        queue.sync {
            engine.reopen[repo.path] = EngineState.Reopen(session: UUID().uuidString, conversation: conversation, transcript: path.path)
            engine.knownLeads = [repo.path, other]
            engine.hostRestarted(at: 2_000, before: 1_000)
        }
        #expect(queue.sync { engine.hostRestart?.reopening } == [repo.path], "only the root a lead the node started ran in")
        queue.sync { engine.reopenEndedLeads(start: start) }
        // Whatever was going to start while locked would have by the time a later queue pass runs: nothing did.
        queue.sync {}
        #expect(starts.value.isEmpty, "locked: nothing starts")

        unlocked.value = true
        queue.sync { engine.reopenEndedLeads(start: start) }
        #expect(await eventually(timeout: 30) { starts.value.count == 1 })
        #expect(starts.value.first?.root == repo.path && starts.value.first?.resume == true, "\(starts.value)")
        queue.sync { engine.reopenEndedLeads(start: start) }
        queue.sync {}
        #expect(starts.value.count == 1, "under way: not started twice")

        let done = try #require(finish.value)
        done(.started(session: UUID(), program: "claude", notes: []))
        #expect(await eventually(timeout: 30) { queue.sync { engine.hostRestart?.reopening } == nil })
        queue.sync { engine.reopenEndedLeads(start: start) }
        queue.sync {}
        #expect(starts.value.count == 1, "started: never again")
        #expect(queue.sync { engine.reopenByItselfNotices }.isEmpty, "\(queue.sync { engine.reopenByItselfNotices })")
        settle(engine, queue)
    }

    /// Nothing held: the welcome that brings the restart (unlocked) is all it takes, the reopen starts from it, in its
    /// same conversation, nothing typed and nothing asked.
    @Test func nothingHeldTheLeadReopensAtTheWelcome() async throws {
        let starts = Locked<[Bool]>([])
        let (engine, queue, home, repo) = try world(unlocked: Locked(true)) { _, resume, _ in starts.mutate { $0.append(resume) } }
        let conversation = UUID().uuidString.lowercased()
        let path = try transcript(home: home, repo: repo, conversation: conversation)
        queue.sync {
            engine.reopen[repo.path] = EngineState.Reopen(session: UUID().uuidString, conversation: conversation, transcript: path.path)
            engine.knownLeads = [repo.path]
            engine.hostRestarted(at: 2_000, before: 1_000)
        }
        #expect(await eventually(timeout: 30) { starts.value.count == 1 })
        #expect(starts.value == [true], "\(starts.value)")
        settle(engine, queue)
    }

    /// Held: the first look refuses the reopen and no lead opens; its retry, once the owner accepted the cards, opens
    /// one, once: later passes start nothing more.
    @Test func heldNoLeadOpensUntilTheAcceptThenOneOnce() async throws {
        let starts = Locked<[Bool]>([])
        let finish = Locked<((LeadEngine.StartOutcome) -> Void)?>(nil)
        let (engine, queue, home, repo) = try world(unlocked: Locked(true)) { _, resume, done in
            starts.mutate { $0.append(resume) }
            finish.value = done
        }
        let conversation = UUID().uuidString.lowercased()
        let path = try transcript(home: home, repo: repo, conversation: conversation)
        queue.sync {
            engine.reopen[repo.path] = EngineState.Reopen(session: UUID().uuidString, conversation: conversation, transcript: path.path)
            engine.knownLeads = [repo.path]
            engine.hostRestarted(at: 2_000, before: 1_000)
        }
        #expect(await eventually(timeout: 30) { starts.value.count == 1 })
        // The first look refuses it, as it refuses a typed start: no lead.
        queue.sync { engine.firstLooksOwed[repo.path] = LeadEngine.FirstLookOwed(project: "repo", root: repo.path, branch: "main", held: 5, headOwed: false) }
        let refuse = try #require(finish.value)
        refuse(.refused("repo's first look waits on you (5 things its config holds)"))
        #expect(await eventually(timeout: 30) { queue.sync { engine.reopens.retryAt[repo.path] } != nil })
        #expect(queue.sync { engine.hostRestart?.reopening } == [repo.path])
        // The owner accepts; the retry is due: one start, which opens the lead.
        queue.sync {
            engine.firstLooksOwed[repo.path] = nil
            engine.reopens.retryAt[repo.path] = Date.distantPast
            engine.reopenEndedLeads()
        }
        #expect(await eventually(timeout: 30) { starts.value.count == 2 })
        let open = try #require(finish.value)
        open(.started(session: UUID(), program: "claude", notes: []))
        #expect(await eventually(timeout: 30) { queue.sync { engine.hostRestart?.reopening } == nil })
        queue.sync { engine.reopenEndedLeads() }
        queue.sync {}
        #expect(starts.value == [true, true], "once: \(starts.value)")
        settle(engine, queue)
    }

    /// A record whose transcript doesn't pass `resumable` (here outside the agents' folders) is started fresh, never
    /// resumed, and leaves one notice naming the lead and why.
    @Test func aRecordThatFailsItsChecksGetsAFreshLeadAndOneNotice() async throws {
        let starts = Locked<[Bool]>([])
        let finish = Locked<((LeadEngine.StartOutcome) -> Void)?>(nil)
        let (engine, queue, _, repo) = try world(unlocked: Locked(true)) { _, resume, done in
            starts.mutate { $0.append(resume) }
            finish.value = done
        }
        let conversation = UUID().uuidString.lowercased()
        let outside = scratch.url("forged").appendingPathComponent("\(conversation).jsonl")
        try FileManager.default.createDirectory(at: outside.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #"{"agentName":"\#(LeadEngine.leadName(root: repo.path))"}"#.write(to: outside, atomically: true, encoding: .utf8)
        queue.sync {
            engine.reopen[repo.path] = EngineState.Reopen(session: UUID().uuidString, conversation: conversation, transcript: outside.path)
            engine.knownLeads = [repo.path]
            engine.hostRestarted(at: 2_000, before: 1_000)
        }
        #expect(await eventually(timeout: 30) { finish.value != nil })
        #expect(starts.value == [false], "fresh, not resumed")
        let finishing = try #require(finish.value)
        finishing(.started(session: UUID(), program: "claude", notes: []))
        #expect(await eventually(timeout: 30) { !queue.sync { engine.reopenByItselfNotices }.isEmpty })
        let notices = queue.sync { engine.reopenByItselfNotices }
        #expect(notices.count == 1 && notices[0].contains("started a fresh lead for repo") && notices[0].contains("isn't a Claude transcript inside the agents' folders"),
                "\(notices)")
        #expect(queue.sync { engine.restartNotices }.contains(notices[0]))
        settle(engine, queue)
    }

    /// A reopen the project's first look holds (the vault's gate, unchanged) waits and is tried again later, and is
    /// still the node's to do; a refusal for any other reason ends it, said.
    @Test func aReopenTheFirstLookHoldsWaitsAndOtherRefusalsEndIt() async throws {
        let finish = Locked<((LeadEngine.StartOutcome) -> Void)?>(nil)
        let count = Locked(0)
        let start: (String, Bool, @escaping (LeadEngine.StartOutcome) -> Void) -> Void = { _, _, done in
            count.mutate { $0 += 1 }
            finish.value = done
        }
        let (engine, queue, home, repo) = try world(unlocked: Locked(true), start: start)
        let conversation = UUID().uuidString.lowercased()
        let path = try transcript(home: home, repo: repo, conversation: conversation)
        queue.sync {
            engine.reopen[repo.path] = EngineState.Reopen(session: UUID().uuidString, conversation: conversation, transcript: path.path)
            engine.knownLeads = [repo.path]
            engine.hostRestarted(at: 2_000, before: 1_000)
        }
        #expect(await eventually(timeout: 30) { finish.value != nil })
        queue.sync {
            engine.firstLooksOwed[repo.path] = LeadEngine.FirstLookOwed(project: "repo", root: repo.path, branch: "main", held: 2, headOwed: false)
        }
        let finishing = try #require(finish.value)
        finishing(.refused("repo's first look waits on you"))
        #expect(await eventually(timeout: 30) { queue.sync { engine.reopens.retryAt[repo.path] } != nil })
        queue.sync { engine.reopenEndedLeads(start: start) }
        queue.sync {}
        #expect(count.value == 1, "not before its retry")
        #expect(queue.sync { engine.hostRestart?.reopening } == [repo.path], "still the node's to reopen")
        #expect(queue.sync { engine.leadRestartNotices }.contains { $0.contains("reopens its lead by itself") && $0.contains("config held") })

        // Its retry comes; refused for another reason: over, said.
        queue.sync {
            engine.reopens.retryAt[repo.path] = Date.distantPast
            engine.firstLooksOwed[repo.path] = nil
            engine.reopenEndedLeads(start: start)
        }
        #expect(await eventually(timeout: 30) { count.value == 2 })
        let again = try #require(finish.value)
        again(.refused("the session host is gone (test)"))
        #expect(await eventually(timeout: 30) { queue.sync { engine.hostRestart?.reopening } == nil })
        #expect(queue.sync { engine.reopenByItselfNotices }.contains { $0.contains("couldn't reopen the lead of repo") && $0.contains("host is gone") })
        settle(engine, queue)
    }

    /// `restart_reopens_leads` off: the restart arms nothing, nothing starts, and `status` offers `--resume` as before.
    /// The setting is the node's own (`settings.plist`), on by default.
    @Test func offTheNodeReopensNothing() throws {
        let (engine, queue, home, repo) = try world(unlocked: Locked(true), byItself: false)
        let path = try transcript(home: home, repo: repo, conversation: "c0ffee00-0000-4000-8000-000000000000")
        let started = Locked(0)
        queue.sync {
            engine.reopen[repo.path] = EngineState.Reopen(session: UUID().uuidString, conversation: "c0ffee00-0000-4000-8000-000000000000", transcript: path.path)
            engine.knownLeads = [repo.path]
            engine.hostRestarted(at: 2_000, before: 1_000)
            engine.reopenEndedLeads { _, _, _ in started.mutate { $0 += 1 } }
        }
        queue.sync {}
        #expect(started.value == 0)
        #expect(queue.sync { engine.hostRestart?.reopening } == nil)
        #expect(queue.sync { engine.leadRestartNotices }.contains { $0.contains("--resume") })
        let files = NodeSettings.Files(root: scratch.url("settings-node"))
        try FileManager.default.createDirectory(at: files.root, withIntermediateDirectories: true)
        let shown = { NodeSettings.node(files: files).first { $0.setting.key == "restart_reopens_leads" }?.value }
        #expect(shown() == "on")
        let setting = try #require(NodeSettings.setting("restart_reopens_leads"))
        _ = try NodeSettings.setNode(setting, to: NodeSettings.parse(setting, "off").get(), files: files)
        #expect(shown() == "off")
        #expect(!LeadEngine.reopensByItself(files.preferences))
        settle(engine, queue)
    }

    /// (3) After a reboot the old lead's pid is often another process's: the inbox a reopen (or the fresh lead that
    /// follows) takes is still the old lead's when the process by that pid started at another time than its agent did;
    /// one that started then, or whose start isn't known, is taken as the old lead still running, as before.
    @Test func aRecycledPidLeavesTheOldInboxToTheLeadThatFollows() {
        let session = UUID().uuidString
        let pid = getpid()
        let named = LeadAgent(pid: pid, tty: "ttys001", session: session)
        var record = EngineState.Reopen(session: session)
        record.tty = "ttys001"
        record.pid = pid
        // Recorded before this process started: the pid is someone else's now.
        record.pidStartedAt = 1_000
        #expect(LeadEngine.reopenedLead(named, record: record, resumed: true, hosted: [], records: [:], root: "/r")?.pid == pid)
        #expect(LeadEngine.reopenedLead(named, record: record, resumed: false, hosted: [], records: [:], root: "/r") == nil,
                "neither a reopen nor the node's fresh lead: nothing taken")
        // Its start unknown, or this very process: taken as running.
        record.pidStartedAt = nil
        #expect(LeadEngine.reopenedLead(named, record: record, resumed: true, hosted: [], records: [:], root: "/r") == nil)
        #expect(LeadEngine.oldAgentRuns(pid, startedAt: nil))
        #expect(!LeadEngine.oldAgentRuns(pid, startedAt: 1_000))
        // Another user's process by that pid (root's, after a reboot) isn't the user's old agent, its start known or not.
        // Found by its owner, not assumed to be pid 1: in a rootless container (linuxhost's CI) pid 1 is this user's own.
        // Pid 1 when it is another user's (the Mac's launchd, a Linux host's init); else the first live process of
        // another user. Only where none runs (every process this user's: a container of one user) is there none to check.
        let foreign = ([1] + (Platform.Processes.allPids() ?? [])).first { pid in
            guard pid > 0, pid != getpid(), case .record(let info) = Platform.Processes.record(pid) else { return false }
            return info.uid != geteuid()
        }
        if geteuid() != 0, let foreign {
            #expect(!LeadEngine.oldAgentRuns(foreign, startedAt: nil), "pid \(foreign), another user's")
            #expect(!LeadEngine.oldAgentRuns(foreign, startedAt: 1_000), "pid \(foreign), another user's")
        }
    }

    /// (c), the owner's 123 messages of 2026-12-10: every message that waited for the lead the restart ended reaches the
    /// lead that follows (reopened or fresh: both carry it in `prepare`, before the new lead runs), each once and in the
    /// order sent. A second host restart with 12 read, 38 posted to the lead between but unread and 73 still held loses
    /// none (the carried held are kept, what else was held is dropped as before) and repeats none: the 38 its inbox
    /// held are carried to the third lead ahead of the 73. Both old inboxes end empty.
    @Test func everyMessageTheOldLeadWaitedOnReachesTheLeadThatFollowsOnceInOrder() async throws {
        let (engine, queue, _, repo) = try world(unlocked: Locked(false))
        let project = NodeIds.project(root: repo.path)
        let first = LeadAgent(pid: Self.unusedPid(), tty: "ttys077", session: "first")
        for n in 0..<123 {
            try SteerInbox.post(SteerMessage(text: "old \(n)", from: .lead("worker-\(n)"), agentPid: first.pid), tty: first.tty, root: engine.root)
        }
        // The second lead's start (`prepare`): all of it taken, held for the lead.
        let taken = LeadEngine.takeWaiting(for: first, root: engine.root)
        #expect(taken.taken.count == 123 && taken.left == 0)
        #expect(SteerInbox.pending(tty: first.tty, root: engine.root).isEmpty, "nothing stays on the dead session")
        queue.sync {
            engine.holdCarried(root: repo.path, taken.taken)
            engine.leads.hold(.init(text: "for the lead that ended", from: .system("test")), root: repo.path)
        }
        #expect(queue.sync { (engine.leads.held[project] ?? []).map(\.text) } == (0..<123).map { "old \($0)" } + ["for the lead that ended"])
        #expect(queue.sync { engine.stateAtRest().carried?[repo.path]?.count } == 123, "kept at rest")
        // The second lead read 12; 38 more were posted to its inbox, unread.
        let second = LeadAgent(pid: Self.unusedPid() - 1, tty: "ttys078", session: "second")
        let delivered = Locked<[String]>([])
        func deliver(_ count: Int, into inbox: LeadAgent? = nil) throws {
            let batch = queue.sync { Array((engine.leads.held[project] ?? []).prefix(count)) }
            for message in batch {
                if let inbox {
                    try SteerInbox.post(SteerMessage(text: message.text, from: message.from, agentPid: inbox.pid), tty: inbox.tty, root: engine.root)
                } else {
                    delivered.mutate { $0.append(message.text) }
                }
                queue.sync { engine.leads.delivered(project: project, order: message.order) }
            }
        }
        try deliver(12)
        try deliver(38, into: second)
        // A second host restart: the 73 carried stay held, nothing else does.
        queue.sync {
            engine.knownLeads = [repo.path]
            engine.hostRestarted(at: 2_000, before: 1_000)
        }
        #expect(queue.sync { (engine.leads.held[project] ?? []).map(\.text) } == (50..<123).map { "old \($0)" })
        // Meanwhile a message comes for the lead, and the first held one's post is under way (it finds no lead: the
        // blind check's race). The third lead's start takes the second's inbox: ahead of the 73, the one being posted
        // keeping its place by its own order, what came after the restart last.
        let posting = try #require(queue.sync { engine.leads.held[project]?.first })
        queue.sync {
            engine.leads.hold(.init(text: "after the restart", from: .system("test")), root: repo.path)
            engine.sendingHeld.insert(repo.path)
        }
        let again = LeadEngine.takeWaiting(for: second, root: engine.root)
        #expect(again.taken.count == 38 && again.left == 0)
        queue.sync { engine.holdCarried(root: repo.path, again.taken) }
        #expect(queue.sync { (engine.leads.held[project] ?? []).map(\.text) } == (12..<123).map { "old \($0)" } + ["after the restart"])
        #expect(queue.sync { engine.leads.held[project]?.first { $0.id == posting.id }?.order } == posting.order, "the post under way keeps its order")
        let orders = queue.sync { (engine.leads.held[project] ?? []).compactMap(\.order) }
        #expect(Set(orders).count == orders.count && orders == orders.sorted(), "each its own place")
        queue.sync { _ = engine.sendingHeld.remove(repo.path) }
        try deliver(200)
        #expect(delivered.value == (0..<123).map { "old \($0)" } + ["after the restart"], "every message once, in order: \(delivered.value)")
        #expect(SteerInbox.pending(tty: second.tty, root: engine.root).isEmpty)
        #expect(queue.sync { engine.stateAtRest().carried } == nil)
        settle(engine, queue)
    }

    /// The blind check's first: `engine.json` is any process's to write, and a forged entry naming another project's live
    /// lead (its terminal, pid and session as this root's reopen record, ids as carried) pulls nothing from that lead's
    /// inbox. Nothing but a start's `prepare` takes an inbox, through `reopenedLead`, which refuses a terminal a live
    /// session holds.
    @Test func aForgedEngineStateCantPullAnotherLiveLeadsInbox() async throws {
        let other = LeadAgent(pid: Self.unusedPid(), tty: "ttys066", session: UUID().uuidString)
        var record = EngineState.Reopen(session: other.session ?? "")
        record.tty = other.tty
        record.pid = other.pid
        let starts = Locked(0)
        let (engine, queue, _, repo) = try world(unlocked: Locked(true), start: { _, _, _ in starts.mutate { $0 += 1 } }) { root, repo in
            for n in 0..<5 {
                try SteerInbox.post(SteerMessage(text: "for the other lead \(n)", from: .lead("w"), agentPid: other.pid), tty: other.tty, root: root)
            }
            var forged = EngineState(hostStartedAt: 1_000, leads: [repo.path], reopen: [repo.path: record])
            forged.carried = [repo.path: SteerInbox.pending(tty: other.tty, root: root).map(\.id)]
            try forged.save(root: root)
        }
        queue.sync {
            engine.hostRestarted(at: 2_000, before: 1_000)
            engine.reopenEndedLeads()
            engine.noteReopen()
        }
        queue.sync {}
        // The node's own reopen ran on the forged record (armed, unlocked): its start is `prepare`'s, which takes an
        // inbox only through `reopenedLead`, below.
        #expect(await eventually(timeout: 30) { starts.value == 1 })
        #expect(SteerInbox.pending(tty: other.tty, root: engine.root).count == 5, "the other lead's inbox is whole")
        #expect(queue.sync { engine.leads.held[NodeIds.project(root: repo.path)] } == nil)
        let live = HostSession(id: UUID(), tty: other.tty, childPID: 100, cwd: "/other", command: nil, label: "Lead · other", agent: nil, title: "",
                               startedAt: Date(), cols: 80, rows: 24, exit: nil)
        #expect(LeadEngine.reopenedLead(other, record: record, resumed: true, hosted: [live], records: [repo.path: record], root: repo.path,
                                        alive: { _ in false }) == nil, "a start's take refuses the live lead's terminal")
        settle(engine, queue)
    }

    /// The blind check's second: after a reboot the new lead may get the old one's terminal and pid. The old inbox is
    /// carried in `prepare`, before the new lead runs, and nothing takes from that terminal after: the new lead's own
    /// messages there stay its own; a later start refuses the terminal its live session holds.
    @Test func aNewLeadOnTheOldTerminalAndPidKeepsItsOwnInbox() async throws {
        let starts = Locked(0)
        let (engine, queue, _, repo) = try world(unlocked: Locked(true), start: { _, _, _ in starts.mutate { $0 += 1 } })
        let old = LeadAgent(pid: Self.unusedPid(), tty: "ttys055", session: UUID().uuidString)
        for n in 0..<3 {
            try SteerInbox.post(SteerMessage(text: "old \(n)", from: .lead("w"), agentPid: old.pid), tty: old.tty, root: engine.root)
        }
        let carried = LeadEngine.takeWaiting(for: old, root: engine.root)
        queue.sync { engine.holdCarried(root: repo.path, carried.taken) }
        // The new lead runs on the same terminal with the same pid; its own messages come.
        for n in 0..<2 {
            try SteerInbox.post(SteerMessage(text: "new \(n)", from: .lead("w"), agentPid: old.pid), tty: old.tty, root: engine.root)
        }
        var armed = EngineState.Reopen(session: old.session ?? "")
        armed.tty = old.tty
        armed.pid = old.pid
        queue.sync {
            engine.reopen[repo.path] = armed
            engine.knownLeads = [repo.path]
            engine.hostRestarted(at: 2_000, before: 1_000)
            engine.noteReopen()
        }
        #expect(await eventually(timeout: 30) { starts.value == 1 })
        queue.sync {}
        #expect(SteerInbox.pending(tty: old.tty, root: engine.root).map(\.text) == ["new 0", "new 1"])
        #expect(queue.sync { (engine.leads.held[NodeIds.project(root: repo.path)] ?? []).map(\.text) } == ["old 0", "old 1", "old 2"])
        var record = EngineState.Reopen(session: old.session ?? "")
        record.tty = old.tty
        record.pid = old.pid
        let live = HostSession(id: UUID(), tty: old.tty, childPID: 100, cwd: repo.path, command: nil, label: "Lead · repo", agent: nil, title: "",
                               startedAt: Date(), cols: 80, rows: 24, exit: nil)
        #expect(LeadEngine.reopenedLead(old, record: record, resumed: true, hosted: [live], records: [repo.path: record], root: repo.path,
                                        alive: { _ in false }) == nil)
        settle(engine, queue)
    }

    /// A pid no process has now.
    static func unusedPid() -> Int32 {
        var pid: Int32 = 99_000
        while kill(pid, 0) == 0 || errno != ESRCH { pid -= 1 }
        return pid
    }

    /// Only a lead that ran until the host ended is reopened by the node: not one whose session ended before it (seen
    /// gone past the grace, `endedAt`), nor those the owner's `stop` ended. A reopen the restart before still waited on
    /// (the first look) waits on through a second restart.
    @Test func onlyLeadsThatRanUntilTheHostEndedAreReopened() throws {
        let (engine, queue, home, repo) = try world(unlocked: Locked(false))
        let conversation = UUID().uuidString.lowercased()
        let path = try transcript(home: home, repo: repo, conversation: conversation)
        let earlier = scratch.url("ended-earlier").path
        queue.sync {
            engine.reopen[repo.path] = EngineState.Reopen(session: UUID().uuidString, conversation: conversation, transcript: path.path)
            var dead = EngineState.Reopen(session: UUID().uuidString)
            dead.endedAt = 500
            engine.reopen[earlier] = dead
            engine.knownLeads = [repo.path, earlier]
            engine.hostRestarted(at: 2_000, before: 1_000)
        }
        #expect(queue.sync { engine.hostRestart?.reopening } == [repo.path], "a lead that ended before the host isn't reopened")
        // A second restart before the reopen went on: it still waits, though its lead didn't run under the host between.
        queue.sync {
            engine.knownLeads = []
            engine.hostRestarted(at: 3_000, before: 2_000)
        }
        #expect(queue.sync { engine.hostRestart?.reopening } == [repo.path])
        // The owner stops the node: its leads are marked, and the next start reopens none by itself.
        queue.sync {
            engine.stopStarting()
            engine.startAgain()
        }
        #expect(queue.sync { engine.reopen[repo.path]?.endedAt } != nil)
        queue.sync {
            engine.hostRestart?.reopening = nil
            engine.knownLeads = [repo.path]
            engine.hostRestarted(at: 4_000, before: 3_000)
        }
        #expect(queue.sync { engine.hostRestart?.reopening } == nil, "after the owner's stop")
        settle(engine, queue)
    }
}
