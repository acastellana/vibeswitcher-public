import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// Shows on a scratch host in this process (the errands design's slice 1a): its link welcomed, a scratch repository, a
/// lead engine on the link (the lead's cards and readers), the server's requests with that engine, the node's errands
/// (their gate off) and the node's shows with their seams: the gate injected on (`reviewed`, `stored`), the host's own
/// vault book for the stamps (a session's show stamp made as the host makes it), the vault's record in memory, and the
/// three clocks injected: the wall clock (`wall`), the continuous one (`continuous`, an item's life and the caps), and an
/// offset on the real awake clock (`awakeAhead`: a stamp's `awake` is the host's real one, so a stamp's age is moved by
/// moving the server's awake clock ahead of it).
final class ShowWorld: @unchecked Sendable {
    let host: NodeTestHost
    let link: HostLink
    let engine: LeadEngine
    let requests: Requests
    let errands: Errands
    private(set) var shows: Shows
    let memory = MemoryVaultV2()
    let repo: String
    var queue: DispatchQueue { link.queue }
    let wall = Locked(Date(timeIntervalSince1970: 1_800_000_000))
    let continuous = Locked(TimeInterval(10_000))
    let awakeAhead = Locked(TimeInterval(0))
    /// Whether each session is the user's (the host's `isYours`), as the world last made a stamp for it (default: yes).
    let yours = Locked<[UUID: Bool]>([:])
    let serverNotes = Locked<[String]>([])
    let privateNotes = Locked<[String]>([])
    let showNotes = Locked<[String]>([])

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
        // The node's errands as the server attaches them, their gate off (the build unreviewed): the shows' gate is its own.
        errands = Errands(queue: link.queue, root: host.root, nodeName: "testnode", note: { _ in })
        errands.vaultV2 = memory.client
        requests.errands = errands
        shows = Shows(queue: link.queue, root: host.root, note: { _ in })
        shows = makeShows()
    }

    /// A server's shows on this world (a restart makes a new one: its tray and counts empty, its start now).
    func makeShows(reviewed: Bool = true, stored: String? = "text") -> Shows {
        let showNotes = showNotes
        let shows = Shows(queue: link.queue, root: host.root, note: { line in showNotes.mutate { $0.append(line) } })
        let (wall, continuous, awakeAhead, book, link, host, yours) = (wall, continuous, awakeAhead, host.book, link, host, yours)
        shows.reviewed = reviewed
        shows.stored = stored
        shows.now = { wall.value }
        shows.continuousNow = { continuous.value }
        shows.awakeNow = { Platform.Clock.awakeSeconds() + awakeAhead.value }
        shows.startedAwake = Platform.Clock.awakeSeconds() + awakeAhead.value
        shows.sessions = { link.sessions }
        shows.verify = { stamps in try book.vault(folder: host.root, as: { .app }).verifyErrand(stamps) }
        shows.currentFacts = { session in
            let hosted = link.queue.sync { link.sessions.first { $0.id.uuidString.lowercased() == session.lowercased() && $0.isLive } }
            let facts = hosted.map { ErrandStamp.HostFacts(startedAt: $0.startedAt, cwd: $0.cwd, isYours: yours.value[$0.id] ?? true) }
            return try book.vault(folder: host.root, as: { .app }, errand: { facts }).errandFacts(session: session)
        }
        shows.vaultV2 = memory.client
        let engine = engine
        shows.projectRoot = { [weak engine] project in engine?.leads.leads[project]?.root }
        requests.shows = shows
        return shows
    }

    /// The server restarted: a new server's shows (nothing carried over), its start on the awake clock now.
    func restart() {
        queue.sync { shows = makeShows(reviewed: shows.reviewed, stored: shows.stored) }
    }

    static func make(_ scratch: Scratch) async throws -> ShowWorld {
        let host = try NodeTestHost(scratch, macApp: true)
        let repo = host.folder.appendingPathComponent("repo", isDirectory: true)
        try await scratchRepository(repo)
        let link = HostLink(dialer: host.dialer, root: host.root, queue: DispatchQueue(label: "show-world"), sweep: { _ in })
        link.start()
        try #require(await eventually(timeout: 60) { link.queue.sync { link.state == .connected } }, "the link was never welcomed")
        let world = ShowWorld(host: host, link: link, repo: repo.resolvingSymlinksInPath().path)
        _ = try world.memory.client.setShows(level: "text")
        return world
    }

    func stop() {
        #expect(requests.offQueueReplies.isEmpty, "answered off the requests' queue: \(requests.offQueueReplies.sorted())")
        host.stop()
    }

    var project: String { NodeIds.project(root: repo) }
    var folder: URL { shows.folder }

    // MARK: Sessions and stamps

    func session(label: String = "Shower", cwd: String? = nil) async throws -> HostSession {
        let session = try await host.spawn("exec /bin/sleep 600", cwd: cwd ?? repo, label: label)
        let link = link
        try #require(await eventually(timeout: 60) { link.queue.sync { link.sessions.contains { $0.id == session.id && $0.isLive } } })
        return session
    }

    /// `session` ended by the host, and the link told.
    func end(_ session: HostSession) async throws {
        let (socket, key) = (host.socket, host.appKey)
        _ = try await offPool { try HostCall.request(.kill(id: session.id), socket: socket, appKey: key, timeout: 30) }
        let link = link
        try #require(await eventually(timeout: 60) { link.queue.sync { link.sessions.first { $0.id == session.id }?.isLive == false } })
    }

    /// The vault as a process of `session` reaches it (`isYours` as given).
    func vault(for session: HostSession, isYours: Bool = true) -> LeadVault {
        let facts = ErrandStamp.HostFacts(startedAt: session.startedAt, cwd: session.cwd, isYours: isYours)
        yours.mutate { $0[session.id] = isYours }
        let id = session.id.uuidString
        return host.book.vault(folder: host.root, as: { .session(id) }, errand: { facts })
    }

    func makeLead(_ session: HostSession) async throws {
        let (vault, repo) = (host.book.vault(folder: host.root, as: { .app }), repo)
        try await offPool { try vault.bind(try vault.startLead(root: repo, branch: "main"), root: repo, session: session.id.uuidString) }
    }

    func makeWorker(_ session: HostSession, lead: HostSession, role: LeadLaunch.Role = .worker) async throws {
        let repo = repo
        let leadVault = host.book.vault(folder: host.root, as: { .session(lead.id.uuidString) })
        try await offPool {
            let grant = try leadVault.issue(role: role, root: repo, task: "a-task")
            try leadVault.bind(grant, root: repo, session: session.id.uuidString)
        }
    }

    /// A show's request by `session`.
    func request(_ session: HostSession, title: String = "The parser's output", blocks: [ShowRequest.Block] = [.init(text: "a b -> [a, b]", caption: "a case")],
                 created: Date? = nil) -> ShowRequest {
        ShowRequest(id: UUID().uuidString, session: session.id.uuidString, created: created ?? wall.value, title: title, blocks: blocks)
    }

    /// The host's show stamp of `bytes` for `session`'s request `id` (`digest`: what the stamp is of; `op`: a show's by default).
    func stamp(_ bytes: Data, id: String, by session: HostSession, isYours: Bool = true, digest: String? = nil, op: ErrandStamp.Op? = .show,
               nonce: String? = ErrandStamp.newNonce()) throws -> ErrandStamp {
        try vault(for: session, isYours: isYours).sealErrand(session: session.id.uuidString.lowercased(), digest: digest ?? Shows.digest(bytes), op: op,
                                                              errand: op == nil ? nil : id, nonce: op == nil ? nil : nonce)
    }

    /// `bytes` and `stamp` published as `vs-show` publishes them: `shows/<id>/`, its two files.
    func publish(_ bytes: Data, stamp: ErrandStamp, id: String) throws {
        let published = folder.appendingPathComponent(id, isDirectory: true)
        try VibePaths.ensurePrivate(folder)
        try VibePaths.ensurePrivate(published)
        try VibePaths.writePrivate(JSONEncoder().encode(stamp), to: published.appendingPathComponent("\(id).seal"))
        try VibePaths.writePrivate(bytes, to: published.appendingPathComponent("\(id).json"))
    }

    /// `request` stamped by `session`'s host, published, and `show.file` asked on the socket: the reply.
    @discardableResult
    func file(_ request: ShowRequest, by session: HostSession, isYours: Bool = true) async throws -> NodeWire.Reply? {
        let bytes = try request.encoded()
        try publish(bytes, stamp: try stamp(bytes, id: request.id, by: session, isYours: isYours), id: request.id)
        return await socket("show.file", ["id": .string(request.id)], from: ErrandWorld.process)
    }

    // MARK: Asking the server

    func socket(_ kind: String, _ args: [String: NodeWire.Value] = [:], action: String? = UUID().uuidString.lowercased(),
                from facts: PeerFacts = CardWorld.user) async -> NodeWire.Reply? {
        let reply = Locked<NodeWire.Reply?>(nil)
        let request = NodeWire.Request(id: UUID().uuidString, kind: kind, args: args, action: action)
        let requests = requests
        queue.async { requests.handle(request, from: facts) { reply.value = $0 } }
        _ = await eventually(timeout: 60) { reply.value != nil }
        return reply.value
    }

    /// A page's `show.dismiss` as the hub hands it on (`NodeLive`'s draft route, a page of `rights`).
    func dismiss(_ id: String, rights: LiveRights = [.read, .draft]) async -> NodeWire.Reply? {
        let reply = Locked<NodeWire.Reply?>(nil)
        let request = NodeWire.Request(id: UUID().uuidString, kind: "show.dismiss", args: ["show": .string(id)], action: UUID().uuidString.lowercased())
        let requests = requests
        queue.async {
            switch Principal.page(rights, terminals: false).route("show.dismiss") {
            case .draft: requests.showDismiss(request) { reply.value = $0 }
            case .refused(let code, let why): reply.value = .init(re: request.id, error: .init(code, why))
            default: reply.value = .init(re: request.id, error: .init(.unknownKind, "not a page's"))
            }
        }
        _ = await eventually(timeout: 60) { reply.value != nil }
        return reply.value
    }

    /// The tray now.
    var held: [ShowItem] { queue.sync { shows.held } }

    /// The continuous clock moved on `seconds`, and the tray swept.
    func advance(_ seconds: TimeInterval) {
        continuous.mutate { $0 += seconds }
        let shows = shows
        queue.sync { shows.sweep() }
    }

    /// The collector's work so far done.
    func collected() { shows.work.sync {} }

    /// A live hub on this world's requests, started.
    func live() -> NodeLive {
        let clock = NodeClock(queue: queue, now: { 0 }, schedule: { _, _ in {} })
        let live = NodeLive(requests: requests, sessions: nil, engine: engine, clock: clock, port: 0)
        queue.sync { live.start() }
        return live
    }

    static func text(_ value: NodeWire.Value?) -> String { value.map { String(decoding: NodeWire.line($0), as: UTF8.self) } ?? "" }
}
