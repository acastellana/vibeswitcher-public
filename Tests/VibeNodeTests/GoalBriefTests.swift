import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// A goal reached is told to the user (2026-12-05): the briefing's first sentence, whether the model wrote the rest or
/// the template did, and only for goals reached since the briefing's start.
struct GoalBriefTests {
    static let now = 1_800_000_000.0

    static func goals() -> LeadGoalsFile {
        var credited = LeadGoal(id: "one-credited", title: "One credited result on the site", done: "A result merged and credited", createdAt: now - 9000)
        credited.set(.reached, reason: nil, evidence: "PR merged, 640 points", at: now - 600)
        var older = LeadGoal(id: "older", title: "The site is up", done: "It answers", createdAt: now - 90_000)
        older.set(.reached, reason: nil, evidence: "200 OK", at: now - 36_000)
        let active = LeadGoal(id: "three", title: "Three credited results", done: "Three credited", createdAt: now - 9000)
        return LeadGoalsFile(goals: [credited, older, active])
    }

    @Test func aGoalReachedSinceTheBriefingsStartIsItsFirstSentence() {
        let since = Self.now - 3 * 3600
        #expect(NodeBrief.reached([("acme", Self.goals())], since: since, named: true) == ["Goal reached in acme: One credited result on the site (PR merged, 640 points)."])
        #expect(NodeBrief.reached([("acme", Self.goals())], since: since, named: false) == ["Goal reached: One credited result on the site (PR merged, 640 points)."])
        #expect(NodeBrief.reached([("acme", LeadGoalsFile())], since: since, named: true).isEmpty)

        let input = BriefingInput(since: since, now: Self.now, projects: [BriefingInput.Project(
            name: "acme", news: ["Landed: the credit check"], newsCount: 1, landed: 1, running: 1, review: 0, blocked: 0, questions: [], questionCount: 0)],
            waiting: [], waitingCount: 0)
        var extra = NodeBrief.Extra()
        extra.first = NodeBrief.reached([("acme", Self.goals())], since: since, named: true)
        let byModel = NodeBrief.write(input, extra: extra, generate: { _ in "One fix landed in acme." }, now: Self.now)
        #expect(byModel.byModel && byModel.text == "Goal reached in acme: One credited result on the site (PR merged, 640 points). One fix landed in acme.", "\(byModel.text)")
        let written = NodeBrief.write(input, extra: extra, generate: nil, now: Self.now)
        #expect(!written.byModel && written.text.hasPrefix("Goal reached in acme: One credited result on the site (PR merged, 640 points). In acme,"), "\(written.text)")
    }
}
