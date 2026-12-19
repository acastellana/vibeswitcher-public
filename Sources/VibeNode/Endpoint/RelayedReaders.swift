import Foundation
import VibeCore

/// Linuxhost's user's node's end of the relay streams (the two-node design, "Readers: trusted page, relayed data,
/// revocation that holds"): the endpoint holds every admitted reader's browser connection and, for its `/ws`, sends
/// `relay.wanted` on the control socket; this node dials `relay.sock`, names the relay, and serves the stream as a
/// `serve.reader`, as the node's own listener serves a reader admitted by its serve gate:
///
/// - **What it may ask**, twice: `ServeReader.ask` (subscribe, unsubscribe and `chat.page` only; opaque reads refused;
///   a chat never resumed), then the screen's `Principal.serveReader` allowlist and its subscribable collections
///   (`ServeProjection.collections`). A message that isn't a request, a binary frame, or one past 64 KiB ends the stream.
/// - **What it is sent**: every frame the hub or the requests send it passes the screen's projection (`ServeProjection`,
///   deny by default) and then `ServeReader` (its own projection and both masks: the live pairing codes', then
///   `Redaction.secrets`, on every string), and only then the stream. `hello` goes through `ServeReader` too.
///
/// The node never holds the browser's connection: the endpoint ends it, and this stream, on a revocation; `revoke` only
/// tells this side (its stream is cut already). Nothing here admits anyone: a stream exists only for a relay id the
/// endpoint gave, on a socket only this account's connections are taken on.
public final class RelayedReaders: @unchecked Sendable {
    /// What serves a relayed reader: the screen whose every connection is a `serve.reader` (`admission`), the queue its
    /// calls are made on (the hub's), the `hello` a reader is sent first, and the node's live pairing codes.
    public struct Serving: @unchecked Sendable {
        public var handler: WebSocketHandler
        public var queue: DispatchQueue
        public var hello: @Sendable () -> Data?
        public var codes: PairingCodes

        public init(handler: WebSocketHandler, queue: DispatchQueue, hello: @escaping @Sendable () -> Data?, codes: PairingCodes) {
            self.handler = handler
            self.queue = queue
            self.hello = hello
            self.codes = codes
        }
    }

    /// A relayed reader's admission as the node's screen holds it: `serve.reader`, reading alone. The endpoint admitted
    /// it; nothing here takes a token.
    public static var admission: WebAdmission {
        var admission = WebAdmission(rights: ServeGate.rights, auth: .object(["rights": .array([.string("read")]), "reader": .bool(true)]),
                                     token: "relay")
        admission.reader = true
        return admission
    }

    /// The most streams at once: the endpoint's readers' budget.
    public static let mostStreams = NodeEndpoint.mostReaders
    /// What one stream may queue towards the endpoint before it stops being writable, and past which it closes.
    static let busyBytes = NodeWebListener.busyBytes
    static let mostQueuedBytes = 8 * NodeWebListener.busyBytes

    private let path: String
    private let serving: Serving
    private let note: @Sendable (String) -> Void
    private let lock = NSLock()
    private var streams: [String: RelayStream] = [:]
    private var stopped = false

    /// `path`: the endpoint's `relay.sock`.
    public init(path: String, serving: Serving, note: @escaping @Sendable (String) -> Void = { _ in }) {
        self.path = path
        self.serving = serving
        self.note = note
    }

    /// The relays open now, by id (tests).
    var open: [String] { lock.withLock { Array(streams.keys) } }

    /// The most requests any open stream has read and not yet handled (tests).
    var mostUnhandled: Int { lock.withLock { streams.values.map(\.mostUnhandledRequests).max() ?? 0 } }

    /// `relay.wanted`: dials `relay.sock` on a thread of its own, names `relay`, and serves the stream.
    public func wanted(device: String, relay: String) {
        guard TrustFile.isStableID(device), EndpointControl.isRelayID(relay) else { return }
        let thread = Thread { [self] in serve(relay) }
        thread.name = "relayed-reader"
        thread.stackSize = 512 * 1024
        thread.start()
    }

    /// `revoke`: the endpoint closed this relay's browser side; this side's stream is closed too, if it is still open.
    public func revoked(relay: String) {
        lock.withLock { streams[relay] }?.end()
    }

    /// Every stream ended, and none opened from here.
    public func stop() {
        let all = lock.withLock { () -> [RelayStream] in
            stopped = true
            return Array(streams.values)
        }
        all.forEach { $0.end() }
    }

    private func serve(_ relay: String) {
        guard let fd = connect() else { return note("relay: the endpoint's relay socket can't be reached") }
        let link = SocketLinkTransport(fd: fd, client: true, receiving: NodeEndpoint.mostFromBrowser, sending: NodeEndpoint.mostFromNode)
        let stream = RelayStream(relay: relay, link: link, serving: serving)
        let taken = lock.withLock { () -> Bool in
            guard !stopped, streams.count < Self.mostStreams, streams[relay] == nil else { return false }
            streams[relay] = stream
            return true
        }
        guard taken, link.send(.text(EndpointControl.relayNaming(relay))) else {
            link.close()
            if taken { lock.withLock { streams[relay] = nil } }
            return
        }
        stream.run(as: ServeReader(stream, codes: serving.codes))
        lock.withLock { if streams[relay] === stream { streams[relay] = nil } }
    }

    private func connect() -> Int32? {
        guard var address = Platform.Sockets.unixAddress(path) else { return nil }
        let made = Platform.Sockets.makeSocket(type: Platform.Sockets.stream)
        guard made >= 0 else { return nil }
        Platform.Sockets.noSigPipe(socket: made)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Foundation.connect(made, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else {
            Sys.close(made)
            return nil
        }
        return made
    }
}

/// One relayed reader's stream on the node: the transport the reader's `ServeReader` writes to. Its sends are queued
/// and written on a thread of its own, so the hub's queue never waits on the endpoint or the browser behind it; past
/// `busyBytes` it isn't writable (the hub holds its pushes), and past `mostQueuedBytes` it closes.
final class RelayStream: LiveTransport, @unchecked Sendable {
    let relay: String
    private let link: SocketLinkTransport
    private let serving: Serving
    typealias Serving = RelayedReaders.Serving

    private let condition = NSCondition()
    private var queue: [Data] = []
    private var queued = 0
    /// Closing: what is queued is written, then the link closes; nothing more is taken.
    private var closing = false
    private var ended = false
    private var owed = false
    private var whenWritable: (() -> Void)?
    /// The browser's requests read and not yet handled, now and at most (tests: never more than one).
    private var unhandled = 0
    private var mostUnhandled = 0
    var mostUnhandledRequests: Int { condition.withLock { mostUnhandled } }

    init(relay: String, link: SocketLinkTransport, serving: Serving) {
        self.relay = relay
        self.link = link
        self.serving = serving
    }

    /// Serves the stream on the calling thread until it ends, as `reader` (this stream's `ServeReader`): the writer on a
    /// thread of its own, the reader's `hello` and its opening on the hub's queue, then each message the browser sent.
    func run(as reader: ServeReader) {
        let writer = Thread { [self] in write() }
        writer.name = "relayed-reader-writer"
        writer.stackSize = 512 * 1024
        writer.start()
        let (handler, queue) = (serving.handler, serving.queue)
        queue.async { [serving] in
            if let hello = serving.hello() { reader.send(hello) }
            handler.opened(reader, rights: ServeGate.rights)
        }
        reading: while !isEnded {
            switch link.receive(within: 30) {
            case .frame(.text(let text)):
                // Fail closed: anything but a request ends the stream (no reader of the endpoint's page sends one).
                guard let request = NodeWire.decode(NodeWire.Request.self, Data(text.utf8)) else {
                    close(code: "not-request", reason: "a message that isn't a request")
                    break reading
                }
                // Handled before the next is read (this thread is never the queue's), as the node's own listener
                // does: the endpoint's one message at a time holds back to the browser, never piles on the hub.
                condition.withLock {
                    unhandled += 1
                    mostUnhandled = max(mostUnhandled, unhandled)
                }
                queue.sync {
                    guard let asked = reader.ask(request) else { return }
                    handler.text(NodeWire.message(asked), on: reader)
                }
                condition.withLock { unhandled -= 1 }
            case .frame(.binary):
                close(code: "not-request", reason: "a reader sends no binary frame")
                break reading
            case .timedOut: continue
            case .closed: break reading
            }
        }
        end()
        queue.async { handler.closed(reader) }
    }

    private var isEnded: Bool { condition.withLock { ended } }

    /// The link closed at once, whatever is queued (a revocation's, the endpoint's end, a stop).
    func end() {
        condition.withLock {
            ended = true
            queue = []
            queued = 0
            condition.broadcast()
        }
        link.close()
    }

    private func write() {
        while true {
            condition.lock()
            while queue.isEmpty, !ended, !closing { condition.wait() }
            if ended || (queue.isEmpty && closing) {
                condition.unlock()
                break
            }
            let next = queue.removeFirst()
            queued -= next.count
            let wake = owed && queued < RelayedReaders.busyBytes ? whenWritable : nil
            if wake != nil { owed = false }
            condition.unlock()
            if let wake { serving.queue.async { wake() } }
            guard link.send(.text(String(decoding: next, as: UTF8.self))) else { break }
        }
        end()
    }

    // MARK: LiveTransport

    func send(_ message: Data) {
        let overflow = condition.withLock { () -> Bool in
            guard !ended, !closing else { return false }
            guard queued + message.count <= RelayedReaders.mostQueuedBytes else { return true }
            queue.append(message)
            queued += message.count
            condition.broadcast()
            return false
        }
        if overflow { end() }
    }

    var writable: Bool {
        condition.withLock {
            guard queued >= RelayedReaders.busyBytes else { return true }
            owed = true
            return false
        }
    }

    var onWritable: (() -> Void)? {
        get { condition.withLock { whenWritable } }
        set { condition.withLock { whenWritable = newValue } }
    }

    /// `bye` with `code` and `reason` after what is queued, then the close (the reason is masked by the reader's
    /// `ServeReader` before it comes here).
    func close(code: String, reason: String) {
        condition.withLock {
            guard !ended, !closing else { return }
            let bye = NodeWebListener.bye(code: code, reason: reason)
            queue.append(bye)
            queued += bye.count
            closing = true
            condition.broadcast()
        }
    }
}
