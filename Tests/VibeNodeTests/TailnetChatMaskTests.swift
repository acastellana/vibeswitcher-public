import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// The tailnet page's chat (the gap list's B4, red first): a transcript holding a key, a token and a password reaches the
/// tailnet page masked and the loopback page whole, through `NodeLive`'s own screens. Fake secrets are assembled at
/// runtime (SecretShapeLintTests): no literal holds a whole one.
struct TailnetChatMaskTests {
    let scratch = Scratch()
    typealias Rig = TailnetPages

    /// A key, a token and a password, each of a shape `Redaction` knows, none real.
    static let key = "sk-" + "ant-" + "api03-" + "FAKEfakeFAKEfake0123456789"
    static let token = "ghp" + "_" + String(String(repeating: "AbCdEf0123", count: 4).prefix(36))
    static let password = "hunter2" + "-not-a-real-one"
    static let passwordLine = "PASSWORD=" + password
    static let secrets = [key, token, password]

    /// The three secrets in one text, as a transcript, a card or a board might hold them.
    static let text = "Use \(key) for the API, push with \(token), and the database wants \(passwordLine) today."

    @Test func theFakeSecretsAreSecretsToRedaction() {
        let masked = Redaction.secrets(in: Self.text)
        for secret in Self.secrets { #expect(!masked.contains(secret), "\(secret) isn't masked: \(masked)") }
        #expect(masked.contains("for the API") && masked.contains("today."), "\(masked)")
    }

    /// Whether `messages` hold `secret` anywhere (a string, a key).
    static func holds(_ messages: [NodeWire.Value], _ secret: String) -> Bool {
        messages.contains { String(decoding: NodeWire.line($0), as: UTF8.self).contains(secret) }
    }

    // MARK: Chats: the red test

    /// A transcript holding a key, a token and a password: the tailnet page's chat has none of them, its items masked
    /// where they stood (the rest of the text kept); the loopback page's has all three. A reply that grows with a token
    /// split across two appends is masked whole on the tailnet page, never sent a piece at a time.
    @Test func aTranscriptsKeyTokenAndPasswordReachTheTailnetPageMaskedAndTheLoopbackPageWhole() async throws {
        let rig = try await Rig.make(scratch)
        defer { rig.stop() }
        try rig.append(ChatWorld.prompt("u1", "The database wants \(Self.passwordLine), log in"),
                       ChatWorld.toolUse("a1", id: "t1", command: "git push https://example.invalid/r.git # \(Self.token)"),
                       ChatWorld.reply("a2", "Set ANTHROPIC_API_KEY to \(Self.key) and go"))
        try await rig.subscribe("chat", sub: "c1", key: rig.session)
        try #require(await eventually(timeout: 60) { !rig.frames("c1", on: rig.loopback).isEmpty && !rig.frames("c1", on: rig.tailnet).isEmpty })
        let whole = rig.frames("c1", on: rig.loopback), masked = rig.frames("c1", on: rig.tailnet)
        for secret in Self.secrets {
            #expect(Self.holds(whole, secret), "the loopback page's chat lacks \(secret): \(whole)")
            #expect(!Self.holds(masked, secret), "the tailnet page's chat holds \(secret): \(masked)")
        }
        let items = try #require(masked.first?["items"]?.array)
        #expect(items.map { $0["id"] } == (whole.first?["items"]?.array ?? []).map { $0["id"] }, "the same items, ids whole")
        #expect(items.contains { $0["text"]?.string?.contains("log in") == true && $0["text"]?.string?.contains(Redaction.mask) == true }, "\(items)")

        // A reply that grows, the token's two halves in two appends: the loopback page is sent the second half as a
        // `text` op; the tailnet page never holds the whole token, and what it holds after its ops ends masked.
        let half = String(Self.token.prefix(Self.token.count / 2))
        let lines = [ChatWorld.prompt("u1", "The database wants \(Self.passwordLine), log in"),
                     ChatWorld.toolUse("a1", id: "t1", command: "git push https://example.invalid/r.git # \(Self.token)"),
                     ChatWorld.reply("a2", "Set ANTHROPIC_API_KEY to \(Self.key) and go")]
        try rig.append(ChatWorld.reply("a3", "Next: \(half)"))
        try #require(await eventually(timeout: 60) { rig.frames("c1", on: rig.tailnet).count >= 2 && rig.frames("c1", on: rig.loopback).count >= 2 })
        try rig.replace(with: lines + [ChatWorld.reply("a3", "Next: \(Self.token) is the one")])
        try #require(await eventually(timeout: 60) { rig.frames("c1", on: rig.tailnet).count >= 3 && rig.frames("c1", on: rig.loopback).count >= 3 })
        let loopbackOps = rig.frames("c1", on: rig.loopback)[2]["ops"]?.array ?? []
        #expect(loopbackOps.contains { $0["op"] == .string("text") }, "the loopback page is sent an append: \(loopbackOps)")
        var held = items
        for delta in rig.frames("c1", on: rig.tailnet).dropFirst() { ChatWorld.apply(delta, to: &held) }
        let last = try #require(held.last?["text"]?.string)
        #expect(!Self.holds(rig.frames("c1", on: rig.tailnet), Self.token) && !last.contains(Self.token), "\(rig.frames("c1", on: rig.tailnet))")
        #expect(last.hasPrefix("Next: ") && last.hasSuffix(" is the one") && last.contains(Redaction.mask), "\(last)")
    }
}

/// `NodeLive` as the user's node wires it (its loopback screen and its tailnet screen), over an errand world (cards,
/// boards, leads, errand cards, shows), with a chat store on its hub: a page on each screen.
final class TailnetPages: @unchecked Sendable {
    let world: ErrandWorld
    let live: NodeLive
    let sessions = Changes<Session>()
    let chats: ChatStore
    let transcript: URL
    let session = "local:pts/3"
    let loopback = Recorder()
    let tailnet = Recorder()
    private let counter = Locked(0)

    init(_ world: ErrandWorld, home: URL) throws {
        self.world = world
        let clock = NodeClock(queue: world.queue, now: { 0 }, schedule: { _, _ in {} })
        let unreachable: Tailnet.Finder = { .failure(WebTokens.Refusal("no tailnet in this test")) }
        world.requests.shows = Shows(queue: world.link.queue, root: world.host.root, note: { _ in })
        live = NodeLive(requests: world.requests, sessions: nil, engine: world.engine, clock: clock, port: 0,
                        tailnet: .init(find: unreachable, admitPeer: { _ in false }))
        transcript = home.appendingPathComponent(".claude/projects/-work-p/0f6c2c1e-8a5b-4c1d-9e0f-2b7a6d5c4e3f.jsonl")
        try FileManager.default.createDirectory(at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: transcript)
        chats = ChatStore(queue: world.queue, home: home.path, sessions: sessions, date: { LiveWorld.fixed })
        let (live, chats) = (live, chats)
        world.queue.sync {
            live.start()
            live.hub.chats = chats
        }
        var made = LiveWorld.session("pts/3")
        made.transcriptPath = transcript.path
        sessions.send(session, made)
        live.screen.opened(loopback, rights: WebAccess.rights)
        live.tailnetScreen.opened(tailnet, rights: WebAccess.rights)
    }

    static func make(_ scratch: Scratch) async throws -> TailnetPages {
        try TailnetPages(try await ErrandWorld.make(scratch), home: scratch.url("chat-home"))
    }

    func stop() { world.stop() }

    /// The transcript replaced by a new file with `lines` (renamed into place: read again from its start).
    func replace(with lines: [String]) throws {
        let next = transcript.deletingLastPathComponent().appendingPathComponent(".next")
        try Data(lines.map { $0 + "\n" }.joined().utf8).write(to: next)
        _ = try FileManager.default.replaceItemAt(transcript, withItemAt: next)
    }

    func append(_ lines: String...) throws {
        let handle = try FileHandle(forWritingTo: transcript)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(lines.map { $0 + "\n" }.joined().utf8))
    }

    /// `kind` with `args` from `page`, through its screen: the request's id.
    @discardableResult
    func send(_ kind: String, _ args: [String: NodeWire.Value] = [:], on page: Recorder, action: String? = nil) -> String {
        var next = 0
        counter.mutate { $0 += 1; next = $0 }
        let id = "r\(next)"
        let screen = page === loopback ? live.screen : live.tailnetScreen
        screen.text(NodeWire.message(NodeWire.Request(id: id, kind: kind, args: args, action: action)), on: page)
        return id
    }

    /// The reply to `id` on `page`, once it came.
    func reply(_ id: String, on page: Recorder) async throws -> NodeWire.Value {
        try #require(await eventually(timeout: 60) { page.messages.contains { $0["re"]?.string == id } }, "no reply to \(id): \(page.messages)")
        return try #require(page.messages.first { $0["re"]?.string == id })
    }

    /// Both pages subscribed to `collection` under `sub` (`key`: a chat's session), each subscription answered.
    func subscribe(_ collection: String, sub: String, key: String? = nil) async throws {
        var args: [String: NodeWire.Value] = ["sub": .string(sub), "collection": .string(collection)]
        if let key { args["key"] = .string(key) }
        for page in [loopback, tailnet] {
            let reply = try await reply(send("subscribe", args, on: page), on: page)
            try #require(reply["ok"] == .bool(true), "\(collection): \(reply)")
        }
    }

    /// What `page` was sent for subscription `sub`: its snapshots and deltas.
    func frames(_ sub: String, on page: Recorder) -> [NodeWire.Value] {
        page.events.filter { $0["sub"]?.string == sub }
    }
}
