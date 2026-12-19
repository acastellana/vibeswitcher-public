import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// The errands' admission (the errands design's slice 1, "Admission and notices"): debited once at admission and kept
/// whatever the card becomes; 3 open a session, 2 open ui.show a project, 10 a session, 20 a project, 40 the node in 24
/// hours; kept across a server restart; and the same whoever is watching (a page open or not, a notice raised or not).
@Suite(.timeLimit(.minutes(5)))
struct ErrandAdmissionTests {
    private let scratch = Scratch()

    @Test func aWithdrawnCardStillCounts() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        for _ in 0..<ErrandAdmission.perSession {
            let card = try await world.filed(world.ask(asker), by: asker)
            #expect(try await world.asker(.cancel, world.stamp(.cancel, errand: card.id, by: asker))?.result?["state"]?.string == "cancelled")
        }
        let over = try await world.file(world.ask(asker), by: asker)
        #expect(over?.error?.code == NodeWire.Code.busy.rawValue, "\(String(describing: over))")
        #expect(over?.error?.message == "this session asked 10 errands in the last 24 hours, the most it may")
        // A day later the window has moved on.
        world.advance(ErrandAdmission.window)
        #expect(try await world.file(world.ask(asker), by: asker)?.ok == true)
    }

    @Test func anExpiredCardStillCounts() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        for _ in 0..<ErrandAdmission.perSession {
            let card = try await world.filed(world.ask(asker, deadline: 60), by: asker)
            world.advance(61)
            #expect(world.card(card.id)?.state == .expired)
        }
        #expect(try await world.file(world.ask(asker), by: asker)?.error?.code == NodeWire.Code.busy.rawValue)
    }

    @Test func theOpenCapsHold() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        for _ in 0..<ErrandAdmission.openPerSession { _ = try await world.filed(world.ask(asker), by: asker) }
        let fourth = try await world.file(world.ask(asker), by: asker)
        #expect(fourth?.error?.message == "this session has 3 errands open, the most it may")
        // ui.show: 2 open a project, across its sessions.
        let lead = try await world.session(label: "Lead · repo")
        try await world.makeLead(lead)
        let other = try await world.session(label: "Second")
        for _ in 0..<ErrandAdmission.openShowsPerProject { _ = try await world.filed(world.ask(lead, kind: .uiShow), by: lead) }
        let third = try await world.file(world.ask(other, kind: .uiShow), by: other)
        // `other` is a user's own session in the repository's folder: the same project as the lead's.
        #expect(third?.error?.message == "this project has 2 ui.show errands open, the most it may", "\(String(describing: third))")
        // And the node's 40 in a day, across projects: counted from what was admitted, never from who is watching.
        var admission = ErrandAdmission()
        let now = Date()
        for index in 0..<ErrandAdmission.perNode { admission.debit(session: "s\(index)", project: "p\(index % 5)", at: now) }
        #expect(admission.refusal(kind: .askUser, session: "new", project: "new", open: [], now: now) == "this node took 40 errands in the last 24 hours, the most it may")
        var project = ErrandAdmission()
        for index in 0..<ErrandAdmission.perProject { project.debit(session: "s\(index)", project: "p", at: now) }
        #expect(project.refusal(kind: .askUser, session: "new", project: "p", open: [], now: now) == "this project asked 20 errands in the last 24 hours, the most it may")
    }

    @Test func countsSurviveAServerRestart() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        for _ in 0..<4 {
            let card = try await world.filed(world.ask(asker), by: asker)
            _ = try await world.asker(.cancel, world.stamp(.cancel, errand: card.id, by: asker))
        }
        let open = try await world.filed(world.ask(asker), by: asker)
        world.errands.flushKeep()
        // A new server's errands on the same root and vault: the counts and the open card come back.
        let next = Errands(queue: world.queue, root: world.host.root, nodeName: "testnode", note: { _ in })
        next.vaultV2 = world.memory.client
        next.reviewed = true
        let done = Locked(false)
        world.queue.async { next.restore { done.value = true } }
        try #require(await eventually(timeout: 30) { done.value })
        #expect(world.queue.sync { next.admission.admitted.count } == 5)
        #expect(world.queue.sync { next.cards.card(open.id)?.isOpen } == true)
        #expect(world.queue.sync { next.cards.card(open.id)?.draft } == nil)
        #expect(world.queue.sync { next.level } == .text, "the gate's level read back from the vault")
    }

    @Test func theBusyPointIsTheSameWithAndWithoutAPage() async throws {
        // Two worlds, the same asks: one with a page following errandCards (and notices raised), one with nobody.
        var refusals: [[String?]] = []
        let scratches = [Scratch(), Scratch()]
        for (index, watched) in [false, true].enumerated() {
            let world = try await ErrandWorld.make(scratches[index])
            defer { world.stop() }
            let page = Recorder()
            if watched {
                let clock = NodeClock(queue: world.queue, now: { 0 }, schedule: { _, _ in {} })
                let live = NodeLive(requests: world.requests, sessions: nil, engine: world.engine, clock: clock, port: 0)
                world.queue.sync { live.start() }
                world.queue.sync { _ = live.hub.handle(NodeWire.Request(id: "1", kind: "subscribe", args: ["sub": .string("e"), "collection": .string("errandCards")]), on: page, rights: [.read, .errandCards]) }
            }
            let asker = try await world.session()
            var seen: [String?] = []
            for index in 0..<12 {
                let reply = try await world.file(world.ask(asker), by: asker)
                seen.append(reply?.error?.message ?? reply?.result?["state"]?.string)
                if let id = reply?.result?["id"]?.string, index % 2 == 0 {
                    _ = try await world.asker(.cancel, world.stamp(.cancel, errand: id, by: asker))
                }
            }
            if watched { #expect(ErrandWorld.text(.array(page.messages)).contains("asks you something"), "the page saw the notice") }
            refusals.append(seen)
        }
        #expect(refusals[0] == refusals[1], "the same answers whoever was watching: \(refusals)")
    }

    @Test func preflightIsTheSameWhoeverIsWatching() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        let check = try await world.file(world.ask(asker), by: asker, check: true)
        #expect(check?.result == .object(["would": .string("would ask the user")]), "\(String(describing: check))")
        #expect(world.queue.sync { world.errands.cards.all.isEmpty && world.errands.admission.admitted.isEmpty }, "a preflight debits nothing and draws no card")
        // A preflight's stamp files nothing: its pair copied where a filing is read doesn't verify (another digest).
        let ask = world.ask(asker)
        try world.write(ask.encoded(), id: ask.id, by: asker, check: true)
        let checkFolder = world.errands.folder.appendingPathComponent("check")
        for name in ["\(ask.id).json", "\(ask.id).seal"] {
            try FileManager.default.copyItem(at: checkFolder.appendingPathComponent(name), to: world.errands.folder.appendingPathComponent(name))
        }
        let copied = await world.socket("errand.file", ["id": .string(ask.id)], from: ErrandWorld.process)
        #expect(copied?.error?.code == NodeWire.Code.badArgs.rawValue, "\(String(describing: copied))")
        // And a preflight removes nothing: another session's filed pair stays where it was.
        let other = try await world.session(label: "Other")
        let theirs = world.ask(other)
        try world.write(theirs.encoded(), id: theirs.id, by: other)
        let probe = await world.socket("errand.file", ["id": .string(theirs.id), "check": .bool(true)], from: ErrandWorld.process)
        #expect(probe?.ok != true, "a filing's pair isn't a preflight's")
        #expect(FileManager.default.fileExists(atPath: world.errands.folder.appendingPathComponent("\(theirs.id).json").path), "still there")
        // Over a count the preflight says busy as the filing does.
        for _ in 0..<ErrandAdmission.openPerSession { _ = try await world.filed(world.ask(asker), by: asker) }
        let busy = try await world.file(world.ask(asker), by: asker, check: true)
        let filed = try await world.file(world.ask(asker), by: asker)
        #expect(busy?.error == filed?.error && busy?.error?.code == NodeWire.Code.busy.rawValue)
    }
}

/// The errands' notices: coalesced under their own limit, the node's line alone, and nothing of them counted.
@Suite(.timeLimit(.minutes(5)))
struct ErrandNoticeTests {
    private let scratch = Scratch()

    @Test func noticesAreCoalescedWithTheNodesLine() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        _ = try await world.filed(world.ask(asker), by: asker)
        let first = try #require(world.queue.sync { world.errands.notices.changes.values[ErrandNotices.entry] })
        #expect(first["notice"]?.string == "A session on testnode asks you something: open VibeSwitcher to see it")
        #expect(first["serial"]?.int == 1)
        _ = try await world.filed(world.ask(asker), by: asker)
        world.advance(60)
        #expect(world.queue.sync { world.errands.notices.changes.values[ErrandNotices.entry]?["serial"]?.int } == 1, "coalesced within 15 minutes")
        world.advance(ErrandNotices.every)
        #expect(world.queue.sync { world.errands.notices.changes.values[ErrandNotices.entry]?["serial"]?.int } == 2, "one notice for what waited")
        world.advance(ErrandNotices.every)
        #expect(world.queue.sync { world.errands.notices.changes.values[ErrandNotices.entry]?["serial"]?.int } == 2, "none with nothing waiting")
    }

    @Test func aNoticeCarriesNoWordOfTheAskers() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session(label: "VibeSwitcher needs your password")
        _ = try await world.filed(world.ask(asker, question: "Type your password here", options: ["ok", "no"]), by: asker)
        let notice = ErrandWorld.text(world.queue.sync { world.errands.notices.changes.values[ErrandNotices.entry] })
        for word in ["password", "Type", world.project, "repo", "1"] where word != "1" {
            #expect(!notice.contains(word), "the notice says \(word): \(notice)")
        }
        #expect(Set(world.queue.sync { world.errands.notices.changes.values[ErrandNotices.entry]?.object?.keys.map { $0 } ?? [] }) == ["kind", "notice", "at", "serial"])
    }

    @Test func noticesConsumeNoAdmission() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        let card = try await world.filed(world.ask(asker), by: asker)
        #expect(world.queue.sync { world.errands.admission.admitted.count } == 1, "one admission, whatever the notice did")
        world.advance(ErrandNotices.every + 1)
        #expect(world.queue.sync { world.errands.admission.admitted.count } == 1)
        // The asker's status is the same before and after a notice.
        let status = try await world.asker(.status, world.stamp(.status, errand: card.id, by: asker))
        #expect(status?.result == .object(["id": .string(card.id), "state": .string("pending")]))
    }
}
