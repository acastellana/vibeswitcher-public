import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// What the node has to work with, as the Network page shows it (`NodeTools`, 2026-11-29): each agent found from the
/// link a start resolves, Claude Code's version from its native install's folder, git as the engine runs it; nothing
/// run, and what isn't known left out.
@Suite struct NodeToolsTests {
    private let scratch = Scratch()

    @Test func claudesVersionIsItsVersionsFolderAndNothingElse() {
        #expect(NodeTools.claudeVersion(path: "/home/u/.local/share/claude/versions/2.1.328") == "2.1.328")
        #expect(NodeTools.claudeVersion(path: "/home/u/.local/share/claude/versions/2.1.0-beta.3") == "2.1.0-beta.3")
        // Not the native install's shape: not known.
        #expect(NodeTools.claudeVersion(path: "/usr/local/lib/node_modules/@anthropic-ai/claude-code/cli.js") == nil)
        #expect(NodeTools.claudeVersion(path: "/opt/claude/versions/latest") == nil)
        // What a folder name could carry is kept out: no control, no space, nothing long.
        #expect(NodeTools.claudeVersion(path: "/x/claude/versions/2.1\u{1b}[31m") == nil)
        #expect(NodeTools.claudeVersion(path: "/x/claude/versions/2.1 rc") == nil)
        #expect(NodeTools.claudeVersion(path: "/x/claude/versions/" + "1" + String(repeating: ".1", count: 20)) == nil)
    }

    @Test func theValueSaysWhatWasFoundAndLeavesOutWhatIsntKnown() throws {
        let tools = NodeTools.value(claude: "/h/.local/share/claude/versions/2.1.328", codex: nil, git: "/usr/bin/git")
        #expect(tools.agents.map(\.agent) == ["claude", "codex"])
        #expect(tools.agents[0] == .init(agent: "claude", found: true, version: "2.1.328"))
        #expect(tools.agents[1] == .init(agent: "codex", found: false, version: nil))
        #expect(tools.git)
        let value = NodeWire.Value(wire: tools)
        #expect(WireSchema.check(value, as: "node.tools", strict: true) == nil)
        // Codex's version isn't sent: the page says it isn't known.
        #expect(value["agents"]?.array?[1].object?.keys.contains("version") == false)
        #expect(NodeTools.value(claude: nil, codex: nil, git: nil).git == false)
    }

    /// From real links on disk: a native install's link resolved to its version, a Codex link to nothing, a git that
    /// isn't there. Nothing is run (the "programs" would fail if they were).
    @Test func theNodesToolsComeFromTheLinksAStartResolves() throws {
        let root = scratch.url("node-tools")
        let versions = root.appendingPathComponent("share/claude/versions")
        try FileManager.default.createDirectory(at: versions, withIntermediateDirectories: true)
        try writeClosedOnExec("#!/bin/sh\nexit 3\n", to: versions.appendingPathComponent("2.1.328"))
        let claudeLink = root.appendingPathComponent("claude").path
        try FileManager.default.createSymbolicLink(atPath: claudeLink, withDestinationPath: versions.appendingPathComponent("2.1.328").path)
        let tools = NodeTools.current(claudeLink: claudeLink, codexLink: root.appendingPathComponent("codex").path, git: Platform.Tools.absentGit)
        #expect(tools.agents[0] == .init(agent: "claude", found: true, version: "2.1.328"))
        #expect(tools.agents[1] == .init(agent: "codex", found: false, version: nil))
        #expect(!tools.git)
        // git is there when the engine's git names a runnable file.
        let git = root.appendingPathComponent("git")
        try writeClosedOnExec("#!/bin/sh\nexit 3\n", to: git)
        #expect(NodeTools.current(claudeLink: claudeLink, codexLink: claudeLink, git: git.path).git)
    }
}
