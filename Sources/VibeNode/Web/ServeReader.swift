import Foundation
import VibeCore

/// A reader on one of the user's own tailnet devices (`serve.reader`, the seamless design's part 2 and slice 4, the
/// independent review's I6): what it may ask, and every frame it is sent, projected and masked before it is framed.
/// Not on the wire yet: the serve gate (slice 3) wraps an admitted connection's transport in one, hands the hub only
/// what `ask` lets go on, and the hub writes to it as to any transport.
///
/// - **Deny by default.** A frame is sent only when it is a type projected here: `hello`, `bye`, a reply to a read this
///   reader asked (`ask`), a `snapshot` or `delta` of a subscription it made, of a collection in `collections`. Any
///   other frame (a `paired` or `passkey` event, an event added later, a reply to nothing it asked, a stream it didn't
///   subscribe to, text that isn't a JSON object) is dropped, unsent. Each projection names the fields it keeps; a field
///   it doesn't name is dropped, so a field added to a frame later reaches no reader until it is projected.
/// - **Dropped structurally.** Secret and capability fields (`capabilities`: a token, an acting secret, a pairing
///   phrase, a passkey challenge, a card's `seen`) are removed from every value, never masked; `hello`'s `auth` is never
///   sent, its `kinds` are the reader's (`reads`) and its `peer` the reader's.
/// - **Opaque content excluded.** A read of an image or of a card's base64 parts (`opaque`) is refused before the hub;
///   a chat item's `images` are sent as none, and a string `data` field (bytes in base64) is dropped. No binary frame.
/// - **Both masks, on every string.** Every string of what is sent, keys included, goes through the live pairing codes'
///   mask (`PairingMask`, with this node's `PairingCodes`: a `pair=` and every live code) and then `Redaction.secrets`:
///   snapshots, deltas, replies, errors, a close's reason. A chat's appended text (`text` ops) is masked on the item's
///   whole text, so a secret split across two appends is masked as one: the reader keeps the chat items it was sent
///   (the newest `ChatStream.mostItems`), and sends the masked difference, or the whole item (`set`) when masking
///   changed what it was sent before. A chat is never resumed for a reader (`since` is left out): a snapshot seeds the
///   items its appends are masked on.
///
/// Stated residue (the design's): a secret in a shape `Redaction` doesn't know is shown; a token-shaped secret streamed
/// a few characters at a time may show its first characters before it is long enough to be known by its shape. From
/// any thread.
public final class ServeReader: LiveTransport, @unchecked Sendable {
    /// The kinds a reader may ask: reads, nothing else. `network.peer` (the two-node design's T2b, Q4 (a)): the pinned
    /// peer's card, which linuxhost's https page shows; asked as a read alone (no `reload`), its reply projected to the
    /// card (`peerCard`) and masked as every frame is.
    public static let reads = ["subscribe", "unsubscribe", "chat.page", WireKinds.NetworkPeer.kind]
    /// `reads` as the node's table holds them now, what a reader's hello lists: `network.peer` only while node links are
    /// on (`NodeLinkKinds`). Off, a reader's hello is what it was before it was on the list, and a reader that asks it
    /// anyway is answered by the screen as any kind the node doesn't take (`Principal.route`: unknown).
    public static var offered: [String] { reads.filter { KindSpec.spec($0) != nil } }
    /// The collections a reader may subscribe to: never the user's errand cards nor the shows.
    public static let collections: Set<String> = ["node", "sessions", "leads", "cards", "boards", "chat"]
    /// Reads of binary or opaque content: an image's bytes, a pasted image, a card's bytes in base64 parts
    /// (`CardRequests.cardPart`).
    public static let opaque: Set<String> = ["chat.image", "board.image", "questions", "session.attach"]
    /// Fields never sent to a reader, at any depth: secrets and capabilities.
    public static let capabilities: Set<String> = ["token", "act", "pair", "phrase", "secret", "challenge", "assertion", "credential",
                                                   "password", "auth", "attestationObject", "clientDataJSON", "authenticatorData",
                                                   "signature", "recorded"]
    /// The most reads a reader has under way at once.
    public static let pendingAtMost = 64
    /// `hello`'s `peer.why` for a reader.
    public static let why = "a reader on one of the user's own devices: it reads masked page data, and never acts, drafts or watches a terminal"
    /// What a reader is told for a read of opaque content.
    public static let opaqueRefusal = "images and other binary content aren't sent to another device"

    private struct Asked {
        var kind: String
        var sub: String?
    }

    private struct Sub {
        var collection: String
        /// A chat's items as the reader was sent them (`ChatMask`): what its `text` ops append to.
        var chat = ChatMask()
    }

    private let inner: LiveTransport
    private let codes: PairingCodes
    private let lock = NSLock()
    private var pending: [String: Asked] = [:]
    private var subs: [String: Sub] = [:]

    /// `inner`: the admitted connection's transport; `codes`: the node's live pairing codes (the loopback page's too).
    public init(_ inner: LiveTransport, codes: PairingCodes) {
        self.inner = inner
        self.codes = codes
    }

    // MARK: Asked

    /// A request from the reader: the request to hand the hub (recorded, so its reply and its stream are projected), or
    /// nil when it was refused here, its refusal sent.
    public func ask(_ request: NodeWire.Request) -> NodeWire.Request? {
        let refusal: NodeWire.Failure? = lock.withLock {
            guard Self.reads.contains(request.kind) else {
                return Self.opaque.contains(request.kind)
                    ? .init(.unsupported, Self.opaqueRefusal)
                    : .init(.unknownKind, "a reader on another device doesn't ask \(ConfigSeal.inert(request.kind, limit: 80))")
            }
            guard pending[request.id] == nil else { return .init(.badArgs, "a read with this id is under way") }
            guard pending.count < Self.pendingAtMost else { return .init(.refused, "more than \(Self.pendingAtMost) reads at once") }
            var asked = Asked(kind: request.kind)
            switch request.kind {
            case "subscribe":
                guard let sub = request.args?["sub"]?.string, let collection = request.args?["collection"]?.string else {
                    return .init(.badArgs, "subscribe needs a sub and a collection")
                }
                guard Self.collections.contains(collection) else {
                    return .init(.voice, "a reader on another device doesn't read \(ConfigSeal.inert(collection, limit: 80))")
                }
                forget(sub)
                subs[sub] = Sub(collection: collection)
                asked.sub = sub
            case "unsubscribe":
                if let sub = request.args?["sub"]?.string {
                    forget(sub)
                    subs.removeValue(forKey: sub)
                }
            case WireKinds.NetworkPeer.kind:
                // A read alone: reading root's trust file again, and dialing or closing the link by it, isn't a reader's.
                if let reload = request.args?["reload"], reload != .bool(false) {
                    return .init(.voice, "a reader on another device reads the peer's card; it doesn't reload the node's trust")
                }
            default: break
            }
            pending[request.id] = asked
            return nil
        }
        guard let refusal else {
            // The peer's card is read with no arguments: nothing a reader sends goes on with it.
            if request.kind == WireKinds.NetworkPeer.kind {
                var read = request
                read.args = [:]
                return read
            }
            // A chat is never resumed for a reader: the ops since would append text to items it never sent, which it
            // can't mask whole. Without `since` the hub sends a snapshot (or a tail from `after`), and that seeds them.
            guard request.kind == "subscribe", request.args?["collection"]?.string == "chat", request.args?["since"] != nil else { return request }
            var fresh = request
            fresh.args?.removeValue(forKey: "since")
            return fresh
        }
        let reply = NodeWire.Reply(re: request.id, error: refusal)
        if let value = NodeWire.decode(NodeWire.Value.self, NodeWire.message(reply)) {
            inner.send(NodeWire.message(Self.mask(value, codes.codes)))
        }
        return nil
    }

    /// An earlier subscribe under `sub`'s name, unanswered, forgotten: the hub never answers one replaced or unsubscribed
    /// before its chat loaded (`LiveHub.subscribeChat`), and it would count against `pendingAtMost` for good. On `lock`.
    private func forget(_ sub: String) {
        pending = pending.filter { !($0.value.kind == "subscribe" && $0.value.sub == sub) }
    }

    /// How many chat items the reader holds for `sub` (tests).
    func held(_ sub: String) -> Int { lock.withLock { subs[sub]?.chat.count ?? 0 } }

    // MARK: Framed

    /// `message` (one JSON object) as the reader may get it, or nil: not sent.
    public func frame(_ message: Data) -> Data? {
        guard let value = NodeWire.decode(NodeWire.Value.self, message), case .object(let object) = value else { return nil }
        // Each projection masks what it keeps (a chat's ops are masked on their items' whole texts, never again).
        let live = codes.codes
        let projected: [String: NodeWire.Value]?
        switch object["kind"]?.string {
        case "hello": projected = hello(object).flatMap { Self.mask(.object($0), live).object }
        case "bye": projected = Self.mask(.object(kept(object, ["v", "kind", "reason", "code"])), live).object
        case "snapshot": projected = lock.withLock { snapshot(object, live) }
        case "delta": projected = lock.withLock { delta(object, live) }
        case nil where object["re"] != nil: projected = lock.withLock { reply(object) }.flatMap { Self.mask(.object($0), live).object }
        default: projected = nil
        }
        return projected.map { NodeWire.message(NodeWire.Value.object($0)) }
    }

    private func hello(_ object: [String: NodeWire.Value]) -> [String: NodeWire.Value]? {
        var hello = kept(object, ["v", "kind", "node", "epoch", "server", "host", "rule", "assets", "plugins"])
        if let server = object["server"]?.object { hello["server"] = .object(kept(server, ["commit", "startedAt", "pid"])) }
        if let host = object["host"]?.object { hello["host"] = .object(kept(host, ["startedAt", "pid"])) }
        if let plugins = object["plugins"]?.array {
            hello["plugins"] = .array(plugins.compactMap { $0.object.map { .object(kept($0, ["id", "title"])) } })
        }
        hello["kinds"] = .array(Self.offered.map(NodeWire.Value.string))
        hello["peer"] = .object(["voice": .string("other"), "why": .string(Self.why)])
        return hello
    }

    /// On `lock`.
    private func reply(_ object: [String: NodeWire.Value]) -> [String: NodeWire.Value]? {
        guard let re = object["re"]?.string, let asked = pending.removeValue(forKey: re) else { return nil }
        guard object["ok"] == .bool(true) else {
            if let sub = asked.sub { subs.removeValue(forKey: sub) }
            var reply = kept(object, ["v", "re", "ok"])
            reply["ok"] = .bool(false)
            reply["error"] = .object(kept(object["error"]?.object ?? [:], ["code", "message"]))
            return reply
        }
        let fields: [String]
        switch asked.kind {
        case "subscribe": fields = ["sub", "mode"]
        case "chat.page": fields = ["items", "more"]
        case WireKinds.NetworkPeer.kind: fields = ["peer", "peers"]
        default: fields = []
        }
        var reply = kept(object, ["v", "re", "ok"])
        var result = kept(object["result"]?.object ?? [:], fields)
        if asked.kind == WireKinds.NetworkPeer.kind {
            // The pinned peers' cards, each projected; this node's own half of the pinning (its pin line, what it still
            // needs, the trust file's generation and words) isn't a reader's.
            result["peer"] = result["peer"].map { Self.peerCard($0) ?? .null }
            result["peers"] = result["peers"].map { .array(($0.array ?? []).compactMap(Self.peerCard)) }
        }
        reply["result"] = .object(result)
        return reply
    }

    /// A pinned peer's card as a reader may get it (`WireKinds.NetworkPeer.Peer`): each field of it, its sessions', its
    /// projects', its cards', its load's and its facts' that the projection names, nothing else; nil for a value that
    /// isn't an object. Its strings are masked with the rest of the reply.
    static func peerCard(_ value: NodeWire.Value) -> NodeWire.Value? {
        guard let card = value.object else { return nil }
        func only(_ object: NodeWire.Value?, _ fields: [String]) -> NodeWire.Value? {
            object?.object.map { .object($0.filter { fields.contains($0.key) }) }
        }
        func rows(_ list: NodeWire.Value?, _ fields: [String]) -> NodeWire.Value? {
            list?.array.map { .array($0.compactMap { only($0, fields) }) }
        }
        var kept = card.filter { ["id", "name", "open", "reachable", "since", "note", "cut", "projectsCut", "cardsCut"].contains($0.key) }
        kept["sessions"] = rows(card["sessions"], ["id", "project", "title", "state", "question", "activity", "kind"])
        kept["projects"] = rows(card["projects"], ["id", "name", "folder", "lead", "team", "cards"])
        kept["cards"] = rows(card["cards"], ["project", "title", "column"])
        kept["load"] = only(card["load"], ["load1", "load5", "cores", "memory", "running"])
        kept["node"] = only(card["node"], ["system", "commit", "started"])
        return .object(kept)
    }

    /// On `lock`.
    private func snapshot(_ object: [String: NodeWire.Value], _ live: [String]) -> [String: NodeWire.Value]? {
        guard let name = object["sub"]?.string, var sub = subs[name], object["collection"]?.string == sub.collection else { return nil }
        guard sub.collection == "chat" else {
            var snapshot = kept(object, ["v", "kind", "sub", "collection", "epoch", "seq", "entries", "truncated", "part", "final", "withheld"])
            if let entries = object["entries"]?.array { snapshot["entries"] = .array(entries.compactMap { $0.object.map { .object(kept($0, ["id", "value"])) } }) }
            if let withheld = object["withheld"]?.array {
                snapshot["withheld"] = .array(withheld.compactMap { $0.object.map { .object(kept($0, ["id", "bytes", "stub"])) } })
            }
            return Self.mask(.object(snapshot), live).object
        }
        var snapshot = Self.mask(.object(kept(object, ["v", "kind", "sub", "collection", "key", "epoch", "seq", "after", "more"])), live).object ?? [:]
        sub.chat = ChatMask()
        snapshot["items"] = .array((object["items"]?.array ?? []).compactMap(\.object).map { sub.chat.item($0, mask: { Self.mask($0, live) }) })
        subs[name] = sub
        return snapshot
    }

    /// On `lock`.
    private func delta(_ object: [String: NodeWire.Value], _ live: [String]) -> [String: NodeWire.Value]? {
        guard let name = object["sub"]?.string, var sub = subs[name] else { return nil }
        guard sub.collection == "chat" else {
            var delta = kept(object, ["v", "kind", "sub", "prev", "seq", "at", "changes"])
            if let changes = object["changes"]?.array { delta["changes"] = .array(changes.compactMap { $0.object.map { .object(kept($0, ["id", "value"])) } }) }
            return Self.mask(.object(delta), live).object
        }
        var delta = Self.mask(.object(kept(object, ["v", "kind", "sub", "prev", "seq", "at"])), live).object ?? [:]
        var ops: [NodeWire.Value] = []
        for op in object["ops"]?.array ?? [] {
            // An op that can't be masked as a whole: the delta isn't sent (the page sees a gap and subscribes again).
            guard let projected = sub.chat.op(op, mask: { Self.mask($0, live) }, text: { Self.masked($0, live) }) else { return nil }
            ops.append(projected)
        }
        subs[name] = sub
        delta["ops"] = .array(ops)
        return delta
    }

    // MARK: Masked

    /// `text` through both masks: the live pairing codes' (`live`, and `pair=`), then `Redaction.secrets`.
    static func masked(_ text: String, _ live: [String]) -> String { Redaction.secrets(in: PairingMask.mask(text, codes: live)) }

    /// `value` with every string (keys too) masked, secret and capability fields dropped, opaque content left out.
    static func mask(_ value: NodeWire.Value, _ live: [String]) -> NodeWire.Value {
        switch value {
        case .string(let text): return .string(masked(text, live))
        case .array(let values): return .array(values.map { mask($0, live) })
        case .object(let fields):
            var out: [String: NodeWire.Value] = [:]
            for (key, field) in fields {
                if capabilities.contains(key) { continue }
                // A card's `seen` (what an acting page names) and bytes in base64; a board's `seen` flag stays.
                if key == "seen" || key == "data", case .string = field { continue }
                // A chat item's images: their ids name what `chat.image` reads, which a reader may not.
                if key == "images", case .array = field { out[key] = .array([]); continue }
                out[masked(key, live)] = mask(field, live)
            }
            return .object(out)
        case .null, .bool, .int, .double: return value
        }
    }

    private func kept(_ object: [String: NodeWire.Value], _ fields: [String]) -> [String: NodeWire.Value] {
        object.filter { fields.contains($0.key) }
    }

    // MARK: LiveTransport

    public func send(_ message: Data) {
        if let framed = frame(message) { inner.send(framed) }
    }

    /// A binary frame (a terminal's): never a reader's.
    @discardableResult
    public func send(binary: Data) -> Bool { false }

    public var writable: Bool { inner.writable }

    public var onWritable: (() -> Void)? {
        get { inner.onWritable }
        set { inner.onWritable = newValue }
    }

    /// A close's reason masked too.
    public func close(code: String, reason: String) { inner.close(code: code, reason: Self.masked(reason, codes.codes)) }
}
