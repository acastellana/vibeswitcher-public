#if os(Linux)
import Foundation
import Testing
import VibePlatform

/// Linux's dial (`Platform.TLS.connect` by the distribution's OpenSSL 3, TLS+Linux.swift): the Linux twin of
/// MacDialTests' certificate cases. A local TLS server (the system's `python3`, its standard `ssl`) stands for
/// linuxhost's Serve entry, its certificate from a scratch authority (the system's `openssl`, plain files in a scratch
/// folder) that is the dial's only anchor. A wrong-name certificate refuses, an untrusted one refuses, an expired one
/// refuses, an older TLS refuses, a redirect is followed nowhere, the good one connects and carries bytes both ways,
/// and `remote` is the connected socket's own peer. Each refusal has its control beside it (the same server, or a
/// certificate made the same way, connects): what refused is what the test changed. The redirect's refusal itself is
/// the link's (`MacDial`'s `101 at once`, in VibeNode); here the TLS client is shown to follow nothing.
@Suite(.enabled(if: LinuxDialFixture.available, "needs /usr/bin/python3 and /usr/bin/openssl"), .timeLimit(.minutes(5)))
final class LinuxDialTests: @unchecked Sendable {
    let fixture: LinuxDialFixture
    static let name = "linuxhost.tail1234.ts.net"

    init() throws { fixture = try LinuxDialFixture() }
    deinit { fixture.stopAll() }

    private func dial(_ server: LinuxDialFixture.Server, name: String = LinuxDialTests.name, anchors: [Data]? = nil,
                      within seconds: Double = 30) -> Result<Platform.TLS.Stream, Platform.TLS.Failure> {
        Platform.TLS.connect(address: "127.0.0.1", port: server.port, serverName: name, anchors: anchors ?? [fixture.authority.der], within: seconds)
    }

    @Test func theGoodCertificateConnectsAndNamesTheSocketsOwnRemoteEndpoint() throws {
        let server = try fixture.server(fixture.leaf(for: Self.name), mode: .echo)
        let stream = try dial(server).get()
        defer { Sys.close(stream.fd) }
        // The connected socket's own peer: the server's listening address and port, as the server itself reported them.
        #expect(stream.address == "127.0.0.1" && stream.port == server.port, "\(stream.address):\(stream.port), not 127.0.0.1:\(server.port)")
        // Bytes both ways, through TLS, more than one buffer's worth.
        let sent = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try LinuxDialFixture.write(stream.fd, sent)
        #expect(try LinuxDialFixture.read(stream.fd, count: sent.count) == sent)
        // The server's end of the stream reaches the caller as its end.
        try LinuxDialFixture.write(stream.fd, Data("bye\n".utf8))
        #expect(try LinuxDialFixture.read(stream.fd, count: 4) == Data("bye\n".utf8))
        #expect(try LinuxDialFixture.readsEnd(stream.fd), "the server's close never reached the stream")
    }

    @Test func theCallersLastBytesReachThePeerAfterItsClose() async throws {
        let counted = fixture.folder.appendingPathComponent("counted")
        let server = try fixture.server(fixture.leaf(for: Self.name), mode: .count(at: counted))
        let stream = try dial(server).get()
        // More than the pump keeps waiting for the socket, written and closed at once: all of it is sent, then the end.
        let sent = 4 * 1024 * 1024
        try LinuxDialFixture.write(stream.fd, Data(repeating: 0x5a, count: sent))
        Sys.close(stream.fd)
        // Its count, once the server has read to the end (awaited: no pool thread held meanwhile).
        #expect(await ProcessesTests.eventually { FileManager.default.fileExists(atPath: counted.path) }, "the server never wrote its count")
        let text = try String(contentsOf: counted, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(text == String(sent), "the server read \(text) of \(sent) bytes")
    }

    @Test func whatCameBeforeABrokenRecordReachesTheCaller() throws {
        let words = String(repeating: "last words ", count: 2000)
        let server = try fixture.server(fixture.leaf(for: Self.name), mode: .garble(words))
        let stream = try dial(server).get()
        defer { Sys.close(stream.fd) }
        try LinuxDialFixture.write(stream.fd, Data("go\n".utf8))
        // The server's bytes, then the end: the record TLS refuses after them loses none. (Not a reset: Linux drops
        // what a socket hasn't read yet when a reset comes, whatever the reader does.)
        #expect(try LinuxDialFixture.read(stream.fd, count: words.utf8.count) == Data(words.utf8))
        #expect(try LinuxDialFixture.readsEnd(stream.fd))
    }

    @Test func aWrongNameCertificateRefuses() throws {
        // The scratch authority's own certificate, for another of its devices' names.
        let server = try fixture.server(fixture.leaf(for: "other.tail1234.ts.net"), mode: .echo)
        guard case .failure(let refusal) = dial(server) else { return _ = Issue.record("a certificate for another name was taken") }
        #expect(refusal.why.contains("hostname mismatch"), "\(refusal.why)")
        // The same server under its own name connects: the name is what refused.
        let made = try dial(server, name: "other.tail1234.ts.net").get()
        Sys.close(made.fd)
        // No partial wildcard, and not the name with something after it.
        for name in ["other.tail1234.ts.net.evil.example", "tail1234.ts.net", "ther.tail1234.ts.net"] {
            guard case .failure = dial(server, name: name) else { Issue.record("\(name) took other.tail1234.ts.net's certificate"); continue }
        }
    }

    @Test func anUntrustedCertificateRefuses() throws {
        // The right name, from an authority that isn't the dial's anchor.
        let stranger = try fixture.makeAuthority("stranger")
        let server = try fixture.server(fixture.leaf(for: Self.name, by: stranger), mode: .echo)
        guard case .failure(let refusal) = dial(server) else { return _ = Issue.record("an untrusted certificate was taken") }
        #expect(refusal.why.contains("unable to get local issuer certificate"), "\(refusal.why)")
        // The system's anchors don't hold a scratch authority either.
        guard case .failure(let system) = Platform.TLS.connect(address: "127.0.0.1", port: server.port, serverName: Self.name, anchors: nil, within: 30) else {
            return _ = Issue.record("the system's anchors took a scratch authority's certificate")
        }
        #expect(system.why.contains("certificate"), "\(system.why)")
        // No anchor at all refuses too: an empty set never means "any", nor does one that isn't a certificate.
        for anchors in [[], [Data("not a certificate".utf8)], [stranger.der, Data()]] {
            guard case .failure(let none) = dial(server, anchors: anchors) else { Issue.record("taken with anchors \(anchors)"); continue }
            #expect(none.why.contains("anchor"), "\(none.why)")
        }
        // With the stranger as the anchor, the same server connects: the anchor is what refused.
        let made = try dial(server, anchors: [stranger.der]).get()
        Sys.close(made.fd)
    }

    @Test func anExpiredCertificateRefuses() throws {
        let server = try fixture.server(fixture.leaf(for: Self.name, expired: true), mode: .echo)
        guard case .failure(let refusal) = dial(server) else { return _ = Issue.record("an expired certificate was taken") }
        #expect(refusal.why.contains("certificate has expired"), "\(refusal.why)")
        // A certificate made the same way, valid now, connects: the dates are what refused.
        let made = try dial(fixture.server(fixture.leaf(for: Self.name), mode: .echo)).get()
        Sys.close(made.fd)
    }

    @Test func aRedirectIsFollowedNowhere() throws {
        // Where the redirect points: a listener of its own, which no connection may reach.
        let elsewhere = try Platform.TCP.listenOnLoopback().get()
        defer { Sys.close(elsewhere.fd) }
        let answer = "HTTP/1.1 302 Found\r\nLocation: https://127.0.0.1:\(elsewhere.port)/node\r\nContent-Length: 0\r\n\r\n"
        let server = try fixture.server(fixture.leaf(for: Self.name), mode: .answer(answer))
        let stream = try dial(server).get()
        defer { Sys.close(stream.fd) }
        #expect(stream.address == "127.0.0.1" && stream.port == server.port)
        try LinuxDialFixture.write(stream.fd, Data("GET /node HTTP/1.1\r\nHost: \(Self.name):47832\r\nUpgrade: websocket\r\n\r\n".utf8))
        // The answer comes back as the server's bytes, to the caller to judge (the link refuses all but 101 at once).
        #expect(try LinuxDialFixture.read(stream.fd, count: answer.utf8.count) == Data(answer.utf8))
        #expect(try LinuxDialFixture.readsEnd(stream.fd))
        var pending = pollfd(fd: elsewhere.fd, events: Int16(POLLIN), revents: 0)
        #expect(poll(&pending, 1, 0) == 0, "a connection reached the redirect's address")
    }

    @Test func anOlderTLSRefuses() throws {
        let server = try fixture.server(fixture.leaf(for: Self.name), mode: .tls11)
        guard case .failure(let refusal) = dial(server) else { return _ = Issue.record("TLS 1.1 was taken") }
        #expect(refusal.why.contains("protocol") || refusal.why.contains("version"), "\(refusal.why)")
    }

    @Test func aServerThatNeverAnswersEndsInTheTimeGiven() throws {
        // A listener nobody accepts on: the kernel completes the connection, nothing ever speaks TLS.
        let silent = try Platform.TCP.listenOnLoopback().get()
        defer { Sys.close(silent.fd) }
        guard case .failure(let refusal) = Platform.TLS.connect(address: "127.0.0.1", port: silent.port, serverName: Self.name,
                                                                 anchors: [fixture.authority.der], within: 1) else {
            return _ = Issue.record("a server that never answered was taken")
        }
        #expect(refusal.why.contains("no TLS connection in the time given"), "\(refusal.why)")
    }

    @Test func onlyAnIPv4AddressAndAPortAreDialled() {
        for (address, port) in [("linuxhost.tail1234.ts.net", UInt16(443)), ("::1", 443), ("127.0.0.1%lo", 443), ("127.0.0.1", 0), ("", 443)] {
            guard case .failure(let refusal) = Platform.TLS.connect(address: address, port: port, serverName: Self.name, anchors: [fixture.authority.der], within: 1) else {
                Issue.record("\(address):\(port) was dialled")
                continue
            }
            #expect(refusal.why.contains("isn't an IPv4 address and a port"), "\(refusal.why)")
        }
    }

    @Test func aCNOnlyCertificateWithoutSANRefuses() async throws {
        let server = try await TestScriptLinuxTests.offPool { Result { try self.fixture.server(self.fixture.leaf(for: Self.name, includeSAN: false), mode: .echo) } }.get()
        let outcome = await TestScriptLinuxTests.offPool { self.dial(server) }
        guard case .failure(let refusal) = outcome else {
            return _ = Issue.record("a CN-only certificate without SAN was taken")
        }
        #expect(refusal.why.contains("hostname mismatch") || refusal.why.contains("certificate"), "\(refusal.why)")
    }

    @Test func defaultContextReuseAndLargeEchoTransfer() async throws {
        let server = try await TestScriptLinuxTests.offPool { Result { try self.fixture.server(self.fixture.leaf(for: Self.name), mode: .echo) } }.get()
        // Two consecutive default-anchor dials exercise the cached shared SSL_CTX (SSL_CTX_up_ref) without crashing or leaking.
        for _ in 0..<2 {
            let system = await TestScriptLinuxTests.offPool {
                Platform.TLS.connect(address: "127.0.0.1", port: server.port, serverName: Self.name, anchors: nil, within: 30)
            }
            guard case .failure(let refusal) = system else {
                return _ = Issue.record("system anchors trusted a scratch certificate")
            }
            #expect(refusal.why.contains("certificate"), "\(refusal.why)")
        }
        // Custom-anchor dial still works cleanly and drains >1 MiB through the O(N) head-cursor pump without corruption.
        let transferred: Data = try await TestScriptLinuxTests.offPool {
            Result {
                let stream = try self.dial(server).get()
                defer { Sys.close(stream.fd) }
                let sent = Data((0..<(1024 * 1024)).map { UInt8(truncatingIfNeeded: $0 &* 17 ^ ($0 >> 8)) })
                try LinuxDialFixture.write(stream.fd, sent)
                let echoed = try LinuxDialFixture.read(stream.fd, count: sent.count)
                try LinuxDialFixture.write(stream.fd, Data("bye\n".utf8))
                _ = try LinuxDialFixture.read(stream.fd, count: 4)
                guard echoed == sent else {
                    throw LinuxDialFixture.Failed(description: "echoed \(echoed.count) bytes did not match \(sent.count)")
                }
                return echoed
            }
        }.get()
        #expect(transferred.count == 1024 * 1024)
    }
}

/// What `LinuxDialTests` stands linuxhost's Serve entry on: a scratch authority and its certificates (the system's
/// `openssl`), and TLS servers (the system's `python3`), each a process of the fixture's.
final class LinuxDialFixture: @unchecked Sendable {
    static let python = "/usr/bin/python3"
    static let openssl = "/usr/bin/openssl"
    static let available = FileManager.default.isExecutableFile(atPath: python) && FileManager.default.isExecutableFile(atPath: openssl)

    struct Authority: Sendable {
        var certificate: URL
        var key: URL
        var der: Data
    }

    struct Leaf: Sendable {
        var certificate: URL
        var key: URL
    }

    enum Mode {
        /// Echoes what it reads; after a line "bye", closes.
        case echo
        /// Reads a request's head, answers `text` and closes.
        case answer(String)
        /// Echoes, but speaks TLS 1.0 and 1.1 alone.
        case tls11
        /// Counts what it reads until the stream ends, then writes the count to the file `at`.
        case count(at: URL)
        /// Reads a line, answers `text`, then sends a record that isn't one (its bytes past TLS) and closes.
        case garble(String)
    }

    final class Server: @unchecked Sendable {
        let port: UInt16
        let process: Process

        init(port: UInt16, process: Process) {
            self.port = port
            self.process = process
        }

        /// Ends the server and collects it.
        func stop() {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
        }
    }

    let folder: URL
    let authority: Authority
    private let script: URL
    private let lock = NSLock()
    private var made = 0
    private var servers: [Server] = []

    init() throws {
        folder = try TestScriptLinuxTests.scratch("linux-dial")
        script = folder.appendingPathComponent("server.py")
        try Data(Self.serverScript.utf8).write(to: script)
        authority = try Self.makeAuthority("authority", in: folder)
    }

    func stopAll() {
        lock.withLock { servers }.forEach { $0.stop() }
        try? FileManager.default.removeItem(at: folder)
    }

    private func next(_ word: String) -> String {
        lock.withLock {
            made += 1
            return "\(word)-\(made)"
        }
    }

    struct Failed: Error, CustomStringConvertible {
        let description: String
    }

    /// Runs the system's openssl to its end, its output dropped; throws when it fails.
    private static func openssl(_ arguments: [String], in folder: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: openssl)
        process.arguments = arguments
        process.currentDirectoryURL = folder
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failed(description: "openssl \(arguments.prefix(2).joined(separator: " ")) exited \(process.terminationStatus)") }
    }

    /// A PEM certificate's DER bytes.
    private static func der(_ pem: URL) throws -> Data {
        let lines = try String(contentsOf: pem, encoding: .utf8).split(separator: "\n").filter { !$0.hasPrefix("-----") }
        guard let bytes = Data(base64Encoded: lines.joined()) else { throw Failed(description: "\(pem.lastPathComponent) isn't PEM") }
        return bytes
    }

    private static let curve = ["-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-pkeyopt", "ec_param_enc:named_curve", "-nodes"]

    private static func makeAuthority(_ label: String, in folder: URL) throws -> Authority {
        let key = folder.appendingPathComponent("\(label).key"), certificate = folder.appendingPathComponent("\(label).pem")
        try openssl(["req", "-x509"] + curve + ["-keyout", key.path, "-out", certificate.path, "-days", "30", "-sha256", "-subj", "/CN=scratch \(label)",
                     "-addext", "basicConstraints=critical,CA:TRUE", "-addext", "keyUsage=critical,keyCertSign"], in: folder)
        return Authority(certificate: certificate, key: key, der: try der(certificate))
    }

    func makeAuthority(_ label: String) throws -> Authority { try Self.makeAuthority(next(label), in: folder) }

    /// A TLS server certificate for `name` from `by` (the fixture's own authority unless given); `expired`: valid for
    /// January 2025 alone (made by `openssl ca`, which takes the dates; `x509 -req` takes only a count of days ahead).
    func leaf(for name: String, by: Authority? = nil, expired: Bool = false, includeSAN: Bool = true) throws -> Leaf {
        let by = by ?? authority
        let label = next("leaf")
        let key = folder.appendingPathComponent("\(label).key"), request = folder.appendingPathComponent("\(label).csr")
        let certificate = folder.appendingPathComponent("\(label).pem"), extensions = folder.appendingPathComponent("\(label).cnf")
        let sanLine = includeSAN ? "subjectAltName=DNS:\(name)\n" : ""
        try Data("\(sanLine)extendedKeyUsage=serverAuth\nbasicConstraints=CA:FALSE\nkeyUsage=digitalSignature\n".utf8).write(to: extensions)
        try Self.openssl(["req"] + Self.curve + ["-keyout", key.path, "-out", request.path, "-subj", "/CN=\(name)"], in: folder)
        if expired {
            let ca = folder.appendingPathComponent("\(label)-ca", isDirectory: true)
            try FileManager.default.createDirectory(at: ca.appendingPathComponent("issued"), withIntermediateDirectories: true)
            try Data().write(to: ca.appendingPathComponent("index.txt"))
            try Data("01\n".utf8).write(to: ca.appendingPathComponent("serial"))
            let config = ca.appendingPathComponent("ca.cnf")
            try Data("""
            [ ca ]
            default_ca = scratch
            [ scratch ]
            database = \(ca.path)/index.txt
            new_certs_dir = \(ca.path)/issued
            serial = \(ca.path)/serial
            default_md = sha256
            policy = anything
            unique_subject = no
            [ anything ]
            commonName = supplied

            """.utf8).write(to: config)
            try Self.openssl(["ca", "-batch", "-config", config.path, "-keyfile", by.key.path, "-cert", by.certificate.path, "-in", request.path,
                              "-out", certificate.path, "-startdate", "250101000000Z", "-enddate", "250201000000Z", "-extfile", extensions.path, "-notext"],
                             in: folder)
        } else {
            try Self.openssl(["x509", "-req", "-in", request.path, "-CA", by.certificate.path, "-CAkey", by.key.path, "-CAserial",
                              folder.appendingPathComponent("\(label).srl").path, "-CAcreateserial", "-out", certificate.path, "-days", "30", "-sha256",
                              "-extfile", extensions.path], in: folder)
        }
        return Leaf(certificate: certificate, key: key)
    }

    /// The server: one thread a connection; its port, once it listens, as its first line on stdout.
    static let serverScript = """
    import os, socket, ssl, sys, threading, warnings
    warnings.simplefilter("ignore")
    certificate, key, mode = sys.argv[1], sys.argv[2], sys.argv[3]
    answer = sys.argv[4].encode() if len(sys.argv) > 4 else b""
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(certificate, key)
    if mode == "tls11":
        context.set_ciphers("DEFAULT:@SECLEVEL=0")
        context.minimum_version = ssl.TLSVersion.TLSv1
        context.maximum_version = ssl.TLSVersion.TLSv1_1
    listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    listener.bind(("127.0.0.1", 0))
    listener.listen(16)
    sys.stdout.write("%d\\n" % listener.getsockname()[1])
    sys.stdout.flush()

    def serve(raw):
        try:
            tls = context.wrap_socket(raw, server_side=True)
        except (ssl.SSLError, OSError):
            raw.close()
            return
        try:
            if mode == "count":
                count = 0
                try:
                    while True:
                        chunk = tls.recv(65536)
                        if not chunk:
                            break
                        count += len(chunk)
                except (ssl.SSLError, OSError):
                    pass
                with open(sys.argv[4] + ".new", "w") as out:
                    out.write("%d\\n" % count)
                os.rename(sys.argv[4] + ".new", sys.argv[4])
            elif mode == "garble":
                line = b""
                while b"\\n" not in line:
                    chunk = tls.recv(4096)
                    if not chunk:
                        break
                    line += chunk
                tls.sendall(answer)
                os.write(tls.fileno(), b"\\x17\\x03\\x03\\x00\\x20" + bytes(32))
            elif mode == "answer":
                head = b""
                while b"\\r\\n\\r\\n" not in head and len(head) < 8192:
                    chunk = tls.recv(4096)
                    if not chunk:
                        break
                    head += chunk
                tls.sendall(answer)
            else:
                seen = b""
                while True:
                    chunk = tls.recv(65536)
                    if not chunk:
                        break
                    tls.sendall(chunk)
                    seen = (seen + chunk)[-4:]
                    if seen == b"bye\\n":
                        break
        except (ssl.SSLError, OSError):
            pass
        finally:
            tls.close()

    while True:
        raw, _ = listener.accept()
        threading.Thread(target=serve, args=(raw,), daemon=True).start()

    """

    /// A TLS server with `leaf`'s certificate on a loopback port of its own.
    func server(_ leaf: Leaf, mode: Mode) throws -> Server {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Self.python)
        var arguments = ["-I", script.path, leaf.certificate.path, leaf.key.path]
        switch mode {
        case .echo: arguments.append("echo")
        case .tls11: arguments.append("tls11")
        case .answer(let text): arguments += ["answer", text]
        case .count(let file): arguments += ["count", file.path]
        case .garble(let text): arguments += ["garble", text]
        }
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let started = Server(port: 0, process: process)
        lock.withLock { servers.append(started) }
        // Its first line, the port, read as it comes (a server that ends first ends the read).
        var line = Data()
        var patience = Patience()
        let reader = output.fileHandleForReading.fileDescriptor
        while !line.contains(UInt8(ascii: "\n")), patience.ready(reader) {
            var byte: UInt8 = 0
            guard Glibc.read(reader, &byte, 1) == 1 else { break }
            line.append(byte)
        }
        guard let text = String(data: line, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), let port = UInt16(text) else {
            started.stop()
            throw Failed(description: "the TLS server never listened")
        }
        return Server(port: port, process: process)
    }

    /// Writes all of `data` to `fd`.
    static func write(_ fd: Int32, _ data: Data) throws {
        var sent = 0
        let bytes = [UInt8](data)
        while sent < bytes.count {
            let wrote = bytes[sent...].withUnsafeBytes { Platform.Sockets.send(fd, $0.baseAddress, $0.count) }
            if wrote < 0, errno == EINTR { continue }
            guard wrote > 0 else { throw Failed(description: "write: \(String(cString: strerror(errno)))") }
            sent += wrote
        }
    }

    /// Exactly `count` bytes from `fd`, each read waited for as it comes; fewer when the stream ends first.
    static func read(_ fd: Int32, count: Int) throws -> Data {
        var got = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var patience = Patience()
        while got.count < count {
            guard patience.ready(fd) else { throw Failed(description: "no bytes came (\(got.count) of \(count))") }
            let read = Glibc.read(fd, &buffer, min(buffer.count, count - got.count))
            if read < 0, errno == EINTR { continue }
            guard read > 0 else { break }
            got.append(contentsOf: buffer[0..<read])
        }
        return got
    }

    /// Whether `fd`'s next read is the stream's end.
    static func readsEnd(_ fd: Int32) throws -> Bool {
        var patience = Patience()
        guard patience.ready(fd) else { throw Failed(description: "the stream neither ended nor said anything") }
        var byte: UInt8 = 0
        return Glibc.read(fd, &byte, 1) == 0
    }
}
#endif
