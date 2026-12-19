import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// What the tailnet page (the user's phone or other computer, `TailnetWeb`) receives is masked as the Mac's phone and the
/// readers on other devices mask it (`TailnetMask`, the gap list's B4; the decision of 2026-11-25): chats, cards, boards,
/// session names, notices, settings, through `NodeLive`'s own tailnet screen; the loopback page (`NodeLive.screen`) gets
/// them whole. Every collection the hub serves and every read the tailnet page may send is driven from the code's own
/// lists (`LiveHub.collections`, `WebAccess.kinds`), so a kind added later can't reach the page unmasked unnoticed.
/// Fake secrets are assembled at runtime (SecretShapeLintTests): no literal holds a whole one.
struct TailnetMaskTests {
    let scratch = Scratch()
    typealias Rig = TailnetPages
    static let key = TailnetChatMaskTests.key, token = TailnetChatMaskTests.token
    static let password = TailnetChatMaskTests.password, passwordLine = TailnetChatMaskTests.passwordLine
    static let secrets = TailnetChatMaskTests.secrets, text = TailnetChatMaskTests.text
    static func holds(_ messages: [NodeWire.Value], _ secret: String) -> Bool { TailnetChatMaskTests.holds(messages, secret) }

    // MARK: Every collection, from the hub's own list

    /// The collections the hub serves on the user's node, each with what of the contract's value kinds it carries (the
    /// chat is `chats`', tested above).
    static let collectionKinds: [String: String] = [
        "sessions": "session names, prompts, drafts", "leads": "leads", "cards": "cards (questions, approvals, notices)",
        "boards": "boards", "node": "the node's status: notices, settings (web, acting, update)",
        LiveHub.errandCollection: "errand cards and the notice entry", LiveHub.showCollection: "shows",
    ]

    /// A collection added to the hub without a case here fails: a new kind can't reach the tailnet page untested.
    @Test func everyCollectionTheHubServesHasACase() async throws {
        let rig = try await Rig.make(scratch)
        defer { rig.stop() }
        let served = rig.world.queue.sync { rig.live.hub.collections }
        #expect(Set(served) == Set(Self.collectionKinds.keys), "served: \(served); with a case: \(Self.collectionKinds.keys.sorted())")
        #expect(rig.world.queue.sync { rig.live.hub.chats } != nil, "the chat is served too")
    }

    /// A value holding the three secrets (in a string, inside a list, and as a key), in the snapshot and then in a delta
    /// of each collection: the loopback page gets them whole, the tailnet page none of them, its entries all there.
    @Test(arguments: ["sessions", "leads", "cards", "boards", "node", LiveHub.errandCollection, LiveHub.showCollection])
    func aValueOfEachCollectionReachesTheTailnetPageMasked(_ collection: String) async throws {
        let rig = try await Rig.make(scratch)
        defer { rig.stop() }
        let value = NodeWire.Value.object(["name": .string(Self.text), "notes": .array([.object(["text": .string(Self.text)])]),
                                           Self.key: .string("a field named by a key")])
        let applied = rig.world.queue.sync { rig.live.hub.stream(collection)?.apply(id: "planted", value: value) }
        try #require(applied == true, "no stream for \(collection)")
        try await rig.subscribe(collection, sub: "s")
        _ = rig.world.queue.sync { rig.live.hub.stream(collection)?.apply(id: "planted-later", value: value) }
        let named = { (page: Recorder) in rig.frames("s", on: page).contains { String(decoding: NodeWire.line($0), as: UTF8.self).contains("planted-later") } }
        try #require(await eventually(timeout: 60) { named(rig.loopback) && named(rig.tailnet) }, "\(collection): no delta")
        let whole = rig.frames("s", on: rig.loopback), masked = rig.frames("s", on: rig.tailnet)
        for secret in Self.secrets {
            #expect(Self.holds(whole, secret), "\(collection): the loopback page lacks \(secret)")
            #expect(!Self.holds(masked, secret), "\(collection): the tailnet page holds \(secret): \(masked)")
        }
        let shown = String(decoding: masked.map { NodeWire.line($0) }.reduce(Data(), +), as: UTF8.self)
        #expect(shown.contains("\"planted\"") && shown.contains("for the API"), "\(collection): \(shown)")
        #expect(masked.count == whole.count, "\(collection): a frame dropped: \(masked.count) of \(whole.count)")
    }

    // MARK: Every read, from the tailnet page's own list

    /// Every kind the tailnet page may send (its hello's: `WebAccess.kinds`, the loopback page's own reads left out),
    /// sent from it: each is answered through its mask (which held the request's kind until its reply), and nothing it
    /// was sent holds a string the mask would still change.
    @Test func everyKindTheTailnetPageSendsIsAnsweredThroughTheMask() async throws {
        let rig = try await Rig.make(scratch)
        defer { rig.stop() }
        let kinds = WebAccess.kinds(for: WebAccess.rights).filter { !Principal.loopbackKinds.contains($0) }
        try #require(!kinds.isEmpty)
        let mask = try #require(rig.live.tailnetScreen.mask(of: rig.tailnet), "the hub was handed the tailnet page's transport, unmasked")
        #expect(rig.live.screen.mask(of: rig.loopback) == nil, "the loopback page is masked")
        for kind in kinds {
            let id = rig.send(kind, [:], on: rig.tailnet, action: UUID().uuidString.lowercased())
            _ = try await rig.reply(id, on: rig.tailnet)
        }
        #expect(mask.pendingCount == 0, "a reply passed by the mask: \(mask.pendingCount) held of \(kinds)")
        for message in rig.tailnet.messages {
            var rest = message.object ?? [:]
            rest["re"] = nil
            let object = NodeWire.Value.object(rest)
            #expect(TailnetMask.mask(object, []) == object, "\(message)")
        }
    }

    // MARK: Drafts

    /// A draft typed on the tailnet page is kept as typed (the user's words, taken in a terminal) and shows whole on the
    /// loopback page; the card it was drafted on, and the draft as the cards stream gives it back, reach the tailnet page
    /// masked; the draft's reply names the card whole.
    @Test(NodeTraits.linuxOnly) func aDraftTypedOnTheTailnetPageIsKeptAsTyped() async throws {
        let world = try await CardWorld.make(scratch)
        defer { world.stop() }
        let lead = try await world.sleepingLead()
        let card = try await world.asked("Which credential? \(Self.text)", options: ["Use \(Self.key)", "Wait"], lead: lead).card
        let clock = NodeClock(queue: world.queue, now: { 0 }, schedule: { _, _ in {} })
        let unreachable: Tailnet.Finder = { .failure(WebTokens.Refusal("no tailnet in this test")) }
        let live = NodeLive(requests: world.requests, sessions: nil, engine: world.engine, clock: clock, port: 0,
                            tailnet: .init(find: unreachable, admitPeer: { _ in false }))
        world.queue.sync { live.start() }
        let loopback = Recorder(), tailnet = Recorder()
        live.screen.opened(loopback, rights: WebAccess.rights)
        live.tailnetScreen.opened(tailnet, rights: WebAccess.rights)
        func ask(_ id: String, _ kind: String, _ args: [String: NodeWire.Value], on page: Recorder, action: String? = nil) async throws -> NodeWire.Value {
            (page === loopback ? live.screen : live.tailnetScreen).text(NodeWire.message(NodeWire.Request(id: id, kind: kind, args: args, action: action)), on: page)
            try #require(await eventually(timeout: 60) { page.messages.contains { $0["re"]?.string == id } }, "no reply to \(kind)")
            return try #require(page.messages.first { $0["re"]?.string == id })
        }
        for (id, page) in [("l1", loopback), ("t1", tailnet)] {
            let subscribed = try await ask(id, "subscribe", ["sub": .string("k"), "collection": .string("cards")], on: page)
            try #require(subscribed["ok"] == .bool(true), "\(subscribed)")
        }
        try #require(await eventually(timeout: 60) { !loopback.events.isEmpty && !tailnet.events.isEmpty })
        for secret in Self.secrets {
            #expect(Self.holds(loopback.events, secret), "the loopback page's card lacks \(secret)")
            #expect(!Self.holds(tailnet.events, secret), "the tailnet page's card holds \(secret): \(tailnet.events)")
        }

        let typed = "Use \(Self.token) with \(Self.passwordLine)"
        let version = try #require(card.question?.version)
        let reply = try await ask("t2", "draft", ["card": .string(card.id), "text": .string(typed), "version": .int(version)], on: tailnet,
                                  action: UUID().uuidString.lowercased())
        #expect(reply["ok"] == .bool(true) && reply["result"]?["card"] == .string(card.id), "\(reply)")
        #expect(world.card(card.id)?.draft?.text == typed, "the draft kept: \(String(describing: world.card(card.id)?.draft))")
        let drafted = { (page: Recorder) in page.events.contains { String(decoding: NodeWire.line($0), as: UTF8.self).contains("\"draft\":{") } }
        try #require(await eventually(timeout: 60) { drafted(loopback) && drafted(tailnet) }, "no delta with the draft")
        #expect(Self.holds(loopback.events, Self.token) && Self.holds(loopback.events, Self.password), "the loopback page's draft isn't whole")
        #expect(!Self.holds(tailnet.messages, Self.token) && !Self.holds(tailnet.messages, Self.password), "\(tailnet.messages)")
    }

    /// What the tailnet page sends reaches the hub as it sent it: a card's draft and a session's, secrets and all (only
    /// what it is sent is masked); a chat's subscribe alone loses its `since`. The hub is handed the mask.
    @Test func whatTheTailnetPageSendsReachesTheHubAsSent() throws {
        let hub = GateRecordingHandler()
        let screen = WebRequestScreen(hub, masking: PairingCodes())
        let page = Recorder()
        screen.opened(page, rights: WebAccess.rights)
        #expect(hub.transport is TailnetMask, "the hub was handed \(String(describing: hub.transport))")
        let typed = "Use \(Self.token) with \(Self.passwordLine)"
        let drafts = [
            NodeWire.message(NodeWire.Request(id: "1", kind: "draft", args: ["card": .string("c1"), "text": .string(typed), "version": .int(1)],
                                              action: UUID().uuidString.lowercased())),
            NodeWire.message(NodeWire.Request(id: "2", kind: "session.draft", args: ["session": .string("s1"), "text": .string(typed)],
                                              action: UUID().uuidString.lowercased())),
        ]
        for draft in drafts { screen.text(draft, on: page) }
        #expect(hub.handed == drafts.map { String(decoding: $0, as: UTF8.self) }, "\(hub.handed)")
        screen.text(NodeWire.message(NodeWire.Request(id: "3", kind: "subscribe", args: ["sub": .string("c"), "collection": .string("chat"),
                                                                                         "key": .string("s1"), "since": .int(4)])), on: page)
        let subscribe = try #require(hub.handed.last.flatMap { NodeWire.decode(NodeWire.Request.self, Data($0.utf8)) })
        #expect(subscribe.kind == "subscribe" && subscribe.args?["since"] == nil && subscribe.args?["key"] == .string("s1"), "\(subscribe)")
        // The loopback page's screen hands the hub the page's own transport, its chat resumed.
        let loopbackHub = GateRecordingHandler()
        let loopback = WebRequestScreen(loopbackHub)
        loopback.loopback = true
        loopback.opened(page, rights: WebAccess.rights)
        #expect(loopbackHub.transport === page)
    }

    // MARK: What passes whole, what can't pass

    /// The page's own token in its hello (`auth`), a reply's `re` and an image's bytes pass whole; the ids a page sends
    /// back pass unchanged; a card read in base64 parts is refused; a close's reason is masked; what isn't a JSON object
    /// isn't sent.
    @Test func whatThePageNeedsWholePassesWhole() throws {
        let inner = Recorder()
        let mask = TailnetMask(inner, codes: PairingCodes())
        // `hello`: everything masked but `auth`, a token-shaped string included.
        let hello = NodeWire.Value.object(["v": .int(1), "kind": .string("hello"), "node": .string("node \(Self.key)"),
                                           "auth": .object(["token": .string(Self.token), "rights": .array([.string("read")])])])
        let shown = try #require(TailnetMask.hello(NodeWire.message(hello), codes: PairingCodes()).flatMap { NodeWire.decode(NodeWire.Value.self, $0) })
        #expect(shown["auth"] == hello["auth"] && shown["node"]?.string?.contains(Self.key) == false, "\(shown)")

        // The ids a page holds and sends back.
        for id in [UUID().uuidString.lowercased(), UUID().uuidString, "local:pts/3", "tools:toolu_01AbCdEfGhIjKlMnOpQrStUv", "a1.0",
                   "3c9e1f20", String(repeating: "c41d7e09", count: 5), "lead:-work-p", "card-0f6c2c1e"] {
            #expect(TailnetMask.mask(.string(id), []) == .string(id), "\(id)")
        }

        // An image's bytes whole (base64 a mask would corrupt), the rest of the reply masked; `re` whole.
        let bytes = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 37) }).base64EncodedString() + "AIza" + String(repeating: "A", count: 35)
        _ = mask.ask(NodeWire.Request(id: Self.key, kind: "chat.image", args: [:]))
        mask.send(NodeWire.message(NodeWire.Value.object(["v": .int(1), "re": .string(Self.key), "ok": .bool(true),
                                                          "result": .object(["data": .string(bytes), "name": .string(Self.text)])])))
        let image = try #require(inner.messages.last)
        #expect(image["re"] == .string(Self.key) && image["result"]?["data"] == .string(bytes), "\(image)")
        #expect(image["result"]?["name"]?.string?.contains(Self.key) == false)

        // A card's part (its text in base64, at `result.part.data`), as the node replies to `questions` with `part`:
        // refused, never sent.
        let card = NodeWire.Value.object(["id": .string("c1"), "question": .object(["text": .string(Self.text)])])
        let part = try Requests.cardPart(card, id: "c1", part: 0, version: nil).get()
        let base64 = try #require(part.data)
        let partReply = NodeWire.message(NodeWire.Reply(re: "q1", typed: WireKinds.Questions.Result(part: part)))
        let sent = try #require(NodeWire.decode(NodeWire.Value.self, partReply))
        try #require(sent["result"]?["part"]?["data"] == .string(base64), "the node's own reply: \(sent)")
        _ = mask.ask(NodeWire.Request(id: "q1", kind: "questions", args: ["card": .string("c1"), "part": .int(0)]))
        mask.send(partReply)
        let refused = try #require(inner.messages.last)
        #expect(refused["re"] == .string("q1") && refused["ok"] == .bool(false) && refused["error"]?["code"] == .string("unsupported"), "\(refused)")
        #expect(!String(decoding: NodeWire.line(refused), as: UTF8.self).contains(base64))
        #expect(mask.pendingCount == 0)

        // What isn't an object isn't sent; a close's reason is masked.
        let before = inner.messages.count
        mask.send(Data("[\"\(Self.key)\"]".utf8))
        #expect(inner.messages.count == before)
        mask.close(code: "revoked", reason: "gone: \(Self.key)")
        #expect(inner.closes == ["revoked"] && inner.reasons.count == 1 && !inner.reasons[0].contains(Self.key), "\(inner.reasons)")
    }

    /// A chat's delta on its way when the page unsubscribed (the hub took the end after it was framed) can't be masked
    /// whole: it isn't sent; the next snapshot under the name is.
    @Test func anEndedChatsLateDeltaIsntSent() throws {
        let inner = Recorder()
        let mask = TailnetMask(inner, codes: PairingCodes())
        _ = mask.ask(NodeWire.Request(id: "1", kind: "subscribe", args: ["sub": .string("c"), "collection": .string("chat"), "key": .string("s")]))
        let half = String(Self.token.prefix(Self.token.count / 2))
        mask.send(NodeWire.message(NodeWire.Value.object(["v": .int(1), "kind": .string("snapshot"), "sub": .string("c"), "collection": .string("chat"),
                                                          "items": .array([.object(["id": .string("r"), "type": .string("reply"), "text": .string(half)])])])))
        _ = mask.ask(NodeWire.Request(id: "2", kind: "unsubscribe", args: ["sub": .string("c")]))
        let before = inner.messages.count
        mask.send(NodeWire.message(NodeWire.Value.object(["v": .int(1), "kind": .string("delta"), "sub": .string("c"),
                                                          "ops": .array([.object(["op": .string("text"), "id": .string("r"), "at": .int(half.utf16.count),
                                                                                  "append": .string(String(Self.token.dropFirst(half.count)))])])])))
        #expect(inner.messages.count == before, "\(inner.messages)")
        #expect(!Self.holds(inner.messages, String(Self.token.dropFirst(half.count))))
    }
}
