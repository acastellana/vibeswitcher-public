import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// `vibeswitcher nodes pin` end to end on fixtures (the two-node design, "The root helper": "The caller does the rest,
/// unprivileged"), and each node's server's half of the link (`NodeLinkService`): the Mac's real root helper on a
/// scratch trust file, the Mac's service dialling a scratch linuxhost endpoint with a key only a vault's record holds,
/// linuxhost's service on the endpoint's control socket. Nothing here runs sudo, a real Tailscale or a real node.
@Suite(.serialized, .timeLimit(.minutes(5)))
final class NodePinFlowTests {
    let world: TwoNodeWorld
    private let current = TwoNodeWorld.Box<TwoNodeWorld.Linuxhost>()

    init() throws {
        world = try TwoNodeWorld()
    }

    deinit { world.stopAll() }

    /// The checked host's vault as the Mac's server asks it: a record, and the node key's two answers.
    final class Vault: @unchecked Sendable {
        private let lock = NSLock()
        private var book = LeadVaultV2.Book()
        private var refusal: String?

        func refuse(_ why: String?) { lock.withLock { refusal = why } }
        var fingerprint: String? { lock.withLock { book.nodeKey?.fingerprint } }

        func ask(_ request: LeadVaultV2.Request) -> LeadVaultV2.Reply {
            lock.withLock { LeadVaultV2.nodeAnswer(request, record: &book, links: true, mac: true, gate: { refusal }) }
        }

        var client: LeadVaultV2Client { LeadVaultV2Client(ask: { [self] in ask($0) }) }
    }

    final class Texts: @unchecked Sendable {
        private let lock = NSLock()
        private var rows: [NodeSummary.Source] = []
        private var live: [String] = []
        func set(_ titles: [String], question: String? = nil) {
            lock.withLock {
                rows = titles.enumerated().map {
                    .init(id: "s\($0.offset)", project: "p1", title: $0.element, state: question == nil ? .working : .waiting, question: question,
                          activity: 1_700_000_000 + $0.offset, kind: .plain)
                }
            }
        }
        func set(codes: [String]) { lock.withLock { live = codes } }
        var sources: [NodeSummary.Source] { lock.withLock { rows } }
        var codes: [String] { lock.withLock { live } }
    }

    /// The Mac's service: the vault's key, the scratch trust file, the fixture Tailscale, a connection that plays Serve.
    private func macService(_ vault: Vault, _ texts: Texts) -> NodeLinkService {
        let mac = NodeLinkService.Mac(
            key: { Result { try vault.client.nodeKey() }.mapError { $0 as? LeadVaultV2Client.Refused ?? .init("\($0)") } },
            sign: { try? vault.client.nodeSign($0) },
            trust: TrustReader(side: .mac, uid: TwoNodeWorld.macUID, base: world.base.path, owner: TwoNodeWorld.asRoot),
            status: { [world] in world.status(.mac).map { .success($0) } ?? .failure(Tailnet.unverified) },
            whois: { [world] in world.whois(.mac, $0) },
            connect: { [world, current] address, name, port in
                guard let linuxhost = current.value, let fd = try? world.connect(to: linuxhost, from: world.mac) else { return .failure(.init("linuxhost isn't there")) }
                guard let rest = NodeLinkUpgrade.client(fd: fd, host: "\(name):\(port)") else {
                    Sys.close(fd)
                    return .failure(.init("the upgrade wasn't answered 101"))
                }
                return .success(.init(transport: SocketLinkTransport(fd: fd, client: true, rest: rest), remote: .init(address, port)))
            },
            dialer: { $0.backoff = { _ in 0.05 } })
        var config = NodeLinkService.Config(side: .mac(mac), sessions: { texts.sources }, codes: { texts.codes })
        config.pace = 0.05
        config.trustFile = world.trustPath(.mac).path
        return NodeLinkService(config)
    }

    private func linuxhostService(_ linuxhost: TwoNodeWorld.Linuxhost, _ texts: Texts) -> NodeLinkService {
        let side = NodeLinkService.Linuxhost(control: linuxhost.control, pinFile: linuxhost.run.appendingPathComponent(NodeEndpoint.pinName).path,
                                            trust: TrustReader(side: .linux, uid: TwoNodeWorld.linuxUID, base: world.base.path, owner: TwoNodeWorld.asRoot))
        var config = NodeLinkService.Config(side: .linuxhost(side), sessions: { texts.sources }, codes: { texts.codes })
        config.pace = 0.05
        config.trustFile = world.trustPath(.linux).path
        return NodeLinkService(config)
    }

    /// The Mac's helper, in this process, on the world's scratch trust file: its terminal a file that says `said`.
    private func helper(says said: String = "yes\n") throws -> (seams: MacTrustHelper.Seams, terminal: URL) {
        let terminal = world.scratch.url("tty-out-\(UUID().uuidString)")
        let answer = world.scratch.url("tty-in-\(UUID().uuidString)")
        try writeClosedOnExec(said, to: answer, mode: 0o600)
        try FileManager.default.createDirectory(at: world.trustPath(.mac).deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        var seams = MacTrustHelper.Seams()
        seams.base = world.base.path
        seams.rootUID = getuid()
        seams.owner = { _, _ in 0 }
        seams.sudoUID = String(TwoNodeWorld.macUID)
        seams.status = { [world] in world.status(.mac).map { .success($0) } ?? .failure(Tailnet.unverified) }
        seams.ttyOut = terminal.path
        seams.ttyIn = answer.path
        seams.lockWait = 5
        return (seams, terminal)
    }

    /// `nodes pin`'s flow over the helper run in this process (what sudo would run), and the Mac's service's reload.
    private func pin(_ words: [String], service: NodeLinkService?, says said: String = "yes\n", ran: TwoNodeWorld.Box<[String]>? = nil) throws -> (status: Int32, lines: [String]) {
        let line = try NodePinFlow.parse(words, helper: MacNodeSetup.helper, linux: false).get()
        let helper = try helper(says: said)
        var seams = NodePinFlow.Seams(run: { arguments in
            ran?.value = arguments
            guard Array(arguments.prefix(3)) == [NodePinFlow.sudo, "-k", MacNodeSetup.helper] else { return nil }
            switch MacTrustHelper.change(Array(arguments.dropFirst(3)), seams: helper.seams) {
            case .success(let written): return (0, written + "\n")
            case .failure: return (1, "")
            }
        }, reload: { service.map { .success($0.answer(reload: true)) } ?? .failure(.init("the node isn't running")) })
        seams.now = { Date(timeIntervalSince1970: 1_700_000_000) }
        seams.looks = 200
        // A look every poll slice, bounded by a patience: the flow ends on what the node says, never on a time.
        let patience = TwoNodeWorld.Box<Patience>()
        patience.value = Patience()
        seams.pause = { _ = patience.value?.waited(0.02) }
        return NodePinFlow.run(line, seams: seams)
    }

    private func from() throws -> String {
        String(try NodePinFlow.generation(side: .mac, uid: TwoNodeWorld.macUID, base: world.base.path, owner: TwoNodeWorld.asRoot).get())
    }

    // MARK: The flow

    /// Pin, link, unpin: the helper's word and the node's observation said apart, the trust file written by the real
    /// helper, the link up only after both sides pinned, the peer's rows gone at the removal.
    @Test func pinLinksAndARemovalIsDurableThenClosed() async throws {
        let vault = Vault()
        let (macTexts, homeTexts) = (Texts(), Texts())
        macTexts.set(["mac: the review"])
        homeTexts.set(["linuxhost: the build"])
        let mac = macService(vault, macTexts)
        mac.start()
        defer { mac.stop() }
        // The key is made at the service's first ask of the vault; `nodes show`'s line is it, this Mac's id and name.
        #expect(await eventually { mac.answer(reload: false).pin != nil })
        let fingerprint = try #require(vault.fingerprint)
        let shown = mac.answer(reload: false)
        #expect(shown.pin == "node \(fingerprint) \(world.mac.id) \(world.mac.name)" && shown.compare == "compare: \(NodeKey.grouped(fingerprint))")
        #expect(shown.generation == nil && shown.peer == nil && shown.needs == nil, "\(shown)")

        // Linuxhost pins the Mac's line; its endpoint is up, its node's server on the control socket.
        let macLine = try #require(shown.pin)
        let macPin = try #require(NodePin(line: macLine))
        try world.write(world.linuxTrust(peers: [macPin]), .linux)
        let linuxhost = try world.linuxhost()
        current.value = linuxhost
        let home = linuxhostService(linuxhost, homeTexts)
        home.start()
        defer { home.stop() }
        #expect(await eventually { home.answer(reload: false).pin == linuxhost.pinLine })
        let line = try #require(linuxhost.pinLine)

        // The Mac pins linuxhost's line as shown: first creation, from generation 0.
        #expect(try from() == "0")
        let ran = TwoNodeWorld.Box<[String]>()
        let added = try await offPool { try self.pin(["sudo", "-k", MacNodeSetup.helper, "--add", line, "--from", "0"], service: mac, ran: ran) }
        #expect(ran.value == ["/usr/bin/sudo", "-k", MacNodeSetup.helper, "--add", line, "--from", "0"])
        #expect(added.status == 0 && added.lines.first == "pin durable: generation 1 (\(world.linux.name))", "\(added)")
        #expect(added.lines.count == 2 && (added.lines[1].hasPrefix("linked with \(world.linux.name) at ") || added.lines[1].hasPrefix("the node read it")), "\(added)")
        let written = try String(contentsOf: world.trustPath(.mac), encoding: .utf8)
        #expect(written.contains("peer \(line.dropFirst(5))\n") && written.contains("generation 1\n"), "\(written)")
        // Linked: each side's card holds the other's sessions.
        #expect(await eventually { mac.answer(reload: false).peer?.sessions?.map(\.title) == ["linuxhost: the build"] })
        #expect(await eventually { home.answer(reload: false).peer?.sessions?.map(\.title) == ["mac: the review"] })
        let card = try #require(mac.answer(reload: false).peer)
        #expect(card.id == world.linux.id && card.name == world.linux.name && card.reachable && card.open == "https://\(world.linux.name):\(NodeLinks.originPort)/")
        #expect(mac.answer(reload: false).generation == 1)
        // A change on either node reaches the other at the service's own pace.
        macTexts.set(["mac: the review", "mac: the notes"])
        #expect(await eventually { home.answer(reload: false).peer?.sessions?.map(\.title) == ["mac: the review", "mac: the notes"] })
        homeTexts.set(["linuxhost: done"])
        #expect(await eventually { mac.answer(reload: false).peer?.sessions?.map(\.title) == ["linuxhost: done"] })

        // A stale generation changes nothing, and says so.
        let stale = try await offPool { try self.pin(["sudo", "-k", MacNodeSetup.helper, "--remove", self.world.linux.id, "--from", "0"], service: mac) }
        #expect(stale.status == 1 && stale.lines == ["the helper wrote nothing: the trust is unchanged"], "\(stale)")
        #expect(mac.answer(reload: false).peer?.reachable == true)

        // The removal: durable by the helper's word, closed by the node's observation, the rows gone.
        #expect(try from() == "1")
        let removed = try await offPool { try self.pin(["sudo", "-k", MacNodeSetup.helper, "--remove", self.world.linux.id, "--from", "1"], service: mac) }
        #expect(removed.status == 0 && removed.lines == ["removal durable: generation 2", "link closed at \(NodePinFlow.clock(Date(timeIntervalSince1970: 1_700_000_000)))"], "\(removed)")
        let after = mac.answer(reload: false)
        #expect(after.peer == nil && after.generation == 2 && after.trust == nil, "\(after)")
        #expect(await eventually { home.answer(reload: false).peer?.reachable == false })
        #expect(home.answer(reload: false).peer?.sessions == nil, "down, the peer's sessions are unknown")
    }

    /// Anything but `yes` at the helper's prompt changes nothing; a node that can't be asked leaves the 30 s look.
    @Test func noYesNothingChangesAndAReloadNotTakenIsSaid() async throws {
        let linuxhost = try world.linuxhost()
        current.value = linuxhost
        let line = try #require(linuxhost.pinLine)
        let refused = try pin(["sudo", "-k", MacNodeSetup.helper, "--add", line, "--from", "0"], service: nil, says: "y\n")
        #expect(refused.status == 1 && refused.lines == ["the helper wrote nothing: the trust is unchanged"], "\(refused)")
        #expect(!FileManager.default.fileExists(atPath: world.trustPath(.mac).path))
        let added = try pin(["sudo", "-k", MacNodeSetup.helper, "--add", line, "--from", "0"], service: nil)
        #expect(added.status == 0 && added.lines == ["pin durable: generation 1 (\(world.linux.name))", "the node reads it within 30 s (the reload wasn't taken: the node isn't running)"], "\(added)")
        let removed = try pin(["sudo", "-k", MacNodeSetup.helper, "--remove", world.linux.id, "--from", "1"], service: nil)
        #expect(removed.lines == ["removal durable: generation 2", "the node drops it within 30 s (the reload wasn't taken: the node isn't running)"], "\(removed)")
    }

    /// Only a trust helper's line is ever run: the helper at its fixed path, `-k`, one change, `--from`.
    @Test func onlyAHelpersLineRuns() throws {
        let helper = MacNodeSetup.helper
        let node = "node \(String(repeating: "ab", count: 32)) nLinux11CNTRL linuxhost.tail1234.ts.net"
        func parse(_ words: [String], linux: Bool = false) -> Result<NodePinFlow.Line, NodePinFlow.Refused> {
            NodePinFlow.parse(words, helper: linux ? NodePinFlow.linuxHelper : helper, linux: linux)
        }
        let good = try parse(["sudo", "-k", helper, "--add", node, "--from", "3"]).get()
        #expect(good.arguments == ["/usr/bin/sudo", "-k", helper, "--add", node, "--from", "3"] && good.from == 3)
        #expect(try parse(["sudo", "-k", helper, "--remove", "nLinux11CNTRL", "--from", "0"]).get().change == .remove("nLinux11CNTRL"))
        #expect(try parse(["sudo", "-k", NodePinFlow.linuxHelper, "--reads", "on", "--from", "4"], linux: true).get().change == .other("reads on"))
        #expect(try parse(["sudo", "-k", NodePinFlow.linuxHelper, "--block", "nPhone33CNTRL", "--from", "4"], linux: true).get().change == .other("block nPhone33CNTRL"))
        let refused: [[String]] = [
            ["sudo", helper, "--add", node, "--from", "3"],
            ["sudo", "-k", "/bin/sh", "--add", node, "--from", "3"],
            ["sudo", "-k", helper + "/../x", "--add", node, "--from", "3"],
            ["sudo", "-n", helper, "--add", node, "--from", "3"],
            ["sudo", "-k", helper, "--add", node, "--from", "03"],
            ["sudo", "-k", helper, "--add", node, "--from", "3", ";", "id"],
            ["sudo", "-k", helper, "--add", node + " x", "--from", "3"],
            ["sudo", "-k", helper, "--add", "peer " + node.dropFirst(5), "--from", "3"],
            ["sudo", "-k", helper, "--remove", "../etc", "--from", "3"],
            ["sudo", "-k", helper, "--reads", "on", "--from", "3"],
            ["sudo", "-k", helper, "--exec", "id", "--from", "3"],
            ["env", "-k", helper, "--add", node, "--from", "3"],
            ["sudo", "-k", NodePinFlow.linuxHelper, "--add", node, "--from", "3"],
            [],
        ]
        for words in refused {
            guard case .failure = parse(words) else { Issue.record("taken: \(words)"); continue }
        }
        // The Mac's own lines, as its page shows them, are taken word for word.
        #expect(MacNodeSetup.addLine(node: node, from: 3) == "sudo -k '\(helper)' --add '\(node)' --from 3")
        #expect(MacNodeSetup.removeLine(stableID: "nLinux11CNTRL", from: 4) == "sudo -k '\(helper)' --remove 'nLinux11CNTRL' --from 4")
    }

    /// The line's child runs on the caller's descriptors, its stdout read whole and its status its own.
    @Test func theLinesProgramIsRunAndItsWordRead() async throws {
        let ran = await offPool { NodePinFlow.onTerminal(["/bin/sh", "-c", "echo 'written: generation 4, \(String(repeating: "c", count: 64))'; exit 0"]) }
        #expect(ran?.status == 0 && ran?.output == "written: generation 4, \(String(repeating: "c", count: 64))\n")
        let failed = await offPool { NodePinFlow.onTerminal(["/bin/sh", "-c", "exit 3"]) }
        #expect(failed?.status == 3 && failed?.output == "")
        #expect(await offPool { NodePinFlow.onTerminal(["/no/such/program"]) } == nil)
    }

    /// `--from` for a built line: 0 only for an absent file; a file that gives no trust is refused, never taken as 0.
    @Test func theGenerationToChangeFrom() throws {
        #expect(try from() == "0")
        try world.write(world.macTrust(generation: 7, peers: []), .mac)
        #expect(try from() == "7")
        try Data("vibeswitcher-trust 1\ngeneration x\n".utf8).write(to: world.trustPath(.mac))
        guard case .failure = NodePinFlow.generation(side: .mac, uid: TwoNodeWorld.macUID, base: world.base.path, owner: TwoNodeWorld.asRoot) else {
            return _ = Issue.record("a malformed file was taken as a generation")
        }
    }

    // MARK: The card's masks, and what the service needs

    /// Every text of the peer's card is masked by this node's own `Redaction` and its own live pairing codes, when it
    /// is kept and again each time it is given out; this node's own summary is masked by its codes before it leaves.
    @Test func thePeerCardIsMaskedByThisNodesOwnMasks() async throws {
        let vault = Vault()
        let (macTexts, homeTexts) = (Texts(), Texts())
        let code = "Zm9vYmFyYmF6cXV4MTIzNA"
        let later = "QUJDREVGR0hJSktMTU5PUA"
        let token = "ghp_" + String(repeating: "a1B2", count: 9)
        homeTexts.set(["deploy with \(token)", "open the page ?pair=\(code)", "the code \(later) again"], question: "paste \(token)?\nsecond line")
        macTexts.set(["mac says \(code)"])
        macTexts.set(codes: [code])
        let mac = macService(vault, macTexts)
        mac.start()
        defer { mac.stop() }
        #expect(await eventually { mac.answer(reload: false).pin != nil })
        let macLine = try #require(mac.answer(reload: false).pin)
        let macPin = try #require(NodePin(line: macLine))
        try world.write(world.linuxTrust(peers: [macPin]), .linux)
        let linuxhost = try world.linuxhost()
        current.value = linuxhost
        try world.write(world.macTrust(peers: [world.linuxPin(fingerprint: linuxhost.endpoint.fingerprint)]), .mac)
        let home = linuxhostService(linuxhost, homeTexts)
        home.start()
        defer { home.stop() }
        mac.reload()
        #expect(await eventually { mac.answer(reload: false).peer?.sessions?.count == 3 })
        let sessions = try #require(mac.answer(reload: false).peer?.sessions)
        let texts = sessions.map(\.title) + sessions.compactMap(\.question)
        #expect(!texts.contains { $0.contains(token) || $0.contains(code) }, "\(texts)")
        #expect(sessions.allSatisfy { $0.question?.contains("second line") != true }, "only a question's first line travels")
        #expect(texts.contains { $0.contains(later) }, "not a live code yet: \(texts)")
        // A code that goes live after the summary was kept is masked at the next emission.
        macTexts.set(codes: [code, later])
        let again = try #require(mac.answer(reload: false).peer?.sessions)
        #expect(!(again.map(\.title) + again.compactMap(\.question)).contains { $0.contains(later) }, "\(again)")
        // The Mac's own title left it masked by its own live code.
        #expect(await eventually { home.answer(reload: false).peer?.sessions?.count == 1 })
        #expect(home.answer(reload: false).peer?.sessions?.first?.title.contains(code) == false)
    }

    /// The server's projects as the link names them (T2): each project with a lead, its folder under home (one outside
    /// it given empty, which the summary leaves out), whether its lead runs, its team and its open cards in the board's
    /// order; and the sessions running counted into the load.
    @Test func theServersProjectsAndCardsBecomeTheSummarysFacts() throws {
        let home = "/home/dev"
        func task(_ id: String, _ status: LeadTask.Status) -> LeadTask {
            LeadTask(id: id, slug: id, title: "card \(id)", contract: LeadContract(goal: "g", acceptance: [], boundaries: [], context: ""), status: status)
        }
        var board = LeadBoard()
        board.tasks = [task("a", .running), task("b", .done), task("c", .planned), task("d", .abandoned), task("e", .review)]
        var stopped = LeadBoard()
        stopped.leadSession = "host-1"
        var running = LeadStore.Lead(project: NodeIds.project(root: "\(home)/dev/wallet"), root: "\(home)/dev/wallet")
        running.session = UUID()
        let held = LeadStore.Lead(project: NodeIds.project(root: "\(home)/notes"), root: "\(home)/notes")
        let outside = LeadStore.Lead(project: NodeIds.project(root: "/srv/site"), root: "/srv/site")
        let asking = Session(tty: "ttys004", agent: .claude, pid: 10, startedAt: Date(timeIntervalSince1970: 100), cwd: nil, project: "site", task: nil,
                             status: .needsInput, statusSince: Date(timeIntervalSince1970: 200), detail: nil, hasHooks: true, inTerminalApp: false)
        var working = asking
        working.status = .working
        var quiet = asking
        quiet.status = .idle
        let facts = NodeLinkService.facts(leads: [running, held, outside], boards: ["\(home)/dev/wallet": board, "\(home)/notes": stopped],
                                          sessions: [asking, working, quiet],
                                          home: home + "/", load: .init(load1: 5, cores: 4), node: .init(system: .linux, commit: "abcdef1", started: 9))
        let id = { (root: String) in String(NodeIds.project(root: root).split(separator: ":").last!) }
        #expect(facts.projects == [.init(id: id("\(home)/dev/wallet"), name: "wallet", folder: "dev/wallet", lead: .running, team: 0, cards: 3),
                                   .init(id: id("\(home)/notes"), name: "notes", folder: "notes", lead: .held, team: 0, cards: 0),
                                   .init(id: id("/srv/site"), name: "site", folder: "", lead: .none, team: 0, cards: 0)], "\(facts.projects)")
        #expect(facts.cards.map(\.title) == ["card a", "card c", "card e"] && facts.cards.map(\.column) == ["running", "planned", "review"])
        #expect(facts.load == .init(load1: 5, cores: 4, running: 2) && facts.node.commit == "abcdef1")
        // The project outside home doesn't leave the node.
        let made = NodeSummary.make(seq: 1, sources: [], facts: facts, mask: { $0 }).summary
        #expect(made.projects.map(\.name) == ["wallet", "notes"] && made.projectsCut)
    }

    /// No key from the host (the pins record names a build from before 4040373f), and nothing dials; the card says
    /// what is needed. Tailscale's copy refused: the same, with its line.
    @Test func withoutAKeyOrTailscaleNothingDialsAndTheNeedIsSaid() async throws {
        let vault = Vault()
        vault.refuse("This Mac's pins record names the build 0123456789ab, from before 4040373f")
        let linuxhost = try world.linuxhost()
        current.value = linuxhost
        try world.write(world.macTrust(peers: [world.linuxPin(fingerprint: linuxhost.endpoint.fingerprint)]), .mac)
        let mac = macService(vault, Texts())
        mac.start()
        defer { mac.stop() }
        #expect(await eventually { mac.answer(reload: false).needs?.contains("from before 4040373f") == true })
        let needing = mac.answer(reload: true)
        #expect(needing.pin == nil && needing.peer == nil && vault.fingerprint == nil, "\(needing)")
        #expect(linuxhost.outcomes.isEmpty, "nothing dialled without a key")
        // The gate lifts (the old build's row dropped): the key is made, and the line shown.
        vault.refuse(nil)
        #expect(await eventually { mac.answer(reload: false).pin != nil })
        // Tailscale's status gone (the copy refused): no line, and the refusal's own words.
        world.set(status: "", on: .mac)
        let unread = mac.answer(reload: false)
        #expect(unread.pin == nil && unread.needs == Tailnet.unverified.description, "\(unread)")
    }

    /// The sessions as the link names them: ids in the summary's letters, a team's project by its id, the question only
    /// while it waits.
    @Test func theServersSessionsBecomeTheSummarysRows() throws {
        var session = Session(tty: "ttys004", agent: .claude, pid: 10, startedAt: Date(timeIntervalSince1970: 100), cwd: nil, project: "site", task: nil,
                              status: .needsInput, statusSince: Date(timeIntervalSince1970: 200), detail: nil, hasHooks: true, inTerminalApp: false)
        session.customName = "the release"
        let prompts = [NodeSessions.id(of: session): SessionPrompt(menu: ScreenMenu(question: "Deploy?\nreally", options: [], selected: 0), at: Date())]
        let rows = NodeLinkService.sources([session], prompts: prompts)
        #expect(rows == [.init(id: "ttys004", project: nil, title: "the release", state: .waiting, question: "Deploy?\nreally", activity: 200, kind: .plain)], "\(rows)")
        #expect(NodeSummary.make(seq: 1, sources: rows, mask: { $0 }).summary.sessions.first?.question == "Deploy?")
        session.status = .working
        session.customName = nil
        session.task = "ship it"
        let working = NodeLinkService.sources([session], prompts: prompts)
        #expect(working.first?.state == .working && working.first?.question == nil && working.first?.title == "site: ship it")
        #expect(working.allSatisfy { NodeSummary.isID($0.id) })
    }
}
