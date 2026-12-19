import Foundation
import Testing
@testable import VibeCore
@testable import VibeHost

/// A connection the host makes for its app and sends through the app's connector stays usable however long it waits
/// there unreceived (2026-12-05: the node's server took each connection one call late, after a call that gave up, so
/// every one had waited on the connector from one vault call to the next; the Mac's kernel breaks a socket held only
/// by a message in transit after about 100 ms, so each read end-of-file at once, "The session host closed the connection
/// before answering", and every state change of the node failed for 17 hours). The host now keeps its copy of the end
/// it sent until the app's first bytes arrive on the connection (`ClientConnection.inTransit`).
@Suite(hostTestLimit) struct ConnectorInTransitTests {
    let temp = Scratch()

    /// This process as the connector's app (the Mac: its pid and code; Linux: its token), one connection asked for and
    /// left on the connector for a second, as the server's off-by-one left each, then taken: its hello is welcomed.
    /// The second is the fault's condition (time in transit), not a wait for an event: the test passes however long
    /// it is once the fix is in. Red before on the Mac: the connection read end-of-file.
    @Test func aConnectionLeftOnTheConnectorIsStillTheAppsWhenTaken() async throws {
        let dir = "\(shortScratchRoot)/vsit-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let host = try TestHost(vault: LeadVault.Book(), log: dir + "/host.log", appConnector: false, removing: dir)
        let connector: Int32
        if Platform.CodeIdentity.isAvailable {
            let own = try #require(Platform.CodeIdentity.ownCdhash())
            connector = try #require(host.server.openServerChildConnector(requireNonDumpable: false, onDumpable: nil))
            host.server.setAppConnectorChild(getpid(), code: own, for: connector)
        } else {
            connector = try #require(host.server.openAppConnector(expecting: Platform.Processes.token(getpid()), requireNonDumpable: false, onDumpable: nil))
        }
        defer {
            host.server.closeAppConnector(connector)
            Sys.close(connector)
        }
        let taken = try await offPool { try Self.takenLate(over: connector) }
        #expect(taken.answered, "the host didn't answer: \(Self.said(dir))")
        #expect(taken.received, "no connection: errno \(taken.errno)")
        #expect(!taken.ended, "the connection read end-of-file: the kernel broke it while it waited on the connector\n\(Self.said(dir))")
        guard let reply = taken.reply, case .welcome = reply.event, reply.replyTo == 1 else {
            Issue.record("its hello: \(String(describing: taken.reply))")
            return
        }
    }

    /// What asking for a connection, leaving it on the connector a second and then saying hello on it came to.
    struct Taken {
        var answered = false
        var received = false
        var errno: Int32 = 0
        var ended = false
        var reply: HostEventEnvelope?
    }

    /// The blocking part, off Swift's pool: the request, the wait for the host's answer, the second it is left, the
    /// hello and its reply.
    static func takenLate(over connector: Int32) throws -> Taken {
        var taken = Taken()
        var byte = UInt8(ascii: "c")
        guard Platform.Sockets.send(connector, &byte, 1) == 1 else { return taken }
        var waiting = pollfd(fd: connector, events: Int16(POLLIN), revents: 0)
        taken.answered = poll(&waiting, 1, 30_000) == 1
        guard taken.answered else { return taken }
        // Left unreceived, as each connection was between one vault call and the next.
        Thread.sleep(forTimeInterval: 1)
        guard let fd = Platform.Sockets.receiveDescriptor(over: connector) else {
            taken.errno = Foundation.errno
            return taken
        }
        taken.received = true
        defer { Sys.close(fd) }
        let hello = HostFrame.encode(.control, try HostCoding.encode(HostRequestEnvelope(seq: 1, request: .hello(protocolVersion: HostProtocol.version, app: "test"))))
        guard hello.withUnsafeBytes({ Platform.Sockets.send(fd, $0.baseAddress, $0.count) }) == hello.count else {
            taken.ended = true
            return taken
        }
        var decoder = HostFrameDecoder()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while taken.reply == nil {
            var readable = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&readable, 1, 30_000) == 1 else { break }
            let count = Sys.read(fd, &buffer, buffer.count)
            if count <= 0 {
                taken.ended = true
                break
            }
            decoder.append(Data(buffer[0..<count]))
            if let frame = try decoder.next() { taken.reply = try HostCoding.decode(HostEventEnvelope.self, from: frame.payload) }
        }
        return taken
    }

    static func said(_ dir: String) -> String { (try? String(contentsOfFile: dir + "/host.log", encoding: .utf8)) ?? "" }
}
