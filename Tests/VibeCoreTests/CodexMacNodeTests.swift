import Foundation
import Testing
@testable import VibeCore

/// Codex workers on the Mac node (the user's choice 1a of 2026-12-01): a node's lead's tool server starts a Codex
/// worker with every protection v1's gives one on this Mac, each checked here against v1's. The lead's tool server is
/// the same code on the node as in v1; what differs is the environment it starts in (the engine's,
/// `LeadEngine.leadEnvironment`: the node's root, the lead's resolved claude, and on Linux the off switch), from which
/// it reads whether Codex workers start (`LeadLaunch.codexWorkersUsable`). So each case runs v1's lead (the app's
/// environment) and a Mac node's (the engine's, `CodexNodeWorkersTests` in VibeNodeTests) side by side and compares
/// what each Codex worker got: Codex's sandbox (workspace-write, its writable roots, no network, no approvals, the
/// project's loosening flags dropped), the brief with what Codex can't be made to refuse (the deny rules a Claude
/// worker's settings hold and the hook's refusals, among them no reads of VibeSwitcher's and Claude Code's private
/// stores), the Claude verifier's audit before any merge, and the security and design pin to Claude. On Linux the
/// tool server refuses Codex workers with decision 15's reason (`aLeadsToolServerStartsCodexWorkersOnTheMacAndRefusesThemOnLinux`).
struct CodexMacNodeTests: LeadTeamFixture {
    let temp = Scratch()
    let vault: LeadVault
    init() { vault = Self.newVault(in: temp) }

    /// v1's lead's environment as the app starts it (no switch), and a Mac node's as its engine does (its root, its
    /// resolved claude, no switch: `LeadEngine.leadEnvironment` where Codex's sandbox is measured).
    static let v1Lead: [String: String] = ["GIT_EDITOR": "true"]
    static let macNodeLead: [String: String] = ["GIT_EDITOR": "true", "VIBESWITCHER_HOME": "/Users/u/.vibeswitcher/v2/node",
                                                "VIBESWITCHER_CLAUDE": "/Users/u/.local/share/claude/versions/2.1.400"]

    /// A scratch Mac node's lead's environment, its root `root`.
    static func scratchNodeLead(root: String) -> [String: String] {
        ["GIT_EDITOR": "true", "VIBESWITCHER_HOME": root, "VIBESWITCHER_CLAUDE": "/opt/claude/versions/2.1.400"]
    }

    /// What one Codex worker got, its paths written relative to its repository (`<root>`) and its TMPDIR (`<tmp>`).
    struct Protections: Equatable, CustomStringConvertible {
        var started = false
        var agent: String?
        var options: [String: String] = [:]
        var noDaemon = false
        var loosened = true
        var config: [String: String] = [:]
        var unenforced: [String] = []
        var environment: [String: String] = [:]
        var mergeBeforeAudit: String?
        var reviewLowered: String?
        var verifierAgent: String?
        var verifierCommand: String?
        var description: String {
            "started \(started), agent \(agent ?? "-"), options \(options), noDaemon \(noDaemon), loosened \(loosened), unenforced \(unenforced.count), "
                + "environment \(environment), merge before audit \(mergeBeforeAudit ?? "-"), review lowered \(reviewLowered ?? "-"), verifier \(verifierAgent ?? "-") "
                + "\(verifierCommand ?? "-"), config keys \(config.keys.sorted())"
        }
    }

    func repo(_ name: String) throws -> String {
        let url = temp.url(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let root = url.resolvingSymlinksInPath().path
        for args in [["init", "-q", "-b", "main"], ["config", "user.email", "t@t"], ["config", "user.name", "T"]] { #expect(Git.run(args, in: root).ok) }
        try "one\n".write(toFile: root + "/a.txt", atomically: true, encoding: .utf8)
        #expect(Git.run(["add", "a.txt"], in: root).ok)
        #expect(Git.run(["commit", "-q", "-m", "first"], in: root).ok)
        return root
    }

    /// A stand-in for Codex that writes each argument it was given, NUL-separated, to `log` (as `CodexWorkerTests`').
    func fakeCodex(_ name: String, log: String) throws -> String {
        let folder = temp.url("bin-\(name)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let path = folder + "/codex"
        try installScript("#!/bin/sh\nprintf '%s\\0' \"$@\" > '\(log)'\n", atPath: path)
        return path
    }

    /// A lead whose tool server started in `environment` (its Codex switch read from it, Codex's sandbox measured, as
    /// on the Mac; its Codex command as `vibeswitcher-mcp` takes it, `RoleProgram.command`, from that environment and
    /// the app's settings, which name a fake Codex with the flags that would loosen its sandbox) adds a codex task and
    /// starts it; the worker commits and reports done; merge is asked before any audit, and the review lowered; then
    /// the audit. What the worker and its audit got. `standIn`: where a scratch node's stand-in for Codex goes.
    func protections(_ name: String, environment: [String: String], standIn: String? = nil) throws -> Protections {
        let root = try repo(name)
        let runtime = FakeRuntime()
        let log = temp.url("codex-args-\(name)").path
        let fake = try fakeCodex(name, log: log)
        if let standIn {
            try FileManager.default.createDirectory(atPath: (standIn as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: standIn, withDestinationPath: fake)
        }
        let settings = { (key: String) -> String? in key == "codexCommand" ? fake + " --yolo -s danger-full-access" : nil }
        runtime.codex = try #require(RoleProgram.command(.codex, root: root, environment: environment, accountHome: temp.url("account").path, mac: true,
                                                         presetsFile: temp.url("presets-\(name).json"), preference: settings))
        runtime.programLinks = [.codex: [standIn ?? fake]]
        let lead = try lead(root, runtime)
        lead.power = { nil }
        lead.codexWorkers = LeadLaunch.codexWorkersUsable(environment: environment, measured: true)
        #expect(!lead.call("configure", ["test_command": "true"]).isError)
        #expect(!lead.call("add_task", ["title": "Rename x", "goal": "b.txt exists", "acceptance": ["test -f b.txt"], "agent": "codex"]).isError)
        var found = Protections()
        let started = lead.call("start_worker", ["task": "rename-x"])
        found.started = !started.isError && started.text.contains("a Claude verifier audits it")
        guard found.started, let spawn = runtime.spawned.last else { return found }
        found.agent = runtime.agents[spawn.id]
        let tmp = (runtime.environments[spawn.id]?["TMPDIR"] ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let relative = { (text: String) in
            text.replacingOccurrences(of: "/" + tmp, with: "<tmp>").replacingOccurrences(of: root, with: "<root>")
        }
        // The command line, run as the session host runs it, as Codex gets it.
        let worktree = Worktrees.path(root: root, slug: "rename-x")
        let shell = Shell.run(executable: "/bin/sh", args: ["-c", spawn.command], in: worktree, env: [:], timeout: 60)
        #expect(shell.status == 0, "\(shell.error)")
        let words = Array(try String(contentsOfFile: log, encoding: .utf8).split(separator: "\0", omittingEmptySubsequences: false).map(String.init).dropLast())
        for flag in ["--sandbox", "--ask-for-approval", "--cd"] {
            if let index = words.firstIndex(of: flag), index + 1 < words.count { found.options[flag] = relative(words[index + 1]) }
        }
        found.noDaemon = words.contains("--no-daemon")
        found.loosened = words.contains("--yolo") || words.contains("danger-full-access") || words.filter { $0 == "--sandbox" || $0 == "-s" }.count != 1
        for (index, word) in words.enumerated() where word == "-c" && index + 1 < words.count {
            let pair = words[index + 1]
            guard let equals = pair.firstIndex(of: "=") else { continue }
            found.config[String(pair[..<equals])] = relative(String(pair[pair.index(after: equals)...]))
        }
        // What Codex can't be made to refuse, as its launch recorded it (and its brief lists).
        let recorded = try Data(contentsOf: newestLaunch(root: root).appendingPathComponent("codex-config.json"))
        let record = try JSONSerialization.jsonObject(with: recorded) as? [String: Any]
        found.unenforced = ((record?["unenforced"] as? [[String: String]]) ?? []).compactMap { $0["rule"] }
        for key in ["GIT_EDITOR", SessionNote.roleVariable] { found.environment[key] = runtime.environments[spawn.id]?[key] }

        // Its work, reported done.
        try "bee\n".write(toFile: worktree + "/b.txt", atomically: true, encoding: .utf8)
        #expect(Git.run(["add", "b.txt"], in: worktree).ok)
        #expect(Git.run(["commit", "-q", "-m", "add b"], in: worktree).ok)
        let report = try seat("worker-rename-x", runtime).call("report", doneReport("added b.txt"))
        #expect(!report.isError, "\(report.text)")
        // No merge before its audit, and its review not lowered to skip it.
        let merge = lead.call("merge", ["task": "rename-x"])
        found.mergeBeforeAudit = merge.isError ? "refused" : "merged: \(merge.text)"
        let lowered = lead.call("update_task", ["task": "rename-x", "review": "none"])
        found.reviewLowered = lowered.isError ? "refused" : "lowered: \(lowered.text)"
        // The audit: a Claude verifier.
        let audit = lead.call("audit", ["task": "rename-x"])
        #expect(!audit.isError, "\(audit.text)")
        if let verifier = BoardStore(root: root).load().task("rename-x")?.verifier {
            found.verifierAgent = runtime.agents[verifier]
            found.verifierCommand = runtime.spawned.first { $0.id == verifier }?.command.components(separatedBy: " ").first
        }
        #expect(!Git.run(["show", "main:b.txt"], in: root).ok, "nothing merged")
        return found
    }

    /// A scratch Mac node's Codex worker gets what v1's gets, each protection the same, and each the one v1 gives; its
    /// Codex is the node's stand-in, never the app's setting nor one found on PATH.
    @Test func aMacNodesCodexWorkerGetsEachProtectionV1sGets() throws {
        let v1 = try protections("v1", environment: Self.v1Lead)
        let nodeRoot = temp.url("node-root").path
        let standIn = nodeRoot + "/v2/test/codex"
        let node = try protections("node", environment: Self.scratchNodeLead(root: nodeRoot), standIn: standIn)
        // v1's, each.
        #expect(v1.started && v1.agent == "codex", "\(v1)")
        // Codex's sandbox: workspace-write in the worktree, approvals never asked, its own process tree, no loosening.
        #expect(v1.options["--sandbox"] == "workspace-write" && v1.options["--ask-for-approval"] == "never"
                && v1.options["--cd"]?.hasPrefix("<root>") == true, "\(v1)")
        #expect(v1.noDaemon && !v1.loosened, "\(v1)")
        #expect(v1.config["sandbox_workspace_write.network_access"] == "false", "\(v1)")
        let writable: [String] = try #require(try JSONSerialization.jsonObject(with: Data((v1.config["sandbox_workspace_write.writable_roots"] ?? "[]").utf8)) as? [String])
        #expect(writable.contains("<root>/.git/objects") && writable.contains("<root>/.git/refs/heads/agent") && writable.contains("<tmp>")
                && !writable.contains("<root>/.git") && !writable.contains("<root>"), "\(writable)")
        // What Codex can't be made to refuse, listed in its launch and its brief: the deny rules and the hook's
        // refusals a Claude worker has, among them no reads of VibeSwitcher's and Claude Code's private stores.
        #expect(v1.unenforced == LeadLaunch.codexUnenforced.map(\.rule), "\(v1.unenforced)")
        #expect(v1.unenforced.contains { $0.contains("~/.vibeswitcher/lead") } && v1.unenforced.contains { $0.contains("~/.claude/history.jsonl") }
                && v1.unenforced.contains { $0.contains("security") }, "\(v1.unenforced)")
        let brief = try #require(try JSONSerialization.jsonObject(with: Data((v1.config["developer_instructions"] ?? "").utf8), options: .fragmentsAllowed) as? String)
        #expect(brief.contains("You run in the Codex CLI"))
        for rule in LeadLaunch.codexUnenforced.map(\.rule) { #expect(brief.contains(rule), "the brief lists \(rule)") }
        #expect(v1.environment == ["GIT_EDITOR": "true", SessionNote.roleVariable: "worker"], "\(v1)")
        // The Claude verifier's audit, before any merge, whose review can't be lowered.
        #expect(v1.mergeBeforeAudit == "refused" && v1.reviewLowered == "refused", "\(v1)")
        #expect(v1.verifierAgent == "claude" && v1.verifierCommand == "claude", "\(v1)")

        // The node's, the same.
        #expect(node == v1, "the node's: \(node)\nv1's: \(v1)")
        #expect(node.config == v1.config, "\(Set(node.config.map { "\($0.key)=\($0.value)" }).symmetricDifference(v1.config.map { "\($0.key)=\($0.value)" }))")
    }

    /// The security and design pin to Claude, on the node as in v1: the agent's own description says to pin them, a
    /// project's agent_default may never be codex, and a Codex merge touching sensitive_paths keeps a Claude
    /// re-audit (`LeadCodexVerifierTests.sensitiveCodexMergesGetClaudeAfterReset`, the same code).
    @Test func theSecurityAndDesignPinToClaudeHoldsOnTheNode() throws {
        for (name, environment) in [("v1", Self.v1Lead), ("node", Self.macNodeLead)] {
            let root = try repo("pin-\(name)")
            let lead = try lead(root, FakeRuntime())
            lead.codexWorkers = LeadLaunch.codexWorkersUsable(environment: environment, measured: true)
            #expect(lead.codexWorkers, "\(name)")
            let agent = try #require(lead.tools.first { $0.name == "add_task" }?.properties["agent"]?.description)
            #expect(agent.contains("Pin design-heavy or security work to claude"), "\(name): \(agent)")
            let refused = lead.call("configure", ["agent_default": "codex"])
            #expect(refused.isError && refused.text.contains("never codex"), "\(name): \(refused.text)")
            let unreviewed = lead.call("add_task", ["title": "A", "goal": "g", "acceptance": ["a"], "agent": "codex", "review": "none"])
            #expect(unreviewed.isError && unreviewed.text.contains("always audited"), "\(name): \(unreviewed.text)")
        }
    }

    /// The tool server on this system, its switch from its own environment (which a test run carries none of): on
    /// the Mac it starts a codex task's Codex worker; on Linux it refuses it with decision 15's reason, and an auto
    /// task starts on Claude.
    @Test func aLeadsToolServerStartsCodexWorkersOnTheMacAndRefusesThemOnLinux() throws {
        let mac = Platform.CodeIdentity.isAvailable
        let root = try repo("here")
        let runtime = FakeRuntime()
        runtime.codex = try fakeCodex("here", log: temp.url("codex-args-here").path)
        runtime.programLinks = [.codex: [runtime.codex]]
        let lead = try lead(root, runtime)
        lead.power = { nil }
        #expect(lead.codexWorkers == mac && LeadLaunch.codexWorkersUsable == mac)
        #expect(LeadLaunch.codexUnusable.contains("decision 15") == !mac, "\(LeadLaunch.codexUnusable)")
        _ = lead.call("add_task", ["title": "By codex", "goal": "g", "acceptance": ["a"], "agent": "codex"])
        let started = lead.call("start_worker", ["task": "by-codex"])
        if mac {
            #expect(!started.isError && runtime.agents.values.contains("codex"), "\(started.text)")
        } else {
            #expect(started.isError && started.text.contains(LeadLaunch.codexUnusable), "\(started.text)")
            #expect(runtime.spawned.isEmpty && BoardStore(root: root).load().task("by-codex")?.status == .planned)
            let agent = try #require(lead.tools.first { $0.name == "add_task" }?.properties["agent"]?.description)
            #expect(agent.contains(LeadLaunch.codexUnusable), "\(agent)")
        }
    }
}
