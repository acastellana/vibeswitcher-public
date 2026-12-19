#if os(macOS)
import Foundation
import Testing
import VibePlatform

/// scripts/install-node-mac.sh's `--check-only` (the seamless-install report's D1, C1's Mac part): every refusal that
/// needs no build comes first and alone, each check said as it passes, and nothing is built, written or installed; and
/// its build step (D2): the build's output goes to a log beside the builds folder, the terminal gets a progress line, and
/// a failed build its log's last 20 lines. Run on a scratch world: this checkout's installer committed to a scratch
/// origin's `v2`, its clone, a scratch prefix, GitHub's answers files (`--test-github`: its push log of v2 and its runs
/// of the commit, so no keychain read, no GitHub), the products plain files (`--test-products`), and the build a
/// stand-in (`--test-builder`). The voucher's cases end to end (VoucherRuleTests holds the rule's own).
@Suite(.serialized, .timeLimit(.minutes(10)))
struct InstallMacPreflightTests {
    private let scratch = Scratch()

    struct World {
        let root: URL
        var work: URL { root.appendingPathComponent("work") }
        var origin: URL { root.appendingPathComponent("origin.git") }
        var clone: URL { root.appendingPathComponent("clone") }
        var prefix: URL { root.appendingPathComponent("v2/builds") }
        var logs: URL { root.appendingPathComponent("v2/logs") }
        var home: URL { root.appendingPathComponent("home") }
        var products: URL { root.appendingPathComponent("products") }
        /// Written by the stand-in build when it runs.
        var built: URL { root.appendingPathComponent("built") }
        var script: URL { clone.appendingPathComponent("scripts/install-node-mac.sh") }

        @discardableResult
        func git(_ arguments: [String], in folder: URL? = nil) async throws -> String {
            let ran = try await run(URL(fileURLWithPath: "/usr/bin/git"),
                                    ["-c", "user.name=Install Test", "-c", "user.email=install@example.com", "-C", (folder ?? work).path] + arguments,
                                    environment: ["HOME": home.path, "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"])
            #expect(ran.status == 0, "git \(arguments.joined(separator: " ")): \(ran.status) \(ran.errors)")
            return ran.output.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        /// `files` committed on the working repository's `v2`, pushed to the origin, the clone at it: the commit.
        func onV2(_ files: [String: String], _ message: String) async throws -> String {
            for (path, text) in files {
                let file = work.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try text.write(to: file, atomically: true, encoding: .utf8)
            }
            try await git(["add", "-A"])
            try await git(["commit", "-q", "--allow-empty", "-m", message])
            let commit = try await git(["rev-parse", "HEAD"])
            try await git(["push", "-q", "file://" + origin.path, "v2:v2"])
            try await git(["fetch", "-q", "origin", "v2"], in: clone)
            try await git(["checkout", "-q", "--detach", commit], in: clone)
            return commit
        }

        /// GitHub's answers (`--test-github`): `log` its push log of v2, `runs` its runs of the commit.
        func github(_ answers: (log: String, runs: String)) throws -> URL {
            let folder = root.appendingPathComponent("github-\(UUID().uuidString.prefix(8))")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try answers.log.write(to: folder.appendingPathComponent("activity.json"), atomically: true, encoding: .utf8)
            try answers.runs.write(to: folder.appendingPathComponent("runs.json"), atomically: true, encoding: .utf8)
            return folder
        }

        /// The installer run as its header says (`env -i HOME PATH`, `/bin/bash -p`), on the scratch world. GitHub's
        /// answers `github`, else the owner's push of `commit` to v2 and no run.
        func install(_ commit: String, github: URL? = nil, builder: URL? = nil, _ extra: [String] = []) async throws -> CommandRun {
            let answers = try github ?? self.github(VoucherRuleTests.answers([VoucherRuleTests.entry(commit)]))
            var arguments = [script.path, commit, "--prefix", prefix.path, "--repo", clone.path, "--test-origin", "file://" + origin.path,
                             "--test-github", answers.path, "--test-products", products.path]
            if let builder { arguments += ["--test-builder", builder.path] }
            return try await run(URL(fileURLWithPath: "/bin/bash"), ["-p"] + arguments + extra,
                                 environment: ["HOME": home.path, "PATH": "/usr/bin:/bin"], ownGroup: true)
        }

        /// A stand-in build: `body` (shell), after it marks that it ran.
        func builder(_ body: String) throws -> URL {
            let file = root.appendingPathComponent("builder-\(UUID().uuidString.prefix(8))")
            try writeClosedOnExec("#!/bin/bash\n: > '\(built.path)'\n\(body)\n", to: file)
            return file
        }
    }

    /// The world: this checkout's installer and what it checks against the commit (its libraries, node-pins-mac.sh,
    /// .swift-version) committed on a scratch origin's `v2`, the clone at it, the products plain files.
    func world() async throws -> (World, String) {
        let world = World(root: scratch.url("macpre"))
        for folder in [world.work, world.home, world.products] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        var files: [String: String] = [:]
        let lib = packageFolder.appendingPathComponent("scripts/lib")
        let copied = ["scripts/install-node-mac.sh", "scripts/node-pins-mac.sh", ".swift-version"]
            + (try FileManager.default.contentsOfDirectory(atPath: lib.path)).filter { $0.hasSuffix(".sh") }.map { "scripts/lib/" + $0 }
        for path in copied { files[path] = try String(contentsOf: packageFolder.appendingPathComponent(path), encoding: .utf8) }
        try await world.git(["init", "-q", "-b", "v2"])
        try await run(URL(fileURLWithPath: "/usr/bin/git"), ["init", "-q", "--bare", world.origin.path],
                      environment: ["HOME": world.home.path, "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"])
        try await world.git(["config", "uploadpack.allowReachableSHA1InWant", "true"], in: world.origin)
        for (path, text) in files {
            let file = world.work.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        try await world.git(["add", "-A"])
        try await world.git(["commit", "-q", "-m", "base"])
        let base = try await world.git(["rev-parse", "HEAD"])
        try await world.git(["push", "-q", "file://" + world.origin.path, "v2:v2"])
        try await run(URL(fileURLWithPath: "/usr/bin/git"), ["clone", "-q", "-b", "v2", "file://" + world.origin.path, world.clone.path],
                      environment: ["HOME": world.home.path, "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"])
        try await world.git(["checkout", "-q", "--detach", base], in: world.clone)
        // Plain files: the products' check refuses them (69) after the build, never before it.
        for name in ["vibeswitcher-host", "vibeswitcher-server", "vibeswitcher-cli", "vibeswitcher-hook", "vibeswitcher-mcp", "vibeswitcher-trust"] {
            try Data("not a program\n".utf8).write(to: world.products.appendingPathComponent(name))
        }
        try Data("Swift version 6.4.2 (swift-6.4.2-RELEASE)\n".utf8).write(to: world.products.appendingPathComponent("swift-version"))
        return (world, base)
    }

    /// A tip the owner pushed, with no CI run: each check said as it passes, ending before the build; the prefix never made, the stand-in build
    /// never run.
    @Test func checkOnlySaysEachCheckAndBuildsAndWritesNothing() async throws {
        let (world, base) = try await world()
        let builder = try world.builder("echo building")
        let ran = try await world.install(base, builder: builder, ["--check-only"])
        #expect(ran.status == 0, "\(ran.status) \(ran.output)\(ran.errors)")
        let lines = ran.output.split(separator: "\n").map(String.init)
        #expect(lines.first == "checking \(base) against this Mac (nothing is built, written or installed)", "\(ran.output)")
        for said in ["  ok   the tools it runs are here", "  ok   ", " GB free for the programs in \(world.prefix.path)",
                     "  ok   the toolchain isn't checked: --test-products stands for the build",
                     "  ok   on v2, and pushed there as its tip by the repository's owner (acastellana) on \(VoucherRuleTests.pushedAt); "
                     + "full CI: v2 linux not run yet, v2 macos not run yet (a failed full run would refuse it; one not run yet doesn't)"] {
            #expect(ran.output.contains(said), "\(said): \(ran.output)")
        }
        #expect(lines.last == "\(base) can be installed by this installer: nothing was built, written or installed", "\(ran.output)")
        #expect(!ran.output.contains("checked out"), "\(ran.output)")
        #expect(!FileManager.default.fileExists(atPath: world.built.path), "the build ran")
        #expect(!FileManager.default.fileExists(atPath: world.prefix.path), "the prefix was made")
        #expect(!FileManager.default.fileExists(atPath: world.logs.path), "a log was made")
    }

    /// `--no-checkout` (`vibeswitcher update`'s, 2026-12-05: the node's own update runs from no checkout): no courtesy
    /// check, so a folder that isn't a checkout passes, which without it is refused (64); every other check as before.
    @Test func noCheckoutSkipsTheCourtesyCheckAndNothingElse() async throws {
        let (world, base) = try await world()
        let nowhere = world.root.appendingPathComponent("not-a-checkout-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: nowhere, withIntermediateDirectories: true)
        let refused = try await world.install(base, ["--repo", nowhere.path, "--check-only"])
        #expect(refused.status == 64 && (refused.output + refused.errors).contains("isn't a git checkout"), "\(refused.status) \(refused.output)\(refused.errors)")
        let ran = try await world.install(base, ["--repo", nowhere.path, "--no-checkout", "--check-only"])
        #expect(ran.status == 0, "\(ran.status) \(ran.output)\(ran.errors)")
        #expect(ran.output.contains("no checkout is checked: the node's own update (--no-checkout)"), "\(ran.output)")
        #expect(ran.output.split(separator: "\n").last == "\(base) can be installed by this installer: nothing was built, written or installed", "\(ran.output)")
    }

    /// A failed full run: refused (67) by `--check-only` as by the install, before any build, saying which and what to do.
    @Test func checkOnlyRefusesACommitWithAFailedFullRunBeforeTheBuild() async throws {
        let (world, base) = try await world()
        let builder = try world.builder("echo building")
        let red = try world.github(VoucherRuleTests.answers([VoucherRuleTests.entry(base)],
                                                            [VoucherRuleTests.run("v2 macos", 7, "failure", on: base)]))
        for extra in [["--check-only"], []] {
            let ran = try await world.install(base, github: red, builder: builder, extra)
            #expect(ran.status == 67 && ran.errors.contains("install-node-mac: CI: v2 macos's latest finished full run on \(base.prefix(12)) (run 7) ended failure, "
                                                            + "and a failed full run refuses the build until a later run of that workflow passes"),
                    "\(extra): \(ran.status) \(ran.output)\(ran.errors)")
        }
        #expect(!FileManager.default.fileExists(atPath: world.built.path), "the build ran")
        #expect(!FileManager.default.fileExists(atPath: world.prefix.appendingPathComponent(base).path), "a build folder was made")
    }

    /// On v2 but never a push's tip (the owner pushed a newer commit on top of it), another actor's push, a force-push:
    /// each refused (67) before any build, saying why in one line.
    @Test func aCommitTheOwnerDidntPushAsATipIsRefused() async throws {
        let (world, base) = try await world()
        let tip = try await world.onV2(["note.txt": "on top\n"], "the tip the owner pushed")
        let builder = try world.builder("echo building")
        let cases: [(String, (log: String, runs: String), String)] = [
            ("inside a push", VoucherRuleTests.answers([VoucherRuleTests.entry(tip, before: base)],
                                                       [VoucherRuleTests.run("v2 linux", 1, "success", on: base), VoucherRuleTests.run("v2 macos", 2, "success", on: base)]),
             "install-node-mac: \(base) was never the tip of a push to v2 by the repository's owner (acastellana)"),
            ("another actor", VoucherRuleTests.answers([VoucherRuleTests.entry(base, actor: "someone-else")]),
             "install-node-mac: \(base) was pushed to v2 by someone-else, not by the repository's owner (acastellana)"),
            ("a force-push", VoucherRuleTests.answers([VoucherRuleTests.entry(base, type: "force_push")]),
             "install-node-mac: \(base) was force-pushed to v2"),
        ]
        for (what, answers, said) in cases {
            let ran = try await world.install(base, github: try world.github(answers), builder: builder, ["--check-only"])
            #expect(ran.status == 67 && ran.errors.contains(said), "\(what): \(ran.status) \(ran.output)\(ran.errors)")
            #expect(ran.errors.split(separator: "\n").count == 1, "\(what): \(ran.errors)")
        }
        // The tip itself installs as far as --check-only goes.
        let ran = try await world.install(tip, builder: builder, ["--check-only"])
        #expect(ran.status == 0, "\(ran.status) \(ran.output)\(ran.errors)")
        #expect(!FileManager.default.fileExists(atPath: world.built.path), "the build ran")
    }

    /// A push log that isn't one, or runs that can't all be read: refused (1), nothing built.
    @Test func answersThatCantBeReadRefuse() async throws {
        let (world, base) = try await world()
        let builder = try world.builder("echo building")
        for answers in [(log: #"{"message":"Not Found"}"#, runs: VoucherRuleTests.answers([]).runs),
                        VoucherRuleTests.answers([VoucherRuleTests.entry(base)], [], total: 101)] {
            let ran = try await world.install(base, github: try world.github(answers), builder: builder, ["--check-only"])
            #expect(ran.status == 1, "\(answers): \(ran.status) \(ran.output)\(ran.errors)")
        }
        #expect(!FileManager.default.fileExists(atPath: world.built.path), "the build ran")
    }

    /// Too little room for the programs (the commit's installer asking for more than any disk has): refused (70) in the
    /// first seconds, before the fetch, by `--check-only` and the install alike.
    @Test func tooLittleRoomIsRefusedFirst() async throws {
        let (world, _) = try await world()
        let script = try String(contentsOf: world.script, encoding: .utf8)
        let roomy = script.replacingOccurrences(of: "    local -r products_need_kb=1048576\n", with: "    local -r products_need_kb=999999999999\n")
        try #require(roomy != script, "the installer names no products_need_kb")
        let commit = try await world.onV2(["scripts/install-node-mac.sh": roomy], "asks for more room than there is")
        let builder = try world.builder("echo building")
        for extra in [["--check-only"], []] {
            let ran = try await world.install(commit, builder: builder, extra)
            #expect(ran.status == 70 && ran.errors.contains("MB free, and an install needs 976562499 MB there for its programs"),
                    "\(extra): \(ran.status) \(ran.output)\(ran.errors)")
            #expect(!ran.output.contains("ok   on v2"), "\(ran.output)")
        }
        #expect(!FileManager.default.fileExists(atPath: world.built.path), "the build ran")
    }

    /// A stand-in build printing 500 warning lines (a step counter now and then), then exiting `status`.
    func chatty(_ world: World, status: Int = 0) throws -> URL {
        try world.builder("""
            for i in $(seq 1 500); do
                (( i % 100 != 50 )) || echo "[$i/500] Compiling Module$i"
                echo "warning: line $i"
            done
            exit \(status)
            """)
    }

    /// The build's log under the world's `logs`: its path and text.
    func buildLog(_ world: World, _ commit: String) throws -> (path: String, text: String) {
        let names = try FileManager.default.contentsOfDirectory(atPath: world.logs.path).filter { $0.hasPrefix("install-\(commit.prefix(12))-") && $0.hasSuffix(".log") }
        try #require(names.count == 1, "\(names)")
        let path = world.logs.appendingPathComponent(names[0]).path
        return (path, try String(contentsOfFile: path, encoding: .utf8))
    }

    /// D2: the build's output goes to its log, never the terminal, which gets its start (with the log's path) and its
    /// end; the products' check after it (plain files: refused, 69) as before.
    @Test func theBuildsOutputGoesToItsLogAndTheTerminalGetsAFewLines() async throws {
        let (world, base) = try await world()
        let ran = try await world.install(base, builder: try chatty(world))
        #expect(ran.status == 69, "\(ran.status) \(ran.output)\(ran.errors)")
        #expect(!(ran.output + ran.errors).contains("warning: line"), "\(ran.output)\(ran.errors)")
        let log = try buildLog(world, base)
        #expect(log.text.split(separator: "\n").filter { $0.hasPrefix("warning: line ") }.count == 500)
        #expect(log.text.contains("[350/500] Compiling Module350"))
        let lines = ran.output.split(separator: "\n").map(String.init)
        #expect(lines.count <= 3, "\(ran.output)")
        #expect(lines.contains("building \(base): the compiler's output goes to \(log.path)"), "\(ran.output)")
        #expect(lines.contains { $0.hasPrefix("built \(base) in ") }, "\(ran.output)")
    }

    /// D2: a failed build shows its log's last 20 lines, then the refusal, and exits as before (1).
    @Test func aFailedBuildShowsItsLogsLast20LinesAndExitsAsBefore() async throws {
        let (world, base) = try await world()
        let ran = try await world.install(base, builder: try chatty(world, status: 3))
        #expect(ran.status == 1, "\(ran.status) \(ran.errors)")
        let log = try buildLog(world, base)
        let errors = ran.errors.split(separator: "\n").map(String.init)
        #expect(errors.first == "install-node-mac: the build of \(base) failed; the last 20 lines of its output (all of it: \(log.path)):", "\(ran.errors)")
        #expect(Array(errors.dropFirst().prefix(20)) == (481...500).map { "  warning: line \($0)" }, "\(ran.errors)")
        #expect(errors.last == "install-node-mac: the build of \(base) failed (its output: \(log.path))", "\(ran.errors)")
        #expect(errors.count == 22, "\(ran.errors)")
        #expect(!ran.output.contains("warning: line"))
    }
}
#endif
