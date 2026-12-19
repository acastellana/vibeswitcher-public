import Foundation
import VibeCore

extension Requests {
    // MARK: status

    /// How long `status` waits for the host's notes before it answers with the last ones it has.
    public static let notesWait: TimeInterval = 5

    func status(_ request: NodeWire.Request, reply: @escaping (NodeWire.Reply) -> Void) {
        let waiting = Waiting()
        let answer = { [weak self] in
            guard let self, !waiting.answered else { return }
            waiting.answered = true
            reply(.init(re: request.id, typed: self.statusResult()))
        }
        refreshNotes(answer)
        queue.asyncAfter(deadline: .now() + Self.notesWait) { answer() }
    }

    /// `status`'s notices, in order: the node stopping; each lead's (E5); the refresh's (E7); a host restart's and a lead
    /// with no role (E8); a project due a prompt audit, a team session behind a dialog nothing reads, a board that
    /// cleared, and a session left alone (2026-11-20). On `queue`.
    /// `reminders`: the sessions' (`NodeSessions.reminderNotices`), when the caller has them already.
    /// `forPage`: the `node` stream's (`NodeStatusStore`), without the notices a value of its own carries for the page
    /// to show with its buttons (the no-terminal inventory's C3 and C4): the reopen offer (`reopenOffer`) and the prompt
    /// audits due (`promptAudits`); the command line's `status` keeps them as they are.
    func statusNotices(reminders: [String]? = nil, forPage: Bool = false) -> [String] {
        var notices = stopping ? ["the node is stopping"] : []
        notices += engine?.leads.leads.values.sorted { $0.root < $1.root }.compactMap(\.displayNotice) ?? []
        // A lead whose last turn failed (F8, 2026-11-29: "Please run /login · API Error: 401" read as done and quiet).
        notices += engine?.leads.leads.values.sorted { $0.root < $1.root }.compactMap { lead in
            guard lead.turn?.state == "apiError", let error = lead.turn?.error else { return nil }
            return "the lead of \(LeadMail.project(of: lead.root)) stopped: its last turn ended on an API error (\(error))"
        } ?? []
        notices += engine?.notices.sorted { $0.key < $1.key }.flatMap(\.value) ?? []
        notices += engine?.secondAcceptNotices ?? []
        notices += ((forPage ? engine?.leadRestartNotices : engine?.restartNotices) ?? []) + (engine?.rolelessNotices ?? [])
        if !forPage { notices += engine?.promptAuditNotices ?? [] }
        notices += engine?.unknownDialogNotices ?? []
        notices += engine?.leadProgramNotices() ?? []
        notices += engine?.claimNotices ?? []
        notices += engine?.allDoneNotices ?? []
        notices += engine?.toolchainNotices ?? []
        notices += engine?.pluginNotices ?? []
        notices += reminders ?? sessions?.reminderNotices() ?? []
        // A hosted Claude whose hooks deliver nothing (`HookSilence`: unseen for three days in 2026-12).
        notices += sessions?.hookSilenceNotices() ?? []
        if let stuck = notes?.notes.serverStuckInARow, stuck >= Self.stuckNoticeAfter {
            notices.append("the server ended stuck \(stuck) times in a row (its engine's queue didn't answer), and the host started it again each time: its log says what it was doing; if it goes on, `vibeswitcher stop`, then `vibeswitcher start`")
        }
        if let notice = updates?.notice { notices.append(notice) }
        if let notice = hooksLook.notice { notices.append(notice) }
        return notices
    }

    /// `status`'s result: the node, the server, the host (its live sessions counted: what `stop` ends, its confirmation's
    /// count; the review of the start plan's S3) and its notes, the rule, the sessions, leads and cards
    /// (none before E4 and E6), the accepted requests and the notices (the node stopping; a lead whose board names a
    /// session the vault doesn't bind, E5; a base move that refused a running lead's merge, E7's refresh; a host restart
    /// that ended a project's team, and a running lead the vault gives no role, E8), and the last host restart
    /// (`restart`, E8: the command line shows it with how the host ended). On `queue`.
    /// `forPage`: as the `node` stream carries it (`statusNotices(forPage:)`).
    public func statusValue(forPage: Bool = false) -> NodeWire.Value { NodeWire.Value(wire: statusResult(forPage: forPage)) }

    /// `status`'s result, typed (`WireKinds.Status`); `forPage`: the `node` stream's notices. On `queue`.
    public func statusResult(forPage: Bool = false) -> WireKinds.Status.Result {
        typealias Status = WireKinds.Status
        let list = sessions?.sessions ?? []
        // Each once per status (the review's row 19): the switch's blockers walk the host's sessions, the reminders the scan's.
        let switching = switchBlockersNow()
        let due = sessions?.reminders() ?? []
        let reminders = NodeSessions.notices(due)
        var result = Status.Result()
        result.node = NodeIds.node
        result.epoch = epoch
        result.root = root.path
        // The machine's name and system, for the page's identity of the node (2026-11-29).
        result.machine = NodeMachine.current
        result.room = engine?.room.reading
        // What the node has to work with, nothing run (the Network page, 2026-11-29).
        result.tools = NodeTools.current(claudeLink: engine?.preflight.claudeLink ?? NodePreflight.claudeLink(root: root),
                                         codexLink: NodePreflight.codexLink(root: root), git: engine?.preflight.git ?? Platform.Tools.git)
        result.server = Status.Server(pid: Int(serverPID), startedAt: NodeWire.dateText(startedAt), commit: commit)
        result.host = Status.Host(startedAt: link.hostStartedAt.map(NodeWire.dateText), pid: link.hostPID.map { Int($0) }, state: Self.word(link.state),
                                  liveSessions: link.sessions.filter(\.isLive).count, notes: notes.map { Self.notes($0.notes, at: $0.at) },
                                  vaultUnanswered: link.vaultCalls.unanswered)
        result.rule = Status.Rule(mode: rule.mode.rawValue, says: rule.says, scopes: rule.scopes.map(\.pattern))
        result.sessions = list.map { session in
            let id = NodeSessions.id(of: session)
            return session.liveValue(prompt: sessions?.prompts.values[id], draft: sessionDrafts.values[id], queued: heldSends.values[id] ?? [])
        }
        result.leads = (engine?.leads.leads.values.sorted { $0.root < $1.root } ?? []).map(leadValue)
        result.cards = Self.counts(engine?.cards.counts() ?? [:], open: engine?.cards.list() ?? [])
        result.plugins = engine?.plugins.onValue ?? .array([])
        result.accepted = accepted.map(\.value)
        result.notices = statusNotices(reminders: reminders, forPage: forPage)
        // The reminders due now, each its session's (the page notifies once an episode: "Remind me about waiting or
        // stuck sessions", 2026-11-22).
        result.reminders = due.map(\.value)
        result.restart = engine?.restartValue ?? .null
        result.reopen = engine?.offeredValue ?? .array([])
        // The offer and the prompt audits due as values (C3, C4, 2026-11-26): the page's cards and their buttons.
        result.reopenOffer = engine?.reopenOfferValue ?? .null
        result.promptAudits = engine?.promptAuditValue ?? .array([])
        result.ended = engine?.endedValue ?? .array([])
        result.ending = engine?.endingValue ?? .array([])
        // As last read off the queue (`refreshBuilds`): null until the first read is in.
        result.builds = installRoot == nil ? nil : builds.flatMap { try? $0.wire(Status.Builds.self) }
        result.web = webValue?() ?? NodeStatusStore.webOff
        result.usage = engine?.usage.map(NodeUsage.value)
        result.boost = engine?.boostValue
        // Keep-awake (`NodeKeepAwake`): whether the machine is held awake now, and why; absent on a scratch node.
        result.keepAwake = engine?.keepAwake?.state.value
        // The threshold past which a wait on the user is late, for the page (`UserWaits`).
        result.waits = .object(["alertMinutes": .int(engine?.waitAlertMinutes ?? UserWaits.defaultMinutes)])
        // Whether the leads this node starts can start Codex workers, by the launcher's switch (retire-v1's check).
        result.codexWorkers = LeadEngine.codexWorkers(codexSandboxMeasured: codexSandboxMeasured)
        // What refuses a switch now (decision 6), less the workers it would park (`SwitchPark`, by the last look).
        result.switchBlockers = switching.blockers
        result.switchParks = switching.parks
        // A pending switch (`PendingSwitches`): what it waits on, and its state for the page and `status`.
        pendingSwitches?.waiting(on: switching.blockers)
        result.pendingSwitch = pendingSwitchValue
        // The user's node's tailnet page, for the command line (not in the `node` stream: `NodeStatusStore.value`).
        if let tailnet { result.webTailnet = tailnet.value() }
        // The last update check's answer, for the command line (the page has its notice).
        if let updates { result.update = updates.value }
        // The one next step (`NextStep`): `status`'s first line, `doctor --next` and the page's banner, from what this
        // server knows (it runs, so a build is installed and start's preflight passed).
        result.next = NextStep.now(NextStep.serverFacts(
            home: home, system: NodeDoctor.system, buildsFolder: installRoot, build: notes?.notes.build ?? commit,
            cards: engine?.cards.list() ?? [], update: result.update, teams: switching.blockers)).value
        // The health digest (`status --health`, the page's This node).
        if let health {
            result.health = health.value(serverRestarts: notes?.notes.serverRestarts, refusedConnections: notes?.notes.refusedAppConnections,
                                         hostRestartAt: engine?.restartValue["at"]?.string.flatMap(NodeWire.date),
                                         waiting: reminders, serverEnd: notes?.notes.lastServerEnd)
        }
        return result
    }

    /// A lead as `status` lists it: the store's, with its open and blocking questions and its open cards (E6), and how
    /// many of the witness's looks this server applied for it (`looks`, E8's review).
    func leadValue(_ lead: LeadStore.Lead) -> NodeWire.Value {
        guard case .object(var fields) = lead.value else { return lead.value }
        fields["looks"] = .int(engine?.witnessLooks[lead.root] ?? 0)
        let open = engine?.cards.list(project: lead.project) ?? []
        let questions = open.filter { $0.kind == .question || $0.kind == .approval }
        fields["questions"] = .object(["open": .int(questions.count), "blocking": .int(questions.filter(\.isBlocking).count)])
        fields["cards"] = .array(open.map { .string($0.id) })
        // The user's tells to it with their words, and whether it took each (`UserDeliveries.swift`), and its answers to
        // them (`reply.post`, `LeadTalk.swift`): what the page's feed shows of the two sides.
        fields["told"] = engine?.deliveryMarks.values[lead.root]?["told"] ?? .array([])
        fields["replies"] = engine?.deliveryMarks.values[lead.root]?["replies"] ?? .array([])
        return .object(fields)
    }

    /// Open cards counted by kind, as `status` gives them.
    static func counts(_ counts: [CardStore.Kind: Int], open: [CardStore.Card] = []) -> WireKinds.Status.CardCounts {
        // What `vibeswitcher approve` sets aside: held config and base moves whose settling command (`settle`) is their own.
        let own = open.filter { [.configHeld, .baseMove].contains($0.kind) && !$0.approveTakes }.compactMap { card -> WireKinds.Status.CardCounts.Own? in
            guard let settle = card.settle else { return nil }
            return .init(folder: card.root, kind: card.kind == .configHeld ? "config" : "base", settle: settle)
        }.sorted { ($0.folder, $0.settle) < ($1.folder, $1.settle) }
        return .init(questions: counts[.question] ?? 0, approvals: counts[.approval] ?? 0, config: counts[.configHeld] ?? 0, base: counts[.baseMove] ?? 0,
                     own: own.isEmpty ? nil : own)
    }

    static func word(_ state: HostLink.State) -> String {
        switch state {
        case .connecting: return "connecting"
        case .connected: return "connected"
        case .gone(let why): return "gone: " + why
        }
    }

    static func value(_ notes: HostNotes, at: Date) -> NodeWire.Value { NodeWire.Value(wire: Self.notes(notes, at: at)) }

    /// The host's notes as `status` gives them.
    static func notes(_ notes: HostNotes, at: Date) -> WireKinds.Status.Notes {
        .init(startedAt: NodeWire.dateText(notes.startedAt), serverRestarts: notes.serverRestarts, replacedPaths: notes.replacedPaths,
              refusedAppConnections: notes.refusedAppConnections, lockHeldElsewhere: notes.lockHeldElsewhere, build: notes.build,
              at: NodeWire.dateText(at))
    }

    /// A session as `status` lists it; its status word as `status --probe` writes one.
    static func value(_ session: Session) -> NodeWire.Value {
        .object(["id": .string(NodeSessions.id(of: session)), "terminal": .string(session.tty), "agent": .string(session.agent.rawValue),
                 "cwd": session.cwd.map(NodeWire.Value.string) ?? .null, "status": .string(statusWord(session.status)),
                 "since": .date(session.statusSince), "hosted": .bool(session.hostID != nil),
                 "role": session.teamRole.map { .string("\($0)") } ?? .null])
    }

    /// `needs-you`, `working`, …: the glossary's word in kebab case, as `LocalSession.statusWord`.
    public static func statusWord(_ status: SessionStatus) -> String {
        status.word.rawValue.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1-$2", options: .regularExpression).lowercased()
    }

    // MARK: seen

    /// `seen` with `session` (a node's session id): the session counts as seen now (`NodeSessions.acknowledge`,
    /// the app's looking at its tab), so its finished turn reads `idle`. A web page sends it while it has the session
    /// open. It changes nothing but the seen mark, so it needs no voice: anyone that reads (a page's `read` right).
    func seen(_ request: NodeWire.Request, reply: @escaping (NodeWire.Reply) -> Void) {
        // A project's all-done cards seen (the board's `allDone`, the app's `AllDoneWatch.see`): only that mark changes.
        if let project = request.args?["project"]?.string, !project.isEmpty {
            guard let engine, let root = engine.leads.leads[project]?.root else {
                return reply(.init(re: request.id, error: .init(.gone, "no lead's project \(ConfigSeal.inert(project, limit: 80)) on this node")))
            }
            guard let mark = request.args?["mark"]?.string, !mark.isEmpty else {
                return reply(.init(re: request.id, error: .init(.badArgs, "seen for a project needs the displayed mark ID")))
            }
            return engine.allDone.see(root: root, id: mark) { outcome in
                switch outcome {
                case .success(let changed): reply(.init(re: request.id, result: .object(["changed": .bool(changed)])))
                case .failure: reply(.init(re: request.id, error: .init(.refused, "The board could not be updated.")))
                }
            }
        }
        guard let id = request.args?["session"]?.string, !id.isEmpty else {
            return reply(.init(re: request.id, error: .init(.badArgs, "seen needs a session or a project")))
        }
        guard let sessions else { return reply(.init(re: request.id, error: .init(.notYet, "this server keeps no session list"))) }
        sessions.acknowledge(id) { found in
            reply(found ? .init(re: request.id, result: .object([:]))
                : .init(re: request.id, error: .init(.gone, "no session \(ConfigSeal.inert(id, limit: 80)) on this node")))
        }
    }

    // MARK: hooks

    /// `hooks.install` / `hooks.remove` with `agents`, a list of `claude` and `codex` (the start plan's S6, ST-D17): the
    /// hooks written in the server's home as the app, then sealed (`HooksRequest`), on the engine's read queue (the vault's
    /// calls block on the host), the programs checked against the host's notes' `binaries` as last asked. The result
    /// names what was written: `programs` (install) and `configs`.
    func hooks(_ request: NodeWire.Request, reply: @escaping (NodeWire.Reply) -> Void) {
        let names = request.args?["agents"]?.array?.compactMap(\.string) ?? []
        let agents = Agent.allCases.filter { agent in names.contains(agent.rawValue) }
        guard !names.isEmpty, names.allSatisfy({ Agent(rawValue: $0) != nil }) else {
            return reply(.init(re: request.id, error: .init(.badArgs, "\(request.kind) needs agents, a list of claude and codex")))
        }
        // On the Mac the app installs the hooks: refused on every node before anything is read or written.
        if hooksBeside { return reply(.init(re: request.id, error: .init(.refused, HooksRequest.besideAppRefusal))) }
        let install = request.kind == "hooks.install"
        guard !install || nodeRoot != nil else {
            return reply(.init(re: request.id, error: .init(.refused, "this server has no build folder to install the hooks' programs from")))
        }
        let (nodeRoot, home, vault, commit, root) = (self.nodeRoot ?? "", self.home, link.vault, self.commit, self.root)
        // The Codex the user was shown before the typed code (`hooks install`'s confirmation): trusted by only while the
        // link still resolves to it.
        let shownCodex = request.args?["codex"]?.string
        // The reply, or (install with Codex) the step that trusts Codex's hooks and gives it: run off the board reads'
        // queue, as it waits on `codex app-server` (`NodeCodexTrust.limit`).
        let work = { (binaries: [String: String]?, hostBuild: String?) -> (reply: NodeWire.Reply, trusting: (() -> NodeWire.Reply)?) in
            var hooks = HooksRequest(nodeRoot: nodeRoot, home: home, binaries: binaries, vault: vault)
            // Past the Mac's refusal above (`hooksBeside`): this server's own rule, not the build's.
            hooks.beside = false
            // While the host runs another build than this server, a program that isn't its `binaries` entry is the
            // build switch not finished yet (the server restarts onto it once idle), said so.
            (hooks.hostBuild, hooks.serverBuild) = (hostBuild, commit == "unknown" ? nil : commit)
            let configs = agents.map { hooks.configPath($0) }
            if install {
                switch hooks.install(agents: agents) {
                case .failure(let refusal): return (.init(re: request.id, error: .init(.refused, refusal.text)), nil)
                case .success(let installed):
                    let result = WireKinds.HooksInstall.Result(programs: installed.programs, configs: installed.configs)
                    guard agents.contains(.codex) else { return (.init(re: request.id, typed: result), nil) }
                    return (.init(re: request.id, typed: result), { [hooks] in
                        var trusted = result
                        // The user's node, its systemd manager reachable: in a transient scope of its own (as update
                        // runs install-node); a scratch node, or no manager: its own process group.
                        let scope = NodeFolders.isUsersRoot(root, accountHome: VibePaths.accountHome) && SwitchSealCheck.userManagerRefusal() == nil
                            ? "/usr/bin/systemd-run" : nil
                        (trusted.trusted, trusted.trustNote) = hooks.trustCodex(shown: shownCodex, root: root, expected: installed.codexPositions, scope: scope)
                        return .init(re: request.id, typed: trusted)
                    })
                }
            }
            switch hooks.remove(agents: agents) {
            case .failure(let refusal): return (.init(re: request.id, error: .init(.refused, refusal.text)), nil)
            case .success: return (.init(re: request.id, typed: WireKinds.HooksRemove.Result(configs: configs)), nil)
            }
        }
        let note = self.note
        let queue = self.queue
        let said = { (done: (reply: NodeWire.Reply, trusting: (() -> NodeWire.Reply)?)) in
            let (answer, trusting) = done
            guard let trusting else {
                note("\(request.kind) \(names.joined(separator: ",")): \(answer.ok ? "done" : answer.error?.message ?? "refused")")
                return reply(answer)
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let trusted = trusting()
                queue.async {
                    note("\(request.kind) \(names.joined(separator: ",")): done")
                    reply(trusted)
                }
            }
        }
        // On `queue`: the notes as last asked.
        let run = { [weak self] in
            guard let self else { return }
            let (binaries, hostBuild) = (self.notes?.notes.binaries, self.notes?.notes.build)
            if let engine = self.engine {
                engine.reads.async({ _ in work(binaries, hostBuild) }, then: said)
            } else {
                DispatchQueue.global(qos: .userInitiated).async { [queue = self.queue] in
                    let answer = work(binaries, hostBuild)
                    queue.async { said(answer) }
                }
            }
        }
        // The host's notes asked again first: the programs are checked against its `binaries` as it says them now.
        guard install else { return run() }
        refreshNotes(run)
    }

}
