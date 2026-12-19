import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// One project's lead and team ended alone (`lead.end`, `vibeswitcher lead --end FOLDER`: the move-over runbook's "Back
/// to v1", 2026-12-01): its lead and its workers and verifiers end, every other project's lead and team and every ordinary
/// session keep running, and its board and branches stay as they were. The user's voice alone: a lead's tool server (a
/// session) is refused, nothing ended. Only scratch sessions are started or ended (AGENTS.md).
@Suite(NodeTraits.linuxOnly, .timeLimit(.minutes(5)))
struct LeadEndTests {
    private let scratch = Scratch()

    private func live(_ world: CardWorld, _ id: UUID) -> Bool {
        world.queue.sync { world.world.link.sessions.contains { $0.id == id && $0.isLive } }
    }

    /// Two projects, each led and with a worker in a task's worktree (A's with a verifier too), and an ordinary session in A.
    private struct TwoProjects {
        let a: String
        let b: String
        let leadA: HostSession
        let workerA: HostSession
        let verifierA: HostSession
        let shellA: HostSession
        let leadB: HostSession
        let workerB: HostSession
    }

    private func twoProjects(_ world: CardWorld) async throws -> TwoProjects {
        let a = world.repo
        let other = world.host.folder.appendingPathComponent("other", isDirectory: true)
        try await scratchRepository(other)
        let b = other.resolvingSymlinksInPath().path
        let leadA = try await world.sleepingLead()
        let leadB = try await world.sleepingLead(root: b)
        var worktrees: [String: String] = [:]
        for (root, task) in [(a, "fix-a"), (b, "fix-b")] {
            let folder = root + "/.vibeswitcher/worktrees/" + task
            _ = try await scratchGit(root, ["worktree", "add", "-q", "-b", "agent/" + task, folder])
            worktrees[task] = folder
        }
        let workerA = try await world.host.spawn("exec /bin/sleep 600", cwd: worktrees["fix-a"], label: "Worker: fix-a")
        let verifierA = try await world.host.spawn("exec /bin/sleep 600", cwd: worktrees["fix-a"], label: "Verifier: fix-a")
        let shellA = try await world.host.spawn("exec /bin/sleep 600", cwd: a, label: "Shell")
        let workerB = try await world.host.spawn("exec /bin/sleep 600", cwd: worktrees["fix-b"], label: "Worker: fix-b")
        let all = [leadA, workerA, verifierA, shellA, leadB, workerB]
        try #require(await eventually(timeout: 60) { all.allSatisfy { live(world, $0.id) } })
        return TwoProjects(a: a, b: b, leadA: leadA, workerA: workerA, verifierA: verifierA, shellA: shellA, leadB: leadB, workerB: workerB)
    }

    /// What of `root` the end must leave as it was: its board's bytes and its branches.
    private func kept(_ root: String) async throws -> (board: Data?, refs: String) {
        let board = try? Data(contentsOf: URL(fileURLWithPath: BoardStore(root: root).folder + "/board.json"))
        return (board, try await scratchGit(root, ["for-each-ref", "--format=%(refname) %(objectname)"]))
    }

    /// `lead.end` for `lead` (A's by default) in `root`, from `facts` (the user by default), with a new action unless given.
    private func end(_ world: CardWorld, _ root: String, lead: HostSession, action: String = UUID().uuidString.lowercased(),
                     from facts: PeerFacts = CardWorld.user) async -> NodeWire.Reply? {
        await world.ask("lead.end", ["folder": .string(root), "lead": .string(NodeIds.session(host: lead.id))], action: action, from: facts)
    }

    /// Whether the engine's claims hold `root`'s now.
    private func claimed(_ world: CardWorld, _ claims: LeadClaims, _ root: String) -> Bool {
        world.queue.sync { claims.projects.contains { Requests.canonical($0) == Requests.canonical(root) } }
    }

    @Test func oneProjectsLeadAndTeamEndAndTheOthersRun() async throws {
        let claims = LeadClaims(folder: scratch.url("lead-claims"))
        let world = try await CardWorld.make(scratch, claims: claims)
        defer { world.stop() }
        let projects = try await twoProjects(world)
        try BoardStore(root: projects.a).update { board in _ = board.ask("Which login provider?", options: [], priority: nil, whyNow: nil, proposal: nil, decideIn: nil) }
        // The engine knows both leads: each holds its claim, and a host restart would offer A's back.
        try #require(await eventually(timeout: 60) { claimed(world, claims, projects.a) && claimed(world, claims, projects.b) })
        try #require(await eventually(timeout: 60) { world.queue.sync { world.engine.knownLeads.contains { Requests.canonical($0) == projects.a } } })
        let before = try await kept(projects.a)
        #expect(before.board != nil)

        let action = UUID().uuidString.lowercased()
        let reply = try #require(await end(world, projects.a, lead: projects.leadA, action: action))
        #expect(reply.ok, "\(reply)")
        #expect(reply.result?["gone"]?.bool == true, "\(reply)")
        let ended = (reply.result?["ended"]?.array ?? []).compactMap(\.string)
        let expected = Set([projects.leadA, projects.workerA, projects.verifierA].map { NodeIds.session(host: $0.id) })
        #expect(Set(ended) == expected && ended.first == NodeIds.session(host: projects.leadA.id), "\(reply)")
        #expect(reply.result?["lead"]?.string == NodeIds.session(host: projects.leadA.id), "\(reply)")
        for session in [projects.leadA, projects.workerA, projects.verifierA] {
            #expect(!live(world, session.id), "\(session.label) still runs")
        }
        for session in [projects.leadB, projects.workerB, projects.shellA] {
            #expect(live(world, session.id), "\(session.label) was ended")
        }
        // A's claim is let go once its lead ended, B's kept; a host restart no longer counts A's lead as one it ended.
        #expect(!claimed(world, claims, projects.a), "A's claim is still held")
        #expect(claimed(world, claims, projects.b), "B's claim was let go")
        #expect(world.queue.sync { !world.engine.knownLeads.contains { Requests.canonical($0) == projects.a } })
        #expect(world.queue.sync { !world.engine.reopen.keys.contains { Requests.canonical($0) == projects.a } })
        #expect(world.queue.sync { world.engine.knownLeads.contains { Requests.canonical($0) == projects.b } })
        let after = try await kept(projects.a)
        #expect(after.board == before.board, "A's board changed")
        #expect(after.refs == before.refs, "A's branches changed")
        #expect(await world.actions().filter { $0.action == action }.map(\.kind) == ["lead.end"])
    }

    /// A delayed or retried end of a lead that has since ended leaves its successor running: a new request bound to the
    /// old lead is refused, naming the successor, and the first request's retry ends nothing more.
    @Test func anEndOfAFormerLeadLeavesItsSuccessorRunning() async throws {
        let world = try await CardWorld.make(scratch)
        defer { world.stop() }
        let projects = try await twoProjects(world)
        let action = UUID().uuidString.lowercased()
        let first = try #require(await end(world, projects.a, lead: projects.leadA, action: action))
        #expect(first.ok && first.result?["gone"]?.bool == true, "\(first)")
        let successor = try await world.sleepingLead()
        try #require(await eventually(timeout: 60) { live(world, successor.id) && world.world.stored?.session == successor.id })
        let workerOfSuccessor = try await world.host.spawn("exec /bin/sleep 600", cwd: projects.a + "/.vibeswitcher/worktrees/fix-a", label: "Worker: fix-a")
        try #require(await eventually(timeout: 60) { live(world, workerOfSuccessor.id) })

        let delayed = try #require(await end(world, projects.a, lead: projects.leadA))
        #expect(delayed.error?.code == NodeWire.Code.refused.rawValue && delayed.error?.message.contains("has ended") == true
                && delayed.error?.message.contains(String(successor.id.uuidString.lowercased().prefix(8))) == true, "\(delayed)")
        // The first request's retry (its action id again): refused, or the first's recorded result given back; never done again.
        let retried = try #require(await end(world, projects.a, lead: projects.leadA, action: action))
        #expect(!retried.ok || retried.result?["ended"] == first.result?["ended"], "\(retried)")
        for session in [successor, workerOfSuccessor, projects.leadB, projects.workerB] {
            #expect(live(world, session.id), "\(session.label) was ended")
        }
        // A lead of another folder, or no session the host runs, is never taken for A's.
        let other = try #require(await end(world, projects.a, lead: projects.leadB))
        #expect(other.error?.message.contains("isn't the lead of") == true, "\(other)")
        #expect(live(world, projects.leadB.id) && live(world, successor.id))
    }

    /// A session (here B's lead's tool server) is never the user's voice: refused, nothing ended.
    @Test func aSessionCantEndALead() async throws {
        let world = try await CardWorld.make(scratch)
        defer { world.stop() }
        let projects = try await twoProjects(world)
        let reply = try #require(await end(world, projects.a, lead: projects.leadA, from: CardWorld.toolServer(of: projects.leadB)))
        #expect(reply.error?.code == NodeWire.Code.voice.rawValue, "\(reply)")
        for session in [projects.leadA, projects.workerA, projects.verifierA, projects.leadB, projects.workerB] {
            #expect(live(world, session.id), "\(session.label) was ended")
        }
    }

    /// End to end on a scratch node: two leads started as the user starts them, then `vibeswitcher lead --end A` in a
    /// terminal: A's lead ends, B's runs on, the node runs on (`status` answers), and `lead A` starts a lead there again.
    @Test func theCommandLineEndsOneProjectsLead() async throws {
        // The reply comes once the sessions are gone, or at twice `endWait` (`--test-end-wait=`): 90 s here, so on a loaded
        // machine it comes on their going.
        let node = try await ScratchNode(scratch, holdFirstLook: true, endWait: 90)
        defer { node.stop() }
        var repos: [URL] = []
        for name in ["shop", "blog"] {
            let repo = node.root.appendingPathComponent(name)
            try await scratchRepository(repo)
            let head = Git.run(["rev-parse", "main"], in: repo.path).output
            try await node.acceptConfig(repo)
            try await node.acceptBase(repo, from: head)
            let started = try await node.runOnTerminal(["lead", repo.path, "--goal", "Ship it"])
            try #require(started.status == 0 && started.output.contains("the lead started"), "\(started.output)\(started.errors)\n\(node.said)")
            repos.append(repo)
        }
        let leads = try node.sessions().filter { $0.isLive && LeadTeams.role(label: $0.label) == .lead }
        let shop = try #require(leads.first { Requests.canonical($0.cwd) == Requests.canonical(repos[0].path) }, "\(leads)")
        let blog = try #require(leads.first { Requests.canonical($0.cwd) == Requests.canonical(repos[1].path) }, "\(leads)")

        let usage = try await node.run(["lead", repos[0].path, "--end", "--replace"])
        #expect(usage.status == 64 && usage.errors.contains("usage: vibeswitcher lead"), "\(usage.output)\(usage.errors)")
        let ended = try await node.runOnTerminal(["lead", "--end", repos[0].path])
        #expect(ended.status == 0 && ended.output.contains("ended: the lead (session \(shop.id.uuidString.lowercased().prefix(8)))"),
                "\(ended.output)\(ended.errors)\n\(node.said)")
        let after = try node.sessions()
        #expect(!after.contains { $0.id == shop.id && $0.isLive }, "\(after)")
        #expect(after.contains { $0.id == blog.id && $0.isLive }, "\(after)")
        let status = try await node.run(["status"])
        #expect(status.status == 0, "\(status.output)\(status.errors)")
        let again = try await node.runOnTerminal(["lead", repos[0].path])
        #expect(again.status == 0 && again.output.contains("the lead started"), "\(again.output)\(again.errors)\n\(node.said)")
    }

    /// A merge, audit or rotation under way in A (it holds A's rotation gate) holds the end back: refused, nothing ended.
    @Test func aMergeUnderWayHoldsTheEndBack() async throws {
        let world = try await CardWorld.make(scratch)
        defer { world.stop() }
        let projects = try await twoProjects(world)
        let gate = try #require(FileLock.attempt(LeadRotation.gate(projects.a), shared: true))
        let reply = try #require(await end(world, projects.a, lead: projects.leadA))
        #expect(reply.error?.code == NodeWire.Code.refused.rawValue && reply.error?.message.contains("rotation gate") == true, "\(reply)")
        #expect(live(world, projects.leadA.id) && live(world, projects.workerA.id))
        gate.release()
    }
}

/// `lead.end` is the terminal's alone: an acting page's token is refused it (as `start` is), however it was paired; a
/// plain page's too. Runs on the Mac as well (no scratch host).
struct LeadEndRouteTests {
    @Test func noPageEndsALead() {
        for rights: LiveRights in [[.read, .draft, .act], [.read, .draft, .act, .watch], [.read, .draft]] {
            guard case .refused(.voice, let why) = Principal.page(rights, terminals: true).route("lead.end") else {
                Issue.record("a page with \(rights) may send lead.end")
                continue
            }
            #expect(why.contains("lead.end"), "\(why)")
        }
        #expect(!Principal.page([.read, .draft, .act, .watch], terminals: true).kinds.contains("lead.end"))
        #expect(Principal.process(CardWorld.user).route("lead.end") == .usersVoice)
    }

    /// A project's claim stays while the user's end of its lead and team is under way (`holding`), though its lead is
    /// listed as ended, and goes at the next look once that end is over.
    @Test func aClaimStaysUntilTheEndIsOver() throws {
        let scratch = Scratch()
        let claims = LeadClaims(folder: scratch.url("lead-claims"))
        let project = scratch.url("shop").path
        try FileManager.default.createDirectory(atPath: project, withIntermediateDirectories: true)
        #expect(claims.take(project) == nil)
        let lead = UUID()
        claims.assign(project, to: lead)
        #expect(claims.follow(live: [:], listed: [lead: false], starting: [], holding: [project]).isEmpty)
        #expect(claims.projects == [project])
        #expect(claims.follow(live: [:], listed: [lead: false], starting: []) == [project])
        #expect(claims.projects.isEmpty)
    }
}
