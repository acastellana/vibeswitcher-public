import Foundation
import VibeCore

/// What a page may do beyond reading, and which pages the node admits at all, as the host's vault keeps it
/// (`LeadVaultV2.PageActs`; the web UI design's step 2, "Acting from the page", and its security reviews):
///
/// - **Page tokens.** A page is admitted only on a token the vault knows (`admits`): the node issued it when a pairing
///   code was taken (`issued`). The token file any process of the user's writes is no authority; a host restart, whose
///   vault starts over, needs every page paired again.
/// - **Confirmed pairings.** A page that took a code shows a short phrase; `vibeswitcher web` shows the same phrase and
///   the user confirms it with the typed code (`web.confirm`, the user's voice). Only then is the page given its pairing
///   secret (once, on its open connection: the `paired` message), which it keeps in its memory only: the vault holds the
///   SHA-256 of the token with it (`key`), never either. A confirmed pairing watches the hosted terminals (`watches`) at
///   every level and acts (`acts`) while the level is above off; it lives `life` at most (its token's end if sooner). A
///   reload loses the secret: the page reads and drafts until it is paired again.
/// - **The level** (`web_acts`): `off`, `confirm` (each acting request passes a passkey: `PageVoice`; refused to set
///   until it exists), `trust` (no check per request).
/// - **How long a pairing lasts** (`web_pairing`): `off`, the default, as above; or `lasting`, where a page confirmed
///   while lasting keeps a key (`keepLasting`, `LastingPairing`) whose proof pairs it again at each load with no terminal
///   step (`confirmed(lasting:)`: until its token's end, not `life`), until a revoke, web_pairing off or web_acts off takes every key.
///
/// Only the loopback page's gate acts or watches (`WebAccess.acting`); the tailnet's gate asks this for its tokens
/// alone (scope `tailnet:<login>`, `WebAccess.bindsLogin`).
///
/// What it says comes from its cache of the vault (no host call on the server's queue: a stalled host never holds a
/// page's auth or request): loaded at each welcome and on a timer (`refreshLater`), and written through by this server,
/// the vault's only writer of it. The vault's calls go in order (one serial queue), each answer applied in that order.
/// It is judged at each request.
///
/// **A lowering stays lowered** (the switch-on review). Only a terminal's raise of the level, once the vault answered
/// it with that level, raises the cache (`set`). Every other answer of the vault's, a refresh's included, only lowers
/// it or leaves it (`apply`): the level the lower of the two, a pairing or page token kept only while both have it. A
/// lowering counts in the cache first, under `lock` (what `acts` reads), and the terminal is told it's lowered only once
/// the vault kept it; terminals' `set`s run one at a time. What this does not promise: a lowering the vault never kept
/// (refused, or no answer: `Unsaved`, said so to the terminal) holds only until this server restarts, whose first load
/// takes the vault's level again.
public final class ActingPages: @unchecked Sendable {
    /// The longest a confirmed pairing lives: then pair again.
    public static let life: TimeInterval = 12 * 60 * 60
    /// The levels, lowest first.
    public static let levels = LeadVaultV2.pageActsLevels
    /// Whether `confirm`'s per-request check (a passkey) exists yet: until it does, `confirm` can't be set.
    public static let confirmBuilt = true

    private let vault: LeadVaultV2Client?
    private let note: (String) -> Void
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    /// The vault's calls, in order, off every server queue.
    private let writes = DispatchQueue(label: "vibeswitcher.acting-pages")
    private var cache: LeadVaultV2.PageActs? {
        // Every page token the vault has held while this server ran (by digest, under `lock` as `cache` is).
        didSet {
            // Bounded (the security review's N7): past `heldAtMost`, only the tokens the vault holds now are kept.
            if held.count > Self.heldAtMost { held.removeAll() }
            for key in (cache?.pages ?? [:]).keys { if let colon = key.lastIndex(of: ":") { held.insert(String(key[key.index(after: colon)...])) } }
        }
    }
    /// The digests of the page tokens the vault held at any time while this server ran (`forgot`).
    private var held: Set<String> = []
    static let heldAtMost = 4096
    /// When the session host, and with it the vault, last started (its welcome's), for `forgot`.
    private var hostStart: Date?
    /// Counts this server's own changes to the cache (each made at once, its write queued under `lock` with it): an
    /// answer to a call queued before one keeps no pairing or token the cache lacks, nor drops one it has.
    private var generation = 0
    /// Whether the cache holds the vault's state: its first answer (taken whole), or a lowering made before it came
    /// (from then on answers only lower; a page token or pairing that lowering found missing stays missing).
    private var loaded = false
    /// Terminals' `set`s, one at a time.
    private let terminal = NSLock()
    /// Bumped by every change that takes the lasting keys (a revoke, web_pairing off, web_acts off), under `lock`: a key the vault kept
    /// across one is dropped again (`keepLasting`).
    private var lastingEpoch = 0
    /// Whether the cache's mode and lasting keys are the vault's: set by its first answer. Until then a key is neither
    /// known nor unknown (`lasting(id:origin:)` says `notYet`), whatever lowering came first.
    private var lastingAnswered = false
    /// Whether the vault has answered this server yet (its keys and mode known here).
    public var vaultAnswered: Bool { lock.withLock { lastingAnswered } }
    /// The lasting browser's pairings on this server: each pairing (its `key`) a lasting key's proof made
    /// (`confirmed(provenBy:)`), or whose connection had its key kept (`keepLasting(keptBy:)`), with that key's id. While
    /// typing is on by a lasting pairing alone, only these type (`typesNow`). In this process's memory only: a page with
    /// a key proves it at every connection, so a restarted node marks its pairing again. Under `lock`, each one's pairing
    /// and key still in the cache.
    private var proven: [String: String] = [:]
    /// Whether the vault's last answer said it keeps lasting pairings (the mode lasting, or a key): `web --revoke` drops
    /// them there and checks it (`mayKeepLasting`), whatever this server's cache says after an off the vault didn't keep.
    private var vaultSaidLasting = false
    /// Whether the vault may keep a lasting key now, as far as this server knows: lasting here, the vault not answered
    /// yet, or its last answer lasting (`web --revoke` checks their drop there).
    public var mayKeepLasting: Bool { lock.withLock { cache?.pairing == "lasting" || !lastingAnswered || vaultSaidLasting } }
    /// Called when which pairings are the lasting browser's moved (a key kept on a confirmation's connection, keys or
    /// pairings dropped by the vault's answer), outside the lock: typing's open streams told again (`NodeLive`).
    public var lastingPairingsChanged: (() -> Void)?
    /// Called when every lasting pairing ended here (web_pairing turned off: every pairing dropped): the screen
    /// ends the connections that watch.
    public var onPairingEnded: (() -> Void)?
    /// Called once the vault's first answer is in the cache: the listener is wanted while a lasting key is kept.
    public var onLoaded: (() -> Void)?
    /// Called when the level goes down, at once, where `set` runs (the level now): the screen marks its connections
    /// as the level allows and closes those that acted (`WebRequestScreen.levelLowered`).
    public var onLowered: ((String) -> Void)?
    /// Called once a new level is kept (above off): the screen gives each confirmed connection its rights at that level.
    public var onLevel: ((String) -> Void)?
    /// Called when a confirmed pairing's write couldn't be kept in the vault (with the pairing's `ActingPages.key`):
    /// what it admitted ends.
    public var onLost: ((String) -> Void)?
    /// Called when a newly issued page token's write couldn't be kept in the vault (with the token's SHA-256 hex digest):
    /// any connection admitted under that page token ends.
    public var onPageTokenLost: ((String) -> Void)?
    /// Called after this server publishes a change to the cache, before its caller goes on (typing from the page: a
    /// barrier on the switch's lock, `PageTyping.barrier`, so no frame judged on the old cache is handed off after).
    public var published: (() -> Void)?

    /// A lowering that counts on this server and that the vault didn't keep (refused, or no answer): what the terminal
    /// is told.
    public struct Unsaved: Error, CustomStringConvertible {
        public let level: String
        public let why: String
        public var description: String {
            "web_acts is \(level) on this node now, but it is not saved: the host's vault didn't keep it (\(why)). It may come back "
                + "after the node restarts: run `vibeswitcher set web_acts \(level)` again to save it."
        }
    }
    /// Tests: called in `set` once the vault answered the terminal's write, to park a set there and run another.
    var afterSetWrite: (() -> Void)?

    /// `vault`: the host's record (nil where there is none, the Mac's: no page is admitted through this).
    public init(vault: LeadVaultV2Client?, now: @escaping @Sendable () -> Date = { Date() }, note: @escaping (String) -> Void = { _ in }) {
        self.vault = vault
        self.now = now
        self.note = note
    }

    /// What the cache says now: nil before the vault first answered.
    public var state: LeadVaultV2.PageActs? { lock.withLock { cache } }

    /// The level now (`off` until the vault answered).
    public var level: String { state?.level ?? "off" }

    /// How long a confirmed page stays paired now (`off` until the vault answered).
    public var pairing: String { state?.pairing ?? "off" }

    /// The cdhash of the Mac window app the user named (`vibeswitcher set window_app`), nil for none (or before the vault answered).
    public var windowApp: String? { state?.windowApp }

    /// Whether a lasting key is kept now: the listener is wanted for it (`WebAccess.wanted`).
    public var keepsLasting: Bool { state.map { $0.pairing == "lasting" && !$0.lasting.isEmpty } ?? false }

    /// Whether the vault keeps a lasting key of a BROWSER (not the Mac window's): the one thing that turns typing on by itself
    /// (`PageTyping.lasting`). Pairing the window changes nothing about typing: it types only when a terminal turned typing on.
    public var keepsLastingBrowser: Bool { state.map { $0.pairing == "lasting" && $0.lasting.values.contains { $0.window != true } } ?? false }

    /// The vault's key of a confirmed pairing: SHA-256, lower-case hex, of its token and its pairing secret.
    public static func key(token: String, secret: String) -> String {
        BuildInfo.sha256(of: Data("\(token)\n\(secret)".utf8))
    }

    /// A token's SHA-256, lower-case hex (its id in a page mark is the first 12 digits).
    public static func digest(_ token: String) -> String { WebTokens.hex(WebTokens.digest(token)) }

    /// The page mark a request made from it is recorded with (`LeadVaultV2.UserAction.via`): its token's id and origin.
    public static func via(token: String, origin: String) -> String {
        "page \(digest(token).prefix(12)) from \(ConfigSeal.inert(origin, limit: 120))"
    }

    // MARK: Page tokens

    /// Whether a page token of `scope` is admitted now: the vault knows it, live.
    public func admits(scope: String, token: String) -> Bool {
        guard let end = state?.pages["\(scope):\(Self.digest(token))"] else { return false }
        return end > now().timeIntervalSince1970
    }

    /// The session host's start, as its welcome said (`ServerStart`'s `onWelcome`).
    public func hostStarted(at date: Date?) { lock.withLock { hostStart = date } }

    /// Whether page token `token` (a live one of the token file, issued at `issuedAt`) is one a vault that started over
    /// forgot (its host's restart where it keeps the vault in memory only): the vault keeps it under no scope now, and
    /// either held it earlier while this server ran, or the token is older than the host's start. Words only: what the
    /// page is told of a token it is refused on, never a right.
    public func forgot(token: String, issuedAt: Date?) -> Bool {
        let digest = Self.digest(token), suffix = ":" + digest
        return lock.withLock {
            guard !(cache?.pages.keys.contains { $0.hasSuffix(suffix) } ?? false) else { return false }
            if held.contains(digest) { return true }
            guard let hostStart, let issuedAt else { return false }
            return issuedAt < hostStart
        }
    }

    /// A token the node just issued for `scope` (a pairing code taken): admitted at once, then kept in the vault.
    public func issued(scope: String, token: String, until: Date) {
        let sha = Self.digest(token), until = until.timeIntervalSince1970
        change({ $0.pages["\(scope):\(sha)"] = until }) { try $0.addPageToken(scope: scope, sha256: sha, until: until) } lost: { [weak self] in
            self?.onPageTokenLost?(sha)
        }
    }

    /// Every page token of `scope` admitted no more (the user's revoke).
    public func dropPages(scope: String) {
        change(lowers: true, { $0.pages = $0.pages.filter { !$0.key.hasPrefix(scope + ":") } }) { try $0.dropPageTokens(scope: scope, nil) } lost: {}
    }

    /// One page token of `scope` admitted no more (rollback after a concurrent revoke).
    public func dropPage(scope: String, token: String) {
        let sha = Self.digest(token)
        change(lowers: true, { $0.pages["\(scope):\(sha)"] = nil }) { try $0.dropPageTokens(scope: scope, [sha]) } lost: {}
    }

    // MARK: Confirmed pairings

    /// Whether a page with `token` and pairing `secret` has a confirmed pairing, live now: it watches the terminals.
    public func watches(token: String, secret: String?) -> Bool {
        guard let secret, !secret.isEmpty, let end = state?.tokens[Self.key(token: token, secret: secret)] else { return false }
        return end > now().timeIntervalSince1970
    }

    /// Whether it acts now: a confirmed pairing, live, and the level above off.
    /// At `confirm`, only on the origin that can do passkeys (`http://localhost:PORT`: `origin` the page's host).
    public func acts(token: String, secret: String?, origin: String? = nil) -> Bool {
        let level = self.level
        guard level != "off", watches(token: token, secret: secret) else { return false }
        return level != "confirm" || Self.passkeyHost(origin)
    }

    /// Whether `host` (a page's, `name:port`) is the one a passkey works on: `localhost`.
    public static func passkeyHost(_ host: String?) -> Bool { host?.hasPrefix(WebAuthn.rpID + ":") == true }

    /// A pairing the user confirmed in a terminal (`web.confirm`): its secret (sent once, on its connection), kept at
    /// once in the cache and then in the vault, until `life` from now or the token's end. Never waits on the host.
    /// `lasting`: a pairing a lasting key's proof made (`WebAccess.admit`): until its token's end, the page's next load
    /// making the next one.
    /// `provenBy`: the id of the lasting key whose proof made it (the lasting browser's pairing: `typesNow`).
    public func confirmed(token: String, tokenEnds: Date, lasting: Bool = false, provenBy id: String? = nil) -> String {
        let secret = WebTokens.randomText(bytes: WebTokens.tokenBytes)
        let key = Self.key(token: token, secret: secret)
        let until = lasting ? tokenEnds.timeIntervalSince1970 : min(tokenEnds.timeIntervalSince1970, now().addingTimeInterval(Self.life).timeIntervalSince1970)
        change({ acts in
            acts.tokens[key] = until
            if let id { proven[key] = id }
        }) { try $0.addActingToken(sha256: key, until: until) } lost: { [weak self] in self?.onLost?(key) }
        if lasting {
            note("a page's lasting key paired it again: it watches\(level == "off" ? "" : " and acts") until its token's end")
        } else {
            note("a page's pairing confirmed in a terminal: it watches\(level == "off" ? "" : " and acts"), 12 hours at most")
        }
        return secret
    }

    /// One pairing dropped (its connection closed before it was given its secret).
    public func dropPairing(key: String) {
        change(lowers: true, { acts in
            acts.tokens.removeValue(forKey: key)
            proven.removeValue(forKey: key)
        }) { try $0.dropActingTokens([key]) } lost: {}
    }

    /// The user's revoke: no pairing watches or acts any more, and no lasting key pairs a page again (the vault's drop of
    /// every `page:act:` entry takes the keys too).
    public func revoked() {
        change(lowers: true, { acts in
            acts.tokens = [:]
            acts.lasting = [:]
            proven = [:]
            lastingEpoch += 1
        }) { try $0.dropActingTokens(nil) } lost: {}
    }

    // MARK: Lasting pairings (`web_pairing lasting`)

    /// After a revoke (`revoked`, queued before this): every lasting key dropped in the vault, checked, so `web --revoke`
    /// says so when the host didn't keep it (a key the vault still held would pair its browser again after a restart).
    /// Waits on the host: off the server's queue.
    public func dropLastingSaved() throws {
        guard let vault else { return }
        let acts = try ordered(vault) { try $0.dropLastingKeys(nil) }
        guard acts.lasting.isEmpty else { throw LeadVaultV2Client.Refused("the vault still holds a lasting key") }
    }

    /// What the cache says of a lasting key for a proof on `origin`.
    public enum LastingLookup {
        /// Kept, lasting, for this origin: its public key.
        case key(P256.Signing.PublicKey)
        /// Not kept (or not for this origin, or not lasting), as the vault answered: the page is told it ended.
        case unknown
        /// The vault hasn't answered yet (a cold start): refused, nothing said to end.
        case notYet
    }

    public func lasting(id: String, origin: String) -> LastingLookup {
        lock.withLock {
            guard lastingAnswered, let acts = cache else { return .notYet }
            guard acts.pairing == "lasting", let kept = acts.lasting[id], kept.origin == origin,
                  let bytes = LeadVaultV2.base64urlBytes(kept.publicKey), let key = try? P256.Signing.PublicKey(x963Representation: bytes) else { return .unknown }
            return .key(key)
        }
    }

    /// The id of the window key whose proof made the pairing `token` and `secret` name, or nil: not proven by a key, or by a
    /// browser's. What sends a page's act to Touch ID (`Requests.windowVoiced`). The key still kept, in the same read.
    public func windowKeyRecord(id: String) -> LeadVaultV2.LastingKey? {
        lock.withLock { cache?.lasting[id].flatMap { $0.window == true ? $0 : nil } }
    }

    /// Whether a Mac window is paired (a window key is kept): from then on a page that is not that window's is **view-only**
    /// (docs/superpowers/specs/2026-12-08-v2-mac-window.md, "Browser pages are view-only"). Derived from the vault's own record of the key, so
    /// no file a session can write turns it off: the key goes only with the user's revoke (`vibeswitcher web --revoke`, `web_pairing off`, or the app's forget).
    public var viewOnly: Bool {
        lock.withLock { cache?.pairing == "lasting" && cache?.lasting.values.contains { $0.window == true } == true }
    }

    /// Whether the page with this pairing is refused every acting request: view-only, and not proven by the window's key.
    public func browserBlocked(token: String, secret: String?) -> Bool { viewOnly && windowKey(token: token, secret: secret) == nil }

    /// What a browser page is told when it acts while a window is paired.
    public static let viewOnlyLine = "acting from a browser is off on this node: use the Vibe Node app or a terminal"

    public func windowKey(token: String, secret: String?) -> String? {
        guard let secret else { return nil }
        let key = Self.key(token: token, secret: secret)
        return lock.withLock {
            guard let id = proven[key], cache?.lasting[id]?.window == true else { return nil }
            return id
        }
    }

    /// A key a page confirmed while lasting made (`web.lasting`), kept in the vault and then in the cache: its id. Refused
    /// unless lasting; dropped again when a revoke, web_pairing off or web_acts off came while it was written. Waits on the host: off the
    /// server's queue. `keptBy`: the key (`key`) of the pairing whose connection kept it, the lasting browser's from then.
    /// `window`: the Mac window's key (`window.pair`, its Touch ID given): kept marked, its pairing's acts each asked at the
    /// Mac (`windowKey(token:secret:)`); `store`: where the app says the private half lives.
    public func keepLasting(publicKey: Data, origin: String, keptBy confirmation: String? = nil, window store: String? = nil, approvalKey: Data? = nil) throws -> String {
        guard let vault else { throw LeadVaultV2Client.Refused("This node's host keeps no record of the user's actions: no page is kept here.") }
        guard pairing == "lasting" else { throw LeadVaultV2Client.Refused("web_pairing is off: no page is kept lasting") }
        let id = LastingPairing.id(publicKey: publicKey)
        let before = lock.withLock { lastingEpoch }
        let acts = try ordered(vault) { vault in
            if let store { return try vault.addWindowKey(id: id, publicKey: WebTokens.base64url(publicKey), origin: origin, store: store, approvalKey: approvalKey.map(WebTokens.base64url)) }
            return try vault.addLastingKey(id: id, publicKey: WebTokens.base64url(publicKey), origin: origin)
        }
        guard let kept = acts.lasting[id] else { throw LeadVaultV2Client.Refused("the vault didn't keep the page's key") }
        let added = lock.withLock { () -> Bool in
            guard lastingEpoch == before, var next = cache, next.pairing == "lasting" else { return false }
            next.lasting[id] = kept
            cache = next
            if let confirmation, next.tokens[confirmation] != nil { proven[confirmation] = id }
            return true
        }
        guard added else {
            change(lowers: true, { acts in
                acts.lasting.removeValue(forKey: id)
                proven = proven.filter { $0.value != id }
            }) { try $0.dropLastingKeys([id]) } lost: {}
            throw LeadVaultV2Client.Refused("lasting pairings ended while the page's key was kept: pair it again")
        }
        published?()
        if confirmation != nil { lastingPairingsChanged?() }
        note("a page's lasting key kept: it is paired again at each load until revoked")
        return id
    }

    /// The user's `set web_pairing off|lasting` (the request recorded already), with the terminals' other sets one at
    /// a time. Off counts at once, in the cache, before the vault answers: every lasting key and every pairing gone,
    /// told (`onPairingEnded`). Lasting counts only once the vault answered it. `lowersOnly`: a page's request. Waits on
    /// the host: off the server's queue.
    public func setPairing(mode: String, lowersOnly: Bool = false) throws -> LeadVaultV2.PageActs {
        guard let vault else { throw LeadVaultV2Client.Refused("This node's host keeps no record of the user's actions: no page is paired here.") }
        guard LeadVaultV2.pagePairingModes.contains(mode) else { throw LeadVaultV2Client.Refused("web_pairing is off or lasting") }
        let lowers = mode == "off"
        let acts = try terminal.withLock { () throws -> LeadVaultV2.PageActs in
            guard lowers || !lowersOnly else {
                throw LeadVaultV2Client.Refused("web_pairing is \(pairing) now: a page only lowers it, and \(mode) isn't lower")
            }
            if lowers {
                lock.withLock {
                    generation += 1
                    loaded = true
                    lastingEpoch += 1
                    var acts = cache ?? LeadVaultV2.PageActs()
                    acts.pairing = "off"
                    acts.lasting = [:]
                    acts.tokens = [:]
                    proven = [:]
                    cache = acts
                }
                published?()
                onPairingEnded?()
            }
            do {
                return try ordered(vault, raisedPairing: lowers ? nil : mode) { try $0.setPagePairing(mode: mode) }
            } catch where lowers {
                note("web_pairing set to off here, not saved in the vault: \(error)")
                throw UnsavedPairing(why: ConfigSeal.inert("\(error)", limit: 300))
            }
        }
        note("pages' pairing set to \(mode)")
        return acts
    }

    /// The user's `set window_app CDHASH` (empty: none; the request recorded already). Waits on the host: off the server's queue.
    public func setWindowApp(cdhash: String) throws -> LeadVaultV2.PageActs {
        guard let vault else { throw LeadVaultV2Client.Refused("This node's host keeps no record of the user's actions: no window is paired here.") }
        let acts = try terminal.withLock { try ordered(vault) { try $0.setWindowApp(cdhash: cdhash) } }
        note(cdhash.isEmpty ? "the window app's pin removed" : "the window app's pin set")
        return acts
    }

    /// Off counted here, and the vault didn't keep it: what the terminal is told.
    public struct UnsavedPairing: Error, CustomStringConvertible {
        public let why: String
        public var description: String {
            "web_pairing is off on this node now, but it is not saved: the host's vault didn't keep it (\(why)). It may come back "
                + "after the node restarts: run `vibeswitcher set web_pairing off` again to save it."
        }
    }

    // MARK: Passkeys (the level `confirm`)

    /// A passkey kept (the terminal's `web.passkey.add`). Waits on the host: off the server's queue.
    public func addPasskey(id: String, publicKey: String) throws -> LeadVaultV2.PageActs {
        try written { try $0.addPasskey(id: id, publicKey: publicKey) }
    }

    /// These passkeys forgotten. Waits on the host: off the server's queue.
    public func dropPasskeys(_ ids: [String]) throws -> LeadVaultV2.PageActs {
        try written { try $0.dropPasskeys(ids) }
    }

    /// An assertion by passkey `id` with sign count `count` taken (refused unless the count moved past the kept one).
    /// Waits on the host: off the server's queue.
    public func usePasskey(id: String, count: UInt32) throws {
        _ = try written { try $0.usePasskey(id: id, count: count) }
    }

    /// One write to the vault, in order with the others, its answer applied (`apply`).
    private func written(_ write: @escaping (LeadVaultV2Client) throws -> LeadVaultV2.PageActs) throws -> LeadVaultV2.PageActs {
        guard let vault else { throw LeadVaultV2Client.Refused("This node's host keeps no record of the user's actions.") }
        return try ordered(vault, write)
    }

    /// `call` queued in order with the vault's other calls (with the generation it was queued at, under `lock`: every
    /// change made before it is in the vault when it runs), its answer applied there (`apply`, `raised` a terminal's
    /// raise). Waits for it: never on the server's queue nor on `writes`.
    private func ordered(_ vault: LeadVaultV2Client, raised: String? = nil, raisedPairing: String? = nil,
                         _ call: @escaping (LeadVaultV2Client) throws -> LeadVaultV2.PageActs) throws -> LeadVaultV2.PageActs {
        let answered = DispatchSemaphore(value: 0)
        let result = Locked<Result<LeadVaultV2.PageActs, Error>?>(nil)
        lock.withLock {
            let began = generation
            writes.async { [self] in
                let answer = Result { try call(vault) }
                if case .success(let acts) = answer { apply(acts, from: began, raised: raised, raisedPairing: raisedPairing) }
                result.set(answer)
                answered.signal()
            }
        }
        answered.wait()
        guard let answer = result.get() else { throw LeadVaultV2Client.Refused("The vault's call gave no answer.") }
        return try answer.get()
    }

    // MARK: The level

    /// The user's `set web_acts LEVEL` (the request recorded already), terminals' one at a time. A lower level counts
    /// at once, in the cache, before the vault answers (`onLowered`): from here no request acts above it, and no later
    /// answer puts the higher one back. A higher level counts only once the vault answered it. Throws `Unsaved` when a
    /// lowering counts here and the vault didn't keep it. `lowersOnly`: a page's request (only ever a lowering), refused
    /// when it lowers nothing by the time it runs (a terminal's off came first). Waits on the host: off the server's queue.
    public func set(level: String, lowersOnly: Bool = false) throws -> LeadVaultV2.PageActs {
        guard let vault else { throw LeadVaultV2Client.Refused("This node's host keeps no record of the user's actions: no page acts here.") }
        guard let asked = Self.levels.firstIndex(of: level) else { throw LeadVaultV2Client.Refused("web_acts is off, confirm or trust") }
        let acts = try terminal.withLock { () throws -> LeadVaultV2.PageActs in
            // Off counts at once even before the vault ever answered.
            let lowers = asked < (Self.levels.firstIndex(of: self.level) ?? 0) || level == "off"
            guard lowers || !lowersOnly else {
                throw LeadVaultV2Client.Refused("web_acts is \(self.level) now: a page only lowers it, and \(level) isn't lower")
            }
            if lowers {
                lock.withLock {
                    generation += 1
                    loaded = true
                    var acts = cache ?? LeadVaultV2.PageActs()
                    acts.level = level
                    if level == "off" {
                        acts.since = nil
                        acts.tokens = [:]
                        // The vault's off drops every `page:act:` entry: the lasting keys too.
                        acts.lasting = [:]
                        proven = [:]
                        lastingEpoch += 1
                    }
                    cache = acts
                }
                published?()
                onLowered?(level)
            }
            do {
                return try ordered(vault, raised: lowers ? nil : level) { try $0.setPageActs(level: level) }
            } catch where lowers {
                note("acting from the page set to \(level) here, not saved in the vault: \(error)")
                throw Unsaved(level: level, why: ConfigSeal.inert("\(error)", limit: 300))
            }
        }
        afterSetWrite?()
        note("acting from the page set to \(level)")
        if level != "off" { onLevel?(level) }
        return acts
    }

    // MARK: The cache

    /// The vault asked again, off every server queue (at each welcome, on the timer).
    public func refreshLater() {
        lock.withLock {
            let began = generation
            writes.async { [weak self] in
                guard let self, let vault = self.vault, let acts = try? vault.pageActs() else { return }
                self.apply(acts, from: began)
            }
        }
    }

    /// Waits for the vault's calls asked so far (tests, and `settings`, which shows what the vault says).
    func settled() { writes.sync {} }

    /// One change: to the cache at once (an empty one made if the vault never answered: this server's own issue counts),
    /// its write queued with it, in order, its answer applied (`apply`); `lost` when it fails. `lowers`: it only takes
    /// away (a revoke, a pairing dropped), and counts as the vault's state from then on if nothing was loaded yet.
    private func change(lowers: Bool = false, _ local: (inout LeadVaultV2.PageActs) -> Void,
                        write: @escaping (LeadVaultV2Client) throws -> LeadVaultV2.PageActs, lost: @escaping () -> Void) {
        guard vault != nil else { return }
        lock.withLock {
            generation += 1
            if lowers { loaded = true }
            var acts = cache ?? LeadVaultV2.PageActs()
            local(&acts)
            cache = acts
            let made = generation
            writes.async { [weak self] in
                guard let self, let vault = self.vault else { return }
                do { self.apply(try write(vault), from: made) } catch {
                    self.note("a page's pairing wasn't kept in the vault (\(error)): what it admitted ends")
                    self.lock.withLock { self.generation += 1 }
                    self.refreshLater()
                    lost()
                }
            }
        }
        published?()
    }

    /// What the vault said, on `writes`, in the order of its calls. A terminal's raise the vault answered with that level
    /// (`raised`) sets the level; otherwise the level is the lower of the cache's and the answer's. Pairings and page
    /// tokens are kept only while the answer has them too (at the earlier end), and only from an answer to a call queued
    /// after this server's last change (`began`: one queued before might predate it); passkeys are the answer's. Before
    /// anything was loaded, the first such answer is taken whole.
    private func apply(_ acts: LeadVaultV2.PageActs, from began: Int, raised: String? = nil, raisedPairing: String? = nil) {
        let (answeredNow, moved) = lock.withLock { () -> (Bool, Bool) in
            let before = lastingAnswered, keys = cache.map { Set($0.lasting.keys) }, marks = proven
            vaultSaidLasting = acts.pairing == "lasting" || !acts.lasting.isEmpty
            applyLocked(acts, from: began, raised: raised, raisedPairing: raisedPairing)
            if let next = cache {
                proven = proven.filter { next.tokens[$0.key] != nil && next.lasting[$0.value] != nil }
            }
            return (!before && lastingAnswered, before && (keys != cache.map { Set($0.lasting.keys) } || marks != proven))
        }
        if answeredNow { onLoaded?() }
        // A key or a lasting browser's pairing the vault's answer took away: typing's streams told (the review's N3).
        if moved {
            published?()
            lastingPairingsChanged?()
        }
    }

    /// `apply`'s part under `lock`.
    private func applyLocked(_ acts: LeadVaultV2.PageActs, from began: Int, raised: String?, raisedPairing: String?) {
        guard loaded, var next = cache else {
            if generation == began {
                cache = acts
                loaded = true
                lastingAnswered = true
            } else if let raised, acts.level == raised {
                var early = cache ?? LeadVaultV2.PageActs()
                early.level = raised
                early.since = acts.since
                cache = early
            }
            return
        }
        // The mode and the keys: the vault's own the first time it answers (unless a revoke, web_pairing off or web_acts off came
        // first: then none); from then on as the level, a raise only the terminal's that the vault answered.
        if !lastingAnswered {
            lastingAnswered = true
            if lastingEpoch == 0 {
                next.pairing = acts.pairing
                next.lasting = acts.lasting
            } else {
                next.pairing = "off" == acts.pairing ? "off" : next.pairing
                next.lasting = [:]
            }
        } else if let raisedPairing, acts.pairing == raisedPairing {
            next.pairing = raisedPairing
        } else if acts.pairing == "off" {
            next.pairing = "off"
        }
        if next.pairing == "off" {
            next.lasting = [:]
        } else if generation == began {
            next.lasting = next.lasting.filter { acts.lasting[$0.key] == $0.value }
        }
        if let raised, acts.level == raised {
            next.level = raised
            next.since = acts.since
        } else if (Self.levels.firstIndex(of: acts.level) ?? 0) < (Self.levels.firstIndex(of: next.level) ?? 0) {
            next.level = acts.level
        }
        if next.level == "off" { next.since = nil }
        if generation == began {
            next.tokens = Self.both(next.tokens, acts.tokens)
            next.pages = Self.both(next.pages, acts.pages)
        }
        next.keys = acts.keys
        next.windowApp = acts.windowApp
        cache = next
    }

    /// The entries both have, each at the earlier end.
    private static func both(_ ours: [String: Double], _ theirs: [String: Double]) -> [String: Double] {
        Dictionary(uniqueKeysWithValues: ours.compactMap { key, end in theirs[key].map { (key, min(end, $0)) } })
    }

    /// What `status` and the node stream say: the level (and whether it is above off), since when, and how many acting
    /// pages are open (`pages`).
    public func value(pages: Int, port: UInt16? = nil) -> NodeWire.Value {
        let acts = state
        let keys = (acts?.keys ?? [:]).sorted { $0.value.added < $1.value.added }
        // A passkey added in the last week is said (one added by something passing as the user's voice doesn't go unseen).
        let recent = keys.filter { now().timeIntervalSince1970 - $0.value.added < 7 * 86_400 }
        let notice: NodeWire.Value = recent.isEmpty ? .null : .string(recent.map { "a passkey (\($0.key.prefix(12))) was added on "
            + NodeWire.dateText(Date(timeIntervalSince1970: $0.value.added)) }.joined(separator: "; ")
            + ": if that wasn't you, run `vibeswitcher web --passkey --forget ID`")
        return .object(["level": .string(acts?.level ?? "off"), "on": .bool(acts?.on == true),
                        "since": acts?.since.map { .date(Date(timeIntervalSince1970: $0)) } ?? .null, "pages": .int(pages),
                        "keys": .array(keys.map { key in .object(["id": .string(String(key.key.prefix(12))),
                                                                  "added": .date(Date(timeIntervalSince1970: key.value.added)),
                                                                  "lastUsed": key.value.lastUsed.map { .date(Date(timeIntervalSince1970: $0)) } ?? .null]) }),
                        "passkeyOrigin": port.map { .string("http://\(WebAuthn.rpID):\($0)") } ?? .null, "notice": notice]
                       // Only when it is on (absent otherwise: a node before it, and a node with no window paired, say the same).
                       .merging(viewOnly ? ["viewOnly": .bool(true)] : [:]) { $1 })
    }
}

extension ActingPages {
    /// Whether a page with `token` and pairing `secret` may type into a terminal now (typing from the page, phase 1):
    /// the level `trust` and the pairing live, read together in one look at the cache under its lock, so a lowering
    /// published between two reads can't pass half of them (at `trust` acting is watching).
    /// `lastingOnly` (typing on by a lasting pairing alone, the terminal's switch off): only the lasting browser's own
    /// pairing (`proven`), its key still kept and the setting lasting, in the same read.
    public func typesNow(token: String, secret: String, lastingOnly: Bool = false) -> Bool {
        let key = Self.key(token: token, secret: secret), at = now().timeIntervalSince1970
        return lock.withLock {
            guard let acts = cache, acts.level == "trust", let end = acts.tokens[key], end > at else { return false }
            // A window is paired: a browser page is view-only, and typing is acting (only the window's own page may type, when typing is on).
            let windowPaired = acts.pairing == "lasting" && acts.lasting.values.contains { $0.window == true }
            let isWindow = proven[key].map { acts.lasting[$0]?.window == true } == true
            if windowPaired, !isWindow { return false }
            guard lastingOnly else { return true }
            // On by a lasting browser's key alone: the window's page doesn't ride on it (a terminal turns typing on for the window).
            return acts.pairing == "lasting" && proven[key].map { acts.lasting[$0] != nil && acts.lasting[$0]?.window != true } == true
        }
    }
}
