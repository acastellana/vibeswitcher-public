#if canImport(Darwin)
import Foundation
import Network
import Security

extension Platform.TLS {
    /// Connects to the IPv4 `address`:`port` and completes TLS for `serverName` (sent as the server name, and the name
    /// the certificate must be for): the chain is evaluated by the system's own trust evaluation under its TLS server
    /// policy for that name, against the system's anchors; with `anchors` (DER certificates: a test's scratch
    /// authority), against those alone. No proxy is preferred, no session is resumed (each connection is validated),
    /// TLS 1.2 at least. Nothing here reads or writes a Keychain item. At most `seconds` to be ready.
    public static func connect(address: String, port: UInt16, serverName: String, anchors: [Data]? = nil,
                               within seconds: Double = 10) -> Result<Stream, Failure> {
        guard let host = IPv4Address(address), !address.contains("%"), port != 0, let to = NWEndpoint.Port(rawValue: port) else {
            return .failure(Failure("\(address):\(port) isn't an IPv4 address and a port"))
        }
        let queue = DispatchQueue(label: "vibeswitcher.tls")
        let tls = NWProtocolTLS.Options()
        let security = tls.securityProtocolOptions
        sec_protocol_options_set_tls_server_name(security, serverName)
        sec_protocol_options_set_min_tls_protocol_version(security, .TLSv12)
        sec_protocol_options_set_tls_resumption_enabled(security, false)
        sec_protocol_options_set_verify_block(security, { _, trust, complete in
            complete(trusted(sec_trust_copy_ref(trust).takeRetainedValue(), name: serverName, anchors: anchors))
        }, queue)
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = max(1, Int(seconds.rounded(.up)))
        tcp.noDelay = true
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.preferNoProxies = true
        let bridge = Bridge(NWConnection(host: .ipv4(host), port: to, using: parameters))
        return bridge.open(on: queue, within: seconds)
    }

    /// Whether the system trusts `trust`'s chain as a TLS server's for `name`.
    private static func trusted(_ trust: SecTrust, name: String, anchors: [Data]?) -> Bool {
        guard SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, name as CFString)) == errSecSuccess else { return false }
        if let anchors {
            let certificates = anchors.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
            guard !certificates.isEmpty, certificates.count == anchors.count,
                  SecTrustSetAnchorCertificates(trust, certificates as CFArray) == errSecSuccess,
                  SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess else { return false }
        }
        var error: CFError?
        return SecTrustEvaluateWithError(trust, &error)
    }

    /// One connection and the socket pair that carries its plaintext. The connection's events run on one queue,
    /// writes into the pair run on a serial queue of their own so backpressure never stalls send completions or
    /// cancellation, and a thread reads the pair's inner end. The inner end is closed once: after the connection is
    /// cancelled and both the reader thread and writer queue have ended.
    private final class Bridge: @unchecked Sendable {
        private let connection: NWConnection
        private let writerQueue = DispatchQueue(label: "vibeswitcher.tls.write")
        private let lock = NSLock()
        private let settled = DispatchSemaphore(value: 0)
        private var outcome: Failure?
        private var ready = false
        private var answered = false
        private var inner: Int32 = -1
        private var cancelled = false
        private var readerEnded = true
        private var writerEnded = true

        init(_ connection: NWConnection) { self.connection = connection }

        func open(on queue: DispatchQueue, within seconds: Double) -> Result<Stream, Failure> {
            connection.stateUpdateHandler = { [self] state in
                switch state {
                case .ready: settle(nil)
                case .waiting(let error), .failed(let error):
                    // Waiting: no route, or refused; this dial doesn't wait for a path to come (the dialer's backoff does).
                    settle(Failure(Self.words(error)))
                    connection.cancel()
                case .cancelled:
                    lock.withLock {
                        cancelled = true
                        // The reader's `read` ends, and the caller's end sees the stream's end.
                        if inner >= 0 { _ = shutdown(inner, Int32(SHUT_RDWR)) }
                    }
                    closeInnerWhenDone()
                default: break
                }
            }
            connection.start(queue: queue)
            guard settled.wait(timeout: .now() + seconds) == .success else {
                settle(Failure("no TLS connection within \(Int(seconds)) s"))
                connection.cancel()
                return .failure(Failure("no TLS connection within \(Int(seconds)) s"))
            }
            let failure = lock.withLock { outcome }
            if let failure { return .failure(failure) }
            // The connected socket's own remote endpoint.
            guard case .hostPort(let host, let port)? = connection.currentPath?.remoteEndpoint, case .ipv4(let remote) = host else {
                connection.cancel()
                return .failure(Failure("the connection's remote address can't be read"))
            }
            guard let ends = Platform.Sockets.pair(type: Platform.Sockets.stream) else {
                connection.cancel()
                return .failure(Failure("no socket pair (\(String(cString: strerror(errno))))"))
            }
            let gone = lock.withLock { () -> Bool in
                if cancelled { return true }
                inner = ends.1
                readerEnded = false
                writerEnded = false
                return false
            }
            guard !gone else {
                Sys.close(ends.0)
                Sys.close(ends.1)
                return .failure(Failure("the connection ended as it was made"))
            }
            receive()
            let reader = Thread { [self] in send(from: ends.1) }
            reader.name = "tls-bridge"
            reader.start()
            return .success(Stream(fd: ends.0, address: remote.rawValue.map { String($0) }.joined(separator: "."), port: port.rawValue))
        }

        /// The first of ready, a failure or the timeout: once.
        private func settle(_ failure: Failure?) {
            let first = lock.withLock { () -> Bool in
                guard !answered else { return false }
                answered = true
                outcome = failure
                ready = failure == nil
                return true
            }
            if first { settled.signal() }
        }

        private static func words(_ error: NWError) -> String {
            switch error {
            case .tls(let status): return "TLS refused it (\(status): \(SecCopyErrorMessageString(status, nil).map { $0 as String } ?? "no words"))"
            case .posix(let code): return String(cString: strerror(code.rawValue))
            default: return "the connection failed"
            }
        }

        /// The connection's bytes into the pair, written on a queue of its own so blocking on the pair never stalls
        /// the connection's queue (send completions and cancellation stay live).
        private func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, complete, error in
                writerQueue.async { [self] in
                    let to = lock.withLock { cancelled ? -1 : inner }
                    guard to >= 0 else {
                        finishWriter()
                        return
                    }
                    if let data, !data.isEmpty, !Self.writeAll(to, data) {
                        connection.cancel()
                        finishWriter()
                        return
                    }
                    // The peer's end of the stream, or an error: the caller reads the end, and its close ends the rest.
                    if complete || error != nil {
                        _ = shutdown(to, Int32(SHUT_WR))
                        if error != nil { connection.cancel() }
                        finishWriter()
                        return
                    }
                    receive()
                }
            }
        }

        private func finishWriter() {
            lock.withLock { writerEnded = true }
            closeInnerWhenDone()
        }

        /// The pair's bytes into the connection, on a thread of its own, each write awaited; at the caller's close
        /// (the pair's end) the connection is cancelled.
        private func send(from fd: Int32) {
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let count = read(fd, &buffer, buffer.count)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { break }
                let sent = DispatchSemaphore(value: 0)
                let failed = Flag()
                connection.send(content: Data(buffer[0..<count]), completion: .contentProcessed { error in
                    if error != nil { failed.set() }
                    sent.signal()
                })
                sent.wait()
                if failed.isSet { break }
            }
            connection.cancel()
            lock.withLock { readerEnded = true }
            closeInnerWhenDone()
        }

        private func closeInnerWhenDone() {
            let fd = lock.withLock { () -> Int32 in
                guard cancelled, readerEnded, writerEnded, inner >= 0 else { return -1 }
                defer { inner = -1 }
                return inner
            }
            if fd >= 0 { Sys.close(fd) }
        }

        private static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
            var sent = 0
            let bytes = [UInt8](data)
            while sent < bytes.count {
                let wrote = bytes[sent...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
                if wrote < 0, errno == EINTR { continue }
                guard wrote > 0 else { return false }
                sent += wrote
            }
            return true
        }

        private final class Flag: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            func set() { lock.withLock { value = true } }
            var isSet: Bool { lock.withLock { value } }
        }
    }
}
#endif
