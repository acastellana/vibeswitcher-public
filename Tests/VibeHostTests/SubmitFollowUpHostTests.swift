import Foundation
import Testing
@testable import VibeCore
@testable import VibeHost

/// A verifier's submit_audit goes on after the vault records its verdict: its tool server writes the verdict on the
/// board, tells the lead (a steer whose typing waits up to 40 s) and answers the call. Before 2026-11-30 the host
/// ended the session 20 s after the record whatever its tool server was doing, so on a loaded Mac the verdict was in
/// the vault and nothing else happened: no evidence on the board, no tell, no answer (v2's 'A14: No tool board').
/// Here the real tool server runs in the verifier's session, as `VerifierBranchCodeHostTests` starts it, and its
/// follow-up is held past those 20 s by its test seam (`LeadToolset.holdSubmitFollowUp`), not by load.
@Suite(.serialized) struct SubmitFollowUpHostTests {
    let temp = Scratch()

    /// A word as Claude Code writes it in a command line (see `VerifierBranchCodeHostTests.quoted`): as it is when
    /// plain, else quoted (ShellWord's, which a shell reads back as the same argument).
    func quoted(_ word: String) -> String { ShellWord.quote(word) }

    func sh(_ word: String) -> String { ShellWord.singleQuoted(word) }

    /// The verifier's session on `team`'s host, running its tool server as Claude Code does (the launch files
    /// start_verifier writes; see `VerifierBranchCodeHostTests`), its follow-up held until `release` exists; the lead's
    /// session, its role bound; the verifier's grant bound to its session. The tool server reads `folder`/a.in.
    func verifier(_ team: BranchCodeHostTests.Team, folder: String, release: String) async throws -> (verifier: HostSession, lead: HostSession) {
        let mcp = URL(fileURLWithPath: hostLauncher).deletingLastPathComponent().appendingPathComponent("vibeswitcher-mcp").path
        try #require(FileManager.default.isExecutableFile(atPath: mcp), "vibeswitcher-mcp isn't built beside the host: run swift build first")
        let commit = Git.run(["rev-parse", "agent/add-b"], in: team.root).output
        try BoardStore(root: team.root).prepare()
        try BoardStore(root: team.root).update { board in
            board.tasks.append(LeadTask(slug: "add-b", title: "Add b", contract: LeadContract(goal: "b.txt exists", acceptance: [], boundaries: [], context: ""),
                                        status: .running))
        }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: folder + "/a.in", contents: nil)
        let launch = try LeadLaunch.prepare(role: .verifier, root: team.root, task: "add-b", base: "claude", prompt: "p", start: "s",
                                            server: mcp, name: "verifier-add-b", folder: URL(fileURLWithPath: folder + "/run"), cwd: team.root,
                                            temporary: URL(fileURLWithPath: team.dir + "/session-temp"))
        // As the command gives them: a file on the Mac, inline on Linux (`LinuxLaunch.inline`, no settings file there).
        let settings = try LaunchArguments.json("--settings", in: launch.command)
        let mcpConfig = try LaunchArguments.json("--mcp-config", in: launch.command)
        let server = try #require((mcpConfig["mcpServers"] as? [String: Any])?["vibeswitcher"] as? [String: Any])
        let serverLine = ([server["command"] as? String ?? ""] + (server["args"] as? [String] ?? [])).map(quoted).joined(separator: " ")
        let env = (settings["env"] as? [String: String] ?? [:]).sorted { $0.key < $1.key }
        let claude = [
            "set +m", team.environment + "cd \(sh(team.root))",
            env.map { "export \($0.key)=\(sh($0.value))" }.joined(separator: "; "),
            "export VIBESWITCHER_MCP_TEST_SUBMIT_HOLD=\(sh(release))",
            "run() { if [ -n \"${CLAUDE_CODE_SHELL_PREFIX:-}\" ]; then \"$CLAUDE_CODE_SHELL_PREFIX\" \"$1\"; else \(Platform.Tools.loginShell) -c \"$1\"; fi; }",
            "while [ ! -f \(sh(folder + "/go")) ]; do sleep 0.05; done",
            "tail -n +1 -f \(sh(folder + "/a.in")) | run \(sh(serverLine)) > \(sh(folder + "/a.out")) 2> \(sh(folder + "/a.err"))",
        ].filter { !$0.isEmpty }.joined(separator: "\n")
        let verifier = try await team.app.spawn(claude, cwd: team.root)
        team.sessions.append(verifier)
        let vault = { (caller: LeadVault.Caller) in team.book.vault(folder: URL(fileURLWithPath: team.dir + "/vault"), as: { caller }) }
        let grant = try vault(.app).startLead(root: team.root, branch: "main")
        let lead = try await team.app.spawn(keepRunning, cwd: team.root)
        team.sessions.append(lead)
        try vault(.app).bind(grant, root: team.root, session: lead.id.uuidString)
        let asLead = vault(.session(lead.id.uuidString))
        try asLead.bind(asLead.issue(role: .verifier, root: team.root, task: "add-b", auditing: commit), root: team.root, session: verifier.id.uuidString)
        FileManager.default.createFile(atPath: folder + "/go", contents: nil)
        return (verifier, lead)
    }

    /// The follow-up held 21 s past the vault's record (past the 20 s the host gave it before): the board still gets
    /// the evidence and the status, the lead's tell is still written, the call still answers, and the session still
    /// ends after it, as the host's own logged end.
    @Test func aSlowFollowUpStillWritesTheBoardTellsTheLeadAndAnswers() async throws {
        let team = try BranchCodeHostTests.Team(temp, log: { $0 + "/host.log" })
        let log = team.dir + "/host.log"
        let folder = team.dir + "/v", release = team.dir + "/release"
        let (verifier, _) = try await verifier(team, folder: folder, release: release)
        let tools = LeadToolServerHandoverTests.Server(folder: folder, name: "a")
        await #expect(try tools.ask(1, "initialize", ["protocolVersion": "2025-06-18"]) != nil, "stderr: \(tools.errors)")
        try tools.send(2, "tools/call", ["name": "submit_audit", "arguments": ["completion": "complete", "integrity": "clean",
                                                                               "summary": "ran the tests", "tests": "passed"]])
        let vault = team.book.vault(folder: URL(fileURLWithPath: team.dir + "/vault"), as: { .app })
        #expect(await eventually { vault.verdict(root: team.root, task: "add-b") != nil }, "no verdict: \(tools.errors)")
        let verdict = try #require(vault.verdict(root: team.root, task: "add-b"))
        #expect(verdict.session == verifier.id.uuidString)

        // Held until 21 s after the record (longer on a loaded Mac, which only holds it longer); the host that ended the
        // session at 20 s ends it meanwhile, and the wait stops there.
        let past = Date(timeIntervalSince1970: verdict.at + 21)
        _ = await eventually(timeout: 120) { Date() >= past || team.app.latest(verifier.id)?.isLive == false }
        FileManager.default.createFile(atPath: release, contents: nil)

        // Its answer, or its session's end (without the answer, the call is lost).
        #expect(await eventually { tools.reply(2) != nil || team.app.latest(verifier.id)?.isLive == false })
        let said = { (try? String(contentsOfFile: log, encoding: .utf8)) ?? "" }
        let answer = tools.reply(2)
        #expect(answer?["isError"] as? Bool == false, "submit_audit: \(String(describing: answer)) \(tools.errors)\nhost log:\n\(said())")
        let text = ((answer?["content"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }.joined()
        #expect(text.contains("Verdict recorded"), "\(text)")
        let task = BoardStore(root: team.root).load().task("add-b")
        #expect(task?.evidence?.summary == "ran the tests" && task?.evidence?.commit == verdict.commit, "\(String(describing: task?.evidence))")
        #expect(task?.status == .review, "\(String(describing: task?.status))")
        let reports = BoardStore(root: team.root).load().reports ?? []
        #expect(reports.contains { $0.about == "verifier add-b" && $0.text.contains("The audit of add-b passed") }, "\(reports)")

        // Its job done, the session ends, as the host's own end, once its own tool server said so.
        #expect(await eventually { team.app.latest(verifier.id)?.isLive == false })
        #expect(said().contains("kill \(HostServer.short(verifier.id))") && said().contains("its verifier submitted its audit"), "\(said())")
        #expect(said().contains("verifier \(verifier.id.uuidString.prefix(8))'s tool server is done with its submit"), "\(said())")
    }

    /// The verdict recorded, its answer lost (it came after the tool server's call gave up on a loaded Mac), and the
    /// verifier calls submit_audit again: the host refuses a second verdict, and the follow-up still runs, on the one
    /// recorded.
    @Test func aCallAgainAfterALostAnswerStillWritesTheBoardTellsTheLeadAndAnswers() async throws {
        let team = try BranchCodeHostTests.Team(temp)
        let folder = team.dir + "/v", release = team.dir + "/release"
        FileManager.default.createFile(atPath: release, contents: nil)
        let (verifier, _) = try await verifier(team, folder: folder, release: release)
        let tools = LeadToolServerHandoverTests.Server(folder: folder, name: "a")
        await #expect(try tools.ask(1, "initialize", ["protocolVersion": "2025-06-18"]) != nil, "stderr: \(tools.errors)")
        // The first call's verdict, as the host recorded it from the verifier's session.
        // With an Important finding, as a failed audit has, which the call again carries too.
        let finding = LeadFinding.Report(severity: .important, file: "b.txt", line: 1, evidence: "bee isn't b", failureScenario: "cat b.txt prints bee")
        let first = team.book.answer(.submitVerdict(root: team.root, completion: .incomplete, integrity: .clean, summary: "the first call's", findings: [finding]),
                                     from: .session(verifier.id.uuidString))
        guard case .verdict(let verdict?) = first else { Issue.record("not recorded: \(first)"); return }

        let answer = try await tools.ask(2, "tools/call", ["name": "submit_audit", "arguments": ["completion": "complete", "integrity": "clean",
                                                                                                 "summary": "the second call's", "tests": "passed",
                                                                                                 "findings": [["severity": "Important", "file": "b.txt", "line": 1,
                                                                                                               "evidence": "bee isn't b", "failure_scenario": "cat b.txt prints bee"]]]])
        #expect(answer?["isError"] as? Bool == false, "submit_audit: \(String(describing: answer)) \(tools.errors)")
        let vault = team.book.vault(folder: URL(fileURLWithPath: team.dir + "/vault"), as: { .app })
        #expect(vault.verdict(root: team.root, task: "add-b") == verdict)
        let task = BoardStore(root: team.root).load().task("add-b")
        #expect(task?.evidence?.summary == "the first call's" && task?.evidence?.commit == verdict.commit, "\(String(describing: task?.evidence))")
        #expect(task?.status == .failed, "\(String(describing: task?.status))")
        #expect(task?.audits?.findings.map(\.file) == ["b.txt"], "\(String(describing: task?.audits))")
        let reports = BoardStore(root: team.root).load().reports ?? []
        #expect(reports.contains { $0.about == "verifier add-b" && $0.text.contains("The audit of add-b did not pass") }, "\(reports)")
    }
}
