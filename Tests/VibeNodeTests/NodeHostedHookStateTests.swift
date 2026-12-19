import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode
@testable import VibePlatform

/// The outage of 2026-12 itself, with real processes: no hook state from any Claude the Mac's node started reached the
/// node (its state folder empty, every hosted session `hasHooks: false`, a lead's `--resume` refused: "its hooks never
/// named its transcript"). A session as the node starts it, a Claude whose process is named by its version, running the
/// hooks its launch gives it, must leave its state where the node's scan reads it. The test uses nothing the fix added
/// (`NodeSessionHook`, whose own cases are `NodeSessionHookTests`), so it runs, and fails, on the build before it.
@Suite(.timeLimit(.minutes(10)))
struct NodeHostedHookStateTests {
    private let scratch = Scratch()

    /// The commands a launch's `--settings` runs on `event`, in order.
    private func commands(_ settings: [String: Any], _ event: String) -> [String] {
        let groups = (settings["hooks"] as? [String: Any])?[event] as? [[String: Any]] ?? []
        return groups.flatMap { ($0["hooks"] as? [[String: Any]]) ?? [] }.compactMap { $0["command"] as? String }
    }

    /// A lead's launch as the Mac's node prepares it (its tool server the built one, so its build's hook is beside
    /// it), then a session of a scratch host started as the node starts Claude: by a path under `claude/versions`, so
    /// the process's `argv[0]` is its version and nothing about it says `claude` (a `bash` given that name; the app's
    /// hook, which looks for a process named `claude`, finds none above itself). That process runs every hook its
    /// launch names for a prompt, each as Claude Code runs a hook: a child in a session of its own with no terminal,
    /// the event on its input. The account's own settings add nothing here, as on the Mac, where the app's hook leaves
    /// at once for such a process. Its state must then be under the root the session carries, name its transcript and
    /// its agent's process, and be what the node's scan reads for that terminal.
    ///
    /// Before the fix the launch named no hook that writes state, and this stops at the first requirement.
    @Test(.enabled(if: Platform.CodeIdentity.isAvailable, "the Mac's rule: on Linux the node installs its hook in the account's settings"))
    func aClaudeTheNodeStartsByItsVersionedPathLeavesItsHookStateWhereTheNodeReadsIt() async throws {
        let host = try NodeTestHost(scratch, macApp: true)
        defer { host.stop() }
        // This process stands for the node's server: it carries a node's root, as scripts/test.sh gives every test.
        try #require(RoleProgram.isNodeSession(environment: ProcessInfo.processInfo.environment), "the tests run with a scratch VIBESWITCHER_HOME")
        let nodeRoot = host.folder.appendingPathComponent("node", isDirectory: true)
        let state = nodeRoot.appendingPathComponent("state", isDirectory: true)
        let project = host.folder.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let launchFolder = host.folder.appendingPathComponent("launch", isDirectory: true)
        let launch = try LeadLaunch.prepare(role: .lead, root: project.path, task: nil, base: "claude", prompt: "You are the lead.", start: "Go.",
                                            server: builtProducts.appendingPathComponent("vibeswitcher-mcp").path, name: "lead-hooks",
                                            folder: launchFolder, home: host.home.path, inline: false)
        let settings = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: launch.settingsFile))) as? [String: Any])
        let writers = commands(settings, "UserPromptSubmit")
        try #require(!writers.isEmpty, """
            the node's launch names no hook for a prompt: nothing writes this session's state, so the node reads none \
            (no status from hooks, no transcript, no prompt hook)
            """)

        let transcript = host.home.appendingPathComponent(".claude/projects/-project/node-hook-1.jsonl").path
        let payload = host.folder.appendingPathComponent("payload.json")
        try JSONSerialization.data(withJSONObject: ["hook_event_name": "UserPromptSubmit", "session_id": "node-hook-1", "cwd": project.path,
                                                    "prompt": "hi", "transcript_path": transcript]).write(to: payload)
        // As Claude Code runs a hook: `sh -c COMMAND` in a new session (no controlling terminal), the event on stdin.
        let detached = "import os, sys; os.setsid(); os.execv('/bin/sh', ['sh', '-c', sys.argv[1]])"
        let hooks = writers.map { "/usr/bin/python3 -I -c \(FakeClaude.quoted(detached)) \(FakeClaude.quoted($0)) < \(FakeClaude.quoted(payload.path))" }
        // The agent: `…/claude/versions/2.1.341` as its argv[0]; `; :` keeps the shell from exec'ing its last command.
        let version = host.folder.appendingPathComponent("share/claude/versions/2.1.341").path
        let script = (hooks + ["sleep 600", ":"]).joined(separator: "; ")
        let line = "exec /bin/bash -c 'exec -a \"$0\" /bin/bash -c \"$1\"' \(FakeClaude.quoted(version)) \(FakeClaude.quoted(script))"
        let request = SpawnRequest(cwd: project.path, command: line, env: [VibePaths.rootVariable: nodeRoot.path],
                                   cols: 100, rows: 40, keepShell: false, label: "Lead · project", agent: "claude")
        let reply = try await offPool { [socket = host.socket, key = host.appKey] in try HostCall.request(.spawn(request), socket: socket, appKey: key, timeout: 60) }
        guard case .spawned(let session) = reply else { Issue.record("the scratch host didn't start the session: \(reply)"); return }

        let file = state.appendingPathComponent("\(session.tty).json")
        try #require(await eventually(timeout: 120) { HookState.load(from: file) != nil }, "no hook state at \(file.path)")
        let written = try #require(HookState.load(from: file))
        #expect(written.agent == .claude)
        #expect(written.lastEvent == "UserPromptSubmit")
        #expect(written.sessionId == "node-hook-1")
        #expect(written.transcriptPath == transcript)
        // Its agent is the process named by its version: the one the hook names is seen as Claude, on the session's
        // terminal, and is the session's own process or one it started. Not the first match on the terminal: the
        // version-named shell's forks (a hook's, `sleep`'s) share its name until they exec, so a snapshot may hold several.
        let agentPid = try #require(written.agentPid, "the hook named no agent process")
        let table = try #require(ProcessTable.trySnapshot(), "no process table")
        let agent = try #require(table[agentPid], "the hook's agent, pid \(agentPid), isn't running")
        #expect(agent.tty == session.tty && agent.agent == .claude, "pid \(agentPid) (\(agent.comm)) isn't seen as Claude on \(session.tty): \(agent)")
        let started = agentPid == session.childPID
            || ProcessTable.ancestors(of: agentPid, info: { table[$0] }).contains { $0.pid == session.childPID }
        #expect(started, "pid \(agentPid) isn't the session's process (\(session.childPID)) or one it started")
        // What the node's scan reads for that terminal (`NodeSessions`' scanner over its state folder).
        let scanner = SessionScanner(processes: { ProcessTable.trySnapshot().map { table in table.filter { $0.value.tty == session.tty } } },
                                     stateDir: { state })
        let scanned = scanner.scan(now: Date()).first { $0.tty == session.tty }
        #expect(scanned?.hook?.transcriptPath == transcript, "the node's scan read no hook state for \(session.tty): \(String(describing: scanned))")
    }
}
