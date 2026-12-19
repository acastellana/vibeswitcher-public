import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

struct EndedVerifierReadingTests {
    @Test(arguments: [false, true]) func anExitedVerifierWithoutAScannedAgentStillHasItsModelError(postMerge: Bool) throws {
        let scratch = Scratch()
        let home = scratch.url("home")
        let folder = home.appendingPathComponent(".claude/projects/-repo")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let error = "There's an issue with the selected model (opus)."
        let transcript = """
        {"type":"custom-title","customTitle":"verify-one"}
        {"type":"assistant","timestamp":"2026-10-19T09:00:20Z","isApiErrorMessage":true,"message":{"role":"assistant","content":[{"type":"text","text":"\(error)"}]}}

        """
        try transcript.write(to: folder.appendingPathComponent("verifier.jsonl"), atomically: true, encoding: .utf8)
        let started = try #require(ISO8601DateFormatter().date(from: "2026-10-19T09:00:00Z"))
        let hosted = HostSession(id: UUID(), tty: "ttypts930", childPID: 9000, cwd: "/repo", command: "claude --name 'verify-one' --model 'opus'",
                                 label: "Verifier", agent: "claude", title: "", startedAt: started, cols: 80, rows: 24,
                                 exit: .init(status: 1, at: started.addingTimeInterval(21)))
        let id = hosted.id.uuidString
        var board = LeadBoard()
        var task = LeadTask(slug: "one", title: "One", contract: LeadContract(goal: "g", acceptance: [], boundaries: [], context: ""), status: .review)
        task.verifier = id
        if postMerge {
            task.status = .done
            task.claudeReaudit = LeadClaudeReaudit(head: "abc", base: "def", model: "opus", sensitive: [])
            task.claudeReaudit?.session = id
        }
        board.tasks = [task]
        let team = TeamReading.read(root: home.path, board: board, hosted: [id: hosted], sessions: [:],
                                    observer: LeadObserver(home: home.path), inbox: home, lock: nil)
        #expect(team.watched[id]?.activity == .apiError(error))
        let seen = [id: LeadWitness.Seen(live: false, exit: 1, apiError: error, boundAt: 1, toolsAt: 2)]
        let notices = LeadWitness.notices(board: board, seen: seen, now: started)
        #expect(notices.filter { $0.key == "\(id)|model-error" && $0.text().contains("opus") }.count == 1)
    }
}

/// The recording step of a node witness look, including a verifier that already completed MCP startup.
struct NodeVerifierRefusalTests {
    @Test func onlyAnIndependentlyConfirmedVerifierRefusalIsRecordedOnce() {
        let scratch = Scratch()
        let root = scratch.url("team").path
        let store = AccountUsageStore(file: scratch.url("usage.json"), home: scratch.url("home").path)
        let launches = LeadModelLaunches(root: root)
        let ids = ["worker", "verifier", "unconfirmed"]
        for id in ids { launches.record(session: id, model: "opus") }
        let roster = ids.map { id in
            LeadVault.RosterEntry(root: root, session: id, role: id == "worker" ? .worker : .verifier, task: "task",
                                  holds: true, boundAt: 1, toolsAt: 2)
        }
        let info = LeadWitness.Seen(live: true, apiError: "There's an issue with the selected model (opus)", boundAt: 1, toolsAt: 2)
        let now = Date(timeIntervalSince1970: 100)
        var calls: [String] = []
        func look(_ id: String, refused: Bool) {
            LeadEngine.recordModelRefusals([id: info], roster: roster, root: root, store: store, now: now) { model in
                calls.append(model)
                return refused
            }
        }
        look("worker", refused: true)
        look("unconfirmed", refused: false)
        #expect(store.load().unavailableModels(now: now).isEmpty)
        look("verifier", refused: true)
        look("verifier", refused: true)
        #expect(calls == ["opus", "opus"])
        #expect(store.load().unavailableModels(now: now) == ["opus"])
    }
}
