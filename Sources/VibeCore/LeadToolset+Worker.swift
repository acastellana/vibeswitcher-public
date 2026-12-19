import Foundation

extension LeadToolset {
    // MARK: Worker and verifier

    /// False when no lead is running to tell (it ended; a new one reads the board when it starts).
    func tellLead(_ text: String, about: String) throws -> Bool {
        // On the board first: the lead's status lists it even if the message never reaches the lead.
        let report = LeadReport(about: about, text: text)
        try store.update { board in
            board.reports = ((board.reports ?? []) + [report]).suffix(LeadBoard.keptReports)
        }
        // Only the session holding the lead's role now: a replaced lead runs on, without it (see `LeadHandover`).
        let holder = vault.current(.lead, root: root, task: nil)?.session
        guard let lead = LeadHandover.current(store.load(), holder: holder, isRunning: runtime.isRunning) else { return false }
        _ = try runtime.steer(.agent(lead), from: .system(about), text: text, clearDraft: false)
        // Status lists it all the same (nothing is left out on a record a session can write), saying it's a repeat.
        try? store.update { board in
            guard let index = board.reports?.lastIndex(of: report) else { return }
            board.reports?[index].messaged = true
        }
        return true
    }

    private static let noLead = " (There's no lead running right now; it's on the board, and the next lead picks it up.)"

    /// The report a worker gives at its task's time budget (see `LeadBudget`): not done, for the lead to decide on.
    static let overBudgetStatus = "over_budget"

    /// report(), the call kept on the board while it runs (`LeadReportCall`: the witness and auto_advance say nothing
    /// of its worker's stop meanwhile, its client having put a long call in the background), its refusal kept
    /// (`LeadTask.reportRefused`), and a report that goes through clears both and the stop's nudge (`LeadStopNudge`):
    /// a later stop is a first one again. A team member's report is its part's, kept on no task.
    func reporting(_ arguments: [String: Any]) throws -> MCPToolResult {
        guard memberSeat() == nil, let slug = try? taskSlug(arguments) else { return try report(arguments) }
        let start = Date().timeIntervalSince1970
        let call = LeadReportCall(at: start, pid: getpid(),
                                  until: start + LeadDoneCheck.callTimeout(limit: doneCheckLimit ?? workflow.doneCheckTimeout))
        try? store.update { board in
            guard let index = board.taskIndex(slug) else { return }
            board.tasks[index].reportCall = call
        }
        var refusal: LeadReportRefusal?
        defer {
            try? store.update { board in
                guard let index = board.taskIndex(slug) else { return }
                if board.tasks[index].reportCall == call { board.tasks[index].reportCall = nil }
                if let refusal {
                    board.tasks[index].reportRefused = refusal
                } else {
                    board.tasks[index].reportRefused = nil
                    board.tasks[index].stopNudge = nil
                }
            }
        }
        do {
            return try report(arguments)
        } catch {
            // Masked as it's kept, before the clip can cut a secret short of its shape: the text (a failed pre-done check's
            // ends with its output) goes on to board.json, the witness's word to the lead and the worker's nudge.
            let text = Redaction.secrets(in: (error as? Problem)?.text ?? "\(error)")
            refusal = LeadReportRefusal(at: Date().timeIntervalSince1970, text: Self.clip(text, 600))
            throw error
        }
    }

    func report(_ arguments: [String: Any]) throws -> MCPToolResult {
        // A team member's report is its part's (`memberReport`), never the task's.
        if let seat = memberSeat() { return try memberReport(seat, arguments) }
        let reportedAt = Date().timeIntervalSince1970
        let slug = try taskSlug(arguments)
        try refusePartDone(slug, arguments)
        let summary = try text(arguments, "summary", missing: "Say what changed and how you checked it, or what blocks you.")
        let kind = (arguments["status"] as? String)?.trimmingCharacters(in: .whitespaces).lowercased()
        let overBudget = kind == Self.overBudgetStatus
        if overBudget { return try reportOverBudget(slug, summary) }
        let done = kind != "blocked"
        // A team task's integrator: its done counts once every part is taken (`checkPartsTaken`).
        if done { try checkPartsTaken(slug) }
        // Before anything is recorded: a done that doesn't show how each check was checked doesn't count as one.
        var evidence = done ? try Self.doneEvidence(arguments, acceptance: store.load().task(slug)?.contract.acceptance ?? [], base: workflow.base) : nil
        if done { try checkLoadProof(slug, arguments) }
        // Last of the refusals, being the slow one: the pre-done check (`LeadDoneCheck`). A failure refuses the report.
        let checked = done ? try doneCheck(slug) : nil
        // Its screenshots as copies kept in .vibeswitcher, so board(task), the verifier and the lead still open them
        // once the worktree (where sandbox shots are) is cleaned up. Relative paths are the worktree's.
        if let given = evidence {
            let shots = given.checks.flatMap { $0.screenshots ?? [] }
            let worktree = Worktrees.path(root: root, slug: slug)
            let kept = try keptImages(shots, as: "\(KeptImages.evidence)/\(slug)/\(UUID().uuidString)",
                                      relativeTo: worktree, confinedTo: [worktree, sessionTempRoot.path], not: "Not reported (evidence screenshots)")
            var next = kept.makeIterator()
            evidence?.checks = given.checks.map { check in
                var check = check
                check.screenshots = check.screenshots?.compactMap { _ in next.next() }
                return check
            }
        }
        // A report on the commit the last verdict covers (an answer, a note, a repeated "done") leaves that verdict
        // standing: only a new commit, or the lead's own audit, needs a new one.
        let head = branchHead(Worktrees.branch(slug))
        let standing = vault.verdict(root: root, task: slug).flatMap { $0.commit == head ? $0 : nil }
        if standing == nil { try vault.clearVerdict(root: root, task: slug) }
        // Where merge reads the worker's "done" for a task with no audit: the board's copy is anyone's to write.
        let recorded = Result { try vault.reportDone(root: root, task: slug, commit: done ? head : nil, evidence: evidence) }
        // A pass that left Important findings open still isn't mergeable.
        let hold = standing == nil ? Hold() : self.hold(slug, vault.audits(root: root, task: slug), head: head)
        let blocking = hold.findings
        // Why it's audited; with neither that nor a standing verdict, the merge's own test run is its check.
        let reviewed = standing == nil && done ? reviewNeeded(slug, commit: head) : nil
        // A small audit task's first round: auto_advance takes it as review none (`LeadSmallTask`; the drop is the
        // lead's tool server's, which the vault takes a review level from), so it isn't said to need an audit.
        let small = reviewed != nil && advances(slug) ? smallTaskQualifies(slug, head: head) : nil
        let needed = small == nil ? reviewed : nil
        // A verdict the lead settled as an exception stands too: a repeated done doesn't undo that.
        let settled = standing.flatMap { verdict in store.load().task(slug).flatMap { acceptedException($0, verdict) } } != nil
        try store.update { board in
            guard let index = board.taskIndex(slug) else { return }
            // Kept, folded, abandoned or reverted by the lead: a late report doesn't change that.
            if ![.kept, .folded, .abandoned, .reverted].contains(board.tasks[index].status) {
                board.tasks[index].status = !done ? .blocked : standing.map { ($0.passes || settled) && blocking.isEmpty ? .review : .failed } ?? .review
            }
            if let standing {
                if board.tasks[index].evidence?.commit != standing.commit {
                    // The version its verifiers judged, as submit_audit recorded it with their brief (the vault
                    // keeps none): the merge gate goes by it.
                    board.tasks[index].evidence = LeadEvidence(completion: standing.completion, integrity: standing.integrity,
                                                               summary: standing.summary, commit: standing.commit,
                                                               contract: board.tasks[index].auditBrief.map(Self.judgedVersion), at: standing.at)
                }
            } else {
                // Kept to show what was audited, for an older commit; merge goes by the vault, which has none now.
                if let earlier = board.tasks[index].evidence, earlier.commit != nil, earlier.commit != head {
                    board.tasks[index].outdatedEvidence = earlier
                }
                board.tasks[index].evidence = nil
            }
            if done { board.tasks[index].report = summary }
            // Kept from an earlier done when this one doesn't say it (a done again after findings, say).
            if done, let introduced = evidence?.introducedBy { board.tasks[index].introducedBy = introduced }
            // A done on a new commit: an audit started next waited from now (`LeadWaits`).
            if done, standing == nil { board.tasks[index].noteWaits { $0.reportedDone(at: Date().timeIntervalSince1970) } }
            board.tasks[index].auditNeeded = needed
            board.tasks[index].blocker = done ? nil : (summary.isEmpty ? "The worker is blocked." : summary)
            board.tasks[index].hold = nil
        }
        // Done: its clones' build slots go back for the next worker's builds (`BuildSlots`); a build after an audit's
        // findings takes a free one again through `--run`.
        if done { for worktree in taskWorktrees(slug) { BuildSlots.release(worktree: worktree) } }
        // A Codex done report supersedes earlier instructions from its own lead, including stale merge
        // output queued before the worker was restarted. Claude's hook delivery stays as it is. Messages
        // from other senders, or sent after this report began, still wait for their delivery.
        if done, store.load().task(slug)?.runningAgent == .codex, let agent = runtime.currentAgent() {
            try exclusively("deliver-\(slug)") {
                for message in SteerInbox.pending(tty: agent.tty) where message.agentPid == agent.pid
                    && message.from == .lead("lead of \(project)") && message.at < reportedAt {
                    SteerInbox.withdraw(id: message.id, tty: agent.tty)
                }
            }
        }
        let stands = standing.map { verdict in
            "No new commit since its audit at \(verdict.commit.prefix(8)), which "
                + (verdict.passes ? "passed: that verdict stands" : "didn't pass (\(verdict.completion.rawValue), \(verdict.integrity.rawValue)): that verdict stands")
                + (!done ? "." : !verdict.passes ? "; audit(\(slug)) to have it checked again."
                    : blocking.isEmpty ? (store.load().task(slug).flatMap(Self.staleVerdict).map { ", but it \($0.text): audit(\(slug)) again for a verdict on v\($0.current), or merge(\(slug), accept_stale_verdict: \"why\")." }
                        ?? ". merge(\(slug)) when you're ready.")
                    : ", with Important findings open (\(blocking.map { "\(slug):\($0.id)" }.joined(separator: ", "))\(hold.why.isEmpty ? "" : "; \(hold.why)")) that merge refuses: dismiss_finding them, or have the worker fix them and commit, then audit(\(slug)).")
        }
        // No audit asked for: the merge's own test run is the check.
        let unaudited = standing == nil && needed == nil
        var next: String?
        if let small, case .success = recorded {
            next = "Its review is audit, but it's a small task (\(small) min of work, under small_task_min \(workflow.smallTaskMin)) on its first round, "
                + "touching no sensitive or strict path and not flagged by the risk check: auto_advance takes it as review none this round, "
                + "so the risk check, the audit sample and the merge's full test run are its checks."
        } else if let needed {
            next = needed + " Run audit(\(slug)); only the verifier's report counts."
        } else if unaudited, case .failure(let error) = recorded {
            next = "Its done couldn't be recorded in the vault (\(error)), so merge can't take it without an audit: run audit(\(slug))."
        } else if unaudited {
            next = "Its review is none: merge(\(slug)) runs the full test suite on it and merges it when it passes; no audit."
        }
        // VibeSwitcher's own next step, when it takes it (see `LeadAdvance`): the lead needn't.
        var auto = ""
        if done, advances(slug) {
            if let standing {
                if standing.passes && blocking.isEmpty {
                    auto = " " + (store.load().task(slug).flatMap(Self.staleVerdict) == nil ? LeadAdvance.mergesItself : LeadAdvance.reauditsItself)
                }
            } else if needed == nil, case .success = recorded {
                auto = " " + LeadAdvance.mergesItself
            } else {
                auto = " " + LeadAdvance.auditsItself
            }
        }
        let text = done
            ? "The worker on \(slug) says it's done: \(summary)\n" + (checked.map { $0 + "\n" } ?? "")
                + (stands ?? next ?? "Run audit(\(slug)); only the verifier's report counts.") + auto
            : "The worker on \(slug) is blocked: \(summary)" + (stands.map { "\n\($0)" } ?? "")
        let told = try tellLead(text, about: "worker \(slug)")
        let kept = standing.map { " Your branch is still at \($0.commit.prefix(8)), the commit its audit covers, so that verdict stands." } ?? ""
        let reply = done
            ? (standing == nil ? (unaudited ? "Reported. The lead's merge runs the full test suite on your branch; stay available in case it fails."
                                                          : "Reported. A verifier will check your branch; stay available for fixes.") : "Reported." + kept)
            : "Reported. The lead will get back to you." + kept
        return MCPToolResult(text: reply + (checked.map { " " + $0 } ?? "") + (told ? "" : Self.noLead))
    }

    /// Runs the pre-done check of `slug`'s done report (`LeadDoneCheck`) in its worktree, holding a test and build slot
    /// (`heavyLock`) for at most done_check_min (`doneCheckLimit` in tests), on a scratch home, as merge runs its tests.
    /// Throws the refusal, with the end of its output, when it fails; returns what the report and the lead are told of
    /// it otherwise (it passed, or didn't decide: it ran too long or couldn't start, and the report goes through); nil
    /// when none ran (none set, or a done again on the commit an earlier done reported, which ran it then).
    /// A Codex worker's runs inside Codex's sandbox, as its own commands do (`LeadDoneCheck.sandboxed`).
    func doneCheck(_ slug: String) throws -> String? {
        let workflow = self.workflow
        guard let task = store.load().task(slug), let head = branchHead(Worktrees.branch(slug)) else { return nil }
        if (try? vault.unaudited(root: root, task: slug))?.reported == head { return nil }
        // Verify workflow.md's pre-done check rails and per-task done_check against the vault (read-only: workers
        // cannot call setGuardedSettings) so a worker editing workflow.md or board.json cannot inject a command.
        let recorded: [String: String]?
        do { recorded = try vault.guardedSettings(root: root) } catch {
            throw Problem(text: "Not reported: the session host couldn't verify the project's pre-done check settings (\(error)).")
        }
        let checkTask = (task.doneCheck ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !checkTask.isEmpty, checkTask.lowercased() != LeadDoneCheck.off {
            guard recorded?["done_check:\(slug)"] == LeadVault.hash(checkTask) else {
                throw Problem(text: "Not reported: \(slug)'s done_check in board.json wasn't sealed by the lead, so the pre-done check didn't run. Tell the lead to set it with update_task.")
            }
        }
        for key in ["done_check_command", "test_command", "done_check_min"] {
            let nowVal = LeadVault.guardedValue(key, in: workflow)
            let defaultVal = LeadVault.guardedValue(key, in: LeadWorkflow())
            if let expected = recorded?[key] {
                guard expected == LeadVault.hash(nowVal) else {
                    throw Problem(text: "Not reported: workflow.md's \(key) changed outside configure, so the pre-done check didn't run. Tell the lead to set it with configure.")
                }
            } else if nowVal != defaultVal {
                throw Problem(text: "Not reported: workflow.md's \(key) isn't sealed by the lead yet, so the pre-done check didn't run. Tell the lead to set it with configure.")
            }
        }
        let worktree = Worktrees.path(root: root, slug: slug)
        let lints = LeadPrompts.Policy.lintTests(in: worktree)
        var suites: [String] = []
        if (task.doneCheck ?? "").isEmpty, (workflow.doneCheckCommand ?? "").isEmpty, !lints.isEmpty {
            let changed = Git.run(["diff", "--name-only", "--diff-filter=d", "\(workflow.base)...\(head)"], in: root).output
                .split(whereSeparator: \.isNewline).map(String.init)
            let tests = Git.run(["ls-tree", "-r", "--name-only", head, "--", "Tests"], in: root).output.split(whereSeparator: \.isNewline).map(String.init)
            var sources: [String: String] = [:]
            for path in changed where path.hasPrefix("Tests/") && path.hasSuffix(".swift") {
                let shown = Git.run(["show", "\(head):\(path)"], in: root)
                if shown.ok { sources[path] = shown.output }
            }
            suites = LeadDoneCheck.suites(changed: changed, testFiles: tests, sources: sources)
        }
        guard let (command, source) = LeadDoneCheck.command(task: task.doneCheck, workflow: workflow.doneCheckCommand, test: workflow.testCommand,
                                                              lints: lints, suites: suites) else { return nil }
        let limit = doneCheckLimit ?? workflow.doneCheckTimeout
        let undecided = { (why: String) in LeadDoneCheck.undecidedNote(command: command, why: why) }
        // Its own, per call: a report again while one runs (a client that gave up on the first) doesn't share it.
        let home = vault.scratch(root: root, "done-check-\(slug)-\(UUID().uuidString.prefix(8))-home")
        var run = command
        if task.runningAgent == .codex {
            let inside = alreadySandboxed()
            let codex = LeadLaunch.withoutCodexFlags(runtime.codexCommand(root: root)).split(whereSeparator: \.isWhitespace).first.map(String.init) ?? "codex"
            if !inside, let missing = runtime.preflight(command: codex) { return undecided("it couldn't start in Codex's sandbox: \(missing.description)") }
            run = LeadDoneCheck.sandboxed(command, codex: codex, writable: LeadLaunch.codexWritableRoots(cwd: worktree, slug: slug, temporary: home.path, root: root),
                                          alreadySandboxed: inside)
        }
        // No branch run to mark (`markBranchRun`, the lead's): it runs during its worker's own tool call, its session
        // live, so the team isn't quiet and nothing it writes is sealed as the user's (`ConfigSeal`).
        try? FileManager.default.removeItem(at: home)
        do { try vault.ensurePrivate(home) } catch { return undecided("it couldn't start: its scratch home couldn't be made (\(error))") }
        defer { try? FileManager.default.removeItem(at: home) }
        let stopped = BranchRun.with(policy: vault.sandboxPolicy(workflow, root: root, home: BranchRun.accountHome)) {
            Worktrees.runChecks(setup: nil, test: run, in: worktree, home: home.path, timeout: limit, lock: heavyLock(workflow),
                                as: "the pre-done check of \(slug)", place: worktree).stopped
        }
        // What's recorded is the commit checked: one committed while it ran wasn't.
        if let now = branchHead(Worktrees.branch(slug)), now != head {
            throw Problem(text: "Not reported: your branch moved from \(head.prefix(8)) to \(now.prefix(8)) while the pre-done check ran, so it didn't check what you'd report. Report done again.")
        }
        switch LeadDoneCheck.outcome(stopped, limit: limit) {
        case .passed: return "Its pre-done check passed (`\(command)`)."
        case .cancelled: throw Problem(text: "Not reported: the pre-done check was cancelled with the call, and nothing was recorded. Report done again.")
        case .failed(let output): throw Problem(text: LeadDoneCheck.refusal(command: command, source: source, output: output))
        case .undecided(let why): return undecided(why)
        }
    }

    /// report(status: over_budget): like blocked, it's no done (merge and audit don't take it), and it waits on the
    /// lead's decision: extend the budget, re-plan or abandon. Kept on the task as its over-budget state.
    private func reportOverBudget(_ slug: String, _ summary: String) throws -> MCPToolResult {
        // A done recorded earlier for this task goes: what merge reads for a review none task is the latest word.
        let head = branchHead(Worktrees.branch(slug))
        let standing = vault.verdict(root: root, task: slug).flatMap { $0.commit == head ? $0 : nil }
        if standing == nil { try vault.clearVerdict(root: root, task: slug) }
        _ = try? vault.reportDone(root: root, task: slug, commit: nil, evidence: nil)
        let workflow = self.workflow
        let task = try store.update { board -> LeadTask? in
            guard let index = board.taskIndex(slug) else { return nil }
            if ![.kept, .folded, .abandoned, .done, .reverted].contains(board.tasks[index].status) { board.tasks[index].status = .blocked }
            // One that reports it before it's told (it judged the time itself) is over its budget all the same.
            var over = board.tasks[index].overBudget
                ?? LeadOverBudget(minutes: LeadBudget.minutes(board.tasks[index], default: workflow.taskBudgetMinutes) ?? 0)
            over.report = summary
            board.tasks[index].overBudget = over
            if standing == nil, let earlier = board.tasks[index].evidence {
                if earlier.commit != nil, earlier.commit != head { board.tasks[index].outdatedEvidence = earlier }
                board.tasks[index].evidence = nil
            }
            board.tasks[index].auditNeeded = nil
            board.tasks[index].blocker = "Over its time budget: " + summary
            board.tasks[index].hold = nil
            return board.tasks[index]
        }
        let over = task?.overBudget
        let budget = over.map { $0.minutes > 0 ? "its \($0.minutes) min time budget" : "its time budget" } ?? "its time budget"
        let text = "The worker on \(slug) is over \(budget) (\(LeadBudget.text(task?.worked ?? 0)) worked): \(summary)\n"
            + "Decide: extend it (update_task(\(slug), budget_min: more), then message it to go on), re-plan (update_task, then message it), "
            + "or abandon it. It's not a done report: merge and audit don't take it."
        let told = try tellLead(text, about: "worker \(slug)")
        return MCPToolResult(text: "Reported over budget. Wait for the lead's decision: it extends the budget, re-plans or abandons the task." + (told ? "" : Self.noLead))
    }

    func askLead(_ arguments: [String: Any]) throws -> MCPToolResult {
        let slug = try taskSlug(arguments)
        let question = try text(arguments, "question", missing: "Ask something.")
        let asker = askerText(slug)
        // A member's own grant (<slug>--<name>) names it: the vault seals a worker's line only about the task it holds.
        let about = memberSeat() != nil ? (taskID ?? slug) : slug
        guard try tellLead("\(asker.who) asks: \(question)\nAnswer with message(\(slug), …)\(asker.answer).", about: "worker \(about)") else {
            throw Problem(text: "There's no lead running to ask. Decide what you can within your contract, or report blocked.")
        }
        // Waiting on the answer isn't a stall (see `LeadStall`); the lead's next message answers it.
        try store.update { board in
            guard let index = board.taskIndex(slug) else { return }
            board.tasks[index].leadQuestionAt = Date().timeIntervalSince1970
        }
        return MCPToolResult(text: "Asked the lead. Keep working; the answer arrives as a message.")
    }

    func progress(_ arguments: [String: Any]) throws -> MCPToolResult {
        let slug = try taskSlug(arguments)
        let text = try self.text(arguments, "text", missing: "Say what's done or under way.")
        // One line (several are joined), short enough for the lane; the board keeps the latest ones.
        let line = (memberSeat().map { "\($0.member.name): " } ?? "") + text.split(whereSeparator: \.isNewline).joined(separator: " ")
        let checkpoint = LeadCheckpoint(text: line.count > 300 ? String(line.prefix(300)) + "…" : line)
        let estimate = try Self.estimateArgument(arguments, by: .worker)
        let hadOne = try store.update { board -> Bool in
            guard let index = board.taskIndex(slug) else { return true }
            board.tasks[index].checkpoints = ((board.tasks[index].checkpoints ?? []) + [checkpoint]).suffix(LeadTask.keptCheckpoints)
            let had = board.tasks[index].estimates?.isEmpty == false
            if let estimate { board.tasks[index].add(estimate) }
            return had
        }
        // The lead plans by the worker's estimate: asked for while the task has none.
        if estimate == nil, !hadOne {
            return MCPToolResult(text: "Noted on your task's lane. Give your estimate with your next progress: likely_min and worst_min, minutes to done from now (the lead plans by them). Keep going.")
        }
        return MCPToolResult(text: estimate.map { "Noted on your task's lane, with your estimate (\($0.likelyMin) min likely, \($0.worstMin) at worst). Keep going." }
                             ?? "Noted on your task's lane. Keep going.")
    }

    /// answer_findings' answers, as its schema tells the worker.
    static let answersShape = "One object per finding: {id, answer, reason}. id: the finding's id as the lead sent it (F2). "
        + "answer: fixed (the fix is committed on your branch) or disagree. reason: for disagree, why it isn't a problem that "
        + "blocks the merge (why the failure it describes can't happen, or what allows it), which the re-audit weighs; for "
        + "fixed, what the fix was (optional)."

    /// A worker's answers to its task's open findings: each one fixed (committed since the audit that left it open) or
    /// disagreed with, with a reason. Kept on the task for the lead (board) and the next audit; refused whole when an id
    /// isn't an open finding, a disagreement has no reason, or nothing is committed since the audit for a fix.
    func answerFindings(_ arguments: [String: Any]) throws -> MCPToolResult {
        try refuseMember("answer_findings")
        let slug = try taskSlug(arguments)
        var value = arguments["answers"]
        if let text = value as? String { value = try? JSONSerialization.jsonObject(with: Data(text.utf8)) }
        guard let list = value as? [Any], !list.isEmpty else { throw Problem(text: "answers is a list of objects: \(Self.answersShape)") }
        let ledger = vault.audits(root: root, task: slug) ?? store.load().task(slug)?.audits
        guard let ledger, !ledger.findings.isEmpty else { throw Problem(text: "Your task has no audit findings to answer. Nothing was recorded.") }
        let head = branchHead(Worktrees.branch(slug))
        var answers: [LeadFindingAnswer] = []
        for (index, item) in list.enumerated() {
            guard let object = item as? [String: Any] else { throw Problem(text: "Answer \(index + 1) isn't an object: \(Self.answersShape)") }
            let word = { (key: String) in (object[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
            guard let finding = ledger.finding(word("id")) else {
                throw Problem(text: "Answer \(index + 1): \(word("id").isEmpty ? "give the finding's id" : "no finding \(word("id"))") (your task's are \(ledger.findings.map(\.id).joined(separator: ", "))). Nothing was recorded.")
            }
            guard finding.isLive else {
                throw Problem(text: "\(finding.label) is \(finding.status.rawValue) already; answer the open ones (\(ledger.findings.filter(\.isLive).map(\.id).joined(separator: ", "))). Nothing was recorded.")
            }
            guard answers.allSatisfy({ !finding.named($0.id) }) else { throw Problem(text: "\(finding.id) is answered twice; answer it once. Nothing was recorded.") }
            guard let kind = LeadFindingAnswer.Kind(rawValue: word("answer").lowercased()) else {
                throw Problem(text: "\(finding.id): answer is fixed or disagree, not \(word("answer").isEmpty ? "missing" : word("answer")). Nothing was recorded.")
            }
            let reason = word("reason")
            if kind == .disagree, reason.isEmpty {
                throw Problem(text: "\(finding.id): say why you disagree (reason), so the re-audit can weigh it. Nothing was recorded.")
            }
            if kind == .fixed, head == nil || head == ledger.commit {
                throw Problem(text: "\(finding.id): nothing is committed on your branch since the audit at \(ledger.commit?.prefix(8) ?? "its commit"); commit the fix first, then answer. Nothing was recorded.")
            }
            answers.append(LeadFindingAnswer(id: finding.id, kind: kind, reason: reason, commit: head, round: ledger.rounds))
        }
        try store.update { board in
            guard let index = board.taskIndex(slug) else { return }
            let answered = Set(answers.map(\.id))
            board.tasks[index].answers = (board.tasks[index].answers ?? []).filter { !answered.contains($0.id) } + answers
        }
        let said = answers.map { "\(slug):\($0.id) \($0.text)" }.joined(separator: "; ")
        try? store.appendProgress("The worker on \(slug) answered findings: \(Self.clip(said, 500))")
        let told = try tellLead("The worker on \(slug) answered findings: \(said)\nThe re-audit judges these answers (audit(\(slug)) once it reports done); dismiss_finding one you accept yourself.",
                                about: "worker \(slug)")
        let current = store.load().task(slug)?.currentAnswers(ledger) ?? [:]
        let open = hold(slug, ledger).findings.filter { current[$0.id.uppercased()] == nil }
        return MCPToolResult(text: "Answered \(answers.map(\.id).joined(separator: ", ")); the lead sees them in board(\(slug)) and the re-audit judges them."
                             + (open.isEmpty ? "" : " Still unanswered Important findings: \(open.map(\.id).joined(separator: ", ")).")
                             + " When everything is committed, report done." + (told ? "" : Self.noLead))
    }

    func submitAudit(_ arguments: [String: Any], by member: LeadVault.Member) throws -> MCPToolResult {
        // Only from the verifier VibeSwitcher's lead started last for its task, about the commit it was started on:
        // the session host records it from this server's session, whatever it says.
        guard member.role == .verifier, let slug = member.task else {
            throw Problem(text: "Only the verifier VibeSwitcher started on a task can give its verdict.")
        }
        _ = try taskSlug(arguments)
        guard let completion = (arguments["completion"] as? String).flatMap(LeadEvidence.Completion.init(rawValue:)),
              let integrity = (arguments["integrity"] as? String).flatMap(LeadEvidence.Integrity.init(rawValue:)) else {
            throw Problem(text: "completion must be complete, incomplete or blocked; integrity clean, suspect or violation.")
        }
        let summary = arguments["summary"] as? String ?? ""
        let tests = try (arguments["tests"] as? String).map { said in
            guard let tests = LeadVault.TestRun(rawValue: said.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: " ", with: "_")) else {
                throw Problem(text: "tests must be passed, failed or not_run.")
            }
            return tests
        }
        let stated = try Self.contractVersionArgument(arguments["contract_version"])
        let outside = try Self.outsideBoundariesArgument(arguments["outside_boundaries"], integrity: integrity)
        let (reports, demoted) = try Self.parsedFindings(arguments["findings"])
        let rules = try Self.rulesArgument(arguments["rules"])
        let demotedText = demoted.isEmpty ? "" : " Recorded as Nit\(demoted.count == 1 ? "" : "s"), having no failure_scenario: \(demoted.joined(separator: ", ")) (Important needs one)."
        // A call again after one whose answer was lost (the host recorded it, its reply came after the call gave up on
        // a loaded Mac): the host refuses a second verdict, and the ledger already holds this one's findings, so the
        // follow-up runs on what was recorded, unchecked again.
        let alreadyIn = recordedSubmission(slug, by: member)
        // Checked here first against what a re-audit covers (the vault has no git; see reauditScope), then by the vault.
        let earlier = vault.audits(root: root, task: slug) ?? LeadAuditLedger()
        if alreadyIn == nil, let audited = member.auditing {
            var trial = earlier
            do {
                let followup = store.load().task(slug)?.claudeReaudit
                let changed: Set<String>?
                if let followup, followup.session == member.session {
                    let diff = Self.changedFiles("\(followup.base)...\(audited)", root: root)
                    guard diff.ok else { throw Problem(text: "Cannot read the pinned post-merge audit diff: \(diff.error)") }
                    changed = Set(diff.output.split(whereSeparator: \.isNewline).map(String.init))
                } else {
                    changed = earlier.commit.flatMap { reauditFiles(since: $0, head: audited) }
                }
                try trial.record(reports, commit: audited, passes: completion == .complete && integrity == .clean, changed: changed, rules: rules)
            } catch { throw Problem(text: "Not recorded: \(error) Nothing was recorded; call submit_audit again.") }
        }
        // Before the vault has its verdict: the merge gate and auto_advance read the version judged from here until
        // the board's copy of the verdict is written below (a submit the vault then refuses leaves it as old or
        // older, which only holds a merge back).
        // The version it judged: what it says, never past the newest it was sent (one sent as it submitted may
        // not have reached it); its brief's when it doesn't say; with several finders, the oldest any of them judged.
        try? store.update { board in
            guard let index = board.taskIndex(slug), var brief = board.tasks[index].auditBrief, board.tasks[index].evidence == nil,
                  // One of this audit's verifiers: an earlier audit's, still running, is refused by the vault below.
                  let session = member.session, board.tasks[index].verifier == session || board.tasks[index].panel?.sessions.contains(session) == true else { return }
            let said = min(stated ?? brief.briefed ?? brief.version, brief.version)
            brief.judged = min(brief.judged ?? said, said)
            board.tasks[index].auditBrief = brief
        }
        let submission: LeadVault.Submission
        if let alreadyIn {
            submission = alreadyIn
        } else {
            do { submission = try vault.submit(root: root, completion: completion, integrity: integrity, summary: summary, findings: reports, tests: tests, outsideBoundaries: outside, rules: rules) } catch {
                // This call's answer lost the same way: the vault may have it all the same.
                guard let recorded = recordedSubmission(slug, by: member) else { throw Problem(text: "\(error)") }
                submission = recorded
            }
        }
        // The host ends this session once the follow-up below is over, however it ends (a board write or the tell
        // that throws too), or at its hard bound from the vault's record if this never reaches it (see
        // `HostServer.endSubmitted`). An older host that doesn't know the request ends it on its own clock.
        defer { try? vault.submitAnswered() }
        #if DEBUG
        Self.holdSubmitFollowUp()
        #endif
        let finder = member.finder?.index
        guard let verdict = submission.verdict else {
            // One of several finders: its ballot is in, and the vote waits for the others'.
            try store.update { board in
                guard let index = board.taskIndex(slug), let finder, let panel = board.tasks[index].panel, !panel.reported.contains(finder) else { return }
                board.tasks[index].panel?.reported = (panel.reported + [finder]).sorted()
            }
            try? store.appendProgress("Audit of \(slug): finder \(finder ?? 0) of \(submission.of) submitted (\(completion.rawValue), \(integrity.rawValue), \(reports.count) finding\(reports.count == 1 ? "" : "s"))")
            return MCPToolResult(text: "Your findings are in: \(submission.cast) of \(submission.of) finders have submitted, and the vote runs when the last one does.\(demotedText) You're done; the lead takes it from here.")
        }
        // The verdict: one verifier's, or the finders' vote.
        let ledger = vault.audits(root: root, task: slug)
        let audited = verdict.commit
        let evidence = LeadEvidence(completion: verdict.completion, integrity: verdict.integrity, summary: verdict.summary, commit: audited,
                                    contract: store.load().task(slug)?.auditBrief.map(Self.judgedVersion), agent: verdict.agent)
        // On a branch touching strict_paths, the unconfirmed Important ones hold it too.
        let hold = self.hold(slug, ledger, head: audited)
        let blocking = hold.findings
        if let task = store.load().task(slug), task.claudeReaudit?.session == member.session, task.merged != nil {
            try store.update { board in
                guard let index = board.taskIndex(slug) else { return }
                board.tasks[index].audits = ledger
                board.tasks[index].claudeReaudit?.evidence = evidence
                board.tasks[index].claudeReaudit?.passed = evidence.passes && blocking.isEmpty
            }
            let passed = evidence.passes && blocking.isEmpty
            let text = "Post-merge Claude re-audit of \(slug) \(passed ? "passed" : "needs your attention"): \(evidence.summary). "
                + (ledger.map { Self.findingsText($0, of: slug) } ?? "")
                + (passed ? " Its branch can now be cleaned up." : " It stays merged; resolve the Important findings through the lead, then audit(\(slug)) again.")
            try? store.appendProgress(text)
            _ = try tellLead(text, about: "verifier \(slug)")
            return MCPToolResult(text: "Verdict recorded. You're done; the lead takes it from here.")
        }
        try store.update { board in
            guard let index = board.taskIndex(slug) else { return }
            board.tasks[index].evidence = evidence
            board.tasks[index].outdatedEvidence = nil
            board.tasks[index].audits = ledger
            board.tasks[index].noteWaits { $0.auditEnded(at: Date().timeIntervalSince1970) }
            if let size = board.tasks[index].panel?.size { board.tasks[index].panel?.reported = Array(1...size) }
            // A pass that leaves an Important finding open isn't mergeable yet: the lead decides, as on a failure.
            if ![.kept, .folded, .abandoned, .reverted].contains(board.tasks[index].status) { board.tasks[index].status = evidence.passes && blocking.isEmpty ? .review : .failed }
            if !evidence.passes {
                board.tasks[index].setback = LeadSetback(stage: .review, reason: evidence.summary.isEmpty ? "The audit didn't pass (\(evidence.completion.rawValue), \(evidence.integrity.rawValue))." : evidence.summary,
                                                         evidence: evidence)
            } else if !blocking.isEmpty {
                board.tasks[index].setback = LeadSetback(stage: .review, reason: "Important findings open: " + blocking.map(\.line1).joined(separator: "; ")
                                                             + (hold.why.isEmpty ? "" : " (\(hold.why))"), evidence: evidence)
            }
        }
        try? store.appendProgress("Audit of \(slug): \(evidence.completion.rawValue), \(evidence.integrity.rawValue)"
            + (evidence.agent == .codex ? " (audited by Codex)" : "")
            + (ledger.map { $0.findings.isEmpty ? "" : ", round \($0.rounds): \(Self.findingsTally($0))" } ?? "")
            + (ledger?.vote.map { " (\($0.text))" } ?? ""))
        let head = branchHead(Worktrees.branch(slug))
        let moved = head == audited ? "" : "\nagent/\(slug) moved during the audit (now \(head?.prefix(8) ?? "gone")): this verdict covers \(audited.prefix(8)) only, and merge refuses newer commits until they're audited."
        // Judged an older version of the contract than it has now: merge refuses it as it is (see `mergeGate`).
        let stale = store.load().task(slug).flatMap(Self.staleVerdict)
        var text = evidence.passes
            ? "The audit of \(slug) passed (complete, clean): \(evidence.summary)\n" + (blocking.isEmpty && stale == nil ? "merge(\(slug)) when you're ready.\(moved)" : "")
            : "The audit of \(slug) did not pass (\(evidence.completion.rawValue), \(evidence.integrity.rawValue)): \(evidence.summary)\n"
        // Amended after its verifiers last heard: the lead weighs the verdict against what changed.
        if let task = store.load().task(slug), let stale = task.staleContract {
            text += (text.hasSuffix("\n") ? "" : "\n") + "This verdict \(stale): the contract changed after its verifier\(task.panel == nil ? "" : "s") last heard "
                + "(board(\(slug)) shows it)" + (evidence.passes
                    ? ", so merge refuses it as it is. audit(\(slug)) again for a verdict on v\(task.contractRevision) (it judges what changed since), "
                        + "or merge(\(slug), accept_stale_verdict: \"why\") if this verdict covers v\(task.contractRevision).\n"
                    : ". Weigh the verdict against what changed, or audit(\(slug)) again for a verdict on v\(task.contractRevision).\n")
        }
        if let vote = ledger?.vote {
            let unconfirmed = hold.held.isEmpty
                ? " (unconfirmed ones don't hold the merge back; dismiss_finding them, or add_task(from_finding: …) one that's a real Important problem)"
                : " (\(hold.why), as an open one would)"
            text += (text.hasSuffix("\n") ? "" : "\n") + vote.text + (vote.unconfirmed > 0 ? unconfirmed : "") + ".\n"
        }
        if let ledger, !ledger.findings.isEmpty {
            text += (text.hasSuffix("\n") ? "" : "\n") + Self.findingsText(ledger, of: slug) + "\n"
        }
        if let ledger, ledger.reconsider {
            text += Self.reconsiderText(ledger, of: slug)
        } else if !blocking.isEmpty {
            text += (hold.held.isEmpty ? "" : "Held by strict_paths: \(hold.held.map { "\(slug):\($0.id)" }.joined(separator: ", ")). ")
                + "merge refuses while an Important finding is open: send the worker the open ones (message(\(slug), findings: [\(blocking.map { "\"\($0.id)\"" }.joined(separator: ", "))]) sends each whole; it answers each with answer_findings, fixed or disagree with a reason, and the re-audit judges the answers), or dismiss_finding one with a reason, or add_task(from_finding: …) to move it to a task of its own."
        } else if !evidence.passes, let concern = boundaryConcern(slug, verdict) {
            text += Self.settleText(concern, of: slug)
        } else if !evidence.passes {
            text += "Send the worker the findings with message (its findings: [ids] sends each whole), or re-plan the task."
        } else if ledger?.open.isEmpty == false, stale == nil {
            text += "merge(\(slug)) when you're ready: Nits and Pre-existing findings don't hold it back, and a Nit never becomes a task by itself (add_task(from_finding: …) makes a Pre-existing one that matters a task).\(moved)"
        }
        // VibeSwitcher's own next step, when it takes it (see `LeadAdvance`).
        if advances(slug), ledger?.reconsider != true {
            if evidence.passes && blocking.isEmpty && head == audited {
                text += (text.hasSuffix("\n") ? "" : "\n") + (stale == nil ? LeadAdvance.mergesItself : LeadAdvance.reauditsItself)
            } else if !blocking.isEmpty && evidence.integrity == .clean && head == audited {
                text += (text.hasSuffix("\n") ? "" : "\n") + LeadAdvance.sendsBackItself
            }
        }
        if evidence.agent == .codex { text += "\nThis task was audited by Codex (Claude quota fallback)." }
        let told = try tellLead(text.trimmingCharacters(in: .whitespacesAndNewlines), about: "verifier \(slug)")
        let recorded = submission.of > 1 ? "Your findings are in, the last of \(submission.of): the vote is done and its verdict recorded." : evidence.agent == .codex ? "Verdict recorded (audited by Codex)." : "Verdict recorded."
        return MCPToolResult(text: recorded + demotedText + " You're done; the lead takes it from here." + (told ? "" : Self.noLead))
    }

    /// What the vault already took from this verifier's session for its audit: its verdict on the commit it audits, or
    /// (one of several finders) its ballot, with the vote's verdict once it ran. Nil when it took nothing from it.
    /// Nil too once the board shows its follow-up ran (a call again then is a second verdict, refused as one).
    private func recordedSubmission(_ slug: String, by member: LeadVault.Member) -> LeadVault.Submission? {
        guard let session = member.session, let audited = member.auditing else { return nil }
        let task = store.load().task(slug)
        // The verdict's evidence on the board, written after it: its follow-up ran.
        let shown = { (verdict: LeadVault.Verdict) in
            let evidence = task?.claudeReaudit?.session == session ? task?.claudeReaudit?.evidence : task?.evidence
            return evidence.map { $0.commit == verdict.commit && $0.at >= verdict.at } ?? false
        }
        if let finder = member.finder {
            guard let ballots = vault.ballots(root: root, task: slug), ballots.panel == finder.panel, ballots.commit == audited,
                  ballots.cast.contains(where: { $0.finder == finder.index }) else { return nil }
            let verdict = ballots.voted ? vault.verdict(root: root, task: slug) : nil
            if let verdict { guard !shown(verdict) else { return nil } } else if task?.panel?.reported.contains(finder.index) == true { return nil }
            return LeadVault.Submission(verdict: verdict, cast: ballots.cast.count, of: finder.size)
        }
        guard let verdict = vault.verdict(root: root, task: slug), verdict.session == session, verdict.commit == audited, !shown(verdict) else { return nil }
        return LeadVault.Submission(verdict: verdict, cast: 1, of: 1)
    }

    #if DEBUG
    /// Test builds only (SubmitFollowUpHostTests): with `VIBESWITCHER_MCP_TEST_SUBMIT_HOLD` naming a file, submit_audit's
    /// follow-up (the board, the lead's tell, the call's answer) waits, once the vault has the verdict, until that file
    /// exists: a follow-up as slow as a loaded Mac's, without loading it.
    static func holdSubmitFollowUp() {
        guard let release = ProcessInfo.processInfo.environment["VIBESWITCHER_MCP_TEST_SUBMIT_HOLD"] else { return }
        while !FileManager.default.fileExists(atPath: release) { usleep(20_000) }
    }
    #endif

    /// submit_audit's `outside_boundaries`: the files as given; nil when none was. Refused when it can't be what it says.
    static func outsideBoundariesArgument(_ value: Any?, integrity: LeadEvidence.Integrity) throws -> [String]? {
        guard let value, !(value is NSNull) else { return nil }
        guard let files = value as? [String], files.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && scopeProblem($0) == nil }) else {
            throw Problem(text: "outside_boundaries is a list of file paths from the repository's root. Nothing was recorded; call submit_audit again.")
        }
        guard !files.isEmpty else { return nil }
        guard integrity != .clean else {
            throw Problem(text: "outside_boundaries goes with integrity suspect (edits outside the boundaries are its only concern), not clean. Nothing was recorded; call submit_audit again.")
        }
        return files
    }

    /// submit_audit's `rules`: the REVIEW.md rule ids the verifier applied, upper-cased, each once, in rule order; nil
    /// when it gave none (a verifier from before it was asked, or a project whose REVIEW.md has no ids). A list, that
    /// list as JSON text, or ids in one text ("R1, R4"). Refused when one isn't an id.
    static func rulesArgument(_ value: Any?) throws -> [String]? {
        guard let value, !(value is NSNull) else { return nil }
        var said: [Any]
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let list = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [Any] {
                said = list
            } else {
                said = trimmed.split(whereSeparator: { ", \n\t;".contains($0) }).map(String.init)
            }
        } else if let list = value as? [Any] {
            said = list
        } else {
            throw Problem(text: "rules is a list of REVIEW.md rule ids (R1, R4). Nothing was recorded; call submit_audit again.")
        }
        // An empty entry, or one saying none, lists nothing.
        said = said.filter { item in
            guard let text = (item as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return true }
            return !text.isEmpty && !LeadReviewRules.none.contains(text.lowercased())
        }
        let ids = try said.map { item -> String in
            guard let text = item as? String, let id = LeadReviewRules.id(text) else {
                throw Problem(text: "rules is a list of REVIEW.md rule ids (R1, R4), not \(item). Nothing was recorded; call submit_audit again.")
            }
            return id
        }
        return ids.isEmpty ? nil : LeadReviewRules.sorted(ids)
    }

    /// submit_audit's findings as the verifier passed them (a list of objects, or that list as JSON text).
    static func findingReports(_ value: Any?) throws -> [LeadFinding.Report] { try parsedFindings(value).reports }

    /// The same, and the open Important findings recorded as Nits for having no failure_scenario ("file:line" each):
    /// Important is only for a concrete problem that blocks the merge, shown by what goes wrong.
    static func parsedFindings(_ value: Any?) throws -> (reports: [LeadFinding.Report], demoted: [String]) {
        var demoted: [String] = []
        let reports = try findingList(value).map { report in
            guard report.severity == .important, report.status == .open, (report.failureScenario ?? "").isEmpty else { return report }
            var nit = report
            nit.severity = .nit
            demoted.append("\(report.file):\(report.line)")
            return nit
        }
        return (reports, demoted)
    }

    private static func findingList(_ value: Any?) throws -> [LeadFinding.Report] {
        var value = value
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return [] }
            value = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))
        }
        guard let value else { return [] }
        guard let list = value as? [Any] else { throw Problem(text: "findings is a list of objects: \(findingsShape)") }
        return try list.enumerated().map { index, item in
            let which = "Finding \(index + 1)"
            guard let object = item as? [String: Any] else { throw Problem(text: "\(which) isn't an object: \(findingsShape)") }
            let word = { (key: String) in (object[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
            guard let severity = LeadFinding.Severity.allCases.first(where: { $0.rawValue.lowercased() == word("severity").lowercased() }) else {
                throw Problem(text: "\(which): severity is Important, Nit or Pre-existing, not \(word("severity").isEmpty ? "missing" : word("severity")).")
            }
            let status = word("status").isEmpty ? LeadFinding.Status.open : LeadFinding.Status(rawValue: word("status").lowercased())
            guard let status, status != .unconfirmed else { throw Problem(text: "\(which): status is open, fixed or dismissed, not \(word("status")).") }
            let line = (object["line"] as? Int) ?? (object["line"] as? Double).map { Int($0) } ?? Int(word("line"))
            guard !word("file").isEmpty, let line, line > 0 else {
                throw Problem(text: "\(which): give the file (path from the repository's root) and the line (a number) where it is.")
            }
            guard !word("evidence").isEmpty else { throw Problem(text: "\(which) (\(word("file")):\(line)): give the evidence: what you ran and what it gave, or what the code there does.") }
            let reason = word("reason")
            guard status != .dismissed || !reason.isEmpty else { throw Problem(text: "\(which) (\(word("file")):\(line)): a dismissed finding needs its reason.") }
            let scenario = word("failure_scenario")
            // The rule it comes from: kept when it reads as an id, else left out (it never refuses a finding).
            let rule = LeadReviewRules.id(word("rule"))
            return LeadFinding.Report(id: word("id").isEmpty ? nil : word("id"), severity: severity, file: word("file"), line: line,
                                      evidence: word("evidence"), status: status, reason: reason.isEmpty ? nil : reason,
                                      failureScenario: scenario.isEmpty ? nil : scenario, rule: rule)
        }
    }

    /// The files that differ between two commits (nil: git can't tell).
    func changedFiles(from: String, to: String) -> Set<String>? {
        let diff = Git.run(["diff", "--name-only", from, to], in: root)
        return diff.ok ? Set(diff.output.split(whereSeparator: \.isNewline).map(String.init)) : nil
    }

    /// A done report's evidence and blind check, refused unless it covers every one of `acceptance` (see
    /// `LeadDoneEvidence.uncovered`) and says what the blind check found.
    static func doneEvidence(_ arguments: [String: Any], acceptance: [String], base: String) throws -> LeadDoneEvidence {
        var value = arguments["evidence"]
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            value = trimmed.isEmpty ? nil : (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) ?? text
        }
        let missing = "Not reported: a done report needs `evidence`, one entry per acceptance check. " + evidenceShape
        if let one = value as? [String: Any] { value = [one] }
        guard let value else { throw Problem(text: missing) }
        guard let list = value as? [Any] else { throw Problem(text: "Not reported: evidence is a list of objects. " + evidenceShape) }
        let word = { (object: [String: Any], key: String) -> String in
            if let number = object[key] as? NSNumber { return number.stringValue }
            let said = (object[key] as? [String])?.joined(separator: "\n") ?? object[key] as? String ?? ""
            return said.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let checks = try list.enumerated().map { index, item -> LeadDoneEvidence.Check in
            guard let object = item as? [String: Any] else { throw Problem(text: "Not reported: evidence entry \(index + 1) isn't an object. " + evidenceShape) }
            let check = word(object, "check"), how = word(object, "how"), result = word(object, "result")
            guard !check.isEmpty, !how.isEmpty, !result.isEmpty else {
                let lacks = [("check", check), ("how", how), ("result", result)].filter { $0.1.isEmpty }.map(\.0).joined(separator: ", ")
                throw Problem(text: "Not reported: evidence entry \(index + 1)\(check.isEmpty ? "" : " (\(check))") has no \(lacks). " + evidenceShape)
            }
            let shots = (object["screenshots"] as? [String]) ?? (object["screenshots"] as? String).map { [$0] } ?? []
            let paths = shots.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            return LeadDoneEvidence.Check(check: check, how: how, result: result, screenshots: paths.isEmpty ? nil : paths)
        }
        guard !checks.isEmpty else { throw Problem(text: missing) }
        let blind = blindCheck(arguments["blind_check"])
        guard !blind.isEmpty else {
            throw Problem(text: "Not reported: say in `blind_check` what your blind check found and what you did about each item. "
                + "Run it first if you haven't: " + LeadPrompts.Policy.blindCheck(base: base))
        }
        let evidence = LeadDoneEvidence(checks: checks, blindCheck: blind, introducedBy: LeadDoneEvidence.introducedBy(arguments["introduced_by"]))
        let uncovered = evidence.uncovered(acceptance)
        guard uncovered.isEmpty else {
            let named = uncovered.map { "\($0.number) (\(clip($0.text, 120)))" }.joined(separator: "; ")
            throw Problem(text: "Not reported: the evidence has no entry for \(uncovered.count == 1 ? "acceptance check" : "these acceptance checks") \(named). "
                + "Give one entry for each, naming the check by its number or its text, then report again.")
        }
        return evidence
    }

    /// The load harness a done report's new tests are proven under (see `LeadPrompts.newTests`), in the worktree.
    static let loadScript = "scripts/test-under-load.sh"

    /// Where `loadScript` records a suite run in the worktree (git-ignored, as all of .build): its filter, runs, whether
    /// they all passed, its result line, and the git blob of each test file as the run had it.
    static let loadResult = ".build/test-under-load/result.json"

    /// `loadResult` as the script writes it.
    struct LoadResult: Decodable {
        var filter: String
        var runs: Int
        var passed: Bool
        var result: String
        var files: [String: String]
    }

    /// A done report on a branch that adds or changes tests, in a project with `loadScript`, has their run under load
    /// behind it: on 2026-10-23 three new tests passed in their workers and failed in loaded merge runs, each a ~30 min
    /// merge and a rework (decision 2026-10-23 14:16). Not the report's words (until 2026-11-07 the script's name in
    /// it was enough): the record the script writes at the end of a run (`loadResult`), which must have passed, on the
    /// test files the branch has now, with a filter that takes each changed suite. A project whose own `loadScript`
    /// writes no record (another project's harness: wallet-manager's runs node's tests) keeps the old check, the
    /// script's name in the report.
    private func checkLoadProof(_ slug: String, _ arguments: [String: Any]) throws {
        let worktree = Worktrees.path(root: root, slug: slug)
        guard let script = FileManager.default.contents(atPath: (worktree as NSString).appendingPathComponent(Self.loadScript)),
              let head = branchHead(Worktrees.branch(slug)) else { return }
        // A done again on the same commit (answering findings, a note): its first one gave it.
        if (try? vault.unaudited(root: root, task: slug))?.reported == head { return }
        let changed = Git.run(["diff", "--name-only", "--diff-filter=d", "\(workflow.base)...\(head)"], in: root)
        let tests = Self.testFiles(changed.output.split(whereSeparator: \.isNewline).map(String.init))
        guard changed.ok, !tests.isEmpty else { return }
        let named = "Not reported: your branch adds or changes tests (\(tests.prefix(5).joined(separator: ", "))\(tests.count > 5 ? ", …" : "")), "
        guard Self.recordsRuns(script) else {
            let said = [arguments["summary"], arguments["evidence"], arguments["blind_check"]].map { value -> String in
                guard let value else { return "" }
                if let text = value as? String { return text }
                return (try? JSONSerialization.data(withJSONObject: value)).flatMap { String(data: $0, encoding: .utf8) } ?? "\(value)"
            }.joined(separator: "\n")
            guard !said.contains("test-under-load") else { return }
            throw Problem(text: named + "and the report doesn't give their run under load. Run them once through `\(LeadPrompts.proofCommand)` "
                + "and put its result line in your report (summary or evidence), then report again.")
        }
        // Each test file's blob on the reported commit: `<mode> blob <sha>\t<path>`.
        let tree = Git.run(["ls-tree", head, "--"] + tests, in: root)
        var blobs: [String: String] = [:]
        for line in tree.output.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, let sha = parts[0].split(separator: " ").last else { continue }
            blobs[String(parts[1])] = String(sha)
        }
        // Each one's text on that commit, for the suites and tests it declares.
        var sources: [String: String] = [:]
        for path in tests {
            let shown = Git.run(["show", "\(head):\(path)"], in: root)
            if shown.ok { sources[path] = shown.output }
        }
        let record = FileManager.default.contents(atPath: (worktree as NSString).appendingPathComponent(Self.loadResult))
        guard let problem = Self.loadProofProblem(record, tests: tests, blobs: blobs, sources: sources) else { return }
        throw Problem(text: named + "and \(problem) Run them once through `\(LeadPrompts.proofCommand)` (each changed suite in its -f; it records the run "
            + "in \(Self.loadResult)), put its result line in your report, then report again.")
    }

    /// Whether a project's `loadScript` (its text) is one that writes `loadResult`.
    static func recordsRuns(_ script: Data) -> Bool {
        String(decoding: script, as: UTF8.self).contains(loadResult)
    }

    private static let declaredType = try! NSRegularExpression(pattern: #"\b(?:struct|class|actor|enum|extension)\s+([A-Za-z_][A-Za-z0-9_]*)"#)
    private static let declaredFunction = try! NSRegularExpression(pattern: #"\bfunc\s+([A-Za-z_][A-Za-z0-9_]*)"#)

    /// What's wrong with `record` (`loadResult`'s contents, nil when there's none) as the proof of `tests`' run under
    /// load, `blobs` being their git blobs on the reported commit and `sources` their text there; nil when it proves
    /// it. A changed suite file is taken when the run's filter (a regular expression over `Target.Suite/test()`, as
    /// swift test's) matches one of its suites or tests: the types it declares (a file's name needn't be its suite's,
    /// HistoryTests.swift holds ScrollbackTests) or its name, with any of its functions.
    static func loadProofProblem(_ record: Data?, tests: [String], blobs: [String: String], sources: [String: String] = [:]) -> String? {
        guard let record else {
            return "there's no record of their run under load: \(loadScript) writes \(loadResult) in your worktree at the end of a run, and there's none."
        }
        guard let run = try? JSONDecoder().decode(LoadResult.self, from: record) else {
            return "its record of a run under load (\(loadResult)) can't be read."
        }
        guard run.passed else {
            return "its last run under load didn't pass (\(clip(run.result, 200))): fix what failed (a test waits on the event it checks, not on a fixed delay)."
        }
        let stale = tests.filter { path in blobs[path].map { run.files[path] != $0 } ?? false }
        guard stale.isEmpty else {
            return "\(LeadRisk.list(stale)) changed since its last run under load (\(loadResult) has them as they were then)."
        }
        let filter = run.filter.trimmingCharacters(in: .whitespaces)
        guard !filter.isEmpty else { return nil }
        let regex = try? NSRegularExpression(pattern: filter)
        let missed = tests.filter { path in
            let parts = path.split(separator: "/").map(String.init)
            let suite = ((parts.last ?? path) as NSString).deletingPathExtension
            // A suite file (FooTests.swift), not a helper beside the tests.
            guard suite.hasSuffix("Tests") else { return false }
            let target = parts.count > 1 ? parts[parts.count - 2] + "." : ""
            let source = sources[path] ?? ""
            let whole = NSRange(source.startIndex..., in: source)
            let matched = { (regex: NSRegularExpression) in
                regex.matches(in: source, range: whole).compactMap { Range($0.range(at: 1), in: source).map { String(source[$0]) } }
            }
            let suites = [suite] + matched(declaredType)
            let functions = matched(declaredFunction)
            if suites.contains(where: { filter.contains($0) }) { return false }
            let ids = suites.map { target + $0 } + suites.flatMap { name in functions.map { target + name + "/" + $0 + "(" } }
            return !ids.contains { id in regex?.firstMatch(in: id, range: NSRange(id.startIndex..., in: id)) != nil }
        }
        guard missed.isEmpty else {
            return "its last run under load (-f '\(clip(filter, 120))') doesn't take \(LeadRisk.list(missed))."
        }
        return nil
    }

    /// The test files among repository paths: under a Tests, tests, test, spec or __tests__ folder, or named as tests
    /// are (FooTests.swift, foo_test.go, foo.test.js, foo.spec.ts, test_foo.py).
    static func testFiles(_ paths: [String]) -> [String] {
        paths.filter { path in
            let parts = path.split(separator: "/").map(String.init)
            guard let name = parts.last else { return false }
            if parts.dropLast().contains(where: { ["Tests", "tests", "test", "spec", "__tests__"].contains($0) }) { return true }
            let stem = (name as NSString).deletingPathExtension
            return stem.hasSuffix("Tests") || stem.hasSuffix("Test") || stem.hasSuffix("_test") || stem.hasPrefix("test_")
                || stem.hasSuffix(".test") || stem.hasSuffix(".spec")
        }
    }

    /// blind_check as text: a string, or a list of strings or of objects (each item's fields on a line).
    static func blindCheck(_ value: Any?) -> String {
        let line = { (item: Any) -> String in
            if let text = item as? String { return text }
            guard let object = item as? [String: Any] else { return "" }
            return object.keys.sorted().compactMap { key in (object[key] as? String).map { "\(key): \($0)" } }.joined(separator: "; ")
        }
        let lines = (value as? [Any])?.map(line) ?? value.map { [line($0)] } ?? []
        return lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// "1 Important open, 2 Nit (1 open), 1 Pre-existing".
    static func findingsTally(_ ledger: LeadAuditLedger) -> String {
        ledger.bySeverity.map { group in
            let open = group.findings.filter(\.isOpen).count
            let unconfirmed = group.findings.filter { $0.status == .unconfirmed }.count
            let all = group.findings.count
            let state = open == all ? " open" : unconfirmed == all ? " unconfirmed" : open + unconfirmed == 0 ? " closed"
                : " (" + [open > 0 ? "\(open) open" : nil, unconfirmed > 0 ? "\(unconfirmed) unconfirmed" : nil].compactMap { $0 }.joined(separator: ", ") + ")"
            return "\(all) \(group.severity.rawValue)" + state
        }.joined(separator: ", ")
    }

    /// The findings grouped by severity, open ones first, each named <task>:<id> for dismiss_finding and add_task.
    /// `answers`: the worker's answers since the last audit (by id, uppercased), each under its finding.
    static func findingsText(_ ledger: LeadAuditLedger, of slug: String, answers: [String: LeadFindingAnswer] = [:]) -> String {
        var lines = ["Findings (round \(ledger.rounds); \(findingsTally(ledger))):"]
        if let vote = ledger.vote { lines.append("Round \(ledger.rounds): \(vote.text) (\(focusesText(vote.focuses))).") }
        for group in ledger.bySeverity {
            lines.append("\(group.severity.rawValue):")
            for finding in group.findings {
                lines.append("- \(slug):" + clip(finding.line1, 300))
                if let answer = answers[finding.id.uppercased()] { lines.append("  The worker's answer: " + clip(answer.text, 300)) }
            }
        }
        return lines.joined(separator: "\n")
    }

    /// The most of a finding's evidence, or of its failure scenario, a worker is sent: far past any audit's so far.
    static let workerFindingField = 20_000

    /// Findings as their worker is sent them (auto_advance's send-back, message(findings:)): each whole, its evidence
    /// and failure scenario with their lines kept, never the one-line cut status and board use (2026-11-21,
    /// claude-dictation-text: a fresh worker got F1 cut at "clearing()…" and had to ask for its failure scenario).
    static func findingsForWorker(_ findings: [LeadFinding]) -> String {
        findings.map { finding in
            "\(finding.id): \(finding.severity.rawValue), at \(finding.place)\nEvidence: " + workerField(finding.evidence, "evidence", of: finding.id)
                + (finding.failureScenario.map { "\nFails: " + workerField($0, "failure scenario", of: finding.id) } ?? "")
        }.joined(separator: "\n\n")
    }

    /// A finding's field whole, or, past `workerFindingField`, its start and where the rest is.
    static func workerField(_ text: String, _ field: String, of id: String) -> String {
        let kept = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard kept.count > workerFindingField else { return kept }
        return String(kept.prefix(workerFindingField)) + "… [\(id)'s \(field) is cut here, at \(workerFindingField) of its \(kept.count) characters: ask_lead for the rest]"
    }

    /// message's `findings`: the task's findings named, each whole for its worker. An id it doesn't have sends nothing.
    func namedFindings(_ slug: String, _ value: Any) throws -> String {
        let ids = strings(value).flatMap { $0.split(separator: ",") }.map { name -> String in
            let id = name.trimmingCharacters(in: .whitespaces)
            return id.lowercased().hasPrefix(slug.lowercased() + ":") ? String(id.dropFirst(slug.count + 1)) : id
        }.filter { !$0.isEmpty }
        let all = vault.audits(root: root, task: slug)?.findings ?? []
        guard !ids.isEmpty else { throw Problem(text: "findings names its audit's findings by id (F1). Nothing was sent.") }
        var found: [LeadFinding] = []
        for id in ids {
            guard let finding = all.first(where: { $0.named(id) }) else {
                throw Problem(text: "\(slug) has no finding \(id) (" + (all.isEmpty ? "it has none" : "its findings: " + all.map(\.id).joined(separator: ", ")) + "). Nothing was sent.")
            }
            if !found.contains(where: { $0.id == finding.id }) { found.append(finding) }
        }
        return Self.findingsForWorker(found)
    }

    /// What the lead is told once the rounds reached the cap.
    static func reconsiderText(_ ledger: LeadAuditLedger, of slug: String) -> String {
        "Reconsider the approach: \(ledger.reconsiderCause), and a third round of patching rarely lands. "
            + "Don't send the worker back as it is: re-roll \(slug) (update_task(\(slug), reroll: true), with a sharper contract in the same call if you have one): "
            + "its worker stops, its branch is kept under an archive name, and a fresh worker starts from the base with a summary of the findings and answers so far. "
            + "Or re-plan it (update_task, then status planned, which starts its rounds over) or ask the user (ask_user). "
            + "Dismiss a finding that isn't a real problem (dismiss_finding, with a reason), or make one a task of its own (add_task from_finding)."
    }

}
