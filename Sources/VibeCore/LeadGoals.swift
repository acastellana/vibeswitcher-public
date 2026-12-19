import Foundation

/// A project's goal (the web design of 2026-11-23, "Goals (new in the node)"; outcomes the lead owns, 2026-12-05): the
/// lead keeps a few active ones, in plain words, each an outcome in one sentence with one line on what "done" means, and
/// every task belongs to one (`LeadTask.goalID`). Goals move: the lead revises, splits, measures, holds, drops and marks
/// them reached with the evidence, and each change is kept as the goal's short history. The user's roadmap is drawn
/// from them. Kept beside the board (`GoalStore`, goals.json), the lead's own records: no new trust.
public struct LeadGoal: Codable, Equatable, Sendable, Identifiable {
    /// Its state, set by the lead (with a reason for hold and dropped, the evidence for reached). On disk and on the wire
    /// active is `open` and reached `done`, as a build before 2026-12-05 wrote them, so its files and pages still read.
    public enum State: String, Codable, Sendable, CaseIterable {
        case active = "open"
        case reached = "done"
        /// Planned: the next goals, not started.
        case planned
        case hold
        case dropped

        /// The lead's word for it.
        public var word: String {
            switch self {
            case .active: "active"
            case .reached: "reached"
            case .planned: "next"
            case .hold: "on hold"
            case .dropped: "dropped"
            }
        }

        /// The state a lead's word names: its own words, and the older open and done.
        public static func named(_ given: String) -> State? {
            switch given.lowercased().trimmingCharacters(in: .whitespaces) {
            case "active", "open", "now": .active
            case "reached", "done": .reached
            case "next", "planned": .planned
            case "hold", "on hold", "held", "on_hold": .hold
            case "dropped", "drop": .dropped
            default: nil
            }
        }

        /// Still to come or under way (active, next, on hold): a task may belong to it.
        public var isLive: Bool { self != .reached && self != .dropped }
    }

    /// A slug of its first title, kept when it is renamed.
    public var id: String
    /// The outcome, in one sentence.
    public var title: String
    /// What "done" means for it, in one line.
    public var done: String
    public var state: State
    public var createdAt: Double
    /// When it was reached or dropped, while it is.
    public var closedAt: Double?
    /// Why it is on hold or dropped, in the lead's words.
    public var reason: String?
    /// What the lead is doing for it now and what is in the way, in one line.
    public var next: String?
    /// What shows it reached (a link, a number), given when the lead marks it so.
    public var evidence: String?
    /// Its measures, as the lead records them (`measure`): at most `LeadGoalsFile.mostMeasures`.
    public var measures: [LeadMeasure]?
    /// Its changes, oldest first, the newest `LeadGoalsFile.historyKept`.
    public var history: [LeadGoalEvent]?
    /// When its state last changed.
    public var stateAt: Double?
    /// When the lead was last asked whether it is reached (`LeadGoals.reachCheck`), and told to split it.
    public var askedAt: Double?
    public var splitToldAt: Double?

    public init(id: String, title: String, done: String, state: State = .active, createdAt: Double = Date().timeIntervalSince1970) {
        self.id = id
        self.title = title
        self.done = done
        self.state = state
        self.createdAt = createdAt
    }

    /// Keeps `kind` with `text` at `at` in its history, the newest `LeadGoalsFile.historyKept`.
    public mutating func record(_ kind: LeadGoalEvent.Kind, _ text: String, at: Double) {
        var kept = history ?? []
        kept.append(LeadGoalEvent(at: at, kind: kind, text: text))
        history = Array(kept.suffix(LeadGoalsFile.historyKept))
    }

    /// Sets its state at `at`, the reason, evidence and closing time that go with it, and keeps the change.
    public mutating func set(_ wanted: State, reason given: String?, evidence proof: String?, at: Double) {
        state = wanted
        stateAt = at
        closedAt = wanted == .reached || wanted == .dropped ? at : nil
        if wanted == .reached { evidence = proof }
        reason = wanted == .hold || wanted == .dropped ? given : nil
        let kind: LeadGoalEvent.Kind = switch wanted {
        case .active: .active
        case .reached: .reached
        case .planned: .planned
        case .hold: .hold
        case .dropped: .dropped
        }
        record(kind, (wanted == .reached ? proof : given) ?? "", at: at)
    }
}

/// A measure of a goal or of the project, as the lead records it: "credited results 1 of 3", "points 640". Whole numbers
/// (a count, points, a percentage), as the board's wire carries them.
public struct LeadMeasure: Codable, Equatable, Sendable {
    public var name: String
    public var value: Int
    public var target: Int?
    public var unit: String?
    /// When it was last recorded.
    public var at: Double

    public init(name: String, value: Int, target: Int? = nil, unit: String? = nil, at: Double) {
        self.name = name
        self.value = value
        self.target = target
        self.unit = unit
        self.at = at
    }

    /// At (or past) its target.
    public var atTarget: Bool { target.map { value >= $0 } ?? false }

    /// "credited results 1 of 3", "points 640".
    public var text: String {
        "\(name) \(value)" + (target.map { " of \($0)" } ?? "") + (unit.map { " \($0)" } ?? "")
    }
}

/// One change of a goal, for its history and the roadmap's recent changes: when, what kind, and its line ("PR merged,
/// 640 points").
public struct LeadGoalEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case added, revised, reached, active, planned, hold, dropped, split, measured
    }

    public var at: Double
    public var kind: Kind
    public var text: String

    public init(at: Double, kind: Kind, text: String) {
        self.at = at
        self.kind = kind
        self.text = text
    }
}

extension LeadTask {
    /// Not finished: planned, running, in review, blocked, failed or kept (what a goal still waits on).
    public var unfinished: Bool { [.planned, .running, .review, .blocked, .failed, .kept].contains(status) }
}

/// A project's goals and when its lead was last told it has none: `<repo>/.vibeswitcher/goals.json` (`GoalStore`),
/// beside the board, not in it. `LeadBoard`'s stored properties are pinned by the Mac app's tests (`TeamChurnTests`: its
/// `isSame` compares each one), and the Mac app isn't changed on v2: the goals live in their own file.
public struct LeadGoalsFile: Codable, Equatable, Sendable {
    /// In their order.
    public var goals: [LeadGoal] = []
    /// When the lead was last told this project has no goals yet (at most once a day, `LeadGoals.nudge`).
    public var nudgedAt: Double?
    /// The project's goal, in one line, over its goals on the roadmap (`set_project_goal`).
    public var aim: String?
    /// The project's own measures (`measure` with no goal), at most `mostMeasures`.
    public var measures: [LeadMeasure]?

    public init(goals: [LeadGoal] = [], nudgedAt: Double? = nil) {
        self.goals = goals
        self.nudgedAt = nudgedAt
    }

    /// A file saved without a field reads with none.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        goals = try container.decodeIfPresent([LeadGoal].self, forKey: .goals) ?? []
        nudgedAt = try container.decodeIfPresent(Double.self, forKey: .nudgedAt)
        aim = try container.decodeIfPresent(String.self, forKey: .aim)
        measures = try container.decodeIfPresent([LeadMeasure].self, forKey: .measures)
    }

    /// The most active goals a project keeps: a ninth is refused (reach, hold or split one). The lead's instructions ask
    /// for 3 to 6.
    public static let mostOpen = 8
    /// The open tasks past which a goal is a bin, not a milestone: the lead is told to split it (`LeadGoals.splitLine`).
    public static let mostTasks = 12
    /// The changes a goal keeps, and the measures a goal or the project keeps.
    public static let historyKept = 30
    public static let mostMeasures = 8
    /// The unfinished tasks from which a project with no goals has its lead told to set some (`LeadGoals.nudge`).
    public static let nudgeTasks = 5
    /// How often, at most, that is told.
    public static let nudgeEvery: Double = 86_400

    /// The active goals.
    public var open: [LeadGoal] { goals.filter { $0.state == .active } }
    /// The goals still to come or under way (active, next, on hold): those a task may belong to.
    public var live: [LeadGoal] { goals.filter { $0.state.isLive } }

    public func goal(_ id: String) -> LeadGoal? { goals.first { $0.id == id } }

    /// `board`'s unfinished tasks with no live goal (none, or a goal reached, dropped or gone), while there is a live
    /// goal: what the lead is reminded of. Empty when there is none (`LeadGoals.nudge` says that instead).
    public func unsorted(_ board: LeadBoard) -> [LeadTask] {
        guard !live.isEmpty else { return [] }
        return board.tasks.filter { task in task.unfinished && !(task.goalID.flatMap { goal($0) }?.state.isLive ?? false) }
    }

    /// What a board file a build of 2026-11-23 wrote with its goals in it (`goals`, `goalsNudgedAt`) holds of them: the
    /// goals moved to their own file once (`GoalStore`). Nil when it holds neither.
    public static func legacy(boardData data: Data) -> LeadGoalsFile? {
        struct Legacy: Decodable { var goals: [LeadGoal]?; var goalsNudgedAt: Double? }
        // Only a file that names them is decoded again (most boards are most of a MB, and hold neither).
        guard data.range(of: Data("\"goals".utf8)) != nil,
              let legacy = try? JSONDecoder().decode(Legacy.self, from: data), legacy.goals != nil || legacy.goalsNudgedAt != nil else { return nil }
        return LeadGoalsFile(goals: legacy.goals ?? [], nudgedAt: legacy.goalsNudgedAt)
    }
}

/// A project's goals on disk (`LeadGoalsFile`), beside its board: read and written under the board's lock, atomically
/// and private, kept out of git with the rest of `.vibeswitcher/` (`BoardStore.ensureExcluded`). A board file that still
/// holds goals (written by a build that kept them there) has them moved here at the first read.
public final class GoalStore: @unchecked Sendable {
    public let board: BoardStore
    var file: String { (board.folder as NSString).appendingPathComponent("goals.json") }

    public init(board: BoardStore) { self.board = board }
    public convenience init(root: String) { self.init(board: BoardStore(root: root)) }

    /// The goals, or none when there's no file or it can't be read (for showing them).
    public func load() -> LeadGoalsFile { (try? read()) ?? LeadGoalsFile() }

    /// The goals; a board file that still holds some has them moved here first (under the lock). Throws when the file is
    /// there but doesn't read, so nothing writes an empty one over it.
    public func read() throws -> LeadGoalsFile {
        if let data = FileManager.default.contents(atPath: file) {
            do { return try JSONDecoder().decode(LeadGoalsFile.self, from: data) } catch {
                throw BoardError(text: "\(file) doesn't read as the project's goals (\(error)); fix or move it, nothing was changed.")
            }
        }
        guard let data = FileManager.default.contents(atPath: board.file), LeadGoalsFile.legacy(boardData: data) != nil else { return LeadGoalsFile() }
        return try update { $0 }
    }

    /// Reads, changes and writes the goals under the board's lock, atomically.
    @discardableResult
    public func update<T>(_ change: (inout LeadGoalsFile) throws -> T) throws -> T {
        try board.locked {
            var goals: LeadGoalsFile
            if let data = FileManager.default.contents(atPath: file) {
                do { goals = try JSONDecoder().decode(LeadGoalsFile.self, from: data) } catch {
                    throw BoardError(text: "\(file) doesn't read as the project's goals (\(error)); fix or move it, nothing was changed.")
                }
            } else {
                // Moved once from a board file that still holds them; the board's next write drops them there.
                goals = FileManager.default.contents(atPath: board.file).flatMap(LeadGoalsFile.legacy(boardData:)) ?? LeadGoalsFile()
            }
            let result = try change(&goals)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try VibePaths.writePrivate(try encoder.encode(goals), to: URL(fileURLWithPath: file))
            return result
        }
    }
}


/// The goals' words for the lead: the reminder at its next step, the status line, the board's grouping, and the node's
/// own checks on them (a goal whose tasks are all done or whose measure is at its target may be reached; one that holds
/// too many open tasks is a bin, not a milestone).
public enum LeadGoals {
    /// The line every lead tool's result carries (but the goal tools') while a task is unsorted.
    public static func unsortedLine(_ board: LeadBoard, _ goals: LeadGoalsFile) -> String? {
        let unsorted = goals.unsorted(board)
        guard !unsorted.isEmpty else { return nil }
        let named = unsorted.prefix(8).map(\.slug).joined(separator: ", ") + (unsorted.count > 8 ? ", …" : "")
        return "Goals: \(unsorted.count) open task\(unsorted.count == 1 ? " has" : "s have") no goal (\(named)): give each one with update_task(task, goal_id)."
    }

    /// The line a project with no goals and `goalsNudgeTasks` unfinished tasks or more gets at the lead's next step, then
    /// at most once a day (`goalsNudgeEvery`), until a goal is added: nil when it isn't due.
    public static func nudge(_ board: LeadBoard, _ goals: LeadGoalsFile, now: Double) -> String? {
        guard goals.goals.isEmpty, board.tasks.filter(\.unfinished).count >= LeadGoalsFile.nudgeTasks,
              goals.nudgedAt.map({ now - $0 >= LeadGoalsFile.nudgeEvery }) ?? true else { return nil }
        return noGoals
    }

    public static let noGoals = "This project has no goals yet: add 3 to 6 with add_goal, each an outcome in one sentence, and give each task one; the user's roadmap is drawn from them."

    /// Why the node asks whether an active goal is reached: its tasks are all finished (one merged at least), or a
    /// measure is at its target.
    public enum Check: String, Sendable {
        case tasksDone, atTarget
    }

    /// The node's check on an active goal on `board`: why it may be reached, and since when (its last merge, or the
    /// measure recorded at its target). Nil when neither holds, or it isn't active.
    public static func reachCheck(_ goal: LeadGoal, board: LeadBoard) -> (check: Check, since: Double)? {
        guard goal.state == .active else { return nil }
        if let measure = (goal.measures ?? []).filter(\.atTarget).max(by: { $0.at < $1.at }) { return (.atTarget, measure.at) }
        let mine = board.tasks.filter { $0.goalID == goal.id }
        guard !mine.isEmpty, !mine.contains(where: \.unfinished), mine.contains(where: { $0.status == .done }) else { return nil }
        return (.tasksDone, mine.compactMap { $0.merged?.at ?? $0.since }.max() ?? goal.createdAt)
    }

    /// The line asking the lead whether `goal` is reached: why the node thinks it may be, what done means, and what to do.
    static func reachLine(_ goal: LeadGoal, _ check: Check) -> String {
        let why = check == .tasksDone ? "its tasks are all finished"
            : "its measure \((goal.measures ?? []).first(where: \.atTarget)?.text ?? "") is at its target"
        return "Goal \(goal.id) (\(goal.title)) may be reached: \(why). Done means: \(goal.done). If that holds now, "
            + "update_goal(goal: \(goal.id), state: reached, evidence: a link or a number) and make the next goal active; if not, say what is left (update_goal next)."
    }

    /// The line telling the lead a goal holds more than `LeadGoalsFile.mostTasks` open tasks: split it.
    static func splitLine(_ goal: LeadGoal, open: Int) -> String {
        "Goal \(goal.id) (\(goal.title)) holds \(open) open tasks, more than about \(LeadGoalsFile.mostTasks): split it into milestones (split_goal)."
    }

    /// `status`'s line about goals: none set, or the active ones with their tasks to go, measures and next line, then
    /// how many are next, on hold and reached.
    public static func statusLine(_ board: LeadBoard, _ goals: LeadGoalsFile) -> String {
        guard !goals.goals.isEmpty else { return "Goals: none set (add_goal)." }
        let active = goals.open
        let parts = active.map { goal in
            let mine = board.tasks.filter { $0.goalID == goal.id }
            let measures = (goal.measures ?? []).map(\.text)
            return "\(goal.title) (\(mine.filter(\.unfinished).count) to go of \(mine.count)" + (measures.isEmpty ? "" : "; " + measures.joined(separator: ", ")) + ")"
                + (goal.next.map { ": next \($0)" } ?? "")
        }
        let others = [LeadGoal.State.planned, .hold, .reached, .dropped].compactMap { state -> String? in
            let count = goals.goals.filter { $0.state == state }.count
            return count == 0 ? nil : "\(count) \(state.word)"
        }
        let aim = goals.aim.map { "Project goal: \($0). " } ?? ""
        return aim + "Goals: " + (parts.isEmpty ? "none active" : parts.joined(separator: "; ")) + (others.isEmpty ? "." : " (" + others.joined(separator: ", ") + ").")
    }

    /// The board's task lines (`lines`, in board order, each for its task) grouped under the goals: the active ones in
    /// their order, then next, on hold, reached and dropped, each with its tasks; then "Unsorted". Unchanged with no goals.
    public static func grouped(_ goals: LeadGoalsFile, lines: [(task: LeadTask, line: String)]) -> [String] {
        let goals = goals.goals
        guard !goals.isEmpty else { return lines.map(\.line) }
        var out: [String] = []
        var placed = Set<String>()
        for state in [LeadGoal.State.active, .planned, .hold, .reached, .dropped] {
            for goal in goals where goal.state == state {
                let mine = lines.filter { $0.task.goalID == goal.id }
                let said = [goal.reason.map { "why: \($0)" }, goal.evidence.map { "evidence: \($0)" }, goal.next.map { "next: \($0)" }].compactMap { $0 }
                out.append("\nGoal \(goal.id) [\(goal.state.word)]: \(goal.title) — done means: \(goal.done)" + (said.isEmpty ? "" : " — " + said.joined(separator: "; "))
                           + (mine.isEmpty ? " (no tasks)" : ""))
                out += mine.map(\.line)
                placed.formUnion(mine.map(\.task.id))
            }
        }
        let rest = lines.filter { !placed.contains($0.task.id) }
        if !rest.isEmpty {
            out.append("\nUnsorted (no goal):")
            out += rest.map(\.line)
        }
        return out
    }

    /// A goal's line (its title, done, reason, evidence, next, a measure's name or unit), checked: one line, not empty,
    /// at most `textLimit` characters.
    static func text(_ given: Any?, _ name: String) throws -> String? {
        guard let given, !(given is NSNull) else { return nil }
        guard let text = (given as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            throw LeadToolset.Problem(text: "\(name) is a line of plain words. Nothing was changed.")
        }
        guard !text.contains("\n"), text.count <= textLimit else {
            throw LeadToolset.Problem(text: "\(name) is one line of \(textLimit) characters at most. Nothing was changed.")
        }
        return text
    }

    static let textLimit = 200

    /// A measure's number: a whole number, at most 1e12 either way.
    static func number(_ given: Any?, _ name: String) throws -> Int? {
        guard let given, !(given is NSNull) else { return nil }
        guard let value = (given as? NSNumber)?.doubleValue ?? (given as? String).flatMap(Double.init), value.isFinite, abs(value) <= 1e12, value == value.rounded() else {
            throw LeadToolset.Problem(text: "\(name) is a whole number (a count, points, a percentage). Nothing was changed.")
        }
        return Int(value)
    }
}

extension LeadToolset {
    /// add_task's and update_task's `goal_id`.
    static var goalIDProperty: MCPToolInfo.Property {
        MCPToolInfo.Property(type: "string", description: "The project's goal this task serves (its id, as status and board show it; add_goal makes one). Empty clears it")
    }

    /// The goal `arguments["goal"]` names, or a refusal listing the project's goals.
    static func goalIndex(_ arguments: [String: Any], in file: LeadGoalsFile) throws -> Int {
        guard let id = (arguments["goal"] as? String)?.trimmingCharacters(in: .whitespaces), !id.isEmpty else {
            throw Problem(text: "Say which goal (goal: its id, as status and board show it). Nothing was changed.")
        }
        guard let at = file.goals.firstIndex(where: { $0.id == id }) else {
            throw Problem(text: "No goal \(id): " + (file.goals.isEmpty ? "this project has none yet (add_goal)." : "its goals are \(file.goals.map(\.id).joined(separator: ", ")).") + " Nothing was changed.")
        }
        return at
    }

    /// The state a goal tool is given, or nil when none is.
    static func goalState(_ arguments: [String: Any]) throws -> LeadGoal.State? {
        guard let given = arguments["state"] as? String, !given.isEmpty else { return nil }
        guard let state = LeadGoal.State.named(given) else {
            throw Problem(text: "A goal's state is active, next, reached, hold or dropped, not \(given). Nothing was changed.")
        }
        return state
    }

    /// `add_goal(title, done, state?, next?)`: a goal at the end of the order, active (or next). Refused past
    /// `LeadGoalsFile.mostOpen` active ones.
    func addGoal(_ arguments: [String: Any]) throws -> MCPToolResult {
        guard let title = try LeadGoals.text(arguments["title"], "title"), let done = try LeadGoals.text(arguments["done"], "done") else {
            throw Problem(text: "A goal needs a title (the outcome, in one sentence) and done (what done means, in one line). Nothing was changed.")
        }
        let next = try LeadGoals.text(arguments["next"], "next")
        let state = try Self.goalState(arguments) ?? .active
        guard state == .active || state == .planned else { throw Problem(text: "A new goal is active or next. Nothing was changed.") }
        let now = Date().timeIntervalSince1970
        let goal = try GoalStore(board: store).update { board -> LeadGoal in
            if state == .active { try Self.roomForActive(board) }
            var goal = LeadGoal(id: Slug.make(title, taken: Set(board.goals.map(\.id))), title: title, done: done, state: state, createdAt: now)
            goal.next = next
            goal.stateAt = now
            goal.record(.added, state == .planned ? "next: \(title)" : title, at: now)
            board.goals.append(goal)
            return goal
        }
        try? store.appendProgress("Goal \(goal.id) added: \(title)")
        return MCPToolResult(text: "Added goal \(goal.id) (\(title)), \(goal.state.word); \(GoalStore(board: store).load().open.count) active. Give tasks to it with add_task or update_task(task, goal_id: \(goal.id)).")
    }

    /// Refused when `board` already has `LeadGoalsFile.mostOpen` active goals.
    static func roomForActive(_ board: LeadGoalsFile) throws {
        guard board.open.count < LeadGoalsFile.mostOpen else {
            throw Problem(text: "Not done: this project has \(LeadGoalsFile.mostOpen) active goals, the most it keeps (3 to 6 is the aim). Reach, hold or merge one first "
                          + "(update_goal state reached, hold or dropped; move a goal's tasks with update_task(task, goal_id)). Nothing was changed.")
        }
    }

    /// `update_goal(goal, title?, done?, state?, reason?, evidence?, next?)`: revised, reached with its evidence, made
    /// active or next, held or dropped with a reason; each change kept in its history.
    func updateGoal(_ arguments: [String: Any]) throws -> MCPToolResult {
        let title = try LeadGoals.text(arguments["title"], "title"), done = try LeadGoals.text(arguments["done"], "done")
        let reason = try LeadGoals.text(arguments["reason"], "reason"), evidence = try LeadGoals.text(arguments["evidence"], "evidence")
        let next = try LeadGoals.text(arguments["next"], "next")
        let state = try Self.goalState(arguments)
        guard title != nil || done != nil || state != nil || next != nil || reason != nil || evidence != nil else {
            throw Problem(text: "Give a title, done, state, next, reason or evidence to change. Nothing was changed.")
        }
        if state == .reached, evidence == nil { throw Problem(text: "A goal is reached with its evidence (evidence: a link or a number that shows done means holds). Nothing was changed.") }
        if state == .hold || state == .dropped, reason == nil { throw Problem(text: "A goal is put on hold or dropped with a reason (reason: why, in one line). Nothing was changed.") }
        let now = Date().timeIntervalSince1970
        let goal = try GoalStore(board: store).update { board -> LeadGoal in
            let at = try Self.goalIndex(arguments, in: board)
            var goal = board.goals[at]
            if state == .active, goal.state != .active { try Self.roomForActive(board) }
            var revised: [String] = []
            if let title, title != goal.title { goal.title = title; revised.append("outcome: \(title)") }
            if let done, done != goal.done { goal.done = done; revised.append("done means: \(done)") }
            if let next, next != goal.next { goal.next = next; revised.append("next: \(next)") }
            if !revised.isEmpty { goal.record(.revised, revised.joined(separator: "; "), at: now) }
            if let state, state != goal.state {
                goal.set(state, reason: reason, evidence: evidence, at: now)
            } else if let state {
                // The same state again: its reason or evidence said anew.
                if state == .reached { goal.evidence = evidence }
                if state == .hold || state == .dropped { goal.reason = reason }
                if state == .reached || state == .hold || state == .dropped { goal.record(.revised, (state == .reached ? evidence : reason) ?? "", at: now) }
            } else if reason != nil || evidence != nil {
                if let reason { goal.reason = reason }
                if let evidence { goal.evidence = evidence }
                goal.record(.revised, [reason, evidence].compactMap { $0 }.joined(separator: "; "), at: now)
            }
            board.goals[at] = goal
            return goal
        }
        try? store.appendProgress(goal.state == .reached && state == .reached
                                  ? "Goal reached: \(goal.title) (\(goal.evidence ?? ""))" : "Goal \(goal.id) changed: \(goal.title) [\(goal.state.word)]")
        let left = store.load().tasks.filter { $0.goalID == goal.id && $0.unfinished }.map(\.slug)
        let note = !goal.state.isLive && !left.isEmpty ? " Its unfinished tasks (\(left.joined(separator: ", "))) are unsorted now: give each another goal." : ""
        let following = state == .reached || state == .dropped
            ? GoalStore(board: store).load().goals.filter { $0.state == .planned }.first.map { " Next planned: \($0.id) (\($0.title)); make it active (update_goal state active) if it is the next one." } ?? " Set the next goal (add_goal or update_goal state active)."
            : ""
        return MCPToolResult(text: "Goal \(goal.id): \(goal.title) — done means: \(goal.done) [\(goal.state.word)].\(note)\(following)")
    }

    /// `order_goals(goals: [ids])`: the active and next goals in this order, each once (the rest follow, as they were).
    func orderGoals(_ arguments: [String: Any]) throws -> MCPToolResult {
        let given = (arguments["goals"] as? [Any])?.compactMap { $0 as? String } ?? (arguments["goals"] as? String).map { [$0] } ?? []
        let order = given.map { $0.trimmingCharacters(in: .whitespaces) }
        let goals = try GoalStore(board: store).update { board -> [LeadGoal] in
            let ordered = board.goals.filter { $0.state == .active || $0.state == .planned }
            guard Set(order) == Set(ordered.map(\.id)), order.count == ordered.count else {
                throw Problem(text: "Give every active and next goal once, in the order wanted: \(ordered.map(\.id).joined(separator: ", ")). Nothing was changed.")
            }
            let byID = Dictionary(uniqueKeysWithValues: ordered.map { ($0.id, $0) })
            board.goals = order.compactMap { byID[$0] } + board.goals.filter { $0.state != .active && $0.state != .planned }
            return board.goals
        }
        return MCPToolResult(text: "Goals in order: " + goals.filter { $0.state == .active || $0.state == .planned }.map { "\($0.id) (\($0.title), \($0.state.word))" }.joined(separator: ", ") + ".")
    }

    /// `split_goal(goal, title, done, tasks?, next?)`: a new goal after `goal`, in its state (active or next; held, it
    /// is active), and the named tasks moved to it. Both keep the split in their history.
    func splitGoal(_ arguments: [String: Any]) throws -> MCPToolResult {
        guard let title = try LeadGoals.text(arguments["title"], "title"), let done = try LeadGoals.text(arguments["done"], "done") else {
            throw Problem(text: "A split needs the new goal's title (its outcome, in one sentence) and done. Nothing was changed.")
        }
        let next = try LeadGoals.text(arguments["next"], "next")
        let slugs = ((arguments["tasks"] as? [Any])?.compactMap { $0 as? String } ?? (arguments["tasks"] as? String).map { [$0] } ?? [])
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let board = store.load()
        let unknown = slugs.filter { board.task($0) == nil }
        guard unknown.isEmpty else { throw Problem(text: "No task \(unknown.joined(separator: ", ")) on the board. Nothing was changed.") }
        let now = Date().timeIntervalSince1970
        let (from, goal) = try GoalStore(board: store).update { file -> (LeadGoal, LeadGoal) in
            let at = try Self.goalIndex(arguments, in: file)
            let from = file.goals[at]
            guard from.state.isLive else { throw Problem(text: "Goal \(from.id) is \(from.state.word): split a live one. Nothing was changed.") }
            let state: LeadGoal.State = from.state == .planned ? .planned : .active
            if state == .active { try Self.roomForActive(file) }
            var goal = LeadGoal(id: Slug.make(title, taken: Set(file.goals.map(\.id))), title: title, done: done, state: state, createdAt: now)
            goal.next = next
            goal.stateAt = now
            goal.record(.split, "split from \(from.title)" + (slugs.isEmpty ? "" : " with \(slugs.count) task\(slugs.count == 1 ? "" : "s")"), at: now)
            file.goals[at].record(.split, "split off \(title)" + (slugs.isEmpty ? "" : " with \(slugs.count) task\(slugs.count == 1 ? "" : "s")"), at: now)
            file.goals.insert(goal, at: at + 1)
            return (file.goals[at], goal)
        }
        if !slugs.isEmpty {
            try store.update { board in
                for slug in slugs { if let at = board.taskIndex(slug) { board.tasks[at].goalID = goal.id } }
            }
        }
        try? store.appendProgress("Goal \(from.id) split: \(goal.id) (\(title))")
        let left = store.load().tasks.filter { $0.goalID == from.id && $0.unfinished }.count
        return MCPToolResult(text: "Split \(from.id): \(goal.id) (\(title)), \(goal.state.word), with \(slugs.count) task\(slugs.count == 1 ? "" : "s"); \(from.id) keeps \(left) open.")
    }

    /// `measure(name, value, target?, unit?, goal?)`: a goal's measure (or the project's, with no goal) recorded; one of
    /// the same name is replaced. A goal keeps the change in its history.
    func measureGoal(_ arguments: [String: Any]) throws -> MCPToolResult {
        guard let name = try LeadGoals.text(arguments["name"], "name"), let value = try LeadGoals.number(arguments["value"], "value") else {
            throw Problem(text: "A measure needs a name and a value (a number). Nothing was changed.")
        }
        let target = try LeadGoals.number(arguments["target"], "target"), unit = try LeadGoals.text(arguments["unit"], "unit")
        let now = Date().timeIntervalSince1970
        func kept(_ list: [LeadMeasure]?, _ measure: LeadMeasure) throws -> [LeadMeasure] {
            var list = list ?? []
            if let at = list.firstIndex(where: { $0.name.lowercased() == name.lowercased() }) {
                var measure = measure
                if measure.target == nil { measure.target = list[at].target }
                if measure.unit == nil { measure.unit = list[at].unit }
                list[at] = measure
            } else {
                guard list.count < LeadGoalsFile.mostMeasures else {
                    throw Problem(text: "At most \(LeadGoalsFile.mostMeasures) measures; replace one by its name. Nothing was changed.")
                }
                list.append(measure)
            }
            return list
        }
        let measure = LeadMeasure(name: name, value: value, target: target, unit: unit, at: now)
        let (said, goal) = try GoalStore(board: store).update { file -> (LeadMeasure, LeadGoal?) in
            guard let id = arguments["goal"] as? String, !id.trimmingCharacters(in: .whitespaces).isEmpty else {
                file.measures = try kept(file.measures, measure)
                return (file.measures!.first { $0.name.lowercased() == name.lowercased() }!, nil)
            }
            let at = try Self.goalIndex(arguments, in: file)
            file.goals[at].measures = try kept(file.goals[at].measures, measure)
            let said = file.goals[at].measures!.first { $0.name.lowercased() == name.lowercased() }!
            file.goals[at].record(.measured, said.text, at: now)
            return (said, file.goals[at])
        }
        let reach = goal.flatMap { goal in said.atTarget && goal.state == .active ? " It is at its target: if \(goal.id)'s done means holds (\(goal.done)), update_goal(goal: \(goal.id), state: reached, evidence)." : nil } ?? ""
        return MCPToolResult(text: "Measured \(goal.map { "goal \($0.id)" } ?? "the project"): \(said.text).\(reach)")
    }

    /// `set_project_goal(line)`: the project's goal in one line, over its goals on the roadmap; empty clears it.
    func setProjectGoal(_ arguments: [String: Any]) throws -> MCPToolResult {
        let given = (arguments["line"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let line = given.isEmpty ? nil : try LeadGoals.text(given, "line")
        try GoalStore(board: store).update { $0.aim = line }
        return MCPToolResult(text: line.map { "The project's goal: \($0)." } ?? "The project's goal is cleared.")
    }

    /// The `goal_id` given to add_task or update_task: nil when none was; .some(nil) to clear it (""); else a live goal's.
    func goalArgument(_ arguments: [String: Any], on board: LeadGoalsFile) throws -> String?? {
        guard let given = arguments["goal_id"], !(given is NSNull) else { return nil }
        guard let text = (given as? String)?.trimmingCharacters(in: .whitespaces) else { throw Problem(text: "goal_id is a goal's id. Nothing was changed.") }
        if text.isEmpty { return .some(nil) }
        guard let goal = board.goal(text) else {
            throw Problem(text: "No goal \(text): " + (board.goals.isEmpty ? "this project has none yet (add_goal)." : "its goals are \(board.goals.map(\.id).joined(separator: ", ")).") + " Nothing was changed.")
        }
        guard goal.state.isLive else { throw Problem(text: "Goal \(text) is \(goal.state.word): give the task a live one, or make it active again (update_goal). Nothing was changed.") }
        return .some(goal.id)
    }

    /// The goal tools, whose own results say what changed (no reminder after them).
    static let goalTools: Set<String> = ["add_goal", "update_goal", "order_goals", "split_goal", "measure", "set_project_goal"]

    /// What a lead tool's result carries about goals: the unsorted tasks while any is (but after the goal tools and
    /// `status`, whose own line says it); else, for a project with no goals and enough tasks, once a day, that it has
    /// none. And the node's checks: an active goal that may be reached (once for each merge or measure that made it so),
    /// one that holds more than about a dozen open tasks (once a day). The goals file stamps when.
    func goalsNotice(after tool: String) -> String? {
        guard !Self.goalTools.contains(tool) else { return nil }
        let board = store.load()
        let goals = GoalStore(board: store)
        let kept = goals.load()
        let now = Date().timeIntervalSince1970
        var lines: [String] = []
        var asked: [String] = [], split: [String] = []
        for goal in kept.goals {
            if let (check, since) = LeadGoals.reachCheck(goal, board: board), since > (goal.askedAt ?? 0) {
                lines.append(LeadGoals.reachLine(goal, check))
                asked.append(goal.id)
            }
            let open = board.tasks.filter { $0.goalID == goal.id && $0.unfinished }.count
            if goal.state.isLive, open > LeadGoalsFile.mostTasks, goal.splitToldAt.map({ now - $0 >= LeadGoalsFile.nudgeEvery }) ?? true {
                lines.append(LeadGoals.splitLine(goal, open: open))
                split.append(goal.id)
            }
        }
        if !asked.isEmpty || !split.isEmpty {
            _ = try? goals.update { file in
                for at in file.goals.indices {
                    if asked.contains(file.goals[at].id) { file.goals[at].askedAt = now }
                    if split.contains(file.goals[at].id) { file.goals[at].splitToldAt = now }
                }
            }
        }
        if tool != "status" {
            if let line = LeadGoals.unsortedLine(board, kept) {
                lines.insert(line, at: 0)
            } else if let line = LeadGoals.nudge(board, kept, now: now) {
                _ = try? goals.update { $0.nudgedAt = now }
                lines.insert(line, at: 0)
            }
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}
