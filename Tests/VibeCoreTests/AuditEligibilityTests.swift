import Foundation
import Testing
@testable import VibeCore

extension LeadAdvanceTests {
    @Test func aScratchModelCheckRunsOnlyItsOwnProvider() throws {
        let root = temp.url("scratch-node")
        let folder = root.appendingPathComponent("v2/test")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(LeadModelLaunches.response(model: "mythos", root: root) == nil)
        let provider = folder.appendingPathComponent("audit-model-check")
        let script = """
        #!/bin/sh
        printf '{"is_error":false,"modelUsage":{"%s":{"outputTokens":1}}}\\n' "$1"
        """
        try installScript(script, at: provider, mode: 0o700)
        let response = try #require(LeadModelLaunches.response(model: "mythos", root: root))
        #expect(LeadModelLaunches.access(response, model: "mythos") == .usable)
    }

    @Test func aWritableDefaultCannotJustifyAFloorException() throws {
        let (root, _, lead) = try floorTeam(defaultModel: "opus", leadModel: "opus")
        _ = lead.call("add_task", ["title": "Plain", "goal": "g", "acceptance": ["a"], "review": "audit", "model": "sonnet"])
        #expect(!lead.call("start_worker", ["task": "plain"]).isError)
        let head = Git.run(["rev-parse", "agent/plain"], in: root).output
        let refusal = LeadVault.modelLeft(root: root, task: "plain", commit: head, granted: "opus", vault: vault) {
            $0 == "opus" ? .usable : .refused
        }
        #expect(refusal?.contains("the account default excluded at verifier bind") == true)
    }

    @Test func theLeadReceivesTheSameReasonWhenTheProviderRefusesAnAnswer() throws {
        let (root, lead, _, _) = try exhausted()
        _ = lead.call("audit", ["task": "held"])
        var question = try #require(BoardStore(root: root).load().questions.last)
        let answer = try #require(question.options.first)
        question.answer = answer
        let notice = try #require(vault.recordAuditGrant(answer, of: question, root: root, home: book.configHome) { _ in .refused })
        let outcome = LeadAnswerOutcome.answered(question, saw: question.version)
        #expect(notice.hasPrefix("No model was allowed") && notice.contains("Retry audit(held)"))
        #expect(outcome.message(given: answer, auditNotice: notice)?.hasSuffix(notice) == true)
        #expect(vault.auditAllowance(root: root, task: "held") == nil)
    }

    @Test func aProjectSettingsOnlyExclusionHoldsWithTheSameRecoveryOnTheCard() throws {
        let (root, runtime, lead) = try touchyTeam(["security_audit_model": "opus"], different: true, hostConfirmed: false, workerModel: "sonnet")
        let path = Worktrees.path(root: root, slug: "touchy")
        let folder = URL(fileURLWithPath: path).appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"env":{"ANTHROPIC_MODEL":"opus"}}"#.utf8).write(to: folder.appendingPathComponent("settings.json"))
        guard case .grant(let grant) = book.answer(.issue(role: .worker, root: root, task: "touchy", auditing: nil), from: .session("lead-session")) else {
            Issue.record("missing worker grant"); return
        }
        #expect(book.answer(.bind(grant: grant, root: root, session: "prior-worker"), from: .session("lead-session"),
                            bound: WorkerLaunch.Seen(command: "claude --model sonnet -- go", cwd: path)) == .ok)
        lead.probeModelAccess = { $0 == "mythos" ? .refused : .usable }
        let held = lead.call("audit", ["task": "touchy"])
        let card = try #require(BoardStore(root: root).load().questions.last)
        #expect(held.isError && held.text.contains(card.text) && verifierCommand(runtime) == nil)
        #expect(card.options.isEmpty && card.text.contains("project settings") && card.text.contains("fresh task") && card.text.contains(".claude/settings.json"))
    }

    @Test(arguments: [true, false]) func aSecondAuditAfterOpusWasRefusedAcceptsTheSonnetAnswer(fableLimited: Bool) throws {
        let (root, runtime, lead) = try touchyTeam(["security_audit_model": "opus"], different: true, hostConfirmed: false, workerModel: "sonnet")
        try writeVaultDefault("fable")
        let provider: (String) -> LeadModelLaunches.Access = { model in
            if model == "fable", fableLimited {
                return LeadModelLaunches.access(.init(status: 1, output: #"{"is_error":true,"result":"You've hit your Fable limit"}"#, error: ""), model: model)
            }
            return ["opus", "mythos"].contains(model) ? .refused : .usable
        }
        lead.probeModelAccess = provider
        let first = lead.call("audit", ["task": "touchy"])
        #expect(!first.isError && verifierCommand(runtime).flatMap(modelOf) == "opus", "\(first.text)")
        let dead = try #require(task("touchy", root)?.verifier)
        runtime.apiErrors[dead] = "There's an issue with the selected model (opus)."
        try runtime.kill(dead)
        var confirmed = [String]()
        lead.confirmModelRefusal = { model in
            let family = WorkerLaunch.family(of: model) ?? model
            confirmed.append(family)
            return family == "opus"
        }
        let held = lead.call("audit", ["task": "touchy", "restart": true])
        #expect(confirmed == ["opus"])
        #expect(lead.usageStore.load().unavailableModels(now: Self.fableNow).contains("opus"))
        #expect(held.isError)
        var question = try #require(BoardStore(root: root).load().questions.last)
        let option = try #require(question.options.first { $0.hasSuffix("on sonnet") })
        #expect(question.options == [option])
        question.answer = option
        let result = vault.recordAuditGrant(option, of: question, root: root, home: lead.usageStore.home, probe: provider)
        #expect(result?.hasPrefix("Recorded:") == true, "\(result ?? "")")
        #expect(vault.auditAllowance(root: root, task: "touchy")?.model == "sonnet")
        let started = lead.call("audit", ["task": "touchy"])
        #expect(!started.isError && verifierCommand(runtime).flatMap(modelOf) == "sonnet", "\(started.text)")
    }

    @Test func anOfferedMythosAllowanceStartsAfterTheNodeRecordsIt() throws {
        let (root, lead, _, _) = try exhausted()
        try recordMythosQuota(lead, hostConfirmed: false)
        _ = lead.call("audit", ["task": "held"])
        var card = try #require(BoardStore(root: root).load().questions.last)
        let option = try #require(card.options.first { $0.hasSuffix("on mythos") })
        card.answer = option
        let saved = vault.recordAuditGrant(option, of: card, root: root, home: lead.usageStore.home) { _ in .usable }
        #expect(saved?.hasPrefix("Recorded:") == true)
        let audit = lead.call("audit", ["task": "held"])
        #expect(!audit.isError && audit.text.contains("on mythos"), "\(audit.text)")
        #expect(vault.auditAllowance(root: root, task: "held")?.usedBy != nil)
    }

    @Test func aFreeLastResortMythosIsProbedBeforeAskingForAnAllowance() throws {
        let (root, runtime, lead) = try touchyTeam(["security_audit_model": "opus"], different: true, hostConfirmed: false, workerModel: "sonnet")
        for family in ["fable", "opus"] {
            bindWorker("touchy", root: root, session: "prior-" + family, command: "claude --model " + family + " -- go")
        }
        var probes = [String]()
        lead.probeModelAccess = { probes.append($0); return .usable }
        let result = lead.call("audit", ["task": "touchy"])
        #expect(!result.isError && verifierCommand(runtime).flatMap(modelOf) == "mythos", "\(result.text)")
        #expect(probes == ["mythos"])
        #expect(BoardStore(root: root).load().questions.isEmpty)
    }
}
