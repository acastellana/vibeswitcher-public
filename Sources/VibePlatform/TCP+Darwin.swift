#if canImport(Darwin)
// The Mac's TCP socket, marked close-on-exec right after the call that makes it, as its Unix sockets are
// (SocketMaking+Darwin.swift): the Mac has no SOCK_CLOEXEC.
extension Platform.TCP {
    /// Whether the socket `fd` listens: this process's own descriptor as `proc_pidfdinfo(PROC_PIDFDSOCKETINFO)` gives
    /// it, its `soi_options` (`so_options`, where listen(2) sets `SO_ACCEPTCONN`). Not `getsockopt(SO_ACCEPTCONN)`:
    /// xnu doesn't read that option back as Linux does (H1's tests failed on it on the v2 macos run of 350ced4d).
    static func acceptsConnections(_ fd: Int32) -> Bool {
        guard fd >= 0 else { return false }
        var info = socket_fdinfo()
        let size = Int32(MemoryLayout<socket_fdinfo>.size)
        guard proc_pidfdinfo(getpid(), fd, PROC_PIDFDSOCKETINFO, &info, size) == size else { return false }
        return Int32(info.psi.soi_options) & SO_ACCEPTCONN != 0
    }

    /// Whether the process `pid` (the user's own, as the kernel lists its descriptors: `proc_pidinfo(PROC_PIDLISTFDS)` and
    /// `proc_pidfdinfo(PROC_PIDFDSOCKETINFO)`, no task port taken) has a TCP socket listening on `port` (a local port, any address).
    /// What tells whether the process at a Unix socket's other end is the one that serves a loopback port.
    public static func listens(pid: pid_t, port: UInt16) -> Bool {
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return false }
        var infos = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / MemoryLayout<proc_fdinfo>.size + 16)
        let got = infos.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard got > 0 else { return false }
        let size = Int32(MemoryLayout<socket_fdinfo>.size)
        for info in infos.prefix(Int(got) / MemoryLayout<proc_fdinfo>.size) where info.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var socket = socket_fdinfo()
            guard proc_pidfdinfo(pid, info.proc_fd, PROC_PIDFDSOCKETINFO, &socket, size) == size,
                  socket.psi.soi_kind == Int32(SOCKINFO_TCP), socket.psi.soi_proto.pri_tcp.tcpsi_state == Int32(TSI_S_LISTEN) else { continue }
            // The local port is held in network order in the low sixteen bits.
            let local = UInt16(bigEndian: UInt16(truncatingIfNeeded: socket.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport))
            if local == port { return true }
        }
        return false
    }

    /// `socket(family, SOCK_STREAM, 0)`, then `FD_CLOEXEC`: -1 and errno, as the call.
    static func makeSocket(_ family: Family) -> Int32 {
        let fd = socket(family.domain, SOCK_STREAM, 0)
        if fd >= 0 { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        return fd
    }

    // The egress proxy's forms: none. The Mac has no session sandbox, so no proxy runs there (the session sandbox
    // plan's "The Mac"); each fails with ENOTSUP and makes nothing.

    public static func resolve(_ name: String) -> Result<[[UInt8]], Platform.Errno> { .failure(Platform.Errno(code: ENOTSUP)) }

    public static func connect(to address: [UInt8], port: UInt16, timeout: Double) -> Result<Int32, Platform.Errno> {
        .failure(Platform.Errno(code: ENOTSUP))
    }
}
#endif
