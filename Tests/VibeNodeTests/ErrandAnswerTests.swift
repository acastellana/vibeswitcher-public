import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// An errand card closes one way (`ErrandAnswers.settle`): once, across answer, decline, cancel, no-answer and expiry;
/// bound to its whole id and version; an answer fitting its shape; a closed card taking nothing; and nothing of the
/// lead's answer path (an option worded as an approval approves nothing). A terminal's reply is never an argument.
@Suite(.timeLimit(.minutes(5)))
struct ErrandAnswerTests {
    private let scratch = Scratch()

    @Test func theTerminalTakesNoAnswerAsAnArgument() throws {
        // `vibeswitcher errand answer ID`: the draft (no input), or standard input; any word after the id is refused.
        #expect(throws: ErrandAnswerInput.Refusal.self) { try ErrandAnswerInput.args(["local:errand:x", "my", "password"], standardInput: nil) }
        #expect(throws: ErrandAnswerInput.Refusal.self) { try ErrandAnswerInput.args(["local:errand:x", "--text=secret"], standardInput: nil) }
        #expect(throws: ErrandAnswerInput.Refusal.self) { try ErrandAnswerInput.args([], standardInput: nil) }
        let fromDraft = try ErrandAnswerInput.args(["local:errand:x"], standardInput: nil)
        #expect(fromDraft == .draft(card: "local:errand:x"))
        let fromInput = try ErrandAnswerInput.args(["local:errand:x"], standardInput: Data("Use the old name\n".utf8))
        #expect(fromInput == .text(card: "local:errand:x", text: "Use the old name"))
        let choice = try ErrandAnswerInput.args(["local:errand:x", "--choice", "2"], standardInput: nil)
        #expect(choice == .choice(card: "local:errand:x", index: 2), "an option's index is no secret")
    }

    @Test func theLeadsKindsAnswerGoneForAnErrandId() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        let card = try await world.filed(world.ask(asker), by: asker)
        for (kind, args) in [("answer", ["text": NodeWire.Value.string("Yes")]), ("answer.replace", ["text": .string("Yes")]), ("hold", [:])] {
            var all = args
            all["card"] = .string(card.id)
            all["code"] = .string(card.code)
            let reply = await world.socket(kind, all)
            #expect(reply?.error?.code == NodeWire.Code.gone.rawValue, "\(kind): \(String(describing: reply))")
        }
        let drafted = await world.pageDraft("draft", ["card": .string(card.id), "version": .int(1), "text": .string("Yes")])
        #expect(drafted?.error?.code == NodeWire.Code.gone.rawValue)
        // The engine's own answer path finds no such card either.
        let failure = Locked<String?>(nil)
        world.queue.async {
            world.engine.answer(card: card.id, text: "Yes", action: UUID().uuidString.lowercased()) { result in
                if case .failure(let why) = result { failure.value = "\(why)" } else { failure.value = "answered" }
            }
        }
        try #require(await eventually(timeout: 30) { failure.value != nil })
        #expect(failure.value != "answered", "LeadEngine.answer can't resolve an errand card: \(failure.value ?? "")")
        #expect(world.card(card.id)?.isOpen == true)
    }

    @Test func anApproveOptionApprovesNothing() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let lead = try await world.session(label: "Lead · repo")
        try await world.makeLead(lead)
        let asker = try await world.session()
        let commit = String(repeating: "c", count: 40)
        let option = LeadWorkflow.approval(of: commit)
        #expect(LeadVault.approvedCommit(in: option) == commit, "the lead's handler would read this option as an approval")
        let card = try await world.filed(world.ask(asker, question: "Feedback on commit \(commit)?", options: [option, "Not yet"]), by: asker)
        let answered = await world.answer(card, choice: 0)
        #expect(answered?.ok == true, "\(String(describing: answered))")
        #expect(world.card(card.id)?.state == .answered)
        let (vault, repo) = (world.host.book.vault(folder: world.host.root, as: { .app }), world.repo)
        for task in ["a-task", "", commit] {
            #expect(try await offPool { try vault.approved(root: repo, task: task, commit: commit) } == false, "no approval recorded for \(task)")
        }
        #expect(world.queue.sync { world.engine.cards.cards.values.contains { $0.kind == .approval } } == false, "no approval card")
        #expect(world.queue.sync { world.engine.leads.held.values.flatMap { $0 } }.isEmpty, "nothing told to a lead as the user's")
        // The reply went to the asker alone, from errand, framed as data.
        try await world.told()
        #expect(world.posted.value.map(\.session) == [asker.id])
        #expect(world.posted.value.first?.sender == .errand(card.id))
    }

    @Test func aTimeoutIsNoAnswer() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        let card = try await world.filed(world.ask(asker, proposal: .option(0), decideIn: 600), by: asker)
        world.advance(599)
        #expect(world.card(card.id)?.isOpen == true)
        world.advance(2)
        let closed = try #require(world.card(card.id))
        #expect(closed.state == .noAnswer)
        #expect(closed.answer == nil && closed.answeredBy == nil, "nobody's answer, never the proposal as the user's")
        let status = try await world.asker(.status, world.stamp(.status, errand: card.id, by: asker))
        #expect(status?.result?["state"]?.string == "no-answer")
        #expect(status?.result?["proposal"]?.string == "Yes", "the session's own proposal echoed")
        #expect(status?.result?["answer"] == nil)
        try await world.told()
        let told = try #require(world.posted.value.first)
        #expect(told.text.contains("Nobody answered") && told.text.contains("recorded as your decision, not the user's"))
        #expect(world.record(card.id).contains { $0.contains("\"by\":\"nobody\"") && $0.contains("no-answer") })
    }

    @Test func settleIsOnceAcrossEveryEnding() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        let outcomes: [ErrandAnswers.Outcome] = [.answer(.choice(1)), .decline, .cancel, .noAnswer, .expire]
        /// `listed` settled in one turn of the queue: the results, once each is in.
        func settled(_ id: String, _ listed: [ErrandAnswers.Outcome]) async throws -> [Result<ErrandCard, ErrandAnswers.Refusal>] {
            let results = Locked<[Int: Result<ErrandCard, ErrandAnswers.Refusal>]>([:])
            world.queue.sync {
                for (index, outcome) in listed.enumerated() {
                    world.errands.answers.settle(id: id, version: 1, outcome: outcome, by: "the terminal", act: "test-\(index)") { result in results.mutate { $0[index] = result } }
                }
            }
            try #require(await eventually(timeout: 30) { results.value.count == listed.count })
            return (0..<listed.count).map { results.value[$0]! }
        }
        for first in outcomes {
            let card = try await world.filed(world.ask(asker), by: asker)
            let results = try await settled(card.id, outcomes)
            let won = results.enumerated().filter { if case .success = $0.element { return true } else { return false } }.map(\.offset)
            #expect(won == [0], "only the first of every ending settles")
            // A later one in the same turn meets the first being kept (changed); one after it lands, a closed card (gone).
            for result in results.dropFirst() {
                switch result {
                case .failure(.changed), .failure(.gone): break
                default: Issue.record("a later ending settled: \(result)")
                }
            }
            #expect(try await settled(card.id, [.decline]).first.map { if case .failure(.gone) = $0 { true } else { false } } == true)
            // And once more in another order: the first one listed wins.
            let again = try await world.filed(world.ask(asker), by: asker)
            let reordered = [first] + outcomes.filter { $0 != first }
            let second = try await settled(again.id, reordered)
            #expect(second.filter { if case .success = $0 { return true } else { return false } }.count == 1)
            if case .success(let closed) = second[0] {
                let expected: ErrandCard.State = [.answer(.choice(1)): .answered, .decline: .declined, .cancel: .cancelled, .noAnswer: .noAnswer, .expire: .expired][first]!
                #expect(closed.state == expected)
            } else { Issue.record("\(first) didn't settle first") }
            // Room for the next round: the open cap is 3 a session.
        }
    }

    @Test func aLateAnswerAfterClosureIsGone() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        let card = try await world.filed(world.ask(asker), by: asker)
        let declined = await world.socket("errand.decline", ["card": .string(card.id), "code": .string(card.code), "version": .int(1)])
        #expect(declined?.ok == true, "\(String(describing: declined))")
        try await world.told()
        let told = world.posted.value.count
        let late = await world.answer(card, choice: 0)
        world.settled()
        #expect(late?.error?.code == NodeWire.Code.gone.rawValue, "\(String(describing: late))")
        #expect(world.card(card.id)?.state == .declined)
        #expect(world.posted.value.count == told, "nothing more delivered")
    }

    @Test func anAnswerToAnotherVersionIsChanged() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        let card = try await world.filed(world.ask(asker), by: asker)
        let other = await world.answer(card, choice: 0, version: 2)
        #expect(other?.error?.code == NodeWire.Code.changed.rawValue, "\(String(describing: other))")
        // A prefix of the id is no card.
        let prefix = await world.socket("errand.answer", ["card": .string(String(card.id.dropLast(4))), "code": .string(card.code), "version": .int(1), "choice": .int(0)])
        #expect(prefix?.error?.code == NodeWire.Code.gone.rawValue)
        let wrongCode = await world.answer(card, choice: 0, code: "ZZZZ")
        #expect(wrongCode?.error?.code == NodeWire.Code.voice.rawValue)
        #expect(world.card(card.id)?.isOpen == true)
    }

    @Test func anAnswerOutsideTheShapeIsRefused() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        let choice = try await world.filed(world.ask(asker), by: asker)
        for reply in [await world.answer(choice, choice: 2), await world.answer(choice, choice: -1), await world.answer(choice, text: "Yes")] {
            #expect(reply?.error?.code == NodeWire.Code.badArgs.rawValue, "\(String(describing: reply))")
        }
        let text = try await world.filed(world.ask(asker, answer: .text), by: asker)
        let tooLong = await world.answer(text, text: String(repeating: "a", count: ErrandAsk.textBytes + 1))
        #expect(tooLong?.error?.code == NodeWire.Code.badArgs.rawValue)
        #expect(await world.answer(text, choice: 0)?.error?.code == NodeWire.Code.badArgs.rawValue)
        #expect(world.card(choice.id)?.isOpen == true && world.card(text.id)?.isOpen == true)
    }

    @Test func aDraftingPageCantAnswer() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        let card = try await world.filed(world.ask(asker), by: asker)
        // A token that reads and drafts: errand.answer is the user's voice, refused to it before any handler.
        let page = Principal.page(WebAccess.rights, terminals: false)
        for kind in ["errand.answer", "errand.decline", "errand.mute"] {
            if case .refused(let code, _) = page.route(kind) { #expect(code == .voice) } else { Issue.record("\(kind) routed for a drafting page") }
        }
        #expect(page.route("errand.draft") == .draft)
        // An acting page's goes through the page's voice; the terminal's line is what a drafting page shows instead.
        #expect(Principal.page([.read, .draft, .act, .watch], terminals: false).route("errand.answer") == .pageVoice)
        #expect(world.card(card.id)?.isOpen == true)
    }

    @Test func aSecretShapedAnswerNeedsConfirming() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        let card = try await world.filed(world.ask(asker, answer: .text), by: asker)
        let secret = "ghp_" + String(repeating: "A1b2", count: 9)
        #expect(!SecretShapes.found(in: secret).isEmpty)
        let first = await world.answer(card, text: secret)
        #expect(first?.error?.code == NodeWire.Code.confirm.rawValue, "\(String(describing: first))")
        #expect(first?.error?.message.contains("This looks like a password or a key. Send it to session") == true)
        world.settled()
        #expect(world.card(card.id)?.isOpen == true && world.posted.value.isEmpty)
        let again = await world.answer(card, text: secret, confirmed: true)
        #expect(again?.ok == true)
        #expect(world.card(card.id)?.state == .answered)
    }

    /// The terminal's answer from a draft sends the bytes it showed and no others (the review's finding 4): by the draft's
    /// revision and digest, judged before the vault's record (the secret check on those bytes) and again after it, before
    /// anything settles. A draft changed meanwhile, to a secret even, is `changed` and settles nothing.
    @Test func aDraftAnswerIsBoundToTheDraftShown() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        let card = try await world.filed(world.ask(asker, options: [], answer: .text), by: asker)
        func draft(_ text: String) async throws -> ErrandCard.Draft {
            let reply = await world.pageDraft("errand.draft", ["card": .string(card.id), "version": .int(1), "text": .string(text)])
            #expect(reply?.ok == true, "\(String(describing: reply))")
            return try #require(world.card(card.id)?.draft)
        }
        let first = try await draft("Call it the reader")
        let second = try await draft("Call it the parser")
        #expect(second.revision == first.revision + 1)
        // A draft's revision and digest go to the user's clients with its text.
        let listed = await world.socket("errand.cards", ["card": .string(card.id)])
        #expect(listed?.result?["cards"]?.array?.first?["draft"]?["digest"]?.string == second.digest)
        #expect(listed?.result?["cards"]?.array?.first?["draft"]?["revision"]?.int == second.revision)
        // Without the draft it showed: refused. With an older one: changed.
        let bare = await world.socket("errand.answer", ["card": .string(card.id), "code": .string(card.code), "version": .int(1), "draft": .bool(true)])
        #expect(bare?.error?.code == NodeWire.Code.badArgs.rawValue, "no revision or digest: \(String(describing: bare))")
        let third = try await draft("Call it the scanner")
        let stale = await world.answer(card, draft: true, shown: second)
        #expect(stale?.error?.code == NodeWire.Code.changed.rawValue, "\(String(describing: stale))")
        // Replaced while the vault records the act (after the secret check): changed, nothing settled or told.
        let (queue, errands, memory) = (world.queue, world.errands, world.memory)
        let secret = "sk-ant-api03-" + String(repeating: "Q", count: 90)
        world.queue.sync {
            world.requests.actionRecord = LeadVaultV2Client { request in
                if case .recordUserAction = request {
                    queue.sync { _ = errands.draft(card: card.id, version: 1, text: secret, action: UUID().uuidString.lowercased()) }
                }
                return memory.answer(request)
            }
        }
        let raced = await world.answer(card, draft: true, shown: third)
        #expect(raced?.error?.code == NodeWire.Code.changed.rawValue, "\(String(describing: raced))")
        world.settled()
        #expect(world.card(card.id)?.isOpen == true && world.posted.value.isEmpty, "nothing settled, nothing told")
        world.queue.sync { world.requests.actionRecord = memory.client }
        // The draft as shown now: the secret is asked about first, then sent with confirmed, those bytes alone.
        let shownNow = try #require(world.card(card.id)?.draft)
        #expect(await world.answer(card, draft: true, shown: shownNow)?.error?.code == NodeWire.Code.confirm.rawValue)
        let sent = await world.answer(card, draft: true, shown: shownNow, confirmed: true)
        #expect(sent?.ok == true, "\(String(describing: sent))")
        #expect(world.card(card.id)?.answerText == secret)
    }

    /// A choice draft names its option by index, and no two options read alike (the second review, F4b): options the user
    /// can't tell apart are refused at filing; the terminal sends the index the page picked; a label alone stands only for
    /// the one option it is.
    @Test func aChoiceDraftSendsTheOptionPicked() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        for pair in [["Yes", "Yes"], ["Ship it", "ship it"], ["Ship it", "Ship  it"], ["Ship it", "Ship\u{2028}it"], ["Ship it", "Ｓｈｉｐ ｉｔ"], ["ﬁx", "fix"],
                     // Invisible characters: zero-width space, soft hyphen, zero-width joiner, the BOM, a bidi mark.
                     ["Yes", "Ye\u{200B}s"], ["Yes", "Ye\u{00AD}s"], ["Yes", "Y\u{200D}es"], ["Yes", "\u{FEFF}Yes"], ["Yes", "Yes\u{200E}"],
                     // Two the terminal prints alike (the third review's F4b): private-use characters, unassigned ones, a control.
                     ["Go \u{E000}", "Go \u{E001}"], ["Go \u{F8FF}", "Go \u{E123}"], ["Go \u{0378}", "Go \u{0379}"], ["Go \u{0001}", "Go \u{0002}"]] {
            let filed = try await world.file(world.ask(asker, options: pair), by: asker)
            #expect(filed?.error?.code == NodeWire.Code.badArgs.rawValue && filed?.error?.message.contains("read the same") == true, "\(pair): \(String(describing: filed))")
        }
        // Distinct options: the page's pick goes with its index, and the terminal sends that index.
        let card = try await world.filed(world.ask(asker, options: ["Keep it", "Rename it"]), by: asker)
        let picked = await world.pageDraft("errand.draft", ["card": .string(card.id), "version": .int(1), "text": .string("Rename it"), "choice": .int(1)])
        #expect(picked?.ok == true, "\(String(describing: picked))")
        #expect(world.card(card.id)?.draft?.choice == 1)
        // The terminal's draft line names the option's index beside its words, as the option list prints them.
        let printed = try #require(world.card(card.id)).userValue
        #expect(ErrandTerminal.lines(printed).contains("  your draft: option 1, \u{201C}Rename it\u{201D}"), "\(ErrandTerminal.lines(printed))")
        #expect(ErrandTerminal.lines(printed).contains("    1. \u{201C}Rename it\u{201D}"))
        let wrong = await world.pageDraft("errand.draft", ["card": .string(card.id), "version": .int(1), "text": .string("Rename it"), "choice": .int(0)])
        #expect(wrong?.error?.code == NodeWire.Code.badArgs.rawValue, "an index that isn't the text's option: \(String(describing: wrong))")
        #expect(await world.answer(card, draft: true)?.ok == true)
        #expect(world.card(card.id)?.answer == .choice(1))
        // A card whose options read alike (one kept from before this check): a label alone names no one option; the index does.
        let ask = world.ask(asker, options: ["Yes", "Yes"])
        let id = ErrandCard.newID()
        let alike = ErrandCard(id: id, code: NodeIds.code(card: id), request: ask.id, ask: ask,
                               asker: .init(session: asker.id.uuidString.lowercased(), startedAt: asker.startedAt.timeIntervalSince1970, role: .user,
                                            project: world.project, name: "Asker", place: "repo"), admittedAt: world.clock.value)
        world.queue.sync { world.errands.cards.put(alike) }
        _ = world.queue.sync { world.errands.draft(card: id, version: 1, text: "Yes", action: UUID().uuidString.lowercased()) }
        #expect(await world.answer(alike, draft: true)?.error?.code == NodeWire.Code.badArgs.rawValue, "a label two options read")
        _ = world.queue.sync { world.errands.draft(card: id, version: 1, text: "Yes", choice: 1, action: UUID().uuidString.lowercased()) }
        #expect(await world.answer(alike, draft: true)?.ok == true)
        #expect(world.card(id)?.answer == .choice(1), "the second, as picked")
    }
}

extension ErrandWorld {
    /// The record's lines about card `id`.
    func record(_ id: String) -> [String] { errands.record.lines().filter { $0.contains(id) } }
}
