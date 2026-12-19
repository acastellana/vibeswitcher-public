import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// Codex workers on a node (the user's choice 1a of 2026-12-01, REVIEW-retire-v1.md): a node's engine starts its lead
/// with the environment `LeadEngine.leadEnvironment` makes, and the lead's tool server reads its Codex switch from that
/// (`LeadLaunch.codexWorkersUsable`). On the Mac, Codex workers start as v1's do (the tool server's code, and with it
/// every protection v1 gives a Codex worker, is the same: `CodexMacNodeTests` in VibeCoreTests checks each against
/// v1's); on Linux they stay off, Codex's own sandbox being unmeasured there (the security document's decision 15).
/// No scratch host: the lead's start on a scratch node is `LeadStartTests`' (Linux only, `theLeadGetsNoCodexWorkers`).
struct CodexNodeWorkersTests {
    /// What a node's engine hands its lead, on this system: on the Mac no off switch, so its tool server starts the
    /// Codex workers it's asked for; on Linux the switch, so it refuses them. The rest of the environment as before.
    @Test func aMacNodesLeadGetsCodexWorkersAndALinuxNodesIsRefusedThem() {
        let mac = Platform.CodeIdentity.isAvailable
        let base = ["GIT_EDITOR": "true"]
        let environment = LeadEngine.leadEnvironment(base, program: "/node/claude", sessionRoot: "/node/root", slots: "/node/slots")
        #expect(environment["VIBESWITCHER_CODEX_WORKERS"] == (mac ? nil : "0"), "\(environment)")
        #expect(LeadLaunch.codexWorkersUsable(environment: environment) == mac, "\(environment)")
        #expect(environment["GIT_EDITOR"] == "true" && environment[RoleProgram.variable] == "/node/claude"
                && environment[VibePaths.rootVariable] == "/node/root" && environment[TestLock.directoryVariable] == "/node/slots", "\(environment)")
    }

    /// Both systems' rules, whichever this one is: where Codex's sandbox is measured (the Mac) the lead's environment
    /// carries no off switch, even one its launch's had, and its tool server starts Codex workers; where it isn't
    /// (Linux), the switch is set, and the tool server refuses them with decision 15's reason even without it.
    @Test(arguments: [true, false]) func theSwitchFollowsWhetherCodexsSandboxIsMeasured(measured: Bool) {
        let environment = LeadEngine.leadEnvironment(["VIBESWITCHER_CODEX_WORKERS": "0"], program: "/node/claude", sessionRoot: nil, slots: nil,
                                                     codexSandboxMeasured: measured)
        #expect(environment["VIBESWITCHER_CODEX_WORKERS"] == (measured ? nil : "0"), "\(environment)")
        #expect(LeadLaunch.codexWorkersUsable(environment: environment, measured: measured) == measured)
        // Unmeasured, the tool server refuses them whatever its environment says.
        #expect(!LeadLaunch.codexWorkersUsable(environment: [:], measured: false))
        #expect(!LeadLaunch.codexWorkersUsable(environment: ["VIBESWITCHER_CODEX_WORKERS": "1"], measured: false))
        let reason = LeadLaunch.codexUnusable(measured: false)
        #expect(reason.contains("decision 15") && reason.contains("Linux") && reason.contains("sandbox"), "\(reason)")
    }

    /// This system's answer: measured on the Mac, not on Linux.
    @Test func codexsSandboxIsMeasuredOnTheMacAlone() {
        #expect(Platform.Tools.codexSandboxMeasured == Platform.CodeIdentity.isAvailable)
        #expect(LeadLaunch.codexUnusable == LeadLaunch.codexUnusable(measured: Platform.CodeIdentity.isAvailable))
    }

    /// A scratch node's Codex workers and verifiers start by its stand-in (`<root>/v2/test/codex`, `NodePreflight.codexLink`'s),
    /// never by a `codex` found on PATH nor the app's setting: a scratch node runs no real Codex. The user's node's start
    /// as v1's do (the presets' command, bare `codex`, which the vault counts as Codex), and Claude's by the lead's
    /// resolved program, as before.
    @Test func aScratchNodesCodexRolesStartByItsStandInNeverPath() throws {
        let scratch = Scratch()
        let home = scratch.url("account").path
        let scratchRoot = scratch.url("scratch-node").path
        let usersRoot = NodeFolders.nodeRoot(accountHome: home)
        let presets = scratch.url("presets.json")
        let asked = Locked<[String]>([])
        let appSettings = { (key: String) -> String? in
            asked.mutate { $0.append(key) }
            return key == "codexCommand" ? "/app/codex-wrapper" : "/app/claude-wrapper"
        }
        func command(_ agent: Agent, root: String) -> String? {
            RoleProgram.command(agent, root: "/repo", environment: [VibePaths.rootVariable: root, RoleProgram.variable: "/opt/claude/2.1.400"],
                                accountHome: home, mac: true, presetsFile: presets, preference: appSettings)
        }
        let standIn = NodePreflight.codexLink(root: URL(fileURLWithPath: scratchRoot, isDirectory: true), accountHome: home)
        #expect(command(.codex, root: scratchRoot) == RecentProjects.shellQuote(standIn))
        #expect(standIn == scratchRoot + "/v2/test/codex")
        #expect(WorkerLaunch.nodeLinks(root: URL(fileURLWithPath: scratchRoot, isDirectory: true), accountHome: home)[.codex] == [standIn])
        // The user's node's start as v1's do: on the Mac, whose node root carries VIBESWITCHER_HOME. On Linux the user's
        // node's root is the account's own folder, whose sessions are no node session's (and never start Codex workers).
        if Platform.CodeIdentity.isAvailable { #expect(command(.codex, root: usersRoot) == "codex") }
        #expect(command(.claude, root: scratchRoot) == RecentProjects.shellQuote("/opt/claude/2.1.400"))
        #expect(asked.value.isEmpty, "a node's session read the app's settings: \(asked.value)")
        // The app's own sessions: its settings, as before.
        #expect(RoleProgram.command(.codex, root: "/repo", environment: [:], accountHome: home, mac: true, presetsFile: presets,
                                    preference: appSettings)?.hasPrefix("/app/codex-wrapper") == true)
    }
}
