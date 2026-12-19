#if canImport(Darwin)
import Darwin
import Foundation
import Testing
@testable import VibeCore
@testable import VibeHost

/// `vs-heavy` (and vs-shell, vs-wallet) by name in every worker's and verifier's session (2026-11-30: a worker and two
/// verifiers got "command not found", exit 127). The session host puts the app bundle's Contents/Resources/bin on its
/// sessions' PATH, found beside its own executable; but a host restored from its private launcher copy
/// (`~/.vibeswitcher/host/launcher-<build>`, after a handover went back to it) has no bundle around it, and its
/// sessions got no tools. It's found beside the app that started it too (`HostServer.Config.appExecutable`).
///
/// Here each role's environment is built as the product builds it: the host's base (`TestLock.hostSessionEnvironment`,
/// as vibeswitcher-host's main makes it), the role's launch (`LeadLaunch.prepare`, `prepareCodex`) through
/// `HostedSession.environment`, and the login shell `HostedSession.arguments` starts (its path_helper puts the system's
/// folders first); a verifier's command goes through its shell prefix (the built vibeswitcher-mcp), as Claude Code
/// runs it. No session is started and nothing is typed: `vs-heavy true` runs on a scratch slot folder.
struct SessionToolsPathTests {
    let temp = Scratch()

    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// An install laid out as the app bundle is (Contents/MacOS, Contents/Resources/bin with the repository's scripts),
    /// and its host's two places: in it, and the private launcher copy a restored host runs as. Never a folder named
    /// `.app` and no binary in it: the executables are only paths, never made or run (2026-11-30: a scratch
    /// VibeSwitcher.app holding a copied signed binary, from which vs-heavy was run, put macOS's "“VibeSwitcher” is
    /// damaged" dialog on the user's screen).
    struct Install {
        let app: String, bundleHost: String, launcherCopy: String, bin: String
    }

    func install() throws -> Install {
        let dir = temp.url("tools-path")
        let contents = dir.appendingPathComponent("Install/Contents")
        let resources = contents.appendingPathComponent("Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.repo.appendingPathComponent("Resources/bin"), to: resources.appendingPathComponent("bin"))
        #expect(!contents.path.contains(".app"))
        return Install(app: contents.appendingPathComponent("MacOS/VibeSwitcher").path,
                       bundleHost: contents.appendingPathComponent("MacOS/vibeswitcher-host").path,
                       launcherCopy: dir.appendingPathComponent("vibe/host/launcher-1795728984").path,
                       bin: resources.appendingPathComponent("bin").resolvingSymlinksInPath().path)
    }

    /// A task's worktree that brings its own `vs-heavy` (in Resources/bin, as this repository's does, and at its top):
    /// never the one a session finds.
    func worktree(root: String, slug: String) throws -> String {
        let path = Worktrees.path(root: root, slug: slug)
        let planted = "#!/bin/sh\necho planted\nexit 42\n"
        for folder in [path, path + "/Resources/bin"] {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try installScript(planted, atPath: folder + "/vs-heavy")
        }
        return path
    }

    /// What the session's shell found: `command -v vs-heavy`, its PATH, `vs-heavy true`'s exit status.
    struct Ran { let found: String, path: [String], status: Int32? }

    /// `script` run as the session would run it: the host's `base`, the launch's environment over it
    /// (`HostedSession.environment`), in the login shell `HostedSession.arguments` starts (not interactive: that needs
    /// the session's terminal, and adds only startup files a scratch home doesn't have), in a process group of its own as
    /// a session's is, in `cwd`.
    func run(_ script: String, base: [String: String], launch: [String: String], cwd: String, scratch: URL) async throws -> Ran {
        let vibe = scratch.appendingPathComponent("vibe"), locks = scratch.appendingPathComponent("locks")
        for folder in [vibe, locks] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        // vs-heavy on a scratch slot folder, one slot, VibeSwitcher's folder a scratch one: never the Mac's slots.
        var extra = launch
        extra[TestLock.directoryVariable] = locks.path
        extra[TestLock.slotsVariable] = "1"
        extra["VIBESWITCHER_HOME"] = vibe.path
        extra["ZDOTDIR"] = base["HOME"]
        let pairs = HostedSession.environment(base: base, extra: extra, id: UUID())
        let environment = Dictionary(pairs.map { pair -> (String, String) in
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            return (String(parts[0]), parts.count > 1 ? String(parts[1]) : "")
        }) { $1 }
        let arguments = HostedSession.arguments(shell: "/bin/zsh", command: script, keepShell: false).filter { $0 != "-i" }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = ["-e", "setpgrp(0, 0); exec @ARGV or die"] + arguments
        process.environment = environment
        process.currentDirectoryURL = URL(fileURLWithPath: cwd)
        process.standardInput = FileHandle.nullDevice
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        try process.run()
        // Its few lines fit the pipe: read once it ended (or was stopped at the hang guard), never waiting outside it.
        #expect(await exited(process), "pid \(process.processIdentifier) still running")
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        func after(_ mark: String) -> String? { lines.first { $0.hasPrefix(mark) }.map { String($0.dropFirst(mark.count)) } }
        return Ran(found: after("found ") ?? "", path: (after("path ") ?? "").split(separator: ":").map(String.init),
                   status: after("status ").flatMap { Int32($0) })
    }

    static let script = #"print -r -- "found $(command -v vs-heavy)"; print -r -- "path $PATH"; vs-heavy true; print -r -- "status $?""#

    @Test func workersAndVerifiersRunVsHeavyByNameWhereverTheHostRuns() async throws {
        let mcp = URL(fileURLWithPath: hostLauncher).deletingLastPathComponent().appendingPathComponent("vibeswitcher-mcp").path
        try #require(FileManager.default.isExecutableFile(atPath: mcp), "no built tool server at \(mcp)")
        let installed = try install()
        let scratch = temp.url("session")
        let home = scratch.appendingPathComponent("home"), root = scratch.appendingPathComponent("repo").path
        for folder in [home.path, root] { try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true) }
        // The host's own environment, as launchd gives an app's: the system's folders only, and something it doesn't pass on.
        let hostEnvironment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": home.path, "SHELL": "/bin/zsh", "USER": NSUserName(),
                               "TMPDIR": scratch.path + "/", "XPC_SERVICE_NAME": "application.dev.vibeswitcher"]

        // Each role's launch, as LeadToolset starts it.
        let worker = try worktree(root: root, slug: "claude-task"), codex = try worktree(root: root, slug: "codex-task")
        let audited = try worktree(root: root, slug: "audited-task")
        let launches: [(role: String, cwd: String, environment: [String: String], prefixed: Bool)] = [
            ("Claude worker", worker,
             try LeadLaunch.prepare(role: .worker, root: root, task: "claude-task", base: "claude", prompt: "p", start: "s", server: mcp,
                                    name: "worker-claude-task", folder: temp.url("run-worker"), cwd: worker, temporary: temp.url("tmp"),
                                    home: home.path, listedPlugins: []).environment, false),
            ("Codex worker", codex,
             try LeadLaunch.prepareCodex(root: root, task: "codex-task", base: "codex", prompt: "p", start: "s", server: mcp,
                                         name: "worker-codex-task", folder: temp.url("run-codex"), cwd: codex, temporary: temp.url("tmp")).environment, false),
            ("verifier", audited,
             try LeadLaunch.prepare(role: .verifier, root: root, task: "audited-task", base: "claude", prompt: "p", start: "s", server: mcp,
                                    name: "verifier-audited-task", folder: temp.url("run-verifier"), cwd: audited, temporary: temp.url("tmp"),
                                    home: home.path, listedPlugins: []).environment, true),
        ]
        for (place, executable) in [("in the app bundle", installed.bundleHost), ("restored from its launcher copy", installed.launcherCopy)] {
            // On a restore the app is the one the build before named (--app-executable); a fresh start's is beside it.
            let base = TestLock.hostSessionEnvironment(hostEnvironment, executable: executable, app: installed.app)
            #expect(base["XPC_SERVICE_NAME"] == nil)
            for launch in launches {
                // A verifier's every command goes through its shell prefix, as Claude Code runs it: `<prefix> '<command>'`.
                #expect(launch.prefixed == (launch.environment["CLAUDE_CODE_SHELL_PREFIX"] == mcp))
                let script = launch.prefixed ? "\"$CLAUDE_CODE_SHELL_PREFIX\" \(RecentProjects.shellQuote(Self.script))" : Self.script
                let ran = try await run(script, base: base, launch: launch.environment, cwd: launch.cwd,
                                        scratch: scratch.appendingPathComponent(UUID().uuidString))
                let who = "\(launch.role), host \(place)"
                #expect(ran.status == 0, "\(who): `vs-heavy true` exited \(ran.status.map(String.init) ?? "?") (PATH \(ran.path))")
                // The app bundle's own vs-heavy, never the worktree's.
                #expect(ran.found == installed.bin + "/vs-heavy", "\(who): vs-heavy is \(ran.found)")
                // The system's folders before the bundle's, and nothing of the repository's or its worktrees' on PATH: a
                // branch can't shadow vs-heavy or any other tool.
                let system = ran.path.firstIndex(of: "/usr/bin"), tools = ran.path.firstIndex(of: installed.bin)
                #expect(system != nil && tools != nil && system! < tools!, "\(who): PATH \(ran.path)")
                #expect(!ran.path.contains { $0.hasPrefix(root) || $0.hasPrefix(launch.cwd) || $0.isEmpty || $0 == "." }, "\(who): PATH \(ran.path)")
            }
        }
    }

    /// Where the host finds its tools: in the app's bundle (beside itself when it runs from there); a launcher copy with
    /// no app that has them puts nothing on PATH (PATH as launchd gave it), and never takes the folder beside the copy
    /// (~/.vibeswitcher/Resources/bin, which a worker can write).
    @Test func theHostsToolFolderIsTheBundlesBesideItselfElseBesideTheApp() throws {
        let installed = try install()
        let base = ["PATH": "/usr/bin:/bin"]
        #expect(TestLock.hostSessionEnvironment(base, executable: installed.bundleHost, app: nil)["PATH"] == "\(installed.bin):/usr/bin:/bin")
        #expect(TestLock.hostSessionEnvironment(base, executable: installed.launcherCopy, app: installed.app)["PATH"] == "\(installed.bin):/usr/bin:/bin")
        // The app gone, or one without the tools (a swift build's binaries): nothing added.
        let bare = temp.url("bare").appendingPathComponent("Install/Contents/MacOS")
        try FileManager.default.createDirectory(at: bare, withIntermediateDirectories: true)
        #expect(TestLock.hostSessionEnvironment(base, executable: installed.launcherCopy, app: nil)["PATH"] == "/usr/bin:/bin")
        #expect(TestLock.hostSessionEnvironment(base, executable: installed.launcherCopy, app: bare.appendingPathComponent("VibeSwitcher").path)["PATH"]
                == "/usr/bin:/bin")
        // A vs-heavy planted beside the launcher copy (its ../../Resources/bin): never on PATH, the app's tools or none.
        let planted = URL(fileURLWithPath: installed.launcherCopy).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/bin")
        try FileManager.default.createDirectory(at: planted, withIntermediateDirectories: true)
        try installScript("#!/bin/sh\nexit 42\n", atPath: planted.appendingPathComponent("vs-heavy").path)
        #expect(TestLock.hostSessionEnvironment(base, executable: installed.launcherCopy, app: installed.app)["PATH"] == "\(installed.bin):/usr/bin:/bin")
        #expect(TestLock.hostSessionEnvironment(base, executable: installed.launcherCopy, app: bare.appendingPathComponent("VibeSwitcher").path)["PATH"]
                == "/usr/bin:/bin")
    }
}
#endif
