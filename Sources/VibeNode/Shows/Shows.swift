import Foundation
import VibeCore

/// A session shows the user text it wrote (the errands design's slice 1a, "show, in memory"): the node's shows, on the
/// engine's queue. A session's filer writes a stamped request in `<root>/shows/<id>/` (published by one rename of a
/// private `.<id>.partial/`) and sends `show.file`; the node reads it once, removes it, checks the host's stamp (a `show`
/// stamp for that very id, fresh on the awake clock, made since this server started, its request id unseen), the session
/// as the host knows it now, the role, and the caps; then holds it in the tray for `life`, on the continuous clock, where
/// every page whose token reads sees it until it ends or the user dismisses it.
///
/// Nothing is kept: no keep, no record, no ledger, no delivery, no answer. A server restart drops the tray and the caps'
/// counts together. The session is told `shown` or one of seven fixed refusals (the seventh: its staging folder isn't one
/// it trusts, `ShowStaging`), and nothing after.
///
/// Off unless the gate says `text` (`ShowGate`): the build `reviewed` and the user's setting in the vault, independent of
/// the errands' gate.
public final class Shows: @unchecked Sendable {
    // MARK: Limits

    /// How long a show is held, from its admission, on the continuous clock.
    public static let life: TimeInterval = 30 * 60
    /// Admissions within the last `life`, whatever became of them (dismissed, ended, dropped by a lowering): a dismissal
    /// frees no slot, so whether the next show is taken never depends on what the user did.
    public static let perSession = 2
    public static let perProject = 4
    public static let perNode = 8
    /// How long a show stamp is good for, on the awake clock (`ErrandStamp.awake`).
    public static let stampLife: TimeInterval = 60
    /// How long a taken request's id is remembered past its stamp's life: past it, the stamp is dead anyway.
    public static let consumedKept: TimeInterval = stampLife + 120
    /// An entry of `shows/` first seen this long ago (continuous clock) is an orphan: its stamp is dead.
    public static let orphanAge: TimeInterval = 120
    /// How often the tray is swept (seconds of the engine's clock).
    public static let sweepEvery = 5

    /// What the asker is told, besides `shown`: fixed words, none naming a field, a cap, a page or any content.
    public enum Refusal: String, Error, CaseIterable, Sendable {
        case off, role, busy, tooLarge, notASession, malformed, folder

        public var code: NodeWire.Code {
            switch self {
            case .off: return .off
            case .role: return .role
            case .busy: return .busy
            case .tooLarge, .malformed: return .badArgs
            case .notASession: return .gone
            // Refused before admission, nothing taken or recorded (`NodeWire.Code.refused`'s second sense).
            case .folder: return .refused
            }
        }

        public var words: String {
            switch self {
            case .off: return "showing sessions' text is off on this node"
            case .role: return "this session doesn't show the user text: a worker or verifier reaches the user through its lead"
            case .busy: return "too many shows are held on this node now: try again later"
            case .tooLarge: return "this show is larger than a show may be"
            case .notASession: return "this isn't a show the session host stamped for a live session of it, just now"
            case .malformed: return "this isn't a show request this node takes"
            case .folder: return ShowStaging.untrustedWords
            }
        }
    }

    /// What the desk answers the filer.
    public enum Answer: Equatable, Sendable {
        case shown
        case refused(Refusal)
    }

    // MARK: State

    public let queue: DispatchQueue
    /// Where filers publish: `<root>/shows/`.
    public let folder: URL
    /// The tray's live view, told at the very turn the tray changes (on `queue`): each id's item now, or nil for one
    /// gone. `NodeLive` applies it to the `shows` stream at once (round seven's finding 2), so whatever is acknowledged
    /// after a change (a lowering's `set show off`, a dismissal's `applied`) is already in the stream: a page's
    /// subscription served after that turn, however it was queued, never gets the tray from before it.
    public var onTray: (([(id: String, item: ShowItem?)]) -> Void)?
    let note: (String) -> Void
    /// The desk's reads, the collector and the vault's calls, off the engine's queue (serial: a read and the collector
    /// never run at once).
    let work = DispatchQueue(label: "vibenode.shows.work", qos: .userInitiated)

    /// The items held, by id.
    public private(set) var items: [String: ShowItem] = [:]
    /// Each admission within the last `life` (continuous clock), whatever became of its item.
    struct Admitted: Equatable {
        var at: TimeInterval
        var session: String
        var project: String
    }
    var admitted: [Admitted] = []
    /// Each request id taken, on the awake clock: a copy of its pair is never taken again.
    var consumed: [String: TimeInterval] = [:]
    /// Each set of the gate begun: a level read from the vault before the latest set is never applied over it.
    var gateGeneration = 0
    /// The collector's first sighting of each entry of `shows/` (continuous clock). On `work`.
    var sighted: [String: TimeInterval] = [:]
    /// The entries the collector said it left (said once each). On `work`.
    var told: Set<String> = []
    /// Whether the collector said the staging folder isn't one it trusts (said once, until it is). On `work`.
    var toldUntrusted = false

    // MARK: Seams (a test's own)

    /// Whether this build's shows were reviewed (`ShowGate.reviewed`, false in source).
    public var reviewed = ShowGate.reviewed
    /// The gate's level as the vault keeps it (read at the start, at each welcome and at each `set show`).
    public var stored: String? {
        didSet {
            // A level the vault's worker read or wrote is its already, in its order (`applyVault`): copied back from here
            // it could land after a later write (round nine). Any other (a test's, a server's seam) is copied there.
            guard !applyingVault else { return }
            let stored = stored
            work.async { [weak self] in self?.workStored = stored }
        }
    }
    /// Whether the level being applied came from the vault's worker (`applyVault`). On `queue`.
    private var applyingVault = false
    /// The level as the vault's serial worker last knew it (round eight's item 1): set there by every vault read and write
    /// of it, in their order, and by a level set on the engine some other way (a seam: `stored` set directly, queued behind
    /// whatever is under way); never by a level the engine applies from the vault (round nine). The
    /// collector judges it on that worker at the point of deletion, so cleanup the old level authorized finishes before a
    /// lowering is written, and a sweep queued behind a lowering finds shows off. On `work`.
    var workStored: String?
    /// The wall clock: an item's `shownAt`, shown, never judged by.
    public var now: () -> Date = Date.init
    /// The continuous clock (counting sleep): an item's life and the caps' window.
    public var continuousNow: () -> TimeInterval = { Platform.Clock.continuousSeconds() }
    /// The awake clock, as a show stamp's `awake` is judged by (the host's, on the same machine).
    public var awakeNow: () -> TimeInterval = { Platform.Clock.awakeSeconds() }
    /// The awake clock at this server's start: a stamp the host made before it is dead.
    public var startedAwake: TimeInterval = Platform.Clock.awakeSeconds()
    /// The host's check of errand stamps (`LeadVault.verifyErrand`). Blocking: on `work`.
    public var verify: @Sendable ([ErrandStamp]) throws -> [Bool] = { _ in throw LeadVault.Refused("no vault") }
    /// What the host would stamp for a session now (`LeadVault.errandFacts`). Blocking: on `work`.
    public var currentFacts: @Sendable (String) throws -> ErrandStamp = { _ in throw LeadVault.Refused("no vault") }
    /// The host's sessions now. On `queue`.
    public var sessions: () -> [HostSession] = { [] }
    /// A lead's project's root, by project id, for the frame's place.
    public var projectRoot: (String) -> String? = { _ in nil }
    /// The vault's record (the gate's level); nil: off.
    public var vaultV2: LeadVaultV2Client?

    public init(queue: DispatchQueue, root: URL, note: @escaping (String) -> Void) {
        self.queue = queue
        self.folder = root.appendingPathComponent("shows", isDirectory: true)
        self.note = note
    }

    /// The level the server honours now.
    public var level: ShowGate.Level { ShowGate.honoured(stored: stored, reviewed: reviewed) }
    public var isOn: Bool { level != .off }

    /// The held items not past their life, oldest first (one past it is gone at the next sweep, 5 seconds at most; a
    /// list never shows it meanwhile). On `queue`.
    public var held: [ShowItem] {
        let at = continuousNow()
        return items.values.filter { at - $0.admitted < Self.life }.sorted { ($0.admitted, $0.id) < ($1.admitted, $1.id) }
    }

    /// A show stamp's digest of its request's bytes: its own domain, so a show's pair is never an errand's filing or
    /// preflight, nor an errand's pair a show's.
    public static func digest(_ bytes: Data) -> String { WalletStamp.digest(Data("vibeswitcher-show\0".utf8) + bytes) }

    // MARK: The gate

    /// The vault's level, asked off the queue and applied on it unless a `set show` began since (its own result stands).
    public func refreshLevel() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let client = vaultV2 else { return }
        let generation = gateGeneration
        work.async { [weak self] in
            guard let level = try? client.shows() else { return }
            self?.workStored = level
            self?.queue.async {
                guard let self else { return }
                // A read a later set superseded isn't applied (that set's own result stands), except its clearing: a read
                // that saw the level off empties the tray whatever came after (round nine).
                if self.gateGeneration == generation {
                    self.applyVault(level)
                } else if ShowGate.honoured(stored: level, reviewed: self.reviewed) == .off {
                    self.dropAll()
                }
            }
        }
    }

    /// `set show`: the vault told, on the same serial queue as every read of it, then applied on the queue. `then` on the
    /// queue with the level stored, or the vault's error.
    func set(level: String, then: @escaping (Result<String, Error>) -> Void) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let client = vaultV2 else { return then(.failure(LeadVault.Refused("this server keeps no vault record"))) }
        gateGeneration += 1
        // A lowering is off from the moment it is attempted, whatever its outcome (round ten): its write may be committed
        // though its reply is lost, so nothing may rest on the reply.
        let lowering = ShowGate.honoured(stored: level, reviewed: reviewed) == .off
        work.async { [weak self] in
            // On this worker, staging work is off from the attempt on (before the vault answers), until a later vault
            // result here says otherwise: a filing's read or a collection queued behind it touches nothing.
            if lowering { self?.workStored = "off" }
            let kept = Result { try client.setShows(level: level) }
            // The written level, on this worker before anything queued behind it (a collection) runs.
            if case .success(let stored) = kept { self?.workStored = stored }
            self?.queue.async {
                guard let self else { return }
                // Each write's effects applied in the order the worker made them (each posts here in that order). An
                // attempted lowering empties the tray whether its write succeeded, failed or its reply was lost (round
                // ten), superseded or not (round nine's item A); so a raise only ever starts from an empty tray. The level
                // that stands is the vault's: a successful write's, applied from the vault and never copied back to the
                // worker (round eight's second path), or, after a failure or a lost reply, the vault's read again.
                if lowering { self.dropAll() }
                switch kept {
                case .success(let stored): self.applyVault(stored)
                case .failure: self.refreshLevel()
                }
                then(kept)
            }
        }
    }

    /// The stored level is `stored` now. Lowered: every item dropped at this turn (their admissions still count until
    /// their life ends). Raised: the tray starts empty (nothing dropped comes back). On `queue`.
    public func gateChanged(stored: String?) {
        dispatchPrecondition(condition: .onQueue(queue))
        self.stored = stored
        if !isOn { dropAll() }
    }

    /// A level the vault's worker read or wrote, applied on the queue (`gateChanged`), not copied back to the worker.
    private func applyVault(_ stored: String) {
        applyingVault = true
        defer { applyingVault = false }
        gateChanged(stored: stored)
    }

    private func dropAll() {
        let dropped = items.keys.sorted()
        items = [:]
        onTray?(dropped.map { (id: $0, item: nil) })
    }

    // MARK: Filing

    /// `show.file`: the request `<id>` a filer published in `folder`. `then` on `queue`.
    public func file(id given: String, then: @escaping (Answer) -> Void) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard isOn else { return then(.refused(.off)) }
        guard WalletRequestFormat.isID(given) else { return then(.refused(.malformed)) }
        let id = given.lowercased()
        let (folder, verify, currentFacts, reviewed) = (folder, verify, currentFacts, reviewed)
        work.async { [weak self] in
            // The level judged again on the vault's worker, as the collector does (round eight): a filing queued behind a
            // lowering's write reads and removes nothing once it is written; its pair is its filer's to remove.
            guard let self, ShowGate.honoured(stored: self.workStored, reviewed: reviewed) != .off else {
                self?.queue.async { then(.refused(.off)) }
                return
            }
            let read = Self.read(folder: folder, id: id, verify: verify)
            let standing = (try? read.get()).map { _, stamp in Result { try currentFacts(stamp.session) } }
            self.queue.async {
                switch read {
                case .failure(let refusal): then(.refused(refusal))
                case .success(let (request, stamp)): then(self.admit(request, stamp: stamp, standing: standing))
                }
            }
        }
    }

    /// The published pair `<id>/` read once and removed, whatever comes of it; its stamp the host's `show` stamp for this
    /// id, of these bytes; its request decoded closed, its id and session the stamp's. Everything through the staging
    /// folder's own descriptor (`ShowStaging`): a staging folder that is a link, or isn't the user's alone, refuses the show
    /// and nothing in it or through it is read or removed. Blocking: on `work`.
    static func read(folder: URL, id: String, verify: ([ErrandStamp]) throws -> [Bool]) -> Result<(ShowRequest, ErrandStamp), Refusal> {
        let root: Int32
        switch ShowStaging.open(folder) {
        case .absent: return .failure(.malformed)
        case .untrusted: return .failure(.folder)
        case .opened(let fd): root = fd
        }
        defer { close(root) }
        // A real directory of this user's, not a link: anything else (nothing published under this id, a partial one
        // still being written) is no show, and nothing of it is touched.
        guard let published = ShowStaging.openFolder(root, id) else { return .failure(.malformed) }
        defer {
            close(published)
            ShowStaging.removePair(root: root, name: id, id: id)
        }
        // A request file past the bound is too large, said before it is read.
        if let request = ShowStaging.lstatAt(published, "\(id).json"), request.st_mode & S_IFMT == S_IFREG, request.st_size > ShowRequest.fileBytes {
            return .failure(.tooLarge)
        }
        guard let bytes = ShowStaging.bounded(published, "\(id).json", limit: ShowRequest.fileBytes),
              let sealed = ShowStaging.bounded(published, "\(id).seal", limit: PluginDesk.stampBytesAtMost),
              let stamp = try? JSONDecoder().decode(ErrandStamp.self, from: sealed) else { return .failure(.malformed) }
        guard stamp.digest == digest(bytes) else { return .failure(.notASession) }
        guard stamp.op == .show, stamp.errand?.lowercased() == id, let nonce = stamp.nonce, ErrandStamp.isNonce(nonce), stamp.at != nil,
              stamp.awake != nil else { return .failure(.notASession) }
        guard (try? verify([stamp])) == [true] else { return .failure(.notASession) }
        let decoded: ShowRequest
        do { decoded = try ShowRequest.decode(bytes) } catch ShowRequest.Refusal.tooLarge { return .failure(.tooLarge) } catch {
            return .failure(.malformed)
        }
        guard decoded.id == id, decoded.session == stamp.session.lowercased() else { return .failure(.malformed) }
        return .success((decoded, stamp))
    }

    /// The decoded show judged and, unless refused, held. On `queue`: the gate, freshness, the id unseen, the session as
    /// the host knows it now, the role and the caps are all judged at this one turn, and the id is consumed and the three
    /// caps debited with the admission at it.
    func admit(_ request: ShowRequest, stamp: ErrandStamp, standing: Result<ErrandStamp, Error>?) -> Answer {
        dispatchPrecondition(condition: .onQueue(queue))
        guard isOn else { return .refused(.off) }
        let awake = awakeNow()
        guard let made = stamp.awake, made >= startedAwake, awake - made >= -1, awake - made <= Self.stampLife else { return .refused(.notASession) }
        prune()
        guard consumed[request.id] == nil else { return .refused(.notASession) }
        let session = stamp.session.lowercased()
        switch standing {
        case .success(let facts)?:
            guard facts.session == session, abs(facts.startedAt - stamp.startedAt) < 0.001, facts.role == stamp.role, facts.project == stamp.project,
                  facts.isYours == stamp.isYours else { return .refused(.notASession) }
        case .failure?, nil:
            return .refused(.notASession)
        }
        guard let hosted = sessions().first(where: { $0.id.uuidString.lowercased() == session && $0.isLive }),
              abs(hosted.startedAt.timeIntervalSince1970 - stamp.startedAt) < 0.001 else { return .refused(.notASession) }
        guard request.created.timeIntervalSince(now()) <= PluginDesk.aheadAtMost else { return .refused(.malformed) }
        if ErrandPolicy.refusal(.uiShow, stamp: stamp) != nil { return .refused(.role) }
        let at = continuousNow()
        let recent = admitted.filter { at - $0.at < Self.life }
        guard recent.filter({ $0.session == session }).count < Self.perSession, recent.filter({ $0.project == stamp.project }).count < Self.perProject,
              recent.count < Self.perNode else { return .refused(.busy) }
        let place: String = {
            let root = stamp.role == .user ? hosted.cwd : (projectRoot(stamp.project) ?? hosted.cwd)
            let name = (root as NSString).lastPathComponent
            return name.isEmpty ? root : name
        }()
        let item = ShowItem(request: request, from: .init(session: session, name: PluginDesk.asker(hosted), role: stamp.role, project: stamp.project, place: place),
                            shownAt: now(), admitted: at)
        consumed[request.id] = awake
        admitted.append(Admitted(at: at, session: session, project: stamp.project))
        items[item.id] = item
        onTray?([(id: item.id, item: item)])
        return .shown
    }

    // MARK: The user's

    /// `show.dismiss`: the item gone for every page. Its admission still counts until its life ends; nobody is told.
    /// Whether it was held. On `queue`.
    @discardableResult
    public func dismiss(_ id: String) -> Bool {
        dispatchPrecondition(condition: .onQueue(queue))
        guard items.removeValue(forKey: id) != nil else { return false }
        onTray?([(id: id, item: nil)])
        return true
    }

    // MARK: The clock

    /// Items past their life ended, admissions and taken ids past their windows forgotten, and the folder's orphans
    /// collected. On `queue`, at each of the engine's sweeps.
    public func sweep() {
        dispatchPrecondition(condition: .onQueue(queue))
        let at = continuousNow()
        let ended = items.values.filter { at - $0.admitted >= Self.life }.map(\.id).sorted()
        for id in ended { items[id] = nil }
        if !ended.isEmpty { onTray?(ended.map { (id: $0, item: nil) }) }
        prune()
        // Nothing of the folder while off: an unreviewed build, or a level off, never looks in it.
        if isOn { collect() }
    }

    private func prune() {
        let at = continuousNow(), awake = awakeNow()
        admitted.removeAll { at - $0.at >= Self.life }
        consumed = consumed.filter { awake - $0.value <= Self.consumedKept }
    }

    /// The orphans of `shows/` removed, each entry first seen `orphanAge` ago (its stamp is dead by then). Only while
    /// shows are on (`sweep`): an unreviewed build, or one whose level is off, never looks in the folder. Through the
    /// staging folder's own descriptor (`ShowStaging`): one that is a link or isn't the user's alone is left as it is, and
    /// said once. Only the two forms of name (`<uuid>`, `.<uuid>.partial`), only a directory of this user's (opened through
    /// that descriptor without following a link), only its two files and their temporary names, then the directory; never
    /// recursive. Whatever else is there is left, and said once.
    func collect() {
        let (folder, note, clock, reviewed) = (folder, note, continuousNow, reviewed)
        work.async { [weak self] in
            guard let self else { return }
            // The level judged again here, on the vault's worker, in the order of its writes: a lowering written before
            // this turn stops this collection whole; one written after it waits until it is done.
            guard ShowGate.honoured(stored: self.workStored, reviewed: reviewed) != .off else { return }
            let root: Int32
            switch ShowStaging.open(folder) {
            case .absent:
                self.sighted = [:]
                return
            case .untrusted:
                if !self.toldUntrusted { note("shows: \(ShowStaging.untrustedWords); nothing in it is touched") }
                self.toldUntrusted = true
                return
            case .opened(let fd): root = fd
            }
            defer { close(root) }
            self.toldUntrusted = false
            let names = ShowStaging.names(root) ?? []
            let now = clock()
            var seen: Set<String> = []
            for name in names {
                guard let id = Self.pairID(name), let info = ShowStaging.lstatAt(root, name), info.st_mode & S_IFMT == S_IFDIR,
                      info.st_uid == geteuid() else { continue }
                seen.insert(name)
                let first = self.sighted[name] ?? now
                self.sighted[name] = first
                guard now - first >= Self.orphanAge else { continue }
                if ShowStaging.removePair(root: root, name: name, id: id) {
                    self.sighted[name] = nil
                } else if self.told.insert(name).inserted {
                    note("shows: \(ConfigSeal.inert(name, limit: 60)) holds more than a show's two files; left as it is")
                }
            }
            self.sighted = self.sighted.filter { seen.contains($0.key) }
            self.told = self.told.intersection(seen)
        }
    }

    /// The request id an entry of `shows/` names: `<uuid>` (published) or `.<uuid>.partial` (being written); nil for any
    /// other name.
    static func pairID(_ name: String) -> String? {
        var id = name
        if id.hasPrefix("."), id.hasSuffix(".partial") { id = String(id.dropFirst().dropLast(".partial".count)) }
        guard WalletRequestFormat.isID(id), id == id.lowercased() else { return nil }
        return id
    }
}
