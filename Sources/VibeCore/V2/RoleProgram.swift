import Foundation

/// The program a lead's workers and verifiers run (the engine plan's EN-D13), as the lead's tool server picks it. On
/// Linux the node's engine starts each lead by the absolute path `claude` resolved to, and gives the lead's session that
/// path as `VIBESWITCHER_CLAUDE`; the tool server then starts its roles with it and reads neither the settings'
/// `claudeCommand` nor the launch presets, files under `~/.vibeswitcher` any worker can write (which would otherwise pick
/// the program every worker and verifier runs with its role's grant). One hook in `vibeswitcher-mcp`'s
/// `command(_:root:)` asks `command(_:root:preference:)`. The Mac: the same in a node's session (`isNodeSession`); the
/// app's own sessions' settings and presets pick it, as today.
public enum RoleProgram {
    /// The variable the lead's session carries the program in.
    public static let variable = "VIBESWITCHER_CLAUDE"

    /// The command line (one shell-quoted absolute path) `agent`'s roles start with: where it's on (`enabled`, nil:
    /// `isOn(environment:)`), for Claude, with `variable` set to an absolute path in `environment`. Nil otherwise: the
    /// caller reads its settings.
    public static func claude(for agent: Agent, environment: [String: String] = ProcessInfo.processInfo.environment,
                              enabled: Bool? = nil) -> String? {
        guard enabled ?? isOn(environment: environment), agent == .claude, let path = environment[variable], path.hasPrefix("/") else { return nil }
        return RecentProjects.shellQuote(path)
    }

    /// Whether the lead's resolved program picks its roles' (`claude(for:)`): on Linux always (EN-D13); on the Mac in a
    /// node's session (`isNodeSession`), whose engine resolves Claude and gives the lead that path as on Linux (the
    /// review of b4's I4). The app's own leads on the Mac carry neither variable, and their roles run what the app's
    /// settings and presets name, as always.
    public static func isOn(environment: [String: String], accountHome: String = VibePaths.accountHome,
                            mac: Bool = Platform.CodeIdentity.isAvailable) -> Bool {
        !mac || isNodeSession(environment: environment, accountHome: accountHome)
    }

    /// Whether `environment` is a node's session's on the Mac: its `VIBESWITCHER_HOME` an absolute folder other than the
    /// account's own `~/.vibeswitcher` (the app's), as every session a node starts carries its root
    /// (`NodeFolders.sessionRoot`, `SessionRootSpawn`).
    public static func isNodeSession(environment: [String: String], accountHome: String = VibePaths.accountHome) -> Bool {
        guard let root = environment[VibePaths.rootVariable], root.hasPrefix("/") else { return false }
        return !VibePaths.isAccountRoot(URL(fileURLWithPath: root, isDirectory: true), accountHome: accountHome)
    }

    /// The command a scratch node's Codex roles start with: its stand-in, `<root>/v2/test/codex` (`WorkerLaunch.nodeLinks`,
    /// `NodePreflight.codexLink`'s), never a `codex` found on PATH, the user's real one (a scratch node runs no real
    /// Codex). Nil for Claude, outside a node's session, and on the user's node, whose Codex roles start as v1's do (the
    /// presets' command, `codex` unless set: on the Mac the app's hooks and Codex trust hold for whichever Codex the user
    /// runs, and the vault counts a bare `codex` as Codex, `WorkerLaunch.commandAgent`).
    static func scratchCodex(for agent: Agent, environment: [String: String], accountHome: String) -> String? {
        guard agent == .codex, isNodeSession(environment: environment, accountHome: accountHome), let root = environment[VibePaths.rootVariable] else { return nil }
        let url = URL(fileURLWithPath: root, isDirectory: true)
        guard !VibePaths.isUsersRoot(url, accountHome: accountHome) else { return nil }
        return WorkerLaunch.nodeLinks(root: url, accountHome: accountHome)[.codex]?.first.map(RecentProjects.shellQuote)
    }

    /// The command a lead's tool server starts `agent`'s workers and verifiers with, for the project at `root`: the
    /// lead's resolved program where that's on (`claude(for:)`); else the launch presets in `presetsFile` (the root's
    /// own `presets.json`), their defaults the settings (`preference`: `claudeCommand`, `codexCommand`). A node's session
    /// on the Mac never reads those, the app's (the review of b4's I4): a command set there for the app's windows isn't
    /// the program the node's team runs. The app's own sessions, and Linux, read them as before.
    public static func command(_ agent: Agent, root: String, environment: [String: String] = ProcessInfo.processInfo.environment,
                               accountHome: String = VibePaths.accountHome, mac: Bool = Platform.CodeIdentity.isAvailable,
                               presetsFile: URL = VibePaths.presetsFile, preference: (String) -> String?) -> String? {
        let on = isOn(environment: environment, accountHome: accountHome, mac: mac)
        if let program = claude(for: agent, environment: environment, enabled: on) { return program }
        if let program = scratchCodex(for: agent, environment: environment, accountHome: accountHome) { return program }
        // The Mac's node session reads none of the app's settings; elsewhere they're read, as before.
        let readsSettings = !(mac && isNodeSession(environment: environment, accountHome: accountHome))
        let claudeSetting = readsSettings ? preference("claudeCommand") : nil
        let codexSetting = readsSettings ? preference("codexCommand") : nil
        let presets = LaunchPresets.load(from: presetsFile, claudeCommand: claudeSetting ?? "claude", codexCommand: codexSetting ?? "codex")
        let preset = presets.presets(for: root).first { $0.agent == agent && $0.place == .window }
            ?? presets.presets(for: root).first { $0.agent == agent }
        return preset.flatMap(LaunchPlan.command(for:))
    }
}
