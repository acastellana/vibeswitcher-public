import Foundation
import VibeCore

/// The live protocol and the web page joined to a server (the live plan's I1): the hub (lane B) fed by the stores, the
/// gate and its tokens (lane F), the page's files (lane C) and the listener (lane A), each behind its seam. The
/// integrator's file; `ServerStart` makes one, `NodeServer` hands it the Unix socket's `subscribe`, and `Requests` its
/// `web.open` and `web.revoke`.
///
/// - **Streams.** `node` (`NodeStatusStore`: `status` less its lists, with `web`), `sessions` (`Session.liveValue`, by
///   terminal), `leads` (`status`'s lead values, by root), `cards` (`CardStore.Card.value`, by `at`) and `boards`
///   (`LiveBoards`' `BoardValue`, by project: each lead's board, read-only). A lead's value
///   says its open cards and the witness's looks, which `LeadStore` doesn't send, so the leads are looked at again on
///   each change of the leads or the cards and at each of the engine's refreshes; an equal value sends nothing.
/// - **The web.** Off until a code or a token is alive (LW-D3): `follow()` at the start binds it only when
///   `web-tokens.json` holds a live token. `web.open` binds it (`WebAccess.listen`); a revoke closes every page
///   (`revoked`, 4403) and, with nothing alive, the listener. A sweep at each housekeeping drops late codes, closes a
///   page whose token ran out, and lets the listener go once nothing wants it.
/// - **Chats** (slice 2): `ChatStore` on the sessions' transcripts, a session's stream opened by its first `chat`
///   subscription and dropped a minute after its last; `chat.page` reads one. The hub takes both.
/// - **A web connection** is screened first (`WebRequestScreen`: a token reads and drafts, never the user's voice),
///   then the hub takes `subscribe` and `unsubscribe`, a draft goes to `Requests.draft` (I3), and what is left
///   (`status`, `questions`) goes to `Requests` as a peer that is nobody's voice.
///
/// On the engine's queue (`queue`): the listener's sockets are served there too, so a store's change, the hub's delta
/// and its frame are written in one turn, with no hop between (the plan's LW-D14).
public final class NodeLive: @unchecked Sendable {
    public let queue: DispatchQueue
    public let hub: LiveHub
    public let status: NodeStatusStore
    public let access: WebAccess
    public let web: NodeWebListener
    /// The page on the user's tailnet (`vibeswitcher web --tailnet`); none on a scratch server.
    public let tailnet: TailnetWeb?
    /// The page's files: the embedded ones, or a scratch server's folder.
    public let assets: LiveAssets
    /// The sessions' chats; none for a server with no sessions store.
    public private(set) var chats: ChatStore?
    /// The leads' boards (the `boards` stream, `vibeswitcher board`); none for a server with no engine.
    public private(set) var boards: LiveBoards?
    /// The `sessions` stream's values: each session with its prompt and draft.
    private var sessionValues: SessionLiveValues?

    private let requests: Requests
    /// The loopback page's screen: an acting page's user's requests go from it to `Requests.pageVoiced`.
    let screen: WebRequestScreen
    /// The tailnet page's screen (whether or not a tailnet is wanted): its refusals of errands and shows go to
    /// `privately`, as the loopback's.
    let tailnetScreen: WebRequestScreen
    /// Acting from the page (`ActingPages`): the loopback page's gate asks it; the tailnet's has none.
    public let acting: ActingPages
    /// Typing from the page, phase 1: the switch in this process's memory, made off with each `NodeLive` (each node
    /// start), set by a terminal's `web.typing.on` and `.off` alone.
    public let typing = PageTyping()
    private let sessions: NodeSessions?
    private let engine: LeadEngine?
    private let clock: NodeClock
    private let note: @Sendable (String) -> Void
    /// The leads' values as the `leads` stream follows them (a lead's open cards and looks are `status`'s additions).
    private let leads = Changes<NodeWire.Value>()
    private var leadIDs: Set<String> = []
    private var follows: [Subscription] = []
    private var ticks: [Subscription] = []

    /// Typing from the page as this node wires it (`LastingPairingTests` drives the same): each change this server
    /// publishes to the acting pages (a lowering of the level, a pairing or a page token dropped) passes the switch's lock
    /// before it goes on, so no frame judged on the old state is handed off after; a lasting pairing keeps typing on while
    /// the vault keeps a lasting key (`web_pairing lasting`), for the lasting browser's pairings alone (`types(_:lastingOnly:)`);
    /// which pairing is the lasting browser's moving tells the open streams again. `relay`: the watching relay's.
    static func wireTyping(_ typing: PageTyping, acting: ActingPages, screen: WebRequestScreen, relay: TerminalRelay?) {
        acting.published = { typing.barrier(); typing.refresh() }
        typing.lasting = { [weak acting] in acting?.keepsLastingBrowser ?? false }
        acting.lastingPairingsChanged = { typing.barrier(); typing.retell() }
        guard let relay else { return }
        relay.typing = TerminalRelay.Typing(page: typing, judges: { [weak screen] in screen?.types($0, lastingOnly: $1) ?? false })
        typing.onChange = { [weak relay] _ in relay?.queue.async { relay?.typingChanged() } }
    }

    /// How often late codes are dropped and pages whose token ran out are closed, in seconds.
    public static let sweepEvery = 30

    /// `port`: the web's (`NodeWeb.port` on the user's node; a scratch server's `--test-web-port=`, 0 for the kernel's
    /// pick). `webRoot`: a scratch server's `--test-web-root=`. `terminals`: what a page may do with a session's
    /// terminal (`term.open` through a `TerminalRelay`, the live plan's I4; `ServerArguments.webTerminal`: the user's
    /// node watches, a scratch server's `--test-web-terminal` types); nil, `term.open` is `unknown-kind`. `clock`: the
    /// engine's. `tailnet`: the user's node's page on the tailnet (`TailnetWeb`, on the same port at the tailnet's
    /// address); nil, `web --tailnet` is refused.
    public init(requests: Requests, sessions: NodeSessions?, engine: LeadEngine?, clock: NodeClock, port: UInt16 = NodeWeb.port,
                webRoot: URL? = nil, terminals mode: TerminalRelay.Mode? = nil, tailnet: TailnetWeb.Options? = nil,
                bind: WebBind = .direct, note: @escaping @Sendable (String) -> Void = { _ in }, privately: (@Sendable (String) -> Void)? = nil) {
        queue = requests.queue
        self.requests = requests
        self.sessions = sessions
        self.engine = engine
        self.clock = clock
        self.note = note
        hub = LiveHub(queue: queue, epoch: requests.epoch)
        let terminals = mode != nil
        if let mode { hub.terminals = TerminalRelay(link: requests.link, mode: mode, note: note) }
        // The node's live pairing codes, its loopback's and its tailnet's: what a terminal's mask and a transcript hide,
        // no other server's.
        let codes = PairingCodes()
        access = WebAccess(tokens: WebTokens(root: requests.root), codes: codes, note: note)
        hub.terminals?.liveCodes = codes
        let acting = ActingPages(vault: requests.link.vaultV2, note: note)
        self.acting = acting
        access.acting = acting
        requests.actingPages = acting
        let screen = WebRequestScreen(hub, terminals: terminals, note: note, privately: privately)
        self.screen = screen
        let bound = BoundPort()
        let assets = LiveAssets(folder: webRoot, port: { bound.port })
        self.assets = assets
        web = NodeWebListener(port: port, assets: assets, gate: access, handler: screen,
                              queue: queue, clock: clock, hello: { [weak requests] admission in
                                  guard let requests else { return nil }
                                  var hello = requests.webHello(admission, assets: assets.build)
                                  if terminals, admission.rights.contains(.read) { hello.kinds += Self.terminalKinds }
                                  return NodeWire.message(hello)
                              }, bind: bind, place: .loopback, note: { note($0) })
        bound.web = web
        // The tailnet's page: the same hub behind its own screen, which lets no terminal kind through.
        let liveQueue = requests.queue, liveHub = hub
        // Its refusals go to the page alone (`privately`), never to `note`, as the loopback screen's. Every frame its pages
        // are sent is masked (`TailnetMask`, with the node's live pairing codes); the loopback page's are sent whole.
        let tailnetScreen = WebRequestScreen(liveHub, terminals: false, note: note, privately: privately, masking: codes)
        self.tailnetScreen = tailnetScreen
        self.tailnet = tailnet.map { options in
            TailnetWeb(root: requests.root, queue: liveQueue, clock: clock, port: port, find: options.find, admitPeer: options.admitPeer, bind: bind,
                       folder: webRoot, handler: tailnetScreen,
                       hello: { [weak requests] admission in
                           guard let requests else { return nil }
                           // Not the node's own page: its hello lists none of the loopback page's reads (its screen
                           // refuses them too).
                           var hello = requests.webHello(admission, assets: assets.build)
                           hello.kinds.removeAll { Principal.loopbackKinds.contains($0) }
                           // Masked as everything else its pages are sent, its `auth` (the page's own token) whole.
                           return TailnetMask.hello(NodeWire.message(hello), codes: codes)
                       }, codes: codes, note: note)
        }
        let said = SaidWeb()
        status = NodeStatusStore(requests: requests, web: { said.live?.webValue() ?? NodeStatusStore.webOff })
        let web = web
        access.listen = {
            if let port = web.port { return .success(port) }
            do {
                return .success(try web.start())
            } catch {
                if case .refused(let why) = web.state { return .failure(WebTokens.Refusal(why)) }
                return .failure(WebTokens.Refusal("\(error)"))
            }
        }
        access.onChange = { [weak self] in
            self?.queue.async {
                guard let self else { return }
                self.web.follow()
                self.status.look()
            }
        }
        access.onRevoke = {
            web.closeAll(code: "revoked", reason: "this page's access was revoked: run `vibeswitcher web` again")
            // The user's revoke, and only it, has the host let the port go (H1).
            web.revoked()
        }
        hub.others = { [weak requests] request, transport, rights in
            guard let requests else { return }
            let answer = { (reply: NodeWire.Reply) in transport.send(NodeWire.message(reply)) }
            // Its route judged again here (the screen judged it first): the hub hands on neither its own kinds nor a
            // terminal's, so whether this server opens terminals doesn't matter.
            switch Principal.page(rights, terminals: false).route(request.kind) {
            // A draft is a page's alone, never `handle`'s; an errand card's goes to its own handler, never `draft`.
            case .draft where Requests.errandKinds.contains(request.kind): requests.errandDraft(request, reply: answer)
            // A show's dismissal: its own handler, never `draft` (nothing recorded, nobody told).
            case .draft where request.kind == "show.dismiss": requests.showDismiss(request, reply: answer)
            case .draft: requests.draft(request, reply: answer)
            // A private record's read (Between leads): never `handle`'s user's-voice path, which a page never passes.
            case .privateRead: requests.webRead(request, reply: answer)
            case .read: requests.handle(request, from: NodeLive.webPeer, reply: answer)
            case .refused(let code, let why): answer(.init(re: request.id, error: .init(code, why)))
            case .unknown, .hub, .terminal, .usersVoice, .toolPost, .pageVoice, .pagePaired:
                answer(.init(re: request.id, error: .init(.unknownKind, "this server doesn't take \(ConfigSeal.inert(request.kind, limit: 80)) from a page")))
            }
        }
        // An acting page's user's request (its token's, on this loopback listener: its origin the one it checks).
        screen.acting = acting
        // Watching ends at once: no chunk to a connection whose right went, its streams dropped before its close.
        hub.terminals?.watching = { [weak screen] in screen?.watching($0) ?? false }
        // Typing from the page, phase 1: this loopback screen's connections alone, each frame judged by it (its token
        // admitted by the gate now) under the switch's lock as it is handed to the link; each change told to the open
        // streams.
        screen.loopback = true
        let gate = access, typing = typing
        screen.admitted = { [weak gate] in gate?.holds($0) ?? false }
        requests.pageTyping = typing
        Self.wireTyping(typing, acting: acting, screen: screen, relay: mode == .watch ? hub.terminals : nil)
        screen.onWatchEnded = { [weak hub] in hub?.endTerminals($0) }
        screen.onPageVoice = { [weak requests, weak web] request, credentials, transport in
            guard let requests else { return }
            let origin = "http://\(credentials.origin ?? "127.0.0.1:\(web?.port.map(String.init) ?? "?")")"
            requests.pageVoiced(request, credentials: credentials, origin: origin) { reply in transport.send(NodeWire.message(reply)) }
        }
        // Marked not acting at once; closed on the listener's queue, as every other close of a page's connection.
        let listenerQueue = queue
        acting.onLowered = { [weak screen] level in
            guard level == "off" else { return }
            screen?.endActing(code: "acts-off", reason: "acting from the page was turned off: reads and drafts go on after a reconnect", closeOn: listenerQueue)
        }
        // Every page token of either gate is the vault's (the acting review's fix B).
        access.tokenAuthority = (acting, "loopback")
        self.tailnet?.access.tokenAuthority = (acting, "tailnet")
        requests.pairings = PairingSeat(holds: { [weak screen] in screen?.holdsPairing($0) ?? false },
                                        confirm: { [weak screen] code, secret, rights in screen?.confirmPairing(code, secret: secret, rights: rights) ?? false },
                                        toPasskeyPages: { [weak screen] in screen?.toPasskeyPages($0) ?? 0 },
                                        toPasskeyPage: { [weak screen] in screen?.toPasskeyPage($0, $1) },
                                        confirmLasting: { [weak screen] code, secret, rights in
                                            screen?.confirmPairing(code, secret: secret, rights: rights, lasting: true) ?? false
                                        })
        screen.onPagePaired = { [weak requests] request, credentials, transport in
            requests?.pagePaired(request, credentials: credentials) { reply in transport.send(NodeWire.message(reply)) }
        }
        acting.onLost = { [weak screen] key in screen?.endActing(key: key, closeOn: listenerQueue) }
        // web_pairing turned off: every pairing was dropped, so every page that watches ends now.
        acting.onPairingEnded = { [weak screen] in
            screen?.endActing(code: "acts-off", reason: "lasting pairings were turned off: pair this page again with `vibeswitcher web`", closeOn: listenerQueue)
        }
        // The vault's first answer in: a kept lasting key wants the listener (its page's address opens again).
        acting.onLoaded = { [weak self] in
            self?.access.onChange?()
            // The vault's first answer: a lasting key kept before this start turns typing on again.
            self?.typing.refresh()
        }
        acting.onPageTokenLost = { [weak screen, weak tailnetScreen] sha in
            screen?.endToken(sha256: sha, closeOn: listenerQueue)
            tailnetScreen?.endToken(sha256: sha, closeOn: listenerQueue)
        }
        // A new level: each confirmed page told its rights at it, on its open connection.
        acting.onLevel = { [weak screen] _ in screen?.relevel(on: listenerQueue) }
        let hub = hub
        requests.liveSeq = { [weak hub] in hub?.seq(of: $0) ?? 0 }
        requests.web = access
        requests.tailnet = self.tailnet
        requests.webValue = { said.live?.webValue() ?? NodeStatusStore.webOff }
        said.live = self
    }

    /// What a server that opens terminals adds to a page's `hello.kinds`.
    public static let terminalKinds: [String] = KindSpec.all.filter { $0.servedBy == .terminalRelay }.map(\.name)

    /// A web connection as `Requests` sees it: no process, no terminal, no cgroup. It is never the user's voice (the
    /// screen refuses those kinds before; this is the second lock), and nobody's tool server.
    static let webPeer = PeerFacts(pid: 0, uid: nil, cgroup: nil, ancestry: nil, terminal: .none, sessionMarker: nil, underRunner: nil)

    /// The streams fed, the leads looked at, the web brought to what the tokens want, and the sweeps on the clock. On
    /// `queue`, once.
    public func start() {
        dispatchPrecondition(condition: .onQueue(queue))
        let sessionsStream = LiveStream(collection: "sessions", order: .field("terminal"))
        let leadsStream = LiveStream(collection: "leads", order: .field("root"))
        let cardsStream = LiveStream(collection: "cards", order: .fields(["at"]))
        // A card too large for a snapshot's part is withheld whole, never cut (what it asks is decided on whole): its
        // stub keeps its place on the page, with the command that shows it.
        cardsStream.oversized = .withhold(stub: CardStore.Card.tooLargeStub)
        let nodeStream = LiveStream(collection: "node")
        for stream in [sessionsStream, leadsStream, cardsStream, nodeStream] { hub.add(collection: stream.collection, stream) }
        if let sessions {
            let values = SessionLiveValues(queue: queue, sessions: sessions, drafts: requests.sessionDrafts, held: requests.heldSends,
                                           hosts: requests.link.changes)
            values.start()
            hub.follow(values.changes, into: sessionsStream) { $0 }
            sessionValues = values
            status.watch(sessions.changes)
            // Long messages' TL;DRs from the engine's AI summaries (`TeamSummaryWatch`), when there is an engine.
            let chats = ChatStore(queue: queue, home: requests.home, sessions: sessions.changes, note: note, summaries: engine?.messageSummaries,
                                  ask: engine.map { engine in { session, entry, message in engine.summarizeMessage(session: session, entry: entry, message: message) } },
                                  extras: engine?.chatExtras, codes: access.liveCodes)
            chats.start(clock: clock)
            hub.chats = chats
            self.chats = chats
        }
        status.watch(requests.link.changes)
        if let engine {
            hub.follow(engine.cards.changes, into: cardsStream) { $0.value }
            status.watch(engine.leads.changes)
            status.watch(engine.cards.changes)
            follows.append(engine.leads.changes.subscribe(on: queue) { [weak self] _ in self?.lookLeads() })
            follows.append(engine.cards.changes.subscribe(on: queue) { [weak self] _ in self?.lookLeads() })
            follows.append(engine.deliveryMarks.subscribe(on: queue) { [weak self] _ in self?.lookLeads() })
        }
        lookLeads()
        hub.follow(leads, into: leadsStream) { $0 }
        if let engine { startBoards(engine) }
        if let errands = requests.errands { startErrands(errands) }
        if let shows = requests.shows { startShows(shows) }
        status.start(clock: clock)
        hub.follow(status.changes, into: nodeStream) { $0 }
        ticks.append(clock.every(NodeStatusStore.refreshEvery) { [weak self] in self?.lookLeads() })
        ticks.append(clock.every(Self.sweepEvery) { [weak self] in self?.sweep() })
        // After a restart, the web is bound again only when a token is alive (LW-D3).
        web.follow()
        if case .refused(let why) = web.state { note("the web isn't up: \(why)") }
        tailnet?.follow()
    }

    /// The `boards` stream (the parity table's gap 4): each lead's board, read by `LiveBoards`, and `board`'s answer.
    private func startBoards(_ engine: LeadEngine) {
        let boards = LiveBoards(queue: queue, leads: engine.leads.changes, usageWaits: engine.usageWaits, summaries: engine.teamSummaries,
                                decisions: engine.boardDecisions, deliveries: engine.deliveryMarks, note: note)
        let stream = LiveStream(collection: "boards", order: .field("project"))
        // A board holds nothing a person decides on (its tasks' notes, the lead's records; a question is a card): one
        // past a part, which its own budget keeps it under, may have its longest texts cut.
        stream.oversized = .cut
        hub.add(collection: stream.collection, stream)
        boards.start(clock: clock)
        hub.follow(boards.changes, into: stream) { $0 }
        requests.boards = { [weak boards] in boards?.values ?? [:] }
        self.boards = boards
    }

    /// The `errandCards` stream (the errands design's slice 1): each errand card as its user's clients see it
    /// (`ErrandCard.userValue`), and the one `notice` entry (`ErrandNotices`). Served only to a page whose token reads
    /// (`LiveHub.subscribe`); a card withheld whole when too large, never cut.
    private func startErrands(_ errands: Errands) {
        let stream = LiveStream(collection: LiveHub.errandCollection, order: .fields(["admittedAt"]))
        stream.oversized = .withhold(stub: ErrandCard.tooLargeStub)
        hub.add(collection: stream.collection, stream)
        hub.follow(errands.cards.changes, into: stream) { [weak errands] card in errands?.isOn == true ? card.userValue : nil }
        hub.follow(errands.notices.changes, into: stream) { $0 }
        // The gate turned off (or back on): every card drawn again, none while off.
        errands.onGate = { [weak errands, weak stream] in
            guard let errands, let stream else { return }
            stream.apply(errands.cards.all.map { (id: $0.id, value: errands.isOn ? $0.userValue : nil) })
        }
    }

    /// The `shows` stream (the errands design's slice 1a): each show as the user's clients see it (`ShowItem.trayValue`),
    /// none while the gate is off. Served only to a page whose token reads (`LiveHub.subscribe`). A show is bounded far
    /// within a part (`ShowRequest`'s limits), so none is withheld. Applied at the very turn the tray changes
    /// (`Shows.onTray`, round seven's finding 2): a lowering's or a dismissal's removal is in the stream before either is
    /// acknowledged.
    private func startShows(_ shows: Shows) {
        let stream = LiveStream(collection: LiveHub.showCollection, order: .fields(["shownAt"]))
        hub.add(collection: stream.collection, stream)
        shows.onTray = { [weak shows, weak stream] batch in
            stream?.apply(batch.map { (id: $0.id, value: shows?.isOn == true ? $0.item?.trayValue : nil) })
        }
        stream.apply(shows.held.map { (id: $0.id, value: shows.isOn ? $0.trayValue : nil) })
    }

    /// Late codes dropped, pages whose token ran out closed, and the listener let go once nothing wants it.
    func sweep() {
        access.sweep()
        screen.flushTerminalRefusals()
        tailnetScreen.flushTerminalRefusals()
        // Acting from the page as the vault says, asked again off the queue (the cache this server writes through), and
        // each connection that acts or watches judged against it: a pairing that ran out or was evicted ends.
        acting.refreshLater()
        screen.sweepPairings(closeOn: queue)
        web.closeUnheld()
        web.follow()
        tailnet?.sweep()
        status.look()
    }

    /// Each lead's value now, sent when it changed; a lead gone is removed. On `queue`.
    private func lookLeads() {
        guard let engine else { return }
        var now: [String: NodeWire.Value] = [:]
        for lead in engine.leads.leads.values { now[lead.project] = requests.leadValue(lead) }
        for gone in leadIDs.subtracting(now.keys).sorted() { leads.send(gone, nil) }
        for id in now.keys.sorted() { leads.send(id, now[id]) }
        leadIDs = Set(now.keys)
    }

    /// `status`'s and the `node` stream's `web`: the listener's state (`off`, `listening`, `refused: <why>`), its port,
    /// the tokens alive and the connections open.
    public func webValue() -> NodeWire.Value {
        let state: String, port: NodeWire.Value
        switch web.state {
        case .off: (state, port) = ("off", .null)
        case .on(let bound): (state, port) = ("listening", .int(Int(bound)))
        case .refused(let why): (state, port) = ("refused: " + why, .null)
        }
        // The tokens alive are the ones the vault admits (a token file entry alone admits no page).
        let now = Date().timeIntervalSince1970
        let admitted = acting.state?.pages.filter {
            ($0.key.hasPrefix("loopback:") || $0.key.hasPrefix("localhost:")) && $0.value > now
        }.count ?? 0
        return .object(["state": .string(state), "port": port, "tokens": .int(min(admitted, access.tokens.live(now: Date()))),
                        "connections": .int(web.connectionCount), "acts": acting.value(pages: screen.actingCount, port: web.port)])
    }

    /// This, once made: what `status` and the `node` stream ask for `web`.
    private final class SaidWeb: @unchecked Sendable {
        weak var live: NodeLive?
    }

    /// The listener, once made: its port is the page's origin, which the files' policy names.
    private final class BoundPort: @unchecked Sendable {
        weak var web: NodeWebListener?
        var port: UInt16 { web?.port ?? 0 }
    }
}

/// The page's files as the listener serves them: the embedded ones (the user's node, rule 10), or a scratch server's
/// folder read at each request; their policy names the port the listener is bound to.
public struct LiveAssets: WebAssetSource {
    public let folder: URL?
    let port: @Sendable () -> UInt16
    /// The listener's name in the policy: the loopback's address, or the tailnet's MagicDNS name (`TailnetWeb`).
    var host = "127.0.0.1"

    public func asset(path: String) -> WebAsset? {
        if let folder { return FolderAssets(root: folder, port: port(), host: host).asset(path: path) }
        return EmbeddedAssets(port: port(), host: host).asset(path: path)
    }

    /// `hello.assets`: the build of the files served now.
    public var build: String {
        folder.flatMap { FolderAssets(root: $0, port: 0).build } ?? EmbeddedAssets.build
    }
}
