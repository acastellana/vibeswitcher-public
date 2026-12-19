import Foundation

/// Independent sources the vault checks at verifier bind. Only an observed worker argument
/// or a sealed worker_model may be offered as a one-commit exception.
public struct AuditFloorBasis: Codable, Equatable, Sendable {
    let workerModels: Set<String>
    public let bindExclusions: Set<String>
    public let accountDefault: String?
}

enum AuditEligibility: Equatable {
    case free, worker, accountDefault, projectSettings, refused, limited, unknown, unknownWorker

    var reason: String {
        switch self {
        case .free: return "available independently"
        case .worker: return "host-recorded worker model or sealed worker_model"
        case .accountDefault: return "the account default excluded at verifier bind"
        case .projectSettings: return "bind exclusion without a host-recorded worker argument (project settings or an older launch)"
        case .refused: return "provider refused this model"
        case .limited: return "provider confirmed a usage limit"
        case .unknown, .unknownWorker: return "this login's access is unconfirmed"
        }
    }
}

/// The user's approvals of held merges (workflow.md's merge_policy, ask_sensitive or ask_all): kept in the vault, bound
/// to the project, the task and the full commit, and written by the app only, when you answer "Approve <commit>" in
/// it. The board's copy of your answer is for showing: board.json is in the project's `.vibeswitcher` folder, which
/// the lead and its workers can write (Bash isn't held by the roles' deny rules), so merge doesn't take an approval
/// from it.
extension LeadVault {
    /// The commit an answer approves (`LeadWorkflow.approval(of:)`): a whole one, 40 hex digits (64 in a SHA-256
    /// repository), lowercased; nil when the answer approves none.
    public static func approvedCommit(in answer: String) -> String? {
        let words = answer.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isWhitespace)
        guard words.count == 2, words[0].caseInsensitiveCompare("Approve") == .orderedSame else { return nil }
        let commit = words[1].lowercased()
        return isFullCommit(commit) ? commit : nil
    }

    static func isFullCommit(_ commit: String) -> Bool {
        (commit.count == 40 || commit.count == 64) && commit.allSatisfy { $0.isHexDigit }
    }

    /// The user approved merging `task` at `commit` (the app only).
    public func approve(root: String, task: String, commit: String) throws {
        _ = try call(.approve(root: root, task: task, commit: commit))
    }

    /// Whether the user approved merging `task` at exactly `commit`, as the app recorded it here.
    public func approved(root: String, task: String, commit: String) throws -> Bool {
        guard case .approved(let approved) = try call(.approved(root: root, task: task, commit: commit)) else { throw Self.unexpected }
        return approved
    }

    /// An answer allowing a model to audit a task at one commit, the floor having left none (`LeadToolset
    /// .askWhichModelAudits`'s options): "Audit <task> at <commit> on <model>"; nil otherwise.
    public static func auditGrant(in answer: String) -> (task: String, commit: String, model: String)? {
        let words = answer.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isWhitespace).map(String.init)
        guard words.count == 6, words[0].caseInsensitiveCompare("Audit") == .orderedSame, words[2].lowercased() == "at", words[4].lowercased() == "on",
              words[3].count >= 7, words[3].allSatisfy(\.isHexDigit), let family = WorkerLaunch.family(of: words[5]) else { return nil }
        return (words[1], words[3].lowercased(), family)
    }

    /// Your answer to `question` when it allows a model to audit a task (`auditGrant`), recorded in the vault by the app
    /// (a merge approval's way), only when the answer is one of the question's options, names the task the question is
    /// about, and the question is one the lead's audit asked (the vault's `AuditOffer` for it, at that commit). What to
    /// tell the user ("recorded: …"), or why it wasn't; nil when the answer allows nothing.
    /// `home`: where Claude Code's default is read when the floor names no worker_model (the account's).
    public func recordAuditGrant(_ answer: String, of question: LeadQuestion, root: String, home: String = VibePaths.accountHome,
                                 probe: (String) -> LeadModelLaunches.Access = { _ in .inconclusive }) -> String? {
        guard question.state == .answered else { return nil }
        guard let grant = Self.auditGrant(in: answer) else {
            guard question.options.contains(answer), question.options.contains(where: { Self.auditGrant(in: $0) != nil }),
                  let offer = auditOffer(root: root, question: question.id) else { return nil }
            return "No model was allowed to audit \(offer.task): this option does not authorize one audit at the current commit. Retry audit(\(offer.task)) for the current card."
        }
        let refused = "No model was allowed to audit \(grant.task): "
        guard question.options.contains(where: { $0.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(answer.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame }) else {
            return refused + "the answer isn't one of the question's options. Retry audit(\(grant.task)) for the current card."
        }
        guard question.task == grant.task else { return refused + "the question isn't about \(grant.task). Retry audit(\(grant.task)) for the current card." }
        guard question.proposal == nil, question.decideBy == nil else { return refused + "the question carries a proposal or a timer, which the audit's never does. Retry audit(\(grant.task)) for the current card." }
        let digest = AuditOffer.questionDigest(text: question.text, options: question.options)
        guard let offer = auditOffer(root: root, question: question.id), offer.task == grant.task,
              offer.commit.hasPrefix(grant.commit), offer.digest == digest else {
            return refused + "that question isn't the one the audit asked for this commit. Retry audit(\(grant.task)) for the current card."
        }
        let account = AccountUsageStore(home: home).activeAccount()?.id
        if grant.model == "mythos", account == nil { return refused + "the host could not identify the active login. Sign in to Claude and retry audit(\(grant.task))." }
        if let why = Self.modelLeft(root: root, task: grant.task, commit: offer.commit, granted: grant.model, vault: self, probe: probe) { return refused + why }
        guard account == AccountUsageStore(home: home).activeAccount()?.id else { return refused + "the login changed during the model checks. Retry audit(\(grant.task)) under the intended login." }
        do {
            _ = try call(.allowAuditModel(root: root, task: grant.task, commit: grant.commit, model: grant.model, question: question.id, digest: digest))
        } catch {
            return refused + "\(error). Retry audit(\(grant.task)) for the current card."
        }
        return "Recorded: \(grant.task) may be audited on \(grant.model) at \(grant.commit.prefix(12)), by its next audit only."
    }

    public func auditFloorBasis(root: String, task: String) -> AuditFloorBasis? {
        guard case .auditFloor(let basis)? = try? call(.allowanceExclusions(root: root, task: task)) else { return nil }
        return basis
    }

    /// One policy for the question and its answer. The node repeats provider checks at answer time.
    func auditEligibility(root: String, task: String, explicit: String? = nil, probe: (String) -> LeadModelLaunches.Access) -> [(String, AuditEligibility)]? {
        guard let basis = auditFloorBasis(root: root, task: task) else { return nil }
        var models = LeadWorkflow.byCapability + [LeadWorkflow.lastResortAuditModel]
        if let family = WorkerLaunch.family(of: explicit), !models.contains(family) { models.append(family) }
        return models.map { model in
            if !basis.workerModels.contains(model), basis.accountDefault == model { return (model, .accountDefault) }
            switch probe(model) {
            case .refused: return (model, .refused)
            case .limited: return (model, .limited)
            case .inconclusive: return (model, basis.workerModels.contains(model) ? .unknownWorker : .unknown)
            case .usable:
                if basis.workerModels.contains(model) { return (model, .worker) }
                return (model, basis.bindExclusions.contains(model) ? .projectSettings : .free)
            }
        }
    }

    static func allowanceHold(_ choices: [(String, AuditEligibility)]?, root: String, task: String) -> String? {
        guard let choices else { return "The host could not read the audit floor. Run `vibeswitcher set \(ShellWord.quote(root)) floor_worker_model MODEL` with the actual worker model, then retry audit(\(task))." }
        for (model, state) in choices {
            switch state {
            case .free: return "\(model) is free for its audit by the vault's record. Retry audit(\(task), retry_refused_models: true) to use it."
            case .projectSettings: return "\(model) is excluded at bind, but only project settings or an older launch record support that exclusion. Start a fresh task from a revision without the \(model) override in .claude/settings.json or .claude/settings.local.json so the host can record its actual worker launch."
            case .unknown: return "The host could not verify whether \(model) is available with user and project settings disabled. Check access with claude --setting-sources '' --model \(model), then retry audit(\(task))."
            default: continue
            }
        }
        return nil
    }

    static func modelLeft(root: String, task: String, commit: String, granted: String, vault: LeadVault,
                          probe: (String) -> LeadModelLaunches.Access) -> String? {
        let head = Git.run(["rev-parse", "--verify", "--quiet", "refs/heads/" + Worktrees.branch(task)], in: root)
        guard head.ok, head.output.lowercased().hasPrefix(commit) else { return "The branch moved. Retry audit(\(task)) for its new commit." }
        let choices = vault.auditEligibility(root: root, task: task, probe: probe)
        if let why = allowanceHold(choices, root: root, task: task) { return why }
        guard let state = choices?.first(where: { $0.0 == granted })?.1 else {
            return "The audit policy has no \(granted) model. Retry audit(\(task)) for the current options."
        }
        guard state == .worker else {
            return "\(granted) cannot receive this allowance (\(state.reason)). Retry audit(\(task)) for the current options."
        }
        return nil
    }

    /// Your answer to `question`, as the app records it after the board took it (`LeadBoard.answer` said `.answered`):
    /// when it approves a commit, the approval goes to the vault for each task whose branch (agent/<slug>) is at that
    /// commit now (the one merge holds back is). The tasks it was recorded for; nil when the answer approves nothing.
    /// An answer allowing a model to audit a task is recorded too (`recordAuditGrant`, which says what it recorded).
    @discardableResult
    public func recordApproval(_ answer: String, of question: LeadQuestion, root: String,
                               probe: (String) -> LeadModelLaunches.Access = { _ in .inconclusive }) throws -> [String]? {
        guard question.state == .answered else { return nil }
        if Self.auditGrant(in: answer) != nil {
            _ = recordAuditGrant(answer, of: question, root: root, probe: probe)
            return nil
        }
        guard let commit = Self.approvedCommit(in: answer) else { return nil }
        let refs = Git.run(["for-each-ref", "--points-at", commit, "--format=%(refname:short)", "refs/heads/agent/"], in: root)
        guard refs.ok else { throw Refused("Couldn't tell which task's branch is at \(commit.prefix(8)) (\(refs.error)).") }
        let tasks = refs.output.split(whereSeparator: \.isNewline).map { String($0.dropFirst("agent/".count)) }.filter { !$0.isEmpty }
        for task in tasks { try approve(root: root, task: task, commit: commit) }
        return tasks
    }
}
