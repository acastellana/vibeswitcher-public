import Foundation
import VibeCore

/// What a team member's window session is doing, as the Team view reads it.
struct MemberSeen: Equatable {
    /// Its session runs and so does its agent.
    var live: Bool
    var needsYou: Bool
    /// Mid-turn (or still starting).
    var working: Bool
    /// What it's doing now, while it works.
    var activity: String?
    /// What it asks, while it waits on input (from its lead).
    var detail: String?
    /// Since when it's in its current state (working, waiting).
    var since: Date?
    /// When its session (or agent) started.
    var startedAt: Date?
}

/// A recorded stop or a hold on the model an audit would start on. No review clock runs while it waits.
struct ReviewUsageWait: Equatable {
    var model: String?
    var resetsAt: Double?

    var name: String { model.flatMap(AccountUsage.family).map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? "the account" }
    var state: String { model == nil ? "Waits for usage limit" : "Waits for \(name)" }
    var line: String {
        let whose = model == nil ? "The account's" : "\(name)'s"
        return whose + " limit " + (resetsAt.map { "resets \(UsageLimit.resetText($0))" } ?? "reset time is not known")
    }
}

/// A task as one line of the Team view: a status mark, its title, and its state in words with how long it's been in
/// it ("Working 12m", "Rework 1 · 22m", "In review 3m", "Waits on lead", "Queued"), from the board and what its sessions
/// are doing now.
struct TeamRow: Identifiable, Equatable {
    /// The order rows are shown in.
    enum Group: Int, Comparable, CaseIterable {
        case needsYou, working, review, queued, finished

        static func < (a: Group, b: Group) -> Bool { a.rawValue < b.rawValue }
    }

    /// The status mark: each has its own color and its own shape, so it reads without color too.
    enum Mark: CaseIterable {
        case waits, failed, blocked, stalled, ended, working, rework, review, merge, queued, merged, folded, kept, abandoned, reverted

        var symbol: String {
            switch self {
            // A worker or verifier waiting on its lead: not the red "!" that says you're needed.
            case .waits: return "ellipsis.bubble.fill"
            case .failed: return "xmark.octagon.fill"
            case .blocked: return "nosign"
            case .stalled: return "pause.circle.fill"
            case .ended: return "stop.circle.fill"
            case .working: return "circle.fill"
            case .rework: return "arrow.triangle.2.circlepath"
            case .review: return "diamond.fill"
            case .merge: return "checkmark.diamond.fill"
            case .queued: return "circle"
            case .merged: return "checkmark.circle.fill"
            case .folded: return "arrow.turn.down.right"
            case .kept: return "archivebox.fill"
            case .abandoned: return "minus.circle"
            case .reverted: return "arrow.uturn.backward.circle"
            }
        }

        var isRed: Bool { [.failed, .stalled, .ended].contains(self) }
    }

    var task: LeadTask
    var id: String { task.id }
    var group: Group
    var mark: Mark
    /// In words: "Working", "Rework 1", "In review", "Needs audit", "Ready to merge", "Waits on lead", "Failed", "Blocked",
    /// "Stalled", "Queued", "Merged", "Folded", "Abandoned".
    var state: String
    /// When the current stage began; nil when there's no clock to show (or nothing says when it began).
    var since: Date?
    /// The worker's latest checkpoint.
    var checkpoint: LeadCheckpoint?
    /// What the agent at work is doing now (its hooks' words).
    var activity: String?
    /// What it asks (waits on lead), why it's red, or, while reworked, why it last failed.
    var problem: String?
    /// The session whose agent is at work on it now: the worker, or the verifier in review.
    var agent: String?
    /// The task it's folded into (status folded): the row links to it. Nil when that task isn't on the board.
    var foldedInto: LeadTask?

    /// It has an agent at work: the line under it says what that agent is doing.
    var isLive: Bool { (group == .working || group == .review) && mark != .merge && mark != .waits }

    /// "Folded into <title>": the dim line of a folded task, its target's title a link.
    var foldedText: String? {
        guard mark == .folded else { return nil }
        return "Folded into " + (foldedInto?.title ?? task.foldedInto ?? "another task")
    }

    /// "Working 12m", "Rework 1 · 22m", "In review 3m", "Needs you", "Queued".
    func stateText(now: Date) -> String {
        guard let since else { return state }
        let elapsed = Durations.short(now.timeIntervalSince(since))
        return mark == .rework ? "\(state) · \(elapsed)" : "\(state) \(elapsed)"
    }

    /// The dim line under the title: for a task at work, what its agent is doing (the plain-language summary, else
    /// the latest checkpoint, else the live activity); for a red one, what it asks or why.
    func line(summary: String?) -> String? {
        if mark.isRed || [.waits, .blocked, .queued, .kept, .abandoned, .reverted].contains(mark) { return problem }
        if let foldedText { return foldedText }
        guard isLive else { return nil }
        return summary ?? checkpoint?.text ?? activity
    }

    /// The key its summary is cached under: the task and the agent it's about (a new worker is a new summary).
    var summaryKey: String? { agent.map { "task|\(task.id)|\($0)" } }

    /// What VoiceOver reads: "<title>: Working, 12 minutes, <line>".
    func spoken(now: Date, summary: String?) -> String {
        var parts = [state]
        if let since { parts.append(Self.spokenDuration(now.timeIntervalSince(since))) }
        if let line = line(summary: summary) { parts.append(line) }
        return "\(task.title): " + parts.joined(separator: ", ")
    }

    /// "12 minutes": in English whatever the Mac's language, like the rest of the row's words (its state, the line under
    /// it). Worked out without a formatter: the row's body says it on each draw (`Durations.spoken`).
    static func spokenDuration(_ seconds: TimeInterval) -> String { Durations.spoken(seconds) }
}

/// What a board's rows are made of besides the board: what its members' sessions are doing (`TeamRows.seen`, theirs
/// only), and whether the host's sessions are known (any is seen: a member missing then is gone). Another session's
/// change leaves it as it is, so the Team view isn't drawn again for it.
struct TeamSeen: Equatable {
    var members: [String: MemberSeen] = [:]
    var listed = false
    var usageWaits: [String: ReviewUsageWait] = [:]
}

extension LeadBoard {
    /// The same board as read, not only an equal one: each list the same storage (a copy of a board is the same, a
    /// changed copy or another read of the file is not). As cheap for a day's 254 tasks as for 4: a whole `==` walked
    /// them field by field, contract by contract, on every draw (hang-20261027-023457). Every stored property is
    /// here (`TeamChurnTests` counts them). An array changed in place keeps its storage only while nothing else holds
    /// it, and the board compared with is held (the cache's, SwiftUI's last view): a change made since copies first.
    func isSame(as other: LeadBoard) -> Bool {
        func same<T>(_ a: [T], _ b: [T]) -> Bool { a.isSameStorage(as: b) }
        func same<T>(_ a: [T]?, _ b: [T]?) -> Bool {
            switch (a, b) {
            case (nil, nil): return true
            case let (a?, b?): return same(a, b)
            default: return false
            }
        }
        return leadSession == other.leadSession && leadModel == other.leadModel && leadPid == other.leadPid && leadTTY == other.leadTTY && baseBranch == other.baseBranch
            && same(tasks, other.tasks) && same(questions, other.questions) && same(updates, other.updates) && same(reports, other.reports)
            && reportsSeenAt == other.reportsSeenAt && same(removed, other.removed) && same(allDone, other.allDone) && same(flakes, other.flakes)
            && archivedScores == other.archivedScores && same(archivedBatch, other.archivedBatch)
            && mainRed == other.mainRed && pipeline == other.pipeline
    }
}

extension LeadBoard {
    /// This board, just read, with what it has in common with `earlier` (the one read before it) being `earlier`'s own:
    /// a list that's equal is the earlier list (the same storage, so `isSame` and `isSameStorage` say so at once), and
    /// where the tasks changed, each task that didn't is the earlier one, its text and lists the earlier one's (an
    /// `==` with it later compares no text). On the boards' queue, with the read: every write of board.json (a
    /// checkpoint, a report, a progress line) gave the window a board equal in all but one task and the same in
    /// nothing, and telling 237 tasks' rows from equal ones on the main thread was part of its freezes (2026-12-03).
    func sharing(with earlier: LeadBoard?) -> LeadBoard {
        guard let earlier else { return self }
        var board = self
        func share<T: Equatable>(_ list: WritableKeyPath<LeadBoard, [T]>) {
            if board[keyPath: list] == earlier[keyPath: list] { board[keyPath: list] = earlier[keyPath: list] }
        }
        func share<T: Equatable>(_ list: WritableKeyPath<LeadBoard, [T]?>) {
            if board[keyPath: list] == earlier[keyPath: list] { board[keyPath: list] = earlier[keyPath: list] }
        }
        share(\.questions)
        share(\.updates)
        share(\.reports)
        share(\.removed)
        share(\.allDone)
        share(\.flakes)
        share(\.archivedBatch)
        // The tasks one by one: most of a board's bytes, and all but one the same after a worker's checkpoint.
        let old = earlier.tasks
        var same = tasks.count == old.count
        var byID: [String: LeadTask]?
        let shared = tasks.enumerated().map { index, task -> LeadTask in
            var before: LeadTask?
            if index < old.count, old[index].id == task.id {
                before = old[index]
            } else {
                same = false
                if byID == nil { byID = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) }
                before = byID?[task.id]
            }
            if var before {
                if before == task { return before }
                // Every write of board.json stamps every task's score with the time of the write
                // (`LeadBoard.refreshScores`), and nothing reads the stamp: with only that new, it's the task before,
                // or every task, and every row, would be another after each write.
                if let asOf = task.score?.asOf, before.score != nil {
                    let earlier = before
                    before.score?.asOf = asOf
                    if before == task { return earlier }
                }
            }
            same = false
            return task
        }
        board.tasks = same ? old : shared
        return board
    }
}

extension Array {
    /// The same array, not only an equal one: the same storage (see `LeadBoard.isSame`). A cache that keeps the array
    /// it compares with keeps its storage from being reused by another.
    func isSameStorage(as other: [Element]) -> Bool {
        count == other.count && (isEmpty || withUnsafeBufferPointer { a in other.withUnsafeBufferPointer { $0.baseAddress == a.baseAddress } })
    }
}

/// A board's finished tasks' rows in the order shown, and each task's place on the board: the rows of the tasks under
/// way are merged into them (`TeamRows.rows`, every row from scratch; the window's are kept in `TeamRowsCache`).
struct TeamHistory {
    let rows: [TeamRow]
    let position: [String: Int]

    init(_ board: LeadBoard) {
        position = TeamRows.positions(board)
        rows = TeamRows.sorted(board.tasks.filter(TeamRows.readsBoardOnly).map { TeamRows.row($0, seen: [:], board: board) }, position: position)
    }
}

/// What one task's row reads of the team's sessions (`TeamRows.row`): its worker's, those of the verifiers it waits on,
/// whether the host's list is known, and its review's wait for a usage limit. Its row is made again when this changes,
/// or its task does.
private struct TaskSeen: Equatable {
    var worker: MemberSeen?
    var verifiers: [MemberSeen?] = []
    var listed: Bool
    var usageWait: ReviewUsageWait?

    init(_ task: LeadTask, _ seen: TeamSeen) {
        worker = task.worker.flatMap { seen.members[$0] }
        if task.verifier != nil || task.panel != nil { verifiers = task.awaitedVerifiers.map { seen.members[$0] } }
        listed = seen.listed
        usageWait = seen.usageWaits.isEmpty ? nil : seen.usageWaits[task.id]
    }
}

/// Each lead's Team rows as last made (`TeamRows.rows`), kept while its board's tasks and its members' sessions are the
/// same. The Team tab and the sidebar ask on every draw, and every session the host changed redrew them: mapping and
/// sorting a day's 200-odd tasks each time froze the window for seconds (10-24, 10-25). When they change, only the rows
/// of the tasks that changed, or whose sessions did, are made again and put in their places: a board of 237 tasks, 122
/// kept and 111 failed and cleaned up, had every one of them made and sorted again for each checkpoint written to
/// board.json and each thing a worker's session said it was doing, twice (the sidebar's, the Team tab's), in freezes of
/// 2.5 to 4 s (hang-20261203-211857, -211901, -212419).
final class TeamRowsCache {
    /// A board's rows as last made under a key, and what they were made from.
    private struct Kept {
        /// The board's tasks: the same ones while the same storage (`isSameStorage`; the rest of a board, its reports
        /// and questions, no row reads). Held, so its storage isn't another list's meanwhile.
        var tasks: [LeadTask]
        var seen: TeamSeen
        /// In the order shown.
        var rows: [TeamRow]
        /// Each task's row, to change one by one; nil when two tasks share an id (their rows are made from scratch).
        var parts: Parts?
    }

    /// The rows by task, in the board's order.
    private struct Parts {
        var made: [TeamRow]
        /// What each read of the sessions.
        var reads: [TaskSeen]
        /// Whether each reads other tasks (`TeamRows.readsOtherTasks`).
        var tied: [Bool]
        /// The places on the board of `Kept.rows`, in the order shown.
        var order: [Int]
    }

    private var kept: [String: Kept] = [:]
    private var members: [String: (tasks: [LeadTask], ids: Set<String>)] = [:]
    private var summaries: [String: (rows: [TeamRow], text: String)] = [:]
    /// How many times rows were made, some or all of them (for tests).
    private(set) var made = 0
    /// How many times every task's row was made from scratch, the finished ones' with them (for tests): once a list of
    /// tasks, not for a change to some of them or to their sessions.
    private(set) var finishedMade = 0

    /// What `board`'s rows read of the window's `rows` (`TeamRows.seen`), under `key`: only its members' rows are
    /// looked at, and whether the host's sessions are known at all.
    func seen(_ key: String, board: LeadBoard, rows: [WindowRow], now: Date, usageWaits: [String: ReviewUsageWait] = [:]) -> TeamSeen {
        let ids: Set<String>
        if let kept = members[key], kept.tasks.isSameStorage(as: board.tasks) {
            ids = kept.ids
        } else {
            ids = TeamRows.members(board)
            members[key] = (board.tasks, ids)
        }
        let theirs = rows.filter { row in row.hostID.map { ids.contains($0.uuidString) } ?? false }
        return TeamSeen(members: TeamRows.seen(theirs, now: now), listed: rows.contains { $0.hostID != nil }, usageWaits: usageWaits)
    }

    /// `board`'s rows (`TeamRows.rows`): the ones last handed out under `key` while its tasks and `seen` are the same,
    /// and while no row came out different; else with the rows that changed made again, the others as they were.
    func rows(_ key: String, board: LeadBoard, seen: TeamSeen) -> [TeamRow] {
        if let last = kept[key] {
            let sameTasks = last.tasks.isSameStorage(as: board.tasks)
            if sameTasks, last.seen == seen { return last.rows }
            made += 1
            if let changed = Self.changed(last, board: board, seen: seen, sameTasks: sameTasks) {
                kept[key] = changed
                return changed.rows
            }
        } else {
            made += 1
        }
        finishedMade += 1
        let fresh = Self.fresh(board, seen: seen)
        kept[key] = fresh
        return fresh.rows
    }

    /// The sidebar's line for `board`'s rows (`TeamRows.summary`), counted once a list of rows.
    func summary(_ key: String, board: LeadBoard, seen: TeamSeen) -> String {
        let rows = rows(key, board: board, seen: seen)
        if let kept = summaries[key], kept.rows.isSameStorage(as: rows) { return kept.text }
        let text = TeamRows.summary(rows)
        summaries[key] = (rows, text)
        return text
    }

    /// Every row made and sorted.
    private static func fresh(_ board: LeadBoard, seen: TeamSeen) -> Kept {
        let tasks = board.tasks
        // Two tasks with one id have one place in the order (`TeamRows.positions`): as `TeamRows.rows` sorts them.
        guard Set(tasks.map(\.id)).count == tasks.count else {
            return Kept(tasks: tasks, seen: seen, rows: TeamRows.rows(board, seen: seen), parts: nil)
        }
        let made = tasks.map { TeamRows.row($0, seen: seen.members, listed: seen.listed, board: board, usageWait: seen.usageWaits[$0.id]) }
        // The order is total (a task's place breaks every tie): the one `TeamRows.rows` gives.
        let order = made.indices.sorted { TeamRows.precedes(made[$0], made[$1], places: ($0, $1)) }
        let parts = Parts(made: made, reads: tasks.map { TaskSeen($0, seen) }, tied: tasks.map(TeamRows.readsOtherTasks), order: order)
        return Kept(tasks: tasks, seen: seen, rows: order.map { made[$0] }, parts: parts)
    }

    /// `last` brought to `board` and `seen`: the rows of the tasks that changed, or whose sessions did, made again and
    /// put in their places among the others; nil when the list of tasks isn't the one before (a task added, archived
    /// or moved: every row from scratch).
    private static func changed(_ last: Kept, board: LeadBoard, seen: TeamSeen, sameTasks: Bool) -> Kept? {
        guard var parts = last.parts else { return nil }
        let tasks = board.tasks
        guard tasks.count == parts.made.count else { return nil }
        // The tasks that aren't the ones their rows were made from. Read again, a task that didn't change is the one
        // before (`LeadBoard.sharing`): equal at once.
        var different = Set<Int>()
        if !sameTasks {
            for index in tasks.indices {
                guard tasks[index].id == parts.made[index].task.id else { return nil }
                if tasks[index] != parts.made[index].task { different.insert(index) }
            }
        }
        var moved: [Int] = []
        for index in tasks.indices {
            let task = tasks[index]
            let isDifferent = different.contains(index)
            let reads = TaskSeen(task, seen)
            let tied = isDifferent ? TeamRows.readsOtherTasks(task) : parts.tied[index]
            // A row that reads other tasks (the one it's folded into, the ones it waits on) is made again when any did;
            // one that reads the clock (a stall's "has waited 12 min"), with every change, as all of them were.
            guard isDifferent || reads != parts.reads[index] || (!different.isEmpty && tied) || TeamRows.readsClock(task) else { continue }
            parts.reads[index] = reads
            parts.tied[index] = tied
            let row = TeamRows.row(task, seen: seen.members, listed: seen.listed, board: board, usageWait: reads.usageWait)
            if row != parts.made[index] {
                parts.made[index] = row
                moved.append(index)
            }
        }
        // Nothing shown changed: the very rows handed out before, so what's drawn from them is left as it is.
        guard !moved.isEmpty else { return Kept(tasks: tasks, seen: seen, rows: last.rows, parts: parts) }
        // The others keep their order; the changed ones, sorted, are merged into it (the order is total: as sorted whole).
        let made = parts.made
        let gone = Set(moved)
        moved.sort { TeamRows.precedes(made[$0], made[$1], places: ($0, $1)) }
        var order: [Int] = []
        order.reserveCapacity(parts.order.count)
        var next = moved.startIndex
        for place in parts.order where !gone.contains(place) {
            while next < moved.endIndex, TeamRows.precedes(made[moved[next]], made[place], places: (moved[next], place)) {
                order.append(moved[next])
                next += 1
            }
            order.append(place)
        }
        order += moved[next...]
        parts.order = order
        return Kept(tasks: tasks, seen: seen, rows: order.map { made[$0] }, parts: parts)
    }

    /// Only these keys still have a lead.
    func keep(where keep: (String) -> Bool) {
        kept = kept.filter { keep($0.key) }
        members = members.filter { keep($0.key) }
        summaries = summaries.filter { keep($0.key) }
    }
}

enum TeamRows {
    /// Uses the witness's existing transcript observation and the account's recorded holds, off the draw path.
    static func usageWaits(_ board: LeadBoard, team: TeamReading, now: Date, root: String? = nil) -> [String: ReviewUsageWait] {
        var usage = team.usage
        // Include this look's refusals, just as status does, before the tool server has kept them.
        for task in board.tasks {
            for id in task.members {
                guard team.hosted[id]?.isLive == true, case .usageLimit(let limit)? = team.watched[id]?.activity,
                      var reading = AccountUsage.sessionReading(limit, model: task.launchedModels?[id], now: now) else { continue }
                if reading.account == nil {
                    // A refusal already recorded before /login belongs to that account, never the new one.
                    if usage.limits.contains(where: {
                        $0.reached && $0.name == reading.name && $0.model == reading.model
                            && $0.resetsAt == reading.resetsAt && $0.at == reading.at
                    }) { continue }
                    reading.account = usage.account
                }
                usage.limits.append(reading)
            }
        }
        var waits: [String: ReviewUsageWait] = [:]
        for task in board.tasks where task.status == .review && task.evidence == nil {
            let reviewing = task.awaitedVerifiers.contains { id in
                if case .working? = team.watched[id]?.activity { return team.hosted[id]?.isLive == true }
                return false
            }
            if reviewing { continue }
            let stopped = task.awaitedVerifiers.first { id in
                if case .usageLimit? = team.watched[id]?.activity { return team.hosted[id]?.isLive == true }
                return false
            }
            if let id = stopped, case .usageLimit(let limit)? = team.watched[id]?.activity {
                let model = task.launchedModels?[id].flatMap { $0.isEmpty ? nil : $0 }
                    ?? AccountUsage.fromRefusal(limit, model: nil, now: now)?.model
                waits[task.id] = ReviewUsageWait(model: model, resetsAt: limit.resetsAt)
                continue
            }
            // An existing verifier can keep working even while new starts are held back.
            guard task.verifier == nil, task.reviewLevel != .none || task.auditNeeded != nil || task.riskRaised != nil else { continue }
            let fallback = usage.fableHeldBack(now: now) != nil
            let workers = usage.startModel(team.workerModel, now: now)
            func auditModel(security: Bool) -> String {
                team.workflow.auditModel(workerModel: workers, taskModel: usage.startModel(task.intendedModel, now: now),
                    launchedModel: task.worker.flatMap { task.launchedModels?[$0] }.flatMap { $0.isEmpty || $0.hasPrefix("codex") ? nil : $0 },
                    heldBack: fallback ? AccountUsage.heldBackFamily : nil, security: security,
                    refused: usage.unavailableModels(now: now))
            }
            let ordinary = auditModel(security: false), secure = auditModel(security: true)
            var model = ordinary
            if ordinary != secure {
                // Only inspect the branch when its security classification changes which held model it needs.
                guard usage.hold(model: ordinary, now: now, ignoring: team.ignoreUsageLimits) != nil
                    || usage.hold(model: secure, now: now, ignoring: team.ignoreUsageLimits) != nil else { continue }
                let security: Bool
                if let root, let branch = task.branch {
                    // The audit's existing classifier, on the read queue, never as a row draws.
                    security = LeadToolset.securityReason(root: root, head: branch, workflow: team.workflow, raised: task.riskRaised) != nil
                } else {
                    // auditNeeded also says "Its review is audit." for ordinary audits; only a security reason counts.
                    security = task.auditNeeded?.hasPrefix("It touches sensitive_paths (") == true || task.riskRaised.map { raised in
                        raised.byModel || LeadRisk.patterns.contains { $0.what != "adds locks or threads" && raised.reason.contains($0.what) }
                    } == true
                }
                if security { model = secure }
            }
            if let limit = usage.hold(model: model, now: now, ignoring: team.ignoreUsageLimits) {
                waits[task.id] = ReviewUsageWait(model: model, resetsAt: limit.resetsAt)
            }
        }
        return waits
    }

    /// What the team's sessions are doing, by host id (the board's `worker` and `verifier`).
    static func seen(_ rows: [WindowRow], now: Date) -> [String: MemberSeen] {
        var seen: [String: MemberSeen] = [:]
        for row in rows {
            guard let id = row.hostID?.uuidString else { continue }
            let state = row.state(now: now)
            let live = LeadTeams.isLive(row)
            // A window session whose agent hasn't shown up yet is being briefed.
            let activity = row.session?.activity ?? (row.session == nil && live && state.group == .working ? "Starting…" : nil)
            let started: Date
            switch row.content {
            case .agent(let session): started = session.startedAt
            case .hosted(let info): started = info.startedAt
            }
            // Asking: on a prompt, or waiting on input from its lead (its row reads "waits on lead", group working).
            let asking = state.group == .needsYou || row.session?.status == .needsInput
            seen[id] = MemberSeen(live: live, needsYou: live && asking, working: live && !asking && state.group == .working,
                                  activity: activity, detail: row.session?.detail, since: state.since, startedAt: started)
        }
        return seen
    }

    /// The board's tasks as rows, in the order shown: needing you (what asks you first), at work, in review, queued
    /// (in the board's planned order), finished (latest first).
    /// The host's sessions are known once any is seen (the lead's own, at least): a worker or verifier missing from
    /// them then is gone (a replaced host takes its sessions with it).
    static func rows(_ board: LeadBoard, seen: [String: MemberSeen]) -> [TeamRow] {
        rows(board, seen: TeamSeen(members: seen, listed: !seen.isEmpty))
    }

    static func rows(_ board: LeadBoard, seen: TeamSeen) -> [TeamRow] {
        rows(board, seen: seen, history: TeamHistory(board))
    }

    /// Merged, folded, abandoned or reverted: its row reads the board alone, never what a session is doing (`row`).
    static func readsBoardOnly(_ task: LeadTask) -> Bool {
        [.done, .folded, .abandoned, .reverted].contains(task.status)
    }

    /// The other tasks' rows merged into `history` (of the same board), in the order shown: only the tasks under way
    /// are sorted, the finished ones were once a board (a sort of all 254 rows was most of a frozen refresh, 10-27).
    static func rows(_ board: LeadBoard, seen: TeamSeen, history: TeamHistory) -> [TeamRow] {
        let open = sorted(board.tasks.filter { !readsBoardOnly($0) }.map { row($0, seen: seen.members, listed: seen.listed, board: board, usageWait: seen.usageWaits[$0.id]) },
                          position: history.position)
        // Both in the order shown, and it's total (a task's place breaks every tie): merged, it's as if sorted together.
        var rows: [TeamRow] = []
        rows.reserveCapacity(open.count + history.rows.count)
        var next = history.rows.startIndex
        for row in open {
            while next < history.rows.endIndex, precedes(history.rows[next], row, position: history.position) {
                rows.append(history.rows[next])
                next += 1
            }
            rows.append(row)
        }
        rows += history.rows[next...]
        return rows
    }

    /// Each task's place on the board.
    static func positions(_ board: LeadBoard) -> [String: Int] {
        Dictionary(board.tasks.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// Every task's row, sorted at once (the order `rows` keeps).
    static func sorted(_ rows: [TeamRow], board: LeadBoard) -> [TeamRow] {
        sorted(rows, position: positions(board))
    }

    static func sorted(_ rows: [TeamRow], position: [String: Int]) -> [TeamRow] {
        rows.sorted { precedes($0, $1, position: position) }
    }

    private static func precedes(_ a: TeamRow, _ b: TeamRow, position: [String: Int]) -> Bool {
        precedes(a, b, places: (position[a.id, default: 0], position[b.id, default: 0]))
    }

    /// `a` is shown before `b`; `places`: their tasks' places on the board, which break every tie (looked up only then).
    static func precedes(_ a: TeamRow, _ b: TeamRow, places: @autoclosure () -> (Int, Int)) -> Bool {
        if a.group != b.group { return a.group < b.group }
        func byPlace() -> Bool {
            let (x, y) = places()
            return x < y
        }
        switch a.group {
        case .needsYou:
            if (a.mark == .waits) != (b.mark == .waits) { return a.mark == .waits }
            return byPlace()
        case .working:
            let (x, y) = (a.task.startedAt ?? a.task.createdAt, b.task.startedAt ?? b.task.createdAt)
            return x != y ? x < y : byPlace()
        case .review:
            let (x, y) = (a.since ?? .distantFuture, b.since ?? .distantFuture)
            return x != y ? x < y : byPlace()
        case .queued: return byPlace()
        case .finished:
            let (x, y) = (finishedAt(a.task), finishedAt(b.task))
            return x != y ? x > y : byPlace()
        }
    }

    /// Its row's words read the clock (`row`): a stalled task's, which can say how long a message has waited
    /// (`LeadStall.why`).
    static func readsClock(_ task: LeadTask) -> Bool { task.stall != nil }

    /// Its row reads other tasks of the board (`row`): the one it's folded into, the ones it waits on (`waitsOn`).
    static func readsOtherTasks(_ task: LeadTask) -> Bool {
        task.foldedInto != nil || !(task.after ?? []).isEmpty
    }

    /// The sessions a board names, the only ones its rows read: each task's worker, verifier and finders.
    static func members(_ board: LeadBoard) -> Set<String> {
        var ids: Set<String> = []
        for task in board.tasks {
            if let worker = task.worker { ids.insert(worker) }
            if let verifier = task.verifier { ids.insert(verifier) }
            if let panel = task.panel { ids.formUnion(panel.sessions) }
        }
        return ids
    }

    /// `seen` as a board's rows read it: its members' sessions only, and whether the host's are known at all.
    static func seen(_ seen: [String: MemberSeen], members: Set<String>) -> TeamSeen {
        TeamSeen(members: seen.filter { members.contains($0.key) }, listed: !seen.isEmpty)
    }

    private static func finishedAt(_ task: LeadTask) -> Double { task.merged?.at ?? task.since ?? task.createdAt }

    /// When the current stage began: the board's stamp of its status, else the start of the session at work on it
    /// (the worker, the verifier), else unknown. Never when the task was made: an old board without stamps would
    /// read hours for everything.
    static func stageStart(_ task: LeadTask, session: MemberSeen?) -> Date? {
        if let since = task.since { return Date(timeIntervalSince1970: since) }
        return session?.startedAt
    }

    /// One task's row. `listed`: `seen` holds every session the host has, so a worker or verifier missing from it is
    /// gone (false: nothing is known of the missing ones). `board`: where a folded task's target is found.
    static func row(_ task: LeadTask, seen: [String: MemberSeen], listed: Bool = false, board: LeadBoard? = nil, usageWait: ReviewUsageWait? = nil) -> TeamRow {
        let worker = task.worker.flatMap { seen[$0] }
        // With several finders, the first that hasn't submitted (one that has may end while the others work).
        let awaited = task.awaitedVerifier { seen[$0].map { !$0.live } ?? listed }
        let verifier = awaited.flatMap { seen[$0] }
        let workerGone = listed && task.worker != nil && worker == nil
        let verifierGone = listed && awaited != nil && verifier == nil
        var row = TeamRow(task: task, group: .queued, mark: .queued, state: "Queued", since: nil,
                          checkpoint: task.checkpoints?.last, activity: nil, problem: nil, agent: nil)

        func red(_ mark: TeamRow.Mark, _ state: String, _ problem: String?, since: Date?) {
            row.group = .needsYou
            row.mark = mark
            row.state = state
            row.problem = problem
            row.since = since
        }

        // A session waiting on an answer waits on its lead, whatever the board says (a finished task's is history).
        if ![.done, .folded, .abandoned, .reverted].contains(task.status), let worker, worker.needsYou {
            red(.waits, LeadTeams.waitsOnLeadLabel, worker.detail.flatMap { $0.isEmpty ? nil : $0 } ?? "The worker is waiting for an answer.", since: nil)
            row.agent = task.worker
            return row
        }
        if task.status == .review, usageWait == nil, let verifier, verifier.needsYou {
            red(.waits, LeadTeams.waitsOnLeadLabel, verifier.detail.flatMap { $0.isEmpty ? nil : $0 } ?? "The verifier is waiting for an answer.", since: nil)
            row.agent = task.verifier
            return row
        }

        // A failed or blocked task whose worker is at work again is being reworked: what's happening now, not the
        // last verdict.
        let working = worker.map { $0.live && $0.working } ?? false
        let status: LeadTask.Status = [.failed, .blocked].contains(task.status) && working && task.worktree != nil ? .running : task.status
        // Back at work on its own (the user told it, say): the board's round count hasn't caught up yet.
        let rework = task.rework + (task.status == .failed && status == .running ? 1 : 0)

        switch status {
        case .done:
            row.group = .finished
            row.mark = .merged
            row.state = "Merged"
        case .folded:
            // Its work merges with the task it's folded into: finished with the merged ones, never failed.
            row.group = .finished
            row.mark = .folded
            row.state = "Folded"
            row.foldedInto = task.foldedInto.flatMap { board?.task($0) }
        case .abandoned:
            // Given up by the lead: finished, apart from the merged ones, never failed.
            row.group = .finished
            row.mark = .abandoned
            row.state = "Abandoned"
            row.problem = task.abandonedBecause
        case .reverted:
            // Merged, then undone by the lead's revert: finished, with why.
            row.group = .finished
            row.mark = .reverted
            row.state = "Reverted"
            row.problem = task.merged?.revertReason
        case .failed where task.worktree == nil && task.worker != nil:
            // Cleaned up without merging.
            row.group = .finished
            row.mark = .abandoned
            row.state = "Abandoned"
        case .planned:
            row.problem = waitsOn(task, board: board)
        case .running:
            if let worker, !worker.live {
                red(.ended, "Worker ended", "The worker ended without reporting.", since: nil)
                return row
            }
            if workerGone {
                red(.ended, "Worker ended", "Its session is gone (the session host was replaced); the lead can start it again in its worktree.", since: nil)
                return row
            }
            // The witness saw it stop making progress, whatever its screen says: "Stalled 2h", since it last did something.
            if let stall = task.stall, stall.showsAsStalled, worker?.live ?? false {
                let why = stall.why()
                red(.stalled, "Stalled", why.prefix(1).uppercased() + why.dropFirst() + ".", since: Date(timeIntervalSince1970: stall.lastActivity))
                row.agent = task.worker
                return row
            }
            row.group = .working
            row.mark = rework > 0 ? .rework : .working
            row.state = rework > 0 ? "Rework \(rework)" : StateWord.working.label
            row.since = stageStart(task, session: worker)
            row.activity = working ? worker?.activity : nil
            row.agent = task.worker
            if rework > 0 { row.problem = task.setback?.reason }
        case .review:
            row.group = .review
            row.since = stageStart(task, session: verifier)
            if task.evidence?.passes == true {
                row.mark = .merge
                row.state = "Ready to merge"
            } else if task.evidence == nil, let usageWait {
                row.mark = .waits
                row.state = usageWait.state
                row.problem = usageWait.line
                row.checkpoint = nil
                row.since = nil
            } else if task.reviewLevel == .none, task.verifier == nil, task.evidence == nil, let why = task.auditNeeded {
                // Review none, but its branch touches sensitive_paths (say): merge refuses it until an audit passes.
                row.mark = .review
                row.state = "Needs audit"
                row.activity = why
            } else if let raised = task.riskRaised, task.verifier == nil, task.evidence == nil {
                // The risk check raised it from review none to audit (see `LeadRisk`): it says why until its audit starts.
                row.mark = .review
                row.state = "Needs audit"
                row.activity = "Raised to audit: \(raised.reason)"
            } else if task.reviewLevel == .none, task.verifier == nil, task.evidence == nil {
                // Review none: its worker's done report is what merge takes, with the merge's own test run.
                row.mark = .merge
                row.state = "Ready to merge"
            } else if let verifier, !verifier.live, task.evidence == nil, let retry = task.verifierRetry, let second = retry.second,
                      awaited.map(retry.verifiers.contains) == true {
                // auto_advance audited it again once, and that verifier ended too: the lead decides.
                red(.ended, "Verifier ended twice", "Both verifiers ended without a verdict (\(retry.first); then \(second)); the lead decides what next.", since: nil)
            } else if let verifier, !verifier.live, task.evidence == nil {
                red(.ended, "Verifier ended", "The verifier ended without a verdict.", since: nil)
            } else if verifierGone, task.evidence == nil {
                red(.ended, "Verifier ended", "Its session is gone with no verdict (the session host was replaced); the lead audits again.", since: nil)
            } else {
                row.mark = .review
                row.state = "In review"
                row.agent = task.verifier
                row.activity = verifier.flatMap { $0.working ? ($0.activity ?? "Checking the work") : nil }
                    ?? (task.verifier == nil ? "Waiting for the audit" : nil)
                // Several finders: how many have submitted, before what one of them does.
                if let panel = task.panel, task.evidence == nil {
                    row.activity = panel.progress + (row.activity.map { " · \($0)" } ?? "")
                }
            }
        case .failed:
            if let audits = task.audits, audits.reconsider {
                // Rounds of fixes aren't landing: the lead re-rolls it, re-plans it or asks you, rather than another round.
                red(.failed, "Reconsider", "Reconsider the approach: \(audits.reconsiderCause); the lead re-rolls it, re-plans it or asks you.",
                    since: task.since.map(Date.init(timeIntervalSince1970:)))
            } else {
                red(.failed, "Failed", task.setback?.reason ?? task.evidence?.summary ?? "It failed; the lead decides what next.",
                    since: task.since.map(Date.init(timeIntervalSince1970:)))
            }
        case .blocked:
            let context = task.notes?.filter { $0.kind == .context && $0.at >= (task.since ?? -.infinity) }.max { $0.at < $1.at }?.text
            red(.blocked, "Blocked", waitsOn(task, board: board) ?? context ?? task.blocker, since: task.since.map(Date.init(timeIntervalSince1970:)))
        case .kept:
            // Held back on purpose: finished for now, not failed.
            row.group = .finished
            row.mark = .kept
            row.state = "Kept"
            row.problem = task.keptBecause
        }
        return row
    }

    /// "Waits on <title>, <title>": `task`'s after tasks not done yet, by title (a folded one by the task carrying it
    /// while still on the board); nil when none is left, or the board isn't known. Only finished tasks leave board.json
    /// (`BoardStore.archivable`), so omit missing tasks without reading the archive on a row rebuild. An archived
    /// folded task can still have a live carrier: the row omits that wait, while the start gate resolves it from the
    /// archive. This deliberately shows less than the gate knows to keep row rebuilds free of archive I/O.
    static func waitsOn(_ task: LeadTask, board: LeadBoard?) -> String? {
        guard let board, let after = task.after, !after.isEmpty else { return nil }
        let open = after.compactMap { slug -> String? in
            var other = board.task(slug)
            if other?.status == .folded, let carrier = other?.foldedInto { other = board.task(carrier) ?? other }
            guard let other else { return nil }
            if other.status == .done { return nil }
            return other.title + (other.isAbandoned ? " (abandoned)" : "")
        }
        return open.isEmpty ? nil : "Waits on " + open.joined(separator: ", ")
    }

    /// An ended worker or verifier of a finished task (merged, folded, abandoned): the lead's history, not the list's. The host is
    /// told to forget these (see `LeadController`); until it has, the team folding leaves them out.
    static func isHistory(_ row: WindowRow, boards: [String: LeadBoard], now: Date) -> Bool {
        guard let folder = row.teamFolder, !LeadTeams.isLive(row), let root = LeadTeams.root(ofWorktree: folder),
              let slug = LeadTeams.task(ofWorktree: folder), let task = boards[(root as NSString).standardizingPath]?.task(slug) else { return false }
        return LeadTeams.isFinished(task)
    }

    /// The lead row's "team: 1 waits on lead · 2 working · 1 in review · 1 blocked · 3 queued", from the board's tasks as
    /// their rows read them (a worker that hasn't begun is queued or starting, never idle). The ones asking, failed or
    /// ended are the lead's to handle: "needs you" is only ever you. A blocked one waits on other tasks (as the Team
    /// view's header says), not on the lead.
    static func summary(_ rows: [TeamRow]) -> String {
        var counts: [TeamRow.Group: Int] = [:]
        var blocked = 0
        for row in rows {
            if row.mark == .blocked { blocked += 1 } else { counts[row.group, default: 0] += 1 }
        }
        var parts: [String] = []
        if let count = counts[.needsYou] { parts.append(LeadTeams.waitsOnLead(count)) }
        if let count = counts[.working] { parts.append(StateWord.working.counted(count)) }
        if let count = counts[.review] { parts.append("\(count) in review") }
        if blocked > 0 { parts.append("\(blocked) blocked") }
        if let count = counts[.queued] { parts.append("\(count) queued") }
        return parts.isEmpty ? "team: none running" : "team: " + parts.joined(separator: " · ")
    }

    /// "Merged (4)", "Merged (44, 3 folded) · Kept (1) · Abandoned (1)": a task folded into another counts with the
    /// merged ones (its work merges there), the number saying how many of them were folded.
    static func finishedTitle(_ finished: [TeamRow]) -> String {
        let merged = finished.filter { $0.mark == .merged }.count
        let folded = finished.filter { $0.mark == .folded }.count
        let kept = finished.filter { $0.mark == .kept }.count
        let reverted = finished.filter { $0.mark == .reverted }.count
        let abandoned = finished.count - merged - folded - kept - reverted
        return "Merged (\(merged + folded)\(folded > 0 ? ", \(folded) folded" : ""))" + (kept > 0 ? " · Kept (\(kept))" : "")
            + (reverted > 0 ? " · Reverted (\(reverted))" : "") + (abandoned > 0 ? " · Abandoned (\(abandoned))" : "")
    }
}

/// The lead's own decisions as the Team view shows them: a new one in full view for a couple of minutes, then fading
/// and blurring for a minute, then folded into "Earlier decisions (n)".
enum DecisionFeed {
    /// How long a new decision stays in full view, then how long it takes to fade (seconds).
    static let shown: Double = 120
    static let fade: Double = 60
    /// A decision longer than this gets a plain one-line summary.
    static let long = 80

    enum Phase: Equatable {
        case fresh
        /// Fading out: 0 just begun, 1 gone.
        case fading(Double)
        case folded
    }

    /// Where a decision is in its fade. With Reduce Motion there's no fade: it folds when its time in view is up.
    static func phase(_ decision: LeadDecision, now: Double, reduceMotion: Bool) -> Phase {
        let age = now - decision.at
        if age < shown { return .fresh }
        if reduceMotion || age >= shown + fade { return .folded }
        return .fading((age - shown) / fade)
    }

    /// How a fading decision looks: its opacity and blur radius.
    static func look(_ phase: Phase) -> (opacity: Double, blur: Double) {
        switch phase {
        case .fresh: return (1, 0)
        case .fading(let progress): return (1 - 0.8 * progress, 3 * progress)
        case .folded: return (0, 3)
        }
    }

    typealias Split = (recent: [(decision: LeadDecision, phase: Phase)], earlier: [LeadDecision])

    /// The recent decisions (newest first, with their phase) and the earlier ones (newest first).
    static func split(_ decisions: [LeadDecision], now: Double, reduceMotion: Bool) -> Split {
        split(sorted: decisions.sorted(by: { $0.at > $1.at }), now: now, reduceMotion: reduceMotion)
    }

    /// `split` of decisions sorted newest first already.
    private static func split(sorted decisions: [LeadDecision], now: Double, reduceMotion: Bool) -> Split {
        var recent: [(LeadDecision, Phase)] = []
        var earlier: [LeadDecision] = []
        for decision in decisions {
            let phase = phase(decision, now: now, reduceMotion: reduceMotion)
            if phase == .folded { earlier.append(decision) } else { recent.append((decision, phase)) }
        }
        return (recent, earlier)
    }

    /// `split`, kept by its inputs: the view's body asks for it on every update, many a second while the window
    /// updates (hang-20261027-202749), and its clock moves once a second at most. The decisions are sorted again only
    /// when they change.
    final class Cache {
        private var sorted: (decisions: [LeadDecision], sorted: [LeadDecision])?
        private var kept: (decisions: [LeadDecision], now: Double, reduceMotion: Bool, split: Split)?
        /// How many times it was split, and sorted (for tests).
        private(set) var made = 0
        private(set) var sorts = 0

        func split(_ decisions: [LeadDecision], now: Double, reduceMotion: Bool) -> Split {
            if let kept, kept.now == now, kept.reduceMotion == reduceMotion, kept.decisions == decisions { return kept.split }
            made += 1
            let order: [LeadDecision]
            if let sorted, sorted.decisions == decisions {
                order = sorted.sorted
            } else {
                sorts += 1
                order = decisions.sorted { $0.at > $1.at }
                sorted = (decisions, order)
            }
            let split = DecisionFeed.split(sorted: order, now: now, reduceMotion: reduceMotion)
            kept = (decisions, now, reduceMotion, split)
            return split
        }
    }

    /// When the view next changes by itself: every second while one fades, else when the next one starts fading.
    static func tick(_ decisions: [LeadDecision], now: Double, reduceMotion: Bool) -> Double {
        let recent = split(decisions, now: now, reduceMotion: reduceMotion).recent
        if recent.contains(where: { if case .fading = $0.phase { return true } else { return false } }) { return 1 }
        return recent.isEmpty ? 30 : 5
    }

    /// Longer than `long` characters, walking at most that many (never the whole text).
    static func needsSummary(_ decision: LeadDecision) -> Bool {
        let text = decision.text
        guard text.utf8.count > long, let end = text.index(text.startIndex, offsetBy: long, limitedBy: text.endIndex) else { return false }
        return end != text.endIndex
    }

    static func summaryKey(_ decision: LeadDecision) -> String { "decision|\(decision.id)" }

    /// "Decided: run overlapping tasks in parallel": the plain summary of a long one, else the decision itself.
    static func line(_ decision: LeadDecision, summary: String?) -> String {
        let text = needsSummary(decision) ? summary ?? decision.text : decision.text
        return "Decided: " + lowercasedFirst(text)
    }

    static func lowercasedFirst(_ text: String) -> String {
        guard let first = text.first, first.isUppercase else { return text }
        // "API" or "VibeSwitcher" stay as they are.
        if text.prefix { $0 != " " }.dropFirst().contains(where: \.isUppercase) { return text }
        return first.lowercased() + text.dropFirst()
    }
}

/// The Team view's Mac-wide line: the load and every project's team sessions the host lists, against the Mac-wide
/// limits (see `MacLimits`), so a lead's refusal to start workers (see `MacLoad`) is something the user can see.
struct MacLine: Equatable {
    /// "Mac: load 12.3, 5 team sessions across 2 projects".
    let text: String
    /// What VoiceOver reads: the numbers in words, who holds the sessions, and which limit holds the lead back.
    let spoken: String
    /// At or over a limit: the lead's start_worker and audit refuse now.
    let isOver: Bool

    /// What the line reads of a host session: a title or a screen changing leaves it the same.
    struct Session: Equatable {
        var label: String
        var cwd: String
        var live: Bool

        init(_ session: HostSession) {
            label = session.label
            cwd = session.cwd
            live = session.isLive
        }
    }

    static func make(_ sessions: [HostSession], averages: MacLoad.Averages?, slotsHeld: Int?, limits: MacLimits) -> MacLine {
        make(listed: sessions.map(Session.init), averages: averages, slotsHeld: slotsHeld, limits: limits)
    }

    /// The load judged as start_worker judges it (`MacLoad.room`): the hosted sessions are every project's (`hostListed`
    /// false: the host hasn't listed them yet, so they aren't known to be none), and `slotsHeld` the heavy slots held
    /// (nil: not read, counted as held).
    static func make(listed sessions: [Session], hostListed: Bool = true, averages: MacLoad.Averages?, slotsHeld: Int?, limits: MacLimits) -> MacLine {
        var mac = MacLoad.count(sessions.map { ($0.label, $0.cwd, $0.live) }, load: nil)
        mac.judge(MacLoad.room(averages, teamSessions: hostListed ? mac.sessions : nil, slotsHeld: slotsHeld))
        return MacLine(text: mac.line, spoken: mac.spoken(threshold: limits.loadLimit, max: limits.maxSessions),
                       isOver: mac.isBusy(threshold: limits.loadLimit) || mac.isFull(max: limits.maxSessions))
    }
}
