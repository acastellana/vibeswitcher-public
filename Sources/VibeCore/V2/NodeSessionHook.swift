import Foundation

/// The hook a node's own Claude sessions carry in their launch's `--settings` on the Mac (2026-12-10).
///
/// On the Mac the node installs no hooks: the VibeSwitcher app's are in `~/.claude/settings.json`
/// (`~/.vibeswitcher/bin/vibeswitcher-hook`), and each of the node's sessions carries the node's root in
/// `VIBESWITCHER_HOME`, so that hook was taken to write their state under the node's root
/// (`HooksRequest.besideAppRefusal`). It never did for a Claude the node started: the node starts every lead, worker
/// and verifier by the path `claude` resolves to (EN-D13, `RoleProgram`), `…/claude/versions/<version>`, so the
/// process's `comm` and `argv[0]` are its version, and the app's hook, built from the app's tree, has no rule for that
/// name (`VersionedClaude` is the node's tree's only). It finds no agent above itself and leaves before it writes
/// anything (`vibeswitcher-hook`'s `HookOwner.lineage`: `.none`, and a hook has no terminal of its own). The node's
/// state folder stayed empty, every hosted session read `hasHooks: false`, no lead's reopen record had a transcript
/// ("its hooks never named its transcript"), and no wake's prompt hook was ever seen to run.
///
/// So the node's sessions no longer depend on which hook the account's settings name: each role's `--settings` names
/// the hook of the build that starts it, the one beside its tool server (`<build>/bin/vibeswitcher-hook`), on every
/// event the app's install names (`HookInstaller.claudeEvents`). That hook knows a Claude named by its version, and
/// writes under the root the session carries. The account's own hook still runs beside it and, while it is the app's,
/// still leaves at once; one that also wrote would write the same state under the same lock.
///
/// A plain session the node starts (`session.new`, a reopened one) is started by the same path and has no launch
/// files: its command line carries the same hooks inline (`plainWords`).
///
/// Only on the Mac, in a node's session (`RoleProgram.isNodeSession`): on Linux the node installs its own hook in the
/// account's settings (`vibeswitcher hooks install`), and the app's own sessions are started by name.
public enum NodeSessionHook {
    /// The hook program a launch whose tool server is `server` names in its `--settings`: `vibeswitcher-hook` beside
    /// `server`, when this process is a node's on the Mac (its server, or a lead's tool server: both carry the node's
    /// root in `environment`) and that file can be run (`isProgram`). Nil otherwise: nothing is added.
    public static func program(server: String, environment: [String: String] = ProcessInfo.processInfo.environment,
                               accountHome: String = VibePaths.accountHome, mac: Bool = Platform.CodeIdentity.isAvailable,
                               isProgram: (String) -> Bool = { access($0, X_OK) == 0 }) -> String? {
        guard mac, server.hasPrefix("/"), RoleProgram.isNodeSession(environment: environment, accountHome: accountHome) else { return nil }
        let hook = ((server as NSString).deletingLastPathComponent as NSString).appendingPathComponent(HookInstaller.marker)
        return isProgram(hook) ? hook : nil
    }

    /// The groups `program` gets in a launch's `hooks`, by event: the app's install's own group for each of Claude's
    /// events (`HookInstaller.ourGroup`: `<program> claude`, a catch-all matcher on the tool events).
    public static func groups(program: String) -> [String: [[String: Any]]] {
        Dictionary(uniqueKeysWithValues: HookInstaller.claudeEvents.map { event in
            (event, [HookInstaller.ourGroup(event: event, agent: .claude, hookBinary: program)])
        })
    }

    /// What a plain Claude session's command line gets after its own words (`session.new`, a reopened session: no role,
    /// so no launch files): ` --settings '{"hooks":…}'`, `program`'s groups inline. Nothing when there is no `program`,
    /// or when the command's own words (`own`: a preset's arguments) already name a `--settings`, which stays the
    /// user's alone.
    public static func plainWords(program: String?, own: [String] = []) -> String {
        guard let program, !own.contains(where: { $0 == "--settings" || $0.hasPrefix("--settings=") }),
              let data = try? JSONSerialization.data(withJSONObject: ["hooks": groups(program: program)], options: [.sortedKeys, .withoutEscapingSlashes])
        else { return "" }
        return " --settings " + RecentProjects.shellQuote(String(decoding: data, as: UTF8.self))
    }

    /// The commands a launch's settings (`settings`: the `--settings` object) run on `event`, in order.
    public static func commands(in settings: [String: Any], event: String) -> [String] {
        let groups = (settings["hooks"] as? [String: Any])?[event] as? [[String: Any]] ?? []
        return groups.flatMap { ($0["hooks"] as? [[String: Any]]) ?? [] }.compactMap { $0["command"] as? String }
    }

    /// Whether `command` is `program`'s hook for Claude, as `groups` writes it.
    public static func isOurs(_ command: String, program: String) -> Bool {
        command == HookInstaller.command(for: .claude, hookBinary: program)
    }
}
