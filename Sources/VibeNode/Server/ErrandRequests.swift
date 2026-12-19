import Foundation
import VibeCore

/// The errand kinds (the errands design's slice 1, "The wire additions"): `errand.file`, `errand.status` and
/// `errand.cancel` (any process: the host's stamp inside is the authority; never a page), `errand.cards` (a private read:
/// a page that reads, or the socket's user's voice), `errand.draft` and `errand.draft.clear` (a page that drafts: in
/// memory only, told to nobody), and `errand.answer`, `errand.decline`, `errand.mute` (the user's voice, recorded in the
/// vault, with their own refusal check: `errandRefusal`, never `cardRefusal`). None of them is appended to
/// `Requests.accepted` (`Requests.record` skips them), so `status` shows no errand act. On the engine's queue.
extension Requests {
    /// The errand kinds, all of them: what `record` keeps out of `accepted`.
    public static let errandKinds: Set<String> = Set(KindSpec.all.map(\.name).filter { $0.hasPrefix("errand.") })
    /// The user's errand acts, on a card with its code.
    static let errandActs: Set<String> = ["errand.answer", "errand.decline", "errand.mute"]

    private func errandFailure(_ request: NodeWire.Request, _ code: NodeWire.Code, _ text: String) -> NodeWire.Reply {
        .init(re: request.id, error: .init(code, text))
    }

    private func answered(_ request: NodeWire.Request, _ answer: Errands.Answer) -> NodeWire.Reply {
        switch answer {
        case .result(let value): return .init(re: request.id, result: value)
        case .refused(let code, let why): return errandFailure(request, code, why)
        }
    }

    /// The errand kinds `act` hands here.
    func errandAct(_ request: NodeWire.Request, from facts: PeerFacts, reply: @escaping (NodeWire.Reply) -> Void) {
        guard let errands else { return reply(errandFailure(request, .off, Errands.offWords)) }
        switch request.kind {
        case "errand.file":
            // The filer's first question (`ErrandFiling.run`): whether errands are on, before it reads, stamps or writes
            // anything. Reads no file.
            if request.args?["gate"]?.bool == true { return reply(.init(re: request.id, result: .object(["on": .bool(errands.isOn)]))) }
            guard let id = request.args?["id"]?.string else { return reply(errandFailure(request, .badArgs, "errand.file needs id")) }
            errands.file(id: id, check: request.args?["check"]?.bool == true) { [weak self] in
                guard let self else { return }
                reply(self.answered(request, $0))
            }
        case "errand.status", "errand.cancel":
            errands.asker(request.kind == "errand.status" ? .status : .cancel, args: request.args) { [weak self] in
                guard let self else { return }
                reply(self.answered(request, $0))
            }
        case "errand.cards": reply(errandCards(request, errands: errands))
        case "errand.answer", "errand.decline", "errand.mute": errandUserAct(request, errands: errands, reply: reply)
        default: reply(errandFailure(request, .unknownKind, "this server doesn't take \(request.kind)"))
        }
    }

    /// `errand.cards`: the open errand cards as the user's clients see them (`userValue`), with `all` the closed of the
    /// last 7 days too; with `card` (a whole id) that one card alone, open or closed, which always fits a reply (the
    /// review's finding 9: `ErrandCardReplyTests` sizes the largest card). The list is bounded: past `listBytes`, a card
    /// stands as its stub (`ErrandCard.tooLargeStub`: its frame, none of the session's words, the command that shows it).
    /// Nothing while the gate is off.
    func errandCards(_ request: NodeWire.Request, errands: Errands) -> NodeWire.Reply {
        guard errands.isOn else { return .init(re: request.id, result: .object(["cards": .array([]), "on": .bool(false)])) }
        if let wanted = request.args?["card"]?.string {
            let found = errands.cards.card(wanted.lowercased()).map { [$0.userValue] } ?? []
            return .init(re: request.id, result: .object(["cards": .array(found), "on": .bool(true)]))
        }
        let all = request.args?["all"]?.bool == true
        var budget = Self.errandListBytes
        let shown: [NodeWire.Value] = (all ? errands.cards.all : errands.cards.open).reversed().map { card in
            let value = card.userValue
            let bytes = NodeWire.line(value).count
            if bytes <= budget {
                budget -= bytes
                return value
            }
            return ErrandCard.tooLargeStub(value, bytes: bytes) ?? .null
        }.reversed()
        return .init(re: request.id, result: .object(["cards": .array(shown), "on": .bool(true)]))
    }

    /// The most `errand.cards`' list carries of whole cards (the newest first; the rest as stubs): half the wire's line.
    static let errandListBytes = NodeWire.maxLine / 2

    /// Why a user's errand act can't go on (nil: it can): no such card (its whole id, resolved in `ErrandCards`, never
    /// `CardStore`), a code that isn't the card's, a closed card, a reply that doesn't fit, or one shaped like a secret
    /// not yet confirmed. Before the vault's record, as `cardRefusal` is for the lead's cards.
    func errandRefusal(_ request: NodeWire.Request) -> NodeWire.Reply? {
        guard let errands, errands.isOn else { return errandFailure(request, .off, Errands.offWords) }
        // Held (the keep untrusted), not restored, or a write's result unknown: nothing is settled now.
        if let refusal = errands.notTaking { return errandFailure(request, refusal.code, refusal.description) }
        guard let wanted = request.args?["card"]?.string else { return errandFailure(request, .badArgs, "\(request.kind) needs card") }
        // An act the committed state says happened (its reply lost): on to its record, whose retry (`errandRetry`) tells it
        // so only when the record is this request's kind, arguments and caller.
        // (A mute's never: whether a session is muted doesn't name the act, so a mute is judged as a new one.)
        if request.kind != "errand.mute", let action = request.action, errands.ledgerAck(kind: request.kind, card: wanted, act: action) != nil { return nil }
        guard let card = errands.cards.card(wanted) else {
            return errandFailure(request, .gone, "no errand card \(ConfigSeal.inert(wanted, limit: 80)) (it went, or the server restarted: list them again)")
        }
        // Not said in the log: a line naming the card would tell whoever reads the log that the user looked at it.
        guard request.args?["code"]?.string?.uppercased() == card.code else {
            return errandFailure(request, .voice, "code: the code typed isn't errand card \(card.id)'s")
        }
        guard request.kind == "errand.mute" || card.isOpen else {
            return errandFailure(request, .gone, "errand card \(card.id) is closed (\(card.state.rawValue)): it takes nothing more")
        }
        guard request.kind == "errand.answer" else { return nil }
        switch errandReply(request, card: card) {
        case .failure(let failure): return .init(re: request.id, error: failure)
        case .success(let answer):
            if case .text(let text) = answer, request.args?["confirmed"]?.bool != true, !SecretShapes.found(in: text).isEmpty {
                return errandFailure(request, .confirm, "This looks like a password or a key. Send it to session \(card.asker.name) anyway? (again with confirmed)")
            }
            return nil
        }
    }

    /// The reply `errand.answer` carries: an option's index (`choice`), text (`text`), or the card's draft (`draft`,
    /// the terminal's: the words the user drafted on a page, never typed as an argument).
    enum ErrandReply {
        case success(ErrandCard.Answer)
        case failure(NodeWire.Failure)
    }

    func errandReply(_ request: NodeWire.Request, card: ErrandCard) -> ErrandReply {
        let args = request.args ?? [:]
        let given = ["choice", "text", "draft"].filter { args[$0] != nil && args[$0] != .null }
        guard given.count == 1 else { return .failure(.init(.badArgs, "errand.answer takes one of choice, text or draft")) }
        guard let version = args["version"]?.int else { return .failure(.init(.badArgs, "errand.answer needs version")) }
        guard version == card.version else { return .failure(.init(.changed, "errand card \(card.id) is at version \(card.version), not \(version): read it again")) }
        let answer: ErrandCard.Answer
        if let index = args["choice"]?.int {
            answer = .choice(index)
        } else if let text = args["text"]?.string {
            answer = .text(text)
        } else if args["draft"]?.bool == true {
            guard let draft = card.draft, draft.version == card.version else { return .failure(.init(.badArgs, "errand card \(card.id) has no draft to send")) }
            // The bytes the terminal showed, and no others (the review's finding 4): the draft's revision and digest as
            // shown, which the vault's record of the act holds too (its arguments' digest). A draft changed since is
            // `changed`, here before the record, and again after it, before anything settles.
            guard let revision = args["draftRevision"]?.int, let digest = args["draftDigest"]?.string else {
                return .failure(.init(.badArgs, "errand.answer with draft names the draft it showed (draftRevision, draftDigest)"))
            }
            guard revision == draft.revision, digest == draft.digest else {
                return .failure(.init(.changed, "errand card \(card.id)'s draft changed since it was shown: read it again"))
            }
            if card.ask.answer == .choice {
                // The option picked, by its index; a label alone only when no other option is it (the second review, F4b).
                if let index = draft.choice ?? card.ask.options.indices.filter({ card.ask.options[$0] == draft.text }).first,
                   draft.choice != nil || card.ask.options.filter({ $0 == draft.text }).count == 1 {
                    answer = .choice(index)
                } else {
                    return .failure(.init(.badArgs, "errand card \(card.id)'s draft names no one option"))
                }
            } else {
                answer = .text(draft.text)
            }
        } else {
            return .failure(.init(.badArgs, "choice is an option's index, text is text, draft is true"))
        }
        if let why = ErrandAnswers.shapeRefusal(answer, card: card) { return .failure(.init(.badArgs, why)) }
        return .success(answer)
    }

    /// `errand.answer`, `errand.decline`, `errand.mute`, once recorded: settled through `ErrandAnswers.settle` alone.
    private func errandUserAct(_ request: NodeWire.Request, errands: Errands, reply: @escaping (NodeWire.Reply) -> Void) {
        // The gate again at this turn (the review's finding 5): `errandRefusal` judged it before the vault's record, and
        // the user may have lowered it since.
        guard errands.isOn else { return reply(errandFailure(request, .off, Errands.offWords)) }
        if let refusal = errands.notTaking { return reply(errandFailure(request, refusal.code, refusal.description)) }
        guard let action = request.action?.lowercased() else { return reply(errandFailure(request, .badArgs, "\(request.kind) needs an action id")) }
        guard let wanted = request.args?["card"]?.string, let card = errands.cards.card(wanted) else {
            return reply(errandFailure(request, .gone, "no errand card \(ConfigSeal.inert(request.args?["card"]?.string ?? "", limit: 80))"))
        }
        // An act id the keep already holds (taken or being taken) for another act: another kind, card or ending under the
        // same id is never taken (round five's item 1).
        guard !errands.tentative.holds(act: action) else {
            return reply(errandFailure(request, .refused, "that action id is another request's: send it with a new one"))
        }
        let by = request.action.flatMap { pageMarks[$0.lowercased()] }.map { _ in "a page" } ?? "the terminal"
        // Answered once the write carrying the act has landed (round 4's T2 and T4), with the fields a retry is told from
        // the committed state (`errandAck`).
        let done = { [weak self] (settled: Result<ErrandCard, ErrandAnswers.Refusal>) in
            guard let self else { return }
            switch settled {
            case .failure(let refusal): reply(self.errandFailure(request, refusal.code, refusal.description))
            case .success(let after): reply(Self.errandAck(request, (after.id, after.state, request.kind == "errand.mute")))
            }
        }
        switch request.kind {
        case "errand.answer":
            switch errandReply(request, card: card) {
            case .failure(let failure): reply(.init(re: request.id, error: failure))
            case .success(let answer):
                errands.answers.settle(id: card.id, version: card.version, outcome: .answer(answer), by: by, act: action, then: done)
            }
        case "errand.decline":
            errands.answers.settle(id: card.id, version: request.args?["version"]?.int ?? card.version, outcome: .decline, by: by, act: action, then: done)
        default:
            errands.mute(card: card.id, act: action, then: done)
        }
    }

    /// A retry of the user's errand act `action`: the vault's record says it was recorded before (round five's items 1
    /// and 2, the lead's ruling: no receipt and no reply cache answers it). At this turn, in this order: the gate, then the
    /// hold (a retry while off is told off, nothing more); the record must be this request's kind (the vault's lookup), its
    /// arguments and its caller (the terminal, or the same page by its token: `errandCaller`), else nothing is told and
    /// nothing done, in the same words for either; while its first request is still being done, that it is; an act the
    /// committed state says happened is told so (`Errands.ledgerAck`: a status's fields); otherwise it is done again as a
    /// new act would be, which takes an answer or a decline only while its card is open at its version (an act whose write
    /// was found not to have landed completes once), and mutes again. No time window: the keep, not the record's age,
    /// decides. On `queue`.
    func errandRetry(_ request: NodeWire.Request, action: String, from facts: PeerFacts, via: String?, reply: @escaping (NodeWire.Reply) -> Void) {
        let (client, kind, digest) = (actionRecord, request.kind, Self.argsDigest(request))
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let record = Result { try client.userAction(action, kind: kind) }
            guard let self else { return }
            self.queue.async {
                guard let errands = self.errands, errands.isOn else { return reply(self.errandFailure(request, .off, Errands.offWords)) }
                if let refusal = errands.notTaking { return reply(self.errandFailure(request, refusal.code, refusal.description)) }
                let recorded: LeadVaultV2.UserAction
                switch record {
                case .failure(let why):
                    self.say(about: kind, "\(kind) (action \(action)) was recorded already; its record can't be read (\(why)): its outcome isn't known")
                    return reply(self.errandFailure(request, .refused, Self.outcomeUnknown(action: action)))
                case .success(nil):
                    return reply(self.errandFailure(request, .refused, Self.outcomeUnknown(action: action)))
                case .success(let found?):
                    recorded = found
                }
                guard recorded.digest == digest, Self.errandCaller(recorded.via) == Self.errandCaller(via) else {
                    self.say(about: kind, "\(kind) (action \(action)) asked again with other arguments or from another caller than its record's: nothing given")
                    return reply(self.errandFailure(request, .refused, Self.otherArguments(action: action)))
                }
                if self.doing[action] != nil { return reply(self.errandFailure(request, .refused, Self.beingDoneNow(action: action))) }
                if let ack = errands.ledgerAck(kind: kind, card: request.args?["card"]?.string ?? "", act: action) {
                    self.say(about: kind, "\(kind) (action \(action)) asked again: told what the errands hold of it, not done again")
                    return reply(Self.errandAck(request, ack))
                }
                self.say(about: kind, "\(kind) (action \(action)) asked again and nothing the errands hold says it happened: done as a new act")
                guard let via else { return self.perform(request, action: action, from: facts, reply: reply) }
                self.pageMarks[action] = via
                self.perform(request, action: action, from: facts) { [weak self] answer in
                    self?.pageMarks[action] = nil
                    reply(answer)
                }
            }
        }
    }

    /// Who made an errand act, as its record's mark says: the terminal (no mark), or a page by its token's id and origin
    /// (`ActingPages.via`, before any passkey's line, which differs at each request).
    static func errandCaller(_ mark: String?) -> String {
        guard let mark else { return "the terminal" }
        return mark.components(separatedBy: "; passkey approved: ").first ?? mark
    }

    /// What an errand act is told (its first reply, and a retry's from the committed state): the card, how it stands, and
    /// whether it was a mute; never more.
    static func errandAck(_ request: NodeWire.Request, _ ack: (id: String, state: ErrandCard.State, muted: Bool)) -> NodeWire.Reply {
        .init(re: request.id, result: .object(["id": .string(ack.id), "state": .string(ack.state.rawValue), "muted": .bool(ack.muted)]))
    }

    /// A page's `errand.draft` or `errand.draft.clear` (`NodeLive` hands them here, never to `draft`): the user's unsent
    /// words on an open errand card, in memory; told to nobody. The reply's `applied` is the `errandCards` stream's `seq`.
    public func errandDraft(_ request: NodeWire.Request, reply: @escaping (NodeWire.Reply) -> Void) {
        guard let action = request.action?.lowercased(), UUID(uuidString: action) != nil else {
            return reply(errandFailure(request, .badArgs, "\(request.kind) needs an action id (a UUID)"))
        }
        guard let errands, errands.isOn else { return reply(errandFailure(request, .off, Errands.offWords)) }
        guard let id = request.args?["card"]?.string else { return reply(errandFailure(request, .badArgs, "\(request.kind) needs card")) }
        let text: String?
        if request.kind == "errand.draft" {
            guard let given = request.args?["text"]?.string else { return reply(errandFailure(request, .badArgs, "errand.draft needs text")) }
            text = given
        } else {
            text = nil
        }
        switch errands.draft(card: id, version: request.args?["version"]?.int, text: text, choice: request.args?["choice"]?.int, action: action) {
        case .failure(let refusal): reply(errandFailure(request, refusal.code, refusal.description))
        case .success:
            reply(.init(re: request.id, result: .object(["applied": .object([LiveHub.errandCollection: .int(liveSeq?(LiveHub.errandCollection) ?? 0)]),
                                                         "card": .string(id)])))
        }
    }
}

extension Errands {
    /// The node's errands joined to its server: the host's sessions and stamps, the vault's record, the engine's leads and
    /// its `tell` for an outcome, its clock for the sweeps. On `requests.queue`'s turn at the server's start.
    public static func attach(to requests: Requests, engine: LeadEngine, clock: NodeClock, note: @escaping (String) -> Void) -> Errands {
        let errands = Errands(queue: requests.queue, root: requests.root, nodeName: NodeMachine.current?.name ?? "this node", note: note)
        let link = requests.link
        errands.sessions = { link.sessions }
        let vault = link.vault
        errands.verify = { try vault.verifyErrand($0) }
        errands.currentFacts = { try vault.errandFacts(session: $0) }
        errands.vaultV2 = link.vaultV2
        errands.projectRoot = { [weak engine] project in engine?.leads.leads[project]?.root }
        errands.delivery = ErrandDelivery(sessions: { link.sessions }, post: { [weak engine] text, sender, id, session, startedAt, then in
            guard let engine else { return then(.notYet) }
            engine.tell(text, from: sender, session: session, startedAt: startedAt, messageID: id, then: then)
        })
        requests.errands = errands
        requests.errandSweep = clock.every(Self.sweepEvery) { [weak errands] in errands?.sweep() }
        return errands
    }

    /// How often the open cards' times are looked at.
    public static let sweepEvery = 5
}
