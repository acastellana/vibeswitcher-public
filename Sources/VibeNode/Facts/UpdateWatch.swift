import Foundation
import VibeCore

/// Check for Updates on a node (the app's `AppUpdateWatch` and update card; the parity table's row): whether `origin/v2`
/// has a newer build than the running one that the installers would take, so `status` and the page can say so and name
/// the install line. Read-only: it installs nothing, fetches nothing into any checkout and changes no file but its own
/// record; `scripts/install-node.sh COMMIT` checks the commit again (`voucher_rule`) with nothing of the user's
/// configuration before it builds, so this only points at a commit, never vouches for one.
///
/// The rule is the installers' (2026-12-05, option A of the CI-at-the-end design): a commit the repository's owner
/// pushed to v2 as the push's tip (a plain push, by GitHub's push log of v2), with no full run (`v2 linux`, `v2 macos`)
/// that failed; a run not started or still going doesn't hold it back. What it doesn't guard: a process holding a token
/// of the owner's account pushes as the owner (option B, a signature by a key at the user's keyboard, closes that).
///
/// About 2 minutes after the server starts, then every 6 hours, it asks GitHub (`gh`, the token read from gh's own
/// store, run with no configuration folder of the user's, as the install script does) for v2's push log and recent CI
/// runs, and walks the owner's pushed tips newest first, comparing each with the running build (GitHub's compare:
/// `ahead` is newer): the first with no failed full run is the offer. A newer tip a full run failed is named beside it
/// (`Pending`, its `failed` true), with each workflow's state, so the user knows why it isn't offered. What it found is kept in `<node root>/update-check.json` (`Record`), so a
/// restart doesn't ask again before its time and `status` shows the last answer; a failure (offline, no gh, no token)
/// is logged once until a look succeeds and keeps the last answer.
///
/// Everything it reads of the world is injected (`Looker`, `now`), so tests use no network.
public final class UpdateWatch: @unchecked Sendable {
    public static let firstDelay: TimeInterval = 120
    public static let interval: TimeInterval = 6 * 60 * 60
    /// The tick that asks whether a look is due.
    static let tick = 60

    /// The repository and workflows the install script checks (`scripts/install-node.sh`'s `repository` and
    /// `workflows`; `UpdateWatchTests` reads them there, so the two can't drift).
    public static let repository = "acastellana/vibeswitcher"
    /// How a refusal that means updates aren't checked at all starts (no trusted `gh`): `status` says so.
    public static let notChecked = "not checked: "
    public static let branch = "v2"
    public static let workflows = ["v2 linux", "v2 macos"]

    /// One entry of GitHub's push log of v2 (`repos/R/activity?ref=refs/heads/v2`), as the look reads it.
    public struct Push: Codable, Equatable, Sendable {
        public var after: String
        public var ref: String
        /// `push`, `force_push`, `branch_creation`… (GitHub's `activity_type`).
        public var activityType: String
        /// The actor's login; nil when GitHub names none.
        public var actor: String?
        public var timestamp: String?
        public init(after: String, ref: String = "refs/heads/v2", activityType: String = "push", actor: String? = UpdateWatch.owner, timestamp: String? = nil) {
            self.after = after
            self.ref = ref
            self.activityType = activityType
            self.actor = actor
            self.timestamp = timestamp
        }
        private enum CodingKeys: String, CodingKey { case after, ref, activityType = "activity_type", actor, timestamp }
    }

    /// The repository's owner: whose push vouches for a build.
    public static let owner = String(repository.prefix { $0 != "/" })

    /// One CI run, as `gh run list --json databaseId,workflowName,headSha,status,conclusion,event` gives it.
    public struct Run: Codable, Equatable, Sendable {
        public var databaseId: Int
        public var workflowName: String
        public var headSha: String
        public var status: String
        public var conclusion: String?
        public var event: String?
        /// Which attempt the run shows (a re-run keeps its id and shows its newest attempt); nil: the first.
        public var attempt: Int?
        public init(databaseId: Int, workflowName: String, headSha: String, status: String, conclusion: String?, event: String? = "push",
                    attempt: Int? = nil) {
            self.databaseId = databaseId
            self.workflowName = workflowName
            self.headSha = headSha
            self.status = status
            self.conclusion = conclusion
            self.event = event
            self.attempt = attempt
        }
    }

    /// GitHub's compare of two commits (`repos/R/compare/BASE...HEAD`): `ahead` means HEAD is newer than BASE.
    public struct Compared: Equatable, Sendable {
        public var status: String
        public var aheadBy: Int?
        public init(status: String, aheadBy: Int?) {
            self.status = status
            self.aheadBy = aheadBy
        }
    }

    /// What it asks GitHub, injected: v2's push log, a commit's CI runs (every branch's, as the installers read them),
    /// and compare.
    public struct Looker: Sendable {
        public var pushes: @Sendable () -> Result<[Push], Refusal>
        public var runs: @Sendable (_ commit: String) -> Result<[Run], Refusal>
        public var compare: @Sendable (_ base: String, _ head: String) -> Result<Compared, Refusal>
        public init(pushes: @escaping @Sendable () -> Result<[Push], Refusal>, runs: @escaping @Sendable (_ commit: String) -> Result<[Run], Refusal>,
                    compare: @escaping @Sendable (_ base: String, _ head: String) -> Result<Compared, Refusal>) {
            self.pushes = pushes
            self.runs = runs
            self.compare = compare
        }
    }

    public struct Refusal: Error, Equatable, CustomStringConvertible, Sendable {
        public let description: String
        public init(_ description: String) { self.description = description }
    }

    /// A newer build to install.
    public struct Offer: Codable, Equatable, Sendable {
        public var commit: String
        /// How many commits it is ahead of the running build, as GitHub counted.
        public var aheadBy: Int?
        /// When the owner pushed it to v2 (GitHub's time), and its full CI's state in words ("v2 linux not run yet, v2
        /// macos success (run 4)"); nil in a record from before the voucher.
        public var pushedAt: String?
        public var ci: String?
        public init(commit: String, aheadBy: Int?, pushedAt: String? = nil, ci: String? = nil) {
            self.commit = commit
            self.aheadBy = aheadBy
            self.pushedAt = pushedAt
            self.ci = ci
        }
    }

    /// A newer commit on v2 that isn't installable yet: the newest one ahead of the offer (or of the running build, with
    /// no offer) whose required workflows haven't all passed, and each workflow's latest run.
    public struct Pending: Codable, Equatable, Sendable {
        public struct Workflow: Codable, Equatable, Sendable {
            public var name: String
            /// The latest run's status while it runs (queued, in_progress, waiting…), its conclusion once it ended
            /// (success, failure, cancelled…), "not started" with no run.
            public var state: String
            /// That run's id, nil with none.
            public var run: Int?
            /// Whether that run ended (completed).
            public var ended: Bool
            public init(name: String, state: String, run: Int?, ended: Bool) {
                self.name = name
                self.state = state
                self.run = run
                self.ended = ended
            }
        }
        public var commit: String
        /// How many commits it is ahead of the running build, as GitHub counted.
        public var aheadBy: Int?
        public var workflows: [Workflow]
        public init(commit: String, aheadBy: Int?, workflows: [Workflow]) {
            self.commit = commit
            self.aheadBy = aheadBy
            self.workflows = workflows
        }
        /// A workflow's latest run ended other than success: it won't become installable without a new run.
        public var failed: Bool { workflows.contains { $0.ended && !UpdateWatch.harmless.contains($0.state) } }
        /// "v2 linux success, v2 macos in_progress (run 4)": each workflow's state, a run's id where it isn't a pass.
        public var states: String {
            workflows.map { flow in
                "\(flow.name) \(flow.state)" + (flow.state == "success" ? "" : flow.run.map { " (run \($0))" } ?? "")
            }.joined(separator: ", ")
        }
    }

    /// One look's answer: the build to install (nil: none newer), and the newer commit that isn't installable yet.
    public struct Look: Equatable, Sendable {
        public var offer: Offer?
        public var pending: Pending?
        public init(offer: Offer?, pending: Pending? = nil) {
            self.offer = offer
            self.pending = pending
        }
    }

    /// What's kept across restarts.
    public struct Record: Codable, Equatable, Sendable {
        /// The running build's commit the last look compared with.
        public var running: String?
        /// When a look last succeeded, and when one was last tried.
        public var checkedAt: Date?
        public var triedAt: Date?
        /// The newer build the last successful look found (nil: up to date).
        public var offer: Offer?
        /// Why the last try failed (nil: it didn't).
        public var problem: String?
        /// The newer commit the last successful look found not yet installable (nil: none).
        public var pending: Pending?
    }

    // MARK: Deciding

    /// The tips the owner pushed to v2 (plain pushes; never a force-push, another actor's push or another ref's), newest
    /// first, each once at its newest push: the commits the installers take, red ones aside.
    public static func tips(_ pushes: [Push]) -> [(commit: String, pushedAt: String?)] {
        var seen: Set<String> = []
        return pushes.enumerated()
            .filter { $0.element.activityType == "push" && $0.element.ref == "refs/heads/\(branch)" && $0.element.actor == owner && isCommit($0.element.after) }
            .sorted { ($0.element.timestamp ?? "", -$0.offset) > ($1.element.timestamp ?? "", -$1.offset) }
            .compactMap { seen.insert($0.element.after).inserted ? ($0.element.after, $0.element.timestamp) : nil }
    }

    /// The conclusions of a finished full run that don't refuse a build (the installers' `voucher_rule`).
    static let harmless: Set<String> = ["success", "cancelled", "skipped", "neutral"]

    /// Each of `workflows`' state on `commit` by the installers' `voucher_rule` (pushes and runs by hand, any branch):
    /// red when its latest run that decides didn't pass, a run that decides being a finished one that isn't cancelled,
    /// skipped or neutral, or a re-run in place (it keeps its id and shows its newest attempt) that hasn't passed; then
    /// that run, ended and not harmless (`Pending.failed`). A later run that passes clears it. Otherwise its latest run.
    static func states(_ runs: [Run], commit: String, workflows: [String] = workflows) -> [Pending.Workflow] {
        let taken = runs.filter { $0.headSha == commit && (($0.event ?? "push") == "push" || $0.event == "workflow_dispatch") }
        return workflows.map { workflow -> Pending.Workflow in
            let mine = taken.filter { $0.workflowName == workflow }
            let newest = { (runs: [Run]) in runs.max(by: { $0.databaseId < $1.databaseId }) }
            let passed = { (run: Run) in run.status == "completed" && run.conclusion == "success" }
            if let decisive = newest(mine.filter { run in
                   (run.attempt ?? 1) > 1 && !passed(run)
                       || run.status == "completed" && !["cancelled", "skipped", "neutral"].contains(run.conclusion ?? "none") }),
               !passed(decisive) {
                let now = decisive.status == "completed" ? (decisive.conclusion ?? "no conclusion") : decisive.status
                let state = (decisive.attempt ?? 1) > 1 ? "re-run attempt \(decisive.attempt ?? 1) \(now)" : now
                return .init(name: workflow, state: ConfigSeal.inert(state, limit: 60), run: decisive.databaseId, ended: true)
            }
            guard let latest = newest(mine) else { return .init(name: workflow, state: "not started", run: nil, ended: false) }
            let ended = latest.status == "completed"
            let state = ended ? (latest.conclusion ?? "no conclusion") : latest.status
            return .init(name: workflow, state: ConfigSeal.inert(state, limit: 40), run: latest.databaseId, ended: ended)
        }
    }

    /// Full CI's state in words: "v2 linux not run yet, v2 macos success (run 4)".
    static func ciWords(_ states: [Pending.Workflow]) -> String {
        states.map { flow in
            flow.run.map { "\(flow.name) \(flow.state) (run \($0))" } ?? "\(flow.name) not run yet"
        }.joined(separator: ", ")
    }

    /// How many pushed tips a look compares with the running build, newest first.
    static let pendingTries = 5

    /// The offer for `running` (nil when no tip the owner pushed is ahead of it with no failed full run), and the newest
    /// tip ahead of it (and of the offer) that a failed full run holds back; a refusal when GitHub couldn't be asked or
    /// the running build can't be compared. Blocks (it asks GitHub): never on a server queue.
    public static func decide(running: String, looker: Looker) -> Result<Look, Refusal> {
        guard isCommit(running) else { return .failure(Refusal("the running build's commit isn't known (\(ConfigSeal.inert(running, limit: 60)))")) }
        let pushes: [Push]
        switch looker.pushes() {
        case .failure(let refusal): return .failure(refusal)
        case .success(let found): pushes = found
        }
        var pending: Pending?
        for tip in tips(pushes).prefix(pendingTries) {
            // The running build's own push, or one before it: nothing older is newer.
            if tip.commit == running { break }
            let compared: Compared
            switch looker.compare(running, tip.commit) {
            case .failure(let refusal): return .failure(refusal)
            case .success(let found): compared = found
            }
            // Behind or the same: an older tip, and the ones after it older still. Diverged: the running build isn't on
            // v2's line (a branch's build), so nothing is an update.
            guard compared.status == "ahead" else {
                if compared.status == "identical" || compared.status == "behind" { break }
                continue
            }
            // Still on v2 (a force push could have dropped it since): the install script refuses one that isn't.
            switch looker.compare(tip.commit, branch) {
            case .failure(let refusal): return .failure(refusal)
            case .success(let onBranch) where ["identical", "ahead"].contains(onBranch.status): break
            case .success: continue
            }
            let runs: [Run]
            switch looker.runs(tip.commit) {
            case .failure(let refusal): return .failure(refusal)
            case .success(let found): runs = found
            }
            let states = states(runs, commit: tip.commit)
            let found = Pending(commit: tip.commit, aheadBy: compared.aheadBy, workflows: states)
            if found.failed {
                if pending == nil { pending = found }
                continue
            }
            return .success(Look(offer: Offer(commit: tip.commit, aheadBy: compared.aheadBy, pushedAt: tip.pushedAt, ci: ciWords(states)), pending: pending))
        }
        return .success(Look(offer: nil, pending: pending))
    }

    public static func isCommit(_ text: String) -> Bool {
        text.count == 40 && text.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    // MARK: Saying

    /// The one line that installs a newer build: `vibeswitcher update` looks now, installs the newest installable build,
    /// switches to it (every session stays) and accepts both, with one code. Never install-then-switch: after `update`, a
    /// `switch` line is a no-op at best (the page gave that route until 2026-12-03).
    public static let installLine = "vibeswitcher update"

    /// " (N commits ahead)", or nothing when the count isn't known.
    public static func ahead(_ count: Int?) -> String {
        count.map { $0 == 1 ? " (1 commit ahead)" : " (\($0) commits ahead)" } ?? ""
    }

    /// What an offer is, in words: "which you pushed to v2 (2026-12-05T07:51:11Z); full CI: v2 linux not run yet, v2
    /// macos not run yet", or, from a record before the voucher, "which you pushed to v2".
    public static func offerWords(_ offer: Offer) -> String {
        "which you pushed to \(branch)" + (offer.pushedAt.map { " (\(ConfigSeal.inert($0, limit: 40)))" } ?? "")
            + (offer.ci.map { "; full CI: \(ConfigSeal.inert($0, limit: 200))" } ?? "")
    }

    /// `status`'s notice for `record` while the build running is `running` (nil: nothing to say).
    public static func notice(_ record: Record, running: String) -> String? {
        guard let offer = record.offer, record.running == running, offer.commit != running, isCommit(offer.commit) else { return nil }
        return "a newer build is on \(branch): \(offer.commit)\(ahead(offer.aheadBy)), \(offerWords(offer)). "
            + "Install it and switch to it, keeping every session (one code): `\(installLine)`"
    }

    /// A newer tip that isn't installable, in one line: "newer, not installable: C (N commits ahead): v2 linux success,
    /// v2 macos failure (run 4) (a full run failed: …)"; a record from before the voucher may hold one still running.
    public static func pendingLine(_ pending: Pending) -> String {
        "newer, not installable: \(ConfigSeal.inert(pending.commit, limit: 40))\(ahead(pending.aheadBy)): \(pending.states)"
            + (pending.failed ? " (a full CI run failed, which refuses the build: fix it and push a new tip, or start that workflow on it again by hand; a run that passes clears it)" : "")
    }

    // MARK: Watching

    public let file: URL
    public let running: String
    private let looker: Looker
    private let queue: DispatchQueue
    private let work = DispatchQueue(label: "vibenode.update-watch", qos: .utility)
    private let now: () -> Date
    private let note: (String) -> Void
    private let started: Date
    /// On `queue`.
    public private(set) var record: Record
    private var looking = false
    /// Who asked while a look was under way (`look(done:)`): told when it lands.
    private var waiting: [() -> Void] = []
    private var failing = false
    private var ticks: Subscription?

    /// `file`: the record (`<node root>/update-check.json`). `running`: the running build's commit. Its looks' answers
    /// land on `queue`.
    public init(file: URL, running: String, looker: Looker, queue: DispatchQueue, now: @escaping () -> Date = Date.init,
                note: @escaping (String) -> Void) {
        self.file = file
        self.running = running
        self.looker = looker
        self.queue = queue
        self.now = now
        self.note = note
        started = now()
        record = Self.load(file)
    }

    static func load(_ file: URL) -> Record {
        guard let data = try? Data(contentsOf: file), data.count < 64 * 1024 else { return Record() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(Record.self, from: data)) ?? Record()
    }

    /// `status`'s notice now (nil: up to date, or not known). On `queue`.
    public var notice: String? { Self.notice(record, running: running) }

    /// What `status` carries: the last look's answer for this build. On `queue`.
    public var value: NodeWire.Value {
        let mine = record.running == running
        var fields: [String: NodeWire.Value] = [
            "checkedAt": (mine ? record.checkedAt : nil).map(NodeWire.Value.date) ?? .null,
            "commit": (mine ? record.offer?.commit : nil).map(NodeWire.Value.string) ?? .null,
            "aheadBy": (mine ? record.offer?.aheadBy : nil).map { .int($0) } ?? .null,
            "install": (mine ? record.offer?.commit : nil).map { _ in .string(Self.installLine) } ?? .null,
            "problem": record.problem.map { .string(ConfigSeal.inert($0, limit: 300)) } ?? .null,
        ]
        // The newer commit not yet installable: left out when there is none (a server before it never wrote one).
        if mine, let pending = record.pending { fields["pending"] = NodeWire.Value(wire: pending) }
        return .object(fields)
    }

    /// Whether a look is due at `at`: never before `firstDelay` after the start; then when this build was never compared,
    /// or the last try is `interval` old. A failed try waits its interval too.
    func due(at: Date) -> Bool {
        guard at.timeIntervalSince(started) >= Self.firstDelay else { return false }
        guard record.running == running, let last = [record.checkedAt, record.triedAt].compactMap({ $0 }).max() else { return true }
        return at.timeIntervalSince(last) >= Self.interval
    }

    /// Looks every minute whether a look is due, on `clock`.
    public func start(clock: NodeClock) {
        ticks = clock.every(Self.tick) { [weak self] in
            guard let self, self.due(at: self.now()) else { return }
            self.look()
        }
    }

    /// Asks GitHub now (off `queue`), keeps the answer and calls `done` on `queue`, once it is kept. A look under way:
    /// `done` when that one lands (`vibeswitcher status --check-updates` asking during the watch's own look).
    public func look(done: (() -> Void)? = nil) {
        if let done { waiting.append(done) }
        guard !looking else { return }
        looking = true
        let (running, looker, at) = (self.running, self.looker, now())
        work.async { [weak self] in
            let decided = Self.decide(running: running, looker: looker)
            self?.queue.async {
                guard let self else { return }
                self.looking = false
                self.keep(decided, at: at)
                let told = self.waiting
                self.waiting = []
                for done in told { done() }
            }
        }
    }

    /// `update.check`'s answer (`vibeswitcher status --check-updates`): `value`, with the running build and the notice
    /// `status` now carries. On `queue`.
    public var checked: NodeWire.Value { NodeWire.Value(wire: checkedResult) }

    /// `update.check`'s reply: `value`'s fields, the build that runs, and the notice.
    public var checkedResult: WireKinds.UpdateCheck.Result {
        let shown = value
        return .init(checkedAt: shown["checkedAt"]?.string, commit: shown["commit"]?.string, aheadBy: shown["aheadBy"]?.int,
                     install: shown["install"]?.string, problem: shown["problem"]?.string, running: running, notice: notice,
                     pending: record.running == running ? record.pending : nil)
    }

    /// `status`'s line of the last check (no newer build found): whether updates are being checked at all, how often,
    /// and what the last look found or why it couldn't look. Nil before a look.
    public static func statusLine(problem: String?, checkedAt: String?) -> String? {
        if let problem {
            if problem.hasPrefix(notChecked) { return "updates: " + notCheckedLine(problem) }
            return "updates: checked every \(Int(interval / 3600)) hours, and the last check couldn't look at \(branch) (\(problem))"
        }
        guard let checkedAt else { return nil }
        return "updates: checked every \(Int(interval / 3600)) hours; no newer build on \(branch) that you pushed and no full CI run failed (checked \(checkedAt))"
    }

    /// A refusal that means updates aren't checked (`notChecked`), as a line's words.
    static func notCheckedLine(_ problem: String) -> String {
        "not being checked: " + problem.dropFirst(problem.hasPrefix(notChecked) ? notChecked.count : 0)
    }

    /// What `status --check-updates` says of `checked`: why it couldn't look, the newer build and its install line, or
    /// that there is none.
    public static func lines(_ checked: NodeWire.Value) -> [String] {
        (try? checked.wire(WireKinds.UpdateCheck.Result.self)).map(lines) ?? []
    }

    public static func lines(_ checked: WireKinds.UpdateCheck.Result) -> [String] {
        var lines: [String] = []
        if let problem = checked.problem {
            lines.append(problem.hasPrefix(notChecked) ? "updates: " + notCheckedLine(ConfigSeal.inert(problem, limit: 300))
                                                       : "updates: couldn't check \(branch) for a newer build (\(ConfigSeal.inert(problem, limit: 300)))")
        }
        if let notice = checked.notice {
            lines.append("updates: " + ConfigSeal.inert(notice, limit: 600) + (checked.problem == nil ? "" : " (the last check's answer)"))
        } else if checked.problem == nil, let at = checked.checkedAt {
            lines.append("updates: no newer build on \(branch) that you pushed and no full CI run failed (checked \(ConfigSeal.inert(at, limit: 40)))")
        }
        if let pending = checked.pending { lines.append("updates: " + pendingLine(pending)) }
        return lines
    }

    /// What `vibeswitcher update` (no COMMIT) says of a look now: the newest installable build and how far ahead, the newer
    /// commit that isn't installable yet with each workflow's state, and why it couldn't look.
    public static func offerLines(_ checked: WireKinds.UpdateCheck.Result) -> [String] {
        var lines: [String] = []
        if let problem = checked.problem {
            lines.append("couldn't check \(branch) now (\(ConfigSeal.inert(problem, limit: 300)))" + (checked.commit == nil ? "" : ": the last check's answer below"))
        }
        if let commit = checked.commit {
            lines.append("newest installable: \(ConfigSeal.inert(commit, limit: 40))\(ahead(checked.aheadBy)), a tip you pushed to v2 with no failed full CI run")
        } else if checked.problem == nil {
            lines.append("nothing newer is installable: no tip you pushed to \(branch) ahead of yours without a failed full CI run")
        }
        if let pending = checked.pending { lines.append(pendingLine(pending)) }
        return lines
    }

    // MARK: Waiting (`vibeswitcher update --wait`)

    /// How often `update --wait` looks, and for how long at most (a CI round on v2 is 40 to 60 minutes).
    public static let waitEvery: TimeInterval = 60
    public static let waitBound: TimeInterval = 2 * 60 * 60

    /// How a wait ended.
    public enum WaitEnd: Equatable, Sendable {
        /// Installable now: the commit waited for, or a newer build installable since the wait began.
        case installable(commit: String, aheadBy: Int?)
        /// Not: why (a workflow failed, the bound passed, nothing to wait for).
        case stopped(String)
    }

    /// `vibeswitcher update --wait`: waits for the newer commit `first` (a look now) names as not yet installable to
    /// become the offer, looking every `every` for at most `bound`. A read loop: it asks the node's `update.check` (its
    /// look, kept in the watch's record) and nothing else, so a Ctrl-C at any point leaves nothing behind. It stops
    /// with the reason when that commit's workflow fails (it isn't installable until a new run passes), when it leaves v2,
    /// or when `bound` passes; a newer commit pushed meanwhile is waited for in its place, and said. With nothing pending,
    /// the offer at once (nothing to wait for), or why there is none. `pause` and `elapsed` are the clock (a test's own).
    public static func wait(from first: WireKinds.UpdateCheck.Result, every: TimeInterval = waitEvery, bound: TimeInterval = waitBound,
                            look: () -> Result<WireKinds.UpdateCheck.Result, Refusal>, pause: (TimeInterval) -> Void,
                            elapsed: () -> TimeInterval, say: (String) -> Void) -> WaitEnd {
        let nothing = "nothing was asked, installed or switched"
        guard var waited = first.pending else {
            if let commit = first.commit { return .installable(commit: commit, aheadBy: first.aheadBy) }
            return .stopped("nothing newer on \(branch) to wait for: no tip you pushed is ahead of yours; \(nothing)")
        }
        func red(_ pending: Pending) -> WaitEnd {
            .stopped("\(pending.commit) won't become installable: \(pending.states); a failed full CI run refuses it until a new run passes. "
                     + "Stopped waiting: \(nothing)" + (first.commit.map { "; `\(installLine)` installs \($0) now" } ?? ""))
        }
        if waited.failed { return red(waited) }
        say("waiting for \(waited.commit) (now: \(waited.states)): a look every \(span(every)), for \(span(bound)) at most. "
            + "Ctrl-C stops it; \(nothing) yet")
        var saidProblem: String?
        while true {
            let left = bound - elapsed()
            if left <= 0 {
                return .stopped("waited \(span(bound)): \(waited.commit) isn't installable yet (\(waited.states)); \(nothing). "
                                + "`\(installLine) --wait` waits again")
            }
            pause(min(every, left))
            let now: WireKinds.UpdateCheck.Result
            switch look() {
            case .failure(let refusal):
                if saidProblem != refusal.description { say("couldn't look (\(refusal)): looking again in \(span(every))") }
                saidProblem = refusal.description
                continue
            case .success(let found): now = found
            }
            // A failed look carries the last answer: never acted on.
            if let problem = now.problem {
                if saidProblem != problem { say("couldn't check \(branch) (\(ConfigSeal.inert(problem, limit: 300))): looking again in \(span(every))") }
                saidProblem = problem
                continue
            }
            saidProblem = nil
            if let commit = now.commit, commit == waited.commit { return .installable(commit: commit, aheadBy: now.aheadBy) }
            if let pending = now.pending, pending.commit == waited.commit {
                if pending.failed { return red(pending) }
                if pending.states != waited.states { say("\(pending.commit): \(pending.states)") }
                waited = pending
                continue
            }
            // The commit waited for is neither: a newer build passed since the wait began, or a newer commit came.
            if let commit = now.commit, commit != first.commit { return .installable(commit: commit, aheadBy: now.aheadBy) }
            if let pending = now.pending {
                if pending.failed { return red(pending) }
                say("a newer commit came on \(branch): waiting for \(pending.commit) in its place (now: \(pending.states))")
                waited = pending
                continue
            }
            return .stopped("\(waited.commit) is no longer a commit on \(branch) ahead of yours (a force push?): nothing to wait for; \(nothing)")
        }
    }

    /// A time span as a person reads it: "45 s", "2 min", "2 h".
    static func span(_ seconds: TimeInterval) -> String {
        if seconds < 120 { return "\(Int(seconds.rounded())) s" }
        if seconds < 2 * 3600 { return "\(Int((seconds / 60).rounded())) min" }
        return "\(Int((seconds / 3600).rounded())) h"
    }

    private func keep(_ decided: Result<Look, Refusal>, at: Date) {
        var record = self.record
        record.triedAt = at
        switch decided {
        case .success(let look):
            let offer = look.offer
            record.pending = look.pending
            if record.running != running || record.offer != offer {
                note(offer.map { "update check: a newer build on \(Self.branch), \($0.commit)" } ?? "update check: up to date")
            }
            record.running = running
            record.checkedAt = at
            record.offer = offer
            record.problem = nil
            failing = false
        case .failure(let refusal):
            if !failing { note("update check: couldn't look (\(refusal)): the next try is in \(Int(Self.interval / 3600)) hours") }
            failing = true
            if record.running != running { record.offer = nil; record.checkedAt = nil; record.pending = nil }
            record.running = running
            record.problem = refusal.description
        }
        self.record = record
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        do {
            try VibePaths.writePrivate(try encoder.encode(record), to: file)
        } catch {
            note("update check: \(file.path) not written: \(error)")
        }
    }
}

extension UpdateWatch {
    /// A scratch server's GitHub (`--test-update-answers=FILE`): the runs, the compares and a refusal written in a file,
    /// read at each call, so a test changes what the next check finds. The user's node never reads one.
    public struct Answers: Codable, Equatable, Sendable {
        public struct Compare: Codable, Equatable, Sendable {
            public var status: String
            public var aheadBy: Int?
            public init(status: String, aheadBy: Int? = nil) {
                self.status = status
                self.aheadBy = aheadBy
            }
        }
        /// The running build's commit to compare with (a scratch build's is often unknown).
        public var running: String?
        /// GitHub's push log of v2; none: an empty log.
        public var pushes: [Push]?
        public var runs: [Run]
        /// Keyed `BASE...HEAD`.
        public var compare: [String: Compare]
        /// Each call refused, saying this (offline, no gh).
        public var problem: String?
        public init(running: String? = nil, pushes: [Push] = [], runs: [Run] = [], compare: [String: Compare] = [:], problem: String? = nil) {
            self.running = running
            self.pushes = pushes
            self.runs = runs
            self.compare = compare
            self.problem = problem
        }

        public static func read(_ file: URL) -> Answers? {
            guard let data = try? Data(contentsOf: file), data.count < 1024 * 1024 else { return nil }
            return try? JSONDecoder().decode(Answers.self, from: data)
        }
    }
}

extension UpdateWatch.Looker {
    /// `UpdateWatch.Answers` from `file`, read at each call.
    public static func answers(_ file: URL) -> UpdateWatch.Looker {
        let read: @Sendable () -> Result<UpdateWatch.Answers, UpdateWatch.Refusal> = {
            guard let answers = UpdateWatch.Answers.read(file) else { return .failure(.init("the test's answers (\(file.lastPathComponent)) can't be read")) }
            if let problem = answers.problem { return .failure(.init(problem)) }
            return .success(answers)
        }
        return UpdateWatch.Looker(
            pushes: { read().map { $0.pushes ?? [] } },
            runs: { _ in read().map(\.runs) },
            compare: { base, head in
                read().flatMap { answers in
                    guard let said = answers.compare["\(base)...\(head)"] else { return .failure(.init("no compare of \(base) with \(head)")) }
                    return .success(UpdateWatch.Compared(status: said.status, aheadBy: said.aheadBy))
                }
            })
    }

    /// Where `gh` is looked for, in order: the install script's (Linux), then Homebrew's on Apple silicon and on Intel
    /// Macs (2026-12-06: the Mac's check said "gh isn't installed (/usr/bin/gh)" every 6 hours).
    public static let ghPlaces = ["/usr/bin/gh", "/opt/homebrew/bin/gh", "/usr/local/bin/gh"]

    /// The first of `places` that exists and only root can change (`Platform.Tools.onlyRootCanChange`, the rule every
    /// tool the node runs is held to, `Tailnet.program`'s). None: updates aren't checked, and why
    /// (`UpdateWatch.notChecked`): none installed, or one that the user's processes could change (Homebrew's, owned by
    /// the user: a session could put another program there, and the node would give it the user's GitHub token).
    public static func gh(places: [String] = ghPlaces, exists: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
                          status: (String) -> Platform.Tools.FileStatus? = Platform.Tools.fileStatus) -> Result<String, UpdateWatch.Refusal> {
        let present = places.filter(exists)
        if let trusted = present.first(where: { Platform.Tools.onlyRootCanChange($0, status: status) }) { return .success(trusted) }
        guard let first = present.first else {
            return .failure(.init(UpdateWatch.notChecked + "gh isn't installed (none at \(places.joined(separator: ", ")))"))
        }
        return .failure(.init(UpdateWatch.notChecked + "\(first) is a link, or a process of yours could change it or its folders, and only a gh that only root "
                              + "can change is given your GitHub token"))
    }

    /// GitHub through `gh` (`gh`: the first trusted one of `ghPlaces`, looked for at each call): the token read from gh's
    /// own store under `home` (a local read), then each call with that token and no configuration folder of the user's,
    /// so a `config.yml` can't route the answer elsewhere. Each call has 60 s.
    public static func github(gh find: @escaping @Sendable () -> Result<String, UpdateWatch.Refusal> = { gh() }, home: String) -> UpdateWatch.Looker {
        let base = ["PATH": "/usr/bin:/bin", "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1"]
        let program: @Sendable () -> Result<String, UpdateWatch.Refusal> = find
        // The program found and its token for github.com.
        let token: @Sendable () -> Result<(gh: String, token: String), UpdateWatch.Refusal> = {
            let gh: String
            switch program() {
            case .failure(let refusal): return .failure(refusal)
            case .success(let found): gh = found
            }
            let result = Shell.run(executable: gh, args: ["auth", "token", "-h", "github.com"], in: "/",
                                   env: base.merging(["HOME": home, "GH_TOKEN": "", "GITHUB_TOKEN": ""]) { $1 }, timeout: 30)
            let token = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            guard result.ok, !token.isEmpty, !token.contains(where: \.isWhitespace) else {
                return .failure(.init("gh has no token for github.com (gh auth login)"))
            }
            return .success((gh, token))
        }
        let call: @Sendable ([String]) -> Result<Data, UpdateWatch.Refusal> = { args in
            let gh: String, got: String
            switch token() {
            case .failure(let refusal): return .failure(refusal)
            case .success(let found): (gh, got) = found
            }
            let result = Shell.run(executable: gh, args: args, in: "/",
                                   env: base.merging(["HOME": "/nonexistent", "GH_CONFIG_DIR": "/nonexistent", "GH_TOKEN": got,
                                                      "GH_HOST": "github.com", "GH_REPO": ""]) { $1 }, timeout: 60)
            guard result.ok else {
                let said = result.error.split(separator: "\n").first.map(String.init) ?? "exit \(result.status)"
                return .failure(.init("gh \(args.prefix(2).joined(separator: " ")) failed: \(ConfigSeal.inert(said, limit: 200))"))
            }
            return .success(Data(result.output.utf8))
        }
        return UpdateWatch.Looker(
            pushes: {
                // Every page of v2's push log, each entry one line (gh applies --jq to each page).
                call(["api", "--paginate", "repos/\(UpdateWatch.repository)/activity?ref=refs/heads/\(UpdateWatch.branch)&per_page=100",
                      "--jq", ".[] | {after, ref, activity_type, actor: (.actor.login? // null), timestamp}"]).flatMap { data in
                    var pushes: [UpdateWatch.Push] = []
                    for line in String(decoding: data, as: UTF8.self).split(separator: "\n") where !line.isEmpty {
                        guard let push = try? JSONDecoder().decode(UpdateWatch.Push.self, from: Data(line.utf8)) else {
                            return .failure(.init("GitHub's push log of v2 isn't a list of entries"))
                        }
                        pushes.append(push)
                    }
                    return .success(pushes)
                }
            },
            runs: { commit in
                // The commit's runs on every branch, one page, as the installers read them: more than a page refuses.
                call(["api", "repos/\(UpdateWatch.repository)/actions/runs?head_sha=\(commit)&per_page=100", "--jq",
                      "{total: .total_count, runs: [.workflow_runs[] | {databaseId: .id, workflowName: .name, headSha: .head_sha, status: .status, "
                      + "conclusion: .conclusion, event: .event, attempt: .run_attempt}]}"]).flatMap { data in
                    struct Page: Decodable { var total: Int; var runs: [UpdateWatch.Run] }
                    guard let page = try? JSONDecoder().decode(Page.self, from: data) else {
                        return .failure(.init("GitHub's CI runs of \(commit) aren't a list of runs"))
                    }
                    guard page.total <= page.runs.count else {
                        return .failure(.init("GitHub has \(page.total) CI runs of \(commit), more than one page holds"))
                    }
                    return .success(page.runs)
                }
            },
            compare: { base, head in
                call(["api", "repos/\(UpdateWatch.repository)/compare/\(base)...\(head)", "--jq", "{status: .status, ahead_by: .ahead_by}"])
                    .flatMap { data in
                        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                              let status = object["status"] as? String else {
                            return .failure(.init("GitHub's compare of \(base) with \(head) said nothing readable"))
                        }
                        return .success(UpdateWatch.Compared(status: status, aheadBy: object["ahead_by"] as? Int))
                    }
            })
    }
}
