import Foundation
import Testing

/// scripts/ci/check-workflows.sh's rules for a shorter CI run that tests no less (docs/process/v2-ci-fast.md): the
/// concurrency groups, the build cache, the core job's shards. Each rule is shown refusing a planted violation; the
/// workflows as they are pass.
struct CIWorkflowRulesLintTests {
    static let repo = CITestMapLintTests.repo
    let scratch = Scratch()

    /// scripts/ci/check-workflows.sh on a copy of the workflows, `change` made to them: its exit and what it said.
    func check(_ change: (inout [String: String]) -> Void) throws -> (status: Int32, said: String) {
        let tree = scratch.url("check-\(UUID().uuidString.prefix(8))")
        let workflows = Self.repo.appendingPathComponent(".github/workflows")
        try FileManager.default.createDirectory(at: tree.appendingPathComponent("scripts/ci"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tree.appendingPathComponent(".github/workflows"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.repo.appendingPathComponent("scripts/ci/check-workflows.sh"),
                                         to: tree.appendingPathComponent("scripts/ci/check-workflows.sh"))
        var files: [String: String] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: workflows.path) where name.hasSuffix(".yml") {
            files[name] = try String(contentsOf: workflows.appendingPathComponent(name), encoding: .utf8)
        }
        change(&files)
        for (name, text) in files { try text.write(to: tree.appendingPathComponent(".github/workflows/\(name)"), atomically: true, encoding: .utf8) }
        let process = Process(), out = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [tree.appendingPathComponent("scripts/ci/check-workflows.sh").path]
        process.standardOutput = out
        process.standardError = out
        try process.run()
        let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(waitForEnd(process))
        return (process.terminationStatus, said)
    }

    /// `text` with its first `old` replaced by `new`; the test fails when there is none (a case that plants nothing).
    static func replacing(_ text: String?, _ old: String, _ new: String, sourceLocation: SourceLocation = #_sourceLocation) -> String? {
        guard let text, let range = text.range(of: old) else {
            Issue.record("nothing to change: \(old.prefix(80))", sourceLocation: sourceLocation)
            return text
        }
        return text.replacingCharacters(in: range, with: new)
    }

    /// `text` with `insert` put before the first `before` that comes after `after` (a job's own step).
    static func inserting(_ text: String?, _ insert: String, before: String, after: String, sourceLocation: SourceLocation = #_sourceLocation) -> String? {
        guard let text, let start = text.range(of: after), let at = text.range(of: before, range: start.upperBound..<text.endIndex) else {
            Issue.record("nowhere to insert: \(after) … \(before)", sourceLocation: sourceLocation)
            return text
        }
        return text.replacingCharacters(in: at.lowerBound..<at.lowerBound, with: insert)
    }

    static let restore = """
              - name: The build, from the cache
                uses: actions/cache/restore@55cc8345863c7cc4c66a329aec7e433d2d1c52a9
                with:
                  path: .build
                  key: ${{ steps.cache-key.outputs.key }}

        """
    static let save = """
              - name: Keep the build
                uses: actions/cache/save@55cc8345863c7cc4c66a329aec7e433d2d1c52a9
                with:
                  path: .build
                  key: ${{ steps.cache-key.outputs.key }}

        """

    @Test func theWorkflowsAsTheyArePass() throws {
        let asTheyAre = try check { _ in }
        #expect(asTheyAre.status == 0, "\(asTheyAre.said)")
    }

    /// Every run on v2 alone in its group (never cancelled, never left pending behind a newer one); any other branch's
    /// newer run cancels the one before; one group a workflow; no job's own concurrency.
    @Test func concurrencyNeverCancelsARunOnV2() throws {
        let cases: [(String, String, (inout [String: String]) -> Void)] = [
            ("v2's runs sharing one group", "concurrency: must be exactly", {
                $0["v2-linux.yml"] = Self.replacing($0["v2-linux.yml"], "github.ref == 'refs/heads/v2' && github.run_id || github.ref", "github.ref") }),
            ("v2's runs grouped by run but another branch's not", "concurrency: must be exactly", {
                $0["v2-macos.yml"] = Self.replacing($0["v2-macos.yml"], "github.ref == 'refs/heads/v2' && github.run_id || github.ref", "github.run_id") }),
            ("a newer run not cancelling the one before", "concurrency: must be exactly", {
                $0["v2-linux-selected.yml"] = Self.replacing($0["v2-linux-selected.yml"], "  cancel-in-progress: true\n", "  cancel-in-progress: false\n") }),
            ("two workflows in one group", "is another workflow's too", {
                $0["v2-tsan.yml"] = Self.replacing($0["v2-tsan.yml"], "group: v2-tsan-", "group: v2-nightly-") }),
            ("a job's own concurrency", "concurrency: may appear once", {
                $0["v2-linux.yml"] = Self.replacing($0["v2-linux.yml"], "  host:\n    runs-on: ubuntu-24.04\n", "  host:\n    runs-on: ubuntu-24.04\n    concurrency: host\n") }),
        ]
        for (what, says, change) in cases {
            let refused = try check(change)
            #expect(refused.status == 1 && refused.said.contains(says), "\(what): \(refused.status) \(refused.said)")
        }
    }

    /// The build cache: GitHub's own actions, pinned; restored after the checkout and the workflow check, from the key
    /// scripts/ci/build-cache.sh writes, into .build alone; kept by core's shard 1 only; none in a scheduled run; and no
    /// other expression anywhere.
    @Test func theBuildCacheKeepsItsPlace() throws {
        let cases: [(String, String, (inout [String: String]) -> Void)] = [
            ("the cache action by a tag", "isn't one of the pinned actions", {
                $0["v2-macos.yml"] = Self.replacing($0["v2-macos.yml"], "actions/cache/restore@55cc8345863c7cc4c66a329aec7e433d2d1c52a9", "actions/cache/restore@v6") }),
            ("the cache action that saves on its own", "isn't one of the pinned actions", {
                $0["v2-macos.yml"] = Self.replacing($0["v2-macos.yml"], "actions/cache/restore@", "actions/cache@") }),
            ("an expression in a run: line", "an expression this check doesn't allow", {
                $0["v2-linux.yml"] = Self.replacing($0["v2-linux.yml"], #"run: bash scripts/ci/core-shard.sh linux "$SHARD" 4"#, "run: bash scripts/ci/core-shard.sh linux ${{ matrix.shard }} 4") }),
            ("a key not from the key step", "an expression this check doesn't allow", {
                $0["v2-linux.yml"] = Self.replacing($0["v2-linux.yml"], "key: ${{ steps.cache-key.outputs.key }}", "key: ${{ github.sha }}") }),
            ("a cache of more than .build", "a build cache's path is .build", {
                $0["v2-linux.yml"] = Self.replacing($0["v2-linux.yml"], "          path: .build\n", "          path: .\n") }),
            ("a restore before the workflow check", "restored before the workflow check", {
                $0["v2-linux.yml"] = Self.inserting($0["v2-linux.yml"], Self.restore, before: "      - name: Check the workflows\n", after: "  host:\n") }),
            ("a restore before the checkout", "restored before the checkout", {
                $0["v2-macos.yml"] = Self.inserting($0["v2-macos.yml"], Self.restore, before: "      - uses: actions/checkout@", after: "  host:\n") }),
            ("a job other than core keeping the build", "kept only by core", {
                $0["v2-linux.yml"] = Self.inserting($0["v2-linux.yml"], Self.save, before: "      - name: Tests\n        run: bash scripts/test.sh --filter 'VibeHostTests'", after: "  host:\n") }),
            ("a nightly with a build cache", "a scheduled run restores or keeps no build cache", {
                $0["v2-nightly.yml"] = Self.inserting($0["v2-nightly.yml"], Self.restore, before: "      - name: Swift, the version in .swift-version\n", after: "  linux:\n") }),
        ]
        for (what, says, change) in cases {
            let refused = try check(change)
            #expect(refused.status == 1 && refused.said.contains(says), "\(what): \(refused.status) \(refused.said)")
        }
    }

    /// The core job's shards: a matrix 1..N, none stopping the others, each running shard SHARD of the matrix's N, in
    /// the full and the selected runs alike.
    @Test func theCoreJobRunsEveryShard() throws {
        let cases: [(String, String, (inout [String: String]) -> Void)] = [
            ("a shard missing from the matrix", "its matrix must be shard: [1, 2, …, N]", {
                $0["v2-linux.yml"] = Self.replacing($0["v2-linux.yml"], "shard: [1, 2, 3, 4]", "shard: [1, 2, 4]") }),
            ("a matrix from 0", "its matrix must be shard: [1, 2, …, N]", {
                $0["v2-macos.yml"] = Self.replacing($0["v2-macos.yml"], "shard: [1, 2, 3, 4]", "shard: [0, 1, 2, 3]") }),
            ("N not the matrix's", "its tests run as", {
                $0["v2-linux.yml"] = Self.replacing($0["v2-linux.yml"], #"core-shard.sh linux "$SHARD" 4"#, #"core-shard.sh linux "$SHARD" 5"#) }),
            ("one shard's failure stopping the others", "fail-fast: false", {
                $0["v2-macos-selected.yml"] = Self.replacing($0["v2-macos-selected.yml"], "fail-fast: false", "fail-fast: true") }),
            ("a selected core job unsplit", "its tests run as", {
                $0["v2-linux-selected.yml"] = Self.replacing($0["v2-linux-selected.yml"], #"selected-job.sh linux core "$SHARD/4""#, "selected-job.sh linux core") }),
            ("a full core job unsplit", "its tests run as", {
                $0["v2-macos.yml"] = Self.replacing($0["v2-macos.yml"], #"bash scripts/ci/core-shard.sh macos "$SHARD" 4"#, "bash scripts/ci/macos-tests.sh 'VibeCoreTests|VibeNodeTests'") }),
        ]
        for (what, says, change) in cases {
            let refused = try check(change)
            #expect(refused.status == 1 && refused.said.contains(says), "\(what): \(refused.status) \(refused.said)")
        }
    }
}
