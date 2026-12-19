import Foundation
import VibeCore

/// What a page that isn't the node's own (the tailnet page: the user's phone or another computer, `TailnetWeb`) is sent,
/// masked as the Mac's phone masks it and a reader on another device is (`ServeReader`; the decision of 2026-11-25:
/// "credentials are masked on every remote page, as the Mac's phone does, before any phone is left paired"). The tailnet
/// page's screen (`WebRequestScreen`'s `masking`, `NodeLive`'s) wraps each connection's transport in one at its open and hands the hub and the requests the wrapper alone, so every frame they send it passes here: snapshots and
/// deltas of every collection (sessions, leads, cards, boards, the node, chats, errand cards and notices, shows),
/// replies to its reads and drafts, refusals, a close's reason. Its `hello` is masked by `hello(_:codes:)` (the listener
/// sends it before the screen has the connection). The loopback page is sent everything whole.
///
/// - **Every string, keys too.** Through the live pairing codes' mask (`PairingMask`) and then `Redaction.secrets`,
///   whatever the frame's kind: a kind or a field added later is masked with no change here. Nothing is dropped: the page
///   reads and drafts with what it is sent (ids, drafts' versions, images' ids).
/// - **Whole, three things the page needs as they are and that carry no node text:** a reply's `re` (the page's own
///   request id), `hello`'s `auth` (its own token: a token-shaped string `Redaction` may know), and an image's bytes in
///   base64 (the `data` of a `chat.image` or `board.image` reply: pixels, which no text mask reads, and which masking
///   would corrupt).
/// - **Refused, what can't be masked:** base64 anywhere in a reply but an image's (a card read in parts, `questions`
///   with `part`: the card's text in base64 at `result.part.data`, split across replies) is answered with a refusal
///   here, never sent; the page reads an oversized card's stub, and the
///   card whole on the node's own page or with `vibeswitcher questions`. A frame that isn't a JSON object isn't sent.
/// - **Chats masked whole.** A chat's appended text is masked on its item's whole text (`ChatMask`), and a chat is never
///   resumed for this page (`since` is left out of its subscribe, `ask`): a snapshot seeds the items its appends are
///   masked on. A delta with an op that can't be masked as a whole isn't sent (the page sees a gap and subscribes again).
///
/// What the page sends is never masked (a draft is kept as typed: the user's words, taken in a terminal). Stated residue,
/// the readers' and v1's phone's: a secret in a shape `Redaction` doesn't know is shown; a token-shaped secret streamed a
/// few characters at a time may show its first characters before it is long enough to be known by its shape; an image's
/// pixels aren't read. From any thread.
public final class TailnetMask: LiveTransport, @unchecked Sendable {
    /// The reads whose reply's `data` is an image's bytes, sent whole.
    static let imageReads: Set<String> = ["chat.image", "board.image"]
    /// The most unanswered requests whose kinds are held.
    static let pendingAtMost = 1_024
    /// What the page is told for a card read in parts.
    static let partsRefusal = "a card this large is read whole on the node's own page or with `vibeswitcher questions`, not on another device"

    private let inner: LiveTransport
    private let codes: PairingCodes
    private let lock = NSLock()
    /// The requests it sent that are unanswered, by id: each one's kind, and the subscription it names.
    private var pending: [String: (kind: String, sub: String?)] = [:]
    /// Its chat subscriptions, by its name for each: the items it was sent.
    private var chats: [String: ChatMask] = [:]
    /// Chat subscriptions it ended (unsubscribed, or subscribed again under the name) whose next snapshot hasn't come: a
    /// delta for one, already on its way when the hub took the end, can't be masked whole, and isn't sent.
    private var ended: Set<String> = []

    /// `inner`: the admitted connection's transport; `codes`: the node's live pairing codes (the loopback page's too).
    public init(_ inner: LiveTransport, codes: PairingCodes) {
        self.inner = inner
        self.codes = codes
    }

    /// The transport it wraps (the listener's).
    public var wrapped: LiveTransport { inner }

    /// How many requests it holds the kind of (tests: one each, until its reply).
    var pendingCount: Int { lock.withLock { pending.count } }

    // MARK: Asked

    /// A request from the page, as the hub is handed it: recorded (its reply is masked by its kind); a chat's subscribe
    /// without `since` (never resumed: the ops since would append to items this page wasn't sent through here).
    public func ask(_ request: NodeWire.Request) -> NodeWire.Request {
        lock.withLock {
            let sub = request.args?["sub"]?.string
            if request.kind == "subscribe" || request.kind == "unsubscribe", let sub {
                // An earlier subscribe under its name, unanswered, forgotten: the hub never answers one replaced or
                // unsubscribed before its chat loaded (`LiveHub.subscribeChat`).
                pending = pending.filter { !($0.value.kind == "subscribe" && $0.value.sub == sub) }
                if chats.removeValue(forKey: sub) != nil {
                    if ended.count >= Self.pendingAtMost { ended.removeAll() }
                    ended.insert(sub)
                }
                if request.kind == "subscribe", request.args?["collection"]?.string == "chat" { chats[sub] = ChatMask() }
            }
            // Each is answered once, or its id is taken again. Past `pendingAtMost` unanswered, they're forgotten: a reply
            // to one is masked as any other, and an image's bytes in it aren't sent (the safe side).
            if pending.count >= Self.pendingAtMost { pending.removeAll() }
            pending[request.id] = (request.kind, sub)
        }
        guard request.kind == "subscribe", request.args?["collection"]?.string == "chat", request.args?["since"] != nil else { return request }
        var fresh = request
        fresh.args?.removeValue(forKey: "since")
        return fresh
    }

    // MARK: Framed

    /// `message` (one JSON object) as the page gets it, masked; nil when it isn't sent.
    public func frame(_ message: Data) -> Data? {
        guard let value = NodeWire.decode(NodeWire.Value.self, message), case .object(let object) = value else { return nil }
        let live = codes.codes
        let framed: [String: NodeWire.Value]?
        switch object["kind"]?.string {
        case "hello": framed = Self.hello(object, live)
        case "snapshot" where object["collection"]?.string == "chat": framed = lock.withLock { chatSnapshot(object, live) }
        case "delta": framed = lock.withLock { delta(object, live) }
        case nil where object["re"] != nil: framed = lock.withLock { reply(object, live) }
        default: framed = Self.mask(.object(object), live).object
        }
        return framed.map { NodeWire.message(NodeWire.Value.object($0)) }
    }

    /// The `hello` the listener sends a tailnet page (before the screen has the connection), masked: its `auth` whole.
    /// What isn't a JSON object isn't sent.
    public static func hello(_ message: Data, codes: PairingCodes) -> Data? {
        guard let value = NodeWire.decode(NodeWire.Value.self, message), case .object(let object) = value else { return nil }
        return NodeWire.message(NodeWire.Value.object(hello(object, codes.codes)))
    }

    private static func hello(_ object: [String: NodeWire.Value], _ live: [String]) -> [String: NodeWire.Value] {
        var hello = mask(.object(object.filter { $0.key != "auth" }), live).object ?? [:]
        if let auth = object["auth"] { hello["auth"] = auth }
        return hello
    }

    /// On `lock`.
    private func reply(_ object: [String: NodeWire.Value], _ live: [String]) -> [String: NodeWire.Value] {
        let re = object["re"] ?? .null
        let asked = re.string.flatMap { pending.removeValue(forKey: $0) }
        let kind = asked?.kind
        var result = object["result"]?.object
        // Base64: an image's bytes (its reply's `data`) go whole; base64 anywhere else (a card's part, at `part.data`)
        // can't be masked, and isn't sent.
        let image = kind.map(Self.imageReads.contains) ?? false
        let bytes = image ? result?["data"] : nil
        if case .string? = bytes { result?["data"] = nil }
        if let result, Self.holdsBytes(.object(result)) {
            return ["v": object["v"] ?? .int(NodeWire.version), "re": re, "ok": .bool(false),
                    "error": .object(["code": .string(NodeWire.Code.unsupported.rawValue), "message": .string(Self.partsRefusal)])]
        }
        var reply = object
        reply["re"] = nil
        if let result { reply["result"] = .object(result) }
        var masked = Self.mask(.object(reply), live).object ?? [:]
        masked["re"] = re
        if case .string? = bytes, var shown = masked["result"]?.object {
            // Only an image read's own `data` (its result's, at the top).
            shown["data"] = bytes
            masked["result"] = .object(shown)
        }
        // A chat's subscribe refused: no snapshot comes, and none of its items are held.
        if kind == "subscribe", object["ok"] != .bool(true), let sub = asked?.sub { chats.removeValue(forKey: sub) }
        return masked
    }

    /// On `lock`.
    private func chatSnapshot(_ object: [String: NodeWire.Value], _ live: [String]) -> [String: NodeWire.Value]? {
        guard let name = object["sub"]?.string else { return Self.mask(.object(object), live).object }
        var chat = ChatMask()
        ended.remove(name)
        var snapshot = Self.mask(.object(object.filter { $0.key != "items" }), live).object ?? [:]
        if let items = object["items"]?.array {
            snapshot["items"] = .array(items.map { item in
                item.object.map { chat.item($0, mask: { Self.mask($0, live) }) } ?? Self.mask(item, live)
            })
        }
        chats[name] = chat
        return snapshot
    }

    /// On `lock`.
    private func delta(_ object: [String: NodeWire.Value], _ live: [String]) -> [String: NodeWire.Value]? {
        // A chat's it ended, on its way when the hub took the end: not sent.
        if let name = object["sub"]?.string, ended.contains(name), chats[name] == nil, object["ops"] != nil { return nil }
        // Not a chat's (its subscribe named another collection): masked as any other frame.
        guard let name = object["sub"]?.string, var chat = chats[name] else { return Self.mask(.object(object), live).object }
        // A chat's delta without ops can't be told safely: not sent.
        guard let ops = object["ops"]?.array else { return nil }
        var delta = Self.mask(.object(object.filter { $0.key != "ops" }), live).object ?? [:]
        var masked: [NodeWire.Value] = []
        for op in ops {
            // An op that can't be masked as a whole: the delta isn't sent (the page sees a gap and subscribes again).
            guard let shown = chat.op(op, mask: { Self.mask($0, live) }, text: { ServeReader.masked($0, live) }) else { return nil }
            masked.append(shown)
        }
        chats[name] = chat
        delta["ops"] = .array(masked)
        return delta
    }

    /// Whether `value` holds a `data` string at any depth: bytes in base64, which no text mask reads.
    static func holdsBytes(_ value: NodeWire.Value) -> Bool {
        switch value {
        case .object(let fields): return fields.contains { key, field in (key == "data" && field.string != nil) || holdsBytes(field) }
        case .array(let values): return values.contains(where: holdsBytes)
        case .string, .null, .bool, .int, .double: return false
        }
    }

    // MARK: Masked

    /// `value` with every string, keys too, through both masks (`ServeReader.masked`: the live pairing codes', then
    /// `Redaction.secrets`). Nothing dropped.
    static func mask(_ value: NodeWire.Value, _ live: [String]) -> NodeWire.Value {
        switch value {
        case .string(let text): return .string(ServeReader.masked(text, live))
        case .array(let values): return .array(values.map { mask($0, live) })
        case .object(let fields):
            var out: [String: NodeWire.Value] = [:]
            for (key, field) in fields { out[ServeReader.masked(key, live)] = mask(field, live) }
            return .object(out)
        case .null, .bool, .int, .double: return value
        }
    }

    // MARK: LiveTransport

    public func send(_ message: Data) {
        if let framed = frame(message) { inner.send(framed) }
    }

    public var writable: Bool { inner.writable }

    public var onWritable: (() -> Void)? {
        get { inner.onWritable }
        set { inner.onWritable = newValue }
    }

    /// A close's reason masked too.
    public func close(code: String, reason: String) { inner.close(code: code, reason: ServeReader.masked(reason, codes.codes)) }
}
