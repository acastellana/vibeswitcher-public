import Darwin
import Foundation
import Testing
@testable import VibeCore
@testable import VibeSwitcher

/// A busy lead's board (2026-12-03: 237 tasks, 122 kept, 111 failed and cleaned up, a few under way) froze the window
/// for 2.5 to 4 s at a time (hang-20261203-211857, -211901, -212419): every read of board.json (a checkpoint, a report,
/// a progress line) and every change of a member's session (what its agent is doing, many a second with 8 at work) made
/// every kept and failed task's row again and sorted them, once for the sidebar and once for the Team tab, on the main
/// thread. Only the merged ones were made once a board, and the board had 2. Now a board read again keeps the rows of
/// the tasks that didn't change, a member's change remakes its own task's row, and the rows handed out are the same
/// ones while nothing they show changed. What's shown is what `TeamRows.rows` makes from scratch, row for row.
struct TeamRowsBusyBoardTests {
    private let scratch = Scratch()
    static let now = TeamRowsTests.now

    /// A project folder with `board` as its board.json.
    func project(_ board: LeadBoard) throws -> (root: String, store: BoardStore) {
        let root = scratch.url("busy-board")
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".git/info"), withIntermediateDirectories: true)
        let store = BoardStore(root: root.path)
        // As a lead's tools write it: each task's score counted and stamped with the time of the write.
        try store.update { $0 = board }
        return (root.path, store)
    }

    static func busyBoard(_ count: Int = 300) -> LeadBoard {
        var board = LeadBoard()
        board.tasks = TeamChurnBench.crowdedTasks(count)
        board.reports = (0..<20).map { LeadReport(about: "worker busy-\($0)", text: "Report \($0)", at: Double($0)) }
        return board
    }

    /// The board's members' sessions as the host lists them: the tasks at work live, the others' ended.
    static func sessions(_ board: LeadBoard) -> [WindowRow] {
        board.tasks.flatMap { task in
            task.members.compactMap(UUID.init(uuidString:)).map { TeamChurnTests.hosted($0, ended: ![.running, .review].contains(task.status)) }
        }
    }

    /// The window's two readers of a board's rows, as the sidebar and the Team tab ask for them.
    static func draw(_ cache: TeamRowsCache, root: String, board: LeadBoard, sessions: [WindowRow]) -> (sidebar: [TeamRow], pane: [TeamRow]) {
        let sidebar = cache.rows("sidebar|" + root, board: board, seen: cache.seen("sidebar|" + root, board: board, rows: sessions, now: now))
        let pane = cache.rows(root, board: board, seen: cache.seen(root, board: board, rows: sessions, now: now))
        return (sidebar, pane)
    }

    /// board.json written again with nothing of its tasks changed (a report, a result, a question: a progress line of
    /// the lead's): the rows are the ones made before, not made again.
    @Test func aBoardReadAgainWithItsTasksTheSameKeepsItsRows() throws {
        let (root, store) = try project(Self.busyBoard())
        var files = LeadFiles()
        let cache = TeamRowsCache()
        let first = files.board(root)
        let sessions = Self.sessions(first)
        let shown = Self.draw(cache, root: root, board: first, sessions: sessions)
        #expect(shown.pane.count == 300 && cache.made == 2)

        try store.update { board in
            board.reports = (board.reports ?? []) + [LeadReport(about: "worker busy-299", text: "Another report", at: 99)]
            board.updates.append(LeadUpdate(title: "A result", body: "Its body"))
            board.questions.append(LeadQuestion(text: "A question?", options: [], at: 1))
        }
        let read = files.board(root)
        #expect(files.fileReads == 2)
        #expect(read.reports?.count == 21 && !read.isSame(as: first))
        let again = Self.draw(cache, root: root, board: read, sessions: sessions)
        #expect(cache.made == 2, "the rows were made again for a board whose tasks didn't change")
        #expect(again.pane.isSameStorage(as: shown.pane) && again.sidebar.isSameStorage(as: shown.sidebar))
        #expect(again.pane == TeamRows.rows(read, seen: cache.seen(root, board: read, rows: sessions, now: Self.now)))
    }

    /// A worker's checkpoint (its progress line) changes one task: its row is made again, the others' are kept, never
    /// every row from scratch; and they're the rows a board made from scratch shows.
    @Test func aTaskChangedLeavesTheOtherTasksRowsAsTheyWere() throws {
        let (root, store) = try project(Self.busyBoard())
        var files = LeadFiles()
        let cache = TeamRowsCache()
        let first = files.board(root)
        let sessions = Self.sessions(first)
        _ = Self.draw(cache, root: root, board: first, sessions: sessions)
        let fromScratch = cache.finishedMade

        try store.update { board in
            board.tasks[299].checkpoints = (board.tasks[299].checkpoints ?? []) + [LeadCheckpoint(text: "Parser done")]
        }
        let read = files.board(root)
        let shown = Self.draw(cache, root: root, board: read, sessions: sessions)
        #expect(cache.made == 4)
        #expect(cache.finishedMade == fromScratch, "every row was made from scratch for one task's change")
        #expect(shown.pane.first { $0.id == "crowded-299" }?.checkpoint?.text == "Parser done")
        let seen = cache.seen(root, board: read, rows: sessions, now: Self.now)
        #expect(shown.pane == TeamRows.rows(read, seen: seen))
        #expect(shown.sidebar == TeamRows.rows(read, seen: cache.seen("sidebar|" + root, board: read, rows: sessions, now: Self.now)))
        // The same again: nothing made.
        _ = Self.draw(cache, root: root, board: read, sessions: sessions)
        #expect(cache.made == 4)
    }

    // MARK: The same rows as made from scratch

    /// A board with every kind of row and the ties between tasks: folded into another, queued or blocked after others.
    static func mixedBoard() -> LeadBoard {
        var board = LeadBoard()
        board.tasks = TeamChurnBench.crowdedTasks(60, running: 4, prefix: "mix")
        // mix-56…59 at work, mix-55 in review, mix-54 blocked, mix-53 queued after mix-55, mix-52 queued.
        var folded = TeamRowsTests.task("folded", .folded)
        folded.foldedInto = "mix-59"
        var rework = TeamRowsTests.task("rework", .failed)
        rework.worker = "w-rework"
        var after = TeamRowsTests.task("after", .blocked)
        after.after = ["mix-58", "folded"]
        var abandoned = TeamRowsTests.task("abandoned", .abandoned)
        abandoned.abandonedBecause = "Not worth it."
        var reverted = TeamRowsTests.task("reverted", .reverted)
        reverted.merged = LeadMergeRecord(commit: "abc", tested: true, at: now.timeIntervalSince1970 - 50)
        var panel = TeamRowsTests.task("panel", .review, since: 5 * 60)
        panel.verifier = "f-1"
        panel.panel = LeadAuditPanel(focuses: ["a", "b"], sessions: ["f-1", "f-2"], commit: "abc", logs: [], run: "r")
        var stalled = TeamRowsTests.task("stalled", .running)
        stalled.worker = "w-stalled"
        stalled.stall = LeadStall(reason: .compacted, lastActivity: now.timeIntervalSince1970 - 2 * 3_600, at: now.timeIntervalSince1970 - 60)
        board.tasks += [folded, rework, after, abandoned, reverted, panel, stalled]
        return board
    }

    /// The rows the cache hands out after each change are the ones made from scratch for that board and those
    /// sessions: the same rows in the same order, whatever was kept from before.
    @Test func theRowsAreTheOnesMadeFromScratchAfterEveryChange() throws {
        let cache = TeamRowsCache()
        var board = Self.mixedBoard()
        func id(_ slug: String) -> String { board.task(slug)!.worker! }
        let verifier = board.task("mix-55")!.verifier!
        var seen = TeamSeen(members: [:], listed: false)
        var steps = 0
        func check(_ what: String) {
            steps += 1
            let rows = cache.rows("/r", board: board, seen: seen)
            let scratch = TeamRows.rows(board, seen: seen)
            #expect(rows.map(\.id) == scratch.map(\.id), "\(what): the order")
            #expect(rows == scratch, "\(what)")
            let together = TeamRows.sorted(board.tasks.map { TeamRows.row($0, seen: seen.members, listed: seen.listed, board: board, usageWait: seen.usageWaits[$0.id]) }, board: board)
            #expect(rows == together, "\(what): as every row sorted at once")
            // Asked again: the very same rows.
            #expect(cache.rows("/r", board: board, seen: seen).isSameStorage(as: rows), "\(what): asked again")
        }
        /// As board.json read again: equal, nothing shared.
        func reread() throws { board = try JSONDecoder().decode(LeadBoard.self, from: JSONEncoder().encode(board)) }
        func change(_ slug: String, _ body: (inout LeadTask) -> Void) { body(&board.tasks[board.taskIndex(slug)!]) }

        check("the board as first read")
        // The members' sessions.
        seen = TeamSeen(members: Dictionary(uniqueKeysWithValues: (56...59).map { (id("mix-\($0)"), TeamRowsTests.working) }), listed: true)
        check("the host's sessions listed")
        seen.members[id("mix-59")] = TeamRowsTests.member(activity: "Editing Parser.swift")
        check("a worker does something else")
        seen.members[id("mix-58")] = TeamRowsTests.member(needsYou: true, working: false, detail: "Which format?")
        check("a worker asks its lead")
        seen.members[id("mix-58")] = TeamRowsTests.working
        check("it works again")
        seen.members[id("mix-57")] = TeamRowsTests.ended
        check("a worker ended")
        seen.members[id("mix-57")] = nil
        check("its session left the list")
        seen.members[id("mix-2")] = TeamRowsTests.member(needsYou: true, working: false)
        check("a kept task's worker asks")
        seen.members[id("mix-2")] = TeamRowsTests.ended
        check("a kept task's worker ended")
        seen.members["w-rework"] = TeamRowsTests.working
        check("a failed task's worker works again")
        seen.members[id("mix-54")] = TeamRowsTests.working
        check("a blocked task's worker works again")
        seen.members[verifier] = TeamRowsTests.member(activity: "Reading the diff")
        check("the verifier reads")
        seen.members[verifier] = TeamRowsTests.member(needsYou: true, working: false)
        check("the verifier asks")
        seen.usageWaits["mix-55"] = ReviewUsageWait(model: "claude-opus-4-1", resetsAt: 1_800_003_600)
        check("its review waits for a usage limit")
        seen.usageWaits = [:]
        seen.members[verifier] = TeamRowsTests.ended
        check("the verifier ended")
        seen.members["f-1"] = TeamRowsTests.ended
        seen.members["f-2"] = TeamRowsTests.working
        check("one finder ended, the other works")
        seen.members["w-stalled"] = TeamRowsTests.working
        check("a stalled task's worker listed")
        #expect(cache.rows("/r", board: board, seen: seen).first { $0.id == "stalled" }?.state == "Stalled")
        // Its words can read the clock ("a message has waited 12 min"): made again with every change, never kept.
        #expect(TeamRows.readsClock(board.task("stalled")!) && !TeamRows.readsClock(board.task("mix-59")!))
        seen.listed = false
        check("the host's list unknown again")
        seen.listed = true
        check("and known")

        // The board, changed in place and read again.
        change("mix-59") { $0.checkpoints = ($0.checkpoints ?? []) + [LeadCheckpoint(text: "Parser done", at: 5)] }
        check("a checkpoint")
        try reread()
        check("read again, the same")
        try reread()
        change("mix-59") { $0.title = "Renamed: the task a folded one points at" }
        check("the task a folded one is folded into, renamed")
        change("mix-55") { $0.status = .done; $0.since = Self.now.timeIntervalSince1970 - 10 }
        check("the task a queued one waits on, merged")
        change("mix-58") { $0.status = .review; $0.since = Self.now.timeIntervalSince1970 - 60 }
        check("a task in review")
        change("panel") { $0.since = Self.now.timeIntervalSince1970 - 30 }
        check("a review that began later")
        try reread()
        change("mix-58") { $0.evidence = LeadEvidence(completion: .complete, integrity: .clean, summary: "Fine", commit: "abc") }
        check("ready to merge")
        change("mix-4") { $0.status = .done; $0.since = Self.now.timeIntervalSince1970 }
        check("a kept task merged")
        change("mix-20") { $0.status = .reverted }
        check("a merged task reverted")
        change("mix-3") { $0.worktree = "/r/.vibeswitcher/worktrees/mix-3" }
        check("a failed task with its worktree back")
        change("mix-52") { $0.after = ["mix-56", "nowhere"] }
        check("a queued task now after another")
        change("mix-56") { $0.status = .folded; $0.foldedInto = "mix-57" }
        check("that one folded into a third")
        change("folded") { $0.foldedInto = "gone" }
        check("folded into a task not on the board")

        // The list of tasks itself.
        board.tasks.append(TeamRowsTests.task("new", .planned))
        check("a task added")
        board.tasks.insert(TeamRowsTests.task("first", .running), at: 0)
        check("a task added first")
        board.tasks.removeAll { $0.id == "mix-1" || $0.id == "mix-40" }
        check("tasks archived")
        board.tasks.swapAt(3, 30)
        check("two tasks changed places")
        try reread()
        board.tasks.swapAt(10, 11)
        change("mix-12") { $0.title = "Renamed as two others changed places" }
        check("read again, two changed places and one renamed")
        change("mix-59") { $0.slug = "mix-59-renamed" }
        check("a slug changed")
        // Two tasks with one id (never written, but a board is read as it is).
        var twin = board.task("mix-6")!
        twin.title = "A twin"
        board.tasks.append(twin)
        check("two tasks with one id")
        change("mix-57") { $0.status = .blocked }
        check("a change with the twins there")
        board.tasks.removeLast()
        check("the twin gone")
        board.tasks = []
        check("no tasks")
        board.tasks = Self.mixedBoard().tasks
        check("another board")
        #expect(steps == 43)
    }

    /// Each key keeps its own rows, and a change seen under one is still to be made under the other.
    @Test func eachKeyKeepsItsOwnRows() {
        let cache = TeamRowsCache()
        var board = Self.mixedBoard()
        let seen = TeamSeen(members: [:], listed: true)
        let sidebar = cache.rows("sidebar|/r", board: board, seen: seen)
        let pane = cache.rows("/r", board: board, seen: TeamSeen(members: [:], listed: false))
        #expect(sidebar != pane)
        board.tasks[59].title = "Renamed"
        #expect(cache.rows("/r", board: board, seen: seen) == TeamRows.rows(board, seen: seen))
        #expect(cache.rows("sidebar|/r", board: board, seen: seen) == TeamRows.rows(board, seen: seen))
        cache.keep { $0 == "/r" }
        #expect(cache.rows("sidebar|/r", board: board, seen: seen) == TeamRows.rows(board, seen: seen))
    }
}

/// What a change costs the main thread on a busy lead's board of 300 tasks (most kept or failed and cleaned up, 8 at
/// work): board.json read again with one task changed (a worker's checkpoint), its rows asked for by the sidebar and
/// the Team tab and compared with the ones shown as the Team list compares them; and a worker's session saying what it
/// does now. The calling thread's CPU (`TeamChurnBench.cpu`), the read of the file aside (the boards' queue's).
/// `RESULT team-rows` lines. A bench: `scripts/test.sh --perf`.
struct TeamRowsBenchTests {
    private let scratch = Scratch()

    @Test(.tags(.perf), .enabled(if: perfRun, perfOnly)) func aChangeOnABusyBoardCostsTheMainThreadUnder50ms() throws {
        let root = scratch.url("busy-bench")
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".git/info"), withIntermediateDirectories: true)
        let store = BoardStore(root: root.path)
        try store.update { $0 = TeamRowsBusyBoardTests.busyBoard() }
        var files = LeadFiles()
        let cache = TeamRowsCache()
        var board = files.board(root.path)
        let sessions = TeamRowsBusyBoardTests.sessions(board)
        var shown = TeamRowsBusyBoardTests.draw(cache, root: root.path, board: board, sessions: sessions)
        let thread = mach_thread_self()
        func cpu(_ body: () -> Void) -> Double {
            let start = TeamChurnBench.cpu(of: thread)
            body()
            return (TeamChurnBench.cpu(of: thread) - start) * 1_000
        }
        /// The Team list's rows compared with the ones shown, each with the one of its id (`TeamRowView.==`), and the
        /// sidebar's line made.
        func compare(_ rows: (sidebar: [TeamRow], pane: [TeamRow])) -> Int {
            let before = Dictionary(shown.pane.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            _ = TeamRows.summary(rows.sidebar)
            return rows.pane.filter { before[$0.id] != $0 }.count
        }

        // A worker's checkpoint, eight times: the file read again each time.
        var boardChanges: [Double] = [], reads: [Double] = [], redrawn: [Int] = []
        for round in 0..<8 {
            try store.update { board in
                let index = 292 + round
                board.tasks[index].checkpoints = (board.tasks[index].checkpoints ?? []) + [LeadCheckpoint(text: "Checkpoint \(round)")]
            }
            reads.append(cpu { board = files.board(root.path) })
            var rows = shown
            var changed = 0
            boardChanges.append(cpu {
                rows = TeamRowsBusyBoardTests.draw(cache, root: root.path, board: board, sessions: sessions)
                changed = compare(rows)
            })
            redrawn.append(changed)
            shown = rows
        }
        #expect(shown.pane == TeamRows.rows(board, seen: cache.seen(root.path, board: board, rows: sessions, now: TeamRowsBusyBoardTests.now)))

        // A worker's session says what it does now, twenty times: the same board.
        var seenChanges: [Double] = []
        let worker = try #require(board.tasks[299].worker)
        var seen = cache.seen(root.path, board: board, rows: sessions, now: TeamRowsBusyBoardTests.now)
        for round in 0..<20 {
            seen.members[worker]?.activity = "Step \(round)"
            var rows = shown
            seenChanges.append(cpu {
                rows = (cache.rows("sidebar|" + root.path, board: board, seen: seen), cache.rows(root.path, board: board, seen: seen))
                _ = compare(rows)
            })
            shown = rows
        }
        #expect(shown.pane == TeamRows.rows(board, seen: seen))

        let worstBoard = boardChanges.max() ?? 0, worstSeen = seenChanges.max() ?? 0
        print(String(format: "RESULT team-rows tasks=%d board-change-main-ms=%.2f (worst %.2f) rows-redrawn=%d board-read-ms=%.1f member-change-main-ms=%.2f (worst %.2f)",
                     board.tasks.count, boardChanges.sorted()[boardChanges.count / 2], worstBoard, redrawn.max() ?? 0,
                     reads.sorted()[reads.count / 2], seenChanges.sorted()[seenChanges.count / 2], worstSeen))
        #expect(worstBoard < 50, "a board change took the main thread \(worstBoard) ms")
        #expect(worstSeen < 50, "a member's change took the main thread \(worstSeen) ms")
        // One task changed: one row to draw again, not every row told apart from an equal one read again.
        #expect(redrawn.max() == 1)
    }
}
