import Foundation
import VibeCore

/// A project's lead reopened in its same conversation after a host restart (v2-parity gap 10; the app's restart card,
/// `RestartCard.swift`, `RestartReopen` and `LeadController.reopenLead`, for a node).
///
/// **The record.** While a lead runs holding its role, the engine keeps what reopens it in `engine.json`
/// (`EngineState.Reopen`, by root): its host session, Claude's conversation id and transcript (from its hook, as
/// `NodeSessions` checked it), the model and advisor it was started on, and the workers running. A host restart (a
/// reboot) ends the lead; the record stays.
///
/// **The offer.** After the restart, `status`'s notice for the project (`restartNotices`) says, after the accepts it
/// asks for, `vibeswitcher lead ROOT --resume` reopens the lead in its conversation, and which workers ended with it.
///
/// **The reopen.** `vibeswitcher lead ROOT --resume`, in the user's voice, is a lead start like any other (the app's
/// `reopenLead`): the vault's first look refuses it until `config accept` and `base accept`, the grant is fresh and bound
/// to the new session, and the prompt, rules, model and advisor are the start's own. Only the conversation differs:
/// `claude --resume <id>`, with no last turns handed over, and its first message (`notice`) says the host restarted,
/// that its workers and verifiers ended, and which tasks had workers running, on which branch at which commit, to start
/// again with `start_worker` (a worker's conversation isn't resumed: as on the Mac, `start_worker` continues in the task's
/// worktree, its commits kept).
///
/// **What the record can't do.** A worker of the user's uid can write `engine.json`, so the record is only a hint of which
/// conversation to look at: it's taken only for a root the host restart ended a lead of, and only a transcript that
/// checks out (`resumable`): inside the agents' folders (`TranscriptReader.checkedURL`), in Claude's folder for this very
/// repository (not a worktree's, not another project's), named by a conversation id (the record's, when it says one),
/// and started under the lead's name. Anything else is refused, said, and nothing starts.
extension LeadEngine {
    /// Each running lead that holds its role: its reopen record kept current (its conversation once its hook names its
    /// transcript, its board's running workers), written to `engine.json` when it changed. A lead whose hook names no
    /// transcript (the Mac on 2026-12-10: no hook state reached the node's root for any of its sessions, so the record of
    /// a lead that had run for hours named none and `--resume` was refused) has it looked for in Claude's folder for its
    /// root instead (`lookForTranscript`). On `queue`.
    func noteReopen() {
        let hooked = Dictionary((sessions?.sessions ?? []).compactMap { session in session.hostID.map { ($0, session) } },
                                uniquingKeysWith: { $1 })
        let hosted = Dictionary(link.sessions.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        var changed = false
        var unnamed: [(root: String, session: UUID, since: Date)] = []
        for lead in leads.leads.values {
            guard let session = lead.session, lead.bound?.lowercased() == session.uuidString.lowercased() else { continue }
            let root = lead.root
            var record = reopen[root].flatMap { $0.session.lowercased() == session.uuidString.lowercased() ? $0 : nil }
                ?? EngineState.Reopen(session: session.uuidString)
            if let hook = hooked[session] {
                // Its terminal and agent, as this node's scan sees the session the host runs for it.
                record.tty = hook.tty
                record.pid = hook.pid
                record.pidStartedAt = hook.startedAt.timeIntervalSince1970
            }
            if let hook = hooked[session], let path = hook.transcriptPath {
                record.transcript = path
                record.conversation = hook.agentSessionID ?? Self.conversation(ofTranscript: path) ?? record.conversation
            }
            if let board = boards[root] { record.workers = Self.runningWorkers(board) }
            if record.transcript == nil, let since = record.startedAt.map(Date.init(timeIntervalSince1970:)) ?? hosted[session]?.startedAt {
                unnamed.append((root, session, since))
            }
            guard reopen[root] != record else { continue }
            reopen[root] = record
            changed = true
        }
        if noteEndedLeads(hosted: hosted) { changed = true }
        if changed { saveState() }
        for lead in unnamed { lookForTranscript(root: lead.root, session: lead.session, since: lead.since) }
    }

    /// Each recorded lead whose session the host it ran under no longer lists live, for longer than the grace a host going
    /// down takes (as the sessions' offer waits, `OpenSessionsWatch.grace`): ended before the host did (its agent exited,
    /// its terminal closed), so a later host restart doesn't reopen it by itself. One seen live again is cleared. Only
    /// while connected to the host the node last welcomed, and not while stopping. True when a record changed. On `queue`.
    func noteEndedLeads(hosted: [UUID: HostSession]) -> Bool {
        guard link.state == .connected, !stopping, let started = link.hostStartedAt?.timeIntervalSince1970,
              let last = lastHostStart, abs(last - started) <= 0.001 else { return false }
        let now = Platform.Clock.steadyDate()
        var changed = false
        for (root, record) in reopen {
            let live = UUID(uuidString: record.session).flatMap { hosted[$0] }?.isLive == true
            if live {
                reopens.goneSince[root] = nil
                guard record.endedAt != nil else { continue }
                reopen[root]?.endedAt = nil
                changed = true
                continue
            }
            guard record.endedAt == nil else { continue }
            let since = reopens.goneSince[root] ?? now
            reopens.goneSince[root] = since
            guard now.timeIntervalSince(since) >= openSessionsWatch.grace else { continue }
            reopen[root]?.endedAt = Date().timeIntervalSince1970
            reopens.goneSince[root] = nil
            changed = true
        }
        return changed
    }

    /// The owner stops the node (`stop`): its leads ended by them, not by a restart, aren't reopened by the node itself
    /// at the next start (`armReopen`); a typed `lead --resume` still can. On `queue`.
    func noteStoppedLeads() {
        let now = Date().timeIntervalSince1970
        var changed = false
        for (root, record) in reopen where record.endedAt == nil {
            reopen[root]?.endedAt = now
            changed = true
        }
        if changed { saveState() }
    }

    /// How long after a look that found nothing the transcript of the same lead is looked for again.
    static let lookAgainAfter: TimeInterval = 10

    /// The transcript of the lead `session` of `root` looked for where Claude writes it (`TranscriptLocator.claude`: in
    /// its folder for `root`, started under the lead's name, written to since the lead started), off the queue, and kept
    /// in its record, with the conversation its name says, when the record still names that session and no transcript.
    /// Only a hint, as the hook's is: a reopen takes it only once `resumable` checked it. At most one look at a time for a
    /// session, and none sooner than `lookAgainAfter` after the last. On `queue`.
    func lookForTranscript(root: String, session: UUID, since: Date) {
        let now = Platform.Clock.steadyDate()
        if let last = reopens.lookedAt[session], now.timeIntervalSince(last) < Self.lookAgainAfter { return }
        guard reopens.looking.insert(session).inserted else { return }
        reopens.lookedAt[session] = now
        let (name, home) = (Self.leadName(root: root), self.home)
        reads.async({ _ in TranscriptLocator.claude(cwd: root, name: name, startedAt: since, home: home) }) { [weak self] found in
            guard let self else { return }
            self.reopens.looking.remove(session)
            guard let found, let conversation = Self.conversation(ofTranscript: found), var record = self.reopen[root],
                  record.session.lowercased() == session.uuidString.lowercased(), record.transcript == nil else { return }
            record.transcript = found
            record.conversation = conversation
            self.reopen[root] = record
            self.note("lead: the conversation of \(LeadMail.project(of: root))'s lead (\(conversation.prefix(8))) kept for a reopen, from "
                      + "Claude's folder: its hook named no transcript")
            self.saveState()
        }
    }

    /// The lead started in `root` (`session`) on `run`, carrying on `resumed` when it was reopened: its record from now
    /// on, before its hook says anything, with when it started (where its transcript is looked for). On `queue`.
    func noteStarted(root: String, session: UUID, run: LeadLaunch.Run, resumed: (conversation: String, transcript: String)?) {
        var record = EngineState.Reopen(session: session.uuidString, conversation: resumed?.conversation, transcript: resumed?.transcript,
                                        model: run.model, advisor: run.advisor, workers: boards[root].map(Self.runningWorkers) ?? [])
        record.startedAt = Date().timeIntervalSince1970
        reopen[root] = record
        saveState()
    }

    /// What `status`'s host-restart notice for `root` ends with: the reopen, when the record names a conversation,
    /// else a fresh start. On `queue`.
    func reopenStep(root: String) -> String {
        guard let record = reopen[root], let conversation = record.conversation else { return "`vibeswitcher lead \(ShellWord.quote(root))`" }
        var step = "`vibeswitcher lead \(ShellWord.quote(root)) --resume` to reopen its lead in its same conversation (\(ConfigSeal.inert(conversation, limit: 40)))"
        if !record.workers.isEmpty {
            step += ", told that its worker\(record.workers.count == 1 ? "" : "s") on "
                + record.workers.map { "\(ConfigSeal.inert($0.task, limit: 80)) (\(ConfigSeal.inert($0.branch, limit: 120)))" }.joined(separator: ", ")
                + " ended, to start again from \(record.workers.count == 1 ? "its branch" : "their branches")"
        }
        return step + ", or `vibeswitcher lead \(ShellWord.quote(root))` for a fresh lead"
    }

    /// Why `--resume` can't reopen `root`'s lead, before anything is asked of git or the vault; nil when the host restart
    /// ended a lead there and the record names its transcript (checked off the queue, `resumable`). On `queue`.
    func reopenRefusal(root: String) -> String? {
        let project = LeadMail.project(of: root)
        guard hostRestart?.gone.contains(root) == true else {
            return "no session host restart ended a lead of \(project) since one last started: --resume reopens only that lead "
                + "(`vibeswitcher lead \(ShellWord.quote(root))` starts one, or shows the one running)"
        }
        guard reopen[root]?.transcript != nil else {
            return "the node kept no conversation for the lead of \(project) that the restart ended (its hooks never named its transcript): "
                + "`vibeswitcher lead \(ShellWord.quote(root))` starts a fresh lead"
        }
        return nil
    }

    /// The conversation a reopen of `root`'s lead carries on, from its record: its id and its transcript, or why it's
    /// refused. The transcript must be a regular `.jsonl` inside the agents' folders in `home`
    /// (`TranscriptReader.checkedURL`), Claude's, in Claude's folder for `root` itself, named `<conversation id>.jsonl` (the
    /// record's id, when it says one), and started under the lead's name (`lead-<project>`, as `--name` writes it).
    static func resumable(_ record: EngineState.Reopen?, root: String, home: String) -> Result<(conversation: String, transcript: String), Refused> {
        let project = LeadMail.project(of: root)
        func refused(_ why: String) -> Result<(conversation: String, transcript: String), Refused> {
            .failure(Refused("the lead of \(project) wasn't reopened: \(why); `vibeswitcher lead \(ShellWord.quote(root))` starts a fresh lead"))
        }
        guard let record, let path = record.transcript else { return refused("the node kept no conversation for it") }
        let shown = ConfigSeal.inert(path, limit: 200)
        guard let (url, format) = TranscriptReader.checkedURL(path, home: home), format == .claude else {
            return refused("its recorded transcript \(shown) isn't a Claude transcript inside the agents' folders")
        }
        let projects = URL(fileURLWithPath: home).appendingPathComponent(".claude/projects").resolvingSymlinksInPath()
        let spellings = [root, (root as NSString).standardizingPath, URL(fileURLWithPath: root).resolvingSymlinksInPath().path]
        let folders = Set(spellings.map { projects.appendingPathComponent(RecentProjects.claudeSlug(for: $0)).path })
        guard folders.contains(url.deletingLastPathComponent().path) else {
            return refused("its recorded transcript \(shown) isn't in Claude's folder for \(root)")
        }
        guard let conversation = conversation(ofTranscript: url.path) else {
            return refused("its recorded transcript \(shown) isn't named by a conversation id")
        }
        if let said = record.conversation, said.lowercased() != conversation.lowercased() {
            return refused("its recorded conversation \(ConfigSeal.inert(said, limit: 40)) isn't the one its transcript holds")
        }
        let name = leadName(root: root)
        let needles = ["\"agentName\":\"\(name)\"", "\"customTitle\":\"\(name)\""].map { Data($0.utf8) }
        guard let ends = edges(of: url), needles.contains(where: { ends.range(of: $0) != nil }) else {
            return refused("its recorded transcript \(shown) isn't the conversation of a lead started as \(name)")
        }
        return .success((conversation, url.path))
    }

    /// The name a lead of `root` is started with (`--name`).
    static func leadName(root: String) -> String { "lead-\(Slug.make((root as NSString).lastPathComponent, taken: []))" }

    /// The conversation id a Claude transcript's name says (`<id>.jsonl`), when it's one.
    static func conversation(ofTranscript path: String) -> String? {
        let url = URL(fileURLWithPath: path)
        guard url.pathExtension == "jsonl" else { return nil }
        let stem = url.deletingPathExtension().lastPathComponent
        return UUID(uuidString: stem) != nil ? stem : nil
    }

    /// The conversation a Codex rollout's name gives (`rollout-<when>-<id>.jsonl`: its last 36 characters), only for a
    /// Codex transcript inside Codex's sessions folder (`TranscriptReader.checkedURL` says `.codex`); nil for anything
    /// else, a file so named among Claude's transcripts included. Never `conversation(ofTranscript:)`'s, which the lead's
    /// resume and Claude's sessions take: only the user's own Codex sessions (`SessionReopen.swift`) ask this.
    static func conversation(ofCodexRollout path: String, home: String) -> String? {
        guard let (url, format) = TranscriptReader.checkedURL(path, home: home), format == .codex, url.pathExtension == "jsonl" else { return nil }
        let stem = url.deletingPathExtension().lastPathComponent
        guard stem.hasPrefix("rollout-"), stem.count > 44 else { return nil }
        let id = String(stem.suffix(36))
        return UUID(uuidString: id) != nil && stem.dropLast(36).hasSuffix("-") ? id : nil
    }

    /// The board's workers that were running: each task's worker not stopped nor released, with its branch.
    static func runningWorkers(_ board: LeadBoard) -> [EngineState.Reopen.Worker] {
        working(board).compactMap { task in
            task.worker.map { EngineState.Reopen.Worker(task: task.slug, session: $0, branch: task.branch ?? Worktrees.branch(task.slug)) }
        }
    }

    private static func working(_ board: LeadBoard) -> [LeadTask] {
        board.tasks.filter { $0.status == .running && $0.worker != nil && $0.worker != $0.stopped }
    }

    /// The one message a reopened lead starts with (the app's `RestartReopen.leadNotice`, for a node): the host restarted
    /// and its team ended, the tasks that had workers running with each one's branch and the commit it's at (read in
    /// `root`), and the tasks whose verifier was checking. From the board as the restart left it. Off the engine's queue
    /// (git).
    /// `automatic`: the node reopened it by itself once it was unlocked (`reopenEndedLeads`), not the user's `--resume`.
    static func notice(board: LeadBoard, root: String, automatic: Bool = false) -> String {
        let checking = board.tasks.filter { $0.status == .review && !$0.awaitedVerifiers.isEmpty }
        var text = "This node's session host restarted (the machine did, or the host was), and it ended with every session in it: "
            + "your workers and verifiers aren't running any more. "
            + (automatic ? "The node reopened you in your same conversation by itself once it was unlocked after the restart, on a "
                + "fresh grant (its restart_reopens_leads setting): nobody typed this."
               : "The user reopened you in your same conversation, on a fresh grant: the host's vault started over, and the user "
                + "accepted the config and the base again.")
        let working = working(board)
        if working.isEmpty {
            text += " No task had a worker running."
        } else {
            text += " Tasks whose worker ended with it: " + working.map { task -> String in
                let branch = task.branch ?? Worktrees.branch(task.slug)
                let head = Git.run(["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)^{commit}"], in: root)
                let at = head.ok && !head.output.isEmpty ? " at \(head.output.prefix(12))" : ", which isn't there"
                return "\(ConfigSeal.inert(task.slug, limit: 80)) (\(ConfigSeal.inert(task.title, limit: 120))) on branch "
                    + "\(ConfigSeal.inert(branch, limit: 120))\(at)"
            }.joined(separator: ", ") + ". Restart each with start_worker: it continues in the task's existing worktree, its commits kept."
        }
        if !checking.isEmpty {
            text += " Tasks whose verifier was checking: " + checking.map { ConfigSeal.inert($0.slug, limit: 80) }.joined(separator: ", ")
                + "; audit starts it again."
        }
        return text + " Check the board first."
    }

    /// The first and last 64 KB of a file, where Claude writes the session's name (`TranscriptLocator`'s read).
    static func edges(of url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let limit = 64 * 1024
        guard var data = try? handle.read(upToCount: limit), let size = try? handle.seekToEnd() else { return nil }
        if size > UInt64(limit) {
            let from = max(UInt64(limit), size - UInt64(limit))
            if (try? handle.seek(toOffset: from)) != nil, let end = try? handle.readToEnd() { data.append(end) }
        }
        return data
    }
}

/// What the engine keeps for reopening leads after a host restart, on its queue: the transcript looks under way
/// (`lookForTranscript`), the automatic reopens under way, when one the project's first look held is tried again, and
/// the notice each one that started a fresh lead left (`reopenEndedLeads`).
final class LeadReopens {
    var looking: Set<UUID> = []
    var lookedAt: [UUID: Date] = [:]
    var underWay: Set<String> = []
    var retryAt: [String: Date] = [:]
    var notices: [String: String] = [:]
    /// When each recorded lead's session was first seen not live under the host that runs (`noteEndedLeads`).
    var goneSince: [String: Date] = [:]
    /// The held messages carried from an ended lead's inbox, by root (`EngineState.carried`, `holdCarried`).
    var carried: [String: [String]] = [:]
}

/// The leads a host restart ended, reopened by the node itself once it's unlocked (2026-12-10: after the Mac restarted,
/// `lead --resume` was refused, the ethpq lead was started fresh by hand, and its 123 inbox messages stayed on the old
/// session).
///
/// **When.** At the welcome that brings the host restart (`hostRestarted`): on the Mac the host takes no connection
/// until its record is unlocked (`vibeswitcher start`, Touch ID), so nothing here runs while the node is locked, and
/// `unlocked` is asked again before each start. Only the roots whose lead ran under the host that just ended and that
/// have a reopen record (`Restart.reopening`, kept in `engine.json`), never a project an earlier restart ended, one the
/// user ended (`leadEnded` drops its record), or one that only had messages held.
///
/// **How.** Through `startLead(resume:)`, as `vibeswitcher lead ROOT --resume` does: one start per root at a time
/// (`begin`'s `starting`), so a typed `--resume` racing this one ends in one lead; the vault's first look, the grant and
/// every check of `resumable` on the recorded transcript as they are, nothing dropped or widened. A record without a
/// transcript (an older one) has it looked for in Claude's folder first (`TranscriptLocator`), since the old host
/// started; what's found is a hint `resumable` checks like any other. A record that fails them gets a fresh lead, which
/// takes the old lead's inbox (`inherit`, under `reopenedLead`'s checks), and one notice naming the lead and why.
///
/// **A first look owed** (config held or no head recorded: the vault's gate, unchanged) refuses the start and draws its
/// cards, as a typed start does; the reopen is tried again every `retryEvery` until a lead starts there, so accepting
/// those cards is all it takes. `restart_reopens_leads` off: nothing here runs, and `status` offers `--resume` as before.
extension LeadEngine {
    /// `settings.plist`'s key for the node's `restart_reopens_leads` (on unless set off).
    static let reopenSettingKey = "restartReopensLeads"

    /// Whether the node reopens the leads a host restart ended by itself (`restart_reopens_leads`).
    static func reopensByItself(_ store: (any SettingsStore)?) -> Bool { store?.object(forKey: reopenSettingKey) as? Bool ?? true }

    /// The node's own, or a test's.
    var reopensByItself: Bool { options.reopensByItself ?? Self.reopensByItself(NodeSettings.Files(root: root).preferences) }

    /// The host opened for this server and welcomed it: on the Mac only once its record is unlocked.
    var unlocked: Bool { options.unlockedForTests?() ?? (link.state == .connected) }

    /// How long a reopen the project's first look held waits before it's tried again.
    static let retryEvery: TimeInterval = 30

    /// At a host restart (`hostRestarted`): the roots in `ended` (their lead ran under the host that ended) with a reopen
    /// record are the ones the node reopens by itself, kept in the restart. On `queue`.
    func armReopen(ended: Set<String>, waiting: Set<String> = []) {
        reopens.notices = [:]
        reopens.retryAt = [:]
        guard reopensByItself else { return }
        // Only a lead that ran until the host ended: not one that ended before it, nor one the owner's `stop` ended.
        // A reopen the restart before still waited on (its first look) waits on here too.
        let roots = ended.filter { reopen[$0].map { $0.endedAt == nil } == true }
            .union(waiting.filter { reopen[$0] != nil }).sorted()
        guard !roots.isEmpty else { return }
        hostRestart?.reopening = roots
        note("lead: the node reopens the lead\(roots.count == 1 ? "" : "s") of \(roots.map { LeadMail.project(of: $0) }.joined(separator: ", ")) "
             + "by itself (restart_reopens_leads)")
    }

    /// Each lead the restart ended that the node reopens by itself and isn't under way: its transcript looked for when
    /// its record names none, checked (`resumable`), then started in its same conversation, or fresh with the old inbox
    /// when it doesn't check out. Nothing while the node is locked, stopping, or the setting is off. At each welcome and
    /// refresh. On `queue`.
    func reopenEndedLeads(start: ((_ root: String, _ resume: Bool, _ done: @escaping (StartOutcome) -> Void) -> Void)? = nil) {
        guard let restart = hostRestart, let roots = restart.reopening, !roots.isEmpty, unlocked, !stopping else { return }
        guard reopensByItself else {
            note("lead: restart_reopens_leads is off: the leads the restart ended aren't reopened by the node")
            hostRestart?.reopening = nil
            return saveState()
        }
        let now = Platform.Clock.steadyDate()
        for root in roots where !reopens.underWay.contains(root) {
            guard restart.gone.contains(root), let record = reopen[root] else {
                endReopen(root)
                continue
            }
            if let due = reopens.retryAt[root], now < due { continue }
            reopens.underWay.insert(root)
            let (home, name, since) = (self.home, Self.leadName(root: root),
                                       Date(timeIntervalSince1970: record.startedAt ?? restart.before))
            reads.async({ _ -> (record: EngineState.Reopen, checked: Result<(conversation: String, transcript: String), Refused>) in
                var record = record
                if record.transcript == nil, let found = TranscriptLocator.claude(cwd: root, name: name, startedAt: since, home: home),
                   let conversation = Self.conversation(ofTranscript: found) {
                    record.transcript = found
                    record.conversation = conversation
                }
                return (record, Self.resumable(record, root: root, home: home))
            }) { [weak self] looked in
                guard let self else { return }
                if looked.record != record, self.reopen[root] == record {
                    self.reopen[root] = looked.record
                    self.saveState()
                    self.listGoneProjects()
                }
                var resume = false
                var why: String?
                switch looked.checked {
                case .success: resume = true
                case .failure(let refused): why = refused.description
                }
                let done: (StartOutcome) -> Void = { [weak self] outcome in
                    self?.queue.async { self?.reopenFinished(root: root, resume: resume, why: why, outcome) }
                }
                if let start = start ?? self.options.reopenStartForTests { return start(root, resume, done) }
                self.startLead(folder: root, goal: nil, takeHead: false, replace: false, resume: resume, automatic: true, inherit: !resume,
                               completion: done)
            }
        }
    }

    /// What became of the node's own reopen of `root` (`resume`: in its same conversation; `why`: why it couldn't be).
    /// On `queue`.
    func reopenFinished(root: String, resume: Bool, why: String?, _ outcome: StartOutcome) {
        reopens.underWay.remove(root)
        let project = LeadMail.project(of: root)
        switch outcome {
        case .started:
            endReopen(root)
            if let why {
                reopens.notices[root] = "the node started a fresh lead for \(project) (\(root)) after the restart, not its lead in its same "
                    + "conversation: \(why)"
                note("lead: \(reopens.notices[root] ?? "")")
            } else {
                note("lead: reopened the lead of \(project) in its same conversation by itself after the restart")
            }
        case .shown, .waiting:
            // A lead runs there already (a typed start came first), or the start waits for the host's welcome and goes on then.
            endReopen(root)
        case .refused(let text):
            if firstLooksOwed[root] != nil {
                if reopens.retryAt[root] == nil {
                    note("lead: the reopen of \(project) waits for its first look (the cards on its page): it goes on by itself once they're accepted")
                }
                reopens.retryAt[root] = Platform.Clock.steadyDate().addingTimeInterval(Self.retryEvery)
                return
            }
            endReopen(root)
            // A typed `lead --resume` came first and its lead runs: nothing to say.
            if let lead = leads.leads[NodeIds.project(root: root)], lead.session != nil { return }
            reopens.notices[root] = "the node couldn't reopen the lead of \(project) (\(root)) after the restart: \(text)"
            note("lead: \(reopens.notices[root] ?? "")")
        }
    }

    /// `root` is no longer one the node reopens by itself. On `queue`.
    private func endReopen(_ root: String) {
        reopens.retryAt[root] = nil
        guard var restart = hostRestart, let roots = restart.reopening, roots.contains(root) else { return }
        let left = roots.filter { $0 != root }
        restart.reopening = left.isEmpty ? nil : left
        hostRestart = restart
        saveState()
    }

    /// Whether the agent `pid` a reopen record names still runs, for `reopenedLead`'s take: a live process by that pid,
    /// unless the record says when its agent started (`pidStartedAt`) and the process by that pid now started at another
    /// time: after a reboot the old lead's pid is often another process's (2026-12-10: the fresh ethpq lead got the pid
    /// 7028), which said "the old lead runs" and left its inbox where it was. A process whose start can't be told counts
    /// as running, as before.
    static func oldAgentRuns(_ pid: Int32, startedAt: Double?) -> Bool {
        guard kill(pid, 0) == 0 || errno == EPERM else { return false }
        guard case .record(let info) = Platform.Processes.record(pid) else { return true }
        // Another user's process (root's, the system's, after a reboot) isn't the user's old agent.
        guard info.uid == geteuid() else { return false }
        guard let startedAt else { return true }
        let now = TimeInterval(info.start.tv_sec) + TimeInterval(info.start.tv_usec) / 1e6
        return abs(now - startedAt) <= 3
    }

    /// The messages taken from the inbox of the lead a host restart ended (`prepare`, before the new lead runs), held for
    /// `root`'s lead: delivered to it one after another as every held message is (`deliverHeld`), each once (withdrawn
    /// from the old inbox as taken), kept through a host restart (`hostRestarted`) and at rest. Carried messages go
    /// first: what's held besides came after the restart, so after them. These go ahead of an earlier carry's rest:
    /// after a second restart they were posted to the lead between, unread, before those. A post under way keeps its
    /// order, which its completion finds it by (after a restart it finds no lead and stays held), and the rest are
    /// numbered around it: below it from its own, above it from the next free place, so none meets another's. Told as one
    /// change. On `queue`.
    func holdCarried(root: String, _ messages: [SteerMessage]) {
        guard !messages.isEmpty else { return }
        let project = NodeIds.project(root: root)
        let before = Set(reopens.carried[root] ?? [])
        let held = leads.held[project] ?? []
        let fresh = messages.map { LeadStore.Held(text: $0.text, from: $0.from) }
        let ordered = fresh + held.filter { before.contains($0.id) } + held.filter { !before.contains($0.id) }
        let posting = sendingHeld.contains(root) ? held.first : nil
        let anchor = posting.flatMap { sent in ordered.firstIndex { $0.id == sent.id } }
        var renumbered: [LeadStore.Held] = []
        for (index, message) in ordered.enumerated() {
            var placed = message
            if let anchor, let order = posting?.order {
                placed.order = index < anchor ? order - (anchor - index) : index == anchor ? order : leads.next()
            } else {
                placed.order = leads.next()
            }
            renumbered.append(placed)
        }
        leads.replaceHeld(root: root, with: renumbered)
        reopens.carried[root] = fresh.map(\.id) + held.map(\.id).filter(before.contains)
        saveState()
    }

    /// `reopens.carried` as `engine.json` keeps it: only the ids still held.
    var carriedAtRest: [String: [String]]? {
        let held = Set(leads.held.values.flatMap { $0.map(\.id) })
        let atRest = reopens.carried.mapValues { $0.filter(held.contains) }.filter { !$0.value.isEmpty }
        return atRest.isEmpty ? nil : atRest
    }

    /// `status`'s notices of the node's own reopens that couldn't take the lead's conversation.
    var reopenByItselfNotices: [String] { reopens.notices.sorted { $0.key < $1.key }.map(\.value) }
}
