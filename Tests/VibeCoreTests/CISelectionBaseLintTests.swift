import Foundation
import Testing

/// The join's recorded selection base (scripts/ci/selection-base.txt, read by scripts/ci/select-tests.sh `base`): used
/// only when it names an ancestor of HEAD no older than HEAD's merge base with origin/v2, read from HEAD's parent, and
/// in a CI run only when GitHub says both full runs passed on it; else the merge base, as without it.
struct CISelectionBaseLintTests {
    let scratch = Scratch()

    /// A scratch repository with select-tests.sh in it, its commits made by `git`.
    final class Repo {
        let root: URL
        init(_ scratch: Scratch) throws {
            root = scratch.url("repo-\(UUID().uuidString.prefix(8))")
            try FileManager.default.createDirectory(at: root.appendingPathComponent("scripts/ci"), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: CITestMapLintTests.repo.appendingPathComponent("scripts/ci/select-tests.sh"),
                                             to: root.appendingPathComponent("scripts/ci/select-tests.sh"))
            try git(["init", "-q", "-b", "work"])
        }

        @discardableResult
        func git(_ arguments: [String]) throws -> String {
            try DependencyLockLintTests.run("/usr/bin/git", ["-C", root.path] + arguments, environment: [
                "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.invalid", "GIT_COMMITTER_NAME": "t",
                "GIT_COMMITTER_EMAIL": "t@example.invalid", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
            ]).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        /// A commit (the recorded base set to `base` first, when given): its id.
        func commit(_ message: String, base: String? = nil) throws -> String {
            if let base {
                try "# the base\n\(base) both full runs passed\n".write(to: root.appendingPathComponent("scripts/ci/selection-base.txt"), atomically: true, encoding: .utf8)
            }
            try git(["add", "-A"])
            try git(["commit", "-q", "--allow-empty", "-m", message])
            return try git(["rev-parse", "HEAD"])
        }

        /// select-tests.sh base HEAD: its exit and its line, in a CI run (GitHub's answer `runs`) or not.
        func base(ci: Bool = false, runs: String? = nil, scratch: Scratch) throws -> (status: Int32, line: String) {
            var environment = ["GITHUB_ACTIONS": ci ? "true" : "", "GITHUB_REPOSITORY": "", "BASE_RUNS": ""]
            if let runs {
                let file = scratch.url("runs-\(UUID().uuidString.prefix(8)).json")
                try runs.write(to: file, atomically: true, encoding: .utf8)
                environment["BASE_RUNS"] = file.path
            } else if ci {
                environment["BASE_RUNS"] = scratch.url("no-answer.json").path
            }
            let process = Process(), out = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [root.appendingPathComponent("scripts/ci/select-tests.sh").path, "base", "HEAD"]
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
            process.standardOutput = out
            try process.run()
            let line = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .newlines)
            #expect(waitForEnd(process))
            return (process.terminationStatus, line)
        }
    }

    /// GitHub's answer for runs on `commit`: `v2 linux` and `v2 macos` with those conclusions.
    static func runs(_ commit: String, linux: String, macos: String) -> String {
        """
        {"workflow_runs": [
          {"id": 10, "name": "v2 linux", "head_sha": "\(commit)", "event": "workflow_dispatch", "status": "completed", "conclusion": "failure"},
          {"id": 11, "name": "v2 linux", "head_sha": "\(commit)", "event": "workflow_dispatch", "status": "completed", "conclusion": "\(linux)"},
          {"id": 12, "name": "v2 macos", "head_sha": "\(commit)", "event": "push", "status": "completed", "conclusion": "\(macos)"},
          {"id": 13, "name": "v2 linux selected", "head_sha": "\(commit)", "event": "push", "status": "completed", "conclusion": "failure"}
        ]}
        """
    }

    @Test func aRecordedBaseNarrowsOnlyFromWhatWasTested() throws {
        let repo = try Repo(scratch)
        let root = try repo.commit("root")
        let merge = try repo.commit("on v2")
        try repo.git(["update-ref", "refs/remotes/origin/v2", merge])
        let green = try repo.commit("the join, green")

        // No file: the merge base, as before.
        var said = try repo.base(scratch: scratch)
        #expect(said.status == 0 && said.line.hasPrefix(merge + "\t") && said.line.contains("no scripts/ci/selection-base.txt in HEAD's parent"), "\(said)")

        // The commit that records the base doesn't select with it: read from its parent, which has none.
        _ = try repo.commit("record the base", base: green)
        said = try repo.base(scratch: scratch)
        #expect(said.line.hasPrefix(merge + "\t"), "\(said)")

        // The next commit does: outside CI, on its structure alone, saying so.
        _ = try repo.commit("more work")
        said = try repo.base(scratch: scratch)
        #expect(said.line.hasPrefix(green + "\t") && said.line.contains("not asked of GitHub outside CI"), "\(said)")

        // In a CI run, only when GitHub says both full runs' latest runs on it passed.
        said = try repo.base(ci: true, runs: Self.runs(green, linux: "success", macos: "success"), scratch: scratch)
        #expect(said.line.hasPrefix(green + "\t") && said.line.contains("both full runs passed on it"), "\(said)")
        said = try repo.base(ci: true, runs: Self.runs(green, linux: "success", macos: "failure"), scratch: scratch)
        #expect(said.line.hasPrefix(merge + "\t") && said.line.contains("GitHub doesn't say"), "\(said)")
        said = try repo.base(ci: true, runs: Self.runs(String(repeating: "0", count: 40), linux: "success", macos: "success"), scratch: scratch)
        #expect(said.line.hasPrefix(merge + "\t"), "runs on another commit: \(said)")
        said = try repo.base(ci: true, runs: "not json", scratch: scratch)
        #expect(said.line.hasPrefix(merge + "\t"), "an answer it can't read: \(said)")
        said = try repo.base(ci: true, scratch: scratch)
        #expect(said.line.hasPrefix(merge + "\t"), "no answer: \(said)")

        // Older than the merge base: passed over.
        _ = try repo.commit("an old base", base: root)
        _ = try repo.commit("after it")
        said = try repo.base(scratch: scratch)
        #expect(said.line.hasPrefix(merge + "\t") && said.line.contains("older than the merge base"), "\(said)")

        // Not an ancestor (another branch's commit): passed over.
        try repo.git(["checkout", "-q", "-b", "elsewhere", merge])
        let other = try repo.commit("another branch")
        try repo.git(["checkout", "-q", "work"])
        _ = try repo.commit("a stranger as base", base: other)
        _ = try repo.commit("after that")
        said = try repo.base(scratch: scratch)
        #expect(said.line.hasPrefix(merge + "\t") && said.line.contains("isn't an ancestor of HEAD"), "\(said)")

        // Not a commit at all.
        _ = try repo.commit("garbage", base: "not-a-commit")
        _ = try repo.commit("after garbage")
        said = try repo.base(scratch: scratch)
        #expect(said.line.hasPrefix(merge + "\t") && said.line.contains("names no commit here"), "\(said)")
    }

    /// With no origin/v2 there is no base at all: the selected run runs everything (exit 1), the file or not.
    @Test func noMergeBaseNoBase() throws {
        let repo = try Repo(scratch)
        let first = try repo.commit("root")
        _ = try repo.commit("record", base: first)
        _ = try repo.commit("next")
        let said = try repo.base(scratch: scratch)
        #expect(said.status == 1 && said.line.isEmpty, "\(said)")
    }
}
