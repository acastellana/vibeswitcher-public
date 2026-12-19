import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// The open cards across a server restart or a switch (`CardKeep`, 2026-11-24): every kind written whole and read back
/// the same, taken back only while the vault keeps the digest of the very bytes (the file, or the partial one a crash
/// left between the vault and the rename), and nothing of a file the vault doesn't vouch for.
@Suite(.timeLimit(.minutes(5)))
struct CardKeepTests {
    private let scratch = Scratch()

    /// One open card of each kind but a plugin's, as the engine draws them: a question with a revision and a page's
    /// draft, an approval with its facts, held config, a base move.
    static func cards(root: String) -> [CardStore.Card] {
        var question = CardStore.Card(root: root, kind: .question, at: Date(timeIntervalSince1970: 1_790_000_000.25))
        var asked = LeadQuestion(text: "Name the parser?", options: ["Parser", "Reader"], priority: .blocking)
        asked.revisions = [.init(text: "Name it?", options: ["A"], note: "clearer", at: 1_790_000_001)]
        question.question = asked
        question.draft = .init(text: "Parser, and keep the old name as an alias", version: asked.version, at: Date(timeIntervalSince1970: 1_790_000_002.5),
                               action: UUID().uuidString.lowercased())
        var approval = CardStore.Card(root: root, kind: .approval)
        approval.question = LeadQuestion(text: "Merge it?", options: ["Approve " + String(repeating: "c", count: 40), "Not yet"])
        approval.approval = .init(commit: String(repeating: "c", count: 40), tasks: ["write-the-parser"], base: "main", files: ["Parser.swift"],
                                  diffstat: "1 file changed", subject: "Parser")
        var config = CardStore.Card(root: root, kind: .configHeld)
        config.config = ConfigHoldStore.Shown(items: [.init(name: ".claude/settings.json", changedAt: Date(timeIntervalSince1970: 1_790_000_003), size: 20,
                                                            hash: "0123456789ab", change: "env.A added", outside: true)],
                                              hashes: ["settings:.claude/settings.json": String(repeating: "d", count: 64)], baseBranch: "main",
                                              guarded: [.init(key: "test_command", value: "swift test", sinceAccept: "changed")])
        var base = CardStore.Card(root: root, kind: .baseMove)
        base.base = BaseMoveStore.Shown(branch: "main", from: String(repeating: "e", count: 40), fromIs: .recorded, to: String(repeating: "f", count: 40),
                                        commits: [.init(sha: String(repeating: "f", count: 40), subject: "moved")], reason: "not from a team session")
        return [question, approval, config, base]
    }

    @Test func everyKindReadsBackTheSame() throws {
        let file = CardKeep.File(cards: Self.cards(root: "/repo"))
        let bytes = CardKeep.encoded(file)
        let read = try JSONDecoder().decode(CardKeep.File.self, from: bytes)
        #expect(read == file)
        #expect(read.cards.map(\.code) == file.cards.map(\.code) && read.cards[0].question?.version == 2 && read.cards[0].draft != nil)
        #expect(CardKeep.encoded(read) == bytes, "the same bytes again: a look that changed nothing writes nothing")
    }

    /// A card's code isn't kept: it is its id's (a digest of it, which anyone who lists the cards can work out), made
    /// again as the file is read; a code written into the file is never taken.
    @Test func theFileKeepsNoCodeAndACodeInItIsNeverTaken() throws {
        let cards = Self.cards(root: "/repo")
        let bytes = CardKeep.encoded(.init(cards: cards))
        #expect(!String(decoding: bytes, as: UTF8.self).contains("\"code\""), "\(String(decoding: bytes, as: UTF8.self).prefix(300))")
        var object = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        var listed = try #require(object["cards"] as? [[String: Any]])
        listed[0]["code"] = "ZZZZ"
        object["cards"] = listed
        let read = try JSONDecoder().decode(CardKeep.File.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(read.cards[0].code == NodeIds.code(card: cards[0].id) && read.cards[0].code != "ZZZZ")
    }

    /// A restored card's right code from any sender but the user's terminal (here the lead's tool server, a session's
    /// process) is refused by the voice rule before the code is looked at: nothing answered.
    @Test(NodeTraits.linuxOnly) func aRestoredCardsCodeFromAnotherSenderAnswersNothing() async throws {
        let world = try await CardWorld.make(scratch)
        defer { world.stop() }
        let lead = try await world.sleepingLead()
        let card = try await world.asked("Approve the merge?", options: ["Yes", "No"], lead: lead).card
        let reply = try #require(await world.answer(card, "Yes", code: card.code, from: CardWorld.toolServer(of: lead)))
        #expect(reply.error?.code == NodeWire.Code.voice.rawValue, "\(reply)")
        #expect(world.card(card.id)?.isOpen == true)
    }

    @Test func onlyTheBytesTheVaultVouchesForAreTaken() throws {
        let cards = Self.cards(root: "/repo")
        let good = CardKeep.encoded(.init(cards: cards))
        let other = CardKeep.encoded(.init(cards: Array(cards.prefix(1))))
        let digest = BuildInfo.sha256(of: good)
        #expect(try CardKeep.taken(file: good, partial: nil, vouched: digest).get() == cards)
        // A crash between the vault and the rename: the partial file is the vouched one.
        #expect(try CardKeep.taken(file: other, partial: good, vouched: digest).get() == cards)
        #expect(CardKeep.taken(file: other, partial: nil, vouched: digest).failure?.description.contains("aren't the ones the vault keeps") == true)
        #expect(CardKeep.taken(file: good, partial: nil, vouched: nil).failure?.description.contains("keeps no digest") == true)
        #expect(try CardKeep.taken(file: nil, partial: nil, vouched: digest).get().isEmpty)
        // Vouched bytes of another format aren't read.
        let unknown = Data(#"{"format":2,"cards":[]}"#.utf8)
        #expect(CardKeep.taken(file: unknown, partial: nil, vouched: BuildInfo.sha256(of: unknown)).failure?.description.contains("format 1") == true)
    }

    @Test func theVaultKeepsOneDigestAndOnlyAHexOne() {
        var book: LeadVaultV2.Book? = nil
        let digest = String(repeating: "a", count: 64)
        #expect(LeadVaultV2.answer(.keptCards, from: .app, book: &book, on: true) == .cards(nil))
        #expect(LeadVaultV2.answer(.keepCards(digest: digest), from: .app, book: &book, on: true) == .ok)
        #expect(LeadVaultV2.answer(.keptCards, from: .app, book: &book, on: true) == .cards(digest))
        #expect(LeadVaultV2.answer(.keepCards(digest: "../" + String(repeating: "a", count: 61)), from: .app, book: &book, on: true)
            == .refused("A cards digest is 64 lower-case hex digits."))
        #expect(LeadVaultV2.answer(.keepCards(digest: String(repeating: "A", count: 64)), from: .app, book: &book, on: true) != .ok)
        #expect(LeadVaultV2.answer(.keptCards, from: .app, book: &book, on: true) == .cards(digest))
        // Only the server (the app's caller) sets it: a session can't vouch for a file it wrote.
        if case .refused = LeadVaultV2.answer(.keepCards(digest: String(repeating: "b", count: 64)), from: .session("x"), book: &book, on: true) {} else {
            Issue.record("a session set the cards digest")
        }
        #expect(LeadVaultV2.answer(.keepCards(digest: nil), from: .app, book: &book, on: true) == .ok)
        #expect(LeadVaultV2.answer(.keptCards, from: .app, book: &book, on: true) == .cards(nil))
    }

    /// Against an engine on a scratch host: the open cards written as they change (the vault keeping the file's digest),
    /// then, as a server after a restart finds them, taken back whole with the same ids, codes and draft; the approval's
    /// facts built again. A file rewritten after its digest was kept is taken back not at all.
    @Test(NodeTraits.linuxOnly) func theOpenCardsComeBackWholeFromAVouchedFile() async throws {
        let world = try await CardWorld.make(scratch)
        defer { world.stop() }
        let engine = world.engine
        try #require(await eventually(timeout: 60) { world.queue.sync { engine.cardKeep.saving } })
        let cards = Self.cards(root: world.repo)
        world.queue.sync { for card in cards { engine.cards.put(card) } }
        let url = CardKeep.url(root: engine.root)
        let written = { (try? JSONDecoder().decode(CardKeep.File.self, from: Data(contentsOf: url)))?.cards.map(\.id) ?? [] }
        try #require(await eventually(timeout: 60) { Set(written()) == Set(cards.map(\.id)) }, "\(written())")
        let kept = try #require(try world.world.link.vaultV2.keptCards())
        #expect(kept == BuildInfo.sha256(of: try Data(contentsOf: url)))
        var info = stat()
        #expect(stat(url.path, &info) == 0 && info.st_mode & 0o777 == 0o600)

        // As the next server: an empty store, the file taken back.
        await restore(engine, world, removing: cards)
        for card in cards {
            let back = try #require(world.card(card.id), "\(card.kind) not taken back")
            #expect(back.code == card.code && back.question == card.question && back.draft == card.draft && back.config == card.config
                    && back.base == card.base, "\(back)")
        }
        // The approval's facts are built again from git (this commit isn't in the repository: said on the card).
        #expect(await eventually(timeout: 60) { world.card(cards[1].id)?.approval?.problems.isEmpty == false }, "\(String(describing: world.card(cards[1].id)))")

        // A file rewritten under the kept digest (after every write the engine queued): nothing taken back.
        await restore(engine, world, removing: cards) {
            guard let bytes = try? Data(contentsOf: url) else { return }
            try? Data(String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "Name the parser?", with: "Approve it?").utf8).write(to: url)
        }
        #expect(world.queue.sync { engine.cards.list() }.isEmpty)
    }

    /// What a lead is told when the kept cards couldn't be taken back after a server restart (`tellCardsDropped`) is
    /// fixed words: no question, no file's text (the board's open questions, which any session can write, were listed
    /// in it before 2026-12-05). It says to ask again from the lead's own conversation, and not from board.json.
    @Test func theDroppedCardsNoticeIsFixedWordsNamingNoQuestion() {
        let text = LeadEngine.droppedText
        #expect(text.contains("ask_user") && text.contains("withdraw_question") && text.contains("from your own conversation"), "\(text)")
        #expect(text.contains("Don't take questions to ask from board.json"), "\(text)")
        #expect(!text.contains("“") && !text.contains("(id "), "\(text)")
    }

    /// Only an answer says what the vault keeps: a call that ends without one (the connection closed, no answer in time)
    /// is unknown, never a refusal.
    @Test func aKeptCardsCallWithoutAnAnswerIsUnknown() {
        let digest = String(repeating: "a", count: 64)
        #expect(LeadVaultV2Client { _ in .cards(digest) }.keptCardsOutcome() == .digest(digest))
        #expect(LeadVaultV2Client { _ in .cards(nil) }.keptCardsOutcome() == .digest(nil))
        #expect(LeadVaultV2Client { _ in .refused("not the server") }.keptCardsOutcome() == .refused("not the server"))
        #expect(LeadVaultV2Client { _ in .ok }.keptCardsOutcome() == .refused("The session host answered something else."))
        let closed = HostLink.Failure("The connection to the session host is closed.")
        #expect(LeadVaultV2Client { _ in throw closed }.keptCardsOutcome() == .unknown("The connection to the session host is closed."))
    }

    /// The user's Mac node at a switch, 2026-12-02: the new server's ask for the digest found the host's connection
    /// closed, and the file was written over with no cards. Against an engine on a scratch host whose vault can't be
    /// reached during the restore: the file and its cards stay, nothing is written, and once the vault answers (asked
    /// again at the engine's refresh) the open cards are back whole. A file the vault doesn't vouch for is still dropped.
    @Test(NodeTraits.linuxOnly) func aVaultThatCantBeReachedKeepsTheCardsUntilItAnswers() async throws {
        let world = try await CardWorld.make(scratch)
        defer { world.stop() }
        let engine = world.engine
        try #require(await eventually(timeout: 60) { world.queue.sync { engine.cardKeep.saving } })
        let cards = Self.cards(root: world.repo)
        world.queue.sync { for card in cards { engine.cards.put(card) } }
        let url = CardKeep.url(root: engine.root)
        let written = { (try? JSONDecoder().decode(CardKeep.File.self, from: Data(contentsOf: url)))?.cards.map(\.id) ?? [] }
        try #require(await eventually(timeout: 60) { Set(written()) == Set(cards.map(\.id)) }, "\(written())")

        // The next server's vault: the host's, its connection closed until `closed` is false.
        let (closed, asks, real) = (Locked(true), Locked(0), world.world.link.vaultV2)
        world.queue.sync {
            engine.cardKeep.vault = LeadVaultV2Client { request in
                if case .keptCards = request {
                    asks.mutate { $0 += 1 }
                    if closed.value { throw HostLink.Failure("The connection to the session host is closed.") }
                }
                return try real.ask(request)
            }
        }
        let done = startRestore(engine, world, removing: cards)
        // Asked once, and what came of it handled on the engine's queue (its turn after the ask's).
        try #require(await eventually(timeout: 60) { asks.value >= 1 })
        engine.cardKeep.writes.sync {}
        world.queue.sync {}
        #expect(!done.value, "the restore ended without the vault's answer")
        #expect(Set(written()) == Set(cards.map(\.id)), "the kept file was written over: \(written())")
        #expect(world.queue.sync { engine.cards.list() }.isEmpty)

        // The link is back: the refresh asks again, and the cards are taken back.
        closed.value = false
        try #require(await eventually(timeout: 60) {
            world.queue.sync { engine.refreshNow() }
            return done.value
        }, "asked \(asks.value) time(s)")
        for card in cards {
            let back = try #require(world.card(card.id), "\(card.kind) not taken back")
            #expect(back.code == card.code && back.question == card.question && back.draft == card.draft, "\(back)")
        }
        #expect(world.queue.sync { engine.cardKeep.saving })

        // The vault answers, and the file isn't the one it keeps the digest of: dropped, as before.
        await restore(engine, world, removing: cards) {
            guard let bytes = try? Data(contentsOf: url) else { return }
            try? Data(String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "Name the parser?", with: "Approve it?").utf8).write(to: url)
        }
        #expect(world.queue.sync { engine.cards.list() }.isEmpty)
        try #require(await eventually(timeout: 60) { written().isEmpty }, "\(written())")
    }

    /// The builds folder's own card (`config held --only`), closed because the whole card's accept took the folder, isn't
    /// in the file once the accept is answered: a server after a restart doesn't bring it back.
    @Test(NodeTraits.linuxOnly) func aCardClosedByTheWholeCardsAcceptDoesntComeBack() async throws {
        let world = try await CardWorld.make(scratch)
        defer { world.stop() }
        let engine = world.engine, home = world.host.home.path
        try #require(await eventually(timeout: 60) { world.queue.sync { engine.cardKeep.saving } })
        try await world.holdBuildsAndSettings()
        let whole = try await world.configHeld(home)
        let alone = try await world.configHeld(home, only: SwitchSeal.buildsName)
        let written = { (try? JSONDecoder().decode(CardKeep.File.self, from: Data(contentsOf: CardKeep.url(root: engine.root))))?.cards.map(\.id) ?? [] }
        try #require(await eventually(timeout: 60) { Set(written()) == [whole.id, alone.id] }, "\(written())")

        try await world.configAccept(whole)
        #expect(written().isEmpty, "\(written())")
        await restore(engine, world, removing: [whole, alone])
        #expect(world.card(alone.id) == nil, "\(String(describing: world.card(alone.id)))")
        #expect(try await world.nextStep().kind != .held)
    }

    /// The engine as a fresh server finds it: writes off, `removing` gone from memory, then (after every write already
    /// queued) `file`, then `restoreCards`, waited for.
    private func restore(_ engine: LeadEngine, _ world: CardWorld, removing: [CardStore.Card], file: (() -> Void)? = nil) async {
        let done = startRestore(engine, world, removing: removing, file: file)
        _ = await eventually(timeout: 60) { done.value }
    }

    /// `restore`, not waited for: true once `restoreCards` is done.
    private func startRestore(_ engine: LeadEngine, _ world: CardWorld, removing: [CardStore.Card], file: (() -> Void)? = nil) -> Locked<Bool> {
        let done = Locked(false)
        world.queue.async {
            engine.cardKeep.saving = false
            engine.cardKeepWatch = nil
            for card in removing { engine.cards.remove(card.id) }
            engine.cardKeep.writes.async {
                file?()
                world.queue.async { engine.restoreCards { done.value = true } }
            }
        }
        return done
    }
}
