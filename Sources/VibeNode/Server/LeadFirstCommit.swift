import Foundation
import VibeCore

/// `lead` with `firstCommit` (the Mac's `vibeswitcher lead FOLDER --init`, `LeadInitApproval.swift`): the server makes the
/// first commit as the user, after the Mac's dialog, of exactly the plan the terminal listed.
///
/// - **Before the dialog** (`approvalJudgment`, off the queue): the folder planned with `LeadInit.plan`; refused when the
///   plan fails (a repository there or above, a link for the folder, …), holds a link (`LeadInit.linkRefusal`), or its
///   digest isn't the one sent (a file added, changed or removed since the terminal's list), or when the start would be
///   refused for the allow-list (`leadNeeds`, nothing added). The dialog (`approvalCard`) names the folder, the file
///   count and the digest's first `LeadInit.shownDigest` digits; past its budget nothing is asked.
/// - **After the approval** (`lead`'s act, only for the action approved so, `approvedFirstCommits`): planned again and
///   refused unless the digest is still the one approved, then made (`LeadInit.make`: each file read again and refused
///   unless it is as planned), the allow-list line added when asked, and the lead started as `lead --init` starts it
///   on Linux (`initialized`: an empty hooks baseline first), pinned to the commit made (`ProjectMaker.stillMade`).
/// - Never from a page, never off the Mac's rule (Linux's terminal commits itself), never with `initialized` or
///   `resume`. Nothing is written in the folder on any refusal before the make.
extension Requests {
    /// What the dialog says the first commit is: the repository (the folder, `~` for `home`), its file count and the
    /// plan's digest, then the start; kept short, since a goal after it is decisive and shown whole.
    public static func firstCommitPhrase(_ plan: LeadInit.Plan, home: String) -> String {
        "make a git repository in \(ConfigSeal.inert(ProjectCreation.tildePath(plan.folder, home: home), limit: .max)) with a first commit of "
            + "\(LeadInit.count(plan.files.count)) (plan \(LeadInit.digest(plan).prefix(LeadInit.shownDigest)) as your terminal lists), then start its lead"
    }

    /// The dialog's head for `lead --init` on the Mac (its word, then the decisive part: the first commit and the goal
    /// whole), as `approvalCard` makes it: the terminal measures it against `ApprovalVoice.cardLimit` before listing
    /// the plan, so a goal too long for the dialog is said before anything is read again.
    public static func firstCommitHead(action: String, plan: LeadInit.Plan, goal: String?, home: String) -> String {
        "\(NodeIds.code(action: action.lowercased())) · " + firstCommitPhrase(plan, home: home) + (goal.map { " with the goal \(whole($0))" } ?? "")
    }

    /// Why `lead`'s `firstCommit` is refused before anything is read (its arguments), or nil. On `queue`.
    func firstCommitRefusal(_ request: NodeWire.Request) -> NodeWire.Reply? {
        let args = request.args ?? [:]
        guard RequestArguments.folder(args["folder"]?.string, home: home) != nil else {
            return .init(re: request.id, error: .init(.badArgs, "lead needs folder, a full path (/… or ~/…)"))
        }
        guard let digest = args["firstCommit"]?.string, LeadInit.isDigest(digest) else {
            return .init(re: request.id, error: .init(.badArgs, "firstCommit is the digest of the plan your terminal listed (64 hex digits): nothing was asked or made"))
        }
        if args["initialized"] != nil || args["resume"]?.bool == true {
            return .init(re: request.id, error: .init(.refused, "firstCommit is `lead --init`'s alone: never with initialized or resume; nothing was asked or made"))
        }
        return nil
    }

    /// The plan the first commit is made of: `folder` planned now, refused (in words, nothing written) when it fails,
    /// holds a link, or its digest isn't `digest`; then the allow-list judged as the start will judge it (nothing added).
    /// Reads the folder and runs git: off the queues.
    static func firstCommitPlan(folder: String, digest: String, allow: Bool, list: URL?, home: String, scratch: URL) -> Result<LeadInit.Plan, LeadInit.Refusal> {
        let plan: LeadInit.Plan
        switch LeadInit.plan(folder, home: home, scratch: scratch) {
        case .failure(let refusal): return .failure(.init("--init refused, nothing was asked or made: \(refusal.message)"))
        case .success(let planned): plan = planned
        }
        if let refused = LeadInit.linkRefusal(plan) { return .failure(.init("--init refused, nothing was asked or made: \(refused.message)")) }
        guard LeadInit.digest(plan) == digest else {
            return .failure(.init("\(ConfigSeal.inert(plan.folder, limit: 400)) now isn't the plan your terminal listed (plan \(digest.prefix(LeadInit.shownDigest))): "
                + "a file was added, changed or removed since; nothing was asked or made. Run the command again to see the files as they are"))
        }
        switch leadNeeds(plan.folder, initialized: true, allow: false, list: list, home: home, scratch: scratch, appWrite: { _, _ in }) {
        case .go: break
        case .refused(let why): return .failure(.init(why + ": nothing was asked or made"))
        case .needs(let words, _): if !allow { return .failure(.init(words + ": nothing was asked or made")) }
        }
        return .success(plan)
    }

    /// Before the dialog for `lead` with `firstCommit`: its arguments checked, then the plan read off the queue
    /// (`firstCommitPlan`); `done` hears the refusal, or `go` the plan. On `queue`.
    func firstCommitBeforeDialog(_ request: NodeWire.Request, refuse: @escaping (NodeWire.Reply) -> Void, go: @escaping (LeadInit.Plan) -> Void) {
        if let refused = firstCommitRefusal(request) { return refuse(refused) }
        let args = request.args ?? [:]
        guard let folder = RequestArguments.folder(args["folder"]?.string, home: home), let digest = args["firstCommit"]?.string else {
            return refuse(.init(re: request.id, error: .init(.badArgs, "lead needs folder and firstCommit: nothing was asked or made")))
        }
        let (list, home, scratch, queue, id) = (allowList, home, root.appendingPathComponent("scratch", isDirectory: true), queue, request.id)
        let allow = args["allow"]?.bool == true
        DispatchQueue.global(qos: .userInitiated).async {
            let planned = Self.firstCommitPlan(folder: folder, digest: digest, allow: allow, list: list, home: home, scratch: scratch)
            queue.async {
                switch planned {
                case .failure(let why): refuse(.init(re: id, error: .init(.refused, why.message)))
                case .success(let plan): go(plan)
                }
            }
        }
    }

    /// A start after the first commit `made` (nil: none was) as `lead`'s reply: `reply`'s, with the commit; a start
    /// refused after the commit says the commit is there.
    static func firstCommitReply(_ id: String, folder: String, made: String?, _ outcome: LeadEngine.StartOutcome) -> NodeWire.Reply {
        func result(_ happened: String, session: UUID?, program: String?, notes: [String]) -> NodeWire.Reply {
            var result = WireKinds.Lead.Result(happened: happened, session: session.map { NodeIds.session(host: $0) }, program: program, notes: notes)
            result.commit = made
            return .init(re: id, typed: result)
        }
        switch outcome {
        case .started(let session, let program, let notes): return result("started", session: session, program: program, notes: notes)
        case .shown(let session, let notes): return result("shown", session: session, program: nil, notes: notes)
        case .waiting: return result("waiting", session: nil, program: nil, notes: ["the start goes on once the server's link to its host is welcomed"])
        case .refused(let why):
            guard let made else { return .init(re: id, error: .init(.refused, why)) }
            return .init(re: id, error: .init(.refused, "the first commit \(made.prefix(8)) was made in \(ConfigSeal.inert(folder, limit: 400)), but the lead wasn't started: \(why)"))
        }
    }

    /// `lead`'s act with `firstCommit`, once the Mac's dialog for its action was approved: planned again, made, the lead
    /// started. On `queue`.
    func leadWithFirstCommit(_ request: NodeWire.Request, folder: String, fromPage: Bool, reply: @escaping (NodeWire.Reply) -> Void) {
        let refuse = { (why: String) in reply(.init(re: request.id, error: .init(.refused, why))) }
        if fromPage {
            return refuse("firstCommit is the Mac's terminal's own (`vibeswitcher lead FOLDER --init`): a page never sends it, and nothing was done")
        }
        guard rule.mode == .approval else {
            return refuse("firstCommit is for the Mac, where the node makes the first commit after its dialog; here the terminal makes it "
                + "(`vibeswitcher lead FOLDER --init`): nothing was done")
        }
        if let refused = firstCommitRefusal(request) { return reply(refused) }
        let args = request.args ?? [:]
        guard let digest = args["firstCommit"]?.string, let action = request.action?.lowercased(),
              approvedFirstCommits.removeValue(forKey: action) == digest else {
            return refuse("this first commit wasn't approved at the Mac: nothing was made")
        }
        guard let engine else { return refuse("this server starts no leads: nothing was made") }
        let goal = args["goal"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        let (takeHead, replace, allow) = (args["takeHead"]?.bool == true, args["replace"]?.bool == true, args["allow"]?.bool == true)
        let (list, home, vault, scratch, queue, note) = (allowList, home, link.vault, root.appendingPathComponent("scratch", isDirectory: true), queue, note)
        let preflight = engine.preflight
        DispatchQueue.global(qos: .userInitiated).async {
            let answer = { (made: String?, outcome: Result<LeadEngine.StartOutcome, LeadInit.Refusal>) in
                queue.async {
                    switch outcome {
                    case .failure(let why): reply(.init(re: request.id, error: .init(.refused, why.message)))
                    case .success(let started): reply(Self.firstCommitReply(request.id, folder: folder, made: made, started))
                    }
                }
            }
            // Nothing is made for a lead the engine would refuse to start.
            if case .failure(let refusal) = preflight.check() {
                return answer(nil, .failure(.init("no claude for the lead (\(refusal.missing.joined(separator: "; "))): nothing was made")))
            }
            let plan: LeadInit.Plan
            switch Self.firstCommitPlan(folder: folder, digest: digest, allow: allow, list: list, home: home, scratch: scratch) {
            case .failure(let why): return answer(nil, .failure(why))
            case .success(let planned): plan = planned
            }
            let made: LeadInit.Made
            switch LeadInit.make(plan, home: home, scratch: scratch) {
            case .failure(let why): return answer(nil, .failure(.init("the first commit wasn't made, nothing was left: \(why.message)")))
            case .success(let done): made = done
            }
            note("lead: made a git repository with its first commit \(made.commit.prefix(8)) (\(LeadInit.count(made.files.count))) after the Mac's approval")
            switch Self.leadNeeds(plan.folder, initialized: true, allow: allow, list: list, home: home, scratch: scratch,
                                  appWrite: { paths, write in try vault.appWrite(paths, home: home, write) }) {
            case .go: break
            case .refused(let why), .needs(let why, _): return answer(made.commit, .success(.refused(why)))
            }
            let pinned = ProjectMaker.Made(name: (plan.folder as NSString).lastPathComponent, folder: plan.folder, commit: made.commit, files: made.files,
                                           device: plan.device, inode: plan.inode)
            engine.startLead(folder: plan.folder, goal: goal, takeHead: takeHead, replace: replace, initialized: true,
                             stillMade: { root in ProjectMaker.stillMade(pinned, root: root, home: home, scratch: scratch) }) { outcome in
                answer(made.commit, .success(outcome))
            }
        }
    }
}
