import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// The switch-on review's bullets 2 and 3 on the server (the Mac spec's "S2"), on a stand-in host that, like a Mac
/// node's host, carries no host notes: the build that runs is the server's verified look (`SwitchRequest.Running`,
/// injected here as the token check's answer), never a note. With it a switch to the build that runs is `already`, an
/// unverifiable host refuses with nothing asked of it, a handover is judged by the look, and `status` names the rollback
/// from the verified build. And through `Requests` under the Mac's rule with two pinned rows: B's command line's switch
/// to B is asked at A's server and, approved, reaches the handover; replayed for C it is refused; denied, A serves on.
@Suite(.timeLimit(.minutes(5)))
struct SwitchCrossBuildTests {
    typealias X = ApprovalCrossBuildTests
    typealias V = ApprovalVoiceTests
    let scratch = Scratch()

    /// A link on a stand-in host (pid 31589, one live session, no `hostNotes`: a Mac host's capabilities), a scratch
    /// install root holding A, B and C (folders only), and the verified look: A until the host was asked to hand over,
    /// B after (`look`), unless `unverified` says why it can't be told.
    final class World: @unchecked Sendable {
        let stub: StubHost
        let link: HostLink
        let installRoot: URL
        let notes = Locked<[String]>([])
        let unverified = Locked<String?>(nil)
        /// The build the verified look names before the host was asked to hand over, and after.
        let before: String, after: String

        init(_ scratch: Scratch, onHandover: StubHost.OnHandover, before: String = X.a.commit, after: String = X.b.commit) async throws {
            (self.before, self.after) = (before, after)
            stub = try StubHost(scratch, capabilities: [HostProtocol.Capability.inputUnits, HostProtocol.Capability.vaultV2,
                                                        HostProtocol.Capability.handover], sessions: [StubHost.session()])
            stub.pid = 31589
            stub.onHandover = onHandover
            // A checked Mac node's host keeps the record of the user's actions (its book's `recordsActions`).
            stub.keepsRecord = true
            stub.answersGuarded = true
            installRoot = scratch.url("builds")
            for build in [X.a, X.b, X.c] {
                try FileManager.default.createDirectory(at: installRoot.appendingPathComponent(build.commit), withIntermediateDirectories: true)
            }
            var timing = HostLink.Timing()
            timing.reconnectDelays = [0.05, 0.1, 0.2, 0.5, 1, 2]
            link = HostLink(dialer: stub.dialer, root: scratch.url("link-root"), queue: DispatchQueue(label: "engine"), timing: timing,
                            sweep: { _ in })
            link.start()
            let link = self.link
            try #require(await eventually { link.queue.sync { link.state == .connected } }, "the link was never welcomed")
        }

        var askedToHandOver: Bool { stub.requests.contains { if case .handover = $0 { true } else { false } } }
        var handoverTargets: [String] { stub.requests.compactMap { if case .handover(let path) = $0 { path } else { nil } } }

        /// The server's verified look at the host: A, then B once it was asked to hand over.
        var look: SwitchRequest.Running {
            .verified { [self] in
                if let why = unverified.value { return .failure(SwitchRequest.Unverified(why)) }
                return .success(askedToHandOver ? after : before)
            }
        }

        func run(_ commit: String) -> Locked<SwitchRequest.Answer?> {
            let answer = Locked<SwitchRequest.Answer?>(nil)
            let request = SwitchRequest(link: link, installRoot: installRoot.path, running: look) { [notes] line in notes.mutate { $0.append(line) } }
            link.queue.async { request.run(commit: commit) { answer.value = $0 } }
            return answer
        }

        deinit { stub.quit() }
    }

    private static func answer(_ answer: Locked<SwitchRequest.Answer?>) async -> SwitchRequest.Answer? {
        _ = await eventually(timeout: 60) { answer.value != nil }
        return answer.value
    }

    // MARK: The build that runs, verified

    /// Red before S2: the plan read the absent notes, so a switch to the build that runs handed over again.
    @Test func aSwitchToTheVerifiedRunningBuildIsAlready() async throws {
        let world = try await World(scratch, onHandover: .refuse("not to be asked"))
        guard case .done(let result)? = await Self.answer(world.run(X.a.commit)) else { Issue.record("no already: \(world.notes.value)"); return }
        #expect(result.outcome == "already" && result.commit == X.a.commit, "\(result)")
        #expect(!world.askedToHandOver)
    }

    /// Red before S2: an unknown running build fell through to a handover. Unverifiable now refuses, nothing asked.
    @Test func anUnverifiableRunningBuildRefusesWithNothingAsked() async throws {
        let world = try await World(scratch, onHandover: .refuse("not to be asked"))
        world.unverified.value = "the process at the other end of the connector doesn't run the host the node's record pins"
        guard case .refused(_, let why)? = await Self.answer(world.run(X.b.commit)) else { Issue.record("not refused: \(world.notes.value)"); return }
        #expect(why.contains("the build the host runs can't be verified") && why.contains("doesn't run the host"), "\(why)")
        #expect(!world.askedToHandOver)
    }

    /// Red before S2: with no notes after the handover the old build "answered". The verified look says B runs: handed
    /// over, from A, at the same pid.
    @Test func aHandoverIsJudgedByTheVerifiedLook() async throws {
        let world = try await World(scratch, onHandover: .reExec(build: X.b.commit))
        guard case .done(let result)? = await Self.answer(world.run(X.b.commit)) else { Issue.record("not handed over: \(world.notes.value)"); return }
        #expect(result.outcome == "handed-over" && result.commit == X.b.commit && result.from == X.a.commit && result.pid == 31589, "\(result)")
        #expect(world.handoverTargets == [world.installRoot.path + "/" + X.b.commit + "/bin/" + BuildInfo.host])
    }

    /// Red before S2: `status` had no running build to choose a rollback by. Now the build installed before the
    /// verified one, and the running build itself; none when it can't be verified.
    @Test func statusNamesTheRollbackFromTheVerifiedBuild() async throws {
        let world = try await World(scratch, onHandover: .refuse("not asked"))
        let lines = ["\(X.a.commit) 2026-11-28T10:00:00Z", "\(X.b.commit) 2026-11-28T11:00:00Z"]
        try (lines.joined(separator: "\n") + "\n").write(to: world.installRoot.appendingPathComponent("installs"), atomically: true, encoding: .utf8)
        let requests = Requests(link: world.link, sessions: nil, rule: VoiceRule(mode: .weaker, scopes: [], uid: getuid(), says: "a test's"),
                                root: scratch.url("node-root"), hostSocket: world.stub.path, commit: "test", hostPID: 1)
        requests.installRoot = world.installRoot.path
        requests.runningBuild = .verified { .success(X.b.commit) }
        func builds() async -> NodeWire.Value? {
            let reply = Locked<NodeWire.Reply?>(nil)
            requests.queue.async { requests.handle(NodeWire.Request(id: "s", kind: "status"), from: CardWorld.user) { reply.value = $0 } }
            _ = await eventually { reply.value != nil }
            return reply.value?.result?["builds"]
        }
        let seen = try #require(await builds())
        #expect(seen["rollback"] == .object(["commit": .string(X.a.commit), "line": .string(lines[0])]), "\(seen)")
        #expect(seen["running"]?.string == X.b.commit, "\(seen)")
        requests.runningBuild = .verified { .failure(SwitchRequest.Unverified("unread")) }
        let unverified = try #require(await builds())
        #expect(unverified["rollback"] == .null && unverified["running"] == nil, "\(unverified)")
    }

    // MARK: Through the server's own requests, under the Mac's rule

    /// `Requests` on the world's link under the Mac's rule, A's server's: its anchor A's command line, the record A, B
    /// and C, the peer pid 900 running `peer`'s code, the verified look the world's.
    private func requests(_ world: World, _ person: any ApprovalVoice.Authenticator, peer: Locked<Data>,
                          serving: NodePins.Build = X.a, root: URL? = nil) -> Requests {
        let rule = VoiceRule(mode: .approval, scopes: [], uid: getuid(), says: VoiceRule.approvalSays)
        let requests = Requests(link: world.link, sessions: nil, rule: rule, root: root ?? scratch.url("node-root"), hostSocket: world.stub.path,
                                commit: serving.commit, hostPID: 1, note: { [notes = world.notes] line in notes.mutate { $0.append(line) } })
        requests.installRoot = world.installRoot.path
        requests.runningBuild = world.look
        let record = NodePins(uid: getuid(), builds: [X.a, X.b, X.c])
        requests.approval = ApprovalVoice(authenticator: person, commandLine: serving.cli, coalition: V.nodeCoalition, runs: { token, code in
            token.pid == 900 && code == peer.value
        }, hardened: { _ in true }, pins: { .success(record) }, own: serving.server)
        return requests
    }

    private func ask(_ requests: Requests, _ kind: String, _ args: [String: NodeWire.Value]? = nil,
                     action: String? = UUID().uuidString.lowercased(), facts: PeerFacts = V.facts(uid: getuid())) async -> NodeWire.Reply? {
        let reply = Locked<NodeWire.Reply?>(nil)
        let request = NodeWire.Request(id: UUID().uuidString, kind: kind, args: args, action: action)
        requests.queue.async { requests.handle(request, from: facts, token: V.token(900)) { reply.value = $0 } }
        _ = await eventually(timeout: 120) { reply.value != nil }
        return reply.value
    }

    /// Red before S2 (A's caller check took A's command line alone): B's command line's switch to B is asked at A's
    /// server, naming B, and approved it reaches the handover to B's host; asked again under the same action id for C,
    /// it is refused with nothing asked or handed over.
    @Test func bsSwitchReachesTheDialogAndApprovedTheHandover() async throws {
        let world = try await World(scratch, onHandover: .reExec(build: X.b.commit))
        let person = V.Person(.approved)
        let peer = Locked(X.b.cli)
        let requests = requests(world, person, peer: peer)
        let action = UUID().uuidString.lowercased()
        let reply = try #require(await ask(requests, "build.switch", X.to(X.b), action: action))
        #expect(reply.ok && reply.result?["outcome"]?.string == "handed-over", "\(reply) \(world.notes.value)")
        #expect(person.asked.count == 1 && person.asked.first?.contains("switch the node to build \(X.b.commit.prefix(12))") == true, "\(person.asked)")
        #expect(world.handoverTargets == [world.installRoot.path + "/" + X.b.commit + "/bin/" + BuildInfo.host])

        // The approval replayed for C by B's command line: refused before any dialog (B's line asks only for B).
        let replay = try #require(await ask(requests, "build.switch", X.to(X.c), action: action))
        #expect(replay.error?.code == NodeWire.Code.voice.rawValue && replay.error?.message.contains("only a switch to \(X.b.commit)") == true, "\(replay)")
        // A fresh action for C from B's command line: the same.
        let other = try #require(await ask(requests, "build.switch", X.to(X.c)))
        #expect(other.error?.code == NodeWire.Code.voice.rawValue && other.error?.message.contains("only a switch to \(X.b.commit)") == true, "\(other)")
        // The approval's action id replayed for C by A's own command line: recorded with other arguments, refused.
        peer.value = X.a.cli
        let again = try #require(await ask(requests, "build.switch", X.to(X.c), action: action))
        #expect(!again.ok && again.error?.message.contains("other arguments") == true, "\(again)")
        #expect(person.asked.count == 1 && world.handoverTargets.count == 1, "\(person.asked) \(world.handoverTargets)")
    }

    // MARK: The handover's record, which build.seal is taken by

    /// How many times the stand-in host was asked to record a completed handover (`Requests.switchedKind`).
    private static func recordAsks(_ world: World) -> Int {
        world.stub.requests.filter {
            if case .vaultV2(.recordUserAction(_, let kind, _, _)) = $0 { kind == Requests.switchedKind } else { false }
        }.count
    }

    /// What the server said of the handover's record.
    private static func recordNotes(_ world: World) -> [String] { world.notes.value.filter { $0.contains("the handover's record") } }

    /// Red before 2026-12-02 (the server check's SwitchTests.aSwitchsCodeSendsItsSealForThePromptedCommit on a loaded
    /// machine): the image that just took over gave the record's one ask no answer, the record was dropped, and the
    /// switch's own `build.seal` was refused ("didn't complete a handover"). Here the host leaves the first two asks
    /// unanswered: the record is asked again until the vault has it, before the switch's reply, and `build.seal` finds it.
    @Test func aHandoversRecordTheHostGaveNoAnswerToIsAskedAgain() async throws {
        let world = try await World(scratch, onHandover: .reExec(build: X.b.commit))
        let unanswered = Locked(2)
        world.stub.onRecord = { kind in
            guard kind == Requests.switchedKind else { return .keep }
            var told = StubHost.OnRecord.keep
            unanswered.mutate { left in
                guard left > 0 else { return }
                left -= 1
                told = .unanswered
            }
            return told
        }
        let requests = requests(world, V.Person(.approved), peer: Locked(X.b.cli))
        requests.switchTiming.recordEvery = 0.01
        let action = UUID().uuidString.lowercased()
        let reply = try #require(await ask(requests, "build.switch", X.to(X.b), action: action))
        #expect(reply.ok && reply.result?["outcome"]?.string == "handed-over", "\(reply) \(world.notes.value)")
        // The reply came after the record: the vault has it, for exactly this switch.
        let recorded = try world.link.vaultV2.userAction(action, kind: Requests.switchedKind)
        #expect(recorded?.subject == X.a.commit && recorded?.digest == Requests.switchedDigest(from: X.a.commit, to: X.b.commit),
                "\(String(describing: recorded)) \(world.notes.value)")
        #expect(Self.recordAsks(world) == 3, "\(world.stub.requests)")
        #expect(!Self.recordNotes(world).contains { $0.contains("wasn't written") } && Self.recordNotes(world).contains { $0.contains("asked 3 times") },
                "\(world.notes.value)")
        #expect(Requests.sealRefusal(action: action, commit: X.b.commit, from: X.a.commit, client: world.link.vaultV2) == nil)
    }

    /// The host's own refusal of the record is its answer: asked once, said, and the switch still answers.
    @Test func aHandoversRecordTheHostRefusesIsNotAskedAgain() async throws {
        let world = try await World(scratch, onHandover: .reExec(build: X.b.commit))
        world.stub.onRecord = { $0 == Requests.switchedKind ? .refuse("a test's refusal") : .keep }
        let requests = requests(world, V.Person(.approved), peer: Locked(X.b.cli))
        requests.switchTiming.recordEvery = 0.01
        let action = UUID().uuidString.lowercased()
        let reply = try #require(await ask(requests, "build.switch", X.to(X.b), action: action))
        #expect(reply.ok && reply.result?["outcome"]?.string == "handed-over", "\(reply) \(world.notes.value)")
        #expect(Self.recordAsks(world) == 1, "\(world.stub.requests)")
        #expect(Self.recordNotes(world).count == 1 && Self.recordNotes(world).first?.contains("wasn't written (a test's refusal)") == true,
                "\(world.notes.value)")
        #expect(try world.link.vaultV2.userAction(action, kind: Requests.switchedKind) == nil)
    }

    /// A host that never answers the record, the record's wait over (none here, so no clock is raced): it isn't asked
    /// again, and the switch answers (handed over, as it was) and says the record wasn't written.
    @Test func aHandoversRecordIsGivenUpOnceItsWaitIsOver() async throws {
        let world = try await World(scratch, onHandover: .reExec(build: X.b.commit))
        world.stub.onRecord = { $0 == Requests.switchedKind ? .unanswered : .keep }
        let requests = requests(world, V.Person(.approved), peer: Locked(X.b.cli))
        requests.switchTiming.recordWait = 0
        let action = UUID().uuidString.lowercased()
        let reply = try #require(await ask(requests, "build.switch", X.to(X.b), action: action))
        #expect(reply.ok && reply.result?["outcome"]?.string == "handed-over", "\(reply) \(world.notes.value)")
        #expect(Self.recordAsks(world) == 1, "\(world.stub.requests)")
        #expect(Self.recordNotes(world).count == 1 && Self.recordNotes(world).last?.contains("wasn't written (The session host didn't answer") == true,
                "\(world.notes.value)")
        #expect(try world.link.vaultV2.userAction(action, kind: Requests.switchedKind) == nil)
    }

    /// The rollback after a switch to B: B's server, its running build B by the verified look, offers A (installed
    /// before B, `status`'s `builds.rollback`); A's command line (only it can hand A's image the key) asks B's server for
    /// `build.switch` to A, is asked at the Mac naming A and, approved, the host hands over to A's host, judged so.
    @Test func aRollbackIsOfferedAndRunByThePreviousBuildsCommandLine() async throws {
        let world = try await World(scratch, onHandover: .reExec(build: X.a.commit), before: X.b.commit, after: X.a.commit)
        let lines = ["\(X.a.commit) 2026-11-28T10:00:00Z", "\(X.b.commit) 2026-11-28T11:00:00Z"]
        try (lines.joined(separator: "\n") + "\n").write(to: world.installRoot.appendingPathComponent("installs"), atomically: true, encoding: .utf8)
        let person = V.Person(.approved)
        let requests = requests(world, person, peer: Locked(X.a.cli), serving: X.b)
        let status = try #require(await ask(requests, "status", action: nil))
        #expect(status.result?["builds"]?["rollback"]?["commit"]?.string == X.a.commit, "\(status)")
        let reply = try #require(await ask(requests, "build.switch", X.to(X.a)))
        #expect(reply.ok && reply.result?["outcome"]?.string == "handed-over" && reply.result?["from"]?.string == X.b.commit, "\(reply) \(world.notes.value)")
        #expect(person.asked.count == 1 && person.asked.first?.contains("switch the node to build \(X.a.commit.prefix(12))") == true, "\(person.asked)")
        #expect(world.handoverTargets == [world.installRoot.path + "/" + X.a.commit + "/bin/" + BuildInfo.host])
    }

    /// A fresh install changes the builds folder's listing, which the seal holds until accepted, and a held change refuses
    /// the switch: refused before the dialog, so the person never approves a switch that then refuses, naming A's own
    /// command line by its full path (B's is taken for the switch alone) and the start again. Accepted, the dialog comes.
    @Test func aHeldBuildsFolderIsRefusedBeforeTheDialogNamingWhatSettlesIt() async throws {
        let world = try await World(scratch, onHandover: .reExec(build: X.b.commit))
        let person = V.Person(.approved)
        let requests = requests(world, person, peer: Locked(X.b.cli))
        let held = Locked<String?>("~/.vibeswitcher/v2/builds changed since the vault recorded it: \(SwitchRequest.acceptFirst)")
        requests.switchHeld = { held.value }
        let refused = try #require(await ask(requests, "build.switch", X.to(X.b)))
        let aLine = world.installRoot.path + "/" + X.a.commit + "/bin/vibeswitcher"
        #expect(refused.error?.code == NodeWire.Code.refused.rawValue, "\(refused)")
        #expect(refused.error?.message.contains("`\(aLine) config held ~/.vibeswitcher/v2/builds`") == true
                && refused.error?.message.contains("`\(aLine) config accept CARD`") == true
                && refused.error?.message.contains("vibeswitcher start") == true, "\(refused)")
        #expect(person.asked.isEmpty && !world.askedToHandOver, "\(person.asked)")
        held.value = nil
        let reply = try #require(await ask(requests, "build.switch", X.to(X.b)))
        #expect(reply.ok && reply.result?["outcome"]?.string == "handed-over", "\(reply)")
        #expect(person.asked.count == 1)
    }

    /// A pending switch (2026-12-05, `switch --when-quiet`): its approval is asked once at the Mac's dialog; the switch
    /// under it, from B's command line, hands over with no second dialog. Under it a switch to another build, an approval
    /// no pending switch has, and a caller the silent checks refuse (a session's) are each refused, nothing asked.
    @Test func aPendingSwitchIsAskedOnceAndTheSwitchUnderItAsksNothing() async throws {
        let world = try await World(scratch, onHandover: .reExec(build: X.b.commit))
        let person = V.Person(.approved)
        let peer = Locked(X.b.cli)
        let requests = requests(world, person, peer: peer)
        let approval = UUID().uuidString.lowercased()
        let pending = try #require(await ask(requests, "build.pending", ["commit": .string(X.b.commit), "within": .int(3600)], action: approval))
        #expect(pending.ok && person.asked.count == 1, "\(pending) \(person.asked)")
        // The record the next server reads from the root's file is vouched for by the vault's record of this request,
        // and only as it is: another commit, or a longer window, isn't.
        let kept = try #require(requests.pendingSwitches.current)
        let asKept = await offPool { requests.pendingApproved(kept) }
        #expect(asKept == true)
        var other = kept
        other.commit = X.c.commit
        var longer = kept
        longer.expires = kept.expires.addingTimeInterval(3600)
        let (asOther, asLonger) = (await offPool { requests.pendingApproved(other) }, await offPool { requests.pendingApproved(longer) })
        #expect(asOther == false && asLonger == false)
        func under(_ commit: String, _ id: String = approval) -> [String: NodeWire.Value] { ["commit": .string(commit), "pending": .string(id)] }
        // C's own command line, switching to C under B's approval: a different build needs its own.
        peer.value = X.c.cli
        let toC = try #require(await ask(requests, "build.switch", under(X.c.commit)))
        #expect(!toC.ok && toC.error?.message.contains("a different build needs its own approval") == true, "\(toC)")
        peer.value = X.b.cli
        // An approval no pending switch has.
        let stranger = try #require(await ask(requests, "build.switch", under(X.b.commit, UUID().uuidString.lowercased())))
        #expect(!stranger.ok && stranger.error?.message.contains("no pending switch of the node's has that approval") == true, "\(stranger)")
        // A session's process with the right approval: the voice refuses it before anything.
        let session = try #require(await ask(requests, "build.switch", under(X.b.commit), facts: V.facts(uid: getuid(), marker: true)))
        #expect(session.error?.code == NodeWire.Code.voice.rawValue, "\(session)")
        #expect(person.asked.count == 1 && world.handoverTargets.isEmpty, "\(person.asked) \(world.handoverTargets)")
        // The switch under it: handed over, no second dialog.
        let switched = try #require(await ask(requests, "build.switch", under(X.b.commit)))
        #expect(switched.ok && switched.result?["outcome"]?.string == "handed-over", "\(switched) \(world.notes.value)")
        #expect(person.asked.count == 1 && world.handoverTargets.count == 1, "\(person.asked) \(world.handoverTargets)")
    }

    /// The review's I1 (2026-12-05), red before: an approval the user cancelled, replaced, or already used was opened
    /// again by rewriting the root's file (the user's to write, so a session's) to an open phase and restarting the
    /// server, which took the vault's first record of the approval as open. Now each end is recorded in the vault under
    /// the approval's action id, and the next server's record takes its phase from there: nothing shown open, nothing
    /// bound, the switch under it refused, nothing asked or handed over.
    @Test func anApprovalThatEndedStaysEndedWhateverTheFileSays() async throws {
        let world = try await World(scratch, onHandover: .reExec(build: X.b.commit))
        let person = V.Person(.approved)
        let peer = Locked(X.b.cli)
        let nodeRoot = scratch.url("node-root")
        try FileManager.default.createDirectory(at: nodeRoot, withIntermediateDirectories: true)
        let file = Requests.pendingFile(root: nodeRoot)
        func under(_ commit: String, _ id: String) -> [String: NodeWire.Value] { ["commit": .string(commit), "pending": .string(id)] }
        /// The root's file rewritten to `record` (or as it is) in phase `installed`, as a session can.
        func reopen(_ record: Data? = nil) throws {
            var object = try #require(try JSONSerialization.jsonObject(with: record ?? Data(contentsOf: file)) as? [String: Any])
            object["phase"] = "installed"
            object.removeValue(forKey: "switchedAt")
            try JSONSerialization.data(withJSONObject: object).write(to: file)
        }
        /// A new server on the same root and vault (the host starts the server child again), once it checked the file.
        func restarted() async throws -> Requests {
            let next = requests(world, person, peer: peer, root: nodeRoot)
            try #require(await eventually(timeout: 60) { !next.pendingSwitches.awaitsVerification }, "the record read was never checked")
            return next
        }
        func refusedUnder(_ requests: Requests, _ commit: String, _ id: String, _ said: String) async throws {
            let (asked, handed) = (person.asked.count, world.handoverTargets.count)
            let reply = try #require(await ask(requests, "build.switch", under(commit, id)))
            #expect(!reply.ok && reply.error?.message.contains(said) == true, "\(reply)")
            #expect(person.asked.count == asked && world.handoverTargets.count == handed, "\(person.asked) \(world.handoverTargets)")
        }

        // Cancelled: the user's cancel, then the file reopened and the server restarted.
        let first = requests(world, person, peer: peer, root: nodeRoot)
        let cancelled = UUID().uuidString.lowercased()
        let approved = try #require(await ask(first, "build.pending", ["commit": .string(X.b.commit), "within": .int(3600)], action: cancelled))
        #expect(approved.ok, "\(approved)")
        let cancel = try #require(await ask(first, "build.pending", ["commit": .string(X.b.commit), "cancel": .bool(true)]))
        #expect(cancel.ok && cancel.result?["state"]?.string == "cancelled", "\(cancel)")
        try reopen()
        let afterCancel = try await restarted()
        #expect(afterCancel.pendingSwitches.current?.phase == .cancelled, "\(String(describing: afterCancel.pendingSwitches.current))")
        #expect(afterCancel.pendingSwitchValue?["state"]?.string == "cancelled", "\(String(describing: afterCancel.pendingSwitchValue))")
        try await refusedUnder(afterCancel, X.b.commit, cancelled, "was cancelled")

        // Replaced: B's approval, then C's; B's record put back in the file, reopened, the server restarted.
        let replaced = UUID().uuidString.lowercased()
        let approvedB = try #require(await ask(afterCancel, "build.pending", ["commit": .string(X.b.commit), "within": .int(3600)], action: replaced))
        #expect(approvedB.ok, "\(approvedB)")
        let bsRecord = try Data(contentsOf: file)
        let approvedC = try #require(await ask(afterCancel, "build.pending", ["commit": .string(X.c.commit), "within": .int(3600)]))
        #expect(approvedC.ok, "\(approvedC)")
        try reopen(bsRecord)
        let afterReplace = try await restarted()
        #expect(afterReplace.pendingSwitches.current?.action == replaced && afterReplace.pendingSwitches.current?.phase == .cancelled,
                "\(String(describing: afterReplace.pendingSwitches.current))")
        try await refusedUnder(afterReplace, X.b.commit, replaced, "was cancelled")

        // Used: B's approval, its switch handed over, B's server started (switched); then the node rolled back to A and
        // the file reopened: the switch under it isn't taken again.
        let used = UUID().uuidString.lowercased()
        let approvedUsed = try #require(await ask(afterReplace, "build.pending", ["commit": .string(X.b.commit), "within": .int(3600)], action: used))
        #expect(approvedUsed.ok, "\(approvedUsed)")
        let switched = try #require(await ask(afterReplace, "build.switch", under(X.b.commit, used)))
        #expect(switched.ok && world.handoverTargets.count == 1, "\(switched) \(world.notes.value)")
        let onB = try await restarted()
        onB.pendingSwitches.started(running: X.b.commit)
        #expect(onB.pendingSwitches.current?.phase == .switched)
        let vault = world.link.vaultV2
        // Its end in the vault (recorded as B's server started), before the file is reopened.
        let endRecorded = await eventually(timeout: 20) { (try? vault.userActions())?.contains { $0.action == used && $0.kind == "build.pending.ended" } == true }
        #expect(endRecorded, "the switch's end was never recorded")
        try reopen()
        let rolledBack = try await restarted()
        #expect(rolledBack.pendingSwitches.current?.phase == .switched, "\(String(describing: rolledBack.pendingSwitches.current))")
        try await refusedUnder(rolledBack, X.b.commit, used, "its pending switch is done")
    }

    /// Holds a switch in flight at its verified look (after the server's own check of the approval, before the vault's
    /// use), until the test lets it go: what a cancel or a replacement may land in.
    final class FlightGate: @unchecked Sendable {
        let armed = Locked(false)
        let reached = Locked(false)
        let go = DispatchSemaphore(value: 0)

        func look(_ inner: SwitchRequest.Running) -> SwitchRequest.Running {
            .verified { [self] in
                var hold = false
                armed.mutate { if $0 { hold = true; $0 = false } }
                if hold {
                    reached.value = true
                    go.wait()
                }
                if case .verified(let check) = inner { return check() }
                return .success(X.a.commit)
            }
        }
    }

    /// A request answered later: its reply, once it comes.
    private func send(_ requests: Requests, _ kind: String, _ args: [String: NodeWire.Value]) -> Locked<NodeWire.Reply?> {
        let reply = Locked<NodeWire.Reply?>(nil)
        let request = NodeWire.Request(id: UUID().uuidString, kind: kind, args: args, action: UUID().uuidString.lowercased())
        requests.queue.async { requests.handle(request, from: V.facts(uid: getuid()), token: V.token(900)) { reply.value = $0 } }
        return reply
    }

    /// The re-review of round 3's N1, red before: an approval cancelled or replaced, or past its window, while a
    /// `build.switch` under it was in flight (the server's check of it passed, the handover not yet asked) still handed
    /// over: the use was recorded with no check, so the user's cancel was answered "cancelled" and the node switched.
    /// Now the use is one compare-and-set in the vault at the handover's instant: an approval the vault holds ended or
    /// past its window is refused there, and no handover is asked.
    @Test(arguments: ["cancelled", "replaced", "expired"])
    func anApprovalEndedWhileItsSwitchIsInFlightHandsNothingOver(_ end: String) async throws {
        let world = try await World(scratch, onHandover: .reExec(build: X.b.commit))
        let person = V.Person(.approved)
        let server = requests(world, person, peer: Locked(X.b.cli))
        let gate = FlightGate()
        server.runningBuild = gate.look(world.look)
        let action = UUID().uuidString.lowercased()
        let approve = try #require(await ask(server, "build.pending", ["commit": .string(X.b.commit), "within": .int(end == "expired" ? 60 : 3600)], action: action))
        #expect(approve.ok, "\(approve)")
        gate.armed.value = true
        let switched = send(server, "build.switch", ["commit": .string(X.b.commit), "pending": .string(action)])
        try #require(await eventually(timeout: 60) { gate.reached.value }, "the switch never reached its look")
        switch end {
        case "cancelled":
            let cancel = try #require(await ask(server, "build.pending", ["commit": .string(X.b.commit), "cancel": .bool(true)]))
            #expect(cancel.ok && cancel.result?["state"]?.string == "cancelled", "\(cancel)")
        case "replaced":
            let other = try #require(await ask(server, "build.pending", ["commit": .string(X.c.commit), "within": .int(3600)]))
            #expect(other.ok, "\(other)")
        default:
            // The vault's clock past the approval's window (a minute) while the switch waits.
            let later = Date().timeIntervalSince1970 + 120
            world.stub.vaultNow = { later }
        }
        gate.go.signal()
        try #require(await eventually(timeout: 120) { switched.value != nil }, "the switch never answered")
        let reply = try #require(switched.value)
        #expect(!reply.ok && world.handoverTargets.isEmpty, "\(reply) \(world.handoverTargets)")
        let vault = world.link.vaultV2
        world.stub.vaultNow = nil
        let used = try vault.userAction(action, kind: "build.pending.used")
        #expect(used == nil, "the vault holds the ended approval as used")
        if end != "expired" {
            let ended = try vault.userAction(action, kind: "build.pending.ended")
            #expect(ended?.subject == end, "\(String(describing: ended))")
        }
    }

    /// The other order, red before: the vault recorded the use first (the handover is being asked) and the user's cancel or
    /// a new approval arrives before it completes. Then the cancel is refused, saying the switch was asked already (never
    /// "cancelled" for a switch that goes on), and so is the new approval; the handover completes; the vault holds the
    /// use and no end that says nothing switched. Safe: the user's no came after the one use the approval had, and is told so.
    @Test func aCancelAfterTheVaultsUseIsRefusedAndSaysSo() async throws {
        let world = try await World(scratch, onHandover: .onCue(then: .reExec(build: X.b.commit)))
        let person = V.Person(.approved)
        let server = requests(world, person, peer: Locked(X.b.cli))
        let action = UUID().uuidString.lowercased()
        let approve = try #require(await ask(server, "build.pending", ["commit": .string(X.b.commit), "within": .int(3600)], action: action))
        #expect(approve.ok, "\(approve)")
        let switched = send(server, "build.switch", ["commit": .string(X.b.commit), "pending": .string(action)])
        try #require(await eventually(timeout: 60) { world.handoverTargets.count == 1 }, "the handover was never asked")
        let cancel = try #require(await ask(server, "build.pending", ["commit": .string(X.b.commit), "cancel": .bool(true)]))
        #expect(!cancel.ok && cancel.error?.message.contains("was asked already, so it can't be cancelled now") == true, "\(cancel)")
        let other = try #require(await ask(server, "build.pending", ["commit": .string(X.c.commit), "within": .int(3600)]))
        #expect(!other.ok && other.error?.message.contains("is being handed over now: nothing was approved") == true, "\(other)")
        #expect(world.stub.cue())
        try #require(await eventually(timeout: 120) { switched.value != nil }, "the switch never answered")
        let reply = try #require(switched.value)
        #expect(reply.ok && reply.result?["outcome"]?.string == "handed-over", "\(reply)")
        let vault = world.link.vaultV2
        #expect(try vault.userAction(action, kind: "build.pending.used") != nil)
        // Ended by nothing but its switch (the server's record of the handover done), never as cancelled or replaced.
        let ended = try vault.userAction(action, kind: "build.pending.ended")
        #expect(ended == nil || ended?.subject == "switched", "\(String(describing: ended))")
    }

    /// One use spends an approval, but only a handover the host surely didn't make ends it as failed (the host's no, the
    /// old build answering): one only unconfirmed (no host answered in time) stays switching, so the new build's start
    /// says switched and the seal after it goes, never this server's guess (else a switch that happened would be read as
    /// failed and its seal refused, its folders held).
    @Test func aHandoverOnlyUnconfirmedIsLeftToTheNewBuildsStart() async throws {
        let world = try await World(scratch, onHandover: .away(build: X.b.commit))
        let person = V.Person(.approved)
        let peer = Locked(X.b.cli)
        let nodeRoot = scratch.url("node-root")
        try FileManager.default.createDirectory(at: nodeRoot, withIntermediateDirectories: true)
        let server = requests(world, person, peer: peer, root: nodeRoot)
        server.switchTiming.welcomeWait = 0.5
        server.switchTiming.confirmWait = 0.3
        server.switchTiming.confirmEvery = 0.1
        let action = UUID().uuidString.lowercased()
        let approve = try #require(await ask(server, "build.pending", ["commit": .string(X.b.commit), "within": .int(3600)], action: action))
        #expect(approve.ok, "\(approve)")
        let switched = try #require(await ask(server, "build.switch", ["commit": .string(X.b.commit), "pending": .string(action)]))
        #expect(!switched.ok && world.handoverTargets.count == 1, "\(switched)")
        #expect(server.pendingSwitches.current?.phase == .switching)
        try world.stub.listenAgain()
        let vault = world.link.vaultV2
        try #require(await eventually(timeout: 60) { (try? vault.userAction(action, kind: "build.pending.used")) != nil }, "the vault can't be asked")
        #expect(try vault.userAction(action, kind: "build.pending.ended") == nil)
        // The new build's server: the record read as used (switching), its start says switched, its seal goes.
        let next = requests(world, person, peer: peer, serving: X.b, root: nodeRoot)
        try #require(await eventually(timeout: 60) { !next.pendingSwitches.awaitsVerification }, "the record read was never checked")
        #expect(next.pendingSwitches.current?.phase == .switching)
        next.pendingSwitches.started(running: X.b.commit)
        let ended = await eventually(timeout: 20) { (try? vault.userAction(action, kind: "build.pending.ended"))??.subject == "switched" }
        #expect(ended, "the switch's end isn't recorded")
        let sealStep = await offPool { next.pendingStep(.seal, named: action, commit: X.b.commit) }
        #expect(sealStep == nil, "\(String(describing: sealStep))")
    }

    /// A pending switch carries no install's listing (its install is recorded by `build.installed`, judged by the vault):
    /// one that does is refused before anything is sealed or switched.
    @Test func aPendingSwitchCarryingAnInstallsListingIsRefused() async throws {
        let world = try await World(scratch, onHandover: .refuse("not to be asked"))
        // The running build's own command line (no other build's narrower rule in the way).
        let server = requests(world, V.Person(.approved), peer: Locked(X.a.cli))
        let action = UUID().uuidString.lowercased()
        let approve = try #require(await ask(server, "build.pending", ["commit": .string(X.b.commit), "within": .int(3600)], action: action))
        #expect(approve.ok, "\(approve)")
        let reply = try #require(await ask(server, "build.switch", ["commit": .string(X.b.commit), "pending": .string(action),
                                                                    "buildsBeforeListing": .array([.string("x")]), "buildsAfter": .string("y")]))
        #expect(!reply.ok && reply.error?.message.contains("recorded by build.installed under its approval") == true && world.handoverTargets.isEmpty, "\(reply)")
    }

    /// The re-review of round 2 (2026-12-06), red before: the vault learned of an approval's end only from a server that
    /// held its record at that moment. A session that moved the root's file aside and killed the server child before the
    /// end left a server with no record: (a) the user's cancel was refused and recorded nothing, (b) a new approval
    /// recorded no "replaced", and with the file put back and the server killed again the old approval was open, its
    /// switch handed over with no dialog; (c) a handover asked under it and fallen back left it open after a restart.
    /// Now the vault says what is open: a cancel and an approval end what it holds open, a server's start ends what it
    /// holds open with no record here, and a handover's use is recorded before it is asked.
    @Test func aRecordHiddenBeforeItsEndLeavesNoApprovalOpen() async throws {
        let world = try await World(scratch, onHandover: .reExec(build: X.b.commit))
        let person = V.Person(.approved)
        let peer = Locked(X.b.cli)
        let nodeRoot = scratch.url("node-root")
        try FileManager.default.createDirectory(at: nodeRoot, withIntermediateDirectories: true)
        let file = Requests.pendingFile(root: nodeRoot)
        let vault = world.link.vaultV2
        func restarted() async throws -> Requests {
            let next = requests(world, person, peer: peer, root: nodeRoot)
            try #require(await eventually(timeout: 60) { !next.pendingSwitches.awaitsVerification }, "the record read was never checked")
            return next
        }
        func ended(_ action: String) async -> Bool {
            await eventually(timeout: 20) { (try? vault.userActions())?.contains { $0.action == action && $0.kind == "build.pending.ended" } == true }
        }
        func refusedUnder(_ requests: Requests, _ action: String) async throws {
            let handed = world.handoverTargets.count
            let reply = try #require(await ask(requests, "build.switch", ["commit": .string(X.b.commit), "pending": .string(action)]))
            #expect(!reply.ok && world.handoverTargets.count == handed, "\(reply) \(world.handoverTargets)")
        }

        // (a) Cancel: B approved; its file moved aside and the server child killed; the user's cancel; the file back and
        // the server killed again.
        let first = requests(world, person, peer: peer, root: nodeRoot)
        let approvedA = UUID().uuidString.lowercased()
        let approve = try #require(await ask(first, "build.pending", ["commit": .string(X.b.commit), "within": .int(3600)], action: approvedA))
        #expect(approve.ok, "\(approve)")
        let saved = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        let hidden = try await restarted()
        let cancel = try #require(await ask(hidden, "build.pending", ["commit": .string(X.b.commit), "cancel": .bool(true)]))
        // Cancelled by the user's cancel, or ended already by the start (no record here): either way nothing stays open.
        #expect(cancel.ok || cancel.error?.message.contains("no pending switch") == true, "\(cancel)")
        let endA = await ended(approvedA)
        #expect(endA, "B's approval has no end in the vault")
        try saved.write(to: file)
        try await refusedUnder(try await restarted(), approvedA)

        // (b) Replace: B approved; hidden, killed; the user approves C; B's file back, killed again.
        let base = try await restarted()
        let approvedB = UUID().uuidString.lowercased()
        let approveB = try #require(await ask(base, "build.pending", ["commit": .string(X.b.commit), "within": .int(3600)], action: approvedB))
        #expect(approveB.ok, "\(approveB)")
        let savedB = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        let hiddenB = try await restarted()
        let approveC = try #require(await ask(hiddenB, "build.pending", ["commit": .string(X.c.commit), "within": .int(3600)]))
        #expect(approveC.ok, "\(approveC)")
        let endB = await ended(approvedB)
        #expect(endB, "B's approval has no end in the vault after C's")
        try savedB.write(to: file)
        try await refusedUnder(try await restarted(), approvedB)
    }

    /// The re-review of round 2, (c), red before: a handover asked under an approval and not completed (the node back on
    /// the build before) left it open in the vault; the record put back in an open phase and the server restarted, its
    /// switch was asked again with no dialog. Now its use is recorded before the handover is asked: it switches nothing
    /// again whatever the file says.
    @Test func anApprovalWhoseHandoverWasAskedSwitchesNothingAgain() async throws {
        // The host asked, and saying no: the old server records no end (the node runs the build before).
        let world = try await World(scratch, onHandover: .refuse("the new build couldn't take over"))
        let person = V.Person(.approved)
        let peer = Locked(X.b.cli)
        let nodeRoot = scratch.url("node-root")
        try FileManager.default.createDirectory(at: nodeRoot, withIntermediateDirectories: true)
        let first = requests(world, person, peer: peer, root: nodeRoot)
        let action = UUID().uuidString.lowercased()
        let approved = try #require(await ask(first, "build.pending", ["commit": .string(X.b.commit), "within": .int(3600)], action: action))
        #expect(approved.ok, "\(approved)")
        let under: [String: NodeWire.Value] = ["commit": .string(X.b.commit), "pending": .string(action)]
        _ = try #require(await ask(first, "build.switch", under))
        #expect(world.handoverTargets.count == 1, "\(world.handoverTargets)")
        // The file in an open phase, the server child killed.
        let file = Requests.pendingFile(root: nodeRoot)
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        object["phase"] = "installed"
        try JSONSerialization.data(withJSONObject: object).write(to: file)
        let next = requests(world, person, peer: peer, root: nodeRoot)
        try #require(await eventually(timeout: 60) { !next.pendingSwitches.awaitsVerification }, "the record read was never checked")
        let again = try #require(await ask(next, "build.switch", under))
        #expect(!again.ok && world.handoverTargets.count == 1, "\(again) \(world.handoverTargets)")
    }

    /// What the vault holds open with no record on this server (its file gone before the server started, or after):
    /// ended at the server's start ("dropped"), by the user's cancel, and by a new approval ("replaced"), red before.
    @Test func approvalsTheVaultHoldsOpenWithNoRecordHereAreEnded() async throws {
        let world = try await World(scratch, onHandover: .refuse("not to be asked"))
        let person = V.Person(.approved)
        let peer = Locked(X.b.cli)
        let vault = world.link.vaultV2
        func approval() throws -> String {
            let action = UUID().uuidString.lowercased()
            let args: [String: NodeWire.Value] = ["commit": .string(X.b.commit), "within": .int(3600)]
            _ = try vault.recordUserAction(action, kind: "build.pending", subject: nil, digest: LeadVaultV2.digest(String(decoding: NodeWire.line(args), as: UTF8.self)))
            return action
        }
        func end(_ action: String) async -> String? {
            _ = await eventually(timeout: 20) { (try? vault.userActions())?.contains { $0.action == action && $0.kind == "build.pending.ended" } == true }
            return (try? vault.userActions())?.last { $0.action == action && $0.kind == "build.pending.ended" }?.subject
        }
        // At the start: one the vault holds open, no record here.
        let stray = try approval()
        let server = requests(world, person, peer: peer, root: scratch.url("node-root"))
        let strayEnd = await end(stray)
        #expect(strayEnd == "dropped")
        // The user's cancel, with no record here.
        let hidden = try approval()
        let cancel = try #require(await ask(server, "build.pending", ["commit": .string(X.b.commit), "cancel": .bool(true)]))
        #expect(cancel.ok, "\(cancel)")
        let hiddenEnd = await end(hidden)
        #expect(hiddenEnd == "cancelled")
        // A new approval, with no record here of the open one.
        let replaced = try approval()
        let approve = try #require(await ask(server, "build.pending", ["commit": .string(X.c.commit), "within": .int(3600)]))
        #expect(approve.ok, "\(approve)")
        let replacedEnd = await end(replaced)
        #expect(replacedEnd == "replaced")
    }

    /// The blind check of 2026-12-05, red before: nothing but the approving command line waits for the quiet moment and
    /// switches, and when it ended (a failed install, a Deny at the record key's dialog, Ctrl-C, a reboot) the approval
    /// stayed open for its whole window: shown "switching when quiet" and every lead holding off new workers, with nothing
    /// to switch. Now the approval keeps its process (pid and start), and once that is gone before a handover the node
    /// ends it as failed, shows so, and records the end in the vault.
    @Test func aPendingSwitchWhoseCommandLineEndedEndsAndSaysSo() async throws {
        let world = try await World(scratch, onHandover: .reExec(build: X.b.commit))
        let requests = requests(world, V.Person(.approved), peer: Locked(X.b.cli))
        // The waiting command line: a process of the test's own, waiting on its input until it closes.
        let waiter = Process()
        waiter.executableURL = URL(fileURLWithPath: "/bin/cat")
        let input = Pipe()
        waiter.standardInput = input
        waiter.standardOutput = FileHandle.nullDevice
        try waiter.run()
        let action = UUID().uuidString.lowercased()
        let approved = try #require(await ask(requests, "build.pending", ["commit": .string(X.b.commit), "within": .int(3600)], action: action,
                                              facts: V.facts(pid: waiter.processIdentifier, uid: getuid())))
        #expect(approved.ok, "\(approved)")
        let before = requests.queue.sync { requests.pendingSwitchValue?["state"]?.string }
        #expect(before == "approved" || before == "installed", "\(String(describing: before))")
        // It ends.
        try input.fileHandleForWriting.close()
        await offPool { waiter.waitUntilExit() }
        let after = requests.queue.sync { requests.pendingSwitchValue }
        #expect(after?["state"]?.string == "failed", "\(String(describing: after))")
        let vault = world.link.vaultV2
        let endRecorded = await eventually(timeout: 20) {
            (try? vault.userActions())?.contains { $0.action == action && $0.kind == "build.pending.ended" && $0.subject == "failed" } == true
        }
        #expect(endRecorded, "the approval's end was never recorded")
        // Its follow-ups are refused from now on.
        let late = try #require(await ask(requests, "build.switch", ["commit": .string(X.b.commit), "pending": .string(action)]))
        #expect(!late.ok && world.handoverTargets.isEmpty, "\(late)")
    }

    /// Denied at the Mac: refused, nothing handed over, A serves on and answers.
    @Test func aDeniedCrossBuildSwitchLeavesAServing() async throws {
        let world = try await World(scratch, onHandover: .reExec(build: X.b.commit))
        let person = V.Person(.declined("cancelled at the Mac"))
        let requests = requests(world, person, peer: Locked(X.b.cli))
        let reply = try #require(await ask(requests, "build.switch", X.to(X.b)))
        #expect(reply.error?.code == NodeWire.Code.voice.rawValue && reply.error?.message.contains("declined at the Mac") == true, "\(reply)")
        #expect(person.asked.count == 1 && !world.askedToHandOver)
        let status = try #require(await ask(requests, "status", action: nil))
        #expect(status.ok && status.result?["builds"]?["running"]?.string == X.a.commit, "\(status)")
        #expect(world.link.queue.sync { world.link.state == .connected })
    }
}
