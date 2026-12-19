import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// No existing reader shows a show, and no session reads or follows the tray (the errands design's slice 1a). Each case
/// has a session show text with a marker in its title and body, then asks one reader for everything it gives: the item's
/// id and the marker appear nowhere in it. The lead's readers and the errands' hold no show by construction (a show lives
/// in `Shows` alone); the ones with a guard (a socket's subscription, a session's `show.list`) say which.
@Suite(.timeLimit(.minutes(5)))
struct ShowReadTests {
    private let scratch = Scratch()
    static let marker = "SHOW-WORDS-only-the-user-sees"

    private func shown(_ world: ShowWorld) async throws -> ShowItem {
        let session = try await world.session()
        let reply = try await world.file(world.request(session, title: Self.marker, blocks: [.init(text: Self.marker, caption: Self.marker)]), by: session)
        #expect(reply?.result?["state"]?.string == "shown", "\(String(describing: reply))")
        return try #require(world.held.first)
    }

    private func expectNone(_ text: String, of item: ShowItem, _ reader: String, sourceLocation: SourceLocation = #_sourceLocation) {
        for secret in [item.id, Self.marker] { #expect(!text.contains(secret), "\(reader) shows \(secret)", sourceLocation: sourceLocation) }
    }

    private func text(_ reply: NodeWire.Reply?) -> String { ShowWorld.text(reply?.result ?? reply.map { .string($0.error?.message ?? "") }) }

    @Test func questionsNeverListsAShow() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let item = try await shown(world)
        for args: [String: NodeWire.Value] in [[:], ["all": .bool(true)], ["card": .string(item.id)]] {
            let reply = await world.socket("questions", args, from: ErrandWorld.process)
            #expect(reply?.result?["cards"]?.array ?? [] == [], "questions \(args)")
            expectNone(text(reply), of: item, "questions \(args)")
        }
        let part = await world.socket("questions", ["card": .string(item.id), "part": .int(0)], from: ErrandWorld.process)
        #expect(part?.error?.code == NodeWire.Code.gone.rawValue, "\(String(describing: part))")
        let waited = await world.socket("questions", ["wait": .bool(true), "seconds": .int(1)], from: ErrandWorld.process)
        expectNone(text(waited), of: item, "questions --wait")
    }

    @Test func theCardsCollectionNeverCarriesOne() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let live = world.live()
        let early = Recorder()
        world.queue.sync { _ = live.hub.handle(NodeWire.Request(id: "1", kind: "subscribe", args: ["sub": .string("c"), "collection": .string("cards")]), on: early, rights: .read) }
        let item = try await shown(world)
        let late = Recorder()
        world.queue.sync { _ = live.hub.handle(NodeWire.Request(id: "2", kind: "subscribe", args: ["sub": .string("c"), "collection": .string("cards")]), on: late, rights: .read) }
        // The page's collection got it meanwhile: the event the case waits on.
        let page = Recorder()
        world.queue.sync { _ = live.hub.handle(NodeWire.Request(id: "3", kind: "subscribe", args: ["sub": .string("s"), "collection": .string("shows")]), on: page, rights: [.read, .shows]) }
        try #require(await eventually(timeout: 30) { ShowWorld.text(.array(page.messages)).contains(item.id) })
        world.queue.sync {}
        expectNone(ShowWorld.text(.array(early.messages)), of: item, "the cards collection's delta")
        expectNone(ShowWorld.text(.array(late.messages)), of: item, "the cards collection's snapshot")
    }

    /// `status`, its health digest and its accepted list (after a dismissal too: `show.dismiss` is never recorded).
    @Test func statusAndItsAcceptedListShowNone() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let item = try await shown(world)
        #expect(await world.dismiss(item.id)?.ok == true)
        let status = await world.socket("status", [:], from: ErrandWorld.process)
        #expect(status?.ok == true)
        expectNone(text(status), of: item, "status")
        #expect(status?.result?["accepted"]?.array == [], "\(ShowWorld.text(status?.result?["accepted"]))")
        #expect(try world.memory.client.userActions(since: 0).isEmpty, "nothing of a show is recorded in the vault")
    }

    @Test func approveTheBriefAndTheBoardSeeNone() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let item = try await shown(world)
        expectNone(text(await world.socket("approve.list", [:])), of: item, "approve.list")
        expectNone(text(await world.socket("brief", [:])), of: item, "the brief")
        expectNone(text(await world.socket("board", [:], from: ErrandWorld.process)), of: item, "board")
        let held = world.queue.sync { world.engine.cards.cards.values.map(\.value) }
        expectNone(ShowWorld.text(.array(held)), of: item, "the engine's cards")
        #expect(world.queue.sync { world.engine.cards.resolve(item.id) } == nil)
    }

    @Test func errandCardsAndErrandCardsReadSeeNone() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        world.errands.reviewed = true
        world.errands.stored = "text"
        let item = try await shown(world)
        expectNone(text(await world.socket("errand.cards", ["all": .bool(true)])), of: item, "errand.cards")
        #expect(world.queue.sync { world.errands.cards.all }.isEmpty)
        let live = world.live()
        let page = Recorder()
        world.queue.sync { _ = live.hub.handle(NodeWire.Request(id: "1", kind: "subscribe", args: ["sub": .string("e"), "collection": .string("errandCards")]), on: page, rights: [.read, .errandCards]) }
        world.queue.sync {}
        expectNone(ShowWorld.text(.array(page.messages)), of: item, "the errandCards collection")
    }

    @Test func cardKeepHoldsNone() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let item = try await shown(world)
        let done = Locked(false)
        world.queue.async { world.engine.restoreCards { world.engine.flushCards { done.value = true } } }
        try #require(await eventually(timeout: 30) { done.value })
        let kept = String(decoding: (try? Data(contentsOf: CardKeep.url(root: world.host.root))) ?? Data(), as: UTF8.self)
        expectNone(kept, of: item, "CardKeep's file")
    }

    /// Guard: `LiveHub.subscribe`'s right check. A Unix socket's connection is `.read` only.
    @Test func aSocketConnectionCantSubscribeToShows() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let live = world.live()
        let item = try await shown(world)
        let socket = Recorder()
        world.queue.sync { _ = live.hub.handle(NodeWire.Request(id: "1", kind: "subscribe", args: ["sub": .string("s"), "collection": .string("shows")]), on: socket, rights: .read) }
        let reply = socket.messages.first { $0["re"]?.string == "1" }
        #expect(reply?["ok"]?.bool == false && reply?["error"]?["code"]?.string == "voice", "\(String(describing: reply))")
        expectNone(ShowWorld.text(.array(socket.messages)), of: item, "a socket's subscription")
        #expect(WebRequestScreen.pageRights([.read]).contains(.shows))
        #expect(!WebRequestScreen.pageRights([.draft]).contains(.shows) && !WebRequestScreen.pageRights([]).contains(.shows))
    }

    /// Guard: `show.list` is the user's voice on the socket; a session's process lists nothing.
    @Test func aSessionsShowListIsTheUsersVoice() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let item = try await shown(world)
        let listed = await world.socket("show.list", [:], from: ErrandWorld.process)
        #expect(listed?.ok != true, "\(String(describing: listed))")
        expectNone(text(listed), of: item, "a session's show.list")
        let user = await world.socket("show.list", [:], from: CardWorld.user)
        #expect(user?.result?["shows"]?.array?.count == 1, "the user's terminal lists it: \(String(describing: user))")
    }
}
