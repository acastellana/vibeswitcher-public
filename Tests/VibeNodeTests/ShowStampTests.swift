import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// A show is taken once per stamp the host made for it (the errands design's slice 1a, its changes after the design
/// read, 1): the stamp's own domain both ways, its op, its id the folder's, fresh on the awake clock and made since the
/// server started, the id unseen; a copy of the pair never gets a second admission, before or after a dismissal, a toggle
/// of the gate or a restart.
@Suite(.timeLimit(.minutes(5)))
struct ShowStampTests {
    private let scratch = Scratch()

    private func code(_ reply: NodeWire.Reply?) -> String? { reply?.error?.code }

    @Test func aShowPairIsNoErrandFilingOrCheck() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let session = try await world.session()
        let request = world.request(session)
        let bytes = try request.encoded()
        let stamp = try world.stamp(bytes, id: request.id, by: session)
        // As an errand's filing (errands folder, its digest of the bytes) and as an errand's preflight: neither reads it.
        #expect(stamp.digest != WalletStamp.digest(bytes) && stamp.digest != Errands.checkDigest(bytes))
        #expect(stamp.op == .show, "an errand filing's stamp binds no op, and `Errands.read` refuses one that does")
        // The show's very pair placed where the errand reader reads (its two files, under its id), for a filing and for a
        // preflight (the code review's E3: the reader was given no pair at all): both refuse it for its stamp's bytes.
        let errandFolder = scratch.url("errand-folder")
        try VibePaths.ensurePrivate(errandFolder)
        try VibePaths.writePrivate(bytes, to: errandFolder.appendingPathComponent("\(request.id).json"))
        try VibePaths.writePrivate(JSONEncoder().encode(stamp), to: errandFolder.appendingPathComponent("\(request.id).seal"))
        for check in [false, true] {
            let errandRead = Errands.read(folder: errandFolder, id: request.id, check: check, verify: { _ in [true] })
            guard case .failure(let refusal) = errandRead else {
                Issue.record("check \(check): an errand reader took a show's pair")
                continue
            }
            #expect("\(refusal)".contains("its stamp is for other bytes"), "check \(check): \(refusal)")
        }
        // And with the stamp's digest made an errand's (a forged copy): refused for its op, a show's.
        var asErrand = stamp
        asErrand.digest = WalletStamp.digest(bytes)
        try VibePaths.writePrivate(JSONEncoder().encode(asErrand), to: errandFolder.appendingPathComponent("\(request.id).seal"))
        guard case .failure(let refusal) = Errands.read(folder: errandFolder, id: request.id, check: false, verify: { _ in [true] }) else {
            Issue.record("an errand reader took a show's pair with an errand's digest")
            return
        }
        #expect("\(refusal)".contains("status or cancel stamp, not a filing's"), "\(refusal)")
    }

    @Test func anErrandPairIsNoShow() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let session = try await world.session()
        let request = world.request(session)
        let bytes = try request.encoded()
        // An errand filing's stamp (no op, its digest the bytes'): published as a show, it is no show.
        let filing = try world.stamp(bytes, id: request.id, by: session, digest: WalletStamp.digest(bytes), op: nil)
        try world.publish(bytes, stamp: filing, id: request.id)
        #expect(code(await world.socket("show.file", ["id": .string(request.id)], from: ErrandWorld.process)) == "gone")
        // One with the show's digest and no op: not a show stamp.
        let bare = try world.stamp(bytes, id: request.id, by: session, op: nil)
        try world.publish(bytes, stamp: bare, id: request.id)
        #expect(code(await world.socket("show.file", ["id": .string(request.id)], from: ErrandWorld.process)) == "gone")
        #expect(world.held.isEmpty)
    }

    @Test func anOpStampFilesNoShow() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let session = try await world.session()
        let request = world.request(session)
        let bytes = try request.encoded()
        for op in [ErrandStamp.Op.status, .cancel] {
            try world.publish(bytes, stamp: try world.stamp(bytes, id: request.id, by: session, op: op), id: request.id)
            #expect(code(await world.socket("show.file", ["id": .string(request.id)], from: ErrandWorld.process)) == "gone", "\(op)")
        }
        #expect(world.held.isEmpty)
    }

    @Test func aPairUnderAnotherIdIsRefused() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let session = try await world.session()
        let request = world.request(session)
        let bytes = try request.encoded()
        let other = UUID().uuidString.lowercased()
        // The stamp names the request's id; published under another folder name, it is that folder's no show.
        try world.publish(bytes, stamp: try world.stamp(bytes, id: request.id, by: session), id: other)
        #expect(code(await world.socket("show.file", ["id": .string(other)], from: ErrandWorld.process)) == "gone")
        // A stamp for this id over a request naming another: malformed.
        var renamed = request
        renamed.id = other
        let renamedBytes = try request.encoded()
        try world.publish(renamedBytes, stamp: try world.stamp(renamedBytes, id: other, by: session), id: other)
        #expect(code(await world.socket("show.file", ["id": .string(other)], from: ErrandWorld.process)) == "bad-args")
        #expect(world.held.isEmpty)
    }

    /// E3, the design read's third check: exactly one admission per authorised stamp, whatever is done with copies of its
    /// pair; the signed raw bytes, the folder's name and id, the session, the host's role and project, its policy, its
    /// facts now, freshness, op and domain both ways.
    @Test func exactlyOneAdmissionPerAuthorisedStamp() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let session = try await world.session()
        let other = try await world.session(label: "Other")
        @Sendable func send(_ id: String) async -> NodeWire.Reply? { await world.socket("show.file", ["id": .string(id)], from: ErrandWorld.process) }
        func publishCopy(_ bytes: Data, _ seal: Data, _ id: String) throws {
            let folder = world.folder.appendingPathComponent(id)
            try VibePaths.ensurePrivate(world.folder)
            try VibePaths.ensurePrivate(folder)
            try VibePaths.writePrivate(seal, to: folder.appendingPathComponent("\(id).seal"))
            try VibePaths.writePrivate(bytes, to: folder.appendingPathComponent("\(id).json"))
        }

        // One genuine filing, and a copy of its pair taken before the node read it.
        let request = world.request(session)
        let bytes = try request.encoded()
        let stamp = try world.stamp(bytes, id: request.id, by: session)
        let seal = try JSONEncoder().encode(stamp)
        try publishCopy(bytes, seal, request.id)
        #expect(await send(request.id)?.result?["state"]?.string == "shown")
        #expect(world.held.count == 1)
        #expect(!FileManager.default.fileExists(atPath: world.folder.appendingPathComponent(request.id).path), "the node removed what it read")
        // The copy put back: refused, again and again, after a dismissal, and across a lowering and a raising.
        try publishCopy(bytes, seal, request.id)
        #expect(code(await send(request.id)) == "gone")
        let shown = try #require(world.held.first)
        #expect(await world.dismiss(shown.id)?.result?["dismissed"]?.bool == true)
        try publishCopy(bytes, seal, request.id)
        #expect(code(await send(request.id)) == "gone", "a dismissal frees no copy")
        world.queue.sync { world.shows.gateChanged(stored: "off") }
        world.queue.sync { world.shows.gateChanged(stored: "text") }
        try publishCopy(bytes, seal, request.id)
        #expect(code(await send(request.id)) == "gone", "a toggle of the gate frees no copy")
        // After a restart: a stamp made before this server started is dead.
        world.restart()
        try publishCopy(bytes, seal, request.id)
        #expect(code(await send(request.id)) == "gone", "a restart frees no copy")
        #expect(world.held.isEmpty)

        // Two copies at once (the genuine filer's send and a racer's, the same pair): one is shown, the other refused.
        let raced = world.request(session)
        let racedBytes = try raced.encoded()
        try world.publish(racedBytes, stamp: try world.stamp(racedBytes, id: raced.id, by: session), id: raced.id)
        async let first = send(raced.id)
        async let second = send(raced.id)
        let replies = await [first, second]
        #expect(replies.filter { $0?.result?["state"]?.string == "shown" }.count == 1, "\(replies)")
        #expect(world.held.count == 1)

        // Freshness: a stamp older than its life, and one ahead of the server's awake clock, are dead.
        world.restart()
        let stale = world.request(session)
        let staleBytes = try stale.encoded()
        try world.publish(staleBytes, stamp: try world.stamp(staleBytes, id: stale.id, by: session), id: stale.id)
        world.awakeAhead.mutate { $0 += Shows.stampLife + 1 }
        #expect(code(await send(stale.id)) == "gone", "a stamp past its minute")
        world.awakeAhead.mutate { $0 = -5 }
        world.restart()
        let ahead = world.request(session)
        let aheadBytes = try ahead.encoded()
        try world.publish(aheadBytes, stamp: try world.stamp(aheadBytes, id: ahead.id, by: session), id: ahead.id)
        world.queue.sync { world.shows.startedAwake = Platform.Clock.awakeSeconds() - 10 }
        #expect(code(await send(ahead.id)) == "gone", "a stamp ahead of the server's clock")
        world.awakeAhead.mutate { $0 = 0 }
        world.restart()

        // Other bytes than the stamp's (one changed after stamping), another session's stamp, a stamp the host didn't make.
        let changed = world.request(session)
        let changedBytes = try changed.encoded()
        let changedStamp = try world.stamp(changedBytes, id: changed.id, by: session)
        var edited = changed
        edited.title = "something else"
        try world.publish(try edited.encoded(), stamp: changedStamp, id: changed.id)
        #expect(code(await send(changed.id)) == "gone", "the stamp is for other bytes")
        let theirs = world.request(session)
        let theirsBytes = try theirs.encoded()
        try world.publish(theirsBytes, stamp: try world.stamp(theirsBytes, id: theirs.id, by: other), id: theirs.id)
        #expect(code(await send(theirs.id)) == "bad-args", "a request naming one session under another's stamp")
        let forged = world.request(session)
        let forgedBytes = try forged.encoded()
        var forgery = try world.stamp(forgedBytes, id: forged.id, by: session)
        forgery.role = .lead
        try world.publish(forgedBytes, stamp: forgery, id: forged.id)
        #expect(code(await send(forged.id)) == "gone", "a stamp whose fields the host didn't seal")
        // A session whose facts changed since its stamp (another session typed into it last): not a session.
        let typed = world.request(session)
        let typedBytes = try typed.encoded()
        try world.publish(typedBytes, stamp: try world.stamp(typedBytes, id: typed.id, by: session), id: typed.id)
        world.yours.mutate { $0[session.id] = false }
        #expect(code(await send(typed.id)) == "gone")
        world.yours.mutate { $0[session.id] = true }
        #expect(world.held.isEmpty, "nothing but the genuine filings was ever shown")
    }

    /// E3's last part: with the genuine host unavailable or either peer substituted by a process that isn't the filer's
    /// ancestor, no stamp leaves (`ErrandFiling.hostCheck`, `serverCheck`; the caller-controlled ancestor is the stated
    /// departure: the spec's "Where 1a departs from the design read, and why").
    @Test func noStampLeavesForASubstitutePeer() throws {
        let ancestors: [pid_t] = [500, 400, 1]
        #expect(ErrandFiling.hostCheck(pid: 400, hostPID: { 400 }, ancestors: { ancestors }) == nil)
        #expect(ErrandFiling.hostCheck(pid: 999, hostPID: { 400 }, ancestors: { ancestors }) != nil, "a process on the host's socket that isn't the host")
        #expect(ErrandFiling.hostCheck(pid: 400, hostPID: { nil }, ancestors: { ancestors }) != nil, "no host named")
        #expect(ErrandFiling.hostCheck(pid: 999, hostPID: { 999 }, ancestors: { ancestors }) != nil, "a host named that isn't an ancestor")
        #expect(ErrandFiling.hostCheck(pid: nil, hostPID: { 400 }, ancestors: { ancestors }) != nil)
        let identity = { (pid: Int32(700), startTicks: UInt64(9), host: pid_t(400)) }
        #expect(ErrandFiling.serverCheck(pid: 700, identity: identity, link: { _ in .init(pid: 700, parent: 400, startTicks: 9, terminal: nil) }) == nil)
        #expect(ErrandFiling.serverCheck(pid: 701, identity: identity, link: { _ in .init(pid: 700, parent: 400, startTicks: 9, terminal: nil) }) != nil, "another process on the server's socket")
        #expect(ErrandFiling.serverCheck(pid: 700, identity: identity, link: { _ in .init(pid: 700, parent: 400, startTicks: 8, terminal: nil) }) != nil, "that pid, started another time")
        #expect(ErrandFiling.serverCheck(pid: 700, identity: identity, link: { _ in .init(pid: 700, parent: 401, startTicks: 9, terminal: nil) }) != nil, "not the host's child")
        #expect(ErrandFiling.serverCheck(pid: 700, identity: { throw LeadVault.Refused("down") }) != nil, "the host unavailable")
        // And the filer sends no stamp when the server check fails: its first request (the gate probe) fails, and it stops.
        let scratchRoot = scratch.url("filer-root")
        var asked: [String] = []
        let ran = ShowFiling.run([], vault: LeadVault(folder: scratchRoot, ask: { _ in throw LeadVault.Refused("unused") }), root: scratchRoot, reviewed: true,
                                 input: { Data(#"{"title":"t","blocks":[{"text":"x"}]}"#.utf8) },
                                 ask: { kind, _ in asked.append(kind); return .failure(PluginAsk.Refusal("the process on VibeSwitcher's server socket isn't the session host's server: nothing was sent to it")) })
        #expect(ran.status == 1 && asked == ["show.file"], "\(ran)")
        #expect(!FileManager.default.fileExists(atPath: ShowFiling.folder(root: scratchRoot).path), "nothing written")
    }
}
