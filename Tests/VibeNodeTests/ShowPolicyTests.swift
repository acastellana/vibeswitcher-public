import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// Who may show (the errands design's slice 1a): a session the user opened and nobody else typed into last, or a lead; a
/// worker or verifier never (it reaches the user through its lead); and the stamp's facts must be the host's now.
@Suite(.timeLimit(.minutes(5)))
struct ShowPolicyTests {
    private let scratch = Scratch()

    @Test func aWorkerOrVerifierIsRefused() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let lead = try await world.session(label: "Lead")
        try await world.makeLead(lead)
        for role in [LeadLaunch.Role.worker, .verifier] {
            let member = try await world.session(label: role.rawValue)
            try await world.makeWorker(member, lead: lead, role: role)
            let reply = try await world.file(world.request(member), by: member)
            #expect(reply?.error?.code == "role" && reply?.error?.message == Shows.Refusal.role.words, "\(role): \(String(describing: reply))")
        }
        #expect(world.held.isEmpty)
    }

    @Test func aSessionTheUserDidntOpenIsRefused() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let session = try await world.session()
        let reply = try await world.file(world.request(session), by: session, isYours: false)
        #expect(reply?.error?.code == "role", "\(String(describing: reply))")
        #expect(world.held.isEmpty)
    }

    @Test func aLeadMayShow() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let lead = try await world.session(label: "Lead · repo")
        try await world.makeLead(lead)
        let reply = try await world.file(world.request(lead), by: lead)
        #expect(reply?.result?["state"]?.string == "shown", "\(String(describing: reply))")
        let item = try #require(world.held.first)
        #expect(item.from.role == .lead && item.frame.contains(", the lead in "), "\(item.frame)")
    }

    @Test func factsChangedSinceTheStampAreNotASession() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let session = try await world.session()
        let request = world.request(session)
        let bytes = try request.encoded()
        try world.publish(bytes, stamp: try world.stamp(bytes, id: request.id, by: session), id: request.id)
        // Since the stamp: another session typed into it (the host's isYours now false).
        world.yours.mutate { $0[session.id] = false }
        let reply = await world.socket("show.file", ["id": .string(request.id)], from: ErrandWorld.process)
        #expect(reply?.error?.code == "gone" && reply?.error?.message == Shows.Refusal.notASession.words, "\(String(describing: reply))")
        // An ended session's stamp: not a session either.
        let ended = try await world.session(label: "Ended")
        let late = world.request(ended)
        let lateBytes = try late.encoded()
        try world.publish(lateBytes, stamp: try world.stamp(lateBytes, id: late.id, by: ended), id: late.id)
        try await world.end(ended)
        #expect(await world.socket("show.file", ["id": .string(late.id)], from: ErrandWorld.process)?.error?.code == "gone")
        #expect(world.held.isEmpty)
    }
}
