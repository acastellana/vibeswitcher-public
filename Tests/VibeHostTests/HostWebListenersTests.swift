import Foundation
import Testing
@testable import VibeCore
@testable import VibeHost

/// H1's host side (`HostWebListeners`, `AppConnector`'s web requests): the host binds what its server child asks for and
/// holds it, a second ask gets the same socket, nothing else binds the port while it is held, a release frees it; the
/// host's own check refuses an address outside loopback or the tailnet's range, and another port on the user's host,
/// before binding; a handover's socket is held again only when it is one; and only the server child's connector gets
/// one, beside its connection requests, which work as before.
struct HostWebListenersTests {
    /// The device and inode `fd` names now, and a socket's own port, nil when it names nothing. The Mac gives every
    /// socket device 0 and inode 0, so the port is what tells one socket from another that took its number (the tests
    /// beside open sockets of their own at once: a load run of 2026-11-29 saw a closed socket's number taken so).
    static func identity(_ fd: Int32) -> [UInt64]? {
        var info = stat()
        guard fstat(fd, &info) == 0 else { return nil }
        return [Platform.Files.device(info), UInt64(info.st_ino), UInt64(Platform.TCP.localPort(fd) ?? 0)]
    }

    private let scratch = Scratch()

    private func squat(_ port: UInt16) -> Bool {
        guard case .success(let fd) = Platform.TCP.listen(family: .ipv4, address: "127.0.0.1", port: port, backlog: 1) else { return false }
        Sys.close(fd)
        return true
    }

    /// A plugin's page is one request's origin: asked again, the place gets a new socket on another port, and the first
    /// is closed once the second is bound (never served twice on one origin).
    @Test func aPagePlaceNeverReusesAHeldSocket() throws {
        let held = HostWebListeners(usersHost: true, note: { _ in })
        defer { held.closeAll() }
        let firstSocket = try held.listen(.page, address: "127.0.0.1", port: 0).get()
        let firstIdentity = Self.identity(firstSocket)
        let first = try #require(held.port(.page))
        #expect(!squat(first), "held")
        _ = try held.listen(.page, address: "127.0.0.1", port: 0).get()
        let second = try #require(held.port(.page))
        #expect(second != first, "another port, another origin")
        // By its descriptor, not by binding its port again: a child another test is starting has a copy of every
        // descriptor until its exec, so the port can stay bound a few ms after the host closed its socket (the merge
        // flake of 2026-12-04).
        #expect(firstIdentity != nil && Self.identity(firstSocket) != firstIdentity, "the first closed")
        #expect(!squat(second))
        #expect(throws: (any Error).self) { try held.listen(.page, address: "127.0.0.1", port: HostWebListen.port).get() }
    }

    /// C4: once the node's page is served over `tailscale serve`, the host refuses the plain tailnet listener before it
    /// binds anything; loopback is untouched. Off on the user's node until slice 7 (`SeamlessReads.on`).
    @Test func theTailnetPlaceIsRefusedOnceServeIsOn() throws {
        let held = HostWebListeners(usersHost: false, note: { _ in })
        defer { held.closeAll() }
        #expect(held.serveOn == SeamlessReads.on && !held.serveOn)
        held.serveOn = true
        guard case .failure(let refusal) = held.listen(.tailnet, address: "100.100.100.100", port: 0) else {
            Issue.record("the tailnet place was bound with serve on")
            return
        }
        #expect(refusal.why.contains("tailscale serve"), "\(refusal.why)")
        _ = try held.listen(.loopback, address: "127.0.0.1", port: 0).get()
    }

    @Test func aSocketIsBoundOnceHeldAndFreedOnRelease() throws {
        let lines = Lines()
        let held = HostWebListeners(usersHost: false, note: { line in lines.add(line) })
        defer { held.closeAll() }
        let fd = try held.listen(.loopback, address: "127.0.0.1", port: 0).get()
        let port = try #require(held.port(.loopback))
        #expect(Platform.TCP.isListening(fd) && Platform.TCP.localPort(fd) == port)
        #expect(fcntl(fd, F_GETFD) & FD_CLOEXEC != 0, "no session inherits it")
        // Asked again (port 0, or its port): the same socket, not a second.
        #expect(try held.listen(.loopback, address: "127.0.0.1", port: 0).get() == fd)
        #expect(try held.listen(.loopback, address: "127.0.0.1", port: port).get() == fd)
        #expect(!squat(port), "held: no other socket binds it")
        let identity = Self.identity(fd)
        held.release(.loopback)
        // By its descriptor, not by binding its port again, as in `aPagePlaceNeverReusesAHeldSocket`: a child another test
        // is starting can keep the port bound a few ms after the host closed its socket.
        #expect(held.port(.loopback) == nil)
        #expect(identity != nil && Self.identity(fd) != identity, "released: closed")
        held.release(.loopback)
        let said = lines.all
        #expect(said.contains("web listener loopback bound on 127.0.0.1:\(port), held for the server"), "\(said)")
        #expect(said.contains("web listener loopback 127.0.0.1:\(port) closed: the web went off"), "\(said)")
    }

    @Test func theHostsOwnCheckRefusesBeforeBinding() {
        let scratchHost = HostWebListeners(usersHost: false, note: { _ in })
        let usersHost = HostWebListeners(usersHost: true, note: { _ in })
        defer { scratchHost.closeAll(); usersHost.closeAll() }
        for (place, address, port, host) in [(HostWebListen.Place.tailnet, "10.1.2.3", UInt16(0), scratchHost), (.tailnet, "127.0.0.1", 0, scratchHost),
                                             (.loopback, "0.0.0.0", 0, scratchHost), (.loopback, "127.0.0.2", 0, scratchHost),
                                             (.loopback, "127.0.0.1", 0, usersHost), (.loopback, "127.0.0.1", 8080, usersHost)] {
            guard case .failure(let refusal) = host.listen(place, address: address, port: port) else {
                Issue.record("\(place) \(address):\(port) bound")
                continue
            }
            #expect(!refusal.why.contains("couldn't be bound"), "refused by the check, not the bind: \(refusal.why)")
            #expect(host.port(place) == nil)
        }
    }

    @Test func aHandoversSocketIsHeldAgainOnlyWhenItIsOne() throws {
        let held = HostWebListeners(usersHost: false, note: { _ in })
        defer { held.closeAll() }
        // As the exec leaves it: inherited (not close-on-exec), listening on what its record says.
        let carried = try Platform.TCP.listen(family: .ipv4, address: "127.0.0.1", port: 0, backlog: 4).get()
        let port = try #require(Platform.TCP.localPort(carried))
        _ = fcntl(carried, F_SETFD, 0)
        let wrong = try Platform.TCP.listen(family: .ipv4, address: "127.0.0.1", port: 0, backlog: 4).get()
        _ = fcntl(wrong, F_SETFD, 0)
        // What `wrong` is, by identity: once closed its number can be another test's open in this process, so the check
        // below asks whether that number still names this socket, not whether it names anything (the CI flake of
        // 2026-11-22).
        let wrongIdentity = Self.identity(wrong)
        let made = try Platform.TCP.listen(family: .ipv4, address: "127.0.0.1", port: 0, backlog: 4).get()
        defer { Sys.close(made) }
        held.adopt([.init(place: "loopback", address: "127.0.0.1", port: port, fd: carried),
                    // Its record lies about its port; another is this image's own (close-on-exec); another names a place there is none of.
                    .init(place: "tailnet", address: "100.64.0.1", port: 1, fd: wrong),
                    .init(place: "loopback", address: "127.0.0.1", port: Platform.TCP.localPort(made)!, fd: made),
                    .init(place: "phone", address: "127.0.0.1", port: 2, fd: 99_999)], others: [])
        #expect(held.port(.loopback) == port && held.port(.tailnet) == nil)
        #expect(fcntl(carried, F_GETFD) & FD_CLOEXEC != 0, "made close-on-exec once held again")
        #expect(wrongIdentity != nil && Self.identity(wrong) != wrongIdentity, "a socket not held again is closed")
        #expect(fcntl(made, F_GETFD) >= 0, "a descriptor this image made is never closed for a record")
        #expect(held.records == [.init(place: "loopback", address: "127.0.0.1", port: port, fd: carried)])
        #expect(try held.listen(.loopback, address: "127.0.0.1", port: port).get() == carried)
    }

    /// S11 item 32: the loopback's socket comes with `[::1]` at its port, held by the host and never listening, so no
    /// other process serves its page as `http://localhost:PORT` to a browser that tries `::1` first (the origin the
    /// page's passkeys are bound to). Every way another socket binds `[::1]` or `[::]` at that port and listens is
    /// refused, or (the Mac's wildcard with `SO_REUSEADDR`) never given a connection to `::1`; `::1` is not answered,
    /// so the browser goes on to 127.0.0.1, the node's; the release frees both.
    @Test func theLoopbackHoldsIPv6sLoopbackSoNoOtherPageAnswersLocalhost() throws {
        let lines = Lines()
        let held = HostWebListeners(usersHost: false, note: { line in lines.add(line) })
        defer { held.closeAll() }
        let fd = try held.listen(.loopback, address: "127.0.0.1", port: 0).get()
        let port = try #require(held.port(.loopback))
        guard Self.hasSix() else {
            #expect(held.port(.loopback6) == nil, "no IPv6 loopback: nothing to hold, and nothing can bind it")
            return
        }
        #expect(held.port(.loopback6) == port)
        #expect(lines.all.contains("web listener loopback6 [::1]:\(port) held: no other page answers http://localhost:\(port)"), "\(lines.all)")
        #expect(try held.listen(.loopback, address: "127.0.0.1", port: port).get() == fd, "asked again: the same, [::1] still held")
        for address in ["::1", "::"] {
            for (reuseAddress, reusePort) in [(false, false), (true, false), (false, true), (true, true)] {
                guard let squatter = Self.listenSix(address, port: port, reuseAddress: reuseAddress, reusePort: reusePort) else { continue }
                defer { Sys.close(squatter) }
                #expect(address == "::", "[::1]:\(port) itself bound by another (reuse address \(reuseAddress), port \(reusePort))")
                #expect(!Self.answers(port: port), "a connection to [::1]:\(port) answered beside the held socket")
                #expect(!Self.accepted(squatter), "the squatter on [::]:\(port) took a connection to ::1")
            }
        }
        #expect(!Self.answers(port: port), "::1 isn't answered: a browser goes on to 127.0.0.1")
        held.release(.loopback)
        #expect(held.port(.loopback6) == nil)
        // Freed by the release; another suite's socket on ::1 may meet the port a moment once it's free (bind: Address
        // already in use, twice in four loaded runs beside other suites, never alone), so held again within a Patience:
        // a release that kept it never frees it.
        var last = "never tried"
        let freed = eventuallyBlocking {
            let free = Platform.TCP.hold(family: .ipv6, address: "::1", port: port)
            if case .success(let again) = free { Sys.close(again); return true }
            last = "\(free)"
            return false
        }
        #expect(freed, "released: [::1]:\(port) free (\(last))")
    }

    /// A loopback whose `[::1]` another socket holds already keeps the web off (fail closed): nothing handed to the
    /// server, the why said, and 127.0.0.1 still the host's, so the squatter gets neither; once `[::1]` is free, asked
    /// again, the same socket is handed.
    @Test func aTakenIPv6LoopbackKeepsTheWebOff() throws {
        guard Self.hasSix() else { return }
        var other: Int32? = try Platform.TCP.hold(family: .ipv6, address: "::1", port: 0).get()
        defer { if let other { Sys.close(other) } }
        let port = try #require(Platform.TCP.localPort(other!))
        let held = HostWebListeners(usersHost: false, note: { _ in })
        defer { held.closeAll() }
        guard case .failure(let refusal) = held.listen(.loopback, address: "127.0.0.1", port: port) else {
            Issue.record("the loopback was handed while [::1]:\(port) was another socket's")
            return
        }
        #expect(refusal.why.contains("[::1]:\(port) couldn't be held"), "\(refusal.why)")
        #expect(held.port(.loopback) == port && held.port(.loopback6) == nil, "127.0.0.1 still held, [::1] not")
        #expect(!squat(port), "127.0.0.1:\(port) not let go")
        Sys.close(other!)
        other = nil
        // Asked again within a Patience: on a loaded machine another suite's socket on ::1 can meet the port a moment once
        // it's free (bind: Address already in use, the Linux server check of 2026-11-30); refused meanwhile, as it should be.
        var handed: Int32?
        var last = "never asked"
        #expect(eventuallyBlocking {
            switch held.listen(.loopback, address: "127.0.0.1", port: port) {
            case .success(let fd): handed = fd; return true
            case .failure(let refusal): last = refusal.why; return false
            }
        }, "[::1]:\(port) free, the loopback handed (\(last))")
        let fd = try #require(handed)
        #expect(Platform.TCP.localPort(fd) == port && held.port(.loopback6) == port, "[::1] free: held, and the loopback handed")
        held.release(.loopback)
        // A scratch host's port 0 tries another port instead.
        _ = try held.listen(.loopback, address: "127.0.0.1", port: 0).get()
        #expect(held.port(.loopback) != nil && held.port(.loopback6) == held.port(.loopback))
    }

    /// `[::1]` is the host's own: never a connector's request, and a handover's record of it is held again only when it
    /// is `[::1]` at its port, bound and never listening.
    @Test func theIPv6LoopbackIsNeverAskedAndHeldAgainOnlyAsItself() throws {
        #expect(HostWebListen.parse(Array("web listen loopback6 127.0.0.1 1".utf8)) == nil)
        #expect(HostWebListen.parse(Array("web release loopback6".utf8)) == nil)
        #expect(HostWebListen.refusal(.loopback6, address: "127.0.0.1", port: 1, usersHost: false) != nil)
        let held = HostWebListeners(usersHost: false, note: { _ in })
        defer { held.closeAll() }
        #expect(throws: (any Error).self) { try held.listen(.loopback6, address: "127.0.0.1", port: 0).get() }
        guard Self.hasSix() else { return }
        let carried = try Platform.TCP.hold(family: .ipv6, address: "::1", port: 0).get()
        let port = try #require(Platform.TCP.localPort(carried))
        _ = fcntl(carried, F_SETFD, 0)
        let listening = try Platform.TCP.listen(family: .ipv6, address: "::1", port: 0, backlog: 1).get()
        _ = fcntl(listening, F_SETFD, 0)
        let listeningIdentity = Self.identity(listening)
        held.adopt([.init(place: "loopback6", address: "::1", port: port, fd: carried),
                    .init(place: "loopback6", address: "::1", port: Platform.TCP.localPort(listening)!, fd: listening)], others: [])
        #expect(held.port(.loopback6) == port)
        #expect(fcntl(carried, F_GETFD) & FD_CLOEXEC != 0)
        #expect(listeningIdentity != nil && Self.identity(listening) != listeningIdentity, "a listening one isn't [::1] held: closed")
        #expect(held.records == [.init(place: "loopback6", address: "::1", port: port, fd: carried)])
    }

    /// Whether this machine has an IPv6 loopback.
    static func hasSix() -> Bool {
        guard case .success(let fd) = Platform.TCP.hold(family: .ipv6, address: "::1", port: 0) else { return false }
        Sys.close(fd)
        return true
    }

    /// A socket listening on `address`:`port` (IPv6 alone) with those reuse options, or nil when its bind or listen is
    /// refused.
    static func listenSix(_ address: String, port: UInt16, reuseAddress: Bool, reusePort: Bool) -> Int32? {
        let fd = socket(AF_INET6, Platform.Sockets.stream, 0)
        guard fd >= 0 else { return nil }
        var on: Int32 = 1
        let size = socklen_t(MemoryLayout<Int32>.size)
        _ = setsockopt(fd, Int32(IPPROTO_IPV6), IPV6_V6ONLY, &on, size)
        if reuseAddress { _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, size) }
        if reusePort { _ = setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &on, size) }
        var made = sockaddr_in6()
        made.sin6_family = sa_family_t(AF_INET6)
        made.sin6_port = port.bigEndian
        #if canImport(Darwin)
        made.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        #endif
        guard inet_pton(AF_INET6, address, &made.sin6_addr) == 1 else { Sys.close(fd); return nil }
        let bound = withUnsafePointer(to: &made) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } }
        guard bound == 0, Sys.listen(fd, 4) == 0 else { Sys.close(fd); return nil }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        return fd
    }

    /// Whether a connection to `[::1]`:`port` is answered: the connect's own outcome (Linux refuses at once), or, where
    /// the system drops it (the Mac), none within 3 s: a socket that listened there would answer within milliseconds.
    static func answers(port: UInt16) -> Bool {
        let fd = socket(AF_INET6, Platform.Sockets.stream, 0)
        guard fd >= 0 else { return false }
        defer { Sys.close(fd) }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var made = sockaddr_in6()
        made.sin6_family = sa_family_t(AF_INET6)
        made.sin6_port = port.bigEndian
        #if canImport(Darwin)
        made.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        #endif
        _ = inet_pton(AF_INET6, "::1", &made.sin6_addr)
        let result = withUnsafePointer(to: &made) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Sys.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } }
        if result == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var waiting = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&waiting, 1, 3_000) == 1 else { return false }
        var code: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        _ = getsockopt(fd, SOL_SOCKET, SO_ERROR, &code, &length)
        return code == 0
    }

    /// Whether `listener` (nonblocking) has a connection waiting.
    static func accepted(_ listener: Int32) -> Bool {
        let taken = accept(listener, nil, nil)
        guard taken >= 0 else { return false }
        Sys.close(taken)
        return true
    }

    /// Over a connector that isn't the server child's (no server child runs): refused, and its connection requests
    /// still made.
    @Test(.enabled(if: !Platform.CodeIdentity.isAvailable, "Linux's connector"))
    func onlyTheServerChildsConnectorGetsASocket() throws {
        let dir = scratch.url("web-host").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let host = try TestHost(vault: LeadVault.Book(), log: dir + "/host.log", appConnector: false, removing: dir)
        let connector = try #require(host.server.openAppConnector(expecting: Platform.Processes.token(getpid()), requireNonDumpable: false,
                                                                  onDumpable: nil))
        defer {
            host.server.closeAppConnector(connector)
            Sys.close(connector)
        }
        let answer = try HostConnector.web(.listen(.loopback, address: "127.0.0.1", port: 0), over: connector, timeout: 30)
        #expect(answer == .refused("only the server child holds the web's listeners"), "\(answer)")
        #expect(try HostConnector.web(.release(.loopback), over: connector, timeout: 30) == .refused("only the server child holds the web's listeners"))
        let connection = try HostConnector.connect(over: connector, timeout: 30)
        Sys.close(connection)
    }
}

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}
