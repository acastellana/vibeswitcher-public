import Foundation
import Testing
@testable import VibeCore

/// The retire-v1 runbook's symptom: every role's Bash guard refused the node's own installed command line by its path
/// (`RefusedGit.devApp`: only /Applications bundles were the installed app), so no node lead or worker could run
/// `vibeswitcher status` or `settings` itself. Now the pinned build's command line, by its resolved real path in the
/// node's builds folder, runs the reads the node doesn't voice-gate (`RefusedGit.NodeCLI.reads`), and every other way
/// of reaching a `vibeswitcher` binary by its path is refused as before. Each way a role could name the binary has a
/// case here, each refused one the allowed fixture with one thing changed. Nothing here runs a program: the files are
/// plain text, their "code" (`cdhash`) their bytes, and the lines are only read.
struct RefusedNodeCLITests {
    let temp = Scratch()
    typealias NodeCLI = RefusedGit.NodeCLI

    static let pinnedCommit = String(repeating: "a", count: 40)
    static let otherPinned = String(repeating: "b", count: 40)
    static let unpinned = String(repeating: "c", count: 40)
    static let wrongCode = String(repeating: "d", count: 40)

    /// A scratch account: its home, the builds folder with a pinned build (`current` naming it), a second pinned build,
    /// one not pinned, one pinned whose file isn't its code, and a folder outside the builds.
    struct Fixture {
        let home: String
        let builds: String
        let outside: String
        let node: NodeCLI

        /// `current`: the build folder `current` names (a link, as the installs make it).
        init(_ temp: Scratch, current: String = RefusedNodeCLITests.pinnedCommit) throws {
            let manager = FileManager.default
            let made = temp.url("nodecli")
            try manager.createDirectory(at: made, withIntermediateDirectories: true)
            let root = made.resolvingSymlinksInPath().path
            home = root + "/home"
            builds = home + "/.vibeswitcher/v2/builds"
            outside = root + "/outside"
            try manager.createDirectory(atPath: outside, withIntermediateDirectories: true)
            for commit in [RefusedNodeCLITests.pinnedCommit, RefusedNodeCLITests.otherPinned, RefusedNodeCLITests.unpinned, RefusedNodeCLITests.wrongCode] {
                try manager.createDirectory(atPath: builds + "/\(commit)/bin", withIntermediateDirectories: true)
                // The build's "code": its commit, except the one whose file isn't what its pin says.
                let code = commit == RefusedNodeCLITests.wrongCode ? "something else" : commit
                try Data(code.utf8).write(to: URL(fileURLWithPath: builds + "/\(commit)/bin/vibeswitcher"))
            }
            try manager.createSymbolicLink(atPath: builds + "/current", withDestinationPath: current)
            try Data(RefusedNodeCLITests.pinnedCommit.utf8).write(to: URL(fileURLWithPath: outside + "/vibeswitcher"))
            let pins = [RefusedNodeCLITests.pinnedCommit, RefusedNodeCLITests.otherPinned, RefusedNodeCLITests.wrongCode].enumerated().map { index, commit in
                NodePins.Build(commit: commit, host: Data(repeating: UInt8(index), count: 20), server: Data(repeating: UInt8(index + 10), count: 20),
                               cli: Data(commit.utf8))
            }
            node = NodeCLI(home: home, resolve: NodeCLI.live.resolve, pinned: { pins }, cdhash: { path in
                guard (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType == .typeRegular else { return nil }
                return FileManager.default.contents(atPath: path)
            })
        }

        var current: String { builds + "/current/bin/vibeswitcher" }
        var pinned: String { builds + "/\(RefusedNodeCLITests.pinnedCommit)/bin/vibeswitcher" }

        func refusal(_ line: String) -> RefusedGit.Refusal? { RefusedGit.refusal(in: line, node: node) }
    }

    /// Each read's forms, after the program.
    static let reads = [
        "status", "status --json", "status --long", "status --long --json", "status --health", "status --health --json",
        "status --probe", "status --probe --json", "settings", "settings --json", "settings /Users/x/dev/p",
        "settings /Users/x/dev/p --find 'guard rail' --json", "settings --find model", "logs", "logs --lines 50",
        "logs --sessions --lines 200", "questions", "questions --all --json", "questions /Users/x/dev/p --wait", "board",
        "board /Users/x/dev/p --json", "stats", "stats today", "stats month --json", "doctor", "nodes build-commit",
        "nodes helper-digest",
    ]

    /// What the node voice-gates or changes, and what this list doesn't name: refused by the installed path too.
    static let gatedOrUnknown = [
        "approve", "approve --only config", "config held", "config held /Users/x/dev/p", "config accept ABCD", "config startup",
        "lead /Users/x/dev/p", "lead --end /Users/x/dev/p", "set model opus", "set /Users/x/dev/p model opus", "switch " + pinnedCommit,
        "rollback", "update", "stop", "start", "start --at-login", "status --ack", "status --check-updates", "status --check-updates --json",
        "nodes show", "nodes reload", "nodes pin --add x", "nodes setup-line", "answer ABCD yes", "hold ABCD", "tell /x hi", "push /x",
        "decline-push /x", "send s1 hi", "reply s1 1", "new /x", "end s1", "rename s1 n", "pause s1", "resume s1", "reopen all",
        "close-shells", "new-project p", "mail", "brief", "prompt-audit /x off", "plugin list", "plugin on x", "base show /x",
        "base accept ABCD", "hooks install", "web", "web --revoke", "serve-setup", "presets", "preset add x", "errands", "errand x",
        "shows", "wire-vectors", "kinds-doc", "agent-plist", "install-record", "help", "--help", "frobnicate",
        // Not one of the closed forms: an unknown option, an operand too many, an option twice, a value missing or an option.
        "", "status --bogus", "status extra", "status --json --json", "settings /a /b", "settings --find", "settings --find --json",
        "logs --lines", "logs /x", "questions /a /b", "stats today week", "doctor x", "nodes", "nodes build-commit x", "status -- --ack",
        "status --ack --json", "Status", "STATUS", "status\u{301}",
    ]

    // MARK: the symptom, and what runs

    /// The symptom (red before the rule): the installed build's path with `status`.
    @Test func theInstalledNodeCommandLineReadsItsStatus() throws {
        let fixture = try Fixture(temp)
        #expect(fixture.refusal(fixture.current + " status") == nil)
    }

    @Test func eachReadRunsByTheInstalledPathCurrentOrItsCommit() throws {
        let fixture = try Fixture(temp)
        for program in [fixture.current, fixture.pinned, "'\(fixture.current)'", "\"\(fixture.pinned)\""] {
            for read in Self.reads {
                let line = program + " " + read
                #expect(fixture.refusal(line) == nil, "\(line)")
                // Its output redirected, as a role keeps it, is the same one command.
                #expect(fixture.refusal(line + " 2>&1") == nil, "\(line) 2>&1")
            }
        }
        // Another pinned build (a rollback's), by its folder.
        #expect(fixture.refusal(fixture.builds + "/\(Self.otherPinned)/bin/vibeswitcher status") == nil)
    }

    /// Each role's whole `PreToolUse` hook, with the scratch account's command line: the reads say nothing (the call
    /// goes on, under the role's auto mode), the rest are denied.
    @Test func everyRolesHookLetsTheReadsThroughAndDeniesTheRest() throws {
        let fixture = try Fixture(temp)
        for role in RefusedDevAppTests.roles {
            let roleGuard = try RefusedGitSpellingsTests.Guard(role, temp: temp)
            let options = try #require(roleGuard.hook("PreToolUse"))
            func denied(_ line: String) throws -> Bool {
                let event: [String: Any] = ["hook_event_name": "PreToolUse", "tool_name": "Bash", "tool_input": ["command": line], "cwd": roleGuard.root]
                guard let answer = ReadOnlyCommand.hookAnswer(try JSONSerialization.data(withJSONObject: event), root: options.root, writes: options.writes,
                                                              base: options.base, records: options.records, node: fixture.node) else { return false }
                let object = try #require(try JSONSerialization.jsonObject(with: answer) as? [String: Any])
                return (object["hookSpecificOutput"] as? [String: Any])?["permissionDecision"] as? String == "deny"
            }
            for read in ["status", "settings", "settings --json", "logs --lines 20", "board --json"] {
                #expect(try !denied(fixture.current + " " + read), "\(role): \(read)")
                // No deny rule names the builds folder's path either.
                #expect(!LeadGuardRailsTests.denied(fixture.current + " " + read, by: roleGuard.deny), "\(role) rules: \(read)")
            }
            for gated in ["config held", "approve", "set model opus", "status --ack", "stop"] {
                #expect(try denied(fixture.current + " " + gated), "\(role): \(gated)")
            }
            #expect(try denied(".build/debug/vibeswitcher status"), "\(role): a dev copy")
        }
    }

    /// The retire-v1 runbook's node reads in "For the lead" (docs/process/v2-retire-v1.md, now shell cards), as direct
    /// lines: the home written out, a comment after. Its `"$HOME/…"` form stays refused (a variable).
    @Test func theRunbooksNodeReadsRunDirectlyWithTheHomeWrittenOut() throws {
        let fixture = try Fixture(temp)
        for read in ["status   # the node runs: build <that commit>", "settings --find keep_awake   # onPower (or always)",
                     "settings --find node_heavy_slots   # 1.4: the app's value", "status --long   # the project's lead runs on the node",
                     "status   # while its team works: keep awake: holding for <project>"] {
            #expect(fixture.refusal(fixture.current + " " + read) == nil, "\(read)")
            #expect(fixture.refusal("\"$HOME/.vibeswitcher/v2/builds/current/bin/vibeswitcher\" " + read) != nil, "\(read)")
        }
    }

    // MARK: what stays refused, one change each from what runs

    @Test func everyVoiceGatedChangingOrUnknownSubcommandIsRefused() throws {
        let fixture = try Fixture(temp)
        for words in Self.gatedOrUnknown {
            let line = fixture.current + (words.isEmpty ? "" : " " + words)
            #expect(fixture.refusal(line) == .devApp(fixture.current), "\(line)")
        }
    }

    @Test func aDevCopyOrACopyInAWorktreeIsRefused() throws {
        let fixture = try Fixture(temp)
        let worktree = fixture.home + "/dev/vibeswitcher/.vibeswitcher/worktrees/t"
        try FileManager.default.createDirectory(atPath: worktree + "/.build/debug", withIntermediateDirectories: true)
        // Byte for byte the pinned build's, so its "code" is the pin's: refused by where it is.
        try FileManager.default.copyItem(atPath: fixture.pinned, toPath: worktree + "/vibeswitcher")
        try FileManager.default.copyItem(atPath: fixture.pinned, toPath: worktree + "/.build/debug/vibeswitcher")
        // A link to the installed one from outside the builds folder: refused by what is written.
        try FileManager.default.createDirectory(atPath: worktree + "/linked", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: worktree + "/linked/vibeswitcher", withDestinationPath: fixture.pinned)
        for program in [".build/debug/vibeswitcher", "./.build/release/VibeSwitcher", worktree + "/.build/debug/vibeswitcher",
                        worktree + "/vibeswitcher", worktree + "/linked/vibeswitcher", fixture.outside + "/vibeswitcher", "./vibeswitcher",
                        "../.build/debug/vibeswitcher"] {
            #expect(fixture.refusal(program + " status") != nil, "\(program)")
        }
    }

    @Test func aLinkInTheBuildsFolderThatLeavesItIsRefused() throws {
        let fixture = try Fixture(temp)
        let manager = FileManager.default
        // A pinned build's program that is a link out of the folder (to a file whose bytes are the pin's).
        let linkedBuild = String(repeating: "e", count: 40)
        try manager.createDirectory(atPath: fixture.builds + "/\(linkedBuild)/bin", withIntermediateDirectories: true)
        try manager.createSymbolicLink(atPath: fixture.builds + "/\(linkedBuild)/bin/vibeswitcher", withDestinationPath: fixture.outside + "/vibeswitcher")
        // A whole build folder that is a link out.
        let linkedFolder = String(repeating: "f", count: 40)
        try manager.createDirectory(atPath: fixture.outside + "/\(linkedFolder)/bin", withIntermediateDirectories: true)
        try Data(Self.pinnedCommit.utf8).write(to: URL(fileURLWithPath: fixture.outside + "/\(linkedFolder)/bin/vibeswitcher"))
        try manager.createSymbolicLink(atPath: fixture.builds + "/\(linkedFolder)", withDestinationPath: fixture.outside + "/\(linkedFolder)")
        let pins = (try #require(fixture.node.pinned())) + [linkedBuild, linkedFolder].enumerated().map { index, commit in
            NodePins.Build(commit: commit, host: Data(repeating: UInt8(40 + index), count: 20), server: Data(repeating: UInt8(50 + index), count: 20),
                           cli: Data(Self.pinnedCommit.utf8))
        }
        var node = fixture.node
        node.pinned = { pins }
        for commit in [linkedBuild, linkedFolder] {
            let line = fixture.builds + "/\(commit)/bin/vibeswitcher status"
            #expect(RefusedGit.refusal(in: line, node: node) != nil, "\(commit)")
        }
        // `current` itself a link out of the folder, to a build folder of a pinned commit's name.
        let away = try Fixture(temp, current: fixture.outside + "/\(linkedFolder)")
        var awayNode = away.node
        awayNode.pinned = { pins }
        #expect(RefusedGit.refusal(in: away.current + " status", node: awayNode) != nil)
    }

    @Test func currentNamingABuildNotPinnedOrNotABuildIsRefused() throws {
        for current in [Self.unpinned, Self.wrongCode, "latest", "../builds"] {
            let fixture = try Fixture(temp, current: current)
            #expect(fixture.refusal(fixture.current + " status") != nil, "current → \(current)")
        }
        let fixture = try Fixture(temp)
        // By their own folders: not pinned; pinned, but the file isn't the pin's code; not a build's name.
        try FileManager.default.createDirectory(atPath: fixture.builds + "/latest/bin", withIntermediateDirectories: true)
        try Data(Self.pinnedCommit.utf8).write(to: URL(fileURLWithPath: fixture.builds + "/latest/bin/vibeswitcher"))
        for folder in [Self.unpinned, Self.wrongCode, "latest", Self.pinnedCommit.uppercased()] {
            #expect(fixture.refusal(fixture.builds + "/\(folder)/bin/vibeswitcher status") != nil, "\(folder)")
        }
        // No record (Linux, or a refused one), or no code read: nothing is the installed command line.
        var node = fixture.node
        node.pinned = { nil }
        #expect(RefusedGit.refusal(in: fixture.current + " status", node: node) != nil)
        node = fixture.node
        node.cdhash = { _ in nil }
        #expect(RefusedGit.refusal(in: fixture.current + " status", node: node) != nil)
        node = fixture.node
        node.home = nil
        #expect(RefusedGit.refusal(in: fixture.current + " status", node: node) != nil)
        #expect(RefusedGit.refusal(in: fixture.current + " status", node: .none) != nil)
    }

    @Test func aPathWithDotsAVariableOrAPatternIsRefused() throws {
        let fixture = try Fixture(temp)
        let tail = "/.vibeswitcher/v2/builds/current/bin/vibeswitcher"
        for program in [
            fixture.builds + "/current/bin/../bin/vibeswitcher", fixture.builds + "/current/./bin/vibeswitcher",
            fixture.builds + "//current/bin/vibeswitcher", fixture.builds + "/x/../current/bin/vibeswitcher",
            fixture.home + "/./.vibeswitcher/v2/builds/current/bin/vibeswitcher", fixture.builds + "/current/bin//vibeswitcher",
            "\"$HOME\(tail)\"", "$HOME\(tail)", "${HOME}\(tail)", "\"$(echo \(fixture.home))\(tail)\"", "~\(tail)", "\"~\(tail)\"",
            "'~\(tail)'", fixture.builds + "/*/bin/vibeswitcher", fixture.builds + "/curren?/bin/vibeswitcher",
            fixture.builds + "/{current,x}/bin/vibeswitcher", fixture.builds + "/current/bin/vibeswitche[r]",
            // Case: this Mac's disk finds the same file, but it isn't the name written by the install.
            fixture.builds + "/current/bin/VibeSwitcher", fixture.builds + "/current/bin/VIBESWITCHER",
            fixture.builds + "/current/BIN/vibeswitcher", fixture.home + "/.VibeSwitcher/v2/builds/current/bin/vibeswitcher",
            // Relative to a folder the line or the session moves.
            ".vibeswitcher/v2/builds/current/bin/vibeswitcher", "./current/bin/vibeswitcher", "current/bin/vibeswitcher",
        ] {
            #expect(fixture.refusal(program + " status") != nil, "\(program)")
        }
        // An argument the shell makes.
        for arguments in ["status $FLAG", "settings \"$DIR\"", "settings *", "status --{json,ack}", "settings $(pwd)", "board ~/dev/p", "settings --find ~x", "board \"~/dev/p\""] {
            #expect(fixture.refusal(fixture.current + " " + arguments) != nil, "\(arguments)")
        }
    }

    @Test func theBinaryNamedThroughAWrapperOrBesideAnotherCommandIsRefused() throws {
        let fixture = try Fixture(temp)
        let program = fixture.current
        for line in [
            "env \(program) status", "/usr/bin/env \(program) status", "env -i \(program) status", "env FOO=1 \(program) status",
            "command \(program) status", "exec \(program) status", "nohup \(program) status", "nice \(program) status",
            "time \(program) status", "sudo \(program) status", "xcrun \(program) status", "vs-heavy \(program) status",
            "caffeinate -i \(program) status", "noglob \(program) status", "FOO=1 \(program) status", "HOME=/x \(program) status",
            "echo status | xargs \(program)", "echo x | xargs -I{} \(program) status", "find . -exec \(program) status \\;",
            "if [[ -n x ]] \(program) status", "! \(program) status", "if \(program) status; then :; fi",
            // Not the line's one command: another before it, after it, beside it in a pipe, around it or inside it.
            "\(program) status | head -5", "cd /x && \(program) status", "\(program) status; true", "true; \(program) status",
            "\(program) status && \(program) settings", "cp /x \(program); \(program) status", "echo $(\(program) status)",
            "\(program) status & sleep 1", "\(program) status\ntrue", "(\(program) status; true)", "{ \(program) status; true; }",
            // A command of redirections alone beside it (zsh runs `cat` for one: it would copy over the checked file).
            "</x/evil >\(program); \(program) status", "</x/evil >\(program)\n\(program) status", ">\(program) <<<x; \(program) status",
            "\(program) status; >\(program)", "&>\(program); \(program) status", "\(program) status & >x",
        ] {
            #expect(fixture.refusal(line) != nil, "\(line)")
        }
        // Text handed to another shell is read only for naming git or security (`RefusedGit.handed`), as before: a gap
        // this rule neither opens nor closes, said in its report.
    }

    /// The ways to reach the binary this name-keyed guard never read, before this rule or after: text handed to
    /// another shell (read only for naming git or security), a script file a shell runs, and a copy or a hard link under
    /// another name. This rule changes none of them: each line's answer is the same with the node's check as without.
    /// (What the node voice-gates stays refused there by the node, as `config held` is from a session: status 77.)
    @Test func theWaysTheGuardNeverReadAreUnchangedByThisRule() throws {
        let fixture = try Fixture(temp)
        let worktree = fixture.home + "/dev/p"
        try FileManager.default.createDirectory(atPath: worktree, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: fixture.pinned, toPath: worktree + "/vs")
        try FileManager.default.linkItem(atPath: fixture.pinned, toPath: worktree + "/vs-hard")
        let program = fixture.current
        for line in [
            "sh -c '\(program) config held'", "bash -c \"\(program) status\"", "eval '\(program) approve'", "source ./run.sh",
            "bash ./run.sh", "\(worktree)/vs config held", "\(worktree)/vs-hard status", "./vs approve",
        ] {
            #expect(fixture.refusal(line) == RefusedGit.refusal(in: line, node: .none), "\(line)")
        }
        // A hard link named as the program, outside the builds folder: refused by what is written.
        try FileManager.default.createDirectory(atPath: worktree + "/bin", withIntermediateDirectories: true)
        try FileManager.default.linkItem(atPath: fixture.pinned, toPath: worktree + "/bin/vibeswitcher")
        #expect(fixture.refusal(worktree + "/bin/vibeswitcher status") != nil)
    }

    // MARK: what is as before

    /// The bare name, which the shell finds on PATH: never read by this guard, before this rule or after (v1's
    /// `RefusedDevAppTests.harmless`); gated subcommands then rest on the node's own voice rule. On a Linux node, where
    /// this rule's path form is refused (no pins record, no cdhash), it is the only form the guard lets through, but the
    /// node's sessions have no build's `bin` on their PATH (`NodeUnit.path`, `HostImages.sessionEnvironment`): a gap
    /// this change leaves as it was.
    @Test func theBareNameIsAsBeforeOnEveryNode() throws {
        let fixture = try Fixture(temp)
        for node in [NodeCLI.none, fixture.node] {
            for words in ["status", "settings --json", "config held", "approve"] {
                #expect(RefusedGit.refusal(in: "vibeswitcher " + words, node: node) == nil, "\(words)")
            }
        }
        #if os(Linux)
        // This account's own check, on Linux: no record, no code read, so the path form is refused there.
        #expect(NodeCLI.live.pinned() == nil)
        #expect(NodeCLI.live.cdhash("/bin/sh") == nil)
        #endif
    }

    /// v1's installed app, by its bundle's path: as before, whatever the node's check says.
    @Test func theAppsBundleIsAsBefore() throws {
        let fixture = try Fixture(temp)
        for node in [NodeCLI.none, fixture.node] {
            #expect(RefusedGit.refusal(in: "/Applications/VibeSwitcher.app/Contents/MacOS/VibeSwitcher --dump", node: node) == nil)
            #expect(RefusedGit.refusal(in: ".build/debug/vibeswitcher wire-vectors", node: node) == .devApp(".build/debug/vibeswitcher"))
        }
    }

    @Test func theRefusalSaysHowTheNodesReadsRun() throws {
        let fixture = try Fixture(temp)
        let refusal = try #require(fixture.refusal(fixture.current + " config held"))
        for words in ["~/.vibeswitcher/v2/builds", "full path", "alone on its line", "status", "settings", "Linux"] {
            #expect(refusal.reason.contains(words), "\(words): \(refusal.reason)")
        }
    }

    /// The table: closed forms, no subcommand twice, the builds folder's names as the node's (VibeNodeTests checks
    /// them against `NodeFolders` and the kinds against `KindSpec`).
    @Test func theReadsTableIsClosed() {
        #expect(Set(NodeCLI.reads.map(\.command)).count == NodeCLI.reads.count)
        #expect(NodeCLI.read(["status", "--ack"]) == nil)
        #expect(NodeCLI.read(["status", "--json"])?.kinds == ["status"])
        #expect(NodeCLI.read(["logs", "--lines", "5"])?.kinds == [])
        for read in NodeCLI.reads {
            #expect(read.flags.isDisjoint(with: read.valued))
            #expect((read.flags.union(read.valued)).allSatisfy { $0.hasPrefix("--") })
            #expect(NodeCLI.read(read.command) == read)
        }
    }
}
