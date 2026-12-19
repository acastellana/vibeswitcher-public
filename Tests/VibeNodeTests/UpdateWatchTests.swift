import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// Check for Updates on a node (`UpdateWatch`): the newest tip the repository's owner pushed to v2 with no failed full
/// CI run (the installers' `voucher_rule`, 2026-12-05), compared with the running build, said by `status` with its
/// install line; kept across restarts, asked again only when due. GitHub is a stand-in.
struct UpdateWatchTests {
    private let scratch = Scratch()

    private static func sha(_ c: Character) -> String { String(repeating: c, count: 40) }
    private let running = sha("a"), newer = sha("b"), newest = sha("c")
    private var comparedAll: [String: String] {
        ["\(running)...\(newer)": "ahead", "\(newer)...v2": "ahead", "\(newer)...\(newest)": "ahead", "\(running)...\(newest)": "ahead",
         "\(newest)...v2": "identical"]
    }

    private func run(_ id: Int, _ workflow: String, _ sha: String, _ conclusion: String? = "success", status: String = "completed",
                     event: String = "workflow_dispatch") -> UpdateWatch.Run {
        UpdateWatch.Run(databaseId: id, workflowName: workflow, headSha: sha, status: status, conclusion: conclusion, event: event)
    }

    /// The owner's push of `sha` to v2 at `at` (GitHub's time).
    private func push(_ sha: String, at: String, type: String = "push", actor: String? = UpdateWatch.owner, ref: String = "refs/heads/v2") -> UpdateWatch.Push {
        UpdateWatch.Push(after: sha, ref: ref, activityType: type, actor: actor, timestamp: at)
    }
    /// `newer` then `newest` pushed by the owner (the log newest first, as GitHub gives it).
    private var bothPushed: [UpdateWatch.Push] { [push(newest, at: "2026-12-05T09:00:00Z"), push(newer, at: "2026-12-05T08:00:00Z")] }

    final class Box<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Value
        init(_ value: Value) { self.value = value }
        func get() -> Value { lock.withLock { value } }
        func set(_ newValue: Value) { lock.withLock { value = newValue } }
    }

    /// GitHub as a stand-in: its push log of v2, its runs, and compare's answer by (base, head); counts the looks.
    final class FakeHub: @unchecked Sendable {
        let lock = NSLock()
        var pushes: Result<[UpdateWatch.Push], UpdateWatch.Refusal> = .success([])
        var runs: Result<[UpdateWatch.Run], UpdateWatch.Refusal> = .success([])
        var compared: [String: String] = [:]
        var calls = 0
        /// The commits whose runs were read, in order.
        var asked: [String] = []
        var looker: UpdateWatch.Looker {
            UpdateWatch.Looker(pushes: { [self] in
                lock.withLock { calls += 1; return pushes }
            }, runs: { [self] commit in
                lock.withLock { asked.append(commit); return runs }
            }, compare: { [self] base, head in
                lock.withLock {
                    guard let status = compared["\(base)...\(head)"] else { return .failure(.init("no compare of \(base)...\(head)")) }
                    return .success(.init(status: status, aheadBy: status == "ahead" ? 3 : 0))
                }
            })
        }
    }

    /// The tips: the owner's plain pushes to v2, newest first, each once; never a force-push, another actor's, another
    /// ref's or a branch's creation.
    @Test func theTipsAreTheOwnersPlainPushesToV2NewestFirst() {
        let d = Self.sha("d"), e = Self.sha("e"), f = Self.sha("f"), g = Self.sha("g")
        let pushes = [push(newest, at: "2026-12-05T09:00:00Z"), push(d, at: "2026-12-05T08:30:00Z", type: "force_push"),
                      push(e, at: "2026-12-05T08:20:00Z", actor: "someone-else"), push(f, at: "2026-12-05T08:10:00Z", ref: "refs/heads/v2-phase1-join"),
                      push(g, at: "2026-12-05T08:05:00Z", type: "branch_creation"), push(newer, at: "2026-12-05T08:00:00Z"),
                      push("main", at: "2026-12-05T07:00:00Z"), push(newest, at: "2026-12-04T09:00:00Z"), push(e, at: "2026-12-04T08:00:00Z", actor: nil)]
        #expect(UpdateWatch.tips(pushes).map(\.commit) == [newest, newer])
        #expect(UpdateWatch.tips(pushes).first?.pushedAt == "2026-12-05T09:00:00Z")
    }

    /// A tip the owner pushed is offered with no CI run, saying when it was pushed and that full CI hasn't run.
    @Test func aTipTheOwnerPushedIsOfferedWithNoCIRun() throws {
        let hub = FakeHub()
        hub.pushes = .success([push(newer, at: "2026-12-05T08:00:00Z")])
        hub.compared = ["\(running)...\(newer)": "ahead", "\(newer)...v2": "ahead"]
        let offer = try #require(try UpdateWatch.decide(running: running, looker: hub.looker).get().offer)
        #expect(offer == .init(commit: newer, aheadBy: 3, pushedAt: "2026-12-05T08:00:00Z", ci: "v2 linux not run yet, v2 macos not run yet"))
        let notice = try #require(UpdateWatch.notice(UpdateWatch.Record(running: running, checkedAt: Date(), offer: offer), running: running))
        #expect(notice == "a newer build is on v2: \(newer) (3 commits ahead), which you pushed to v2 (2026-12-05T08:00:00Z); "
                + "full CI: v2 linux not run yet, v2 macos not run yet. Install it and switch to it, keeping every session (one code): `vibeswitcher update`")
        #expect(!notice.contains("both CI runs"), "\(notice)")
        // The running build is the newest tip, or newer than it, or off v2's line: nothing.
        #expect(try UpdateWatch.decide(running: newer, looker: hub.looker).get().offer == nil)
        hub.compared["\(running)...\(newer)"] = "behind"
        #expect(try UpdateWatch.decide(running: running, looker: hub.looker).get().offer == nil)
        hub.compared["\(running)...\(newer)"] = "diverged"
        #expect(try UpdateWatch.decide(running: running, looker: hub.looker).get().offer == nil)
        // Dropped from v2 since its push (a force push): nothing.
        hub.compared = ["\(running)...\(newer)": "ahead", "\(newer)...v2": "diverged"]
        #expect(try UpdateWatch.decide(running: running, looker: hub.looker).get().offer == nil)
        // GitHub not asked (the push log or the runs), or a build whose commit isn't known: no answer, never an offer.
        hub.pushes = .failure(.init("gh has no token for github.com (gh auth login)"))
        #expect((try? UpdateWatch.decide(running: running, looker: hub.looker).get()) == nil)
        hub.pushes = .success([push(newer, at: "2026-12-05T08:00:00Z")])
        hub.compared = ["\(running)...\(newer)": "ahead", "\(newer)...v2": "ahead"]
        hub.runs = .failure(.init("GitHub's CI runs: HTTP 403"))
        #expect((try? UpdateWatch.decide(running: running, looker: hub.looker).get()) == nil)
        #expect((try? UpdateWatch.decide(running: "unknown", looker: hub.looker).get()) == nil)
    }

    /// A commit both full runs passed but nobody pushed as a tip (one inside a promotion), another actor's push and a
    /// force-push are never offered: the owner's older tip is.
    @Test func onlyATipTheOwnerPushedIsOfferedNeverOneInsideAPush() throws {
        let hub = FakeHub()
        hub.pushes = .success([push(newest, at: "2026-12-05T09:30:00Z", actor: "someone-else"), push(newest, at: "2026-12-05T09:00:00Z", type: "force_push"),
                               push(newer, at: "2026-12-05T08:00:00Z")])
        hub.runs = .success([run(1, "v2 linux", newest), run(2, "v2 macos", newest)])
        hub.compared = comparedAll
        let look = try UpdateWatch.decide(running: running, looker: hub.looker).get()
        #expect(look.offer?.commit == newer && look.pending == nil, "\(look)")
    }

    /// The installers' rule for a red tip, word for word: only a later run that passes clears a failure (a newer one still
    /// going, cancelled, skipped or neutral doesn't); a re-run in place that hasn't passed is red; a cancelled run alone
    /// isn't. The runs read are the tip's own, every branch's (the installers read `actions/runs?head_sha=`).
    @Test func aTipIsRedExactlyAsTheInstallersJudgeIt() throws {
        func judged(_ runs: [UpdateWatch.Run]) throws -> UpdateWatch.Look {
            let hub = FakeHub()
            hub.pushes = .success([push(newer, at: "2026-12-05T08:00:00Z")])
            hub.runs = .success(runs)
            hub.compared = ["\(running)...\(newer)": "ahead", "\(newer)...v2": "ahead"]
            let look = try UpdateWatch.decide(running: running, looker: hub.looker).get()
            #expect(hub.asked == [newer])
            return look
        }
        let failed = run(11, "v2 macos", newer, "failure")
        for later in [run(12, "v2 macos", newer, nil, status: "in_progress"), run(12, "v2 macos", newer, "cancelled"),
                      run(12, "v2 macos", newer, "skipped"), run(12, "v2 macos", newer, "neutral")] {
            let look = try judged([failed, later])
            #expect(look.offer == nil && look.pending?.failed == true && UpdateWatch.pendingLine(look.pending!).contains("v2 macos failure (run 11)"), "\(later): \(look)")
        }
        #expect(try judged([failed, run(12, "v2 macos", newer)]).offer?.commit == newer)
        for (conclusion, status) in [(nil, "in_progress"), ("cancelled", "completed"), ("failure", "completed")] as [(String?, String)] {
            var rerun = run(11, "v2 macos", newer, conclusion, status: status)
            rerun.attempt = 2
            let look = try judged([rerun])
            #expect(look.offer == nil && UpdateWatch.pendingLine(look.pending!).contains("v2 macos re-run attempt 2"), "\(status): \(look)")
        }
        var passed = run(11, "v2 macos", newer)
        passed.attempt = 2
        #expect(try judged([passed]).offer?.commit == newer)
        // The audit's F1: a re-run in place failed again, then a new run by hand passed: cleared, as at the installers.
        var failedAgain = run(100, "v2 macos", newer, "failure")
        failedAgain.attempt = 2
        #expect(try judged([failedAgain, run(200, "v2 macos", newer)]).offer?.commit == newer)
        // A cancelled or skipped run alone holds nothing back, as at the installers; a run on another branch at the tip counts.
        #expect(try judged([run(11, "v2 macos", newer, "cancelled"), run(12, "v2 linux", newer, "skipped")]).offer?.commit == newer)
        #expect(try judged([UpdateWatch.Run(databaseId: 13, workflowName: "v2 linux", headSha: newer, status: "completed", conclusion: "failure",
                                            event: "workflow_dispatch")]).offer == nil)
    }

    /// A tip a full run failed is never offered: the older tip is, and the red one is named beside it with each
    /// workflow's state and what clears it. What `status` and `vibeswitcher update` say; the page's value carries it.
    @Test func aRedTipIsNeverOfferedAndIsNamedBesideTheOffer() async throws {
        let hub = FakeHub()
        hub.pushes = .success(bothPushed)
        hub.runs = .success([run(3, "v2 linux", newest), run(4, "v2 macos", newest, "failure")])
        hub.compared = comparedAll
        let look = try UpdateWatch.decide(running: running, looker: hub.looker).get()
        #expect(look.offer?.commit == newer, "\(look)")
        let red = try #require(look.pending)
        #expect(red == .init(commit: newest, aheadBy: 3, workflows: [.init(name: "v2 linux", state: "success", run: 3, ended: true),
                                                                     .init(name: "v2 macos", state: "failure", run: 4, ended: true)]))
        #expect(red.failed)
        let queue = DispatchQueue(label: "update-watch-red")
        let watch = UpdateWatch(file: scratch.url("red.json"), running: running, looker: hub.looker, queue: queue, note: { _ in })
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in queue.async { watch.look { done.resume() } } }
        #expect(UpdateWatch.offerLines(queue.sync { watch.checkedResult }) == [
            "newest installable: \(newer) (3 commits ahead), a tip you pushed to v2 with no failed full CI run",
            "newer, not installable: \(newest) (3 commits ahead): v2 linux success, v2 macos failure (run 4) (a full CI run failed, which refuses the build: "
                + "fix it and push a new tip, or start that workflow on it again by hand; a run that passes clears it)"])
        let value = queue.sync { watch.value }
        #expect(value["pending"]?["commit"]?.string == newest && value["install"]?.string == "vibeswitcher update", "\(value)")
        #expect(WireSchema.check(value, as: "node.update", strict: true) == nil, "\(String(describing: WireSchema.check(value, as: "node.update", strict: true)))")
        #expect(UpdateWatch.load(watch.file).pending?.commit == newest)
        // Only red tips: nothing to offer, the newest red one named.
        hub.lock.withLock { hub.runs = .success([run(3, "v2 linux", newest, "failure"), run(5, "v2 macos", newer, "timed_out")]) }
        let none = try UpdateWatch.decide(running: running, looker: hub.looker).get()
        #expect(none.offer == nil && none.pending?.commit == newest, "\(none)")
    }

    /// The offer's full-CI words follow the runs across looks: not run yet, then passed; then a failure takes it out.
    @Test func theOffersCIWordsMoveFromNotRunYetToPassedOrFailed() async throws {
        let hub = FakeHub()
        hub.pushes = .success([push(newest, at: "2026-12-05T09:00:00Z")])
        hub.compared = comparedAll
        let queue = DispatchQueue(label: "update-watch-ci-words")
        let watch = UpdateWatch(file: scratch.url("ci-words.json"), running: running, looker: hub.looker, queue: queue, note: { _ in })
        func look() async { await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in queue.async { watch.look { done.resume() } } } }
        await look()
        #expect(queue.sync { watch.notice }?.contains("full CI: v2 linux not run yet, v2 macos not run yet") == true, "\(String(describing: queue.sync { watch.notice }))")
        hub.lock.withLock { hub.runs = .success([run(3, "v2 linux", newest), run(4, "v2 macos", newest, nil, status: "in_progress")]) }
        await look()
        #expect(queue.sync { watch.notice }?.contains("full CI: v2 linux success (run 3), v2 macos in_progress (run 4)") == true, "\(String(describing: queue.sync { watch.notice }))")
        hub.lock.withLock { hub.runs = .success([run(3, "v2 linux", newest), run(4, "v2 macos", newest, "failure")]) }
        await look()
        #expect(queue.sync { watch.notice } == nil && queue.sync { watch.record.pending?.failed } == true)
    }

    /// `update --wait` over a look's answers, its clock a test's: each pause advances it (no sleep), and the event is the
    /// next answer. A look of this build names a red tip only; a record a server wrote before the voucher can still name
    /// one whose run goes on, which the wait follows.
    struct Waited {
        var end: UpdateWatch.WaitEnd
        var said: [String]
        var paused: [TimeInterval]
    }

    private func answer(offer: String? = nil, pending: UpdateWatch.Pending? = nil, problem: String? = nil) -> WireKinds.UpdateCheck.Result {
        .init(checkedAt: "2026-12-05T10:00:00Z", commit: offer, aheadBy: offer == nil ? nil : 3, install: offer == nil ? nil : "vibeswitcher update",
              problem: problem, running: running, notice: nil, pending: pending)
    }

    private func pending(_ sha: String, _ macos: String, ended: Bool, run id: Int = 4) -> UpdateWatch.Pending {
        .init(commit: sha, aheadBy: 6, workflows: [.init(name: "v2 linux", state: "success", run: 3, ended: true),
                                                   .init(name: "v2 macos", state: macos, run: id, ended: ended)])
    }

    func waitOver(_ first: WireKinds.UpdateCheck.Result, every: TimeInterval = 60, bound: TimeInterval = UpdateWatch.waitBound,
                  next: @escaping (Int) -> Result<WireKinds.UpdateCheck.Result, UpdateWatch.Refusal>) -> Waited {
        var said: [String] = [], paused: [TimeInterval] = [], clock: TimeInterval = 0
        let end = UpdateWatch.wait(from: first, every: every, bound: bound, look: { next(paused.count) }, pause: { seconds in
            paused.append(seconds)
            clock += seconds
        }, elapsed: { clock }, say: { said.append($0) })
        return Waited(end: end, said: said, paused: paused)
    }

    @Test func waitStopsAtOnceOnARedTipSayingWhatInstallsNow() {
        let waited = waitOver(answer(offer: newer, pending: pending(newest, "failure", ended: true))) { _ in .failure(.init("never asked")) }
        guard case .stopped(let why) = waited.end else { Issue.record("\(waited)"); return }
        #expect(why.contains("\(newest) won't become installable: v2 linux success, v2 macos failure (run 4); a failed full CI run refuses it until a new run passes"), "\(why)")
        #expect(why.contains("nothing was asked, installed or switched") && why.contains("`vibeswitcher update` installs \(newer) now"), "\(why)")
        #expect(waited.paused.isEmpty)
    }

    @Test func waitFollowsAnOlderRecordsRunningTipUntilItsOfferedOrRedOrTheBoundPasses() {
        let going = answer(offer: newer, pending: pending(newest, "in_progress", ended: false))
        let green = waitOver(going) { pause in .success(pause < 2 ? going : self.answer(offer: self.newest)) }
        #expect(green.end == .installable(commit: newest, aheadBy: 3) && green.paused == [60, 60], "\(green)")
        #expect(green.said.first?.hasPrefix("waiting for \(newest) (now: v2 linux success, v2 macos in_progress (run 4))") == true, "\(green.said)")
        #expect(green.said.first?.contains("Ctrl-C stops it; nothing was asked, installed or switched yet") == true, "\(green.said)")
        let red = waitOver(going) { _ in .success(self.answer(offer: self.newer, pending: self.pending(self.newest, "failure", ended: true, run: 5))) }
        guard case .stopped(let why) = red.end else { Issue.record("\(red)"); return }
        #expect(why.contains("v2 macos failure (run 5)") && red.paused == [60], "\(why)")
        let bounded = waitOver(going, bound: 100) { _ in .success(going) }
        guard case .stopped(let late) = bounded.end else { Issue.record("\(bounded)"); return }
        #expect(late.hasPrefix("waited 100 s: \(newest) isn't installable yet (v2 linux success, v2 macos in_progress (run 4))") && bounded.paused == [60, 40], "\(late)")
        #expect(UpdateWatch.waitBound == 2 * 60 * 60 && UpdateWatch.span(UpdateWatch.waitBound) == "2 h")
        // GitHub can't be asked: said once, the wait goes on.
        let offline = waitOver(going) { pause in pause < 3 ? .success(self.answer(problem: "gh api failed: offline")) : .success(self.answer(offer: self.newest)) }
        #expect(offline.end == .installable(commit: newest, aheadBy: 3) && offline.said.filter { $0.contains("offline") }.count == 1, "\(offline)")
    }

    @Test func waitWithNothingPendingTakesTheOfferOrSaysThereIsNone() {
        let offered = waitOver(answer(offer: newer)) { _ in .failure(.init("never asked")) }
        #expect(offered.end == .installable(commit: newer, aheadBy: 3) && offered.paused.isEmpty && offered.said.isEmpty, "\(offered)")
        let none = waitOver(answer()) { _ in .failure(.init("never asked")) }
        #expect(none.end == .stopped("nothing newer on v2 to wait for: no tip you pushed is ahead of yours; nothing was asked, installed or switched"), "\(none)")
    }

    @Test func theNoticeNamesTheCommitAndTheInstallLine() throws {
        let record = UpdateWatch.Record(running: running, checkedAt: Date(), offer: .init(commit: newer, aheadBy: 1))
        let notice = try #require(UpdateWatch.notice(record, running: running))
        #expect(notice.contains(newer) && notice.contains("(1 commit ahead)"))
        // One line, `vibeswitcher update`: never install-then-switch.
        #expect(notice.hasSuffix("Install it and switch to it, keeping every session (one code): `vibeswitcher update`"), "\(notice)")
        #expect(!notice.contains("vibeswitcher switch") && !notice.contains("install-node"), "\(notice)")
        // Kept for another build (since switched): not this one's.
        #expect(UpdateWatch.notice(record, running: newest) == nil)
        #expect(UpdateWatch.notice(UpdateWatch.Record(running: running, checkedAt: Date()), running: running) == nil)
    }

    /// Looked at when due only (2 minutes after the start, then every 6 hours), the answer kept on disk, so a restart
    /// says it at once and doesn't ask again before its time; a failure keeps the last answer and says why.
    @Test func aLookIsKeptAndAskedAgainOnlyWhenDue() async throws {
        let hub = FakeHub()
        hub.pushes = .success([push(newer, at: "2026-12-05T08:00:00Z")])
        hub.compared = ["\(running)...\(newer)": "ahead", "\(newer)...v2": "identical"]
        let file = scratch.url("update-check.json")
        let queue = DispatchQueue(label: "update-watch-test")
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let clock = Box(start)
        let notes = Box<[String]>([])
        func watch() -> UpdateWatch {
            UpdateWatch(file: file, running: running, looker: hub.looker, queue: queue, now: { clock.get() },
                        note: { line in notes.set(notes.get() + [line]) })
        }
        func look(_ watch: UpdateWatch) async {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in queue.async { watch.look { done.resume() } } }
        }
        var first = watch()
        #expect(queue.sync { first.due(at: start) } == false)
        #expect(queue.sync { first.due(at: start.addingTimeInterval(UpdateWatch.firstDelay)) })
        await look(first)
        #expect(queue.sync { first.notice }?.contains(newer) == true)
        #expect(queue.sync { first.value["install"]?.string } == UpdateWatch.installLine)
        #expect(hub.calls == 1)

        // A restart: the answer at once, and no look until 6 hours after the last.
        clock.set(start.addingTimeInterval(3600))
        first = watch()
        #expect(queue.sync { first.notice }?.contains(newer) == true)
        #expect(queue.sync { first.due(at: start.addingTimeInterval(3600 + UpdateWatch.firstDelay)) } == false)
        #expect(queue.sync { first.due(at: start.addingTimeInterval(UpdateWatch.interval + 1)) })

        // A failure keeps the last answer, says why once, and waits its interval.
        hub.lock.withLock { hub.pushes = .failure(.init("gh api failed: offline")) }
        await look(first)
        await look(first)
        #expect(queue.sync { first.notice }?.contains(newer) == true)
        #expect(queue.sync { first.value["problem"]?.string } == "gh api failed: offline")
        #expect(notes.get().filter { $0.contains("couldn't look") }.count == 1)
        #expect(queue.sync { first.due(at: clock.get().addingTimeInterval(UpdateWatch.interval - 1)) } == false)

        // Up to date after a switch to the newer build: its first look is due at once, and finds nothing newer.
        hub.lock.withLock { hub.pushes = .success([push(newer, at: "2026-12-05T08:00:00Z")]) }
        let switched = UpdateWatch(file: file, running: newer, looker: hub.looker, queue: queue, now: { clock.get() }, note: { _ in })
        #expect(queue.sync { switched.notice } == nil)
        #expect(queue.sync { switched.due(at: clock.get().addingTimeInterval(UpdateWatch.firstDelay)) })
        await look(switched)
        #expect(queue.sync { switched.notice } == nil)
        #expect(queue.sync { switched.value["checkedAt"] } != .null)
        #expect(queue.sync { switched.value["problem"] } == .null)
    }

    /// The repository, its owner and the workflows are the install script's, which checks the commit again before it builds.
    @Test func theRepositoryAndWorkflowsAreTheInstallScripts() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: root.appendingPathComponent("scripts/install-node.sh"), encoding: .utf8)
        #expect(script.contains("local -r repository=\(UpdateWatch.repository)\n"))
        let workflows = UpdateWatch.workflows.map { "\"\($0)\"" }.joined(separator: " ")
        #expect(script.contains("local -r workflows=(\(workflows))\n"))
        #expect(script.contains("    local -r owner=${repository%%/*}\n") && UpdateWatch.owner == "acastellana")
        #expect(script.contains(#"[$runs.workflow_runs[] | select(.name == $w and .head_sha == $c and (.event == "push" or .event == "workflow_dispatch"))] as $rs"#) && script.contains(#"IN("cancelled", "skipped", "neutral")"#))
        #expect(UpdateWatch.harmless == ["success", "cancelled", "skipped", "neutral"])
    }
}
