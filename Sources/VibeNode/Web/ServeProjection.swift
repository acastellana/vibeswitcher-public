import Foundation
import VibeCore

/// A serve reader's outbound projection (the seamless design's I1): every frame the hub or the requests send a
/// `serve.reader` passes here first, and only what the reader's allowlist reads leaves. The replies to its requests (each
/// one on `Principal.readerKinds`, judged before dispatch), and the snapshots and deltas of the subscriptions it made to
/// the read view's streams (`collections`): the sessions, the cards (questions are cards), the boards, the node's status
/// and the chats. Anything else (an errand's or a show's event, a pairing's, a passkey's, a notice, a frame of a
/// subscription it didn't make here) is dropped, whatever sends it. Masking is slice 4's (`Redaction`), on top.
public final class ServeProjection: LiveTransport, @unchecked Sendable {
    /// The collections a reader may subscribe to (`LiveHub`'s streams): the session, chat, card, question, board, status
    /// and usage events of the read view.
    public static let collections: Set<String> = ["sessions", "cards", "boards", "node", "chat"]

    private let inner: LiveTransport
    private let lock = NSLock()
    /// The reader's subscriptions passed on to the hub, by its name for each: their collection.
    private var subs: [String: String] = [:]
    private var droppedCount = 0

    public init(_ inner: LiveTransport) {
        self.inner = inner
    }

    /// The transport it wraps (the listener's).
    public var wrapped: LiveTransport { inner }

    /// How many frames it dropped (tests).
    public var dropped: Int { lock.withLock { droppedCount } }

    /// A subscription the screen passed on: `sub` of `collection`, one of `collections`.
    func subscribed(_ sub: String, to collection: String) {
        guard Self.collections.contains(collection) else { return }
        lock.withLock { subs[sub] = collection }
    }

    /// Whether `message` (one compact JSON object) is the reader's to see.
    func permits(_ message: Data) -> Bool {
        guard let frame = NodeWire.decode(NodeWire.Value.self, message), let fields = frame.object else { return false }
        // A reply to one of its requests (each judged on the allowlist before it went on).
        if fields["re"] != nil, fields["kind"] == nil { return true }
        let sub = fields["sub"]?.string
        let collection = sub.flatMap { name in lock.withLock { subs[name] } }
        switch fields["kind"]?.string {
        case "hello", "bye": return true
        case "snapshot": return collection != nil && fields["collection"]?.string == collection
        case "delta": return collection != nil
        default: return false
        }
    }

    public func send(_ message: Data) {
        guard permits(message) else {
            lock.withLock { droppedCount += 1 }
            return
        }
        inner.send(message)
    }

    public var writable: Bool { inner.writable }

    public var onWritable: (() -> Void)? {
        get { inner.onWritable }
        set { inner.onWritable = newValue }
    }

    public func close(code: String, reason: String) { inner.close(code: code, reason: reason) }
}
