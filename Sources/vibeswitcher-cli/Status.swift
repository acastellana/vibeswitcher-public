import Foundation
import VibeCore
import VibeNode

/// `vibeswitcher status [--long] [--json]`: the node as its server sees it (sessions, leads, cards, the user's-voice requests
/// it accepted, its notices, the host's notes), with what the command line reads itself (the engine plan's E1,
/// EN-D15): the machine's facts (`NodeFacts`, the standing plain-mode line first) and the journal (starts, stops and
/// server restarts nothing explains, until acknowledged; accepted requests the journal has no entry for; entries from
/// a cgroup that isn't a terminal's). With no node it exits 69, naming `status --probe`. The default is 8 lines at most
/// (2026-11-25, the text walk after a switch: 17 to 22 lines every time): the node and its build, the page, the
/// sessions and leads, whether the leads start Codex workers (and why not), the open cards, what waits on the user with
/// the command that settles each kind, and one line for anything wrong; `--long` says everything, as before.
///
/// `vibeswitcher status --probe [--json]`: stage 1's local read, without the server: the agent sessions on this machine
/// (`LocalSessions`), one line each: terminal, agent, folder, status, since when.
///
/// `vibeswitcher status --health [--json]`: the server's health digest only (`NodeHealth`: freezes of the engine's queue,
/// slow refreshes, the host's restarts and refused connections, sessions left waiting or stuck, the server's last errors).
///
/// `vibeswitcher status --check-updates [--json]`: Check for Updates now (`UpdateWatch`, as the 6 h watch looks and into
/// its record): the newer build on v2 the installers take (a tip you pushed, no full CI run failed) and its install
/// line, or that there is none, or why it
/// couldn't look (exit 1). Read-only: it installs nothing.
///
/// `vibeswitcher status --ack`: acknowledges what the journal shows (a journal entry the command line writes after the
/// typed code), never a server request.
enum StatusCommand {
    static let usage = "usage: vibeswitcher status [--long] [--json] | status --health [--json] | status --probe [--json] | status --check-updates [--json] | status --ack"

    /// The JSON form's version.
    static let format = 1

    static func run(_ arguments: [String]) -> Int32 {
        let words = Set(arguments)
        guard words.count == arguments.count, words.isSubset(of: ["--json", "--long", "--probe", "--ack", "--health", "--check-updates"]),
              !(words.contains("--long") && !words.isSubset(of: ["--long", "--json"])),
              !(words.contains("--ack") && words.count > 1), words.intersection(["--health", "--probe", "--check-updates"]).count < 2 else { return Say.usage(usage) }
        if words.contains("--check-updates") { return checkUpdates(json: words.contains("--json")) }
        if words.contains("--probe") { return probe(json: words.contains("--json")) }
        if words.contains("--ack") { return acknowledge() }
        return throughServer(json: words.contains("--json"), health: words.contains("--health"), long: words.contains("--long"))
    }

    /// `--check-updates`: the server's `update.check`, said as `UpdateWatch.lines` (with `json`, its object).
    static func checkUpdates(json asJSON: Bool) -> Int32 {
        let context = NodeContext.current()
        context.sayScratch()
        let client: NodeClient
        switch NodeClient.connect(context) {
        case .failure(let failure): return Say.failed(failure)
        case .success(let connected): client = connected
        }
        let checked: WireKinds.UpdateCheck.Result, raw: NodeWire.Value
        switch client.read(WireKinds.UpdateCheck.self, WireNoArgs(), timeout: Requests.updateCheckPatience) {
        case .failure(let failure): return Say.failed(failure)
        case .refused(let reply): return Say.replyError(reply)
        case .success(let given, let whole): (checked, raw) = (given, whole)
        }
        if asJSON {
            Platform.Stdio.output(NodeWire.printable(NodeWire.line(raw)))
        } else {
            Say.out(UpdateWatch.lines(checked).joined(separator: "\n"))
        }
        if let problem = checked.problem { CLIOutcome.diagnostic(problem) }
        else if let commit = checked.commit, NodeUnit.isCommit(commit) {
            CLIOutcome.needs("A newer build is available. Run this " + CLIOutcome.terminal + ".", "vibeswitcher update " + ShellWord.quote(commit))
        } else {
            // Up to date is not "Done" over a held change or a question the node holds: its status says what waits.
            noteWhatWaits(client)
        }
        return checked.problem == nil ? 0 : 1
    }

    /// Stage 1's read, as it was.
    static func probe(json asJSON: Bool) -> Int32 {
        guard let sessions = LocalSessions().read() else {
            Say.err("vibeswitcher: the process table couldn't be read; try again")
            return 1
        }
        let text = asJSON ? json(sessions) : lines(sessions)
        let status = Say.written(text + "\n")
        // The local read knows nothing of what the node holds for the person: when the node answers, its status says whether
        // anything waits, so the receipt isn't "Done" over it. A node that doesn't answer leaves the read as it was.
        if status == 0, case .success(let client) = NodeClient.connect(NodeContext.current()) { noteWhatWaits(client) }
        return status
    }

    /// The receipt's step for what waits on the person, from the node's own status (the cards, pushes, hooks, limits and the
    /// server's next step; not the `needs a look` section, which a read of one part doesn't print). Nothing when it can't be read.
    static func noteWhatWaits(_ client: NodeClient) {
        guard case .success(let result, _) = client.read(WireKinds.Status.self, WireNoArgs()) else { return }
        noteNext(result, lookAtWrong: false)
    }

    /// `health`: only the health digest (`NodeHealth.lines`; with `json`, its object).
    static func throughServer(json asJSON: Bool, health: Bool = false, long: Bool = false) -> Int32 {
        let context = NodeContext.current()
        // The Mac: the user's node's LaunchAgent says first whether its host runs, and its build (MacAgentCommand.swift);
        // reached only once the Mac's refusal (`usersNodeRefusal`) is lifted.
        if MacAgent.statusChecksHost(onTheMac: Platform.Service.manager == .launchd, isScratch: context.isScratch, refused: context.usersNodeRefusal != nil,
                                     json: asJSON), let code = MacAgentCommand.status(json: asJSON) { return code }
        context.sayScratch()
        let client: NodeClient
        switch NodeClient.connect(context) {
        case .failure(let failure):
            if case .notRunning = failure {
                Say.err("vibeswitcher: \(failure.message); `vibeswitcher status --probe` reads this machine's sessions without it")
                Say.closing(failure.message)
                return 69
            }
            return Say.failed(failure)
        case .success(let connected): client = connected
        }
        let result: WireKinds.Status.Result, raw: NodeWire.Value
        switch client.read(WireKinds.Status.self, WireNoArgs()) {
        case .failure(let failure): return Say.failed(failure)
        case .refused(let reply): return Say.replyError(reply)
        case .success(let given, let whole): (result, raw) = (given, whole)
        }
        if health {
            guard let digest = result.health, digest != .null else { return Say.refused("this node's server keeps no health digest (an older build)") }
            if asJSON {
                Platform.Stdio.output(NodeWire.printable(NodeWire.line(digest)))
            } else {
                Say.out(NodeHealth.lines(digest).joined(separator: "\n"))
            }
            // The digest is one part of the status just read: what waits on the person is still said in the receipt.
            noteNext(result, lookAtWrong: false)
            return 0
        }
        let facts = context.facts()
        // A node started detached: the weaker rule, and its pid file any worker can write (the start plan's S3).
        let modeLines = NodeTexts.statusLines(mode: context.mode)
        // Not among what needs a look: no setup is a normal state (reading from other devices is opt-in).
        let serve = serveLines(isScratch: context.isScratch)
        let journal = journalLines(context, accepted: result.accepted ?? [], epoch: result.epoch, restart: result.restart, long: long || asJSON)
        noteNext(result, modeLines: modeLines, journal: journal)
        if asJSON {
            var report = raw.object ?? [:]
            report["format"] = .int(format)
            report["facts"] = .array((facts.lines + modeLines + serve).map(NodeWire.Value.string))
            report["startLine"] = .string(StartCheck.startLine(facts: facts))
            report["journal"] = .array(journal.map(NodeWire.Value.string))
            let data = NodeWire.printable(NodeWire.line(NodeWire.Value.object(report)))
            Platform.Stdio.output(data)
            return 0
        }
        guard long else {
            Say.out(short(result, modeLines: modeLines, journal: journal, branchRuns: facts.branchRunStatus).joined(separator: "\n"))
            return 0
        }
        var out: [String] = []
        if let line = nextLine(result, modeLines: modeLines, journal: journal) { out.append(line) }
        let server = result.server, host = result.host
        out.append("node \(inert(result.node)), server pid \(server?.pid.map(String.init) ?? "?") since \(inert(server?.startedAt)), build \(inert(server?.commit))")
        let notes = host?.notes
        // The host's pid (its welcome's) and its build (its notes', the build-info its start checked; the start plan's S5).
        out.append("host pid \(host?.pid.map(String.init) ?? "?") since \(inert(host?.startedAt)) (\(inert(host?.state)))"
                   + (notes != nil ? ", server restarts: \(notes?.serverRestarts ?? 0), refused app connections: \(notes?.refusedAppConnections ?? 0)" : "")
                   + ", build \((notes?.build ?? result.builds?.running).map { inert($0) } ?? "unknown")")
        for path in notes?.replacedPaths ?? [] { out.append("the host took back its path \(inert(path))") }
        out += facts.lines + modeLines + serve
        out.append("after a stop, start it with: \(StartCheck.startLine(facts: facts))")
        out.append("voice rule: \(inert(result.rule?.says))")
        if let line = webLine(result.web) { out.append(line) }
        if let line = tailnetLine(result.webTailnet) { out.append(line) }
        out += NodeUsage.lines(result.usage)
        if let line = LeadEngine.boostLine(result.boost) { out.append(line) }
        if let line = LeadEngine.keepAwakeLine(result.keepAwake) { out.append(line) }
        out.append(LeadEngine.codexWorkersLine(result.codexWorkers))
        let sessions = result.sessions ?? []
        out.append(sessions.isEmpty ? "No agent sessions." : "sessions:")
        for session in sessions {
            let name = session["name"]?.string.map { "  \u{201C}\(inert($0))\u{201D}" } ?? ""
            let paused = session["pausedUntil"]?.string == nil ? "" : "  (paused)"
            out.append("  \(inert(session["terminal"]?.string))  \(inert(session["agent"]?.string))  \(inert(session["cwd"]?.string))  \(inert(session["status"]?.string))\(name)\(paused)")
        }
        out += CardText.statusLines(leads: result.leads ?? [], cards: result.cards.map(NodeWire.Value.init(wire:)))
        if let line = waitingLine(result.cards, pushes: pushRoots(result), limits: limitWaits(result), batch: batchCommand(result)) { out.append(line) }
        // What a build switch would wait on now, each with what it does and since when (the rule on switches).
        let holders = (result.switchBlockers ?? []).map { inert($0) }
        if !holders.isEmpty { out.append("a build switch waits now on: " + holders.joined(separator: "; ")) }
        let parks = (result.switchParks ?? []).map { inert($0) }
        if !parks.isEmpty { out.append("a build switch would park first (idle since their last report): " + parks.joined(separator: ", ")) }
        // The feature plugins that are on (a server before them says nothing).
        if let plugins = result.plugins?.array {
            out.append("plugins on: " + (plugins.isEmpty ? "none" : plugins.map { inert($0["id"]?.string) }.joined(separator: ", ")) + " (`vibeswitcher plugin list`)")
        }
        // What was done in the user's voice: its kind, when, and from where (`NodeTexts.acceptedLine`).
        for accepted in result.accepted ?? [] { out.append(NodeTexts.acceptedLine(accepted, ruleMode: result.rule?.mode)) }
        for notice in result.notices ?? [] { out.append("notice: \(inert(notice))") }
        if let line = updateLine(result.update) { out.append(line) }
        out += journal
        Say.out(out.joined(separator: "\n"))
        return 0
    }

    /// The receipt's step, after `status` has said what it says (`waits` is the one rule).
    static func noteNext(_ result: WireKinds.Status.Result, modeLines: [String] = [], journal: [String] = [], lookAtWrong: Bool = true) {
        if let need = nextNeed(result, modeLines: modeLines, journal: journal, lookAtWrong: lookAtWrong) { CLIOutcome.needs(need.reason, need.command) }
    }

    /// One thing that waits on the person, as `status`'s own body says it: what it is in a few words (for the receipt
    /// when several wait) and the receipt's step for it alone. `approveLists`: `vibeswitcher approve` lists it.
    struct Wait: Equatable {
        let label: String
        let step: CLIOutcome.Step
        var approveLists = false
    }

    /// The folders of the leads with a push request open: the lead's `push` in the status result (`Push.swift` reads it
    /// from the same place), each lead's root once, in the leads' order.
    static func pushRoots(_ result: WireKinds.Status.Result) -> [String] {
        (result.leads ?? []).compactMap { lead in
            guard lead["push"]?["id"]?.string != nil else { return nil }
            return lead["root"]?.string
        }
    }

    /// THE rule, in one place: `status` ends "Done" only when its output has nothing a person should act on or look at.
    /// What waits, in the order the body says it:
    ///  - the held config and base moves, the questions and approvals (`waitingLine`), each with the command that settles it;
    ///  - a push request open (`leads[].push`): `push FOLDER`;
    ///  - the hooks out of date, with the command the notice names (`HooksRequest.installCommand`, matched as a constant,
    ///    nothing parsed out of the notice);
    ///  - the server's next step when it is not about something above (a newer build, a hop, the runbook): its own command;
    ///  - everything `wrongLines` is (the `needs a look` section: a host not connected, a restart to acknowledge, the
    ///    journal's warnings, a path the host took back and EVERY NOTICE; not the mode's warning, a standing condition
    ///    the person chose by starting the node detached: shown in the body, never waited on), as one wait with no
    ///    command of its own: `status --long`. A notice is a string and nothing in the result tells one that names a
    ///    person's action from one that informs (a stopped lead is a `/login`, a plugin card waits for an answer, a held
    ///    config to accept again, an unknown dialog, a claim, the host's restart, the node stopping), so each entry of
    ///    `notices` counts. Parsing prose to find the command would guess; `status --long` shows all of them.
    /// Purely informational fields never count (build, uptime, usage, sessions, `open cards: none`, the web page, the
    /// pending switch and what a switch waits on: the node waits on those, not the person). The table test in
    /// `CLIOutcomeFollowUpTests` names every field of the result and every kind of card and step, and fails on a new one.
    /// The receipt follows this, never the `next:` line alone: that line is the server's, and it counts neither
    /// approvals, non-blocking questions, pushes nor notices (`NextStep.serverFacts`).
    /// `lookAtWrong`: false leaves the `needs a look` section out (`update`'s follow-up, which says only the cards and the
    /// hooks: the stale notice of the build it just installed and the host's states mid-restart are not for a person then).
    static func waits(_ result: WireKinds.Status.Result, modeLines: [String] = [], journal: [String] = [], lookAtWrong: Bool = true) -> [Wait] {
        var found: [Wait] = []
        let cards = result.cards
        let own = cards?.own ?? []
        let batch = max(0, (cards?.config ?? 0) + (cards?.base ?? 0) - own.count)
        if batch > 0 {
            let command = batchCommand(result)
            found.append(Wait(label: "\(batch) held change\(batch == 1 ? "" : "s") to accept",
                              step: .init(reason: "Review the held change\(batch == 1 ? "" : "s") " + CLIOutcome.terminal + ".", command: command), approveLists: true))
        }
        for card in own {
            let what = card.kind == "config" ? "rules to confirm" : "a base move"
            found.append(Wait(label: "\(what) in \(inert((card.folder as NSString).lastPathComponent))",
                              step: .init(reason: "Review the card " + CLIOutcome.terminal + ".", command: card.settle), approveLists: true))
        }
        let (questions, approvals) = (cards?.questions ?? 0, cards?.approvals ?? 0)
        if questions + approvals > 0 {
            let counted = [questions > 0 ? "\(questions) question\(questions == 1 ? "" : "s")" : nil,
                           approvals > 0 ? "\(approvals) approval\(approvals == 1 ? "" : "s")" : nil].compactMap { $0 }.joined(separator: " and ")
            let kinds = [questions > 0 ? "questions" : nil, approvals > 0 ? "approvals" : nil].compactMap { $0 }.joined(separator: " and ")
            found.append(Wait(label: counted + " to answer",
                              step: .init(reason: "Review the open \(kinds) " + CLIOutcome.terminal + ".", command: "vibeswitcher questions"), approveLists: true))
        }
        for root in pushRoots(result) {
            found.append(Wait(label: "a push request in \(inert((root as NSString).lastPathComponent))",
                              step: .init(reason: "Review the requested push " + CLIOutcome.terminal + ".", command: "vibeswitcher push " + ShellWord.quote(root)),
                              approveLists: true))
        }
        // A lead stopped at the account's usage limit, and a session whose terminal shows Claude's usage-limit menu: each
        // with the command the page shows for it (neither is a card, a push or a notice, so nothing above says them).
        found += limitWaits(result)
        let hooks = (result.notices ?? []).filter { $0.hasPrefix("the hooks are out of date") && $0.contains(HooksRequest.installCommand) }
        // A push request is also a notice once the server has looked again ("... asked you to push ...: `vibeswitcher push
        // FOLDER` pushes it"): the same thing, not a second one. Recognised by our own command for that folder, not parsed.
        // Only the server's own sentence (`PushText.notice`, matched whole): a notice that merely quotes the command (a dialog
        // a worker drew) is a notice of its own.
        let pushes = Set((result.leads ?? []).compactMap(PushText.notice(of:)))
        let said = (result.notices ?? []).filter { pushes.contains($0) }
        if !hooks.isEmpty {
            found.append(Wait(label: "the hooks are out of date",
                              step: .init(reason: "Reinstall the out-of-date hooks " + CLIOutcome.terminal + ".", command: HooksRequest.installCommand), approveLists: true))
        }
        // The server's step only when it is about something the cards above don't already say: its held and question
        // steps are those cards (and a question's own command may answer with its first option; `questions` shows it).
        if let step = NextStep.Step(result.next), step.kind != .nothing, let made = CLIOutcome.made(from: step),
           ![.held, .question].contains(step.kind) || found.isEmpty {
            found.append(Wait(label: "the `next:` step above", step: made))
        }
        if lookAtWrong {
            // Each hooks notice and each push request's own notice above is already one of the wrong lines; the mode's
            // warning is a standing condition the person chose by starting the node detached: printed, never waited on.
            let looks = wrongLines(result, modeLines: modeLines, journal: journal).count - Set(hooks + said).count - modeLines.count
            if looks > 0 {
                found.append(Wait(label: "\(looks) thing\(looks == 1 ? "" : "s") to look at",
                                  step: .init(reason: "\(looks) thing\(looks == 1 ? " needs" : "s need") a look. Run this " + CLIOutcome.terminal + ".",
                                              command: "vibeswitcher status --long")))
            }
        }
        return found
    }

    /// The command for the held changes the batch holds (`cards.config` + `cards.base` beyond those set aside): with one
    /// held change and the server's next step naming its card, that card's own `config accept CARD` (`base accept CARD`):
    /// the command the page's "waiting for you to accept a change" and the `next:` line give, so the three agree and one
    /// command settles it. With several, `vibeswitcher approve`: it shows them whole and settles them with one code,
    /// where the card's command settles one.
    static func batchCommand(_ result: WireKinds.Status.Result) -> String {
        let cards = result.cards
        let batch = max(0, (cards?.config ?? 0) + (cards?.base ?? 0) - (cards?.own ?? []).count)
        if batch == 1, (cards?.own ?? []).isEmpty, let step = NextStep.Step(result.next), step.kind == .held, let command = step.command,
           command.hasPrefix("vibeswitcher config accept ") || command.hasPrefix("vibeswitcher base accept ") {
            return command
        }
        return "vibeswitcher approve"
    }

    /// The waits of the usage limit, as the page says them (`js/views/project.js`, `leadTurn`): a lead whose turn
    /// stopped at the limit (`leads[].turn.state` usageLimit; `limitReset`, `otherLogin` and `currentLoginLimit` only
    /// word it) or whose session shows the limit menu (`sessions[].prompt.usageLimit`) is told to go on:
    /// `tell FOLDER continue`, the line the page shows, but for the menu of the current login's own limit, which the page
    /// answers with its card only (`reply SESSION N --shown-menu …`, N the option the person picks; the line names 1 and
    /// shows all the options). A lead a held config stops (its folder has a card set aside) is that wait's, as the page
    /// says it first. A session of no lead's showing the menu is the reply alone.
    static func limitWaits(_ result: WireKinds.Status.Result) -> [Wait] {
        let sessions = result.sessions ?? []
        func session(_ id: String?) -> NodeWire.Value? { id.flatMap { id in sessions.first { $0["id"]?.string == id } } }
        let stopped = Set((result.cards?.own ?? []).filter { $0.kind == "config" }.map(\.folder))
        var found: [Wait] = []
        var handled: Set<String> = []
        for lead in result.leads ?? [] {
            guard let root = lead["root"]?.string, let id = lead["session"]?.string, let mine = session(id) else { continue }
            let turn = lead["turn"]
            let limited = turn?["state"]?.string == "usageLimit"
            let menu = mine["prompt"]?["usageLimit"]?.bool == true
            guard limited || menu, !stopped.contains(root) else { continue }
            handled.insert(id)
            let name = inert((root as NSString).lastPathComponent)
            let own = limited && menu && turn?["currentLoginLimit"]?.bool == true && turn?["otherLogin"]?.bool != true
            if own, let wait = menuWait(mine, who: "the lead of \(name)") { found.append(wait); continue }
            let reset = turn?["limitReset"]?.string.map { ", until " + inert($0) } ?? ""
            let words = menu ? "Claude's usage-limit menu is open on the lead of \(name)'s terminal" : "the lead of \(name) is stopped at the account's usage limit\(reset)"
            let other = turn?["otherLogin"]?.bool == true ? " (the limit is another login's)" : ""
            found.append(Wait(label: menu ? "the lead of \(name) at a usage-limit menu" : "the lead of \(name) stopped at the usage limit",
                              step: .init(reason: words.prefix(1).uppercased() + words.dropFirst() + other + ". Tell it to go on once that is over, "
                                          + CLIOutcome.terminal + ".", command: "vibeswitcher tell " + ShellWord.quote(root) + " continue")))
        }
        for other in sessions where other["prompt"]?["usageLimit"]?.bool == true && !handled.contains(other["id"]?.string ?? "") {
            if let wait = menuWait(other, who: "a team session") { found.append(wait) }
        }
        return found
    }

    /// How many of a usage-limit menu's rows the receipt prints, and how wide each is.
    private static let menuRows = 4
    private static let menuRowWidth = 60

    /// The reply for a session's usage-limit menu, as the page's card builds it for an option (`js/views/drive.js`): bound to
    /// the menu as shown (`--shown-menu`). The line names option 1 and the reason lists the options: the person changes the number.
    private static func menuWait(_ session: NodeWire.Value, who: String) -> Wait? {
        guard let id = session["id"]?.string, let question = session["prompt"]?["question"]?.string,
              let options = session["prompt"]?["options"]?.array?.compactMap(\.string), !options.isEmpty,
              let shown = try? JSONEncoder().encode([question] + options), let json = String(data: shown, encoding: .utf8) else { return nil }
        // The rows are painted on a screen a session owns: a few of them, each clipped, whatever it draws.
        var rows = options.prefix(menuRows).enumerated().map { "\($0.offset + 1). \(ConfigSeal.inert($0.element, limit: menuRowWidth))" }.joined(separator: " ")
        if options.count > menuRows { rows += " … and \(options.count - menuRows) more" }
        // A worker's, a verifier's or a finder's terminal is the team's, not the lead's: the person is told whose it is.
        let owner = who.hasPrefix("a team session") ? "a team session's terminal (a worker's or a verifier's, not a lead's)" : "\(who)'s terminal"
        return Wait(label: "\(who)'s terminal at a usage-limit menu",
                    step: .init(reason: "Claude's usage-limit menu is open on \(owner): \(rows). Answer it " + CLIOutcome.terminal
                                + " (the line picks 1: change the number to pick another).",
                                command: "vibeswitcher reply " + ShellWord.quote(SessionCommand.short(id)) + " 1 --shown-menu " + ShellWord.quote(json)))
    }

    /// What the receipt asks of the person, or nil when nothing waits on them: the one thing's own step, or, when several
    /// wait, all of them named, and one command that shows them: `approve` when it lists every one, else `status --long`
    /// (which says everything: `approve` does not list a newer build or a notice).
    static func nextNeed(_ result: WireKinds.Status.Result, modeLines: [String] = [], journal: [String] = [], lookAtWrong: Bool = true) -> CLIOutcome.Step? {
        let found = waits(result, modeLines: modeLines, journal: journal, lookAtWrong: lookAtWrong)
        guard found.count > 1 else { return found.first?.step }
        return .init(reason: "\(found.count) things wait on you: " + found.map(\.label).joined(separator: "; ") + ". Run this " + CLIOutcome.terminal + " to see them.",
                     command: found.allSatisfy(\.approveLists) ? "vibeswitcher approve" : "vibeswitcher status --long")
    }

    /// `next:` as the body prints it: the server's line. When the server says nothing waits on the person while the body
    /// does (its count leaves out approvals, non-blocking questions, pushes and notices), it is not printed beside a
    /// "Needs you": the line is this command line's own, the receipt's step.
    static func nextLine(_ result: WireKinds.Status.Result, modeLines: [String] = [], journal: [String] = []) -> String? {
        guard let step = NextStep.Step(result.next) else { return nil }
        if step.kind == .nothing, let need = nextNeed(result, modeLines: modeLines, journal: journal) {
            return NextStep.Step(kind: .question, command: need.command, reason: need.reason).line
        }
        // Several held changes: the server's step names one card's command; the receipt's is the batch's (`batchCommand`).
        let cards = result.cards
        if step.kind == .held, step.command != nil, step.command != "vibeswitcher approve", (cards?.own ?? []).isEmpty,
           (cards?.config ?? 0) + (cards?.base ?? 0) > 1 {
            return NextStep.Step(kind: .held, command: "vibeswitcher approve", reason: step.reason + "; `approve` takes all the held changes").line
        }
        return step.line
    }

    /// The default `status`: 9 lines at most. The one next step (`NextStep`); the node and its build; the page and whether it can act; the sessions and
    /// leads, counted; whether the leads start Codex workers; the open cards; what waits on the user, each kind with the command that settles it; and the first
    /// thing wrong (a restart not yet acknowledged, the unit's last failure, a start or stop nothing explains, a path the
    /// host took back, a notice), with how many more; then where the rest is (`--long`).
    static func short(_ result: WireKinds.Status.Result, modeLines: [String], journal: [String], branchRuns: String) -> [String] {
        var out: [String] = []
        // The one next step first (`NextStep`, the server's): what `doctor --next` and the page's banner say.
        if let line = nextLine(result, modeLines: modeLines, journal: journal) { out.append(line) }
        let build = result.server?.commit.map { String($0.prefix(12)) } ?? "?"
        out.append("node \(inert(result.node)): build \(inert(build)), up since \(inert(result.server?.startedAt)). \(branchRuns)")
        out.append(shortWebLine(result.web, tailnet: result.webTailnet))
        let sessions = result.sessions ?? []
        let agents = Dictionary(grouping: sessions.compactMap { $0["agent"]?.string }, by: { $0 }).map { "\($0.value.count) \(inert($0.key))" }.sorted()
        // The leads a host restart ended said so, not running (`CardText.shortLeads`).
        out.append("sessions: \(sessions.count)" + (agents.isEmpty ? "" : " (\(agents.joined(separator: ", ")))")
                   + "; " + CardText.shortLeads((result.leads ?? []).filter { $0["root"]?.string != nil }))
        // Whether the leads start Codex workers, and why not (`LeadEngine.codexWorkers`: the launcher's switch).
        out.append(LeadEngine.codexWorkersLine(result.codexWorkers))
        let cards = result.cards
        func counted(_ count: Int?, _ one: String, _ many: String) -> String? {
            guard let count, count > 0 else { return nil }
            return "\(count) \(count == 1 ? one : many)"
        }
        let open = [counted(cards?.questions, "question", "questions"), counted(cards?.approvals, "approval", "approvals"),
                    counted(cards?.config, "held config", "held config"), counted(cards?.base, "base move", "base moves")].compactMap { $0 }
        out.append("open cards: " + (open.isEmpty ? "none" : open.joined(separator: ", ")))
        if let line = waitingLine(cards, pushes: pushRoots(result), limits: limitWaits(result), batch: batchCommand(result)) { out.append(line) }
        let wrong = wrongLines(result, modeLines: modeLines, journal: journal)
        if let first = wrong.first {
            out.append("needs a look: \(first)" + (wrong.count > 1 ? "; and \(wrong.count - 1) more" : ""))
        }
        out.append("more: vibeswitcher status --long")
        return out
    }

    /// The page in one line: its address (and the tailnet's), and whether it can act.
    static func shortWebLine(_ web: NodeWire.Value?, tailnet: NodeWire.Value?) -> String {
        guard let web, let state = web["state"]?.string else { return "web: not known (an older server)" }
        let level = web["acts"]?["level"]?.string ?? (web["acts"]?["on"]?.bool == true ? "trust" : "off")
        let acts: String
        switch level {
        case "trust": acts = "the page acts as you at each click"
        case "confirm": acts = "the page acts with your passkey"
        default: acts = "the page reads and drafts, it can't act"
        }
        let there = tailnet?["state"]?.string == "listening"
            ? " and http://\(inert(tailnet?["name"]?.string)):\(tailnet?["port"]?.int.map(String.init) ?? "?")/ on the tailnet" : ""
        switch state {
        case "off": return "web: off (`vibeswitcher web` opens it)"
        case "listening":
            let pages = web["connections"]?.int ?? 0
            return "web: http://127.0.0.1:\(web["port"]?.int.map(String.init) ?? "?")/\(there), \(pages) page\(pages == 1 ? "" : "s") open; \(acts)"
        default: return "web: \(inert(state))"
        }
    }

    /// What waits on the user, each kind with the one command that settles it: held config and base moves
    /// `vibeswitcher approve` takes with one code, and those it sets aside by their own command (held config whose accept
    /// records the project's rules: `config held FOLDER`; a base that moved from a commit the node hadn't recorded:
    /// `base show FOLDER`), and the questions and approvals to answer. Nil when nothing waits.
    static func waitingLine(_ cards: WireKinds.Status.CardCounts?, pushes: [String] = [], limits: [Wait] = [], batch command: String = "vibeswitcher approve") -> String? {
        let own = cards?.own ?? []
        var parts: [String] = []
        let batch = max(0, (cards?.config ?? 0) + (cards?.base ?? 0) - own.count)
        if batch > 0 { parts.append("\(batch) to accept: `\(command)`") }
        // Each set aside with its card's own command (`CardStore.Card.settle`, the one the page and `approve` say too).
        for card in own {
            let what = card.kind == "config" ? "rules to confirm" : "a base move"
            parts.append("\(what) in \(inert((card.folder as NSString).lastPathComponent)): `\(inert(card.settle))`")
        }
        let answers = (cards?.questions ?? 0) + (cards?.approvals ?? 0)
        if answers > 0 { parts.append("\(answers) to answer: `vibeswitcher questions`") }
        parts += pushes.map { "a push asked for in \(inert(($0 as NSString).lastPathComponent)): `vibeswitcher push \(ShellWord.quote($0))`" }
        parts += limits.map { "\($0.label): `\(inert($0.step.command))`" }
        return parts.isEmpty ? nil : "waiting on you: " + parts.joined(separator: "; ")
    }

    /// What is wrong, most pressing first, each in a few words with what to do: the host not connected, a restart not
    /// yet acknowledged, the journal's warnings, a path the host took back, the mode's warning, the server's notices.
    static func wrongLines(_ result: WireKinds.Status.Result, modeLines: [String], journal: [String]) -> [String] {
        var wrong: [String] = []
        if let state = result.host?.state, state != "connected" { wrong.append("the node's host is \(inert(state))") }
        if let unanswered = result.host?.vaultUnanswered {
            wrong.append("the node's server can't record anything in its host's vault (\(inert(unanswered))): it starts afresh on its own; `vibeswitcher stop` unloads it")
        }
        if let unchecked = NodeTexts.uncheckedNotice(result.accepted ?? [], ruleMode: result.rule?.mode) { wrong.append(unchecked) }
        // The journal's lines but its informational ones (the last start's line, no journal to read on a scratch node).
        wrong += journal.filter { line in
            !line.hasPrefix("journal: the node's last start at") && !line.hasPrefix("journal: no ")
                && !(line.hasPrefix("the node's unit last ended: success"))
        }.map { $0.hasPrefix("journal: ") ? String($0.dropFirst("journal: ".count)) : $0 }
        wrong += (result.host?.notes?.replacedPaths ?? []).map { "the host took back its path \(inert($0))" }
        wrong += modeLines
        wrong += (result.notices ?? []).map(inert)
        return wrong
    }

    /// The last update check's answer beside its notice (a newer build is a notice, whose one line is `vibeswitcher
    /// update`): up to date, or why it couldn't look; and a newer commit not yet installable, with each workflow's state.
    /// Nil before a look, and on a server that doesn't check (a scratch node).
    static func updateLine(_ update: NodeWire.Value?) -> String? {
        guard let update, update != .null else { return nil }
        let pending = update["pending"].flatMap { try? $0.wire(UpdateWatch.Pending.self) }.map(UpdateWatch.pendingLine)
        if update["commit"]?.string != nil { return pending.map { "updates: " + inert($0) } }
        let tail = pending.map { "; " + inert($0) } ?? ""
        return UpdateWatch.statusLine(problem: update["problem"]?.string.map(inert), checkedAt: update["checkedAt"]?.string.map(inert)).map { $0 + tail }
    }

    /// What the journal says that the user should see (EN-D15): a host restart the server saw (`restart`, E8) with how
    /// the host ended and whether a `vibeswitcher start` explains it, until acknowledged; unexplained starts, stops and
    /// server restarts not yet acknowledged, how the unit's last process ended, and `NodeJournal.marks` (given the
    /// server's `epoch`).
    static func journalLines(_ context: NodeContext, accepted: [NodeWire.Value], epoch: String?, restart: NodeWire.Value? = nil, long: Bool = true) -> [String] {
        let entries: [JournalEntry]
        let state = context.unitState()
        let ended = state?.result.map { "it last ended \(inert($0)), status \(inert(state?.execMainStatus))" }
        switch context.journalEntries() {
        case .failure(let failure):
            // Without a journal the restart is still said, and that nothing here can say how the host ended.
            return restartLines(restart, ended: ended ?? "how it ended isn't known (\(failure.reason))", explained: nil, acknowledged: false, long: long)
                + NoJournal.statusLines(reason: failure.reason, scratch: context.isScratch, journalctl: context.journalctl)
        case .success(let read): entries = read
        }
        let rule = context.journalRule
        var lines: [String] = []
        if let at = restart?["at"]?.string.flatMap(NodeWire.date) {
            let event = NodeJournal.Event(kind: .start, at: at)
            lines += restartLines(restart, ended: ended ?? "how it ended isn't known (the node's unit says nothing)",
                                  explained: NodeJournal.unexplained(starts: [event], entries: entries, rule: rule).isEmpty,
                                  acknowledged: NodeJournal.acknowledged(event, entries: entries, rule: rule), long: long)
        }
        if let state, let result = state.result {
            lines.append("the node's unit last ended: \(inert(result)), status \(inert(state.execMainStatus)), started \(inert(state.execMainStartTimestamp))")
        }
        // Each start with the host's line, taken only from the unit's main pid and the user (ST-D24, the start plan's S5).
        let events = NodeJournal.events(entries, mainPID: state?.execMainPID, uid: rule.uid)
        if let last = events.last(where: { $0.kind == .start }), let detail = last.detail {
            lines.append("journal: the node's last start at \(NodeWire.dateText(last.at)): \(inert(detail))")
        }
        for event in NodeJournal.unexplained(starts: events, entries: entries, rule: rule)
            where !NodeJournal.acknowledged(event, entries: entries, rule: rule) {
            lines.append("journal: a \(event.kind.rawValue) at \(NodeWire.dateText(event.at)). No matching `start` or `stop` entry from a recognized terminal scope. Desktop terminals in the user manager cannot confirm it. If you recognize the event, run `vibeswitcher status --ack` from SSH or a console"
                         + (event.detail.map { "; its host said: \(inert($0))" } ?? ""))
        }
        let requests = accepted.map { ($0["kind"]?.string ?? "?", $0["action"]?.string, $0["at"]?.string.flatMap(NodeWire.date)) }
        lines += NodeJournal.marks(accepted: requests, epoch: epoch, entries: entries, rule: rule).map { "journal: " + $0 }
        return lines
    }

    /// The host restart the server saw (E8), until acknowledged: when, what it reset, how the host before ended
    /// (`ended`) and whether a `vibeswitcher start` or `stop` entry explains it (`explained`; nil: no journal to ask).
    /// Not `long`: what happened and what to do, in one line; `long`: how the host before ended, whether a start explains
    /// it, and what the restart reset.
    static func restartLines(_ restart: NodeWire.Value?, ended: String, explained: Bool?, acknowledged: Bool, long: Bool = true) -> [String] {
        // Acknowledged by the journal, or by the server: a `journal.ack` approved at the Mac's dialog (no journal there).
        guard let restart, let at = restart["at"]?.string, !acknowledged, restart["acknowledged"]?.bool != true else { return [] }
        guard long else { return ["the node restarted at \(inert(at)): it asks you to confirm each project's rules once (`vibeswitcher status --ack` once read)"] }
        let explains: String
        switch explained {
        case true?: explains = "a `vibeswitcher start` or `stop` entry from a recognized terminal scope explains it"
        case false?: explains = "no `vibeswitcher start` or `stop` entry from a recognized terminal scope explains it"
        case nil: explains = "whether you started it can't be read"
        }
        return ["restart: the node restarted at \(inert(at)) (the one before started at \(inert(restart["before"]?.string))): it asks you to confirm "
                + "each project's rules once; \(ended); \(explains); what it forgot: \(inert(restart["reset"]?.string)) (`vibeswitcher status --ack` once read)"]
    }

    /// `status --ack`: the journal entry that clears what it shows, after the typed code.
    static func acknowledge() -> Int32 {
        let context = NodeContext.current()
        if let unbuilt = context.usersNodeRefusal { return Say.unbuilt(unbuilt) }
        context.sayScratch()
        switch JournalAck.route(scratch: context.isScratch, standIn: context.isScratch && context.journalSocket != nil,
                                systemJournal: Platform.Service.journalctl != nil) {
        case .none(let why): return Say.refused(why)
        case .server: return acknowledgeOnServer(context)
        case .journal: break
        }
        let action = UUID().uuidString.lowercased()
        let outcome = TypedWord.ask(code: NodeIds.code(action: action), what: JournalAck.what)
        guard outcome == .typed else { return Say.refused(TypedWord.refusal(outcome)) }
        // The acknowledgment's entry (`JournalAck.entry`), through the command line's writer (`JournalWriter`): the server's
        // `journal.ack` writes none, only the vault's record.
        guard context.writeJournal(JournalAck.entry(action: action)) else {
            Say.err("vibeswitcher: the acknowledgment couldn't be written to the journal")
            return 1
        }
        Say.out("acknowledged")
        return 0
    }

    /// `status --ack` where there is no journal (`JournalAck.route`'s `server`: the Mac): the node's server's
    /// `journal.ack`, under the rule every change is asked by (the typed code, or the Mac's dialog), which records it in
    /// the vault as the user's. Nothing is written to a journal socket.
    static func acknowledgeOnServer(_ context: NodeContext) -> Int32 {
        let client: NodeClient
        switch NodeClient.connect(context) {
        case .failure(let failure): return Say.failed(failure)
        case .success(let connected): client = connected
        }
        let action = UUID().uuidString.lowercased()
        let said = TypedWord.said(approval: client.approvalRule, action: action, what: JournalAck.whatOnServer)
        guard case .success(let typed) = said else { return Say.refused(said.refusal) }
        switch client.change(WireKinds.JournalAck.self, WireNoArgs(), action: action, typed: typed) {
        case .failure(let failure): return Say.failed(failure)
        case .refused(let reply): return Say.replyError(reply)
        case .success(let result, _):
            guard result.recorded == "vault" else {
                Say.err("vibeswitcher: the node's server answered without recording the acknowledgment (\(inert(result.said)))")
                return 1
            }
            // Approved at the Mac's dialog, the server cleared the restart's line and says which (`clearedSaid`).
            Say.out(result.counts == true ? "acknowledged: " + inert(result.said) : JournalAck.recordedOnServer)
            return 0
        }
    }

    /// Untrusted text for the terminal (`ConfigSeal.inert`, no length limit).
    static func inert(_ text: String?) -> String { ConfigSeal.inert(text ?? "?", limit: .max) }

    /// `status`'s `web` (the live plan's I1) as one line: the page's address while it listens, with the tokens and
    /// pages, or why the port couldn't be had; nil from a server that doesn't say.
    /// Whether the reserved backend is held (`ServeBackend`): the user's node on Linux, read here from `/proc/net/tcp`
    /// (root's listening row at 127.0.0.1:47831 is the system socket unit's), never from the server.
    static func serveLines(isScratch: Bool) -> [String] {
        guard Platform.Service.manager == .systemd, !isScratch else { return [] }
        return [ServeBackend.statusLine(ServeBackend.holder(procNetTCP: ServeBackend.procNetTCP()))]
    }

    static func webLine(_ web: NodeWire.Value?) -> String? {
        guard let web, let state = web["state"]?.string else { return nil }
        let tokens = web["tokens"]?.int ?? 0, connections = web["connections"]?.int ?? 0
        // Acting from the page (its level, since when, the acting pages open); and that pairings are the host's vault's.
        let acts = web["acts"].map { acts -> String in
            let level = acts["level"]?.string ?? (acts["on"]?.bool == true ? "on" : "off")
            let since = acts["since"]?.string.flatMap(NodeWire.date).map { " since \(NodeWire.dateText($0))" } ?? ""
            return "; acting from the page: \(inert(level))\(level == "off" ? "" : since)" + ((acts["pages"]?.int ?? 0) > 0 ? ", \(acts["pages"]?.int ?? 0) acting" : "")
        } ?? ""
        let vault = "; pairings are kept by the host: after a host restart, pair each page again (`vibeswitcher web`)"
        switch state {
        case "off": return "web: off (`vibeswitcher web` opens it)" + (tokens > 0 ? "; \(tokens) tokens alive" : "") + acts
        case "listening":
            return "web: http://127.0.0.1:\(web["port"]?.int.map(String.init) ?? "?")/, \(tokens) tokens alive, \(connections) pages open" + acts + vault
        default: return "web: \(inert(state))"
        }
    }

    /// The user's node's page on the tailnet (`web --tailnet`), when the server has one.
    static func tailnetLine(_ web: NodeWire.Value?) -> String? {
        guard let web, let state = web["state"]?.string else { return nil }
        let tokens = web["tokens"]?.int ?? 0, connections = web["connections"]?.int ?? 0
        switch state {
        case "off": return "web on the tailnet: off (`vibeswitcher web --tailnet` opens it)" + (tokens > 0 ? "; \(tokens) tokens alive" : "")
        case "listening":
            let place = "http://\(inert(web["name"]?.string)):\(web["port"]?.int.map(String.init) ?? "?")/ (\(inert(web["address"]?.string)))"
            return "web on the tailnet: \(place), \(tokens) tokens alive, \(connections) pages open"
        default: return "web on the tailnet: \(inert(state))"
        }
    }

    /// `{"format":1,"node":"local","sessions":[{"id","terminal","agent","cwd","status","since"}]}`: `cwd` null when
    /// it isn't known, `since` an ISO 8601 date.
    static func json(_ sessions: [LocalSession]) -> String {
        let dates = ISO8601DateFormatter()
        let report: [String: Any] = [
            "format": format,
            "node": LocalSessions.node,
            "sessions": sessions.map { session -> [String: Any] in
                ["id": session.id, "terminal": session.terminal, "agent": session.agent.rawValue,
                 "cwd": session.cwd ?? NSNull(), "status": session.statusWord, "since": dates.string(from: session.since)]
            },
        ]
        let data = (try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: NodeWire.printable(data), as: UTF8.self)
    }

    /// One line a session, in columns: `ttypts3  claude  /home/me/project  needs you  since 14:03:21`.
    static func lines(_ sessions: [LocalSession]) -> String {
        guard !sessions.isEmpty else { return "No agent sessions." }
        let clock = DateFormatter()
        clock.dateFormat = "HH:mm:ss"
        let day = DateFormatter()
        day.dateFormat = "yyyy-MM-dd HH:mm"
        let rows = sessions.map { session in
            [session.terminal, session.agent.rawValue, session.cwd ?? "?", session.status.word.text,
             "since " + (Calendar.current.isDateInToday(session.since) ? clock : day).string(from: session.since)]
        }
        let widths = (0..<4).map { column in rows.map { $0[column].count }.max() ?? 0 }
        return rows.map { row in
            row.enumerated().map { column, word in
                column < widths.count ? word.padding(toLength: widths[column], withPad: " ", startingAt: 0) : word
            }.joined(separator: "  ")
        }.joined(separator: "\n")
    }
}
