import Foundation
import VibeCore
@testable import VibeNode

/// The page sockets' blocking reads for an async test, each on a thread of its own (`offPool`), never on a thread of
/// Swift's cooperative pool (see `RawClientAwaited.swift` for why: 3 blocked pool threads on a 3-core macOS runner and
/// `DispatchQueue.global()` runs nothing). Each is an async overload of the blocking call of the same name, so an async
/// test writes `try await page.until { … }`; the sync one is still what a sync helper or a stand-in calls.
extension LiveScratch {
    /// `open(_:localhost:)`, awaited.
    static func open(_ node: ScratchNode, localhost: Bool = false) async throws -> (url: String, port: UInt16, code: String) {
        try await offPool { try open(node, localhost: localhost) }
    }

    /// `confirm(_:code:)`, awaited.
    static func confirm(_ node: ScratchNode, code: String) async throws {
        try await offPool { try confirm(node, code: code) }
    }
}

extension LivePage {
    /// A page's socket on `port`, upgraded: `init(port:)`, awaited.
    static func dialed(port: UInt16) async throws -> LivePage {
        try await offPool { try LivePage(port: port) }
    }

    /// `next()`, awaited.
    func next() async throws -> NodeWire.Value? {
        try await offPool { try self.next() }
    }

    /// `until(_:)`, awaited.
    func until(_ holds: @escaping (NodeWire.Value) -> Bool) async throws -> [NodeWire.Value]? {
        try await offPool { try self.until(holds) }
    }
}

extension TermPage {
    /// `paired(_:)`, awaited.
    static func paired(_ node: ScratchNode) async throws -> TermPage {
        try await offPool { try paired(node) }
    }

    /// A terminal page's socket on `port`, upgraded: `init(port:)`, awaited.
    static func dialed(port: UInt16) async throws -> TermPage {
        try await offPool { try TermPage(port: port) }
    }

    /// `open(_:)`, awaited.
    func open(_ session: HostSession) async throws -> UInt32 {
        try await offPool { try self.open(session) }
    }

    /// `next()`, awaited.
    func next() async throws -> Item? {
        try await offPool { try self.next() }
    }

    /// `until(_:)`, awaited.
    func until(_ holds: @escaping (Item) -> Bool) async throws -> [Item]? {
        try await offPool { try self.until(holds) }
    }
}
