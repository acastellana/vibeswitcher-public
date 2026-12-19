import Foundation
import Testing
import VibeCore
import VibeNode
import VibePlatform

/// The install's build record (the start plan's S4a, ST-D13): `BuildRecord.write` in process, on scratch build folders,
/// and the command line's unlisted `install-record` that `scripts/install-node.sh` runs from the just-built binary.
/// Nothing here reads or writes the account's builds folder. The Mac runs these.
struct InstallTests {
    private let scratch = Scratch()

    static let commit = String(repeating: "a", count: 40)
    static let other = String(repeating: "b", count: 40)
    static let swift = "Swift version 6.4.2 (swift-6.4.2-RELEASE)\nTarget: x86_64-unknown-linux-gnu"
    static let resolved = Data(#"{"pins":[],"version":3}"#.utf8)

    /// A scratch builds folder holding `<name>/bin/` with `programs` (name to bytes) in it: the build folder's path.
    private func buildFolder(named name: String = InstallTests.commit, programs: [String: Data]) throws -> String {
        let folder = scratch.url("builds").appendingPathComponent(name)
        let bin = folder.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for (program, bytes) in programs {
            try bytes.write(to: bin.appendingPathComponent(program))
        }
        return folder.path
    }

    private func record(_ folder: String, commit: String = InstallTests.commit) -> Result<BuildInfo, StartRefusal> {
        BuildRecord.write(folder: folder, commit: commit, swiftVersionOutput: Self.swift, resolved: Self.resolved)
    }

    private func recordFile(_ folder: String) -> String { (folder as NSString).appendingPathComponent(BuildInfo.fileName) }

    /// Creates `folder/bin/<name>` by its raw bytes, holding `bytes`: false when the filesystem won't hold that name as a
    /// new entry (the Mac's APFS refuses a name that isn't UTF-8 and takes an NFC and an NFD spelling as one name).
    private func createRaw(in folder: String, name: [UInt8], bytes: Data) -> Bool {
        let bin = Sys.open((folder as NSString).appendingPathComponent("bin"), O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard bin >= 0 else { return false }
        defer { Sys.close(bin) }
        let fd = openat(bin, name.map { CChar(bitPattern: $0) } + [0], O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        defer { Sys.close(fd) }
        return bytes.withUnsafeBytes { Sys.write(fd, $0.baseAddress, $0.count) } == bytes.count
    }

    @Test func aRecordForAFolderNamedOtherThanItsCommitIsRefused() throws {
        let programs = ["vibeswitcher-host": Data("host".utf8)]
        // Another commit's folder: refused, naming both, and nothing written.
        let folder = try buildFolder(programs: programs)
        guard case let .failure(refusal) = record(folder, commit: Self.other) else {
            Issue.record("a folder named \(Self.commit) took a record of \(Self.other)")
            return
        }
        #expect(refusal.text.contains(Self.commit) && refusal.text.contains(Self.other), "\(refusal)")
        #expect(!FileManager.default.fileExists(atPath: recordFile(folder)))

        // A name that only starts with the commit, or a commit that isn't 40 lowercase hex digits: refused too.
        for name in [Self.commit + "-old", Self.commit + ".partial.x", "x" + Self.commit] {
            let named = try buildFolder(named: name, programs: programs)
            #expect(throws: StartRefusal.self, "\(name)") { try record(named).get() }
            #expect(!FileManager.default.fileExists(atPath: recordFile(named)), "\(name)")
        }
        for commit in [String(repeating: "A", count: 40), String(repeating: "a", count: 39), "HEAD"] {
            let named = try buildFolder(named: commit, programs: programs)
            #expect(throws: StartRefusal.self, "\(commit)") { try record(named, commit: commit).get() }
            #expect(!FileManager.default.fileExists(atPath: recordFile(named)), "\(commit)")
        }

        // Its own name takes it, and so does the install's staging name (`<commit>.partial`, renamed to `<commit>`
        // after the record: S4b), with a trailing slash or none.
        let own = try buildFolder(programs: programs)
        #expect(try record(own + "/").get().commit == Self.commit)
        let staged = try buildFolder(named: Self.commit + ".partial", programs: programs)
        #expect(try record(staged).get().commit == Self.commit)
        #expect(FileManager.default.fileExists(atPath: recordFile(staged)))
    }

    @Test func aRecordHashesEveryProgramAndRefusesALink() throws {
        // `abc`'s SHA-256 (FIPS 180-2's first example), and two other programs, a hidden one among them.
        let programs = ["vibeswitcher-host": Data("abc".utf8), "vibeswitcher": Data("cli".utf8), ".hidden": Data()]
        let folder = try buildFolder(programs: programs)
        let info = try record(folder).get()
        #expect(info.binaries.count == 3, "\(info.binaries)")
        #expect(info.binaries["vibeswitcher-host"] == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        for (name, bytes) in programs { #expect(info.binaries[name] == BuildInfo.sha256(of: bytes), "\(name)") }
        #expect(!info.binaries.keys.contains(BuildInfo.fileName))

        // A link in `bin/` (to a program beside it, or to one outside): refused, naming it; nothing written.
        let bin = (folder as NSString).appendingPathComponent("bin")
        for (name, target) in [("vibeswitcher-mcp", "vibeswitcher-host"), ("vibeswitcher-hook", "/bin/sh")] {
            let linked = try buildFolder(programs: programs)
            let linkedBin = (linked as NSString).appendingPathComponent("bin")
            try FileManager.default.createSymbolicLink(atPath: (linkedBin as NSString).appendingPathComponent(name), withDestinationPath: target)
            guard case let .failure(refusal) = record(linked) else {
                Issue.record("a link \(name) -> \(target) in bin/ was recorded")
                continue
            }
            #expect(refusal.text.contains(name), "\(refusal)")
            #expect(refusal.exitCode == 77, "\(refusal.exitCode)")
            #expect(!FileManager.default.fileExists(atPath: recordFile(linked)))
        }
        // A FIFO in `bin/`, which opens without a writer and reads as nothing: not a regular file, refused, naming it.
        let piped = try buildFolder(programs: programs)
        #expect(mkfifo((piped as NSString).appendingPathComponent("bin/fifo"), 0o600) == 0, "mkfifo: errno \(errno)")
        switch record(piped) {
        case .success(let recorded): Issue.record("a FIFO in bin/ was recorded: \(recorded.binaries)")
        case .failure(let refusal): #expect(refusal.text.contains("fifo") && refusal.exitCode == 77, "\(refusal) \(refusal.exitCode)")
        }
        #expect(!FileManager.default.fileExists(atPath: recordFile(piped)))
        // A name that isn't UTF-8 (where the filesystem holds one): refused, not recorded under a name it doesn't have.
        let mangled = try buildFolder(programs: programs)
        if createRaw(in: mangled, name: [UInt8(ascii: "n"), 0xff], bytes: Data("n".utf8)) {
            guard case let .failure(refusal) = record(mangled) else {
                Issue.record("a name that isn't UTF-8 was recorded")
                return
            }
            #expect(refusal.text.contains("UTF-8") && refusal.exitCode == 77, "\(refusal) \(refusal.exitCode)")
            #expect(!FileManager.default.fileExists(atPath: recordFile(mangled)))
        }
        // Two names with different bytes that Swift compares as equal (an NFC and an NFD "café", where the filesystem
        // holds both): one key would stand for two files, paired with the other's hash. Refused.
        let twins = try buildFolder(programs: programs)
        if createRaw(in: twins, name: Array("caf\u{e9}".utf8), bytes: Data("one".utf8)),
           createRaw(in: twins, name: Array("cafe\u{301}".utf8), bytes: Data("two".utf8)) {
            switch record(twins) {
            case .success(let recorded): Issue.record("two files were recorded as \(recorded.binaries.count - programs.count) entry: \(recorded.binaries)")
            case .failure(let refusal): #expect(refusal.text.contains("caf") && refusal.exitCode == 77, "\(refusal) \(refusal.exitCode)")
            }
            #expect(!FileManager.default.fileExists(atPath: recordFile(twins)))
        }
        // A folder in `bin/`: not a regular file either.
        let nested = try buildFolder(programs: programs)
        try FileManager.default.createDirectory(atPath: (nested as NSString).appendingPathComponent("bin/sub"), withIntermediateDirectories: false)
        #expect(throws: StartRefusal.self) { try record(nested).get() }
        #expect(!FileManager.default.fileExists(atPath: recordFile(nested)))

        // `bin/` itself a link, the build folder a link, and no `bin/`: refused.
        let linkedFolder = scratch.url("builds").appendingPathComponent(Self.commit)
        try FileManager.default.createDirectory(at: linkedFolder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: linkedFolder.appendingPathComponent("bin").path, withDestinationPath: bin)
        #expect(throws: StartRefusal.self) { try record(linkedFolder.path).get() }
        let outer = scratch.url("builds")
        try FileManager.default.createDirectory(at: outer, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: outer.appendingPathComponent(Self.commit).path, withDestinationPath: folder)
        #expect(throws: StartRefusal.self) { try record(outer.appendingPathComponent(Self.commit).path).get() }
        let empty = scratch.url("builds").appendingPathComponent(Self.commit)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        #expect(throws: StartRefusal.self) { try record(empty.path).get() }
        #expect(throws: StartRefusal.self) { try record(try buildFolder(programs: [:])).get() }
    }

    @Test func aRecordNamesItsToolchainAndResolvedFile() throws {
        let folder = try buildFolder(programs: ["vibeswitcher-host": Data("host".utf8), "vibeswitcher-server": Data("server".utf8)])
        let info = try record(folder).get()
        #expect(info.format == BuildInfo.format)
        #expect(info.commit == Self.commit)
        #expect(info.swift == Self.swift)
        #expect(info.resolved == BuildInfo.sha256(of: Self.resolved))
        // Written as `BuildInfo` encodes it, private to the user, and read back whole by `BuildInfo.read`.
        let file = recordFile(folder)
        #expect(FileManager.default.contents(atPath: file) == info.encoded)
        let mode = try #require(try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? NSNumber)
        #expect(mode.intValue & 0o077 == 0, "build-info is \(String(mode.intValue, radix: 8))")
        #expect(try BuildInfo.read(buildFolder: folder).get() == info)

        // No toolchain text: refused, nothing written.
        let blank = try buildFolder(programs: ["vibeswitcher-host": Data("host".utf8)])
        #expect(throws: StartRefusal.self) {
            try BuildRecord.write(folder: blank, commit: Self.commit, swiftVersionOutput: " \n", resolved: Self.resolved).get()
        }
        #expect(!FileManager.default.fileExists(atPath: recordFile(blank)))
    }

    /// A disk failure (a program that can't be opened, a `build-info` that can't be written) exits 1, `StartRefusal`'s
    /// failure, not 77, which is for a build that isn't the shape the record vouches for.
    @Test func aRecordThatCantBeReadOrWrittenIsAFailureNotARefusal() throws {
        let programs = ["vibeswitcher-host": Data("host".utf8)]
        // A program the user can't open.
        let locked = try buildFolder(programs: programs)
        let program = (locked as NSString).appendingPathComponent("bin/vibeswitcher-host")
        #expect(chmod(program, 0) == 0)
        defer { chmod(program, 0o600) }
        if Sys.open(program, O_RDONLY | O_CLOEXEC) < 0 {
            guard case let .failure(refusal) = record(locked) else {
                Issue.record("a program that can't be opened was recorded")
                return
            }
            #expect(refusal.exitCode == 1, "\(refusal) \(refusal.exitCode)")
        }
        #expect(!FileManager.default.fileExists(atPath: recordFile(locked)))

        // A build folder `build-info` can't be written in.
        let readOnly = try buildFolder(programs: programs)
        #expect(chmod(readOnly, 0o555) == 0)
        defer { chmod(readOnly, 0o755) }
        if access(readOnly, W_OK) != 0 {
            guard case let .failure(refusal) = record(readOnly) else {
                Issue.record("a record was written into a read-only folder")
                return
            }
            #expect(refusal.text.contains(BuildInfo.fileName) && refusal.exitCode == 1, "\(refusal) \(refusal.exitCode)")
        }
        #expect(!FileManager.default.fileExists(atPath: recordFile(readOnly)))
    }

    @Test func theInstalledNamesAreTheBuildsPrograms() {
        #expect(BuildRecord.installedNames == ["vibeswitcher-host", "vibeswitcher-server", "vibeswitcher", "vibeswitcher-hook", "vibeswitcher-mcp"])
        #expect(BuildRecord.installedNames.contains(BuildInfo.host) && BuildRecord.installedNames.contains(BuildInfo.server))
    }

    /// The command line's `install-record`, run as built: it writes what `BuildRecord.write` writes, from the files it
    /// is given; a misuse exits 64, a refusal 77 and a failure 1 (`StartRefusal`'s), each writing nothing; and the usage
    /// text doesn't list it.
    @Test func theCommandLineWritesTheRecord() async throws {
        let home = scratch.url("home")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("home"), withIntermediateDirectories: true)
        let environment = scratchEnvironment(home)
        let folder = try buildFolder(programs: ["vibeswitcher-host": Data("host".utf8), "vibeswitcher": Data("cli".utf8)])
        let inputs = scratch.url("inputs")
        try FileManager.default.createDirectory(at: inputs, withIntermediateDirectories: true)
        let version = inputs.appendingPathComponent("swift-version"), resolvedFile = inputs.appendingPathComponent("Package.resolved")
        // As `swift --version > F` writes it: with its line end, which the record leaves out.
        try Data((Self.swift + "\n").utf8).write(to: version)
        try Self.resolved.write(to: resolvedFile)
        let arguments = ["install-record", folder, "--commit", Self.commit, "--swift-version-output", version.path, "--resolved", resolvedFile.path]

        for misuse in [["install-record"], ["install-record", folder, "--commit", Self.commit], arguments + ["--extra"],
                       ["install-record", folder, "--commit", Self.commit, "--swift-version-output", version.path, "--resolved"]] {
            let ran = try await run(commandLine, misuse, environment: environment)
            #expect(ran.status == 64, "\(misuse): \(ran.status) \(ran.errors)")
        }
        let refused = try await run(commandLine, ["install-record", folder, "--commit", Self.other, "--swift-version-output", version.path,
                                                  "--resolved", resolvedFile.path], environment: environment)
        #expect(refused.status == 77, "\(refused.status) \(refused.errors)")
        #expect(refused.errors.contains(Self.other), "\(refused.errors)")
        // An input that can't be read is a failure (1); one that is a link, or a FIFO, is refused (77).
        let unreadable = try await run(commandLine, ["install-record", folder, "--commit", Self.commit, "--swift-version-output",
                                                     inputs.appendingPathComponent("missing").path, "--resolved", resolvedFile.path], environment: environment)
        #expect(unreadable.status == 1, "\(unreadable.status) \(unreadable.errors)")
        let linkedInput = inputs.appendingPathComponent("linked"), fifoInput = inputs.appendingPathComponent("fifo")
        try FileManager.default.createSymbolicLink(at: linkedInput, withDestinationURL: version)
        #expect(mkfifo(fifoInput.path, 0o600) == 0, "mkfifo: errno \(errno)")
        for input in [linkedInput, fifoInput] {
            let refusedInput = try await run(commandLine, ["install-record", folder, "--commit", Self.commit, "--swift-version-output",
                                                           input.path, "--resolved", resolvedFile.path], environment: environment)
            #expect(refusedInput.status == 77, "\(input.lastPathComponent): \(refusedInput.status) \(refusedInput.errors)")
        }
        #expect(!FileManager.default.fileExists(atPath: recordFile(folder)))

        let ran = try await run(commandLine, arguments, environment: environment)
        #expect(ran.status == 0, "\(ran.status) \(ran.errors)")
        let info = try BuildInfo.read(buildFolder: folder).get()
        #expect(info.commit == Self.commit && info.swift == Self.swift && info.resolved == BuildInfo.sha256(of: Self.resolved))
        #expect(info.binaries == ["vibeswitcher-host": BuildInfo.sha256(of: Data("host".utf8)), "vibeswitcher": BuildInfo.sha256(of: Data("cli".utf8))])

        let help = try await run(commandLine, ["help"], environment: environment)
        #expect(help.status == 0)
        #expect(!help.output.contains("install-record"), "\(help.output)")
    }
}

/// `scripts/install-node.sh` (the start plan's S4b, ST-D8 to ST-D12), run whole on a synthetic repository: one commit of
/// the working copy's script, its libraries, `Resources/bin/vs-*`, `.swift-version` and `Package.resolved`, in a scratch
/// bare "origin" that serves a commit by its hash as GitHub does, a scratch clone as `--repo`, and a stand-in `gh` that
/// answers from canned JSON and records each call's arguments and environment. Every run passes `--prefix <scratch>`,
/// `--gh <stand-in>` and `--test-origin <scratch origin>`: nothing reaches GitHub, the user's token or the account's
/// builds folder. The runs that get past CI pass the debug products (`--test-products`), which the link check refuses
/// (RUNPATH into swiftly): the static products' cases are S4c's. Linux only: the script's tools (`readelf`, the loader's
/// `--list`, `getent`, `flock`) are Linux's. The cases are `InstallTests`' own, so the security document names them as
/// `InstallTests.<case>`; the fixture is `InstallScript`'s.
extension InstallTests {
    /// The world: the working repository's one commit (`extra` files beside the working copy's), pushed to a bare
    /// origin's `v2` that serves reachable commits by hash, its clone, the stand-in `gh` (answering that the owner pushed
    /// the commit to v2 and both runners passed it) and a prefix not yet made. With `repository`, the working repository is a `git clone
    /// --no-local` of it instead, its HEAD as `v2`, and the commit is the working copy's files committed on top of it.
    fileprivate func world(extra: [String: String] = [:], repository: URL? = nil) async throws -> InstallScript.World {
        typealias World = InstallScript.World
        let root = scratch.url("install")
        let world = World(root: root, work: root.appendingPathComponent("work"), origin: root.appendingPathComponent("origin.git"),
                          clone: root.appendingPathComponent("clone"), standIn: root.appendingPathComponent("gh"),
                          prefix: root.appendingPathComponent("builds"), base: "")
        for folder in [world.work, world.gitHome, world.home, world.standIn.appendingPathComponent("calls")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        var files = extra
        let workingCopy = InstallScript.workingCopy
        let copied = ["scripts/install-node.sh", ".swift-version", "Package.resolved"]
            + (try FileManager.default.contentsOfDirectory(atPath: workingCopy.appendingPathComponent("scripts/lib").path))
            .filter { $0.hasSuffix(".sh") }.map { "scripts/lib/" + $0 }
            + (try FileManager.default.contentsOfDirectory(atPath: workingCopy.appendingPathComponent("Resources/bin").path))
            .filter { $0.hasPrefix("vs-") }.map { "Resources/bin/" + $0 }
        for path in copied {
            files[path] = try String(contentsOf: workingCopy.appendingPathComponent(path), encoding: .utf8)
        }
        if let repository {
            try await InstallScript.git(["clone", "-q", "--no-local", repository.path, world.work.path], in: root, home: world.gitHome)
            try await world.git(["checkout", "-q", "-B", "v2"])
        } else {
            try await world.git(["init", "-q", "-b", "v2"])
        }
        let base = try await world.commit(files, message: "base")
        try await InstallScript.git(["init", "-q", "--bare", world.origin.path], in: root, home: world.gitHome)
        try await world.git(["config", "uploadpack.allowReachableSHA1InWant", "true"], in: world.origin)
        try await world.git(["push", "-q", "file://" + world.origin.path, "v2:v2"])
        try await InstallScript.git(["clone", "-q", "-b", "v2", "file://" + world.origin.path, world.clone.path], in: root, home: world.gitHome)
        try ScratchNode.script("""
            #!/bin/sh
            d='\(world.standIn.path)'
            c=$(/usr/bin/mktemp -d "$d/calls/call.XXXXXX") || exit 70
            printf '%s\\n' "$@" > "$c/args"
            /usr/bin/env > "$c/env"
            case "$1" in
              auth) printf '%s\\n' '\(InstallScript.token)' ;;
              api)
                # By the path asked for: the push log of v2 (`--paginate`: one page here), the runs of a commit, a compare.
                for a in "$@"; do
                  case "$a" in
                    repos/*/activity*) /bin/cat "$d/activity.json"; exit $? ;;
                    repos/*/actions/runs*) /bin/cat "$d/runs-rest.json"; exit $? ;;
                    repos/*/compare/*) /bin/cat "$d/compare.json"; exit $? ;;
                  esac
                done
                exit 1 ;;
              run)
                # An installer from before the voucher (3188e974's) lists the runs with `gh run list`.
                # gh 2.45's own check (`gh run list --json` with no list prints these): an unknown field is exit 1.
                fields=""; prev=""
                for a in "$@"; do [ "$prev" = --json ] && fields=$a; prev=$a; done
                for f in $(printf '%s' "$fields" | /usr/bin/tr ',' ' '); do
                  case " conclusion createdAt databaseId displayTitle event headBranch headSha name number startedAt status updatedAt url workflowDatabaseId workflowName " in
                    *" $f "*) ;;
                    *) printf 'Unknown JSON field: "%s"\n' "$f" >&2; exit 1 ;;
                  esac
                done
                /bin/cat "$d/runs.json" ;;
              *) exit 1 ;;
            esac

            """, at: world.gh)
        let made = World(root: root, work: world.work, origin: world.origin, clone: world.clone, standIn: world.standIn,
                         prefix: world.prefix, base: base)
        try made.passing(base)
        return made
    }

    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func anInstallFromADirtyTreeIsRefused() async throws {
        let world = try await world()
        // A tracked file changed.
        try "0.0.0\n".write(to: world.clone.appendingPathComponent(".swift-version"), atomically: true, encoding: .utf8)
        let changed = try await world.install(try world.arguments(world.base, products: true))
        #expect(changed.status == 65, "\(changed.status) \(changed.errors)")
        #expect(changed.errors.contains(".swift-version"), "\(changed.errors)")
        try await world.git(["checkout", "--", ".swift-version"], in: world.clone)

        // An untracked file under Sources/.
        let sources = world.clone.appendingPathComponent("Sources")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        try "let planted = 1\n".write(to: sources.appendingPathComponent("Planted.swift"), atomically: true, encoding: .utf8)
        let untracked = try await world.install(try world.arguments(world.base, products: true))
        #expect(untracked.status == 65, "\(untracked.status) \(untracked.errors)")
        #expect(untracked.errors.contains("Sources/Planted.swift"), "\(untracked.errors)")

        // Neither asked gh anything, nor made the prefix.
        #expect(try world.calls().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: world.prefix.path))
    }

    /// `--repo none` (`vibeswitcher update`'s): no courtesy check, whatever the folder it runs in: a dirty clone beside
    /// it stops nothing, and the install runs on (to the link check, as every install of the debug products here).
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func noRepoRunsWithoutTheCourtesyCheck() async throws {
        let world = try await world()
        try "0.0.0\n".write(to: world.clone.appendingPathComponent(".swift-version"), atomically: true, encoding: .utf8)
        var arguments = try world.arguments(world.base, products: true)
        let at = try #require(arguments.firstIndex(of: "--repo"))
        arguments[at + 1] = "none"
        let ran = try await world.install(arguments)
        #expect(ran.status == 69, "\(ran.status) \(ran.errors)")
        #expect(try !world.calls().isEmpty, "gh was never asked: the courtesy check stopped it")
    }

    /// The courtesy check ignores what the user's own `git status` ignores under the HOME it runs with: the
    /// `core.excludesFile` of `~/.gitconfig`, else `~/.config/git/ignore`. A file neither lists is still refused.
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func theAccountsOwnIgnoreFileIsHonouredByTheCleanCheck() async throws {
        let world = try await world()
        let idea = world.clone.appendingPathComponent(".idea")
        try FileManager.default.createDirectory(at: idea, withIntermediateDirectories: true)
        try "<project/>\n".write(to: idea.appendingPathComponent("workspace.xml"), atomically: true, encoding: .utf8)
        let refused = try await world.install(try world.arguments(world.base, products: true))
        #expect(refused.status == 65 && refused.errors.contains(".idea/workspace.xml"), "\(refused.status) \(refused.errors)")

        // core.excludesFile in ~/.gitconfig, by a ~/ path.
        try "[core]\n\texcludesFile = ~/global-ignore\n".write(to: world.home.appendingPathComponent(".gitconfig"), atomically: true, encoding: .utf8)
        try ".idea/\n".write(to: world.home.appendingPathComponent("global-ignore"), atomically: true, encoding: .utf8)
        let configured = try await world.install(try world.arguments(world.base, products: true))
        // Past the courtesy check, the debug products stop at the link check.
        #expect(configured.status == 69, "\(configured.status) \(configured.errors)")

        // No core.excludesFile: ~/.config/git/ignore.
        try FileManager.default.removeItem(at: world.home.appendingPathComponent(".gitconfig"))
        let xdg = world.home.appendingPathComponent(".config/git")
        try FileManager.default.createDirectory(at: xdg, withIntermediateDirectories: true)
        try ".idea/\n".write(to: xdg.appendingPathComponent("ignore"), atomically: true, encoding: .utf8)
        let defaulted = try await world.install(try world.arguments(world.base, products: true))
        #expect(defaulted.status == 69, "\(defaulted.status) \(defaulted.errors)")

        // A file it doesn't list is still dirt.
        try "x\n".write(to: world.clone.appendingPathComponent("planted"), atomically: true, encoding: .utf8)
        let planted = try await world.install(try world.arguments(world.base, products: true))
        #expect(planted.status == 65 && planted.errors.contains("planted"), "\(planted.status) \(planted.errors)")
    }

    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func aCommitNotOnOriginV2IsRefused() async throws {
        let world = try await world()
        // A commit on another branch of the origin, not reachable from its v2.
        try await world.git(["checkout", "-q", "-b", "elsewhere"])
        let elsewhere = try await world.commit(["ELSEWHERE": "not on v2\n"], message: "elsewhere")
        try await world.git(["push", "-q", "file://" + world.origin.path, "elsewhere:elsewhere"])
        try world.passing(elsewhere)
        let refused = try await world.install(try world.arguments(elsewhere, products: true))
        #expect(refused.status == 67, "\(refused.status) \(refused.errors)")
        #expect(refused.errors.contains("isn't on v2"), "\(refused.errors)")
        #expect(world.prefixIsEmpty)

        // And GitHub's compare saying anything but identical or ahead, for a commit git finds on v2; an answer of two
        // lines is still refused on one.
        for status in ["diverged", "behind", #"two\nlines"#] {
            try world.answers(compare: status, runs: [InstallScript.World.ciRun("v2 linux", on: world.base, id: 10),
                                                      InstallScript.World.ciRun("v2 macos", on: world.base, id: 11)])
            let compared = try await world.install(try world.arguments(world.base, products: true))
            #expect(compared.status == 67, "\(status): \(compared.status) \(compared.errors)")
            #expect(compared.errors.contains(status.components(separatedBy: #"\n"#)[0]), "\(compared.errors)")
            #expect(compared.errors.split(separator: "\n").count == 1, "a refusal of more than one line: \(compared.errors)")
        }
        #expect(world.prefixIsEmpty)
    }

    /// The voucher (VoucherRuleTests holds the rule's every case): refused (67), each in one line, a commit on v2 the
    /// owner never pushed as a tip though both runs passed it, another actor's push, a force-push, a failed full run (the
    /// newest of a workflow's runs); taken, as far as `--check-only` goes, a pushed tip with no run, a run still going,
    /// only selected runs. A read that fails refuses (1).
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func aCommitTheOwnerDidntPushOrWithAFailedFullRunIsRefused() async throws {
        let world = try await world()
        let commit = world.base
        typealias World = InstallScript.World
        let green = [World.ciRun("v2 linux", on: commit, id: 10), World.ciRun("v2 macos", on: commit, id: 11)]
        let tip = String(repeating: "e", count: 40)
        let refusals: [(String, [String], [[String: Any]], String)] = [
            ("inside a push", [VoucherRuleTests.entry(tip, before: commit)], green, "was never the tip of a push to v2 by the repository's owner (acastellana)"),
            ("another actor", [VoucherRuleTests.entry(commit, actor: "someone-else")], green, "was pushed to v2 by someone-else, not by the repository's owner"),
            ("a force-push", [VoucherRuleTests.entry(commit, type: "force_push")], green, "was force-pushed to v2"),
            ("v2 linux failed", [VoucherRuleTests.entry(commit)], [World.ciRun("v2 linux", on: commit, id: 10, conclusion: "failure"),
                                                                  World.ciRun("v2 macos", on: commit, id: 11)], "v2 linux's latest finished full run"),
            ("a newer failure over an older success", [VoucherRuleTests.entry(commit)],
             [World.ciRun("v2 macos", on: commit, id: 13, conclusion: "failure"), World.ciRun("v2 linux", on: commit, id: 10),
              World.ciRun("v2 macos", on: commit, id: 11)], "v2 macos's latest finished full run on \(commit.prefix(12)) (run 13) ended failure"),
        ]
        for (what, entries, runs, said) in refusals {
            try world.pushes(entries)
            try world.answers(runs: runs)
            let refused = try await world.install(try world.arguments(commit, products: true))
            #expect(refused.status == 67, "\(what): \(refused.status) \(refused.errors)")
            #expect(refused.errors.contains(said) && refused.errors.split(separator: "\n").count == 1, "\(what): \(refused.errors)")
        }
        let taken: [(String, [[String: Any]])] = [
            ("no run", []),
            ("a run still going", [World.ciRun("v2 linux", on: commit, id: 10, status: "in_progress", conclusion: "")]),
            // Selected runs (only the tests a branch's changes can affect) are other workflows, never read.
            ("only selected runs, failed", [World.ciRun("v2 linux selected", on: commit, id: 20, conclusion: "failure"),
                                            World.ciRun("v2 macos selected", on: commit, id: 21, conclusion: "failure")]),
        ]
        for (what, runs) in taken {
            try world.pushes([VoucherRuleTests.entry(commit)])
            try world.answers(runs: runs)
            let checked = try await world.install(try world.arguments(commit, products: true) + ["--check-only"])
            #expect(checked.status == 0 && checked.output.contains("  ok   on v2, and pushed there as its tip by the repository's owner (acastellana)"),
                    "\(what): \(checked.status) \(checked.output)\(checked.errors)")
        }
        // A push log GitHub couldn't give: refused, nothing installed without it.
        try Data(#"{"message":"Bad credentials"}"#.utf8).write(to: world.pushLog)
        try world.answers(runs: green)
        let unread = try await world.install(try world.arguments(commit, products: true))
        #expect(unread.status == 1 && unread.errors.contains("GitHub's push log of v2 isn't a list of entries"), "\(unread.status) \(unread.errors)")
        #expect(world.prefixIsEmpty)
    }

    /// The installed build's installer judges the next commit: one from before the voucher (3188e974's) still asks for
    /// both CI runs, so the commit that carries the voucher, pushed by the owner with no run, is refused by it (67) until
    /// the pair is started on it by hand and passes.
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func anInstallerFromBeforeTheVoucherStillAsksForBothRuns() async throws {
        let world = try await world()
        let (_, next) = try await stuckNode(world)
        let products = try productsOf(world, "/usr/bin/openssl")
        let current = world.prefix.appendingPathComponent("current/Resources/install-node.sh")
        try world.answers(runs: [])
        let refused = try await world.install([next, "--repo", "none"] + testFlags(world, products), script: current)
        #expect(refused.status == 67 && refused.errors.contains("CI: v2 linux's latest run on \(next) is no run, not completed/success"),
                "\(refused.status) \(refused.errors)")
    }

    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func ghRunsWithNothingFromTheUsersEnvironmentOrConfig() async throws {
        let world = try await world()
        let config = world.home.appendingPathComponent(".config/gh")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        try "http_unix_socket: \(world.root.path)/gh.sock\n".write(to: config.appendingPathComponent("config.yml"), atomically: true, encoding: .utf8)
        let users = ["GH_TOKEN": "the-users-token", "GH_REPO": "someone/else", "GITHUB_TOKEN": "the-users-other-token",
                     "HTTPS_PROXY": "http://127.0.0.1:9", "SSL_CERT_FILE": world.root.appendingPathComponent("certs.pem").path]
        let ran = try await world.install(try world.arguments(world.base, products: true), environment: users)
        #expect(ran.status == 69, "\(ran.status) \(ran.errors)")

        let calls = try world.calls()
        #expect(calls.count == 4, "\(calls.map(\.arguments))")
        // Only these: what the script gives (env -i), and what the stand-in's own shell adds.
        let allowed: Set<String> = ["HOME", "PATH", "GH_CONFIG_DIR", "GH_TOKEN", "GH_PROMPT_DISABLED", "GH_NO_UPDATE_NOTIFIER", "PWD", "OLDPWD", "SHLVL", "_"]
        let account = InstallScript.accountHome()
        for call in calls {
            #expect(Set(call.environment.keys).isSubset(of: allowed), "\(call.arguments): \(call.environment.keys.sorted())")
            #expect(call.environment["PATH"] == "/usr/bin:/bin")
            for name in users.keys where name != "GH_TOKEN" { #expect(call.environment[name] == nil, "\(name) reached gh") }
            #expect(call.environment["GH_TOKEN"] != users["GH_TOKEN"])
            guard call.arguments.first != "auth" else {
                // The token, read once from gh's own store of the account's home: no network call, no -R.
                #expect(call.arguments == ["auth", "token", "-h", "github.com"])
                #expect(call.environment["HOME"] == account && call.environment["GH_TOKEN"] == nil && call.environment["GH_CONFIG_DIR"] == nil,
                        "\(call.environment)")
                continue
            }
            #expect(call.environment["GH_TOKEN"] == InstallScript.token)
            // HOME and GH_CONFIG_DIR: folders no process of the user can make or write (a config.yml there, with an
            // http_unix_socket, would answer the CI check), so gh reads no configuration at all.
            let home = try #require(call.environment["HOME"]), configDir = try #require(call.environment["GH_CONFIG_DIR"])
            for folder in [home, configDir] {
                #expect(!folder.hasPrefix(world.home.path) && !folder.hasPrefix(account + "/"), "\(folder)")
                #expect(!InstallScript.userCanCreateOrWrite(folder), "the user can make or write gh's \(folder)")
            }
            let named = zip(call.arguments, call.arguments.dropFirst()).contains { $0 == ("-R", InstallScript.repository) }
                || call.arguments.contains { $0.hasPrefix("repos/\(InstallScript.repository)/") }
            #expect(named, "\(call.arguments)")
        }
        #expect(calls.filter { $0.arguments.first == "auth" }.count == 1)
        #expect(calls.contains { $0.arguments.starts(with: ["api", "repos/\(InstallScript.repository)/compare/\(world.base)...v2"]) })
        #expect(calls.contains { $0.arguments == ["api", "--paginate", "repos/\(InstallScript.repository)/activity?ref=refs/heads/v2&per_page=100"] })
        #expect(calls.contains { $0.arguments == ["api", "repos/\(InstallScript.repository)/actions/runs?head_sha=\(world.base)&per_page=100"] })
    }

    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func aToolchainTheUserCanWriteIsRefused() async throws {
        let world = try await world()
        var toolchains = [world.root.appendingPathComponent("toolchain").path]
        try FileManager.default.createDirectory(atPath: toolchains[0] + "/usr/bin", withIntermediateDirectories: true)
        let swiftly = InstallScript.accountHome() + "/.local/share/swiftly"
        if FileManager.default.fileExists(atPath: swiftly) { toolchains.append(swiftly) }
        for toolchain in toolchains {
            // No --test-products: the toolchain is checked. An origin that isn't there: a fetch would fail (1).
            let arguments = [world.base, "--prefix", world.prefix.path, "--repo", world.clone.path, "--gh", world.gh.path,
                             "--test-origin", "file://" + world.root.appendingPathComponent("no-origin.git").path, "--toolchain", toolchain]
            let refused = try await world.install(arguments)
            #expect(refused.status == 68, "\(toolchain): \(refused.status) \(refused.errors)")
            #expect(refused.errors.contains(toolchain), "\(refused.errors)")
        }
        #expect(try world.calls().isEmpty, "gh was asked before the toolchain's check")
        #expect(!FileManager.default.fileExists(atPath: world.prefix.path))
    }

    /// `--test-products` stands for the build: it is checked with the local refusals, before any fetch or gh call.
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func aTestProductsFolderIsCheckedBeforeAnyFetch() async throws {
        let world = try await world()
        let products = try world.debugProducts()
        // No swift-version: usage (64).
        let version = products.appendingPathComponent("swift-version")
        try FileManager.default.removeItem(at: version)
        let unversioned = try await world.install(try world.arguments(world.base, products: true))
        #expect(unversioned.status == 64 && unversioned.errors.contains("swift-version"), "\(unversioned.status) \(unversioned.errors)")
        try Data((InstallTests.swift + "\n").utf8).write(to: version)
        // A product that is a link: not a regular file (69).
        let mcp = products.appendingPathComponent("vibeswitcher-mcp")
        try FileManager.default.removeItem(at: mcp)
        try FileManager.default.createSymbolicLink(at: mcp, withDestinationURL: builtProducts.appendingPathComponent("vibeswitcher-mcp"))
        let linked = try await world.install(try world.arguments(world.base, products: true))
        #expect(linked.status == 69 && linked.errors.contains("vibeswitcher-mcp"), "\(linked.status) \(linked.errors)")
        #expect(try world.calls().isEmpty, "gh was asked before --test-products was checked")
    }

    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func aFirstInstallRunsOnlyTheCommitsOwnScript() async throws {
        let world = try await world()
        let script = try String(contentsOf: world.script, encoding: .utf8)
        let scratchLib = try String(contentsOf: world.clone.appendingPathComponent("scripts/lib/scratch.sh"), encoding: .utf8)
        let swiftJobs = try String(contentsOf: world.clone.appendingPathComponent("scripts/lib/swift-jobs.sh"), encoding: .utf8)
        // A working copy (not --repo, which stays clean) holding the script and its libraries.
        func copy(_ name: String, script scriptText: String, scratch scratchText: String) throws -> URL {
            let scripts = world.root.appendingPathComponent(name).appendingPathComponent("scripts")
            try FileManager.default.createDirectory(at: scripts.appendingPathComponent("lib"), withIntermediateDirectories: true)
            try ScratchNode.script(scriptText, at: scripts.appendingPathComponent("install-node.sh"))
            try ScratchNode.script(scratchText, at: scripts.appendingPathComponent("lib/scratch.sh"))
            try ScratchNode.script(swiftJobs, at: scripts.appendingPathComponent("lib/swift-jobs.sh"))
            return scripts.appendingPathComponent("install-node.sh")
        }
        // The commit's own bytes, run from elsewhere: past provenance, to the link check.
        let same = try await world.install(try world.arguments(world.base, products: true), script: try copy("same", script: script, scratch: scratchLib))
        #expect(same.status == 69, "\(same.status) \(same.errors)")

        // The script changed: refused.
        let changedScript = try await world.install(try world.arguments(world.base, products: true),
                                                    script: try copy("script", script: script + "# changed\n", scratch: scratchLib))
        #expect(changedScript.status == 66, "\(changedScript.status) \(changedScript.errors)")
        #expect(changedScript.errors.contains("install-node.sh"), "\(changedScript.errors)")

        // Its scratch.sh changed with a marker write: refused, and the line never ran (nothing beside is sourced).
        let marker = world.root.appendingPathComponent("marker-scratch")
        let planted = scratchLib + "\n: > '\(marker.path)'\n"
        let changedLib = try await world.install(try world.arguments(world.base, products: true),
                                                 script: try copy("lib", script: script, scratch: planted))
        #expect(changedLib.status == 66, "\(changedLib.status) \(changedLib.errors)")
        #expect(changedLib.errors.contains("scratch.sh"), "\(changedLib.errors)")
        #expect(!FileManager.default.fileExists(atPath: marker.path), "the changed scratch.sh ran")
        #expect(world.prefixIsEmpty)
    }

    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func theNextInstallRunsThePreviousBuildsScript() async throws {
        let world = try await world()
        // The installed build: the base commit, laid out by hand. The next commit on v2, what's installed now, changes
        // the script too, so only a comparison against the installed commit's blob passes the installed copy.
        let script = try String(contentsOf: world.script, encoding: .utf8)
        let next = try await world.commit(["NEXT": "the next commit\n", "scripts/install-node.sh": script + "# the next commit's\n"],
                                          message: "next")
        try await world.git(["push", "-q", "file://" + world.origin.path, "v2:v2"])
        try await world.git(["pull", "-q"], in: world.clone)
        try world.passing(next)
        /// `commit`'s build folder under the prefix, laid out by hand from its blobs, and `current` naming it: the
        /// installed copy of the script.
        func layOut(_ commit: String) async throws -> (script: String, resources: URL) {
            let installed = world.prefix.appendingPathComponent(commit)
            let resources = installed.appendingPathComponent("Resources")
            try FileManager.default.createDirectory(at: resources.appendingPathComponent("lib"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: installed.appendingPathComponent("bin"), withIntermediateDirectories: true)
            let installedScript = try await world.git(["show", "\(commit):scripts/install-node.sh"], in: world.work, raw: true)
            try ScratchNode.script(installedScript, at: resources.appendingPathComponent("install-node.sh"))
            for name in ["scratch.sh", "swift-jobs.sh"] {
                let text = try await world.git(["show", "\(commit):scripts/lib/\(name)"], in: world.work, raw: true)
                try text.write(to: resources.appendingPathComponent("lib/\(name)"), atomically: true, encoding: .utf8)
            }
            try Data("cli".utf8).write(to: installed.appendingPathComponent("bin/vibeswitcher"))
            _ = try BuildRecord.write(folder: installed.path, commit: commit, swiftVersionOutput: InstallTests.swift, resolved: InstallTests.resolved).get()
            let current = world.prefix.appendingPathComponent("current")
            try? FileManager.default.removeItem(at: current)
            try FileManager.default.createSymbolicLink(atPath: current.path, withDestinationPath: commit)
            return (installedScript, resources)
        }
        let (installedScript, resources) = try await layOut(world.base)
        #expect(installedScript != (try String(contentsOf: world.script, encoding: .utf8)), "the next commit's script is the installed one's")
        let current = world.prefix.appendingPathComponent("current/Resources/install-node.sh")

        // The repository's script: refused, naming the installed copy.
        let fromRepository = try await world.install(try world.arguments(next, products: true))
        #expect(fromRepository.status == 66, "\(fromRepository.status) \(fromRepository.errors)")
        #expect(fromRepository.errors.contains(current.path), "\(fromRepository.errors)")

        // The installed copy: past provenance (against the installed commit's blobs, not the next one's), to the link
        // check.
        let fromCurrent = try await world.install(try world.arguments(next, products: true), script: current)
        #expect(fromCurrent.status == 69, "\(fromCurrent.status) \(fromCurrent.errors)")
        #expect(fromCurrent.output.contains("checked out \(next) "), "\(fromCurrent.output)")
        // Run as `vibeswitcher update` runs it, from a descriptor (`bash /dev/fd/N`): its path still resolves to the
        // installed copy, so its own checks pass as from its path; the repository's copy so is still refused.
        func fromDescriptor(_ script: URL) async throws -> CommandRun {
            try await run(URL(fileURLWithPath: "/bin/bash"), ["-c", #"exec 7< "$0"; exec /bin/bash /dev/fd/7 "$@""#, script.path] + (try world.arguments(next, products: true)),
                          environment: scratchEnvironment(world.root), limit: 120, ownGroup: true)
        }
        let currentByDescriptor = try await fromDescriptor(current)
        #expect(currentByDescriptor.status == 69 && currentByDescriptor.output.contains("checked out \(next) "), "\(currentByDescriptor.status) \(currentByDescriptor.errors)")
        let repositoryByDescriptor = try await fromDescriptor(world.script)
        #expect(repositoryByDescriptor.status == 66 && repositoryByDescriptor.errors.contains(current.path), "\(repositoryByDescriptor.status) \(repositoryByDescriptor.errors)")
        // From a copy of its bytes no path names (as `update`'s sealed copy: here a file removed once opened), with
        // `--self` naming where it is installed: its checks pass on that path and on the bytes running. `--self` naming
        // a file of other bytes, or the repository's bytes running with `--self` naming the installed copy: refused.
        func fromCopy(_ bytes: URL, selfPath: String) async throws -> CommandRun {
            let copy = world.root.appendingPathComponent("copy-\(UUID().uuidString.prefix(6))")
            try FileManager.default.copyItem(at: bytes, to: copy)
            return try await run(URL(fileURLWithPath: "/bin/bash"), ["-c", #"exec 7< "$0"; rm -f -- "$0"; exec /bin/bash /dev/fd/7 "$@""#, copy.path]
                                    + (try world.arguments(next, products: true)) + ["--self", selfPath],
                                 environment: scratchEnvironment(world.root), limit: 120, ownGroup: true)
        }
        let sealedRun = try await fromCopy(current, selfPath: current.path)
        #expect(sealedRun.status == 69 && sealedRun.output.contains("checked out \(next) "), "\(sealedRun.status) \(sealedRun.errors)")
        let otherSelf = try await fromCopy(current, selfPath: world.script.path)
        #expect(otherSelf.status == 66 && otherSelf.errors.contains("the bytes running aren't \(world.script.path)'s"), "\(otherSelf.status) \(otherSelf.errors)")
        let otherBytes = try await fromCopy(world.script, selfPath: current.path)
        #expect(otherBytes.status == 66 && otherBytes.errors.contains("the bytes running aren't"), "\(otherBytes.status) \(otherBytes.errors)")

        // The installed copy changed: refused.
        try ScratchNode.script(installedScript + "# changed\n", at: resources.appendingPathComponent("install-node.sh"))
        let changed = try await world.install(try world.arguments(next, products: true), script: current)
        #expect(changed.status == 66, "\(changed.status) \(changed.errors)")
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: world.prefix.path)) == [world.base, "current"])

        // An installed commit v2's tip doesn't reach (a branch of the origin's): fetched by its hash too, its copy runs.
        try await world.git(["checkout", "-q", "-b", "aside", world.base])
        let aside = try await world.commit(["ASIDE": "not on v2\n"], message: "aside")
        try await world.git(["push", "-q", "file://" + world.origin.path, "aside:aside"])
        try await world.git(["checkout", "-q", "v2"])
        _ = try await layOut(aside)
        let fromAside = try await world.install(try world.arguments(next, products: true), script: current)
        #expect(fromAside.status == 69, "\(fromAside.status) \(fromAside.errors)")
    }

    /// One install at a time on a prefix: a second, while the first holds the prefix's lock, is refused before any
    /// fetch (the staging folder and `current.new` have fixed names).
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func aSecondInstallOnTheSamePrefixIsRefused() async throws {
        let world = try await world()
        try FileManager.default.createDirectory(at: world.prefix, withIntermediateDirectories: true)
        let held = Sys.open(world.prefix.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        try #require(held >= 0, "open: errno \(errno)")
        #expect(flock(held, LOCK_EX | LOCK_NB) == 0, "flock: errno \(errno)")
        let refused = try await world.install(try world.arguments(world.base, products: true))
        Sys.close(held)
        #expect(refused.status == 1 && refused.errors.contains("another install"), "\(refused.status) \(refused.errors)")
        #expect(try world.calls().isEmpty, "gh was asked while another install held the prefix")
        // Once it's let go, the same install runs on (to the link check).
        let ran = try await world.install(try world.arguments(world.base, products: true))
        #expect(ran.status == 69, "\(ran.status) \(ran.errors)")
    }

    /// A commit already under the prefix: refused with the local refusals, before any fetch, gh call or build.
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func anInstalledCommitIsRefusedBeforeAnyFetch() async throws {
        let world = try await world()
        try FileManager.default.createDirectory(at: world.prefix.appendingPathComponent(world.base), withIntermediateDirectories: true)
        let refused = try await world.install(try world.arguments(world.base, products: true))
        #expect(refused.status == 1 && refused.errors.contains("is there already"), "\(refused.status) \(refused.errors)")
        #expect(try world.calls().isEmpty, "gh was asked about a commit already installed")
    }

    /// A folder for the commit that no install recorded as current's (an install stopped after its rename, or a folder
    /// a worker put there with a build-info naming the commit): refused, saying to remove it, before any gh call, and
    /// neither `installs` nor `current` is written. One `installs` records while `current` names another commit is
    /// refused as installed, and `current` stays where it was (only `vs switch` runs an older build).
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func aFolderNoInstallRecordedIsRefusedNotAdopted() async throws {
        let world = try await world()
        let folder = world.prefix.appendingPathComponent(world.base)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"commit":"\#(world.base)"}"#.utf8).write(to: folder.appendingPathComponent("build-info"))
        let planted = try await world.install(try world.arguments(world.base, products: true))
        #expect(planted.status == 1 && planted.errors.contains("remove it, then install"), "\(planted.status) \(planted.errors)")
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: world.prefix.path)) == [world.base])
        #expect(try world.calls().isEmpty, "gh was asked about a folder already there")

        // Its installs line written, current not: still the user's to remove (a first install that stopped there).
        let installs = world.prefix.appendingPathComponent("installs")
        try Data("\(world.base) 2026-11-17T00:00:00Z\n".utf8).write(to: installs)
        let unrecorded = try await world.install(try world.arguments(world.base, products: true))
        #expect(unrecorded.status == 1 && unrecorded.errors.contains("remove it, then install"), "\(unrecorded.status) \(unrecorded.errors)")
        #expect(!FileManager.default.fileExists(atPath: world.prefix.appendingPathComponent("current").path))

        // An older install, current naming another: refused as installed, current not moved back to it.
        let other = String(repeating: "0", count: 40)
        try FileManager.default.createDirectory(at: world.prefix.appendingPathComponent(other), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: world.prefix.appendingPathComponent("current").path, withDestinationPath: other)
        let older = try await world.install(try world.arguments(world.base, products: true))
        #expect(older.status == 1 && older.errors.contains("\(world.base) is installed"), "\(older.status) \(older.errors)")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: world.prefix.appendingPathComponent("current").path) == other)
        #expect(try String(contentsOf: installs, encoding: .utf8) == "\(world.base) 2026-11-17T00:00:00Z\n")
        #expect(try world.calls().isEmpty, "gh was asked about a folder already there")
    }

    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func theTestFlagsNeedAScratchPrefix() async throws {
        let world = try await world()
        // A dirty --repo: were a prefix let through, the run would stop at the courtesy check (65), writing nothing.
        try "planted\n".write(to: world.clone.appendingPathComponent("planted"), atomically: true, encoding: .utf8)
        let origin = "file://" + world.origin.path
        let products = try world.debugProducts().path
        let hold = world.root.appendingPathComponent("hold")
        try FileManager.default.createDirectory(at: hold, withIntermediateDirectories: true)
        let flags = [["--gh", world.gh.path], ["--test-origin", origin], ["--test-products", products],
                     ["--test-hold", hold.path]]
        for flag in flags {
            let bare = try await world.install([world.base, "--repo", world.clone.path] + flag)
            #expect(bare.status == 64, "\(flag[0]) without --prefix: \(bare.status) \(bare.errors)")
            // With a scratch prefix, the same flag passes the arguments.
            let scratchPrefix = try await world.install([world.base, "--repo", world.clone.path, "--prefix", world.prefix.path] + flag)
            #expect(scratchPrefix.status == 65, "\(flag[0]) with a scratch prefix: \(scratchPrefix.status) \(scratchPrefix.errors)")
        }
        // The account's default prefix through a link to it, a prefix inside the account's .vibeswitcher spelled
        // there, and one inside it through a link (refused only once resolved, not as spelled nor as the builds folder).
        let account = InstallScript.accountHome()
        let link = world.root.appendingPathComponent("default-builds")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: account + "/.vibeswitcher/v2/builds")
        let inside = account + "/.vibeswitcher/v2/install-test-\(UUID().uuidString)"
        let linkedInside = world.root.appendingPathComponent("vibeswitcher-v2")
        try FileManager.default.createSymbolicLink(atPath: linkedInside.path, withDestinationPath: account + "/.vibeswitcher/v2")
        for prefix in [link.path, inside, linkedInside.path] {
            for flag in flags {
                let refused = try await world.install([world.base, "--repo", world.clone.path, "--prefix", prefix] + flag)
                #expect(refused.status == 64, "\(prefix) \(flag[0]): \(refused.status) \(refused.errors)")
            }
        }
        #expect(!FileManager.default.fileExists(atPath: inside))
        #expect(try world.calls().isEmpty)
    }

    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func nothingInTheUsersCloneOrConfigShapesTheBuild() async throws {
        let world = try await world(extra: [".gitattributes": "* filter=marker\n"])
        let markers = world.root.appendingPathComponent("markers")
        try FileManager.default.createDirectory(at: markers, withIntermediateDirectories: true)
        // Another commit to stand in for the base, in the origin and in the clone: replace refs for the base.
        try await world.git(["checkout", "-q", "-b", "stand-in"])
        let standIn = try await world.commit(["STAND-IN": "a replacement\n"], message: "stand-in")
        try await world.git(["push", "-q", "file://" + world.origin.path, "stand-in:stand-in"])
        try await world.git(["replace", world.base, standIn], in: world.origin)
        try await world.git(["fetch", "-q", "origin", "stand-in"], in: world.clone)
        try await world.git(["replace", world.base, standIn], in: world.clone)
        // A post-checkout hook in the clone, and core.hooksPath naming a folder with another.
        let hook = "#!/bin/sh\n: > '\(markers.path)/hook-$$'\n"
        try ScratchNode.script(hook, at: world.clone.appendingPathComponent(".git/hooks/post-checkout"))
        let hooks = world.root.appendingPathComponent("hooks")
        try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: true)
        try ScratchNode.script(hook, at: hooks.appendingPathComponent("post-checkout"))
        try await world.git(["config", "core.hooksPath", hooks.path], in: world.clone)
        // A smudge and clean filter in the test home's ~/.gitconfig, named by the commit's .gitattributes.
        try """
            [filter "marker"]
            \tsmudge = ": > '\(markers.path)/smudge'; cat"
            \tclean = ": > '\(markers.path)/clean'; cat"

            """.write(to: world.home.appendingPathComponent(".gitconfig"), atomically: true, encoding: .utf8)

        let tree = try await world.git(["rev-parse", "\(world.base)^{tree}"], in: world.origin, replaceObjects: false)
        let replaced = try await world.git(["rev-parse", "\(world.base)^{tree}"], in: world.origin)
        #expect(tree != replaced, "the origin's replace ref doesn't change what git reads")
        let ran = try await world.install(try world.arguments(world.base, products: true))
        #expect(ran.status == 69, "\(ran.status) \(ran.errors)")
        #expect(ran.output.contains("checked out \(world.base) tree \(tree)\n"), "\(ran.output)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: markers.path).isEmpty, "a hook or filter ran")
    }

    /// The courtesy check reads nothing of `--repo`'s own git configuration (the security follow-ups' item 25): a clean
    /// filter, then a process filter, that its `.git/config` defines and its committed `.gitattributes` applies to every
    /// file never runs, though a file's stat changed so git compares its bytes. The check still passes a clean checkout
    /// (on to the link check, 69) and still refuses a changed file (65).
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func aFilterInTheCheckoutsOwnConfigNeverRuns() async throws {
        let world = try await world(extra: [".gitattributes": "* filter=marker\n"])
        let markers = world.root.appendingPathComponent("markers")
        try FileManager.default.createDirectory(at: markers, withIntermediateDirectories: true)
        let version = world.clone.appendingPathComponent(".swift-version")
        let text = try String(contentsOf: version, encoding: .utf8)
        for (kind, other) in [("clean", "process"), ("process", "clean")] {
            try await world.git(["config", "filter.marker.\(kind)", ": > '\(markers.path)/\(kind)'; cat"], in: world.clone)
            _ = try? await run(URL(fileURLWithPath: "/usr/bin/git"), ["-C", world.clone.path, "config", "--unset", "filter.marker.\(other)"],
                               environment: ["HOME": world.gitHome.path, "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1",
                                             "GIT_CONFIG_GLOBAL": "/dev/null"])
            // The same bytes in a new file: its stat changed, so a diff reads it through the filter.
            try text.write(to: version, atomically: true, encoding: .utf8)
            // The fixture fires: a plain diff in the clone runs the filter.
            _ = try? await run(URL(fileURLWithPath: "/usr/bin/git"), ["-C", world.clone.path, "diff", "--name-only", "HEAD", "--"],
                               environment: ["HOME": world.gitHome.path, "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1",
                                             "GIT_CONFIG_GLOBAL": "/dev/null"])
            #expect(FileManager.default.fileExists(atPath: markers.appendingPathComponent(kind).path), "\(kind): the fixture's filter never ran")
            try FileManager.default.removeItem(at: markers)
            try FileManager.default.createDirectory(at: markers, withIntermediateDirectories: true)
            try text.write(to: version, atomically: true, encoding: .utf8)

            let ran = try await world.install(try world.arguments(world.base, products: true))
            #expect(ran.status == 69, "\(kind): \(ran.status) \(ran.errors)")
            #expect(try FileManager.default.contentsOfDirectory(atPath: markers.path).isEmpty, "\(kind): the checkout's own filter ran")
        }
        // A changed file is still found, and still nothing of the checkout's runs.
        try "0.0.0\n".write(to: version, atomically: true, encoding: .utf8)
        let changed = try await world.install(try world.arguments(world.base, products: true))
        #expect(changed.status == 65 && changed.errors.contains(".swift-version"), "\(changed.status) \(changed.errors)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: markers.path).isEmpty, "the checkout's own filter ran")
    }

    /// A "racily clean" change is still found (the CI flake of 2026-11-22, `aFilterInTheCheckoutsOwnConfigNeverRuns`):
    /// `.swift-version` rewritten in place with a same-size text in the same second its index entry was recorded, so its
    /// stat matches the entry's to the second. Git takes such an entry for unchanged only while the index file is newer
    /// than it; the courtesy check's copy of the index keeps the index's own time (`cp -p`), so git still compares the
    /// bytes. With a plain `cp` the copy was newer, the change passed as clean, and only the later checks (69) stopped it.
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func aRacilyCleanChangeIsStillFound() async throws {
        let world = try await world()
        let version = world.clone.appendingPathComponent(".swift-version")
        let text = try String(contentsOf: version, encoding: .utf8)
        let other = String(repeating: "0", count: max(1, text.utf8.count - 1)) + "\n"
        #expect(other.utf8.count == text.utf8.count)
        // At the start of a second: the entry's refresh and the change land in it (each takes milliseconds).
        let start = Date().timeIntervalSince1970
        try await Task.sleep(nanoseconds: UInt64((start.rounded(.down) + 1 - start) * 1_000_000_000) + 20_000_000)
        let second = Int(Date().timeIntervalSince1970)
        // Its stat changed (the same bytes, touched), so the refresh records the entry anew, in this second.
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: version.path)
        _ = try await world.git(["update-index", "-q", "--refresh"], in: world.clone)
        let handle = try FileHandle(forUpdating: version)
        try handle.write(contentsOf: Data(other.utf8))
        try handle.close()
        var info = stat()
        #expect(stat(version.path, &info) == 0 && Int(Platform.Files.modified(info).tv_sec) == second && Int(Platform.Files.changed(info).tv_sec) == second,
                "the change left the entry's second: run again")
        // The check then runs in a later second, as it did on the loaded runner: a copy of the index made now is newer
        // than the entry, so only the index's own time keeps git comparing the bytes.
        while Int(Date().timeIntervalSince1970) == second { try await Task.sleep(nanoseconds: 50_000_000) }
        let changed = try await world.install(try world.arguments(world.base, products: true))
        #expect(changed.status == 65 && changed.errors.contains(".swift-version"), "\(changed.status) \(changed.errors)")
    }

    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func aBinaryWithARunpathIsRefused() async throws {
        let world = try await world()
        let ran = try await world.install(try world.arguments(world.base, products: true))
        #expect(ran.status == 69, "\(ran.status) \(ran.errors)")
        #expect(world.prefixIsEmpty)
        // In a branch run's box root is unmapped (`Platform.Tools.boxOwners`, the kernel's `uid_map`): the install
        // refuses before any product, at the interpreter, which it can't see as root's there. The RUNPATH check is
        // past that refusal, so it can't be reached in a box.
        if let box = Platform.Tools.boxOwners {
            #expect(ran.errors.contains("isn't root's alone") && ran.errors.contains("owner uid \(box.overflow)"), "\(ran.errors)")
            return
        }
        // The first product checked, and the entry: the toolchain's library folder.
        #expect(ran.errors.contains("vibeswitcher-host") && ran.errors.contains("RUNPATH"), "\(ran.errors)")
        #expect(ran.errors.contains("/usr/lib/swift/linux"), "\(ran.errors)")
    }

    /// The `NEEDED` set is exactly ST-D12's: a binary that needs less (`/usr/bin/true`: libc alone) or more
    /// (`/usr/bin/ls`: libselinux too) is refused, naming what's missing or extra. Each has the right interpreter and no
    /// RUNPATH, and every library it loads is root's.
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func aBinaryWhoseNeededSetIsntExactIsRefused() async throws {
        let world = try await world()
        for (program, named) in [("/usr/bin/true", "libm.so.6"), ("/usr/bin/ls", "libselinux.so.1")] {
            let products = world.root.appendingPathComponent("products-" + (program as NSString).lastPathComponent)
            try FileManager.default.createDirectory(at: products, withIntermediateDirectories: true)
            for name in ["vibeswitcher-host", "vibeswitcher-server", "vibeswitcher-cli", "vibeswitcher-hook", "vibeswitcher-mcp"] {
                try copyClosedOnExec(program, to: products.appendingPathComponent(name).path)
            }
            try Data((InstallTests.swift + "\n").utf8).write(to: products.appendingPathComponent("swift-version"))
            let ran = try await world.install(try world.arguments(world.base) + ["--test-products", products.path])
            #expect(ran.status == 69, "\(program): \(ran.status) \(ran.errors)")
            // In a branch run's box the install refuses at the interpreter, which it can't see as root's there
            // (`aBinaryWithARunpathIsRefused`): the NEEDED check is past that refusal.
            if let box = Platform.Tools.boxOwners {
                #expect(ran.errors.contains("isn't root's alone") && ran.errors.contains("owner uid \(box.overflow)"), "\(program): \(ran.errors)")
                continue
            }
            #expect(ran.errors.contains("vibeswitcher-host") && ran.errors.contains(named), "\(program): \(ran.errors)")
        }
        #expect(world.prefixIsEmpty)
    }

    /// The `NEEDED` set is ST-D12's five and the distribution's OpenSSL 3 (decision D9: libssl.so.3 and libcrypto.so.3,
    /// which the dial's TLS client links, Sources/CVibePlatform/shim_tls.c), exactly: `/usr/bin/openssl` (OpenSSL's two
    /// and libc) is refused for what it lacks, never for OpenSSL, and the refusal names the whole set.
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func theNeededSetIsTheRuntimesAndOpenSSL3() async throws {
        let world = try await world()
        let products = world.root.appendingPathComponent("products-openssl")
        try FileManager.default.createDirectory(at: products, withIntermediateDirectories: true)
        for name in ["vibeswitcher-host", "vibeswitcher-server", "vibeswitcher-cli", "vibeswitcher-hook", "vibeswitcher-mcp"] {
            try copyClosedOnExec("/usr/bin/openssl", to: products.appendingPathComponent(name).path)
        }
        try Data((InstallTests.swift + "\n").utf8).write(to: products.appendingPathComponent("swift-version"))
        let ran = try await world.install(try world.arguments(world.base) + ["--test-products", products.path])
        #expect(ran.status == 69, "\(ran.status) \(ran.errors)")
        #expect(world.prefixIsEmpty)
        // In a branch run's box the install refuses at the interpreter (`aBinaryWithARunpathIsRefused`).
        if let box = Platform.Tools.boxOwners {
            #expect(ran.errors.contains("isn't root's alone") && ran.errors.contains("owner uid \(box.overflow)"), "\(ran.errors)")
            return
        }
        #expect(!ran.errors.contains("outside"), "OpenSSL 3 was refused: \(ran.errors)")
        #expect(ran.errors.contains("vibeswitcher-host: NEEDED lacks libm.so.6"), "\(ran.errors)")
        let set = " libc.so.6 libm.so.6 libstdc++.so.6 libgcc_s.so.1 ld-linux-x86-64.so.2 libssl.so.3 libcrypto.so.3 "
        #expect(ran.errors.contains("(the set is exactly\(set))"), "\(ran.errors)")
    }
}

/// A node installed before its installer listed OpenSSL 3 (the user's report of 2026-12-03: linuxhost on 3188e974, the
/// PC on a00cbf54), the runbook's route across (docs/process/v2-server-runbook.md, 2c) and what keeps it from happening
/// again (2d: an installer lists the sets it accepts, and a commit declares the one it links). The installed build's
/// installer is 3188e974's own bytes (Tests/Fixtures/installers, its blob checked), its libraries the working copy's
/// (unchanged since); `/usr/bin/openssl` stands for a build that links OpenSSL 3 and `/usr/bin/true` for one that
/// doesn't. Fakes only, as the script's other cases: a fake product can't write the build's record, so a run that gets
/// past every check ends at `install-record` ("the build's record wasn't written"), exit 1. Linux only.
extension InstallTests {
    /// 3188e974's scripts/install-node.sh, byte for byte (its git blob, checked by each case that runs it).
    static let installer3188 = (name: "3188e974-install-node.sh.txt", blob: "4a3ba7b6256f8df8551ce0d0a70bfe70cdacef83")

    /// `program`'s NEEDED entries, in order (`readelf -dW`).
    fileprivate func neededOf(_ program: String) async throws -> [String] {
        let read = try await run(URL(fileURLWithPath: "/usr/bin/readelf"), ["-dW", program], environment: ["PATH": "/usr/bin:/bin"])
        try #require(read.status == 0, "readelf -dW \(program): \(read.errors)")
        return read.output.split(separator: "\n").filter { $0.contains("(NEEDED)") }.compactMap { line in
            guard let open = line.firstIndex(of: "["), let close = line.lastIndex(of: "]"), open < close else { return nil }
            return String(line[line.index(after: open)..<close])
        }
    }

    /// The five products, each a copy of `program`, and a `swift-version`, as `--test-products` takes them.
    fileprivate func productsOf(_ world: InstallScript.World, _ program: String) throws -> URL {
        let products = world.root.appendingPathComponent("products-" + (program as NSString).lastPathComponent)
        guard !FileManager.default.fileExists(atPath: products.path) else { return products }
        try FileManager.default.createDirectory(at: products, withIntermediateDirectories: true)
        for name in ["vibeswitcher-host", "vibeswitcher-server", "vibeswitcher-cli", "vibeswitcher-hook", "vibeswitcher-mcp"] {
            try copyClosedOnExec(program, to: products.appendingPathComponent(name).path)
        }
        try Data((InstallTests.swift + "\n").utf8).write(to: products.appendingPathComponent("swift-version"))
        return products
    }

    /// `script` (an installer of today's form) with its `accepted_sets` and `linked_set` replaced.
    fileprivate func withSets(_ script: String, accepted: [String], linked: String) throws -> String {
        let start = try #require(script.range(of: "    local -r accepted_sets=(\n"), "the installer lists no accepted_sets")
        let end = try #require(script.range(of: "\n    )\n", range: start.upperBound..<script.endIndex), "accepted_sets doesn't end")
        var text = script.replacingCharacters(in: start.upperBound..<end.lowerBound, with: accepted.map { "        \"\($0)\"" }.joined(separator: "\n"))
        let line = try #require(text.range(of: #"    local -r linked_set="[^"]*"\n"#, options: .regularExpression), "the installer declares no linked_set")
        text.replaceSubrange(line, with: "    local -r linked_set=\"\(linked)\"\n")
        return text
    }

    /// `commit`'s build laid out under the prefix by hand from its blobs (its installer and libraries), and `current`
    /// naming it: what an install of it leaves, as far as the next install reads it.
    fileprivate func installedByHand(_ world: InstallScript.World, _ commit: String) async throws {
        let installed = world.prefix.appendingPathComponent(commit)
        let resources = installed.appendingPathComponent("Resources")
        try FileManager.default.createDirectory(at: resources.appendingPathComponent("lib"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: installed.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try ScratchNode.script(try await world.git(["show", "\(commit):scripts/install-node.sh"], raw: true), at: resources.appendingPathComponent("install-node.sh"))
        for name in ["scratch.sh", "swift-jobs.sh"] {
            let text = try await world.git(["show", "\(commit):scripts/lib/\(name)"], raw: true)
            try text.write(to: resources.appendingPathComponent("lib/\(name)"), atomically: true, encoding: .utf8)
        }
        try Data("cli".utf8).write(to: installed.appendingPathComponent("bin/vibeswitcher"))
        _ = try BuildRecord.write(folder: installed.path, commit: commit, swiftVersionOutput: InstallTests.swift, resolved: InstallTests.resolved).get()
        let current = world.prefix.appendingPathComponent("current")
        try? FileManager.default.removeItem(at: current)
        try FileManager.default.createSymbolicLink(atPath: current.path, withDestinationPath: commit)
    }

    /// `files` committed on the world's v2, pushed, the clone at it (fetched, and checked out detached, as a node's
    /// checkout is after 2a: linuxhost's is), the owner's push of it and both runners passing it: the commit.
    fileprivate func onV2(_ world: InstallScript.World, _ files: [String: String], _ message: String) async throws -> String {
        let commit = try await world.commit(files, message: message)
        try await world.git(["push", "-q", "file://" + world.origin.path, "v2:v2"])
        try await world.git(["fetch", "-q", "origin", "v2"], in: world.clone)
        try await world.git(["checkout", "-q", "--detach", commit], in: world.clone)
        try world.passing(commit)
        return commit
    }

    /// The stuck node: the world's v2 with a commit whose installer is 3188e974's (installed, `current` naming it), then
    /// the next commit, whose installer is `next` (the working copy's by default).
    fileprivate func stuckNode(_ world: InstallScript.World, next: String? = nil) async throws -> (installed: String, next: String) {
        let fixture = InstallScript.workingCopy.appendingPathComponent("Tests/Fixtures/installers/" + Self.installer3188.name)
        let hashed = try await world.git(["hash-object", fixture.path])
        try #require(hashed == Self.installer3188.blob, "\(fixture.path) isn't 3188e974's scripts/install-node.sh: \(hashed)")
        let old = try String(contentsOf: fixture, encoding: .utf8)
        let installed = try await onV2(world, ["scripts/install-node.sh": old], "the installed build: 3188e974's installer")
        try await installedByHand(world, installed)
        let script = try String(contentsOf: InstallScript.workingCopy.appendingPathComponent("scripts/install-node.sh"), encoding: .utf8)
        let following = try await onV2(world, ["scripts/install-node.sh": next ?? script, "NEXT": "the next build\n"], "the next build")
        return (installed, following)
    }

    /// The test flags every run here adds: the scratch prefix, the stand-in gh, the scratch origin and `products`.
    fileprivate func testFlags(_ world: InstallScript.World, _ products: URL) -> [String] {
        ["--prefix", world.prefix.path, "--gh", world.gh.path, "--test-origin", "file://" + world.origin.path, "--test-products", products.path]
    }

    /// The `sh` code blocks of the runbook's section whose `### ` heading starts `heading`, in order.
    fileprivate func runbookBlocks(_ heading: String) throws -> [String] {
        let runbook = try String(contentsOf: InstallScript.workingCopy.appendingPathComponent("docs/process/v2-server-runbook.md"), encoding: .utf8)
        let start = try #require(runbook.range(of: "\n" + heading), "the runbook has no section \(heading)")
        let rest = runbook[start.upperBound...]
        let section = rest.range(of: "\n### ").map { rest[..<$0.lowerBound] } ?? rest
        return section.components(separatedBy: "```sh\n").dropFirst().compactMap { $0.components(separatedBy: "\n```").first }
    }

    /// The user's report: the installed copy (3188e974's, the runtime's five libraries) refuses the next build, which
    /// links OpenSSL 3, at the link check, with the line the user saw; and the checkout's script, the next commit's,
    /// which would take it, is refused as not the installed one. Neither changes the prefix.
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func anInstallerFromBeforeOpenSSLRefusesTheNextBuildAndOnlyItRuns() async throws {
        let world = try await world()
        let (installed, next) = try await stuckNode(world)
        let products = try productsOf(world, "/usr/bin/openssl")
        let five = ["libc.so.6", "libm.so.6", "libstdc++.so.6", "libgcc_s.so.1", "ld-linux-x86-64.so.2"]
        let openssl = try #require(try await neededOf("/usr/bin/openssl").first { !five.contains($0) }, "/usr/bin/openssl links nothing beyond the five")
        let current = world.prefix.appendingPathComponent("current/Resources/install-node.sh")

        // As `vibeswitcher update` runs it: the installed copy, --repo none. Past provenance and CI to the link check.
        let byUpdate = try await world.install([next, "--repo", "none"] + testFlags(world, products), script: current)
        #expect(byUpdate.status == 69, "\(byUpdate.status) \(byUpdate.errors)")
        #expect(byUpdate.output.contains("checked out \(next) "), "\(byUpdate.output)")
        if let box = Platform.Tools.boxOwners {
            // In a branch run's box the install refuses at the interpreter (`aBinaryWithARunpathIsRefused`).
            #expect(byUpdate.errors.contains("isn't root's alone") && byUpdate.errors.contains("owner uid \(box.overflow)"), "\(byUpdate.errors)")
        } else {
            #expect(byUpdate.errors.contains("install-node: vibeswitcher-host: NEEDED \(openssl), outside \(five.joined(separator: " ")) (in "), "\(byUpdate.errors)")
        }

        // The checkout's script (the next commit's, run from the clone at it): refused before any fetch, naming the
        // installed copy.
        let fromCheckout = try await world.install([next, "--repo", world.clone.path] + testFlags(world, products))
        #expect(fromCheckout.status == 66, "\(fromCheckout.status) \(fromCheckout.errors)")
        #expect(fromCheckout.errors.contains("install-node: a build is installed: the next install runs only as \(current.path), not "), "\(fromCheckout.errors)")
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: world.prefix.path)) == [installed, "current"])
    }

    /// The runbook's 2c, its own lines run on the stuck node (the builds folder and the checkout spelled as the scratch
    /// ones, COMMIT the next commit, the install line with the test flags): the link taken away, the checkout's script
    /// runs as a first install and takes the build (here to its record, which a fake can't write); a failed install
    /// leaves nothing, and the restore line puts `current` back. Then, the next commit installed (laid out by hand), 2b's
    /// line installs the build after it with the installed copy: past every check again.
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func theRunbooksRouteTakesAStuckNodeAcross() async throws {
        guard FileManager.default.fileExists(atPath: packageFolder.appendingPathComponent("docs/process/v2-server-runbook.md").path) else { return }
        let world = try await world()
        let opensslSet = try await neededOf("/usr/bin/openssl").joined(separator: " ")
        let script = try String(contentsOf: InstallScript.workingCopy.appendingPathComponent("scripts/install-node.sh"), encoding: .utf8)
        // The next build's installer accepts and declares what the stand-in links (the real one: the five and OpenSSL 3).
        let nextScript = try withSets(script, accepted: [opensslSet], linked: opensslSet)
        let (installed, next) = try await stuckNode(world, next: nextScript)
        let products = try productsOf(world, "/usr/bin/openssl")
        let flags = testFlags(world, products).map(ShellWord.singleQuoted).joined(separator: " ")
        let builds = "~/.vibeswitcher/v2/builds"
        func spelled(_ text: String, commit: String) -> String {
            text.replacingOccurrences(of: builds, with: ShellWord.singleQuoted(world.prefix.path))
                .replacingOccurrences(of: "~/vibeswitcher-v2", with: ShellWord.singleQuoted(world.clone.path))
                .replacingOccurrences(of: "COMMIT", with: commit)
        }
        let blocks = try runbookBlocks("### 2c.")
        try #require(blocks.count == 3, "2c's code blocks: \(blocks)")
        let route = blocks[0].components(separatedBy: "\n")
        #expect(route == [
            "OLD=$(readlink \(builds)/current); echo \"$OLD\"",
            "cd ~/vibeswitcher-v2 && git fetch -q origin v2 && git checkout -q --detach COMMIT",
            "git status --porcelain --untracked-files=all; git rev-parse HEAD",
            "unlink \(builds)/current",
            "/usr/bin/env -i HOME=\"$HOME\" PATH=/usr/bin:/bin /bin/bash \"$PWD/scripts/install-node.sh\" COMMIT",
        ], "\(route)")
        // The lines as pasted, the install's with the test flags; its status printed after it.
        let pasted = route.map { line in
            line.hasPrefix("/usr/bin/env -i ") ? spelled(line, commit: next) + " " + flags + "\necho \"install-exit=$?\"" : spelled(line, commit: next)
        }
        let ran = try await run(URL(fileURLWithPath: "/bin/bash"), ["-c", pasted.joined(separator: "\n")],
                                environment: scratchEnvironment(world.root), limit: 120, ownGroup: true)
        let lines = ran.output.split(separator: "\n").map(String.init)
        #expect(lines.first == installed, "readlink: \(ran.output)")
        #expect(lines.contains(next), "the checkout isn't at the next commit: \(ran.output)")
        #expect(ran.output.contains("checked out \(next) "), "\(ran.output) \(ran.errors)")
        #expect(!ran.errors.contains("a build is installed") && !ran.errors.contains("isn't \(next)'s"), "\(ran.errors)")
        if let box = Platform.Tools.boxOwners {
            #expect(lines.contains("install-exit=69") && ran.errors.contains("owner uid \(box.overflow)"), "\(ran.output) \(ran.errors)")
        } else {
            // Past the link check (the stand-in's OpenSSL taken), to the record a fake can't write.
            #expect(lines.contains("install-exit=1") && ran.errors.contains("the build's record wasn't written"), "\(ran.output) \(ran.errors)")
        }
        // A failed install leaves nothing: the installed build alone, and no link.
        let left = Set(try FileManager.default.contentsOfDirectory(atPath: world.prefix.path))
        #expect(left == [installed], "\(left)")

        // The restore line puts the link back as it was.
        let restore = blocks[1].components(separatedBy: "\n")
        #expect(restore == ["ln -s \"$OLD\" \(builds)/current"], "\(restore)")
        let restored = try await run(URL(fileURLWithPath: "/bin/bash"), ["-c", "OLD=" + ShellWord.singleQuoted(installed) + "\n" + spelled(restore[0], commit: next)],
                                     environment: scratchEnvironment(world.root), limit: 60)
        #expect(restored.status == 0, "\(restored.errors)")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: world.prefix.appendingPathComponent("current").path) == installed)
        #expect(blocks[2].contains("vs config accept CARD") && blocks[2].contains("vs switch COMMIT"), "\(blocks[2])")

        // The route's install done (laid out by hand: a fake can't finish it), 2b's line installs the build after it
        // with the installed copy, the next commit's: past provenance, CI and the link check.
        try await installedByHand(world, next)
        let after = try await onV2(world, ["FOLLOWING": "the build after\n"], "the build after")
        let byHand = try #require(try runbookBlocks("### 2b.").flatMap { $0.components(separatedBy: "\n") }
            .first { $0.contains("current/Resources/install-node.sh COMMIT --repo none") }, "2b's line")
        let updated = try await run(URL(fileURLWithPath: "/bin/bash"), ["-c", spelled(byHand, commit: after) + " " + flags],
                                    environment: scratchEnvironment(world.root), limit: 120, ownGroup: true)
        #expect(updated.output.contains("checked out \(after) "), "\(updated.status) \(updated.output) \(updated.errors)")
        if let box = Platform.Tools.boxOwners {
            #expect(updated.status == 69 && updated.errors.contains("owner uid \(box.overflow)"), "\(updated.errors)")
        } else {
            #expect(updated.status == 1 && updated.errors.contains("the build's record wasn't written"), "\(updated.status) \(updated.errors)")
        }
    }

    /// 2d: an installed installer that lists the next build's set beside its own takes that build; one that doesn't
    /// refuses it before the build (no checkout, no build: seconds, not minutes), naming the commit between that it
    /// would take and that takes the next, or saying that none does. The sets stand in: `/usr/bin/true`'s for the old,
    /// `/usr/bin/openssl`'s for the new.
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func aSetChangeTakesTwoStepsAndTheFirstRefusalNamesTheStep() async throws {
        let world = try await world()
        let script = try String(contentsOf: InstallScript.workingCopy.appendingPathComponent("scripts/install-node.sh"), encoding: .utf8)
        let old = try await neededOf("/usr/bin/true").joined(separator: " ")
        let new = try await neededOf("/usr/bin/openssl").joined(separator: " ")
        let products = try productsOf(world, "/usr/bin/openssl")
        let current = world.prefix.appendingPathComponent("current/Resources/install-node.sh")
        func install(_ commit: String) async throws -> CommandRun {
            try await world.install([commit, "--repo", "none"] + testFlags(world, products), script: current)
        }

        // Installed: a build that links the old set and accepts it alone. The next commit links the new one at once.
        let first = try await onV2(world, ["scripts/install-node.sh": try withSets(script, accepted: [old], linked: old)], "links the old set")
        try await installedByHand(world, first)
        let direct = try await onV2(world, ["scripts/install-node.sh": try withSets(script, accepted: [new], linked: new)], "links the new set at once")
        let refused = try await install(direct)
        #expect(refused.status == 69, "\(refused.status) \(refused.errors)")
        #expect(refused.errors.contains("\(direct)'s build links \(new), which the installed build \(first)'s installer doesn't accept (\(old))"), "\(refused.errors)")
        #expect(refused.errors.contains("no tip the owner pushed to v2 between them"), "\(refused.errors)")
        #expect(!refused.output.contains("checked out"), "refused after the checkout: \(refused.output)")

        // Then the step between: its installer accepts both, its build links the old. The commit after it links the new.
        let step = try await onV2(world, ["scripts/install-node.sh": try withSets(script, accepted: [old, new], linked: old)], "accepts both, links the old")
        let after = try await onV2(world, ["scripts/install-node.sh": try withSets(script, accepted: [new], linked: new), "AFTER": "x\n"], "links the new set")
        // Only a tip the owner pushed is named as the step between (only one installs): with `step` inside a push, none is.
        let log = try String(contentsOf: world.pushLog, encoding: .utf8)
        try world.pushes([VoucherRuleTests.entry(after, before: direct), VoucherRuleTests.entry(direct), VoucherRuleTests.entry(first)])
        let unnamed = try await install(after)
        #expect(unnamed.status == 69 && unnamed.errors.contains("no tip the owner pushed to v2 between them"), "\(unnamed.status) \(unnamed.errors)")
        try log.write(to: world.pushLog, atomically: true, encoding: .utf8)
        let named = try await install(after)
        #expect(named.status == 69, "\(named.status) \(named.errors)")
        #expect(named.errors.contains("install \(step) first (`vibeswitcher update \(step)`), whose installer accepts it, then \(after)"), "\(named.errors)")
        #expect(!named.output.contains("checked out"), "refused after the checkout: \(named.output)")

        // That step installed: its installer takes the build after, past the link check.
        try await installedByHand(world, step)
        let taken = try await install(after)
        #expect(taken.output.contains("checked out \(after) "), "\(taken.status) \(taken.errors)")
        if let box = Platform.Tools.boxOwners {
            #expect(taken.status == 69 && taken.errors.contains("owner uid \(box.overflow)"), "\(taken.errors)")
        } else {
            #expect(taken.status == 1 && taken.errors.contains("the build's record wasn't written"), "\(taken.status) \(taken.errors)")
        }
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: world.prefix.path)) == [first, step, "current"])
    }
}

/// `--check-only` (the seamless-install report's D1, C1): every refusal that needs no built products, in the first
/// seconds, before `vibeswitcher update` asks its code; each check said as it passes; nothing built (the stand-in build,
/// `--test-builder`, never runs), written or installed. Its library line is a prediction from what the commit declares,
/// so it only ever refuses sooner: the check after the build still refuses a product that links more than declared.
extension InstallTests {
    /// A stand-in build that marks that it ran: the marker and the program.
    fileprivate func markingBuilder(_ world: InstallScript.World) throws -> (marker: URL, program: URL) {
        let marker = world.root.appendingPathComponent("built")
        let program = world.root.appendingPathComponent("builder")
        try ScratchNode.script("#!/bin/bash\n: > '\(marker.path)'\necho 'stand-in build'\n", at: program)
        return (marker, program)
    }

    /// The installed installer refuses the declared set of the next commit: `--check-only` exits as the check after the
    /// build would (69), with the same line, and builds nothing.
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func checkOnlyRefusesADeclaredSetBeforeAnyBuild() async throws {
        let world = try await world()
        let script = try String(contentsOf: InstallScript.workingCopy.appendingPathComponent("scripts/install-node.sh"), encoding: .utf8)
        let old = try await neededOf("/usr/bin/true").joined(separator: " ")
        let new = try await neededOf("/usr/bin/openssl").joined(separator: " ")
        let products = try productsOf(world, "/usr/bin/openssl")
        let builder = try markingBuilder(world)
        let current = world.prefix.appendingPathComponent("current/Resources/install-node.sh")
        let first = try await onV2(world, ["scripts/install-node.sh": try withSets(script, accepted: [old], linked: old)], "links the old set")
        try await installedByHand(world, first)
        let direct = try await onV2(world, ["scripts/install-node.sh": try withSets(script, accepted: [new], linked: new)], "links the new set at once")
        let listed = SwitchSeal.listingLines(world.prefix.path)
        let refused = try await world.install([direct, "--repo", "none", "--check-only", "--test-builder", builder.program.path]
                                              + testFlags(world, products), script: current)
        #expect(refused.status == 69, "\(refused.status) \(refused.output)\(refused.errors)")
        #expect(refused.errors.contains("\(direct)'s build links \(new), which the installed build \(first)'s installer doesn't accept (\(old))"), "\(refused.errors)")
        #expect(refused.output.hasPrefix("checking \(direct) against this node (nothing is built, written or installed)\n"), "\(refused.output)")
        #expect(!refused.output.contains("checked out") && !refused.output.contains("can be installed"), "\(refused.output)")
        #expect(!FileManager.default.fileExists(atPath: builder.marker.path), "the build ran")
        #expect(SwitchSeal.listingLines(world.prefix.path) == listed, "the builds folder changed")
    }

    /// A commit whose declared set the installed installer takes passes the early line, and `--check-only` ends there,
    /// the builds folder as it was; its install goes on to the build. When its products link more than it declared,
    /// the check after the build (unchanged) still refuses them.
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func checkOnlyPassesADeclaredSetAndTheCheckAfterTheBuildStillJudges() async throws {
        let world = try await world()
        let script = try String(contentsOf: InstallScript.workingCopy.appendingPathComponent("scripts/install-node.sh"), encoding: .utf8)
        let old = try await neededOf("/usr/bin/true").joined(separator: " ")
        let new = try await neededOf("/usr/bin/openssl").joined(separator: " ")
        // Products that link the new set, from a commit that declares the old one: more than it declares.
        let products = try productsOf(world, "/usr/bin/openssl")
        let builder = try markingBuilder(world)
        let current = world.prefix.appendingPathComponent("current/Resources/install-node.sh")
        let first = try await onV2(world, ["scripts/install-node.sh": try withSets(script, accepted: [old], linked: old)], "links the old set")
        try await installedByHand(world, first)
        let next = try await onV2(world, ["scripts/install-node.sh": try withSets(script, accepted: [old], linked: old), "NEXT": "x\n"], "declares the old set")
        let listed = SwitchSeal.listingLines(world.prefix.path)
        let checked = try await world.install([next, "--repo", "none", "--check-only", "--test-builder", builder.program.path]
                                              + testFlags(world, products), script: current)
        #expect(checked.status == 0, "\(checked.status) \(checked.output)\(checked.errors)")
        for said in ["  ok   the tools it runs and OpenSSL's headers are here", " GB free for the programs in \(world.prefix.path)",
                     "  ok   the toolchain isn't checked: --test-products stands for the build",
                     "  ok   on v2, and pushed there as its tip by the repository's owner (acastellana) on \(VoucherRuleTests.pushedAt); full CI: v2 linux success (run 10), v2 macos success (run 11)",
                     "  ok   its build declares the libraries \(old), which this installer accepts (the built programs are checked again)",
                     "\(next) can be installed by this installer: nothing was built, written or installed"] {
            #expect(checked.output.contains(said), "\(said): \(checked.output)")
        }
        #expect(!checked.output.contains("checked out"), "\(checked.output)")
        #expect(!FileManager.default.fileExists(atPath: builder.marker.path), "the build ran")
        #expect(SwitchSeal.listingLines(world.prefix.path) == listed, "the builds folder changed")

        let installed = try await world.install([next, "--repo", "none", "--test-builder", builder.program.path] + testFlags(world, products), script: current)
        #expect(installed.output.contains("checked out \(next) "), "\(installed.status) \(installed.errors)")
        #expect(FileManager.default.fileExists(atPath: builder.marker.path), "the stand-in build didn't run")
        #expect(installed.status == 69, "\(installed.status) \(installed.errors)")
        if let box = Platform.Tools.boxOwners {
            #expect(installed.errors.contains("isn't root's alone") && installed.errors.contains("owner uid \(box.overflow)"), "\(installed.errors)")
        } else {
            let five = old.split(separator: " ").map(String.init)
            let openssl = try #require(new.split(separator: " ").map(String.init).first { !five.contains($0) })
            #expect(installed.errors.contains("install-node: vibeswitcher-host: NEEDED \(openssl), outside \(old) (in "), "\(installed.errors)")
        }
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: world.prefix.path)) == [first, "current"])
    }

    /// A commit with a failed full run: `--check-only` refuses it (67) as the install does, before any build.
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func checkOnlyRefusesARedCommit() async throws {
        let world = try await world()
        let builder = try markingBuilder(world)
        try world.answers(runs: [InstallScript.World.ciRun("v2 linux", on: world.base, id: 10, conclusion: "failure"),
                                 InstallScript.World.ciRun("v2 macos", on: world.base, id: 11)])
        let refused = try await world.install(try world.arguments(world.base, products: true) + ["--check-only", "--test-builder", builder.program.path])
        #expect(refused.status == 67 && refused.errors.contains("CI: v2 linux's latest finished full run on \(world.base.prefix(12)) (run 10) ended failure, and a failed full run refuses the build until a later run of that workflow passes"),
                "\(refused.status) \(refused.output)\(refused.errors)")
        #expect(!FileManager.default.fileExists(atPath: builder.marker.path), "the build ran")
        #expect(world.prefixIsEmpty)
    }

    /// A prerequisite missing (the commit's installer naming one that isn't there), or too little room: refused (70)
    /// before any fetch, by `--check-only` and the install alike, each in one line.
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func aMissingPrerequisiteOrTooLittleRoomIsRefusedFirst() async throws {
        let world = try await world()
        let script = try String(contentsOf: InstallScript.workingCopy.appendingPathComponent("scripts/install-node.sh"), encoding: .utf8)
        let builder = try markingBuilder(world)
        let list = "    local -r prerequisites=(/usr/bin/git /usr/bin/jq /usr/bin/readelf /usr/bin/flock /usr/include/openssl/ssl.h)\n"
        try #require(script.contains(list), "the installer lists no prerequisites")
        let room = "    local -r products_need_kb=1048576\n"
        try #require(script.contains(room), "the installer names no products_need_kb")
        let cases = [
            ("a prerequisite", script.replacingOccurrences(of: list, with: list.replacingOccurrences(of: "/usr/bin/jq", with: "/usr/bin/jq /nonexistent/tool")),
             "install-node: missing: /nonexistent/tool"),
            ("room", script.replacingOccurrences(of: room, with: "    local -r products_need_kb=999999999999\n"),
             "MB free, and an install needs 976562499 MB there for its programs"),
        ]
        for (what, text, said) in cases {
            let commit = try await onV2(world, ["scripts/install-node.sh": text], what)
            for extra in [["--check-only"], []] {
                let refused = try await world.install(try world.arguments(commit, products: true) + extra + ["--test-builder", builder.program.path])
                #expect(refused.status == 70 && refused.errors.contains(said), "\(what) \(extra): \(refused.status) \(refused.output)\(refused.errors)")
                #expect(refused.errors.split(separator: "\n").count == 1, "\(what): \(refused.errors)")
                #expect(!refused.output.contains("ok   on v2"), "\(what): \(refused.output)")
            }
            let fetched = try world.calls().filter { $0.arguments.first == "api" || $0.arguments.first == "run" }
            #expect(fetched.isEmpty, "\(what): GitHub was asked")
        }
        #expect(!FileManager.default.fileExists(atPath: builder.marker.path), "the build ran")
        #expect(world.prefixIsEmpty)
    }
}

/// The quiet build (the seamless-install report's D2): the build's output goes to a log of its own beside the builds
/// folder, the terminal gets a few lines (the build's start with the log's path, its end), and a failed build its log's
/// last 20 lines, exiting as before (1). The build a stand-in (`--test-builder`) that prints as a compiler does.
extension InstallTests {
    /// A stand-in build printing 500 warning lines (and a step counter now and then), then exiting `status`.
    fileprivate func chattyBuilder(_ world: InstallScript.World, status: Int = 0) throws -> URL {
        let program = world.root.appendingPathComponent("chatty-\(status)")
        try ScratchNode.script("""
            #!/bin/bash
            for i in $(seq 1 500); do
                (( i % 100 != 50 )) || echo "[$i/500] Compiling Module$i"
                echo "warning: line $i"
            done
            exit \(status)

            """, at: program)
        return program
    }

    /// The build's log: its path (the one log under the scratch world's `logs`) and its text.
    fileprivate func buildLog(_ world: InstallScript.World, _ commit: String) throws -> (path: String, text: String) {
        let logs = world.root.appendingPathComponent("logs")
        let names = try FileManager.default.contentsOfDirectory(atPath: logs.path).filter { $0.hasPrefix("install-\(commit.prefix(12))-") && $0.hasSuffix(".log") }
        try #require(names.count == 1, "\(names)")
        let path = logs.appendingPathComponent(names[0]).path
        return (path, try String(contentsOfFile: path, encoding: .utf8))
    }

    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func theBuildsOutputGoesToItsLogAndTheTerminalGetsAFewLines() async throws {
        let world = try await world()
        let ran = try await world.install(try world.arguments(world.base, products: true) + ["--test-builder", try chattyBuilder(world).path])
        let shown = (ran.output + ran.errors).split(separator: "\n")
        #expect(shown.count <= 5, "\(shown.count) lines: \(ran.output)\(ran.errors)")
        #expect(!(ran.output + ran.errors).contains("warning: line"), "\(ran.output)\(ran.errors)")
        let log = try buildLog(world, world.base)
        #expect(log.text.split(separator: "\n").filter { $0.hasPrefix("warning: line ") }.count == 500, "\(log.text.prefix(400))")
        #expect(log.text.contains("[350/500] Compiling Module350"))
        #expect(ran.output.contains("building \(world.base): the compiler's output goes to \(log.path)\n"), "\(ran.output)")
        #expect(ran.output.contains("built \(world.base) in "), "\(ran.output)")
    }

    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(10))) func aFailedBuildShowsItsLogsLast20LinesAndExitsAsBefore() async throws {
        let world = try await world()
        let ran = try await world.install(try world.arguments(world.base, products: true) + ["--test-builder", try chattyBuilder(world, status: 3).path])
        #expect(ran.status == 1, "\(ran.status) \(ran.errors)")
        let log = try buildLog(world, world.base)
        let errors = ran.errors.split(separator: "\n").map(String.init)
        #expect(errors.first == "install-node: the build of \(world.base) failed; the last 20 lines of its output (all of it: \(log.path)):", "\(ran.errors)")
        #expect(Array(errors.dropFirst().prefix(20)) == (481...500).map { "  warning: line \($0)" }, "\(ran.errors)")
        #expect(errors.last == "install-node: the build of \(world.base) failed (its output: \(log.path))", "\(ran.errors)")
        #expect(errors.count == 22, "\(ran.errors)")
        #expect(!ran.output.contains("warning: line"), "\(ran.output)")
        #expect(world.prefixIsEmpty)
    }
}

/// The install's static build (the start plan's S4c, ST-D11 and ST-D12): the static products S4c's spike built
/// (`VIBESWITCHER_STATIC_PRODUCTS=<that folder>` on the run's command line, skipped otherwise), installed by the script
/// into a scratch prefix and run from there; and the gated build itself, with the root toolchain M3 installs
/// (`VIBESWITCHER_INSTALL_TOOLCHAIN=/opt/swift-6.4.2`). Linux only, as the script's other cases.
extension InstallTests {
    /// The static products' folder (the five products by their build names, `swift-version`), as `--test-products`
    /// takes it: given on the run's command line, nil otherwise.
    static let staticProducts: URL? = ProcessInfo.processInfo.environment["VIBESWITCHER_STATIC_PRODUCTS"]
        .flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil }
    static let staticBuilt: ConditionTrait = .enabled(if: staticProducts != nil, "the static products aren't built: S4c Step 1")
    /// M3's root toolchain, given on the run's command line and there.
    static let rootToolchain: String? = ProcessInfo.processInfo.environment["VIBESWITCHER_INSTALL_TOOLCHAIN"]
        .flatMap { $0.hasPrefix("/") && FileManager.default.fileExists(atPath: $0 + "/usr/bin/swift") ? $0 : nil }

    /// The world's base commit installed from the static products: the world, the build folder and the run.
    fileprivate func staticInstall() async throws -> (world: InstallScript.World, build: URL, ran: CommandRun) {
        let world = try await world()
        let products = try #require(Self.staticProducts)
        let ran = try await world.install(try world.arguments(world.base) + ["--test-products", products.path])
        return (world, world.prefix.appendingPathComponent(world.base, isDirectory: true), ran)
    }

    /// What an install of `world.base` laid out under the prefix (`build` its folder), from the products whose
    /// `swift --version` output is `versionText`: the layout, `current`, `installs`, `build-info`, and where `vs-heavy`
    /// is found. `products`: the folder the programs came from, when they were given (`--test-products`).
    fileprivate func expectLaidOut(_ world: InstallScript.World, build: URL, versionText: String, products: URL?) throws {
        let files = FileManager.default
        let bin = build.appendingPathComponent("bin")
        #expect(Set(try files.contentsOfDirectory(atPath: bin.path)) == Set(BuildRecord.installedNames))
        let workingResources = InstallScript.workingCopy.appendingPathComponent("Resources/bin")
        let tools = try files.contentsOfDirectory(atPath: workingResources.path).filter { $0.hasPrefix("vs-") }
        #expect(Set(try files.contentsOfDirectory(atPath: build.appendingPathComponent("Resources/bin").path)) == Set(tools))
        var programs = BuildRecord.installedNames.map { bin.appendingPathComponent($0) }
        programs += tools.map { build.appendingPathComponent("Resources/bin/" + $0) } + [build.appendingPathComponent("Resources/install-node.sh")]
        for program in programs {
            var info = stat()
            #expect(lstat(program.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG, "\(program.path) isn't a regular file")
            #expect(info.st_mode & 0o7777 == 0o755, "\(program.path): mode \(String(info.st_mode & 0o7777, radix: 8))")
        }
        // The script and its libraries are the commit's, which is the working copy's here.
        for (installed, committed) in [("Resources/install-node.sh", "scripts/install-node.sh"), ("Resources/lib/scratch.sh", "scripts/lib/scratch.sh"),
                                       ("Resources/lib/swift-jobs.sh", "scripts/lib/swift-jobs.sh")] {
            #expect(files.contents(atPath: build.appendingPathComponent(installed).path)
                        == files.contents(atPath: InstallScript.workingCopy.appendingPathComponent(committed).path), "\(installed)")
        }
        // No .git anywhere under the prefix.
        let under = files.subpaths(atPath: world.prefix.path) ?? []
        #expect(!under.isEmpty && !under.contains { $0.split(separator: "/").contains(".git") }, "\(under.filter { $0.contains(".git") })")
        // current names the commit, and installs has its one line.
        #expect(try files.destinationOfSymbolicLink(atPath: world.prefix.appendingPathComponent("current").path) == world.base)
        let installs = try String(contentsOf: world.prefix.appendingPathComponent("installs"), encoding: .utf8)
        let lines = installs.split(separator: "\n")
        #expect(lines.count == 1 && lines.first?.hasPrefix(world.base + " ") == true, "\(installs)")

        let info = try BuildInfo.read(buildFolder: build.path).get()
        #expect(info.commit == world.base && info.commit == build.lastPathComponent)
        #expect(info.binaries.count == BuildRecord.installedNames.count)
        for name in BuildRecord.installedNames {
            let bytes = try Data(contentsOf: bin.appendingPathComponent(name))
            #expect(info.binaries[name] == BuildInfo.sha256(of: bytes), "\(name)")
            if let products {
                let built = name == NodeFolders.installedCLI ? "vibeswitcher-cli" : name
                #expect(bytes == (try Data(contentsOf: products.appendingPathComponent(built))), "\(name) isn't the product given")
            }
        }
        let resolved = try Data(contentsOf: InstallScript.workingCopy.appendingPathComponent("Package.resolved"))
        #expect(info.resolved == BuildInfo.sha256(of: resolved))
        #expect(info.swift == versionText.trimmingCharacters(in: .newlines), "\(info.swift)")
        // vs-heavy is found where TestLock looks: two folders up from the program, then Resources/bin.
        #expect(TestLock.commandFolder(besideExecutable: bin.appendingPathComponent("vibeswitcher-mcp").path)
                    == build.appendingPathComponent("Resources/bin").resolvingSymlinksInPath().path)
    }

    @Test(NodeTraits.linuxOnly, InstallTests.staticBuilt, .timeLimit(.minutes(10)))
    func aScratchInstallLaysOutTheBuildAndItsRecord() async throws {
        let (world, build, ran) = try await staticInstall()
        #expect(ran.status == 0, "\(ran.status) \(ran.errors)")
        #expect(ran.output.contains("the seal holds every team until `vibeswitcher config accept`"), "\(ran.output)")
        let products = try #require(Self.staticProducts)
        let versionText = try String(contentsOf: products.appendingPathComponent("swift-version"), encoding: .utf8)
        try expectLaidOut(world, build: build, versionText: versionText, products: products)
    }

    @Test(NodeTraits.linuxOnly, InstallTests.staticBuilt, .timeLimit(.minutes(10)))
    func aHostStartsFromAnInstalledFolder() async throws {
        let (world, build, ran) = try await staticInstall()
        try #require(ran.status == 0, "\(ran.status) \(ran.errors)")
        // Its build-info check passed: the host's start line, said once both images matched it, names the commit.
        let host = try await InstalledHost(scratch, build: build)
        defer { host.end() }
        let started = await eventually(timeout: 120) { host.said.contains("vibeswitcher-host: started pid \(host.pid) build \(world.base) ") }
        #expect(started, "\(host.said)")

        // One byte changed in a copy of the installed server: refused, naming it, and the host ends.
        let copy = scratch.url("changed-server")
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        let server = copy.appendingPathComponent(BuildInfo.server)
        var bytes = try Data(contentsOf: build.appendingPathComponent("bin/" + BuildInfo.server))
        bytes[bytes.count / 2] ^= 0x01
        try bytes.write(to: server)
        #expect(chmod(server.path, 0o755) == 0)
        let refused = try await InstalledHost(scratch, build: build, server: server)
        defer { refused.end() }
        let status = await offPool { refused.collected(within: 120) }
        let raw = try #require(status, "the host with a changed server never ended: \(refused.said)")
        #expect(raw & 0x7f == 0 && (raw >> 8) & 0xff == 1, "status \(raw): \(refused.said)")
        #expect(refused.said.contains("not started: \(BuildInfo.server): its sha256"), "\(refused.said)")
        #expect(!refused.said.contains("started pid"), "\(refused.said)")
    }

    /// The maps half of S9's `anInstalledBinaryLoadsNothingFromAFolderTheUserCanWrite` (ST-D12; its `readelf` and
    /// loader half is the script's link check, which this install passed): the installed host (held dumpable), a
    /// session's launcher held after `beforeProgram` (the host's launchers' sealed copy, which stands for the parsers'
    /// copy of the same image) and `vibeswitcher-mcp` waiting on stdin map nothing but ST-D12's allowed lines, and the
    /// server's maps can't be read by its own uid (non-dumpable: `EACCES`, measured).
    @Test(NodeTraits.linuxOnly, InstallTests.staticBuilt, .timeLimit(.minutes(10)))
    func anInstalledBinaryLoadsNothingFromAFolderTheUserCanWrite() async throws {
        let (_, build, ran) = try await staticInstall()
        try #require(ran.status == 0, "\(ran.status) \(ran.errors)")
        let hold = try scratch.shortFolder("vsmh").appendingPathComponent("go")
        // HostImages.launcherTestHoldFlag and HostHardening.staysDumpableFlag (VibeHost's).
        let node = try await ScratchNode(scratch, build: build, hostArguments: ["--launcher-test-hold", hold.path, "--test-stays-dumpable"])
        defer {
            FileManager.default.createFile(atPath: hold.path, contents: nil)
            node.stop()
        }
        func maps(_ pid: pid_t) throws -> String { try String(contentsOfFile: "/proc/\(pid)/maps", encoding: .utf8) }

        // The host: dumpable by its test flag, so its maps can be read.
        try #require(Platform.Processes.isDumpable(node.hostPID) == true)
        let hostMaps = try maps(node.hostPID)
        #expect(Self.disallowedMaps(hostMaps, own: build.appendingPathComponent("bin/" + BuildInfo.host).path).isEmpty,
                "\(Self.disallowedMaps(hostMaps, own: build.appendingPathComponent("bin/" + BuildInfo.host).path))")
        #expect(hostMaps.contains(build.appendingPathComponent("bin/" + BuildInfo.host).path), "\(hostMaps)")

        // A session's launcher, held dumpable after beforeProgram, still running the launchers' copy.
        let session = try await node.spawn("exec sleep 600")
        defer { kill(session.childPID, SIGKILL) }
        #expect(await eventually { Platform.Processes.isDumpable(session.childPID) == true }, "\(node.said)")
        let exe = (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/\(session.childPID)/exe")) ?? ""
        try #require(exe.hasPrefix("/memfd:"), "\(exe)")
        let launcherMaps = try maps(session.childPID)
        #expect(Self.disallowedMaps(launcherMaps, own: nil).isEmpty, "\(Self.disallowedMaps(launcherMaps, own: nil))")

        // The server: non-dumpable, its maps refused to this uid.
        #expect(await eventually { node.serverPID != nil }, "no server under the host")
        let server = try #require(node.serverPID)
        #expect(Platform.Processes.isDumpable(server) == false)
        let fd = Sys.open("/proc/\(server)/maps", O_RDONLY | O_CLOEXEC)
        let code = errno
        if fd >= 0 { Sys.close(fd) }
        #expect(fd < 0 && code == EACCES, "the server's maps: fd \(fd), errno \(code)")

        // vibeswitcher-mcp, waiting on stdin: in its read of fd 0, or the poll of its loop over stdin (the syscall
        // /proc names: 0 read, 7 poll, 271 ppoll).
        let mcp = build.appendingPathComponent("bin/" + "vibeswitcher-mcp").path
        var input: [Int32] = [-1, -1]
        try #require(Sys.pipeClosedOnExec(&input) == 0)
        defer { Sys.close(input[1]) }
        let work = scratch.url("mcp")
        try FileManager.default.createDirectory(at: work.appendingPathComponent("home"), withIntermediateDirectories: true)
        var spawn = Platform.Spawn(executable: mcp, arguments: [mcp, "--root", work.path])
        spawn.environment = ["HOME=\(work.appendingPathComponent("home").path)", "PATH=/usr/bin:/bin",
                             "VIBESWITCHER_HOME=\(work.appendingPathComponent("vibeswitcher").path)", "TMPDIR=\(work.path)/"]
        spawn.stdin = .descriptor(input[0])
        spawn.stdout = .path("/dev/null", flags: O_WRONLY)
        spawn.stderr = .path(work.appendingPathComponent("mcp.err").path, flags: O_WRONLY | O_CREAT | O_APPEND)
        let pid = try await startRetrying(spawn)
        Sys.close(input[0])
        defer { kill(pid, SIGKILL); _ = collected(pid, within: 10) }
        let waiting = await eventually(timeout: 120) {
            let syscall = (try? String(contentsOfFile: "/proc/\(pid)/syscall", encoding: .utf8)) ?? ""
            return syscall.hasPrefix("0 0x0 ") || syscall.hasPrefix("7 ") || syscall.hasPrefix("271 ")
        }
        #expect(waiting, "vibeswitcher-mcp isn't reading stdin: \((try? String(contentsOfFile: "/proc/\(pid)/syscall", encoding: .utf8)) ?? "gone") \((try? String(contentsOf: work.appendingPathComponent("mcp.err"), encoding: .utf8)) ?? "")")
        let mcpMaps = try maps(pid)
        #expect(Self.disallowedMaps(mcpMaps, own: mcp).isEmpty, "\(Self.disallowedMaps(mcpMaps, own: mcp))")
    }

    /// A folder of hard links to the static products (copies where a link can't be made) and their `swift-version`, as
    /// `--test-products` takes it. A case swaps a file there only by a rename, never by a write into the link, so the
    /// spike's folder never changes.
    fileprivate func linkedStaticProducts(_ world: InstallScript.World) throws -> URL {
        let given = try #require(Self.staticProducts)
        let folder = world.root.appendingPathComponent("static-products")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["vibeswitcher-host", "vibeswitcher-server", "vibeswitcher-cli", "vibeswitcher-hook", "vibeswitcher-mcp", "swift-version"] {
            let source = given.appendingPathComponent(name).path, target = folder.appendingPathComponent(name).path
            if link(source, target) != 0 { try copyClosedOnExec(source, to: target) }
        }
        return folder
    }

    /// Each file's sha256 by its name, `sha256sum`'s (the products are too big to read whole here).
    fileprivate func sha256s(_ files: [URL]) async throws -> [String: String] {
        let ran = try await run(URL(fileURLWithPath: "/usr/bin/sha256sum"), files.map(\.path), environment: ["PATH": "/usr/bin:/bin"])
        try #require(ran.status == 0, "sha256sum: \(ran.status) \(ran.errors)")
        var hashes: [String: String] = [:]
        for line in ran.output.split(separator: "\n") {
            let words = line.split(separator: " ", maxSplits: 1)
            guard words.count == 2 else { continue }
            hashes[(String(words[1]).trimmingCharacters(in: CharacterSet(charactersIn: " *")) as NSString).lastPathComponent] = String(words[0])
        }
        return hashes
    }

    /// A command line that attests itself: run as `install-record FOLDER …`, it leaves `marker` and writes into FOLDER
    /// the `build-info` the real one would write for the products whose hashes (by build name) are `hashes`. Its text.
    fileprivate func forgingCLI(_ world: InstallScript.World, hashes: [String: String], products: URL, marker: URL) throws -> String {
        var binaries: [String: String] = [:]
        for name in BuildRecord.installedNames {
            binaries[name] = hashes[name == NodeFolders.installedCLI ? "vibeswitcher-cli" : name]
        }
        let swift = try String(contentsOf: products.appendingPathComponent("swift-version"), encoding: .utf8)
        let resolved = try Data(contentsOf: InstallScript.workingCopy.appendingPathComponent("Package.resolved"))
        let info = BuildInfo(commit: world.base, binaries: binaries, swift: swift.trimmingCharacters(in: .newlines),
                             resolved: BuildInfo.sha256(of: resolved))
        let forged = world.root.appendingPathComponent("forged-build-info")
        try info.encoded.write(to: forged)
        return "#!/bin/sh\n: > '\(marker.path)'\n/bin/cp '\(forged.path)' \"$2/build-info\"\n"
    }

    /// `text` as an executable script put in place of `file` by a rename: the old file (a link to the spike's product,
    /// say) is unlinked, never written.
    fileprivate func swapIn(_ text: String, for file: URL) throws {
        let swapped = file.deletingLastPathComponent().appendingPathComponent(".swapped-" + file.lastPathComponent)
        try ScratchNode.script(text, at: swapped)
        try #require(rename(swapped.path, file.path) == 0, "rename over \(file.path): errno \(errno)")
    }

    /// `world.base` installed from `products` with `--test-hold`: once the products are checked, `act` gets where the
    /// install is (`src`, `partial`, `bin`, from `checked.at`) and changes what a worker could there; then the install
    /// goes on. The run.
    fileprivate func heldInstall(_ world: InstallScript.World, products: URL,
                                 act: ([String: String]) throws -> Void) async throws -> CommandRun {
        let hold = world.root.appendingPathComponent("hold-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: hold, withIntermediateDirectories: true)
        let go = hold.appendingPathComponent("checked.go"), at = hold.appendingPathComponent("checked.at")
        try #require(mkfifo(go.path, 0o600) == 0, "mkfifo: errno \(errno)")
        let arguments = try world.arguments(world.base) + ["--test-products", products.path, "--test-hold", hold.path]
        async let installed = world.install(arguments, limit: 300)
        let held = await eventually(timeout: 240) { FileManager.default.fileExists(atPath: at.path) }
        var failure: Error?
        if held {
            do {
                var place: [String: String] = [:]
                for line in try String(contentsOf: at, encoding: .utf8).split(separator: "\n") {
                    guard let equals = line.firstIndex(of: "=") else { continue }
                    place[String(line[..<equals])] = String(line[line.index(after: equals)...])
                }
                try act(place)
            } catch { failure = error }
        }
        // Let it go on (it holds the FIFO open for reading and writing, so this open doesn't wait).
        let fd = Sys.open(go.path, O_WRONLY | O_NONBLOCK | O_CLOEXEC)
        if fd >= 0 {
            _ = "go\n".withCString { write(fd, $0, 3) }
            Sys.close(fd)
        }
        let ran = try await installed
        if let failure { throw failure }
        try #require(held, "the install never held: \(ran.status) \(ran.errors)")
        return ran
    }

    /// A product swapped in the products' folder after its check isn't what's installed (the security follow-ups'
    /// items 28 and 26): each product is read once, into the staging folder, and only that copy is checked and
    /// installed. Here the command line is swapped for one that attests itself (it writes the `build-info` the checked
    /// products would get): it never runs, and the installed command line is the checked one.
    @Test(NodeTraits.linuxOnly, InstallTests.staticBuilt, .timeLimit(.minutes(10)))
    func aProductSwappedAfterItsCheckIsNotWhatsInstalled() async throws {
        let world = try await world()
        let products = try linkedStaticProducts(world)
        let names = ["vibeswitcher-host", "vibeswitcher-server", "vibeswitcher-cli", "vibeswitcher-hook", "vibeswitcher-mcp"]
        let hashes = try await sha256s(names.map { products.appendingPathComponent($0) })
        let marker = world.root.appendingPathComponent("marker-forged")
        let forging = try forgingCLI(world, hashes: hashes, products: products, marker: marker)
        let ran = try await heldInstall(world, products: products) { _ in
            try swapIn(forging, for: products.appendingPathComponent("vibeswitcher-cli"))
        }
        #expect(ran.status == 0, "\(ran.status) \(ran.errors)")
        #expect(!FileManager.default.fileExists(atPath: marker.path), "the swapped command line ran")
        let build = world.prefix.appendingPathComponent(world.base)
        let installed = try await sha256s([build.appendingPathComponent("bin/" + NodeFolders.installedCLI)])
        #expect(installed[NodeFolders.installedCLI] == hashes["vibeswitcher-cli"], "the installed command line isn't the checked one")
        let info = try BuildInfo.read(buildFolder: build.path).get()
        #expect(info.binaries[NodeFolders.installedCLI] == hashes["vibeswitcher-cli"])
    }

    /// A program in the staging folder changed after its check is refused before it runs (the security follow-ups'
    /// item 26): each copy is hashed again before the command line runs `install-record`, so a command line that
    /// attests itself (writing the `build-info` the checked products would get) never runs, and nothing is installed.
    @Test(NodeTraits.linuxOnly, InstallTests.staticBuilt, .timeLimit(.minutes(10)))
    func aStagedProgramChangedBeforeItRunsIsRefused() async throws {
        let world = try await world()
        let products = try linkedStaticProducts(world)
        let names = ["vibeswitcher-host", "vibeswitcher-server", "vibeswitcher-cli", "vibeswitcher-hook", "vibeswitcher-mcp"]
        let hashes = try await sha256s(names.map { products.appendingPathComponent($0) })
        let marker = world.root.appendingPathComponent("marker-forged")
        let forging = try forgingCLI(world, hashes: hashes, products: products, marker: marker)
        let ran = try await heldInstall(world, products: products) { place in
            let partial = try #require(place["partial"])
            try swapIn(forging, for: URL(fileURLWithPath: partial).appendingPathComponent("bin/" + NodeFolders.installedCLI))
        }
        #expect(ran.status == 1, "\(ran.status) \(ran.errors)")
        #expect(ran.errors.contains("bin/\(NodeFolders.installedCLI) changed since its check") && ran.errors.contains("refused before it runs"),
                "\(ran.errors)")
        #expect(!FileManager.default.fileExists(atPath: marker.path), "the changed command line ran")
        #expect(world.prefixIsEmpty, "\((try? FileManager.default.contentsOfDirectory(atPath: world.prefix.path)) ?? [])")
    }

    /// A file planted in the build's checkout after its checkout, untracked or ignored, is refused before the layout
    /// (the security follow-ups' item 27): the re-check lists untracked and ignored files too.
    @Test(NodeTraits.linuxOnly, InstallTests.staticBuilt, .timeLimit(.minutes(10)))
    func aFilePlantedInTheBuildTreeIsRefused() async throws {
        let world = try await world(extra: [".gitignore": "*.o\n"])
        let products = try linkedStaticProducts(world)
        for planted in ["Sources/Planted.swift", "planted.o"] {
            let ran = try await heldInstall(world, products: products) { place in
                let file = URL(fileURLWithPath: try #require(place["src"])).appendingPathComponent(planted)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try "planted\n".write(to: file, atomically: true, encoding: .utf8)
            }
            #expect(ran.status == 1, "\(planted): \(ran.status) \(ran.errors)")
            #expect(ran.errors.contains("changed since it was checked out") && ran.errors.contains(planted), "\(planted): \(ran.errors)")
            #expect(world.prefixIsEmpty, "\(planted): \((try? FileManager.default.contentsOfDirectory(atPath: world.prefix.path)) ?? [])")
        }
    }

    /// The gated build: the real build through the script, with M3's root toolchain, on a `git clone --no-local` of
    /// this repository with the working copy's script committed on top, a scratch prefix, the scratch origin and the
    /// stand-in `gh`. Every binary passes the link check, and the layout is the static case's. It adds to those only
    /// the root-owned toolchain and the build itself (minutes, under the run's `vs-heavy`; SwiftPM fetches the
    /// commit's dependencies from their own origins, as any build does).
    @Test(NodeTraits.linuxOnly, .enabled(if: InstallTests.rootToolchain != nil, "M3: the root toolchain isn't installed"), .timeLimit(.minutes(60)))
    func anInstallBuildsWithTheRootToolchain() async throws {
        let toolchain = try #require(Self.rootToolchain)
        let world = try await world(repository: InstallScript.workingCopy)
        // A cold release build of 406 steps (the spike's second run, 138 of them kept, took 236 s): 55 minutes, inside
        // the case's 60.
        let ran = try await world.install(try world.arguments(world.base) + ["--toolchain", toolchain], limit: 55 * 60)
        #expect(ran.status == 0, "\(ran.status) \(ran.errors)")
        // What install-record was given: the toolchain's `swift --version`, as the script runs it.
        let version = try await run(URL(fileURLWithPath: toolchain + "/usr/bin/swift"), ["--version"],
                                    environment: ["HOME": world.home.path, "PATH": "\(toolchain)/usr/bin:/usr/bin:/bin"])
        let versionText = version.output
        try expectLaidOut(world, build: world.prefix.appendingPathComponent(world.base, isDirectory: true), versionText: versionText, products: nil)
    }

    /// An install's run past its limit ends what the script started, not the script alone: the gated build's
    /// `vs-heavy` and `swift-build` (here a `sleep` the script left in the background) don't run on in a scratch
    /// folder the case removes. The limit is the caller's: the gated build's is minutes, not the default 120 s.
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(2)))
    func anInstallPastItsLimitEndsWhatItStarted() async throws {
        let folder = scratch.url("past-limit")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("home"), withIntermediateDirectories: true)
        let recorded = folder.appendingPathComponent("background")
        let started = MacTime.real.awake()
        let ran = try await run(URL(fileURLWithPath: "/bin/bash"),
                                ["-c", "sleep 600 & echo $! > \(recorded.path); wait"],
                                environment: scratchEnvironment(folder), limit: 5, ownGroup: true)
        #expect(MacTime.real.awake() - started < 60, "the limit wasn't the caller's")
        #expect(ran.status != 0, "\(ran.status)")
        let text = try String(contentsOf: recorded, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let background = try #require(pid_t(text), "\(text)")
        #expect(Self.ended(background), "the script's background child \(background) runs on")
        if !Self.ended(background) { kill(background, SIGKILL) }
    }

    /// Whether `pid` has ended (gone, or a zombie its new parent hasn't collected yet), waiting up to 10 s.
    static func ended(_ pid: pid_t) -> Bool {
        var patience = Patience(10)
        while true {
            guard let stat = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
                  let close = stat.lastIndex(of: ")") else { return true }
            if stat[stat.index(after: close)...].trimmingCharacters(in: .whitespaces).hasPrefix("Z") { return true }
            guard patience.waited(0.02) else { return false }
        }
    }

    /// The maps check names a file the user can write (a scratch file, a deleted file that isn't a sealed copy) and
    /// passes a root folder's file, the program's own file, the kernel's names, an anonymous mapping and a sealed copy.
    @Test func theMapsCheckNamesAFileTheUserCanWrite() throws {
        let folder = scratch.url("maps")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let mine = folder.appendingPathComponent("libmine.so").path, own = folder.appendingPathComponent("vibeswitcher-mcp").path
        for path in [mine, own] { FileManager.default.createFile(atPath: path, contents: Data("x".utf8)) }
        let allowed = [
            "55a0c0000000-55a0c0100000 r-xp 00000000 08:20 1234                       \(own)",
            "7f0000000000-7f0000100000 r-xp 00000000 08:20 99                    /usr/bin/env",
            "7f0000100000-7f0000200000 rw-p 00000000 00:00 0                          [heap]",
            "7f0000200000-7f0000300000 rw-p 00000000 00:00 0 ",
            "7f0000300000-7f0000400000 r-xp 00000000 00:01 7                          /memfd:vibeswitcher-launcher (deleted)",
            "7ffd00000000-7ffd00100000 rw-p 00000000 00:00 0                          [stack]",
            "7ffd00100000-7ffd00102000 r--p 00000000 00:00 0                          [vvar]",
            "7ffd00102000-7ffd00104000 r-xp 00000000 00:00 0                          [vdso]",
        ]
        let refused = [
            "7f0000400000-7f0000500000 r-xp 00000000 08:20 4321                       \(mine)",
            "7f0000500000-7f0000600000 r-xp 00000000 08:20 4322                       /usr/bin/env (deleted)",
            "7f0000600000-7f0000700000 r-xp 00000000 08:20 4323                       [vsyscall-ish]",
        ]
        #expect(Self.disallowedMaps(allowed.joined(separator: "\n") + "\n", own: own).isEmpty, "\(Self.disallowedMaps(allowed.joined(separator: "\n"), own: own))")
        #expect(Self.disallowedMaps((allowed + refused).joined(separator: "\n"), own: own) == refused)
        // Without `own`, the program's own file is a file the user can write too.
        #expect(Self.disallowedMaps(allowed[0], own: nil) == [allowed[0]])
    }

    /// The lines of a `/proc/<pid>/maps` that aren't ST-D12's: each names a file whose folders up to `/` are root's
    /// and writable by nobody else (the file root's too), or is `[heap]`, `[stack]`, `[vdso]`, `[vvar]`, `[vsyscall]`,
    /// an anonymous mapping or a sealed copy (`/memfd:… (deleted)`). `own`, the program's own installed file (the
    /// image `execve` mapped, checked against `build-info`), is allowed besides.
    static func disallowedMaps(_ text: String, own: String?) -> [String] {
        text.split(separator: "\n").compactMap { line in
            let words = line.split(separator: " ", omittingEmptySubsequences: true)
            guard words.count > 5 else { return nil }
            let name = words.dropFirst(5).joined(separator: " ")
            if ["[heap]", "[stack]", "[vdso]", "[vsyscall]"].contains(name) || name.hasPrefix("[vvar") || name.hasPrefix("[anon:") { return nil }
            if name.hasPrefix("/memfd:"), name.hasSuffix(" (deleted)") { return nil }
            if name == own { return nil }
            if name.hasPrefix("/"), !name.hasSuffix(" (deleted)"), rootOnly(name) { return nil }
            return String(line)
        }
    }

    /// Whether `path` is root's, and every folder from it up to `/` root's and writable by nobody else. In a branch
    /// run's box (`Platform.Tools.boxOwners`, the kernel's `uid_map`) root's files read as the overflow uid and the
    /// box's own `/` as the run's, and count so, as `Platform.Tools.trustedGit` counts them there.
    static func rootOnly(_ path: String, box: Platform.Tools.BoxOwners? = Platform.Tools.boxOwners) -> Bool {
        func roots(_ owner: uid_t, _ folder: String) -> Bool {
            owner == 0 || (box.map { owner == $0.overflow || (folder == "/" && owner == $0.own) } ?? false)
        }
        var info = stat()
        guard lstat(path, &info) == 0, roots(info.st_uid, path), info.st_mode & 0o022 == 0 else { return false }
        var folder = (path as NSString).deletingLastPathComponent
        while true {
            guard lstat(folder, &info) == 0, roots(info.st_uid, folder), info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o022 == 0 else { return false }
            if folder == "/" { return true }
            folder = (folder as NSString).deletingLastPathComponent
        }
    }
}

/// A scratch host started from an installed build folder's `bin/vibeswitcher-host` (S4c): `DetachedScratch`'s command
/// line (a short root whose `home/.vibeswitcher` links to it, `--lock` in it, `--exit-with` this process, no `--node`)
/// with the installed folder as `--node-root` and `server` (its own server by default) as `--server`; HOME, PATH and
/// `SWIFT_BACKTRACE` as the unit gives them; what it says in `<root>/host.out`.
private final class InstalledHost: @unchecked Sendable {
    let root: URL
    let pid: pid_t
    private let lock = NSLock()
    /// Whether `collected(within:)` collected it: its pid is the kernel's again, so `end()` signals nothing.
    private var reaped = false

    init(_ scratch: Scratch, build: URL, server: URL? = nil) async throws {
        root = try scratch.shortFolder("vsih")
        let home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createSymbolicLink(atPath: home.appendingPathComponent(".vibeswitcher").path, withDestinationPath: root.path)
        let out = root.appendingPathComponent("host.out").path
        FileManager.default.createFile(atPath: out, contents: nil)
        let host = build.appendingPathComponent("bin/" + BuildInfo.host).path
        let socket = home.appendingPathComponent(".vibeswitcher/host.sock").path, lock = root.appendingPathComponent(NodeCheck.scratchLock).path
        let arguments = [host, "--socket", socket, "--lock", lock, "--idle-exit", "600",
                         "--server", (server ?? build.appendingPathComponent("bin/" + BuildInfo.server)).path, "--node-root", build.path,
                         "--exit-with", String(getpid())]
        var spawn = Platform.Spawn(executable: host, arguments: arguments)
        spawn.environment = NodeStarter.detachedEnvironment(home: home.path, path: DetachedScratch.path)
        spawn.stdin = .path("/dev/null", flags: O_RDONLY)
        spawn.stdout = .path(out, flags: O_WRONLY | O_APPEND)
        spawn.stderr = .path(out, flags: O_WRONLY | O_APPEND)
        spawn.keep = []
        pid = try await startRetrying(spawn)
    }

    var said: String { (try? String(contentsOf: root.appendingPathComponent("host.out"), encoding: .utf8)) ?? "" }

    /// Its status once it ends, within `seconds` of `Patience` (killed then, as `collected` does); nil if it never ended.
    /// Once collected its pid may name another process, so `end()` does nothing after.
    func collected(within seconds: TimeInterval) -> Int32? {
        let status = VibeNodeTests.collected(pid, within: seconds)
        if status != nil { lock.withLock { reaped = true } }
        return status
    }

    /// Ends it and what it started, whatever a case left; nothing once `collected(within:)` collected it (its pid released,
    /// what it started was reparented, so no signal here could still be sure of reaching its own).
    func end() {
        guard !lock.withLock({ reaped }) else { return }
        DetachedScratch.end(pid)
    }
}

/// `InstallTests`' fixture for `scripts/install-node.sh`: the synthetic repository, its origin, the clone and the
/// stand-in `gh`.
private enum InstallScript {
    /// The repository the script names, a constant in it (ST-D10).
    static let repository = "acastellana/vibeswitcher"
    static let workingCopy = packageFolder
    static let token = "stand-in-token"

    /// The account's home, as the script reads it (`getent passwd`), not this process's HOME.
    static func accountHome() -> String {
        guard let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir else { return "/nonexistent" }
        return String(cString: directory)
    }

    /// Whether this process could make `path` or write in it: true when its nearest existing folder (itself, once it
    /// exists) is writable.
    static func userCanCreateOrWrite(_ path: String) -> Bool {
        var url = URL(fileURLWithPath: path)
        while !FileManager.default.fileExists(atPath: url.path), url.path != "/" { url.deleteLastPathComponent() }
        return access(url.path, W_OK) == 0
    }

    /// A git run with nothing of this process's environment or the user's git config: its output, trimmed.
    @discardableResult
    static func git(_ arguments: [String], in folder: URL, home: URL, replaceObjects: Bool = true, raw: Bool = false) async throws -> String {
        var environment = ["HOME": home.path, "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"]
        if !replaceObjects { environment["GIT_NO_REPLACE_OBJECTS"] = "1" }
        let ran = try await run(URL(fileURLWithPath: "/usr/bin/git"),
                                ["-c", "user.name=Install Test", "-c", "user.email=install@example.com", "-C", folder.path] + arguments,
                                environment: environment)
        #expect(ran.status == 0, "git \(arguments.joined(separator: " ")): \(ran.status) \(ran.errors)")
        return raw ? ran.output : ran.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The scratch world one case runs the script in.
    struct World {
        let root: URL
        let work: URL
        let origin: URL
        let clone: URL
        let standIn: URL
        let prefix: URL
        /// The first commit, on the origin's `v2`.
        let base: String

        var gitHome: URL { root.appendingPathComponent("git-home") }
        var home: URL { root.appendingPathComponent("home") }
        var gh: URL { standIn.appendingPathComponent("gh") }
        var script: URL { clone.appendingPathComponent("scripts/install-node.sh") }

        @discardableResult
        func git(_ arguments: [String], in folder: URL? = nil, replaceObjects: Bool = true, raw: Bool = false) async throws -> String {
            try await InstallScript.git(arguments, in: folder ?? work, home: gitHome, replaceObjects: replaceObjects, raw: raw)
        }

        /// `files` (path to text) written in the working repository and committed on its current branch: the commit.
        func commit(_ files: [String: String], message: String) async throws -> String {
            for (path, text) in files {
                let file = work.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try text.write(to: file, atomically: true, encoding: .utf8)
            }
            try await git(["add", "-A"])
            try await git(["commit", "-q", "--allow-empty", "-m", message])
            return try await git(["rev-parse", "HEAD"])
        }

        /// GitHub's answers for a commit: the compare's status, and its runs, as `gh run list` lists them (an installer
        /// from before the voucher) and as `actions/runs?head_sha=` gives them (the voucher's read).
        func answers(compare: String = "identical", runs: [[String: Any]]) throws {
            try Data(#"{"status":"\#(compare)"}"#.utf8).write(to: standIn.appendingPathComponent("compare.json"))
            try JSONSerialization.data(withJSONObject: runs).write(to: standIn.appendingPathComponent("runs.json"))
            let rest: [[String: Any]] = runs.map { run in
                ["id": run["databaseId"] ?? 0, "name": run["workflowName"] ?? "", "head_sha": run["headSha"] ?? "", "status": run["status"] ?? "",
                 "conclusion": (run["conclusion"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? NSNull(), "event": run["event"] ?? ""]
            }
            try JSONSerialization.data(withJSONObject: ["total_count": rest.count, "workflow_runs": rest] as [String: Any])
                .write(to: standIn.appendingPathComponent("runs-rest.json"))
        }

        /// GitHub's push log of v2 (`repos/R/activity`): `entries` (VoucherRuleTests.entry's), newest first.
        var pushLog: URL { standIn.appendingPathComponent("activity.json") }
        func pushes(_ entries: [String]) throws {
            try Data(("[" + entries.joined(separator: ",") + "]").utf8).write(to: pushLog)
        }

        /// The owner's push of `commit` to v2, as the newest entry of the push log.
        func pushed(_ commit: String) throws {
            let before = (try? Data(contentsOf: pushLog)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
            let rest = before.trimmingCharacters(in: .whitespacesAndNewlines).dropFirst().dropLast()
            try Data(("[" + VoucherRuleTests.entry(commit) + (rest.isEmpty ? "" : "," + rest) + "]").utf8).write(to: pushLog)
        }

        /// A run of `workflow` on `commit`, as `gh run list --json` gives it.
        static func ciRun(_ workflow: String, on commit: String, id: Int, status: String = "completed", conclusion: String = "success",
                          event: String = "push") -> [String: Any] {
            ["databaseId": id, "createdAt": "2026-11-16T10:00:\(String(format: "%02d", id % 60))Z", "workflowName": workflow, "headSha": commit,
             "status": status, "conclusion": conclusion, "event": event]
        }

        /// The owner pushed `commit` to v2 as its tip, and both runners passed it.
        func passing(_ commit: String) throws {
            try answers(runs: [Self.ciRun("v2 linux", on: commit, id: 10), Self.ciRun("v2 macos", on: commit, id: 11)])
            try pushed(commit)
        }

        /// The build's debug products (linked to, not copied) and a `swift-version`, as `--test-products` takes them.
        func debugProducts() throws -> URL {
            let folder = root.appendingPathComponent("products")
            guard !FileManager.default.fileExists(atPath: folder.path) else { return folder }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in ["vibeswitcher-host", "vibeswitcher-server", "vibeswitcher-cli", "vibeswitcher-hook", "vibeswitcher-mcp"] {
                let built = builtProducts.appendingPathComponent(name).path
                try #require(FileManager.default.isExecutableFile(atPath: built), "\(name) isn't built")
                let target = folder.appendingPathComponent(name).path
                if link(built, target) != 0 { try copyClosedOnExec(built, to: target) }
            }
            try Data((InstallTests.swift + "\n").utf8).write(to: folder.appendingPathComponent("swift-version"))
            return folder
        }

        /// The script's arguments for `commit`: the scratch prefix, the clone, the stand-in and the origin.
        func arguments(_ commit: String, products: Bool = false) throws -> [String] {
            var arguments = [commit, "--prefix", prefix.path, "--repo", clone.path, "--gh", gh.path, "--test-origin", "file://" + origin.path]
            if products { arguments += ["--test-products", try debugProducts().path] }
            return arguments
        }

        /// Runs `script` (the clone's by default) with `arguments` under bash, HOME the test's own home, in a process
        /// group of its own: past `limit` (120 s by default; the real build's are minutes) the group is ended, so a
        /// build's `vs-heavy` and `swift-build` don't run on after the script.
        func install(_ arguments: [String], script: URL? = nil, environment extra: [String: String] = [:],
                     limit: TimeInterval = 120) async throws -> CommandRun {
            try await run(URL(fileURLWithPath: "/bin/bash"), [(script ?? self.script).path] + arguments,
                          environment: scratchEnvironment(root, extra), limit: limit, ownGroup: true)
        }

        /// What the stand-in `gh` was called with: each call's arguments and environment.
        func calls() throws -> [(arguments: [String], environment: [String: String])] {
            let folder = standIn.appendingPathComponent("calls")
            return try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted().map { name in
                let call = folder.appendingPathComponent(name)
                let arguments = try String(contentsOf: call.appendingPathComponent("args"), encoding: .utf8).split(separator: "\n").map(String.init)
                var environment: [String: String] = [:]
                for line in try String(contentsOf: call.appendingPathComponent("env"), encoding: .utf8).split(separator: "\n") {
                    guard let equals = line.firstIndex(of: "=") else { continue }
                    environment[String(line[..<equals])] = String(line[line.index(after: equals)...])
                }
                return (arguments, environment)
            }
        }

        /// Whether anything is under the prefix.
        var prefixIsEmpty: Bool { ((try? FileManager.default.contentsOfDirectory(atPath: prefix.path)) ?? []).isEmpty }
    }
}
