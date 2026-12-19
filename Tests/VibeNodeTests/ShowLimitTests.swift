import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// The caps and the life (the errands design's slice 1a): every cap counts admissions within the last 30 minutes of the
/// continuous clock, whatever became of them, so nothing the user does (dismiss, look, open a page) changes whether the
/// next show is taken; an item ends at 30 minutes, through a wall-clock step or a sleep; a restart drops the tray and the
/// counts together.
@Suite(.timeLimit(.minutes(5)))
struct ShowLimitTests {
    private let scratch = Scratch()

    /// Sessions in `count` folders of their own (each its own project), `perFolder` in each.
    private func sessions(_ world: ShowWorld, folders count: Int, perFolder: Int) async throws -> [[HostSession]] {
        var made: [[HostSession]] = []
        for folder in 0..<count {
            let path = world.host.folder.appendingPathComponent("project-\(folder)", isDirectory: true)
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
            var here: [HostSession] = []
            for index in 0..<perFolder { here.append(try await world.session(label: "s\(folder)-\(index)", cwd: path.path)) }
            made.append(here)
        }
        return made
    }

    private func shown(_ reply: NodeWire.Reply?) -> Bool { reply?.result?["state"]?.string == "shown" }
    private func busy(_ reply: NodeWire.Reply?) -> Bool { reply?.error?.code == "busy" && reply?.error?.message == Shows.Refusal.busy.words }

    @Test func theSessionProjectAndNodeCapsHold() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let groups = try await sessions(world, folders: 3, perFolder: 3)
        // A session: 2, then busy.
        let a = groups[0][0]
        #expect(shown(try await world.file(world.request(a), by: a)))
        #expect(shown(try await world.file(world.request(a), by: a)))
        #expect(busy(try await world.file(world.request(a), by: a)))
        // A project: 4 across its sessions, then busy for a session of it that showed nothing.
        let b = groups[0][1]
        #expect(shown(try await world.file(world.request(b), by: b)))
        #expect(shown(try await world.file(world.request(b), by: b)))
        #expect(busy(try await world.file(world.request(groups[0][2]), by: groups[0][2])), "the project's 4 are held")
        // The node: 8 across projects, then busy for a project that showed nothing.
        for session in [groups[1][0], groups[1][0], groups[1][1], groups[1][1]] { #expect(shown(try await world.file(world.request(session), by: session))) }
        #expect(busy(try await world.file(world.request(groups[2][0]), by: groups[2][0])), "the node's 8 are held")
        #expect(world.held.count == 8)
    }

    @Test func aDismissalFreesNoSlot() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let session = try await world.session()
        #expect(shown(try await world.file(world.request(session), by: session)))
        #expect(shown(try await world.file(world.request(session), by: session)))
        for item in world.held { #expect(await world.dismiss(item.id)?.result?["dismissed"]?.bool == true) }
        #expect(world.held.isEmpty)
        #expect(busy(try await world.file(world.request(session), by: session)), "dismissed, its admissions still count")
    }

    @Test func anItemEndsAtThirtyMinutes() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let session = try await world.session()
        #expect(shown(try await world.file(world.request(session), by: session)))
        #expect(shown(try await world.file(world.request(session), by: session)))
        world.advance(Shows.life - 0.5)
        #expect(world.held.count == 2, "held until its 30 minutes")
        #expect(busy(try await world.file(world.request(session), by: session)))
        world.advance(0.5)
        #expect(world.held.isEmpty, "ended at 30 minutes")
        #expect(shown(try await world.file(world.request(session), by: session)), "its slot with it")
    }

    @Test func theBusyPointIsTheSameWithAndWithoutAPage() async throws {
        var runs: [[String]] = []
        for watched in [false, true] {
            let world = try await ShowWorld.make(scratch)
            defer { world.stop() }
            let live = watched ? world.live() : nil
            let page = Recorder()
            if let live {
                world.queue.sync { _ = live.hub.handle(NodeWire.Request(id: "1", kind: "subscribe", args: ["sub": .string("s"), "collection": .string("shows")]),
                                                      on: page, rights: [.read, .shows]) }
            }
            let session = try await world.session()
            var replies: [String] = []
            for _ in 0..<4 {
                let reply = try await world.file(world.request(session), by: session)
                replies.append(reply?.result.map(ShowWorld.text) ?? "\(reply?.error?.code ?? "") \(reply?.error?.message ?? "")")
                // The watching page sees each and dismisses it at once.
                if watched, let item = world.held.first { _ = await world.dismiss(item.id) }
            }
            runs.append(replies)
            withExtendedLifetime(live) {}
        }
        #expect(runs[0] == runs[1], "\(runs)")
        #expect(runs[0].filter { $0.contains("shown") }.count == 2)
    }

    @Test func aServerRestartDropsTheTrayAndTheCounts() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let session = try await world.session()
        #expect(shown(try await world.file(world.request(session), by: session)))
        #expect(shown(try await world.file(world.request(session), by: session)))
        #expect(busy(try await world.file(world.request(session), by: session)))
        world.restart()
        #expect(world.held.isEmpty, "the tray dropped")
        #expect(shown(try await world.file(world.request(session), by: session)), "and the counts with it")
    }

    /// E5, the design read's fifth check: simultaneous admissions at 2, 4 and 8; keys the host's; expiry just before and
    /// at 30 minutes; wall-clock steps and a sleep; the replies the same with observers absent, present, hiding and
    /// dismissing; a restart drops the tray and the counts together; the exact success and the seven fixed refusals, with no
    /// content, cap, audience or item id.
    @Test func capsClocksAndObserversAtTheBoundaries() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let groups = try await sessions(world, folders: 3, perFolder: 3)
        // Simultaneous: 3 at once from one session, then 3 at once from a second session of the project (one more than its
        // room), then 6 at once across a second project and a third (two more than the node's room). Each at its cap.
        func burst(_ by: [HostSession]) async throws -> [NodeWire.Reply?] {
            let requests = by.map { world.request($0) }
            for (request, session) in zip(requests, by) {
                let bytes = try request.encoded()
                try world.publish(bytes, stamp: try world.stamp(bytes, id: request.id, by: session), id: request.id)
            }
            return await withTaskGroup(of: NodeWire.Reply?.self) { group in
                for request in requests { group.addTask { await world.socket("show.file", ["id": .string(request.id)], from: ErrandWorld.process) } }
                var replies: [NodeWire.Reply?] = []
                for await reply in group { replies.append(reply) }
                return replies
            }
        }
        let first = try await burst(Array(repeating: groups[0][0], count: 3))
        #expect(first.filter(shown).count == 2 && first.filter(busy).count == 1, "the session's 2")
        let second = try await burst(Array(repeating: groups[0][1], count: 3))
        #expect(second.filter(shown).count == 2 && second.filter(busy).count == 1, "the project's 4")
        let third = try await burst([groups[1][0], groups[1][0], groups[1][1], groups[1][1], groups[2][0], groups[2][0]])
        #expect(third.filter(shown).count == 4 && third.filter(busy).count == 2, "the node's 8")
        #expect(world.held.count == 8)
        // The keys are the host's: a request naming another session (to spend that one's room) is refused, not counted.
        var spoof = world.request(groups[2][1])
        spoof.session = groups[1][0].id.uuidString.lowercased()
        let spoofBytes = try spoof.encoded()
        try world.publish(spoofBytes, stamp: try world.stamp(spoofBytes, id: spoof.id, by: groups[2][1]), id: spoof.id)
        #expect(await world.socket("show.file", ["id": .string(spoof.id)], from: ErrandWorld.process)?.error?.code == "bad-args")

        // A wall-clock step either way ends nothing early and keeps nothing late.
        world.wall.mutate { $0 = $0.addingTimeInterval(2 * Shows.life) }
        world.advance(0)
        #expect(world.held.count == 8, "a forward step of the wall clock ends nothing")
        world.wall.mutate { $0 = $0.addingTimeInterval(-4 * Shows.life) }
        // A sleep: the continuous clock counts it (the awake clock doesn't move here); just before 30 minutes, then at it.
        world.advance(Shows.life - 0.001)
        #expect(world.held.count == 8)
        world.advance(0.001)
        #expect(world.held.isEmpty, "a backward step keeps nothing late: the continuous clock ended them")

        // Observers: the same filings with none, with a page watching, hiding (its own view) and dismissing: the same replies.
        var runs: [[String]] = []
        for observer in ["none", "watching", "hiding", "dismissing"] {
            world.restart()
            let live = observer == "none" ? nil : world.live()
            if let live {
                world.queue.sync { _ = live.hub.handle(NodeWire.Request(id: "1", kind: "subscribe", args: ["sub": .string("s"), "collection": .string("shows")]),
                                                      on: Recorder(), rights: [.read, .shows]) }
            }
            var replies: [String] = []
            for _ in 0..<3 {
                let reply = try await world.file(world.request(groups[0][0]), by: groups[0][0])
                replies.append(reply?.result.map(ShowWorld.text) ?? "\(reply?.error?.code ?? "") \(reply?.error?.message ?? "")")
                if observer == "dismissing", let item = world.held.first { _ = await world.dismiss(item.id) }
            }
            runs.append(replies)
            withExtendedLifetime(live) {}
        }
        #expect(Set(runs.map { $0.joined(separator: "|") }).count == 1, "\(runs)")

        // The exact success, and each of the seven refusals: fixed words, nothing of the request, no cap, no id.
        world.restart()
        let marker = "MARKER-only-the-session-wrote"
        let ok = try await world.file(world.request(groups[0][0], title: marker), by: groups[0][0])
        #expect(ok?.result == .object(["state": .string("shown")]), "\(String(describing: ok))")
        var seen: [Shows.Refusal: NodeWire.Reply?] = [:]
        seen[.busy] = try await { _ = try await world.file(world.request(groups[0][0]), by: groups[0][0]); return try await world.file(world.request(groups[0][0], title: marker), by: groups[0][0]) }()
        seen[.tooLarge] = try await world.file(world.request(groups[1][0], title: marker + String(repeating: "x", count: 300)), by: groups[1][0])
        seen[.malformed] = await world.socket("show.file", ["id": .string(UUID().uuidString)], from: ErrandWorld.process)
        let forged = world.request(groups[1][0], title: marker)
        let forgedBytes = try forged.encoded()
        var forgery = try world.stamp(forgedBytes, id: forged.id, by: groups[1][0])
        forgery.isYours = !forgery.isYours
        try world.publish(forgedBytes, stamp: forgery, id: forged.id)
        seen[.notASession] = await world.socket("show.file", ["id": .string(forged.id)], from: ErrandWorld.process)
        let lead = groups[2][0]
        try await world.makeLead(lead)
        let worker = groups[2][1]
        try await world.makeWorker(worker, lead: lead)
        seen[.role] = try await world.file(world.request(worker, title: marker), by: worker)
        // A staging folder others can read (round seven's finding 1): refused, its pair read by no one.
        let exposed = world.request(groups[1][1], title: marker)
        let exposedBytes = try exposed.encoded()
        try world.publish(exposedBytes, stamp: try world.stamp(exposedBytes, id: exposed.id, by: groups[1][1]), id: exposed.id)
        try #require(chmod(world.folder.path, 0o755) == 0)
        seen[.folder] = await world.socket("show.file", ["id": .string(exposed.id)], from: ErrandWorld.process)
        try #require(chmod(world.folder.path, 0o700) == 0)
        try FileManager.default.removeItem(at: world.folder.appendingPathComponent(exposed.id))
        world.queue.sync { world.shows.gateChanged(stored: "off") }
        seen[.off] = try await world.file(world.request(groups[1][1], title: marker), by: groups[1][1])
        for refusal in Shows.Refusal.allCases {
            let reply = try #require(seen[refusal] ?? nil, "\(refusal)")
            #expect(reply.error?.code == refusal.code.rawValue && reply.error?.message == refusal.words, "\(refusal): \(reply)")
            let text = ShowWorld.text(reply.error.map { .string($0.message) })
            #expect(!text.contains(marker) && !text.contains("local:show:") && !text.contains("2") && !text.contains("4") && !text.contains("8"), "\(refusal): \(text)")
        }
    }
}
