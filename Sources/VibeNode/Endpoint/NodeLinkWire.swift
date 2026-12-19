import Foundation
import VibeCore

/// One WebSocket message of a node link: text (a handshake message or a `ping`) or binary (a summary's bytes).
public enum NodeLinkFrame: Equatable, Sendable {
    case text(String)
    case binary(Data)
}

/// What a link's `receive` gave.
public enum NodeLinkReceived: Equatable, Sendable {
    case frame(NodeLinkFrame)
    case timedOut
    /// Closed by the other end, or by a frame this build doesn't take.
    case closed
}

/// A link's messages, whole, in both directions. On linuxhost the endpoint's own socket; on the Mac the production
/// dial path's (part 2: TLS for the pinned name); in the end-to-end tests a plain socket playing Serve. Blocking: each
/// link has a thread of its own.
public protocol NodeLinkTransport: AnyObject, Sendable {
    func send(_ frame: NodeLinkFrame) -> Bool
    func receive(within seconds: TimeInterval) -> NodeLinkReceived
    func close()
}

/// The link's handshake messages and `ping` (the two-node design, "Then both keys"), each one JSON object in one
/// spelling: a message is taken only when it is exactly what this build writes for it.
public enum NodeLinkMessage: Equatable, Sendable {
    /// Linuxhost's challenge, `C_L`.
    case challenge(Data)
    /// The Mac's key and challenge, `C_M`.
    case hello(spki: Data, challenge: Data)
    /// Linuxhost's key and its signature over `L("linux") ‖ T`.
    case proofLinux(spki: Data, signature: Data)
    /// The Mac's signature over `L("mac") ‖ T`.
    case proofMac(signature: Data)
    case ready
    case ping

    public var text: String {
        switch self {
        case .challenge(let c): return #"{"t":"challenge","c":"\#(Base64URL.encode(c))"}"#
        case .hello(let spki, let c): return #"{"t":"hello","spki":"\#(Base64URL.encode(spki))","c":"\#(Base64URL.encode(c))"}"#
        case .proofLinux(let spki, let signature):
            return #"{"t":"proof","role":"linux","spki":"\#(Base64URL.encode(spki))","sig":"\#(Base64URL.encode(signature))"}"#
        case .proofMac(let signature): return #"{"t":"proof","role":"mac","sig":"\#(Base64URL.encode(signature))"}"#
        case .ready: return #"{"t":"ready"}"#
        case .ping: return #"{"t":"ping"}"#
        }
    }

    public init?(text: String) {
        guard text.utf8.count <= 1024, let fields = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: String] else { return nil }
        func bytes(_ name: String, _ count: Int) -> Data? {
            guard let value = fields[name], let data = Base64URL.decode(value), data.count == count else { return nil }
            return data
        }
        let message: NodeLinkMessage
        switch (fields["t"], fields["role"]) {
        case ("challenge", nil):
            guard let c = bytes("c", TwoNodeTranscript.challengeBytes) else { return nil }
            message = .challenge(c)
        case ("hello", nil):
            guard let spki = bytes("spki", 91), let c = bytes("c", TwoNodeTranscript.challengeBytes) else { return nil }
            message = .hello(spki: spki, challenge: c)
        case ("proof", "linux"):
            guard let spki = bytes("spki", 91), let signature = bytes("sig", 64) else { return nil }
            message = .proofLinux(spki: spki, signature: signature)
        case ("proof", "mac"):
            guard let signature = bytes("sig", 64) else { return nil }
            message = .proofMac(signature: signature)
        case ("ready", nil): message = .ready
        case ("ping", nil): message = .ping
        default: return nil
        }
        guard message.text == text else { return nil }
        self = message
    }
}

/// The link's waits, on the steady clock (`Platform.Clock.steadyDate`): a wall clock that steps neither shortens nor
/// stretches a deadline.
enum Steady {
    static func now() -> Date { Platform.Clock.steadyDate() }
    static func left(until deadline: Date) -> TimeInterval { deadline.timeIntervalSince(now()) }

    /// Waits on `condition` (held) for a signal or `seconds`. `NSCondition` takes a wall-clock date; every caller
    /// looks at its own steady deadline again when this returns.
    static func wait(_ condition: NSCondition, seconds: TimeInterval) {
        _ = condition.wait(until: Date(timeIntervalSinceNow: max(0, seconds)))
    }
}

/// Blocking reads and writes on a socket with a deadline, for the endpoint's threads.
enum SocketIO {
    /// Up to `count` bytes within `seconds`; empty at the end of the stream; nil on a timeout or an error.
    static func read(_ fd: Int32, upTo count: Int, within seconds: TimeInterval) -> [UInt8]? {
        let deadline = Steady.now().addingTimeInterval(seconds)
        while true {
            let left = Steady.left(until: deadline)
            guard left > 0 else { return nil }
            var watched = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&watched, 1, Int32(min(left * 1000, 60_000).rounded(.up)))
            if ready < 0, errno == EINTR { continue }
            guard ready > 0 else { if ready == 0 { continue }; return nil }
            var buffer = [UInt8](repeating: 0, count: count)
            let got = Foundation.read(fd, &buffer, count)
            if got < 0, errno == EINTR || errno == EAGAIN { continue }
            guard got >= 0 else { return nil }
            return Array(buffer[0..<got])
        }
    }

    /// All of `bytes`, within `seconds`.
    static func write(_ fd: Int32, _ bytes: Data, within seconds: TimeInterval = 10) -> Bool {
        let deadline = Steady.now().addingTimeInterval(seconds)
        var sent = 0
        let all = [UInt8](bytes)
        while sent < all.count {
            let left = Steady.left(until: deadline)
            guard left > 0 else { return false }
            var watched = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let ready = poll(&watched, 1, Int32(min(left * 1000, 60_000).rounded(.up)))
            if ready < 0, errno == EINTR { continue }
            guard ready > 0 else { if ready == 0 { continue }; return false }
            let wrote = all[sent...].withUnsafeBytes { Platform.Sockets.send(fd, $0.baseAddress, $0.count) }
            if wrote < 0, errno == EINTR || errno == EAGAIN { continue }
            guard wrote > 0 else { return false }
            sent += wrote
        }
        return true
    }
}

/// A node link over a connected socket, after the HTTP upgrade: whole WebSocket messages of at most `mostBytes`,
/// never fragmented, no extension. The acceptor's end takes masked frames and writes unmasked ones (`client: false`);
/// the dialer's the reverse. Anything else closes it. Thread-safe: one reader, any writer.
///
/// A relayed reader's two halves (`NodeEndpoint`'s relay, `RelayedReaders`) use it too, each direction with its own
/// cap: what a browser sends at most the listener's 64 KiB, what the node sends at most `NodeWire.maxLine`. It holds
/// at most one message (and one read's chunk) at a time: the bytes of a frame not yet whole, never a queue.
public final class SocketLinkTransport: NodeLinkTransport, @unchecked Sendable {
    /// The largest message (the listener's 64 KiB).
    public static let mostBytes = 64 * 1024

    private let fd: Int32
    private let client: Bool
    /// The largest message taken, and the largest written; a larger one taken closes it, a larger one written is refused.
    private var receiving: Int
    private let sending: Int
    /// How long one message's write may wait for the other end to read.
    private let writeSeconds: TimeInterval
    private let writing = NSLock()
    private let state = NSLock()
    private var buffer: [UInt8]
    private var closed = false

    /// `rest`: bytes that came after the upgrade's head. `receiving` and `sending`: each direction's largest message
    /// (the link's 64 KiB both ways unless said). `writeSeconds`: a write's deadline.
    public init(fd: Int32, client: Bool, rest: [UInt8] = [], receiving: Int = SocketLinkTransport.mostBytes,
                sending: Int = SocketLinkTransport.mostBytes, writeSeconds: TimeInterval = 10) {
        self.fd = fd
        self.client = client
        self.buffer = rest
        self.receiving = receiving
        self.sending = sending
        self.writeSeconds = writeSeconds
        Platform.Sockets.noSigPipe(socket: fd)
        // Non-blocking: a write's deadline holds only so. Blocking, a send after the socket said it had room waits until
        // every byte of a big message is taken: a peer that stops reading would hold the writer's thread for ever.
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
    }

    /// The largest message taken from here on: a relay's stream takes a small first message (its naming), then the
    /// node's. Called by the one thread that reads it, or before that thread starts.
    func widen(receiving most: Int) { receiving = most }

    public func send(_ frame: NodeLinkFrame) -> Bool {
        switch frame {
        case .text(let text): return write(opcode: 0x1, Data(text.utf8))
        case .binary(let data): return write(opcode: 0x2, data)
        }
    }

    private func write(opcode: UInt8, _ payload: Data) -> Bool {
        guard payload.count <= sending else { return false }
        var frame = Data([0x80 | opcode])
        let mask: UInt8 = client ? 0x80 : 0
        if payload.count <= 125 {
            frame.append(mask | UInt8(payload.count))
        } else if payload.count <= 0xFFFF {
            frame.append(contentsOf: [mask | 126, UInt8(payload.count >> 8), UInt8(payload.count & 0xFF)])
        } else {
            frame.append(mask | 127)
            for shift in stride(from: 56, through: 0, by: -8) { frame.append(UInt8((UInt64(payload.count) >> UInt64(shift)) & 0xFF)) }
        }
        if client {
            var generator = SystemRandomNumberGenerator()
            let key = (0..<4).map { _ in UInt8.random(in: 0...255, using: &generator) }
            frame.append(contentsOf: key)
            frame.append(contentsOf: payload.enumerated().map { $0.element ^ key[$0.offset % 4] })
        } else {
            frame.append(payload)
        }
        return writing.withLock {
            guard !state.withLock({ closed }) else { return false }
            return SocketIO.write(fd, frame, within: writeSeconds)
        }
    }

    public func receive(within seconds: TimeInterval) -> NodeLinkReceived {
        let deadline = Steady.now().addingTimeInterval(seconds)
        while true {
            switch next() {
            case .frame(let frame): return .frame(frame)
            case .invalid: close(); return .closed
            case .pinged(let payload): _ = write(opcode: 0xA, payload)
            case .skip: continue
            case .more:
                let left = Steady.left(until: deadline)
                guard left > 0 else { return .timedOut }
                guard let bytes = SocketIO.read(fd, upTo: 16 * 1024, within: left) else {
                    if Steady.left(until: deadline) <= 0 { return .timedOut }
                    close()
                    return .closed
                }
                guard !bytes.isEmpty else { close(); return .closed }
                buffer.append(contentsOf: bytes)
            }
        }
    }

    private enum Parsed { case frame(NodeLinkFrame), pinged(Data), skip, more, invalid }

    /// The next whole frame in `buffer`.
    private func next() -> Parsed {
        guard buffer.count >= 2 else { return .more }
        let first = buffer[0], second = buffer[1]
        // Final, no reserved bit, masked exactly when it comes from the dialer.
        guard first & 0xF0 == 0x80, (second & 0x80 != 0) == !client else { return .invalid }
        let opcode = first & 0x0F
        var length = Int(second & 0x7F)
        var header = 2
        if length == 126 {
            guard buffer.count >= 4 else { return .more }
            length = Int(buffer[2]) << 8 | Int(buffer[3])
            header = 4
            guard length > 125 else { return .invalid }
        } else if length == 127 {
            guard buffer.count >= 10 else { return .more }
            guard buffer[2...5].allSatisfy({ $0 == 0 }) else { return .invalid }
            length = buffer[6...9].reduce(0) { $0 << 8 | Int($1) }
            header = 10
            guard length > 0xFFFF else { return .invalid }
        }
        guard length <= receiving, opcode < 0x8 || length <= 125 else { return .invalid }
        let masked = second & 0x80 != 0
        let total = header + (masked ? 4 : 0) + length
        guard buffer.count >= total else { return .more }
        var payload = Array(buffer[(total - length)..<total])
        if masked {
            let key = Array(buffer[header..<(header + 4)])
            for index in payload.indices { payload[index] ^= key[index % 4] }
        }
        buffer.removeFirst(total)
        switch opcode {
        case 0x1:
            guard UTF8Check.isValid(payload) else { return .invalid }
            return .frame(.text(String(decoding: payload, as: UTF8.self)))
        case 0x2: return .frame(.binary(Data(payload)))
        case 0x9: return .pinged(Data(payload))
        case 0xA: return .skip
        default: return .invalid          // a close frame, a continuation, anything unknown
        }
    }

    public func close() {
        let first = state.withLock { () -> Bool in
            defer { closed = true }
            return !closed
        }
        guard first else { return }
        // The reader's and any writer's calls end; the descriptor itself is closed with the transport.
        _ = shutdown(fd, Int32(SHUT_RDWR))
    }

    /// The descriptor is this transport's: closed when nothing holds the transport any more.
    deinit { Sys.close(fd) }
}
