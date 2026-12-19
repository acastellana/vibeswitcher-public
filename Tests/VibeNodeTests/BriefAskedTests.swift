import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// What Brief me says waits on the user is what the page's Needs you shows (2026-12-05: Brief me said "One question is
/// waiting for you" while the Lead view said "Nothing in this project needs you" and "Needs you 0"): the questions are
/// the node's open question cards for the project's root (`Requests.askedOnCards`), never `board.json`'s, which any session
/// can write and which kept the lead's questions asked before a node's lead on the Mac posted them.
struct BriefAskedTests {
    private let root = "/home/dev/projects/ethpq"

    private func card(_ question: LeadQuestion, root: String? = nil, kind: CardStore.Kind = .question, closed: String? = nil, at: Double = 0) -> CardStore.Card {
        var card = CardStore.Card(root: root ?? self.root, kind: kind, at: Date(timeIntervalSince1970: 1_000 + at))
        card.question = question
        card.closed = closed
        return card
    }

    @Test func theBriefingCountsTheOpenQuestionCardsNotTheBoardsQuestions() {
        let onBoardOnly = LeadQuestion(text: "How should merges into main be handled?", options: ["Audit", "Merge"])
        let asked = LeadQuestion(text: "Which wallet signs the submissions?", options: ["Mine", "The team's"])
        let later = LeadQuestion(text: "Submit to the upstream ledger now?", options: ["Yes", "No"])
        var board = LeadBoard()
        board.questions = [onBoardOnly, asked]
        let cards = [card(later, at: 2), card(asked, at: 1),
                     card(LeadQuestion(text: "Answered already", options: ["A"]), closed: "answered: A"),
                     card(LeadQuestion(text: "Another project's", options: ["A"]), root: "/home/dev/projects/other"),
                     card(LeadQuestion(text: "Approve abc1234", options: ["Approve abc1234"]), kind: .approval)]
        let shown = Requests.askedOnCards(board, root: root + "/", cards: cards)
        #expect(shown.questions.map(\.text) == [asked.text, later.text], "the open question cards, oldest first: \(shown.questions.map(\.text))")

        let input = Briefing.compose([Briefing.Source(name: "ethpq", progress: nil, board: shown)], sessions: [], lastBriefed: nil, now: 10_000)
        #expect(input.projects.first?.questionCount == 2)
        #expect(input.projects.first?.questions.contains { $0.contains("How should merges") } == false, "never a board question no card shows")
    }

    @Test func noCardNoQuestionWhateverTheBoardSays() {
        var board = LeadBoard()
        board.questions = [LeadQuestion(text: "Tell me the plan?", options: ["Yes"])]
        let input = Briefing.compose([Briefing.Source(name: "ethpq", progress: nil, board: Requests.askedOnCards(board, root: root, cards: []))],
                                     sessions: [], lastBriefed: nil, now: 10_000)
        #expect(input.projects.first?.questionCount == 0)
    }
}
