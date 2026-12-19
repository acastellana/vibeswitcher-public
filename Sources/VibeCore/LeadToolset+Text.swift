import Foundation

extension LeadToolset {
    // MARK: Text

    /// How many tasks status lists one per line in all (the rest by slug), and how many new reports.
    static let statusTasks = 24
    /// The most sessions status's Models section names.
    static let statusRunLines = 12
    static let statusReports = 10

    func status() -> String {
        let board = store.load()
        // The tasks the archive holds (finished a day ago and more): counted, not named.
        let all = store.withArchive(board)
        let live = Set(board.tasks.map(\.id))
        let archived = all.tasks.filter { !live.contains($0.id) }
        // nil: the host can't be read (what workers do isn't known), never "none running".
        let listing = try? listed()
        let sessions = listing.map { Dictionary($0.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) }
        let workflow = self.workflow
        let power = self.power()?.statusText.map { "; \($0)" } ?? ""
        var lines = ["Project \(project) on branch \(workflow.base) — \(all.tasks.count) task(s), max \(maxWorkers(workflow)) workers at once\(power)\(longHolderText())."]
        lines += workflowWarnings(workflow)
        if let ignored = ignoredKeysOnce(workflow) { lines.append(ignored) }
        lines += diskWarning(workflow, board: board, sessions: listing)
        lines += folderLines(workflow, board: all, sessions: listing)
        if let line = records.statusLine { lines.append(line) }
        if let lag = gateLag(workflow) { lines.append(lag.text(base: workflow.base)) }
        if let line = configHoldLine() { lines.append(line) }
        if let line = pipelineLine() { lines.append(line) }
        // The merge gate's error budget: while an objective is missed the lead plans test and flake fixes first.
        if let folder = mergeStats(), let line = MergeObjectives.read(folder, project: (root as NSString).lastPathComponent).statusLine { lines.append(line) }
        if let red = board.mainRed { lines.append(red.text(base: workflow.base).replacingOccurrences(of: "\n", with: " ")) }
        if let line = archiveNudgeOnce() { lines.append(line) }
        if let line = progressNudgeOnce() { lines.append(line) }
        let goals = GoalStore(board: store).load()
        lines.append(Self.clip(LeadGoals.unsortedLine(board, goals) ?? LeadGoals.statusLine(board, goals), 600))
        // How this project's estimates run, once any task has one.
        if board.tasks.contains(where: { $0.estimates?.isEmpty == false }) { lines.append(Self.clip(LeadForecast.score(board).line, 400)) }
        if let listing {
            do {
                let mac = try macLoad(listing)
                let full = macRefusal(mac, not: "") != nil
                // Free disk too: under the load runs' floor plus disk_headroom_gb new workers wait (`loadRunRoom`).
                // Said once it bears on starts (under twice that room, or disk_warning_gb): status stays bounded.
                let room = loadRunRoom(workflow)
                let free = room?.free ?? freeSpace(worktreesFolder)
                let near = max(room.map { 2 * $0.needed } ?? 0, workflow.diskWarning)
                let disk = free.flatMap { $0 < near ? ", \(DiskSpace.text($0)) of disk free" : nil } ?? ""
                let held = room.flatMap { $0.held ? " New workers wait for disk (start_worker refuses, auto_advance holds them): \($0.text)." : nil } ?? ""
                let limits = macLimits()
                let busy = mac.isBusy(threshold: limits.loadLimit) ? " Merge tests wait for load. Builds and test runs wait for a heavy slot." : ""
                lines.append("Mac (all projects): \(Self.macText(mac, limits, root: root, short: true))\(disk).\(full ? " start_worker and audit refuse until there is session room and memory." : "")\(held)\(busy)")
            } catch {
                lines.append("Mac (all projects): not known, the session host's count of their sessions can't be read (\(error)); start_worker and audit refuse until it can.")
            }
        }
        if let line = boostLine(workflow) { lines.append(line) }
        // What the Mac's sleep paused of this project's work (the app keeps it at each wake, see `SleepCost`).
        if let line = sleepCost().statusLine(root: root, now: Date()) { lines.append(line) }
        // One line, only where the floor holds a rule above workflow.md: status stays bounded on a big board;
        // configure() shows every rule.
        if let line = workflow.floor?.statusLine(workflow, workerModel: workflow.floor?.workerModel ?? runtime.workerModel(root: root)) { lines.append(Self.clip(line, 600)) }
        if let line = teamPluginsStatusLine(workflow) { lines.append(Self.clip(line, 600)) }
        if let line = heavyLockLine(board) { lines.append(line) }
        lines += usageLines(sessions: listing)
        let reaudits = board.tasks.filter { $0.claudeReaudit?.pending == true }
        if !reaudits.isEmpty {
            lines.append("Post-merge Claude re-audits (\(reaudits.count)):")
            lines += reaudits.map { "- \($0.slug): " + ($0.claudeReaudit?.text ?? "") + "; audited by Codex" }
        }
        lines += sessionRunLines(board, sessions, workflow: workflow)
        if sessions == nil {
            lines.append("The session host can't be read right now: what the workers are doing isn't known; the states below are the board's.")
        }
        // Stalled workers first: VibeSwitcher's witness noticed them stop making progress, whatever their screens say.
        let stalled = board.stalled.filter { !$0.stall!.waitsOnOwnJob && !$0.stall!.pausedAsleep }
        if !stalled.isEmpty {
            let now = Date()
            lines.append("\nStalled (\(stalled.count)):")
            lines += stalled.prefix(Self.statusTasks).map { task in
                Self.clip("- \(task.slug): \(task.stall!.report(now: now)). \(task.stall!.advice(slug: task.slug))", 600)
            }
        }
        lines += peerWaitStatus(board)
        let waitingOnJobs = board.stalled.filter { $0.stall!.waitsOnOwnJob }
        if !waitingOnJobs.isEmpty {
            let now = Date()
            lines.append("\nWaiting on their own background jobs, not stalled (\(waitingOnJobs.count)):")
            lines += waitingOnJobs.prefix(Self.statusTasks).map { task in Self.clip("- \(task.slug): \(task.stall!.report(now: now))", 600) }
        }
        let paused = board.stalled.filter { $0.stall!.pausedAsleep }
        if !paused.isEmpty {
            let now = Date()
            lines.append("\nPaused while the Mac slept, not stalled (\(paused.count)):")
            lines += paused.prefix(Self.statusTasks).map { task in Self.clip("- \(task.slug): \(task.stall!.report(now: now))", 600) }
        }
        // Over their time budget: each waits on the lead's decision (see `LeadBudget`).
        let over = board.overBudget
        if !over.isEmpty {
            lines.append("\nOver budget (\(over.count)): extend (update_task budget_min, then message it to go on), re-plan or abandon:")
            lines += over.prefix(Self.statusTasks).map { task in Self.clip("- \(task.slug): \(task.overBudget!.text(worked: task.worked))", 300) }
        }
        // A task whose worker or verifier ended without a word, or whose session went with a replaced host, isn't
        // running: it's said apart, with what to do.
        let ended = sessions.map { sessions in board.tasks.compactMap { task in Self.endedMember(task, sessions).map { (task, $0) } } } ?? []
        // A task whose worker or verifier stopped at the account's usage limit isn't running or in review: it waits on
        // the limit's reset, said apart (its hooks keep saying working; see `UsageLimit`).
        let limited = sessions.map { sessions in
            board.tasks.compactMap { task in Self.limitedMember(task, sessions).map { (task, $0) } }.filter { limited in !ended.contains { $0.0.id == limited.0.id } }
        } ?? []
        let endedIDs = Set(ended.map(\.0.id)).union(limited.map(\.0.id))
        if !limited.isEmpty {
            lines.append("\nWaiting on the account's usage limit (\(limited.count)), doing nothing until it resets:")
            lines += limited.prefix(Self.statusTasks).map { task, said in Self.clip("- \(task.slug): \(Self.clip(task.title, 60)) — \(said)", 300) }
        }
        // Short: status stays bounded (the board says it in full).
        if board.tasks.contains(where: { !LeadTeams.isFinished($0) }) { lines.append("\n" + Self.shortReviewLegend) }
        var budget = Self.statusTasks
        for state in LeadTask.Status.attentionOrder {
            var tasks = board.tasks.filter { $0.status == state && !endedIDs.contains($0.id) }
            guard !tasks.isEmpty else { continue }
            switch state {
            case .done, .folded, .abandoned, .reverted:
                // Said below, each in a line: merged and folded together (a folded task's work merges with another
                // task), then reverted, then abandoned.
                continue
            case .failed:
                // Cleaned up after failing (older boards, cleanup with force): abandoned, said below.
                tasks.removeAll(where: \.isAbandoned)
                guard !tasks.isEmpty else { continue }
            default: break
            }
            lines.append("\n\(state.rawValue):")
            let shown = tasks.prefix(budget)
            budget -= shown.count
            lines += shown.map { taskLine($0, sessions, mixed: Self.mixedAgents(board)) }
            if tasks.count > shown.count {
                lines.append(Self.clip("- … and \(tasks.count - shown.count) more: " + tasks.dropFirst(shown.count).map(\.slug).joined(separator: ", "), 600))
            }
        }
        let settled = board.tasks.filter { !endedIDs.contains($0.id) }
        if let merged = Self.mergedLine(settled, earlier: archived) { lines.append("\n" + merged) }
        if let reverted = Self.revertedLine(settled, earlier: archived) { lines.append("\n" + reverted) }
        if let abandoned = Self.abandonedLine(settled, earlier: archived) { lines.append("\n" + abandoned) }
        // The scorecard's cost line: the batch's receipts summed, and its most expensive task.
        if let receipts = LeadReceiptTotals.line(all) { lines.append("\n" + receipts) }
        if let origins = LeadOrigins.statusLine(all.tasks, now: Date().timeIntervalSince1970) { lines.append("\n" + origins) }
        // The scorecard's bugs that got past review, by the review of the merge that brought each (`LeadEscapedBugs`).
        if let escaped = LeadEscapedBugs.statusLine(all.tasks, now: Date().timeIntervalSince1970, resolve: { [root, base = workflow.base] in
            LeadEscapedBugs.merge(of: $0, root: root, base: base, tasks: all.tasks)
        }) {
            lines.append("\n" + Self.clip(escaped, 600))
        }
        // The scorecard's small_task_min line: how the rule went this week, to judge it on numbers.
        if let small = LeadSmallTask.statusLine(all.tasks, now: Date().timeIntervalSince1970) { lines.append("\n" + Self.clip(small, 600)) }
        // The scorecard's review rules line: each REVIEW.md rule's audits over 30 days, to prune by in a retrospective.
        if let rules = LeadReviewRules.statusLine(all.tasks, known: LeadReviewRules.ids(in: LeadRisk.reviewGuide(root: root, base: workflow.base)),
                                                  now: Date().timeIntervalSince1970) { lines.append("\n" + Self.clip(rules, 900)) }
        if !ended.isEmpty {
            lines.append("\nworker ended (\(ended.count)), not running:")
            lines += ended.prefix(Self.statusTasks).map { task, who in
                Self.clip("- \(task.slug): \(Self.clip(task.title, 60)) — \(who)", 240)
            }
        }
        let open = board.openQuestions
        if !open.isEmpty {
            let now = Date().timeIntervalSince1970
            lines.append("\nWaiting on the user (\(open.count) question\(open.count == 1 ? "" : "s"), most important first):")
            lines += open.map { question in
                var line = "- \(question.short) [\(question.rank.rawValue), asked \(Self.age(now - question.askedAt)) ago"
                if question.version > 1 { line += ", revised \(Self.age(now - question.updatedAt)) ago" }
                line += "] \(question.text)"
                if question.isCounting, let proposal = question.proposal {
                    line += " — you go ahead with ‘\(proposal)’ at \(LeadBoard.clock(question.decideBy ?? now)) unless the user answers"
                } else if question.heldAt != nil {
                    line += " — the user is holding it (timer off): wait for their answer"
                }
                if !question.isCounting, now - question.updatedAt > LeadBoard.staleQuestion {
                    line += " — still relevant? Over an hour open: revise_question or withdraw_question if it's changed or settled."
                }
                return line
            }
        }
        if let reports = try? newReports(), !reports.isEmpty {
            // One line each: the full text is on the board (board(task)), and reports about finished work are a count.
            let finished = reports.filter { report in report.task.flatMap(all.task).map(LeadTeams.isFinished) ?? false }
            let current = reports.filter { !finished.contains($0) }
            lines.append("\nReports since your last status (\(reports.count)), each cut to its start (board(task) has a task's reports in full, read_session its conversation):")
            if current.count > Self.statusReports { lines.append("- \(current.count - Self.statusReports) earlier ones: board(task) has them.") }
            lines += current.suffix(Self.statusReports).map {
                "- \(LeadBoard.clock($0.at)) \($0.about): " + Self.clip($0.text, 190) + ($0.messaged == true ? Self.messagedMark : "")
            }
            if !finished.isEmpty { lines.append("- \(finished.count) about tasks already merged or abandoned.") }
        }
        let answered = board.questions.filter { $0.state == .answered }.suffix(5)
        if !answered.isEmpty {
            lines.append("\nRecent answers:")
            lines += answered.map { question in
                let saw = question.answeredVersion ?? question.version
                let wording = question.wording(saw).text
                return "- \(wording) → \(question.answer ?? "")" + (saw < question.version ? " (to version \(saw) of \(question.version))" : "")
            }
        }
        if board.flakes != nil { migrateFlakes() }
        let ledger = flakeLedger.load(), now = Date().timeIntervalSince1970
        if let flakes = ledger.flakeLine(now: now) { lines.append("\n" + flakes) }
        if let reruns = ledger.rerunLine(now: now) { lines.append("\n" + reruns) }
        let reverted = recordReverts(base: workflow.base)
        if !reverted.isEmpty {
            lines.append("\nReverted on \(workflow.base) since they merged (\(reverted.count)): " + reverted.map { "\($0.slug) (by \($0.commit.prefix(8)))" }.joined(separator: ", ")
                + ". Each is an incident: record_incident(what, evidence, task) so it becomes a check that runs before merge.")
        }
        return lines.joined(separator: "\n")
    }

    /// Finds the merges the base reverted since (`LeadReverts`) and records each on its task's merge; returns the
    /// ones found now.
    @discardableResult
    func recordReverts(base: String) -> [(slug: String, commit: String)] {
        let merges = store.loadAll().tasks.compactMap { task in task.merged.map { (slug: task.slug, merged: $0) } }
        let found = LeadReverts.find(root: root, base: base, merges: merges)
        guard !found.isEmpty else { return [] }
        let now = Date().timeIntervalSince1970
        try? store.update { board in
            for (slug, commit) in found {
                guard let index = store.restore(slug, into: &board), board.tasks[index].merged?.revertedBy == nil else { continue }
                board.tasks[index].merged?.revertedBy = commit
                board.tasks[index].merged?.revertedAt = now
            }
        }
        for (slug, commit) in found.sorted(by: { $0.key < $1.key }) {
            try? store.appendProgress("Reverted on \(base): \(slug)'s merge, by \(commit.prefix(8))")
        }
        return found.sorted { $0.key < $1.key }.map { (slug: $0.key, commit: $0.value) }
    }

    /// What a task's line says, or doesn't, about its review level.
    static let shortReviewLegend = "Review none unless a line says review audit."
    static let reviewLegend = "Review: none (merge takes the worker's done report and runs the test command; no audit) unless a task's line says review audit (merge needs a passing audit). A branch that touches sensitive_paths is audited either way."

    /// "done (5, 2 folded): add-a, add-b, add-c; folded: old-a → add-a, old-b → add-c": the merged tasks and those folded
    /// into another, counted together (bounded); nil when there are none. `earlier`: the archived tasks, counted but
    /// not named (board(task) finds each).
    static func mergedLine(_ tasks: [LeadTask], earlier: [LeadTask] = []) -> String? {
        let done = tasks.filter { $0.status == .done }
        let folded = tasks.filter { $0.status == .folded }
        let older = earlier.filter { [.done, .folded].contains($0.status) }
        guard !done.isEmpty || !folded.isEmpty || !older.isEmpty else { return nil }
        let allFolded = folded.count + older.filter { $0.status == .folded }.count
        let count = "\(done.count + folded.count + older.count)" + (allFolded == 0 ? "" : ", \(allFolded) folded")
        var names = done.map { $0.slug + ($0.merged?.unaudited == true ? " (unaudited)" : $0.merged?.agent == .codex ? " (audited by Codex)" : "") }.joined(separator: ", ")
        if !folded.isEmpty {
            names += (done.isEmpty ? "" : "; ") + "folded: " + folded.map { "\($0.slug) → \($0.foldedInto ?? "?")" }.joined(separator: ", ")
        }
        return "done (\(count)): " + clip(names, 600) + earlierNote(older.count, named: !done.isEmpty || !folded.isEmpty)
    }

    /// "; and 240 earlier (archived: board(task) finds each)", after the names of the recent ones.
    static func earlierNote(_ count: Int, named: Bool) -> String {
        count == 0 ? "" : (named ? "; and " : "") + "\(count) earlier (archived: board(task) finds each)"
    }

    /// "reverted (1): add-a (by 1a2b3c4d: the chat froze on paste)": the merged tasks the lead's revert undid (bounded);
    /// nil when there are none.
    static func revertedLine(_ tasks: [LeadTask], earlier: [LeadTask] = []) -> String? {
        let reverted = tasks.filter { $0.status == .reverted }
        let older = earlier.filter { $0.status == .reverted }.count
        guard !reverted.isEmpty || older > 0 else { return nil }
        return "reverted (\(reverted.count + older)): " + clip(reverted.map { task in
            task.slug + " (" + (task.merged?.revertedBy.map { "by \($0.prefix(8))" } ?? "by ?")
                + (task.merged?.revertReason.map { ": \(clip($0, 60))" } ?? "") + ")"
        }.joined(separator: ", "), 600) + earlierNote(older, named: !reverted.isEmpty)
    }

    /// "abandoned (2): old-a (no longer wanted), old-b": the tasks the lead gave up, and those cleaned up after
    /// failing (bounded); nil when there are none.
    static func abandonedLine(_ tasks: [LeadTask], earlier: [LeadTask] = []) -> String? {
        let abandoned = tasks.filter(\.isAbandoned)
        let older = earlier.filter(\.isAbandoned).count
        guard !abandoned.isEmpty || older > 0 else { return nil }
        return "abandoned (\(abandoned.count + older)): " + clip(abandoned.map { task in
            task.slug + (task.abandonedBecause.map { " (\(clip($0, 60)))" } ?? "")
        }.joined(separator: ", "), 600) + earlierNote(older, named: !abandoned.isEmpty)
    }

    /// A task in one line (bounded): its title, what its worker does, its audit, rework, why it's kept, its last
    /// progress. `sessions` nil: the host can't be read.
    /// `mixed` (`mixedAgents`): the board has Codex tasks, so each open one says who runs its worker.
    private func taskLine(_ task: LeadTask, _ sessions: [String: LeadSessionInfo]?, mixed: Bool = false) -> String {
        var line = "- \(task.slug): \(Self.clip(task.title, 60))"
        // Who runs its worker: Codex always; Claude, everyone's before Codex workers, beside Codex tasks only.
        if task.workerAgent != .claude || task.codexWorked == true || (mixed && !Self.finishedStates.contains(task.status)) {
            line += " — worker: \(Self.agentText(task))"
        }
        if task.reviewLevel == .audit, ![.done, .reverted].contains(task.status) { line += " — review audit" }
        if let raised = task.riskRaised, ![.done, .reverted].contains(task.status) { line += " — audited: \(Self.clip(raised.reason, 90))" }
        if task.status == .kept { line += " — kept: \(Self.clip(task.keptBecause ?? "no reason recorded", 80))" }
        if task.status == .folded { line += " — folded into \(task.foldedInto ?? "another task")" }
        if task.status == .abandoned { line += " — abandoned: \(Self.clip(task.abandonedBecause ?? "no reason recorded", 80))" }
        if task.status == .reverted {
            line += " — reverted by \(task.merged?.revertedBy.map { String($0.prefix(8)) } ?? "?"): \(Self.clip(task.merged?.revertReason ?? "no reason recorded", 80))"
        }
        if let audits = task.audits, audits.reconsider, ![.done, .reverted].contains(task.status) {
            line += " — reconsider the approach (\(audits.reconsiderCause))"
        }
        if let audits = task.audits, ![.done, .reverted].contains(task.status) {
            // A settled task's branch may be gone: nothing of it waits on a merge.
            let hold = Self.settledStates.contains(task.status) ? Hold(findings: audits.blocking) : self.hold(task.slug, audits)
            if !audits.open.isEmpty || !hold.isEmpty {
                let blocking = audits.blocking, held = hold.held
                line += " — findings: " + (blocking.isEmpty ? "" : "Important open \(blocking.prefix(3).map { "\($0.id) \($0.place)" }.joined(separator: ", "))\(blocking.count > 3 ? ", …" : ""); ")
                    + (held.isEmpty ? "" : "held by strict_paths \(held.prefix(3).map { "\($0.id) \($0.place)" }.joined(separator: ", "))\(held.count > 3 ? ", …" : "") (unconfirmed Important; the branch touches \(hold.unread == nil ? LeadRisk.list(hold.strict) : "files it couldn't read")); ")
                    + Self.findingsTally(audits)
            }
        }
        if let released = Self.releasedText(task, sessions) {
            line += " — " + released
        } else if let worker = task.worker, let info = sessions?[worker] {
            line += " — worker \(info.live ? info.state(prompt: 40) : task.stopped == worker ? "stopped" : "ended")"
        }
        if let evidence = task.evidence ?? task.outdatedEvidence { line += " — " + auditText(evidence, of: task) }
        if let followup = task.claudeReaudit { line += " — " + followup.text }
        if let panel = task.panel, task.evidence == nil, task.status == .review, panel.reported.count < panel.size { line += " — audit by \(panel.progress)" }
        else if let vote = task.audits?.vote, task.evidence != nil, task.status != .done { line += " — \(vote.text)" }
        if task.rework > 0 { line += " — rework \(task.rework)" }
        if let over = task.overBudget, !LeadTeams.isFinished(task) {
            line += " — over budget: \(LeadBudget.text(task.worked ?? 0)) of \(over.minutes) min" + (over.report == nil ? ", no report yet" : "")
        }
        if let checkpoint = task.checkpoints?.last { line += " — last progress: \(Self.clip(checkpoint.text, 70))" }
        return Self.clip(line, 200)
    }

    /// "audit clean at <commit>" while the branch is still there; ", branch now at <head>" once it moved on, so the
    /// verdict no longer covers what would be merged.
    private func auditText(_ evidence: LeadEvidence, of task: LeadTask) -> String {
        var text = (evidence.agent == .codex ? "audited by Codex; " : "") + "audit " + (evidence.passes ? "clean" : "\(evidence.completion.rawValue)/\(evidence.integrity.rawValue)")
            + (task.staleContract.map { " (\($0))" } ?? "")
        guard let commit = evidence.commit else { return text }
        text += " at \(commit.prefix(8))"
        // A merged task's branch has done its part (cleanup may have removed it).
        guard task.status != .done else { return text }
        guard let head = branchHead(Worktrees.branch(task.slug)) else { return text + ", branch gone" }
        return head == commit ? text : text + ", branch now at \(head.prefix(8))"
    }

    /// "worker released during audit" while the task's worker is the one VibeSwitcher released for its audit
    /// (`LeadTask.released`) and isn't seen live: ended on purpose, its worktree and branch kept, never "worker ended".
    /// Only while its audit is open (in review, or failed on the verdict until a worker takes its findings): a merged
    /// or held task's audit is over, and says nothing of it.
    static func releasedText(_ task: LeadTask, _ sessions: [String: LeadSessionInfo]?) -> String? {
        guard [.review, .failed].contains(task.status), let worker = task.worker, task.released == worker,
              sessions?[worker]?.live != true else { return nil }
        return "worker released during audit"
    }

    /// Who of a running or reviewed task's team ended without a word, and what to do: its worker gone from the host
    /// (a replaced host takes every session with it) or ended without reporting, or its verifier ended without a
    /// verdict. nil when nothing ended (or the lead stopped it).
    static func endedMember(_ task: LeadTask, _ sessions: [String: LeadSessionInfo]) -> String? {
        switch task.status {
        case .running:
            guard let worker = task.worker, task.stopped != worker else { return nil }
            guard let info = sessions[worker] else {
                return "worker ended: its session is gone (the session host was replaced, or it was removed). start_worker continues in its worktree."
            }
            return info.live ? nil : "worker ended without reporting. read_session to see where it stopped; start_worker continues in its worktree."
        case .review where task.evidence == nil:
            guard let verifier = task.awaitedVerifier(ended: { sessions[$0]?.live != true }) else { return nil }
            if let retry = task.verifierRetry, let second = retry.second, retry.verifiers.contains(verifier) {
                return "verifier ended twice without a verdict (\(retry.first); then \(second)), so auto_advance doesn't audit it again. read_session, then audit again or tell the user."
            }
            guard let info = sessions[verifier] else { return "verifier ended: its session is gone, with no verdict. audit again." }
            return info.live ? nil : "verifier ended without a verdict. audit again."
        default:
            return nil
        }
    }

    /// The task's worker (running) or awaited verifier (in review) that stopped at the account's usage limit, as its
    /// session's state says (`LeadActivity.usageLimit`), in words with what to do; nil for none.
    static func limitedMember(_ task: LeadTask, _ sessions: [String: LeadSessionInfo]) -> String? {
        func limited(_ id: String) -> String? {
            guard let info = sessions[id], info.live, info.waiting == nil, let state = info.status, state.hasPrefix(UsageLimit.statePrefix) else { return nil }
            return state
        }
        switch task.status {
        case .running:
            guard let worker = task.worker, task.stopped != worker, let state = limited(worker) else { return nil }
            return "worker \(state). After the reset, message(\(task.slug), …) tells it to go on."
        case .review where task.evidence == nil:
            guard let state = task.awaitedVerifiers.lazy.compactMap(limited).first else { return nil }
            return "verifier \(state). Audit again after the reset."
        default:
            return nil
        }
    }

    /// At most `limit` characters, "…" when cut, on one line.
    static func clip(_ text: String, _ limit: Int = 300) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return line.count > limit ? String(line.prefix(limit)) + "…" : line
    }

    /// "4 min", "2 h 5 min", "3 d".
    static func age(_ seconds: Double) -> String {
        let minutes = max(0, Int(seconds / 60))
        if minutes < 60 { return "\(minutes) min" }
        if minutes < 24 * 60 { return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min" }
        return "\(minutes / (24 * 60)) d"
    }

    /// Every question, open first (as status orders them), then answered and withdrawn ones, each with its history.
    func questionsText() -> String {
        // With the archive: the closed ones past the cap too.
        let board = store.loadAll()
        guard !board.questions.isEmpty else { return "No questions to the user yet." }
        let now = Date().timeIntervalSince1970
        func block(_ question: LeadQuestion) -> [String] {
            var lines = ["- \(question.short) [\(question.rank.rawValue), \(question.state.rawValue), asked \(Self.age(now - question.askedAt)) ago] \(question.text)"]
            if !question.options.isEmpty { lines.append("  options: \(question.options.joined(separator: " | "))") }
            if let why = question.whyNow { lines.append("  why now: \(why)") }
            for (index, revision) in (question.revisions ?? []).enumerated() {
                lines.append("  version \(index + 1) (until \(LeadBoard.clock(revision.at))): \(revision.text)"
                             + (revision.options.isEmpty ? "" : " [\(revision.options.joined(separator: " | "))]") + " — changed: \(revision.note)")
            }
            if let answer = question.answer {
                let saw = question.answeredVersion ?? question.version
                lines.append("  answered \(Self.age(now - (question.answeredAt ?? now))) ago" + (question.version > 1 ? " (to version \(saw) of \(question.version))" : "")
                             + (question.state == .withdrawn ? " after you withdrew it" : "") + ": \(answer)")
            }
            if question.state == .withdrawn {
                lines.append("  withdrawn \(Self.age(now - (question.withdrawnAt ?? now))) ago: \(question.withdrawReason ?? "")")
            }
            if let proposal = question.proposal {
                switch question.state {
                case .autoDecided:
                    lines.append("  no answer in \(question.decideInText): you went ahead with ‘\(proposal)’ \(Self.age(now - (question.autoDecidedAt ?? now))) ago"
                                 + (question.answer.map { "; the user answered later: \($0)" } ?? ""))
                case .open where question.heldAt != nil:
                    lines.append("  proposal ‘\(proposal)’; the user held it \(Self.age(now - (question.heldAt ?? now))) ago: no timer, wait for the answer")
                case .open:
                    lines.append("  proposal ‘\(proposal)’: you go ahead at \(LeadBoard.clock(question.decideBy ?? now)) unless the user answers")
                case .answered, .withdrawn:
                    lines.append("  proposal ‘\(proposal)’")
                }
            }
            return lines
        }
        var lines: [String] = []
        let open = board.openQuestions
        lines.append(open.isEmpty ? "Open: none." : "Open (\(open.count), most important first):")
        lines += open.flatMap(block)
        let answered = board.questions.filter { $0.state == .answered }
        if !answered.isEmpty { lines += ["", "Answered:"] + answered.reversed().flatMap(block) }
        let decided = board.questions.filter { $0.state == .autoDecided }
        if !decided.isEmpty { lines += ["", "Decided on your proposal (no answer in time):"] + decided.reversed().flatMap(block) }
        let withdrawn = board.questions.filter { $0.state == .withdrawn }
        if !withdrawn.isEmpty { lines += ["", "Withdrawn:"] + withdrawn.reversed().flatMap(block) }
        return lines.joined(separator: "\n")
    }

    /// The reports that came in since status last listed them, now marked seen.
    /// What status says of a report that went to the lead as a message too: a repeat, not a second report.
    static let messagedMark = " (also sent to you as a message: a repeat, if you have it)"

    private func newReports() throws -> [LeadReport] {
        try store.update { board in
            let new = (board.reports ?? []).filter { $0.at > (board.reportsSeenAt ?? 0) }
            if let last = new.last { board.reportsSeenAt = last.at }
            return new
        }
    }

    /// What's missing from the workflow, with what to set (status and configure say it; nothing stays silent).
    /// "load_threshold 24, twice the 12 cores, mac_max_sessions 10", as configure's refusal says them.
    static func macLimitsText(_ limits: MacLimits) -> String {
        "load_threshold \(limits.loadLimitText), mac_max_sessions \(limits.maxSessionsText)"
    }

    /// workflow.md's Mac-wide keys, ignored: "workflow.md's mac_max_sessions is ignored: …".
    static func ignoredText(_ workflow: LeadWorkflow) -> String {
        let keys = workflow.ignoredKeys.joined(separator: " and ")
        return "workflow.md's \(keys) \(workflow.ignoredKeys.count == 1 ? "is" : "are") ignored: the Mac-wide limits are set once for every "
            + "project in VibeSwitcher's Settings › Performance."
    }

    /// `ignoredText`, the first time status meets ignored keys in this tool server; nil after, or with none.
    private func ignoredKeysOnce(_ workflow: LeadWorkflow) -> String? {
        guard !workflow.ignoredKeys.isEmpty else { return nil }
        tellingIgnoredKeys.lock()
        defer { tellingIgnoredKeys.unlock() }
        guard !toldIgnoredKeys else { return nil }
        toldIgnoredKeys = true
        return Self.ignoredText(workflow)
    }

    /// `LeadRecords.archiveNudge` for decisions.md as it is, the first time status finds it past the size in this tool
    /// server (once a lead start); nil after, or below it.
    private func archiveNudgeOnce() -> String? {
        tellingIgnoredKeys.lock()
        defer { tellingIgnoredKeys.unlock() }
        guard !toldArchive else { return nil }
        let path = store.recordPath(LeadRecords.Kind.decisions.name)
        let bytes = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
        let rules = "docs/process/lead-rules.md"
        let nudge = LeadRecords.archiveNudge(entries: store.decisions().count, bytes: bytes,
                                             rules: FileManager.default.fileExists(atPath: (root as NSString).appendingPathComponent(rules)) ? rules : nil)
        if nudge != nil { toldArchive = true }
        return nudge
    }

    /// `LeadRecords.progressNudge` for progress.md as it is, the first time status finds it past the size in this tool
    /// server; nil after, or below it.
    private func progressNudgeOnce() -> String? {
        tellingIgnoredKeys.lock()
        defer { tellingIgnoredKeys.unlock() }
        guard !toldProgress else { return nil }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: store.recordPath(LeadRecords.Kind.progress.name))[.size] as? Int) ?? 0
        let nudge = LeadRecords.progressNudge(bytes: bytes)
        if nudge != nil { toldProgress = true }
        return nudge
    }

    private func workflowWarnings(_ workflow: LeadWorkflow) -> [String] {
        var lines: [String] = []
        if let problem = workflow.problem { lines.append("workflow.md: \(problem). Fix it with configure.") }
        if workflow.testCommand == nil {
            lines.append("No test_command: merges run no tests. " + (LeadWorkflow.detectTestCommand(root: root).map {
                "Suggested from the repository: `\($0)`; set it with configure (test_command)."
            } ?? "Set one with configure (test_command)."))
        }
        return lines
    }

    /// The review rules' floor and what's in force, for configure (status has its one line).
    func floorLines(_ workflow: LeadWorkflow) -> [String] {
        guard let floor = workflow.floor else {
            return ["Review rules' floor (the user's, in \(LeadReviewFloor.place)): none recorded yet; VibeSwitcher records it at these values when it next starts this lead. The rules are as workflow.md says."]
        }
        return ["Review rules' floor, set by the user in \(LeadReviewFloor.place) (configure may raise a rule above it, never lower one below it; in force: the floor joined with workflow.md, paths both lists, the rest the stricter):"]
            + floor.lines(workflow, auditModel: auditModel(workflow))
    }

    /// Claude Code's own list of the user's plugins for a worker's or verifier's start (`LeadRuntime.pluginIDs`, run in
    /// a folder of VibeSwitcher's own, never the worktree), kept for status and configure (`pluginListing`).
    func listPlugins(command: String, role: LeadLaunch.Role) -> [String]? {
        guard role != .lead else { return nil }
        let ids = runtime.pluginIDs(command: command)
        pluginListingLock.lock()
        pluginListing = .some(ids)
        pluginListingLock.unlock()
        return ids
    }

    /// Which of the user's plugins team sessions load (team_plugins), as configure and status say it: one line. With
    /// what the last team session's start listed (`pluginListing`): how many of the user's plugins that leaves off, or
    /// that the listing failed and some may still load. Nothing is listed here: before a start, no count.
    func teamPluginsText(_ workflow: LeadWorkflow) -> String {
        let wanted = workflow.teamPlugins.isEmpty ? "none of the user's plugins (team_plugins empty)"
            : workflow.teamPlugins.joined(separator: ", ") + " only"
        let keep = "; the lead and the user's own sessions keep theirs"
        pluginListingLock.lock()
        let listing = pluginListing
        pluginListingLock.unlock()
        switch listing {
        case .none:
            return wanted + keep
        case .some(.none):
            return wanted + " wanted, but Claude Code's plugin list failed at the last team session's start: some of the "
                + "user's plugins (those only it lists, such as ones synced from the account) may still load there" + keep
        case .some(.some(let ids)):
            let known = LeadLaunch.knownPlugins(home: claudeHome, cwd: root, listed: ids)
            let off = LeadLaunch.pluginsOff(role: .worker, allowed: workflow.teamPlugins, known: known).count
            return wanted + "; \(off) of the user's \(known.count) off in their sessions" + keep
        }
    }

    /// Status's line on team sessions' plugins, only when it carries news: team_plugins names some, or the last
    /// listing failed so some may still load. The default (none wanted, listing fine) says nothing: configure shows it.
    func teamPluginsStatusLine(_ workflow: LeadWorkflow) -> String? {
        pluginListingLock.lock()
        let failed = pluginListing == .some(.none)
        pluginListingLock.unlock()
        guard !workflow.teamPlugins.isEmpty || failed else { return nil }
        return "Team sessions' plugins (workers, verifiers): " + teamPluginsText(workflow)
    }

    func workflowText() -> String {
        let workflow = self.workflow
        let raw = LeadWorkflow.load(from: workflowPath)
        let fallback = store.load().baseBranch ?? Worktrees.mainBranch(root: root)
        let detectedInit = LeadWorkflow.detectInitCommand(root: root)
        var lines = ["Workflow settings (.vibeswitcher/workflow.md):",
                     "- test_command: " + (workflow.testCommand.map { "`\($0)`" } ?? "not set: merges run no tests"),
                     "- regression_command: " + (workflow.regressionCommand.map { "`\($0)` (merge runs it after test_command)" } ?? "not set: the incidents' checks (record_incident) run only as part of test_command"),
                     "- init_command: " + (workflow.initCommand.map { "`\($0)`" } ?? "not set" + (detectedInit.map { " (suggested from the repository: `\($0)`)" } ?? "")),
                     "- done_check_command: " + (workflow.doneCheckCommand.map { $0.lowercased() == LeadDoneCheck.off ? "off (a done report runs no check)" : "`\($0)` (a done report runs it first; a failure refuses it)" }
                        ?? "not set: a done report runs test_command filtered to the lint tests and the changed files' suites, when the project has lint tests")
                        + "; done_check_min: \(Self.gb(workflow.doneCheckMinutes))",
                     "- base_branch: " + (raw.baseBranch ?? "not set: \(fallback) (the branch the lead first started on)"),
                     "- remote: " + (workflow.remote ?? "not set: \(LeadRemote.defaultRemote)") + " (fetch_remote and merge_remote sync the base branch with it; push_remote asks the user to push it there)",
                     "- verifier_model: " + (workflow.verifierModel ?? "not set: audits run on \(auditModel(workflow)), another model than the workers' (\(runtime.workerModel(root: root) ?? "Claude's default"))")
                        + " (while Fable is refused at its limit, audits on it automatically fall back to the most capable other model the floor allows)",
                     "- security_audit_model: \(workflow.securityAuditModel) (the important reviews: a sensitive or security audit runs on it, whatever verifier_model says, where the floor allows; now \(auditModel(workflow, security: true)); a guard rail)",
                     "- lead_model: \(workflow.leadModel) (the lead's own, from its next start; Opus while Fable is held back)",
                     "- lead_advisor: \(workflow.leadAdvisor ?? "none") (while the lead runs on Opus)",
                     "- worker_advisor: \(workflow.workerAdvisor ?? "none") (for tasks that set no advisor; advisor: fable marks a task hard)",
                     "- team_plugins: " + teamPluginsText(workflow),
                     "- max_workers: \(workflow.maxWorkers)",
                     "- disk_warning_gb: \(Self.gb(workflow.diskWarningGB)) (the lead is told below this much free space)",
                     "- disk_floor_gb: \(Self.gb(workflow.diskFloorGB)) (start_worker refuses below it)",
                     "- disk_headroom_gb: \(Self.gb(workflow.diskHeadroomGB)) (" + (LoadRunDisk.floorGB(root: root).map { "new workers wait under \(LoadRunDisk.script)'s floor_gb=\(Self.gb($0)) plus this, for the tasks in flight's load checks" } ?? "unused: this project has no \(LoadRunDisk.script)") + ")",
                     "- finished_folders_gb: \(Self.gb(workflow.finishedFoldersGB)) (status warns when finished tasks' folders hold more)",
                     "- archive_targets: \(workflow.archiveTargets.isEmpty ? "(none: only the base)" : workflow.archiveTargets.joined(separator: ", ")) (a kept task whose commits are all in one loses its folder with nothing archived)",
                     "- test_timeout_min: \(Self.gb(workflow.testTimeoutMinutes)) (merge stops init_command and test_command past it, as hung)",
                     "- stall_min: \(Self.gb(workflow.stallMinutes)) (merge, audits and vs-heavy stop a run with no new output and almost no CPU that long, the Mac under load_threshold, as hung\(workflow.stall == nil ? "; 0: off" : ""))",
                     "- task_budget_min: " + (workflow.taskBudgetMinutes > 0 ? "\(workflow.taskBudgetMinutes) (a task's time budget, in minutes of its worker's working time, unless it sets its own)" : "0 (no time budget unless a task sets its own)"),
                     "- heavy_slots: \(heavySlotsText(workflow)) (builds and full test runs at once, Mac-wide: vs-heavy's, merges', audits'; one more waits)",
                     "- audit_finders: \(workflow.auditFinders) (" + (workflow.auditFinders == 1 ? "one verifier per audit" : "finders per audit, on one shared build and test run, with a vote; each counts against mac_max_sessions") + ")",
                     "- audit_nit_cap: \(workflow.auditNitCap) (new Nit findings one audit's vote keeps)"]
        let policy = workflow.mergePolicy.map { "\($0.rawValue) (\($0.meaning))" } ?? "not set: ask the owner once; until then merges are handled as ask_sensitive"
        lines.append("- merge_policy: \(policy)")
        lines.append("- sensitive_paths: \(workflow.sensitiveGlobs.joined(separator: ", "))\(workflow.sensitivePaths == nil ? " (the defaults)" : "")")
        if let strict = workflow.strictPaths {
            lines.append("- strict_paths: \(strict.joined(separator: ", ")) (on a branch touching one, an Important finding the vote left unconfirmed holds the merge too, until you rule on it)")
        }
        lines.append("- codex_verifier: " + workflow.codexVerifier.rawValue)
        lines.append("- auto_advance: " + (workflow.autoAdvance ? "true (finished work moves on by itself: merged, audited, sent back, cleaned up; planned tasks start once their after tasks are done)"
            : "false (you start, audit, merge and clean up each task yourself)"))
        lines.append("- merge_batching: \(workflow.mergeBatching.rawValue) (\(workflow.mergeBatching.meaning))")
        lines.append("- risk_lines: " + (workflow.riskLines > 0 ? "\(workflow.riskLines) (a review none task changing more lines is audited instead of merged)" : "0 (no size trigger)"))
        lines.append("- risk_model: " + (workflow.riskModel ? "true (headless Claude may raise a review none task to audit, from the diff's stat, the contract and REVIEW.md)" : "false (the risk check's deterministic triggers only)"))
        lines.append("- audit_sample_percent: " + (workflow.auditSamplePercent > 0
            ? "\(workflow.auditSamplePercent) (auto_advance audits that share of review none tasks anyway, at random, when they report done)"
            : "0 (no review none task is sampled for audit)"))
        lines.append("- small_task_min: " + (workflow.smallTaskMin > 0
            ? "\(workflow.smallTaskMin) (a review audit task done on its first round in fewer minutes of work, touching no sensitive or strict path and not flagged by the risk check, nor Codex's, nor filed with an audit_reason, merges as review none that round)"
            : "0 (off: review audit tasks are always audited)"))
        lines.append("- handover_idle_min: \(workflow.handoverIdleMinutes), handover_tokens: \(workflow.handoverTokens) "
            + (workflow.handoverIdleMinutes > 0 && workflow.handoverTokens > 0
               ? "(idle that many minutes with that much context, you hand over to a fresh lead: a note, the board, decisions and your last turns; never while the user's Settings › Project lead says lead rotation never)"
               : "(off: no handover at a long idle)"))
        if workflow.watchAppLogs {
            lines.append("- watch_app_logs: true (VibeSwitcher's own freezes, crashes, error lines and daily trend come to you as witness reports)")
        }
        lines += [""] + floorLines(workflow)
        let limits = macLimits()
        lines += ["", "Mac-wide, set by the user in VibeSwitcher's Settings › Performance (not here; configure doesn't set them):",
                  "- load_threshold: \(limits.loadLimitText) (above this load merges wait before testing. Builds and test runs wait for a heavy slot. \(MacLoad.ruleText))",
                  "- memory: start_worker and audit refuse while the Mac is short of memory \(MacMemory.limitsText(limits)) (Mac-wide defaults kept in \(MacLimits.fileName) as memoryPressure and swapOutRate, not in Settings)",
                  "- mac_max_sessions: \(limits.maxSessionsText) (workers and verifiers of all projects on this Mac; start_worker and audit refuse at it)"]
        if !workflow.ignoredKeys.isEmpty { lines.append(Self.ignoredText(workflow)) }
        let warnings = workflowWarnings(workflow)
        if !warnings.isEmpty { lines += [""] + warnings }
        return lines.joined(separator: "\n")
    }

    /// How many of the latest updates the board lists.
    static let boardUpdates = 5

    /// The updates whose title holds `wanted` (or whose id starts with it), each in full, oldest first; nil when none.
    static func updatesText(_ updates: [LeadUpdate], matching wanted: String) -> String? {
        let found = updates.filter { $0.id.hasPrefix(wanted) || $0.title.localizedCaseInsensitiveContains(wanted) }
        guard !found.isEmpty else { return nil }
        return found.map { "Update \($0.id) (\(LeadBoard.clock($0.at))): \($0.title)\n\($0.body)" }.joined(separator: "\n\n")
    }

    /// The board in one bounded line per task, with the open questions and the latest updates; with `task`, that task
    /// in full, with the reports about it.
    func boardText(task wanted: String?) throws -> String {
        // With the archive: every task, as before it, finished ones and all.
        let board = store.loadAll()
        let sessions = (try? listed()).map { Dictionary($0.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) }
        if let wanted, !wanted.isEmpty {
            guard let task = board.task(wanted) else {
                // Not a task: an update, by its title or id (they have no task of their own).
                if let found = Self.updatesText(board.updates, matching: wanted) { return found }
                throw Problem(text: "No task \(wanted) on the board. board without task lists them.")
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            var lines = [String(decoding: try encoder.encode(task), as: UTF8.self)]
            lines.append("\nContract: v\(task.contractRevision)" + (task.staleContract.map { " (its verdict \($0))" } ?? "")
                + (task.auditBrief.map { brief in task.evidence == nil && brief.version < task.contractRevision ? " (its audit's verifiers have v\(brief.version))" : "" } ?? "")
                + (task.waitsForContract ? " (record_incident's generic brief: it doesn't start by itself until update_task changes its contract, or auto_advance: true or start_worker sets it going)" : ""))
            lines.append("Worker: \(Self.agentText(task))" + (task.codexAudit.map { " (\($0))" } ?? ""))
            if let wall = wallText(task) { lines.append(wall) }
            if let evidence = task.evidence { lines.append("Audit: " + auditText(evidence, of: task)) }
            if let followup = task.claudeReaudit { lines.append(followup.text) }
            lines.append("Review: \(task.reviewLevel.rawValue)" + (task.merged.map { $0.unaudited ? " (merged with no audit)" : "" } ?? "")
                + (task.riskRaised.map { " (audited: \($0.reason), raised by the risk check at \($0.commit.prefix(8)))" } ?? "")
                + (task.auditReason.map { " (audit_reason \($0.rawValue): small_task_min never drops it)" } ?? "")
                + (task.smallTask.map { small in
                    " (small task: merged on tests (\(small.minutes) min of work), dropped from audit at \(small.commit.prefix(8))"
                        + (small.restored.map { "; back to audit: \($0)" } ?? "") + ")"
                } ?? ""))
            if let receipt = task.receipt { lines.append("\n" + receipt.line) }
            if let run = task.dryRun { lines.append("Merge dry run: " + run.text(slug: task.slug, base: base)) }
            if let sessions, let ended = Self.endedMember(task, sessions) { lines.append("\nNow: \(ended)") }
            if let released = Self.releasedText(task, sessions) {
                lines.append("\nNow: \(released): its worktree and branch stay; "
                             + (advances(task.slug) ? "findings its verdict sends back go to a fresh worker there (auto_advance), a clean verdict merges with none."
                                : "auto_advance doesn't move it, so start_worker(\(task.slug)) continues there if its verdict sends findings back."))
            }
            // From the vault, where only the task's own worker records it with its done (the board's copy is anyone's).
            if let kept = try? vault.unaudited(root: root, task: task.slug), let commit = kept.reported, let evidence = kept.evidence {
                lines.append("\nIts worker's evidence with its done on \(commit.prefix(8)):")
                lines += evidence.lines
            }
            if let audits = task.audits, !audits.findings.isEmpty || audits.reconsider {
                lines.append("\n" + Self.findingsText(audits, of: task.slug, answers: task.currentAnswers(audits)))
                let hold = ![.done, .reverted].contains(task.status) && !Self.settledStates.contains(task.status) ? self.hold(task.slug, audits) : Hold()
                if !hold.held.isEmpty {
                    lines.append("Held by strict_paths: \(hold.why). merge and auto_advance wait until you dismiss_finding \(hold.held.count == 1 ? "it" : "each"), "
                                 + "add_task(from_finding: …) \(hold.held.count == 1 ? "it" : "one"), or a re-audit closes \(hold.held.count == 1 ? "it" : "them") (the worker's answer accepted).")
                }
                if audits.reconsider, ![.done, .reverted].contains(task.status) { lines.append(Self.reconsiderText(audits, of: task.slug)) }
            }
            if task.auditHeld != nil { lines.append("\nAudit held by the lead (hold_audit): no audit starts until an exception is recorded, or hold_audit: false.") }
            let exceptions = leadNotes(task).lead.filter { $0.recordedException != nil }
            if !exceptions.isEmpty {
                lines.append("\nExceptions (oldest first):")
                lines += exceptions.map { "- \(LeadBoard.clock($0.at)) by \($0.by): \($0.text)" }
            }
            let reports = (board.reports ?? []).filter { $0.task == task.slug }
            lines.append(reports.isEmpty ? "\nNo reports about it on the board." : "\nReports about it (oldest first):")
            lines += reports.map { "- \(LeadBoard.clock($0.at)) \($0.about): \($0.text)" }
            // Those the archive took past the cap too: `board` here is loadAll's.
            let asked = board.questions.filter { $0.task == task.slug }
            if !asked.isEmpty {
                lines.append("\nQuestions about it (oldest first):")
                lines += asked.map { "- [\($0.state.rawValue)] \($0.text)" + ($0.answer.map { " → \($0)" } ?? "") }
            }
            let updates = board.updates.filter { $0.title.contains(task.slug) || $0.body.contains(task.slug) }
            if !updates.isEmpty {
                lines.append("\nUpdates naming it (oldest first):")
                lines += updates.map { "- \(LeadBoard.clock($0.at)) \($0.title): \($0.body)" }
            }
            return lines.joined(separator: "\n")
        }
        var counts: [LeadTask.Status: Int] = [:]
        // Folded tasks count with the merged ones: "12 done (3 folded)"; those cleaned up after failing as abandoned.
        for task in board.tasks { counts[task.status == .folded ? .done : task.isAbandoned ? .abandoned : task.status, default: 0] += 1 }
        let folded = board.tasks.filter { $0.status == .folded }.count
        let tally = LeadTask.Status.allCases.compactMap { state in
            counts[state].map { "\($0) \(state.rawValue)" + (state == .done && folded > 0 ? " (\(folded) folded)" : "") }
        }.joined(separator: ", ")
        var lines = ["Board of \(project) (base \(workflow.base)): \(board.tasks.count) task(s)\(tally.isEmpty ? "" : ": \(tally)"). board(task) shows one in full, with its score."]
        let scorecard = LeadScorecard(board)
        if scorecard.merged > 0 { lines.append(scorecard.line) }
        if let receipts = LeadReceiptTotals.line(board) { lines.append(receipts) }
        if board.tasks.contains(where: { !LeadTeams.isFinished($0) }) { lines.append(Self.reviewLegend) }
        // Under the goals, in their order, then the unsorted (`LeadGoals.grouped`); as before with none.
        lines += LeadGoals.grouped(GoalStore(board: store).load(), lines: board.tasks.map { task in
            let ended = sessions.flatMap { Self.endedMember(task, $0) }
            // A running task whose worker ended reads so, not running.
            let state = ended.map { $0.hasPrefix("worker") ? "worker ended" : "verifier ended" } ?? (task.isAbandoned ? "abandoned" : task.status.rawValue)
            return (task, Self.clip("- \(task.slug) [\(state)] " + String(taskLine(task, sessions, mixed: Self.mixedAgents(board)).dropFirst(task.slug.count + 4)), 200))
        })
        let open = board.openQuestions
        if !open.isEmpty {
            lines.append("\nOpen questions (\(open.count); questions has them in full):")
            lines += open.map { Self.clip("- \($0.short) [\($0.rank.rawValue)] \($0.text)", 200) }
        }
        if !board.updates.isEmpty {
            lines.append("\nLatest updates (\(board.updates.count) in all):")
            lines += board.updates.suffix(Self.boardUpdates).map { Self.clip("- \(LeadBoard.clock($0.at)) \($0.title)", 160) }
        }
        return lines.joined(separator: "\n")
    }

    func sessionsText() -> String {
        let all: [LeadSessionInfo]
        do { all = try listed() } catch { return "The session host can't be read: \(error)" }
        let mine = all.filter { $0.cwd == root || $0.cwd.hasPrefix(root + "/") }
        guard !mine.isEmpty else { return "No window sessions in this project." }
        let board = store.load()
        let date = Date()
        let now = date.timeIntervalSince1970
        return mine.map { session in
            "- \(session.id): \(session.label) — \(session.state(now: date)) — \(session.cwd)"
                + (Self.strandedSince(session, root: root, board: board, now: now).map { " — stranded (task finished \(LeadTeams.hours(now - $0)) ago)" } ?? "")
        }.joined(separator: "\n")
    }

    /// When the task of a worker's or verifier's session that still runs, not working, finished, if over
    /// `LeadTeams.strandedAfter` ago: it has had no job since (VibeSwitcher ends such sessions; this one it couldn't).
    static func strandedSince(_ session: LeadSessionInfo, root: String, board: LeadBoard, now: Double) -> Double? {
        guard session.live, session.status.map({ !$0.hasPrefix("working") }) ?? true,
              [.worker, .verifier].contains(LeadTeams.role(label: session.label)),
              let owner = LeadTeams.root(ofWorktree: session.cwd), (owner as NSString).standardizingPath == (root as NSString).standardizingPath,
              let slug = LeadTeams.task(ofWorktree: session.cwd), let task = board.task(slug), LeadTeams.isFinished(task) else { return nil }
        let finished = LeadTeams.finishedAt(task)
        return now - finished >= LeadTeams.strandedAfter ? finished : nil
    }
}

/// What `LeadAdvance` takes its steps with: the very tools the lead calls (start_worker, audit, merge, message,
/// cleanup), with every check they make, and the lead's own report channel.
extension LeadToolset {
    /// Whether VibeSwitcher moves `slug` on by itself: a lead's loop runs (see `LeadAdvance.running`), workflow.md's
    /// auto_advance is on, the task doesn't opt out, and the lead doesn't hold it (kept, blocked, folded, abandoned).
    func advances(_ slug: String) -> Bool {
        guard LeadAdvance.running(store), workflow.autoAdvance, let task = store.load().task(slug), task.autoAdvance != false else { return false }
        return ![.kept, .blocked, .folded, .abandoned, .reverted].contains(task.status)
    }

    func advanceStart(_ slug: String, when: @escaping (LeadTask) -> Bool, warned: ((String) -> Void)? = nil) throws -> MCPToolResult {
        try startWorker(slug, when: when, warned: warned)
    }
    /// A worker Fable's refusal halted (`halted`), ended and started again in its worktree on the model Fable's place
    /// takes (see `LeadUsageFallback`), told why with `note`: only while the task still has that worker, running.
    func advanceReplace(_ slug: String, halted: String, note: String) throws -> MCPToolResult {
        try startWorker(slug, when: { [.running, .failed].contains($0.status) && $0.worker == halted && $0.stopped != halted },
                        replacing: halted, note: note)
    }
    func advanceAudit(_ slug: String, restarting head: String? = nil) throws -> MCPToolResult { try audit(slug, restart: head != nil, expectedHead: head) }
    /// `locked`: called once the merge holds its locks and is past its refusals, about to wait for its tests.
    func advanceMerge(_ slug: String, locked: (() -> Void)? = nil) throws -> MCPToolResult {
        let merged = try merge(slug, locked: locked)
        records.commitInventory(base: base)
        return merged
    }
    func advanceCleanup(_ slug: String) throws -> MCPToolResult { try cleanup(slug, force: false) }
    /// A kept task's folder, removed only when nothing in it needs an archive (`keptFolderRemovable`).
    func advanceKeptFolder(_ slug: String) throws -> MCPToolResult { try cleanup(slug, force: false, onlyContained: true) }
    /// Merge's own checks of `slug` before its tests (`mergeGate`): nil when it may merge now, else the refusal.
    func advanceGate(_ slug: String) -> String? {
        do { _ = try mergeGate(slug, fetched: try fetchedTip(self.workflow, not: "Not merged (nothing was tested)")); return nil } catch let problem as Problem { return problem.text } catch { return "\(error)" }
    }
    func advanceMessage(_ slug: String, _ text: String, clearDraft: Bool) throws -> (delivered: LeadDelivery.Delivered, result: MCPToolResult) {
        try sent(slug, ["text": text, "clear_draft": clearDraft])
    }
    func advanceTell(_ text: String) throws -> Bool { try tellLead(text, about: LeadAdvance.sender) }
    func advanceReviewNeeded(_ slug: String, commit: String?) -> String? { reviewNeeded(slug, commit: commit, model: true) }
    func advanceHead(_ slug: String) -> String? { branchHead(Worktrees.branch(slug)) }
    func advanceSessions() throws -> [LeadSessionInfo] { try hostSessions("the session host can't be read") }
    func advanceExclusively<T>(_ body: () throws -> T) throws -> T { try exclusively("advance", body) }
    /// `body` while no configure is between writing workflow.md and recording it in the vault.
    func advanceSettled<T>(_ body: () throws -> T) throws -> T { try exclusively("configure", body) }
    /// A merge of `slug` itself is under way (merge's own lock, looked at and let go).
    func mergeUnderWay(_ slug: String) -> Bool {
        guard let lock = FileLock.attempt((store.folder as NSString).appendingPathComponent("run/merge-\(slug).lock")) else { return true }
        lock.release()
        return false
    }

    /// No merge of `slug`, nor into the base branch, is under way (merge's own locks, looked at and let go).
    func mergeIdle(_ slug: String) -> Bool {
        let base = self.base
        let locks = [(store.folder as NSString).appendingPathComponent("run/merge-\(slug).lock"),
                     vault.scratch(root: root, "merge-into-\(LeadVault.hash(base).prefix(16)).lock").path]
        for path in locks {
            guard let lock = FileLock.attempt(path) else { return false }
            lock.release()
        }
        return true
    }
}

/// An audit by several finders (audit_finders 2 or 3), each with its own focus, voted into one verdict and one set
/// of findings, by a rule that needs no model: findings match on file, kind (severity) and line (within
/// `lineTolerance`), and a finding most finders raised is kept open, the rest kept as unconfirmed. An earlier round's
/// finding is closed when most finders say it's fixed or dismissed; an unconfirmed one is confirmed when most raise
/// it again. New Nits beyond the cap are left out, counted. The verdict is each part's majority (the worse one
/// without a majority); an integrity violation any finder reports makes it at least suspect.
public enum LeadAuditVote {
    /// One finder's verdict and findings, as it submitted them.
    public struct Ballot: Codable, Equatable, Sendable {
        /// 1-based.
        public var finder: Int
        public var focus: String
        public var completion: LeadEvidence.Completion
        public var integrity: LeadEvidence.Integrity
        public var summary: String
        public var findings: [LeadFinding.Report]
        /// How its tests went, as it said (optional: ballots from before it was asked have none).
        public var tests: LeadVault.TestRun?
        /// The files outside the boundaries that are its only integrity concern, when it named them.
        public var outsideBoundaries: [String]?
        /// The REVIEW.md rule ids it applied, when it listed them.
        public var rules: [String]? = nil

        public init(finder: Int, focus: String, completion: LeadEvidence.Completion, integrity: LeadEvidence.Integrity,
                    summary: String, findings: [LeadFinding.Report], tests: LeadVault.TestRun? = nil, outsideBoundaries: [String]? = nil,
                    rules: [String]? = nil) {
            self.rules = rules
            self.finder = finder
            self.focus = focus
            self.completion = completion
            self.integrity = integrity
            self.summary = summary
            self.findings = findings
            self.tests = tests
            self.outsideBoundaries = outsideBoundaries
        }

        public var passes: Bool { completion == .complete && integrity == .clean }
    }

    /// How a vote went, kept on the ledger (the board and status show it).
    public struct Outcome: Codable, Equatable, Sendable {
        public var finders: Int
        public var focuses: [String]
        /// New findings most finders raised, and the ones fewer did.
        public var confirmed: Int
        public var unconfirmed: Int
        /// New Nits past audit_nit_cap, left out.
        public var nitsLeftOut: Int
        /// The cap they were held to.
        public var nitCap: Int

        public init(finders: Int, focuses: [String], confirmed: Int, unconfirmed: Int, nitsLeftOut: Int, nitCap: Int) {
            self.finders = finders
            self.focuses = focuses
            self.confirmed = confirmed
            self.unconfirmed = unconfirmed
            self.nitsLeftOut = nitsLeftOut
            self.nitCap = nitCap
        }

        /// "3 finders voted: 2 new findings confirmed, 1 unconfirmed, 2 Nits past audit_nit_cap (5) left out".
        public var text: String {
            var text = "\(finders) finders voted: \(confirmed) new finding\(confirmed == 1 ? "" : "s") confirmed, \(unconfirmed) unconfirmed"
            if nitsLeftOut > 0 { text += ", \(nitsLeftOut) Nit\(nitsLeftOut == 1 ? "" : "s") past audit_nit_cap (\(nitCap)) left out" }
            return text
        }
    }

    /// What a vote gives the ledger and the verdict.
    public struct Result: Equatable, Sendable {
        /// Earlier rounds' findings as voted, and the new ones a majority raised.
        public var reports: [LeadFinding.Report]
        /// New findings fewer than most raised.
        public var unconfirmed: [LeadFinding.Report]
        public var completion: LeadEvidence.Completion
        public var integrity: LeadEvidence.Integrity
        public var summary: String
        public var outcome: Outcome
        /// Failed when any finder's did; passed when one's did and none failed; nil when none said either.
        public var tests: LeadVault.TestRun? = nil
        /// The files outside the boundaries that are the vote's only integrity concern: every finder that wasn't
        /// clean said suspect and named its files. Nil else: any other concern, and the verdict is handled as ever.
        public var outsideBoundaries: [String]? = nil
        /// The REVIEW.md rules any finder applied (nil: none listed them).
        public var rules: [String]? = nil

        public var passes: Bool { completion == .complete && integrity == .clean }
    }

    /// How far apart two finders' lines may be for the same finding (they point at a statement from different ends).
    public static let lineTolerance = 3

    /// More than half of `size`.
    static func majority(_ count: Int, of size: Int) -> Bool { count * 2 > size }

    /// The finders' ballots (one each, `size` in all) voted against the task's ledger as it was before this audit.
    public static func tally(_ ballots: [Ballot], size: Int, ledger: LeadAuditLedger, nitCap: Int) -> Result {
        // Earlier rounds' findings: each finder's word on each, by id (or, raised again, at an unconfirmed one's place).
        var marks: [String: [(finder: Int, report: LeadFinding.Report)]] = [:]
        var order: [String] = []
        struct Group {
            var file: String
            var severity: LeadFinding.Severity
            var line: Int
            var finders: [Int]
            var evidence: String
            var index: Int
            /// The REVIEW.md rule the first finder naming one gave.
            var rule: String?
            /// Others raised at its very place with another severity (the ledger keeps one finding per place).
            var also: [String] = []
        }
        var groups: [Group] = []
        for ballot in ballots {
            for report in ballot.findings {
                let named = report.id.flatMap(ledger.finding)
                    ?? (report.status == .open ? ledger.findings.first { $0.status == .unconfirmed && $0.file == report.file && $0.line == report.line
                        && $0.severity == report.severity } : nil)
                if let finding = named {
                    guard !(marks[finding.id] ?? []).contains(where: { $0.finder == ballot.finder }) else { continue }
                    if marks[finding.id] == nil { order.append(finding.id) }
                    marks[finding.id, default: []].append((ballot.finder, report))
                    continue
                }
                if let at = groups.firstIndex(where: { $0.file == report.file && $0.severity == report.severity
                    && abs($0.line - report.line) <= lineTolerance && !$0.finders.contains(ballot.finder) }) {
                    groups[at].finders.append(ballot.finder)
                    if groups[at].rule == nil { groups[at].rule = report.rule }
                } else {
                    groups.append(Group(file: report.file, severity: report.severity, line: report.line, finders: [ballot.finder],
                                        evidence: report.evidence, index: groups.count, rule: report.rule))
                }
            }
        }

        var reports: [LeadFinding.Report] = []
        for id in order {
            guard let finding = ledger.finding(id), finding.isLive, let said = marks[id] else { continue }
            let fixed = said.filter { $0.report.status == .fixed }, dismissed = said.filter { $0.report.status == .dismissed }
            let open = said.filter { $0.report.status == .open }
            var report = LeadFinding.Report(id: finding.id, severity: finding.severity, file: finding.file, line: finding.line,
                                            evidence: open.first?.report.evidence ?? finding.evidence)
            if majority(fixed.count + dismissed.count, of: size) {
                let closing = fixed.count >= dismissed.count ? fixed : dismissed
                report.status = closing[0].report.status
                report.reason = closing.compactMap(\.report.reason).first
            } else if finding.status == .unconfirmed {
                // Confirmed only when most raise it again; else it stays as it is.
                guard majority(open.count, of: size) else { continue }
            }
            reports.append(report)
        }

        // New findings: confirmed ones first, then the more severe, the more seen, the earlier.
        let rank = { (severity: LeadFinding.Severity) in LeadFinding.Severity.allCases.firstIndex(of: severity) ?? 0 }
        let ranked = groups.sorted { a, b in
            let (confirmedA, confirmedB) = (majority(a.finders.count, of: size), majority(b.finders.count, of: size))
            if confirmedA != confirmedB { return confirmedA }
            if a.severity != b.severity { return rank(a.severity) < rank(b.severity) }
            if a.finders.count != b.finders.count { return a.finders.count > b.finders.count }
            return a.index < b.index
        }
        var kept: [Group] = []
        for group in ranked {
            // At a place a more severe or confirmed one holds, folded into it, so it stays in view; one more severe than
            // what holds its place (it's unconfirmed then: confirmed ones come first) stays a finding of its own, so a
            // severity is never lowered by where it is.
            if let at = kept.firstIndex(where: { $0.file == group.file && $0.line == group.line }),
               rank(group.severity) >= rank(kept[at].severity) {
                kept[at].also.append("also raised here as \(group.severity.rawValue) by \(group.finders.sorted().map { "finder \($0)" }.joined(separator: ", ")): \(group.evidence)")
            } else {
                kept.append(group)
            }
        }
        var nits = 0, nitsLeftOut = 0
        var confirmed: [Group] = [], unconfirmed: [Group] = []
        for group in kept {
            if group.severity == .nit {
                guard nits < nitCap else { nitsLeftOut += 1; continue }
                nits += 1
            }
            if majority(group.finders.count, of: size) { confirmed.append(group) } else { unconfirmed.append(group) }
        }
        let byFocus = Dictionary(ballots.map { ($0.finder, $0.focus) }, uniquingKeysWith: { a, _ in a })
        let who = { (finders: [Int]) in finders.sorted().map { "finder \($0)" + (byFocus[$0].map { " (\($0))" } ?? "") }.joined(separator: ", ") }
        // In the order the finders raised them.
        reports += confirmed.sorted { $0.index < $1.index }.map { group in
            LeadFinding.Report(severity: group.severity, file: group.file, line: group.line,
                               evidence: group.evidence + " [\(group.finders.count) of \(size) finders]" + group.also.map { "; \($0)" }.joined(),
                               rule: group.rule)
        }
        let doubted = unconfirmed.sorted { $0.index < $1.index }.map { group in
            LeadFinding.Report(severity: group.severity, file: group.file, line: group.line,
                               evidence: group.evidence + group.also.map { "; \($0)" }.joined(), status: .unconfirmed,
                               reason: "\(group.finders.count) of \(size) finders saw it: \(who(group.finders))", rule: group.rule)
        }

        let completion = verdict(ballots.map(\.completion), size: size, worse: [.complete, .incomplete, .blocked])
        var integrity = verdict(ballots.map(\.integrity), size: size, worse: [.clean, .suspect, .violation])
        if integrity == .clean, ballots.contains(where: { $0.integrity == .violation }) { integrity = .suspect }
        let outcome = Outcome(finders: size, focuses: ballots.map(\.focus), confirmed: confirmed.count, unconfirmed: unconfirmed.count,
                              nitsLeftOut: nitsLeftOut, nitCap: nitCap)
        let summary = ballots.map { "Finder \($0.finder) (\($0.focus); \($0.completion.rawValue), \($0.integrity.rawValue)): \($0.summary)" }
            .joined(separator: "\n") + "\n" + outcome.text + "."
        let said = ballots.compactMap(\.tests)
        let tests: LeadVault.TestRun? = said.contains(.failed) ? .failed : said.contains(.passed) ? .passed : said.first
        let listed = ballots.compactMap(\.rules)
        return Result(reports: reports, unconfirmed: doubted, completion: completion, integrity: integrity, summary: summary, outcome: outcome, tests: tests,
                      outsideBoundaries: onlyOutsideBoundaries(ballots), rules: listed.isEmpty ? nil : LeadReviewRules.sorted(listed.joined()))
    }

    /// The files of `ballots`' only integrity concern (see `Result.outsideBoundaries`).
    static func onlyOutsideBoundaries(_ ballots: [Ballot]) -> [String]? {
        let concerned = ballots.filter { $0.integrity != .clean }
        guard !concerned.isEmpty, concerned.allSatisfy({ $0.integrity == .suspect && !($0.outsideBoundaries ?? []).isEmpty }) else { return nil }
        return Array(Set(concerned.flatMap { $0.outsideBoundaries ?? [] })).sorted()
    }

    /// What most said; without a majority, the worst any said (`worse`: best first).
    static func verdict<T: Equatable>(_ said: [T], size: Int, worse: [T]) -> T {
        if let most = worse.first(where: { value in majority(said.filter { $0 == value }.count, of: size) }) { return most }
        return said.max { (worse.firstIndex(of: $0) ?? 0) < (worse.firstIndex(of: $1) ?? 0) } ?? worse[worse.count - 1]
    }
}

// MARK: The disk a new worker takes, and the shared build slots (the user's node, 2026-12-05)

extension LeadToolset {
    /// Gives back the build slots (`BuildSlots`) the clones of this project's tasks still claim once they aren't at
    /// work: every task but a running one. Its `--run` takes a free slot again if it builds once more.
    func releaseIdleSlots() {
        for task in store.load().tasks where task.status != .running && task.worktree != nil {
            let given = taskWorktrees(task.slug).flatMap { BuildSlots.release(worktree: $0) }
            if !given.isEmpty {
                try? store.appendProgress("Gave back \(task.slug)'s build slot\(given.count == 1 ? "" : "s") (\(given.map { ($0.slot as NSString).lastPathComponent }.joined(separator: ", "))): it isn't at work")
            }
        }
    }

    /// A task's worktree and its team members' (`<slug>--<name>`, `LeadTeam.joiner`): each may hold a clone's slot.
    func taskWorktrees(_ slug: String) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: worktreesFolder)) ?? []
        return [Worktrees.path(root: root, slug: slug)]
            + names.filter { $0.hasPrefix(slug + LeadTeam.joiner) }.sorted().map { (worktreesFolder as NSString).appendingPathComponent($0) }
    }

    /// Why start_worker refuses with `free` bytes on the worktrees' volume: what a worker here takes (the biggest folder
    /// of a task at work, as last measured: `TaskFolderSizes`) would leave less than disk_floor_gb. It names the finished
    /// tasks' folders to free, biggest first. Nil when there's room, or nothing measured yet (the floor alone holds then):
    /// it reads what status last measured and never starts a measurement (a walk of every task folder) itself.
    func diskTakenRefusal(free: Int64, workflow: LeadWorkflow) -> String? {
        guard let measured = folderSizes.latest else { return nil }
        let board = store.load()
        let sessions = try? listed()
        var atWork: [String: Int64] = [:], finished: [String: Int64] = [:]
        for (name, bytes) in measured.bytes {
            let slug = name.range(of: LeadTeam.joiner).map { String(name[..<$0.lowerBound]) } ?? name
            guard let task = board.task(slug) else { continue }
            let folder = Worktrees.path(root: root, slug: slug)
            let live = sessions.map { $0.contains { $0.live && Self.isInside($0.cwd, folder: folder) } } ?? true
            if task.status == .running { atWork[slug, default: 0] += bytes }
            if LeadTeams.isFinished(task) || ([.kept, .review, .failed, .blocked].contains(task.status) && !live) { finished[slug, default: 0] += bytes }
        }
        guard let biggest = atWork.max(by: { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }),
              free - biggest.value < workflow.diskFloor else { return nil }
        let names = finished.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }.prefix(5)
            .map { "\($0.key) \(DiskSpace.text($0.value))" }
        let first = names.isEmpty ? "no finished task's folder is big; tell the user what else fills the disk"
            : names.joined(separator: ", ") + " (cleanup them; a kept one is archived first)"
        return "Not started: \(DiskSpace.text(free)) free on the volume holding the worktrees, and a worker here takes up to "
            + "\(DiskSpace.text(biggest.value)) (\(biggest.key)'s folder now), which would leave \(DiskSpace.text(max(0, free - biggest.value))), "
            + "under disk_floor_gb (\(Self.gb(workflow.diskFloorGB)) GB in workflow.md). Free first: \(first). "
            + (BuildSlots.used(root: root) ? "Builds of a clone go through the shared build slots (\(BuildSlots.script) --run), not a clone's own build. " : "")
            + "Then start it again."
    }
}
