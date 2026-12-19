import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// `NodeLive`'s two page screens, as it wires them: the loopback's and the tailnet's. Each takes a page's requests
/// before the hub; what they say of a refusal, and which connections a page token's loss ends, is the node's wiring.
struct NodeLiveScreensTests {
    let scratch = Scratch()

    private static func live(_ world: ErrandWorld, notes: Locked<[String]>, privately: Locked<[String]>) -> NodeLive {
        let clock = NodeClock(queue: world.queue, now: { 0 }, schedule: { _, _ in {} })
        let unreachable: Tailnet.Finder = { .failure(WebTokens.Refusal("no tailnet in this test")) }
        return NodeLive(requests: world.requests, sessions: nil, engine: world.engine, clock: clock, port: 0,
                        tailnet: .init(find: unreachable, admitPeer: { _ in false }),
                        note: { line in notes.mutate { $0.append(line) } }, privately: { line in privately.mutate { $0.append(line) } })
    }

    /// An errand's or a show's refusal from a tailnet page goes to `privately` (the page's own log) alone, never to
    /// `note`, the node's health digest any session reads: the tailnet's screen is given `privately` as the loopback's is.
    @Test func aTailnetPagesErrandAndShowRefusalsGoToThePageAlone() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let notes = Locked<[String]>([]), privately = Locked<[String]>([])
        let live = Self.live(world, notes: notes, privately: privately)
        #expect(live.tailnet != nil)
        let page = Recorder()
        live.tailnetScreen.opened(page, rights: [.read, .draft])
        for (id, kind) in [("1", "errand.file"), ("2", "show.file")] {
            live.tailnetScreen.text(Data(#"{"v":1,"id":"\#(id)","kind":"\#(kind)","args":{}}"#.utf8), on: page)
        }
        world.queue.sync {}
        #expect(page.messages.count == 2 && page.messages.allSatisfy { $0["error"]?["code"]?.string == "voice" }, "\(page.messages)")
        #expect(privately.value.filter { $0.contains("refused errand.file") }.count == 1, "\(privately.value)")
        #expect(privately.value.filter { $0.contains("refused show.file") }.count == 1, "\(privately.value)")
        #expect(!notes.value.contains { $0.contains("errand.file") || $0.contains("show.file") }, "to the health digest: \(notes.value)")
    }

    /// A page token whose digest couldn't be kept in the vault (`ActingPages.onPageTokenLost`) ends every connection
    /// admitted under it, on the loopback's screen and on the tailnet's; another token's connection stays.
    @Test func aLostPageTokenEndsItsConnectionsOnBothScreens() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let live = Self.live(world, notes: Locked([]), privately: Locked([]))
        let lost = WebTokens.randomText(bytes: WebTokens.tokenBytes), kept = WebTokens.randomText(bytes: WebTokens.tokenBytes)
        let pages = (loopback: Recorder(), tailnet: Recorder(), other: Recorder())
        let tokens: [ObjectIdentifier: String] = [ObjectIdentifier(pages.loopback): lost, ObjectIdentifier(pages.tailnet): lost,
                                                  ObjectIdentifier(pages.other): kept]
        let admission: @Sendable (LiveTransport) -> WebAdmission? = { transport in
            tokens[ObjectIdentifier(transport)].map { WebAdmission(rights: [.read, .draft], auth: .object([:]), token: $0) }
        }
        live.screen.admissionOf = admission
        live.tailnetScreen.admissionOf = admission
        live.screen.opened(pages.loopback, rights: [.read, .draft])
        live.tailnetScreen.opened(pages.tailnet, rights: [.read, .draft])
        live.tailnetScreen.opened(pages.other, rights: [.read, .draft])
        let lostToken = try #require(live.acting.onPageTokenLost, "NodeLive wires no page token's loss")
        lostToken(ActingPages.digest(lost))
        // Closed on the node's queue (the listeners' own), as every close of a page's connection.
        world.queue.sync {}
        #expect(pages.loopback.closes == ["token-lost"], "the loopback's: \(pages.loopback.closes)")
        #expect(pages.tailnet.closes == ["token-lost"], "the tailnet's: \(pages.tailnet.closes)")
        #expect(pages.other.closes.isEmpty, "another token's connection: \(pages.other.closes)")
    }
}
