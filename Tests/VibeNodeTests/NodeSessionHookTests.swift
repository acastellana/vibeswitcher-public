import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode
@testable import VibePlatform

/// The hook a node's own Claude sessions carry on the Mac (`NodeSessionHook`): which launches get it, where it goes in
/// a role's `--settings`, and a plain session's inline words. The outage it ends, with real processes, is
/// `NodeHostedHookStateTests`.
@Suite(.timeLimit(.minutes(10)))
struct NodeSessionHookTests {
    /// The commands a launch's `--settings` runs on `event`, in order.
    private func commands(_ settings: [String: Any], _ event: String) -> [String] {
        let groups = (settings["hooks"] as? [String: Any])?[event] as? [[String: Any]] ?? []
        return groups.flatMap { ($0["hooks"] as? [[String: Any]]) ?? [] }.compactMap { $0["command"] as? String }
    }

    /// Which launches carry the build's hook: a node's process on the Mac (its root in the environment, other than the
    /// account's own folder) whose tool server has the hook beside it. Never the app's own (no root, or the account's),
    /// never on Linux (the node's hook is in the account's settings there), never a hook that isn't there to run.
    @Test func onlyANodesLaunchOnTheMacCarriesItsBuildsHook() {
        let account = "/Users/u"
        let node = [VibePaths.rootVariable: "/Users/u/.vibeswitcher/v2/node"]
        func program(_ environment: [String: String], mac: Bool = true, server: String = "/b/abc/bin/vibeswitcher-mcp", there: Bool = true) -> String? {
            NodeSessionHook.program(server: server, environment: environment, accountHome: account, mac: mac) { path in
                there && path == "/b/abc/bin/vibeswitcher-hook"
            }
        }
        #expect(program(node) == "/b/abc/bin/vibeswitcher-hook")
        #expect(program(node, mac: false) == nil, "Linux")
        #expect(program([:]) == nil, "the app's own process: no root")
        #expect(program([VibePaths.rootVariable: "/Users/u/.vibeswitcher"]) == nil, "the account's own folder")
        #expect(program(node, there: false) == nil, "no hook beside the tool server")
        #expect(program(node, server: "vibeswitcher-mcp") == nil, "a tool server named by no path")
    }

    /// A plain session the node starts (`session.new`, a reopened one) has no launch files: its command line carries the
    /// hook inline, one shell word of JSON after `--settings`, the same groups. Nothing without a hook, and nothing
    /// beside a `--settings` of the preset's own.
    @Test func aPlainSessionsCommandCarriesTheHookInlineUnlessItNamesItsOwnSettings() throws {
        let hook = "/b/a c/bin/vibeswitcher-hook"
        #expect(NodeSessionHook.plainWords(program: nil) == "")
        #expect(NodeSessionHook.plainWords(program: hook, own: ["--model", "opus", "--settings", "/mine.json"]) == "")
        #expect(NodeSessionHook.plainWords(program: hook, own: ["--settings=/mine.json"]) == "")
        let words = NodeSessionHook.plainWords(program: hook, own: ["--model", "opus"])
        #expect(words.hasPrefix(" --settings '"), "\(words)")
        // One word, as a shell reads it: the JSON, whose own single quotes (the hook's path) are escaped.
        let word = try #require(ShellWord.unquoted(String(words.dropFirst(" --settings ".count))), "\(words)")
        let settings = try #require(try JSONSerialization.jsonObject(with: Data(word.utf8)) as? [String: Any])
        #expect(Set(settings.keys) == ["hooks"])
        for event in HookInstaller.claudeEvents {
            #expect(commands(settings, event) == ["'/b/a c/bin/vibeswitcher-hook' claude"], "\(event)")
        }
        #expect(RoleLaunchCheck.settingsRefusal(.text(word), role: .worker, model: nil) == nil)
        // As `session.new` and a reopen build theirs.
        let command = Requests.claudeCommand(program: "/h/.local/share/claude/versions/2.1.341", model: "opus", resume: "c-1")
            + NodeSessionHook.plainWords(program: "/b/bin/vibeswitcher-hook")
        #expect(command.hasPrefix("'/h/.local/share/claude/versions/2.1.341' --model 'opus' --resume 'c-1' --settings '{\"hooks\":{"), "\(command)")
    }

    /// The launch's hooks with the build's hook: the app's install's group for it on each of Claude's events, after the
    /// role's own hook on the two events they share; without one, the role's own alone, as before.
    @Test func theBuildsHookIsOnEveryEventAfterTheRolesOwn() throws {
        let hook = "/b/a c/bin/vibeswitcher-hook"
        let plain = LeadLaunch.hooks(.worker, server: "/b/a c/bin/vibeswitcher-mcp", root: "/r", base: "main")
        #expect(Set(plain.keys) == ["PermissionRequest", "PreToolUse"])
        let with = LeadLaunch.hooks(.worker, server: "/b/a c/bin/vibeswitcher-mcp", root: "/r", base: "main", state: hook)
        #expect(Set(with.keys) == Set(HookInstaller.claudeEvents))
        let ours = HookInstaller.command(for: .claude, hookBinary: hook)
        #expect(ours == "'/b/a c/bin/vibeswitcher-hook' claude")
        for event in HookInstaller.claudeEvents {
            let run = NodeSessionHook.commands(in: ["hooks": with], event: event)
            let own = NodeSessionHook.commands(in: ["hooks": plain], event: event)
            #expect(run == own + [ours], "\(event): \(run)")
            #expect(NodeSessionHook.isOurs(run.last ?? "", program: hook))
        }
        // The group is the one the app's install writes: a catch-all matcher on the tool events, none elsewhere.
        let stop = try #require((with["Stop"] as? [[String: Any]])?.first)
        #expect(stop["matcher"] == nil)
        let tool = try #require((with["PreToolUse"] as? [[String: Any]])?.last)
        #expect(tool["matcher"] as? String == "*")
        // And it is a settings object the vault's check of a role's `--settings` takes.
        let text = String(decoding: try JSONSerialization.data(withJSONObject: ["hooks": with]), as: UTF8.self)
        #expect(RoleLaunchCheck.settingsRefusal(.text(text), role: .worker, model: nil) == nil)
    }
}
