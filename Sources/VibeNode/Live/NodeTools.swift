import Foundation
import VibeCore

/// What the node has to work with, as the Network page shows it (2026-11-29: "what I can do"): whether Claude Code
/// and Codex are there, Claude Code's version when its install says it, and whether git is. The `node` value's `tools`.
///
/// Nothing is run and no PATH is searched: each agent from the link the node starts it by (`NodePreflight.claudeLink`,
/// `codexLink`), resolved as a start resolves it (`NodePreflight.resolve`: realpath and a stat); git as the engine
/// runs it (`Platform.Tools.git`, `absentGit` when no root-owned folder holds one). Claude Code's native install keeps
/// each version in a folder of its own (`…/claude/versions/2.1.328`, `VersionedClaude`): the version is that folder's
/// name when it reads as one, else not known (nil). Codex's version, and whether either agent is signed in, aren't
/// known here (the page says so; Claude's account is `usage`'s).
public enum NodeTools {
    /// The agents a node starts sessions with, in the order the page lists them.
    public static let agents = ["claude", "codex"]
    /// The longest version sent, in characters.
    public static let versionLimit = 32

    /// The value for what was found: each agent's resolved path (nil: not there) and the git the engine runs.
    public static func value(claude: String?, codex: String?, git: String?) -> WireKinds.Status.Tools {
        WireKinds.Status.Tools(agents: [
            .init(agent: "claude", found: claude != nil, version: claude.flatMap(claudeVersion(path:))),
            .init(agent: "codex", found: codex != nil, version: nil),
        ], git: git != nil)
    }

    /// The node's tools now: `claudeLink` and `codexLink` resolved, `git` taken when it names a runnable file.
    public static func current(claudeLink: String, codexLink: String, git: String) -> WireKinds.Status.Tools {
        let runnable = git != Platform.Tools.absentGit && NodePreflight.isExecutableFile(git)
        return value(claude: NodePreflight.resolve(claudeLink).path, codex: NodePreflight.resolve(codexLink, name: "codex", what: "Codex's").path,
                     git: runnable ? git : nil)
    }

    /// The version a resolved Claude Code path names: the last part of `…/claude/versions/<version>`, when it starts
    /// with a digit and holds only letters, digits, dots, `+` and `-`, at most `versionLimit` characters; else nil.
    public static func claudeVersion(path: String) -> String? {
        guard VersionedClaude.isBinary(path), let last = path.split(separator: "/").last else { return nil }
        let version = String(last)
        guard version.count <= versionLimit, version.first?.isNumber == true,
              version.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".+-".contains($0)) }) else { return nil }
        return version
    }
}
