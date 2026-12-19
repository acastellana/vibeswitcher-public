import Foundation

/// The seamless design's reserved backend (slice 5; docs/superpowers/specs/2026-12-01-v2-seamless-tailnet.md, part 1;
/// the review's I4): `tailscale serve` forwards the node's https port to `127.0.0.1:47831`, and that address is held by
/// a **root-owned system socket unit** (`ServeSetup`'s line writes it before it sets the serve entry), never by the
/// node. PID 1 holds the port across host stops, restarts, revoke and failed binds, so no other account on the machine
/// can bind it while serve names it. The unit's service (run as the uid, never root) hands a copy of the held socket to
/// the uid's host over a socket in the uid's runtime folder (`/run/user/<uid>`, 0700), by `SCM_RIGHTS`: slice 1's spike
/// (docs/process/v2-serve-measured.md §9 on `v2-serve-measure`). The host takes that socket (`ServeHandoff`) and never
/// binds the port itself: a host that held it itself would leave it free at every host stop, under a live https name.
///
/// Always spelled `127.0.0.1`, never `localhost`: another account can bind `[::1]` at the same port (measured), and a
/// `localhost` target may dial it.
public enum ServeBackend {
    /// The backend's address: IPv4 loopback, numeric.
    public static let address = "127.0.0.1"
    /// The backend's port, held by the unit.
    public static let port: UInt16 = 47831
    /// The node's https port, the one serve publishes (`--tls-terminated-tcp=47830`).
    public static let httpsPort: UInt16 = 47830

    /// The system units' name for `uid`: `vibeswitcher-serve-<uid>.socket` and `.service`.
    public static func unitName(uid: uid_t) -> String { "vibeswitcher-serve-\(uid)" }

    /// Where the unit's service hands the held socket over: in the uid's runtime folder, 0700, which no other account
    /// reaches.
    public static func handoffPath(uid: uid_t) -> String { "/run/user/\(uid)/vibeswitcher-serve.sock" }

    /// A listening row of `/proc/net/tcp`: its local address and port, the uid that made the socket and its inode.
    public struct ListenRow: Equatable, Sendable {
        public var address: String
        public var port: UInt16
        public var uid: UInt32
        public var inode: UInt64

        public init(address: String, port: UInt16, uid: UInt32, inode: UInt64) {
            self.address = address
            self.port = port
            self.uid = uid
            self.inode = inode
        }
    }

    /// The `LISTEN` rows (state `0A`) of a `/proc/net/tcp` text: `sl local rem st queues timer retrnsmt uid timeout
    /// inode …`, the local address the kernel's 32-bit word in hex as this (little-endian) machine stores it, the port
    /// in hex. A line that doesn't read so is skipped.
    public static func listenRows(_ text: String) -> [ListenRow] {
        text.split(separator: "\n").dropFirst().compactMap { line -> ListenRow? in
            let words = line.split(separator: " ", omittingEmptySubsequences: true)
            guard words.count >= 10, words[3] == "0A" else { return nil }
            let local = words[1].split(separator: ":")
            guard local.count == 2, local[0].count == 8, let word = UInt32(local[0], radix: 16), let port = UInt16(local[1], radix: 16),
                  let uid = UInt32(words[7]), let inode = UInt64(words[9]) else { return nil }
            let address = [word & 0xFF, word >> 8 & 0xFF, word >> 16 & 0xFF, word >> 24 & 0xFF].map(String.init).joined(separator: ".")
            return ListenRow(address: address, port: port, uid: uid, inode: inode)
        }
    }

    /// Who listens on the backend's port, as `/proc/net/tcp` says.
    public enum Holder: Equatable, Sendable {
        /// Root's socket (the system unit's, PID 1), `127.0.0.1` at the port, with its inode.
        case root(inode: UInt64)
        /// Another account's socket at the port (on `127.0.0.1` or every address): not the unit's.
        case other(uid: UInt32, address: String)
        /// Nobody: no setup yet, or removed.
        case none
        /// It can't be told (no `/proc/net/tcp`).
        case unknown(String)
    }

    /// The holder of `port` in `procNetTCP` (nil: unreadable). Root's `127.0.0.1` row wins: another account can't
    /// share a port root holds on that address. A row of another uid on `127.0.0.1` or `0.0.0.0` is someone else's.
    public static func holder(procNetTCP: String?, port: UInt16 = port) -> Holder {
        guard let procNetTCP else { return .unknown("/proc/net/tcp can't be read") }
        let rows = listenRows(procNetTCP).filter { $0.port == port && ($0.address == address || $0.address == "0.0.0.0") }
        if let root = rows.first(where: { $0.uid == 0 && $0.address == address }) { return .root(inode: root.inode) }
        if let other = rows.first { return .other(uid: other.uid, address: other.address) }
        return .none
    }

    /// This machine's `/proc/net/tcp`, or nil (none on the Mac).
    @Sendable public static func procNetTCP() -> String? {
        FileManager.default.contents(atPath: "/proc/net/tcp").map { String(decoding: $0, as: UTF8.self) }
    }

    /// The node's status line for the backend (`status`, Linux): whether the unit holds it.
    public static func statusLine(_ holder: Holder) -> String {
        let at = "\(address):\(port)"
        switch holder {
        case .root:
            return "reading from your devices: the backend \(at) is held by the system's socket unit (root), across host stops"
        case .none:
            return "reading from your devices: the backend \(at) isn't held (not set up, or removed): `vibeswitcher serve-setup` prints the line to run"
        case .other(let uid, let address):
            return "reading from your devices: the backend's port \(port) is held by uid \(uid) on \(address), not by the system's socket unit: the node won't serve on it"
        case .unknown(let why):
            return "reading from your devices: whether the backend \(at) is held can't be told (\(why))"
        }
    }
}

/// How the host takes the reserved backend's socket from the unit's service (`ServeBackend`): connect to the hand-off
/// socket, take the one descriptor it sends, and keep it only when it is root's listening socket at `127.0.0.1` and the
/// port: `/proc/net/tcp`'s root row for it names the same inode. Another process of the uid could answer at the
/// hand-off path; it can't make root's socket, and while the unit holds the port it can't bind one of its own there.
/// Every part is a parameter: tests hand a socket of their own and give the rows.
public struct ServeHandoff: Sendable {
    /// The hand-off socket's path.
    public var path: String
    /// The backend's port (`ServeBackend.port` on the user's host).
    public var port: UInt16
    /// The text of `/proc/net/tcp`, or nil.
    public var rows: @Sendable () -> String?
    /// How long the hand-off may take before it is given up.
    public var patience: TimeInterval

    public init(path: String, port: UInt16 = ServeBackend.port, patience: TimeInterval = 5, rows: @escaping @Sendable () -> String?) {
        self.path = path
        self.port = port
        self.rows = rows
        self.patience = patience
    }

    /// This machine's: the uid's hand-off path and `/proc/net/tcp`. Nil on the Mac, where serve isn't offered (the
    /// design's I2: the uid can change serve there).
    public static func machine(uid: uid_t = getuid()) -> ServeHandoff? {
        guard Platform.Service.manager == .systemd else { return nil }
        return ServeHandoff(path: ServeBackend.handoffPath(uid: uid), rows: ServeBackend.procNetTCP)
    }

    /// The held socket, close-on-exec, or why not. The caller owns it.
    public func take() -> Result<Int32, ServeHandoffRefusal> {
        guard let address = Platform.Sockets.unixAddress(path) else { return .failure(.init("the hand-off path \(path) is too long")) }
        let socket = Platform.Sockets.makeSocket(type: Platform.Sockets.stream)
        guard socket >= 0 else { return .failure(.init("no socket (\(String(cString: strerror(errno))))")) }
        defer { Sys.close(socket) }
        var seconds = timeval(tv_sec: Int(patience), tv_usec: .init(((patience - Double(Int(patience))) * 1_000_000).rounded()))
        _ = setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &seconds, socklen_t(MemoryLayout<timeval>.size))
        var target = address
        let connected = withUnsafePointer(to: &target) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Sys.connect(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else {
            return .failure(.init("nothing hands it over at \(path) (\(String(cString: strerror(errno)))): is the system's socket unit set up?"))
        }
        guard let fd = Platform.Sockets.receiveDescriptor(over: socket) else {
            return .failure(.init("\(path) sent no socket (\(String(cString: strerror(errno))))"))
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        if let why = refusal(fd) {
            Sys.close(fd)
            return .failure(.init(why))
        }
        return .success(fd)
    }

    /// Why the handed `fd` isn't the unit's socket, or nil.
    func refusal(_ fd: Int32) -> String? {
        guard Platform.TCP.isListening(fd) else { return "the socket handed over doesn't listen" }
        let address = Platform.TCP.localAddress(fd), port = Platform.TCP.localPort(fd)
        guard address == ServeBackend.address, port == self.port else {
            return "the socket handed over listens on \(address ?? "?"):\(port.map(String.init) ?? "?"), not \(ServeBackend.address):\(self.port)"
        }
        var info = stat()
        guard fstat(fd, &info) == 0 else { return "the socket handed over can't be read" }
        switch ServeBackend.holder(procNetTCP: rows(), port: self.port) {
        case .root(let inode) where inode == UInt64(info.st_ino):
            return nil
        case .root:
            return "the socket handed over isn't the one root holds at \(ServeBackend.address):\(self.port)"
        case .other(let uid, _):
            return "\(ServeBackend.address):\(self.port) is uid \(uid)'s, not the system's socket unit's"
        case .none:
            return "nobody listens at \(ServeBackend.address):\(self.port) in /proc/net/tcp"
        case .unknown(let why):
            return why
        }
    }
}

/// Why the host didn't take the reserved backend.
public struct ServeHandoffRefusal: Error, Equatable, Sendable {
    public let why: String
    public init(_ why: String) { self.why = why }
}
