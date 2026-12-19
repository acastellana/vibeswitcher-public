import Foundation
import Testing
@testable import VibeCore
@testable import VibeHost

/// The seamless design's reserved backend on the host's side (slice 5; `HostWebListeners`' `serve` place,
/// `ServeHandoff`), through its seam: no systemd here. The test's own listening socket stands for the one PID 1 holds
/// for the root socket unit, a fake passer hands it over a scratch Unix socket as the unit's service does, and the
/// `/proc/net/tcp` rows are given. The host never binds the backend itself: without the handed socket it refuses; it
/// takes only root's socket; a revoke keeps the reservation; a refused ask keeps what is held; a stopped host leaves
/// the port held and a queued request is answered by the next host; and the setup's passer program hands the socket
/// over as the host takes it.
struct HostWebListenServeTests {
    /// The socket the unit holds, at 127.0.0.1 on a port of the kernel's pick, with its port and inode.
    struct Unit {
        var fd: Int32
        var port: UInt16
        var inode: UInt64

        init() throws {
            fd = try Platform.TCP.listen(family: .ipv4, address: "127.0.0.1", port: 0, backlog: 16).get()
            port = try #require(Platform.TCP.localPort(fd))
            var info = stat()
            fstat(fd, &info)
            inode = UInt64(info.st_ino)
        }
    }

    /// A `/proc/net/tcp` text with one listening row at 127.0.0.1:`port`.
    static func rows(port: UInt16, uid: Int, inode: UInt64) -> String {
        let local = "0100007F:" + String(format: "%04X", port)
        return "  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n"
            + "   0: \(local) 00000000:0000 0A 00000000:00000000 00:00000000 00000000  \(uid)        0 \(inode) 1 0000000000000000 100 0 0 10 0"
    }

    /// The unit's service as the host meets it: a Unix socket at `path` that hands `fd` to each connection, one byte
    /// carrying it, until stopped.
    final class Passer: @unchecked Sendable {
        let path = scratchSocketPath()
        private let listener: Int32
        private let lock = NSLock()
        private var stopped = false
        private(set) var handed = 0
        private let done = DispatchSemaphore(value: 0)

        init(handing fd: Int32) throws {
            listener = Platform.Sockets.makeSocket(type: Platform.Sockets.stream)
            var address = try #require(Platform.Sockets.unixAddress(path))
            let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
            guard bound == 0, Sys.listen(listener, 8) == 0 else { throw CocoaError(.fileWriteUnknown) }
            Thread.detachNewThread { [self] in
                while !lock.withLock({ stopped }) {
                    var watched = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
                    guard poll(&watched, 1, 50) > 0 else { continue }
                    let connection = accept(listener, nil, nil)
                    guard connection >= 0 else { continue }
                    if Platform.Sockets.sendDescriptor(fd, over: connection) { lock.withLock { handed += 1 } }
                    Sys.close(connection)
                }
                done.signal()
            }
        }

        func stop() {
            lock.withLock { stopped = true }
            _ = patiently(done, hangGuard)
            Sys.close(listener)
            unlink(path)
        }
    }

    private func squat(_ port: UInt16) -> Bool {
        guard case .success(let fd) = Platform.TCP.listen(family: .ipv4, address: "127.0.0.1", port: port, backlog: 1) else { return false }
        Sys.close(fd)
        return true
    }

    private func host(_ path: String, port: UInt16, rows: @escaping @Sendable () -> String?, lines: ServeLines? = nil) -> HostWebListeners {
        HostWebListeners(usersHost: false, note: { line in lines?.add(line) }, serveHandoff: ServeHandoff(path: path, port: port, patience: 5, rows: rows))
    }

    @Test func serveWithoutTheHandedSocketIsRefused() throws {
        // A free port, and nothing handing a socket over.
        let free = try Unit()
        let port = free.port
        Sys.close(free.fd)
        let held = host(scratchSocketPath(), port: port, rows: { Self.rows(port: port, uid: 0, inode: 0) })
        defer { held.closeAll() }
        guard case .failure(let refusal) = held.listen(.serve, address: "127.0.0.1", port: port) else {
            Issue.record("served without the handed socket")
            return
        }
        #expect(refusal.why.contains("never binds it itself") && refusal.why.contains("serve-setup"), "\(refusal.why)")
        #expect(held.port(.serve) == nil)
        #expect(squat(port), "the host bound nothing there")
        // Where serve isn't offered (the Mac's `ServeHandoff.machine()`), nothing is taken either.
        let mac = HostWebListeners(usersHost: false, note: { _ in }, serveHandoff: nil)
        defer { mac.closeAll() }
        guard case .failure(let none) = mac.listen(.serve, address: "127.0.0.1", port: port) else {
            Issue.record("served with no hand-off")
            return
        }
        #expect(none.why.contains("isn't offered"), "\(none.why)")
        #expect(squat(port))
    }

    /// A socket of the uid's, or another than root's at the port, or no rows: refused, and nothing held.
    @Test func onlyRootsSocketIsTaken() throws {
        let unit = try Unit()
        defer { Sys.close(unit.fd) }
        let passer = try Passer(handing: unit.fd)
        defer { passer.stop() }
        let port = unit.port, inode = unit.inode
        for (rows, why) in [(Self.rows(port: port, uid: 1000, inode: inode), "uid 1000"), (Self.rows(port: port, uid: 0, inode: inode + 1), "isn't the one root holds"),
                            (nil, "can't be read")] as [(String?, String)] {
            let held = host(passer.path, port: port, rows: { rows })
            defer { held.closeAll() }
            guard case .failure(let refusal) = held.listen(.serve, address: "127.0.0.1", port: port) else {
                Issue.record("taken: \(why)")
                continue
            }
            #expect(refusal.why.contains(why), "\(refusal.why)")
            #expect(held.port(.serve) == nil)
        }
        let held = host(passer.path, port: port, rows: { Self.rows(port: port, uid: 0, inode: inode) })
        defer { held.closeAll() }
        let fd = try held.listen(.serve, address: "127.0.0.1", port: port).get()
        #expect(Platform.TCP.isListening(fd) && Platform.TCP.localPort(fd) == port)
        #expect(fcntl(fd, F_GETFD) & FD_CLOEXEC != 0, "no session inherits it")
    }

    /// `web release serve` (a revoke) closes nothing: the backend stays held by the host too, so even with the unit's
    /// own copy gone the port isn't free; asked again, the same socket, with no hand-off.
    @Test func revokeKeepsTheServeBackendReserved() throws {
        let unit = try Unit()
        let port = unit.port, inode = unit.inode
        let passer = try Passer(handing: unit.fd)
        let lines = ServeLines()
        let held = host(passer.path, port: port, rows: { Self.rows(port: port, uid: 0, inode: inode) }, lines: lines)
        defer { held.closeAll() }
        let fd = try held.listen(.serve, address: "127.0.0.1", port: port).get()
        passer.stop()
        // Only the host's copy holds it now.
        Sys.close(unit.fd)
        #expect(!squat(port))
        held.release(.serve)
        #expect(held.port(.serve) == port, "still held")
        #expect(!squat(port), "the reservation outlives the revoke")
        #expect(try held.listen(.serve, address: "127.0.0.1", port: port).get() == fd, "the same socket, with no hand-off")
        #expect(lines.all.contains { $0.contains("web listener serve 127.0.0.1:\(port) kept") }, "\(lines.all)")
    }

    /// An ask the host refuses (another port, another address) leaves the held socket held, never closed first.
    @Test func aRefusedAskKeepsTheHeldServeSocket() throws {
        let unit = try Unit()
        let passer = try Passer(handing: unit.fd)
        let port = unit.port, inode = unit.inode
        let held = host(passer.path, port: port, rows: { Self.rows(port: port, uid: 0, inode: inode) })
        defer { held.closeAll() }
        let fd = try held.listen(.serve, address: "127.0.0.1", port: port).get()
        passer.stop()
        Sys.close(unit.fd)
        let other = port == UInt16.max ? port - 1 : port + 1
        #expect(throws: (any Error).self) { try held.listen(.serve, address: "127.0.0.1", port: other).get() }
        #expect(throws: (any Error).self) { try held.listen(.serve, address: "127.0.0.2", port: port).get() }
        #expect(held.port(.serve) == port && !squat(port))
        #expect(try held.listen(.serve, address: "127.0.0.1", port: port).get() == fd)
    }

    /// The host stops (its sockets closed): the unit's copy keeps the port, a request sent meanwhile waits in its
    /// queue, and the next host takes the socket again and answers it (slice 1's spike, through the seam).
    @Test func aKilledHostLeavesThePortHeld() async throws {
        let unit = try Unit()
        defer { Sys.close(unit.fd) }
        let passer = try Passer(handing: unit.fd)
        defer { passer.stop() }
        let port = unit.port, inode = unit.inode
        let first = host(passer.path, port: port, rows: { Self.rows(port: port, uid: 0, inode: inode) })
        _ = try first.listen(.serve, address: "127.0.0.1", port: port).get()
        first.closeAll()
        #expect(!squat(port), "held across the host's stop")
        // A request while no host runs.
        let client = try Platform.TCP.connect(family: .ipv4, address: "127.0.0.1", port: port).get()
        defer { Sys.close(client) }
        #expect(Sys.write(client, "ping", 4) == 4)
        let next = host(passer.path, port: port, rows: { Self.rows(port: port, uid: 0, inode: inode) })
        defer { next.closeAll() }
        let fd = try next.listen(.serve, address: "127.0.0.1", port: port).get()
        var connection: Int32 = -1
        #expect(await eventually { connection = accept(fd, nil, nil); return connection >= 0 }, "the queued request")
        defer { if connection >= 0 { Sys.close(connection) } }
        _ = fcntl(connection, F_SETFL, fcntl(connection, F_GETFL) & ~O_NONBLOCK)
        var buffer = [UInt8](repeating: 0, count: 4)
        #expect(buffer.withUnsafeMutableBytes { Sys.read(connection, $0.baseAddress, 4) } == 4 && buffer == Array("ping".utf8))
    }

    /// The setup line's passer program (`ServeSetup.passer`), run as systemd runs it (the held socket as fd 3,
    /// `LISTEN_PID` and `LISTEN_FDS`), hands the socket to the host's take. Started before the uid's runtime folder
    /// exists (a reboot without linger), it waits for it rather than exiting: a passer that kept failing to start
    /// would have systemd stop the socket unit and free the port.
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: ServeSetup.python))) func thePasserHandsTheHeldSocketToTheHost() async throws {
        let unit = try Unit()
        defer { Sys.close(unit.fd) }
        let folder = scratchSocketPath() + "d"
        let program = scratchSocketPath() + ".py", path = folder + "/s"
        try (ServeSetup.passer.joined(separator: "\n") + "\n").write(toFile: program, atomically: true, encoding: .utf8)
        defer { unlink(program); unlink(path); rmdir(folder) }
        var spawn = Platform.Spawn(executable: "/bin/sh", arguments: ["/bin/sh", "-c", "exec 3<&0 0</dev/null; LISTEN_PID=$$ LISTEN_FDS=1 exec \(ServeSetup.python) -I \(program) \(path)"])
        spawn.stdin = .descriptor(unit.fd)
        let said = folder + ".out"
        defer { unlink(said) }
        spawn.stdout = .path(said, flags: O_WRONLY | O_CREAT | O_TRUNC, mode: 0o600)
        spawn.environment = ["PATH=/usr/bin:/bin"]
        let pid = try spawn.start().get()
        // Its folder isn't there yet: it says so and waits, and is still there to take it once made.
        let waits = await eventually { ((try? String(contentsOfFile: said, encoding: .utf8)) ?? "").contains("serve-pass: waiting for \(folder)") }
        #expect(waits, "the passer waits for a missing runtime folder")
        mkdir(folder, 0o700)
        let appeared = await eventually { var info = stat(); return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFSOCK }
        #expect(appeared, "the passer's socket")
        let port = unit.port, inode = unit.inode
        let held = host(path, port: port, rows: { Self.rows(port: port, uid: 0, inode: inode) })
        let taken = held.listen(.serve, address: "127.0.0.1", port: port)
        var info = stat()
        let mode = lstat(path, &info) == 0 ? info.st_mode : 0o777
        // The passer ends here, reaped off the pool.
        kill(pid, SIGKILL)
        await offPool { var status: Int32 = 0; _ = waitpid(pid, &status, 0) }
        defer { held.closeAll() }
        let fd = try taken.get()
        #expect(Platform.TCP.isListening(fd) && Platform.TCP.localPort(fd) == port && Platform.TCP.localAddress(fd) == "127.0.0.1")
        #expect(mode & 0o077 == 0, "only the uid reaches it")
    }
}

/// The host's notes, kept.
final class ServeLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}
