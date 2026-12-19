import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// No reader of the lead's cards ever shows an errand card or its draft, and no session reads the user's errand cards
/// (the errands design's slice 1, "What each principal reads"). Each case files an errand from a live session, has the
/// user draft words on it from a page, then asks one reader for everything it gives: the card's id, the session's
/// question and the user's draft appear nowhere in it. The lead's readers hold no errand card by construction (they read
/// `CardStore`, which an errand card never enters), so these cases have no guard to take away; the ones that do
/// (a page's filing, a socket's subscription, the accepted list, the draft's dispatch) say which in their own words.
@Suite(.timeLimit(.minutes(5)))
struct ErrandReadTests {
    private let scratch = Scratch()
    static let question = "ERRAND-QUESTION-only-the-user-sees"
    static let drafted = "DRAFT-WORDS-of-the-user-unsent"

    /// A world with one errand card filed by `asker`, the user's draft on it.
    private func drafted(_ world: ErrandWorld) async throws -> (asker: HostSession, card: ErrandCard) {
        let asker = try await world.session()
        let card = try await world.filed(world.ask(asker, question: Self.question, answer: .text), by: asker)
        let draft = await world.pageDraft("errand.draft", ["card": .string(card.id), "version": .int(1), "text": .string(Self.drafted)])
        #expect(draft?.ok == true, "\(String(describing: draft))")
        #expect(world.card(card.id)?.draft?.text == Self.drafted)
        return (asker, card)
    }

    private func expectNone(_ text: String, of card: ErrandCard, _ reader: String, sourceLocation: SourceLocation = #_sourceLocation) {
        for secret in [card.id, Self.question, Self.drafted] {
            #expect(!text.contains(secret), "\(reader) shows \(secret)", sourceLocation: sourceLocation)
        }
    }

    @Test func questionsNeverListsAnErrandCard() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let (_, card) = try await drafted(world)
        let process = ErrandWorld.process
        for args: [String: NodeWire.Value] in [[:], ["all": .bool(true)], ["card": .string(card.id)], ["card": .string(String(card.id.prefix(20)))]] {
            let reply = await world.socket("questions", args, from: process)
            #expect(reply?.ok == true, "\(String(describing: reply))")
            #expect(reply?.result?["cards"]?.array == [], "questions \(args) lists no card")
            expectNone(ErrandWorld.text(reply?.result), of: card, "questions \(args)")
        }
        let part = await world.socket("questions", ["card": .string(card.id), "part": .int(0)], from: process)
        #expect(part?.error?.code == NodeWire.Code.gone.rawValue, "a part of an errand card is no card's: \(String(describing: part))")
        // `wait`: answered at its end with no card (an errand card never wakes it).
        let waited = await world.socket("questions", ["wait": .bool(true), "seconds": .int(1)], from: process)
        expectNone(ErrandWorld.text(waited?.result), of: card, "questions --wait")
        #expect(waited?.result?["cards"]?.array ?? [] == [])
    }

    @Test func theCardsCollectionNeverCarriesOne() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let clock = NodeClock(queue: world.queue, now: { 0 }, schedule: { _, _ in {} })
        let live = NodeLive(requests: world.requests, sessions: nil, engine: world.engine, clock: clock, port: 0)
        world.queue.sync { live.start() }
        // A session on the socket follows `cards` from before the errand (its deltas) and after (a snapshot).
        let early = Recorder()
        world.queue.sync { _ = live.hub.handle(NodeWire.Request(id: "1", kind: "subscribe", args: ["sub": .string("c"), "collection": .string("cards")]), on: early, rights: .read) }
        let (_, card) = try await drafted(world)
        let late = Recorder()
        world.queue.sync { _ = live.hub.handle(NodeWire.Request(id: "2", kind: "subscribe", args: ["sub": .string("c"), "collection": .string("cards")]), on: late, rights: .read) }
        // The page's collection got it meanwhile: the event the case waits on.
        let page = Recorder()
        world.queue.sync { _ = live.hub.handle(NodeWire.Request(id: "3", kind: "subscribe", args: ["sub": .string("e"), "collection": .string("errandCards")]), on: page, rights: [.read, .errandCards]) }
        try #require(await eventually(timeout: 30) { ErrandWorld.text(.array(page.messages)).contains(card.id) })
        world.queue.sync {}
        for (name, recorder) in [("a delta", early), ("a snapshot", late)] {
            expectNone(ErrandWorld.text(.array(recorder.messages)), of: card, "the cards collection's \(name)")
        }
    }

    @Test func statusApproveAndTheBriefSeeNone() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let (_, card) = try await drafted(world)
        let status = await world.socket("status", [:], from: ErrandWorld.process)
        #expect(status?.ok == true)
        expectNone(ErrandWorld.text(status?.result), of: card, "status")
        #expect(status?.result?["cards"]?["questions"]?.int == 0, "status counts no errand card among the lead's")
        let approve = await world.socket("approve.list", [:])
        expectNone(ErrandWorld.text(approve?.result ?? approve.map { .string($0.error?.message ?? "") }), of: card, "approve.list")
        let brief = await world.socket("brief", [:])
        expectNone(ErrandWorld.text(brief?.result ?? brief.map { .string($0.error?.message ?? "") }), of: card, "the brief")
        // The engine's cards, which every one of them reads, hold none.
        let held = world.queue.sync { world.engine.cards.cards.values.map(\.value) }
        expectNone(ErrandWorld.text(.array(held)), of: card, "the engine's cards")
        #expect(world.queue.sync { world.engine.cards.resolve(card.id) } == nil)
    }

    @Test func theBoardAndCardKeepHoldNone() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let (_, card) = try await drafted(world)
        let board = await world.socket("board", [:], from: ErrandWorld.process)
        expectNone(ErrandWorld.text(board?.result ?? board.map { .string($0.error?.message ?? "") }), of: card, "board")
        // The lead's keep, written now: no errand card in it.
        let done = Locked(false)
        world.queue.async { world.engine.restoreCards { world.engine.flushCards { done.value = true } } }
        try #require(await eventually(timeout: 30) { done.value })
        let kept = String(decoding: (try? Data(contentsOf: CardKeep.url(root: world.host.root))) ?? Data(), as: UTF8.self)
        expectNone(kept, of: card, "CardKeep's file")
    }

    @Test func aDraftNeverReachesTheAsker() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let (asker, card) = try await drafted(world)
        let reply = try await world.asker(.status, world.stamp(.status, errand: card.id, by: asker))
        #expect(reply?.result?["state"]?.string == "pending", "\(String(describing: reply))")
        #expect(Set(reply?.result?.object?.keys.map { $0 } ?? []) == ["id", "state"], "pending carries nothing else: \(String(describing: reply))")
        expectNone(ErrandWorld.text(reply?.result).replacingOccurrences(of: card.id, with: ""), of: card, "the asker's status")
        world.settled()
        #expect(world.posted.value.isEmpty, "nothing was told the asker")
    }

    @Test func anotherSessionGetsGoneLikeAnUnknownId() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let (_, card) = try await drafted(world)
        let other = try await world.session(label: "Other")
        let theirs = try await world.asker(.status, world.stamp(.status, errand: card.id, by: other))
        let unknown = "local:errand:\(UUID().uuidString.lowercased())"
        let none = try await world.asker(.status, world.stamp(.status, errand: unknown, by: other))
        #expect(theirs?.error?.code == NodeWire.Code.gone.rawValue)
        #expect(theirs?.error == none?.error, "another session's errand reads as one nobody filed")
        let cancel = try await world.asker(.cancel, world.stamp(.cancel, errand: card.id, by: other))
        #expect(cancel?.error == none?.error)
        #expect(world.card(card.id)?.isOpen == true, "another session cancels nothing")
        // And a socket's process lists nothing: `errand.cards` is the user's voice there.
        let listed = await world.socket("errand.cards", [:], from: ErrandWorld.process)
        #expect(listed?.ok != true, "a session's process lists no errand card: \(String(describing: listed))")
    }

    /// Guard: `LiveHub.subscribe`'s right check. A Unix socket's connection is `.read` only.
    @Test func aSocketConnectionCantSubscribeToErrandCards() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let clock = NodeClock(queue: world.queue, now: { 0 }, schedule: { _, _ in {} })
        let live = NodeLive(requests: world.requests, sessions: nil, engine: world.engine, clock: clock, port: 0)
        world.queue.sync { live.start() }
        let (_, card) = try await drafted(world)
        let socket = Recorder()
        world.queue.sync { _ = live.hub.handle(NodeWire.Request(id: "1", kind: "subscribe", args: ["sub": .string("e"), "collection": .string("errandCards")]), on: socket, rights: .read) }
        let reply = socket.messages.first { $0["re"]?.string == "1" }
        #expect(reply?["ok"]?.bool == false && reply?["error"]?["code"]?.string == "voice", "\(String(describing: reply))")
        expectNone(ErrandWorld.text(.array(socket.messages)), of: card, "a socket's subscription")
        // A page whose token reads holds the right (`WebAccess.pageRights`); one that doesn't read, nothing.
        #expect(WebRequestScreen.pageRights([.read, .draft]).contains(.errandCards))
        #expect(!WebRequestScreen.pageRights([]).contains(.errandCards))
        // And a page files, asks after and cancels nothing (`Principal.route`).
        for kind in ["errand.file", "errand.status", "errand.cancel"] {
            #expect(Principal.page([.read, .draft, .act, .watch, .errandCards], terminals: false).route(kind) == .refused(.voice, "a page files, asks after and cancels no errand"), "\(kind)")
        }
    }

    /// Guard: `Requests.record`'s skip. The answer is recorded in the vault (the user's voice) and never in `accepted`.
    @Test func statusShowsNoErrandActAfterATerminalAnswer() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let (_, card) = try await drafted(world)
        let answered = await world.answer(card, draft: true)
        #expect(answered?.ok == true, "\(String(describing: answered))")
        #expect(world.card(card.id)?.state == .answered)
        #expect(try world.memory.client.userActions(since: 0).contains { $0.kind == "errand.answer" }, "recorded in the vault as the user's")
        let status = await world.socket("status", [:], from: ErrandWorld.process)
        #expect(status?.result?["accepted"]?.array == [], "status shows no errand act: \(ErrandWorld.text(status?.result?["accepted"]))")
        expectNone(ErrandWorld.text(status?.result), of: card, "status after the answer")
    }

    /// Guard: `NodeLive`'s draft dispatch. A page's `errand.draft` goes to `errandDraft`; the lead's `draft` with an
    /// errand card's id finds no card.
    @Test func anErrandDraftNeverReachesRequestsDraft() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let (_, card) = try await drafted(world)
        let leads = await world.pageDraft("draft", ["card": .string(card.id), "version": .int(1), "text": .string("x")])
        #expect(leads?.error?.code == NodeWire.Code.gone.rawValue, "the lead's draft finds no errand card: \(String(describing: leads))")
        #expect(world.card(card.id)?.draft?.text == Self.drafted, "and changed nothing")
        // Through the hub as a page sends it: the errand's own handler answers, with the errandCards stream's seq.
        let clock = NodeClock(queue: world.queue, now: { 0 }, schedule: { _, _ in {} })
        let live = NodeLive(requests: world.requests, sessions: nil, engine: world.engine, clock: clock, port: 0)
        world.queue.sync { live.start() }
        let screen = WebRequestScreen(live.hub)
        let page = Recorder()
        screen.opened(page, rights: WebAccess.rights)
        screen.text(NodeWire.message(NodeWire.Request(id: "d", kind: "errand.draft", args: ["card": .string(card.id), "version": .int(1), "text": .string("second words")],
                                                      action: UUID().uuidString.lowercased())), on: page)
        try #require(await eventually(timeout: 30) { page.messages.contains { $0["re"]?.string == "d" } })
        let reply = page.messages.first { $0["re"]?.string == "d" }
        #expect(reply?["ok"]?.bool == true && reply?["result"]?["applied"]?["errandCards"]?.int != nil, "\(String(describing: reply))")
        #expect(world.card(card.id)?.draft?.text == "second words")
    }
}
