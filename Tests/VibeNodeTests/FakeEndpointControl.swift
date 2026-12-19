import Foundation
import VibeCore
@testable import VibeNode

/// A stand-in for linuxhost's endpoint's control socket (`control.sock`), for `EndpointReaders` and `vibeswitcher
/// readers`: it greets as this build's endpoint does (`hello`, then a `peer.state` and its `readers.state`), or answers
/// `mismatch`, or says nothing; it answers each `reads.close` with the report after it, and records each one asked.
/// The report it sends is a line the test may set whole (one this build doesn't write, to check the adapter fails
/// closed). Each connection on a thread of its own; `stop` ends them all.
final class FakeEndpointControl: @unchecked Sendable {
    enum Greeting {
        case hello
        /// A node of another control version is told so, and nothing else is taken.
        case mismatch
        /// The `hello` is read and never answered.
        case silent
    }

    let path: String
    private let listener: Int32
    private let lock = NSLock()
    private var report: EndpointControl.ReadersReport
    private var rawLine: String?
    private var closingsAsked: [String?] = []
    private var greetingNow = Greeting.hello
    private var open: [Int32] = []
    private var stopped = false
    /// Whether a `reads.close` changes the report (an endpoint whose closing doesn't land: false).
    var applies = true

    init(_ scratch: Scratch, report: EndpointControl.ReadersReport = .init(reads: .on, generation: 3)) throws {
        path = try scratch.shortFolder("ctl").appendingPathComponent("control.sock").path
        listener = try UnixSocket.listen(path: path)
        self.report = report
        let thread = Thread { [self] in accepting() }
        thread.name = "fake-endpoint-control"
        thread.start()
    }

    /// The report sent now (and after each closing).
    var current: EndpointControl.ReadersReport {
        get { lock.withLock { report } }
        set { lock.withLock { report = newValue; rawLine = nil } }
    }
    /// A line sent in place of the report, as given.
    var raw: String? {
        get { lock.withLock { rawLine } }
        set { lock.withLock { rawLine = newValue } }
    }
    var greeting: Greeting {
        get { lock.withLock { greetingNow } }
        set { lock.withLock { greetingNow = newValue } }
    }
    /// The closings asked, in order (nil: all).
    var closings: [String?] { lock.withLock { closingsAsked } }

    func stop() {
        let fds = lock.withLock { () -> [Int32] in
            stopped = true
            return open
        }
        fds.forEach { _ = shutdown($0, Int32(SHUT_RDWR)) }
        _ = shutdown(listener, Int32(SHUT_RDWR))
    }

    deinit {
        stop()
        Sys.close(listener)
    }

    private var isStopped: Bool { lock.withLock { stopped } }

    private func accepting() {
        while !isStopped {
            var watched = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
            guard poll(&watched, 1, 200) >= 0 || errno == EINTR else { return }
            guard watched.revents & Int16(POLLIN) != 0 else { continue }
            let fd = Platform.Sockets.accept(listener)
            guard fd >= 0 else { continue }
            Platform.Sockets.noSigPipe(socket: fd)
            lock.withLock { open.append(fd) }
            let thread = Thread { [self] in serve(fd) }
            thread.name = "fake-endpoint-connection"
            thread.start()
        }
    }

    private func line() -> Data {
        lock.withLock { rawLine.map { Data($0.utf8) } ?? EndpointControl.FromEndpoint.readersState(report).line }
    }

    private func send(_ fd: Int32, _ bytes: Data) { _ = SocketIO.write(fd, bytes + Data([0x0A]), within: 10) }

    private func serve(_ fd: Int32) {
        defer {
            lock.withLock { open.removeAll { $0 == fd } }
            Sys.close(fd)
        }
        let lines = EndpointControl.Lines(fd: fd)
        guard let first = lines.next(stopped: { self.isStopped }), case .hello? = EndpointControl.FromNode(line: first) else { return }
        switch greeting {
        case .mismatch:
            send(fd, EndpointControl.FromEndpoint.mismatch(version: NodeLinks.controlVersion).line)
            return
        case .silent:
            // Held until the node gives up and closes, or the stand-in stops.
            while lines.next(stopped: { self.isStopped }) != nil {}
            return
        case .hello:
            send(fd, EndpointControl.FromEndpoint.hello(version: NodeLinks.controlVersion).line)
        }
        send(fd, EndpointControl.FromEndpoint.peerState(.init(generation: 3, peer: "", name: "", reachable: false, since: 0, refused: false)).line)
        send(fd, line())
        while let line = lines.next(stopped: { self.isStopped }) {
            guard case .readsClose(let device)? = EndpointControl.FromNode(line: line) else { continue }
            lock.withLock {
                closingsAsked.append(device)
                guard applies else { return }
                if let device {
                    report.reading.removeAll { $0.id == device }
                    if !report.closed.contains(device) { report.closed.append(device) }
                } else {
                    if report.reads == .on { report.reads = .off }
                    report.reading = []
                }
            }
            send(fd, self.line())
        }
    }
}
