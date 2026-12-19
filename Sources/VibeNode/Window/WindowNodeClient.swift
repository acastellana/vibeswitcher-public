import Foundation
import VibeCore

/// The window's own small client of the node's socket (`<root>/v2/server.sock`): a hello read, then `status` (anyone's read, no
/// voice) to locate the node's page, and `window.pair` (the user's voice, the node asks Touch ID itself). It never starts,
/// stops or restarts the node. One connection per look, closed after it.
public enum WindowNodeClient {
    /// The node's socket under its root.
    public static func socketPath(root: URL) -> String { root.appendingPathComponent("v2/server.sock").path }

    /// How long a look waits for the node's hello and `status`.
    public static let lookTimeout: TimeInterval = 5
    /// `approval.give` waits longer than a look: the node reads the act's content again (git, up to its own 20 s) before it answers.
    public static let giveTimeout: TimeInterval = 30
    /// How long `window.pair` waits: the node's dialog at the Mac (its own timeout is 120 s) and its record.
    public static let pairTimeout: TimeInterval = 150

    /// One look at the node: connected, its hello read, `status` asked.
    public static func look(socket: String, rule: NodePeerRule = .installed, timeout: TimeInterval = lookTimeout) -> WindowProbe {
        var pid: pid_t = 0
        switch exchange(socket: socket, kind: "status", args: nil, action: nil, timeout: timeout, rule: rule, onPeer: { pid = $0 }) {
        case .failure(let failure): return .down(failure.text)
        case .success(let (hello, reply)):
            guard reply.ok, let value = reply.result else { return .down("the node answered status with an error: \(reply.error?.message ?? "no reason")") }
            let found = facts(hello: hello, status: value)
            // The port's listener is the process at the socket: not another program that bound the port first.
            if found.webOn, let port = found.port.flatMap({ UInt16(exactly: $0) }), !rule.serves(pid, port) { return .down(NodePeerRule.notServing) }
            return .up(found)
        }
    }

    /// Before a proof is made for the page: the socket's peer is still the node and it is still the one that serves `port`. Why not, or nil.
    public static func servingRefusal(socket: String, port: Int, rule: NodePeerRule = .installed) -> String? {
        let fd: Int32
        do { fd = try UnixSocket.connect(path: socket, patience: 0) } catch { return "no server answers at the node's socket" }
        defer { Sys.close(fd) }
        guard let token = Platform.Sockets.peerToken(fd) else { return "the process at the node's socket can't be named" }
        if let why = rule.peer(token) { return why }
        guard let wanted = UInt16(exactly: port), rule.serves(token.pid, wanted) else { return NodePeerRule.notServing }
        return nil
    }

    /// What `hello` and a `status` result say of the node.
    public static func facts(hello: NodeWire.Hello, status: NodeWire.Value) -> WindowNodeFacts {
        let web = status["web"]
        let port = web?["port"]?.int
        let cards = status["cards"]
        let needs = ["questions", "approvals", "config", "base"].reduce(0) { $0 + (cards?[$1]?.int ?? 0) }
        return WindowNodeFacts(commit: hello.server.commit, serverStarted: hello.server.startedAt, hostStarted: hello.host.startedAt, epoch: hello.epoch,
                               webOn: web?["state"]?.string.map { $0 != "off" } ?? false, port: port,
                               actsLevel: web?["acts"]?["level"]?.string, needs: needs)
    }

    /// The approvals the node holds for the owner's sheet (`approval.pending`), its own words; nil when it can't be read.
    /// `key`: the window's own key id: only the descriptions its page asked are returned (the node says whose each is, `owners`; one it
    /// doesn't name is never the app's).
    public static func pending(socket: String, key: String? = nil, rule: NodePeerRule = .installed, timeout: TimeInterval = lookTimeout) -> [ApprovalDescription]? {
        guard case .success(let (_, reply)) = exchange(socket: socket, kind: "approval.pending", args: nil, action: nil, timeout: timeout, rule: rule), reply.ok,
              case .array(let list)? = reply.result?["approvals"] else { return nil }
        let decoder = JSONDecoder()
        let all = list.compactMap { value in (try? JSONEncoder().encode(value)).flatMap { try? decoder.decode(ApprovalDescription.self, from: $0) } }
        guard let key else { return all }
        return all.filter { reply.result?["owners"]?[$0.nonce]?.string == key }
    }

    /// The owner's answer to the approval under `nonce`: the signature over its description (raw, 64 bytes), or nil for a decline.
    /// The node's own refusal is returned in its words.
    public static func give(socket: String, nonce: String, signature: Data?, rule: NodePeerRule = .installed, timeout: TimeInterval = giveTimeout) -> Result<Void, WindowFailure> {
        var args: [String: NodeWire.Value] = ["nonce": .string(nonce)]
        if let signature { args["signature"] = .string(WebTokens.base64url(signature)) }
        switch exchange(socket: socket, kind: "approval.give", args: args, action: nil, timeout: timeout, rule: rule) {
        case .failure(let failure): return .failure(failure)
        case .success(let (_, reply)):
            guard reply.ok else { return .failure(WindowFailure(ConfigSeal.inert(reply.error?.message ?? "the node refused", limit: 400))) }
            return .success(())
        }
    }

    /// `window.pair` with the window's public key and where it lives: the key's id and the web's port, or why not (the
    /// node's own refusal in its words, a Touch ID declined, no node).
    public static func pair(socket: String, publicKey: Data, holder: String, approvalKey: Data? = nil, action: String = UUID().uuidString.lowercased(),
                            rule: NodePeerRule = .installed, timeout: TimeInterval = pairTimeout) -> Result<WireKinds.WindowPair.Result, WindowFailure> {
        var args: [String: NodeWire.Value] = ["publicKey": .string(WebTokens.base64url(publicKey)), "store": .string(holder)]
        if let approvalKey { args["approvalKey"] = .string(WebTokens.base64url(approvalKey)) }
        switch exchange(socket: socket, kind: "window.pair", args: args, action: action, timeout: timeout, rule: rule) {
        case .failure(let failure): return .failure(failure)
        case .success(let (_, reply)):
            guard reply.ok else { return .failure(WindowFailure(ConfigSeal.inert(reply.error?.message ?? "the node refused", limit: 400))) }
            guard let value = reply.result, let id = value["id"]?.string else { return .failure(WindowFailure("the node's answer holds no key id")) }
            return .success(.init(id: id, port: value["port"]?.int, store: value["store"]?.string ?? holder))
        }
    }

    /// Connects, reads the hello, sends one request, reads its reply.
    static func exchange(socket: String, kind: String, args: [String: NodeWire.Value]?, action: String?,
                         timeout: TimeInterval, rule: NodePeerRule = .installed, onPeer: (pid_t) -> Void = { _ in }) -> Result<(NodeWire.Hello, NodeWire.Reply), WindowFailure> {
        let fd: Int32
        do {
            fd = try UnixSocket.connect(path: socket, patience: 0)
        } catch UnixSocket.Failure.system("connect", let code) where code == ENOENT || code == ECONNREFUSED {
            return .failure(WindowFailure("no server answers at the node's socket"))
        } catch {
            return .failure(WindowFailure("the node's socket couldn't be reached: \(error)"))
        }
        defer { Sys.close(fd) }
        // Who answers: the kernel's token for the socket's other end, checked before one word is sent (a key id, a nonce and a signature
        // are never given to a program that isn't the node).
        guard let token = Platform.Sockets.peerToken(fd) else { return .failure(WindowFailure("the process at the node's socket can't be named")) }
        if let why = rule.peer(token) { return .failure(WindowFailure(why)) }
        onPeer(token.pid)
        let deadline = Platform.Clock.steadyDate().addingTimeInterval(timeout)
        var lines = NodeWire.Lines()
        var ready: [Data] = []
        guard let first = nextLine(fd, &lines, &ready, until: deadline) else { return .failure(WindowFailure("the node sent no hello")) }
        let hello: NodeWire.Hello
        switch NodeWire.greeting(first) {
        case .success(let given): hello = given
        case .failure(let why): return .failure(WindowFailure(ConfigSeal.inert(why.description, limit: 300)))
        }
        let id = "window-\(getpid())-1"
        let line = NodeWire.line(NodeWire.Request(id: id, kind: kind, args: args, action: action))
        var sent = 0
        let written: Bool = line.withUnsafeBytes { bytes in
            while sent < bytes.count {
                let count = Platform.Sockets.send(fd, bytes.baseAddress! + sent, bytes.count - sent)
                if count > 0 { sent += count; continue }
                if count < 0, errno == EINTR { continue }
                if count < 0, errno == EAGAIN || errno == EWOULDBLOCK {
                    guard deadline.timeIntervalSince(Platform.Clock.steadyDate()) > 0 else { return false }
                    var watched = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    _ = poll(&watched, 1, 200)
                    continue
                }
                return false
            }
            return true
        }
        guard written else { return .failure(WindowFailure("the node's server didn't take the request")) }
        while let next = nextLine(fd, &lines, &ready, until: deadline) {
            guard let envelope = NodeWire.decode(NodeWire.Envelope.self, next) else { continue }
            if envelope.kind == "bye" {
                let bye = NodeWire.decode(NodeWire.Bye.self, next)
                return .failure(WindowFailure("the node closed the connection: \(ConfigSeal.inert(bye?.reason ?? "no reason", limit: 200))"))
            }
            if envelope.re == id, let reply = NodeWire.decode(NodeWire.Reply.self, next) { return .success((hello, reply)) }
        }
        return .failure(WindowFailure("the node didn't answer \(kind)"))
    }

    private static func nextLine(_ fd: Int32, _ lines: inout NodeWire.Lines, _ ready: inout [Data], until deadline: Date) -> Data? {
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while ready.isEmpty {
            let left = deadline.timeIntervalSince(Platform.Clock.steadyDate())
            guard left > 0, !lines.tooLong else { return nil }
            var watched = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let woke = poll(&watched, 1, Int32(min(left * 1_000, 1_000)))
            if woke < 0, errno == EINTR { continue }
            guard woke > 0 else { continue }
            let count = Sys.read(fd, &chunk, chunk.count)
            if count < 0, errno == EINTR || errno == EAGAIN { continue }
            guard count > 0 else { return nil }
            ready += lines.append(Data(chunk[0..<count]))
        }
        return ready.removeFirst()
    }
}
