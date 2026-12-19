import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// The errands' keep and record hold no draft; a keep file whose bytes the vault doesn't vouch for is dropped, so a
/// process of the user's that writes it plants no card and resets no count; after a host restart (the vault started
/// over) nothing comes back.
@Suite(.timeLimit(.minutes(5)))
struct ErrandKeepTests {
    private let scratch = Scratch()
    static let drafted = "DRAFT-kept-in-memory-only"

    @Test func theKeepAndTheRecordHoldNoDraft() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        let card = try await world.filed(world.ask(asker, answer: .text), by: asker)
        let other = try await world.filed(world.ask(asker, answer: .text), by: asker)
        #expect(await world.pageDraft("errand.draft", ["card": .string(card.id), "version": .int(1), "text": .string("words sent from the terminal")])?.ok == true)
        #expect(await world.pageDraft("errand.draft", ["card": .string(other.id), "version": .int(1), "text": .string(Self.drafted)])?.ok == true)
        #expect(await world.answer(card, draft: true)?.ok == true, "the terminal took the draft")
        world.errands.flushKeep()
        _ = world.errands.record.lines()
        // The open card's draft is in memory, and in no file under the node's root.
        #expect(world.card(other.id)?.draft?.text == Self.drafted)
        let root = URL(fileURLWithPath: world.host.root.path)
        let files = (FileManager.default.enumerator(atPath: root.path)?.allObjects as? [String]) ?? []
        #expect(files.contains { $0.hasSuffix("errand-cards.json") } && files.contains { $0.hasSuffix("errand-record.jsonl") })
        for file in files {
            guard let data = PluginDesk.bounded(root.appendingPathComponent(file), limit: 8 * 1024 * 1024) else { continue }
            #expect(!String(decoding: data, as: UTF8.self).contains(Self.drafted), "\(file) holds the draft")
        }
        let kept = String(decoding: try Data(contentsOf: ErrandKeep.url(root: world.host.root)), as: UTF8.self)
        #expect(kept.contains(other.id) && !kept.contains("draft"), "the open card is kept, without its draft")
        let record = world.errands.record.lines().joined(separator: "\n")
        #expect(!record.contains("draft"), "the record names no draft")
        #expect(world.record(other.id).allSatisfy { !$0.contains(Self.drafted) }, "the open card's draft is in no record line")
    }

    @Test func aPlantedCardIsDropped() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        _ = try await world.filed(world.ask(asker), by: asker)
        world.errands.flushKeep()
        // A process of the user's writes a card of its own into the file.
        let url = ErrandKeep.url(root: world.host.root)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        var file = try decoder.decode(ErrandKeep.File.self, from: Data(contentsOf: url))
        var planted = file.cards[0]
        planted.id = "local:errand:\(UUID().uuidString.lowercased())"
        planted.ask = planted.ask.replacingOccurrences(of: "Ship the parser now?", with: "Type your password")
        file.cards.append(planted)
        try ErrandKeep.encoded(file).write(to: url)
        let next = try await restarted(world)
        #expect(world.queue.sync { next.cards.all.isEmpty }, "nothing taken back of a file the vault doesn't vouch for")
        #expect(world.queue.sync { next.cards.card(planted.id) } == nil)
    }

    @Test func aRewrittenCountIsDropped() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        for _ in 0..<3 {
            let card = try await world.filed(world.ask(asker), by: asker)
            _ = try await world.asker(.cancel, world.stamp(.cancel, errand: card.id, by: asker))
        }
        world.errands.flushKeep()
        let url = ErrandKeep.url(root: world.host.root)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        var file = try decoder.decode(ErrandKeep.File.self, from: Data(contentsOf: url))
        #expect(file.admitted.count == 3)
        file.admitted = []
        try ErrandKeep.encoded(file).write(to: url)
        let next = try await restarted(world)
        // Dropped whole: no count taken back from the rewritten file (and none planted either way).
        #expect(world.queue.sync { next.admission.admitted.isEmpty })
        // Unchanged, the same file comes back: the counts are the vault's to vouch for.
        let second = Scratch()
        let unchanged = try await ErrandWorld.make(second)
        defer { unchanged.stop() }
        let s = try await unchanged.session()
        for _ in 0..<2 { _ = try await unchanged.filed(unchanged.ask(s), by: s) }
        unchanged.errands.flushKeep()
        let back = try await restarted(unchanged)
        #expect(unchanged.queue.sync { back.admission.admitted.count } == 2)
    }

    @Test func aHostRestartTakesNothingBack() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        _ = try await world.filed(world.ask(asker), by: asker)
        world.errands.flushKeep()
        world.memory.restart()
        _ = try world.memory.client.setErrands(level: "text")
        let next = try await restarted(world)
        #expect(world.queue.sync { next.cards.all.isEmpty && next.admission.admitted.isEmpty }, "the vault started over: the file is no one's")
    }

    /// `ask` filed by `asker` straight to `errands` (another server than the world's requests'): its answer.
    private func file(_ ask: ErrandAsk, by asker: HostSession, to errands: Errands, in world: ErrandWorld) async throws -> Errands.Answer {
        try world.write(ask.encoded(), id: ask.id, by: asker)
        let answer = Locked<Errands.Answer?>(nil)
        world.queue.async { errands.file(id: ask.id, check: false) { answer.value = $0 } }
        try #require(await eventually(timeout: 30) { answer.value != nil })
        return try #require(answer.value)
    }

    /// A keep the vault vouches for that is missing, changed outside the node, or doesn't read holds errands at the next
    /// server's start (the slice's review, finding 7): no card is taken back, nothing is reset to zero, every admission is
    /// refused in plain words, the asker's status is `gone`; the vault records it, and it is said as a problem. Only the
    /// node's host restart ends it (slice 1 has no re-arm). A keep of another format holds them too, said plainly.
    @Test func anUntrustedKeepHoldsErrands() async throws {
        for damage in ["missing", "changed", "unreadable", "another format"] {
            let scratch = Scratch()
            let world = try await ErrandWorld.make(scratch)
            defer { world.stop() }
            let asker = try await world.session()
            let card = try await world.filed(world.ask(asker), by: asker)
            world.errands.flushKeep()
            let url = ErrandKeep.url(root: world.host.root)
            switch damage {
            case "missing":
                unlink(url.path)
                unlink(ErrandKeep.partialURL(root: world.host.root).path)
            case "changed":
                try ErrandKeep.encoded(.init(cards: [], admitted: [], mutes: [:], filed: [])).write(to: url)
            case "unreadable":
                // Bytes the vault vouches for that don't read as this build's keep (a field of format 2 missing).
                let bytes = Data(#"{"format":2,"cards":[],"admitted":[],"mutes":{},"filed":[]}"#.utf8)
                try bytes.write(to: url)
                try world.memory.client.keepErrands(digest: BuildInfo.sha256(of: bytes))
            default:
                // A keep of round three's format 1, vouched for: never read (no build a user ran had errands on).
                let bytes = Data(#"{"format":1,"cards":[],"admitted":[],"mutes":{},"filed":[]}"#.utf8)
                try bytes.write(to: url)
                try world.memory.client.keepErrands(digest: BuildInfo.sha256(of: bytes))
            }
            let problems = Locked<[String]>([])
            let next = try await restarted(world, problems: problems)
            #expect(world.queue.sync { !next.trusted && next.cards.all.isEmpty }, "\(damage): held, nothing taken back")
            #expect(problems.value.count == 1 && problems.value[0].contains("held until the node's host restarts"), "\(damage): \(problems.value)")
            if damage == "another format" { #expect(problems.value.first?.contains("keep format 1, not this build's format 2") == true, "\(problems.value)") }
            // The health digest keeps it as a problem, counted under the errands' kind, whatever the reason's words.
            let health = NodeHealth(file: scratch.url("health.json"))
            for line in problems.value { health.heard(line) }
            let digest = ErrandWorld.text(health.value(serverRestarts: nil, refusedConnections: nil, hostRestartAt: nil, waiting: []))
            #expect(digest.contains("errands: refused until the node's host restarts"), "\(damage): \(digest)")
            next.flushKeep()
            #expect(try world.memory.client.errands().distrusted != nil, "\(damage): the vault records it")
            let refused = try await file(world.ask(asker), by: asker, to: next, in: world)
            #expect(refused == .refused(.busy, Errands.heldWords), "\(damage): \(refused)")
            // The asker's status: the fixed gone, never what the old keep said.
            let status = Locked<Errands.Answer?>(nil)
            let stamp = try world.stampValue(world.stamp(.status, errand: card.id, by: asker))
            world.queue.async { next.asker(.status, args: ["stamp": stamp]) { status.value = $0 } }
            try #require(await eventually(timeout: 30) { status.value != nil })
            #expect(status.value == .refused(.gone, Errands.goneWords), "\(damage)")
            // A third server is held too: the vault's record, not this server's memory, holds it.
            let third = try await restarted(world)
            #expect(world.queue.sync { !third.trusted }, "\(damage): still held after another restart")
        }
    }

    /// Slice 1 has no re-arm (the round-four review's item 3, cut): while held, `set errands text` is refused in the
    /// hold's words and changes nothing, `rearm` is no value, `off` still lowers them; a host restart (the vault started
    /// over) ends the hold, nothing taken back.
    @Test func onlyAHostRestartEndsTheHold() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        _ = try await world.filed(world.ask(asker), by: asker)
        world.queue.sync { world.errands.distrust("a test's") }
        world.errands.flushKeep()
        #expect(world.problems.value.count == 1)
        let text = await world.socket("set", ["key": .string("errands"), "value": .string("text")])
        #expect(text?.error?.code == NodeWire.Code.refused.rawValue && text?.error?.message == Errands.heldWords, "\(String(describing: text))")
        #expect(world.queue.sync { !world.errands.trusted })
        #expect(await world.socket("set", ["key": .string("errands"), "value": .string("rearm")])?.error?.code == NodeWire.Code.badArgs.rawValue)
        let setting = try #require(NodeSettings.all.first { $0.key == "errands" })
        #expect((try? NodeSettings.parse(setting, "rearm").get()) == nil, "the terminal's parse takes no rearm")
        #expect(await world.socket("set", ["key": .string("errands"), "value": .string("off")])?.ok == true, "lowered while held")
        #expect(world.queue.sync { !world.errands.trusted && !world.errands.isOn })
        #expect(try world.memory.client.errands().distrusted != nil)
        // A host restart: the vault starts over, its distrust with it: the next server is trusted, nothing taken back.
        world.memory.restart()
        _ = try world.memory.client.setErrands(level: "text")
        let next = try await restarted(world)
        #expect(world.queue.sync { next.trusted && next.cards.all.isEmpty && next.admission.admitted.isEmpty })
    }

    /// A host restart the server lives through (a reconnect welcomed by another host start; in production the server exits
    /// with its host, so this is the belt): errands start over as a new server would: the hold goes, a distrust still owed
    /// to the old vault is never told to the new one, nothing of the old keep is taken back, and a new ask is admitted.
    @Test func anotherHostAtAWelcomeStartsErrandsOver() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        _ = try await world.filed(world.ask(asker), by: asker)
        world.errands.flushKeep()
        let first = Locked(false)
        world.queue.async { world.errands.welcomed(hostStartedAt: 1_000) { first.value = true } }
        try #require(await eventually(timeout: 30) { first.value })
        // Held, while the old host's vault can't be told so.
        let down = LeadVaultV2Client { _ in throw LeadVault.Refused("the session host didn't answer") }
        world.queue.sync {
            world.errands.vaultV2 = down
            world.errands.distrust("a test's")
        }
        world.errands.flushKeep()
        #expect(world.queue.sync { !world.errands.trusted && world.errands.distrustPending })
        // The host restarts (its vault starts over) and welcomes this server again.
        world.memory.restart()
        _ = try world.memory.client.setErrands(level: "text")
        let again = Locked(false)
        world.queue.async {
            world.errands.vaultV2 = world.memory.client
            world.errands.welcomed(hostStartedAt: 2_000) { again.value = true }
        }
        try #require(await eventually(timeout: 30) { again.value })
        world.queue.sync { world.errands.sweep() }
        world.errands.flushKeep()
        #expect(world.queue.sync { world.errands.trusted && world.errands.cards.all.isEmpty && world.errands.admission.admitted.isEmpty })
        #expect(try world.memory.client.errands().distrusted == nil, "the old hold never reached the new vault")
        #expect(try await world.file(world.ask(asker), by: asker)?.ok == true, "admitted again")
    }

    /// A vault that can't be asked at the restore isn't a hold (the design read's A2): nothing is taken back yet, every
    /// filing is refused "not ready yet", and the restore is tried again at each sweep; once the vault answers, the keep it
    /// vouches for comes back whole.
    @Test func aVaultDownAtTheRestoreIsntAHold() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        let card = try await world.filed(world.ask(asker), by: asker)
        world.errands.flushKeep()
        let down = Locked(true)
        let memory = world.memory
        let flaky = LeadVaultV2Client { request in
            if down.value { return .refused("the session host didn't answer") }
            return memory.answer(request)
        }
        let next = Errands(queue: world.queue, root: world.host.root, nodeName: "testnode", note: { _ in })
        next.vaultV2 = flaky
        next.reviewed = true
        world.queue.sync {
            next.now = world.errands.now
            next.sessions = world.errands.sessions
            next.verify = world.errands.verify
            next.currentFacts = world.errands.currentFacts
        }
        let done = Locked(false)
        world.queue.async { next.restore { done.value = true } }
        try #require(await eventually(timeout: 30) { done.value })
        #expect(world.queue.sync { next.trusted && next.cards.all.isEmpty }, "not held, nothing taken back yet")
        let early = try await file(world.ask(asker), by: asker, to: next, in: world)
        #expect(early == .refused(.notYet, Errands.notReadyWords), "\(early)")
        // Back up: the next sweep takes the keep back.
        down.value = false
        world.queue.sync { next.sweep() }
        next.flushKeep()
        #expect(world.queue.sync { next.trusted && next.cards.card(card.id)?.isOpen == true }, "taken back once the vault answered")
        #expect(try world.memory.client.errands().distrusted == nil, "never held")
    }

    /// The ordering (the slice's review, finding 7): an admission is answered once its keep has landed, and refused
    /// (its card taken back, its count kept) when the keep can't be written, which holds errands; a settled card's
    /// asker is told once the keep holding its ending has landed; an admission past the keep's 4 MiB is refused.
    @Test func anAdmissionAndADeliveryWaitForTheKeep() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        let memory = world.memory
        let gate = DispatchSemaphore(value: 0)
        let holding = Locked(false)
        let failing = Locked(false)
        // Set once a keep write is blocked on `gate`: a signal is sent only then, so none is banked for a later write.
        let entered = Locked(false)
        let wrapped = LeadVaultV2Client { request in
            if case .keepErrands = request {
                if holding.value {
                    entered.value = true
                    gate.wait()
                }
                if failing.value { return .refused("the vault is down") }
            }
            return memory.answer(request)
        }
        world.queue.sync { world.errands.vaultV2 = wrapped }
        // Nothing of an ending is seen, nor the act answered, before its keep lands (the second review, F7): the answer's
        // reply waits; meanwhile the card is open to the store, to a page's lookup and to the asker's status, nothing is
        // told, and another answer is refused.
        let card = try await world.filed(world.ask(asker), by: asker)
        holding.value = true
        let answering = Task { await world.answer(card, choice: 0) }
        try #require(await eventually(timeout: 30) { entered.value }, "its keep is being written")
        #expect(world.card(card.id)?.isOpen == true, "open in the store")
        let looked = await world.socket("errand.cards", ["card": .string(card.id)])
        #expect(looked?.result?["cards"]?.array?.first?["state"]?.string == "open", "open to a page")
        let status = try await world.asker(.status, world.stamp(.status, errand: card.id, by: asker))
        #expect(status?.result?["state"]?.string == "pending", "pending to the asker: \(String(describing: status))")
        #expect(world.posted.value.isEmpty, "not told while its keep is being written")
        let second = await world.answer(card, choice: 1)
        #expect(second?.error?.code == NodeWire.Code.changed.rawValue, "another answer meanwhile: \(String(describing: second))")
        holding.value = false
        entered.value = false
        gate.signal()
        #expect(await answering.value?.ok == true, "answered once the keep landed")
        #expect(world.card(card.id)?.state == .answered && world.card(card.id)?.answer == .choice(0))
        try #require(await eventually(timeout: 30) { world.posted.value.count == 1 }, "told once the keep landed")
        // A mute and the asker's cancel are answered once their keep lands too.
        let muted = try await world.session(label: "Muted")
        let muteCard = try await world.filed(world.ask(muted), by: muted)
        holding.value = true
        let muteReply = Locked<NodeWire.Reply??>(nil)
        let muting = Task { let reply = await world.socket("errand.mute", ["card": .string(muteCard.id), "code": .string(muteCard.code)]); muteReply.value = .some(reply) }
        try #require(await eventually(timeout: 30) { entered.value })
        let cancelReply = Locked<NodeWire.Reply??>(nil)
        let cancelling = Task { let reply = try await world.asker(.cancel, world.stamp(.cancel, errand: muteCard.id, by: muted)); cancelReply.value = .some(reply) }
        try #require(await eventually(timeout: 30) { world.queue.sync { world.errands.reserved.contains(muteCard.id) } }, "the cancel is being kept")
        #expect(muteReply.value == nil && cancelReply.value == nil, "neither answered while their keep is held")
        #expect(world.card(muteCard.id)?.isOpen == true, "not cancelled while its keep is held")
        holding.value = false
        entered.value = false
        gate.signal()
        _ = await muting.value
        try await cancelling.value
        #expect(muteReply.value??.ok == true)
        #expect(cancelReply.value??.result?["state"]?.string == "cancelled")
        // A decline too.
        let declined = try await world.filed(world.ask(asker), by: asker)
        holding.value = true
        let declineReply = Locked<NodeWire.Reply??>(nil)
        let declining = Task {
            let reply = await world.socket("errand.decline", ["card": .string(declined.id), "code": .string(declined.code), "version": .int(1)])
            declineReply.value = .some(reply)
        }
        try #require(await eventually(timeout: 30) { entered.value })
        #expect(declineReply.value == nil && world.card(declined.id)?.isOpen == true, "not declined, nor answered, while its keep is held")
        holding.value = false
        entered.value = false
        gate.signal()
        _ = await declining.value
        #expect(declineReply.value??.result?["state"]?.string == "declined")
        // Lowered while its keep is written: it was taken while on, so once its write lands it is told pending, and its card
        // stands, unseen while off (round 4: the gate is judged at the turn a change is taken).
        holding.value = true
        let lowered = LeadVaultV2Client { request in
            if case .keepErrands = request, holding.value {
                entered.value = true
                gate.wait()
            }
            return memory.answer(request)
        }
        world.queue.sync { world.errands.vaultV2 = lowered }
        let pending = Task { try await world.file(world.ask(asker), by: asker) }
        try #require(await eventually(timeout: 30) { entered.value }, "the admission's keep is being written")
        // Before the keep decides, no page sees it (the second review's nit): not in the store, not in a page's list.
        #expect(world.queue.sync { world.errands.cards.open.isEmpty && world.errands.tentative.open.count == 1 })
        let listed = await world.socket("errand.cards", ["all": .bool(true)])
        #expect(listed?.result?["cards"]?.array?.contains { $0["open"]?.bool == true } == false, "\(String(describing: listed))")
        world.queue.sync { world.errands.gateChanged(stored: "off") }
        holding.value = false
        gate.signal()
        let admittedWhileLowered = try await pending.value
        #expect(admittedWhileLowered?.result?["state"]?.string == "pending", "\(String(describing: admittedWhileLowered))")
        let hidden = await world.socket("errand.cards", ["all": .bool(true)])
        #expect(hidden?.result?["cards"]?.array?.isEmpty == true && hidden?.result?["on"]?.bool == false, "unseen while off")
        world.queue.sync {
            world.errands.gateChanged(stored: "text")
            world.errands.vaultV2 = wrapped
        }
        // A keep the vault refuses: the admission is refused and nothing of it happened (no card, no count); errands aren't
        // held (the vault still vouches for the keep before it: the design read's A1, as the build departs).
        failing.value = true
        let openBefore = world.queue.sync { world.errands.cards.open.count }
        let admittedBefore = world.queue.sync { world.errands.admission.admitted.count }
        let refused = try await world.file(world.ask(asker), by: asker)
        #expect(refused?.error?.code == NodeWire.Code.internal.rawValue, "\(String(describing: refused))")
        #expect(world.queue.sync { world.errands.cards.open.count == openBefore && world.errands.admission.admitted.count == admittedBefore })
        #expect(world.queue.sync { world.errands.trusted } && world.problems.value.isEmpty)
        world.errands.flushKeep()
        #expect(try memory.client.errands().distrusted == nil)
    }

    /// An admission taken while on whose write lands after the user lowered errands stands, unseen while off: it raises no
    /// notice, then or at a later sweep (the blind check of round 4: a notice is an `errandCards` entry, and none exists
    /// while off).
    @Test func anAdmissionLandingWhileOffRaisesNoNotice() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        let memory = world.memory
        let gate = DispatchSemaphore(value: 0)
        let entered = Locked(false)
        let held = LeadVaultV2Client { request in
            if case .keepErrands = request, !entered.value {
                entered.value = true
                gate.wait()
            }
            return memory.answer(request)
        }
        world.queue.sync { world.errands.vaultV2 = held }
        let filing = Task { try await world.file(world.ask(asker), by: asker) }
        try #require(await eventually(timeout: 30) { entered.value }, "the admission's keep is being written")
        _ = try world.memory.client.setErrands(level: "off")
        world.queue.sync { world.errands.gateChanged(stored: "off") }
        gate.signal()
        #expect(try await filing.value?.result?["state"]?.string == "pending")
        world.errands.flushKeep()
        world.advance(ErrandNotices.every + 1)
        #expect(world.queue.sync { world.errands.notices.changes.values[ErrandNotices.entry] } == nil, "no notice while off")
    }

    /// A crash before the vault takes an ending's keep (the second review, F7): the next server takes back the open card,
    /// and nobody saw its answer: the reply, the asker's status and the delivery all waited for the keep.
    @Test func aCrashBeforeTheKeepLandsLeavesTheAnswerUnseen() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        let memory = world.memory
        let gate = DispatchSemaphore(value: 0)
        let entered = Locked(false)
        let holding = Locked(false)
        let held = LeadVaultV2Client { request in
            if case .keepErrands = request, holding.value {
                entered.value = true
                gate.wait()
            }
            return memory.answer(request)
        }
        world.queue.sync { world.errands.vaultV2 = held }
        let card = try await world.filed(world.ask(asker), by: asker)
        holding.value = true
        let replied = Locked<NodeWire.Reply??>(nil)
        let answering = Task { let reply = await world.answer(card, choice: 0); replied.value = .some(reply) }
        try #require(await eventually(timeout: 30) { entered.value }, "the ending's keep is being written")
        let status = try await world.asker(.status, world.stamp(.status, errand: card.id, by: asker))
        #expect(status?.result?["state"]?.string == "pending" && status?.result?["answer"] == nil, "\(String(describing: status))")
        #expect(replied.value == nil && world.posted.value.isEmpty, "not answered, not told")
        // The server ends here: the next one, on the same root and vault, takes back the card open.
        let next = try await restarted(world)
        #expect(world.queue.sync { next.trusted && next.cards.card(card.id)?.isOpen == true }, "open, its answer never seen")
        holding.value = false
        gate.signal()
        _ = await answering.value
    }

    @Test func anAdmissionPastTheKeepsCeilingIsRefused() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        // Open cards of other projects (put as admitted), each as large as a session can file.
        let big = String(repeating: "\u{01}", count: ErrandAsk.blockBytes)
        var count = 0
        while world.queue.sync(execute: { world.errands.committed.bytesNeeded }) < ErrandKeep.bytesAtMost - 64 * 1024 {
            let ask = world.ask(asker, kind: .uiShow, blocks: (0..<ErrandAsk.blocksAtMost).map { _ in .init(text: big, caption: nil) })
            let id = ErrandCard.newID()
            let card = ErrandCard(id: id, code: NodeIds.code(card: id), request: ask.id, ask: ask,
                                  asker: .init(session: UUID().uuidString.lowercased(), startedAt: 1, role: .lead, project: "local:project:p\(count)",
                                               name: "Lead", place: "p\(count)"), admittedAt: world.clock.value)
            world.queue.sync {
                world.errands.committed.cards[card.id] = .init(card: card, act: nil)
                world.errands.cards.put(card)
            }
            count += 1
        }
        let refused = try await world.file(world.ask(asker, kind: .uiShow, blocks: [.init(text: big, caption: nil)]), by: asker)
        #expect(refused?.error?.code == NodeWire.Code.busy.rawValue && refused?.error?.message.contains("too much is open") == true,
                "\(count) cards open: \(String(describing: refused))")
        #expect(world.queue.sync { world.errands.trusted }, "refused before anything: errands aren't held")
    }

    /// A new server's errands on `world`'s root and vault record (with `world`'s seams), taken back.
    private func restarted(_ world: ErrandWorld, problems: Locked<[String]> = Locked([])) async throws -> Errands {
        let next = Errands(queue: world.queue, root: world.host.root, nodeName: "testnode", note: { _ in })
        next.vaultV2 = world.memory.client
        next.reviewed = true
        world.queue.sync {
            next.problem = { line in problems.mutate { $0.append(line) } }
            next.now = world.errands.now
            next.sessions = world.errands.sessions
            next.verify = world.errands.verify
            next.currentFacts = world.errands.currentFacts
        }
        let done = Locked(false)
        world.queue.async { next.restore { done.value = true } }
        try #require(await eventually(timeout: 30) { done.value })
        return next
    }
}

/// Who may ask, from the host's stamp alone.
@Suite(.timeLimit(.minutes(5)))
struct ErrandPolicyTests {
    private let scratch = Scratch()

    private static func stamp(_ role: ErrandStamp.Role, yours: Bool = true) -> ErrandStamp {
        ErrandStamp(session: UUID().uuidString, startedAt: 1, role: role, project: "local:project:x", isYours: yours, digest: String(repeating: "a", count: 64))
    }

    @Test func aWorkerCantAskTheUser() async throws {
        for role in [ErrandStamp.Role.worker, .verifier] {
            for kind in ErrandAsk.Kind.allCases {
                #expect(ErrandPolicy.refusal(kind, stamp: Self.stamp(role))?.contains("tell your lead") == true)
            }
        }
        // Through the desk: a worker's session, its role the vault's, refused `role`.
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let lead = try await world.session(label: "Lead · repo")
        try await world.makeLead(lead)
        let worker = try await world.session(label: "Worker · a-task")
        try await world.makeWorker(worker, lead: lead)
        let reply = try await world.file(world.ask(worker), by: worker)
        #expect(reply?.error?.code == NodeWire.Code.role.rawValue, "\(String(describing: reply))")
        #expect(world.queue.sync { world.errands.cards.all.isEmpty })
    }

    @Test func aSessionTheUserDidntOpenIsRefused() async throws {
        #expect(ErrandPolicy.refusal(.askUser, stamp: Self.stamp(.user, yours: false)) != nil)
        #expect(ErrandPolicy.refusal(.uiShow, stamp: Self.stamp(.user, yours: false)) != nil)
        #expect(ErrandPolicy.refusal(.askUser, stamp: Self.stamp(.user)) == nil)
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let steered = try await world.session(label: "Steered")
        let reply = try await world.file(world.ask(steered), by: steered, isYours: false)
        #expect(reply?.error?.code == NodeWire.Code.role.rawValue)
    }

    /// A lead shows the user a worker's text through `vs-errand` (its ui.show admitted), and asks with its own ask_user.
    @Test func aLeadMayShowButNotAsk() async throws {
        #expect(ErrandPolicy.refusal(.uiShow, stamp: Self.stamp(.lead, yours: false)) == nil)
        #expect(ErrandPolicy.refusal(.askUser, stamp: Self.stamp(.lead))?.contains("ask_user") == true)
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let lead = try await world.session(label: "Lead · repo")
        try await world.makeLead(lead)
        let shown = try await world.filed(world.ask(lead, kind: .uiShow, question: "Does the worker's output read right?"), by: lead)
        #expect(shown.asker.role == .lead)
        #expect(shown.frame.hasPrefix("Session Lead · repo, the lead of project repo, on this node, shows you this"), "\(shown.frame)")
        let asked = try await world.file(world.ask(lead), by: lead)
        #expect(asked?.error?.code == NodeWire.Code.role.rawValue)
    }
}

/// The contract is closed, an image waits for its gate, and `after` is a link in the record and nothing else.
struct ErrandContractTests {
    private static func object(_ extra: [String: Any] = [:], drop: [String] = []) -> [String: Any] {
        var base: [String: Any] = ["version": 1, "id": UUID().uuidString.lowercased(), "session": UUID().uuidString.lowercased(),
                                   "created": NodeWire.dateText(Date()), "kind": "ask.user", "question": "Q?", "options": ["A", "B"], "answer": "choice"]
        for key in drop { base[key] = nil }
        return base.merging(extra) { $1 }
    }

    private static func refusal(_ object: [String: Any]) -> ErrandAsk.Refusal? {
        do { _ = try ErrandAsk.decode(object); return nil } catch let refusal as ErrandAsk.Refusal { return refusal } catch { return nil }
    }

    @Test func anUnknownFieldIsRefusedNotSkipped() {
        #expect(Self.refusal(Self.object()) == nil)
        let unknown = Self.refusal(Self.object(["approve": true]))
        #expect(unknown?.code == .badArgs && unknown?.description.contains("approve isn't a field") == true, "\(String(describing: unknown))")
        #expect(Self.refusal(Self.object(["kind": "browser.read"]))?.code == .badArgs)
        #expect(Self.refusal(Self.object(["version": 2]))?.code == .badArgs)
        #expect(Self.refusal(Self.object(["version": true]))?.code == .badArgs, "true is no version")
        #expect(Self.refusal(Self.object(["priority": "urgent"]))?.code == .badArgs)
        #expect(Self.refusal(Self.object(["question": String(repeating: "a", count: ErrandAsk.questionBytes + 1)]))?.code == .badArgs)
        #expect(Self.refusal(Self.object(["options": Array(repeating: "x", count: 9)]))?.code == .badArgs)
        #expect(Self.refusal(Self.object(["decideIn": 100, "deadline": 50]))?.code == .badArgs)
        #expect(Self.refusal(Self.object(["deadline": 8 * 24 * 3600]))?.code == .badArgs)
        #expect(Self.refusal(Self.object(["kind": "ui.show", "blocks": [["text": "x", "link": "http://a"]]]))?.code == .badArgs)
        #expect(Self.refusal(Self.object(["proposal": 5]))?.code == .badArgs)
    }

    @Test func anImageIsRefusedUntilTheOriginGate() {
        let top = Self.refusal(Self.object(["kind": "ui.show", "images": ["iVBORw0KGgo="], "blocks": [["text": "x"]]]))
        #expect(top?.code == .unsupported && top?.description.contains("images wait for the isolated origin") == true, "\(String(describing: top))")
        let block = Self.refusal(Self.object(["kind": "ui.show", "blocks": [["text": "x", "image": "iVBORw0KGgo="]]]))
        #expect(block?.code == .unsupported)
        #expect(NodeWire.Code(rawValue: "unsupported") != nil)
    }

    @Test func afterIsARecordLinkOnly() throws {
        let earlier = "local:errand:\(UUID().uuidString.lowercased())"
        let ask = try ErrandAsk.decode(Self.object(["after": earlier]))
        #expect(ask.after == earlier)
        let card = ErrandCard(id: ErrandCard.newID(), code: "ABCD", request: ask.id, ask: ask,
                              asker: .init(session: ask.session, startedAt: 1, role: .user, project: "local:project:x", name: "S", place: "p"),
                              admittedAt: Date())
        // It changes nothing the card is or how it is answered: only the record and the user's view name it.
        #expect(ErrandStatus(card).value == .object(["id": .string(card.id), "state": .string("pending")]))
        #expect(card.userValue["after"]?.string == earlier)
        #expect(ErrandAnswers.shapeRefusal(.choice(0), card: card) == nil)
    }
}
