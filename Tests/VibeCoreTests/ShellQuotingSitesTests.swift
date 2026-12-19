import Foundation
import Testing
@testable import VibeCore

/// Each of main's shell quoting sites, through its own API, given every text of the shared vectors
/// (Tests/Fixtures/shell-words.json: `'` + a combining mark, `$(…)`, `;`, a newline, a control, a bidirectional override,
/// a leading dash, a Prepend letter glued to `;`): the command it builds, as sh, bash and zsh read it back, names exactly
/// that text, and nothing in it runs. Before 2026-11-30 each built its word with a string replace of `'`, which a `'`
/// before a combining mark slips past (one grapheme), closing the word: `x'\u{301}$(touch ran)'\u{301}` ran `touch`.
struct ShellQuotingSitesTests {
    private let scratch = Scratch()

    private func readBack(_ words: String, shells: [String] = ShellWordTests.quoteShells) throws -> [(shell: String, arguments: [String], ran: Bool)] {
        try shells.map { shell in
            let (arguments, ran) = try ShellWordTests.readBack(words, shell: shell, in: scratch)
            return (shell, arguments, ran)
        }
    }

    private func expectReadBack(_ words: String, as expected: [String], shells: [String] = ShellWordTests.quoteShells,
                                sourceLocation: SourceLocation = #_sourceLocation) throws {
        for (shell, arguments, ran) in try readBack(words, shells: shells) {
            #expect(arguments == expected, "\(shell): \(words) → \(arguments)", sourceLocation: sourceLocation)
            #expect(!ran, "\(shell): \(words) ran something", sourceLocation: sourceLocation)
        }
    }

    /// The vector texts that can be one folder's name.
    private var names: [String] { ShellWordTests.texts.filter { !$0.isEmpty && !$0.contains("/") && $0.utf8.count < 200 } }

    // MARK: Executed by VibeSwitcher

    /// Every session's `cd <folder> && …`, its env values, its `exec <shell>`, the lead's hook commands: one word each.
    @Test func recentProjectsShellQuote() throws {
        for text in ShellWordTests.texts {
            try expectReadBack(RecentProjects.shellQuote(text), as: [text], shells: ShellWordTests.posixShells)
        }
        #expect(RecentProjects.shellQuote("/Users/a/Client Work") == "'/Users/a/Client Work'", "as it always was")
        #expect(RecentProjects.shellQuote("/Users/a/plain") == "'/Users/a/plain'", "plain too: callers match it")
        #expect(RecentProjects.shellQuote("it's") == #"'it'\''s'"#)
    }

    /// A session opened in a folder of that name: the line its shell runs goes there and runs only what was asked.
    @Test func aSessionsCdLineGoesToTheFolderAndRunsNothingElse() throws {
        for name in names {
            let folder = scratch.url("cd").appendingPathComponent(name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for shell in ShellWordTests.posixShells {
                let marker = scratch.url("pwd")
                let line = RecentProjects.shellCommand(cd: folder.path, run: "pwd > \(RecentProjects.shellQuote(marker.path))")
                let ran = try run(line, shell: shell)
                #expect(!ran, "\(shell): \(line.debugDescription) ran something")
                let pwd = (try? String(contentsOf: marker, encoding: .utf8)) ?? ""
                #expect(pwd.hasSuffix("/" + name + "\n"), "\(shell): \(line.debugDescription) → \(pwd.debugDescription)")
            }
        }
    }

    /// A Run button's script: `<shell> '<file>'; rm -f '<file>'`, the file under a folder of that name.
    @Test func runnableCommandsScript() throws {
        for name in names {
            let folder = scratch.url("blocks").appendingPathComponent(name)
            for shell in ["sh", "bash", "zsh"] where FileManager.default.isExecutableFile(atPath: "/bin/" + shell) {
                let marker = scratch.url("script-ran")
                let script = RunnableCommand.Script(text: "echo ok > \(RecentProjects.shellQuote(marker.path))\n", shell: shell, folder: folder)
                try script.write()
                let ran = try run(script.command, shell: Platform.Tools.loginShell)
                #expect(!ran, "\(script.command.debugDescription) ran something")
                #expect((try? String(contentsOf: marker, encoding: .utf8)) == "ok\n", "\(script.command.debugDescription) ran the script")
                #expect(!FileManager.default.fileExists(atPath: script.file.path), "\(script.command.debugDescription) removed it")
            }
        }
    }

    /// The hook command written into Claude's and Codex's settings: `<binary> <agent>`, the binary one word; and
    /// read back as ours (not installed twice).
    @Test func hookInstallersCommand() throws {
        for text in ShellWordTests.texts {
            let binary = "/x/" + text + "/vibeswitcher-hook"
            let command = HookInstaller.command(for: .claude, hookBinary: binary)
            try expectReadBack(command, as: [binary, "claude"], shells: ShellWordTests.posixShells)
            let ours = HookInstaller.ourHandler(["type": "command", "command": command])
            #expect(ours?.binary == binary && ours?.current == true, "\(command.debugDescription) is ours")
        }
        #expect(HookInstaller.command(for: .codex, hookBinary: "/Users/a/.vibeswitcher/bin/vibeswitcher-hook")
                == "/Users/a/.vibeswitcher/bin/vibeswitcher-hook codex", "a plain path as it always was (Codex's trust)")
        #expect(HookInstaller.command(for: .claude, hookBinary: "/Users/a b/vibeswitcher-hook") == "'/Users/a b/vibeswitcher-hook' claude")
    }

    /// An accepted git hook's shim (`#!/bin/sh`): what it execs is the branch-code wrapper and the hook, word for word.
    @Test func gitGuardsShim() throws {
        for text in ShellWordTests.texts {
            let hook = "/x/" + text + "/pre-commit"
            let shim = GitGuard.shim(running: hook)
            // By the markers around them, not by line: a hook path may hold a newline (inside its quotes).
            let perlStart = try #require(shim.range(of: "\nif [ -x /usr/bin/perl ]; then exec /usr/bin/perl -e "))
            let execStart = try #require(shim.range(of: "\nexec ", options: .backwards))
            #expect(shim.hasSuffix("\n"))
            let command = String(shim[execStart.upperBound...].dropLast())
            let perl = String(shim[perlStart.upperBound..<execStart.lowerBound])
            #expect(perl.hasSuffix(" " + command + "; fi"), "the perl line runs the same command")
            try expectReadBack(command, as: BranchCode.wrapper + [hook], shells: ShellWordTests.posixShells)
            // The perl line's script is one word too.
            let script = String(String.UnicodeScalarView(perl.unicodeScalars.dropLast((" " + command + "; fi").unicodeScalars.count)))
            let read = try readBack(script, shells: ["/bin/sh"])
            #expect(read.first?.arguments.count == 1 && read.first?.arguments.first?.hasPrefix("use POSIX") == true, "\(script)")
        }
    }

    /// The signing keychain's path in Install & Restart's command (only the word: the command is never run here).
    @Test func appUpdatesShellWord() throws {
        for text in ShellWordTests.texts {
            try expectReadBack(AppUpdate.shellWord(text), as: [text], shells: ShellWordTests.posixShells)
        }
        #expect(AppUpdate.shellWord("/Users/a/.vibeswitcher/signing/vibeswitcher.keychain-db") == "/Users/a/.vibeswitcher/signing/vibeswitcher.keychain-db")
        #expect(AppUpdate.shellWord("/Users/a b/k") == "'/Users/a b/k'")
    }

    // MARK: Shown to a reader (the lead, a reviewer) who runs it

    /// A worktree off its branch: the `git add` the lead is told to run for its untracked files (agent-made names).
    @Test func worktreesCommitCommand() throws {
        for text in ShellWordTests.texts {
            try expectReadBack(Worktrees.OffBranch.quoted(text), as: [text])
            let off = Worktrees.OffBranch(path: "/w", branch: "agent/x", on: nil, commit: "1234567890ab",
                                          uncommitted: [.init(path: text, state: "untracked"), .init(path: "b c", state: "untracked")])
            let command = off.commitCommand, head = "`git add ", tail = "`, then `git commit -am \"<what they are>\"`"
            #expect(command.hasPrefix(head + "-- ") && command.hasSuffix(tail), "a leading dash isn't an option: \(command)")
            let operands = String(String.UnicodeScalarView(command.unicodeScalars.dropFirst(head.unicodeScalars.count).dropLast(tail.unicodeScalars.count)))
            try expectReadBack(operands, as: ["--", text, "b c"])
        }
        #expect(Worktrees.OffBranch.quoted("Sources/a-b_c.swift") == "Sources/a-b_c.swift", "a plain path as it is")
    }

    /// A re-audit's diff command over a task's own files (agent-made names).
    @Test func leadPromptsReauditCommand() throws {
        for text in ShellWordTests.texts {
            try expectReadBack(LeadPrompts.Reaudit.quoted(text), as: [text])
            let reaudit = LeadPrompts.Reaudit(round: 2, since: "a1", head: "b2", open: [], known: [], stat: "", diff: nil,
                                              base: "main", scope: .ownFiles([text, "x y"]))
            let prefix = "git diff main...b2 -- "
            #expect(reaudit.command.hasPrefix(prefix))
            try expectReadBack(String(reaudit.command.dropFirst(prefix.count)), as: [text, "x y"])
        }
        #expect(LeadPrompts.Reaudit.quoted("Sources/a+b.swift") == "Sources/a+b.swift", "a plain path as it is")
    }

    /// Runs `line` under `shell` in a scratch folder: whether anything ran (a file `ran` there).
    private func run(_ line: String, shell: String) throws -> Bool {
        let folder = scratch.url("shell-run")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-c", line]
        process.currentDirectoryURL = folder
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": folder.path, "LANG": "en_US.UTF-8"]
        try process.run()
        #expect(waitForEnd(process), "\(shell) ended")
        return FileManager.default.fileExists(atPath: folder.appendingPathComponent("ran").path)
    }
}
