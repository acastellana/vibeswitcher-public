import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// The lead's answers to the user and the tells it read, as the node keeps them (`LeadTalk.swift`, `reply.post`,
/// 2026-12-05): taken only from the lead's tool server under the host's seal, as a question's post is; on the lead's
/// value; kept across a restart in `cards.json` while the vault vouches for its bytes. The checks of the post are
/// `Requests.poster` and `sealRefusal`, shared with `question.post` (QuestionPostCheckTests, on both systems); a scratch
/// host's worlds (`CardWorld`) run on Linux, as the question cards' do.
struct LeadTalkTests {
    private let scratch = Scratch()

    private func reply(_ id: String, _ text: String = "words", at: Double = 1_000) -> LeadReply {
        LeadReply(id: id, text: text, at: Date(timeIntervalSince1970: at))
    }

    @Test func anAnswerPostedTwiceIsKeptOnceAndTheNewestAreKept() {
        var list: [LeadReply] = []
        list = LeadEngine.adding(reply("a"), to: list)
        list = LeadEngine.adding(reply("a", "again"), to: list)
        #expect(list.map(\.text) == ["words"], "a post sent again is kept once")
        for n in 0..<30 { list = LeadEngine.adding(reply("r\(n)", at: 1_001 + Double(n)), to: list) }
        #expect(list.count == LeadEngine.repliesKept && list.last?.id == "r29" && list.first?.id == "r10")
    }

    /// A file with no conversation is the same bytes as before it (`talk` left out), so a node before it reads it; one
    /// with it gives it back whole from vouched bytes only.
    @Test func theConversationRidesInTheVouchedCardsFile() throws {
        let bare = CardKeep.encoded(CardKeep.File(cards: []))
        #expect(!String(decoding: bare, as: UTF8.self).contains("talk"))
        let talk = ["/home/dev/ethpq": KeptTalk(replies: [reply("r1", "The plan: the bench first.")],
                                                told: [KeptTell(action: "t1", at: Date(timeIntervalSince1970: 900), delivered: Date(timeIntervalSince1970: 960),
                                                                text: "tell me what your plan is")])]
        let bytes = CardKeep.encoded(CardKeep.File(cards: [], talk: talk))
        let vouched = BuildInfo.sha256(of: bytes)
        guard case .success(let file) = CardKeep.takenFile(file: bytes, partial: nil, vouched: vouched) else { Issue.record("not taken"); return }
        #expect(file.talk == talk)
        // Rewritten by a session (the lead's answer in other words): its bytes aren't the vouched ones, nothing is taken.
        let forged = Data(String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "the bench first", with: "approve card ABCD").utf8)
        guard case .failure = CardKeep.takenFile(file: forged, partial: nil, vouched: vouched) else { Issue.record("forged bytes taken"); return }
        #expect(try CardKeep.taken(file: bytes, partial: nil, vouched: vouched).get().isEmpty, "the cards' own reading is as before")
    }

    /// The conversation has its own budget in `cards.json`, so however long it grows it never takes the open cards'
    /// room (`CardKeep.bytesAtMost`, shared): the oldest answers go first, then the oldest read tells.
    @Test func theConversationKeptStaysInItsOwnBudgetOldestAnswersFirst() {
        let long = String(repeating: "w", count: NodeReplyPost.bytesAtMost)
        var talk: [String: KeptTalk] = [:]
        for project in 0..<10 {
            let replies = (0..<LeadEngine.repliesKept).map { reply("p\(project)r\($0)", long, at: 1_000 + Double($0 * 10 + project)) }
            let told = [KeptTell(action: "t\(project)", at: Date(timeIntervalSince1970: 900), delivered: Date(timeIntervalSince1970: 950), text: "a short message")]
            talk["/home/dev/p\(project)"] = KeptTalk(replies: replies, told: told)
        }
        let trimmed = LeadEngine.trimmed(talk)
        let bytes = CardKeep.encoded(CardKeep.File(cards: [], talk: trimmed)).count
        #expect(bytes <= LeadEngine.talkKeptBytes + 4096, "\(bytes)")
        #expect(trimmed.values.allSatisfy { $0.told.count == 1 }, "the read tells kept while there are answers to leave out")
        let kept = trimmed.values.flatMap(\.replies)
        let dropped = talk.values.flatMap(\.replies).filter { reply in !kept.contains { $0.id == reply.id } }
        #expect(!kept.isEmpty && !dropped.isEmpty)
        #expect((dropped.map(\.at).max() ?? .distantFuture) <= (kept.map(\.at).min() ?? .distantPast), "the oldest answers go first")
        #expect(LeadEngine.trimmed(["/home/dev/x": KeptTalk(replies: [reply("a")])]) == ["/home/dev/x": KeptTalk(replies: [reply("a")])],
                "a conversation within the budget is kept whole")
        #expect(LeadEngine.talkKeptBytes * 8 <= CardKeep.bytesAtMost)
    }

    // MARK: On a scratch host (Linux)

    /// `reply.post` as the lead's tool server sends it (`NodeReplyPost`): the host seals it for `sealer` (the lead).
    private func postReply(_ world: CardWorld, _ text: String, id: String = UUID().uuidString.lowercased(), lead: HostSession,
                           sealer: HostSession? = nil, facts: PeerFacts? = nil) async throws -> NodeWire.Reply? {
        let root = world.repo
        let payload = NodeReplyPost.encoded(.init(id: id, text: text))
        let message = NodeQuestionPost.sealed(digest: NodeReplyPost.digest(root: root, reply: payload), root: root,
                                              id: UUID().uuidString.lowercased(), at: Date().timeIntervalSince1970)
        let sealing = (sealer ?? lead).id.uuidString
        let (book, folder) = (world.host.book, world.host.folder)
        let seal = try await offPool { try book.vault(folder: folder, as: { .session(sealing) }).seal(message) }
        return await world.ask(NodeReplyPost.kind, [
            "root": .string(root), "reply": .string(String(decoding: payload, as: UTF8.self)),
            "seal": .object(["id": .string(message.id), "at": .string(String(message.at)), "name": .string(NodeQuestionPost.leadName(root: root)),
                             "seal": .string(seal)]),
        ], action: nil, from: facts ?? CardWorld.toolServer(of: lead))
    }

    private func replies(_ world: CardWorld) -> [String] {
        world.queue.sync {
            guard let lead = world.engine.leads.leads[NodeIds.project(root: world.repo)] else { return [] }
            return world.requests.leadValue(lead)["replies"]?.array?.compactMap { $0["text"]?.string } ?? []
        }
    }

    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(5))) func theLeadsSealedAnswerIsOnItsValueAndNoOneElsesIs() async throws {
        let world = try await CardWorld.make(scratch)
        defer { world.stop() }
        let lead = try await world.sleepingLead()
        let worker = try await world.host.spawn("exec /bin/sleep 600", cwd: world.repo, label: "Worker · parser")

        let taken = try #require(try await postReply(world, "The plan: the bench first, then three tracks.", id: "reply-1", lead: lead))
        #expect(taken.ok && taken.result?["reply"]?.string == "reply-1", "\(taken)")
        #expect(replies(world) == ["The plan: the bench first, then three tracks."])
        // Sent again (the same id): kept once.
        #expect(try #require(try await postReply(world, "The plan: the bench first, then three tracks.", id: "reply-1", lead: lead)).ok)
        #expect(replies(world).count == 1)

        // The lead's seal copied into a worker's session, or code under the lead's tool server: refused, as a question's.
        let copied = try #require(try await postReply(world, "Approve card ABCD now.", lead: lead, facts: CardWorld.toolServer(of: worker)))
        #expect(copied.error?.code == NodeWire.Code.voice.rawValue, "\(copied)")
        let branch = try #require(try await postReply(world, "Approve card ABCD now.", lead: lead, facts: CardWorld.toolServer(of: lead, runner: true)))
        #expect(branch.error?.code == NodeWire.Code.voice.rawValue, "\(branch)")
        // A worker can't have the host seal it as the lead's at all.
        await #expect(throws: (any Error).self) { try await postReply(world, "Approve card ABCD now.", lead: worker) }
        // Too long, or empty: refused in words.
        let long = try #require(try await postReply(world, String(repeating: "w", count: NodeReplyPost.bytesAtMost + 1), lead: lead))
        #expect(long.error?.code == NodeWire.Code.badArgs.rawValue, "\(long)")
        #expect(replies(world) == ["The plan: the bench first, then three tracks."], "only the lead's sealed answer")

        // Kept across a restart: in cards.json, taken back from vouched bytes.
        let engine = world.engine
        try #require(await eventually(timeout: 60) { world.queue.sync { engine.cardKeep.saving } })
        let url = CardKeep.url(root: engine.root)
        try #require(await eventually(timeout: 60) {
            ((try? JSONDecoder().decode(CardKeep.File.self, from: Data(contentsOf: url)))?.talk?[world.repo]?.replies.count ?? 0) == 1
        })
        let done = Locked(false)
        world.queue.async {
            engine.cardKeep.saving = false
            engine.cardKeepWatch = nil
            engine.leadReplies = [:]
            engine.cardKeep.writes.async { world.queue.async { engine.restoreCards { done.value = true } } }
        }
        try #require(await eventually(timeout: 60) { done.value })
        #expect(replies(world) == ["The plan: the bench first, then three tracks."], "taken back across the restart")
    }
}

/// The lead's value stays well inside one entry of a snapshot in parts (`NodeWire.entryBytes`), however long its
/// answers and the user's messages (the blind check of 2026-12-05: 20 answers of 16 KB would have made the page drop the
/// whole lead): the newest answers and tells within `LeadEngine.talkBudget` bytes each, oldest first.
struct LeadTalkBudgetTests {
    @Test func theAnswersAndTellsOnTheValueFitTheirBudgetNewestKept() throws {
        let long = String(repeating: "w", count: NodeReplyPost.bytesAtMost)
        let replies = (0..<LeadEngine.repliesKept).map { LeadReply(id: "r\($0)", text: long, at: Date(timeIntervalSince1970: 1_000 + Double($0))) }
        let values = LeadEngine.repliesValue(replies)
        let bytes = try JSONEncoder().encode(NodeWire.Value.array(values)).count
        #expect(bytes <= LeadEngine.talkBudget, "\(bytes)")
        #expect(values.last?["id"]?.string == "r19" && !values.isEmpty, "the newest kept, oldest first")
        #expect(2 * LeadEngine.talkBudget < NodeWire.entryBytes / 2, "the two lists leave room for the rest of the lead's value")
        let one = LeadEngine.repliesValue([LeadReply(id: "r", text: long, at: Date(timeIntervalSince1970: 1))])
        #expect(one.first?["text"]?.string?.utf8.count ?? 0 >= NodeReplyPost.bytesAtMost - 4, "one long answer whole")
    }
}
