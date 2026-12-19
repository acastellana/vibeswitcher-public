#if canImport(Darwin)
import Darwin
import Foundation
import Testing
@testable import VibeCore
@testable import VibeHost

/// A write to a socket whose peer has gone fails (EPIPE), never raises SIGPIPE: the guard (SO_NOSIGPIPE) is on every
/// socket before anything can close its other end, since macOS refuses the option (EINVAL) once the peer has closed.
@Suite struct SocketPipeGuardTests {
    private let scratch = Scratch()

    /// A listening socket made without `UnixSocket.listen`, so without the guard: what it accepts has none either.
    private func unguardedListener(_ path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = try UnixSocket.address(path)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        try #require(bound == 0 && Darwin.listen(fd, 16) == 0)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        return fd
    }

    /// Whether a write to `fd` fails without raising SIGPIPE (F_GETNOSIGPIPE).
    private func guarded(_ fd: Int32) -> Bool { fcntl(fd, F_GETNOSIGPIPE) == 1 }

    /// The host closing a client as it accepts it (its 129th, `maxClients`), before the client's connect returns to its
    /// caller: the client's first write fails with EPIPE and raises nothing.
    @Test func aClientTheHostClosesAsItConnectsKeepsItsGuard() throws {
        let path = scratchSocketPath()
        let listener = try UnixSocket.listen(path: path)
        defer { Darwin.close(listener); unlink(path) }
        var seams = UnixSocket.Seams()
        var closedByHost = false
        seams.connected = { _ in
            // The listener is nonblocking and the connection is already in its queue: connect(2) has returned.
            let accepted = Darwin.accept(listener, nil, nil)
            closedByHost = accepted >= 0 && Darwin.close(accepted) == 0
        }
        let client = try UnixSocket.connect(path: path, patience: 0, pause: { _ in }, seams: seams)
        defer { Darwin.close(client) }
        try #require(closedByHost)
        // Unguarded, this write would raise SIGPIPE (and end a process that doesn't ignore it): not made then.
        try #require(guarded(client), "the client's socket has no SO_NOSIGPIPE: its first write would raise SIGPIPE")
        var byte: UInt8 = 1
        #expect(Darwin.write(client, &byte, 1) == -1)
        #expect(errno == EPIPE)
    }

    /// The guard is on the socket before it connects: nothing the host does to its end can leave it without.
    @Test func theGuardIsSetBeforeTheConnect() throws {
        let path = scratchSocketPath()
        let listener = try UnixSocket.listen(path: path)
        defer { Darwin.close(listener); unlink(path) }
        var order: [String] = []
        var seams = UnixSocket.Seams()
        seams.guardPipe = { order.append("guard"); return UnixSocket.guardPipe($0) }
        seams.connected = { order.append(self.guarded($0) ? "connected, guarded" : "connected, unguarded") }
        let client = try UnixSocket.connect(path: path, patience: 0, pause: { _ in }, seams: seams)
        defer { Darwin.close(client) }
        #expect(order == ["guard", "connected, guarded"])
    }

    /// What the host accepts starts with its listener's guard, also when the client has gone by then (when macOS
    /// refuses to set one).
    @Test func anAcceptedSocketHasTheGuardThoughItsClientHasGone() throws {
        let path = scratchSocketPath()
        let listener = try UnixSocket.listen(path: path)
        defer { Darwin.close(listener); unlink(path) }
        #expect(guarded(listener))
        Darwin.close(try UnixSocket.connect(path: path))
        let accepted = Darwin.accept(listener, nil, nil)
        try #require(accepted >= 0)
        defer { Darwin.close(accepted) }
        #expect(guarded(accepted))
        #expect(UnixSocket.configure(accepted))
        var byte: UInt8 = 1
        #expect(Darwin.write(accepted, &byte, 1) == -1)
        #expect(errno == EPIPE)
    }

    /// macOS refusing the option (a socket whose peer has closed, and no guard from its listener) isn't passed over:
    /// `configure` says the socket has no guard.
    @Test func aSocketLeftWithoutTheGuardIsToldApart() throws {
        let path = scratchSocketPath()
        let listener = try unguardedListener(path)
        defer { Darwin.close(listener); unlink(path) }
        Darwin.close(try UnixSocket.connect(path: path))
        let accepted = Darwin.accept(listener, nil, nil)
        try #require(accepted >= 0)
        defer { Darwin.close(accepted) }
        errno = 0
        #expect(!UnixSocket.configure(accepted))
        #expect(errno == EINVAL)
        #expect(!guarded(accepted))
    }

    /// A socket that can't be given the guard is closed, and the connect fails saying so: nothing is connected or written.
    @Test func aRefusedGuardFailsTheConnectAndClosesItsSocket() throws {
        let path = scratchSocketPath()
        let listener = try UnixSocket.listen(path: path)
        defer { Darwin.close(listener); unlink(path) }
        // Marks the socket (a receive buffer no other has), to tell it from another that takes its number once closed.
        let mark: Int32 = 54_321
        func marked(_ fd: Int32) -> Bool {
            var size: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            return getsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, &length) == 0 && size == mark
        }
        var refused: Int32 = -1
        var markTook = false
        var seams = UnixSocket.Seams()
        seams.guardPipe = { fd in
            var size = mark
            setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size))
            refused = fd
            markTook = marked(fd)
            errno = EINVAL
            return false
        }
        var pauses = 0
        let failure = #expect(throws: UnixSocket.Failure.self) {
            try UnixSocket.connect(path: path, patience: 1, pause: { _ in pauses += 1 }, seams: seams)
        }
        #expect(failure == .system("SO_NOSIGPIPE", EINVAL))
        #expect(failure?.description == "couldn't keep a write to a closed socket from raising SIGPIPE (setsockopt SO_NOSIGPIPE: Invalid argument)")
        #expect(pauses == 0)
        try #require(refused >= 0 && markTook)
        #expect(!marked(refused), "the refused socket is still open")
        // It never connected.
        #expect(Darwin.accept(listener, nil, nil) == -1)
        #expect(errno == EAGAIN)
    }

    /// The host closes a connection it can't guard before writing to it (its challenge), and says so in its log. Only
    /// a listener that had no guard gets there: one this build didn't make.
    @Test func theHostClosesAConnectionItCantGuardAndLogsIt() async throws {
        let path = scratchSocketPath()
        let lock = path + ".lock"
        let log = scratch.url("pipe-guard").appendingPathComponent("host.log").path
        defer { unlink(path); unlink(lock) }
        let lockFD = open(lock, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        #expect(flock(lockFD, LOCK_EX | LOCK_NB) == 0)
        let listener = try unguardedListener(path)
        var config = HostServer.Config(socketPath: path, lockPath: lock, shell: "/bin/sh", launcher: hostLauncher,
                                       baseEnvironment: ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory()], hostBuild: 43)
        config.idleExit = nil
        config.logPath = log
        let server = HostServer(config: config)
        _ = try server.start(restoring: HostHandover.State(fromBuild: 42, startedAt: Date(), lockFD: lockFD, listenFD: listener,
                                                          secretFD: nil, sessions: []))
        defer { server.stop(terminateSessions: true) }
        // On the host's queue, which accepts nothing until this returns: the client has gone when it's accepted.
        try server.queue.sync { _ = Darwin.close(try UnixSocket.connect(path: path)) }
        #expect(await eventually {
            ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").contains("closed a connection it couldn't guard against SIGPIPE (SO_NOSIGPIPE: Invalid argument)")
        })
    }
}
#endif
