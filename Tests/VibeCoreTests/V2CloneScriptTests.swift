#if canImport(Darwin)
import Foundation
import Testing
@testable import VibeCore

/// scripts/v2-clone.sh: a v2 task's clone of the join, edited in the task's worktree and built in a warm slot outside
/// it (docs/process/v2-warm-clones.md). Scratch layouts only: a main checkout with task worktrees under
/// `.vibeswitcher/worktrees`, a join repository and a pool, named by V2_CLONE_MAIN, V2_CLONE_JOIN and V2_CLONE_SLOTS;
/// the commands run are `cat`, `pwd` and the like, never a build. Each wait is on a process's end or a file it writes.
struct V2CloneScriptTests {
    static let script = LoadReportScriptTests.repo.appendingPathComponent("scripts/v2-clone.sh").path
    static let identity = ["GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.com",
                           "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.com"]
    let scratch = Scratch()
    let root: String
    var main: String { root + "/main" }
    var join: String { root + "/join" }
    var slots: String { main + "/.vibeswitcher/v2-slots" }

    init() throws {
        let made = scratch.url("v2clone")
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        root = Self.real(made.path)
        try FileManager.default.createDirectory(atPath: main + "/.vibeswitcher/worktrees", withIntermediateDirectories: true)
        try git(["init", "-q"], in: main)
        try FileManager.default.createDirectory(atPath: join + "/Sources", withIntermediateDirectories: true)
        try git(["init", "-q", "-b", "v2"], in: join)
        try write("one", to: join + "/Sources/a.swift")
        try write("keep", to: join + "/Sources/b.swift")
        try git(["add", "-A"], in: join)
        try git(["commit", "-q", "-m", "j1"], in: join)
    }

    static func real(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    @discardableResult
    func git(_ args: [String], in directory: String) throws -> String {
        let result = Git.run(args, in: directory, env: Self.identity)
        guard result.ok else { throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "git \(args): \(result.error)"]) }
        return result.output
    }

    func write(_ text: String, to path: String) throws {
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

    /// A task worktree `slug` (a repository at main/.vibeswitcher/worktrees/slug, as the script reads one).
    func worktree(_ slug: String) throws -> String {
        let path = main + "/.vibeswitcher/worktrees/" + slug
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        try git(["init", "-q"], in: path)
        return path
    }

    func environment(_ extra: [String: String], without removed: [String] = []) -> [String: String] {
        ProcessInfo.processInfo.environment
            .merging(["V2_CLONE_MAIN": main, "V2_CLONE_JOIN": join, "V2_CLONE_SLOTS": slots, "GIT_TERMINAL_PROMPT": "0"]) { $1 }
            .merging(Self.identity) { $1 }
            .merging(extra) { $1 }
            .filter { !removed.contains($0.key) }
    }

    /// The script started with `arguments` in `directory`; its output (stdout and stderr) comes from `finish`.
    func start(_ arguments: [String], in directory: String, env extra: [String: String] = [:], without removed: [String] = []) throws -> (Process, Pipe) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [Self.script] + arguments
        process.currentDirectoryURL = URL(fileURLWithPath: directory)
        process.environment = environment(extra, without: removed)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        try process.run()
        return (process, pipe)
    }

    func finish(_ started: (Process, Pipe)) async -> (status: Int32, output: String) {
        let (process, pipe) = started
        let output = await offPool { () -> String in
            let read = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            waitForEnd(process)
            return read
        }
        return (process.terminationStatus, output)
    }

    func run(_ arguments: [String], in directory: String, env extra: [String: String] = [:],
             without removed: [String] = []) async throws -> (status: Int32, output: String) {
        await finish(try start(arguments, in: directory, env: extra, without: removed))
    }

    // MARK: arguments

    @Test func argumentsAreCheckedBeforeAnythingIsMade() async throws {
        let task = try worktree("t1")
        for (arguments, says) in [([], "NAME is needed"), (["../up"], "NAME must be"), (["a", "v2", "extra"], "too many arguments"),
                                  (["--bogus"], "unknown option"), (["--pool", "0", "a"], "--pool needs"),
                                  (["--run", "a"], "needs -- and the command"), (["--run", "a", "--"], "needs a command"),
                                  (["--run"], "needs the NAME"), (["--release"], "needs the NAME")] {
            let result = try await run(arguments, in: task)
            #expect(result.status == 2, "\(arguments): \(result.output)")
            #expect(result.output.contains(says), "\(arguments): \(result.output)")
        }
        let result = try await run(["a", "no..branch"], in: task)
        #expect(result.status == 2 && result.output.contains("isn't a branch name"), "\(result.output)")
        #expect(!FileManager.default.fileExists(atPath: task + "/.vibeswitcher/a"))
        #expect(!FileManager.default.fileExists(atPath: slots))
    }

    // MARK: refusals

    @Test func itRefusesOutsideATaskWorktree() async throws {
        let outside = try await run(["w"], in: main)
        #expect(outside.status == 1 && outside.output.contains("run it inside a task worktree"), "\(outside.output)")
        let task = try worktree("t1")
        #expect(try await run(["w"], in: task).status == 0)
        // Inside the clone itself is not a task worktree either.
        let inClone = try await run(["w2"], in: task + "/.vibeswitcher/w")
        #expect(inClone.status == 1 && inClone.output.contains("run it inside a task worktree"), "\(inClone.output)")
        #expect(!FileManager.default.fileExists(atPath: main + "/.vibeswitcher/w"))
    }

    @Test func itRefusesAMissingOrDirtyJoinOrAMissingBranch() async throws {
        let task = try worktree("t1")
        let missing = try await run(["w"], in: task, env: ["V2_CLONE_JOIN": root + "/nowhere"])
        #expect(missing.status == 1 && missing.output.contains("the warm source is missing"), "\(missing.output)")

        try write("half done", to: join + "/Sources/a.swift")
        let dirty = try await run(["w"], in: task)
        #expect(dirty.status == 1 && dirty.output.contains("is dirty"), "\(dirty.output)")
        try git(["checkout", "--", "Sources/a.swift"], in: join)

        try write("x", to: join + "/.git/MERGE_HEAD")
        let merging = try await run(["w"], in: task)
        #expect(merging.status == 1 && merging.output.contains("a MERGE is under way"), "\(merging.output)")
        try FileManager.default.removeItem(atPath: join + "/.git/MERGE_HEAD")

        let noBranch = try await run(["w", "nope"], in: task)
        #expect(noBranch.status == 1 && noBranch.output.contains("has no branch nope"), "\(noBranch.output)")
        #expect(!FileManager.default.fileExists(atPath: task + "/.vibeswitcher/w"))
        #expect(try await run(["w"], in: task).status == 0)
    }

    // MARK: the loop

    @Test func runCopiesTheWorkingTreeEditsIncludedAndRunsThereNamingTheClonesFiles() async throws {
        let task = try worktree("t1")
        let made = try await run(["w"], in: task)
        #expect(made.status == 0, "\(made.output)")
        let clone = task + "/.vibeswitcher/w"
        #expect(try git(["symbolic-ref", "--short", "HEAD"], in: clone).trimmingCharacters(in: .whitespacesAndNewlines) == "v2")
        #expect(made.output.contains("slot-1"), "\(made.output)")

        // Uncommitted: an edit, a deletion, a new file; one more staged.
        try write("two", to: clone + "/Sources/a.swift")
        try FileManager.default.removeItem(atPath: clone + "/Sources/b.swift")
        try write("new", to: clone + "/Sources/c.swift")
        try write("staged", to: clone + "/Sources/d.swift")
        try git(["add", "Sources/d.swift"], in: clone)
        let before = try git(["status", "--porcelain"], in: clone)

        let ran = try await run(["--run", "w", "--", "bash", "-c", "pwd; ls Sources; cat Sources/a.swift; echo; echo \"at $PWD/Sources/a.swift\"; exit 3"], in: task)
        #expect(ran.status == 3, "the command's own status: \(ran.output)")
        let slot = Self.real(slots) + "/slot-1"
        let lines = ran.output.split(separator: "\n").map(String.init)
        #expect(lines.contains(clone), "pwd in the slot reads as the clone: \(ran.output)")
        #expect(lines.contains("a.swift") && lines.contains("c.swift") && lines.contains("d.swift") && !lines.contains("b.swift"), "\(ran.output)")
        #expect(lines.contains("two"), "\(ran.output)")
        #expect(lines.contains("at \(clone)/Sources/a.swift") && !ran.output.contains(slot + "/"), "\(ran.output)")
        #expect(read(slot + "/Sources/a.swift") == "two")
        #expect(!FileManager.default.fileExists(atPath: slot + "/Sources/b.swift"))
        // The clone's branch, index and files are as they were.
        #expect(try git(["status", "--porcelain"], in: clone) == before)
        #expect(try git(["rev-parse", "HEAD"], in: clone) == (try git(["rev-parse", "v2"], in: join)))

        // A later run takes the next state, and an ignored file SwiftPM would compile is not left behind in the slot.
        try write("three", to: clone + "/Sources/a.swift")
        try write("stale", to: slot + "/Sources/ignored.swift")
        try write("Sources/ignored.swift\n", to: slot + "/.git/info/exclude")
        let again = try await run(["--run", "w", "--", "cat", "Sources/a.swift"], in: task)
        #expect(again.status == 0 && again.output.contains("three"), "\(again.output)")
        #expect(!FileManager.default.fileExists(atPath: slot + "/Sources/ignored.swift"))
    }

    /// The script's own commits are v2-clone's; the command it runs sees the caller's git identity (or none), never
    /// v2-clone: a test that checks a commit's author (MergeProvenanceTests) reads its own fixture's, slot or no slot.
    @Test func theCommandSeesTheCallersGitIdentityNotTheScripts() async throws {
        let identityNames = ["GIT_AUTHOR_NAME", "GIT_AUTHOR_EMAIL", "GIT_COMMITTER_NAME", "GIT_COMMITTER_EMAIL"]
        let caller = ["GIT_AUTHOR_NAME": "T", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "T", "GIT_COMMITTER_EMAIL": "t@t"]
        func identity(in output: String) -> [String] {
            output.split(separator: "\n").map(String.init).filter { line in identityNames.contains { line.hasPrefix($0 + "=") } }.sorted()
        }
        let expected = ["GIT_AUTHOR_EMAIL=t@t", "GIT_AUTHOR_NAME=T", "GIT_COMMITTER_EMAIL=t@t", "GIT_COMMITTER_NAME=T"]
        let slotted = try worktree("t1"), unslotted = try worktree("t2")
        #expect(try await run(["--pool", "1", "w"], in: slotted).output.contains("slot-1"))
        let full = try await run(["--pool", "1", "w"], in: unslotted)
        #expect(full.output.contains("no slot"), "\(full.output)")

        for (task, path) in [(slotted, "slot-1"), (unslotted, "running in w itself")] {
            let ran = try await run(["--pool", "1", "--run", "w", "--", "env"], in: task, env: caller)
            #expect(ran.status == 0 && ran.output.contains(path), "\(ran.output)")
            #expect(identity(in: ran.output) == expected, "\(path): \(ran.output)")
            let bare = try await run(["--pool", "1", "--run", "w", "--", "env"], in: task, without: identityNames)
            #expect(bare.status == 0 && identity(in: bare.output).isEmpty, "\(path), no identity of the caller's: \(bare.output)")
        }
        // The snapshot the slot holds is still the script's own commit, under its own identity.
        let author = try git(["log", "-1", "--format=%an <%ae> / %cn <%ce>"], in: slots + "/slot-1")
        #expect(author.trimmingCharacters(in: .whitespacesAndNewlines) == "v2-clone <v2-clone@localhost> / v2-clone <v2-clone@localhost>")
    }

    @Test func eachTaskGetsItsOwnSlotAndAFullPoolBuildsInTheCloneItself() async throws {
        let first = try worktree("t1"), second = try worktree("t2"), third = try worktree("t3")
        #expect(try await run(["--pool", "2", "w"], in: first).output.contains("slot-1"))
        let next = try await run(["--pool", "2", "w"], in: second)
        #expect(next.output.contains("slot-2") && next.output.contains("slot-1 (busy:"), "\(next.output)")
        let full = try await run(["--pool", "2", "w"], in: third)
        #expect(full.status == 0 && full.output.contains("no slot"), "\(full.output)")
        let cold = try await run(["--pool", "2", "--run", "w", "--", "pwd"], in: third)
        #expect(cold.status == 0 && cold.output.contains("running in w itself"), "\(cold.output)")
        #expect(cold.output.split(separator: "\n").last.map(String.init) == third + "/.vibeswitcher/w", "\(cold.output)")

        // Given back, the slot goes to the next run that has none; a removed clone gives its slot back too.
        let released = try await run(["--release", "w"], in: first)
        #expect(released.status == 0 && released.output.contains("gave back slot-1"), "\(released.output)")
        let warm = try await run(["--pool", "2", "--run", "w", "--", "pwd"], in: third)
        #expect(warm.output.contains("w now has slot-1") && warm.output.contains(third + "/.vibeswitcher/w"), "\(warm.output)")
        try FileManager.default.removeItem(atPath: second + "/.vibeswitcher/w")
        let status = try await run(["--status"], in: first)
        #expect(status.output.contains("slot-2: free"), "\(status.output)")
        #expect(status.output.contains("slot-1: busy: \(third)/.vibeswitcher/w claims it"), "\(status.output)")
    }

    @Test func aDirtySlotIsNeverTaken() async throws {
        let earlier = try worktree("t0"), task = try worktree("t1")
        #expect(try await run(["w"], in: earlier).status == 0)
        #expect(try await run(["--release", "w"], in: earlier).status == 0)
        try write("someone's work", to: slots + "/slot-1/Sources/a.swift")
        let made = try await run(["w"], in: task)
        #expect(made.status == 0 && made.output.contains("slot-1 (dirty:") && made.output.contains("slot-2"), "\(made.output)")
        let ran = try await run(["--run", "w", "--", "cat", "Sources/a.swift"], in: task)
        #expect(ran.output.contains("one"), "\(ran.output)")
        #expect(read(slots + "/slot-1/Sources/a.swift") == "someone's work")
    }

    /// A second run on the same slot waits for the first: it can't change the sources under a build that's running.
    @Test func runsOnOneSlotTakeTurns() async throws {
        let task = try worktree("t1")
        #expect(try await run(["w"], in: task).status == 0)
        let clone = task + "/.vibeswitcher/w"
        let go = root + "/go", log = root + "/log"
        let first = try start(["--run", "w", "--", "bash", "-c",
                               "echo first-start >> \"$1\"; until [ -e \"$2\" ]; do sleep 0.02; done; cat Sources/a.swift; echo; echo first-end >> \"$1\"",
                               "-", log, go], in: task)
        #expect(await eventually { read(log)?.contains("first-start") == true })
        try write("two", to: clone + "/Sources/a.swift")
        let second = try start(["--run", "w", "--", "bash", "-c", "echo second-start >> \"$1\"; cat Sources/a.swift; echo", "-", log], in: task)
        // The second is waiting on the slot's lock (or, were there none, has already copied its tree and run).
        let slotLock = Self.real(slots) + "/slot-1.lock"
        #expect(await eventually {
            read(log)?.contains("second-start") == true
                || Shell.run(executable: "/usr/bin/pgrep", args: ["-f", slotLock], in: root, timeout: 10, grace: 1).output
                .split(separator: "\n").count >= 2
        })
        try write("", to: go)
        let firstResult = await finish(first), secondResult = await finish(second)
        #expect(firstResult.status == 0 && firstResult.output.split(separator: "\n").contains("one"), "\(firstResult.output)")
        #expect(secondResult.status == 0 && secondResult.output.split(separator: "\n").contains("two"), "\(secondResult.output)")
        #expect(read(log) == "first-start\nfirst-end\nsecond-start\n")
    }

    /// A slot given back while a run still builds in it stays out of use until that run ends.
    @Test func aSlotARunHoldsIsNotTakenEvenGivenBack() async throws {
        let task = try worktree("t1"), other = try worktree("t2")
        #expect(try await run(["w"], in: task).status == 0)
        let go = root + "/go", log = root + "/log"
        let holding = try start(["--run", "w", "--", "bash", "-c", "echo held >> \"$1\"; until [ -e \"$2\" ]; do sleep 0.02; done", "-", log, go], in: task)
        #expect(await eventually { read(log)?.contains("held") == true })
        #expect(try await run(["--release", "w"], in: task).output.contains("gave back slot-1"))
        let status = try await run(["--status"], in: task)
        #expect(status.output.contains("slot-1: busy: a run holds its lock"), "\(status.output)")
        let made = try await run(["w"], in: other)
        #expect(made.output.contains("slot-1 (busy: a run holds its lock)") && made.output.contains("slot-2"), "\(made.output)")
        try write("", to: go)
        #expect(await finish(holding).status == 0)
        #expect(try await run(["--status"], in: task).output.contains("slot-1: free"))
    }

    @Test func refreshBuildsTheJoinInAFreeSlotAndLeavesAClaimedOneAlone() async throws {
        let task = try worktree("t1"), other = try worktree("t2")
        #expect(try await run(["w"], in: task).status == 0)
        #expect(try await run(["w"], in: other).status == 0)
        #expect(try await run(["--release", "w"], in: other).status == 0)
        try write("moved", to: join + "/Sources/a.swift")
        try git(["commit", "-qam", "j2"], in: join)
        let refreshed = try await run(["--refresh", "2"], in: task, env: ["V2_CLONE_WARM": "cat Sources/a.swift > built.txt"])
        #expect(refreshed.status == 0, "\(refreshed.output)")
        #expect(refreshed.output.contains("slot-1 not refreshed: busy"), "\(refreshed.output)")
        #expect(refreshed.output.contains("slot-2 warm at"), "\(refreshed.output)")
        #expect(read(slots + "/slot-2/built.txt") == "moved")
        #expect(read(slots + "/slot-1/Sources/a.swift") == "one")
    }
}
#endif
