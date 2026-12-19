import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// `errand.cards` always lets the terminal reach one card (the slice's review, finding 9): the largest card a session
/// can file, its every field at its limit in the characters JSON escapes most (a control character is six bytes,
/// `\u0001`), with the user's draft, fits one reply; and the list is bounded, eight such cards (the open shows of four
/// projects) and an ordinary one answered in one line under the wire's limit, what has room whole and the rest as stubs
/// that say how to show each, which `card` then does.
@Suite(.timeLimit(.minutes(5)))
struct ErrandCardReplyTests {
    private let scratch = Scratch()

    /// `count` bytes of a control character (JSON's costliest: six bytes each).
    private static func escaped(_ count: Int) -> String { String(repeating: "\u{01}", count: count) }

    /// The largest card a session can file: every field at its limit.
    private static func largest(_ world: ErrandWorld, _ asker: HostSession) -> ErrandAsk {
        var ask = world.ask(asker, kind: .uiShow, question: escaped(ErrandAsk.questionBytes),
                            options: (0..<ErrandAsk.optionsAtMost).map { "\($0)" + escaped(ErrandAsk.optionBytes - 1) },
                            proposal: .text(escaped(ErrandAsk.proposalBytes)),
                            blocks: (0..<ErrandAsk.blocksAtMost).map { _ in .init(text: escaped(ErrandAsk.blockBytes), caption: escaped(ErrandAsk.captionBytes)) })
        ask.whyNow = escaped(ErrandAsk.whyNowBytes)
        return ask
    }

    /// Card `ask` put in the store as admitted for `asker` (the admission's limits are `ErrandAdmissionTests`').
    private static func put(_ ask: ErrandAsk, as asker: HostSession, project: String, in world: ErrandWorld, at: Date) -> ErrandCard {
        let id = ErrandCard.newID()
        var card = ErrandCard(id: id, code: NodeIds.code(card: id), request: ask.id, ask: ask,
                              asker: .init(session: asker.id.uuidString.lowercased(), startedAt: asker.startedAt.timeIntervalSince1970, role: .lead,
                                           project: project, name: "Lead · \(project)", place: project),
                              admittedAt: at)
        card.draft = .init(text: escaped(ErrandAsk.textBytes), version: 1, at: at, action: UUID().uuidString.lowercased())
        world.queue.sync { world.errands.cards.put(card) }
        return card
    }

    @Test func theLargestCardFitsOneReplyAndTheListIsBounded() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        // Through the desk as filed: every field at its limit reads and is admitted.
        let filed = try await world.file(Self.largest(world, asker), by: asker)
        #expect(filed?.ok == true, "\(String(describing: filed))")
        var cards: [ErrandCard] = []
        for index in 0..<8 {
            cards.append(Self.put(Self.largest(world, asker), as: asker, project: "project-\(index / 2)", in: world,
                                  at: world.clock.value.addingTimeInterval(Double(index))))
        }
        // One card by its id: whole, in one line under the limit.
        for card in cards {
            let reply = try #require(await world.socket("errand.cards", ["card": .string(card.id)]))
            let line = NodeWire.line(reply).count - 1
            #expect(reply.ok && line <= NodeWire.maxLine, "\(line) bytes")
            #expect(reply.result?["cards"]?.array?.first?["words"]?["blocks"]?.array?.count == ErrandAsk.blocksAtMost, "the whole card")
            #expect(line > NodeWire.maxLine / 2, "the largest card is near the limit (\(line) bytes), as the review sized it")
        }
        // An ordinary card besides: listed whole.
        let small = Self.put(world.ask(asker), as: asker, project: "project-9", in: world, at: world.clock.value.addingTimeInterval(20))
        // The list: one line under the limit; what has room whole (the ordinary card), the rest as stubs naming their command.
        let listed = try #require(await world.socket("errand.cards", ["all": .bool(true)]))
        #expect(listed.ok && NodeWire.line(listed).count - 1 <= NodeWire.maxLine, "\(NodeWire.line(listed).count) bytes")
        let shown = try #require(listed.result?["cards"]?.array)
        #expect(shown.count == world.queue.sync { world.errands.cards.all.count })
        #expect(shown.first { $0["id"]?.string == small.id }?["words"] != nil, "the ordinary card whole")
        let stubs = shown.filter { $0["tooLarge"] != nil }
        #expect(!stubs.isEmpty && stubs.allSatisfy { $0["words"] == nil })
        #expect(stubs.allSatisfy { $0["tooLarge"]?["command"]?.string == "vibeswitcher errands \($0["id"]?.string ?? "")" })
        // An unknown id: no card, not an error.
        let none = try #require(await world.socket("errand.cards", ["card": .string("local:errand:nothing")]))
        #expect(none.ok && none.result?["cards"]?.array == [])
    }
}
