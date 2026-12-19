import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// What a session learns of its show (the errands design's slice 1a): `shown`, or one of seven fixed refusals; never an
/// item id, a page, a viewer, a dismissal or which cap refused it.
@Suite(.timeLimit(.minutes(5)))
struct ShowReplyTests {
    private let scratch = Scratch()

    @Test func theReplyIsShownAndNothingElse() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let session = try await world.session()
        let reply = try await world.file(world.request(session), by: session)
        #expect(reply?.result == .object(["state": .string("shown")]), "\(String(describing: reply))")
        let item = try #require(world.held.first)
        let said = ShowWorld.text(reply?.result)
        #expect(!said.contains(item.id), "no item id")
    }

    /// Seven refusals (the seventh, round seven's: a staging folder the node doesn't trust), each its own words, none naming a field, a cap, a page or any content.
    @Test func eachRefusalsWordsAreFixed() {
        let words = Shows.Refusal.allCases.map(\.words)
        #expect(Set(words).count == 7)
        for refusal in Shows.Refusal.allCases {
            for named in ["title", "blocks", "caption", "project", "node's 8", "page", "dismiss", "viewer", "local:show:"] {
                #expect(!refusal.words.contains(named), "\(refusal) names \(named)")
            }
            let counted = refusal.words.contains { $0.isNumber }
            #expect(!counted, "\(refusal) names a count")
        }
        #expect(Shows.Refusal.off.code == .off && Shows.Refusal.role.code == .role && Shows.Refusal.busy.code == .busy)
        #expect(Shows.Refusal.tooLarge.code == .badArgs && Shows.Refusal.malformed.code == .badArgs && Shows.Refusal.notASession.code == .gone)
        #expect(Shows.Refusal.folder.code == .refused && Shows.Refusal.folder.words == ShowStaging.untrustedWords)
    }

    /// The session's cap and the node's cap answer in the same words.
    @Test func busyNamesNoCap() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let one = try await world.session(label: "One")
        _ = try await world.file(world.request(one), by: one)
        _ = try await world.file(world.request(one), by: one)
        let bySession = try await world.file(world.request(one), by: one)
        let two = try await world.session(label: "Two")
        _ = try await world.file(world.request(two), by: two)
        _ = try await world.file(world.request(two), by: two)
        let three = try await world.session(label: "Three")
        let byProject = try await world.file(world.request(three), by: three)
        #expect(bySession?.error == byProject?.error && bySession?.error?.code == "busy", "\(String(describing: bySession)) \(String(describing: byProject))")
    }
}
