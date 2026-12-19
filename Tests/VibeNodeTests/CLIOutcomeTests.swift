import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode
@testable import vibeswitcher_cli

@Suite struct CLIOutcomeTests {
    private let scratch = Scratch()

    /// Only stderr (where the line goes) gets the fake tty, relayed to this process's stderr. The child has no
    /// controlling terminal and cannot prompt anyone.
    private func invoke(_ words: [String], tty: Bool = false, noColor: Bool = false, program: String = "vibeswitcher",
                        path: String? = nil) async throws -> CommandRun {
        let folder = scratch.url("node")
        var environment = scratchEnvironment(folder)
        environment["NO_COLOR"] = noColor ? "1" : nil
        if let path { environment["PATH"] = path }
        let standIn = folder.appendingPathComponent("vibeswitcher/v2/test")
        try FileManager.default.createDirectory(at: standIn, withIntermediateDirectories: true)
        try Data().write(to: standIn.appendingPathComponent("journal.sock"))
        let script = """
        import os, sys, tty
        if sys.argv[1] == "tty":
            master, slave = os.openpty()
            tty.setraw(slave)
            pid = os.fork()
            if pid == 0:
                os.setsid()
                os.dup2(slave, 2)
                os.execv(sys.argv[2], sys.argv[3:])
            os.close(slave)
            while True:
                try:
                    data = os.read(master, 4096)
                except OSError:
                    break
                if not data:
                    break
                os.write(2, data)
            sys.exit(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]))
        os.setsid()
        os.execv(sys.argv[2], sys.argv[3:])
        """
        return try await run(URL(fileURLWithPath: "/usr/bin/python3"), ["-c", script, tty ? "tty" : "pipe", commandLine.path, program] + words, environment: environment)
    }

    private func check(_ words: [String], status: Int32, word: String, color: Int, next: String? = nil) async throws {
        for (tty, noColor) in [(true, false), (true, true), (false, false)] {
            let ran = try await invoke(words, tty: tty, noColor: noColor)
            #expect(ran.status == status, "\(ran.errors)")
            let lines = ran.errors.split(separator: "\n").map(String.init)
            let prefix = tty && !noColor ? "\u{1b}[\(color)m" : ""
            let matches = lines.filter { $0.hasPrefix(prefix + word + ": ") }
            #expect(matches.count == 1)
            let outcome = try #require(matches.first, "\(ran.errors)")
            #expect(outcome.hasSuffix("\u{1b}[0m") == !prefix.isEmpty)
            #expect((ran.errors + ran.output).contains("\u{1b}") == !prefix.isEmpty)
            if let next {
                #expect(lines.suffix(2) == [outcome, next])
                // The person is at the terminal the command ran in: on a Linux node that is this one.
                #expect(outcome.contains(Platform.Service.manager == .launchd ? "in Terminal.app on this Mac" : "in this terminal"))
            } else {
                #expect(lines.last == outcome)
            }
        }
    }

    @Test func done() async throws {
        try await check(["config", "startup"], status: 0, word: "Done", color: 32)
    }

    @Test func failed() async throws {
        try await check(["base", "accept"], status: 64, word: "Failed", color: 31)
    }

    @Test func needsKeyboard() async throws {
        try await check(["status", "--ack"], status: 77, word: "Needs you", color: 33, next: "vibeswitcher status --ack")
    }

    @Test func aSelectedBuildIsPreservedInTheRetry() async throws {
        let path = "/some build/bin/vibeswitcher"
        let ran = try await invoke(["status", "--ack"], program: path)
        #expect(ran.status == 77)
        #expect(ran.errors.split(separator: "\n").last == "'/some build/bin/vibeswitcher' status --ack")
    }

    @Test func helpEndsWithUsageShownAndNoRedLine() async throws {
        for words in [["--help"], ["start", "--help"]] {
            let ran = try await invoke(words)
            let lines = ran.errors.split(separator: "\n")
            #expect(lines.last == "Done: usage shown.", "\(words): \(ran.errors)")
            #expect(!ran.errors.contains("Failed: "), "\(words): \(ran.errors)")
        }
    }

    /// The help flag asks for help only when it is the one argument after the command; with anything else beside it the
    /// usage is shown because that other part failed, and the receipt says so (exit 64 both ways, unchanged).
    @Test func aHelpFlagBesideAnotherFailureIsStillFailed() async throws {
        for words in [["errand", "foo", "-h"], ["status", "--bogus", "-h"], ["start", "--help", "--bogus"]] {
            let ran = try await invoke(words)
            #expect(ran.status == 64, "\(words): \(ran.errors)")
            let last = ran.errors.split(separator: "\n").last.map(String.init) ?? ""
            // Round 4: the red line names the command (and the option the command's usage doesn't list), still "Failed".
            #expect(last.hasPrefix("Failed: Invalid arguments to \u{2018}\(words[0])\u{2019}"), "\(words): \(ran.errors)")
            #expect(last.hasSuffix("See the usage above."), "\(words): \(ran.errors)")
            #expect(!ran.errors.contains("Done: usage shown."), "\(words): \(ran.errors)")
        }
        for words in [["status", "-h"], ["start", "--help"]] {
            let ran = try await invoke(words)
            #expect(ran.errors.split(separator: "\n").last == "Done: usage shown.", "\(words): \(ran.errors)")
        }
    }

    /// `./vibeswitcher` is the bare name in a line to copy where the bare name resolves on the PATH; where it does not,
    /// the bare name would fail with "command not found" and the path the person used stays (round 4).
    @Test func aRelativeProgramGivesTheBareCommandOnlyWhereItResolves() async throws {
        let folder = scratch.url("path-bin")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try writeClosedOnExec("#!/bin/sh\n", to: folder.appendingPathComponent("vibeswitcher"))
        let on = try await invoke(["status", "--ack"], program: "./vibeswitcher", path: folder.path + ":/usr/bin:/bin")
        #expect(on.status == 77)
        #expect(on.errors.split(separator: "\n").last == "vibeswitcher status --ack", "\(on.errors)")
        let off = try await invoke(["status", "--ack"], program: "./vibeswitcher", path: "/usr/bin:/bin")
        #expect(off.status == 77)
        #expect(off.errors.split(separator: "\n").last == "./vibeswitcher status --ack", "\(off.errors)")
    }

    /// The red line names the command nobody has, and the option a command's usage doesn't list (exit 64 both ways).
    @Test func aUsageFailureNamesWhatWasWrong() async throws {
        let unknown = try await invoke(["frobnicate", "--json"])
        #expect(unknown.status == 64)
        #expect(unknown.errors.split(separator: "\n").last == "Failed: Unknown command \u{2018}frobnicate\u{2019}. See the usage above.", "\(unknown.errors)")
        let option = try await invoke(["status", "--bogus"])
        #expect(option.status == 64)
        #expect(option.errors.split(separator: "\n").last
                == "Failed: Invalid arguments to \u{2018}status\u{2019}: \u{2018}--bogus\u{2019} is not one of its options. See the usage above.", "\(option.errors)")
        let bare = try await invoke([])
        #expect(bare.status == 64 && bare.errors.split(separator: "\n").last == "Failed: Invalid command or arguments. See the usage above.", "\(bare.errors)")
    }

    /// The hub and Mac steps of the `nodes` command, as the real command says them on a Linux node: a step that belongs to
    /// the Mac says "Terminal.app on the Mac" (not "this terminal": the person is not at the Mac), each with the one
    /// command to paste there; the endpoint service's check is for this terminal.
    @Test(NodeTraits.linuxOnly) func theNodesCommandsSayWhereEachStepRuns() async throws {
        let build = try await invoke(["nodes", "build-commit"])
        #expect(build.status == 1, "\(build.errors)")
        #expect(build.errors.split(separator: "\n").suffix(2).map(String.init)
                == ["Needs you: Read the pinned build in Terminal.app on the Mac.", "vibeswitcher nodes build-commit"], "\(build.errors)")
        let setup = try await invoke(["nodes", "setup-line", "hub", "/home/you/dev/vibeswitcher"])
        #expect(setup.status == 1, "\(setup.errors)")
        #expect(setup.errors.split(separator: "\n").suffix(2).map(String.init)
                == ["Needs you: Generate the setup line in Terminal.app on the Mac.", "vibeswitcher nodes setup-line hub /home/you/dev/vibeswitcher"], "\(setup.errors)")
        // Only where this machine has no endpoint (its pin file is the endpoint's, root's).
        if !FileManager.default.fileExists(atPath: NodesCommand.pinFile) {
            let show = try await invoke(["nodes", "show"])
            #expect(show.status == 1, "\(show.errors)")
            #expect(show.errors.split(separator: "\n").suffix(2).map(String.init)
                    == ["Needs you: Check the endpoint service " + CLIOutcome.terminal + ".", "systemctl status vibeswitcher-endpoint"], "\(show.errors)")
        }
    }

    /// The actual dispatch table, including aliases. Two extra options fail argument parsing
    /// or select a read against the isolated, stopped scratch node; neither can change a live node.
    @Test func everyHandRunCommandEndsWithOneOutcome() async throws {
        let hidden: Set<String> = ["wire-vectors", "kinds-doc", "agent-plist", "install-record"]
        // A handler could return normally for bad arguments yet exit directly on success.
        // Check the handlers as well as running a case for every dispatch entry.
        let directExit = try Regex(#"\b_?exit\s*\("#)
        for file in try CLIChangeLintTests.sources() where file.name != "CLIOutcome.swift" {
            var checked = file.name != "main.swift"
            for line in file.text.components(separatedBy: "\n") {
                if file.name == "main.swift" {
                    if line.hasPrefix("case \"") {
                        checked = !hidden.contains { line.hasPrefix("case \"" + $0 + "\":") }
                    } else if line == "default:" { checked = true }
                }
                if checked, !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                    #expect(!line.contains(directExit), "\(file.name): \(line)")
                }
            }
        }
        let commands = try HintCommandsTests.commands().subtracting(hidden)
        #expect(commands.count > 40)
        for command in commands.sorted() {
            let ran = try await invoke([command, "--invalid-outcome-option", "--invalid-outcome-option"])
            let lines = ran.errors.split(separator: "\n")
            let outcomes = lines.indices.filter { index in
                ["Done: ", "Needs you: ", "Failed: "].contains { lines[index].hasPrefix($0) }
            }
            #expect(outcomes.count == 1)
            let index = try #require(outcomes.first, "\(command): \(ran.errors)")
            // A "Needs you" ends on its command, except one that says there is none (a slash command typed in another
            // program: HooksCommand.codexTrustReason, run for real in HooksCommandTests), which is the last line itself.
            let commandless = lines[index].contains("There is no command to paste")
            #expect(index == lines.count - (lines[index].hasPrefix("Needs you: ") && !commandless ? 2 : 1), "\(command): \(ran.errors)")
        }
    }
}
