import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode
@testable import vibeswitcher_cli

/// The places the v2 user's guide couldn't explain simply (2026-12-04, its writer's list; the user met several of them
/// on 2026-12-03), each a dead end or a mixed message of the command line's or an installer's, held here by its words,
/// usage or exit code. Their numbers are the list's. (3) and (9) are `CommandWordsLintTests` (VibeCoreTests), (7)
/// `VoiceRuleTests.aPeerWithTheSessionMarkerIsNotTheUser`, (10) the page's own (WebApp/tests/acting.test.mjs).
@Suite struct DeadEndsTests {
    let scratch = Scratch()

    /// A scratch folder and its home, made.
    func home(_ prefix: String) throws -> URL {
        let folder = scratch.url(prefix)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("home"), withIntermediateDirectories: true)
        return folder
    }

    // MARK: (4) the Mac's install ends naming what works in the build it installed

    /// The installed build says whether its `start` runs on a Mac (`agent-plist --starts`, read only); the installer asks
    /// it, and names the `start` line only for a build that takes it, the manual LaunchAgent trial otherwise.
    @Test func theMacInstallNamesWhatTheInstalledBuildDoes() async throws {
        let ran = try await run(commandLine, ["agent-plist", "--starts"], environment: scratchEnvironment(try home("starts")))
        #expect(ran.status == 0, "\(ran.errors)")
        #expect(ran.output == (NodeSystem.usersNodeRefusal(manager: .launchd) == nil ? "on\n" : "off\n"), "\(ran.output)")
        // As v2 has it: on (the join leaves it off, so its line says "off").
        #expect(ran.output == "on\n", "this build's Mac start is on (MacRecordKey.isCheckedMacNode): the guide says so")

        let script = try String(contentsOf: packageFolder.appendingPathComponent("scripts/install-node-mac.sh"), encoding: .utf8)
        let closing = String(script[try #require(script.range(of: "# --- 12."), "the LaunchAgent's step").lowerBound...])
        #expect(closing.contains("agent-plist --starts"), "the installer doesn't ask the installed build")
        let on = try #require(closing.range(of: "if [[ $starts == on ]]; then"), "no branch for a build whose start is on")
        let otherwise = try #require(closing.range(of: "\n    else\n", range: on.upperBound..<closing.endIndex))
        let end = try #require(closing.range(of: "\n    fi\n", range: otherwise.upperBound..<closing.endIndex))
        let onBranch = closing[on.upperBound..<otherwise.lowerBound], offBranch = closing[otherwise.upperBound..<end.lowerBound]
        #expect(onBranch.contains("start\\n'") && !onBranch.contains("launchctl bootstrap"), "\(onBranch)")
        #expect(!offBranch.contains("start\\n'") && offBranch.contains("launchctl bootstrap") && offBranch.contains("launchctl kickstart"), "\(offBranch)")
        #expect(offBranch.contains("refuses") && offBranch.contains("manual LaunchAgent trial"), "\(offBranch)")
        // Nothing after the branch tells the user to run start.
        #expect(!closing[end.upperBound...].contains("start\\n'"))
    }

    // MARK: (5) a project's first lead: what it needs, said before anything is asked

    /// What a first start in a folder with no repository needs, as the command line asks the node's own judgment
    /// (`Requests.leadFirstNeeds`) before the code: the whole line for that folder; with that line's flag, nothing.
    @Test func aFirstLeadStartsNeedIsTheWholeLineForItsFolder() async throws {
        // A short folder: the node's socket is under it (a long TMPDIR's path is too long for one).
        let folder = try scratch.shortFolder("lf")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("home"), withIntermediateDirectories: true)
        let project = folder.appendingPathComponent("shop")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        var above = project
        while above.path != "/" {
            try #require(!FileManager.default.fileExists(atPath: above.appendingPathComponent(".git").path), "the scratch folder is in a repository: \(above.path)")
            above.deleteLastPathComponent()
        }
        let home = folder.appendingPathComponent("home").path
        let scratchFolder = folder.appendingPathComponent("node-scratch")
        let needs = Requests.leadFirstNeeds(project.path, initialized: false, allow: false, list: nil, home: home, scratch: scratchFolder)
        guard case .needs(let words, let command) = needs else { Issue.record("\(needs)"); return }
        let line = "vibeswitcher lead \(ShellWord.quote(project.path, home: home)) --init"
        #expect(command == line, "\(command)")
        #expect(words.contains("isn't a git repository yet") && words.contains("`\(line)`") && words.contains("makes its first commit"), "\(words)")
        #expect(Requests.leadFirstNeeds(project.path, initialized: true, allow: false, list: nil, home: home, scratch: scratchFolder) == .go)
        // With no node running it still says that first, as before (69): the judgment comes after the connection.
        let ran = try await run(commandLine, ["lead", project.path], environment: scratchEnvironment(folder))
        #expect(ran.status == 69 && ran.errors.contains("isn't running"), "\(ran.errors)")
        // The usage says it ahead, with the whole line.
        #expect(LeadCommand.usage.contains("lead FOLDER --init --allow"), "\(LeadCommand.usage)")
    }

    /// On a scratch node, on a terminal: the start is refused with that line before the code is asked (it was asked
    /// the code first, and the node then refused).
    @Test(NodeTraits.linuxOnly) func aFirstLeadStartIsRefusedBeforeTheCode() async throws {
        let node = try await ScratchNode(scratch)
        let project = scratch.url("lead-first-node").appendingPathComponent("shop")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let ran = try await node.run(["lead", project.path], tty: true)
        #expect(ran.status == 77, "\(ran.output)")
        #expect(ran.output.contains("isn't a git repository yet") && ran.output.contains("--init`"), "\(ran.output)")
        #expect(!ran.output.contains("and Enter"), "the code was asked first: \(ran.output)")
    }

    // MARK: (8) every refusal-class exit (77) says `refused:`

    /// The server reached isn't the node's (`NodeClient.Failure.refused`, exit 77, as a session lookup that finds none):
    /// said `vibeswitcher: refused: …`, as every other 77 is.
    @Test func aRefusalOfTheConnectionSaysRefused() async throws {
        let root = try scratch.shortFolder("rf")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("v2"), withIntermediateDirectories: true)
        let listener = try UnixSocket.listen(path: root.appendingPathComponent("v2/server.sock").path)
        defer { Sys.close(listener) }
        let ran = try await run(commandLine, ["status"], environment: scratchEnvironment(try home("rf-home"), ["VIBESWITCHER_HOME": root.path]))
        #expect(ran.status == 77, "\(ran.errors)")
        let said = ran.errors.components(separatedBy: "\n").filter { $0.hasPrefix("vibeswitcher: ") }
        #expect(!said.isEmpty && said.allSatisfy { $0.hasPrefix("vibeswitcher: refused: ") }, "\(ran.errors)")
    }

    /// The lookup itself, on a scratch node: a session no one has is refused so.
    @Test(NodeTraits.linuxOnly) func aSessionLookupThatFindsNoneSaysRefused() async throws {
        let node = try await ScratchNode(scratch)
        defer { node.stop() }
        // `end`, not `send`: a `send` to one `status` doesn't list goes to the server as given, after the typed code.
        let ran = try await node.run(["end", "zzzzzzzz"])
        #expect(ran.status == 77, "\(ran.errors)")
        #expect(ran.errors.contains("vibeswitcher: refused: no session zzzzzzzz"), "\(ran.errors)")
    }

    // MARK: (11) the hub by a neutral word

    /// `nodes setup-line hub CHECKOUT` is taken (the old machine-named word too, for the runbooks that quote it), and
    /// what it says names no machine.
    @Test func theHubsSetupLineTakesANeutralWord() async throws {
        let folder = try home("hub")
        let ran = try await run(commandLine, ["nodes", "setup-line", "hub", "/home/you/dev/vibeswitcher"], environment: scratchEnvironment(folder))
        #expect(ran.status != 64, "refused as usage: \(ran.errors)")
        #expect(!ran.errors.lowercased().contains(CommandWordsMachine.name), "\(ran.errors)")
        let old = try await run(commandLine, ["nodes", "setup-line", CommandWordsMachine.name, "/home/you/dev/vibeswitcher"], environment: scratchEnvironment(folder))
        #expect(old.status == ran.status, "\(old.errors)")
        #expect(!NodesCommand.usage.lowercased().contains(CommandWordsMachine.name), "\(NodesCommand.usage)")
    }

    // MARK: (13) Ctrl-C between the page's two prompts says what the page can do, and the line that completes it

    @Test func aStopBeforeThePageIsConfirmedSaysWhatThePageCanDo() {
        let said = WebCommand.stoppedUnconfirmed
        #expect(said.contains("Stopped before the page was confirmed") && said.contains("reads and drafts only"), "\(said)")
        #expect(said.contains("`vibeswitcher web`"), "\(said)")
    }

    /// On a terminal against a scratch node: the code typed, the page never opened, then Ctrl-C while it waits: the
    /// note, and the end of a Ctrl-C (killed by SIGINT, 130 as `script` says it).
    @Test(NodeTraits.linuxOnly) func ctrlCWhileWaitingForThePageSaysWhatThePageCanDo() async throws {
        let node = try await ScratchNode(scratch, hostArguments: LiveScratch.webArguments)
        let ran = try await Self.stoppedOnTerminal(commandLine.path, ["web"], environment: node.environment(), after: "Waiting for your browser")
        #expect(ran.output.contains("Stopped before the page was confirmed: the page that opened the address reads and drafts only"), "\(ran.output)")
        #expect(ran.output.contains("run `vibeswitcher web` again"), "\(ran.output)")
        // Ended by the Ctrl-C itself, as before: `script` says a child killed by SIGINT as 128 + 2.
        #expect(ran.status == 130, "\(ran.status): \(ran.output)")
    }

    /// `program arguments` on a terminal (`script`, as `ScratchNodes.onTerminal`): the code it asks typed, then a Ctrl-C
    /// (the terminal's ^C, so its line discipline sends SIGINT) once `after` shows; what it printed and its status.
    static func stoppedOnTerminal(_ program: String, _ arguments: [String], environment: [String: String], after: String) async throws -> CommandRun {
        let line = ([program] + arguments).map(FakeClaude.quoted).joined(separator: " ")
        var input: [Int32] = [-1, -1], output: [Int32] = [-1, -1]
        guard Sys.pipeClosedOnExec(&input) == 0 else { throw Platform.Errno(code: errno) }
        guard Sys.pipeClosedOnExec(&output) == 0 else {
            let code = errno
            input.forEach { Sys.close($0) }
            throw Platform.Errno(code: code)
        }
        var spawn = Platform.Spawn(executable: "/usr/bin/script", arguments: ["/usr/bin/script", "-q", "-e", "-c", line, "/dev/null"])
        spawn.environment = environment.merging(["SHELL": "/bin/sh"]) { $1 }.map { "\($0.key)=\($0.value)" }
        spawn.stdin = .descriptor(input[0])
        spawn.stdout = .descriptor(output[1])
        spawn.stderr = .descriptor(output[1])
        let terminal: SpawnedHost
        do { terminal = SpawnedHost(pid: try await startRetrying(spawn)) } catch {
            (input + output).forEach { Sys.close($0) }
            throw error
        }
        Sys.close(input[0])
        Sys.close(output[1])
        let (writing, reading) = (input[1], output[0])
        func type(_ text: String) {
            let bytes = Array(text.utf8)
            var done = 0
            while done < bytes.count {
                let wrote = bytes.withUnsafeBytes { Sys.write(writing, $0.baseAddress! + done, bytes.count - done) }
                if wrote < 0, errno == EINTR { continue }
                guard wrote > 0 else { break }
                done += wrote
            }
        }
        let shown = await offPool { () -> String in
            defer { Sys.close(reading) }
            var seen = Data()
            var typedCode = false, stopped = false, killed = false
            var patience = Patience(120)
            var chunk = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                if !patience.lasts() {
                    guard !killed else { break }
                    Sys.kill(terminal.processIdentifier, SIGKILL)
                    killed = true
                    patience = Patience(10)
                }
                var watched = [pollfd(fd: reading, events: Int16(POLLIN), revents: 0)]
                guard poll(&watched, 1, 100) > 0 else { continue }
                let count = Sys.read(reading, &chunk, chunk.count)
                if count < 0, errno == EINTR || errno == EAGAIN { continue }
                if count <= 0 { break }
                seen.append(contentsOf: chunk[0..<count])
                let text = String(decoding: seen, as: UTF8.self)
                if !typedCode, let range = text.range(of: #"Type ([A-Z]{4}) and Enter"#, options: .regularExpression) {
                    typedCode = true
                    type(String(text[range].dropFirst(5).prefix(4)) + "\r")
                }
                if typedCode, !stopped, text.contains(after) {
                    stopped = true
                    type("\u{03}")
                }
            }
            return String(decoding: seen, as: UTF8.self)
        }
        Sys.close(writing)
        #expect(await exited(terminal, within: 120), "\(arguments.joined(separator: " ")) on a terminal never ended")
        let raw = terminal.waitStatus ?? -1
        let status = raw < 0 ? -1 : raw & 0x7f == 0 ? (raw >> 8) & 0xff : raw & 0x7f
        return CommandRun(status: status, output: shown, errors: "")
    }

    // MARK: (1) and (2) the first install's line, and the commit to give it

    /// The wrapper beside two stand-in installers in a scratch copy of `scripts/`: what each stand-in was run with.
    func wrapperWorld(_ prefix: String) throws -> (folder: URL, scripts: URL, wrapper: URL) {
        let folder = try home(prefix)
        let scripts = folder.appendingPathComponent("scripts")
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        let wrapper = scripts.appendingPathComponent("first-install.sh")
        try copyClosedOnExec(packageFolder.appendingPathComponent("scripts/first-install.sh").path, to: wrapper.path)
        let stand = "#!/bin/bash\nunused() {\n    local -r repository=example/stand-in\n}\nprintf 'ran %s' \"$0\"; printf ' %s' \"$@\"; printf '\\n'; /usr/bin/env | /usr/bin/sort\n"
        for name in ["install-node.sh", "install-node-mac.sh"] {
            try writeClosedOnExec(stand, to: scripts.appendingPathComponent(name))
        }
        return (folder, scripts, wrapper)
    }

    static var userDatabaseHome: String { getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? "" }

    static func real(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    @Test func theFirstInstallLineRunsTheInstallerAsItsHeaderSays() async throws {
        let world = try wrapperWorld("first")
        let commit = String(repeating: "c", count: 40)
        // Run as a program, with the test's whole environment: its first line drops it.
        let ran = try await run(world.wrapper, [commit], environment: scratchEnvironment(world.folder, ["BASH_ENV": "/nonexistent/env", "GH_TOKEN": "x"]))
        #expect(ran.status == 0, "\(ran.errors)")
        let installer = Self.real(world.scripts.path) + (Platform.CodeIdentity.isAvailable ? "/install-node-mac.sh" : "/install-node.sh")
        let lines = ran.output.components(separatedBy: "\n").filter { !$0.isEmpty }
        #expect(lines.first == "ran \(installer) \(commit)", "\(ran.output)")
        let names = Set(lines.dropFirst().compactMap { $0.split(separator: "=", maxSplits: 1).first.map(String.init) })
        #expect(names.isSubset(of: ["HOME", "PATH", "PWD", "OLDPWD", "SHLVL", "_"]), "\(names)")
        #expect(lines.contains("HOME=\(Self.userDatabaseHome)") && lines.contains("PATH=/usr/bin:/bin"), "\(ran.output)")
    }

    @Test func theFirstInstallLineRefusesAnythingElse() async throws {
        let world = try wrapperWorld("first-refuses")
        let commit = String(repeating: "c", count: 40)
        for arguments in [[], ["abc"], [commit.uppercased()], [commit, "--prefix", "/somewhere"], ["--newest", "extra"], ["--newest", "--gh", "relative"]] {
            let ran = try await run(world.wrapper, arguments, environment: scratchEnvironment(world.folder))
            #expect(ran.status == 64 && ran.errors.contains("usage: scripts/first-install.sh COMMIT | --newest") && !ran.output.contains("ran "), "\(arguments): \(ran.errors)")
        }
        // Through bash, with the shell's environment: refused, nothing run.
        let through = try await run(URL(fileURLWithPath: "/bin/bash"), [world.wrapper.path, commit], environment: scratchEnvironment(world.folder))
        #expect(through.status == 64 && through.errors.contains("never through bash") && !through.output.contains("ran "), "\(through.errors)")
    }

    /// `--newest`: the newest tip the owner pushed to v2 with no failed full run, as the installer judges one commit
    /// (2026-12-05); a selected run never counts, a failed re-run does, a passed re-run clears it, no run holds nothing
    /// back. It only reads (a stand-in gh here).
    @Test func newestIsTheLatestTipTheOwnerPushedWithNoFailedFullRun() async throws {
        let world = try wrapperWorld("newest")
        let (c5, c4, c3, c2, c1) = (String(repeating: "5", count: 40), String(repeating: "4", count: 40), String(repeating: "3", count: 40),
                                    String(repeating: "2", count: 40), String(repeating: "1", count: 40))
        func run(_ id: Int, _ workflow: String, _ sha: String, _ conclusion: String?, status: String = "completed", attempt: Int = 1) -> String {
            #"{"id":\#(id),"name":"\#(workflow)","head_sha":"\#(sha)","head_branch":"elsewhere","status":"\#(status)","conclusion":\#(conclusion.map { "\"\($0)\"" } ?? "null"),"event":"workflow_dispatch","run_attempt":\#(attempt)}"#
        }
        func push(_ sha: String, _ at: String, type: String = "push", actor: String = "example") -> String {
            #"{"after":"\#(sha)","ref":"refs/heads/v2","activity_type":"\#(type)","actor":{"login":"\#(actor)"},"timestamp":"\#(at)"}"#
        }
        // c5: another actor's push. c4: a force-push. c3: macos failed, then a newer run was cancelled (it doesn't clear
        // it), and a selected run passed (never counted). c2: linux failed in a re-run in place, then a later run by hand
        // passed (on another branch: it counts); macos never ran. c1: older.
        let runs = [c3: [run(30, "v2 linux", c3, "success"), run(31, "v2 macos", c3, "failure"), run(33, "v2 macos", c3, "cancelled"),
                         run(32, "v2 macos selected", c3, "success")],
                    c2: [run(20, "v2 linux", c2, "failure", attempt: 2), run(22, "v2 linux", c2, "success")]]
        for (sha, list) in runs {
            try Data(#"{"total_count":\#(list.count),"workflow_runs":[\#(list.joined(separator: ","))]}"#.utf8)
                .write(to: world.folder.appendingPathComponent("runs-\(sha).json"))
        }
        // Two pages, as `gh api --paginate` prints them.
        let commits = "[" + [push(c5, "2026-12-05T10:00:00Z", actor: "someone-else"), push(c4, "2026-12-05T09:30:00Z", type: "force_push"),
                             push(c3, "2026-12-05T09:00:00Z")].joined(separator: ",") + "]["
            + [push(c2, "2026-12-05T08:00:00Z"), push(c1, "2026-12-05T07:00:00Z")].joined(separator: ",") + "]"
        let asked = world.folder.appendingPathComponent("asked")
        let gh = world.folder.appendingPathComponent("gh")
        let stub = """
            #!/bin/bash
            { printf '%s\\n' "$*"; /usr/bin/env | /usr/bin/sort; } >> \(asked.path)-$1
            case $1 in
                auth) [[ $* == "auth token -h github.com" ]] && printf 'stub-token\\n' || exit 1 ;;
                api) case $* in
                         *activity*) printf '%s' '\(commits)' ;;
                         *actions/runs\\?head_sha=*) all="$*"; sha=${all##*head_sha=}; sha=${sha%%&*}
                                                    /bin/cat \(world.folder.path)/runs-$sha.json 2> /dev/null || printf '{"total_count":0,"workflow_runs":[]}' ;;
                         *) exit 1 ;;
                     esac ;;
                *) exit 1 ;;
            esac
            """
        try writeClosedOnExec(stub, to: gh)
        let ran = try await self.run(world.wrapper, ["--newest", "--gh", gh.path], environment: scratchEnvironment(world.folder))
        #expect(ran.status == 0 && ran.output == c2 + "\n", "\(ran.output)\(ran.errors)")
        // As install-node.sh reads GitHub: the token from gh's own store under the account's home, then gh with no
        // config of the user's (HOME and GH_CONFIG_DIR a folder no user process can make) and that token.
        let token = try String(contentsOf: URL(fileURLWithPath: asked.path + "-auth"), encoding: .utf8)
        #expect(token.contains("HOME=\(Self.userDatabaseHome)\n") && !token.contains("GH_TOKEN"), "\(token)")
        let said = try String(contentsOf: URL(fileURLWithPath: asked.path + "-api"), encoding: .utf8)
        for words in ["api --paginate repos/example/stand-in/activity?ref=refs/heads/v2&per_page=100\n",
                      "api repos/example/stand-in/actions/runs?head_sha=\(c3)&per_page=100\n", "api repos/example/stand-in/actions/runs?head_sha=\(c2)&per_page=100\n"] {
            #expect(said.contains(words), "\(said)")
        }
        // Only the owner's plain pushes were judged, newest first, stopping at the first that passes.
        #expect(!said.contains("head_sha=\(c5)") && !said.contains("head_sha=\(c4)") && !said.contains("head_sha=\(c1)"), "\(said)")
        #expect(said.contains("HOME=/nonexistent\n") && said.contains("GH_CONFIG_DIR=/nonexistent\n") && said.contains("GH_TOKEN=stub-token\n"), "\(said)")
        #expect(!said.contains("HOME=\(Self.userDatabaseHome)") && !said.contains("BASH_ENV"), "\(said)")
        #if os(macOS)
        // On a Mac, without a stand-in: refused, saying where to find it (no keychain read here, no other gh).
        let mac = try await self.run(world.wrapper, ["--newest"], environment: scratchEnvironment(world.folder))
        #expect(mac.status == 1 && mac.errors.contains("on a Mac --newest isn't offered") && mac.output.isEmpty, "\(mac.output)\(mac.errors)")
        #endif
    }

    func run(_ executable: URL, _ arguments: [String], environment: [String: String]) async throws -> CommandRun {
        try await VibeNodeTests.run(executable, arguments, environment: environment)
    }
}

/// One machine's name, assembled so no file here holds it (`CommandWordsLintTests.machineName`'s twin).
enum CommandWordsMachine {
    static let name = "home" + "base"
}
