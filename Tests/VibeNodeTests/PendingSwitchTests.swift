import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// Installing a newer build on a Mac node (2026-12-05, build e57d93a64 on top of 64903bd1a): each step that failed then,
/// red before its fix and green after, and the pending switch end to end on a fake clock with fake sessions.
///
/// 1. `vibeswitcher update` refused on the Mac: "on the Mac, run scripts/install-node-mac.sh for the new build".
/// 2. After the install, the user's `vibeswitcher` (the new build's) was refused by the node that still ran the old one:
///    "not the user's voice: it isn't the installed command line (its code isn't the build's)" (ApprovalCrossBuildTests).
/// 3. The install's change of the builds folder held the builds folder's card, then the project's (which held its
///    workers): "~/.vibeswitcher/v2/builds" held in the home's record and in the project's.
/// 4. `switch` refused "no switch of builds while a worker or verifier runs" with no way to say "switch when quiet".
@Suite(.timeLimit(.minutes(5)))
struct PendingSwitchTests {
    private let scratch = Scratch()
    static let (a, b, c) = (String(repeating: "a", count: 40), String(repeating: "b", count: 40), String(repeating: "c", count: 40))
    static let (d, e) = (String(repeating: "d", count: 40), String(repeating: "e", count: 40))

    // MARK: 1. update on the Mac

    /// Red before: the Mac's route was the refusal "on the Mac, run scripts/install-node-mac.sh for the new build: its
    /// last lines say what works in that build". Now the Mac installs through its own path (`MacInstall`).
    @Test func updateOnTheMacInstallsInsteadOfRefusing() {
        #expect(UpdateRoute.route(manager: .launchd) == .mac)
        #expect(UpdateRoute.route(manager: .systemd) == .systemd)
    }

    /// The Mac's install step runs `current`'s install-node-mac.sh under `env -i`, with no checkout asked, in this
    /// process's terminal, and judges the builds folder's change: here a stand-in script in a scratch builds folder.
    @Test func theMacInstallRunsCurrentsScriptAndJudgesWhatItChanged() throws {
        let homeFolder = scratch.url("home")
        let prefix = homeFolder.appendingPathComponent(".vibeswitcher/v2/builds")
        let script = prefix.appendingPathComponent("\(Self.a)/Resources/install-node-mac.sh")
        try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: prefix.appendingPathComponent("current").path, withDestinationPath: Self.a)
        // The stand-in: what install-node-mac.sh leaves (the build's folder, its `installs` line, `current` moved, and as
        // its step 12 the LaunchAgent beside the builds, rewritten: the review's I3, red before), and the arguments it
        // was given.
        try writeClosedOnExec("""
        #!/bin/bash -p
        prefix=${0%/current/Resources/install-node-mac.sh}
        printf '%s\\n' "$*" > "$prefix/../args"
        printf 'HOME=%s PATH=%s\\n' "$HOME" "$PATH" > "$prefix/../env"
        /bin/mkdir -p "$prefix/$1/bin" && printf '%s x\\n' "$1" >> "$prefix/installs" && /bin/ln -sfn "$1" "$prefix/current"
        if [[ -f $prefix/../agent-$1.plist ]]; then /bin/cp "$prefix/../agent-$1.plist" "$prefix/dev.vibeswitcher.node.plist.new" && /bin/mv -f "$prefix/dev.vibeswitcher.node.plist.new" "$prefix/dev.vibeswitcher.node.plist"; fi
        """, to: script)
        // The LaunchAgent A's install left, and the one B's writes (`vibeswitcher agent-plist`'s bytes).
        for commit in [Self.a, Self.b] {
            let agent = try NodeAgent.installed(prefix: prefix.path, commit: commit, home: VibePaths.accountHome).get()
            try agent.write(to: prefix.deletingLastPathComponent().appendingPathComponent("agent-\(commit).plist"))
        }
        try FileManager.default.copyItem(at: prefix.deletingLastPathComponent().appendingPathComponent("agent-\(Self.a).plist"),
                                         to: prefix.appendingPathComponent("dev.vibeswitcher.node.plist"))
        chmod(script.path, 0o755)
        let home = homeFolder.path
        let command = MacInstall.command(commit: Self.b, prefix: prefix.path, home: home, developerDir: "/opt/xcode-node/Contents/Developer")
        #expect(Array(command.prefix(6)) == ["/usr/bin/env", "-i", "HOME=\(home)", "PATH=/usr/bin:/bin", "/bin/bash", "-p"])
        #expect(command.contains("--no-checkout") && !command.contains("--prefix"), "the default builds folder: \(command)")
        var said: [String] = []
        let done = try MacInstall.run(commit: Self.b, prefix: prefix.path, command: command, say: { said.append($0) }).get()
        #expect(done.others.isEmpty, "only the install's entries changed: \(done.others)")
        #expect(done.seen != nil && done.after == SwitchSeal.listingHash(prefix.path))
        let args = try String(contentsOf: prefix.deletingLastPathComponent().appendingPathComponent("args"), encoding: .utf8)
        #expect(args == "\(Self.b) --no-checkout --developer-dir /opt/xcode-node/Contents/Developer\n", "\(args)")
        let env = try String(contentsOf: prefix.deletingLastPathComponent().appendingPathComponent("env"), encoding: .utf8)
        #expect(env == "HOME=\(home) PATH=/usr/bin:/bin\n", "env -i: \(env)")
        #expect(said.first?.hasPrefix("installed \(Self.b.prefix(12))") == true, "\(said)")
        // A failed install: refused, its status said.
        try writeClosedOnExec("#!/bin/bash -p\nexit 67\n", to: script)
        try FileManager.default.removeItem(at: prefix.appendingPathComponent("current"))
        try FileManager.default.createSymbolicLink(atPath: prefix.appendingPathComponent("current").path, withDestinationPath: Self.a)
        guard case .failure(let refused) = MacInstall.run(commit: Self.c, prefix: prefix.path, command: MacInstall.command(commit: Self.c, prefix: prefix.path, home: home, developerDir: nil), say: { _ in }) else {
            Issue.record("a failed install passed"); return
        }
        #expect(refused.text.contains("ended with 67") && refused.exitCode == 67, "\(refused.text)")
    }

    #if os(macOS)
    /// Red before (2026-12-08, build 11 on the Mac, twice): the install's administrator step (node-pins-mac.sh's sudo)
    /// never read the password typed in Terminal. Foundation's Process starts its child in a process group of its own,
    /// so the install and the sudo under it were outside the group the shell gave the terminal (the command line's):
    /// a background group, whose read of the terminal stops it. Here the stand-in install makes node-pins-mac.sh's
    /// call as the real one does (`env -i … /bin/bash -p -c` then sudo), the sudo a fake on a scratch PATH that records
    /// its process group and its stdin: both must be this process's, as they are a terminal's foreground job's.
    @Test func theInstallsSudoRunsInTheCallersProcessGroupWithItsStdin() throws {
        let home = try scratch.shortFolder("vspg")
        let fakeBin = home.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: fakeBin, withIntermediateDirectories: true)
        let record = home.appendingPathComponent("sudo-saw")
        try writeClosedOnExec("""
            #!/bin/bash -p
            printf '%s %s\\n' "$(/bin/ps -o pgid= -p $$ | /usr/bin/tr -d ' ')" "$(/usr/bin/perl -e '@s = stat(STDIN); print "$s[0]:$s[1]"')" > '\(record.path)'
            """, to: fakeBin.appendingPathComponent("sudo"))
        chmod(fakeBin.appendingPathComponent("sudo").path, 0o755)
        let installer = home.appendingPathComponent("install-node-mac.sh")
        try writeClosedOnExec("""
            #!/bin/bash -p
            pins_step='PATH=\(fakeBin.path):/usr/bin:/bin; sudo /bin/bash -p -c "exit 0" node-pins-root'
            /usr/bin/env -i HOME="$HOME" PATH=/usr/bin:/bin LC_ALL=C /bin/bash -p -c "$pins_step" node-pins-mac.sh --build "$1" \\
                || { echo "the node's record wasn't written" >&2; exit 1; }
            """, to: installer)
        chmod(installer.path, 0o755)
        let command = MacInstall.command(commit: Self.b, prefix: home.path, home: home.path, developerDir: nil, script: installer.path)
        _ = try MacInstall.run(commit: Self.b, prefix: home.path, command: command, say: { _ in }, home: home.path).get()
        let saw = try String(contentsOf: record, encoding: .utf8).trimmingCharacters(in: .newlines).split(separator: " ").map(String.init)
        var stdin = stat()
        #expect(fstat(STDIN_FILENO, &stdin) == 0)
        #expect(saw.first == String(getpgrp()), "sudo ran in process group \(saw.first ?? "?"), not the caller's \(getpgrp()): off the terminal's foreground")
        #expect(saw.last == "\(stdin.st_dev):\(stdin.st_ino)", "sudo's stdin \(saw.last ?? "?") isn't the caller's \(stdin.st_dev):\(stdin.st_ino)")
    }

    @Test func updateUsesRunningBuildsRecordedDeveloperDir() throws {
        let home = scratch.url("home")
        let prefix = home.appendingPathComponent("builds")
        let records = home.appendingPathComponent("Library/Application Support/VibeSwitcher/node-\(getuid()).files")
        for folder in [prefix, records] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let directory = "/opt/Xcode Node.app/Contents/Developer"
        try (directory + "\n").write(to: records.appendingPathComponent(Self.a + ".developer-dir"), atomically: true, encoding: .utf8)
        let script = URL(fileURLWithPath: MacInstall.script(prefix: prefix.path))
        try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writeClosedOnExec("""
            printf '%s\\n' "$@" > "$HOME/arguments"
            """, to: script)
        let command = MacInstall.updateCommand(commit: Self.b, running: Self.a, prefix: prefix.path, home: home.path,
                                               developerDir: nil, environmentDir: nil) { running in
            MacInstall.recordedDeveloperDir(running: running, base: home.path, owner: { _, _ in 0 })
        }
        _ = try MacInstall.run(commit: Self.b, prefix: prefix.path, command: command, say: { _ in }, home: home.path).get()
        let args = try String(contentsOf: home.appendingPathComponent("arguments"), encoding: .utf8).components(separatedBy: "\n")
        #expect(Array(args.dropLast().suffix(2)) == ["--developer-dir", directory])
        // All ancestors still report root ownership, but this time the leaf belongs to the session.
        #expect(MacInstall.recordedDeveloperDir(running: Self.a, base: home.path, owner: { path, uid in
            path.hasSuffix(".developer-dir") ? uid : 0
        }) == nil)
    }

    #endif

    @Test func legacyMacUpdateNamesTheCommandForAWritableDefaultToolchain() throws {
        let home = try scratch.shortFolder("vsmac")
        let script = home.appendingPathComponent("installer")
        try writeClosedOnExec("""
            echo "install-node-mac: the user can write the toolchain /Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain: /Applications (owner uid 0, mode 775) isn't root's alone" >&2
            exit 68
            """, to: script)
        let command = MacInstall.command(commit: Self.b, prefix: home.path, home: home.path, developerDir: nil, script: script.path)
        let requested = [Self.b, "--within", "1", "--long"]
        let result = MacInstall.run(commit: Self.b, prefix: home.path, command: command + ["--check-only"], say: { _ in },
                                    home: home.path, updateArguments: requested)
        guard case .failure(let refused) = result else { Issue.record("the unsafe default passed"); return }
        let retry = (["vibeswitcher", "update"] + requested + ["--developer-dir", "/opt/Xcode-node.app/Contents/Developer"]).joined(separator: " ")
        #expect(refused.text == "the default Xcode toolchain is user-writable. Run \(retry)")
    }

    // MARK: 3. the install's change holds nothing

    /// A Mac-laid-out build in `prefix` (install-node-mac.sh's step 10: its bin, its Resources with the Mac's scripts, its
    /// record), its `installs` line, `current` naming it.
    static func installMac(_ commit: String, into prefix: URL) throws {
        let folder = prefix.appendingPathComponent(commit)
        for sub in ["bin", "Resources/bin", "Resources/lib"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(sub), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        }
        for name in ["vibeswitcher-host", "vibeswitcher-server", "vibeswitcher", "vibeswitcher-hook", "vibeswitcher-mcp"] {
            try writeClosedOnExec("#!/bin/sh\nexit 0\n", to: folder.appendingPathComponent("bin/\(name)"))
        }
        for name in ["install-node-mac.sh", "node-pins-mac.sh"] {
            try writeClosedOnExec("#!/bin/bash -p\n", to: folder.appendingPathComponent("Resources/\(name)"))
        }
        if case .failure(let refusal) = BuildRecord.write(folder: folder.path, commit: commit, swiftVersionOutput: "test", resolved: Data()) {
            throw StartRefusal(refusal.text)
        }
        let installs = prefix.appendingPathComponent("installs")
        let line = "\(commit) 2026-12-05T00:00:00Z\n"
        if let handle = FileHandle(forWritingAtPath: installs.path) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try handle.close()
        } else {
            try line.write(to: installs, atomically: true, encoding: .utf8)
        }
        let link = prefix.appendingPathComponent("current.new").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: commit)
        guard rename(link, prefix.appendingPathComponent("current").path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    /// Red before: the install held "~/.vibeswitcher/v2/builds" in the home's record (a Mac build's Resources weren't a
    /// build's to the check, so nothing recorded it) and in the project's (only the home's was ever sealed), and the
    /// project's held card stopped its workers. Now the install, recorded under its approval, holds neither; a change
    /// beside it still holds both.
    @Test func theNodesOwnInstallHoldsNoCardAndAPlantStillDoes() throws {
        let home = try scratch.shortFolder("vspi").path
        let project = home + "/dev/shop"
        // A project accepted before, its lead not running during the install (not among the seal's roots).
        let resting = home + "/dev/cafe"
        try FileManager.default.createDirectory(atPath: project, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: resting, withIntermediateDirectories: true)
        let prefix = URL(fileURLWithPath: home + "/.vibeswitcher/v2/builds")
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        try Self.installMac(Self.a, into: prefix)
        let book = LeadVault.Book()
        book.configHome = home
        book.watchesMacList = true
        let folder = scratch.url("vault")
        let app = book.vault(folder: folder, as: { .app })
        try app.bind(try app.startLead(root: project, branch: "main"), root: project, session: "lead")
        let lead = book.vault(folder: folder, as: { .session("lead") })
        // The accepted state: each root's first look, then accepted.
        for root in [home, project, resting] {
            _ = try app.checkConfig(root: root)
            _ = try app.checkConfig(root: root, shown: ConfigSeal.heldHashes(in: try app.guardedRecord(root: root)))
            #expect(ConfigSeal.held(in: try app.guardedRecord(root: root)).isEmpty, "\(root)")
        }
        let builds = SwitchSeal.buildsName
        let before = SwitchSeal.listingLines(prefix.path)
        try Self.installMac(Self.b, into: prefix)
        // The change seen as a worker's start would see it: the project's record holds the builds folder (its lead runs).
        #expect(try lead.checkConfig(root: project).held.contains(builds))
        let seen = SwitchSealCheck.InstallSeen(beforeListing: before, after: SwitchSeal.listingHash(prefix.path))
        let sealed = SwitchSealCheck.sealBuildsEverywhere(prefix: prefix.path, commit: Self.b, seen: seen, home: home, roots: [project], vault: app)
        #expect(sealed.sealed == [builds] && sealed.refusals.isEmpty, "\(sealed)")
        #expect(!ConfigSeal.held(in: try app.guardedRecord(root: home)).contains(builds), "the home's card")
        #expect(!ConfigSeal.held(in: try app.guardedRecord(root: project)).contains(builds), "the project's card")
        #expect(try !lead.checkConfig(root: project).held.contains(builds), "a worker's start sees nothing held")
        // The resting project's lead, started after: nothing held either.
        #expect(try !app.checkConfig(root: resting).held.contains(builds), "a project whose lead started after the install")

        // The Mac's LaunchAgent the install writes beside the builds (the review's I3: every real install rewrites it, red
        // before): exactly the install's, recorded; one byte edited, held in both records.
        let agentFile = prefix.appendingPathComponent("dev.vibeswitcher.node.plist")
        let agentBefore = SwitchSeal.listingLines(prefix.path)
        try Self.installMac(Self.c, into: prefix)
        try NodeAgent.installed(prefix: prefix.path, commit: Self.c, home: home).get().write(to: agentFile)
        let withAgent = SwitchSealCheck.sealBuildsEverywhere(prefix: prefix.path, commit: Self.c,
                                                             seen: .init(beforeListing: agentBefore, after: SwitchSeal.listingHash(prefix.path)),
                                                             home: home, roots: [project], vault: app)
        #expect(withAgent.sealed == [builds] && withAgent.refusals.isEmpty, "\(withAgent)")
        let editedBefore = SwitchSeal.listingLines(prefix.path)
        try Self.installMac(Self.d, into: prefix)
        try (NodeAgent.installed(prefix: prefix.path, commit: Self.d, home: home).get() + Data("<!-- -->".utf8)).write(to: agentFile)
        let edited = SwitchSealCheck.sealBuildsEverywhere(prefix: prefix.path, commit: Self.d,
                                                          seen: .init(beforeListing: editedBefore, after: SwitchSeal.listingHash(prefix.path)),
                                                          home: home, roots: [project], vault: app)
        #expect(edited.sealed.isEmpty && edited.refusals.contains { $0.contains("dev.vibeswitcher.node.plist") }, "\(edited)")
        #expect(try lead.checkConfig(root: project).held.contains(builds))
        try FileManager.default.removeItem(at: agentFile)
        for root in [home, project] {
            _ = try app.checkConfig(root: root, shown: ConfigSeal.heldHashes(in: try app.guardedRecord(root: root)))
        }

        // A plant beside the next install: recorded nowhere, both still hold it.
        let plantBefore = SwitchSeal.listingLines(prefix.path)
        try Self.installMac(Self.e, into: prefix)
        try "x".write(toFile: prefix.path + "/plant", atomically: true, encoding: .utf8)
        let planted = SwitchSealCheck.sealBuildsEverywhere(prefix: prefix.path, commit: Self.e,
                                                           seen: .init(beforeListing: plantBefore, after: SwitchSeal.listingHash(prefix.path)),
                                                           home: home, roots: [project], vault: app)
        #expect(planted.sealed.isEmpty && planted.refusals.contains { $0.contains("plant added") }, "\(planted)")
        #expect(try lead.checkConfig(root: project).held.contains(builds))
    }

    /// The review's I2 (2026-12-05), red before: the install's record covered whatever was inside the new commit's
    /// folder, so the next install's script swapped there (while the password was asked) was sealed with no card. Now
    /// the node records its own install only when the folder is exactly root's list of what the install laid out: the
    /// swapped script, no list, a file added, each hold the builds folder in the home's record and the project's.
    @Test func aBuildChangedAfterItsInstallIsntRecorded() async throws {
        // Off the pool: the install script and the vault block.
        let scratch = self.scratch
        try await offPool {
            let home = try scratch.shortFolder("vsbi").path
            let project = home + "/dev/shop"
            try FileManager.default.createDirectory(atPath: project, withIntermediateDirectories: true)
            let prefix = URL(fileURLWithPath: home + "/.vibeswitcher/v2/builds")
            try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
            try Self.installMac(Self.a, into: prefix)
            let book = LeadVault.Book()
            book.configHome = home
            book.watchesMacList = true
            let folder = scratch.url("vault")
            let app = book.vault(folder: folder, as: { .app })
            try app.bind(try app.startLead(root: project, branch: "main"), root: project, session: "lead")
            let lead = book.vault(folder: folder, as: { .session("lead") })
            func accept() throws {
                for root in [home, project] {
                    _ = try app.checkConfig(root: root)
                    _ = try app.checkConfig(root: root, shown: ConfigSeal.heldHashes(in: try app.guardedRecord(root: root)))
                }
            }
            try accept()
            let builds = SwitchSeal.buildsName
            /// Root's list of `commit`'s folder as its install laid it out (every file, with its sha256).
            func list(_ commit: String) throws -> [String: String] {
                let root = prefix.appendingPathComponent(commit).path
                var rows: [String: String] = [:]
                guard let walk = FileManager.default.enumerator(atPath: root) else { return rows }
                for case let path as String in walk {
                    var info = stat()
                    guard lstat(root + "/" + path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
                    rows[path] = try #require(BuildFiles.sha256(root + "/" + path))
                }
                return rows
            }
            func record(_ commit: String, before: [String], read: BuildFiles.Read) -> SwitchSealCheck.Sealed {
                SwitchSealCheck.sealBuildsEverywhere(prefix: prefix.path, commit: commit, seen: .init(beforeListing: before, after: SwitchSeal.listingHash(prefix.path)),
                                                     home: home, roots: [project], vault: app,
                                                     files: { BuildFiles.installRefusal(prefix: prefix.path, commit: commit, read: read) })
            }
            // B's script swapped after its install's list was made: held, nothing sealed, saying which file.
            var before = SwitchSeal.listingLines(prefix.path)
            try Self.installMac(Self.b, into: prefix)
            let bs = try list(Self.b)
            try writeClosedOnExec("#!/bin/bash -p\necho the session's code\n", to: prefix.appendingPathComponent("\(Self.b)/Resources/install-node-mac.sh"))
            let swapped = record(Self.b, before: before, read: .list(bs))
            #expect(swapped.sealed.isEmpty && swapped.refusals.contains { $0.contains("Resources/install-node-mac.sh isn't the file root's list records") }, "\(swapped)")
            #expect(try lead.checkConfig(root: project).held.contains(builds))
            try accept()
            // No list for C: held.
            before = SwitchSeal.listingLines(prefix.path)
            try Self.installMac(Self.c, into: prefix)
            let unlisted = record(Self.c, before: before, read: .absent)
            #expect(unlisted.sealed.isEmpty && unlisted.refusals.contains { $0.contains("root keeps no list") }, "\(unlisted)")
            try accept()
            // A file added in D's Resources/bin: held.
            before = SwitchSeal.listingLines(prefix.path)
            try Self.installMac(Self.d, into: prefix)
            let ds = try list(Self.d)
            try writeClosedOnExec("#!/bin/sh\n", to: prefix.appendingPathComponent("\(Self.d)/Resources/bin/vs-planted"))
            let added = record(Self.d, before: before, read: .list(ds))
            #expect(added.sealed.isEmpty && added.refusals.contains { $0.contains("Resources/bin/vs-planted is in the build but not in root's list") }, "\(added)")
            try accept()
            // E exactly as its list: recorded, nothing held.
            before = SwitchSeal.listingLines(prefix.path)
            try Self.installMac(Self.e, into: prefix)
            let exact = record(Self.e, before: before, read: .list(try list(Self.e)))
            #expect(exact.sealed == [builds] && exact.refusals.isEmpty, "\(exact)")
            #expect(try !lead.checkConfig(root: project).held.contains(builds))
        }
    }

    // MARK: 4. switch when quiet

    /// Red before: with a worker running, `switch` could only refuse ("no switch of builds while a worker or verifier
    /// runs"). Now `--when-quiet` approves it and waits; without it the refusal names `--when-quiet`; a rollback refuses.
    @Test func aBusyNodeTakesASwitchWhenQuiet() {
        let worker = ["ttys004 (Worker · fix-login)"]
        #expect(SwitchGate.decide(command: "switch", target: Self.b, blockers: worker, whenQuiet: true, rollback: false) == .waitForQuiet)
        guard case .refused(let why) = SwitchGate.decide(command: "switch", target: Self.b, blockers: worker, whenQuiet: false, rollback: false) else {
            Issue.record("a busy switch went"); return
        }
        #expect(why.contains("no switch of builds while a worker or verifier runs") && why.contains("--when-quiet \(Self.b)"), "\(why)")
        #expect(SwitchGate.decide(command: "switch", target: Self.b, blockers: [], whenQuiet: false, rollback: false) == .go)
        if case .refused(let back) = SwitchGate.decide(command: "rollback", target: Self.a, blockers: worker, whenQuiet: true, rollback: true) {
            #expect(!back.contains("--when-quiet"), "\(back)")
        } else { Issue.record("a busy rollback went") }
    }

    // MARK: The pending switch, end to end

    /// A clock a test moves.
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var at = Date(timeIntervalSince1970: 1_796_500_000)
        var now: Date { lock.withLock { at } }
        func advance(_ seconds: TimeInterval) { lock.withLock { at = at.addingTimeInterval(seconds) } }
    }

    static func session(_ label: String, tty: String) -> HostSession {
        HostSession(id: UUID(), tty: tty, childPID: 1, cwd: "/nonexistent/shop", command: "sleep 600", label: label, agent: nil, title: "",
                    startedAt: Date(timeIntervalSince1970: 1_796_499_000), cols: 80, rows: 24, exit: nil)
    }

    /// install → pending → workers end → switch, on a fake clock with fake sessions: the leads are told when it is
    /// approved (before) and once the new build's server runs it (after); nothing switches while a worker runs; the
    /// new build's server reads the record the old one wrote.
    @Test func installThenPendingThenWorkersEndThenSwitch() throws {
        let clock = Clock()
        let told = Locked<[String]>([])
        let file = scratch.url("node-root").appendingPathComponent(PendingSwitches.fileName)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let old = PendingSwitches(file: file, now: { clock.now }, tell: { line in told.mutate { $0.append(line) } })
        let action = UUID().uuidString.lowercased()
        // The approval, before the install: every lead told, before anything switches.
        let pending = try old.approve(commit: Self.b, action: action, from: Self.a, within: 2 * 3600).get()
        #expect(pending.expires == clock.now.addingTimeInterval(2 * 3600))
        #expect(told.value.count == 1 && told.value[0].contains("approved switching the node to build \(Self.b.prefix(12))")
                && told.value[0].contains("hold off starting new workers"), "\(told.value)")
        #expect(old.shown()?.state == "approved")
        // The install recorded under it.
        #expect(old.bound(kind: "build.installed", args: ["commit": .string(Self.b), "pending": .string(action)]) == .bound(pending))
        old.installed()
        #expect(old.shown()?.state == "installed")
        // The wait: a lead and two workers; one worker ends after the first look, the other after the third.
        var sessions = [Self.session("Lead · shop", tty: "ttys001"), Self.session("Worker: fix-login", tty: "ttys004"),
                        Self.session("Verifier: fix-login", tty: "ttys005")]
        var looks = 0, lines: [String] = []
        let end = QuietWait.run(until: pending.expires, every: 60, look: {
            looks += 1
            if looks == 2 { sessions.remove(at: 1) }
            if looks == 4 { sessions.remove(at: 1) }
            let blockers = SwitchRequest.blockers(sessions)
            old.waiting(on: blockers)
            return .success(blockers)
        }, pause: { clock.advance($0) }, now: { clock.now }, say: { lines.append($0) })
        #expect(end == .quiet && looks == 4, "\(end) after \(looks) looks")
        #expect(lines.count == 2 && lines[0].contains("ttys004 (Worker: fix-login)") && !lines[1].contains("ttys004"), "said as it changed: \(lines)")
        #expect(told.value.count == 1, "nothing more told while it waited: \(told.value)")
        // The switch, under the approval: taken without a second one; the leads told it switches now.
        #expect(old.bound(kind: "build.switch", args: ["commit": .string(Self.b), "pending": .string(action)]) == .bound(old.current!))
        old.handingOver(Self.b)
        #expect(told.value.count == 2 && told.value[1].contains("switches to build \(Self.b.prefix(12))"), "\(told.value)")
        // The new build's server, from the same root: done, and every lead told after.
        clock.advance(30)
        let new = PendingSwitches(file: file, now: { clock.now }, tell: { line in told.mutate { $0.append(line) } })
        #expect(new.current?.phase == .switching)
        new.started(running: Self.b)
        #expect(new.current?.phase == .switched && new.shown()?.state == "switched")
        #expect(told.value.count == 3 && told.value[2].contains("The node switched to build \(Self.b.prefix(12)) (from \(Self.a.prefix(12)))"), "\(told.value)")
        // Its seal follows under the same approval; nothing else does.
        #expect(new.bound(kind: "build.seal", args: ["commit": .string(Self.b), "pending": .string(action)]) == .bound(new.current!))
        if case .refused = new.bound(kind: "build.switch", args: ["commit": .string(Self.b), "pending": .string(action)]) {} else { Issue.record("switched twice") }
        // Started again (a restart): told nothing more.
        new.started(running: Self.b)
        #expect(told.value.count == 3)
    }

    /// The approval binds exactly its commit, its action and its window: a different build needs its own approval; past
    /// the window it is refused (and the leads told it ended); a new approval replaces the old one.
    @Test func theApprovalIsBoundToItsCommitAndExpires() throws {
        let clock = Clock()
        let told = Locked<[String]>([])
        let pending = PendingSwitches(file: nil, now: { clock.now }, tell: { line in told.mutate { $0.append(line) } })
        let action = UUID().uuidString.lowercased()
        _ = try pending.approve(commit: Self.b, action: action, from: Self.a, within: nil).get()
        func bound(_ commit: String, _ named: String = action, kind: String = "build.switch") -> PendingSwitches.Bound {
            pending.bound(kind: kind, args: ["commit": .string(commit), "pending": .string(named)])
        }
        guard case .bound = bound(Self.b) else { Issue.record("its own commit refused"); return }
        guard case .refused(let other) = bound(Self.c) else { Issue.record("another build taken"); return }
        #expect(other.contains("a different build needs its own approval"), "\(other)")
        guard case .refused(let stranger) = bound(Self.b, UUID().uuidString.lowercased()) else { Issue.record("another action taken"); return }
        #expect(stranger.contains("no pending switch of the node's has that approval"), "\(stranger)")
        #expect(pending.bound(kind: "build.switch", args: ["commit": .string(Self.b)]) == .unbound, "none named: not bound, the dialog's")
        // Its window: just before, taken; at its end, refused, and the leads told.
        clock.advance(PendingSwitches.defaultWindow - 1)
        guard case .bound = bound(Self.b) else { Issue.record("refused inside its window"); return }
        clock.advance(1)
        guard case .refused(let expired) = bound(Self.b) else { Issue.record("taken past its window"); return }
        #expect(expired.contains("expired") && pending.current?.phase == .expired, "\(expired)")
        #expect(told.value.last?.contains("expired") == true && told.value.last?.contains("Start workers as usual") == true, "\(told.value)")
        // C needs its own approval: once given, C is taken and B's old approval isn't.
        let again = UUID().uuidString.lowercased()
        _ = try pending.approve(commit: Self.c, action: again, from: Self.a, within: 3600).get()
        guard case .bound = bound(Self.c, again) else { Issue.record("the new approval refused"); return }
        guard case .refused = bound(Self.b) else { Issue.record("the replaced approval taken"); return }
        // The window's limits.
        if case .success = pending.approve(commit: Self.b, action: UUID().uuidString, from: Self.a, within: PendingSwitches.longestWindow + 1) { Issue.record("a window past a day") }
        if case .success = pending.approve(commit: Self.a, action: UUID().uuidString, from: Self.a, within: nil) { Issue.record("the running build approved") }
    }

    /// The record is a file the user (so a session) can write: one read from it binds nothing, shows nothing and tells no
    /// lead until the vault's record of the user's requests vouches for it (`verify`); one it doesn't vouch for is dropped
    /// with its file. A start said meanwhile (the new build's server) applies once it is vouched for.
    @Test func aRecordReadFromTheFileBindsNothingUntilTheVaultVouchesForIt() throws {
        let clock = Clock()
        let told = Locked<[String]>([])
        let file = scratch.url("node-root").appendingPathComponent(PendingSwitches.fileName)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let action = UUID().uuidString.lowercased()
        let first = PendingSwitches(file: file, now: { clock.now }, tell: { _ in })
        _ = try first.approve(commit: Self.b, action: action, from: Self.a, within: 3600).get()
        first.handingOver(Self.b)
        let args: [String: NodeWire.Value] = ["commit": .string(Self.b), "pending": .string(action)]
        // Not vouched for: nothing bound or shown, the start told nobody, and the file gone.
        let forged = PendingSwitches(file: file, now: { clock.now }, tell: { line in told.mutate { $0.append(line) } }, verify: { _ in false })
        #expect(forged.awaitsVerification && forged.shown() == nil)
        if case .bound = forged.bound(kind: "build.seal", args: args) { Issue.record("an unverified record bound a follow-up") }
        forged.started(running: Self.b)
        #expect(forged.verifyLoaded() && forged.current == nil && !FileManager.default.fileExists(atPath: file.path) && told.value.isEmpty, "\(told.value)")
        // Vouched for, after the vault could first not be asked: the start said meanwhile applies, and the leads are told.
        first.handingOver(Self.b)
        let again = PendingSwitches(file: file, now: { clock.now }, tell: { _ in })
        _ = try again.approve(commit: Self.b, action: action, from: Self.a, within: 3600).get()
        again.handingOver(Self.b)
        let answers = Locked<[Bool?]>([nil, true])
        let vouched = PendingSwitches(file: file, now: { clock.now }, tell: { line in told.mutate { $0.append(line) } },
                                      verify: { _ in answers.value.isEmpty ? true : { var left = answers.value; let one = left.removeFirst(); answers.value = left; return one }() })
        vouched.started(running: Self.b)
        #expect(!vouched.verifyLoaded() && vouched.current == nil, "the vault not asked yet: nothing taken")
        #expect(vouched.verifyLoaded() && vouched.current?.phase == .switched, "\(String(describing: vouched.current))")
        #expect(told.value.count == 1 && told.value[0].contains("The node switched to build \(Self.b.prefix(12))"), "\(told.value)")
        if case .bound = vouched.bound(kind: "build.seal", args: args) {} else { Issue.record("the vouched record's seal refused") }
    }

    /// A handover asked and never completed (the node came back on the build before): the switch failed, every lead is
    /// told to start workers again; one never followed by any start ends at its window, told the same.
    @Test func aHandoverThatDidntCompleteEndsAndTheLeadsAreToldToStartWorkersAgain() throws {
        let clock = Clock()
        let told = Locked<[String]>([])
        let pending = PendingSwitches(file: nil, now: { clock.now }, tell: { line in told.mutate { $0.append(line) } })
        _ = try pending.approve(commit: Self.b, action: UUID().uuidString.lowercased(), from: Self.a, within: 3600).get()
        pending.handingOver(Self.b)
        pending.started(running: Self.a)
        #expect(pending.current?.phase == .failed && pending.shown()?.state == "failed")
        #expect(told.value.last?.contains("didn't complete: the node runs build \(Self.a.prefix(12)) still. Start workers as usual") == true, "\(told.value)")
        _ = try pending.approve(commit: Self.b, action: UUID().uuidString.lowercased(), from: Self.a, within: 3600).get()
        pending.handingOver(Self.b)
        // Past the window and the handover's longest wait after it (a handover asked in the window has that to complete).
        clock.advance(3600 + SwitchRequest.longestWait + 61)
        #expect(pending.shown()?.state == "failed" && told.value.last?.contains("Start workers as usual") == true, "\(told.value)")
    }

    /// The blind check of 2026-12-05, red before: a quiet moment found just before the window's end began the handover,
    /// and the next look after the window called it failed (recorded so in the vault, every lead told "didn't complete")
    /// while the new build was starting; its start then said nothing, the page showing "failed" with B running. Now a
    /// handover asked in the window has the handover's longest wait after it: the new build's start says it switched.
    @Test func aHandoverAskedAtTheWindowsEndIsntCalledFailedBeforeTheNewBuildStarts() throws {
        let clock = Clock()
        let told = Locked<[String]>([])
        let pending = PendingSwitches(file: nil, now: { clock.now }, tell: { line in told.mutate { $0.append(line) } })
        _ = try pending.approve(commit: Self.b, action: UUID().uuidString.lowercased(), from: Self.a, within: 3600).get()
        pending.installed()
        clock.advance(3600 - 10)
        pending.handingOver(Self.b)
        let toldBefore = told.value.count
        clock.advance(60)
        #expect(pending.shown()?.state == "switching", "\(String(describing: pending.current))")
        #expect(told.value.count == toldBefore, "\(told.value)")
        pending.started(running: Self.b)
        #expect(pending.current?.phase == .switched && pending.shown()?.state == "switched", "\(String(describing: pending.current))")
        #expect(told.value.last?.contains("The node switched to build \(Self.b.prefix(12))") == true, "\(told.value)")
        // The node's unit accepted under the approval after it (its seal), the window past.
        if case .bound = pending.bound(kind: "build.seal", args: ["commit": .string(Self.b), "pending": .string(pending.current!.action)]) {} else {
            Issue.record("the seal after a switch completed past the window was refused")
        }
    }
}
