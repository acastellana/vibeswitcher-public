import Foundation
import Testing
import VibePlatform

/// A selected CI run (`v2 linux selected`, `v2 macos selected`: started by hand on a branch, only the tests its changes
/// can affect) never bears on an install, and no push starts any workflow (2026-12-05: the owner's push to v2 is the
/// voucher, and CI runs on demand). scripts/install-node.sh and scripts/install-node-mac.sh read only runs of the
/// workflows NAMED `v2 linux` and `v2 macos`, and only to refuse a build one of them failed (VoucherRuleTests); a
/// selected run is told apart by its workflow's name, which scripts/ci/check-workflows.sh keeps off every selected
/// workflow, and that check refuses a workflow any push would start.
struct SelectedRunInstallTests {
    static let repo = ServerLintTests.repo
    let scratch = Scratch()

    /// The workflows that ran on a push until 2026-12-05.
    static let formerlyOnPush = ["v2-linux.yml", "v2-macos.yml", "v2-macos-install.yml", "v2-linux-selected.yml", "v2-macos-selected.yml"]

    @Test func bothInstallersReadTheFullRunsByName() throws {
        for script in ["scripts/install-node.sh", "scripts/install-node-mac.sh"] {
            let text = try String(contentsOf: Self.repo.appendingPathComponent(script), encoding: .utf8)
            #expect(text.contains(#"        .[0] as $log | .[1] as $runs | ["v2 linux", "v2 macos"] as $workflows"#), "\(script)")
        }
    }

    /// The five workflows that ran on a push start only by hand: each one's `on:` is `workflow_dispatch` alone.
    @Test func noWorkflowStartsOnAPush() throws {
        let workflows = Self.repo.appendingPathComponent(".github/workflows")
        for name in try FileManager.default.contentsOfDirectory(atPath: workflows.path) where name.hasSuffix(".yml") {
            let text = try String(contentsOf: workflows.appendingPathComponent(name), encoding: .utf8)
            let lines = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
            #expect(!lines.contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix("push:") }, "\(name) still starts on a push")
            if Self.formerlyOnPush.contains(name) {
                #expect(text.contains("\non:\n  workflow_dispatch:\npermissions:"), "\(name): on: is not workflow_dispatch alone")
            }
        }
    }

    /// scripts/ci/check-workflows.sh on a copy of the workflows with one change each: a selected workflow under a full
    /// run's name, a push to v2 or to any other branch put back (on a full run or a selected one), a pull request, a
    /// selected run calling scripts/test.sh, a full run selecting, a name twice. Each is refused; the workflows as they
    /// are pass.
    @Test func theWorkflowCheckKeepsSelectedRunsOffTheFullRunsNames() throws {
        let workflows = Self.repo.appendingPathComponent(".github/workflows")
        let linux = try String(contentsOf: workflows.appendingPathComponent("v2-linux.yml"), encoding: .utf8)
        let selected = try String(contentsOf: workflows.appendingPathComponent("v2-linux-selected.yml"), encoding: .utf8)
        let install = try String(contentsOf: workflows.appendingPathComponent("v2-macos-install.yml"), encoding: .utf8)
        func check(_ change: (inout [String: String]) -> Void) throws -> (status: Int32, said: String) {
            let tree = scratch.url("check-workflows")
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
            let out = tree.appendingPathComponent("said.txt")
            FileManager.default.createFile(atPath: out.path, contents: nil)
            let status = try runToEnd("/bin/bash", [tree.appendingPathComponent("scripts/ci/check-workflows.sh").path],
                                      output: .path(out.path, flags: O_WRONLY), limit: 60)
            return (status, try String(contentsOf: out, encoding: .utf8))
        }
        let asTheyAre = try check { _ in }
        #expect(asTheyAre.status == 0, "\(asTheyAre.said)")
        let cases: [(String, (inout [String: String]) -> Void)] = [
            ("a selected run named v2 linux", { $0["v2-linux-selected.yml"] = selected.replacingOccurrences(of: "name: v2 linux selected", with: "name: v2 linux")
                                                $0["v2-linux.yml"] = nil }),
            ("v2 linux on a push to v2 again", { $0["v2-linux.yml"] = linux.replacingOccurrences(of: "on:\n  workflow_dispatch:\n", with: "on:\n  push:\n    branches: [v2]\n  workflow_dispatch:\n") }),
            ("v2 linux on a push to other branches", { $0["v2-linux.yml"] = linux.replacingOccurrences(of: "on:\n  workflow_dispatch:\n", with: "on:\n  push:\n    branches-ignore: [v2]\n") }),
            ("a selected run on a push again", { $0["v2-linux-selected.yml"] = selected.replacingOccurrences(of: "on:\n  workflow_dispatch:\n", with: "on:\n  push:\n    branches-ignore: [v2]\n") }),
            ("v2 macos install on a push", { $0["v2-macos-install.yml"] = install.replacingOccurrences(of: "on:\n  workflow_dispatch:\n", with: "on:\n  workflow_dispatch:\n  push:\n") }),
            ("v2 linux on a pull request", { $0["v2-linux.yml"] = linux.replacingOccurrences(of: "on:\n  workflow_dispatch:\n", with: "on:\n  workflow_dispatch:\n  pull_request:\n") }),
            ("a selected run calling scripts/test.sh", { $0["v2-linux-selected.yml"] = selected.replacingOccurrences(of: "bash scripts/ci/selected-job.sh linux host", with: "bash scripts/test.sh --filter VibeHostTests") }),
            ("a full run selecting", { $0["v2-linux.yml"] = linux.replacingOccurrences(of: "bash scripts/test.sh --filter 'VibeHostTests'", with: "bash scripts/ci/selected-job.sh linux host") }),
            ("a name twice", { $0["v2-linux-copy.yml"] = linux }),
        ]
        for (what, change) in cases {
            var changed: [String: String] = ["v2-linux.yml": linux, "v2-linux-selected.yml": selected, "v2-macos-install.yml": install]
            change(&changed)
            #expect(changed != ["v2-linux.yml": linux, "v2-linux-selected.yml": selected, "v2-macos-install.yml": install] || what == "a name twice",
                    "\(what): the change found nothing to change")
            let refused = try check(change)
            #expect(refused.status == 1, "\(what): \(refused.status) \(refused.said)")
        }
    }
}
