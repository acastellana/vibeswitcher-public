import Foundation
import VibeCore

/// A session asks the user (the errands design's slice 1): the node's errands, on the engine's queue. It holds the cards
/// (`ErrandCards`, what pages see), the durable state (`ErrandLedger`, as the keep holds it), the notices, the record and
/// the status stamps' nonces; the desk (`ErrandDesk.swift`) admits a filed errand, `ErrandAnswers.settle` closes one,
/// `ErrandDelivery` tells its asker. `Requests` hands it the errand kinds (`ErrandRequests.swift`).
///
/// **The keep as a state machine** (the design's round 4): every durable change (`ErrandLedger.Change`) is taken against
/// `tentative` and written in a batch (the whole ledger to the partial file, its digest to the vault, the rename); only
/// once that write has landed does `committed` become its ledger, and only then is anything of it seen (the store),
/// acknowledged (each change's waiter), recorded or delivered (each effect, keyed, safe to run again, owed until it is
/// final, then `done`). A write the vault refused fails its batch (nothing seen, `committed` stands); one whose result
/// isn't known freezes the errands until the vault says which digest it holds. A hold comes only from what restore finds.
///
/// Off unless the gate says `text` (`ErrandGate`): the build `reviewed` and the user's setting in the vault.
public final class Errands: @unchecked Sendable {
    public let queue: DispatchQueue
    let root: URL
    /// Where a session's filer writes its requests: `<root>/errands/`, a preflight's in `check/` under it.
    public let folder: URL
    /// What pages and the terminal see: `committed`'s cards (with the user's drafts, in memory), and the closed ones of
    /// the last days.
    public let cards = ErrandCards()
    public let notices: ErrandNotices
    public let record: ErrandRecord
    let keep = ErrandKeep()
    /// The irreversible steps' boundaries (`ErrandSteps`): always on but in a test's restart harness.
    public var steps = ErrandSteps() {
        didSet { record.steps = steps }
    }
    let note: (String) -> Void
    /// The desk's reads and the vault's calls, off the engine's queue.
    let work = DispatchQueue(label: "vibenode.errands.work", qos: .userInitiated)

    // MARK: The state machine's state

    /// What the last landed write holds, and its digest (the vault's).
    var committed = ErrandLedger()
    var committedDigest: String?
    /// Whether `committed`'s bytes are in the keep's own file (not only in its partial file: a restore from the partial,
    /// or a write the vault took whose rename failed). Until they are, the next write puts them there before it writes
    /// a partial file over the only copy the vault vouches for.
    var keepInPlace = true
    /// A change taken and not yet in a write, with who waits for its write.
    struct Pending {
        var change: ErrandLedger.Change
        var then: ((KeepResult) -> Void)?
    }
    /// A write: its changes in the order they were taken, the ledger it carries, its bytes' digest.
    struct Batch {
        var items: [Pending]
        var ledger: ErrandLedger
        var digest: String
    }
    var pending: [Pending] = []
    var inFlight: Batch?
    /// A write whose result isn't known: until the vault says, no change is taken (`frozen`).
    var unknownBatch: Batch?
    var reconciling = false
    var writeScheduled = false
    /// Cards with a settle or a `done` taken and not yet landed: another is `changed`.
    var reserved: Set<String> = []
    /// Each card's effects still owed (the record's lines, the delivery).
    struct Owed {
        var asked = false
        var settled = false
        var delivered = false
        var running: Set<String> = []
    }
    var owed: [String: Owed] = [:]
    /// Which host's lifetime the errands' state belongs to: one more at each host change (`startOver`). A write, a
    /// distrust, a reconcile or a restore begun under an older one does nothing more (checked on the queue it runs on,
    /// right before its vault call, and again when its result comes back).
    let epoch = Locked(0)
    /// The start of the host the errands were restored under (each welcome says it).
    var hostStartedAt: Double?
    /// Each card's status stamps taken, by nonce: when, on the awake clock (a nonce is good once, and kept past the
    /// stamp's life on the clock it is judged by, so no wall-clock step forgets one a stamp could still be good for).
    var nonces: [String: [String: TimeInterval]] = [:]

    /// What a change's write came to, for its waiter.
    enum KeepResult: Equatable {
        /// It landed: the change is durable and seen.
        case landed
        /// The vault refused it, or it couldn't be written: nothing of it happened.
        case failed(String)
        /// Whether it landed isn't known yet (the vault took no answer back); the vault is asked.
        case unknown
        /// It wasn't written: a write before it has an unknown result.
        case paused
    }

    /// The ledger every change already taken would make: what refusals that protect the user read (counts, mutes, the
    /// request filed, the room left).
    var tentative: ErrandLedger {
        committed.applying((unknownBatch?.items ?? []).map(\.change) + (inFlight?.items ?? []).map(\.change) + pending.map(\.change))
    }

    /// The counts, as committed.
    public var admission: ErrandAdmission { committed.admission }
    /// Each muted session (lower case): until when, as committed.
    public var mutes: [String: Date] { committed.mutes }
    /// Whether a write's result isn't known yet (no change is taken until the vault says).
    public var frozen: Bool { unknownBatch != nil }

    // MARK: Seams (a test's own)

    /// The engine's clock: admission windows, `decideIn`, deadlines, notices.
    public var now: () -> Date = Date.init
    /// The machine's awake clock, as a status or cancel stamp's `awake` is judged by (the host's on the same machine:
    /// `Platform.Clock.awakeSeconds`, which no wall-clock step moves).
    public var awakeNow: () -> TimeInterval = { Platform.Clock.awakeSeconds() }
    /// The awake clock at this server's start: a stamp the host made before it is dead (its nonce, if spent, was this
    /// server's predecessor's to remember: the review's finding 6).
    public var startedAwake: TimeInterval = Platform.Clock.awakeSeconds()
    /// Whether this build's errands were reviewed (`ErrandGate.reviewed`, false in source).
    public var reviewed = ErrandGate.reviewed
    /// The gate's level as the vault keeps it (read at the start and at each `set errands`).
    public var stored: String?
    /// The host's check of errand stamps (`LeadVault.verifyErrand`). Blocking: on `work`.
    public var verify: @Sendable ([ErrandStamp]) throws -> [Bool] = { _ in throw LeadVault.Refused("no vault") }
    /// What the host would stamp for a session now (`LeadVault.errandFacts`): an admission's check that the facts its
    /// stamp was made on still stand (the slice's review, finding 8). Blocking: on `work`.
    public var currentFacts: @Sendable (String) throws -> ErrandStamp = { _ in throw LeadVault.Refused("no vault") }
    /// The host's sessions now. On `queue`.
    public var sessions: () -> [HostSession] = { [] }
    /// A lead's project's root, by project id (the engine's leads), for the frame's project name.
    public var projectRoot: (String) -> String? = { _ in nil }
    /// Where an outcome goes: the asker's steer inbox, through the engine's `tell`.
    public var delivery = ErrandDelivery(sessions: { [] }, post: { _, _, _, _, _, then in then(.notYet) })
    /// The vault's record (the gate's level, the keep's digest); nil: nothing kept across a restart.
    public var vaultV2: LeadVaultV2Client?
    /// Whether changes are taken and written: from the restore on (a fresh store never writes over what is to be taken
    /// back).
    var saving = false

    public init(queue: DispatchQueue, root: URL, nodeName: String, note: @escaping (String) -> Void) {
        self.queue = queue
        self.root = root
        self.folder = root.appendingPathComponent("errands", isDirectory: true)
        self.notices = ErrandNotices(name: nodeName)
        self.record = ErrandRecord(root: root, note: note)
        self.note = note
    }

    /// The level the server honours now.
    public var level: ErrandGate.Level { ErrandGate.honoured(stored: stored, reviewed: reviewed) }
    public var isOn: Bool { level != .off }

    public var answers: ErrandAnswers { ErrandAnswers(errands: self) }

    /// Whether a user's change can be taken now: restored, trusted, not frozen. (The gate is the caller's.)
    var taking: Bool { saving && trusted && !frozen }

    /// Why a change can't be taken now, in the asker's or the user's words; nil when it can.
    var notTaking: ErrandAnswers.Refusal? {
        if !trusted { return .paused(Self.heldWords) }
        if !saving { return .paused(Self.notReadyWords) }
        if frozen { return .paused(Self.pausedWords) }
        return nil
    }

    // MARK: The clock

    /// Every open card past its `decideIn` ends `no-answer`, past its deadline `expired`; owed effects are tried again;
    /// counts, mutes and `done` entries past their time are pruned; coalesced notices go out. On `queue`, at each of the engine's
    /// sweeps.
    public func sweep() {
        dispatchPrecondition(condition: .onQueue(queue))
        let now = now()
        if restorePending { attemptRestore() }
        if frozen { reconcile() }
        tellVaultDistrust()
        // Off, held or frozen: the open cards wait, as they are, until the gate is on again (nothing settles).
        if isOn && taking {
            for card in committed.open where !reserved.contains(card.id) {
                if let decide = card.decideBy, decide <= now {
                    answers.settle(id: card.id, version: card.version, outcome: .noAnswer, by: "nobody", act: "sweep:\(card.id)")
                } else if card.expiresAt <= now {
                    answers.settle(id: card.id, version: card.version, outcome: .expire, by: "nobody", act: "sweep:\(card.id)")
                }
            }
        }
        for id in Array(owed.keys) { runOwed(id) }
        if taking, !pending.contains(where: { if case .prune = $0.change { return true }; return false }), committed.prunable(now: now) {
            take(.prune(now))
        }
        if isOn { notices.sweep(now: now) }
        cards.sweep(now: now)
        let awake = awakeNow()
        nonces = nonces.compactMapValues { taken in
            let kept = taken.filter { awake - $0.value <= Self.stampLife * 2 }
            return kept.isEmpty ? nil : kept
        }
        for id in Array(nonces.keys) where cards.card(id) == nil { nonces[id] = nil }
    }

    /// How long a status or cancel stamp is good for.
    public static let stampLife: TimeInterval = 60
    /// How long a mute holds.
    public static let muteFor: TimeInterval = 24 * 3600

    // MARK: The gate

    /// The vault's level, read again (`set errands` changed it). On `queue`.
    public func gateChanged(stored level: String?) {
        dispatchPrecondition(condition: .onQueue(queue))
        stored = level
        if !isOn { notices.clear() }
        onGate?()
    }

    /// Told when the gate's level changes (`NodeLive`: the `errandCards` stream drawn again, empty while off).
    public var onGate: (() -> Void)?
    /// The keep is taken back once, at the server's first welcome: a reconnect's welcome keeps what this server holds.
    var restoredOnce = false
    /// The vault couldn't be asked at the restore: tried again at each sweep (not a hold: the design read's A2).
    var restorePending = false
    var restoring = false

    // MARK: Lowering

    /// The user muted the session that asked card `id` (by act `act`): its further asks are refused `muted` until the
    /// later of its committed end and a day from now; its open cards stay. Acknowledged once the write carrying it has
    /// landed.
    func mute(card id: String, act: String, then: @escaping (Result<ErrandCard, ErrandAnswers.Refusal>) -> Void) {
        guard let card = cards.card(id) else { return then(.failure(.gone("no errand card \(ConfigSeal.inert(id, limit: 80))"))) }
        if let refusal = notTaking { return then(.failure(refusal)) }
        let now = now()
        let change = ErrandLedger.Change.mute(card.asker.session, until: now.addingTimeInterval(Self.muteFor), act: act.lowercased(), at: now)
        guard tentative.applying([change]).fits else {
            return then(.failure(.paused("too much is kept on this node to keep a mute: answer some of its errands first")))
        }
        take(change) { [weak self] result in
            switch result {
            case .landed: then(.success(self?.cards.card(id) ?? card))
            case .failed: then(.failure(.notKept("the mute couldn't be kept on this node, so it isn't set")))
            case .unknown: then(.failure(.unknown(ErrandFiling.unknownWords)))
            case .paused: then(.failure(.paused(Self.pausedWords)))
            }
        }
    }

    // MARK: Drafts (in memory only)

    /// The user's unsent words on open card `id` at `version` (nil text: cleared). Nothing is told to anyone.
    /// `choice`: on a card of options, the option picked (its index; `text` must be that option's words).
    func draft(card id: String, version: Int?, text: String?, choice: Int? = nil, action: String) -> Result<ErrandCard, ErrandAnswers.Refusal> {
        guard var card = cards.card(id) else { return .failure(.gone("no errand card \(ConfigSeal.inert(id, limit: 80))")) }
        guard card.isOpen else { return .failure(.gone("errand card \(card.id) is closed (\(card.state.rawValue))")) }
        if let text {
            guard let version, version == card.version else { return .failure(.changed("errand card \(card.id) is at version \(card.version)")) }
            guard text.utf8.count <= ErrandAsk.textBytes else { return .failure(.badArgs("a draft is \(ErrandAsk.textBytes / 1024) KiB at most")) }
            if let choice {
                guard card.ask.answer == .choice, card.ask.options.indices.contains(choice), card.ask.options[choice] == text else {
                    return .failure(.badArgs("choice is the index of the option the draft's text is"))
                }
            }
            card.draftRevision += 1
            card.draft = .init(text: text, version: version, at: now(), action: action, revision: card.draftRevision, choice: choice)
        } else {
            card.draftRevision += 1
            card.draft = nil
        }
        cards.put(card)
        return .success(card)
    }

    // MARK: Taking a change

    /// `change` taken (the caller judged it against `tentative`, on and `taking`): written in the next batch; `then` (on
    /// `queue`) once that write's result is known. On `queue`.
    func take(_ change: ErrandLedger.Change, then: ((KeepResult) -> Void)? = nil) {
        dispatchPrecondition(condition: .onQueue(queue))
        pending.append(Pending(change: change, then: then))
        scheduleWrite()
    }

    func scheduleWrite() {
        guard !writeScheduled, inFlight == nil, unknownBatch == nil, saving, trusted, !pending.isEmpty else { return }
        writeScheduled = true
        queue.async { [weak self] in self?.writeNext() }
    }

    /// The changes taken so far written, as one batch: the whole ledger they make, one generation on.
    func writeNext() {
        writeScheduled = false
        guard inFlight == nil, unknownBatch == nil, saving, trusted, !pending.isEmpty else { return }
        let items = pending
        pending = []
        var ledger = committed.applying(items.map(\.change))
        ledger.generation = committed.generation + 1
        // Without a vault (a test's errands with no keep), a write lands at once and nothing is written.
        guard let client = vaultV2 else {
            let batch = Batch(items: items, ledger: ledger, digest: "")
            inFlight = batch
            return queue.async { [weak self] in self?.finish(batch, .landed) }
        }
        let placeholder = Batch(items: items, ledger: ledger, digest: "")
        inFlight = placeholder
        let (root, note, queue, steps, epoch) = (root, note, queue, steps, epoch)
        let place = keepInPlace ? nil : committedDigest
        let mine = epoch.get()
        keep.writes.async { [weak self] in
            // Begun under a host that has since been replaced: nothing of it reaches the new one's vault.
            guard epoch.get() == mine else { return }
            let data = ledger.encoded
            guard data.count <= ErrandKeep.bytesAtMost else {
                // The room each card keeps (`ErrandLedger.fits`) makes this unreachable; a batch past it is refused whole.
                note("errands: a keep of \(data.count) bytes would pass its \(ErrandKeep.bytesAtMost): refused")
                return queue.async { [weak self] in
                    guard epoch.get() == mine else { return }
                    self?.fail(placeholder, why: "too much to keep")
                }
            }
            let digest = BuildInfo.sha256(of: data)
            let batch = Batch(items: items, ledger: ledger, digest: digest)
            guard let result = Self.write(data, digest: digest, root: root, client: client, steps: steps, placing: place, note: note) else { return }
            queue.async {
                guard steps.at(.keepLanded), epoch.get() == mine else { return }
                self?.finish(batch, result)
            }
        }
    }

    /// One write, on the keep's queue: the partial file, the vault's digest (the commit point), the rename. Nil when the
    /// server stopped at one of its steps (`ErrandSteps`). `placing`: the digest the vault vouches for when its bytes may
    /// be only in the partial file: they are renamed into the keep's own file first (a write that can't is refused, so
    /// the vouched bytes are never written over).
    static func write(_ data: Data, digest: String, root: URL, client: LeadVaultV2Client, steps: ErrandSteps, placing: String?,
                      note: (String) -> Void) -> KeepResult? {
        let (url, partial) = (ErrandKeep.url(root: root), ErrandKeep.partialURL(root: root))
        if let placing, PluginDesk.bounded(url, limit: ErrandKeep.bytesAtMost).map({ BuildInfo.sha256(of: $0) }) != placing {
            guard let bytes = PluginDesk.bounded(partial, limit: ErrandKeep.bytesAtMost), BuildInfo.sha256(of: bytes) == placing else {
                note("errands: the keep the vault vouches for is in neither file: this write is refused")
                return .failed("the keep the vault vouches for isn't in place")
            }
            guard steps.at(.keepRename) else { return nil }
            guard rename(partial.path, url.path) == 0 else {
                note("errands: \(url.path) not renamed into place (errno \(errno)): this write is refused, the keep stands")
                return .failed("\(url.path) couldn't be put in place")
            }
        }
        do {
            try VibePaths.ensurePrivate(url.deletingLastPathComponent(), within: root)
            guard steps.at(.keepPartial) else { return nil }
            try VibePaths.writePrivate(data, to: partial)
        } catch {
            note("errands: \(partial.path) not written (\(error))")
            return .failed("\(partial.path) couldn't be written")
        }
        guard steps.at(.keepVault) else { return nil }
        switch client.keepErrandsOutcome(digest: digest) {
        case .kept: break
        case .refused(let why):
            note("errands: the vault didn't take the keep's digest (\(why))")
            return .failed("the vault didn't take it")
        case .unknown(let why):
            note("errands: the vault took no answer back for the keep's digest (\(why)): it is asked which it holds")
            return .unknown
        }
        guard steps.at(.keepRename) else { return nil }
        guard rename(partial.path, url.path) == 0 else {
            note("errands: \(url.path) not renamed into place after the vault took it (errno \(errno)): it is asked again")
            return .unknown
        }
        return .landed
    }

    /// A write's result, at the engine's turn that takes it.
    func finish(_ batch: Batch, _ result: KeepResult) {
        inFlight = nil
        switch result {
        case .landed:
            keepInPlace = true
            land(batch, tell: true)
        case .failed(let why):
            fail(batch, why: why)
        case .unknown, .paused:
            unknownBatch = batch
            for item in batch.items { item.then?(.unknown) }
            pauseRest()
            reconcile()
        }
    }

    /// `batch` is durable: `committed` becomes its ledger; each change's effects run and its waiter is told, in the order
    /// they were taken.
    func land(_ batch: Batch, tell: Bool) {
        committed = batch.ledger
        committedDigest = batch.digest
        for item in batch.items {
            landed(item.change)
            if tell { item.then?(.landed) }
        }
        scheduleWrite()
    }

    /// `batch` and every change taken after it fail: nothing of them happened.
    func fail(_ batch: Batch, why: String) {
        let rest = pending
        pending = []
        for item in batch.items + rest {
            release(item.change)
            item.then?(.failed(why))
        }
    }

    /// The changes taken after a write whose result isn't known: none is written.
    func pauseRest() {
        let rest = pending
        pending = []
        for item in rest {
            release(item.change)
            item.then?(.paused)
        }
    }

    /// A change that didn't happen lets its card be settled again.
    func release(_ change: ErrandLedger.Change) {
        switch change {
        case .settle(let card, _): reserved.remove(card.id)
        case .done(let id, _): reserved.remove(id)
        default: break
        }
    }

    /// The vault asked which digest it holds, while a write's result isn't known: that write's (it landed: its effects
    /// run, its rename is done again from the partial file), `committed`'s (it didn't), or neither (the keep was changed
    /// outside the node: held). Asked again at each sweep while the vault can't be asked.
    func reconcile() {
        guard let batch = unknownBatch, !reconciling, let client = vaultV2 else { return }
        reconciling = true
        let (queue, epoch) = (queue, epoch)
        let mine = epoch.get()
        work.async { [weak self] in
            let kept = Result { try client.errands().kept }
            queue.async {
                guard let self, epoch.get() == mine, self.unknownBatch?.digest == batch.digest else { return }
                self.reconciling = false
                switch kept {
                case .success(let digest) where digest == batch.digest:
                    self.unknownBatch = nil
                    self.note("errands: the vault holds the keep whose answer was lost: it landed")
                    // Its rename may not have happened: the next write puts it in place first.
                    self.keepInPlace = false
                    self.land(batch, tell: false)
                case .success(let digest) where digest == self.committedDigest:
                    self.unknownBatch = nil
                    self.note("errands: the vault holds the keep before the write whose answer was lost: it didn't land")
                    for item in batch.items { self.release(item.change) }
                    self.scheduleWrite()
                case .success:
                    self.unknownBatch = nil
                    for item in batch.items { self.release(item.change) }
                    self.distrust("the vault vouches for a keep this server didn't write")
                case .failure(let error):
                    self.note("errands: the vault can't say which keep it holds yet (\(error)); asked again at the next sweep")
                }
            }
        }
    }

    // MARK: Effects (each from a landed change, each safe to run again)

    /// What follows from `change` once it is durable.
    func landed(_ change: ErrandLedger.Change) {
        switch change {
        case .admit(let card):
            cards.put(card)
            owed[card.id] = Owed()
            runOwed(card.id)
            // Unseen while off (an admission taken while on that landed after a lowering): no notice either.
            if isOn { notices.admitted(now: now()) }
            note("errands: \(card.ask.kind.rawValue) \(card.id) admitted for session \(card.asker.session.prefix(8))")
        case .settle(let card, _):
            reserved.remove(card.id)
            if let entry = committed.cards[card.id] { cards.put(entry.card) }
            owed[card.id, default: Owed()].settled = false
            runOwed(card.id)
        case .done(let id, _):
            reserved.remove(id)
            owed[id] = nil
        case .mute, .prune:
            break
        }
    }

    /// Card `id`'s effects still owed, started (each once at a time): its record lines, its delivery; once all are final,
    /// `done` is taken.
    func runOwed(_ id: String) {
        guard var owe = owed[id], let entry = committed.cards[id] else { return }
        let queue = queue
        if !owe.asked, !owe.running.contains("asked") {
            owe.running.insert("asked")
            record.asked(entry.card) { [weak self] ok in queue.async { self?.owedDone(id, "asked", ok) } }
        }
        if !entry.card.isOpen, let act = entry.act {
            if !owe.settled, !owe.running.contains("settled") {
                owe.running.insert("settled")
                record.settled(entry.card, act: act) { [weak self] ok in queue.async { self?.owedDone(id, "settled", ok) } }
            }
            if !owe.delivered, !owe.running.contains("delivered") {
                owe.running.insert("delivered")
                if steps.at(.deliveryPost) {
                    // An answer the user gave while errands were on is delivered even if they were lowered since (the
                    // lead's ruling, said in the setting's words and the design).
                    delivery.deliver(entry.card, act: act) { [weak self] went in queue.async { self?.owedDone(id, "delivered", went != .notYet) } }
                }
            }
        }
        owed[id] = owe
        settleIfDone(id)
    }

    private func owedDone(_ id: String, _ effect: String, _ ok: Bool) {
        guard var owe = owed[id] else { return }
        owe.running.remove(effect)
        if ok {
            switch effect {
            case "asked": owe.asked = true
            case "settled": owe.settled = true
            default: owe.delivered = true
            }
        }
        owed[id] = owe
        settleIfDone(id)
    }

    /// A settled card whose effects are all final: `done` taken (bookkeeping: while off too, never while held or frozen).
    private func settleIfDone(_ id: String) {
        guard let owe = owed[id], owe.asked, owe.settled, owe.delivered, let entry = committed.cards[id], !entry.card.isOpen,
              !reserved.contains(id), taking else { return }
        reserved.insert(id)
        take(.done(id, at: now()))
    }

    /// Waits for the keep's writes so far (tests, and a stop).
    public func flushKeep() {
        for _ in 0..<3 {
            queue.sync {}
            keep.writes.sync {}
            work.sync {}
            record.flush()
        }
        queue.sync {}
    }

    /// What a retry of the user's act `act` of `kind` on card `card` is told from the committed state alone (the
    /// round-five review's items 1 and 2, the lead's ruling: no receipts, no reply cache): an answer or a decline whose act
    /// ended that card (its `settled` entry, or its `done` entry for a day, names the act): the card and how it ended; a
    /// mute the keep holds (its act id, for a day): muted, with the card's state now. Nil: nothing committed says it
    /// happened, and the retry is done as a new act would be (an answer or decline taken only while its card is open at
    /// its version). The caller judged the gate, the hold, and that the act's record is this caller's.
    func ledgerAck(kind: String, card: String, act: String) -> (id: String, state: ErrandCard.State, muted: Bool)? {
        let (id, act) = (card.lowercased(), act.lowercased())
        switch kind {
        case "errand.answer", "errand.decline":
            // The act's own kind of ending only: an answer's act id under a decline (or the reverse) is another request's,
            // whose record under this kind may be this very caller's (the vault keys records by id and kind).
            let ending: ErrandCard.State = kind == "errand.answer" ? .answered : .declined
            if let entry = committed.cards[id], !entry.card.isOpen, entry.act == act, entry.card.state == ending { return (id, ending, false) }
            if let done = committed.done[id], done.act == act, done.state == ending { return (id, ending, false) }
            return nil
        case "errand.mute":
            guard committed.muteActs[act] != nil else { return nil }
            return (id, cards.card(id)?.state ?? committed.cards[id]?.card.state ?? committed.done[id]?.state ?? .open, true)
        default:
            return nil
        }
    }

    // MARK: Trust

    /// Whether what the keep says can be trusted (the design read's A2): false once restore found the vault distrusting
    /// it, vouching for bytes that aren't there or don't read: nothing was taken back, every change is refused
    /// (`heldWords`), an asker's status and cancel are `gone`; until the node's host restarts (its vault starts over, and
    /// the server, which exits when its host goes, starts again). Slice 1 has no re-arm (the round-four review's item 3,
    /// cut): nothing in a server sets this back to true, so a distrust call landing late can only say what is so.
    public internal(set) var trusted = true
    /// Where the distrust is said as a problem: the server's log and its health digest (`ServerStart.say`), by this
    /// event's kind (the errands' other lines are the log's alone).
    public var problem: (String) -> Void = { _ in }
    /// Errands are held and the vault hasn't taken it yet (`tellVaultDistrust`), and whether that call is under way.
    var distrustPending = false
    var distrustSending = false

    /// What an asker, a page and the terminal are told while errands are held.
    public static let heldWords = "errands are held until the node's host restarts: the record of open and recent errands on this node is missing, "
        + "isn't this build's, or was changed outside the node"
    /// While a write's result isn't known.
    public static let pausedWords = "errands on this node are paused until it can reach its vault: ask again in a moment"
    /// Before the restore.
    public static let notReadyWords = "errands on this node aren't ready yet: file it again in a moment"
    /// Errands held: said as a problem, written to the vault (its digest dropped with it, so no restart vouches for an
    /// older keep), once. On `queue`.
    func distrust(_ why: String) {
        guard trusted else { return }
        trusted = false
        // Its fixed part says it failed in the health digest's words ("refused"), so the digest keeps it whatever `why` holds.
        problem("errands: refused until the node's host restarts: \(why). Errands are held until the node's host restarts; it starts them again with no "
                + "errand, no mute and their counts at zero")
        distrustPending = true
        tellVaultDistrust()
    }

    /// The vault told errands are held, until it has taken it: tried again at each sweep while it hasn't (`distrustPending`).
    /// On the keep's serial queue, as every keep write and `set errands` are: one path to the vault's errand record.
    func tellVaultDistrust() {
        guard distrustPending, !distrustSending, let client = vaultV2 else { return }
        distrustSending = true
        let (note, queue, epoch) = (note, queue, epoch)
        let mine = epoch.get()
        keep.writes.async { [weak self] in
            // Decided under a host that has since been replaced: never told to the new one's vault.
            guard epoch.get() == mine else { return }
            let told = Result { try client.distrustErrands() }
            queue.async {
                guard epoch.get() == mine else { return }
                self?.distrustSending = false
                switch told {
                case .success: if self?.trusted == false { self?.distrustPending = false }
                case .failure(let error): note("errands: the vault wasn't told they are held yet (\(error)); asked again at the next sweep")
                }
            }
        }
    }

    // MARK: The restore

    /// At the start: the gate's level and what the keep holds, taken back while the vault vouches for the file's bytes;
    /// held (`distrust`) when the vault distrusts them, or vouches for bytes that aren't there or don't read. A vault that
    /// can't be asked is asked again at each sweep (not a hold). A vault that vouches for none (a host restart started it
    /// over) starts from nothing. Then the owed effects of what was taken back run. `then` on `queue`.
    public func restore(then: @escaping () -> Void = {}) {
        guard !restoredOnce else { return queue.async(execute: then) }
        restoredOnce = true
        attemptRestore(then: then)
    }

    /// At each welcome, with the host's start: the first restores the keep; a later one from another host (its vault
    /// started over) starts the errands over as a new server would, then restores (the round-five blind check: a server
    /// its host's restart didn't end must not stay held, nor tell the old hold to the new vault). In production the server
    /// exits when its host's connector closes (`ServerStart.watchConnector`), so this is the belt to that. On `queue`.
    public func welcomed(hostStartedAt started: Double?, then: @escaping () -> Void = {}) {
        dispatchPrecondition(condition: .onQueue(queue))
        if let started, let known = hostStartedAt, abs(known - started) > 0.001 { startOver() }
        if let started { hostStartedAt = started }
        restore(then: then)
    }

    /// Everything of the old host's lifetime dropped: each change taken, in flight or of unknown result told errands aren't
    /// ready (it may have reached the old vault, which is gone with what it vouched for), the cards, counts, mutes and
    /// owed effects forgotten, the hold and its owed distrust gone, nothing taken back yet. On `queue`.
    func startOver() {
        epoch.set(epoch.get() + 1)
        let waiting = (unknownBatch?.items ?? []) + (inFlight?.items ?? []) + pending
        (unknownBatch, inFlight, pending, reconciling, writeScheduled) = (nil, nil, [], false, false)
        committed = ErrandLedger()
        committedDigest = nil
        keepInPlace = true
        reserved = []
        owed = [:]
        nonces = [:]
        for card in cards.all { cards.remove(card.id) }
        (trusted, distrustPending, distrustSending) = (true, false, false)
        (saving, restorePending, restoring, restoredOnce) = (false, false, false, false)
        for item in waiting { item.then?(.paused) }
        note("errands: the session host was replaced (its vault started over): errands start over, nothing of the old keep taken back")
        onGate?()
    }

    func attemptRestore(then: (() -> Void)? = nil) {
        guard !restoring, !saving, trusted else {
            if let then { queue.async(execute: then) }
            return
        }
        restoring = true
        let (root, client, epoch) = (root, vaultV2, epoch)
        let mine = epoch.get()
        work.async { [weak self] in
            enum Found {
                case unreachable(String)
                case held(String?, String)
                case taken(String?, ErrandKeep.File?, String?, Bool)
            }
            var found: Found = .taken(nil, nil, nil, true)
            if let client {
                do {
                    let kept = try client.errands()
                    if kept.distrusted != nil {
                        found = .held(kept.level, "the session host's vault holds them since the keep was found untrustworthy")
                    } else {
                        let file = PluginDesk.bounded(ErrandKeep.url(root: root), limit: ErrandKeep.bytesAtMost)
                        let partial = PluginDesk.bounded(ErrandKeep.partialURL(root: root), limit: ErrandKeep.bytesAtMost)
                        switch ErrandKeep.taken(file: file, partial: partial, vouched: kept.kept) {
                        case .failure(let why): found = .held(kept.level, why.description)
                        case .success(let read):
                            // In place when the keep's own file holds the vouched bytes (else only its partial does).
                            found = .taken(kept.level, read, kept.kept, file.map { BuildInfo.sha256(of: $0) } == kept.kept)
                        }
                    }
                } catch {
                    found = .unreachable("\(error)")
                }
            }
            guard let self else { return }
            self.queue.async {
                // Begun under a host that has since been replaced: its findings are the old vault's.
                guard epoch.get() == mine else {
                    then?()
                    return
                }
                self.restoring = false
                switch found {
                case .unreachable(let why):
                    self.restorePending = true
                    self.note("errands: the vault couldn't be asked for the keep's digest (\(why)); asked again at the next sweep")
                case .held(let level, let why):
                    self.restorePending = false
                    self.stored = level
                    self.distrust("\(ErrandKeep.url(root: root).path) not taken back: \(why)")
                case .taken(let level, let file, let digest, let inPlace):
                    self.keepInPlace = inPlace || digest == nil
                    self.restorePending = false
                    if client != nil { self.stored = level }
                    if let file {
                        guard let ledger = ErrandLedger(file: file) else {
                            self.distrust("\(ErrandKeep.url(root: root).path) not taken back: an entry doesn't read back")
                            break
                        }
                        self.takeBack(ledger, digest: digest)
                    }
                    self.saving = true
                    self.scheduleWrite()
                }
                self.onGate?()
                then?()
            }
        }
    }

    private func takeBack(_ ledger: ErrandLedger, digest: String?) {
        committed = ledger
        committedDigest = digest
        for entry in ledger.cards.values where cards.card(entry.card.id) == nil { cards.put(entry.card) }
        // The record's lines of every card still owed one, read back to a day before the oldest of them was admitted.
        if let oldest = ledger.cards.values.map(\.card.admittedAt).min() {
            record.loadIndex(since: oldest.addingTimeInterval(-24 * 3600))
        }
        for id in ledger.cards.keys {
            owed[id] = Owed()
            runOwed(id)
        }
        note("errands: \(ledger.open.count) open and \(ledger.settled.count) settled errand card(s), \(ledger.admission.admitted.count) admission(s) "
             + "taken back across the restart (generation \(ledger.generation))")
    }
}
