import Foundation
import Testing
@testable import VibeCore

/// The verifier's model while Fable is held back: the fallback picks only a model this login can use (never one a
/// session was refused on, and Mythos as a last resort only where the account is known to have it), an explicit
/// verifier_model stays where it's usable, the reply names the model the session started on, and a verifier that ends
/// at launch on a model error is reported once, naming the model.
extension LeadAdvanceTests {
    static let mythosError = "There's an issue with the selected model (mythos). It may not exist or you may not have access to it. Run /model to pick a different model."

    func verifierCommand(_ runtime: FakeRuntime) -> String? {
        runtime.spawned.last { $0.command.contains("--name 'verify-touchy'") }?.command
    }

    /// A sensitive branch (a CI file changed) whose worker has finished, Fable held back, the review floor `different`.
    func touchyTeam(_ settings: [String: Any] = [:], different: Bool, hostConfirmed: Bool = true, workerModel: String? = nil) throws -> (root: String, runtime: FakeRuntime, lead: LeadToolset) {
        let (root, runtime, lead) = try fableTeam(settings)
        try vault.setReviewFloor(LeadReviewFloor(verifierDifferent: different), root: root)
        var arguments: [String: Any] = ["title": "Touchy", "goal": "g", "acceptance": ["a"], "review": "audit"]
        arguments["model"] = workerModel
        _ = lead.call("add_task", arguments)
        #expect(!lead.call("start_worker", ["task": "touchy"]).isError)
        let worktree = Worktrees.path(root: root, slug: "touchy")
        try FileManager.default.createDirectory(atPath: worktree + "/.github", withIntermediateDirectories: true)
        try commit(".github/ci.yml", "on: push\n", in: worktree)
        try recordMythosQuota(lead, hostConfirmed: hostConfirmed)
        if hostConfirmed { lead.probeModelAccess = { _ in .usable } }
        lead.auditEvidence.noteQuota(true, model: "fable", account: "test-login", now: Self.fableNow)
        lead.confirmModelRefusal = { WorkerLaunch.family(of: $0) == "mythos" }
        var hold = try #require(AccountUsage.fromRefusal(Self.outOfCredits, model: "fable", now: Self.fableNow))
        hold.account = lead.usageStore.activeAccount()?.id
        lead.usageStore.record([hold], now: Self.fableNow)
        return (root, runtime, lead)
    }

    func modelOf(_ command: String) -> String? { LeadWorkflow.claudeModel(command: command) }

    static let fableError = "There's an issue with the selected model (fable). It may not exist or you may not have access to it."

    /// What a sensitive audit's reply, progress log and the user's updates say, once a verifier started on Mythos ended
    /// at launch on its model error: the audit goes on another model, said with why, and the user is told once.
    @Test(arguments: [nil, "sonnet", "opus"] as [String?])
    func aVerifierThatDiesOnARefusedModelIsNotReplacedByThatModelAgain(verifierModel: String?) throws {
        let (root, runtime, lead) = try touchyTeam(verifierModel.map { ["verifier_model": $0] } ?? [:], different: false)
        // A real verifier's MCP server asks whoami before its first turn, even when Claude refuses its model.
        runtime.onTrust = { [unowned runtime] session in
            let seat = FakeSeat(runtime, agent: LeadAgent(pid: 7000, tty: "ttys070", session: session))
            _ = try? self.vault(for: seat).whoami(root: root)
        }
        lead.toolsWait = 1
        // Sensitive audits are on security_audit_model, Mythos unset: nothing has refused it yet.
        let first = lead.call("audit", ["task": "touchy"])
        #expect(!first.isError && first.text.contains("on mythos"), "\(first.text)")
        let dead = try #require(task("touchy", root)?.verifier)
        // Its session sits at Claude's model error (this login has no Mythos), as a real one does: live.
        #expect(try vault.roster(root: root).first { $0.session == dead }?.toolsAt != nil)
        runtime.apiErrors[dead] = Self.mythosError
        let again = lead.call("audit", ["task": "touchy", "restart": true])
        #expect(!again.isError, "\(again.text)")
        let command = try #require(verifierCommand(runtime))
        // The best model that can be used with Fable held back and Mythos refused: Opus. A lead's verifier_model never
        // lowers a sensitive audit below it (sonnet), and stays at or above it (opus).
        let expected = "opus"
        #expect(modelOf(command) == expected && !command.contains("mythos"), "\(command)")
        // The reply and the board name the model the session was really started on, and that it's off its security model.
        #expect(again.text.contains(" on \(expected)") && again.text.contains("should run on mythos (security_audit_model) and runs on opus because")
                && again.text.contains("retry_refused_models"), "\(again.text)")
        let session = try #require(task("touchy", root)?.verifier)
        #expect(session != dead && task("touchy", root)?.launchedModels?[session] == expected)
        #expect(lead.accountUsage(sessions: nil).unavailableModels(now: Self.fableNow) == ["mythos"])
        // The user is told once, in an update; the progress log says it too.
        #expect(BoardStore(root: root).load().updates.filter { $0.title.contains("off mythos") }.count == 1)
        #expect(progress(root).contains("not mythos"))
        let third = lead.call("audit", ["task": "touchy", "restart": true])
        #expect(!third.isError && BoardStore(root: root).load().updates.filter { $0.title.contains("off mythos") }.count == 1, "\(third.text)")
    }

    /// The way back: audit's retry_refused_models forgets the record, and the sensitive audit is on Mythos again.
    @Test func retryRefusedModelsPutsASensitiveAuditBackOnItsSecurityModel() throws {
        let (root, runtime, lead) = try touchyTeam(different: false)
        #expect(!lead.call("audit", ["task": "touchy"]).isError)
        let dead = try #require(task("touchy", root)?.verifier)
        runtime.apiErrors[dead] = Self.mythosError
        #expect(!lead.call("audit", ["task": "touchy", "restart": true]).isError)
        let opusCommand = try #require(verifierCommand(runtime))
        #expect(modelOf(opusCommand) == "opus")
        let status = lead.call("status", [:]).text
        #expect(status.contains("mythos model, which this login can't use") && status.contains("retry_refused_models"), "\(status)")
        let retried = lead.call("audit", ["task": "touchy", "restart": true, "retry_refused_models": true])
        #expect(!retried.isError, "\(retried.text)")
        let mythosCommand = try #require(verifierCommand(runtime))
        #expect(modelOf(mythosCommand) == "mythos")
        #expect(lead.accountUsage(sessions: nil).unavailableModels(now: Self.fableNow).isEmpty)
    }

    /// The audited party can't choose its reviewer: a line shaped like the model error in a worker's transcript (its shell
    /// can write it) names Mythos, then Fable, and the sensitive audit still runs on Mythos, with nothing recorded.
    @Test func aWorkersTranscriptLineNamingAModelRecordsNothing() throws {
        let (root, runtime, lead) = try touchyTeam(different: false)
        let worker = try #require(task("touchy", root)?.worker)
        for error in [Self.mythosError, Self.fableError] {
            runtime.apiErrors[worker] = error
            #expect(lead.accountUsage(sessions: try runtime.sessions()).unavailableModels(now: Self.fableNow).isEmpty)
        }
        #expect(lead.auditModel(lead.workflow, task: task("touchy", root), security: true) == "mythos")
        let audited = lead.call("audit", ["task": "touchy"])
        let command = try #require(verifierCommand(runtime))
        #expect(!audited.isError && modelOf(command) == "mythos", "\(audited.text)")
        #expect(lead.accountUsage(sessions: nil).unavailableModels(now: Self.fableNow).isEmpty)
    }

    @Test(arguments: [false, true])
    func workerUsageReportsPreserveTheAuditModelAndFloor(different: Bool) throws {
        let model = different ? "opus" : "mythos"
        let (root, runtime, lead) = try touchyTeam(["security_audit_model": model], different: false, workerModel: different ? "sonnet" : nil)
        if different { try vault.setReviewFloor(LeadReviewFloor().with(workerModel: "sonnet"), root: root) }
        let worker = try #require(task("touchy", root)?.worker)
        for family in different ? ["opus"] : ["mythos", "opus"] {
            runtime.usageLimits[worker] = UsageLimit(said: "Usage limit reached", resetsAt: Self.fableReset + 365 * 86400,
                                                     at: Self.fableNow.timeIntervalSince1970, kind: "seven_day_" + family,
                                                     apiError: "usage_limit_reached")
            let usage = lead.accountUsage(sessions: try runtime.sessions())
            #expect(!usage.unavailableForAudit(now: Self.fableNow).contains(family))
            #expect(lead.auditModel(lead.workflow, task: task("touchy", root), security: true) == model)
            let reading = try #require(usage.limits.first { $0.name == "seven_day_" + family })
            #expect(AccountUsage.ends(reading) <= Self.fableNow.timeIntervalSince1970 + 7 * 86400)
        }
        let held = lead.call("audit", ["task": "touchy", "retry_refused_models": true])
        #expect(held.isError && held.text.contains("override_usage") && verifierCommand(runtime) == nil)
        #expect(!BoardStore(root: root).load().questions.contains { $0.task == "touchy" })
        let allowed = lead.call("audit", ["task": "touchy", "override_usage": true])
        let command = try #require(verifierCommand(runtime))
        #expect(!allowed.isError && modelOf(command) == model)
    }

    @Test func aStatusLineCannotReplaceAnIndependentAccessCheck() throws {
        let (_, runtime, lead) = try touchyTeam(different: false, hostConfirmed: false)
        var calls = 0
        lead.probeModelAccess = { _ in calls += 1; return .inconclusive }
        let result = lead.call("audit", ["task": "touchy"])
        #expect(result.isError && calls == 1 && verifierCommand(runtime) == nil)
    }

    @Test(arguments: [LeadModelLaunches.Access.usable, .refused])
    func aSessionStatusWindowCannotDecideASensitiveAudit(_ host: LeadModelLaunches.Access) throws {
        let (root, runtime, lead) = try touchyTeam(different: false, hostConfirmed: false)
        let now = Self.fableNow
        let status: [String: Any] = [
            "model": ["id": "claude-mythos-5-2"], "context_window": ["current_usage": ["output_tokens": 1]],
            "rate_limits": ["seven_day": ["used_percentage": 100, "resets_at": now.timeIntervalSince1970 + 365 * 86400]]
        ]
        let readings = AccountUsage.fromStatusLine(status, account: "test-login", now: now)
        #expect(readings.first?.resetsAt == now.timeIntervalSince1970 + AccountUsage.maximumWindow)
        lead.usageStore.record(readings, now: now)
        var probes = 0
        lead.probeModelAccess = { _ in probes += 1; return host }
        let expected = host == .usable ? "mythos" : "opus"
        for restart in [false, true] {
            let result = lead.call("audit", ["task": "touchy", "override_usage": true, "restart": restart])
            let command = try #require(verifierCommand(runtime))
            #expect(!result.isError && modelOf(command) == expected, "\(result.text)")
        }
        let notices = BoardStore(root: root).load().updates.filter { $0.title == "Sensitive audits are off mythos" }
        #expect(probes == 1 && notices.count == (host == .refused ? 1 : 0))
    }

    @Test func onlyAProviderQuotaErrorConfirmsAnAuditUsageHold() {
        let limited = #"{"is_error":true,"result":"You've hit your Opus limit"}"#
        #expect(LeadModelLaunches.access(.init(status: 1, output: limited, error: ""), model: "opus") == .limited)
        #expect(LeadModelLaunches.quotaRefusal(.init(status: 1, output: limited, error: ""), model: "opus", global: false))
        #expect(!LeadModelLaunches.quotaRefusal(.init(status: 1, output: limited, error: ""), model: "fable", global: false))
        #expect(!LeadModelLaunches.quotaRefusal(.init(status: 1, output: limited, error: ""), model: "opus", global: true))
        #expect(!LeadModelLaunches.quotaRefusal(.init(status: 0, output: limited, error: ""), model: "opus", global: false))
        #expect(!LeadModelLaunches.quotaRefusal(.init(status: 1, output: #"{"is_error":true,"result":"Network unavailable"}"#, error: ""), model: "opus", global: false))
        #expect(!LeadModelLaunches.quotaRefusal(.init(status: 1, output: #"{"is_error":false,"result":"You've hit your Opus limit"}"#, error: ""), model: "opus", global: false))
    }

    /// A verifier's own line counts only for the model the host started it on: one started on Opus that shows a Mythos
    /// refusal records nothing; and not a second time for the same session.
    @Test func aVerifiersRefusalCountsOnlyForTheModelItWasStartedOn() throws {
        let (root, runtime, lead) = try touchyTeam(different: false)
        #expect(!lead.call("audit", ["task": "touchy"]).isError)
        let verifier = try #require(task("touchy", root)?.verifier)
        #expect(task("touchy", root)?.launchedModels?[verifier] == "mythos")
        runtime.apiErrors[verifier] = Self.fableError
        #expect(lead.accountUsage(sessions: try runtime.sessions()).unavailableModels(now: Self.fableNow).isEmpty)
        runtime.apiErrors[verifier] = Self.mythosError
        #expect(lead.accountUsage(sessions: try runtime.sessions()).unavailableModels(now: Self.fableNow) == ["mythos"])
        // Cleared by the lead, the same session's line isn't kept again (it stays live at its error).
        lead.usageStore.clearUnavailable(now: Self.fableNow)
        #expect(lead.accountUsage(sessions: try runtime.sessions()).unavailableModels(now: Self.fableNow).isEmpty)
    }

    @Test func theFallbackGoesToOpusThenSonnetNeverToARefusedModel() {
        var workflow = LeadWorkflow()
        workflow.floor = LeadReviewFloor()
        // Fable held back, workers on Opus under the floor: Sonnet; Sonnet refused too: no model, never Mythos.
        #expect(workflow.auditModelChoice(workerModel: "opus", heldBack: "fable") == "sonnet")
        #expect(workflow.auditModelChoice(workerModel: "opus", heldBack: "fable", refused: ["sonnet", "mythos"]) == nil)
        // Mythos, the last resort, unless refused.
        #expect(workflow.auditModelChoice(workerModel: "opus", taskModel: "sonnet", heldBack: "fable") == "mythos")
        #expect(workflow.auditModelChoice(workerModel: "opus", taskModel: "sonnet", heldBack: "fable", refused: ["mythos"]) == nil)
        // Any worker model, no floor: Opus, then Sonnet when Opus is refused.
        workflow.floor = LeadReviewFloor(verifierDifferent: false)
        #expect(workflow.auditModelChoice(workerModel: "fable", heldBack: "fable") == "opus")
        #expect(workflow.auditModelChoice(workerModel: "fable", heldBack: "fable", refused: ["opus"]) == "sonnet")
        // A set verifier_model wins while it's usable and not the held-back one; a sensitive audit whose security model can't
        // be used never goes below the best usable model.
        workflow.verifierModel = "sonnet"
        #expect(workflow.auditModelChoice(workerModel: "opus", heldBack: "fable", security: true, refused: ["mythos"]) == "opus")
        #expect(workflow.auditModelChoice(workerModel: "opus", heldBack: "fable") == "sonnet")
        // …and goes on the next model when this login can't use it.
        #expect(workflow.auditModelChoice(workerModel: "opus", heldBack: "fable", refused: ["sonnet"]) == "opus")
    }

    @Test func onlyFreshHostEvidenceFromTheActiveLoginMakesMythosEligible() {
        let now = Self.fableNow
        let evidence = AuditProviderEvidence()
        evidence.noteAccess(account: "A", now: now)
        #expect(evidence.positive(account: "A", now: now)?.account == "A")
        #expect(evidence.positive(account: "A", now: now.addingTimeInterval(AccountUsage.unavailableFor)) == nil)
        #expect(evidence.positive(account: "B", now: now) == nil)
        let status: [String: Any] = ["model": ["id": "claude-mythos-5-2"], "context_window": ["current_usage": ["output_tokens": 2]],
                                     "rate_limits": ["seven_day": ["used_percentage": 100]]]
        let output = AccountUsage.fromStatusLine(status, account: "A", now: now)
        var usage = AccountUsage(limits: output, account: "A")
        #expect(usage.unavailableForAudit(now: now).contains("mythos"))
        usage.hostMythosAccess = .init(account: "A", at: now.timeIntervalSince1970)
        #expect(!usage.unavailableForAudit(now: now).contains("mythos"))
        #expect(usage.unavailableForAudit(now: now.addingTimeInterval(AccountUsage.unavailableFor)).contains("mythos"))
        usage.limits.append(AccountUsage.unavailable("mythos", at: now.timeIntervalSince1970, account: "A"))
        #expect(usage.unavailableForAudit(now: now).contains("mythos"))
    }

    @Test(arguments: [LeadModelLaunches.Access.usable, .refused, .inconclusive])
    func unknownRequestedMythosUsesAnIndependentProbe(_ access: LeadModelLaunches.Access) throws {
        let (root, runtime, lead) = try fableTeam(["verifier_model": "mythos"])
        try recordMythosQuota(lead, outputTokens: 0)
        lead.auditEvidence.noteQuota(true, model: "fable", account: "test-login", now: Self.fableNow)
        try vault.setReviewFloor(LeadReviewFloor(verifierDifferent: false), root: root)
        _ = lead.call("add_task", ["title": "Plain", "goal": "g", "acceptance": ["a"], "review": "audit"])
        #expect(!lead.call("start_worker", ["task": "plain"]).isError)
        var limit = try #require(AccountUsage.fromRefusal(Self.outOfCredits, model: "fable", now: Self.fableNow))
        limit.account = lead.usageStore.activeAccount()?.id
        lead.usageStore.record([limit], now: Self.fableNow)
        var probes = [String]()
        lead.probeModelAccess = { probes.append($0); return access }
        let result = lead.call("audit", ["task": "plain"])
        #expect(probes == ["mythos"])
        if access == .inconclusive {
            #expect(result.isError && result.text.contains("could not establish Mythos access"))
            #expect(task("plain", root)?.verifier == nil)
            #expect(BoardStore(root: root).load().questions.contains { $0.task == "plain" && $0.isOpen })
            #expect(lead.usageStore.load().unavailableModels(now: Self.fableNow).isEmpty)
        } else {
            let model = access == .usable ? "mythos" : "opus"
            #expect(!result.isError && result.text.contains(" on \(model)"), "\(result.text)")
            #expect(modelOf(try LaunchArguments.command("verify-plain", runtime)) == model)
            _ = lead.call("audit", ["task": "plain", "restart": true])
            #expect(probes == ["mythos"])
            lead.usageClock = { Self.fableNow.addingTimeInterval(AccountUsage.unavailableFor + 1) }
            _ = lead.call("audit", ["task": "plain", "restart": true])
            #expect(probes == ["mythos", "mythos"])
        }
    }

    @Test func modelAccessRequiresBilledOutputOrAMatchingModelRefusal() {
        let success = #"{"is_error":false,"modelUsage":{"claude-mythos-5-2":{"outputTokens":2}}}"#
        #expect(LeadModelLaunches.access(.init(status: 0, output: success, error: ""), model: "mythos") == .usable)
        #expect(LeadModelLaunches.access(.init(status: 0, output: success, error: ""), model: "opus") == .inconclusive)
        #expect(LeadModelLaunches.access(.init(status: 1, output: Self.mythosError, error: ""), model: "mythos") == .refused)
        #expect(LeadModelLaunches.access(.init(status: 1, output: "Network unavailable", error: ""), model: "mythos") == .inconclusive)
        #expect(LeadModelLaunches.access(.init(status: 0, output: "OK", error: ""), model: "mythos") == .inconclusive)
    }

    #if os(macOS)
    /// Documents the remaining custody gap. These two scratch files have no vault authentication.
    @Test func localUsageAndLaunchRecordsStillTrustTheMacAccountOwner() throws {
        let (root, _, lead) = try fableTeam()
        let otherWriter = AccountUsageStore(file: lead.usageStore.file, home: lead.usageStore.home)
        otherWriter.record([.init(name: AccountUsage.unavailableName, model: "opus", usedPercent: 100,
                                  at: Self.fableNow.timeIntervalSince1970, reached: true)], now: Self.fableNow)
        #expect(lead.usageStore.load().unavailableForAudit(now: Self.fableNow).contains("opus"))
        LeadModelLaunches(root: root).record(session: "scratch", model: "opus")
        var requested = false
        _ = LeadModelLaunches(root: root).accepted(error: "issue with the selected model (opus)", session: "scratch") { _ in
            requested = true
            return false
        }
        #expect(requested)
    }
    #endif

    @Test func aModelErrorNamesTheModelAndIsKeptForADay() throws {
        #expect(AccountUsage.refusedModel(Self.mythosError) == "mythos")
        #expect(AccountUsage.refusedModel("There's an issue with the selected model (claude-mythos-5-2)") == "claude-mythos-5-2")
        #expect(AccountUsage.refusedModel("API Error: Overloaded") == nil)
        let at = Self.fableNow.timeIntervalSince1970
        let usage = AccountUsage(limits: [AccountUsage.unavailable("claude-mythos-5-2", at: at, account: nil)])
        #expect(usage.unavailableModels(now: Self.fableNow) == ["mythos"])
        #expect(usage.unavailableModels(now: Self.fableNow.addingTimeInterval(AccountUsage.unavailableFor + 1)).isEmpty)
    }

    /// The lead is told once of the refusal, naming the model, however many looks it takes. The transcript's line is
    /// unverified (a file a worker could write), so it never takes the place of the verifier's own end notice: that one is
    /// told as ever (under its own key, `ended`, or the loop's `advanced` handling of it), and a live verifier is believed
    /// refused only once the host says its turn is over (security review of build 11, I1).
    @Test(arguments: [true, false])
    func aVerifierThatEndsAtLaunchOnAModelErrorIsReportedOnceNamingTheModel(live: Bool) {
        var board = LeadBoard()
        var task = LeadTask(slug: "touchy", title: "Touchy", contract: LeadContract(goal: "g", acceptance: ["a"], boundaries: [], context: ""))
        task.status = .review
        task.worker = "w1"
        task.verifier = "v1"
        board.tasks = [task]
        let seen = ["w1": LeadWitness.Seen(live: false, exit: 0),
                    "v1": LeadWitness.Seen(live: live, exit: live ? nil : 1, status: live ? .idle : nil, apiError: Self.mythosError, apiErrorAt: 5)]
        let now = Self.fableNow
        let advanced: Set<String> = live ? [] : ["v1"]
        let notices = LeadWitness.notices(board: board, seen: seen, now: now, advanced: advanced)
        let refusals = notices.filter { $0.key == "v1|model-error" }
        #expect(refusals.count == 1, "\(notices.map(\.key))")
        let text = refusals.first?.text() ?? ""
        #expect(text.contains("verifier on touchy") && text.contains("mythos") && text.contains("audit(touchy, restart: true)") && text.contains("unverified"), "\(text)")
        // Told: the next look says nothing (its key is the told one).
        let told = Set(notices.map(\.key))
        let again = LeadWitness.unbuiltMessages(board: board, seen: seen, now: now.addingTimeInterval(600), advanced: advanced, told: { told.contains($0) })
        #expect(again.isEmpty, "\(again.map(\.keys))")
        // A live verifier the host doesn't say has stopped (working, or no status read) is not told refused at all.
        for status: SessionStatus? in [.working, nil] where live {
            var working = seen
            working["v1"] = LeadWitness.Seen(live: true, status: status, apiError: Self.mythosError, apiErrorAt: 5)
            #expect(LeadWitness.notices(board: board, seen: working, now: now).isEmpty, "status \(String(describing: status))")
        }
    }

    @Test func theAuditReplyNamesTheModelTheSessionStartedOn() throws {
        let (root, runtime, lead) = try touchyTeam(["security_audit_model": "sonnet"], different: false)
        let reply = lead.call("audit", ["task": "touchy"])
        #expect(!reply.isError, "\(reply.text)")
        let command = try #require(verifierCommand(runtime))
        let session = try #require(task("touchy", root)?.verifier)
        #expect(modelOf(command) == "sonnet" && reply.text.contains("started on touchy (checking") && reply.text.contains(" on sonnet"), "\(reply.text) / \(command)")
        #expect(task("touchy", root)?.launchedModels?[session] == "sonnet")
    }

    /// The reported shape: Fable held back, every model the floor leaves but Mythos is the workers', and a session was
    /// refused Mythos: the audit isn't started on it again, the user is asked.
    @Test func withNothingLeftButAnUnknownMythosNoVerifierIsStartedOnIt() throws {
        let (root, runtime, lead) = try fableTeam(["verifier_model": "sonnet"])
        try vault.setReviewFloor(LeadReviewFloor().with(workerModel: "opus"), root: root)
        _ = lead.call("add_task", ["title": "One", "goal": "g", "acceptance": ["a"], "review": "audit", "model": "sonnet"])
        #expect(!lead.call("start_worker", ["task": "one"]).isError)
        recordFableRefusal()
        usageStore.record([AccountUsage.unavailable("mythos", at: Self.fableNow.timeIntervalSince1970 - 60, account: usageStore.activeAccount()?.id)], now: Self.fableNow)
        lead.probeModelAccess = { model in model == "mythos" ? .refused : model == "fable" ? .limited : .usable }
        let audited = lead.call("audit", ["task": "one"])
        #expect(audited.isError && audited.text.contains("The user is asked which model may audit"), "\(audited.text)")
        #expect(!runtime.spawned.contains { $0.command.contains("--name 'verify-one'") })
        // The question offers no model that can't be started, and says why; the vault accepts an answer naming one that can.
        let question = try #require(BoardStore(root: root).load().questions.first { $0.task == "one" })
        #expect(!question.options.contains { $0.hasSuffix(" on mythos") || $0.hasSuffix(" on fable") } && question.text.contains("can't be started now"), "\(question)")
        let head = String(Git.run(["rev-parse", "agent/one"], in: root).output.prefix(12))
        #expect(LeadVault.modelLeft(root: root, task: "one", commit: head, granted: "opus", vault: vault) {
            $0 == "fable" ? .limited : $0 == "mythos" ? .refused : .usable
        } == nil)
        #expect(LeadVault.modelLeft(root: root, task: "one", commit: head, granted: "opus", vault: vault, probe: { $0 == "opus" ? .usable : .refused }) == nil)
        #expect(LeadVault.modelLeft(root: root, task: "one", commit: head, granted: "opus", vault: vault, probe: { _ in .usable })?.contains("is free") == true)
        #expect(LeadVault.modelLeft(root: root, task: "one", commit: head, granted: "opus", vault: vault, probe: { _ in .inconclusive }) != nil)
    }

    @Test(arguments: ["sonnet", "opus"])
    func anExplicitVerifierModelWinsAnOrdinaryHeldBackAudit(model: String) throws {
        let (root, runtime, lead) = try fableTeam(["verifier_model": model])
        try vault.setReviewFloor(LeadReviewFloor(verifierDifferent: false), root: root)
        _ = lead.call("add_task", ["title": "Plain", "goal": "g", "acceptance": ["a"], "review": "audit"])
        #expect(!lead.call("start_worker", ["task": "plain"]).isError)
        recordFableRefusal()
        let reply = lead.call("audit", ["task": "plain"])
        let command = try LaunchArguments.command("verify-plain", runtime)
        let session = try #require(task("plain", root)?.verifier)
        #expect(!reply.isError && reply.text.contains(" on \(model)"), "\(reply.text)")
        #expect(modelOf(command) == model && task("plain", root)?.launchedModels?[session] == model)
    }

    @Test func aVerifierRefusedBeforeMCPStartupNamesItsModelInTheFailure() throws {
        let (_, runtime, lead) = try touchyTeam(different: false)
        runtime.onSpawn = { [unowned runtime] session in runtime.apiErrors[session] = Self.mythosError }
        lead.toolsWait = .leastNonzeroMagnitude
        let reply = lead.call("audit", ["task": "touchy"])
        #expect(reply.isError && reply.text.contains("mythos") && reply.text.contains("model"), "\(reply.text)")
        #expect(lead.usageStore.load().unavailableModels(now: Self.fableNow) == ["mythos"])
    }

    @Test func aDifferentModelFloorAsksAfterTheHostRefusesLastResortMythos() throws {
        let (root, runtime, lead) = try fableTeam(["verifier_model": "sonnet", "security_audit_model": "opus"])
        try vault.setReviewFloor(LeadReviewFloor().with(workerModel: "opus"), root: root)
        _ = lead.call("add_task", ["title": "Touchy", "goal": "g", "acceptance": ["a"], "review": "audit", "model": "sonnet"])
        #expect(!lead.call("start_worker", ["task": "touchy"]).isError)
        recordFableRefusal()
        try recordMythosQuota(lead, hostConfirmed: false)
        let login = lead.usageStore.activeAccount()?.id
        var fableHold = try #require(AccountUsage.fromRefusal(Self.outOfCredits, model: "fable", now: Self.fableNow))
        fableHold.account = login
        lead.usageStore.record([fableHold], now: Self.fableNow)
        lead.auditEvidence.noteQuota(true, model: "fable", account: login, now: Self.fableNow)
        lead.probeModelAccess = { model in model == "mythos" ? .refused : model == "fable" ? .limited : .usable }
        let reply = lead.call("audit", ["task": "touchy"])
        #expect(reply.isError && reply.text.contains("The user is asked"), "\(reply.text)")
        #expect(verifierCommand(runtime) == nil)
        let question = try #require(BoardStore(root: root).load().questions.first { $0.task == "touchy" })
        let choices = question.options.compactMap(LeadVault.auditGrant(in:))
        #expect(choices.count == 2 && Set(choices.map { $0.model }) == ["opus", "sonnet"])
        let head = String(Git.run(["rev-parse", "agent/touchy"], in: root).output.prefix(12))
        #expect(LeadVault.modelLeft(root: root, task: "touchy", commit: head, granted: "opus", vault: vault, probe: { $0 == "opus" ? .usable : .refused }) == nil)
        #expect(LeadVault.modelLeft(root: root, task: "touchy", commit: head, granted: "opus", vault: vault, probe: { _ in .usable })?.contains("is free") == true)
        #expect(LeadVault.modelLeft(root: root, task: "touchy", commit: head, granted: "opus", vault: vault, probe: { _ in .inconclusive }) != nil)
    }

    /// The launch's own environment agrees with the model the choice returned: under the floor a verifier's role settings
    /// pin ANTHROPIC_MODEL (and the family aliases) to its model's id, so what the reply names and `--model` says is what
    /// the written settings.json pins. Fable held back, verifier_model and security_audit_model both Opus.
    @Test func theVerifiersWrittenSettingsPinTheModelTheAuditChose() throws {
        let (root, runtime, lead) = try fableTeam(["verifier_model": "opus", "security_audit_model": "opus"])
        try vault.setReviewFloor(LeadReviewFloor(), root: root)
        _ = lead.call("add_task", ["title": "Touchy", "goal": "g", "acceptance": ["a"], "review": "audit", "model": "sonnet"])
        #expect(!lead.call("start_worker", ["task": "touchy"]).isError)
        let worktree = Worktrees.path(root: root, slug: "touchy")
        try FileManager.default.createDirectory(atPath: worktree + "/.github", withIntermediateDirectories: true)
        try commit(".github/ci.yml", "on: push\n", in: worktree)
        recordFableRefusal()
        let reply = lead.call("audit", ["task": "touchy"])
        #expect(!reply.isError, "\(reply.text)")
        let command = try #require(verifierCommand(runtime))
        #expect(LeadWorkflow.claudeModel(command: command) == "opus" && reply.text.contains("on opus"), "\(command) / \(reply.text)")
        let session = try #require(task("touchy", root)?.verifier)
        #expect(task("touchy", root)?.launchedModels?[session] == "opus")
        let object = try LaunchArguments.json("--settings", in: command)
        let env = try #require(object["env"] as? [String: String])
        #expect(env["ANTHROPIC_MODEL"] == "claude-opus-5-5", "\(env)")
    }
}
