import Foundation
import VibeCore

/// The Mac window's side on the node (docs/superpowers/specs/2026-12-08-v2-mac-window.md): `window.pair` keeps the window's
/// device key as a lasting key marked `window` after one Touch ID the node asks itself, and every act a page that key
/// proved makes (`WindowVoice`) asks Touch ID once more, with the card's own text. A browser page's levels are unchanged.

/// How long no dialog is raised for a window key after one that came to nothing (declined, cancelled, timed out or not
/// shown): `first` seconds, then twice as long after each next one, up to `cap`; an approved dialog forgets it. Per key,
/// so one key's refusals never silence another's; a key the node never saw has none. From any thread.
public final class WindowCooldown: @unchecked Sendable {
    public static let first: TimeInterval = 30
    public static let cap: TimeInterval = 600
    private let lock = NSLock()
    private var quiet: [String: (until: Date, next: TimeInterval)] = [:]
    /// Kept keys at most: the oldest quiet ones dropped past it (a key id is a request's word until the node has seen it paired).
    static let kept = 64

    public init() {}

    /// Seconds still to wait for `key`'s next dialog at `now`, or nil.
    public func remaining(_ key: String, now: Date) -> TimeInterval? {
        lock.withLock {
            guard let entry = quiet[key], entry.until > now else { return nil }
            return entry.until.timeIntervalSince(now)
        }
    }

    /// A dialog for `key` came to nothing at `now`: the next waits, and the wait after it doubles.
    public func cameToNothing(_ key: String, now: Date) {
        lock.withLock {
            let wait = quiet[key]?.next ?? Self.first
            quiet[key] = (now.addingTimeInterval(wait), min(wait * 2, Self.cap))
            if quiet.count > Self.kept, let oldest = quiet.min(by: { $0.value.until < $1.value.until })?.key { quiet[oldest] = nil }
        }
    }

    /// A dialog for `key` was approved: it starts over.
    public func approved(_ key: String) { lock.withLock { quiet[key] = nil } }
}

extension Requests {
    /// What a window's dialogs say they come from.
    static let windowName = "the Vibe Node window"

    /// The dialog's reason for a window's act (after "<program> is trying to "): what the kind does, from the window, and the
    /// card the node built (never the page's words).
    public static func windowReason(kind: String, card: String) -> String {
        "\(ApprovalVoice.action(kind)) from \(windowName): \(ConfigSeal.inert(card.trimmingCharacters(in: .whitespacesAndNewlines), limit: ApprovalVoice.cardLimit))"
    }

    /// The key a `window.pair`'s arguments carry, its id and bytes, or why not: P-256, X9.63, base64url.
    static func windowKey(_ args: [String: NodeWire.Value]?) -> (id: String, bytes: Data)? {
        guard let given = args?["publicKey"]?.string, given.utf8.count <= 200, let bytes = LeadVaultV2.base64urlBytes(given), bytes.count == 65,
              (try? P256.Signing.PublicKey(x963Representation: bytes)) != nil else { return nil }
        return (LastingPairing.id(publicKey: bytes), bytes)
    }

    /// Why a `window.pair` can't go on, before any dialog (a dialog for a pairing that can't be kept would ask the person for
    /// nothing): its key, its store, the web's gate, the setting. nil: it can.
    func windowPairRefusal(_ request: NodeWire.Request) -> NodeWire.Reply? {
        let refuse = { (code: NodeWire.Code, why: String) in NodeWire.Reply(re: request.id, error: .init(code, why)) }
        guard Self.windowKey(request.args) != nil else {
            return refuse(.badArgs, "window.pair needs publicKey: a P-256 public key, X9.63, base64url")
        }
        guard let store = request.args?["store"]?.string, LeadVaultV2.windowKeyStores.contains(store) else {
            return refuse(.badArgs, "window.pair needs store: secure-enclave or keychain, where the window's key lives")
        }
        if let approval = request.args?["approvalKey"]?.string {
            guard store == "secure-enclave", approval.utf8.count <= 200, let bytes = LeadVaultV2.base64urlBytes(approval), bytes.count == 65,
                  (try? P256.Signing.PublicKey(x963Representation: bytes)) != nil else {
                return refuse(.badArgs, "window.pair's approvalKey is a P-256 public key (X9.63, base64url) the Secure Enclave keeps")
            }
        }
        guard web?.acting != nil, let acting = actingPages else { return refuse(.refused, "this server keeps no page: no window can be paired here") }
        guard acting.pairing == "lasting" else {
            return refuse(.refused, "web_pairing is off on this node, so no window is kept: run `vibeswitcher set web_pairing lasting` once, then pair the window again")
        }
        return nil
    }

    /// `window.pair` `{publicKey, store}` (the user's voice, the dialog already agreed to, recorded): the window's key kept
    /// in the vault as a lasting key marked `window` for this node's loopback page, and the web opened so the window can
    /// load the page. `{id, port, store}`. On `queue`.
    func windowPair(_ request: NodeWire.Request, reply: @escaping (NodeWire.Reply) -> Void) {
        if let refusal = windowPairRefusal(request) { return reply(refusal) }
        guard let key = Self.windowKey(request.args), let store = request.args?["store"]?.string, let acting = actingPages, let web else {
            return reply(.init(re: request.id, error: .init(.badArgs, "window.pair needs publicKey and store")))
        }
        let (queue, note) = (self.queue, self.note)
        let approval = request.args?["approvalKey"]?.string.flatMap(LeadVaultV2.base64urlBytes)
        DispatchQueue.global(qos: .userInitiated).async {
            let kept = Result { try acting.keepLasting(publicKey: key.bytes, origin: "127.0.0.1:\(NodeWeb.port)", window: store, approvalKey: approval) }
            queue.async {
                switch kept {
                case .failure(let error):
                    note("window.pair: the window's key wasn't kept: \(error)")
                    reply(.init(re: request.id, error: .init(.refused, ConfigSeal.inert("\(error)", limit: 300))))
                case .success(let id):
                    // The listener now (a key kept makes it wanted, but on the clock): the address is `status`'s, not guessed.
                    let port: Int?
                    switch web.open() {
                    case .success(let opened): port = URL(string: opened.url)?.port
                    case .failure: port = nil
                    }
                    note("a Mac window's key kept (\(id.prefix(12)), \(store)): its page acts, each act asked at the Mac")
                    reply(.init(re: request.id, typed: WireKinds.WindowPair.Result(id: id, port: port, store: store)))
                }
            }
        }
    }
}

/// The confirmation a page proved by a window's key passes for each state change: Touch ID, asked by this node with the
/// card it built, once. One dialog at a time (the node's own: `approvalsPending`), and after one that came to nothing none
/// for this key for a growing while (`WindowCooldown`), said in the refusal the window shows.
public final class WindowVoice: PageVoice, @unchecked Sendable {
    weak var requests: Requests?
    let key: String

    public init(requests: Requests?, key: String) {
        self.requests = requests
        self.key = key
    }

    public func confirm(_ request: NodeWire.Request, page: PageAct, done: @escaping @Sendable (NodeWire.Failure?) -> Void) {
        guard let requests else { return done(.init(.voice, "this server asks no Touch ID")) }
        let key = self.key
        requests.queue.async { requests.windowAsk(request, key: key, done: done) }
    }
}

extension Requests {
    /// A window's act by its tier (`ApprovalTiers`): a read or a tier (a) act passes with nothing asked; a tier (b) act waits for
    /// the owner's signed approval (`windowSigned`, `approval.give`), then, unless the Enclave's presence was the one fingerprint,
    /// the node's own Touch ID (`windowTouch`). On `queue`.
    func windowAsk(_ request: NodeWire.Request, key: String, done: @escaping @Sendable (NodeWire.Failure?) -> Void) {
        guard NodeWire.changesState(request.kind) else { return done(nil) }
        guard ApprovalTiers.tier(request.kind) == .signed else { return done(nil) }
        windowSigned(request, key: key, done: done)
    }

    /// The node's own Touch ID for a window's act: silent checks first (the key's quiet time; one dialog at a time; the card,
    /// refused when its decisive part can't fit), then Touch ID off `queue`. On `queue`.
    func windowTouch(_ request: NodeWire.Request, key: String, done: @escaping @Sendable (NodeWire.Failure?) -> Void) {
        guard let approval else { return done(.init(.voice, "this node has no Touch ID to ask: \(Self.approvalUnset)")) }
        if let wait = windowCooldown.remaining(key, now: approvalNow()) {
            return done(.init(.voice, "a dialog came to nothing a moment ago (declined, cancelled, timed out or not shown), so none is shown for this window for "
                + "\(Int(wait.rounded(.up))) s more: click again then"))
        }
        if approvalsPending > 0 { return done(.init(.voice, Self.approvalBusy)) }
        let card: String
        switch approvalCard(request) {
        case .failure(let refusal): return done(.init(.refused, refusal.why))
        case .success(let text): card = text
        }
        let (queue, reason) = (self.queue, Self.windowReason(kind: request.kind, card: card))
        approvalsPending += 1
        approvals.async { [weak self] in
            let outcome = approval.authenticator.ask(reason)
            queue.async {
                guard let self else { return }
                self.approvalsPending -= 1
                switch outcome {
                case .approved:
                    self.windowCooldown.approved(key)
                    self.say(about: request.kind, "\(request.kind) from the window: approved at the Mac")
                    done(nil)
                case .declined(let why):
                    done(.init(.voice, "declined at the Mac (\(why)); no dialog for this window for \(Int(WindowCooldown.first)) s"))
                    self.windowCameToNothing(key)
                case .unavailable(let why):
                    done(.init(.voice, "Touch ID or the login password can't be asked here (\(why))"))
                    self.windowCameToNothing(key)
                }
            }
        }
    }
}
