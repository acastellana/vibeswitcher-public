import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// The errands' keep under a stop at every boundary (the errands design's slice 1, round 4, "The schedules the harness
/// covers"): each scenario run by the restart harness (`ErrandCrashHarness`), a stop at each of its boundaries, the
/// design's properties and the design read's trace checks after every run. A failure names the boundary and the property.
@Suite(.serialized, .timeLimit(.minutes(30)))
struct ErrandCrashTests {
    private let scratch = Scratch()

    static let scenarios: [CrashScenario] = [
        // An answer, a decline, a timeout and the asker's cancel, each on its own card; a page and the asker read between.
        CrashScenario(name: "endings", sessions: ["Asker"]) { run, sessions in
            let asker = sessions[0]
            let answered = try await run.file(asker)
            let declined = try await run.file(asker)
            await run.act("errand.answer", card: answered, choice: 0)
            await run.look()
            try await run.status(answered, by: asker)
            await run.act("errand.decline", card: declined)
            _ = try await run.file(asker, decideIn: 60)
            run.sweep(61)
            let cancelled = try await run.file(asker)
            try await run.cancel(cancelled, by: asker)
            await run.look()
        },
        // An answer and a decline taken in one turn, so they are written in one batch.
        CrashScenario(name: "one batch", sessions: ["Asker"]) { run, sessions in
            let asker = sessions[0]
            let first = try await run.file(asker)
            let second = try await run.file(asker)
            await run.settleTogether([(first, .answer(.choice(1)), .answered), (second, .decline, .declined)])
            await run.look()
        },
        // The user lowers errands while an admission's keep is being written; then raises them and is asked again.
        CrashScenario(name: "lowered while admitting", sessions: ["Asker"]) { run, sessions in
            let asker = sessions[0]
            run.server.plan.arm(.keepVault) { run.setErrandsSoon("off") }
            try await run.file(asker)
            await run.look()
            await run.setErrands("text")
            let card = try await run.file(asker)
            await run.act("errand.answer", card: card, choice: 1)
        },
        // The asker cancels while the user's answer is being kept.
        CrashScenario(name: "cancel against an answer", sessions: ["Asker"]) { run, sessions in
            let asker = sessions[0]
            guard let card = try await run.file(asker) else { return }
            run.server.plan.arm(.keepVault) { run.cancelNow(card, by: asker) }
            await run.act("errand.answer", card: card, choice: 0)
        },
        // The asker's cancel whose keep the vault refuses.
        CrashScenario(name: "a cancel unkept", sessions: ["Asker"]) { run, sessions in
            let asker = sessions[0]
            let card = try await run.file(asker)
            run.drain()
            run.server.plan.failNextKeep()
            let reply = try await run.cancel(card, by: asker)
            run.require(reply == nil || reply?.ok == false, "a cancel whose keep was refused is an error")
        },
        // The vault refuses an admission's, an answer's and a mute's write; each is refused and none happened.
        CrashScenario(name: "a write refused, then a restart", sessions: ["Asker"]) { run, sessions in
            let asker = sessions[0]
            run.drain()
            run.server.plan.failNextKeep()
            let refused = try await run.file(asker)
            run.require(refused == nil, "a filing whose keep was refused isn't admitted")
            let card = try await run.file(asker)
            run.drain()
            run.server.plan.failNextKeep()
            let unkept = await run.act("errand.answer", card: card, choice: 0)
            run.require(unkept == nil || unkept?.ok == false, "an answer whose keep was refused is an error")
            await run.act("errand.answer", card: card, choice: 0)
            let other = try await run.file(asker)
            run.drain()
            run.server.plan.failNextKeep()
            await run.act("errand.mute", card: other)
            await run.look()
        },
        // The vault takes a digest and loses its reply; a rename fails after the vault took it. Each is told its outcome
        // isn't known, and its retry is told how it ended (the committed state); an act id sent again with other arguments is refused.
        CrashScenario(name: "unknown results", sessions: ["Asker"]) { run, sessions in
            let asker = sessions[0]
            let card = try await run.file(asker)
            run.drain()
            run.losesReply.value = 1
            await run.act("errand.answer", card: card, choice: 0)
            run.drain()
            await run.retryLastAct()
            let other = try await run.file(asker)
            run.drain()
            run.failNextRename()
            await run.act("errand.decline", card: other)
            run.drain()
            await run.retryLastAct()
            run.renameWorks()
            await run.mismatchLastAct()
            await run.look()
        },
        // The vault can't be reached through an act and a restart; then it can.
        CrashScenario(name: "a vault down through a restart", sessions: ["Asker"]) { run, sessions in
            let asker = sessions[0]
            let card = try await run.file(asker)
            run.drain()
            run.vaultDown.value = true
            let unknown = await run.act("errand.answer", card: card, choice: 1)
            run.require(unknown == nil || unknown?.ok == false, "an answer whose keep's outcome isn't known isn't told it landed")
            await run.restartNow()
            await run.look()
            run.vaultDown.value = false
            run.sweep()
            run.drain()
            await run.look()
            await run.act("errand.answer", card: card, choice: 1)
        },
        // Two mutes of one session overlap, ending at different times; both their keeps fail.
        CrashScenario(name: "overlapping mutes", sessions: ["Muted"]) { run, sessions in
            guard let card = try await run.file(sessions[0]) else { return }
            run.drain()
            run.server.plan.failNextKeep(2)
            run.server.plan.arm(.keepVault) {
                run.clock.mutate { $0 = $0.addingTimeInterval(1) }
                run.muteNow(card)
            }
            await run.act("errand.mute", card: card)
        },
        // The same with one end: the second mute's write is the first one's bytes.
        CrashScenario(name: "identical mutes", sessions: ["Muted"]) { run, sessions in
            guard let card = try await run.file(sessions[0]) else { return }
            run.drain()
            run.server.plan.failNextKeep()
            run.server.plan.arm(.keepVault) { run.muteNow(card) }
            await run.act("errand.mute", card: card)
        },
        // The asker's agent takes each message as it is posted: a copy after a stop reaches it again, the same bytes.
        CrashScenario(name: "the inbox taken", sessions: ["Asker"]) { run, sessions in
            run.takesInbox.value = true
            let card = try await run.file(sessions[0], answer: .text)
            await run.act("errand.answer", card: card, text: "Ship it on Monday")
        },
        // The asker ends before its outcome is delivered: nothing goes, the reply stays in the record.
        CrashScenario(name: "an asker gone", sessions: []) { run, _ in
            let gone = try await run.world.session(label: "Gone")
            let card = try await run.file(gone)
            try await run.world.end(gone)
            await run.act("errand.answer", card: card, choice: 0)
        },
        // A retry after its card's `done` entry was pruned (its reply lost): its first answer or an error, never another
        // outcome.
        CrashScenario(name: "a retry past its day", sessions: ["Asker"]) { run, sessions in
            let card = try await run.file(sessions[0])
            await run.act("errand.answer", card: card, choice: 0, drop: true)
            run.drain()
            run.sweep(25 * 3600)
            run.drain()
            run.sweep()
            await run.retryLastActLate()
        },
        // The keep filled to its reserve with the largest cards a session can file; a card answered with the longest reply.
        CrashScenario(name: "a largest answer at the ceiling",
                      folders: [.init(label: "Asker", folder: nil), .init(label: "P1", folder: "p1"), .init(label: "P2", folder: "p2"),
                                .init(label: "P3", folder: "p3")]) { run, sessions in
            let card = try await run.file(sessions[0], answer: .text)
            let big = String(repeating: "\u{01}", count: ErrandAsk.blockBytes)
            let blocks = (0..<ErrandAsk.blocksAtMost).map { _ in ErrandAsk.Block(text: big, caption: nil) }
            var full = false
            for session in sessions.dropFirst() where !full {
                for _ in 0..<2 where !full {
                    full = try await run.file(session, kind: .uiShow, blocks: blocks) == nil
                }
            }
            run.require(full, "the keep filled to its reserve")
            let longest = String(repeating: "\u{01}", count: ErrandAsk.textBytes)
            let reply = await run.act("errand.answer", card: card, text: longest)
            run.require(reply == nil || reply?.result?["state"]?.string == "answered", "the longest answer settles at the ceiling: \(String(describing: reply))")
        },
        // A keep put back from outside while the vault's digest stands: held after a restart; filings refused while held;
        // the node's host restarts (slice 1 has no re-arm), and errands start again from nothing.
        CrashScenario(name: "a stop during a hold", sessions: ["Asker"]) { run, sessions in
            let asker = sessions[0]
            let first = try await run.file(asker)
            await run.act("errand.answer", card: first, choice: 0)
            run.snapshotKeep()
            let second = try await run.file(asker)
            await run.act("errand.decline", card: second)
            run.putBackOlderKeep()
            await run.restartNow()
            let held = try await run.file(asker)
            run.require(held == nil, "a filing while held is refused")
            await run.hostRestart()
            let third = try await run.file(asker)
            await run.act("errand.answer", card: third, choice: 1)
        },
        // An older keep put back: held, nothing of it taken back; its generation never shows.
        CrashScenario(name: "an older keep put back", sessions: ["Asker"]) { run, sessions in
            let asker = sessions[0]
            let first = try await run.file(asker)
            run.snapshotKeep()
            await run.act("errand.answer", card: first, choice: 0)
            run.putBackOlderKeep()
            await run.restartNow()
            await run.look()
            run.require(run.queue.sync { !run.server.errands.trusted && run.server.errands.cards.all.isEmpty }, "an older keep put back holds, taking nothing back")
        },
        // Round five, item 2: the vault never got an answer's keep call (lost on its way), so the act's outcome is unknown;
        // the vault is asked and holds the keep before it: the act didn't land. Its retry under the same act id completes
        // it, once.
        CrashScenario(name: "a retry after an unknown outcome", sessions: ["Asker"]) { run, sessions in
            let card = try await run.file(sessions[0])
            run.drain()
            run.dropsCall.value = 1
            let unknown = await run.act("errand.answer", card: card, choice: 0)
            run.require(unknown == nil || unknown?.error?.message == ErrandFiling.unknownWords, "told its outcome isn't known: \(String(describing: unknown))")
            run.drain()
            run.sweep()
            run.drain()
            let retry = await run.retryLastAct()
            run.require(retry == nil || retry?.result?["state"]?.string == "answered", "the same act id completes once: \(String(describing: retry))")
        },
        // Round five, item 1: an act's id sent again by another caller (a page under the terminal's, the terminal under a
        // page's), as another kind with the same arguments (a mute under a decline's), or while errands are off: refused,
        // nothing changed and nothing told of the act.
        CrashScenario(name: "a retry by another caller", sessions: ["Asker"]) { run, sessions in
            let asker = sessions[0]
            let pageA = "page aaaaaaaaaaaa from https://a.example"
            let pageB = "page bbbbbbbbbbbb from https://b.example"
            guard let card = try await run.file(asker) else { return }
            let terminalAct = UUID().uuidString.lowercased()
            await run.act("errand.answer", card: card, choice: 0, drop: true, action: terminalAct)
            await run.foreign("page B under the terminal's act id", "errand.answer", args: run.actArgs("errand.answer", card: card, choice: 0),
                              action: terminalAct, via: pageB)
            guard let other = try await run.file(asker) else { return }
            let pageAct = UUID().uuidString.lowercased()
            await run.act("errand.decline", card: other, drop: true, action: pageAct, via: pageA)
            await run.foreign("the terminal under page A's act id", "errand.decline", args: run.actArgs("errand.decline", card: other), action: pageAct, via: nil)
            await run.foreign("page B under page A's act id", "errand.decline", args: run.actArgs("errand.decline", card: other), action: pageAct, via: pageB)
            // Another kind under that id, sent twice (the second time its record under that kind is this caller's own).
            for _ in 0..<2 {
                await run.foreign("page B's answer under page A's decline's act id", "errand.answer", args: run.actArgs("errand.answer", card: other, choice: 0),
                                  action: pageAct, via: pageB)
                await run.foreign("the terminal's answer under page A's decline's act id", "errand.answer",
                                  args: run.actArgs("errand.answer", card: other, choice: 1), action: pageAct, via: nil)
            }
            guard let third = try await run.file(asker) else { return }
            let declineAct = UUID().uuidString.lowercased()
            await run.act("errand.decline", card: third, action: declineAct, version: false)
            await run.foreign("a mute under a decline's act id, the same arguments", "errand.mute", args: run.actArgs("errand.mute", card: third),
                              action: declineAct, via: nil)
            await run.setErrands("off")
            await run.foreign("a decline's retry while off", "errand.decline", args: run.actArgs("errand.decline", card: third, version: false),
                              action: declineAct, via: nil)
            await run.setErrands("text")
        },
        // Round five, item 4: the asker's inbox holds a copy under the owed message id for an earlier agent on its tty
        // (sealed) and one for this agent without a valid seal, in other words: neither is the owed frame, which still
        // reaches this agent as the node's.
        CrashScenario(name: "a stale inbox entry for a previous agent", sessions: ["Asker"]) { run, sessions in
            let asker = sessions[0]
            guard let card = try await run.file(asker, answer: .text) else { return }
            let action = UUID().uuidString.lowercased()
            let id = CrashRun.messageID(card: card, act: action)
            run.plant(asker, id: id, text: "Answer to your errand: stale words", from: .errand(card), pid: asker.childPID + 1, sealed: true)
            run.plant(asker, id: id, text: "Answer to your errand: forged words", from: .errand(card), pid: asker.childPID, sealed: false)
            await run.act("errand.answer", card: card, text: "Ship it on Monday", action: action)
        },
        // Round five, item 4: the seal of the owed frame fails once at its post: the delivery stays owed (never posted
        // unsealed, which the agent would take as from an unverified sender), and goes sealed at the next try.
        CrashScenario(name: "a seal failing at the post", sessions: ["Asker"]) { run, sessions in
            let card = try await run.file(sessions[0], answer: .text)
            run.sealFails.value = 1
            await run.act("errand.answer", card: card, text: "Ship it on Monday")
        },
        // Round five, item 3: a hold derived by two servers in turn, each one's distrust call on its way when the next
        // replaces it, then a host restart while both are still on their way: neither reaches the vault the host started
        // over with, and errands start again from nothing.
        CrashScenario(name: "two overlapping distrusts", sessions: ["Asker"]) { run, sessions in
            let asker = sessions[0]
            let first = try await run.file(asker)
            run.snapshotKeep()
            await run.act("errand.answer", card: first, choice: 0)
            run.putBackOlderKeep()
            run.distrustGate.value = DispatchSemaphore(value: 0)
            await run.restartNow()
            await run.restartNow(drain: false)
            run.require(run.queue.sync { !run.server.errands.trusted }, "held after the second restart")
            await run.hostRestart()
            run.require(run.distrustsTaken.value.isEmpty, "no distrust reached a vault: \(run.distrustsTaken.value)")
            run.require((try? run.memory.client.errands().distrusted) == nil, "the vault the host started over with isn't held")
            let again = try await run.file(asker)
            await run.act("errand.decline", card: again)
        },
    ]

    /// The smallest: one card filed and answered, stopped twice (at each boundary, then in the recovery).
    static let oneAnswer = CrashScenario(name: "one answer, stopped twice", sessions: ["Asker"]) { run, sessions in
        let card = try await run.file(sessions[0])
        await run.act("errand.answer", card: card, choice: 0)
    }

    /// The harness's own check (round five's finding 4): a run whose planned stop never comes still reports what it
    /// broke. A scenario that breaks a property in every run with a stop planned, at an occurrence no run reaches: the
    /// failures of all three attempts are kept and the stop is counted unreached, not fired.
    @Test(.enabled(if: walk, "the exhaustive walk: VS_ERRAND_CRASH_WALK=1 (the v2 nightly)"))
    func anUnreachedStopKeepsItsViolations() async throws {
        let planted = CrashScenario(name: "a planted failure", sessions: ["Asker"]) { run, sessions in
            _ = try await run.file(sessions[0])
            run.require(run.server.plan.stopAt == nil, "planted failure")
        }
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session(label: "Asker")
        let never = CrashBoundary(step: ErrandSteps.Step.keepLanded.rawValue, n: 99)
        let results = try await ErrandCrashHarness.explore(planted, world: world, sessions: [asker],
                                                           scratch: world.host.folder.appendingPathComponent("crash", isDirectory: true), only: [never])
        let kept = results.violations[never.description] ?? []
        #expect(kept.filter { $0.contains("planted failure") }.count == 3, "every attempt's failure kept: \(kept)")
        #expect(results.unreached == [never.description])
        #expect(results.fired == 0)
        #expect(results.violations["none"]?.isEmpty == true, "the run without a stop plants nothing: \(results.violations["none"] ?? [])")
    }

    /// The exhaustive walk (every boundary of every scenario, stopped once and twice, and the unreached stop's check):
    /// about half an hour on a Mac, so it runs only when asked: `VS_ERRAND_CRASH_WALK=1`, which the v2 nightly sets and
    /// `scripts/ci/server-check.sh --errand-walk` passes on. Every run of the suite keeps `aShortWalk`, the harness's smoke.
    /// Before `ErrandGate.reviewed` is flipped, the walk has run green on both platforms.
    static let walk = ProcessInfo.processInfo.environment["VS_ERRAND_CRASH_WALK"] == "1"

    /// The smoke: the smallest scenario stopped at three of its boundaries (the keep's commit point, the turn that takes
    /// its result, the record's append, torn both ways too), with the walk's checks after each run; every stop fires.
    /// The whole walk of even the shortest scenario took 400 s in a loaded full run on this Mac.
    @Test func aShortWalk() async throws {
        let stops = [ErrandSteps.Step.keepVault, .keepLanded, .recordAppend].map { CrashBoundary(step: $0.rawValue, n: 1) }
        let results = try await explore(Self.oneAnswer, twice: false, only: stops)
        #expect(results.unreached.isEmpty, "every stop reached: \(results.unreached)")
        #expect(results.fired == stops.count + 2, "each stop and the record append's two tears fired: \(results.fired)")
    }

    @Test(.enabled(if: walk, "the exhaustive walk: VS_ERRAND_CRASH_WALK=1 (the v2 nightly)"),
          arguments: [oneAnswer, scenarios.first { $0.name == "a stop during a hold" }!])
    func stoppedTwice(_ scenario: CrashScenario) async throws {
        try await explore(scenario, twice: true)
    }

    @Test(.enabled(if: walk, "the exhaustive walk: VS_ERRAND_CRASH_WALK=1 (the v2 nightly)"), arguments: scenarios)
    func everyBoundary(_ scenario: CrashScenario) async throws {
        try await explore(scenario, twice: false)
    }

    @discardableResult
    private func explore(_ scenario: CrashScenario, twice: Bool, only: [CrashBoundary]? = nil) async throws -> ErrandCrashHarness.Results {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        var sessions: [HostSession] = []
        for wanted in scenario.sessions {
            let cwd = wanted.folder.map { world.host.folder.appendingPathComponent($0, isDirectory: true) }
            if let cwd { try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true) }
            sessions.append(try await world.session(label: wanted.label, cwd: cwd?.path))
        }
        let results = try await ErrandCrashHarness.explore(scenario, world: world, sessions: sessions,
                                                           scratch: world.host.folder.appendingPathComponent("crash", isDirectory: true), twice: twice, only: only)
        let failed = results.violations.filter { !$0.value.isEmpty }.sorted { $0.key < $1.key }
        let said = failed.map { "  stopped at \($0.key):\n" + $0.value.map { "    \($0)" }.joined(separator: "\n") }.joined(separator: "\n")
        // The run count is said either way (the lead's bar: zero red across every boundary, with the count), with how many
        // planned stops fired (a first stop that never fired is a violation of its run; a second one may not come).
        print("crash harness: \(scenario.name): \(results.violations.count) boundaries, \(results.fired) first stops fired"
              + (results.unreached.isEmpty ? "" : ", \(results.unreached.count) never reached in three runs (\(results.unreached.joined(separator: ", ")))")
              + (twice ? ", \(results.firedTwice) of \(results.eligibleTwice) planned second stops fired" : "") + ", \(failed.count) broke a property")
        #expect(failed.isEmpty, "\(scenario.name): \(failed.count) of \(results.violations.count) runs broke a property:\n\(said)")
        return results
    }
}
