#if os(Linux)
import Foundation

extension Platform.TLS {
    /// Connects to the IPv4 `address`:`port` and completes TLS for `serverName` (sent as the server name, and the name
    /// the certificate must be for, as a DNS name): the chain is verified by the distribution's OpenSSL 3 (the C shim,
    /// CVibePlatform_tls.h) against the system's anchors (OpenSSL's compiled-in default file and folder; no environment
    /// variable changes them); with `anchors` (DER certificates: a test's scratch authority), against those alone, and
    /// an empty set trusts nothing. TLS 1.2 at least, no session resumed, no renegotiation. Any verification error, a
    /// name that doesn't match, another TLS version or a library that can't start refuses, in plain words; nothing
    /// turns verification off. At most `seconds` for the connection and its handshake.
    public static func connect(address: String, port: UInt16, serverName: String, anchors: [Data]? = nil,
                               within seconds: Double = 10) -> Result<Stream, Failure> {
        var parsed = in_addr()
        guard !address.contains("%"), port != 0, inet_pton(AF_INET, address, &parsed) == 1 else {
            return .failure(Failure("\(address):\(port) isn't an IPv4 address and a port"))
        }
        let started = Platform.Clock.awakeSeconds()
        let fd: Int32
        switch Platform.TCP.connect(to: withUnsafeBytes(of: &parsed) { Array($0) }, port: port, timeout: seconds) {
        case .failure(let failure): return .failure(Failure("no connection to \(address):\(port): \(String(cString: strerror(failure.code)))"))
        case .success(let made): fd = made
        }
        // The connected socket's own remote endpoint.
        guard let remote = Platform.TCP.peerAddress(fd), let remotePort = Platform.TCP.peerPort(fd) else {
            Sys.close(fd)
            return .failure(Failure("the connection's remote address can't be read"))
        }
        let left = max(0, seconds - (Platform.Clock.awakeSeconds() - started))
        var made: OpaquePointer?
        var why = [CChar](repeating: 0, count: 512)
        let whyLength = why.count
        let milliseconds = Int32(min(left * 1_000, Double(Int32.max)).rounded(.up))
        let shook = withAnchors(anchors) { pointers, lengths, count in
            vibe_tls_connect(fd, serverName, pointers, lengths, count, milliseconds, &made, &why, whyLength)
        }
        guard shook == 0, let tls = made else {
            Sys.close(fd)
            let words = why.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            return .failure(Failure(words.isEmpty ? "no TLS connection" : words))
        }
        guard let ends = Platform.Sockets.pair(type: Platform.Sockets.stream) else {
            let code = errno
            vibe_tls_shutdown(tls)
            Sys.close(fd)
            return .failure(Failure("no socket pair (\(String(cString: strerror(code))))"))
        }
        let pump = Pump(tls: tls, socket: fd, inner: ends.1)
        let thread = Thread { pump.run() }
        thread.name = "tls-bridge"
        thread.start()
        return .success(Stream(fd: ends.0, address: remote, port: remotePort))
    }

    /// `anchors` as C sees them: a pointer to each certificate's bytes, their lengths, their count; nil and 0 for the
    /// system's.
    private static func withAnchors<T>(_ anchors: [Data]?,
                                       _ body: (UnsafePointer<UnsafePointer<UInt8>?>?, UnsafePointer<Int>?, Int) -> T) -> T {
        guard let anchors else { return body(nil, nil, 0) }
        // Each certificate copied to memory of its own, alive for the call.
        let copies = anchors.map { data -> UnsafeMutableBufferPointer<UInt8> in
            let copy = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: max(1, data.count))
            _ = copy.initialize(from: data)
            return copy
        }
        defer { copies.forEach { $0.deallocate() } }
        let pointers: [UnsafePointer<UInt8>?] = copies.map { UnsafePointer($0.baseAddress) }
        let lengths = anchors.map(\.count)
        return pointers.withUnsafeBufferPointer { pointers in
            lengths.withUnsafeBufferPointer { lengths in
                // An empty set is passed as one (a non-nil list of none): the shim refuses it, never takes it as "the system's".
                body(pointers.baseAddress ?? UnsafePointer(bitPattern: 1), lengths.baseAddress ?? UnsafePointer(bitPattern: 1), anchors.count)
            }
        }
    }

    /// One connection's bytes between its TLS socket and the socket pair's inner end, on one thread (one `SSL` is
    /// never read and written from two at once), neither descriptor waited on but in `poll`. The peer's end of the
    /// stream, or an error reading it, reaches the caller as the inner end's end (SHUT_WR) after every byte that came
    /// before it; what the caller still writes goes on being sent while the connection lasts. The caller's close (the
    /// pair's end) ends it: what the caller wrote is sent first (for `drainSeconds` at most), then the end of the
    /// stream (close_notify); the TLS socket and the inner end are closed.
    private final class Pump: @unchecked Sendable {
        /// How much may wait in each direction before that side is read no more until it drains.
        static let most = 256 * 1024
        /// How long the caller's last bytes may take to leave once it has closed.
        static let drainSeconds: TimeInterval = 10

        let tls: OpaquePointer
        let socket: Int32
        let inner: Int32

        init(tls: OpaquePointer, socket: Int32, inner: Int32) {
            self.tls = tls
            self.socket = socket
            self.inner = inner
        }

        func run() {
            let flags = fcntl(inner, F_GETFL)
            if flags >= 0 { _ = fcntl(inner, F_SETFL, flags | O_NONBLOCK) }
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            var toCaller: [UInt8] = []
            var toCallerHead = 0
            var waiting = 0
            var peerEnded = false
            var failed = false
            var innerShut = false
            var callerEnded = false
            pumping: while true {
                // What TLS has for the caller, while little waits for it.
                while !peerEnded, toCaller.count - toCallerHead < Self.most {
                    let read = buffer.withUnsafeMutableBytes { vibe_tls_read(tls, $0.baseAddress, $0.count) }
                    if read > 0 {
                        toCaller.append(contentsOf: buffer[0..<read])
                    } else if read == 0 {
                        peerEnded = true
                    } else if read == Int(VIBE_TLS_AGAIN) {
                        break
                    } else {
                        // What came before the error is still the caller's; nothing more is sent.
                        peerEnded = true
                        failed = true
                        waiting = 0
                    }
                }
                // Stopped at the cap, not for want of bytes: the shim may hold records `poll` can't see.
                let more = !peerEnded && toCaller.count - toCallerHead >= Self.most
                // To the caller, as far as its end takes it.
                while toCallerHead < toCaller.count {
                    let sent = toCaller[toCallerHead...].withUnsafeBytes { Platform.Sockets.send(inner, $0.baseAddress, $0.count) }
                    if sent > 0 {
                        toCallerHead += sent
                    } else if sent < 0, errno == EINTR {
                        continue
                    } else if sent < 0, errno == EAGAIN || errno == EWOULDBLOCK {
                        break
                    } else {
                        callerEnded = true
                        break pumping
                    }
                }
                if toCallerHead == toCaller.count {
                    toCaller.removeAll(keepingCapacity: toCaller.capacity <= Self.most * 2)
                    toCallerHead = 0
                } else if toCallerHead >= Self.most {
                    toCaller.removeFirst(toCallerHead)
                    toCallerHead = 0
                }
                if peerEnded, toCallerHead == toCaller.count, !innerShut {
                    _ = shutdown(inner, Int32(SHUT_WR))
                    innerShut = true
                }
                if failed, toCallerHead == toCaller.count { break }
                if more, toCaller.count - toCallerHead < Self.most { continue }
                // A side with nothing asked of it is left out (-1), so its hang-up can't wake the wait again and again.
                let wantWrite = !failed && (waiting > 0 || vibe_tls_wants_write(tls) != 0)
                let socketEvents = Int16(!peerEnded && toCaller.count - toCallerHead < Self.most ? POLLIN : 0) | Int16(wantWrite ? POLLOUT : 0)
                let innerEvents = Int16(!failed && waiting < Self.most ? POLLIN : 0) | Int16(toCallerHead == toCaller.count ? 0 : POLLOUT)
                var fds = [pollfd(fd: socketEvents == 0 ? -1 : socket, events: socketEvents, revents: 0),
                           pollfd(fd: innerEvents == 0 ? -1 : inner, events: innerEvents, revents: 0)]
                let ready = poll(&fds, 2, -1)
                if ready < 0 {
                    if errno == EINTR { continue }
                    break
                }
                if wantWrite, fds[0].revents & Int16(POLLOUT | POLLERR | POLLHUP) != 0 {
                    waiting = vibe_tls_write(tls, nil, 0)
                    if waiting < 0 { break }
                }
                if innerEvents & Int16(POLLIN) != 0, fds[1].revents & Int16(POLLIN | POLLHUP | POLLERR) != 0 {
                    let read = buffer.withUnsafeMutableBytes { recv(inner, $0.baseAddress, $0.count, 0) }
                    if read > 0 {
                        waiting = buffer.withUnsafeBytes { vibe_tls_write(tls, $0.baseAddress, read) }
                        if waiting < 0 { break }
                    } else if read == 0 || (errno != EINTR && errno != EAGAIN && errno != EWOULDBLOCK) {
                        callerEnded = true
                        break
                    }
                }
            }
            if callerEnded, !failed { drain(waiting) }
            vibe_tls_shutdown(tls)
            Sys.close(socket)
            _ = shutdown(inner, Int32(SHUT_RDWR))
            Sys.close(inner)
        }

        /// What the caller wrote before its close, sent as the socket takes it, for `drainSeconds` at most.
        private func drain(_ waiting: Int) {
            var waiting = waiting
            if waiting == 0, vibe_tls_wants_write(tls) != 0 {
                waiting = vibe_tls_write(tls, nil, 0)
            }
            let until = Platform.Clock.awakeSeconds() + Self.drainSeconds
            while waiting > 0 {
                let left = until - Platform.Clock.awakeSeconds()
                guard left > 0 else { return }
                var writable = pollfd(fd: socket, events: Int16(POLLOUT), revents: 0)
                let ready = poll(&writable, 1, Int32((left * 1_000).rounded(.up)))
                if ready < 0, errno == EINTR { continue }
                guard ready > 0 else { return }
                waiting = vibe_tls_write(tls, nil, 0)
            }
        }
    }
}
#endif
