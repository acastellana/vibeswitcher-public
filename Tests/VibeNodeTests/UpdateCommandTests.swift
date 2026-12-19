import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// `vibeswitcher update` on a scratch node whose install root is its home's builds folder (`~/.vibeswitcher/v2/builds`,
/// which its vault watches), with a stand-in for install-node (`--test-installer`, a scratch node's alone) that lays the
/// build out as install-node does (the folder, `installs`, `current`): one code installs, switches, and accepts the
/// builds folder as the install left it, leaving any other held change held; a plant beside the install keeps the
/// folder held and refuses the switch; a failed install switches nothing and leaves no folder.
@Suite(NodeTraits.linuxOnly, .serialized, .timeLimit(.minutes(10)))
struct UpdateCommandTests {
    private let scratch = Scratch()
    static let (a, b) = (String(repeating: "a", count: 40), String(repeating: "b", count: 40))

    struct Rig {
        let node: ScratchNode
        let installs: URL
        let installer: URL
        /// A's folder, whose `Resources/install-node.sh` is the same stand-in (`--test-build`), and the file it writes
        /// as it starts.
        let buildA: URL
        let marker: URL
        /// Written by the stand-in when it runs with `--check-only` (a rig made with `checkOnly`).
        let checkMarker: URL
        /// A stand-in for systemd-run (`--test-scope`): it writes its arguments, then runs what follows `--`.
        let scope: URL
        let scopeArgs: URL
        var ran: Bool { FileManager.default.fileExists(atPath: marker.path) }
        var checked: Bool { FileManager.default.fileExists(atPath: checkMarker.path) }
        /// The arguments of `update` with the build's own script, through the scope's stand-in.
        func update(_ extra: [String] = []) -> [String] {
            ["update", UpdateCommandTests.b, "--test-build", buildA.path, "--test-scope", scope.path, "--long"] + extra
        }
    }

    /// A node running A from its home's builds folder, `current` naming A, B staged for the stand-in (its server a byte
    /// longer, as every switch between commits), the stand-in running `extra` (shell) after it lays B out. With
    /// `checkOnly` the stand-in takes `--check-only` as install-node does (by its text, `UpdateInstall.takesCheckOnly`),
    /// and runs that shell for it instead of the install.
    func rig(extra: String = "", fails: Bool = false, checkOnly: String? = nil, hostArguments: [String] = []) async throws -> Rig {
        let root = try scratch.shortFolder("vsn")
        let installs = root.appendingPathComponent("v2/builds", isDirectory: true)
        let buildA = try ScratchBuilds.install(commit: Self.a, into: installs)
        try FileManager.default.createSymbolicLink(atPath: installs.appendingPathComponent("current").path, withDestinationPath: Self.a)
        let staged = scratch.url("staged")
        var bytes = try Data(contentsOf: builtProducts.appendingPathComponent(BuildInfo.server))
        bytes.append(0)
        let padded = scratch.url("padded-server")
        try bytes.write(to: padded)
        try ScratchBuilds.install(commit: Self.b, into: staged, replacing: [BuildInfo.server: padded.path])
        let installer = scratch.url("installer")
        let marker = scratch.url("installer-ran")
        let checkMarker = scratch.url("installer-checked")
        let script = """
            #!/bin/bash
            set -e
            commit=$1
            shift
            prefix="" self_given="" check_only=0
            while (( $# )); do
                case $1 in
                    \(checkOnly == nil ? "" : "--check-only) check_only=1; shift ;;")
                    --prefix) prefix=$2; shift 2 ;;
                    --self) self_given=$2; shift 2 ;;
                    *) prefix=$1; shift ;;
                esac
            done
            if (( check_only )); then
                echo "checked ${self_given:+self=$self_given}" > '\(checkMarker.path)'
                \(checkOnly ?? "")
                exit 0
            fi
            echo "ran ${self_given:+self=$self_given}" > '\(marker.path)'
            echo "stand-in install of $commit"
            \(fails ? "/bin/cp -a -- '\(staged.path)/'\"$commit\" \"$prefix/$commit\"; echo 'the build failed' >&2; exit 3" : "")
            /bin/cp -a -- '\(staged.path)/'"$commit" "$prefix/$commit"
            printf '%s %s\\n' "$commit" "$(/usr/bin/date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$prefix/installs"
            /bin/ln -s -- "$commit" "$prefix/current.new" && /bin/mv -T -- "$prefix/current.new" "$prefix/current"
            \(extra)
            """
        try writeClosedOnExec(script, to: installer)
        let resources = buildA.appendingPathComponent("Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try writeClosedOnExec(script, to: resources.appendingPathComponent("install-node.sh"))
        let scope = scratch.url("scope"), scopeArgs = scratch.url("scope-args")
        try writeClosedOnExec("""
            #!/bin/bash
            printf '%s\\n' "$@" > '\(scopeArgs.path)'
            while [[ $# -gt 0 && $1 != -- ]]; do shift; done
            shift
            exec "$@"
            """, to: scope)
        let node = try await ScratchNode(scratch, reusing: root, build: buildA, hostArguments: hostArguments, installRoot: installs)
        return Rig(node: node, installs: installs, installer: installer, buildA: buildA, marker: marker, checkMarker: checkMarker, scope: scope, scopeArgs: scopeArgs)
    }

    /// `update` with no COMMIT (2026-12-03; the voucher rule, 2026-12-05): a look now names the newest installable
    /// build (B, a tip the owner pushed, with no CI run at all) and the newer tip a failed full run holds back (C) with
    /// each workflow's state, then installs B with one code; `--wait` stops at once with the reason, having asked and run
    /// nothing. GitHub is the scratch server's test answers.
    @Test func noCommitNamesTheOfferAndTheRedTipBesideIt() async throws {
        let (a, b, c) = (Self.a, Self.b, String(repeating: "c", count: 40))
        let answers = scratch.url("update-answers.json")
        let pushes = [UpdateWatch.Push(after: c, timestamp: "2026-12-05T09:00:00Z"), UpdateWatch.Push(after: b, timestamp: "2026-12-05T08:00:00Z")]
        let runs = [UpdateWatch.Run(databaseId: 3, workflowName: "v2 linux", headSha: c, status: "completed", conclusion: "success", event: "workflow_dispatch"),
                    UpdateWatch.Run(databaseId: 4, workflowName: "v2 macos", headSha: c, status: "completed", conclusion: "failure", event: "workflow_dispatch")]
        let compare: [String: UpdateWatch.Answers.Compare] = ["\(a)...\(b)": .init(status: "ahead", aheadBy: 3), "\(b)...v2": .init(status: "ahead"),
                                                              "\(a)...\(c)": .init(status: "ahead", aheadBy: 5), "\(c)...v2": .init(status: "identical")]
        try JSONEncoder().encode(UpdateWatch.Answers(running: a, pushes: pushes, runs: runs, compare: compare)).write(to: answers)
        let rig = try await rig(hostArguments: ["--server-arg", ServerArguments.testUpdateAnswersFlag + answers.path])
        let node = rig.node
        defer { node.stop() }
        _ = try await held(node)

        // --wait, C red: stopped at once with the reason; nothing asked or run.
        let red = try await node.runOnTerminal(["update", "--wait", "--test-installer", rig.installer.path])
        let redSaid = red.output + red.errors
        #expect(red.status == 77 && redSaid.contains("\(c) won't become installable: v2 linux success, v2 macos failure (run 4)")
                && redSaid.contains("`vibeswitcher update` installs \(b) now"), "\(red.status) \(redSaid)")
        #expect(!rig.ran && !redSaid.contains("and Enter"), "\(redSaid)")
        // The test flags are a scratch node's alone, and --wait isn't for a COMMIT given.
        let both = try await node.run(["update", b, "--wait"])
        #expect(both.status != 0 && (both.output + both.errors).contains("usage: vibeswitcher update [COMMIT | --wait] [--long]"), "\(both.errors)")

        // No --wait: the offer and why C isn't, then B installed and switched to with one code.
        let updated = try await node.runOnTerminal(["update", "--test-build", rig.buildA.path, "--test-scope", rig.scope.path, "--long"])
        let out = updated.output
        #expect(out.contains("newest installable: \(b) (3 commits ahead), a tip you pushed to v2 with no failed full CI run"), "\(out)\(updated.errors)")
        #expect(out.contains("newer, not installable: \(c) (5 commits ahead): v2 linux success, v2 macos failure (run 4) (a full CI run failed"), "\(out)")
        #expect(!out.contains("both CI runs"), "\(out)")
        #expect(updated.status == 0 && out.contains("installed \(b) in") && out.contains("updated to build \(String(b.prefix(12)))"),
                "\(updated.status) \(out)\(updated.errors)\n\(node.said)")
        #expect(out.components(separatedBy: "and Enter").count == 2, "\(out)")
    }

    func held(_ node: ScratchNode) async throws -> String {
        try await heldRun(node).output
    }

    /// `config held` of the node's home, whole: what it said on stderr too, for a failure's message.
    func heldRun(_ node: ScratchNode) async throws -> CommandRun {
        try await node.run(["config", "held", node.home.path, "--long"])
    }

    @Test func oneCodeInstallsSwitchesAndAcceptsTheBuildsFolderOnly() async throws {
        let rig = try await rig()
        let node = rig.node
        defer { node.stop() }
        // The vault's first look records the home as it is (a fresh vault that doesn't hold its first look).
        _ = try await held(node)
        // Held before: a program in the home's bin (code, so no quiet look seals it), which the code never accepts.
        let tool = node.home.appendingPathComponent("bin/tool")
        try FileManager.default.createDirectory(at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writeClosedOnExec("#!/bin/sh\n", to: tool)
        var seen = ""
        var patience = Patience(60)
        while !seen.contains("~/bin"), patience.lasts() {
            seen = try await held(node)
            if !seen.contains("~/bin") { try await Task.sleep(nanoseconds: 200_000_000) }
        }
        try #require(seen.contains("~/bin"), "\(seen)")
        let server = try #require(node.serverPID)

        // The build's own install script, as on the node (`--test-build`: the build this command line "runs from").
        let updated = try await node.runOnTerminal(rig.update())
        let out = updated.output
        // Run in a scope of the user's manager (here the stand-in), from the descriptor it was checked through.
        let scoped = (try? String(contentsOf: rig.scopeArgs, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
        #expect(Array(scoped.prefix(5)) == ["--user", "--scope", "--quiet", "--collect", "--"], "\(scoped)")
        #expect(scoped.contains { $0.hasPrefix("/dev/fd/") }, "\(scoped)")
        // From the sealed copy, its installed path given as --self (the stand-in takes it).
        let script = rig.buildA.appendingPathComponent("Resources/install-node.sh").path
        #expect(scoped.suffix(2) == ["--self", script], "\(scoped)")
        #expect((try? String(contentsOf: rig.marker, encoding: .utf8))?.contains("self=\(script)") == true)
        #expect(updated.status == 0, "\(out)\(updated.errors)\n\(node.said)")
        #expect(out.contains("This updates the node from the build of commit \(Self.a) to \(Self.b)") && out.contains("these stay held: ~/bin"),
                "\(out)")
        #expect(out.contains("if the build supports it") && !out.contains("restart each running lead once after"), "\(out)")
        #expect(out.contains("stand-in install of \(Self.b)") && out.contains("installed \(Self.b) in"), "\(out)")
        #expect(out.contains("accepted with this code: ~/.vibeswitcher/v2/builds"), "\(out)\n\(node.said)")
        #expect(out.contains("handed over") && out.contains("the new build's server answers"), "\(out)")
        // The code asked once.
        #expect(out.components(separatedBy: "and Enter").count == 2, "\(out)")
        let hello = try WireClient(node).hello
        #expect(hello.server.pid != server && hello.server.commit == Self.b, "\(hello.server)")
        let now = try await heldRun(node)
        #expect(!now.output.contains("~/.vibeswitcher/v2/builds") && now.output.contains("~/bin"), "\(now.status) \(now.output)\(now.errors)\n\(node.said)")
    }

    @Test func aPlantBesideTheInstallKeepsTheBuildsFolderHeldAndSwitchesNothing() async throws {
        let rig = try await rig(extra: "echo planted > \"$prefix/\(Self.a)/planted\"")
        let node = rig.node
        defer { node.stop() }
        let updated = try await node.runOnTerminal(["update", Self.b, "--test-installer", rig.installer.path, "--long"])
        let out = updated.output + updated.errors
        #expect(updated.status != 0, "\(out)\n\(node.said)")
        #expect(out.contains("the builds folder changed beyond this install (\(Self.a) changed)"), "\(out)")
        #expect(!out.contains("accepted with this code"), "\(out)")
        #expect(try WireClient(node).hello.server.commit != Self.b)
        let after = try await heldRun(node)
        #expect(after.output.contains("~/.vibeswitcher/v2/builds"), "\(after.status) \(after.output)\(after.errors)\n\(node.said)")
    }

    @Test func aFailedInstallSwitchesNothingAndLeavesNoFolder() async throws {
        let rig = try await rig(fails: true)
        let node = rig.node
        defer { node.stop() }
        let updated = try await node.runOnTerminal(["update", Self.b, "--test-installer", rig.installer.path, "--long"])
        let out = updated.output + updated.errors
        #expect(updated.status != 0 && out.contains("the install of \(Self.b) failed (exit 3") && out.contains("nothing was switched")
                && out.contains("the folder it made is removed"), "\(out)")
        #expect(!FileManager.default.fileExists(atPath: rig.installs.appendingPathComponent(Self.b).path))
    }

    /// The script `update` runs (the review of 16f0ce69, U1) is the install-node of the build its command line runs
    /// from, only while `current` names that build and the builds folder is the accepted one: a repointed `current`,
    /// an edited script, any held change under the builds folder: refused before the code is asked and before
    /// anything runs.
    @Test func aRepointedCurrentAnEditedScriptOrAHeldBuildsFolderRunsNothing() async throws {
        let rig = try await rig()
        let node = rig.node
        defer { node.stop() }
        _ = try await held(node)
        func refused(_ says: String) async throws {
            let updated = try await node.runOnTerminal(rig.update())
            let out = updated.output + updated.errors
            #expect(updated.status != 0 && out.contains(says) && !out.contains("and Enter"), "\(out)\n\(node.said)")
            #expect(!rig.ran, "the script ran")
        }
        // `current` repointed to another installed build.
        let c = String(repeating: "c", count: 40)
        try ScratchBuilds.install(commit: c, into: rig.installs)
        let current = rig.installs.appendingPathComponent("current")
        try FileManager.default.removeItem(at: current)
        try FileManager.default.createSymbolicLink(atPath: current.path, withDestinationPath: c)
        try await refused("current names \(rig.installs.appendingPathComponent(c).path), not the build this command line runs from")
        try FileManager.default.removeItem(at: current)
        try FileManager.default.createSymbolicLink(atPath: current.path, withDestinationPath: Self.a)
        // Back as it was named, the folder still isn't the accepted one (the link's and C's times): held. The refusal ends
        // with the next step (`NextStep`): the held card's own accept, its id filled in.
        try await refused("the builds folder has a change you haven't accepted")
        // On a pty (`ScratchNodes.onTerminal`) stdout and stderr are one stream, in `output`; `script` ends lines with CR.
        let heldRefusal = try await node.runOnTerminal(rig.update())
        let said = heldRefusal.output + heldRefusal.errors
        // The refusal ends with the receipt (CLIOutcome): "Needs you: <reason>", then the command that settles it as the
        // last line; the advice is printed once, so there is no separate "next:" line.
        let lines = said.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let lastLine = lines.last ?? ""
        let reasonLine = lines.dropLast().last ?? ""
        #expect(lastLine.hasPrefix("vibeswitcher config accept local:card:"), "last line: \(lastLine)\nwhole output:\n\(said)")
        #expect(reasonLine.hasPrefix("Needs you: ") && reasonLine.contains("the builds folder"), "\(reasonLine)\nwhole output:\n\(said)")
        #expect(!lines.contains { $0.hasPrefix("next: ") }, "\(said)")
        // The script edited (in place, its bytes): the same, and it never runs.
        let script = rig.buildA.appendingPathComponent("Resources/install-node.sh")
        let handle = try FileHandle(forWritingTo: script)
        handle.seekToEndOfFile()
        handle.write(Data("\necho planted\n".utf8))
        try handle.close()
        try await refused("the builds folder has a change you haven't accepted")
    }

    /// The script is run through the descriptor it was checked through (the re-read of e2fa0714, B): another script
    /// renamed into its place before it is opened is refused (its inode isn't the listing's); after it is opened, the
    /// original is what runs, never the swap.
    @Test func aScriptSwappedInAfterTheListingIsNeverWhatRuns() async throws {
        for point in ["before-open", "after-open"] {
            let rig = try await rig()
            let node = rig.node
            defer { node.stop() }
            _ = try await held(node)
            let holds = scratch.url("holds-\(point)")
            try FileManager.default.createDirectory(at: holds, withIntermediateDirectories: true)
            for other in ["before-open", "after-open", "after-copy"] where other != point {
                FileManager.default.createFile(atPath: holds.appendingPathComponent("go-" + other).path, contents: nil)
            }
            async let updated = node.runOnTerminal(rig.update(["--test-hold", holds.path]))
            try #require(await eventually(timeout: 120) { FileManager.default.fileExists(atPath: holds.appendingPathComponent("at-" + point).path) })
            // Another script, written beside it and renamed over it, as a session would.
            let script = rig.buildA.appendingPathComponent("Resources/install-node.sh")
            let swap = rig.buildA.appendingPathComponent("Resources/swap")
            try writeClosedOnExec("#!/bin/bash\necho swapped > '\(rig.marker.path)'\n", to: swap)
            try #require(rename(swap.path, script.path) == 0)
            for go in ["before-open", "after-open"] { FileManager.default.createFile(atPath: holds.appendingPathComponent("go-" + go).path, contents: nil) }
            let run = try await updated
            let said = (try? String(contentsOf: rig.marker, encoding: .utf8)) ?? ""
            #expect(!said.contains("swapped"), "\(point): the swap ran: \(run.output)")
            if point == "before-open" {
                #expect(run.status != 0 && (run.output + run.errors).contains("isn't the file the accepted builds folder lists") && !rig.ran, "\(run.output)\(run.errors)")
            } else {
                // The open file's inode lost its name (its change time moved): refused before its copy, or the original ran.
                #expect(said.contains("ran") || (run.output + run.errors).contains("changed after the accepted builds folder was read"),
                        "\(point): \(run.output)\(run.errors)")
            }
        }
    }

    /// The seamless-install report's D1: install-node's `--check-only`, run as the install runs (the build's own script,
    /// from its sealed copy, in the scope), before the code. A commit CI hasn't passed is refused there, and no code is
    /// asked and nothing installed.
    @Test func aRedCommitIsRefusedBeforeTheCodeIsAsked() async throws {
        let rig = try await rig(checkOnly: """
            echo "checking $commit against this node (nothing is built, written or installed)"
            echo "install-node: CI: v2 linux's latest run on $commit is run 7 in_progress/, not completed/success" >&2
            exit 67
            """)
        let node = rig.node
        defer { node.stop() }
        _ = try await held(node)
        let updated = try await node.runOnTerminal(rig.update())
        let out = updated.output + updated.errors
        #expect(updated.status != 0, "\(out)\n\(node.said)")
        #expect(out.contains("CI: v2 linux's latest run on \(Self.b) is run 7 in_progress/, not completed/success"), "\(out)")
        #expect(out.contains("can't be installed now (its checks before the build, exit 67): nothing was asked, installed or switched"), "\(out)")
        #expect(!out.contains("and Enter"), "a code was asked: \(out)")
        // Run as the install runs: in the scope, from the sealed copy, its installed path as --self.
        let script = rig.buildA.appendingPathComponent("Resources/install-node.sh").path
        #expect((try? String(contentsOf: rig.checkMarker, encoding: .utf8))?.contains("self=\(script)") == true)
        let scoped = (try? String(contentsOf: rig.scopeArgs, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
        #expect(Array(scoped.prefix(5)) == ["--user", "--scope", "--quiet", "--collect", "--"] && scoped.last == "--check-only", "\(scoped)")
        #expect(!rig.ran, "the install ran")
        #expect(try WireClient(node).hello.server.commit == Self.a)
    }

    /// Checks that pass are said, each, before the one code; then the update goes on as before.
    @Test func aPassingPreflightIsSaidBeforeTheCode() async throws {
        let rig = try await rig(checkOnly: """
            echo "checking $commit against this node (nothing is built, written or installed)"
            echo "  ok   on v2, and pushed there as its tip by the owner (acastellana); full CI: none run yet"
            echo "$commit can be installed by this installer: nothing was built, written or installed"
            """)
        let node = rig.node
        defer { node.stop() }
        _ = try await held(node)
        let updated = try await node.runOnTerminal(rig.update())
        let out = updated.output
        #expect(updated.status == 0, "\(out)\(updated.errors)\n\(node.said)")
        let checked = try #require(out.range(of: "ok   on v2, and pushed there as its tip by the owner (acastellana); full CI: none run yet"), "\(out)")
        let asked = try #require(out.range(of: "and Enter"), "\(out)")
        #expect(checked.lowerBound < asked.lowerBound, "the checks came after the code: \(out)")
        #expect(out.components(separatedBy: "and Enter").count == 2, "\(out)")
        #expect(rig.checked && rig.ran && out.contains("installed \(Self.b) in"), "\(out)")
        #expect(try WireClient(node).hello.server.commit == Self.b)
    }

    /// A held builds folder: `update` runs nothing (not even the checks), and shows the builds folder's change alone, a
    /// card of its own, with what the node's own look says of CI. That card's accept seals the builds folder alone: what
    /// else is held stays held; then the update runs.
    @Test func aHeldBuildsFolderIsShownAloneAndAcceptedAlone() async throws {
        let rig = try await rig(checkOnly: "echo \"  ok   on v2, and pushed there as its tip by the owner (acastellana); full CI: none run yet\"")
        let node = rig.node
        defer { node.stop() }
        _ = try await held(node)
        // Held: a program in the home's bin, and a file put in the builds folder.
        let tool = node.home.appendingPathComponent("bin/tool")
        try FileManager.default.createDirectory(at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writeClosedOnExec("#!/bin/sh\n", to: tool)
        try Data("planted\n".utf8).write(to: rig.installs.appendingPathComponent("planted"))
        var seen = ""
        var patience = Patience(60)
        while !(seen.contains("~/bin") && seen.contains("~/.vibeswitcher/v2/builds")), patience.lasts() {
            seen = try await held(node)
            if !(seen.contains("~/bin") && seen.contains("~/.vibeswitcher/v2/builds")) { try await Task.sleep(nanoseconds: 200_000_000) }
        }
        try #require(seen.contains("~/bin") && seen.contains("~/.vibeswitcher/v2/builds"), "\(seen)")

        let refused = try await node.runOnTerminal(rig.update())
        let out = refused.output + refused.errors
        #expect(refused.status != 0 && out.contains("the builds folder has a change you haven't accepted"), "\(out)\n\(node.said)")
        #expect(out.contains("~/.vibeswitcher/v2/builds") && !out.contains("~/bin"), "the card isn't the builds folder's alone: \(out)")
        #expect(out.contains("CI: the node's own look"), "\(out)")
        #expect(!out.contains("and Enter") && !rig.checked && !rig.ran, "something ran: \(out)")
        let prompt = "accept it with: vibeswitcher config accept "
        // Read wherever the line has it (a terminal's lines end in "\r\n", and what precedes it on its line isn't this test's).
        let card = try #require(out.range(of: prompt).map { String(out[$0.upperBound...].prefix { !$0.isWhitespace }) }.flatMap { $0.isEmpty ? nil : $0 }, "\(out)")

        let accepted = try await node.runOnTerminal(["config", "accept", card])
        #expect(accepted.status == 0, "\(accepted.output)\(accepted.errors)\n\(node.said)")
        #expect(accepted.output.contains("This accepts only ~/.vibeswitcher/v2/builds"), "\(accepted.output)")
        let now = try await heldRun(node)
        #expect(!now.output.contains("~/.vibeswitcher/v2/builds") && now.output.contains("~/bin"), "\(now.status) \(now.output)\(now.errors)\n\(node.said)")

        let updated = try await node.runOnTerminal(rig.update())
        #expect(updated.status == 0 && rig.checked && rig.ran, "\(updated.output)\(updated.errors)\n\(node.said)")
    }

    /// A refused `update` ends with the step for the card it shows: the builds folder's own, not the home's whole one that
    /// lists it too. Accepting the whole one instead settles the folder: its own card closes, and the next step no longer
    /// names it.
    @Test func aHeldBuildsFoldersRefusalEndsWithItsOwnCardAndTheWholeOneSettlesIt() async throws {
        let rig = try await rig()
        let node = rig.node
        defer { node.stop() }
        _ = try await held(node)
        let tool = node.home.appendingPathComponent("bin/tool")
        try FileManager.default.createDirectory(at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writeClosedOnExec("#!/bin/sh\n", to: tool)
        try Data("planted\n".utf8).write(to: rig.installs.appendingPathComponent("planted"))
        try #require(await eventuallyAsync(timeout: 60) {
            let seen = (try? await held(node)) ?? ""
            return seen.contains("~/bin") && seen.contains(SwitchSeal.buildsName)
        }, "\(node.said)")

        let refused = try await node.runOnTerminal(rig.update())
        let out = refused.output + refused.errors
        let card = { (prompt: String) in out.range(of: prompt).map { String(out[$0.upperBound...].prefix { !$0.isWhitespace }) } }
        let alone = try #require(card("accept it with: vibeswitcher config accept "), "\(out)")
        // The receipt (CLIOutcome) prints the advice once, as its last line: the same card, no separate "next:" line.
        let lastLine = out.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty } ?? ""
        #expect(lastLine == "vibeswitcher config accept " + alone, "\(out)")

        let open = try #require(try await NodeAcceptanceTests.cards(node)).filter { $0.value["kind"] as? String == "config" }
        #expect(open[alone] != nil, "\(open.keys) \(alone)")
        let whole = try #require(open.keys.first { $0 != alone })
        let accepted = try await node.runOnTerminal(["config", "accept", whole])
        #expect(accepted.status == 0, "\(accepted.output)\(accepted.errors)\n\(node.said)")
        #expect(try await NodeAcceptanceTests.cards(node)?[alone] == nil, "the builds folder's own card stays open")
        let status = try await node.run(["status"])
        #expect(status.status == 0 && status.output.contains("next: ") && !status.output.contains("config accept"), "\(status.output)\(status.errors)")
    }

    /// With no COMMIT, what a held builds folder's refusal says of CI is the look this update just made, not the node's
    /// answer from before it (none here: the node hasn't looked since it started), which said "no answer yet" just after
    /// the offer was named.
    @Test func withNoCommitTheHeldBuildsLineSaysWhatTheLookFound() async throws {
        let (a, b) = (Self.a, Self.b)
        let answers = scratch.url("update-answers.json")
        let pushes = [UpdateWatch.Push(after: b, timestamp: "2026-12-05T08:00:00Z")]
        try JSONEncoder().encode(UpdateWatch.Answers(running: a, pushes: pushes, compare: ["\(a)...\(b)": .init(status: "ahead", aheadBy: 3), "\(b)...v2": .init(status: "identical")]))
            .write(to: answers)
        let rig = try await rig(hostArguments: ["--server-arg", ServerArguments.testUpdateAnswersFlag + answers.path])
        let node = rig.node
        defer { node.stop() }
        _ = try await held(node)
        try Data("planted\n".utf8).write(to: rig.installs.appendingPathComponent("planted"))
        try #require(await eventuallyAsync(timeout: 60) { (try? await held(node))?.contains("~/.vibeswitcher/v2/builds") == true }, "\(node.said)")

        let refused = try await node.runOnTerminal(["update", "--test-build", rig.buildA.path, "--test-scope", rig.scope.path])
        let out = refused.output + refused.errors
        #expect(refused.status != 0 && out.contains("newest installable: \(b)") && out.contains("the builds folder has a change you haven't accepted"), "\(out)\n\(node.said)")
        #expect(out.contains("found \(b.prefix(12)) is a tip you pushed to v2 with no failed full CI run") && !out.contains("has no answer yet"), "\(out)")
        #expect(!out.contains("and Enter") && !rig.ran, "\(out)")
    }

    /// A scratch node's `--test-build` never asks the user's manager: without a stand-in scope it is refused.
    @Test func theBuildsScriptNeedsAScope() async throws {
        let rig = try await rig()
        let node = rig.node
        defer { node.stop() }
        let refused = try await node.runOnTerminal(["update", Self.b, "--test-build", rig.buildA.path])
        #expect(refused.status != 0 && (refused.output + refused.errors).contains("needs --test-scope") && !rig.ran, "\(refused.output)")
    }

    /// A write in place (the same inode, its bytes rewritten) between the check and the run never runs (the review of
    /// a1ce87ce): before the sealed copy is made, the file's change time is no longer the listing's (refused); after it,
    /// the copy's bytes are what runs.
    @Test func aScriptRewrittenInPlaceIsNeverWhatRuns() async throws {
        for point in ["after-open", "after-copy"] {
            let rig = try await rig()
            let node = rig.node
            defer { node.stop() }
            _ = try await held(node)
            let holds = scratch.url("in-place-\(point)")
            try FileManager.default.createDirectory(at: holds, withIntermediateDirectories: true)
            // Only this point holds.
            for other in ["before-open", "after-open", "after-copy"] where other != point {
                FileManager.default.createFile(atPath: holds.appendingPathComponent("go-" + other).path, contents: nil)
            }
            async let updated = node.runOnTerminal(rig.update(["--test-hold", holds.path]))
            try #require(await eventually(timeout: 120) { FileManager.default.fileExists(atPath: holds.appendingPathComponent("at-" + point).path) })
            let script = rig.buildA.appendingPathComponent("Resources/install-node.sh")
            var before = stat(), after = stat()
            #expect(stat(script.path, &before) == 0)
            let handle = try FileHandle(forWritingTo: script)
            try handle.truncate(atOffset: 0)
            handle.write(Data("#!/bin/bash\necho rewritten > '\(rig.marker.path)'\n".utf8))
            try handle.close()
            #expect(stat(script.path, &after) == 0 && after.st_ino == before.st_ino, "the same inode")
            for go in ["before-open", "after-open", "after-copy"] { FileManager.default.createFile(atPath: holds.appendingPathComponent("go-" + go).path, contents: nil) }
            let run = try await updated
            let said = (try? String(contentsOf: rig.marker, encoding: .utf8)) ?? ""
            #expect(!said.contains("rewritten"), "\(point): the rewrite ran: \(run.output)")
            if point == "after-open" {
                #expect(run.status != 0 && (run.output + run.errors).contains("changed after the accepted builds folder was read") && !rig.ran,
                        "\(run.output)\(run.errors)")
            } else {
                #expect(said.hasPrefix("ran"), "\(point): the copy didn't run: \(run.output)\(run.errors)")
            }
        }
    }

    /// The update's one code accepts its follow-up's seal in the same step, as a switch's does (PR #8, 2026-11-30: both of
    /// the user's updates that day ended "build.seal wasn't sent: no typed code was asked for it" and needed `approve`).
    @Test func anUpdatesCodeSendsItsSealForThePromptedCommit() async throws {
        let rig = try await rig()
        let node = rig.node
        defer { node.stop() }
        _ = try await held(node)
        let updated = try await ScratchNodes.onTerminal(commandLine.path, rig.update(), environment: node.environment([SwitchTests.sealFollowUp: "1"]),
                                                        answer: { $0 })
        let said = updated.output + updated.errors
        #expect(updated.status == 0, "\(said)\n\(node.said)")
        #expect(said.contains("updated to build \(Self.b.prefix(12))"), "\(said)")
        try await SwitchTests.expectSealTaken(node, commit: Self.b, from: Self.a, said: said)
    }

    /// `update` likewise: a new server slower than the wait is a line, and the update's seal of the builds folder and
    /// its follow-up stand; exit 0.
    @Test func aServerSlowerThanTheWaitIsSaidNotAFailure() async throws {
        let rig = try await rig()
        let node = rig.node
        defer { node.stop() }
        _ = try await held(node)
        let updated = try await node.runOnTerminal(rig.update(["--test-server-wait", "1"]))
        let out = updated.output
        #expect(updated.status == 0, "\(out)\(updated.errors)\n\(node.said)")
        #expect(out.contains("accepted with this code: ~/.vibeswitcher/v2/builds") && out.contains("its server hasn't answered yet after"), "\(out)")
        #expect(out.contains("scratch node: no unit to rewrite"), "the follow-up didn't run: \(out)")
    }
}
