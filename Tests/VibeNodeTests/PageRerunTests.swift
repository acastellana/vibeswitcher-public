import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// A page's `set web_acts` on every path that does it: the first run, its rerun after a node restart (`retry`, the
/// independent review of S3's L1), and `setActing` itself. A page's `set` only ever lowers the level, whichever path runs
/// it and whatever a terminal did in between; a lowering the vault didn't keep is said to the terminal as not saved.
/// On the Mac too: a scratch host in this process (`NodeTestHost`, `macApp`) welcomes the link, and the vault's record
/// is the test's memory (`Requests.actionRecord`, and acting from the page's).
@Suite(.timeLimit(.minutes(5)))
struct PageRerunTests {
    private let scratch = Scratch()
    static let mark = "page 0123456789ab from http://localhost:8765"

    /// A server's requests on a scratch host's link, welcomed, with acting from the page on `vault` (the host's record
    /// by default) at `trust`, a passkey kept.
    private final class World: @unchecked Sendable {
        let host: NodeTestHost
        let link: HostLink
        let requests: Requests
        let acting: ActingPages

        let memory = MemoryVaultV2()

        init(_ scratch: Scratch, vault: LeadVaultV2Client? = nil) async throws {
            host = try NodeTestHost(scratch, macApp: true)
            let root = scratch.url("node-root")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            link = HostLink(dialer: host.dialer, root: root, queue: DispatchQueue(label: "page-rerun"), sweep: { _ in })
            link.start()
            let link = link
            try #require(await eventually(timeout: 60) { link.queue.sync { link.state == .connected } }, "the link was never welcomed")
            requests = Requests(link: link, sessions: nil, rule: CardWorld.rule, root: root, hostSocket: host.socket, commit: "test", hostPID: 1)
            requests.actionRecord = memory.client
            acting = ActingPages(vault: vault ?? memory.client)
            let (requests, acting) = (requests, acting)
            acting.refreshLater()
            acting.settled()
            _ = try await offPool { try acting.set(level: "trust") }
            _ = try await offPool { try acting.addPasskey(id: "a2V5", publicKey: "cHVi") }
            requests.queue.sync { requests.actingPages = acting }
        }

        func stop() { host.stop() }

        /// `request` done as a user's voiced request (`via`: the page's mark, as `pageVoiced` passes it), its reply.
        func voiced(_ request: NodeWire.Request, via: String?) async -> NodeWire.Reply? {
            let reply = Locked<NodeWire.Reply?>(nil)
            let requests = requests
            requests.queue.async { requests.voiced(request, from: NodeLive.webPeer, via: via) { reply.value = $0 } }
            _ = await eventually(timeout: 60) { reply.value != nil }
            return reply.value
        }

        /// `setActing` with `request` (a page's when `page`), its reply.
        func setActing(_ request: NodeWire.Request, page: Bool) async -> NodeWire.Reply? {
            let reply = Locked<NodeWire.Reply?>(nil)
            let requests = requests
            requests.queue.async {
                if page, let action = request.action { requests.pageMarks[action.lowercased()] = PageRerunTests.mark }
                requests.setActing(request) { reply.value = $0 }
            }
            _ = await eventually(timeout: 60) { reply.value != nil }
            return reply.value
        }
    }

    private static func set(_ value: String, action: String = UUID().uuidString.lowercased()) -> NodeWire.Request {
        NodeWire.Request(id: UUID().uuidString, kind: "set", args: ["key": .string("web_acts"), "value": .string(value)], action: action)
    }

    /// L1: a page's `set web_acts confirm`, recorded with the page's mark, begun when the node restarted. A terminal's off
    /// lands after the retry read the record (nothing recorded since). Done again, from the page or from anyone with
    /// that action id, it is the page's still: it lowers nothing at off, so it is refused and the level stays off.
    @Test func aPagesSetDoneAgainAfterARestartStaysLowersOnly() async throws {
        let world = try await World(scratch)
        defer { world.stop() }
        for via in [Self.mark, nil] {
            let request = Self.set("confirm")
            let action = try #require(request.action)
            // The first run's record, begun (its server ended before its outcome), as `record` makes a page's.
            let digest = LeadVaultV2.digest(String(decoding: NodeWire.line(request.args ?? [:]), as: UTF8.self))
            #expect(try world.memory.client.recordPageAction(action, kind: "set", subject: "web_acts", digest: digest, via: Self.mark))
            // The terminal's off, not recorded before the retry's read (it took the terminals' lock first).
            _ = try await offPool { try world.acting.set(level: "off") }
            let reply = try #require(await world.voiced(request, via: via))
            #expect(reply.error != nil, "\(via == nil ? "anyone's" : "the page's") rerun: \(reply)")
            #expect(world.acting.level == "off", "a page's set done again raised off to \(world.acting.level)")
            _ = try await offPool { try world.acting.set(level: "trust") }
        }
    }

    /// `setActing` passes a page's mark on as lowers-only: a page's `confirm` judged lower at trust, run after a
    /// terminal's off, is refused and raises nothing; a terminal's is a raise.
    @Test func setActingRunsAPagesSetAsLowersOnly() async throws {
        let world = try await World(scratch)
        defer { world.stop() }
        _ = try await offPool { try world.acting.set(level: "off") }
        let page = try #require(await world.setActing(Self.set("confirm"), page: true))
        #expect(page.error?.message.contains("only lowers") == true, "\(page)")
        #expect(world.acting.level == "off")
        let terminal = try #require(await world.setActing(Self.set("confirm"), page: false))
        #expect(terminal.error == nil && world.acting.level == "confirm", "\(terminal)")
    }

    /// A lowering the vault refuses: the node is lowered, and the terminal's answer says it isn't saved and may come back
    /// after a restart.
    @Test func setActingSaysALoweringTheVaultDidntKeepIsntSaved() async throws {
        let refusing = Locked(false), memory = MemoryVaultV2()
        let world = try await World(scratch, vault: LeadVaultV2Client { request in
            if case .setPageActs = request, refusing.value { return .refused("the host's vault is locked") }
            return memory.answer(request)
        })
        defer { world.stop() }
        refusing.value = true
        let reply = try #require(await world.setActing(Self.set("off"), page: false))
        let words = reply.error?.message ?? ""
        #expect(words.contains("not saved") && words.contains("restarts"), "\(reply)")
        #expect(world.acting.level == "off")
    }
}
