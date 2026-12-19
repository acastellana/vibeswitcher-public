import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// The errands' restart harness (the errands design's slice 1, round 4: "The harness and the properties", the design
/// read's A6, and round 5: a real stop, a real inbox, a real record, an oracle from the durable bytes). A scenario runs
/// once to list its boundaries (each irreversible step, `ErrandSteps`, each inbox post and each reply sent to a client,
/// by its name and which occurrence of it); then once per boundary, the server stopped there: from then on nothing of
/// that server reaches anything durable or anyone (its keep writes, its vault calls, the requests' action record, its
/// record appends and its inbox posts are all refused at their own call, on whatever queue they run; its replies never
/// reach their clients), as a dead process would. At a record append the stop also runs torn: a line cut short, and a
/// line whole but for its line break. A new server is made on the same root, the same vault (in memory) and the same
/// inbox folder, restored; the clients' retries are sent (the terminal's acts again with their action ids, the asker's
/// cancel with a fresh stamp; a filer doesn't retry); the vault made reachable and the run driven to quiet; a hold the
/// scenario caused by changing the keep from outside is ended the only way slice 1 has, a host restart; and a last
/// server restored to read what is durable.
///
/// The oracle is never the server's memory: every keep digest the vault takes is decoded, at that instant, from the
/// partial file's bytes by production's own reader (`ErrandKeep.taken`, `ErrandLedger(file:)`); a reply is checked
/// against the durable state the vault vouches for when it is sent (an acknowledgement against the latest, a read
/// against the latest or the one before it, while a landed write's turn is still to come), and the vouched bytes must be
/// in one of the keep's two files. Deliveries are what the asker's agent actually takes from the real inbox
/// (`SteerInbox.take`, seals checked), posted by production's own `LeadEngine.inboxPost`.
struct CrashBoundary: Hashable, Sendable, CustomStringConvertible {
    let step: String
    let n: Int
    var description: String { "\(step)#\(n)" }
}

/// How a stop at a record append leaves the line: not written, cut short, or whole but for its line break.
enum CrashTear: String, Sendable {
    case short
    case noNewline
}

/// One server's steps (and those of the servers a scenario restarts on purpose): counted, listed, stopped at `stopAt`;
/// an action armed for a step's next occurrence; the vault's next keep writes made to fail.
final class CrashPlan: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]
    private var listed: [CrashBoundary] = []
    private var armed: [String: [@Sendable () -> Void]] = [:]
    private var failNext = 0
    private var vaultFails = false
    private var isStopped = false
    private var tore = false
    let stopAt: CrashBoundary?
    let tear: CrashTear?

    init(stopAt: CrashBoundary? = nil, tear: CrashTear? = nil) {
        self.stopAt = stopAt
        self.tear = tear
    }

    var stopped: Bool { lock.withLock { isStopped } }
    var trace: [CrashBoundary] { lock.withLock { listed } }
    var steps: ErrandSteps {
        ErrandSteps({ [self] step in decide(step.rawValue) }, tear: { [self] step, bytes in torn(step.rawValue, bytes) })
    }

    /// Whether the step named `step` runs: false from the stop on. An armed action runs before it does.
    func decide(_ step: String) -> Bool {
        lock.lock()
        guard !isStopped else {
            lock.unlock()
            return false
        }
        let n = counts[step, default: 0] + 1
        counts[step] = n
        let here = CrashBoundary(step: step, n: n)
        listed.append(here)
        if here == stopAt {
            isStopped = true
            lock.unlock()
            return false
        }
        let actions = armed.removeValue(forKey: step) ?? []
        lock.unlock()
        for action in actions { action() }
        if step == ErrandSteps.Step.keepVault.rawValue {
            lock.withLock {
                vaultFails = failNext > 0
                failNext = max(0, failNext - 1)
            }
        }
        return true
    }

    /// What the stopped step wrote of its bytes: once, at the stop's own step, as the plan's tear says.
    func torn(_ step: String, _ bytes: Data) -> Data? {
        lock.withLock {
            guard isStopped, !tore, let tear, stopAt?.step == step else { return nil }
            tore = true
            switch tear {
            case .short: return bytes.prefix(max(1, bytes.count / 2))
            case .noNewline: return bytes.last == UInt8(ascii: "\n") ? bytes.dropLast() : bytes
            }
        }
    }

    /// `action` run at `step`'s next occurrence, before the step.
    func arm(_ step: ErrandSteps.Step, _ action: @escaping @Sendable () -> Void) { lock.withLock { armed[step.rawValue, default: []].append(action) } }
    /// The vault refuses the next `count` keep writes.
    func failNextKeep(_ count: Int = 1) { lock.withLock { failNext = count } }
    /// Whether the vault refuses the keep write under way (once).
    func takeVaultFailure() -> Bool {
        lock.withLock {
            defer { vaultFails = false }
            return vaultFails
        }
    }
}

/// A server of the harness: its errands and requests on the run's root. `alive` falls when it is replaced (its process
/// ended): nothing of it reaches the vault, the record or the inbox after that, as nothing of a dead process does.
final class CrashServer: @unchecked Sendable {
    let plan: CrashPlan
    let errands: Errands
    let requests: Requests
    let alive: Locked<Bool>

    init(plan: CrashPlan, errands: Errands, requests: Requests, alive: Locked<Bool>) {
        self.plan = plan
        self.errands = errands
        self.requests = requests
        self.alive = alive
    }
}

/// Every keep the vault took, decoded from its bytes when it took them (production's reader), in order: the oracle.
final class CrashDurable: @unchecked Sendable {
    private let lock = NSLock()
    private var ledgers: [String: ErrandLedger] = [:]
    private var order: [String] = []
    private var problems: [String] = []

    /// The vault took `digest`: the partial file holds its bytes now (written just before the call, renamed after it).
    func took(_ digest: String, root: URL) {
        let bytes = PluginDesk.bounded(ErrandKeep.partialURL(root: root), limit: ErrandKeep.bytesAtMost)
        var ledger: ErrandLedger?
        if let bytes, BuildInfo.sha256(of: bytes) == digest, case .success(let file?) = ErrandKeep.taken(file: nil, partial: bytes, vouched: digest) {
            ledger = ErrandLedger(file: file)
        }
        lock.withLock {
            guard let ledger else { return problems.append("the vault took a digest whose bytes don't read back from the partial file") }
            if ledgers[digest] == nil { order.append(digest) }
            ledgers[digest] = ledger
        }
    }

    /// The host restarted: its vault vouches for nothing.
    func reset() {
        lock.withLock {
            ledgers = [:]
            order = []
        }
    }

    /// The state of `digest` (nil digest: nothing vouched, the empty state) and the one taken before it.
    func states(_ digest: String?) -> (latest: ErrandLedger?, previous: ErrandLedger?) {
        lock.withLock {
            guard let digest else { return (ErrandLedger(), nil) }
            guard let index = order.lastIndex(of: digest) else { return (nil, nil) }
            return (ledgers[digest], index > 0 ? ledgers[order[index - 1]] : ErrandLedger())
        }
    }

    var trouble: [String] { lock.withLock { problems } }
}

/// What every client was told (nil while no reply reached it: its server stopped first), each in the epoch it was sent
/// (a host restart starts a new one: what came before it is gone by design), and what was seen wrong at an instant.
final class CrashLog: @unchecked Sendable {
    struct Filing {
        var request: String
        var session: HostSession
        var reply: NodeWire.Reply?
        var epoch: Int
    }

    struct Act {
        var kind: String
        var card: String
        var args: [String: NodeWire.Value]
        var action: String
        /// The page it came from (nil: the terminal).
        var via: String?
        var reply: NodeWire.Reply?
        var retry: NodeWire.Reply??
        var epoch: Int
        /// Its reply was dropped on the way on purpose (the scenario retries it itself).
        var dropped = false
        /// A mute's end as each of its sends would take it (the engine's clock then, a day on).
        var untils: [Date] = []
    }

    struct Cancel {
        var card: String
        var session: HostSession
        var reply: NodeWire.Reply?
        var retry: NodeWire.Reply??
        var epoch: Int
    }

    /// A mute or a settle taken straight on the engine's queue (`Errands.mute`, `ErrandAnswers.settle`): its card, the
    /// state it says it ended in (nil for a mute), and whether it was told it landed.
    struct Direct {
        var card: String
        var state: ErrandCard.State?
        var ok: Bool?
        var epoch: Int
        var until: Date?
    }

    /// A request sent under another act's id that must change nothing and disclose nothing: what it got.
    struct Foreign {
        var what: String
        var reply: NodeWire.Reply?
    }

    let lock = NSLock()
    var filings: [Filing] = []
    var acts: [Act] = []
    var cancels: [Cancel] = []
    var directs: [Direct] = []
    var foreign: [Foreign] = []
    /// How many replies each request got (more than one: a waiter told twice).
    var replies: [String: Int] = [:]
    /// What was seen wrong at an instant (a reply, a read, a delivery against what was durable then; a restart).
    var trace: [String] = []
    /// What the harness couldn't do.
    var trouble: [String] = []
    /// Retries past their card's day: each card and its reply.
    var late: [(card: String, reply: NodeWire.Reply?)] = []
    /// Replies to an act id sent again with other arguments (each must be refused).
    var mismatched: [NodeWire.Reply?] = []
    var epoch = 0
    /// Server restarts in this run (a stop's, a scenario's, a host's): each may post an owed delivery once more.
    var restarts = 0
    /// The scenario changed the keep from outside (a hold is then expected, and a host restart ends it).
    var tampered = false
    /// Messages planted in the asker's inbox by the scenario (a stale or forged copy): their texts.
    var planted: Set<String> = []

    func with<T>(_ change: (CrashLog) -> T) -> T { lock.withLock { change(self) } }
}

/// One run of a scenario: its root, vault, clock, inbox, servers and what its clients were told.
final class CrashRun: @unchecked Sendable {
    let world: ErrandWorld
    let root: URL
    /// The askers' steer inboxes: a real folder, as the engine posts to and the agent's hook takes from.
    let inbox: URL
    let memory = MemoryVaultV2()
    let durable = CrashDurable()
    let clock: Locked<Date>
    /// The clock at the run's start (a count may fall once a day has passed on it).
    let started: Date
    /// What each asker's agent took from its inbox (seals checked): the tty and the message as handed over.
    let consumed = Locked<[(tty: String, message: SteerMessage)]>([])
    /// The asker's agent takes its inbox as soon as each message is posted (a copy after a stop then reaches it again).
    let takesInbox = Locked(false)
    /// The vault can't be reached (every call throws).
    let vaultDown = Locked(false)
    /// The vault takes the next keep digests and loses its reply.
    let losesReply = Locked(0)
    /// The next keep calls are lost before they reach the vault (it never took them).
    let dropsCall = Locked(0)
    /// The next distrust calls fail; while set, a distrust call waits on it before it reaches the vault.
    let distrustFails = Locked(0)
    let distrustGate = Locked<DispatchSemaphore?>(nil)
    /// Distrust calls that reached the vault, by the host's lifetime they reached.
    let distrustsTaken = Locked<[Int]>([])
    /// The next seals of an inbox post fail.
    let sealFails = Locked(0)
    /// The host's lifetime (a host restart starts a new one).
    let hostEpoch = Locked(0)
    let log = CrashLog()
    /// The plans of the servers after a stop, in order (a run stopped twice has one with a stop).
    var later: [CrashPlan]
    private(set) var server: CrashServer!
    private var olderKeep: (Data?, Data?)?
    var queue: DispatchQueue { world.queue }

    init(world: ErrandWorld, root: URL, first: CrashPlan, later: [CrashPlan] = []) async throws {
        self.world = world
        self.root = root
        inbox = root.appendingPathComponent("inbox", isDirectory: true)
        self.later = later
        clock = Locked(world.clock.value)
        started = world.clock.value
        _ = try memory.client.setErrands(level: "text")
        server = makeServer(plan: first)
        await restore()
    }

    struct Down: Error {}

    /// The asker's agent as the engine finds it: the session's process on its tty.
    static func agent(_ session: HostSession) -> LeadAgent { LeadAgent(pid: session.childPID, tty: session.tty, session: session.id.uuidString) }

    func makeServer(plan: CrashPlan) -> CrashServer {
        let (world, memory, clock, durable, root, inbox, consumed, takesInbox, log) = (world, memory, clock, durable, root, inbox, consumed, takesInbox, log)
        let (vaultDown, losesReply, dropsCall, distrustFails, distrustGate, distrustsTaken, sealFails, hostEpoch) =
            (vaultDown, losesReply, dropsCall, distrustFails, distrustGate, distrustsTaken, sealFails, hostEpoch)
        let link = world.link
        let errands = Errands(queue: world.queue, root: root, nodeName: "testnode", note: { _ in })
        let epoch = hostEpoch.value
        let alive = Locked(true)
        // Whether this server's process still runs and its host is the one it started with.
        let running: @Sendable () -> Bool = { !plan.stopped && alive.value && hostEpoch.value == epoch }
        // A replaced server's steps do nothing and count for nothing (its process ended), whatever plan it shares.
        errands.steps = ErrandSteps({ step in alive.value && hostEpoch.value == epoch && plan.decide(step.rawValue) },
                                    tear: { step, bytes in plan.torn(step.rawValue, bytes) })
        errands.now = { clock.value }
        errands.reviewed = true
        errands.sessions = { link.sessions }
        world.queue.sync {
            errands.verify = world.errands.verify
            errands.currentFacts = world.errands.currentFacts
        }
        errands.vaultV2 = LeadVaultV2Client { request in
            guard running() else { throw Down() }
            if vaultDown.value { throw Down() }
            switch request {
            case .keepErrands(let digest):
                if plan.takeVaultFailure() { return .refused("a test's vault failure") }
                if dropsCall.value > 0 {
                    dropsCall.mutate { $0 -= 1 }
                    throw Down()
                }
                let reply = memory.answer(request)
                if case .ok = reply, let digest { durable.took(digest, root: root) }
                if losesReply.value > 0 {
                    losesReply.mutate { $0 -= 1 }
                    throw Down()
                }
                return reply
            case .distrustErrands:
                if distrustFails.value > 0 {
                    distrustFails.mutate { $0 -= 1 }
                    throw Down()
                }
                // A call held on its way: it reaches the vault only if this server and its host still run then (a dead
                // process sends nothing; a call to a host that restarted finds no host at its end).
                if let gate = distrustGate.value {
                    gate.wait()
                    gate.signal()
                    guard running() else { throw Down() }
                }
                distrustsTaken.mutate { $0.append(hostEpoch.value) }
                return memory.answer(request)
            default:
                return memory.answer(request)
            }
        }
        // As the engine's `tell` posts (`LeadEngine.inboxPost`, production's own) to a real inbox: the live session with
        // the stamped start; checked at the instant it is posted against what is durable (a delivery only of a durable
        // outcome).
        let base = SteerSeal.for(inbox)
        let sealer = SteerSeal(seal: { message in
            if sealFails.value > 0 {
                sealFails.mutate { $0 -= 1 }
                throw Down()
            }
            return try base.seal(message)
        }, verify: base.verify)
        errands.delivery = ErrandDelivery(sessions: { link.sessions }, post: { text, sender, id, session, startedAt, then in
            guard alive.value, hostEpoch.value == epoch, plan.decide("post") else { return }
            if case .errand(let card) = sender {
                let (latest, _) = durable.states((try? memory.client.errands())?.kept)
                let state = latest?.cards[card]?.card.state ?? latest?.done[card]?.state
                if state == nil || state == .open { log.with { $0.trace.append("4: \(card) was delivered while not durably settled") } }
                if !text.contains(card) || !text.contains("(act ") { log.with { $0.trace.append("4: \(card)'s delivery doesn't name its card and act") } }
            }
            guard let hosted = link.sessions.first(where: { $0.id == session && $0.isLive && abs($0.startedAt.timeIntervalSince1970 - startedAt) < 0.001 }) else {
                return then(.ended)
            }
            let agent = Self.agent(hosted)
            let went = LeadEngine.inboxPost(text, from: sender, to: agent, id: id, state: nil, root: inbox, sealer: sealer)
            if went, takesInbox.value { Self.take(agent, inbox: inbox, into: consumed) }
            then(went ? .delivered : .notYet)
        })
        let requests = Requests(link: link, sessions: nil, rule: CardWorld.rule, root: root, hostSocket: world.host.socket, commit: "test", hostPID: 1)
        requests.shutdown = { .error("not in this test") }
        requests.engine = world.engine
        // The requests' action record: the same vault, refused as every call of a dead server is.
        requests.actionRecord = LeadVaultV2Client { request in
            guard running() else { throw Down() }
            if vaultDown.value { throw Down() }
            return memory.answer(request)
        }
        requests.errands = errands
        return CrashServer(plan: plan, errands: errands, requests: requests, alive: alive)
    }

    /// The agent `agent` takes what waits for it in the inbox (its hook's step), seals checked.
    static func take(_ agent: LeadAgent, inbox: URL, into consumed: Locked<[(tty: String, message: SteerMessage)]>) {
        let taken = SteerInbox.take(tty: agent.tty, agentPid: agent.pid, root: inbox)
        consumed.mutate { $0 += taken.map { (agent.tty, $0) } }
    }

    /// The server's keep taken back (or not), as at its first welcome.
    func restore() async {
        let done = Locked(false)
        let server = server!
        queue.async { server.errands.restore { done.value = true } }
        _ = await eventually(timeout: 60) { done.value }
    }

    var stopped: Bool { server.plan.stopped }

    /// A new server in the old one's place (`plan`), restored; the old one's process ended. Checked against the old: a
    /// hold never cleared but by a host restart, and the generation never back (unless the keep was tampered with: then a
    /// hold).
    private func replaceServer(plan: CrashPlan, hostRestarted: Bool = false) async {
        let old = server!
        old.alive.value = false
        let (oldGeneration, oldHeld) = queue.sync { (old.errands.committed.generation, !old.errands.trusted) }
        log.with { $0.restarts += 1 }
        server = makeServer(plan: plan)
        await restore()
        let server = server!
        let (newGeneration, newHeld, pendingRestore) = queue.sync { (server.errands.committed.generation, !server.errands.trusted, server.errands.restorePending) }
        if oldHeld, !newHeld, !hostRestarted { log.with { $0.trace.append("a hold was cleared by a restart") } }
        if !newHeld, !pendingRestore, !hostRestarted, newGeneration < oldGeneration {
            log.with { $0.trace.append("the generation went back from \(oldGeneration) to \(newGeneration)") }
        }
    }

    // MARK: The oracle

    /// What is durable now, on the engine's queue (no new write can start meanwhile, and the one under way is waited
    /// for): the latest state the vault vouches for and the one before it; a problem when the vouched bytes are in neither
    /// of the keep's files (a fresh restore would hold) or were never seen taken.
    private func durableNow(_ errands: Errands) -> (latest: ErrandLedger?, previous: ErrandLedger?, problem: String?) {
        errands.keep.writes.sync {}
        guard let kept = try? memory.client.errands() else { return (nil, nil, "the vault couldn't be read") }
        if kept.distrusted != nil { return (nil, nil, nil) }
        if let digest = kept.kept {
            let files = [ErrandKeep.url(root: root), ErrandKeep.partialURL(root: root)].compactMap { PluginDesk.bounded($0, limit: ErrandKeep.bytesAtMost) }
            if !files.contains(where: { BuildInfo.sha256(of: $0) == digest }) {
                return (nil, nil, "the keep the vault vouches for is in neither file")
            }
        }
        let (latest, previous) = durable.states(kept.kept)
        return (latest, previous, latest == nil ? "the vouched keep was never seen taken" : nil)
    }

    private static func state(_ ledger: ErrandLedger?, _ id: String) -> ErrandCard.State? {
        ledger?.cards[id]?.card.state ?? ledger?.done[id]?.state
    }

    /// What a reply shows, checked against what is durable at the instant it is sent: an acknowledgement against the
    /// latest vouched state, a read against the latest or the one before it.
    private func check(_ request: NodeWire.Request, _ reply: NodeWire.Reply, errands: Errands) {
        guard reply.ok else { return }
        let (latest, previous, problem) = durableNow(errands)
        func flag(_ what: String) { log.with { $0.trace.append(what) } }
        if let problem { return flag("oracle: at \(request.kind)'s reply \(problem)") }
        let said = reply.result?["state"]?.string
        let stamped = request.args?["stamp"]?["errand"]?.string
        func either(_ id: String) -> [ErrandCard.State?] { [Self.state(latest, id), Self.state(previous, id)] }
        switch request.kind {
        case "errand.file":
            if let id = reply.result?["id"]?.string, Self.state(latest, id) == nil { flag("1: \(id) was told pending while not durable") }
        case "errand.answer", "errand.decline":
            guard let card = request.args?["card"]?.string else { break }
            let now = Self.state(latest, card)
            // A card whose `done` entry was pruned (a day on) still shows closed in memory for its days.
            if now?.rawValue != said, !(now == nil && errands.cards.card(card).map { !$0.isOpen && $0.state.rawValue == said } == true) {
                flag("1: \(request.kind) on \(card) was told \(said ?? "?") while durable \(now?.rawValue ?? "nothing")")
            }
            if request.kind == "errand.answer", let entry = latest?.cards[card]?.card, entry.answer != Self.answer(request.args) {
                flag("1: the answer on \(card) was told answered while the durable answer is \(String(describing: entry.answer))")
            }
        case "errand.mute":
            if let card = request.args?["card"]?.string,
               let session = errands.cards.card(card)?.asker.session ?? latest?.cards[card]?.card.asker.session,
               (latest?.mutes[session]).map({ $0 > clock.value }) != true {
                flag("1: the mute on \(card) was told it is set while no mute is durable")
            }
        case "errand.cancel":
            if let card = stamped, said != ErrandCard.State.cancelled.rawValue || Self.state(latest, card) != .cancelled {
                flag("1: the cancel of \(card) was told \(said ?? "?") while durable \(Self.state(latest, card)?.rawValue ?? "nothing")")
            }
        case "errand.status":
            if let card = stamped, !either(card).contains(where: { state in
                state != nil && (said == "pending" ? state == .open : said == state?.rawValue)
            }) {
                flag("A6: the status of \(card) said \(said ?? "?") while durable \(either(card).map { $0?.rawValue ?? "nothing" })")
            }
        case "errand.cards":
            for shown in reply.result?["cards"]?.array ?? [] {
                guard let id = shown["id"]?.string, let raw = shown["state"]?.string, let says = ErrandCard.State(rawValue: raw) else { continue }
                let durableStates = either(id)
                if says == .open, !durableStates.contains(.open) { flag("A6: a page saw \(id) open while durable \(durableStates.map { $0?.rawValue ?? "nothing" })") }
                if says != .open, durableStates.contains(where: { $0 != nil }), !durableStates.contains(says) {
                    flag("A6: a page saw \(id) \(raw) while durable \(durableStates.map { $0?.rawValue ?? "nothing" })")
                }
            }
        default: break
        }
    }

    /// The answer an `errand.answer`'s arguments name (by choice or text).
    static func answer(_ args: [String: NodeWire.Value]?) -> ErrandCard.Answer? {
        if let choice = args?["choice"]?.int { return .choice(choice) }
        if let text = args?["text"]?.string { return .text(text) }
        return nil
    }

    private func checkOnQueue(_ request: NodeWire.Request, _ reply: NodeWire.Reply, errands: Errands) {
        if DispatchQueue.getSpecific(key: Requests.onQueue) == true {
            check(request, reply, errands: errands)
        } else {
            queue.sync { check(request, reply, errands: errands) }
        }
    }

    // MARK: What clients send

    /// `kind` sent to the server now; its reply, or nil when the server stopped before one reached the client (`drop`: the
    /// client loses it whatever happens). `via`: sent as from that page (`Requests.voiced`, past the page's own checks).
    func send(_ kind: String, _ args: [String: NodeWire.Value], action: String? = UUID().uuidString.lowercased(),
              from facts: PeerFacts, via: String? = nil, drop: Bool = false) async -> NodeWire.Reply? {
        let server = server!
        guard !server.plan.stopped else { return nil }
        let reply = Locked<NodeWire.Reply?>(nil)
        let request = NodeWire.Request(id: UUID().uuidString, kind: kind, args: args, action: action)
        let log = log
        let told: (NodeWire.Reply) -> Void = { [weak self] answer in
            guard server.alive.value, server.plan.decide("reply") else { return }
            self?.checkOnQueue(request, answer, errands: server.errands)
            log.with { $0.replies[request.id, default: 0] += 1 }
            reply.value = answer
        }
        queue.async {
            if let via {
                server.requests.voiced(request, from: facts, via: via, reply: told)
            } else {
                server.requests.handle(request, from: facts, reply: told)
            }
        }
        let came = await eventually(timeout: 60) { reply.value != nil || server.plan.stopped }
        // No reply because the server stopped is what a stop does; any other missing reply is the harness's trouble.
        if !came, !server.plan.stopped { log.with { $0.trouble.append("\(kind) got no reply in 60 s with its server running") } }
        return drop ? nil : reply.value
    }

    /// The same, from a boundary's action (on another queue than the engine's): waits on a semaphore.
    func sendNow(_ kind: String, _ args: [String: NodeWire.Value], from facts: PeerFacts) -> NodeWire.Reply? {
        let server = server!
        let reply = Locked<NodeWire.Reply?>(nil)
        let done = DispatchSemaphore(value: 0)
        let request = NodeWire.Request(id: UUID().uuidString, kind: kind, args: args, action: UUID().uuidString.lowercased())
        let log = log
        queue.async {
            server.requests.handle(request, from: facts) { [weak self] answer in
                guard server.alive.value, server.plan.decide("reply") else { return }
                self?.checkOnQueue(request, answer, errands: server.errands)
                log.with { $0.replies[request.id, default: 0] += 1 }
                reply.value = answer
                done.signal()
            }
        }
        if patiently(done, 60) == .timedOut, !server.plan.stopped {
            log.with { $0.trouble.append("\(kind) from a boundary's action got no reply") }
        }
        return reply.value
    }

    /// `session` files an errand; the card's id when admitted.
    @discardableResult
    func file(_ session: HostSession, kind: ErrandAsk.Kind = .askUser, answer: ErrandAsk.Form = .choice, decideIn: TimeInterval? = nil,
              blocks: [ErrandAsk.Block] = []) async throws -> String? {
        guard !stopped else { return nil }
        let ask = world.ask(session, kind: kind, options: answer == .text ? [] : ["Yes", "Not yet"], answer: answer, decideIn: decideIn, blocks: blocks)
        let vault = world.vault(for: session)
        let stamp = try vault.sealErrand(session: session.id.uuidString.lowercased(), digest: WalletStamp.digest(ask.encoded()))
        let folder = server.errands.folder
        try VibePaths.ensurePrivate(folder)
        try VibePaths.writePrivate(JSONEncoder().encode(stamp), to: folder.appendingPathComponent("\(ask.id).seal"))
        try VibePaths.writePrivate(ask.encoded(), to: folder.appendingPathComponent("\(ask.id).json"))
        let epoch = log.with { $0.epoch }
        let reply = await send("errand.file", ["id": .string(ask.id)], from: ErrandWorld.process)
        log.with { $0.filings.append(.init(request: ask.id, session: session, reply: reply, epoch: epoch)) }
        return reply?.result?["id"]?.string
    }

    /// The arguments the terminal sends for `kind` on `card` (`version`: whether it names the card's version).
    func actArgs(_ kind: String, card: String, choice: Int? = nil, text: String? = nil, version: Bool = true) -> [String: NodeWire.Value] {
        var args: [String: NodeWire.Value] = ["card": .string(card), "code": .string(NodeIds.code(card: card))]
        if kind != "errand.mute", version { args["version"] = .int(1) }
        if let choice { args["choice"] = .int(choice) }
        if let text { args["text"] = .string(text) }
        return args
    }

    /// The user's `kind` (`errand.answer`, `errand.decline`, `errand.mute`) on `card` from the terminal, or from page
    /// `via` (`drop`: its reply lost on the way; `action`: its act id, a fresh one by default).
    @discardableResult
    func act(_ kind: String, card: String?, choice: Int? = nil, text: String? = nil, drop: Bool = false, action: String = UUID().uuidString.lowercased(),
             via: String? = nil, version: Bool = true) async -> NodeWire.Reply? {
        guard let card, !stopped else { return nil }
        let args = actArgs(kind, card: card, choice: choice, text: text, version: version)
        let epoch = log.with { $0.epoch }
        let until = clock.value.addingTimeInterval(Errands.muteFor)
        let reply = await send(kind, args, action: action, from: CardWorld.user, via: via, drop: drop)
        log.with { $0.acts.append(.init(kind: kind, card: card, args: args, action: action, via: via, reply: reply, retry: nil, epoch: epoch, dropped: drop,
                                        untils: kind == "errand.mute" ? [until] : [])) }
        return reply
    }

    /// A request under another act's id that must be refused, change nothing and disclose nothing (another caller, another
    /// kind): logged for the properties.
    func foreign(_ what: String, _ kind: String, args: [String: NodeWire.Value], action: String, via: String?) async {
        guard !stopped else { return }
        let reply = await send(kind, args, action: action, from: CardWorld.user, via: via)
        guard !stopped || reply != nil else { return }
        log.with { $0.foreign.append(.init(what: what, reply: reply)) }
    }

    /// A scenario's own expectation of what it was told (only while the server runs: a stop changes what can be told).
    func require(_ condition: Bool, _ what: String) {
        if !condition, !stopped { log.with { $0.trace.append("scenario: \(what)") } }
    }

    /// The last act sent again with its action id and arguments, past its card's day: told its first answer or an error,
    /// never another outcome.
    func retryLastActLate() async {
        guard !stopped, let act = log.with({ $0.acts.last }) else { return }
        let reply = await send(act.kind, act.args, action: act.action, from: CardWorld.user, via: act.via)
        log.with { $0.late.append((act.card, reply)) }
    }

    /// The last act sent again with its action id and arguments, as the terminal does after an unknown outcome.
    @discardableResult
    func retryLastAct() async -> NodeWire.Reply? {
        guard !stopped, let (index, act) = log.with({ $0.acts.enumerated().last.map { ($0.offset, $0.element) } }) else { return nil }
        let until = clock.value.addingTimeInterval(Errands.muteFor)
        let reply = await send(act.kind, act.args, action: act.action, from: CardWorld.user, via: act.via)
        log.with {
            $0.acts[index].retry = .some(reply)
            if act.kind == "errand.mute" { $0.acts[index].untils.append(until) }
        }
        return reply
    }

    /// The last act's action id sent again with other arguments (another choice): refused, changing nothing.
    func mismatchLastAct() async {
        guard !stopped, let act = log.with({ $0.acts.last }) else { return }
        var args = act.args
        args["choice"] = .int((args["choice"]?.int ?? 0) == 0 ? 1 : 0)
        let reply = await send(act.kind, args, action: act.action, from: CardWorld.user, via: act.via)
        guard !stopped || reply != nil else { return }
        log.with { $0.mismatched.append(reply) }
    }

    /// The asker's cancel of `card`, with a fresh stamp.
    @discardableResult
    func cancel(_ card: String?, by session: HostSession) async throws -> NodeWire.Reply? {
        guard let card, !stopped else { return nil }
        let epoch = log.with { $0.epoch }
        let reply = await send("errand.cancel", ["stamp": try world.stampValue(world.stamp(.cancel, errand: card, by: session))], from: ErrandWorld.process)
        log.with { $0.cancels.append(.init(card: card, session: session, reply: reply, retry: nil, epoch: epoch)) }
        return reply
    }

    /// The same from a boundary's action.
    func cancelNow(_ card: String, by session: HostSession) {
        do {
            let epoch = log.with { $0.epoch }
            let reply = sendNow("errand.cancel", ["stamp": try world.stampValue(world.stamp(.cancel, errand: card, by: session))], from: ErrandWorld.process)
            log.with { $0.cancels.append(.init(card: card, session: session, reply: reply, retry: nil, epoch: epoch)) }
        } catch {
            log.with { $0.trouble.append("no cancel stamp: \(error)") }
        }
    }

    /// The asker's status of `card` (checked against what is durable as it is told).
    func status(_ card: String?, by session: HostSession) async throws {
        guard let card, !stopped else { return }
        _ = await send("errand.status", ["stamp": try world.stampValue(world.stamp(.status, errand: card, by: session))], from: ErrandWorld.process)
    }

    /// A page's read of every card (checked against what is durable as it is told).
    func look() async {
        guard !stopped else { return }
        _ = await send("errand.cards", ["all": .bool(true)], from: CardWorld.user)
    }

    /// A mute of `card`'s asker taken on the engine's queue from a boundary's action, its result told to the log.
    func muteNow(_ card: String) {
        let server = server!
        let until = clock.value.addingTimeInterval(Errands.muteFor)
        let index = log.with { log -> Int in
            log.directs.append(.init(card: card, state: nil, ok: nil, epoch: log.epoch, until: until))
            return log.directs.count - 1
        }
        let log = log
        queue.sync {
            server.errands.mute(card: card, act: UUID().uuidString.lowercased()) { result in
                guard server.alive.value, server.plan.decide("reply") else { return }
                log.with {
                    $0.directs[index].ok = (try? result.get()) != nil
                    $0.replies["direct-\(index)", default: 0] += 1
                }
            }
        }
    }

    /// Endings taken in one turn of the engine's queue (so their changes go in one write); each result told to the log.
    func settleTogether(_ endings: [(card: String?, outcome: ErrandAnswers.Outcome, state: ErrandCard.State)]) async {
        guard !stopped else { return }
        let server = server!
        let log = log
        let indices = log.with { log -> [Int] in
            endings.map { ending in
                log.directs.append(.init(card: ending.card ?? "", state: ending.state, ok: nil, epoch: log.epoch))
                return log.directs.count - 1
            }
        }
        let told = Locked(0)
        queue.sync {
            for (ending, index) in zip(endings, indices) {
                guard let card = ending.card else { continue }
                server.errands.answers.settle(id: card, version: 1, outcome: ending.outcome, by: "the terminal", act: UUID().uuidString.lowercased()) { result in
                    guard server.alive.value, server.plan.decide("reply") else { return }
                    log.with {
                        $0.directs[index].ok = (try? result.get()) != nil
                        $0.replies["direct-\(index)", default: 0] += 1
                    }
                    told.mutate { $0 += 1 }
                }
            }
        }
        _ = await eventually(timeout: 60) { told.value == endings.count || server.plan.stopped }
    }

    /// The user's `set errands LEVEL` from the terminal.
    @discardableResult
    func setErrands(_ level: String) async -> NodeWire.Reply? {
        await send("set", ["key": .string("errands"), "value": .string(level)], from: CardWorld.user)
    }

    /// The same from a boundary's action, not waited for (its vault call goes on the keep's queue, behind the write the
    /// boundary is in): its reply is checked and counted when it comes.
    func setErrandsSoon(_ level: String) {
        let server = server!
        let request = NodeWire.Request(id: UUID().uuidString, kind: "set", args: ["key": .string("errands"), "value": .string(level)],
                                       action: UUID().uuidString.lowercased())
        let log = log
        queue.async {
            server.requests.handle(request, from: CardWorld.user) { [weak self] answer in
                guard server.alive.value, server.plan.decide("reply") else { return }
                self?.checkOnQueue(request, answer, errands: server.errands)
                log.with { $0.replies[request.id, default: 0] += 1 }
            }
        }
    }

    /// The engine's clock moved on `seconds` and the errands swept.
    func sweep(_ seconds: TimeInterval = 0) {
        guard !stopped else { return }
        clock.mutate { $0 = $0.addingTimeInterval(seconds) }
        let server = server!
        queue.sync { server.errands.sweep() }
    }

    // MARK: What a scenario does to the node

    /// The keep's two files as they are now, to put back later.
    func snapshotKeep() {
        guard !stopped else { return }
        drain()
        olderKeep = (try? Data(contentsOf: ErrandKeep.url(root: root)), try? Data(contentsOf: ErrandKeep.partialURL(root: root)))
    }

    /// The older keep put back over the newer while the vault's digest stands (a process of the user's).
    func putBackOlderKeep() {
        guard !stopped, let (file, partial) = olderKeep else { return }
        drain()
        log.with { $0.tampered = true }
        for (url, data) in [(ErrandKeep.url(root: root), file), (ErrandKeep.partialURL(root: root), partial)] {
            unlink(url.path)
            if let data { try? data.write(to: url) }
        }
    }

    /// A message planted in `session`'s inbox under `id` (another agent's pid, or with no valid seal): a stale or forged
    /// copy.
    func plant(_ session: HostSession, id: String, text: String, from sender: SteerMessage.Sender, pid: Int32, sealed: Bool) {
        let message = SteerMessage(id: id, text: text, from: sender, agentPid: pid)
        let base = SteerSeal.for(inbox)
        let sealer = sealed ? base : SteerSeal(seal: { _ in "not a seal" }, verify: base.verify)
        do {
            try SteerInbox.post(message, tty: session.tty, root: inbox, sealer: sealer)
            log.with { _ = $0.planted.insert(text) }
        } catch {
            log.with { $0.trouble.append("couldn't plant a message: \(error)") }
        }
    }

    /// The message id every copy of card `card`'s ending by act `act` goes under (`ErrandDelivery.messageID`).
    static func messageID(card: String, act: String) -> String {
        "errand-\(card.split(separator: ":").last.map(String.init) ?? card)-\(act)"
    }

    /// The node's host restarted (the only end of a hold in slice 1): the server goes with it (and every call it has in
    /// flight finds no host), the vault starts over, the user turns errands on again; a new epoch (what came before it is
    /// gone by design).
    func hostRestart() async {
        guard !stopped else { return }
        // The host goes first: every call its server had on the way finds no host (a held one is let go to find so).
        hostEpoch.mutate { $0 += 1 }
        distrustGate.value?.signal()
        drain()
        memory.restart()
        durable.reset()
        _ = try? memory.client.setErrands(level: "text")
        log.with { $0.epoch += 1 }
        await replaceServer(plan: server.plan, hostRestarted: true)
    }

    /// The server restarted on purpose (its steps go on counting under the same plan, so a stop can fall after it).
    /// `drain`: its queues run out first (false: its process ends with a call still on its way).
    func restartNow(drain draining: Bool = true) async {
        guard !stopped else { return }
        if draining { drain() }
        await replaceServer(plan: server.plan)
    }

    /// The keep's rename fails at its next write (a folder where the keep's file goes), until `renameWorks`.
    func failNextRename() {
        let url = ErrandKeep.url(root: root)
        server.plan.arm(.keepRename) {
            unlink(url.path)
            try? FileManager.default.createDirectory(at: url.appendingPathComponent("blocked", isDirectory: true), withIntermediateDirectories: true)
        }
    }

    func renameWorks() {
        var folder: ObjCBool = false
        let url = ErrandKeep.url(root: root)
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &folder), folder.boolValue { try? FileManager.default.removeItem(at: url) }
    }

    // MARK: To the end

    /// Everything the server started run out (its queues drained), or as far as a stopped server runs.
    func drain() {
        let server = server!
        for _ in 0..<3 {
            queue.sync {}
            server.errands.flushKeep()
        }
    }

    /// After the scenario: restarted while the server is stopped (each a new server on the same root and vault, the
    /// clients' retries sent), the vault made reachable, driven to quiet, a hold the scenario caused ended by a host
    /// restart (a hold with nothing tampered is a violation); every live asker's agent takes its inbox. Then the state a
    /// last server takes back.
    func finish() async throws -> CrashFinal {
        // A call held on its way is let go (a server that ended or a host that restarted refuses it there).
        distrustGate.value?.signal()
        while stopped {
            drain()
            await replaceServer(plan: later.isEmpty ? CrashPlan() : later.removeFirst())
            try await retry()
        }
        vaultDown.value = false
        losesReply.value = 0
        dropsCall.value = 0
        distrustFails.value = 0
        sealFails.value = 0
        distrustGate.value?.signal()
        try await quiet()
        if !server.errands.trusted {
            if log.with({ $0.tampered }) {
                await hostRestart()
                try await quiet()
            } else {
                log.with { $0.trace.append("held with nothing changed outside the node") }
            }
        }
        drain()
        let live = queue.sync { (mutes: server.errands.mutes, cards: server.errands.cards.all, frozen: server.errands.frozen) }
        if live.frozen { log.with { $0.trace.append("still frozen with the vault reachable") } }
        let sessions = queue.sync { world.link.sessions.filter(\.isLive) }
        for session in sessions { Self.take(Self.agent(session), inbox: inbox, into: consumed) }
        server.alive.value = false
        log.with { $0.restarts += 1 }
        server = makeServer(plan: CrashPlan())
        await restore()
        drain()
        let server = server!
        let aged = clock.value.timeIntervalSince(started) >= ErrandLedger.doneKept
        return queue.sync {
            CrashFinal(ledger: server.errands.committed, cards: server.errands.cards.all, liveCards: live.cards, mutes: server.errands.mutes,
                       liveMutes: live.mutes, trusted: server.errands.trusted, admitted: server.errands.admission.admitted.count,
                       record: server.errands.record.lines().compactMap(CrashFinal.Line.init),
                       liveSessions: Set(sessions.map { $0.id.uuidString.lowercased() }), aged: aged, consumed: consumed.value)
        }
    }

    /// Driven to quiet, restarting again if the server stops meanwhile.
    private func quiet() async throws {
        for _ in 0..<4 {
            sweep()
            drain()
            try await retry()
            drain()
            while stopped {
                drain()
                await replaceServer(plan: later.isEmpty ? CrashPlan() : later.removeFirst())
                vaultDown.value = false
                try await retry()
                drain()
            }
        }
    }

    /// The clients of this epoch whose reply (or whose last retry's) never came try again: the terminal's acts with their
    /// action ids, the asker's cancels with fresh stamps. A filer doesn't.
    private func retry() async throws {
        let epoch = log.with { $0.epoch }
        // A reply that says the outcome isn't known yet is asked again too, as the terminal does.
        func unanswered(_ reply: NodeWire.Reply?) -> Bool { reply == nil || reply?.error?.message == ErrandFiling.unknownWords }
        let acts = log.with { $0.acts.enumerated().filter { $0.element.epoch == epoch && !$0.element.dropped && unanswered($0.element.reply)
                                                            && ($0.element.retry.map { unanswered($0) } ?? true) } }
        for (index, act) in acts {
            let until = clock.value.addingTimeInterval(Errands.muteFor)
            let reply = await send(act.kind, act.args, action: act.action, from: CardWorld.user, via: act.via)
            log.with {
                $0.acts[index].retry = .some(reply)
                if act.kind == "errand.mute" { $0.acts[index].untils.append(until) }
            }
        }
        let cancels = log.with { $0.cancels.enumerated().filter { $0.element.epoch == epoch && $0.element.reply == nil && ($0.element.retry ?? nil) == nil } }
        for (index, cancel) in cancels {
            let reply = await send("errand.cancel", ["stamp": try world.stampValue(world.stamp(.cancel, errand: cancel.card, by: cancel.session))],
                                   from: ErrandWorld.process)
            log.with { $0.cancels[index].retry = .some(reply) }
        }
    }
}

/// What a last server takes back (a fresh restore from disk and the vault), what the record holds, and what each asker's
/// agent took from its inbox.
struct CrashFinal {
    struct Line {
        var event: String
        var id: String
        var state: ErrandCard.State?
        /// The act that settled it.
        var act: String?
        var answer: String?

        init?(_ text: String) {
            guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  let event = object["event"] as? String, let id = object["id"] as? String else { return nil }
            self.event = event
            self.id = id
            state = (object["state"] as? String).flatMap(ErrandCard.State.init(rawValue:))
            act = object["act"] as? String
            answer = object["answer"] as? String
        }
    }

    var ledger: ErrandLedger
    var cards: [ErrandCard]
    var liveCards: [ErrandCard]
    var mutes: [String: Date]
    var liveMutes: [String: Date]
    var trusted: Bool
    var admitted: Int
    var record: [Line]
    var liveSessions: Set<String>
    /// A day passed on the run's clock: a `done` entry may have been pruned, and only the record says how it ended.
    var aged: Bool
    var consumed: [(tty: String, message: SteerMessage)]

    /// How card `id` ended up, as the last server takes it back (a `done` entry names its ending); past a day, as the
    /// record says it settled; nil: lost.
    func outcome(_ id: String) -> ErrandCard.State? {
        ledger.cards[id]?.card.state ?? ledger.done[id]?.state ?? (aged ? record.last { $0.event == "settled" && $0.id == id }?.state : nil)
    }

    /// The act that settled card `id`, as durable (or, past a day, as recorded).
    func act(_ id: String) -> String? {
        ledger.cards[id]?.act ?? ledger.done[id]?.act ?? (aged ? record.last { $0.event == "settled" && $0.id == id }?.act : nil)
    }
}

/// The properties of the design's list (and the design read's A6), over one run: each line a violation.
enum CrashProperties {
    static let delivered: Set<ErrandCard.State> = [.answered, .declined, .noAnswer, .expired]

    static func check(_ run: CrashRun, _ final: CrashFinal) -> [String] {
        let log = run.log.with { $0 }
        var found: [String] = log.trouble.map { "harness: \($0)" } + run.durable.trouble.map { "harness: \($0)" } + log.trace
        let epoch = log.epoch
        var asker: [String: String] = [:]
        var known: Set<String> = []
        for filing in log.filings {
            guard let reply = filing.reply else { continue }
            if reply.ok, let id = reply.result?["id"]?.string {
                asker[id] = filing.session.id.uuidString.lowercased()
                guard filing.epoch == epoch else { continue }
                known.insert(id)
                // 1: acknowledged ⇒ durable.
                if final.outcome(id) == nil { found.append("1: filing \(filing.request) was told pending as \(id), and it is gone (neither open nor durably ended)") }
            } else if !reply.ok {
                // 2: a refused filing's card is never open or seen.
                for card in final.cards + final.liveCards where card.request == filing.request && card.isOpen {
                    found.append("2: filing \(filing.request) was refused (\(reply.error?.code ?? "?")) and its card \(card.id) is open")
                }
            }
        }
        known.formUnion(final.cards.map(\.id))
        known.formUnion(final.ledger.done.keys)
        for card in final.cards { asker[card.id] = card.asker.session }
        // 1 and 5: what each act was told is what is durable; a retry gets the first answer when it became durable.
        for act in log.acts where act.epoch == epoch {
            for (which, reply) in [("its reply", act.reply), ("its retry", act.retry ?? nil)] {
                guard let reply, reply.ok else { continue }
                if act.kind == "errand.mute" {
                    if let session = asker[act.card], final.mutes[session] == nil, !final.aged {
                        found.append("1: \(act.kind) on \(act.card) was acknowledged (\(which)) and the session isn't muted after a restart")
                    }
                } else if let said = reply.result?["state"]?.string, final.outcome(act.card)?.rawValue != said {
                    found.append("1: \(act.kind) on \(act.card) was acknowledged \(said) (\(which)), and the card is \(final.outcome(act.card)?.rawValue ?? "gone")")
                } else if final.act(act.card) != act.action {
                    found.append("1: \(act.kind) on \(act.card) was acknowledged (\(which)), and another act (\(final.act(act.card) ?? "none")) ended the card")
                }
            }
            let intended: ErrandCard.State? = act.kind == "errand.answer" ? .answered : act.kind == "errand.decline" ? .declined : nil
            // This act's own ending (durable, naming its act), not another's on the same card.
            let byThisAct = final.act(act.card) == act.action
            if act.reply == nil || act.reply?.error?.message == ErrandFiling.unknownWords, !act.dropped, let intended, final.outcome(act.card) == intended,
               byThisAct, let retry = act.retry, retry?.ok != true {
                found.append("5: \(act.kind) on \(act.card) became durable, and its retry was told \(retry?.error.map { "\($0.code): \($0.message)" } ?? "nothing")")
            }
        }
        // A3: a retry past its card's day is told the first answer or an error, never another outcome.
        for (card, reply) in log.late where reply?.ok == true {
            if let said = reply?.result?["state"]?.string, final.outcome(card)?.rawValue != said {
                found.append("A3: a late retry on \(card) was told \(said), and the card is \(final.outcome(card)?.rawValue ?? "gone")")
            }
        }
        // A6: an act id sent again with other arguments is refused.
        for reply in log.mismatched where reply?.ok == true { found.append("A6: an act id sent again with other arguments was taken: \(String(describing: reply))") }
        // Round 5, item 1: under another caller's act id, or as another kind, nothing is taken and nothing told of it.
        for foreign in log.foreign {
            // Refused, and never told the act's own outcome or that it is under way (a refusal naming the card's state is
            // what any new act on that card gets, from a caller that reads the cards).
            if foreign.reply?.ok == true { found.append("R1: \(foreign.what) was answered: \(String(describing: foreign.reply?.result))") }
            if let message = foreign.reply?.error?.message, message.contains("being done now") || message.contains("was done at") {
                found.append("R1: \(foreign.what) was told something of the act: \(message)")
            }
        }
        // 1: the asker's cancel is told it worked only when its card is cancelled; anything else is an error.
        for cancel in log.cancels where cancel.epoch == epoch {
            for (which, reply) in [("its reply", cancel.reply), ("its retry", cancel.retry ?? nil)] {
                guard let reply, reply.ok else { continue }
                let said = reply.result?["state"]?.string ?? "?"
                if said != ErrandCard.State.cancelled.rawValue {
                    found.append("1: the cancel of \(cancel.card) succeeded (\(which)) saying \(said), not cancelled")
                } else if final.outcome(cancel.card) != .cancelled {
                    found.append("1: the cancel of \(cancel.card) was acknowledged (\(which)) and the card is \(final.outcome(cancel.card)?.rawValue ?? "gone")")
                }
            }
        }
        // 1: a settle or a mute taken straight was told it landed only when it is durable.
        for direct in log.directs where direct.epoch == epoch && direct.ok == true {
            if let state = direct.state {
                if final.outcome(direct.card) != state { found.append("1: \(direct.card) was told it ended \(state.rawValue), and it is \(final.outcome(direct.card)?.rawValue ?? "gone")") }
            } else if let session = asker[direct.card], final.mutes[session] == nil, !final.aged {
                found.append("1: a mute of \(direct.card) was acknowledged and isn't kept")
            }
        }
        // 3 and 4: one outcome, durable and done, recorded once with its content, delivered at least once to a live asker as
        // the node's (never demoted), never before it was durable; every copy the same bytes; a second copy only after a
        // restart.
        if final.trusted {
            for entry in final.ledger.settled { found.append("4: \(entry.card.id) is still settled with the vault reachable (its effects never final)") }
        }
        for id in known.sorted() {
            let asked = final.record.filter { $0.event == "asked" && $0.id == id }
            let settled = final.record.filter { $0.event == "settled" && $0.id == id }
            let uuid = id.split(separator: ":").last.map(String.init) ?? id
            let copies = final.consumed.filter { $0.message.from == .errand(id) }.map(\.message)
            let demoted = final.consumed.filter { $0.message.id.hasPrefix("errand-\(uuid)-") && $0.message.from != .errand(id) && !log.planted.contains($0.message.text) }
            if settled.count > 1 { found.append("3: \(id) has \(settled.count) settled lines in the record") }
            if asked.count != 1 { found.append("4: \(id) has \(asked.count) asked lines in the record") }
            if !demoted.isEmpty { found.append("4: a copy of \(id)'s ending reached its asker demoted (\(demoted.map { "\($0.message.from)" }))") }
            switch final.outcome(id) {
            case nil: break
            case .open?:
                if !copies.isEmpty { found.append("4: \(id) is open and its asker was told an outcome") }
            case let state?:
                if settled.count != 1 { found.append("4: \(id) ended \(state.rawValue) and the record has \(settled.count) settled lines") }
                if let line = settled.first, line.state != state || line.act != final.act(id) {
                    found.append("4: \(id)'s settled line says \(line.state?.rawValue ?? "?") by \(line.act ?? "?"), and it ended \(state.rawValue) by \(final.act(id) ?? "?")")
                }
                if let line = settled.first, let card = (final.cards + final.liveCards).first(where: { $0.id == id }), line.answer != card.answerText {
                    found.append("4: \(id)'s settled line holds another answer than its card's")
                }
                let live = asker[id].map { final.liveSessions.contains($0) } ?? false
                if delivered.contains(state), copies.isEmpty, live { found.append("4: \(id) ended \(state.rawValue) and its live asker never took it") }
                if !delivered.contains(state), !copies.isEmpty { found.append("4: \(id) ended \(state.rawValue) and its asker was told something") }
                if copies.count > 1 + log.restarts { found.append("4: \(id) reached its asker \(copies.count) times across \(log.restarts) restart(s)") }
            }
            if Set(copies.map { Array($0.text.utf8) }).count > 1 { found.append("4: \(id)'s deliveries differ in their bytes") }
        }
        // 6: every waiter told once.
        for (request, count) in log.replies where count > 1 { found.append("6: request \(request) was answered \(count) times") }
        // 7: the committed mutes are those acknowledged (a mute whose reply never reached its client may have landed), each
        // ending exactly when one of its sends would, never before the latest acknowledged one.
        func mutesOf(_ session: String) -> (acknowledged: [Date], possible: [Date], unanswered: Bool) {
            var acknowledged: [Date] = []
            var possible: [Date] = []
            var unanswered = false
            for act in log.acts where act.epoch == epoch && act.kind == "errand.mute" && asker[act.card] == session {
                possible += act.untils
                if act.reply?.ok == true, let first = act.untils.first { acknowledged.append(first) }
                if act.reply?.ok != true, (act.retry ?? nil)?.ok == true, let first = act.untils.first { acknowledged.append(first) }
                if act.reply == nil { unanswered = true }
            }
            for direct in log.directs where direct.epoch == epoch && direct.state == nil && asker[direct.card] == session {
                if let until = direct.until { possible.append(until) }
                if direct.ok == true, let until = direct.until { acknowledged.append(until) }
                if direct.ok == nil { unanswered = true }
            }
            return (acknowledged, possible, unanswered)
        }
        for session in Set(final.mutes.keys).union(final.liveMutes.keys) {
            let (acknowledged, possible, unanswered) = mutesOf(session)
            if acknowledged.isEmpty, !unanswered { found.append("7: session \(session.prefix(8)) is muted, and no mute of it was acknowledged") }
            if let until = final.mutes[session], !possible.contains(until) {
                found.append("7: session \(session.prefix(8)) is muted until \(until.timeIntervalSince1970), which no mute of it named")
            }
            if let until = final.mutes[session], let latest = acknowledged.max(), until < latest {
                found.append("7: session \(session.prefix(8))'s mute ends before the latest acknowledged one")
            }
        }
        // 8: the counts never fall but by time or a host restart.
        let admitted = log.filings.filter { $0.epoch == epoch && $0.reply?.ok == true }.count
        let aged = run.clock.value.timeIntervalSince(run.started) >= ErrandAdmission.window
        if !aged, final.admitted < admitted { found.append("8: \(admitted) filings were admitted and the counts hold \(final.admitted)") }
        var seen: Set<String> = []
        return found.filter { seen.insert($0).inserted }
    }
}

/// A scenario: what its clients do, in order, against a run.
struct CrashScenario: Sendable, CustomTestStringConvertible {
    let name: String
    /// The sessions it needs: a label, and the folder it runs in (nil: the world's repository).
    let sessions: [Session]
    let run: @Sendable (CrashRun, [HostSession]) async throws -> Void
    var testDescription: String { name }

    struct Session: Sendable {
        var label: String
        var folder: String?
    }

    init(name: String, sessions: [String], run: @escaping @Sendable (CrashRun, [HostSession]) async throws -> Void) {
        self.init(name: name, folders: sessions.map { Session(label: $0, folder: nil) }, run: run)
    }

    init(name: String, folders: [Session], run: @escaping @Sendable (CrashRun, [HostSession]) async throws -> Void) {
        self.name = name
        self.sessions = folders
        self.run = run
    }
}

/// The harness: the scenario's boundaries listed, then a run stopped at each (at a record append, also torn short and torn
/// before its line break), the properties checked after every one.
enum ErrandCrashHarness {
    struct Results {
        /// Each run's violations, by where it stopped ("none": the run without a stop).
        var violations: [String: [String]] = [:]
        /// How many runs' planned first stop fired (a stop that never fired is itself a violation of that run).
        var fired = 0
        /// How many runs had a second stop planned after their first one fired (eligible), and how many of those fired.
        var eligibleTwice = 0
        var firedTwice = 0
        /// Planned first stops whose occurrence no run reached in three tries (the scenario's writes batched otherwise on a
        /// loaded machine): explored by no run, said with the count, not a violation.
        var unreached: [String] = []
    }

    /// `only`: the first stops to plan instead of the boundaries a run without a stop crosses (the harness's own test).
    static func explore(_ scenario: CrashScenario, world: ErrandWorld, sessions: [HostSession], scratch: URL,
                        twice: Bool = false, only: [CrashBoundary]? = nil) async throws -> Results {
        var results = Results()
        var number = 0
        func once(_ first: CrashPlan, later: [CrashPlan]) async throws -> [String] {
            number += 1
            let root = scratch.appendingPathComponent("run-\(number)", isDirectory: true)
            let run = try await CrashRun(world: world, root: root, first: first, later: later)
            try await scenario.run(run, sessions)
            let final = try await run.finish()
            return CrashProperties.check(run, final)
        }
        // A planned first stop fires when its occurrence comes: a run whose step reached that occurrence without stopping
        // is a violation. How many keep writes a scenario makes can differ from run to run (two changes taken while a write
        // is in flight go in one batch or two, as the queues turn on a loaded machine), so a run that never reached its
        // occurrence is tried again on a fresh run, up to three times; one that never comes is counted as unreached (and
        // said): it explored no stop. Every attempt's property failures are kept, whether or not its stop came: a failure
        // can be what shortened the run, and a retry that stops cleanly must not hide it.
        func run(_ make: () -> CrashPlan, later: [CrashPlan] = []) async throws -> [String] {
            var kept: [String] = []
            for attempt in 1...3 {
                let first = make()
                let seconds = later.map { CrashPlan(stopAt: $0.stopAt, tear: $0.tear) }
                let found = try await once(first, later: seconds)
                guard let stop = first.stopAt else { return found }
                if first.stopped {
                    results.fired += 1
                    if let second = seconds.first, second.stopAt != nil {
                        results.eligibleTwice += 1
                        if second.stopped { results.firedTwice += 1 }
                    }
                    return kept + found
                }
                kept += found.map { "attempt \(attempt), its stop not reached: \($0)" }
                let reached = first.trace.filter { $0.step == stop.step }.count
                if reached >= stop.n { return kept + ["harness: \(stop.step) reached occurrence \(stop.n) and the stop didn't fire"] }
            }
            if let stop = make().stopAt { results.unreached.append(stop.description) }
            return kept
        }
        // The first server's boundaries, as a run without a stop crosses them (to the end of its quiet).
        let whole = CrashPlan()
        results.violations["none"] = try await once(whole, later: [])
        let firstTrace = only ?? whole.trace
        for boundary in firstTrace {
            results.violations[boundary.description] = try await run { CrashPlan(stopAt: boundary) }
            if boundary.step == ErrandSteps.Step.recordAppend.rawValue {
                for tear in [CrashTear.short, .noNewline] {
                    results.violations["\(boundary) torn \(tear.rawValue)"] = try await run { CrashPlan(stopAt: boundary, tear: tear) }
                }
            }
        }
        if twice {
            // Stopped twice: at each boundary, then at each boundary of the recovering server's first steps.
            for boundary in firstTrace {
                for second in Self.recoverySteps {
                    results.violations["\(boundary) then \(second)"] = try await run({ CrashPlan(stopAt: boundary) }, later: [CrashPlan(stopAt: second)])
                }
            }
        }
        return results
    }

    /// The boundaries a recovering server crosses first: its restore's keep write and what follows it.
    static let recoverySteps: [CrashBoundary] = ["keepPartial", "keepVault", "keepRename", "keepLanded", "recordAppend", "deliveryPost", "post", "reply"]
        .flatMap { step in [1, 2].map { CrashBoundary(step: step, n: $0) } }
}
