import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// A transcript is a file a worker's box can write, so a refusal of a model read off one (`Seen.apiError`) must not
/// change what any judge of the witness's work says unless the host says the session's turn is over (security review
/// of build 11, N1: a planted line on a verifier waiting at a prompt silenced the auto-decline and every notice).
struct WitnessRefusalTrustTests {
    static let refusal = "There's an issue with the selected model (opus). It may not exist or you may not have access to it."
    static let id = "11111111-2222-3333-4444-555555555555"
    static let since = Date(timeIntervalSince1970: 1)

    static func board(running: Bool = false) -> LeadBoard {
        var board = LeadBoard()
        var task = LeadTask(slug: "one", title: "One", contract: LeadContract(goal: "g", acceptance: ["a"], boundaries: [], context: ""),
                            status: running ? .running : .review)
        if running { task.worker = id } else { task.verifier = id }
        board.tasks = [task]
        return board
    }

    static func work(_ board: LeadBoard, _ seen: LeadWitness.Seen, after: TimeInterval = LeadWitness.promptWait + 9_000) -> WitnessWork {
        WitnessWork(board: board, seen: [id: seen], now: since.addingTimeInterval(after), advancing: false, budgetMinutes: 60,
                    firstSeen: { _ in nil }, told: { _ in false })
    }

    static func atPrompt(planted: Bool) -> LeadWitness.Seen {
        LeadWitness.Seen(live: true, status: .needsInput, since: since, detail: "Bash: git status",
                         pending: PendingPrompt(text: "Run: git status", since: since.timeIntervalSince1970),
                         apiError: planted ? refusal : nil, apiErrorAt: planted ? 5 : nil, boundAt: 1, toolsAt: 2)
    }

    @Test func aVerifierAtAPromptPastTheWaitWithAPlantedRefusalIsStillGivenExactlyOneStuckPrompt() {
        let board = Self.board()
        let plain = Self.work(board, Self.atPrompt(planted: false))
        let planted = Self.work(board, Self.atPrompt(planted: true))
        #expect(plain.stuckPrompts.count == 1, "\(plain.stuckPrompts)")
        #expect(planted.stuckPrompts.count == 1, "a planted refusal silences the decline: \(planted.stuckPrompts)")
        // Declined as without the refusal: the same key, session and prompt.
        #expect(planted.stuckPrompts == plain.stuckPrompts)
        #expect(planted.messages.map { $0.keys } == plain.messages.map { $0.keys })
    }

    @Test func aPlantedRefusalOnARunningWorkersWorkingTranscriptNeitherStopsItsTimeCountingNorStallsIt() {
        let board = Self.board(running: true)
        func look(planted: Bool) -> WitnessWork {
            Self.work(board, LeadWitness.Seen(live: true, status: .working, since: Self.since, apiError: planted ? Self.refusal : nil,
                                              apiErrorAt: planted ? 5 : nil, boundAt: 1, toolsAt: 2), after: 60)
        }
        let (plain, planted) = (look(planted: false), look(planted: true))
        #expect(plain.working == planted.working, "\(plain.working) vs \(planted.working)")
        #expect(plain.busySessions == planted.busySessions, "\(plain.busySessions) vs \(planted.busySessions)")
        #expect(plain.stalls == planted.stalls)
    }

    @Test func aRealEndWithARefusalReadingStillReachesTheJudges() {
        let board = Self.board()
        let ended = LeadWitness.Seen(live: true, status: .idle, since: Self.since, apiError: Self.refusal, apiErrorAt: 5, boundAt: 1, toolsAt: 2)
        let keys = Self.work(board, ended).messages.flatMap(\.keys)
        #expect(keys.contains("\(Self.id)|model-error"), "\(keys)")
    }
}
