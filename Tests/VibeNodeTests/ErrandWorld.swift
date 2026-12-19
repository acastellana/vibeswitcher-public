import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// Errands on a scratch host in this process (`NodeTestHost`, `macApp`: on the Mac too): its link welcomed, a scratch
/// repository, a lead engine on the link (the lead's cards and readers, empty of errands by construction), the server's
/// requests with that engine, and the node's errands with their seams: the gate injected on (`reviewed`, `stored`), the
/// host's own vault book for the stamps (a session's stamp made as the host makes it, `ErrandStamp.HostFacts` from the
/// host's own record of the session), the vault's record in memory (`MemoryVaultV2`), the engine's clock injected, and
/// every outcome caught where it would be posted (`posted`).
final class ErrandWorld: @unchecked Sendable {
    let host: NodeTestHost
    let link: HostLink
    let engine: LeadEngine
    let requests: Requests
    let errands: Errands
    let memory = MemoryVaultV2()
    let repo: String
    var queue: DispatchQueue { link.queue }
    /// The engine's clock, as the errands read it.
    let clock = Locked(Date(timeIntervalSince1970: 1_800_000_000))
    /// What would have been posted to a session's steer inbox: the text, its sender, the session.
    let posted = Locked<[(text: String, sender: SteerMessage.Sender, session: UUID)]>([])
    let notes = Locked<[String]>([])
    /// What the errands said as a problem (the server's health digest's): errands held.
    let problems = Locked<[String]>([])
    /// Whether each session is the user's (the host's `isYours`), as the world last made a stamp for it (default: yes).
    let yours = Locked<[UUID: Bool]>([:])
    /// The requests' lines: those that reach the health digest (`note`, the server's `say`) and the log's alone
    /// (`privately`, the server's `sayPrivately`).
    let serverNotes = Locked<[String]>([])
    let privateNotes = Locked<[String]>([])

    private init(host: NodeTestHost, link: HostLink, repo: String) {
        self.host = host
        self.link = link
        self.repo = repo
        var options = LeadEngine.Options()
        options.answersTrust = false
        options.home = host.home.path
        engine = LeadEngine(root: host.root, nodeRoot: nil, link: link, clock: nil, options: options)
        let (serverNotes, privateNotes) = (serverNotes, privateNotes)
        requests = Requests(link: link, sessions: nil, rule: CardWorld.rule, root: host.root, hostSocket: host.socket, commit: "test", hostPID: 1,
                            note: { line in serverNotes.mutate { $0.append(line) } }, privately: { line in privateNotes.mutate { $0.append(line) } })
        requests.shutdown = { .error("not in this test") }
        requests.engine = engine
        requests.actionRecord = memory.client
        let notes = notes
        errands = Errands(queue: link.queue, root: host.root, nodeName: "testnode", note: { line in notes.mutate { $0.append(line) } })
        let (clock, posted, book, link) = (clock, posted, host.book, link)
        errands.now = { clock.value }
        let problems = problems
        errands.problem = { line in problems.mutate { $0.append(line) } }
        errands.reviewed = true
        errands.stored = "text"
        errands.sessions = { link.sessions }
        errands.verify = { stamps in try book.vault(folder: host.root, as: { .app }).verifyErrand(stamps) }
        // The host's facts of a session now, as `HostServer` gives them for `errandFacts`: its start and folder, and whether
        // it is the user's as this world last said (`yours`).
        let yours = yours
        errands.currentFacts = { session in
            let hosted = link.queue.sync { link.sessions.first { $0.id.uuidString.lowercased() == session.lowercased() && $0.isLive } }
            let facts = hosted.map { ErrandStamp.HostFacts(startedAt: $0.startedAt, cwd: $0.cwd, isYours: yours.value[$0.id] ?? true) }
            return try book.vault(folder: host.root, as: { .app }, errand: { facts }).errandFacts(session: session)
        }
        errands.vaultV2 = memory.client
        errands.delivery = Self.delivery(link: link, posted: posted)
        requests.errands = errands
    }

    /// Where an outcome would be posted, as the engine's `tell` posts it: to the live session with the stamped start
    /// (`ended` otherwise), once while a message under its id waits (`posted` keeps what went; `waiting` the ids not taken).
    static func delivery(link: HostLink, posted: Locked<[(text: String, sender: SteerMessage.Sender, session: UUID)]>,
                         waiting: Locked<Set<String>> = Locked([])) -> ErrandDelivery {
        ErrandDelivery(sessions: { link.sessions }, post: { text, sender, id, session, startedAt, then in
            guard link.sessions.contains(where: { $0.id == session && $0.isLive && abs($0.startedAt.timeIntervalSince1970 - startedAt) < 0.001 }) else {
                return then(.ended)
            }
            guard !waiting.value.contains(id) else { return then(.delivered) }
            waiting.mutate { _ = $0.insert(id) }
            posted.mutate { $0.append((text, sender, session)) }
            then(.delivered)
        })
    }

    static func make(_ scratch: Scratch, restore: Bool = true) async throws -> ErrandWorld {
        let host = try NodeTestHost(scratch, macApp: true)
        let repo = host.folder.appendingPathComponent("repo", isDirectory: true)
        try await scratchRepository(repo)
        let link = HostLink(dialer: host.dialer, root: host.root, queue: DispatchQueue(label: "errand-world"), sweep: { _ in })
        link.start()
        try #require(await eventually(timeout: 60) { link.queue.sync { link.state == .connected } }, "the link was never welcomed")
        let world = ErrandWorld(host: host, link: link, repo: repo.resolvingSymlinksInPath().path)
        // The user's setting in the vault: text (the build's review injected on, `reviewed`).
        _ = try world.memory.client.setErrands(level: "text")
        if restore { await world.restore() }
        return world
    }

    /// The errands' keep taken back (or not), as at a server's first welcome.
    func restore() async {
        let done = Locked(false)
        let errands = errands
        queue.async { errands.restore { done.value = true } }
        _ = await eventually(timeout: 60) { done.value }
    }

    func stop() {
        #expect(requests.offQueueReplies.isEmpty, "answered off the requests' queue: \(requests.offQueueReplies.sorted())")
        host.stop()
    }

    var project: String { NodeIds.project(root: repo) }

    // MARK: Sessions and stamps

    /// A live session of the scratch host running nothing but `sleep`, in `cwd` (the repository by default); listed by the
    /// link once it is.
    func session(label: String = "Asker", cwd: String? = nil) async throws -> HostSession {
        let session = try await host.spawn("exec /bin/sleep 600", cwd: cwd ?? repo, label: label)
        let link = link
        try #require(await eventually(timeout: 60) { link.queue.sync { link.sessions.contains { $0.id == session.id && $0.isLive } } })
        return session
    }

    /// The vault as a process of `session` reaches it: the host's book, the caller that session, its facts the host's
    /// (`isYours` as given: the host's `isYours` of a session the app opened that nobody typed into).
    func vault(for session: HostSession, isYours: Bool = true) -> LeadVault {
        let facts = ErrandStamp.HostFacts(startedAt: session.startedAt, cwd: session.cwd, isYours: isYours)
        yours.mutate { $0[session.id] = isYours }
        let id = session.id.uuidString
        return host.book.vault(folder: host.root, as: { .session(id) }, errand: { facts })
    }

    /// `session` made `role` of the repository's team in the host's vault (a lead started by the app; a worker by that
    /// lead).
    func makeLead(_ session: HostSession) async throws {
        // As the app starts a lead: the host's own book, asked as the app.
        let (vault, repo) = (host.book.vault(folder: host.root, as: { .app }), repo)
        try await offPool { try vault.bind(try vault.startLead(root: repo, branch: "main"), root: repo, session: session.id.uuidString) }
    }

    func makeWorker(_ session: HostSession, lead: HostSession) async throws {
        let repo = repo
        let leadVault = host.book.vault(folder: host.root, as: { .session(lead.id.uuidString) })
        try await offPool {
            let grant = try leadVault.issue(role: .worker, root: repo, task: "a-task")
            try leadVault.bind(grant, root: repo, session: session.id.uuidString)
        }
    }

    /// An errand's fields for `session`.
    func ask(_ session: HostSession, kind: ErrandAsk.Kind = .askUser, question: String = "Ship the parser now?",
             options: [String] = ["Yes", "Not yet"], answer: ErrandAsk.Form = .choice, proposal: ErrandAsk.Proposal? = nil,
             decideIn: TimeInterval? = nil, deadline: TimeInterval = ErrandAsk.defaultDeadline,
             blocks: [ErrandAsk.Block] = [], after: String? = nil) -> ErrandAsk {
        ErrandAsk(id: UUID().uuidString.lowercased(), session: session.id.uuidString.lowercased(), created: clock.value, kind: kind, question: question,
                  options: options, proposal: proposal, decideIn: decideIn, deadline: deadline, answer: answer,
                  blocks: kind == .uiShow && blocks.isEmpty ? [.init(text: "the parser's output", caption: "output")] : blocks, after: after)
    }

    /// `bytes` filed as request `id` by `session` as `vs-errand` files it: stamped by the host for that session, the two
    /// files written in the errands' folder (`check`: the preflight's, under its own digest).
    func write(_ bytes: Data, id: String, by session: HostSession, isYours: Bool = true, check: Bool = false) throws {
        let vault = vault(for: session, isYours: isYours)
        let digest = check ? Errands.checkDigest(bytes) : WalletStamp.digest(bytes)
        let stamp = try vault.sealErrand(session: session.id.uuidString.lowercased(), digest: digest)
        let folder = check ? errands.folder.appendingPathComponent("check", isDirectory: true) : errands.folder
        try VibePaths.ensurePrivate(folder)
        try VibePaths.writePrivate(JSONEncoder().encode(stamp), to: folder.appendingPathComponent("\(id).seal"))
        try VibePaths.writePrivate(bytes, to: folder.appendingPathComponent("\(id).json"))
    }

    /// `ask` filed by `session` and `errand.file` asked on the socket: the reply.
    func file(_ ask: ErrandAsk, by session: HostSession, isYours: Bool = true, check: Bool = false) async throws -> NodeWire.Reply? {
        try write(ask.encoded(), id: ask.id, by: session, isYours: isYours, check: check)
        var args: [String: NodeWire.Value] = ["id": .string(ask.id)]
        if check { args["check"] = .bool(true) }
        return await socket("errand.file", args, from: Self.process)
    }

    /// The card id an admitted filing's reply names.
    func filed(_ ask: ErrandAsk, by session: HostSession) async throws -> ErrandCard {
        let reply = try await file(ask, by: session)
        let id = try #require(reply?.result?["id"]?.string, "not admitted: \(String(describing: reply))")
        return try #require(queue.sync { errands.cards.card(id) })
    }

    /// A status or cancel stamp for `errand`, made by `session`'s process.
    func stamp(_ op: ErrandStamp.Op, errand: String, by session: HostSession, nonce: String = ErrandStamp.newNonce()) throws -> ErrandStamp {
        try vault(for: session).sealErrand(session: session.id.uuidString.lowercased(), digest: Errands.opDigest(op, errand: errand), op: op,
                                          errand: errand, nonce: nonce)
    }

    func stampValue(_ stamp: ErrandStamp) throws -> NodeWire.Value {
        try JSONDecoder().decode(NodeWire.Value.self, from: JSONEncoder().encode(stamp))
    }

    /// `errand.status` (or `cancel`) with `stamp`.
    func asker(_ op: ErrandStamp.Op, _ stamp: ErrandStamp) async throws -> NodeWire.Reply? {
        await socket("errand.\(op.rawValue)", ["stamp": try stampValue(stamp)], from: Self.process)
    }

    // MARK: Asking the server

    /// A process on the socket that is nobody's voice in particular (an agent's, a session's).
    static let process = PeerFacts(pid: 77_002, uid: getuid(), cgroup: nil, ancestry: [.init(pid: 77_002, startTicks: 9)], terminal: .named("ttytest-agent"),
                                   sessionMarker: true, underRunner: false)

    /// `kind` with `args` from `facts` on the Unix socket (`Requests.handle`), a new action id when it records.
    func socket(_ kind: String, _ args: [String: NodeWire.Value] = [:], action: String? = UUID().uuidString.lowercased(),
                from facts: PeerFacts = CardWorld.user) async -> NodeWire.Reply? {
        let reply = Locked<NodeWire.Reply?>(nil)
        let request = NodeWire.Request(id: UUID().uuidString, kind: kind, args: args, action: action)
        let requests = requests
        queue.async { requests.handle(request, from: facts) { reply.value = $0 } }
        _ = await eventually(timeout: 60) { reply.value != nil }
        return reply.value
    }

    /// A page's draft (`NodeLive`'s `.draft` route, as the hub hands it on).
    func pageDraft(_ kind: String, _ args: [String: NodeWire.Value], action: String = UUID().uuidString.lowercased()) async -> NodeWire.Reply? {
        let reply = Locked<NodeWire.Reply?>(nil)
        let request = NodeWire.Request(id: UUID().uuidString, kind: kind, args: args, action: action)
        let requests = requests
        queue.async {
            switch Principal.page([.read, .draft], terminals: false).route(kind) {
            case .draft where Requests.errandKinds.contains(kind): requests.errandDraft(request) { reply.value = $0 }
            case .draft: requests.draft(request) { reply.value = $0 }
            default: reply.value = .init(re: request.id, error: .init(.voice, "not a page's draft"))
            }
        }
        _ = await eventually(timeout: 60) { reply.value != nil }
        return reply.value
    }

    /// `errand.answer` on `card` from the terminal (the user's voice).
    /// `draft`: the card's draft as the terminal sends it, by the revision and digest it showed (`shown`; nil, the draft
    /// the card holds now).
    func answer(_ card: ErrandCard, choice: Int? = nil, text: String? = nil, draft: Bool = false, shown: ErrandCard.Draft? = nil, version: Int? = nil,
                confirmed: Bool = false, code: String? = nil) async -> NodeWire.Reply? {
        var args: [String: NodeWire.Value] = ["card": .string(card.id), "code": .string(code ?? card.code), "version": .int(version ?? card.version)]
        if let choice { args["choice"] = .int(choice) }
        if let text { args["text"] = .string(text) }
        if draft {
            args["draft"] = .bool(true)
            if let shown = shown ?? self.card(card.id)?.draft {
                args["draftRevision"] = .int(shown.revision)
                args["draftDigest"] = .string(shown.digest)
            }
        }
        if confirmed { args["confirmed"] = .bool(true) }
        return await socket("errand.answer", args)
    }

    /// The errands' clock moved on `seconds`, and their sweep run (the event a timeout waits on).
    /// Waits until `count` outcomes were posted (a delivery goes once the keep holding its ending has landed).
    func told(_ count: Int = 1) async throws {
        let posted = posted
        try #require(await eventually(timeout: 30) { posted.value.count >= count }, "told \(posted.value.count), not \(count)")
    }

    /// Every delivery the keep's writes so far release has been tried (before checking nothing was posted).
    func settled() { errands.flushKeep() }

    /// The engine's clock moved on and swept, and every ending the sweep settled kept (a timeout closes once its keep lands).
    func advance(_ seconds: TimeInterval) {
        clock.mutate { $0 = $0.addingTimeInterval(seconds) }
        let errands = errands
        queue.sync { errands.sweep() }
        errands.flushKeep()
    }

    func card(_ id: String) -> ErrandCard? { queue.sync { errands.cards.card(id) } }

    /// Everything a reader wrote, as one string to search.
    static func text(_ value: NodeWire.Value?) -> String { value.map { String(decoding: NodeWire.line($0), as: UTF8.self) } ?? "" }
}
