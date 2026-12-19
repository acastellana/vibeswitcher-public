import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// The shows' gate (the errands design's slice 1a): off in source (`ShowGate.reviewed` false, which only a later one-line
/// commit after the code's independent review flips), off by default in the vault, independent of the errands' gate; while
/// off, every show kind is refused or empty in plain words; lowered, the tray empties at that turn and nothing filed after
/// it is taken; raised again, nothing comes back.
@Suite(.timeLimit(.minutes(5)))
struct ShowGateTests {
    private let scratch = Scratch()

    /// Pinned: this build's shows are reviewed (the switch-on commit changed this line with the constant; reverting that
    /// commit alone puts both back).
    @Test func reviewedIsTrueInSource() throws {
        #expect(ShowGate.reviewed == true)
        let source = try String(contentsOfFile: #filePath.replacingOccurrences(of: "Tests/VibeNodeTests/ShowGateTests.swift",
                                                                               with: "Sources/VibeCore/ShowGate.swift"), encoding: .utf8)
        #expect(source.contains("public static let reviewed = true"))
        #expect(Shows(queue: DispatchQueue(label: "t"), root: scratch.url("r"), note: { _ in }).reviewed == true, "the server's seam starts at the source's")
    }

    @Test func aStoredTextIsOffUnreviewed() {
        #expect(ShowGate.honoured(stored: "text", reviewed: false) == .off)
        #expect(ShowGate.honoured(stored: "text", reviewed: true) == .text)
        #expect(ShowGate.honoured(stored: "images", reviewed: true) == .off)
        #expect(ShowGate.honoured(stored: nil, reviewed: true) == .off)
    }

    @Test func offRefusesEveryShowKindInPlainWords() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let session = try await world.session()
        _ = try await world.file(world.request(session), by: session)
        let item = try #require(world.held.first)
        for (reviewed, stored) in [(false, "text"), (true, "off"), (true, nil as String?)] {
            world.queue.sync {
                world.shows.reviewed = reviewed
                world.shows.gateChanged(stored: stored)
            }
            let filed = try await world.file(world.request(session), by: session)
            #expect(filed?.error?.code == "off" && filed?.error?.message == "showing sessions' text is off on this node", "\(String(describing: filed))")
            #expect(await world.socket("show.file", ["gate": .bool(true)], from: ErrandWorld.process)?.result?["on"]?.bool == false)
            let listed = await world.socket("show.list", [:])
            #expect(listed?.result?["shows"]?.array == [] && listed?.result?["on"]?.bool == false)
            #expect(await world.dismiss(item.id)?.error?.code == "off")
            #expect(world.held.isEmpty)
        }
    }

    @Test func loweringEmptiesTheTray() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let live = world.live()
        let page = Recorder()
        world.queue.sync { _ = live.hub.handle(NodeWire.Request(id: "1", kind: "subscribe", args: ["sub": .string("s"), "collection": .string("shows")]), on: page, rights: [.read, .shows]) }
        let session = try await world.session()
        _ = try await world.file(world.request(session), by: session)
        let item = try #require(world.held.first)
        try #require(await eventually(timeout: 30) { ShowWorld.text(.array(page.messages)).contains(item.id) })
        // Lowered by the user's `set show off` in a terminal.
        let off = await world.socket("set", ["key": .string("show"), "value": .string("off")])
        #expect(off?.ok == true, "\(String(describing: off))")
        #expect(world.held.isEmpty)
        try #require(await eventually(timeout: 30) { page.messages.contains { ($0["changes"]?.array ?? []).contains { $0["id"]?.string == item.id && $0["value"] == .null } } })
        withExtendedLifetime(live) {}
    }

    /// A lowering's removals are in the live stream at the turn it is made (round seven's finding 2): a page's
    /// subscription queued before the lowering ran, and served right after it, gets a snapshot without the show, and
    /// the very next message is that snapshot (no convergence waited for). The same through the user's `set show off`,
    /// whose reply comes only after the stream holds nothing.
    @Test func aSubscriptionQueuedAcrossALoweringSeesNothing() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let live = world.live()
        let session = try await world.session()
        _ = try await world.file(world.request(session), by: session)
        let item = try #require(world.held.first)
        let hub = live.hub
        try #require(world.queue.sync { hub.seq(of: LiveHub.showCollection) } > 0)
        func subscribe(_ page: Recorder) {
            _ = hub.handle(NodeWire.Request(id: "1", kind: "subscribe", args: ["sub": .string("s"), "collection": .string("shows")]), on: page, rights: [.read, .shows])
        }
        let late = Recorder()
        world.queue.sync {
            world.queue.async { world.shows.gateChanged(stored: "off") }
            world.queue.async { subscribe(late) }
        }
        try #require(await eventually(timeout: 30) { late.messages.contains { $0["kind"]?.string == "snapshot" } })
        let snapshot = try #require(late.messages.first { $0["kind"]?.string == "snapshot" })
        #expect(!ShowWorld.text(snapshot).contains(item.id), "the snapshot after a lowering holds the lowered show: \(snapshot)")
        #expect(!ShowWorld.text(.array(late.messages)).contains(item.id))

        // Through `set show off`: when its reply comes, a subscription served at once sees nothing.
        world.queue.sync { world.shows.gateChanged(stored: "text") }
        _ = try await world.file(world.request(session), by: session)
        let second = try #require(world.held.first)
        let afterSet = Recorder()
        let reply = Locked<NodeWire.Reply?>(nil)
        let request = NodeWire.Request(id: "set", kind: "set", args: ["key": .string("show"), "value": .string("off")], action: UUID().uuidString.lowercased())
        let requests = world.requests
        world.queue.async { requests.handle(request, from: CardWorld.user) { answered in reply.value = answered; subscribe(afterSet) } }
        try #require(await eventually(timeout: 30) { reply.value != nil && afterSet.messages.contains { $0["kind"]?.string == "snapshot" } })
        #expect(reply.value?.ok == true, "\(String(describing: reply.value))")
        #expect(!ShowWorld.text(.array(afterSet.messages)).contains(second.id), "subscribed as the lowering is acknowledged: \(afterSet.messages)")
        withExtendedLifetime(live) {}
    }

    /// A dismissal's reply names the stream's `seq` with the removal in it (round seven's finding 2): the stream's `seq`
    /// at the reply is the one the reply gives, and nothing after it changes it.
    @Test func aDismissalsAppliedIncludesItsRemoval() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let live = world.live()
        let session = try await world.session()
        _ = try await world.file(world.request(session), by: session)
        let item = try #require(world.held.first)
        let hub = live.hub
        let request = NodeWire.Request(id: "d", kind: "show.dismiss", args: ["show": .string(item.id)], action: UUID().uuidString.lowercased())
        let requests = world.requests
        let (applied, before) = world.queue.sync { () -> (Int?, Int) in
            let before = hub.seq(of: LiveHub.showCollection)
            var applied: Int?
            requests.showDismiss(request) { applied = $0.result?["applied"]?[LiveHub.showCollection]?.int }
            return (applied, before)
        }
        // Whatever was queued after the reply has run.
        world.queue.sync {}
        world.queue.sync {}
        let after = world.queue.sync { hub.seq(of: LiveHub.showCollection) }
        #expect(applied == before + 1 && applied == after, "applied \(String(describing: applied)), before \(before), after \(after)")
        let page = Recorder()
        world.queue.sync { _ = hub.handle(NodeWire.Request(id: "1", kind: "subscribe", args: ["sub": .string("s"), "collection": .string("shows")]), on: page, rights: [.read, .shows]) }
        #expect(!ShowWorld.text(.array(page.messages)).contains(item.id))
        withExtendedLifetime(live) {}
    }

    /// `off` then `text`, the second sent before the engine applies the first's result (round nine's item A): the lowering
    /// was written, so its clearing stands though a raise superseded it; a page subscribing after both sees none of the
    /// shows from before the lowering, and nothing of them comes back.
    @Test func aSupersededLoweringStillEmptiesTheTray() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let live = world.live()
        let session = try await world.session()
        _ = try await world.file(world.request(session), by: session)
        let item = try #require(world.held.first)
        let (lowered, raised) = (Locked<Result<String, Error>?>(nil), Locked<Result<String, Error>?>(nil))
        // Both begun in one turn of the engine (as `set show` begins each once recorded): neither vault result is applied
        // before the second set begins.
        world.queue.sync {
            world.shows.set(level: "off") { lowered.value = $0 }
            world.shows.set(level: "text") { raised.value = $0 }
        }
        try #require(await eventually(timeout: 30) { lowered.value != nil && raised.value != nil })
        #expect((try? lowered.value?.get()) == "off" && (try? raised.value?.get()) == "text")
        #expect(world.queue.sync { world.shows.level } == .text)
        #expect(world.held.isEmpty, "the lowering's clearing stands")
        let fresh = Recorder()
        world.queue.sync { _ = live.hub.handle(NodeWire.Request(id: "1", kind: "subscribe", args: ["sub": .string("s"), "collection": .string("shows")]), on: fresh, rights: [.read, .shows]) }
        try #require(await eventually(timeout: 30) { fresh.messages.contains { $0["kind"]?.string == "snapshot" } })
        #expect(!ShowWorld.text(.array(fresh.messages)).contains(item.id), "a fresh subscriber gets none of the old shows")
        withExtendedLifetime(live) {}
    }

    /// The same shape on the vault's read (found while there, round nine): a read that saw `off`, superseded by a `set show
    /// text` begun before its result is applied, still empties the tray: the level was off when it was read.
    @Test func aSupersededReadOfOffStillEmptiesTheTray() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let session = try await world.session()
        _ = try await world.file(world.request(session), by: session)
        let item = try #require(world.held.first)
        // The vault keeps off (lowered elsewhere: another server of this host's); its read holds once it has read it.
        let memory = world.memory
        _ = try memory.client.setShows(level: "off")
        let (holding, release, reading) = (Locked(true), DispatchSemaphore(value: 0), Locked(false))
        world.queue.sync {
            world.shows.vaultV2 = LeadVaultV2Client { request in
                let reply = memory.answer(request)
                if case .shows = request, holding.value {
                    holding.value = false
                    reading.value = true
                    release.wait()
                }
                return reply
            }
        }
        world.queue.sync { world.shows.refreshLevel() }
        try #require(await eventually(timeout: 30) { reading.value }, "the read took off and holds")
        // A `set show text` begun while the read holds (its write queued behind the read on the vault's worker).
        let raised = Locked<Result<String, Error>?>(nil)
        world.queue.sync { world.shows.set(level: "text") { raised.value = $0 } }
        release.signal()
        try #require(await eventually(timeout: 30) { raised.value != nil })
        world.shows.work.sync {}
        world.queue.sync {}
        #expect((try? raised.value?.get()) == "text")
        #expect(world.queue.sync { world.shows.level } == .text)
        #expect(!world.held.contains { $0.id == item.id }, "the show held before the read of off is gone")
    }

    /// A set whose vault write fails (or whose reply is lost) leaves the engine's level as the vault keeps it, read again
    /// (the blind check of round nine): never the level from before, which status and settings would report.
    @Test func aFailedSetReadsTheVaultAgain() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let memory = world.memory
        // The vault keeps off (lowered elsewhere); the engine still thinks text. The next write fails.
        _ = try memory.client.setShows(level: "off")
        world.queue.sync {
            world.shows.vaultV2 = LeadVaultV2Client { request in
                if case .setShows = request { throw LeadVault.Refused("the vault didn't answer") }
                return memory.answer(request)
            }
        }
        #expect(world.queue.sync { world.shows.level } == .text)
        let raised = Locked<Result<String, Error>?>(nil)
        world.queue.sync { world.shows.set(level: "text") { raised.value = $0 } }
        try #require(await eventually(timeout: 30) { raised.value != nil })
        world.shows.work.sync {}
        world.queue.sync {}
        #expect((try? raised.value?.get()) == nil, "the write failed")
        #expect(world.queue.sync { world.shows.level } == .off, "the engine's level is the vault's, read again")
    }

    /// `off` then `text` queued, the vault committing `off` but its reply lost (it throws after committing), the raise then
    /// completing (round ten): an attempted lowering empties the tray whatever its outcome, so a fresh snapshot holds none
    /// of the shows from before it; the level reported is the vault's.
    @Test func aLoweringWhoseReplyIsLostStillEmptiesTheTray() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let live = world.live()
        let session = try await world.session()
        _ = try await world.file(world.request(session), by: session)
        let item = try #require(world.held.first)
        let memory = world.memory
        world.queue.sync {
            world.shows.vaultV2 = LeadVaultV2Client { request in
                let reply = memory.answer(request)
                if case .setShows(level: "off") = request { throw LeadVault.Refused("the host didn't answer in time") }
                return reply
            }
        }
        let (lowered, raised) = (Locked<Result<String, Error>?>(nil), Locked<Result<String, Error>?>(nil))
        world.queue.sync {
            world.shows.set(level: "off") { lowered.value = $0 }
            world.shows.set(level: "text") { raised.value = $0 }
        }
        try #require(await eventually(timeout: 30) { lowered.value != nil && raised.value != nil })
        world.shows.work.sync {}
        world.queue.sync {}
        #expect((try? lowered.value?.get()) == nil && (try? raised.value?.get()) == "text")
        #expect(try memory.client.shows() == "text" && world.queue.sync { world.shows.level } == .text, "the level reported is the vault's")
        #expect(world.held.isEmpty, "the attempted lowering emptied the tray")
        let fresh = Recorder()
        world.queue.sync { _ = live.hub.handle(NodeWire.Request(id: "1", kind: "subscribe", args: ["sub": .string("s"), "collection": .string("shows")]), on: fresh, rights: [.read, .shows]) }
        try #require(await eventually(timeout: 30) { fresh.messages.contains { $0["kind"]?.string == "snapshot" } })
        #expect(!ShowWorld.text(.array(fresh.messages)).contains(item.id), "a fresh snapshot holds none of the old shows")
        withExtendedLifetime(live) {}
    }

    /// A lowering whose write failed and wasn't committed (round ten): the tray is still emptied (an attempted lowering is
    /// off whatever its outcome), and the level reported is the vault's, still `text`.
    @Test func aFailedUncommittedLoweringStillEmptiesTheTray() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let session = try await world.session()
        _ = try await world.file(world.request(session), by: session)
        let memory = world.memory
        world.queue.sync {
            world.shows.vaultV2 = LeadVaultV2Client { request in
                if case .setShows(level: "off") = request { throw LeadVault.Refused("the vault refused the write") }
                return memory.answer(request)
            }
        }
        let lowered = Locked<Result<String, Error>?>(nil)
        world.queue.sync { world.shows.set(level: "off") { lowered.value = $0 } }
        try #require(await eventually(timeout: 30) { lowered.value != nil })
        world.shows.work.sync {}
        world.queue.sync {}
        #expect((try? lowered.value?.get()) == nil)
        #expect(try memory.client.shows() == "text" && world.queue.sync { world.shows.level } == .text, "the level reported is the vault's")
        #expect(world.held.isEmpty, "the attempted lowering emptied the tray")
    }

    /// A read of the vault's level under way (a welcome's refresh, which read `text`) never undoes the user's lowering
    /// that is acknowledged after it (round five's finding 1, for shows): both vault calls go on one serial queue, applied
    /// in order, and a read begun before a set is never applied over it. Each guard alone holds; with both taken away,
    /// the stale read lands last and raises the gate again.
    @Test func aVaultReadInFlightNeverUndoesALowering() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let session = try await world.session()
        _ = try await world.file(world.request(session), by: session)
        #expect(world.held.count == 1)
        // The vault's reads of the level hold once they have read it, until released.
        let (memory, holding, release, reading) = (world.memory, Locked(true), DispatchSemaphore(value: 0), Locked(false))
        world.queue.sync {
            world.shows.vaultV2 = LeadVaultV2Client { request in
                let reply = memory.answer(request)
                if case .shows = request, holding.value {
                    holding.value = false
                    reading.value = true
                    release.wait()
                }
                return reply
            }
        }
        world.queue.sync { world.shows.refreshLevel() }
        try #require(await eventually(timeout: 30) { reading.value }, "the read took text and holds")
        // The user's `set show off`, acknowledged when it lands.
        let lowered = Locked<NodeWire.Reply?>(nil)
        world.queue.async {
            world.requests.handle(NodeWire.Request(id: "off", kind: "set", args: ["key": .string("show"), "value": .string("off")],
                                                   action: UUID().uuidString.lowercased()), from: CardWorld.user) { lowered.value = $0 }
        }
        world.queue.sync {}
        release.signal()
        try #require(await eventually(timeout: 30) { lowered.value != nil })
        #expect(lowered.value?.ok == true, "\(String(describing: lowered.value))")
        // Every result in: the work queue drained, then the engine's queue.
        world.shows.work.sync {}
        world.queue.sync {}
        #expect(world.queue.sync { world.shows.level } == .off, "the acknowledged lowering stands")
        #expect(world.held.isEmpty)
        #expect(try await world.file(world.request(session), by: session)?.error?.code == "off")

        // The same interleaving made certain (the serial queue would otherwise order it): a read that took `text` is held
        // while a set lands on the engine's queue (as `Shows.set` applies one); released, the read isn't applied over it.
        world.queue.sync { world.shows.gateChanged(stored: "text") }
        _ = try memory.client.setShows(level: "text")
        holding.value = true
        reading.value = false
        world.queue.sync { world.shows.refreshLevel() }
        try #require(await eventually(timeout: 30) { reading.value })
        world.queue.sync {
            world.shows.gateGeneration += 1
            world.shows.gateChanged(stored: "off")
        }
        release.signal()
        world.shows.work.sync {}
        world.queue.sync {}
        #expect(world.queue.sync { world.shows.level } == .off, "a read begun before the set isn't applied over it")
    }

    @Test func theErrandGateOpensNoShowAndTheShowGateNoErrand() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let session = try await world.session()
        // Errands on, shows off: no show.
        world.queue.sync {
            world.errands.reviewed = true
            world.errands.stored = "text"
            world.shows.gateChanged(stored: "off")
        }
        #expect(try await world.file(world.request(session), by: session)?.error?.code == "off")
        #expect(await world.socket("errand.file", ["gate": .bool(true)], from: ErrandWorld.process)?.result?["on"]?.bool == true)
        // Shows on, errands off: no errand, and the setting of one leaves the other's level alone in the vault.
        world.queue.sync {
            world.errands.reviewed = false
            world.shows.gateChanged(stored: "text")
        }
        #expect(await world.socket("errand.file", ["gate": .bool(true)], from: ErrandWorld.process)?.result?["on"]?.bool == false)
        #expect(try await world.file(world.request(session), by: session)?.result?["state"]?.string == "shown")
        _ = try world.memory.client.setErrands(level: "text")
        #expect(try world.memory.client.shows() == "text")
        _ = try world.memory.client.setShows(level: "off")
        #expect(try world.memory.client.errands().level == "text")
    }

    /// E1, the design read's first check: every kind, the gate probe and the subscription with both gates and both stored
    /// settings varied independently; unreviewed plus a stored `text` stays off; only the terminal raises; lowering clears
    /// connected views and stops a filing in flight at that turn; raising again revives nothing.
    @Test func everyKindProbeAndSubscriptionAcrossBothGates() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let session = try await world.session()
        let levels: [String?] = [nil, "off", "text"]
        for showsReviewed in [false, true] {
            for showsStored in levels {
                for errandsReviewed in [false, true] {
                    for errandsStored in levels {
                        let label = "shows \(showsReviewed)/\(showsStored ?? "nil"), errands \(errandsReviewed)/\(errandsStored ?? "nil")"
                        world.restart()
                        // A live hub on this server's shows (a restart is a new server).
                        let live = world.live()
                        world.queue.sync {
                            world.errands.reviewed = errandsReviewed
                            world.errands.stored = errandsStored
                            world.shows.reviewed = showsReviewed
                            world.shows.gateChanged(stored: showsStored)
                        }
                        let on = showsReviewed && showsStored == "text"
                        let errandsOn = errandsReviewed && errandsStored == "text"
                        #expect(await world.socket("show.file", ["gate": .bool(true)], from: ErrandWorld.process)?.result?["on"]?.bool == on, "\(label)")
                        #expect(await world.socket("errand.file", ["gate": .bool(true)], from: ErrandWorld.process)?.result?["on"]?.bool == errandsOn, "\(label)")
                        let filed = try await world.file(world.request(session), by: session)
                        #expect(on ? filed?.result?["state"]?.string == "shown" : filed?.error?.code == "off", "\(label): \(String(describing: filed))")
                        let listed = await world.socket("show.list", [:])
                        #expect(listed?.result?["shows"]?.array?.count == (on ? 1 : 0) && listed?.result?["on"]?.bool == on, "\(label)")
                        let page = Recorder()
                        world.queue.sync { _ = live.hub.handle(NodeWire.Request(id: "1", kind: "subscribe", args: ["sub": .string("s"), "collection": .string("shows")]), on: page, rights: [.read, .shows]) }
                        world.queue.sync {}
                        let item = world.held.first
                        if let item { #expect(on && ShowWorld.text(.array(page.messages)).contains(item.id), "\(label)") }
                        let dismissed = await world.dismiss(item?.id ?? "local:show:none")
                        #expect(on ? dismissed?.result?["dismissed"]?.bool == true : dismissed?.error?.code == "off", "\(label)")
                        withExtendedLifetime(live) {}
                    }
                }
            }
        }
        // Only the terminal raises: a session's set is the user's voice it isn't; a page's raise is refused; unreviewed, the
        // terminal's is refused in plain words; reviewed, it is kept in the vault.
        world.restart()
        world.queue.sync { world.shows.reviewed = false; world.shows.gateChanged(stored: "off") }
        _ = try world.memory.client.setShows(level: "off")
        #expect(await world.socket("set", ["key": .string("show"), "value": .string("text")])?.error?.message == ShowGate.notReviewed)
        world.queue.sync { world.shows.reviewed = true }
        #expect(await world.socket("set", ["key": .string("show"), "value": .string("text")], from: ErrandWorld.process)?.error?.code == "voice")
        #expect(world.queue.sync { world.requests.pageSetRefusal(NodeWire.Request(id: "p", kind: "set", args: ["key": .string("show"), "value": .string("text")])) } != nil)
        #expect(world.queue.sync { world.requests.pageSetRefusal(NodeWire.Request(id: "p", kind: "set", args: ["key": .string("show"), "value": .string("off")])) } == nil)
        #expect(try world.memory.client.shows() == "off" && world.queue.sync { world.shows.level } == .off, "nothing raised it")
        #expect(await world.socket("set", ["key": .string("show"), "value": .string("text")])?.ok == true)
        #expect(try world.memory.client.shows() == "text" && world.queue.sync { world.shows.level } == .text)

        // Lowering clears a connected view, and a filing whose read is under way when it lands isn't taken.
        let live = world.live()
        let page = Recorder()
        world.queue.sync { _ = live.hub.handle(NodeWire.Request(id: "1", kind: "subscribe", args: ["sub": .string("s"), "collection": .string("shows")]), on: page, rights: [.read, .shows]) }
        _ = try await world.file(world.request(session), by: session)
        let shown = try #require(world.held.first)
        try #require(await eventually(timeout: 30) { ShowWorld.text(.array(page.messages)).contains(shown.id) })
        let inFlight = world.request(session)
        let bytes = try inFlight.encoded()
        try world.publish(bytes, stamp: try world.stamp(bytes, id: inFlight.id, by: session), id: inFlight.id)
        let hold = DispatchSemaphore(value: 0)
        world.shows.work.async { hold.wait() }
        let reply = Locked<NodeWire.Reply?>(nil)
        world.queue.async { world.requests.handle(NodeWire.Request(id: "f", kind: "show.file", args: ["id": .string(inFlight.id)]), from: ErrandWorld.process) { reply.value = $0 } }
        world.queue.sync {}
        // Lowered at a turn of the engine's queue while the filing's read is under way (the vault's answer to a set is
        // applied at such a turn: `Shows.set`).
        world.queue.sync { world.shows.gateChanged(stored: "off") }
        hold.signal()
        try #require(await eventually(timeout: 30) { reply.value != nil })
        #expect(reply.value?.error?.code == "off", "a filing judged after the lowering's turn isn't taken: \(String(describing: reply.value))")
        #expect(world.held.isEmpty, "lowered: nothing held")
        try #require(await eventually(timeout: 30) { page.messages.contains { ($0["changes"]?.array ?? []).contains { $0["id"]?.string == shown.id && $0["value"] == .null } } })
        // Raised again (through the terminal's set): nothing comes back.
        #expect(await world.socket("set", ["key": .string("show"), "value": .string("text")])?.ok == true)
        #expect(world.held.isEmpty)
        #expect(await world.socket("show.list", [:])?.result?["shows"]?.array == [])
        withExtendedLifetime(live) {}
    }
}
