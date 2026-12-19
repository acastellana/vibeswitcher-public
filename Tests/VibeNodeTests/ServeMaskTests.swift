import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// What a reader on the user's own tailnet devices is sent (`ServeReader`, the seamless design's slice 4, the
/// independent review's I6): every frame through both masks (`Redaction.secrets`, the live pairing codes) before it is
/// framed, secret and capability fields dropped, binary and opaque reads refused, and a frame nobody projected never
/// sent. On a recording transport behind the reader, with the real hub where a frame is the hub's: no socket.
struct ServeMaskTests {
    /// A token `Redaction` knows by its shape alone.
    static let secret = "ghp_" + "A1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q7r8"
    /// A pairing code's shape (16 bytes in base64url), which `Redaction` doesn't know: only the live codes' mask hides it.
    static let code = "Zq3vN8kP2xLw7RtY5mJc1A"

    @Test func theFixturesAreWhatTheMasksSee() {
        #expect(!Redaction.secrets(in: "a \(Self.secret) b").contains(Self.secret))
        #expect(Redaction.secrets(in: "a \(Self.code) b").contains(Self.code))
    }

    // MARK: Masked

    @Test func aSecretInADirectReadIsMasked() async throws {
        let world = ReaderWorld()
        world.store.send("s1", .object(["title": .string("deploy with \(Self.secret)"), "id": .string("s1")]))
        try await world.settled(1)
        world.subscribe(id: "1", sub: "a", collection: "sessions")
        let snapshot = try #require(world.client.events.first, "\(world.client.messages)")
        #expect(snapshot["kind"] == .string("snapshot"))
        let text = world.client.text
        #expect(!text.contains(Self.secret), "\(text)")
        #expect(text.contains("deploy with"), "\(text)")

        // A read's reply: a chat's older items (`chat.page`).
        #expect(world.reader.ask(.init(id: "2", kind: "chat.page", args: ["session": .string("s1"), "before": .string("i9")])) != nil)
        world.reader.send(NodeWire.message(NodeWire.Reply(re: "2", result: .object([
            "items": .array([.object(["id": .string("i1"), "type": .string("reply"), "text": .string("the key is \(Self.secret)"),
                                      "images": .array([])])]),
            "more": .bool(false)]))))
        let reply = try #require(world.client.messages.last)
        #expect(reply["re"] == .string("2") && reply["ok"] == .bool(true), "\(reply)")
        #expect(!world.client.text.contains(Self.secret), "\(world.client.text)")
        #expect(reply["result"]?["items"]?.array?.first?["text"]?.string?.hasPrefix("the key is ") == true, "\(reply)")
    }

    @Test func aSecretInAPushedUpdateIsMasked() async throws {
        let world = ReaderWorld()
        world.subscribe(id: "1", sub: "a", collection: "sessions")
        world.store.send("s1", .object(["title": .string("pushed \(Self.secret)")]))
        try await world.client.waitFor(events: 2)
        let delta = world.client.events[1]
        #expect(delta["kind"] == .string("delta") && delta["sub"] == .string("a"), "\(delta)")
        #expect(!world.client.text.contains(Self.secret), "\(world.client.text)")
        #expect(world.client.text.contains("pushed"), "\(world.client.text)")

        // A chat's pushed ops: an item added, and text appended to it.
        let chat = world.reader
        #expect(chat.ask(.init(id: "2", kind: "subscribe", args: ["sub": .string("c"), "collection": .string("chat"), "key": .string("s1")])) != nil)
        chat.send(NodeWire.message(NodeWire.Reply(re: "2", result: .object(["sub": .string("c"), "mode": .string("snapshot")]))))
        chat.send(NodeWire.message(NodeWire.chatSnapshot(sub: "c", key: "s1", epoch: "e", seq: 1, after: nil, more: false, items: [])))
        chat.send(NodeWire.message(NodeWire.chatDelta(sub: "c", prev: 1, seq: 2, at: ReaderWorld.fixed, ops: [
            .object(["op": .string("add"), "item": .object(["id": .string("i1"), "type": .string("reply"), "text": .string("added \(Self.secret)")])]),
        ])))
        #expect(world.client.messages.last?["kind"] == .string("delta"), "\(world.client.messages)")
        #expect(!world.client.text.contains(Self.secret), "\(world.client.text)")
    }

    /// A secret that reaches the reader across two appends to one item's text: masked on the item's whole text, so
    /// neither append carries the part of it the other doesn't.
    @Test func aSecretSplitAcrossChatAppendsIsMasked() throws {
        let world = ReaderWorld()
        let reader = world.reader
        #expect(reader.ask(.init(id: "1", kind: "subscribe", args: ["sub": .string("c"), "collection": .string("chat"), "key": .string("s1")])) != nil)
        // `API_KEY=` is masked from its name on, so the first append hides its part; the second's part, on its own,
        // looks like nothing.
        let start = "export API_KEY=s3cr3tPartOne"
        let rest = "s3cr3tPartTwo"
        reader.send(NodeWire.message(NodeWire.chatSnapshot(sub: "c", key: "s1", epoch: "e", seq: 1, after: nil, more: false, items: [
            .object(["id": .string("i1"), "type": .string("reply"), "text": .string("hi ")]),
        ])))
        reader.send(NodeWire.message(NodeWire.chatDelta(sub: "c", prev: 1, seq: 2, at: ReaderWorld.fixed, ops: [
            .object(["op": .string("text"), "id": .string("i1"), "at": .int(3), "append": .string(start)]),
        ])))
        reader.send(NodeWire.message(NodeWire.chatDelta(sub: "c", prev: 2, seq: 3, at: ReaderWorld.fixed, ops: [
            .object(["op": .string("text"), "id": .string("i1"), "at": .int(3 + start.utf16.count), "append": .string(rest + " done")]),
        ])))
        let text = world.client.text
        #expect(!text.contains("s3cr3tPart"), "\(text)")
        #expect(Redaction.secrets(in: rest + " done") == rest + " done", "the second append alone is masked: the test shows nothing")
        #expect(world.client.events.count == 3, "\(world.client.messages)")
        // What the page holds once it applies them: the item's text, masked whole.
        #expect(world.client.chatText("i1")?.hasSuffix(" done") == true, "\(String(describing: world.client.chatText("i1")))")
    }

    @Test func aLivePairingCodeIsMasked() async throws {
        let world = ReaderWorld()
        world.codes.made(Self.code, until: ReaderWorld.fixed.addingTimeInterval(120))
        world.store.send("s1", .object(["title": .string("open http://127.0.0.1:47830/ with \(Self.code)")]))
        try await world.settled(1)
        world.subscribe(id: "1", sub: "a", collection: "sessions")
        world.store.send("s2", .object(["title": .string("again \(Self.code)")]))
        try await world.client.waitFor(events: 2)
        #expect(!world.client.text.contains(Self.code), "\(world.client.text)")
        #expect(world.client.text.contains("again"), "\(world.client.text)")

        // `pair=` and what follows it, live or not.
        world.reader.send(NodeWire.message(NodeWire.Bye(reason: "see #pair=QQQQQQQQQQQQQQQQQQQQQQ", code: "stopping")))
        #expect(!world.client.text.contains("QQQQQQQQQQ"), "\(world.client.text)")
    }

    @Test func anErrorIsMasked() throws {
        let world = ReaderWorld()
        world.codes.made(Self.code, until: ReaderWorld.fixed.addingTimeInterval(120))
        #expect(world.reader.ask(.init(id: "1", kind: "chat.page", args: ["session": .string("s1"), "before": .string("x")])) != nil)
        world.reader.send(NodeWire.message(NodeWire.Reply(re: "1", error: .init(.gone, "no item \(Self.secret) near \(Self.code)"))))
        let reply = try #require(world.client.messages.last, "nothing sent")
        #expect(reply["ok"] == .bool(false) && reply["error"]?["code"] == .string("gone"), "\(reply)")
        #expect(!world.client.text.contains(Self.secret) && !world.client.text.contains(Self.code), "\(world.client.text)")

        // A refusal the reader makes itself, and a close's reason.
        #expect(world.reader.ask(.init(id: "x \(Self.secret)", kind: "send")) == nil)
        world.reader.close(code: "revoked", reason: "gone: \(Self.secret) \(Self.code)")
        #expect(!world.client.text.contains(Self.secret) && !world.client.text.contains(Self.code), "\(world.client.text)")
        #expect(!world.client.reasons.joined().contains(Self.secret) && !world.client.reasons.joined().contains(Self.code), "\(world.client.reasons)")
    }

    /// The pinned peer's card (`network.peer`, the two-node design's T2b): a reader is sent the card alone, each field
    /// the card's projection names, and every string of it through both masks, as the node's own rows are: a secret in
    /// a peer's session title, in a card's title and in a waiting question's first line, a live code in a project's
    /// name. This node's own half of the pinning (its pin line, what it needs, the trust file's words) isn't a reader's.
    @Test func aSecretInAPeersCardIsMasked() throws {
        let world = ReaderWorld()
        world.codes.made(Self.code, until: ReaderWorld.fixed.addingTimeInterval(120))
        #expect(world.reader.ask(.init(id: "p1", kind: "network.peer")) != nil, "\(world.client.messages)")
        world.reader.send(NodeWire.message(NodeWire.Reply(re: "p1", result: Self.peerResult(Self.secret))))
        let reply = try #require(world.client.messages.last, "nothing sent")
        #expect(reply["re"] == .string("p1") && reply["ok"] == .bool(true), "\(reply)")
        let text = world.client.text
        #expect(!text.contains(Self.secret) && !text.contains(Self.code), "\(text)")
        let result = try #require(reply["result"]?.object, "\(reply)")
        #expect(Set(result.keys) == ["peer", "peers"], "this node's own half isn't a reader's: \(result.keys)")
        for card in [result["peer"]] + (result["peers"]?.array ?? []).map(Optional.some) {
            let card = try #require(card?.object, "\(reply)")
            #expect(Set(card.keys) == Self.cardFields, "\(card.keys)")
            let session = try #require(card["sessions"]?.array?.first?.object)
            #expect(Set(session.keys) == ["id", "project", "title", "state", "question", "activity", "kind"], "\(session.keys)")
            #expect(session["title"]?.string?.hasPrefix("deploy with ") == true, "\(session)")
            #expect(session["question"]?.string?.hasPrefix("Use ") == true, "\(session)")
            #expect(card["cards"]?.array?.first?["title"]?.string?.hasPrefix("rotate ") == true, "\(card)")
            #expect(card["cards"]?.array?.first?.object.map { Set($0.keys) } == ["project", "title", "column"])
            #expect(card["projects"]?.array?.first?.object.map { Set($0.keys) } == ["id", "name", "folder", "lead", "team", "cards"])
            #expect(card["load"] == .object(["load1": .int(231), "load5": .int(187), "cores": .int(16), "memory": .int(38), "running": .int(2)]))
            #expect(card["node"] == .object(["system": .string("linux"), "commit": .string("8fbe8aed3c1f"), "started": .int(1_799_900_000)]))
        }
        #expect(!text.contains("never-a-readers"), "a field the projection doesn't name is dropped: \(text)")
    }

    /// A reader asks `network.peer` as a read and nothing more: a reload of the node's trust isn't a reader's.
    @Test func aReaderDoesNotReloadThePeersTrust() throws {
        let world = ReaderWorld()
        #expect(world.reader.ask(.init(id: "r1", kind: "network.peer", args: ["reload": .bool(true)])) == nil)
        let refused = try #require(world.client.messages.last, "no refusal")
        #expect(refused["re"] == .string("r1") && refused["ok"] == .bool(false), "\(refused)")
        let asked = try #require(world.reader.ask(.init(id: "r2", kind: "network.peer", args: ["reload": .bool(false), "other": .int(1)])))
        #expect(asked.args == [:], "a reader's read goes on with no arguments: \(String(describing: asked.args))")
    }

    /// The fields of a peer's card a reader is sent (`WireKinds.NetworkPeer.Peer`).
    static let cardFields: Set<String> = ["id", "name", "open", "reachable", "since", "note", "sessions", "cut", "projects", "projectsCut",
                                          "cards", "cardsCut", "load", "node"]

    /// A `network.peer` answer with `secret` in every text a peer's card carries, and fields no projection names.
    static func peerResult(_ secret: String, title: String = "deploy with") -> NodeWire.Value {
        let card = NodeWire.Value.object([
            "id": .string("nHOMEstable22CNTRL"), "name": .string("linuxhost.tail1234.ts.net"), "open": .string("https://linuxhost.tail1234.ts.net:47832/"),
            "reachable": .bool(true), "since": .int(1_799_990_000), "note": .string("linked; \(secret)"), "cut": .bool(false),
            "sessions": .array([.object([
                "id": .string("aaaa1001"), "project": .string("example-api"), "title": .string("\(title) \(secret)"), "state": .string("waiting"),
                "question": .string("Use \(secret) for staging?"), "activity": .int(1_799_999_800), "kind": .string("lead"),
                "never-a-readers": .string("x"),
            ])]),
            "projects": .array([.object([
                "id": .string("example-api"), "name": .string("example-api \(code)"), "folder": .string("dev/example-api \(secret)"),
                "lead": .string("running"), "team": .int(3), "cards": .int(4), "never-a-readers": .string("x"),
            ])]),
            "projectsCut": .bool(false),
            "cards": .array([.object(["project": .string("example-api"), "title": .string("rotate \(secret)"), "column": .string("running"),
                                      "never-a-readers": .string("x")])]),
            "cardsCut": .bool(false),
            "load": .object(["load1": .int(231), "load5": .int(187), "cores": .int(16), "memory": .int(38), "running": .int(2), "never-a-readers": .int(1)]),
            "node": .object(["system": .string("linux"), "commit": .string("8fbe8aed3c1f"), "started": .int(1_799_900_000), "never-a-readers": .int(1)]),
            "never-a-readers": .string("x"),
        ])
        return .object([
            "pin": .string("node \(String(repeating: "4f1c9a2e7b3d5a60", count: 4)) nMACstable11CNTRL devbox.tail1234.ts.net"),
            "compare": .string("compare: 4f1c"), "needs": .string("run this \(secret)"), "generation": .int(3), "trust": .string("bad \(secret)"),
            "peer": card, "peers": .array([card, card]), "never-a-readers": .string("x"),
        ])
    }

    // MARK: Dropped

    @Test func secretAndCapabilityFieldsAreDropped() throws {
        let world = ReaderWorld()
        let hello = NodeWire.Hello(node: "n", epoch: "e", server: .init(commit: "c", startedAt: "s", pid: 1),
                                   host: .init(startedAt: nil, notes: .object(["path": .string("/Users/x")]), pid: 2),
                                   kinds: ["send", "draft", "term.open", "subscribe"], peer: .init(voice: "user", why: nil), rule: "systemd",
                                   auth: .object(["token": .string("tok-123"), "rights": .array([.string("read")]),
                                                  "expiresAt": .string("2026-12-01T00:00:00.000Z")]),
                                   assets: "a1", plugins: .array([.object(["id": .string("p"), "title": .string("P"), "secret": .string("s")])]))
        world.reader.send(NodeWire.message(hello))
        let sent = try #require(world.client.messages.first, "no hello")
        #expect(sent["kind"] == .string("hello") && sent["auth"] == nil, "\(sent)")
        #expect(sent["kinds"] == .array(ServeReader.reads.filter { KindSpec.spec($0) != nil }.map(NodeWire.Value.string)), "\(sent)")
        #expect(sent["peer"]?["voice"] == .string("other"), "\(sent)")
        #expect(sent["host"]?["notes"] == nil && sent["plugins"] == .array([.object(["id": .string("p"), "title": .string("P")])]), "\(sent)")
        #expect(!world.client.text.contains("tok-123"))

        // Inside a value: a token, an acting secret, a pairing phrase, a passkey challenge, base64 bytes.
        #expect(world.reader.ask(.init(id: "1", kind: "subscribe", args: ["sub": .string("k"), "collection": .string("cards")])) != nil)
        world.reader.send(NodeWire.message(NodeWire.Snapshot(sub: "k", collection: "cards", epoch: "e", seq: 1, entries: [
            .init(id: "c1", value: .object(["question": .string("ok?"), "token": .string("tok-1"), "act": .string("act-1"),
                                            "phrase": .string("acorn amber anchor"), "challenge": .string("ch-1"), "seen": .string("seen-1"),
                                            "data": .string("iVBORw0KGgo="), "nested": .object(["pair": .string("p-1"), "keep": .bool(true)])])),
        ])))
        let value = try #require(world.client.events.last?["entries"]?.array?.first?["value"], "\(world.client.messages)")
        #expect(value == .object(["question": .string("ok?"), "nested": .object(["keep": .bool(true)])]), "\(value)")
    }

    // MARK: Opaque

    @Test func aBoardImageReadIsRefused() throws {
        let world = ReaderWorld()
        let asked = NodeWire.Request(id: "1", kind: "board.image", args: ["project": .string("/p"), "update": .string("u"), "index": .int(0)])
        #expect(world.reader.ask(asked) == nil)
        let reply = try #require(world.client.messages.last, "no refusal")
        #expect(reply["re"] == .string("1") && reply["ok"] == .bool(false) && reply["error"]?["code"] == .string("unsupported"), "\(reply)")
        // Its bytes, were they sent anyway, never reach the reader.
        world.reader.send(NodeWire.message(NodeWire.Reply(re: "1", result: .object(["mediaType": .string("image/png"), "bytes": .int(8), "offset": .int(0),
                                                                                    "data": .string("iVBORw0KGgo=")]))))
        #expect(!world.client.text.contains("iVBORw0KGgo="), "\(world.client.text)")
    }

    @Test func aChatImageReadAndACardsPartsAreRefused() throws {
        let world = ReaderWorld()
        #expect(world.reader.ask(.init(id: "1", kind: "chat.image", args: ["session": .string("s"), "image": .string("i")])) == nil)
        // `questions` with a part: the card's bytes in base64 (`CardRequests.cardPart`).
        #expect(world.reader.ask(.init(id: "2", kind: "questions", args: ["card": .string("c"), "part": .int(0)])) == nil)
        #expect(world.client.messages.map { $0["error"]?["code"] } == [.string("unsupported"), .string("unsupported")], "\(world.client.messages)")
        // A terminal's binary frame.
        #expect(!world.reader.send(binary: Data([1, 2, 3])))
    }

    @Test func aChatImageIsNotSent() throws {
        let world = ReaderWorld()
        #expect(world.reader.ask(.init(id: "1", kind: "subscribe", args: ["sub": .string("c"), "collection": .string("chat"), "key": .string("s1")])) != nil)
        let image = NodeWire.Value.object(["id": .string("img-1"), "mediaType": .string("image/png"), "bytes": .int(812)])
        world.reader.send(NodeWire.message(NodeWire.chatSnapshot(sub: "c", key: "s1", epoch: "e", seq: 1, after: nil, more: false, items: [
            .object(["id": .string("i1"), "type": .string("prompt"), "text": .string("look"), "steered": .bool(false), "fromLead": .bool(false),
                     "images": .array([image])]),
        ])))
        let item = try #require(world.client.events.last?["items"]?.array?.first, "\(world.client.messages)")
        #expect(item["images"] == .array([]), "\(item)")
        #expect(item["text"] == .string("look"))
        #expect(!world.client.text.contains("img-1"), "\(world.client.text)")
    }

    // MARK: Chats over time

    /// A page resumes its chat after a reconnect (`since`, the same epoch): the hub would send the ops since, appending
    /// text to items this reader never sent and so can't mask whole. The reader's chat subscribe goes to the hub without
    /// `since`: a snapshot, which seeds what later appends are masked on.
    @Test func aChatResumeIsASnapshotForAReader() async throws {
        let world = try ChatWorld()
        try world.append(ChatWorld.prompt("u1", "Why does it fail?"))
        try world.append(ChatWorld.reply("a1", "It reads"))
        let first = Recorder()
        try await world.subscribe(first, sub: "c1")
        let held = try #require(first.events[0]["seq"]?.int)
        world.queue.sync { world.hub.closed(first) }
        try world.replace(with: [ChatWorld.prompt("u1", "Why does it fail?"), ChatWorld.reply("a1", "It reads API_KEY=hunter2hunter2 now")])
        try #require(await eventually { world.queue.sync { world.stream?.items.last?.value["text"]?.string?.hasSuffix("now") == true } },
                     "the reply never grew")

        let client = Recorder()
        let reader = ServeReader(client, codes: PairingCodes())
        let asked = ChatWorld.subscribeRequest(sub: "c1", key: world.session,
                                               extra: ["since": .object(["epoch": .string(world.hub.epoch), "seq": .int(held)])])
        let forwarded = try #require(reader.ask(asked), "the subscribe was refused")
        #expect(forwarded.args?["since"] == nil, "\(String(describing: forwarded.args))")
        world.queue.sync { _ = world.hub.handle(forwarded, on: reader, rights: .read) }
        try await client.waitFor(events: 1)
        #expect(client.messages.first?["result"]?["mode"] == .string("snapshot"), "\(client.messages)")
        #expect(client.chatText("a1.0")?.hasPrefix("It reads API_KEY=") == true, "\(client.messages)")
        #expect(!client.text.contains("hunter2"), "\(client.text)")
    }

    /// The chat items a reader keeps to mask appends on are bounded, though the hub drops old items from its window
    /// with no `remove`.
    @Test func theChatItemsAReaderKeepsAreBounded() throws {
        let world = ReaderWorld()
        #expect(world.reader.ask(.init(id: "1", kind: "subscribe", args: ["sub": .string("c"), "collection": .string("chat"), "key": .string("s1")])) != nil)
        world.reader.send(NodeWire.message(NodeWire.chatSnapshot(sub: "c", key: "s1", epoch: "e", seq: 0, after: nil, more: false, items: [])))
        let count = ChatStream.mostItems + 100
        for index in 0..<count {
            world.reader.send(NodeWire.message(NodeWire.chatDelta(sub: "c", prev: index, seq: index + 1, at: ReaderWorld.fixed, ops: [
                .object(["op": .string("add"), "item": .object(["id": .string("i\(index)"), "type": .string("reply"), "text": .string("t\(index)")])]),
            ])))
        }
        #expect(world.client.events.count == count + 1)
        #expect(world.reader.held("c") <= ChatStream.mostItems, "\(world.reader.held("c"))")
        // The newest still takes its appends.
        world.reader.send(NodeWire.message(NodeWire.chatDelta(sub: "c", prev: count, seq: count + 1, at: ReaderWorld.fixed, ops: [
            .object(["op": .string("text"), "id": .string("i\(count - 1)"), "at": .int("t\(count - 1)".utf16.count), "append": .string("!")]),
        ])))
        #expect(world.client.events.count == count + 2, "the newest item's append was dropped")
    }

    /// A chat subscribe the hub never answers (unsubscribed, or subscribed again under its name, before it loaded)
    /// doesn't count against the reader's reads for the connection's life.
    @Test func aSubscribeTheHubNeverAnswersIsForgotten() throws {
        let world = ReaderWorld()
        for index in 0..<(ServeReader.pendingAtMost * 2) {
            let sub = NodeWire.Request(id: "s\(index)", kind: "subscribe", args: ["sub": .string("c"), "collection": .string("chat"), "key": .string("s\(index)")])
            #expect(world.reader.ask(sub) != nil, "subscribe \(index)")
            if index % 2 == 1 { #expect(world.reader.ask(.init(id: "u\(index)", kind: "unsubscribe", args: ["sub": .string("c")])) != nil) }
            world.reader.send(NodeWire.message(NodeWire.Reply(re: "u\(index)", result: .object([:]))))
        }
        #expect(world.reader.ask(.init(id: "page", kind: "chat.page", args: ["session": .string("s1"), "before": .string("x")])) != nil,
                "\(world.client.messages.last.map { "\($0)" } ?? "")")
    }

    // MARK: Allowlist

    /// Deny by default: a frame type with no projection, an event, a reply to nothing the reader asked, a stream it
    /// didn't subscribe to, and a collection outside its reads are never sent.
    @Test func aFrameNobodyProjectedIsRefused() throws {
        let world = ReaderWorld()
        let unprojected: [NodeWire.Value] = [
            .object(["v": .int(1), "kind": .string("paired"), "act": .string("act-secret"), "rights": .array([]), "kinds": .array([])]),
            .object(["v": .int(1), "kind": .string("passkey"), "op": .string("waiting"), "register": .string("r")]),
            .object(["v": .int(1), "kind": .string("a.kind.added.later"), "text": .string("anything")]),
            .object(["v": .int(1), "re": .string("never-asked"), "ok": .bool(true), "result": .object(["x": .int(1)])]),
            .object(["v": .int(1), "kind": .string("snapshot"), "sub": .string("never-subscribed"), "collection": .string("sessions"),
                     "epoch": .string("e"), "seq": .int(1), "entries": .array([])]),
            .object(["v": .int(1), "kind": .string("delta"), "sub": .string("never-subscribed"), "prev": .int(1), "seq": .int(2),
                     "at": .string("t"), "changes": .array([])]),
            .string("not an object"),
        ]
        for frame in unprojected { world.reader.send(NodeWire.message(frame)) }
        world.reader.send(Data("{not json".utf8))
        #expect(world.client.messages.isEmpty, "\(world.client.messages)")

        // Collections outside the reader's reads, and kinds outside them, are refused before the hub.
        for collection in ["errandCards", "shows"] {
            #expect(world.reader.ask(.init(id: collection, kind: "subscribe", args: ["sub": .string(collection), "collection": .string(collection)])) == nil)
        }
        for kind in ["send", "draft", "term.open", "web.revoke", "show.dismiss", "settings", "mail", "a.kind.added.later"] {
            #expect(world.reader.ask(.init(id: kind, kind: kind)) == nil, "\(kind)")
        }
        #expect(world.client.messages.allSatisfy { $0["ok"] == .bool(false) }, "\(world.client.messages)")
        // A snapshot of a collection it did subscribe to under another name is refused too.
        #expect(world.reader.ask(.init(id: "s", kind: "subscribe", args: ["sub": .string("a"), "collection": .string("sessions")])) != nil)
        let before = world.client.messages.count
        world.reader.send(NodeWire.message(NodeWire.Snapshot(sub: "a", collection: "errandCards", epoch: "e", seq: 1, entries: [])))
        #expect(world.client.messages.count == before, "\(world.client.messages)")
    }
}

/// A hub with one `sessions` stream, a reader's transport over a recorder, and the node's live codes.
struct ReaderWorld {
    static let fixed = Date(timeIntervalSince1970: 1_800_000_000.25)

    let queue = DispatchQueue(label: "engine")
    let hub: LiveHub
    let store = CountingChanges()
    let stream: LiveStream
    let codes = PairingCodes(now: { ReaderWorld.fixed })
    let client = Recorder()
    let reader: ServeReader

    init() {
        hub = LiveHub(queue: queue, epoch: "epoch-1", now: { ReaderWorld.fixed })
        stream = LiveStream(collection: "sessions", now: { ReaderWorld.fixed })
        reader = ServeReader(client, codes: codes)
        queue.sync { [hub, stream, store] in
            hub.add(collection: "sessions", stream)
            hub.follow(store.changes, into: stream) { $0 }
        }
    }

    func settled(_ seq: Int) async throws {
        try #require(await eventually { queue.sync { stream.seq } >= seq }, "the stream never reached \(seq)")
        queue.sync {}
    }

    /// A subscription the reader asks for, handed to the hub when the reader lets it go on.
    func subscribe(id: String, sub: String, collection: String) {
        let request = NodeWire.Request(id: id, kind: "subscribe", args: ["sub": .string(sub), "collection": .string(collection)])
        guard let forwarded = reader.ask(request) else { return }
        queue.sync { _ = hub.handle(forwarded, on: reader, rights: .read) }
    }
}

extension Recorder {
    /// Every message sent, as text.
    var text: String { messages.map { String(decoding: NodeWire.message($0), as: UTF8.self) }.joined(separator: "\n") }

    /// A chat item's text as a page holds it after every snapshot and delta sent: ops applied in order.
    func chatText(_ id: String) -> String? {
        var text: String?
        for event in events {
            for item in event["items"]?.array ?? [] where item["id"] == .string(id) { text = item["text"]?.string }
            for op in event["ops"]?.array ?? [] {
                switch op["op"]?.string {
                case "add", "set": if op["item"]?["id"] == .string(id) { text = op["item"]?["text"]?.string }
                case "text":
                    guard op["id"] == .string(id), let old = text, let at = op["at"]?.int, at == old.utf16.count,
                          let append = op["append"]?.string else { return nil }
                    text = old + append
                default: break
                }
            }
        }
        return text
    }
}
