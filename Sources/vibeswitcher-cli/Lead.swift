import Foundation
import VibeCore
import VibeNode

/// `vibeswitcher lead FOLDER [--goal TEXT | --resume] [--take-head] [--replace]` (the engine plan's E4): the server's `lead`, in
/// the user's voice, after the command line's own typed code (EN-D5). What the app asked in a dialog is a flag:
/// `--take-head` takes a base that moved since the lead last left it as it is (without it merges stay refused until
/// `base accept`); `--replace` starts a new lead where one runs without its role (without it that one is shown);
/// `--resume` reopens the lead a session host restart ended in its same conversation (`claude --resume`, the node's
/// restart card: `status` offers it), after the same accepts, telling it which workers ended. Before
/// the code it prints the program the lead will run, `claude` resolved as the server resolves it (EN-D13); the reply
/// says the one it ran. The accepted request is written to the journal (ids only: no goal, no folder).
/// `--init` is the app's offer for a folder a lead can't start in yet (`LeadController`'s first commit,
/// `ProjectFolderStart`'s question), narrowed to a folder in no repository: a git repository and a first commit of its
/// files (`LeadInit`: built privately, installed through the folder's descriptor, every committed name shown before the
/// code, as the user's global identity, secrets left out and named), made after the code by this process as `git init`
/// in a terminal is; nothing left on a refusal. A folder with any `.git`, inside a repository, the home folder or `/` is
/// refused, and so is everything when no claude is there for the lead. Where the Mac asks its approval (its dialog is
/// the server's, shown when `lead` is sent) the plan is listed here the same and its digest sent with `lead`
/// (`firstCommit`): the server plans again, names the plan in its dialog and makes the commit once approved
/// (`LeadInitApproval.swift`, `Requests.leadWithFirstCommit`); a link in the plan is refused there.
/// `--allow` adds the folder to the project allow-list (`~/.vibeswitcher/v2/projects`, the user's node on Linux), its
/// line named before the code, the node's own write (`NodeAllowList`): the command a page's start shows (a page's own add
/// returns with the passkey). Judged before `--init` makes anything.
/// `--end` (alone with FOLDER, 2026-12-01) ends the project's lead and its team instead (`lead.end`), the node and every
/// other project's lead left running: the move-over runbook's "Back to v1" hands one project back so. Its board,
/// records, branches and worktrees stay as they are; `vibeswitcher lead FOLDER` starts a lead there again.
enum LeadCommand {
    static let usage = "usage: vibeswitcher lead FOLDER [--goal TEXT | --resume] [--take-head] [--replace] [--init] [--allow] | lead --end FOLDER\n"
        + "  a project's first lead: `vibeswitcher lead FOLDER --allow` (the folder joins the node's project allow-list), "
        + "`vibeswitcher lead FOLDER --init --allow` in a folder with no commits yet (it makes the first commit too)"

    struct Asked: Equatable {
        var folder: String
        var goal: String?
        var takeHead = false
        var replace = false
        var resume = false
        var initialize = false
        var allow = false
        var end = false
    }

    /// The arguments read; nil when they're not the command's.
    static func parse(_ arguments: [String], cwd: String = FileManager.default.currentDirectoryPath) -> Asked? {
        var folder: String?
        var asked = Asked(folder: "")
        var index = 0
        while index < arguments.count {
            let word = arguments[index]
            switch word {
            case "--goal":
                guard index + 1 < arguments.count else { return nil }
                index += 1
                asked.goal = arguments[index]
            case "--take-head": asked.takeHead = true
            case "--replace": asked.replace = true
            case "--resume": asked.resume = true
            case "--init": asked.initialize = true
            case "--allow": asked.allow = true
            case "--end": asked.end = true
            default:
                guard folder == nil, !word.hasPrefix("--") else { return nil }
                folder = word
            }
            index += 1
        }
        guard let folder, !folder.isEmpty, !(asked.resume && asked.goal != nil), !(asked.resume && asked.initialize) else { return nil }
        // `--end` takes nothing else: an end that also starts, replaces or adds would be two requests in one.
        if asked.end, asked.goal != nil || asked.takeHead || asked.replace || asked.resume || asked.initialize || asked.allow { return nil }
        asked.folder = URL(fileURLWithPath: folder, relativeTo: URL(fileURLWithPath: cwd, isDirectory: true)).standardizedFileURL.path
        return asked
    }

    static func run(_ arguments: [String]) -> Int32 {
        guard let asked = parse(arguments) else { return Say.usage(usage) }
        let context = NodeContext.current()
        context.sayScratch()
        let client: NodeClient
        switch NodeClient.connect(context) {
        case .failure(let failure): return Say.failed(failure)
        case .success(let connected): client = connected
        }
        if asked.end { return end(asked.folder, client: client) }
        // What a project's first start needs (a repository, a line on the allow-list), judged as the node judges it
        // (`Requests.leadFirstNeeds`: its judgment without the add) and said with the whole line for this folder before
        // the code is asked (the user guide's dead end 5, 2026-12-04: it came after the code). After the connection,
        // so a node that isn't running or built says so first, as before (69). The node judges it again.
        if case .needs(let words, let command) = Requests.leadFirstNeeds(
            asked.folder, initialized: asked.initialize, allow: asked.allow, list: NodeAllowList.file(root: context.root, accountHome: VibePaths.accountHome),
            home: VibePaths.home, scratch: context.root.appendingPathComponent("scratch", isDirectory: true)) {
            CLIOutcome.needs("Start the project's lead " + CLIOutcome.terminal + ".", command, onFailure: true)
            return Say.refused(words)
        }
        let program: String
        switch NodePreflight(claudeLink: NodePreflight.claudeLink(root: context.root)).check() {
        case .failure(let refusal):
            // Nothing is made for a lead the server will refuse to start.
            if asked.initialize { return Say.refused("no claude for the lead (\(refusal.missing.joined(separator: "; "))): nothing was made") }
            program = "none found (\(refusal.missing.joined(separator: "; "))): the server will refuse"
        case .success(let path): program = path
        }
        var firstCommit: LeadInit.Plan?
        // The Mac's --init: the plan listed here, its digest sent; the server makes it after its dialog.
        var sent: (plan: LeadInit.Plan, digest: String)?
        let home = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()
        // The line it adds judged first, as the node judges it (before `--init` makes anything).
        if asked.allow, let why = NodeAllowList.addRefusal(asked.folder, home: home, scratch: context.root.appendingPathComponent("scratch", isDirectory: true),
                                                          assumingRepository: asked.initialize) {
            return Say.refused("the node won't add it to the project allow-list: \(why)")
        }
        if asked.initialize {
            switch LeadInit.terminalStep(asked.folder, approval: client.approvalRule, home: home,
                                         scratch: context.root.appendingPathComponent("scratch", isDirectory: true)) {
            case .failure(let why): return Say.refused(why.message)
            case .success(.commitHere(let plan)): firstCommit = plan
            case .success(.sendDigest(let plan, let digest)): sent = (plan, digest)
            }
        }
        let action = UUID().uuidString.lowercased()
        // The Mac's dialog shows the first commit and the goal whole: one that can't fit it is said now, not after the list.
        if let sent {
            let head = Requests.firstCommitHead(action: action, plan: sent.plan, goal: asked.goal, home: home)
            if head.count > ApprovalVoice.cardLimit {
                return Say.refused("the Mac's dialog can't show this whole (\(head.count) characters, at most \(ApprovalVoice.cardLimit)): "
                    + (asked.goal == nil ? "the folder's path is too long for it; make the first commit yourself, then start the lead"
                                          : "give a shorter --goal, or start the lead without one and give it after with `vibeswitcher tell`")
                    + ". Nothing was made")
            }
        }
        var what = firstCommit.map { LeadInit.words($0) + "\n" } ?? sent.map { LeadInit.approvalWords($0.plan, digest: $0.digest) + "\n" } ?? ""
        what += asked.resume
            ? "This reopens the project lead for \(ConfigSeal.inert(asked.folder, limit: 400)) that the session host's restart ended, in its same conversation"
            : "This starts the project lead for \(ConfigSeal.inert(asked.folder, limit: 400)) (or shows the one running)"
        if asked.takeHead { what += ", taking its base branch as it is now" }
        if asked.replace { what += ", replacing a running lead that lost its role" }
        if asked.allow { what += ", adding the line \(ConfigSeal.inert(NodeAllowList.line(asked.folder) ?? asked.folder, limit: 400)) to the project allow-list (~/.vibeswitcher/v2/projects) where it isn't on it" }
        what += ".\nThe lead runs \(ConfigSeal.inert(program, limit: 400))."
        if let goal = asked.goal { what += "\nIts goal: \(ConfigSeal.inert(goal, limit: 400))" }
        let said = TypedWord.said(approval: client.approvalRule, action: action, what: what)
        guard case .success(let typed) = said else { return Say.refused(said.refusal) }
        if let firstCommit {
            switch LeadInit.make(firstCommit, home: home, scratch: context.root.appendingPathComponent("scratch", isDirectory: true)) {
            case .failure(let why): return Say.refused("the first commit wasn't made, nothing was left: \(why.message)")
            case .success(let made):
                Say.out("made: a git repository with a first commit \(made.commit.prefix(8)) in \(ConfigSeal.inert(firstCommit.folder, limit: 400)) ("
                        + (made.files.count == 1 ? "1 file" : "\(made.files.count) files") + ")")
            }
        }
        let args = WireKinds.Lead.Args(folder: asked.folder, goal: asked.goal, takeHead: asked.takeHead, replace: asked.replace,
                                       resume: asked.resume ? true : nil, initialized: firstCommit != nil ? true : nil, allow: asked.allow ? true : nil,
                                       firstCommit: sent?.digest)
        switch client.change(WireKinds.Lead.self, args, action: action, typed: typed, timeout: 180) {
        case .failure(let failure): return Say.failed(failure)
        case .refused(let reply): return Say.replyError(reply)
        case .success(let result, _):
            if let sent, let commit = result.commit {
                Say.out("made by the node: a git repository with a first commit \(ConfigSeal.inert(String(commit.prefix(8)), limit: 8)) in "
                        + "\(ConfigSeal.inert(sent.plan.folder, limit: 400)) (" + (sent.plan.files.count == 1 ? "1 file" : "\(sent.plan.files.count) files") + ")")
            }
            let happened = result.happened ?? "?"
            let session = ConfigSeal.inert(result.session ?? "", limit: 80)
            // Nothing started: the start needs a repository or a line on the allow-list first, said with the command.
            if happened == "needs" {
                if let command = result.command {
                    CLIOutcome.needs("Start the project's lead " + CLIOutcome.terminal + ".", command, onFailure: true)
                }
                return Say.refused((result.notes ?? []).map { ConfigSeal.inert($0, limit: .max) }.joined(separator: "; "))
            }
            switch happened {
            case "started": Say.out("the lead started (session \(session)), running \(ConfigSeal.inert(result.program ?? "?", limit: 400))")
            case "shown": Say.out("the lead runs already (session \(session)): nothing was started")
            default: Say.out("the lead's start \(ConfigSeal.inert(happened, limit: 80))")
            }
            for note in result.notes ?? [] { Say.out("  " + ConfigSeal.inert(note, limit: .max)) }
            return 0
        }
    }

    /// `lead --end FOLDER`: the project's lead as the node lists it now, shown before the typed code, then the server's
    /// `lead.end` bound to that lead (a lead started there since keeps running), and what ended.
    static func end(_ folder: String, client: NodeClient) -> Int32 {
        let leads: [NodeWire.Value]
        switch client.read(WireKinds.Status.self, WireNoArgs()) {
        case .failure(let failure): return Say.failed(failure)
        case .refused(let reply): return Say.replyError(reply)
        case .success(let status, _): leads = status.leads ?? []
        }
        let root = Requests.canonical(folder)
        guard let lead = leads.first(where: { $0["root"]?.string.map(Requests.canonical) == root })?["session"]?.string else {
            return Say.refused("no lead of the node runs in \(ConfigSeal.inert(folder, limit: 400)): nothing to end")
        }
        let short = SessionCommand.short(lead)
        let action = UUID().uuidString.lowercased()
        let what = "This ends the project lead for \(ConfigSeal.inert(folder, limit: 400)), session \(short), and its team (its workers and verifiers): "
            + "their agents stop, with everything running in their terminals. The node and every other project's lead keep running; the project's "
            + "board, branches and worktrees stay as they are (`vibeswitcher lead \(ShellWord.quote(folder))` starts a lead there again)."
        let said = TypedWord.said(approval: client.approvalRule, action: action, what: what)
        guard case .success(let typed) = said else { return Say.refused(said.refusal) }
        switch client.change(WireKinds.LeadEnd.self, .init(folder: folder, lead: lead), action: action, typed: typed, timeout: 60) {
        case .failure(let failure): return Say.failed(failure)
        case .refused(let reply): return Say.replyError(reply)
        case .success(let result, _):
            let team = max(0, (result.ended ?? []).count - 1)
            let teamWords = "\(team) team session\(team == 1 ? "" : "s")"
            if result.gone == false {
                Say.out("asked to end the lead (session \(short)) and \(teamWords); still running a while later: "
                        + (result.remaining ?? []).map { ConfigSeal.inert($0, limit: 120) }.joined(separator: ", ")
                        + " (`vibeswitcher status` shows when they're gone)")
            } else {
                Say.out("ended: the lead (session \(short)) and \(teamWords) of \(ConfigSeal.inert(folder, limit: 400)); the node and the other leads run on")
            }
            return 0
        }
    }
}
