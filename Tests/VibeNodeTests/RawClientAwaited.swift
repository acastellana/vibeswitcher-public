import Foundation

/// `RawClient`'s blocking calls for an async test: each waits for its event on a thread of its own (`offPool`), never on
/// a thread of Swift's cooperative pool. A read blocked on the pool holds that thread for up to its patience, and on
/// macOS a process whose pool threads are all blocked gets no thread for `DispatchQueue.global()` either, where a tailnet
/// listener checks each connection's login before it answers: 3 such reads on a 3-core runner and none of them is
/// answered (TailnetWebTests on the v2 macOS runs of 2026-11-30).
extension RawClient {
    /// A connection to `port` on loopback.
    static func dialed(port: UInt16) async throws -> RawClient {
        try await offPool { try RawClient(port: port) }
    }

    /// `ask`: one request on a new connection, its status, head and body.
    static func asked(port: UInt16, _ line: String, _ headers: [String]) async throws -> (status: Int, head: String, body: Data) {
        try await offPool { try ask(port: port, line, headers) }
    }

    /// `upgrade`: the upgrade to `/ws` sent, its status.
    func upgraded(host: String, origin: String) async throws -> Int {
        try await offPool { try self.upgrade(host: host, origin: origin) }
    }

    /// `readHead`, waited for `seconds` of polling.
    func head(within seconds: TimeInterval = RawClient.wait) async throws -> (status: Int, text: String) {
        try await offPool { try self.readHead(within: seconds) }
    }

    /// `nextFrame`: the next frame, nil once the server closed.
    func frame() async throws -> Frame? {
        try await offPool { try self.nextFrame() }
    }

    /// `framesUntilClosed`: every frame until the server closed.
    func frames() async throws -> [Frame] {
        try await offPool { try self.framesUntilClosed() }
    }

    /// `readToEnd`: what came until the server closed.
    func rest() async -> Data {
        await offPool { self.readToEnd() }
    }
}
