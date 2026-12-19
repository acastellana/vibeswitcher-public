import Foundation
import VibeCore

/// The `ReadersSource` of linuxhost's node: the endpoint, over its control socket (`control.sock`, the two-node design's
/// "How the user's node talks to it"). Each call is a connection of its own: `hello`, then the endpoint's `readers.state`
/// (sent after the greeting and on each change); a closing sends `reads.close` and waits for the report that shows it
/// done. The node's own `EndpointControlClient` (node links) is left alone: this works whether links are on or not.
///
/// Fail closed: an endpoint that isn't there or doesn't answer in time, or a line this build doesn't write, reads as
/// `custody`; a control protocol that isn't this node's (`mismatch`, an older endpoint's or a newer one's report) reads
/// as `needsUpdate`. Never as `on`. A closing that can't be confirmed is refused, saying so.
///
/// What the endpoint's report says, mapped to the page's shape (`state(from:)`): its `reads` is the page's `state` (the
/// page's `needs-update` and `mac` are the node's alone); `reading` is the page's `readers`; each device has its stable
/// id and its MagicDNS name only (no system), and a closed device its id only; no line crosses (the node adds Read
/// again's, each Unblock and the operator's, `Readers.state`); `generation` 0 (no trust file read) is the node's nil,
/// so no helper line is shown; an operator without a name is one the page names no one for; and `closed` is always
/// written, empty or not.
public final class EndpointReaders: ReadersSource, @unchecked Sendable {
    /// The endpoint's control socket.
    public let path: String
    /// How long one call waits for the endpoint, all told.
    public let patience: TimeInterval

    /// Linuxhost's endpoint's control socket (`/run/vibeswitcher-endpoint/control.sock`).
    public static let usersNode = NodeLinkService.Linuxhost.runFolder + "/" + NodeEndpoint.controlName

    public static let notAnsweringWords = "the endpoint isn't answering (`systemctl status vibeswitcher-endpoint`): nothing was closed"
    public static let unconfirmedWords = "the endpoint didn't confirm the closing in time: run it again, or `vibeswitcher readers` to see"

    public init(path: String = EndpointReaders.usersNode, patience: TimeInterval = 5) {
        self.path = path
        self.patience = patience
    }

    // MARK: The mapping

    /// The endpoint's report as the seam's state.
    public static func state(from report: EndpointControl.ReadersReport) -> ReadersState {
        let reads: ReadersState.Reads
        switch report.reads {
        case .on: reads = .on
        case .notSetUp: reads = .notSetUp
        case .off: reads = .off
        // The page shows an operator with no name as one ("an account is Tailscale's operator").
        case .operatorSet: reads = .operatorSet(report.operatorName ?? "")
        case .notExact: reads = .notExact
        case .custody: reads = .custody
        case .retired: reads = .retired
        }
        return ReadersState(reads: reads, generation: report.generation == 0 ? nil : report.generation,
                            reading: report.reading.map { .init(id: $0.id, name: $0.name, system: nil) },
                            closed: report.closed.map { .init(id: $0, name: nil, system: nil) }, line: nil)
    }

    // MARK: The seam

    public func state() -> ReadersState {
        switch greeted() {
        case .failure(let failure): return ReadersState(reads: failure.reads)
        case .success(let connection):
            defer { connection.close() }
            switch connection.report() {
            case .failure(let failure): return ReadersState(reads: failure.reads)
            case .success(let report): return Self.state(from: report)
            }
        }
    }

    public func close(device: String?) -> ReadersRefusal? {
        if let device, !TrustFile.isStableID(device) { return ReadersRefusal("\(device) isn't a Tailscale stable id: nothing was closed") }
        let connection: Connection
        switch greeted() {
        case .failure(let failure): return ReadersRefusal(failure.words)
        case .success(let made): connection = made
        }
        defer { connection.close() }
        // The greeting's report first: what comes after the closing is then the endpoint's answer to it.
        if case .failure(let failure) = connection.report() { return ReadersRefusal(failure.words) }
        guard connection.send(.readsClose(device: device)) else { return ReadersRefusal(Self.notAnsweringWords) }
        while true {
            switch connection.report() {
            // Sent: whatever ends the wait now, the closing may have landed, so "nothing was closed" isn't said.
            case .failure: return ReadersRefusal(Self.unconfirmedWords)
            case .success(let report):
                if Self.shows(report, closed: device) { return nil }
            }
        }
    }

    /// Whether `report` shows `device` closed (nil: every reader, Turn off): not reading, and listed closed; or, for
    /// all, nobody reading and reads not on.
    static func shows(_ report: EndpointControl.ReadersReport, closed device: String?) -> Bool {
        guard let device else { return report.reads != .on && report.reading.isEmpty }
        return report.closed.contains(device) && !report.reading.contains { $0.id == device }
    }

    // MARK: The connection

    /// Why a call got no report.
    enum Failure: Error, Equatable {
        /// No socket, a refused connection, the endpoint's end, or a line this build doesn't write.
        case notAnswering
        /// Nothing within `patience`.
        case silent
        /// The endpoint's control protocol isn't this node's.
        case mismatch

        var reads: ReadersState.Reads { self == .mismatch ? .needsUpdate : .custody }
        var words: String { self == .mismatch ? EndpointControl.mismatchWords + ": nothing was closed" : EndpointReaders.notAnsweringWords }
    }

    final class Connection {
        let fd: Int32
        let lines: EndpointControl.Lines
        let deadline: Date

        init(fd: Int32, deadline: Date) {
            self.fd = fd
            self.deadline = deadline
            lines = EndpointControl.Lines(fd: fd)
        }

        func close() { Sys.close(fd) }

        func send(_ message: EndpointControl.FromNode) -> Bool {
            SocketIO.write(fd, message.line + Data([0x0A]), within: max(0.1, Steady.left(until: deadline)))
        }

        /// The next message, passing over none.
        func next() -> Result<EndpointControl.FromEndpoint, Failure> {
            var late = false
            guard let line = lines.next(stopped: {
                late = Steady.left(until: deadline) <= 0
                return late
            }, idle: max(0.05, min(1, Steady.left(until: deadline)))) else { return .failure(late ? .silent : .notAnswering) }
            guard let message = EndpointControl.FromEndpoint(line: line) else {
                // A report this build doesn't write (a field it doesn't know, or one missing): the endpoint is of
                // another version. Anything else: not this endpoint's.
                return .failure(line.starts(with: Data(#"{"kind":"readers.state""#.utf8)) ? .mismatch : .notAnswering)
            }
            return .success(message)
        }

        /// The next `readers.state`, passing over the peer's messages and the relay's (every greeted connection hears
        /// them; the node's own control connection, `PeerStore`, is the one that answers a relay).
        func report() -> Result<EndpointControl.ReadersReport, Failure> {
            while true {
                switch next() {
                case .failure(let failure): return .failure(failure)
                case .success(.readersState(let report)): return .success(report)
                case .success(.mismatch): return .failure(.mismatch)
                case .success(.peerState), .success(.peerSummary), .success(.relayWanted), .success(.revoke): continue
                // A second greeting isn't the endpoint's.
                case .success(.hello): return .failure(.notAnswering)
                }
            }
        }
    }

    /// A greeted connection, or why there is none.
    func greeted() -> Result<Connection, Failure> {
        guard var address = Platform.Sockets.unixAddress(path) else { return .failure(.notAnswering) }
        let made = Platform.Sockets.makeSocket(type: Platform.Sockets.stream)
        guard made >= 0 else { return .failure(.notAnswering) }
        Platform.Sockets.noSigPipe(socket: made)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(made, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        let connection = Connection(fd: made, deadline: Steady.now().addingTimeInterval(patience))
        guard connected == 0, connection.send(.hello(version: NodeLinks.controlVersion)) else {
            connection.close()
            return .failure(.notAnswering)
        }
        switch connection.next() {
        case .success(.hello(let version)) where version == NodeLinks.controlVersion: return .success(connection)
        case .success(.hello), .success(.mismatch):
            connection.close()
            return .failure(.mismatch)
        case .success:
            connection.close()
            return .failure(.notAnswering)
        case .failure(let failure):
            connection.close()
            return .failure(failure)
        }
    }
}
