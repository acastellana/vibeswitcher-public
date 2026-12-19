import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// The errands' gate (the errands design's "The gate"): off in source (`ErrandGate.reviewed` false, which only a later
/// one-line commit after the independent review flips), off by default in the vault, and while off every errand kind is
/// refused in plain words: nothing filed, no card, no `errandCards` entry, no draft, no act.
@Suite(.timeLimit(.minutes(5)))
struct ErrandGateTests {
    private let scratch = Scratch()

    /// Pinned: this build's errands aren't reviewed. The commit that switches them on (after the independent review)
    /// changes this line with the constant.
    @Test func theBuildIsNotReviewedInSource() throws {
        #expect(ErrandGate.reviewed == false)
        let source = try String(contentsOfFile: #filePath.replacingOccurrences(of: "Tests/VibeNodeTests/ErrandGateTests.swift",
                                                                               with: "Sources/VibeCore/ErrandGate.swift"), encoding: .utf8)
        #expect(source.contains("public static let reviewed = false"))
        // A stored `text` turns nothing on while the build isn't reviewed (a vault from a test build).
        #expect(ErrandGate.honoured(stored: "text") == .off)
        #expect(ErrandGate.honoured(stored: "text", reviewed: true) == .text)
        #expect(ErrandGate.honoured(stored: "images", reviewed: true) == .off)
    }

    @Test func offRefusesEveryAsk() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        // On while the test says so: one admitted, to have a card for the acts below.
        let card = try await world.filed(world.ask(asker), by: asker)
        // Off two ways: the build not reviewed (whatever the vault holds), then the vault's level off.
        for (reviewed, stored) in [(false, "text"), (true, "off"), (true, nil as String?)] {
            world.queue.sync {
                world.errands.reviewed = reviewed
                world.errands.gateChanged(stored: stored)
            }
            let ask = world.ask(asker)
            let filed = try await world.file(ask, by: asker)
            #expect(filed?.error?.code == NodeWire.Code.off.rawValue, "\(String(describing: filed))")
            #expect(filed?.error?.message == "errands are off on this node")
            let check = try await world.file(world.ask(asker), by: asker, check: true)
            #expect(check?.error?.code == NodeWire.Code.off.rawValue, "the preflight says so too")
            let listed = await world.socket("errand.cards", ["all": .bool(true)])
            #expect(listed?.result?["cards"]?.array == [], "no errand card is shown while off")
            let drafted = await world.pageDraft("errand.draft", ["card": .string(card.id), "version": .int(1), "text": .string("yes")])
            #expect(drafted?.error?.code == NodeWire.Code.off.rawValue)
            #expect(world.queue.sync { world.errands.cards.all.count } == 1, "nothing more was admitted")
        }
        // And `set errands text` is refused in plain words while the build isn't reviewed.
        world.queue.sync { world.errands.reviewed = false }
        let set = await world.socket("set", ["key": .string("errands"), "value": .string("text")])
        #expect(set?.error?.message == "errands aren't switched on in this build yet", "\(String(describing: set))")
        // Reviewed (the seam), the terminal sets it, and it reads back as the vault keeps it.
        world.queue.sync { world.errands.reviewed = true }
        let on = await world.socket("set", ["key": .string("errands"), "value": .string("text")])
        #expect(on?.ok == true, "\(String(describing: on))")
        #expect(try world.memory.client.errands().level == "text")
        #expect(world.queue.sync { world.errands.level } == .text)
    }

    /// Off after cards were admitted: no `errandCards` entry remains on a page, the acts are refused, nothing settles.
    @Test func offEmptiesTheCollectionAndHoldsTheCards() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let clock = NodeClock(queue: world.queue, now: { 0 }, schedule: { _, _ in {} })
        let live = NodeLive(requests: world.requests, sessions: nil, engine: world.engine, clock: clock, port: 0)
        world.queue.sync { live.start() }
        let asker = try await world.session()
        let card = try await world.filed(world.ask(asker, decideIn: 60), by: asker)
        world.queue.sync { world.errands.gateChanged(stored: "off") }
        let page = Recorder()
        world.queue.sync { _ = live.hub.handle(NodeWire.Request(id: "1", kind: "subscribe", args: ["sub": .string("e"), "collection": .string("errandCards")]), on: page, rights: [.read, .errandCards]) }
        #expect(!ErrandWorld.text(.array(page.messages)).contains(card.id), "no entry while off")
        #expect(await world.answer(card, choice: 0)?.error?.code == NodeWire.Code.off.rawValue)
        world.advance(120)
        world.settled()
        #expect(world.card(card.id)?.isOpen == true && world.posted.value.isEmpty, "nothing settles while off")
        world.queue.sync { world.errands.gateChanged(stored: "text") }
        try #require(await eventually(timeout: 30) { ErrandWorld.text(.array(page.messages)).contains(card.id) }, "back when on")
    }

    /// A refused errand act says nothing a session could read in `status`'s health (no viewer, no read receipt), and
    /// that is decided by where the line comes from (finding 2 of the slice's review): a failure of a project named
    /// `errands-app` stays in the recent problems and the counts.
    @Test func noErrandLineReachesTheHealthDigest() async throws {
        let health = NodeHealth(file: scratch.url("health.json"))
        health.heard("lead: errands-app's board: git status failed (exit 128)")
        health.heard("refused answer (action 2): not recorded in the vault: down")
        let said = ErrandWorld.text(health.value(serverRestarts: nil, refusedConnections: nil, hostRestartAt: nil, waiting: []))
        #expect(said.contains("errands-app") && said.contains("refused answer"), "\(said)")
        #expect(said.contains("lead: failed"), "counted by its kind: \(said)")
        // The requests' line about an errand act goes to the log alone; another kind's to the digest's hearer as before.
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        let card = try await world.filed(world.ask(asker), by: asker)
        let fromSession = await world.socket("errand.answer", ["card": .string(card.id), "code": .string(card.code), "version": .int(1), "choice": .int(0)],
                                             from: ErrandWorld.process)
        #expect(fromSession?.error?.code == NodeWire.Code.voice.rawValue, "\(String(describing: fromSession))")
        _ = await world.socket("answer", ["card": .string("nothing"), "code": .string("X")], from: ErrandWorld.process)
        #expect(world.privateNotes.value.contains { $0.contains("refused errand.answer") }, "\(world.privateNotes.value)")
        #expect(!world.serverNotes.value.contains { $0.contains("errand") }, "\(world.serverNotes.value)")
        #expect(world.serverNotes.value.contains { $0.contains("refused answer") }, "\(world.serverNotes.value)")
        // A page's refused errand act (its token doesn't act now; a reading token's act): the log alone too.
        let clock = NodeClock(queue: world.queue, now: { 0 }, schedule: { _, _ in {} })
        let live = NodeLive(requests: world.requests, sessions: nil, engine: world.engine, clock: clock, port: 0)
        world.queue.sync { live.start() }
        let (screenSaid, saidPrivately) = (Locked<[String]>([]), Locked<[String]>([]))
        let screen = WebRequestScreen(live.hub, note: { line in screenSaid.mutate { $0.append(line) } }, privately: { line in saidPrivately.mutate { $0.append(line) } })
        for rights in [WebAccess.rights, [.read] as LiveRights] {
            let page = Recorder()
            screen.opened(page, rights: rights)
            for kind in ["errand.answer", "answer"] {
                screen.text(NodeWire.message(NodeWire.Request(id: kind, kind: kind, args: ["card": .string(card.id)], action: UUID().uuidString.lowercased())), on: page)
                try #require(await eventually(timeout: 30) { page.messages.contains { $0["re"]?.string == kind } })
            }
        }
        #expect(saidPrivately.value.count == 2 && saidPrivately.value.allSatisfy { $0.contains("errand.answer") }, "\(saidPrivately.value)")
        #expect(screenSaid.value.count == 2 && !screenSaid.value.contains { $0.contains("errand") }, "\(screenSaid.value)")
    }

    /// The gate judged again at each operation's last turn (the review's finding 5): off, the asker's own status and
    /// cancel are refused; lowered while the stamp is checked, or while a user's act is recorded, nothing is read,
    /// cancelled or settled.
    @Test func offHoldsEveryOperationAtItsLastTurn() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        let card = try await world.filed(world.ask(asker, decideIn: 600), by: asker)
        let (queue, errands) = (world.queue, world.errands)
        world.queue.sync { world.errands.gateChanged(stored: "off") }
        for op in [ErrandStamp.Op.status, .cancel] {
            let reply = try await world.asker(op, world.stamp(op, errand: card.id, by: asker))
            #expect(reply?.error?.code == NodeWire.Code.off.rawValue, "\(op): \(String(describing: reply))")
        }
        #expect(world.card(card.id)?.isOpen == true)
        // On when asked, lowered while the host checks the stamp (off the queue).
        let verify = world.queue.sync { world.errands.verify }
        world.queue.sync {
            world.errands.verify = { stamps in
                queue.sync { errands.gateChanged(stored: "off") }
                return try verify(stamps)
            }
        }
        for op in [ErrandStamp.Op.status, .cancel] {
            world.queue.sync { world.errands.gateChanged(stored: "text") }
            let reply = try await world.asker(op, world.stamp(op, errand: card.id, by: asker))
            #expect(reply?.error?.code == NodeWire.Code.off.rawValue, "\(op), lowered midway: \(String(describing: reply))")
        }
        #expect(world.card(card.id)?.isOpen == true, "nothing cancelled")
        world.queue.sync { world.errands.verify = verify }
        // On when the user's answer is judged, lowered while the vault records it: not settled, nothing told.
        world.queue.sync { world.errands.gateChanged(stored: "text") }
        let memory = world.memory
        world.queue.sync {
            world.requests.actionRecord = LeadVaultV2Client { request in
                if case .recordUserAction = request { queue.sync { errands.gateChanged(stored: "off") } }
                return memory.answer(request)
            }
        }
        let answered = await world.answer(card, choice: 0)
        #expect(answered?.error?.code == NodeWire.Code.off.rawValue, "\(String(describing: answered))")
        world.settled()
        #expect(world.card(card.id)?.isOpen == true && world.posted.value.isEmpty, "not settled, nothing told")
    }
}
