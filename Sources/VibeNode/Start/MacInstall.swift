import Foundation
import VibeCore

/// The Mac's install step of `vibeswitcher update` (install-node-mac.sh run as its header says, by the command line,
/// in the user's terminal): the build this command line runs from's own install-node-mac.sh (`current`'s, which the
/// script requires), `/usr/bin/env -i HOME=<home> PATH=/usr/bin:/bin /bin/bash -p <it> COMMIT --no-checkout`, stdin,
/// stdout and stderr this terminal's, in this process's own process group (the terminal's foreground job, so sudo reads
/// the password typed there), the builds folder read before and after, the
/// top-level entries it changed judged (`SwitchSealCheck.installChange`). What macOS asks for is named once, before
/// anything is asked (`asks`).
public enum MacInstall {
    /// What the update asks of the user on the Mac, each once, said before the first.
    public static let asks: [String] = [
        "your administrator password (sudo), once, in this terminal: the install's one administrator step writes the node's record of its builds (root's, so no session can add a build to it)",
        "Touch ID (or your login password), to approve the switch: the node makes it by itself at its first quiet moment",
        "Touch ID again on the switch's Mac step, as macOS asks: the node's record key, read from your login keychain for the new build",
        "your login keychain's GitHub token of gh's, read by /usr/bin/security for GitHub's answers (macOS may ask to allow it)",
    ]

    /// The install's script under the builds folder: `current`'s own, the one install-node-mac.sh runs as.
    public static func script(prefix: String) -> String { NodeFolders.join(prefix, "current/Resources/install-node-mac.sh") }

    /// The administrator step writes this per-commit file beside root's manifest. Open it through the same
    /// ownership checks, including every ancestor. A missing or untrusted record supplies no directory.
    public static func recordedDeveloperDir(running: String, base: String = "/", owner: (String, uid_t) -> uid_t = { $1 }) -> String? {
        guard var parts = BuildFiles.installedPath(commit: running) else { return nil }
        parts[parts.count - 1] += ".developer-dir"
        guard case .success(let data) = Keep.Files.readRootRecord(parts, base: base, maxBytes: 4096, owner: owner),
              let text = String(data: data, encoding: .utf8), text.first == "/", text.last == "\n" else { return nil }
        let path = String(text.dropLast())
        return path.utf8.contains { $0 < 32 || $0 == 127 } ? nil : path
    }

    /// The command shared by the update's preflight and its approved install.
    public static func updateCommand(commit: String, running: String, prefix: String, home: String, developerDir: String?,
                                     environmentDir: String? = ProcessInfo.processInfo.environment["DEVELOPER_DIR"],
                                     recorded: (String) -> String? = { recordedDeveloperDir(running: $0) }) -> [String] {
        command(commit: commit, prefix: prefix, home: home, developerDir: developerDir ?? recorded(running) ?? environmentDir)
    }

    /// The command that runs it: under `env -i` with the home and `/usr/bin:/bin` alone, `/bin/bash -p`, no checkout
    /// asked of the user; `--prefix` only for a folder other than the default; the developer folder when one is given.
    public static func command(commit: String, prefix: String, home: String, developerDir: String?, script: String? = nil) -> [String] {
        var arguments = ["/usr/bin/env", "-i", "HOME=\(home)", "PATH=/usr/bin:/bin", "/bin/bash", "-p", script ?? Self.script(prefix: prefix), commit, "--no-checkout"]
        if prefix != NodeFolders.defaultPrefix(accountHome: home) { arguments += ["--prefix", prefix] }
        if let developerDir, !developerDir.isEmpty { arguments += ["--developer-dir", developerDir] }
        return arguments
    }

    /// Runs `command` in this process's terminal (its stdin, stdout and stderr, and its process group: the terminal's
    /// foreground job, never a group of its own, which the terminal treats as background), the builds folder at `prefix` read
    /// before and after. A failed install: its exit status, nothing else judged (the script leaves no build folder).
    /// `home`: the account's (nil: this process's), whose LaunchAgent the install writes beside the builds.
    public static func run(commit: String, prefix: String, command: [String], say: (String) -> Void, home: String? = nil,
                           updateArguments: [String]? = nil) -> Result<UpdateInstall.Done, StartRefusal> {
        let home = home ?? VibePaths.accountHome
        guard let program = command.first else { return .failure(StartRefusal("update: no install command")) }
        let before = SwitchSeal.listingLines(prefix)
        let started = Platform.Clock.steadyDate()
        let checkOnly = command.last == "--check-only"
        // A preflight with the default Xcode can report the specific remedy for its ownership check.
        // Leave the actual install attached to the terminal, including the administrator prompt.
        let captured = checkOnly && !command.contains("--developer-dir")
        var errors: [Int32] = [-1, -1]
        if captured, Sys.pipeClosedOnExec(&errors) != 0 {
            return .failure(StartRefusal("update: the install couldn't start (no pipe: \(String(cString: strerror(errno)))): nothing was installed"))
        }
        // In this process's own process group and session, with its stdin, stdout and stderr: the terminal's foreground
        // job, as this command line is, so the administrator step's sudo reads the password typed in this terminal.
        // Foundation's Process put its child in a process group of its own, a background group to the terminal, whose
        // read of it stops it: the password typed went nowhere and the install never ended (2026-12-08, build 11).
        var spawn = Platform.Spawn(executable: program, arguments: command)
        spawn.group = .inherit
        if captured { spawn.stderr = .descriptor(errors[1]) }
        // While it runs, ^C and ^\ are the install's (its traps take back what it made), as system(3) leaves them: this
        // process waits, then says how it ended.
        let interrupt = signal(SIGINT, SIG_IGN), quit = signal(SIGQUIT, SIG_IGN)
        defer {
            signal(SIGINT, interrupt)
            signal(SIGQUIT, quit)
        }
        let spawned = spawn.start()
        if captured { Sys.close(errors[1]) }
        guard case .success(let pid) = spawned else {
            if captured { Sys.close(errors[0]) }
            if case .failure(let error) = spawned { return .failure(StartRefusal("update: the install couldn't start (\(error)): nothing was installed")) }
            return .failure(StartRefusal("update: the install couldn't start: nothing was installed"))
        }
        var diagnostic: Data?
        if captured {
            var read = Data()
            var chunk = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = chunk.withUnsafeMutableBytes { Sys.read(errors[0], $0.baseAddress, $0.count) }
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { break }
                read.append(contentsOf: chunk[..<count])
            }
            Sys.close(errors[0])
            diagnostic = read
        }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 {
            guard errno == EINTR else { return .failure(StartRefusal("update: the install's end couldn't be read (\(String(cString: strerror(errno)))): `vibeswitcher config held` shows what changed")) }
        }
        // Its exit status, or 128 and the number of the signal that ended it.
        let ended = status & 0x7f == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
        let exited = status & 0x7f == 0
        if let diagnostic {
            let lines = String(decoding: diagnostic, as: UTF8.self).split(separator: "\n")
            if exited, ended == 68, let last = lines.last,
               last.hasPrefix("install-node-mac: the user can write the toolchain ") ||
                last.hasPrefix("install-node-mac: the user can write the developer folder ") {
                for line in lines.dropLast() { Platform.Stdio.error(line + "\n") }
                let retry = ["vibeswitcher", "update"] + (updateArguments ?? [commit])
                    + ["--developer-dir", "/opt/Xcode-node.app/Contents/Developer"]
                let commandLine = retry.map { ShellWord.quote($0) }.joined(separator: " ")
                return .failure(StartRefusal("the default Xcode toolchain is user-writable. Run \(commandLine)"))
            }
            Platform.Stdio.error(diagnostic)
        }
        let seconds = Int(Platform.Clock.steadyDate().timeIntervalSince(started))
        guard exited, ended == 0 else {
            return .failure(StartRefusal("update: install-node-mac.sh ended with \(ended) after \(seconds) s (its lines above say why): nothing was installed or switched",
                                         exitCode: ended == 0 ? 1 : ended))
        }
        let now = SwitchSeal.listingLines(prefix)
        // The LaunchAgent the install writes beside the builds is the install's when it is exactly what it writes (I3).
        let others = SwitchSealCheck.installChange(before: SwitchSeal.entries(lines: before), after: SwitchSeal.entries(lines: now), commit: commit,
                                                   agent: { SwitchSealCheck.agentRefusal(prefix: prefix, commit: commit, home: home) })
        say("installed \(commit.prefix(12)) in \(seconds) s")
        return .success(UpdateInstall.Done(before: before, after: SwitchSeal.listingHash(lines: now), others: others, seconds: seconds))
    }
}
