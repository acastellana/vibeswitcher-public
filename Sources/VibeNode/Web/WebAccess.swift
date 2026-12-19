import Foundation
import VibeCore

/// Who may use the web listener (the live plan's F1, LW-D4; the live wire contract's §2): the one-time pairing codes
/// `vibeswitcher web` asks for, the tokens they are exchanged for (`WebTokens`), and what an admitted connection may
/// send (`refusal(for:rights:)`, `WebRequestScreen`).
///
/// - A pairing code is 16 random bytes in base64url, alive `codeLife`, taken once. Only its SHA-256 is kept, in memory.
///   It travels in the URL's fragment (`url(port:code:)`), which a browser never sends in a request nor a `Referer`.
/// - `admit` takes an `auth` request's `args`: a `pair` taken once inside its life issues a token (sent back once, in
///   `hello`'s `auth`); a `token` is checked. Anything else is nil, and nil never says why (a wrong, a used and a late
///   code are refused alike), nor is the code or the token ever in a note.
/// - A token reads and drafts (`rights`) and is never the user's voice (LW-D6).
///
/// The integrator (I1) wires the listener to it: `listen` binds it (or says why the port can't be had), `onChange` is
/// called when a code or a token comes or goes (the listener stops once `wanted` is false), `onRevoke` when every token
/// is dropped (the listener closes its connections with `revoked`, 4403). From any thread.
public final class WebAccess: WebGate, @unchecked Sendable {
    /// How long a pairing code is taken.
    public static let codeLife: TimeInterval = 120
    /// The bytes of randomness in a pairing code.
    public static let codeBytes = 16
    /// The most codes alive at once (`vibeswitcher web` run again and again): the oldest dropped.
    public static let codesKept = 8
    /// What a token may do.
    public static let rights: LiveRights = [.read, .draft]

    /// Acting from the page (`ActingPages`): the loopback page's gate only (`NodeLive` sets it); nil on the tailnet's,
    /// so no tailnet page acts.
    public var acting: ActingPages? {
        get { lock.withLock { actingPages } }
        set { lock.withLock { actingPages = newValue } }
    }
    private var actingPages: ActingPages?

    /// The authority on this gate's tokens (the acting review's fix B): the host's vault as `ActingPages` keeps it, for
    /// `scope` (`loopback`, `tailnet`). Set, a token is admitted only when the vault knows it, whatever the token file
    /// says (any process of the user's writes it); unset (a test's gate), the file alone.
    public var tokenAuthority: (pages: ActingPages, scope: String)? {
        get { lock.withLock { authority } }
        set { lock.withLock { authority = newValue } }
    }
    private var authority: (pages: ActingPages, scope: String)?
    /// The pairings taken and waiting for the terminal's confirmation (the loopback gate's), by code id.
    private var pairings: [String: PagePairing] = [:]
    /// The codes taken, by digest: their id, while a second try with one is worth saying (`PagePairing.contested`).
    private var takenCodes: [(digest: [UInt8], id: String, until: Date)] = []
    /// The argument the listener puts in an `auth`'s, whatever the page sent: the name it came on.
    public static let originArg = "_origin"
    /// An `auth`'s lasting proof (`LastingPairing`): a page that kept a key while `web_pairing` is lasting.
    public static let lastingArg = "lasting"
    /// The `bye` a page whose lasting key isn't kept (any more) is told: it forgets its key and says so once.
    public static let lastingEnded = (code: "lasting-ended",
                                      reason: "this browser's lasting pairing ended (revoked, web_pairing off, or web_acts off): run `vibeswitcher web` to pair it again")
    /// The `bye` a page with a token is told while the vault hasn't answered this server yet (the node just started or
    /// restarted): it keeps its token and secret and connects again (any code but `auth` and `revoked` does).
    public static let vaultStarting = (code: "starting", reason: "the node is starting: connect again in a moment")
    /// The `bye` a page whose live token the vault knows under no scope is told: the host's vault started over, so the
    /// pairing it kept is gone (the page says why, and the one command to pair it again).
    public static let vaultForgot = (code: "forgotten",
                                     reason: "the node's session host started over with a new vault, which no longer knows this page's pairing: run `vibeswitcher web` to pair it again")
    /// The argument the listener puts in an `auth`'s, whatever the page sent: the tailnet login its connection was
    /// verified under (`Tailnet.LoginCheck`), absent on loopback.
    public static let loginArg = "_login"

    /// The vault's scope of a token admitted on `origin` (this gate's own, `localhost`'s apart on the loopback page's),
    /// on the tailnet's under `login` (`tailnet:<id>`): nil there with no login verified.
    func scope(_ authority: (pages: ActingPages, scope: String), origin: String?, login: String? = nil) -> String? {
        if bindsLogin {
            guard let login, (1...20).contains(login.utf8.count), login.utf8.allSatisfy({ (0x30...0x39).contains($0) }) else { return nil }
            return authority.scope + ":" + login
        }
        return authority.scope == "loopback" && ActingPages.passkeyHost(origin) ? "localhost" : authority.scope
    }

    /// This machine's own Tailscale login seen now (a connection's check, the sweep's own look; nil: it has none, tagged
    /// or logged out): true when it changed, and the listener then closes every connection it no longer `holds`.
    func see(_ login: String?) -> Bool {
        lock.withLock {
            defer { machineLogin = login }
            return machineLogin != login
        }
    }

    /// `hello`'s `peer.why` on a confirmed pairing's connection that watches but doesn't act.
    public static let watchingWhy = "a web client on this machine's loopback, its pairing confirmed in a terminal: it watches the terminals"
    /// `hello`'s `peer.why` on an acting page's connection.
    public static let actingWhy = "a web client on this machine's loopback, paired while acting from the page is on: it acts as the user"
    /// What a refused `auth` is told, whatever the reason: the `bye`'s `reason`.
    public static let refusedReason = "not admitted: run `vibeswitcher web` in a terminal for a new address"
    /// `hello`'s `peer.why` on a web connection.
    public static let peerWhy = "a web client: it reads and drafts, and is never the user's voice"

    /// The listener's port, or why it can't be bound.
    public typealias Listen = @Sendable () -> Result<UInt16, WebTokens.Refusal>

    /// What `open` made: the address the command line prints.
    public struct Opened: Equatable, Sendable {
        public var url: String
        public var port: UInt16
        public var expiresIn: Int
        /// The code's id (`PagePairing.codeID`): what the terminal waits on for the page that takes it.
        public var code: String = ""
    }

    public let tokens: WebTokens
    /// This gate's pairing codes still live, for the terminal's mask (`TerminalMask`): dropped once taken or revoked.
    public let liveCodes: PairingCodes
    /// The lasting proofs' nonces this gate took (each once), since its start.
    let lastingNonces: LastingPairing.Nonces
    /// Each lasting key's pairing on this server, by the key's id: the token and pairing secret its proofs were given, so
    /// every load and tab of that browser profile shares one token and one pairing while they live (no proof spends a
    /// token or a pairing of the caps another page needs). In this process's memory only, never written or logged;
    /// a restart makes them anew. Under `lock`; at most `LeadVaultV2.lastingKeysKept`.
    private var lastingSessions: [String: (token: String, secret: String, ends: Date)] = [:]
    private let now: @Sendable () -> Date
    private let note: @Sendable (String) -> Void
    private let lock = NSLock()
    /// Each live code's digest and when it runs out, the oldest first.
    private var codes: [(digest: [UInt8], expiresAt: Date)] = []
    /// Bumped by each `revoke`, with the codes dropped, under `lock`: an `admit` that saw another number before it took
    /// its code than after it issued its token raced a revoke, and the token it issued is dropped (a revoke means no page
    /// until `vibeswitcher web` again, whatever was under way).
    private var revocations = 0
    /// The machine's own Tailscale login as last seen (`see`), on the tailnet's gate.
    private var machineLogin: String?
    private var hostName = "127.0.0.1"
    private var listenHook: Listen = { .failure(WebTokens.Refusal("this server has no web listener")) }
    private var changeHook: (@Sendable () -> Void)?
    private var revokeHook: (@Sendable () -> Void)?
    private var takenHook: (@Sendable () -> Void)?
    private var admittedHook: (@Sendable () -> Void)?

    /// `codes`: the node's live pairing codes, shared by its loopback and tailnet gates (`PairingCodes`).
    /// The tailnet's gate (`TailnetWeb`): each token is kept in the vault with the Tailscale login it was paired under
    /// (scope `tailnet:<id>`, the numeric id `Tailnet.LoginCheck` verified), and taken only on a connection verified under
    /// that login while it is this machine's (`see`); without the vault (`tokenAuthority`) it admits nothing. As v1 keeps
    /// a phone's owner and matches it on every request.
    public let bindsLogin: Bool

    /// `now` is the clock codes and tokens are judged on (a test's own); `note` the server's log, which never gets a
    /// code or a token. `bindsLogin`: the tailnet's gate.
    public init(tokens: WebTokens, codes: PairingCodes = PairingCodes(), now: @escaping @Sendable () -> Date = { Date() },
                bindsLogin: Bool = false, note: @escaping @Sendable (String) -> Void = { _ in }) {
        self.bindsLogin = bindsLogin
        self.tokens = tokens
        liveCodes = codes
        self.now = now
        self.note = note
        lastingNonces = LastingPairing.Nonces(since: now())
    }

    /// Binds the listener when it isn't, and says its port (I1's wiring); by default there is none.
    public var listen: Listen {
        get { lock.withLock { listenHook } }
        set { lock.withLock { listenHook = newValue } }
    }

    /// Called after a code or a token came or went (`wanted` may have changed).
    public var onChange: (@Sendable () -> Void)? {
        get { lock.withLock { changeHook } }
        set { lock.withLock { changeHook = newValue } }
    }

    /// Called after every token was dropped: each connection admitted under one is closed.
    public var onRevoke: (@Sendable () -> Void)? {
        get { lock.withLock { revokeHook } }
        set { lock.withLock { revokeHook = newValue } }
    }

    /// Tests: called in `admit` once a code is taken and before its token is issued (where a revoke can land).
    var betweenTakeAndIssue: (@Sendable () -> Void)? {
        get { lock.withLock { takenHook } }
        set { lock.withLock { takenHook = newValue } }
    }

    /// Tests: called in `admit` once it has admitted, before it returns (where a revoke can land before `hello`).
    var afterAdmit: (@Sendable () -> Void)? {
        get { lock.withLock { admittedHook } }
        set { lock.withLock { admittedHook = newValue } }
    }

    /// `http://127.0.0.1:<port>/#pair=<code>`: the one origin (LW-D5), the code in the fragment. On the tailnet the
    /// host is the MagicDNS name (`TailnetWeb`).
    public static func url(port: UInt16, code: String, host: String = "127.0.0.1") -> String { "http://\(host):\(port)/#pair=\(code)" }

    /// The listener's name in the address `open` gives: 127.0.0.1, or the tailnet's MagicDNS name, set before `listen`
    /// returns (`TailnetWeb`).
    public var host: String {
        get { lock.withLock { hostName } }
        set { lock.withLock { hostName = newValue } }
    }

    // MARK: Codes

    /// A new pairing code, alive `codeLife` from `now`.
    public func openCode(now: Date) -> String {
        let code = WebTokens.randomText(bytes: Self.codeBytes)
        lock.withLock {
            codes = codes.filter { $0.expiresAt > now }
            codes.append((WebTokens.digest(code), now.addingTimeInterval(Self.codeLife)))
            if codes.count > Self.codesKept { codes.removeFirst(codes.count - Self.codesKept) }
        }
        // Never shown to a page in a terminal while it lives (`TerminalMask`, this server's codes alone).
        liveCodes.made(code, until: now.addingTimeInterval(Self.codeLife), by: self)
        return code
    }

    /// The code in `url` (its `#pair=`) dropped while it is still alive and untaken: true when it was (no page can pair
    /// with it now), false when it was taken already, or ran out. A `web.open` whose reply was lost (`Requests.kept`).
    public func dropCode(inURL url: String) -> Bool {
        guard let range = url.range(of: "#pair=") else { return false }
        let digest = WebTokens.digest(String(url[range.upperBound...]))
        let at = now()
        return lock.withLock {
            let before = codes.count
            codes.removeAll { $0.expiresAt > at && WebTokens.same($0.digest, digest) }
            return codes.count < before
        }
    }

    /// `web.open`: the listener bound (`listen`), then a code made, and the address to print. Refused, with no code
    /// made, when the port can't be had or the tokens' file is a newer build's.
    public func open() -> Result<Opened, WebTokens.Refusal> {
        if let refusal = tokens.refusal { return .failure(refusal) }
        switch listen() {
        case .failure(let refusal):
            note("web.open refused: \(refusal.description)")
            return .failure(refusal)
        case .success(let port):
            let code = openCode(now: now())
            let host = host
            note("web.open: a pairing code made, taken once in the next \(Int(Self.codeLife)) s; the web listens on \(host):\(port)")
            onChange?()
            return .success(Opened(url: Self.url(port: port, code: code, host: host), port: port, expiresIn: Int(Self.codeLife),
                                   code: PagePairing.codeID(digest: WebTokens.digest(code))))
        }
    }

    /// `web.revoke`: every code and token dropped, then `onRevoke` and `onChange`. Returns how many tokens were alive.
    public func revoke() -> Result<Int, WebTokens.Refusal> {
        lock.withLock {
            codes = []
            pairings = [:]
            lastingSessions = [:]
            revocations += 1
        }
        liveCodes.clear(by: self)
        if let authority = tokenAuthority {
            authority.pages.dropPages(scope: authority.scope)
            if authority.scope == "loopback" { authority.pages.dropPages(scope: "localhost") }
        }
        let dropped: Int
        do { dropped = try tokens.revokeAll(now: now()) } catch let refusal as WebTokens.Refusal {
            return .failure(refusal)
        } catch {
            return .failure(WebTokens.Refusal("\(error)"))
        }
        note("web.revoke: \(dropped) tokens dropped; their connections are closed")
        acting?.revoked()
        onRevoke?()
        onChange?()
        return .success(dropped)
    }

    // MARK: WebGate

    /// A code or a token is alive, or a lasting key is kept (its page's address opens whenever its browser comes).
    public var wanted: Bool {
        let at = now()
        return lock.withLock { codes.contains { $0.expiresAt > at } } || tokens.live(now: at) > 0 || acting?.keepsLasting == true
    }

    /// Late codes dropped; then whether anything is still `wanted` (I1 asks it on the clock and stops the listener).
    @discardableResult
    public func sweep() -> Bool {
        let at = now()
        lock.withLock { codes = codes.filter { $0.expiresAt > at } }
        return wanted
    }

    /// Whether `token` is still taken (a connection admitted under it is closed once it isn't: it ran out, or every
    /// token was revoked).
    public func holds(_ token: String) -> Bool { holds(token, login: nil) }

    /// The same for a connection verified under tailnet `login`: on the tailnet's gate, only while that login is the
    /// machine's and the token was paired under it.
    public func holds(_ token: String, login: String?) -> Bool {
        guard tokens.check(token, now: now()) else { return false }
        guard let authority = tokenAuthority else { return !bindsLogin }
        if bindsLogin {
            guard let login, login == lock.withLock({ machineLogin }), let scope = scope(authority, origin: nil, login: login) else { return false }
            return authority.pages.admits(scope: scope, token: token)
        }
        return authority.pages.admits(scope: authority.scope, token: token)
            || (authority.scope == "loopback" && authority.pages.admits(scope: "localhost", token: token))
    }

    public func admit(_ args: [String: NodeWire.Value]) -> WebAdmission? {
        let pair = args["pair"]?.string, token = args["token"]?.string
        let origin = args[Self.originArg]?.string, login = args[Self.loginArg]?.string
        let at = now()
        // The tailnet's gate keeps nothing it can't keep with a verified login: no code taken, no token admitted.
        if bindsLogin, tokenAuthority.flatMap({ scope($0, origin: origin, login: login) }) == nil { return refused() }
        // A lasting proof: the loopback page's gate alone (the one with `acting`), never with a code.
        if let lasting = args[Self.lastingArg] {
            guard pair == nil, !bindsLogin, acting != nil else { return refused() }
            return admitLasting(lasting, token: token, origin: origin, at: at)
        }
        switch (pair, token) {
        case (let pair?, nil):
            // The revocations seen before the code is taken, and again once its token is issued: a revoke between the
            // two (it dropped every token, but not this one, issued after it) leaves this one dropped and the page out.
            let before = lock.withLock { revocations }
            guard pair.utf8.count <= 64, let code = take(pair, now: at) else {
                // A code taken already, tried again: said in the terminal that waits on it (another page may have read
                // the address first).
                if pair.utf8.count <= 64 { contest(pair, now: at) }
                return refused()
            }
            betweenTakeAndIssue?()
            guard let issued = try? tokens.issue(now: at) else { return refused() }
            guard lock.withLock({ revocations }) == before else {
                try? tokens.drop(issued.token)
                onChange?()
                return refused()
            }
            note("a pairing code was taken: a web token issued")
            // Kept for the origin it was taken on alone (127.0.0.1 and localhost are two origins to the browser).
            if let authority = tokenAuthority, let scope = scope(authority, origin: origin, login: login) {
                authority.pages.issued(scope: scope, token: issued.token, until: issued.expiresAt)
            }
            // The loopback page's gate (the only one with `acting`): the pairing waits for the terminal's confirmation,
            // the page shows its phrase meanwhile and reads and drafts.
            var phrase: String?
            if acting != nil {
                let pairing = PagePairing(code: code, token: issued.token, tokenEnds: issued.expiresAt, phrase: PagePairing.phrase(token: issued.token),
                                          at: at, contested: false)
                phrase = pairing.phrase
                lock.withLock {
                    pairings = pairings.filter { at.timeIntervalSince($0.value.at) < PagePairing.waits }
                    pairings[code] = pairing
                }
            }
            onChange?()
            afterAdmit?()
            var auth = Self.auth(token: issued.token, expiresAt: issued.expiresAt)
            if let phrase, case .object(var fields) = auth {
                fields["phrase"] = .string(phrase)
                auth = .object(fields)
            }
            var admission = WebAdmission(rights: Self.rights, auth: auth, token: issued.token, pairing: phrase == nil ? nil : code)
            admission.origin = origin
            admission.login = login
            return admission
        case (nil, let token?):
            guard let expiresAt = tokens.expiry(of: token, now: at) else { return refused() }
            // Only a token the vault knows (never what the token file says).
            if let authority = tokenAuthority {
                // The node just (re)started and its vault hasn't answered yet: nothing is known of any token, so none is
                // refused for good (a page told `auth` forgets its token and says "Not paired"); it connects again. The
                // tailnet's gate too (the security review's N5): the words give no right, the token is live in the file.
                if !authority.pages.vaultAnswered {
                    note("a web connection came before the vault's first answer: told to connect again")
                    return .ended(Self.vaultStarting)
                }
                guard let scope = scope(authority, origin: origin, login: login), authority.pages.admits(scope: scope, token: token) else {
                    // A live token the vault forgot (held earlier while this server ran, or issued before the host and its
                    // vault started) and holds under no scope now: the vault started over (on Linux it lives in the host's
                    // memory only), so this page's pairing is gone; said so, not as a revoke. Any other is refused as ever.
                    if !bindsLogin, authority.pages.forgot(token: token, issuedAt: tokens.issued(of: token)) {
                        note("a web connection's token is the node's but its vault no longer knows it (the vault started over): told to pair again")
                        return .ended(Self.vaultForgot)
                    }
                    if bindsLogin, authority.pages.admits(scope: authority.scope, token: token) {
                        note("a tailnet page's token kept before pairings were bound to the Tailscale login was refused: pair again (`vibeswitcher web --tailnet`)")
                    }
                    return refused()
                }
            }
            // Watching and acting only with the secret a confirmed pairing gave (from the page's memory), live in the
            // vault's list as this server keeps it.
            let secret = args["act"]?.string.flatMap { $0.utf8.count <= 64 ? $0 : nil }
            var rights = Self.rights
            if let acting, acting.watches(token: token, secret: secret) {
                rights.insert(.watch)
                if acting.acts(token: token, secret: secret, origin: origin) { rights.insert(.act) }
            }
            afterAdmit?()
            var auth = Self.auth(token: nil, expiresAt: expiresAt, rights: rights)
            // A confirmed page shows its pairing's words (a terminal names it by them: `web --passkey`).
            if rights.contains(.watch), case .object(var fields) = auth {
                fields["phrase"] = .string(PagePairing.phrase(token: token))
                auth = .object(fields)
            }
            var admission = WebAdmission(rights: rights, auth: auth, token: token, act: rights.contains(.watch) ? secret : nil)
            admission.origin = origin
            admission.login = login
            return admission
        default:
            return refused()
        }
    }

    /// A lasting proof's admission (`LastingPairing`): the key kept for this origin while lasting, its signature over this
    /// origin, its time in the window and its nonce new. Then the page is paired again: its tab's token reused while it
    /// is live and the vault's (else a new one, kept for the origin), and a confirmed pairing made for it until the
    /// token's end, its secret sent once in `hello.auth` (`act`). A key the vault doesn't keep for this origin (as it
    /// answered) is told so for good (`lastingEnded`); anything else is refused as every auth is.
    private func admitLasting(_ value: NodeWire.Value, token given: String?, origin: String?, at: Date) -> WebAdmission? {
        guard let acting, let authority = tokenAuthority, let origin, let proof = LastingPairing.Proof(value) else { return refused() }
        let key: P256.Signing.PublicKey
        switch acting.lasting(id: proof.id, origin: origin) {
        case .notYet: return refused()
        case .unknown:
            note("a page's lasting proof named no key kept for it: it is told its lasting pairing ended")
            return .ended(Self.lastingEnded)
        case .key(let kept): key = kept
        }
        let signedAt = Date(timeIntervalSince1970: Double(proof.at) / 1000)
        guard proof.signed(by: key, origin: origin), lastingNonces.take(proof.nonce, keyID: proof.id, at: signedAt, now: at) else { return refused() }
        let before = lock.withLock { revocations }
        guard let scope = scope(authority, origin: origin) else { return refused() }
        // This key's pairing while it lives (its token held and the vault's, its pairing watching): shared, not made again.
        var token: String, expiresAt: Date, secret: String
        if let held = lock.withLock({ lastingSessions[proof.id] }), tokens.expiry(of: held.token, now: at) != nil,
           authority.pages.admits(scope: scope, token: held.token), acting.watches(token: held.token, secret: held.secret) {
            (token, expiresAt, secret) = (held.token, held.ends, held.secret)
        } else {
            // The tab's token, while it is live and the vault's for this origin: a reload doesn't spend another.
            if let given, let ends = tokens.expiry(of: given, now: at), authority.pages.admits(scope: scope, token: given) {
                (token, expiresAt) = (given, ends)
            } else {
                guard let issued = try? tokens.issue(now: at) else { return refused() }
                (token, expiresAt) = (issued.token, issued.expiresAt)
                authority.pages.issued(scope: scope, token: token, until: expiresAt)
            }
            secret = acting.confirmed(token: token, tokenEnds: expiresAt, lasting: true, provenBy: proof.id)
            lock.withLock {
                lastingSessions = lastingSessions.filter { $0.value.ends > at }
                if lastingSessions.count >= LeadVaultV2.lastingKeysKept, let oldest = lastingSessions.min(by: { $0.value.ends < $1.value.ends }) {
                    lastingSessions[oldest.key] = nil
                }
                lastingSessions[proof.id] = (token, secret, expiresAt)
            }
        }
        // A revoke since the key was looked at: nothing it made stands.
        guard lock.withLock({ revocations }) == before, case .key = acting.lasting(id: proof.id, origin: origin) else {
            acting.dropPairing(key: ActingPages.key(token: token, secret: secret))
            lock.withLock {
                if lastingSessions[proof.id]?.token == token { lastingSessions[proof.id] = nil }
            }
            if token != given {
                authority.pages.dropPage(scope: scope, token: token)
                try? tokens.drop(token)
            }
            onChange?()
            return refused()
        }
        onChange?()
        afterAdmit?()
        var rights = Self.rights.union(.watch)
        if acting.acts(token: token, secret: secret, origin: origin) { rights.insert(.act) }
        var auth = Self.auth(token: token, expiresAt: expiresAt, rights: rights, act: secret)
        if case .object(var fields) = auth {
            fields["phrase"] = .string(PagePairing.phrase(token: token))
            fields["lasting"] = .bool(true)
            auth = .object(fields)
        }
        var admission = WebAdmission(rights: rights, auth: auth, token: token, act: secret)
        admission.origin = origin
        return admission
    }

    /// Where a taken code's pairing stands, for the terminal that made it (`web.pairing`).
    public enum PairingState: Equatable, Sendable {
        /// Not taken yet (or it ran out: the terminal's own clock says).
        case waiting
        case taken(phrase: String, contested: Bool)
    }

    public func pairing(code: String) -> PairingState {
        let at = now()
        return lock.withLock {
            guard let pairing = pairings[code], at.timeIntervalSince(pairing.at) < PagePairing.waits else { return .waiting }
            return .taken(phrase: pairing.phrase, contested: pairing.contested)
        }
    }

    /// The pairing of `code`, taken out (`web.confirm`): once only.
    public func takePairing(code: String) -> PagePairing? {
        let at = now()
        return lock.withLock {
            guard let pairing = pairings.removeValue(forKey: code), at.timeIntervalSince(pairing.at) < PagePairing.waits else { return nil }
            return pairing
        }
    }

    /// A taken code tried again: its pairing marked contested.
    private func contest(_ code: String, now: Date) {
        let candidate = WebTokens.digest(code)
        lock.withLock {
            takenCodes = takenCodes.filter { $0.until > now }
            guard let taken = takenCodes.first(where: { WebTokens.same($0.digest, candidate) }) else { return }
            // Said to the terminal waiting on it (`web.pairing`), not in the log: every refusal notes the same line.
            pairings[taken.id]?.contested = true
        }
    }

    /// One note for every refusal, saying nothing of why.
    private func refused() -> WebAdmission? {
        note("a web connection's auth was refused")
        return nil
    }

    /// Whether `code` is a live code's: its id, and it is taken (dropped) when it is. Every live code compared, none
    /// skipped. A taken code is remembered a while, so a second try with it is said (`contest`).
    private func take(_ code: String, now: Date) -> String? {
        let candidate = WebTokens.digest(code)
        return lock.withLock {
            codes = codes.filter { $0.expiresAt > now }
            var found: Int?
            for (index, live) in codes.enumerated() where WebTokens.same(live.digest, candidate) && found == nil { found = index }
            guard let found else { return nil }
            codes.remove(at: found)
            liveCodes.taken(code)
            let id = PagePairing.codeID(digest: candidate)
            takenCodes = takenCodes.filter { $0.until > now } + [(candidate, id, now.addingTimeInterval(PagePairing.waits))]
            return id
        }
    }

    /// `hello`'s `auth`: the rights, the token (only in answer to a code) and when it runs out.
    static func auth(token: String?, expiresAt: Date, rights: LiveRights = WebAccess.rights, act: String? = nil) -> NodeWire.Value {
        var fields: [String: NodeWire.Value] = ["rights": .array(names(rights).map(NodeWire.Value.string)), "expiresAt": .date(expiresAt)]
        // The acting secret, once, in answer to the pairing (the page keeps it in its memory only).
        if let act { fields["act"] = .string(act) }
        if let token { fields["token"] = .string(token) }
        return .object(fields)
    }

    /// The rights' names on the wire, in order.
    public static func names(_ rights: LiveRights) -> [String] {
        [(LiveRights.read, "read"), (LiveRights.draft, "draft"), (LiveRights.watch, "watch"), (LiveRights.act, "act")].filter { rights.contains($0.0) }.map(\.1)
    }

    // MARK: What a web connection may send

    /// Why a web connection with `rights` may not send `request` (nil: it may): a kind no server names is
    /// `unknown-kind`; a read kind needs `read` and a draft kind `draft`; every other kind is `voice`, whatever the
    /// token: a web client is never the user's voice (LW-D6), nor the lead's tool server. A terminal's kinds are
    /// `unknown-kind` but on a server that takes them (`terminals`), where they need `read`: the user's node's
    /// terminals are watched only (`TerminalRelay.Mode.watch`), a scratch server's may be typed into (LW-D12).
    public static func refusal(for request: NodeWire.Request, rights: LiveRights, terminals: Bool = false) -> NodeWire.Reply? {
        Principal.page(rights, terminals: terminals).refusal(request)
    }

    /// The kinds a web connection with `rights` may send that this server takes: `hello`'s `kinds` on a WebSocket.
    public static func kinds(for rights: LiveRights) -> [String] { Principal.page(rights, terminals: false).kinds }
}

/// What an acting page's connection came in with: its token and its acting secret.
public struct PageCredentials: Sendable, Equatable {
    public var token: String
    public var act: String?
    /// The name it came on (`localhost:PORT` is the one a passkey works on).
    public var origin: String?
    /// Which connection, one number per connection the screen opened (a passkey's registration is one connection's).
    public var connection: UInt64
    public init(token: String, act: String?, origin: String? = nil, connection: UInt64 = 0) {
        self.token = token
        self.act = act
        self.origin = origin
        self.connection = connection
    }
}

/// What stands between the listener and the hub (I1 hands the listener one around the hub): every request a web
/// connection sends is judged by `WebAccess.refusal(for:rights:)` before any handler sees it, and a refused one is
/// answered here and goes no further. What isn't a request (not JSON, not an object) goes on, for the hub to close.
public final class WebRequestScreen: WebSocketHandler, @unchecked Sendable {
    private let inner: WebSocketHandler
    private let note: @Sendable (String) -> Void
    /// A refusal of an errand kind goes to the log alone (the server's `sayPrivately`), never the health digest `status`
    /// shows any session: chosen by the request's kind, never by the line's words.
    private let privately: @Sendable (String) -> Void
    /// A server with terminals (the user's node's watched, a scratch server's typed: LW-D12): the terminal's kinds go
    /// on to the hub.
    private let terminals: Bool
    private let lock = NSLock()
    /// Each connection's peer, resolved at its open (`Principal.page`), with its token and acting secret (an acting
    /// page's requests are judged and marked with them) and the connection (an acting one is closed when acting ends).
    private var opens: [ObjectIdentifier: Open] = [:]
    private var connections: UInt64 = 0
    private var actingHandler: (@Sendable (NodeWire.Request, PageCredentials, LiveTransport) -> Void)?
    private var actingPages: ActingPages?

    struct RefusalCount {
        let until: ContinuousClock.Instant
        var count = 1

        func summary(_ line: String) -> String { "\(line) (count \(count))" }
    }

    struct Open {
        // Only term.open, keyed by its fixed, node-generated refusal lines. A new request id never creates a bucket.
        var terminalRefusals: [String: RefusalCount] = [:]
        var principal: Principal
        var credentials: PageCredentials?
        /// A pairing taken on this connection and waiting for the terminal's confirmation: its code id.
        var pairing: String?
        /// Its confirmation said lasting (`web.confirm` while `web_pairing` is lasting): it may keep one key
        /// (`web.lasting`), once.
        var lastingOffer = false
        weak var transport: LiveTransport?
        /// A serve reader's projection (`ServeProjection`): what the hub and the requests are handed in place of the
        /// listener's transport, so every frame they send it passes the reader's allowlist.
        var projected: ServeProjection?
        /// A page's on the tailnet's screen (`masking`): what the hub and the requests are handed in place of the
        /// listener's transport, so every frame they send it is masked (`TailnetMask`). Held here (`transport`
        /// is weak, and is this).
        var masked: TailnetMask?
    }

    /// Where an acting page's user's request goes (`Principal.Route.pageVoice`), with its credentials: `NodeLive` sets it
    /// on the loopback page's screen alone. Unset (the tailnet's screen), such a request is refused whatever the rights.
    public var onPageVoice: (@Sendable (NodeWire.Request, PageCredentials, LiveTransport) -> Void)? {
        get { lock.withLock { actingHandler } }
        set { lock.withLock { actingHandler = newValue } }
    }

    /// Where a confirmed pairing's passkey request goes (`Principal.Route.pagePaired`), with its credentials: the loopback
    /// page's screen alone (`NodeLive`).
    public var onPagePaired: (@Sendable (NodeWire.Request, PageCredentials, LiveTransport) -> Void)? {
        get { lock.withLock { pairedHandler } }
        set { lock.withLock { pairedHandler = newValue } }
    }
    private var pairedHandler: (@Sendable (NodeWire.Request, PageCredentials, LiveTransport) -> Void)?

    /// One message to every connection whose pairing watches, on the origin a passkey works on: how many.
    public func toPasskeyPages(_ message: Data) -> Int {
        let pages = lock.withLock { () -> [(LiveTransport, PageCredentials)] in
            opens.values.compactMap { open in open.transport.flatMap { t in open.credentials.map { (t, $0) } } }
        }.filter { ActingPages.passkeyHost($0.1.origin) && actingPages?.watches(token: $0.1.token, secret: $0.1.act) == true }
        for (transport, _) in pages { transport.send(Data(message.last == 0x0A ? message.dropLast() : message)) }
        return pages.count
    }

    /// One message to the connections of the confirmed page at localhost whose pairing's phrase is `phrase` (the page a
    /// terminal named): its token's digest, or nil when none (or two pages show the same words).
    public func toPasskeyPage(_ phrase: String, _ message: Data) -> String? {
        let pages = lock.withLock { () -> [(LiveTransport, PageCredentials)] in
            opens.values.compactMap { open in open.transport.flatMap { t in open.credentials.map { (t, $0) } } }
        }.filter { ActingPages.passkeyHost($0.1.origin) && actingPages?.watches(token: $0.1.token, secret: $0.1.act) == true
            && PagePairing.phrase(token: $0.1.token) == phrase }
        let tokens = Set(pages.map(\.1.token))
        guard tokens.count == 1, let token = tokens.first else { return nil }
        for (transport, _) in pages { transport.send(Data(message.last == 0x0A ? message.dropLast() : message)) }
        return ActingPages.digest(token)
    }

    /// What says, at each request, whether an acting connection still acts (`ActingPages.acts`: its pairing's end, an
    /// off, a revoke count at once); unset, none acts.
    public var acting: ActingPages? {
        get { lock.withLock { actingPages } }
        set { lock.withLock { actingPages = newValue } }
    }

    /// The admission a connection came in under (the listener's transport keeps it; a test's says its own).
    /// Set once, before any connection opens: a test's own stands in for the listener's (`NodeLive`'s screens).
    var admissionOf: @Sendable (LiveTransport) -> WebAdmission?

    /// Set (the tailnet page's screen, `NodeLive`'s), every frame its pages are sent is masked (`TailnetMask`), with
    /// these live pairing codes: the node's.
    private let masking: PairingCodes?

    /// `masking`: the tailnet page's screen's, the node's live pairing codes: what its pages are sent is masked
    /// (`TailnetMask`). Nil (the loopback page's screen), sent whole.
    public init(_ inner: WebSocketHandler, terminals: Bool = false, note: @escaping @Sendable (String) -> Void = { _ in },
                privately: (@Sendable (String) -> Void)? = nil, admissionOf: (@Sendable (LiveTransport) -> WebAdmission?)? = nil,
                masking: PairingCodes? = nil) {
        self.inner = inner
        self.masking = masking
        self.terminals = terminals
        self.note = note
        self.privately = privately ?? note
        self.admissionOf = admissionOf ?? { ($0 as? NodeWebTransport)?.admission }
    }

    /// A page connection's rights as the hub holds them: a token that reads reads the user's errand cards and the shows
    /// too (`LiveRights.errandCards`, `LiveRights.shows`: the errands design's slices 1 and 1a), which no Unix socket's
    /// connection is given.
    static func pageRights(_ rights: LiveRights) -> LiveRights {
        rights.contains(.read) ? rights.union([.errandCards, .shows]) : rights.subtracting([.errandCards, .shows])
    }

    public func opened(_ transport: LiveTransport, rights given: LiveRights) {
        let admission = admissionOf(transport)
        // A serve reader (`ServeGate`): `serve.reader`, reading alone (no errand cards, no shows), every frame it is sent
        // projected.
        if admission?.reader == true {
            let projected = ServeProjection(transport)
            lock.withLock {
                connections &+= 1
                opens[ObjectIdentifier(transport)] = Open(principal: .serveReader, credentials: nil, pairing: nil, transport: transport, projected: projected)
            }
            return inner.opened(projected, rights: ServeGate.rights)
        }
        var effective = given
        if let acting = lock.withLock({ actingPages }), let admission {
            if effective.contains(.watch), !acting.watches(token: admission.token, secret: admission.act) {
                effective.remove(.watch)
                effective.remove(.act)
            } else if effective.contains(.act), !acting.acts(token: admission.token, secret: admission.act, origin: admission.origin) {
                effective.remove(.act)
            }
        }
        let rights = Self.pageRights(effective)
        // A page on the tailnet's screen (`masking`): every frame it is sent masked, the hub handed the mask alone.
        let shown: LiveTransport = lock.withLock {
            connections &+= 1
            let credentials = admission.map { [connections] in PageCredentials(token: $0.token, act: $0.act, origin: $0.origin, connection: connections) }
            let masked = masking.map { TailnetMask(transport, codes: $0) }
            opens[ObjectIdentifier(transport)] = Open(principal: .page(rights, terminals: terminals), credentials: credentials,
                                                      pairing: admission?.pairing, transport: masked ?? transport, masked: masked)
            return masked ?? transport
        }
        inner.opened(shown, rights: rights)
    }

    private func say(about kind: String, on transport: LiveTransport, _ line: String) {
        guard kind == "term.open" else {
            return (Requests.errandKinds.contains(kind) || Requests.showKinds.contains(kind) ? privately : note)(line)
        }
        let id = ObjectIdentifier(transport)
        let ready: String? = lock.withLock {
            guard opens[id] != nil else { return line }
            let now = ContinuousClock.now
            let previous = opens[id]?.terminalRefusals[line]
            if let previous, now < previous.until {
                opens[id]?.terminalRefusals[line]?.count += 1
                return nil
            }
            opens[id]?.terminalRefusals[line] = RefusalCount(until: now + .seconds(60))
            return previous?.summary(line)
        }
        if let ready { note(ready) }
    }

    /// The node's regular sweep writes completed windows even when a page stays connected and never asks again.
    func flushTerminalRefusals(at now: ContinuousClock.Instant = .now) {
        let ready = lock.withLock {
            var lines: [String] = []
            for (id, open) in opens where !open.terminalRefusals.isEmpty {
                for (line, batch) in open.terminalRefusals where now >= batch.until {
                    opens[id]?.terminalRefusals[line] = nil
                    lines.append(batch.summary(line))
                }
            }
            return lines
        }
        ready.forEach(note)
    }

    public func text(_ message: Data, on given: LiveTransport) {
        let (open, handler, acting) = lock.withLock { (opens[ObjectIdentifier(given)], actingHandler, actingPages) }
        // A masked page's connection is told everything through its mask (`TailnetMask`), refusals too.
        let transport: LiveTransport = open?.masked ?? given
        guard case .request(let request) = NodeWire.unwrap(message) else { return inner.text(message, on: transport) }
        let principal = open?.principal ?? .page([], terminals: terminals)
        if principal == .serveReader { return readerText(message, request, open: open, on: given) }
        // A read that is the node's own page's alone (`Principal.loopbackKinds`: who reads this node from elsewhere):
        // refused before dispatch on any other screen, whatever the token's rights.
        if Principal.loopbackKinds.contains(request.kind), !loopback {
            say(about: request.kind, on: given, "refused \(ConfigSeal.inert(request.kind, limit: 80)) from a web connection: not the node's own page")
            return transport.send(Data(NodeWire.line(NodeWire.Reply(re: request.id, error: .init(.voice, Principal.loopbackRefusal(request.kind)))).dropLast()))
        }
        let route = principal.route(request.kind)
        // A Mac window is paired: a page that isn't its own only reads, so every acting request from it ends here with one plain line.
        if route == .pageVoice || route == .pagePaired, let acting, let credentials = open?.credentials,
           acting.browserBlocked(token: credentials.token, secret: credentials.act) {
            say(about: request.kind, on: given, "refused \(ConfigSeal.inert(request.kind, limit: 80)) from a browser page: the node is view-only for browsers while the Vibe Node app is paired")
            return transport.send(Data(NodeWire.line(NodeWire.Reply(re: request.id, error: .init(.voice, ActingPages.viewOnlyLine))).dropLast()))
        }
        if route == .pageVoice {
            // Judged again at each request: still acting as the vault's list stands now (its end, the level, a revoke).
            if let handler, let acting, let credentials = open?.credentials, acting.acts(token: credentials.token, secret: credentials.act, origin: credentials.origin) {
                return handler(request, credentials, transport)
            }
            say(about: request.kind, on: given, "refused \(ConfigSeal.inert(request.kind, limit: 80)) from a web connection: it doesn't act (now)")
            return transport.send(Data(NodeWire.line(NodeWire.Reply(re: request.id, error: .init(.actsEnded, Self.notActing))).dropLast()))
        }
        if route == .pagePaired {
            // A confirmed pairing's, judged at each request too.
            let paired = lock.withLock { pairedHandler }
            if let paired, let acting, let credentials = open?.credentials, acting.watches(token: credentials.token, secret: credentials.act) {
                // A lasting key: only on the connection a lasting confirmation was offered to, once (`takeLastingOffer`).
                if request.kind == Self.lastingKind, !takeLastingOffer(given) {
                    let refusal = NodeWire.Reply(re: request.id, error: .init(.voice, Self.noLastingOffer))
                    return transport.send(Data(NodeWire.line(refusal).dropLast()))
                }
                return paired(request, credentials, transport)
            }
            return transport.send(Data(NodeWire.line(NodeWire.Reply(re: request.id, error: .init(.actsEnded, Self.notActing))).dropLast()))
        }
        if route == .terminal {
            // Watching too, judged at each request against the confirmed pairing.
            guard let acting, let credentials = open?.credentials, acting.watches(token: credentials.token, secret: credentials.act) else {
                say(about: request.kind, on: given, "refused \(ConfigSeal.inert(request.kind, limit: 80)) from a web connection: its pairing doesn't watch (now)")
                return transport.send(Data(NodeWire.line(NodeWire.Reply(re: request.id, error: .init(.actsEnded, Self.notActing))).dropLast()))
            }
        }
        guard let refused = principal.refusal(request) else {
            // What a masked page asks is recorded (its reply masked by its kind) and its chat never resumed.
            guard let masked = open?.masked else { return inner.text(message, on: transport) }
            let asked = masked.ask(request)
            return inner.text(asked == request ? message : NodeWire.message(asked), on: masked)
        }
        say(about: request.kind, on: given, "refused \(ConfigSeal.inert(request.kind, limit: 80)) from a web connection: \(refused.error?.code ?? "")")
        transport.send(Data(NodeWire.line(refused).dropLast()))
        if refused.error?.code == NodeWire.Code.unknownKind.rawValue, request.must == true {
            transport.close(code: "must", reason: "a request this server must understand and doesn't")
        }
    }

    /// A serve reader's request: refused before dispatch off its allowlist (`Principal.readerKinds`); a subscription
    /// only to a stream of the read view (`ServeProjection.collections`); what goes on is handed the reader's projection,
    /// never its transport.
    private func readerText(_ message: Data, _ request: NodeWire.Request, open: Open?, on transport: LiveTransport) {
        guard let projected = open?.projected else {
            return transport.close(code: "revoked", reason: "this reader's connection isn't known here")
        }
        if let refused = Principal.serveReader.refusal(request) {
            say(about: request.kind, on: transport, "refused \(ConfigSeal.inert(request.kind, limit: 80)) from a serve reader: \(refused.error?.code ?? "")")
            transport.send(Data(NodeWire.line(refused).dropLast()))
            if refused.error?.code == NodeWire.Code.unknownKind.rawValue, request.must == true {
                transport.close(code: "must", reason: "a request this server must understand and doesn't")
            }
            return
        }
        if request.kind == "subscribe" {
            guard let collection = request.args?["collection"]?.string, let sub = request.args?["sub"]?.string,
                  Self.readerMaySubscribe(collection) else {
                let reply = NodeWire.Reply(re: request.id, error: .init(.voice, "a device over Tailscale reads the sessions, cards, boards, status and chats only"))
                return transport.send(Data(NodeWire.line(reply).dropLast()))
            }
            projected.subscribed(sub, to: collection)
        }
        inner.text(message, on: projected)
    }

    /// The mask the hub was handed for `transport`'s connection (a page's on the tailnet's screen), or nil (tests).
    func mask(of transport: LiveTransport) -> TailnetMask? {
        lock.withLock { opens[ObjectIdentifier(transport)]?.masked }
    }

    /// Whether a serve reader may subscribe to `collection`.
    static func readerMaySubscribe(_ collection: String) -> Bool { ServeProjection.collections.contains(collection) }

    /// What a page that doesn't act or watch (any more) is told for a user's request or a terminal.
    public static let notActing = "this page doesn't act or watch now: pair it again with `vibeswitcher web` and confirm it in the terminal"

    /// The kind a page keeps its lasting key with.
    public static let lastingKind = "web.lasting"
    /// What a page that wasn't offered to keep a key (or kept one already) is told.
    public static let noLastingOffer = "a page keeps a lasting key only right after its confirmation in a terminal while web_pairing is lasting"

    /// Whether `transport`'s connection was offered to keep a lasting key, the offer taken (once).
    func takeLastingOffer(_ transport: LiveTransport) -> Bool {
        lock.withLock {
            guard opens[ObjectIdentifier(transport)]?.lastingOffer == true else { return false }
            opens[ObjectIdentifier(transport)]?.lastingOffer = false
            return true
        }
    }

    /// Whether the connection that took pairing `code` is open (the terminal's confirmation needs it).
    public func holdsPairing(_ code: String) -> Bool {
        lock.withLock { opens.values.contains { $0.pairing == code && $0.transport != nil } }
    }

    /// The pairing `code`'s connection confirmed: given `secret` once (the `paired` message), its rights now `rights`
    /// (the hub told too), its requests judged with the secret from here. False when that connection is gone.
    public func confirmPairing(_ code: String, secret: String, rights: LiveRights) -> Bool {
        confirmPairing(code, secret: secret, rights: rights, lasting: false)
    }

    /// The same, `lasting`: the user's confirmation said this page stays theirs until revoked, so it is offered to keep
    /// one key (`web.lasting`, once, on this connection) and its `paired` message says so.
    public func confirmPairing(_ code: String, secret: String, rights: LiveRights, lasting: Bool) -> Bool {
        // At `confirm`, acting only on the origin a passkey works on.
        var rights = rights
        if actingPages?.level == "confirm", !ActingPages.passkeyHost(lock.withLock({ opens.values.first { $0.pairing == code }?.credentials?.origin })) {
            rights.remove(.act)
        }
        let confirmed = lock.withLock { () -> LiveTransport? in
            guard let (id, open) = opens.first(where: { $0.value.pairing == code && $0.value.transport != nil }), let transport = open.transport else { return nil }
            opens[id]?.pairing = nil
            opens[id]?.lastingOffer = lasting
            opens[id]?.credentials?.act = secret
            opens[id]?.principal = .page(rights, terminals: terminals)
            return transport
        }
        guard let transport = confirmed else { return false }
        inner.opened(transport, rights: Self.pageRights(rights))
        // The kinds it may send now, as `hello.kinds` says them.
        let kinds = Principal.page(rights, terminals: terminals).kinds
        let phrase = lock.withLock { opens[ObjectIdentifier(transport)]?.credentials?.token }.map(PagePairing.phrase(token:))
        var fields: [String: NodeWire.Value] = ["v": .int(NodeWire.version), "kind": .string("paired"), "act": .string(secret),
                                                "phrase": phrase.map(NodeWire.Value.string) ?? .null,
                                                "rights": .array(WebAccess.names(rights).map(NodeWire.Value.string)),
                                                "kinds": .array(kinds.map(NodeWire.Value.string))]
        // Only for a lasting confirmation: the page makes its key and keeps it with `web.lasting`.
        if lasting { fields["lasting"] = .bool(true) }
        let message = NodeWire.Value.object(fields)
        transport.send(Data(NodeWire.line(message).dropLast()))
        return true
    }

    /// Called, on the queue given to an end, for each connection whose watching ended: its open terminal streams are
    /// dropped (`LiveHub.endTerminals`) before it is closed, so not one more byte goes to it.
    public var onWatchEnded: (@Sendable (LiveTransport) -> Void)? {
        get { lock.withLock { watchEnded } }
        set { lock.withLock { watchEnded = newValue } }
    }
    private var watchEnded: (@Sendable (LiveTransport) -> Void)?

    /// Whether `transport`'s connection watches now, as its rights stand (marked at once when a pairing ends): the
    /// terminal relay asks it for each chunk (`TerminalRelay.watching`).
    public func watching(_ transport: AnyObject) -> Bool {
        let (open, acting) = lock.withLock { (opens[ObjectIdentifier(transport)], actingPages) }
        guard let open, case .page(let rights, _) = open.principal, rights.contains(.watch) else { return false }
        if let acting, let credentials = open.credentials {
            return acting.watches(token: credentials.token, secret: credentials.act)
        }
        return true
    }

    /// The connections `ends` picks marked at once (acting and watching taken from their rights, so no request acts and
    /// no terminal byte goes from here), then, on `queue`, their terminal streams dropped and each told `code` and closed.
    private func end(_ ends: (Open) -> Bool, code: String, reason: String, closeOn queue: DispatchQueue) {
        let (ended, dropStreams) = lock.withLock { () -> ([LiveTransport], (@Sendable (LiveTransport) -> Void)?) in
            var ended: [LiveTransport] = []
            for (id, open) in opens {
                guard case .page(let rights, let terminals) = open.principal, !rights.isDisjoint(with: [.act, .watch]), ends(open) else { continue }
                opens[id]?.principal = .page(rights.subtracting([.act, .watch]), terminals: terminals)
                if let transport = open.transport { ended.append(transport) }
            }
            return (ended, watchEnded)
        }
        guard !ended.isEmpty else { return }
        queue.async {
            for transport in ended {
                dropStreams?(transport)
                transport.close(code: code, reason: reason)
            }
        }
    }

    /// Every connection that acts or watches ended (acting turned off: every pairing dropped): marked at once, its
    /// terminal streams dropped and it closed on `closeOn` (the listener's queue); a reconnect reads and drafts.
    public func endActing(code: String, reason: String, closeOn queue: DispatchQueue) {
        end({ _ in true }, code: code, reason: reason, closeOn: queue)
    }

    /// The connections whose pairing is `key` (`ActingPages.key`) ended: its pairing couldn't be kept.
    public func endActing(key: String, closeOn queue: DispatchQueue) {
        end({ open in
            guard let credentials = open.credentials, let act = credentials.act else { return false }
            return ActingPages.key(token: credentials.token, secret: act) == key
        }, code: "acts-off", reason: "this page's pairing wasn't kept: pair it again", closeOn: queue)
    }

    /// Every open connection (acting or read-only) admitted under page token `sha256` (`ActingPages.digest`) ended:
    /// its token couldn't be kept in the vault.
    public func endToken(sha256: String, closeOn queue: DispatchQueue) {
        let (ended, dropStreams) = lock.withLock { () -> ([LiveTransport], (@Sendable (LiveTransport) -> Void)?) in
            var ended: [LiveTransport] = []
            for (id, open) in opens {
                guard let credentials = open.credentials, ActingPages.digest(credentials.token) == sha256 else { continue }
                opens[id]?.principal = .page([], terminals: terminals)
                if let transport = open.transport { ended.append(transport) }
            }
            return (ended, watchEnded)
        }
        guard !ended.isEmpty else { return }
        queue.async {
            for transport in ended {
                dropStreams?(transport)
                transport.close(code: "token-lost", reason: "this page's access wasn't kept: pair it again")
            }
        }
    }

    /// The sweep (`NodeLive.sweep`): each connection that acts or watches whose pairing no longer watches (it ran out,
    /// was evicted or dropped) ended; one that acts while the level is off now only watches.
    public func sweepPairings(closeOn queue: DispatchQueue) {
        guard let acting else { return }
        end({ open in
            guard let credentials = open.credentials else { return true }
            return !acting.watches(token: credentials.token, secret: credentials.act)
        }, code: "acts-off", reason: "this page's pairing ended: pair it again with `vibeswitcher web`", closeOn: queue)
        lock.withLock {
            for (id, open) in opens {
                guard case .page(let rights, let terminals) = open.principal, rights.contains(.act), let credentials = open.credentials,
                      !acting.acts(token: credentials.token, secret: credentials.act, origin: credentials.origin) else { continue }
                opens[id]?.principal = .page(rights.subtracting(.act), terminals: terminals)
            }
        }
    }

    /// The level changed (above off): each confirmed connection's rights as they are at it (`act` while it acts there:
    /// at `confirm`, at localhost alone), told in a `paired` message (its secret as it holds it, its rights and kinds),
    /// the hub too; on `queue` (the listener's).
    public func relevel(on queue: DispatchQueue) {
        guard let acting = actingPages else { return }
        let changed = lock.withLock { () -> [(LiveTransport, LiveRights, PageCredentials)] in
            var changed: [(LiveTransport, LiveRights, PageCredentials)] = []
            for (id, open) in opens {
                guard let transport = open.transport, let credentials = open.credentials, acting.watches(token: credentials.token, secret: credentials.act),
                      case .page(let rights, let terminals) = open.principal else { continue }
                var now = rights.union([.watch])
                if acting.acts(token: credentials.token, secret: credentials.act, origin: credentials.origin) { now.insert(.act) } else { now.remove(.act) }
                guard now != rights else { continue }
                opens[id]?.principal = .page(now, terminals: terminals)
                changed.append((transport, now, credentials))
            }
            return changed
        }
        queue.async { [weak self] in
            guard let self else { return }
            for (transport, rights, credentials) in changed {
                self.inner.opened(transport, rights: Self.pageRights(rights))
                let message = NodeWire.Value.object([
                    "v": .int(NodeWire.version), "kind": .string("paired"), "act": .string(credentials.act ?? ""),
                    "rights": .array(WebAccess.names(rights).map(NodeWire.Value.string)),
                    "kinds": .array(Principal.page(rights, terminals: self.terminals).kinds.map(NodeWire.Value.string)),
                    "phrase": .string(PagePairing.phrase(token: credentials.token)),
                ])
                transport.send(Data(NodeWire.line(message).dropLast()))
            }
        }
    }

    // MARK: Typing from the page, phase 1

    /// This screen is the loopback page's (`NodeLive`'s own): only its connections may type. The tailnet's screen
    /// (the phone's page) leaves it false, so none of its connections ever does.
    public var loopback: Bool {
        get { lock.withLock { isLoopback } }
        set { lock.withLock { isLoopback = newValue } }
    }
    private var isLoopback = false

    /// Whether a page token is admitted now (`WebAccess.holds`: the token file and the vault), set by `NodeLive`;
    /// unset, none is.
    public var admitted: (@Sendable (String) -> Bool)? {
        get { lock.withLock { admittedHook } }
        set { lock.withLock { admittedHook = newValue } }
    }
    private var admittedHook: (@Sendable (String) -> Bool)?

    /// Whether `transport`'s connection may type into the terminals it watches now (the v2 design's "Typing from the
    /// page, phase 1"), every part asked now, none kept from its connect: this is the loopback page's screen and the
    /// connection is its own, on a loopback name; its watch right stands (an end marks it at once); its token is
    /// admitted (`admitted`); the level is `trust` and its pairing lives (`ActingPages.typesNow`, one read), and, when the
    /// switch is on by a lasting pairing alone (`lastingOnly`), its pairing is the lasting browser's, proven. The switch is
    /// `PageTyping`'s, asked by the relay around this, under its lock.
    public func types(_ transport: AnyObject, lastingOnly: Bool = false) -> Bool {
        let (open, acting, admitted, loopback) = lock.withLock { (opens[ObjectIdentifier(transport)], actingPages, admittedHook, isLoopback) }
        guard loopback, let open, open.transport === transport, case .page(let rights, _) = open.principal, rights.contains(.watch),
              let credentials = open.credentials, let secret = credentials.act, Self.loopbackName(credentials.origin),
              let acting, let admitted, admitted(credentials.token) else { return false }
        // The level and the pairing in one read under the cache's lock (never three).
        return acting.typesNow(token: credentials.token, secret: secret, lastingOnly: lastingOnly)
    }

    /// Whether `host` (a connection's, `name:port`, checked at its upgrade) is one of the loopback listener's names.
    static func loopbackName(_ host: String?) -> Bool {
        guard let host else { return false }
        return host.hasPrefix("127.0.0.1:") || host.hasPrefix(WebAuthn.rpID + ":")
    }

    /// How many acting connections are open.
    public var actingCount: Int { lock.withLock { opens.values.filter { $0.principal.acts && $0.transport != nil }.count } }

    public func binary(_ message: Data, on transport: LiveTransport) {
        let open = lock.withLock { opens[ObjectIdentifier(transport)] }
        // A serve reader sends no binary frame (the terminal's only): closed.
        if open?.principal == .serveReader {
            return transport.close(code: "not-request", reason: "a reader sends no binary frame")
        }
        inner.binary(message, on: open?.masked ?? transport)
    }

    public func closed(_ transport: LiveTransport) {
        let open = lock.withLock { opens.removeValue(forKey: ObjectIdentifier(transport)) }
        if let open {
            for (line, batch) in open.terminalRefusals { note(batch.summary(line)) }
        }
        inner.closed(open?.projected ?? open?.masked ?? transport)
    }
}
