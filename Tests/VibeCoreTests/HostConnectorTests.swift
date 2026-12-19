import Foundation
import Testing
@testable import VibeCore

/// The client's half of the app's connector (the stage 2 plan's Task 4b2, S2-D1): a path with a connector registered
/// for it is reached only through that connector, never by the path, also when the connector fails, so a socket put
/// at the host's path never reaches the app. Without one (the default, and always on the Mac) a connection is made by
/// the path as today. The host's half is `HostIdentitySeamTests`'.
struct HostConnectorTests {
    /// A web ask with a 0.5 s timeout ends well inside this even while a connection holds the lock for its 30 s.
    static let lockWaitBound: TimeInterval = 10

    let temp = Scratch()

    /// A listener at a path of its own, short enough for a socket's (its folder goes with the test's `Scratch`).
    func listener() throws -> (path: String, fd: Int32) {
        var folder = temp.url("hc")
        if folder.path.utf8.count + 3 >= 100 {
            folder = temp.adopt(URL(fileURLWithPath: "\(Platform.Files.sharedTemporaryRoot)/vs-hc-\(UUID().uuidString.prefix(8))"))
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent("s").path
        return (path, try UnixSocket.listen(path: path))
    }

    /// The connections waiting at `listener` now (it's nonblocking): each one taken, and closed.
    func connections(at listener: Int32) -> Int {
        var count = 0
        while case let fd = Platform.Sockets.accept(listener), fd >= 0 {
            Sys.close(fd)
            count += 1
        }
        return count
    }

    /// A connector registered for the path that can't give a connection: one whose far end has closed, of this
    /// system's connector type (Linux's seqpacket, the Mac's stream). The connection throws, and the listener at the
    /// path has none.
    @Test func aRegisteredPathIsNeverReachedByThePath() throws {
        let (path, listening) = try listener()
        defer { Sys.close(listening) }
        let (connector, theirs) = try #require(Platform.Sockets.pair(type: Platform.Sockets.connectorType))
        Sys.close(theirs)
        defer { Sys.close(connector) }
        HostConnection.register(connector: connector, for: path)
        defer { HostConnection.unregister(path: path) }
        #expect(HostConnection.connector(for: path) == connector)

        let queue = DispatchQueue(label: "host-connector-test")
        #expect(throws: HostConnector.Failure.self) { _ = try HostConnection(path: path, queue: queue, appKey: nil) }
        #expect(throws: HostConnector.Failure.self) {
            _ = try HostCall.request(.hello(protocolVersion: HostProtocol.version, app: "test"), socket: path, appKey: nil, timeout: 5)
        }
        #expect(connections(at: listening) == 0)
    }

    /// Through a connector whose host never answers, a call keeps to its timeout: `HostCall`'s connect waits its own
    /// patience (at most half its timeout), not the connector's longer wait for a caller that gives none.
    @Test func aCallThroughAConnectorKeepsToItsTimeout() throws {
        let (path, listening) = try listener()
        defer { Sys.close(listening) }
        let (host, connector) = try #require(Platform.Sockets.pair(type: Platform.Sockets.connectorType))
        defer {
            Sys.close(host)
            Sys.close(connector)
        }
        HostConnection.register(connector: connector, for: path)
        defer { HostConnection.unregister(path: path) }

        let started = Date()
        #expect(throws: HostConnector.Failure.timedOut) {
            _ = try HostCall.request(.hello(protocolVersion: HostProtocol.version, app: "test"), socket: path, appKey: nil, timeout: 1)
        }
        let took = Date().timeIntervalSince(started)
        // Judged against the connector's own patience, which a call that ignored its timeout would wait out: a bound
        // that a loaded runner can't reach by being slow (ElapsedTimeLint).
        #expect(took < HostConnector.patience, "took \(took) s with a timeout of 1 s")
        #expect(connections(at: listening) == 0)
    }

    /// A host that answers its connector late is waited for, within the call's own timeout: through a connector the
    /// connection is the host's answer on its one queue, which a handover (the old image's exec, the new one's start)
    /// or a loaded host holds for seconds. `HostCall.connectPatience` (1 s) bounds a refused connect by a path, not
    /// this (2026-11-30, the server check: a census with 60 s gave up 1 s into a handover's new image, and the switch
    /// tests' calls after a switch, "the session host didn't answer its connector"). This test plays the host.
    @Test func aCallThroughAConnectorWaitsForALateHost() async throws {
        let (path, listening) = try listener()
        defer { Sys.close(listening) }
        let (host, connector) = try #require(Platform.Sockets.pair(type: Platform.Sockets.connectorType))
        defer {
            Sys.close(host)
            Sys.close(connector)
        }
        HostConnection.register(connector: connector, for: path)
        defer { HostConnection.unregister(path: path) }

        // The host: the byte read, its answer held three times `connectPatience` (the stall is the case), then a stream
        // pair's end handed back and the welcome sent on the other.
        let served: Task<Int32, Error> = Task.detached {
            var byte: UInt8 = 0
            let (count, _) = withUnsafeMutableBytes(of: &byte) { Platform.Sockets.receive(host, into: $0) }
            guard count == 1 else { throw CancellationError() }
            try await Task.sleep(nanoseconds: UInt64(3 * HostCall.connectPatience * 1_000_000_000))
            guard let (mine, theirs) = Platform.Sockets.pair(type: Platform.Sockets.stream) else { throw CancellationError() }
            defer { Sys.close(theirs) }
            let welcome = HostFrame.encode(.control, try HostCoding.encode(HostEventEnvelope(
                replyTo: nil, event: .welcome(protocolVersion: HostProtocol.version, hostBuild: 1, sessions: []))))
            guard Platform.Sockets.sendDescriptor(theirs, over: host),
                  welcome.withUnsafeBytes({ Platform.Sockets.send(mine, $0.baseAddress, $0.count) }) == welcome.count else {
                Sys.close(mine)
                throw CancellationError()
            }
            return mine
        }
        // Asked with 60 s: the host's answer at 3 s is within it. The host's task is waited for either way, so it never
        // writes on a descriptor this test has closed.
        var sessions: [HostSession]?
        do {
            sessions = try await offPool { try HostCall.sessions(socket: path, appKey: nil, timeout: 60) }
        } catch {
            Issue.record("a call with 60 s gave up on a host that answered its connector after 3 s: \(error)")
        }
        Sys.close(try await served.value)
        #expect(sessions?.isEmpty == true, "\(String(describing: sessions))")
        #expect(connections(at: listening) == 0)
    }

    /// Through a connector whose host never answers, a call with a longer timeout than `connectPatience`'s ends all the
    /// same: it waits half its timeout for the connection (`aConnectorsWaitIsHalfTheTimeoutAndAPathsIsConnectPatience`),
    /// never the connector's own 30 s, never for good. Judged against that 30 s, as `aCallThroughAConnectorKeepsToItsTimeout`
    /// is: a loaded runner can't reach it by being slow.
    @Test func aCallThroughAConnectorWhoseHostNeverAnswersEndsWithinItsTimeout() throws {
        let (path, listening) = try listener()
        defer { Sys.close(listening) }
        let (host, connector) = try #require(Platform.Sockets.pair(type: Platform.Sockets.connectorType))
        defer {
            Sys.close(host)
            Sys.close(connector)
        }
        HostConnection.register(connector: connector, for: path)
        defer { HostConnection.unregister(path: path) }

        let timeout: TimeInterval = 6
        let started = Date()
        #expect(throws: HostConnector.Failure.timedOut) {
            _ = try HostCall.sessions(socket: path, appKey: nil, timeout: timeout)
        }
        let took = Date().timeIntervalSince(started)
        #expect(took < HostConnector.patience, "took \(took) s with a timeout of \(timeout) s")
        #expect(connections(at: listening) == 0)
    }

    /// The wait for a connection: half the call's timeout through a connector (its reply then waits the timeout, as
    /// by a path); `connectPatience`, at most half the timeout, by a path, as the hook's 1 s call has always had.
    @Test func aConnectorsWaitIsHalfTheTimeoutAndAPathsIsConnectPatience() {
        #expect(HostCall.patience(timeout: 60, viaConnector: true) == 30)
        #expect(HostCall.patience(timeout: 1, viaConnector: true) == 0.5)
        #expect(HostCall.patience(timeout: 60, viaConnector: false) == HostCall.connectPatience)
        #expect(HostCall.patience(timeout: 1, viaConnector: false) == 0.5)
    }

    /// With no connector registered, a connection is made by the path, as always; and with one, a connection asked
    /// not to use it (`viaConnector: false`: a test's other process) is made by the path too.
    @Test func anUnregisteredPathConnectsAsToday() throws {
        let (path, listening) = try listener()
        defer { Sys.close(listening) }
        #expect(HostConnection.connector(for: path) == nil)
        let queue = DispatchQueue(label: "host-connector-test")
        let plain = try HostConnection(path: path, queue: queue, appKey: nil)
        defer { queue.sync { plain.close() } }
        #expect(connections(at: listening) == 1)

        HostConnection.register(connector: 99_999, for: path)
        defer { HostConnection.unregister(path: path) }
        let byPath = try HostConnection(path: path, queue: queue, appKey: nil, viaConnector: false)
        defer { queue.sync { byPath.close() } }
        #expect(connections(at: listening) == 1)

        HostConnection.unregister(path: path)
        #expect(HostConnection.connector(for: path) == nil)
    }

    /// Through a connector, the connection is the one the host hands back: the byte asking for it arrives on the
    /// host's end with its sender, this process; and with an app key given and no hello sent, a request goes out at
    /// once, held for no proof (the host sends such a connection no challenge). This test plays the host. On both
    /// systems, each over its connector type (the Mac's a stream: the node on the Mac's step 3).
    @Test func aConnectorsConnectionIsTheOneTheHostHandsBack() async throws {
        let (path, listening) = try listener()
        defer { Sys.close(listening) }
        let (host, connector) = try #require(Platform.Sockets.pair(type: Platform.Sockets.connectorType))
        defer {
            Sys.close(host)
            Sys.close(connector)
        }
        Platform.Sockets.enableCredentials(host)
        HostConnection.register(connector: connector, for: path)
        defer { HostConnection.unregister(path: path) }

        // The host: one request read with its sender, a stream pair made, one end handed back.
        let served: Task<(sender: Platform.PeerToken?, end: Int32), Error> = Task.detached {
            var byte: UInt8 = 0
            let (count, sender) = withUnsafeMutableBytes(of: &byte) { Platform.Sockets.receive(host, into: $0) }
            guard count == 1, let (mine, theirs) = Platform.Sockets.pair(type: Platform.Sockets.stream) else { throw CancellationError() }
            defer { Sys.close(theirs) }
            UnixSocket.configure(mine)
            guard Platform.Sockets.sendDescriptor(theirs, over: host) else { throw CancellationError() }
            return (sender, mine)
        }
        let queue = DispatchQueue(label: "host-connector-test")
        let connection = try await offPool { try HostConnection(path: path, queue: queue, appKey: SymmetricKey(size: .bits256)) }
        defer { queue.sync { connection.close() } }
        let byPath = connections(at: listening)
        #expect(byPath == 0)
        // Made by the path, nothing asked the host: its read ends here rather than wait for good.
        if byPath != 0 { _ = shutdown(host, Int32(SHUT_RDWR)) }
        let (sender, end) = try await served.value
        defer { Sys.close(end) }
        #expect(sender?.pid == getpid(), "\(String(describing: sender))")
        if let own = Platform.Processes.token(getpid()) {
            #expect(sender.map { $0.sameImage(as: own) } == true, "\(String(describing: sender)), this process \(own)")
        }

        // A request, no hello: it reaches the host's end at once.
        let seq = try connection.send(.census)
        var decoder = HostFrameDecoder()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        var request: HostRequestEnvelope?
        #expect(await eventually {
            let count = Sys.read(end, &buffer, buffer.count)
            if count > 0 { decoder.append(Data(buffer[0..<count])) }
            if let frame = try? decoder.next() { request = try? HostCoding.decode(HostRequestEnvelope.self, from: frame.payload) }
            return request != nil
        })
        #expect(request == HostRequestEnvelope(seq: seq, request: .census))

        // What the host sends on it comes back as events.
        var events: [HostEventEnvelope] = []
        let lock = NSLock()
        queue.sync {
            connection.onEvent = { event in
                lock.lock()
                events.append(event)
                lock.unlock()
            }
        }
        let reply = HostFrame.encode(.control, try HostCoding.encode(HostEventEnvelope(replyTo: seq, event: .ok)))
        #expect(reply.withUnsafeBytes { Platform.Sockets.send(end, $0.baseAddress, $0.count) } == reply.count)
        #expect(await eventually {
            lock.lock()
            defer { lock.unlock() }
            return events.contains { $0.replyTo == seq }
        })
    }

    /// H1's web ask (`HostConnector.web`) against a stand-in host on a connector's pair (Linux's `SOCK_SEQPACKET`, the
    /// Mac's stream with its framed messages, the Mac's H1): answers to other requests that came late (a tailnet listen's
    /// with its socket, a release's, a connection's) are passed over and their sockets closed, and its own is taken; an
    /// answer whose socket listens on another port than asked is refused.
    @Test func aWebAskTakesOnlyItsOwnAnswer() async throws {
        let (host, connector) = try #require(Platform.Sockets.pair(type: Platform.Sockets.connectorType))
        defer { Sys.close(host); Sys.close(connector) }
        let listening = try Platform.TCP.listen(family: .ipv4, address: "127.0.0.1", port: 0, backlog: 1).get()
        defer { Sys.close(listening) }
        let port = try #require(Platform.TCP.localPort(listening))
        let asked = HostWebListen.Request.listen(.loopback, address: "127.0.0.1", port: port)
        let stale = HostWebListen.Request.listen(.tailnet, address: "100.64.0.1", port: port)
        // The stand-in: reads the request, then sends the late answers and its own.
        let served = Task.detached { () -> [UInt8] in
            var request = [UInt8](repeating: 0, count: 256)
            let (count, _) = request.withUnsafeMutableBytes { Platform.Sockets.receiveConnectorRequest(host, into: $0) }
            _ = Platform.Sockets.sendConnectorMessage(HostWebListen.answer(stale, refusal: nil), with: [listening], over: host)
            _ = Platform.Sockets.sendConnectorMessage(HostWebListen.answer(.release(.loopback), refusal: nil), with: [], over: host)
            _ = Platform.Sockets.sendDescriptor(listening, over: host)
            _ = Platform.Sockets.sendConnectorMessage(HostWebListen.answer(asked, refusal: nil), with: [listening], over: host)
            return Array(request.prefix(max(count, 0)))
        }
        let answer = try await offPool { try HostConnector.web(asked, over: connector, timeout: 30) }
        #expect(try await served.value == HostWebListen.bytes(asked))
        guard case .ok(let fd?) = answer else { Issue.record("\(answer)"); return }
        defer { Sys.close(fd) }
        #expect(Platform.TCP.localPort(fd) == port)

        // Its own words, a socket on another port: refused, the socket closed.
        let elsewhere = HostWebListen.Request.listen(.loopback, address: "127.0.0.1", port: port == 65535 ? 1 : port + 1)
        let wrong = Task.detached {
            var request = [UInt8](repeating: 0, count: 256)
            _ = request.withUnsafeMutableBytes { Platform.Sockets.receiveConnectorRequest(host, into: $0) }
            _ = Platform.Sockets.sendConnectorMessage(HostWebListen.answer(elsewhere, refusal: nil), with: [listening], over: host)
        }
        let refused = try await offPool { try HostConnector.web(elsewhere, over: connector, timeout: 30) }
        await wrong.value
        guard case .refused(let why) = refused else { Issue.record("\(refused)"); return }
        #expect(why.contains("no socket listening on 127.0.0.1:"), "\(why)")
    }

    /// The web ask's bound covers its wait for the connector's lock: a connection asked for meanwhile, which the host
    /// never answers, holds it for its own 30 s, and the web ask gives up at its own.
    @Test func aWebAsksBoundCoversTheLocksWait() async throws {
        let (host, connector) = try #require(Platform.Sockets.pair(type: Platform.Sockets.connectorType))
        defer { Sys.close(host); Sys.close(connector) }
        // Its 30 s on a thread of its own: a Task.detached would hold a pool thread for them.
        let asking = Task { await offPool { _ = try? HostConnector.connect(over: connector, timeout: 30) } }
        // The connection's byte reached the host: its asker holds the lock.
        var byte: UInt8 = 0
        let (count, _) = await offPool { withUnsafeMutableBytes(of: &byte) { Platform.Sockets.receive(host, into: $0) } }
        #expect(count == 1)
        // Timed on the thread that waits, so a test resumed late (a pool every thread of which is blocked) isn't counted.
        let (web, took) = await offPool { () -> (Result<HostConnector.WebAnswer, Error>, TimeInterval) in
            let began = Date()
            let web = Result { try HostConnector.web(.release(.loopback), over: connector, timeout: 0.5) }
            return (web, Date().timeIntervalSince(began))
        }
        #expect(throws: HostConnector.Failure.timedOut) { try web.get() }
        #expect(took < Self.lockWaitBound, "it waited for the connection's 30 s")
        _ = shutdown(host, Int32(SHUT_RDWR))
        await asking.value
    }

    /// A connection's bound covers its wait for the connector's lock too (the review of the runtime hardening: the
    /// server's engine queue asks over it): one asked for meanwhile, which the host never answers, holds the lock for its
    /// own 30 s, and a second gives up at its own 0.5 s, while the first still waits.
    @Test func aConnectionsBoundCoversTheLocksWait() async throws {
        let (host, connector) = try #require(Platform.Sockets.pair(type: Platform.Sockets.connectorType))
        defer { Sys.close(host); Sys.close(connector) }
        let firstEnded = LockedFlag()
        // Its 30 s on a thread of its own: a Task.detached would hold a pool thread for them.
        let asking = Task {
            await offPool {
                _ = try? HostConnector.connect(over: connector, timeout: 30)
                firstEnded.set(true)
            }
        }
        var byte: UInt8 = 0
        let (count, _) = await offPool { withUnsafeMutableBytes(of: &byte) { Platform.Sockets.receive(host, into: $0) } }
        #expect(count == 1)
        // Whether the first had ended, read on the second's thread as it gives up: a test resumed late (a pool every
        // thread of which is blocked, the macOS run of 2026-11-30 after 942 s) would see the first's 30 s run out.
        let (second, ended) = await offPool { () -> (Result<Void, Error>, Bool?) in
            (Result { _ = try HostConnector.connect(over: connector, timeout: 0.5) }, firstEnded.value)
        }
        #expect(throws: HostConnector.Failure.timedOut) { try second.get() }
        #expect(ended == nil, "the second waited for the first to give up")
        _ = shutdown(host, Int32(SHUT_RDWR))
        await asking.value
    }

    /// The reviewer's sequence for the 2026-12-05 outage (every vault call of the node's server failed for 17 hours):
    /// an asker gives up after its byte went, the host answers it late, and the next asker asks. The stand-in tags each
    /// answer through its own end and keeps its copy of every end it sends, so what the asker reads doesn't hang on how
    /// long the Mac's kernel keeps a socket in transit. The next asker gets its own connection, not the one left for the
    /// asker that gave up, and nothing is left queued for the one after. Red before: it took the stale one (tag 1) and
    /// left its own on the connector, so every later asker took the previous one's.
    @Test func anAnswerLeftByAnAskerThatGaveUpIsNotTheNextAskersConnection() async throws {
        let (host, connector) = try #require(Platform.Sockets.pair(type: Platform.Sockets.connectorType))
        defer { Sys.close(host); Sys.close(connector) }
        Platform.Sockets.enableCredentials(host)
        let kept = Locked<[Int32]>([])
        defer { kept.get().forEach { Sys.close($0) } }
        /// An answer sent as the host sends one, tagged `tag` from the stand-in's end; both its ends kept here.
        func answered(_ tag: UInt8) -> Bool {
            guard let (mine, theirs) = Platform.Sockets.pair(type: Platform.Sockets.stream) else { return false }
            kept.change { $0 += [mine, theirs] }
            var tagged = tag
            return Platform.Sockets.send(mine, &tagged, 1) == 1 && Platform.Sockets.sendDescriptor(theirs, over: host)
        }
        // The first asker gives up; its byte, if it went (a call whose time was up before it sent sends none), is read
        // without waiting, and its answer queued late either way.
        let gaveUp = await offPool { Result { try HostConnector.connect(over: connector, timeout: 0.5) } }
        #expect(throws: HostConnector.Failure.timedOut) { try gaveUp.get() }
        let late = await offPool { () -> Bool in
            var pending = pollfd(fd: host, events: Int16(POLLIN), revents: 0)
            if poll(&pending, 1, 0) == 1 {
                var byte: UInt8 = 0
                _ = withUnsafeMutableBytes(of: &byte) { Platform.Sockets.receive(host, into: $0) }
            }
            return answered(1)
        }
        #expect(late)

        // The next asker, answered as it asks.
        let second = Task { await offPool { Result { try HostConnector.connect(over: connector, timeout: 30) } } }
        let served = await offPool { () -> Bool in
            var byte: UInt8 = 0
            let (count, _) = withUnsafeMutableBytes(of: &byte) { Platform.Sockets.receive(host, into: $0) }
            return count == 1 && answered(2)
        }
        #expect(served)
        let fd = try await second.value.get()
        defer { Sys.close(fd) }
        let (tag, left) = await offPool { () -> (UInt8?, Int32) in
            var readable = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            var tag: UInt8 = 0
            let read = poll(&readable, 1, 30_000) == 1 && Sys.read(fd, &tag, 1) == 1
            var waiting = pollfd(fd: connector, events: Int16(POLLIN), revents: 0)
            return (read ? tag : nil, poll(&waiting, 1, 0))
        }
        #expect(tag == 2, "it took tag \(String(describing: tag)): the connection left for the asker that gave up")
        #expect(left == 0, "an answer is left on the connector for the next asker")
    }
}
