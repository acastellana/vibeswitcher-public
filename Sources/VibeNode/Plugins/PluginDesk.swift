import Foundation
import VibeCore

/// A request an agent's command filed for a plugin and the session host stamped (`WalletStamp`): what the one reader
/// (`PluginDesk.stamped`) gives a plugin.
public protocol StampedAsk: Sendable {
    /// Its id, also its file's name.
    var id: String { get }
    /// The asking session's id, lower case, as the host placed the filing process.
    var session: String { get }
    /// When it was filed, by the filing process's clock.
    var created: Date { get }
}

/// What a plugin gets of the engine (the definition's "What stays the core's"): its stamped requests through one reader
/// that holds rule 1 itself, its cards (drawn after the core's checks), the sessions the host runs, starting a session,
/// telling an asker, the clock. Nothing else of the engine: no card store, no host link, no files of its own beyond its
/// folder's (`PluginLintTests`). Everything on the engine's queue unless it says otherwise.
public struct PluginDesk {
    private unowned let runtime: PluginRuntime
    /// The runtime again, held weakly: what a plugin's program answers late (after the engine and its runtime went, a
    /// test's) is dropped.
    private weak var alive: PluginRuntime?
    public let plugin: FeaturePlugin
    /// The node's root, the log and the queues: the desk's own, so a late callback reaching them touches no engine.
    public let root: URL
    public let note: (String) -> Void
    /// The engine's queue, and the plugins' own for reading files (one step at a time).
    public let queue: DispatchQueue
    public let work: DispatchQueue

    init(runtime: PluginRuntime, plugin: FeaturePlugin) {
        self.runtime = runtime
        self.alive = runtime
        self.plugin = plugin
        (root, note, queue, work) = (runtime.root, runtime.note, runtime.queue, runtime.work)
    }

    /// Runs `body` on the engine's queue while the engine lives, holding it for the body's length; nothing once it has
    /// gone. The only way back to the engine's queue for anything that ran elsewhere (a plugin's work, a program's
    /// answer, the host's spawn): the desk holds the runtime unowned, so a block reaching it after the runtime went would
    /// trap.
    public func later(_ body: @escaping () -> Void) {
        queue.async { [weak alive] in
            guard let held = alive else { return }
            withExtendedLifetime(held) { body() }
        }
    }

    var id: String { plugin.info.id }
    /// The plugins' clock (a test's own).
    public var now: Date { runtime.now() }
    /// A scratch node's (a test's): what its sessions get keeps to its root.
    public var isScratch: Bool { runtime.isScratch }
    /// The root what its sessions get as `VIBESWITCHER_HOME` names, as the node's other sessions get it
    /// (`NodeFolders.sessionRoot`): a scratch node's, and the user's node's on the Mac; nil for Linux's user's node.
    public var sessionRoot: String? { runtime.sessionRoot }

    /// This plugin's settings as the user set them, by name (none set: its default).
    public var settings: [String: String] {
        Dictionary(uniqueKeysWithValues: plugin.info.settings.map { ($0.key, runtime.setting(id, $0.key) ?? $0.defaultValue) })
    }

    /// Where a page for the person's browser gets its listening socket (the session host's, held as the web's).
    public var bind: WebBind { runtime.webBind }

    /// The engine's clock, or one of the plugins' own on the engine's queue (a test's engine has none).
    public var clock: NodeClock { runtime.pagesClock }

    /// Where this plugin's command files requests (`PluginInfo.folder` under the root), when it does.
    public var folder: URL? { plugin.info.folder.map { root.appendingPathComponent($0, isDirectory: true) } }

    // MARK: Sessions

    /// Whether the host's list is known (its welcome came, and the link holds).
    public var connected: Bool { runtime.connected }

    /// The live sessions the user opened (`opened`), by lower-case id.
    public var live: [String: HostSession] {
        Dictionary(runtime.sessions.filter(opened).map { ($0.id.uuidString.lowercased(), $0) }) { first, _ in first }
    }

    /// The session the host lists with `id`, live or ended.
    public func session(_ id: UUID) -> HostSession? { runtime.sessions.first { $0.id == id } }

    /// Whether `session` may ask (rule 1: a live session the user opened): live, and not a team's worker or verifier as
    /// the vault's roster says (the host's record, not a label anyone can give a session).
    public func opened(_ session: HostSession) -> Bool {
        session.isLive && !runtime.isTeam(session.id.uuidString.lowercased())
    }

    /// Looks at the plugins again (one look at a time), then `done`.
    public func lookAgain(done: @escaping () -> Void) { runtime.look(done: done) }

    /// The host's id of a session the node names `local:<uuid>` (`NodeIds.session(host:)`); nil for any other.
    public static func hostSession(_ id: String) -> UUID? {
        let prefix = "\(NodeIds.node):"
        return id.hasPrefix(prefix) ? UUID(uuidString: String(id.dropFirst(prefix.count))) : nil
    }

    /// A session's name as the node lists it; a Run-card shell's name is an agent's (`Shell: <its --label>`), marked so.
    public static func asker(_ session: HostSession) -> String {
        if session.label.isEmpty { return "session \(session.tty)" }
        return ShellTidy.opened(session) ? "a shell an agent asked for, named by it \u{201C}\(session.label)\u{201D}" : session.label
    }

    // MARK: The one reader (rule 1)

    /// The requests in this plugin's folder that the session host stamped for a live session the user opened, decoded by
    /// `decode` only once the desk has checked them: each `<id>.json` and its `<id>.seal` read here (no link followed, a
    /// regular file, bounded), the stamp's digest of those very bytes, the stamp the host's own (the vault's
    /// `verifyWallet`, asked once a stamp), its session live and the user's (`opened`); then decoded, its id its file's
    /// name and its session the stamp's, filed no more than `aheadAtMost` past the clock. A request from a session that
    /// ended is never decoded. Read on `work`; `then` on the engine's queue with them, oldest first.
    public func stamped<Ask: StampedAsk>(_ decode: @escaping @Sendable (Data) throws -> Ask, removeSettled: Bool = false,
                                         then: @escaping ([Ask]) -> Void) {
        guard let folder, let vault = runtime.vault else { return then([]) }
        let live = Set(runtime.sessions.filter(\.isLive).map { $0.id.uuidString.lowercased() })
        let state = runtime.readState(id)
        let settled = removeSettled ? state.settled : []
        // The requests with an open card: examined at every look, so a look that reads part of a full folder never
        // misses one (a plugin takes a carded request missing from a look as gone: ShellPlugin closes its card).
        let open = Set(runtime.carded(id).filter { card(request: $0)?.isOpen == true })
        let (now, note, id, title) = (now, note, id, plugin.info.title)
        let desk = self
        work.async {
            // The team's sessions, from the vault's roster: unknown (it didn't answer), nothing is given this look.
            let team = (try? vault.roster()).map { Set($0.filter { $0.role != .lead }.map { $0.session.lowercased() }) }
            let found = team.map { team in
                Self.read(folder: folder, decode: decode, trusted: state.trusted, vault: vault, opened: live.subtracting(team), drawn: state.drawn,
                          settled: settled, resume: state.resume, always: open, now: now, plugin: id, note: note)
            }
            if team == nil { note("\(id) requests: the vault's roster didn't answer, so no session's request is read this time") }
            // Back through `later`: the runtime isn't held across the read, and a read it outlived gives nothing.
            desk.later {
                guard let found else {
                    if let team { desk.runtime.read(id, team: team, trusted: desk.runtime.readState(id).trusted, resume: state.resume, stamps: []) }
                    return then([])
                }
                desk.runtime.read(id, team: team, trusted: found.trusted, resume: found.resume, stamps: found.requests.map { entry in
                    (PluginKey(plugin: id, request: entry.ask.id).name,
                     PluginStamp(digest: entry.stamp.digest, session: entry.stamp.session.lowercased(), created: entry.ask.created))
                })
                // A request removed though the host stamped it for a session that may ask: its asker hears why, once
                // (its files are gone, so it isn't read again).
                for rejected in found.rejected {
                    guard let session = UUID(uuidString: rejected.session) else { continue }
                    desk.runtime.tell("[VibeSwitcher] Your \(title) request \(rejected.id) wasn't shown: \(rejected.why). Its files were removed and nothing was done.",
                                      from: .system("from VibeSwitcher"), session: session) { _ in }
                }
                then(found.requests.map(\.ask))
            }
        }
    }

    /// A request dated this far ahead of the server's clock isn't given (its life would run late).
    public static let aheadAtMost: TimeInterval = 120
    /// A request file at most (the wallet format's own limit), and its stamp.
    static let requestBytesAtMost = 64 * 1024
    static let stampBytesAtMost = 4 * 1024
    /// The most requests read a look, and stamps asked of the vault at once (a folder flooded with pairs can't push the
    /// vault's question past its frame, nor hide the others' requests for long).
    static let readAtMost = 64
    static let verifyBatch = 16
    /// The most pairs a look opens, whoever's they are (`read`): past a folder's worth of pairs no session that may ask
    /// filed, in one look; a flood beyond it is worked through over the looks that follow, each starting where the last
    /// stopped. The lines a look logs of removals by name, the rest counted in one.
    static let examineAtMost = 2 * readAtMost
    static let removedNamedAtMost = 8

    /// A regular file's bytes, no link followed, `limit` at most; nil otherwise.
    static func bounded(_ file: URL, limit: Int) -> Data? {
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit,
              let data = try? handle.read(upToCount: limit + 1), data.count <= limit else { return nil }
        return data
    }

    /// Why a filed pair isn't one: a request and its stamp (`pair`).
    enum PairFailure: Error, Equatable, CustomStringConvertible {
        /// No regular file of its size, no stamp beside it, or a stamp that doesn't read as its form.
        case notAPair
        /// The stamp's digest isn't of the request's bytes.
        case otherBytes
        var description: String {
            switch self {
            case .notAPair: return "not a regular file of its size with a stamp beside it"
            case .otherBytes: return "its stamp is for other bytes"
            }
        }
    }

    /// The one bounded reading of a filed request and its stamp (`<id>.json`, `<id>.seal` in `folder`), whatever the
    /// stamp's form (a plugin's `WalletStamp`, an errand's `ErrandStamp`): each a regular file read with no link followed,
    /// bounded, the stamp decoded as `Stamp`, and its digest the SHA-256 of those very bytes. Whether the stamp is the
    /// host's is the caller's to ask (its vault's verify for that form).
    /// `limit`: the request's bytes at most; `digest`: what the stamp's digest is of those bytes (SHA-256 of them).
    static func pair<Stamp: FiledStamp>(folder: URL, id: String, as _: Stamp.Type, limit: Int = requestBytesAtMost,
                                        digest: (Data) -> String = WalletStamp.digest) -> Result<(bytes: Data, stamp: Stamp), PairFailure> {
        guard let bytes = bounded(folder.appendingPathComponent("\(id).json"), limit: limit),
              let sealed = bounded(folder.appendingPathComponent("\(id).seal"), limit: stampBytesAtMost),
              let stamp = try? JSONDecoder().decode(Stamp.self, from: sealed) else { return .failure(.notAPair) }
        guard stamp.digest == digest(bytes) else { return .failure(.otherBytes) }
        return .success((bytes, stamp))
    }

    /// A request the reader gave, with the stamp it came with.
    struct Read<Ask> {
        var ask: Ask
        var stamp: WalletStamp
    }

    /// A request the reader removed although its stamp is the host's, for an asker that may ask (it didn't decode, or
    /// its id or session isn't its file's and stamp's): who is told why (`stamped`).
    struct Rejected: Equatable {
        var id: String
        var session: String
        var why: String
    }

    /// What one look of the reader found: the requests given; the stamps it trusts (the vault's word, kept between looks
    /// for the pairs still in the folder); where the next look starts (nil: from the first name); who is told of a
    /// request removed (`Rejected`); how many pairs it opened (`examineAtMost` at most).
    struct Found<Ask> {
        var requests: [Read<Ask>]
        var trusted: [String: WalletStamp]
        var resume: String?
        var rejected: [Rejected]
        var examined: Int
    }

    /// The reader itself. `drawn`: the digest each of this plugin's cards was drawn from (`PluginKey.name`): an id whose
    /// bytes changed since is dropped, said. A pair that can't be a request (no stamp, other bytes, not the host's stamp,
    /// or the host's but not decoding as one) is removed, and so is a request settled (`settled`, `PluginKey.name`s: an
    /// external plugin's, whose files have no use once settled), unread. Blocks: on the plugins' `work`.
    ///
    /// Bounded whatever the folder holds: a look opens `examineAtMost` pairs at most, starting from `resume` (where the
    /// last look stopped) and going round; `readAtMost` of them at most are of sessions that may ask (`opened`), so the
    /// decoder's share is bounded too. A pair whose host's stamp (`given`, verified at an earlier look) names a session
    /// that may not ask (one that ended, a team's) isn't opened again while that holds: however many of them lie in the
    /// folder, a live session's request is read at the next look that reaches its name, never starved behind them. A
    /// forged pair is verified like any other, whatever session it names, and removed; the lines a look logs are bounded.
    /// `always`: the requests with an open card, examined first at every look beyond those bounds (a plugin takes a carded
    /// request missing from a look as gone), as many as there are open cards.
    static func read<Ask: StampedAsk>(folder: URL, decode: (Data) throws -> Ask, trusted given: [String: WalletStamp], vault: LeadVault,
                                      opened: Set<String>, drawn: [String: String] = [:], settled: Set<String> = [], resume: String? = nil,
                                      always: Set<String> = [], now: Date, plugin: String, note: (String) -> Void) -> Found<Ask> {
        let say = { (text: String) in ConfigSeal.inert(text, limit: 120) }
        var removed = 0
        // A removal said by name the first `removedNamedAtMost` times a look, then counted.
        func removing(_ what: String, _ why: String) {
            removed += 1
            if removed <= removedNamedAtMost { note("\(plugin) request not shown: \(what): \(why); removed") }
        }
        let drop = { (id: String) in
            for name in ["\(id).json", "\(id).seal"] { unlink(folder.appendingPathComponent(name).path) }
        }
        let all = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.sorted()
        // The requests with an open card first, whatever the bounds; then from where the last look stopped, round to it.
        let first = all.filter { always.contains(String($0.dropLast(5))) }
        let rest = all.filter { !always.contains(String($0.dropLast(5))) }
        let split = resume.map { mark in rest.firstIndex { $0 >= mark } ?? rest.endIndex } ?? rest.startIndex
        var filed: [(id: String, bytes: Data, stamp: WalletStamp)] = []
        var (examined, asking) = (0, 0)
        var stopped: String?
        for (index, name) in (first + rest[split...] + rest[..<split]).enumerated() {
            guard index < first.count || (examined < examineAtMost && asking < readAtMost) else {
                stopped = name
                note("\(plugin) requests: more in the folder than a look reads: the rest at a later look")
                break
            }
            let id = String(name.dropLast(5))
            guard WalletRequestFormat.isID(id) else {
                examined += 1
                unlink(folder.appendingPathComponent(name).path)
                removing(say(name), "not a request's name")
                continue
            }
            // Settled: nothing more is done for it, so its files go unread.
            if settled.contains("\(plugin):\(id)") {
                drop(id)
                continue
            }
            // The host's stamp, verified before, for a session that may not ask: not opened while it may not.
            if let known = given[id], !opened.contains(known.session.lowercased()) { continue }
            examined += 1
            let bytes: Data, stamp: WalletStamp
            switch pair(folder: folder, id: id, as: WalletStamp.self) {
            case .failure(let failure):
                drop(id)
                removing(id, "\(failure)")
                continue
            case .success(let read): (bytes, stamp) = (read.bytes, read.stamp)
            }
            if let was = drawn["\(plugin):\(id)"], was != stamp.digest {
                note("\(plugin) request not shown: \(id): its bytes changed under its id since its card was drawn")
                continue
            }
            if opened.contains(stamp.session.lowercased()) { asking += 1 }
            filed.append((id, bytes, stamp))
        }
        // The vault's word kept for the pairs still filed, unless the one opened now has another stamp.
        let present = Set(all.map { String($0.dropLast(5)) })
        let opens = Dictionary(filed.map { ($0.id, $0.stamp) }) { first, _ in first }
        var trusted = given.filter { key, stamp in present.contains(key) && opens[key].map { $0 == stamp } != false }
        let unasked = filed.filter { trusted[$0.id] != $0.stamp }
        var elsewhere = 0
        for start in stride(from: 0, to: unasked.count, by: verifyBatch) {
            let batch = Array(unasked[start..<min(start + verifyBatch, unasked.count)])
            do {
                let valid = try vault.verifyWallet(batch.map(\.stamp))
                for (entry, ok) in zip(batch, valid) {
                    if ok {
                        trusted[entry.id] = entry.stamp
                        if !opened.contains(entry.stamp.session.lowercased()) { elsewhere += 1 }
                    } else {
                        trusted[entry.id] = nil
                        drop(entry.id)
                        removing(entry.id, "its stamp isn't the session host's")
                    }
                }
            } catch {
                note("\(plugin) requests: \(batch.count) stamp(s) weren't checked: \(error)")
            }
        }
        // Rule 1 before any decoder: a live session the user opened. The others, once each.
        if elsewhere > 0 {
            note("\(plugin) requests: \(elsewhere) of sessions that aren't live ones the user opened: not shown, and not read again while so")
        }
        var found: [Read<Ask>] = []
        var rejected: [Rejected] = []
        for entry in filed where trusted[entry.id] == entry.stamp && opened.contains(entry.stamp.session.lowercased()) {
            let session = entry.stamp.session.lowercased()
            let request: Ask
            do { request = try decode(entry.bytes) } catch {
                let why = say("\(error)")
                drop(entry.id)
                trusted[entry.id] = nil
                removing(entry.id, why)
                rejected.append(Rejected(id: entry.id, session: session, why: "it didn't read as a request (\(why))"))
                continue
            }
            guard request.id == entry.id, request.session == session else {
                drop(entry.id)
                trusted[entry.id] = nil
                removing(entry.id, "its id or session isn't its file's and stamp's")
                rejected.append(Rejected(id: entry.id, session: session, why: "its id or session isn't its file's and stamp's"))
                continue
            }
            guard request.created.timeIntervalSince(now) <= aheadAtMost else {
                note("\(plugin) request not shown: \(request.id): filed for \(request.created), ahead of this clock")
                continue
            }
            found.append(Read(ask: request, stamp: entry.stamp))
        }
        if removed > removedNamedAtMost { note("\(plugin) requests: \(removed - removedNamedAtMost) more removed this look") }
        return Found(requests: found.sorted { ($0.ask.created, $0.ask.id) < ($1.ask.created, $1.ask.id) }, trusted: trusted, resume: stopped,
                     rejected: rejected, examined: examined)
    }

    // MARK: Cards

    /// This plugin's card for request `request`, when one was drawn.
    public func card(request: String) -> CardStore.Card? {
        runtime.card(PluginKey(plugin: id, request: request))
    }

    /// Draws `shown` as a new open card in `root` (the folder it's about), filed `at`. Refused, with why, when the plugin
    /// isn't on (a look that hopped queues after a withdrawal), when the core's checks refuse the card
    /// (`PluginCard.refusal`), when it has no expiry or one past the plugin's declared life (rule 4), when its asker isn't
    /// a live session the user opened, when it isn't this plugin's, already has a card, or was settled (answered,
    /// withdrawn, expired: never drawn again). Its context is cut (`PluginCard.drawn`).
    @discardableResult
    public func draw(_ shown: PluginCard, root: String, at: Date) -> Result<CardStore.Card, PluginRefusal> {
        guard runtime.registry.isOn(id) else { return .failure(PluginRefusal("\(plugin.info.title) is off")) }
        guard runtime.knowsSettled else { return .failure(PluginRefusal("the vault hasn't said which requests are settled yet")) }
        guard shown.plugin == id else { return .failure(PluginRefusal("a card of another plugin")) }
        let key = PluginKey(plugin: id, request: shown.request)
        // The asking session, its name and the time filed are the stamped request's, never the plugin's word.
        guard let stamp = runtime.stamp(key.name), let session = UUID(uuidString: stamp.session),
              let asker = runtime.sessions.first(where: { $0.id == session }), opened(asker) else {
            return .failure(PluginRefusal("no stamped request \(shown.request) of a live session the user opened"))
        }
        var card = shown
        card.session = NodeIds.session(host: session)
        card.asker = Self.asker(asker)
        if let why = card.refusal { return .failure(PluginRefusal(why)) }
        guard let expires = card.expiresAt, expires > stamp.created, expires.timeIntervalSince(stamp.created) <= plugin.info.life + 1 else {
            return .failure(PluginRefusal("its expiry isn't within \(plugin.info.title)'s declared life (\(Int(plugin.info.life / 60)) minutes) of its filing"))
        }
        // Expired already: never drawn (the review of 6e91f053, L2).
        guard expires > now else { return .failure(PluginRefusal("request \(shown.request) expired before it was drawn")) }
        guard !runtime.hasCard(key) else { return .failure(PluginRefusal("request \(shown.request) has a card already")) }
        guard !runtime.isSettled(key.name) else { return .failure(PluginRefusal("request \(shown.request) was settled already")) }
        // A request a server before this one drew (kept across its restart or a switch) keeps its card's id.
        let kept = runtime.cards.adopt(plugin: id, request: shown.request, now: now)
        var made = CardStore.Card(id: kept?.id ?? NodeIds.card(), root: root, kind: .plugin, at: stamp.created)
        made.plugin = card.drawn
        runtime.drew(made, key: key, digest: stamp.digest)
        return .success(made)
    }

    /// Changes this plugin's card for `request` (its state, its outcome; `closed` closes it, and settles the request):
    /// nothing when there's none. The request it shows can't change: what was shown is what is answered.
    public func change(request: String, state: String, outcome: String?, closed: String? = nil) {
        guard var card = card(request: request), var shown = card.plugin else { return }
        // An answered card never waits again: an answer is taken once.
        if state == PluginCard.waitingState && !shown.isWaiting { return }
        guard shown.state != state || shown.outcome != outcome || (closed != nil && card.isOpen) else { return }
        shown.state = state
        shown.outcome = outcome
        card.plugin = shown
        if let closed, card.isOpen {
            card.closed = closed
            settle(request)
        }
        runtime.put(card)
    }

    /// Forgets the card of `request` (its request is gone): an open one closes, saying `closed`; the request is settled.
    public func forget(request: String, closed: String) {
        let key = PluginKey(plugin: id, request: request)
        settle(request)
        runtime.forget(key, closed: closed)
    }

    /// Whether `request` was settled (here or by a server before this one): it won't be drawn, so it isn't asked about.
    public func isSettled(_ request: String) -> Bool { runtime.isSettled(PluginKey(plugin: id, request: request).name) }

    /// Withdraws every open card of this plugin, telling their askers (its program broke the protocol, say).
    /// Every open card of this plugin's withdrawn, its askers told: `ended`, its program ended (why), else turned off.
    public func withdrawAll(ended: String? = nil) { runtime.withdraw(plugin, ended: ended) }

    /// `request` is settled (it got no card, or its card closed): never drawn again, this server's or the next's
    /// (kept in the vault).
    public func settle(_ request: String) { runtime.settle([PluginKey(plugin: id, request: request).name]) }

    /// Removes request `request`'s files (`<request>.json`, `<request>.seal`) from this plugin's folder, on `work`: once
    /// nothing more is done for it (settled, expired), so the folder holds only what may still be asked about.
    public func removeFiles(_ request: String) {
        guard let folder, WalletRequestFormat.isID(request) else { return }
        work.async {
            for name in ["\(request).json", "\(request).seal"] { unlink(folder.appendingPathComponent(name).path) }
        }
    }

    /// The requests this plugin has cards for.
    public var carded: [String] { runtime.carded(id) }

    // MARK: Telling

    /// Tells request `request`'s asker `text` as a message from `from` (VibeSwitcher's words: "from New Shell"): the
    /// session its stamp names, never one a plugin says. `then` with how it went (`.ended` when there's no such request).
    public func tell(_ text: String, from: String, request: String, then: @escaping (SessionDelivery) -> Void) {
        guard let stamp = runtime.stamp(PluginKey(plugin: id, request: request).name), let session = UUID(uuidString: stamp.session) else {
            return then(.ended)
        }
        runtime.tell(text, from: .system(from), session: session, then: then)
    }

    /// Tells `session` `text` from VibeSwitcher until it reached it or the session is gone, even while the plugin is off
    /// (a withdrawal's words, a started shell that won't be followed): retried at each plugins' look.
    public func tellSurely(_ text: String, session: UUID) { runtime.tellSurely(text, session: session, key: "\(id):\(UUID().uuidString)") }

    /// What an asker is told when its card was withdrawn while an answer was acting on it.
    public func withdrawnWhileAnsweredText(_ card: PluginCard) -> String {
        "[VibeSwitcher] Your \(card.noun) \(card.request) was being answered when the user turned \(plugin.info.title) off on this node: "
            + "what the answer started may still run, but you won't hear more of it from VibeSwitcher."
    }

    /// What an asker is told when its card was withdrawn because the plugin's program ended (`why`).
    public func endedText(_ card: PluginCard, why: String) -> String {
        "[VibeSwitcher] Your \(card.noun) \(card.request) was withdrawn: \(plugin.info.title)'s program ended (\(why)), "
            + "so nothing more will be done for it. Don't file it again unless the user turns \(plugin.info.title) off and on."
    }

    /// What an asker is told when its card was withdrawn: the user turned the plugin off.
    public func withdrawnText(_ card: PluginCard) -> String {
        "[VibeSwitcher] Your \(card.noun) \(card.request) was withdrawn: the user turned \(plugin.info.title) off on this node, "
            + "so nothing was done and nothing will be. Don't file it again unless the user turns it back on."
    }
}

/// A stamp a filer writes beside its request (`PluginDesk.pair`): the digest of the request's bytes it covers.
protocol FiledStamp: Decodable {
    var digest: String { get }
}

extension WalletStamp: FiledStamp {}
extension ErrandStamp: FiledStamp {}

/// A request as the reader gave it: its stamp's digest and session, and when it was filed.
struct PluginStamp: Equatable {
    var digest: String
    var session: String
    var created: Date
}

/// What a plugin's `perform` may do for the card it answers, and nothing else: start a session (the host's spawn).
public struct PluginAct {
    let start: (SpawnRequest, @escaping (Result<HostSession, HostLink.Failure>) -> Void) -> Void
    let page: (PluginPage.Spec, @escaping (Data, @escaping (Bool) -> Void) -> Void, @escaping (Bool) -> Void, @escaping (Result<Void, PluginRefusal>) -> Void) -> Void

    /// Starts a session through the host; `then` with it, off the engine's queue.
    public func spawn(_ request: SpawnRequest, then: @escaping (Result<HostSession, HostLink.Failure>) -> Void) { start(request, then) }

    /// Serves `spec` once (`PluginPage`): `take` hears each answer's bytes (true: taken), `ended` whether one was taken
    /// when the page stops; `then` with whether it opened, or why not (one page at a time on a node; only an acting
    /// answer opens one). The plugin never sees the page's address: the core prints it in the answering terminal's
    /// reply itself (the review of 6e91f053, L1). Callbacks on the engine's queue.
    public func openPage(_ spec: PluginPage.Spec, take: @escaping (Data, @escaping (Bool) -> Void) -> Void, ended: @escaping (Bool) -> Void,
                         then: @escaping (Result<Void, PluginRefusal>) -> Void) { page(spec, take, ended, then) }
}

/// A plugin's card, by its request.
struct PluginKey: Hashable {
    var plugin: String
    var request: String
    /// As the vault keeps a settled one: `<plugin>:<id>`.
    var name: String { "\(plugin):\(request)" }
}

public struct PluginRefusal: Error, Equatable, CustomStringConvertible {
    public var description: String
    public init(_ description: String) { self.description = description }
}
