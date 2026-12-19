import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// The node reads only what the session host stamped, and a status or cancel stamp is good once, for a minute, for its
/// asker (the vault's side of the stamp: `VibeCoreTests/ErrandStampTests`).
@Suite(.timeLimit(.minutes(5)))
struct ErrandStampTests {
    private let scratch = Scratch()

    @Test func aRequestWithoutTheHostsStampIsNeverRead() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        try VibePaths.ensurePrivate(world.errands.folder)
        // No stamp at all; a stamp the filer made itself (the right digest, a seal of its own); a host's stamp for other bytes.
        let bare = world.ask(asker)
        try VibePaths.writePrivate(bare.encoded(), to: world.errands.folder.appendingPathComponent("\(bare.id).json"))
        let forged = world.ask(asker)
        let made = ErrandStamp(session: asker.id.uuidString, startedAt: asker.startedAt.timeIntervalSince1970, role: .user, project: world.project,
                               isYours: true, digest: WalletStamp.digest(forged.encoded()), seal: String(repeating: "0", count: 64))
        try VibePaths.writePrivate(JSONEncoder().encode(made), to: world.errands.folder.appendingPathComponent("\(forged.id).seal"))
        try VibePaths.writePrivate(forged.encoded(), to: world.errands.folder.appendingPathComponent("\(forged.id).json"))
        let swapped = world.ask(asker)
        try world.write(world.ask(asker).encoded(), id: swapped.id, by: asker)
        try VibePaths.writePrivate(swapped.encoded(), to: world.errands.folder.appendingPathComponent("\(swapped.id).json"))
        for id in [bare.id, forged.id, swapped.id] {
            let reply = await world.socket("errand.file", ["id": .string(id)], from: ErrandWorld.process)
            #expect(reply?.error?.code == NodeWire.Code.badArgs.rawValue, "\(String(describing: reply))")
        }
        // A stamp the host made for one session, on a request naming another: refused, never shown as the other's.
        let other = try await world.session(label: "Other")
        var claims = world.ask(asker)
        claims.session = other.id.uuidString.lowercased()
        try world.write(claims.encoded(), id: claims.id, by: asker)
        let claimed = await world.socket("errand.file", ["id": .string(claims.id)], from: ErrandWorld.process)
        #expect(claimed?.error?.code == NodeWire.Code.badArgs.rawValue)
        #expect(world.queue.sync { world.errands.cards.all.isEmpty })
    }

    @Test func aStatusStampIsGoodOnce() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        let card = try await world.filed(world.ask(asker), by: asker)
        let stamp = try world.stamp(.status, errand: card.id, by: asker)
        #expect(try await world.asker(.status, stamp)?.result?["state"]?.string == "pending")
        #expect(try await world.asker(.status, stamp)?.error?.code == NodeWire.Code.gone.rawValue, "a replay is gone")
        #expect(try await world.asker(.status, world.stamp(.status, errand: card.id, by: asker))?.ok == true, "a fresh stamp is good")
        // A status stamp cancels nothing, a cancel stamp is no status's.
        let status = try world.stamp(.status, errand: card.id, by: asker)
        #expect(try await world.asker(.cancel, status)?.error?.code == NodeWire.Code.badArgs.rawValue)
        #expect(world.card(card.id)?.isOpen == true)
    }

    @Test func aStaleStatusStampIsRefused() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        let card = try await world.filed(world.ask(asker), by: asker)
        let stamp = try world.stamp(.cancel, errand: card.id, by: asker)
        world.queue.sync { world.errands.awakeNow = { Platform.Clock.awakeSeconds() + Errands.stampLife + 5 } }
        #expect(try await world.asker(.cancel, stamp)?.error?.code == NodeWire.Code.gone.rawValue)
        #expect(world.card(card.id)?.isOpen == true)
        world.queue.sync { world.errands.awakeNow = { Platform.Clock.awakeSeconds() } }
        #expect(try await world.asker(.cancel, world.stamp(.cancel, errand: card.id, by: asker))?.result?["state"]?.string == "cancelled")
        world.settled()
        #expect(world.posted.value.isEmpty, "a cancel is the asker's own: nothing is told it")
    }

    /// A pair is its own request's: filed under another id (a pair copied to a name a racer knows), it is refused and
    /// nothing is admitted (the slice's review, the bounded exposure of racing another filer's pair).
    @Test func aPairFiledUnderAnotherIdIsRefused() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        let ask = world.ask(asker)
        let other = UUID().uuidString.lowercased()
        try world.write(ask.encoded(), id: other, by: asker)
        let reply = await world.socket("errand.file", ["id": .string(other)], from: ErrandWorld.process)
        #expect(reply?.error?.code == NodeWire.Code.badArgs.rawValue && reply?.error?.message.contains("another id") == true, "\(String(describing: reply))")
        #expect(world.queue.sync { world.errands.cards.all.isEmpty })
        // The request under its own id is still admitted once.
        #expect(try await world.file(ask, by: asker)?.ok == true)
    }

    /// A spent status stamp stays spent (the review's finding 6): across a server restart within its minute (a stamp
    /// made before this server started is dead, its nonce being the predecessor's to remember), and across wall-clock
    /// steps (judged and its nonce kept on the awake clock, which no step moves). An unspent stamp of a session that
    /// ended is gone too: the asker must be live now, as the process the stamp names.
    @Test func aSpentStampStaysSpent() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        let card = try await world.filed(world.ask(asker, decideIn: 600), by: asker)
        let gone = NodeWire.Code.gone.rawValue
        // A restart: a new server's memory (no nonce) and its start after the stamp.
        let before = try world.stamp(.status, errand: card.id, by: asker)
        #expect(try await world.asker(.status, before)?.ok == true)
        world.queue.sync {
            world.errands.nonces = [:]
            world.errands.startedAwake = Platform.Clock.awakeSeconds()
        }
        #expect(try await world.asker(.status, before)?.error?.code == gone, "spent before the restart: dead after it")
        let fresh = try world.stamp(.status, errand: card.id, by: asker)
        #expect(try await world.asker(.status, fresh)?.ok == true, "a stamp made since is good")
        // Wall-clock steps: forward a day (a sweep forgets nothing a stamp could still be good for), then back.
        for step in [86_400.0, -86_400.0] {
            world.queue.sync {
                world.errands.now = { Date().addingTimeInterval(step) }
                world.errands.sweep()
            }
            #expect(try await world.asker(.status, fresh)?.error?.code == gone, "a step of \(step) s revives nothing")
        }
        world.queue.sync { world.errands.now = { world.clock.value } }
        // Its nonce forgotten only once the stamp is past its life on the awake clock: still gone.
        world.queue.sync {
            world.errands.awakeNow = { Platform.Clock.awakeSeconds() + Errands.stampLife * 3 }
            world.errands.sweep()
            #expect(world.errands.nonces[card.id] == nil, "forgotten on the awake clock")
        }
        #expect(try await world.asker(.status, fresh)?.error?.code == gone, "too old to be good, its nonce forgotten or not")
        world.queue.sync { world.errands.awakeNow = { Platform.Clock.awakeSeconds() } }
        // An unspent stamp of an asker no longer live (the host lists it ended): gone.
        let unspent = try world.stamp(.status, errand: card.id, by: asker)
        let sessions = world.queue.sync { world.errands.sessions }
        world.queue.sync { world.errands.sessions = { sessions().filter { $0.id != asker.id } } }
        #expect(try await world.asker(.status, unspent)?.error?.code == gone)
        world.queue.sync { world.errands.sessions = sessions }
    }

    /// The delivery's second lookup, at the engine's turn, is by the stamped start too: a session under the asker's id
    /// with another start gets nothing (the review's finding 6, `Delivery.swift`'s lookup by id alone).
    @Test func theEnginesDeliveryChecksTheStampedStart() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        let went = Locked<SessionDelivery?>(nil)
        world.engine.tell("The user answered your question x.", from: .errand("local:errand:x"), session: asker.id,
                          startedAt: asker.startedAt.timeIntervalSince1970 + 5) { went.value = $0 }
        try #require(await eventually(timeout: 30) { went.value != nil })
        #expect(went.value == .ended, "\(String(describing: went.value))")
    }

    /// An admission asks the host for the asker's facts now (the review's finding 8): a stamp made while the session was
    /// the user's own asks nothing once another process typed into it, nor once the session's role changed, nor once the
    /// host runs it no more.
    @Test func anAdmissionRechecksTheAskersStanding() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        func filed(_ ask: ErrandAsk) async -> NodeWire.Reply? {
            await world.socket("errand.file", ["id": .string(ask.id)], from: ErrandWorld.process)
        }
        // Stamped as the user's own; typed into by another process before the node read it.
        let typedInto = world.ask(asker)
        try world.write(typedInto.encoded(), id: typedInto.id, by: asker)
        world.yours.mutate { $0[asker.id] = false }
        let first = await filed(typedInto)
        #expect(first?.error?.code == NodeWire.Code.role.rawValue && first?.error?.message.contains("isn't as it was") == true, "\(String(describing: first))")
        world.yours.mutate { $0[asker.id] = true }
        // Stamped as the user's own; made a worker of the team before the node read it.
        let shown = world.ask(asker, kind: .uiShow)
        try world.write(shown.encoded(), id: shown.id, by: asker)
        let lead = try await world.session(label: "Lead · repo")
        try await world.makeLead(lead)
        try await world.makeWorker(asker, lead: lead)
        let second = await filed(shown)
        #expect(second?.error?.code == NodeWire.Code.role.rawValue && second?.error?.message.contains("isn't as it was") == true, "\(String(describing: second))")
        // The host can't say (it runs the session no more, or doesn't answer): refused.
        let other = try await world.session(label: "Other")
        let unknown = world.ask(other)
        try world.write(unknown.encoded(), id: unknown.id, by: other)
        world.queue.sync { world.errands.currentFacts = { _ in throw LeadVault.Refused("The session host doesn't run that session now.") } }
        #expect(await filed(unknown)?.error?.code == NodeWire.Code.gone.rawValue)
        #expect(world.queue.sync { world.errands.cards.all.isEmpty })
    }
}
