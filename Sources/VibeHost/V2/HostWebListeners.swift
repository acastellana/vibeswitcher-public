import Foundation
import VibeCore

extension HostHandover {
    /// A web listening socket the host holds (H1, `HostWebListeners`), as a handover carries it: the new image holds it
    /// on, so the port is never free between two images.
    public struct WebListenerRecord: Codable, Equatable {
        /// `HostWebListen.Place`'s raw value.
        public var place: String
        public var address: String
        public var port: UInt16
        public var fd: Int32

        public init(place: String, address: String, port: UInt16, fd: Int32) {
            self.place = place
            self.address = address
            self.port = port
            self.fd = fd
        }
    }
}

/// The node's web listening sockets, held by the host for its whole life (H1, docs/process/v2-h1-plan.md; the
/// security architecture's S11 item 32): bound when its server child asks (`web listen`, over the child's connector,
/// which only the child can use: `AppConnector`), a duplicate handed to the child, and closed when the child says the
/// web went off (`web release`). The child's restarts and the host's handovers leave them held, so no other process of
/// the user can bind the port meanwhile. One socket at most for each place (`HostWebListen.Place`): a `listen` for
/// the address and port held gets that socket again (port 0 on a scratch host takes what is held); another address
/// (the tailnet's changed) closes the old one first and binds the new.
///
/// What the host checks itself (`HostWebListen.refusal`): loopback is 127.0.0.1, the tailnet an address in
/// 100.64.0.0/10, and on the user's host the port is the node's one. With the loopback's socket the host holds `[::1]` at
/// the same port (`loopback6`: bound, never listening, no address reuse), so no other process answers
/// `http://localhost:PORT` for a browser that tries `::1` first, the origin the page's passkeys are bound to; one that
/// holds it already keeps the web off, the loopback's port still held by the host (S11 item 32). Each socket is close-on-exec here (`Platform.TCP.
/// listen`; a handover's `keep:` carries it, and the new image marks it again), so no session inherits it.
public final class HostWebListeners {
    struct Refusal: Error, Equatable {
        let why: String
        init(_ why: String) { self.why = why }
    }

    private struct Held {
        var address: String
        var port: UInt16
        var fd: Int32
    }

    private let lock = NSLock()
    private var held: [HostWebListen.Place: Held] = [:]
    private var closed = false
    /// The user's host: the port is `HostWebListen.port` alone.
    private var users: Bool
    private var noting: (String) -> Void
    /// Where the reserved backend's socket comes from (`serve`): the root system socket unit's service, over the uid's
    /// runtime folder; nil where serve isn't offered (the Mac), so `serve` is refused there.
    private let handoff: ServeHandoff?

    init(usersHost: Bool, note: @escaping (String) -> Void, serveHandoff: ServeHandoff? = ServeHandoff.machine()) {
        users = usersHost
        noting = note
        handoff = serveHandoff
    }

    var usersHost: Bool { lock.withLock { users } }

    /// The node's page is served over `tailscale serve` (`SeamlessReads.on`): the tailnet place is refused (C4).
    var serveOn: Bool {
        get { lock.withLock { serving } }
        set { lock.withLock { serving = newValue } }
    }
    private var serving = SeamlessReads.on
    private func note(_ line: String) { lock.withLock { noting }(line) }

    /// Whose host this is, and its log: set once by `ServerChild.adopt` before any child asks.
    func configure(usersHost: Bool, note: @escaping (String) -> Void) {
        lock.withLock {
            users = usersHost
            noting = note
        }
    }

    /// The socket for `place` at `address`:`port`, bound now or held already: the host's own descriptor, which the
    /// caller sends (`SCM_RIGHTS` duplicates it) and never closes. Or why not. On the host's queue, as `release` is,
    /// so the descriptor stays open until it is sent.
    func listen(_ place: HostWebListen.Place, address: String, port: UInt16) -> Result<Int32, Refusal> {
        if let why = HostWebListen.refusal(place, address: address, port: port, usersHost: usersHost, serveOn: serveOn) { return .failure(Refusal(why)) }
        if place == .serve { return takeServe(address: address, port: port) }
        var said: [String] = []
        let result = lock.withLock { () -> Result<Int32, Refusal> in
            guard !closed else { return .failure(Refusal("the host is stopping")) }
            // The loopback's socket and `[::1]` at its port, held together (`holdSix`): a scratch host's port 0 tries
            // again on another port when `[::1]` at the kernel's pick is another socket's.
            guard place == .loopback else { return bindLocked(place, address: address, port: port, said: &said) }
            for _ in 0..<(port == 0 ? 8 : 1) {
                let bound = bindLocked(place, address: address, port: port, said: &said)
                guard case .success(let fd) = bound, let at = held[.loopback]?.port else { return bound }
                switch holdSixLocked(port: at, said: &said) {
                case .held: return .success(fd)
                case .taken(let why):
                    // The node's own port stays held, only not handed to the server (the blind check of 2026-11-29: a
                    // squatter must not get 127.0.0.1 too); asked again once [::1] is free, it is handed then. A scratch
                    // host's port 0 lets its pick go and tries another.
                    guard port == 0 else {
                        said.append("web listener loopback 127.0.0.1:\(at) held, not handed to the server: \(why)")
                        return .failure(Refusal(why))
                    }
                    Sys.close(fd)
                    held[.loopback] = nil
                }
            }
            return .failure(Refusal("[::1] was another socket's at each port the kernel picked"))
        }
        said.forEach(note)
        return result
    }

    /// The reserved backend's socket (`serve`): held already, or taken now from the root system socket unit's service
    /// (`ServeHandoff`: root's listening socket at 127.0.0.1 and the port, or nothing). Never bound here: a host that
    /// held the port itself would leave it free at every host stop, under a live https name (the review's I4). A
    /// socket held is never closed by a request: one for another address or port is refused, the held one kept.
    private func takeServe(address: String, port: UInt16) -> Result<Int32, Refusal> {
        let kept = lock.withLock { () -> Result<Int32, Refusal>? in
            guard !closed else { return .failure(Refusal("the host is stopping")) }
            guard let held = held[.serve] else { return nil }
            guard held.address == address, port == 0 || held.port == port else {
                return .failure(Refusal("the serve backend held is \(held.address):\(held.port); \(address):\(port) isn't taken, and the held one stays"))
            }
            return .success(held.fd)
        }
        if let kept { return kept }
        guard let handoff else {
            return .failure(Refusal("reading from other devices over serve isn't offered on this machine: no system socket unit hands its backend over"))
        }
        switch handoff.take() {
        case .failure(let refusal):
            note("web listener serve not held: \(refusal.why)")
            return .failure(Refusal("the serve backend isn't handed over by the system's socket unit (\(refusal.why)); the host never binds it itself: `vibeswitcher serve-setup` prints the line that sets the unit up"))
        case .success(let fd):
            let bound = Platform.TCP.localPort(fd) ?? 0
            guard port == 0 || bound == port else {
                Sys.close(fd)
                return .failure(Refusal("the socket handed over is port \(bound), not \(port)"))
            }
            // nil: this one is held now; else what to answer instead (another take won meanwhile, or the host stops),
            // and this copy goes.
            let instead = lock.withLock { () -> Result<Int32, Refusal>? in
                guard !closed else { return .failure(Refusal("the host is stopping")) }
                if let held = held[.serve] { return .success(held.fd) }
                held[.serve] = Held(address: address, port: bound, fd: fd)
                return nil
            }
            if let instead {
                Sys.close(fd)
                return instead
            }
            note("web listener serve \(address):\(bound) taken from the system's socket unit, held for the server")
            return .success(fd)
        }
    }

    /// What holding `[::1]` at the loopback's port came to.
    private enum Six {
        /// Held now or already, or this machine has no IPv6 loopback (then nothing else can bind it either).
        case held
        /// Another socket has it (or the bind failed otherwise): a browser's `localhost` might reach it.
        case taken(String)
    }

    /// `[::1]`:`port` held (`Platform.TCP.hold`: bound, never listening, no address reuse), unless held already at that
    /// port. Under `lock`.
    private func holdSixLocked(port: UInt16, said: inout [String]) -> Six {
        let address = HostWebListen.loopback6Address
        if let kept = held[.loopback6] {
            if kept.port == port { return .held }
            Sys.close(kept.fd)
            held[.loopback6] = nil
        }
        switch Platform.TCP.hold(family: .ipv6, address: address, port: port) {
        case .success(let fd):
            held[.loopback6] = Held(address: address, port: port, fd: fd)
            said.append("web listener loopback6 [::1]:\(port) held: no other page answers http://localhost:\(port)")
            return .held
        case .failure(.system(_, let code)) where Self.noSix.contains(code):
            said.append("web listener loopback6: this machine has no IPv6 loopback, so nothing can bind [::1]:\(port)")
            return .held
        case .failure(let failure):
            return .taken("[::1]:\(port) couldn't be held (\(failure)): another process may answer http://localhost:\(port), so the web stays off until it is free")
        }
    }

    /// The errors that say this machine has no IPv6 loopback: no family, or no `::1` on it.
    static let noSix: Set<Int32> = [EAFNOSUPPORT, EPROTONOSUPPORT, EADDRNOTAVAIL]

    /// `place`'s socket bound now or held already. Under `lock`.
    private func bindLocked(_ place: HostWebListen.Place, address: String, port: UInt16, said: inout [String]) -> Result<Int32, Refusal> {
        do {
            // A plugin's page is one request's origin: never a held socket again (a second page on the first's port would
            // share its origin). The new one is bound before the held one closes, so its port is another.
            var replaced: Held?
            if let kept = held[place] {
                if place != .page, kept.address == address, port == 0 || kept.port == port { return .success(kept.fd) }
                if place == .page { replaced = kept } else { Sys.close(kept.fd) }
                held[place] = nil
                said.append("web listener \(place.rawValue) \(kept.address):\(kept.port) closed: \(address):\(port) asked for instead")
            }
            defer { if let replaced { Sys.close(replaced.fd) } }
            switch Platform.TCP.listen(family: .ipv4, address: address, port: port, backlog: Self.backlog) {
            case .failure(let failure):
                return .failure(Refusal("\(address):\(port) couldn't be bound: \(failure)"))
            case .success(let fd):
                guard let bound = Platform.TCP.localPort(fd) else {
                    Sys.close(fd)
                    return .failure(Refusal("\(address):\(port) bound, but its port can't be read"))
                }
                held[place] = Held(address: address, port: bound, fd: fd)
                said.append("web listener \(place.rawValue) bound on \(address):\(bound), held for the server")
                return .success(fd)
            }
        }
    }

    /// The backlog of each socket: connections that arrive while no server accepts wait there.
    static let backlog: Int32 = 64

    /// What `place` holds closed (the web went off): its port free. Nothing when nothing is held. `serve` is kept: a
    /// revoke closes the server's admissions, never the reservation, which only `serve-setup --remove` ends (it takes
    /// serve's entry off first, then the unit).
    func release(_ place: HostWebListen.Place) {
        if place == .serve {
            if let kept = lock.withLock({ held[.serve] }) {
                note("web listener serve \(kept.address):\(kept.port) kept: a revoke closes admissions, the backend stays reserved")
            }
            return
        }
        // The loopback's `[::1]` goes with it.
        let places: [HostWebListen.Place] = place == .loopback ? [.loopback, .loopback6] : [place]
        let kept = lock.withLock { places.compactMap { one in held.removeValue(forKey: one).map { (one, $0) } } }
        for (one, socket) in kept {
            Sys.close(socket.fd)
            note("web listener \(one.rawValue) \(socket.address):\(socket.port) closed: the web went off")
        }
    }

    /// The port held for `place` (tests, status).
    func port(_ place: HostWebListen.Place) -> UInt16? { lock.withLock { held[place]?.port } }

    /// What a handover carries.
    var records: [HostHandover.WebListenerRecord] {
        lock.withLock {
            held.sorted { $0.key.rawValue < $1.key.rawValue }
                .map { HostHandover.WebListenerRecord(place: $0.key.rawValue, address: $0.value.address, port: $0.value.port, fd: $0.value.fd) }
        }
    }

    /// The sockets a handover carried, held again: each one this image inherited (open, not close-on-exec, none of
    /// `others`), listening on the address and port its record says, for a place and address the host would bind
    /// (`HostWebListen.refusal`), made close-on-exec. Any other is closed when inherited, and said.
    func adopt(_ records: [HostHandover.WebListenerRecord], others: Set<Int32>) {
        for record in records {
            let why = Self.refusal(record, others: others, usersHost: usersHost, serveOn: serveOn)
            if let why {
                if Self.isInherited(record.fd), !others.contains(record.fd) { Sys.close(record.fd) }
                note("web listener \(record.place) \(record.address):\(record.port) a handover carried not held again: \(why)")
                continue
            }
            guard let place = HostWebListen.Place(rawValue: record.place) else { continue }
            _ = fcntl(record.fd, F_SETFD, FD_CLOEXEC)
            lock.withLock {
                if let kept = held[place] { Sys.close(kept.fd) }
                held[place] = Held(address: record.address, port: record.port, fd: record.fd)
            }
            note("web listener \(record.place) \(record.address):\(record.port) held on across the handover")
        }
    }

    /// Why `record` isn't a socket to hold again, or nil.
    static func refusal(_ record: HostHandover.WebListenerRecord, others: Set<Int32>, usersHost: Bool, serveOn: Bool = false) -> String? {
        guard let place = HostWebListen.Place(rawValue: record.place) else { return "no place \(record.place)" }
        // `[::1]`, the host's own: bound there and never listening, at the node's port on the user's host.
        if place == .loopback6 {
            guard record.address == HostWebListen.loopback6Address, !usersHost || record.port == HostWebListen.port else {
                return "[::1] is held at \(HostWebListen.loopback6Address) and the loopback's port only"
            }
            guard isInherited(record.fd), !others.contains(record.fd) else { return "descriptor \(record.fd) isn't one handed over" }
            guard !Platform.TCP.isListening(record.fd), Platform.TCP.localPort(record.fd) == record.port,
                  Platform.TCP.localAddress(record.fd) == record.address else {
                return "descriptor \(record.fd) isn't [::1]:\(record.port) held and silent"
            }
            return nil
        }
        if let why = HostWebListen.refusal(place, address: record.address, port: record.port, usersHost: usersHost, serveOn: serveOn) { return why }
        guard isInherited(record.fd), !others.contains(record.fd) else { return "descriptor \(record.fd) isn't one handed over" }
        guard Platform.TCP.isListening(record.fd), Platform.TCP.localPort(record.fd) == record.port,
              Platform.TCP.localAddress(record.fd) == record.address else {
            return "descriptor \(record.fd) doesn't listen on \(record.address):\(record.port)"
        }
        return nil
    }

    /// Whether `fd` is open, above 2, and not close-on-exec: inherited across the exec.
    static func isInherited(_ fd: Int32) -> Bool {
        guard fd > STDERR_FILENO else { return false }
        let flags = fcntl(fd, F_GETFD)
        return flags >= 0 && flags & FD_CLOEXEC == 0
    }

    /// Every socket closed, and none bound again (the host stops).
    func closeAll() {
        lock.withLock {
            closed = true
            for kept in held.values { Sys.close(kept.fd) }
            held = [:]
        }
    }

    /// Closes the descriptors `records` names that this image inherited and nothing else of `others` names: a
    /// handover's listeners no server child took (this image was started without `--server`).
    static func drop(_ records: [HostHandover.WebListenerRecord], others: Set<Int32>) {
        for record in records where isInherited(record.fd) && !others.contains(record.fd) { Sys.close(record.fd) }
    }
}
