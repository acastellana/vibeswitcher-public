import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// A Linux node's lead and workers run the node's own reads (`RefusedGit.NodeCLI.reads`) themselves through `vs-node`,
/// the entry in the node's `vs-*` folder (`Resources/bin`, last on a session's PATH: `HostImages.sessionEnvironment`):
/// it runs its own build's command line (`<build>/bin/vibeswitcher`, by the entry's own place, never a variable), which
/// checks its words against the guard's table and refuses anything else with the guard's words. The guard reads it by
/// that bare name, alone on its line.
struct NodeReadsEntryTests {
    private let scratch = Scratch()

    /// The entry as the repository ships it (the installers copy every `Resources/bin/vs-*`).
    static let entry = packageFolder.appendingPathComponent("Resources/bin/vs-node")

    /// The lines a role's guard lets through, on a Linux node (`NodeCLI.live`: no record, no code read).
    static let allowed = ["vs-node status", "vs-node status --json", "vs-node board /x", "vs-node settings --find model",
                          "vs-node status > status.txt"]
    /// The lines it refuses: a voice-gated read, a private one, the user's, an unknown subcommand or flag, a second
    /// command on the line (before, after, in a pipe), a wrapper, an assignment, a path, `find -exec`, `xargs`.
    static let refused = ["vs-node status --ack", "vs-node status --check-updates", "vs-node nodes show", "vs-node config held",
                          "vs-node approve", "vs-node status --bogus", "vs-node", "vs-node status; vs-node board /x",
                          "vs-node status && ls", "ls; vs-node status", "vs-node status | head -1", "env vs-node status",
                          "command vs-node status", "exec vs-node status", "timeout 5 vs-node status", "vs-heavy vs-node status",
                          "V=1 vs-node status", "./vs-node status", "/x/Resources/bin/vs-node status",
                          "find . -exec vs-node status \\;", "echo status | xargs vs-node", "\"$V\" status", "vs-node \"$X\"",
                          "VS-NODE status", "vs-node status $(rm -rf x)"]

    // MARK: On a scratch Linux node

    /// A lead's session on a scratch node running an installed build (`current` naming it, its `vs-*` folder on the
    /// session's PATH as the host puts it): `vs-node status` and `vs-node board FOLDER` print what the node's own
    /// command line prints for them; `status --ack`, `nodes show`, `config held` and an unknown subcommand are refused
    /// by the entry itself (77, the guard's words: the command line exits before it reaches the node).
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func aLeadsSessionRunsTheNodesReadsAndNothingElse() async throws {
        let commit = String(repeating: "c", count: 40)
        let builds = scratch.url("builds")
        let build = builds.appendingPathComponent(commit)
        // The installed command line's name (`NodeFolders.installedCLI`), recorded with the products.
        try FileManager.default.createDirectory(at: build.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try copyClosedOnExec(commandLine.path, to: build.appendingPathComponent("bin/vibeswitcher").path)
        try ScratchBuilds.install(commit: commit, into: builds)
        let tools = build.appendingPathComponent("Resources/bin")
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        for name in ["vs-heavy", "vs-node"] where FileManager.default.fileExists(atPath: packageFolder.appendingPathComponent("Resources/bin/" + name).path) {
            try copyClosedOnExec(packageFolder.appendingPathComponent("Resources/bin/" + name).path, to: tools.appendingPathComponent(name).path)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tools.appendingPathComponent(name).path)
        }
        try FileManager.default.createSymbolicLink(atPath: builds.appendingPathComponent("current").path, withDestinationPath: commit)
        let node = try await ScratchNode(scratch, build: build, installRoot: builds)
        defer { node.stop() }
        let plain = node.root.appendingPathComponent("plain-folder")
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)

        // The session: each read's output, error and status, then the PATH it had, then `done`.
        let out = node.root.appendingPathComponent("reads")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let reads: [(name: String, words: String)] = [("status", "status"), ("board", "board \(ShellWord.singleQuoted(plain.path))"),
                                                      ("ack", "status --ack"), ("show", "nodes show"), ("held", "config held"),
                                                      ("unknown", "approve")]
        var lines = ["#!/bin/sh", "out=\(ShellWord.singleQuoted(out.path))"]
        for read in reads {
            lines.append("vs-node \(read.words) > \"$out/\(read.name).out\" 2> \"$out/\(read.name).err\"; echo $? > \"$out/\(read.name).rc\"")
        }
        lines += ["printf '%s\\n' \"$PATH\" > \"$out/path\"", ": > \"$out/done\"", "exec sleep 600", ""]
        let script = node.root.appendingPathComponent("role-reads.sh")
        try ScratchNode.script(lines.joined(separator: "\n"), at: script)
        _ = try await node.spawn(script.path, cwd: plain.path, label: "Lead · plain-folder")
        try #require(await eventually(timeout: 120) { FileManager.default.fileExists(atPath: out.appendingPathComponent("done").path) }, "\(node.said)")
        func read(_ name: String) -> (out: String, err: String, rc: String) {
            func text(_ suffix: String) -> String {
                (try? String(contentsOf: out.appendingPathComponent(name + suffix), encoding: .utf8)) ?? ""
            }
            return (text(".out"), text(".err"), text(".rc").trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let path = (try? String(contentsOf: out.appendingPathComponent("path"), encoding: .utf8)) ?? ""
        // The host's vs-* folder after root's (the node's plugins' folder may follow it).
        let folders = path.trimmingCharacters(in: .newlines).split(separator: ":").map(String.init)
        let onPath = folders.firstIndex(of: builds.path + "/current/Resources/bin")
        #expect(onPath != nil && folders.firstIndex(of: "/usr/bin").map { $0 < onPath ?? 0 } == true, "\(path)")

        // The reads: what the node's own command line prints for them.
        let status = read("status")
        let direct = try await node.run(["status"])
        #expect(status.rc == "0" && direct.status == 0, "\(status)\n\(direct)\n\(path)")
        #expect(!status.out.isEmpty && status.out.split(separator: "\n").first == direct.output.split(separator: "\n").first, "\(status)\n\(direct.output)")
        let board = read("board")
        let directBoard = try await node.run(["board", plain.path])
        // Stdout and the exit status are the direct run's. Stderr is not compared: the direct run ends with its receipt
        // ("Done: board completed."), which the vs-node entry prints none of, on purpose (CLIOutcome.printsReceipt);
        // the entry's stderr holds nothing of the receipt.
        #expect(board.rc == String(directBoard.status) && board.out == directBoard.output, "\(board)\n\(directBoard)")
        #expect(!board.err.contains("Done: ") && !board.err.contains("Failed: ") && !board.err.contains("Needs you: "), "\(board)")
        // Everything else the direct run said on stderr is what the entry said: the direct run's stderr up to its receipt.
        let beforeReceipt = directBoard.errors.split(separator: "\n", omittingEmptySubsequences: false)
            .prefix { line in !["Done: ", "Failed: ", "Needs you: "].contains { line.hasPrefix($0) } }
        #expect(board.err.trimmingCharacters(in: .newlines) == beforeReceipt.joined(separator: "\n").trimmingCharacters(in: .newlines), "\(board)\n\(directBoard)")
        #expect(!board.out.isEmpty, "\(board)")

        // The rest: refused by the entry, with the guard's words.
        for (name, words) in [("ack", "status --ack"), ("show", "nodes show"), ("held", "config held"), ("unknown", "approve")] {
            let refused = read(name)
            #expect(refused.rc == "77" && refused.out.isEmpty, "\(name): \(refused)")
            let said = RefusedGit.NodeCLI.entryRefusal(words.split(separator: " ").map(String.init), linux: true)?.reason
            #expect(said != nil && refused.err == (said ?? "") + "\n", "\(name): \(refused)")
        }
    }

    // MARK: One table

    /// The entry's words are the guard's table (`NodeCLI.reads`, through `NodeCLI.read`), not a copy: every read the
    /// table holds passes both the guard's line and the command line's check, with each of its options; what the table
    /// refuses, both refuse. The entry's script names no read: it hands every word to the command line.
    @Test func theEntryAndTheGuardReadOneTable() throws {
        var node = RefusedGit.NodeCLI.none
        node.entryOn = true
        for read in RefusedGit.NodeCLI.reads {
            var forms = [read.command] + read.flags.sorted().map { read.command + [$0] } + read.valued.sorted().map { read.command + [$0, "x"] }
            if read.operands > 0 { forms.append(read.command + ["/x"]) }
            for words in forms {
                #expect(RefusedGit.NodeCLI.read(words) != nil, "\(words)")
                #expect(RefusedGit.NodeCLI.entryRefusal(words, linux: true) == nil, "\(words)")
                let line = (["vs-node"] + words).joined(separator: " ")
                #expect(RefusedGit.refusal(in: line, rules: LeadLaunch.gitRules(.worker), node: node) == nil, "\(line)")
            }
        }
        for words in [["status", "--ack"], ["status", "--check-updates"], ["nodes", "show"], ["nodes", "reload"], ["config", "held"],
                      ["readers"], ["approve"], ["status", "--json", "--json"], ["settings", "--find"], ["board", "a", "b"], ["board", "~"], []] {
            #expect(RefusedGit.NodeCLI.read(words) == nil, "\(words)")
            #expect(RefusedGit.NodeCLI.entryRefusal(words, linux: true) == .nodeEntry((["vs-node"] + words).joined(separator: " ")), "\(words)")
        }
        // The script: a shell's, whose every line but its comments names no read, and runs the build's own command line.
        let script = try String(contentsOf: Self.entry, encoding: .utf8)
        let code = script.split(separator: "\n").filter { !$0.hasPrefix("#") }.joined(separator: "\n")
        for read in RefusedGit.NodeCLI.reads { #expect(!code.contains(read.command[0]), "\(read.command[0]) in \(code)") }
        #expect(script.hasPrefix("#!/bin/sh\n"))
        #expect(code.contains("exec \"${0%/*}/../../bin/vibeswitcher\" \(RefusedGit.NodeCLI.entryFlag) \"$@\""), "\(code)")
        #expect(!code.contains("PATH") && !code.contains("HOME") && !code.contains("VIBESWITCHER"), "its target is its own place: \(code)")
        // The command line takes the flag first and checks with the same function.
        let main = try String(contentsOf: packageFolder.appendingPathComponent("Sources/vibeswitcher-cli/main.swift"), encoding: .utf8)
        #expect(main.contains("if words.first == RefusedGit.NodeCLI.entryFlag {") && main.contains("RefusedGit.NodeCLI.entryRefusal(words)"))
        #expect(PluginManifest.nodeCommands.contains(RefusedGit.NodeCLI.entry), "a plugin can't name its command vs-node")
    }

    /// On the Mac the entry runs nothing (its record's pinned build is checked only on the path form) and the guard
    /// refuses every `vs-node` line; the refusal says how the reads run there.
    @Test func theMacRunsNoEntry() {
        var off = RefusedGit.NodeCLI.none
        off.entryOn = false
        for line in Self.allowed + Self.refused where line.contains("vs-node") || line.contains("VS-NODE") {
            #expect(RefusedGit.refusal(in: line, rules: LeadLaunch.gitRules(.lead), node: off) != nil, "\(line)")
        }
        let refusal = RefusedGit.NodeCLI.entryRefusal(["status"], linux: false)
        #expect(refusal == .nodeEntry("vs-node status"))
        for words in ["status", "board", "full path", "alone on its line", "<your home>/.vibeswitcher/v2/builds/current/bin/vibeswitcher"] {
            #expect(refusal?.reason.contains(words) == true, "\(words): \(refusal?.reason ?? "")")
        }
    }

    /// The guard's rule, read on any machine with the entry on (Linux's): each allowed line passes, each refused one is
    /// refused, the node's entry by name (a line refused for another reason first keeps that reason).
    @Test func theGuardsRuleWithTheEntryOn() {
        var on = RefusedGit.NodeCLI.none
        on.entryOn = true
        for role in [LeadLaunch.Role.lead, .worker, .verifier] {
            let rules = LeadLaunch.gitRules(role)
            for line in Self.allowed {
                let refusal = RefusedGit.refusal(in: line, rules: rules, node: on)
                #expect(refusal == nil, "\(role): \(line): \(refusal?.reason ?? "")")
            }
            for line in Self.refused {
                #expect(RefusedGit.refusal(in: line, rules: rules, node: on) != nil, "\(role): \(line)")
            }
        }
        #expect(RefusedGit.refusal(in: "vs-node nodes show", node: on) == .nodeEntry("vs-node nodes show"))
        #expect(RefusedGit.refusal(in: "env vs-node status", node: on) == .nodeEntry("vs-node status"))
        #expect(RefusedGit.refusal(in: "vs-node status; ls", node: on) == .nodeEntry("vs-node status"))
    }

    // MARK: The guard

    /// The guard on this account (`NodeCLI.live`), with a lead's and a worker's rules: on Linux it lets `vs-node` run a
    /// read alone on its line by its bare name, and refuses every other form.
    @Test(NodeTraits.linuxOnly) func theGuardLetsTheEntrysReadsThroughAlone() {
        for role in [LeadLaunch.Role.lead, .worker] {
            let rules = LeadLaunch.gitRules(role)
            for line in Self.allowed {
                let refusal = RefusedGit.refusal(in: line, rules: rules)
                #expect(refusal == nil, "\(role): \(line): \(refusal?.reason ?? "")")
            }
            for line in Self.refused {
                #expect(RefusedGit.refusal(in: line, rules: rules) != nil, "\(role): \(line)")
            }
        }
    }
}
