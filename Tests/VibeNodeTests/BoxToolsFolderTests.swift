import Foundation
import Testing
@testable import VibeCore

/// A session in a real box whose PATH takes the node's tools through the builds folder's `current`
/// (`NodeToolsFolder`), with the builds folder as the planner mounts it then (`SandboxPlanner.followedBuilds`:
/// read-only, at its own path): it can't repoint `current`, nor write a build's tools, and it follows a switch made
/// outside.
@Suite(.enabled(if: !Platform.CodeIdentity.isAvailable && RealBox.unavailable == nil,
                "needs a box: \(RealBox.unavailable ?? "the Mac has none")"), .timeLimit(.minutes(5)))
struct BoxToolsFolderTests {
    private let scratch = Scratch()

    /// Builds A (no `vs-show`) and B (a `vs-show` saying "B vs-show"), `current` naming A. Inside: `vs-show` isn't
    /// found; `ln -sfn` of B over `current` and a write into B's tools fail, `current` still names A. Then, `current`
    /// moved to B outside (the switch), the same shell runs B's `vs-show`.
    @Test func aBoxedSessionCantRepointCurrentAndFollowsASwitch() async throws {
        let outside = URL(fileURLWithPath: SandboxPolicy.resolved(try scratch.shortFolder("rb-tools").path))
        let box = outside.appendingPathComponent("box").path
        let builds = outside.appendingPathComponent("builds").path
        let a = builds + "/" + String(repeating: "a", count: 40), b = builds + "/" + String(repeating: "b", count: 40)
        for (build, tools) in [(a, ["vs-heavy"]), (b, ["vs-heavy", "vs-show"])] {
            try FileManager.default.createDirectory(atPath: build + "/Resources/bin", withIntermediateDirectories: true)
            for tool in tools {
                try writeClosedOnExec("#!/bin/sh\necho 'B \(tool)'\n", to: URL(fileURLWithPath: build + "/Resources/bin/" + tool))
            }
        }
        try FileManager.default.createDirectory(atPath: box, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: builds + "/current", withDestinationPath: (a as NSString).lastPathComponent)
        let entry = NodeToolsFolder.entry(prefix: builds)

        let inputs = SandboxInputs(role: .worker, home: box, accountHome: outside.path, uid: getuid(), gid: getgid(), root: box, worktree: nil,
                                   temporary: box, build: a, pathFolders: [entry], agentProgram: nil, box: box, network: .none, slots: nil)
        let followed = try #require(SandboxPlanner.followedBuilds(inputs))
        #expect(followed == builds)
        var plan = RealBox.plan(box, door: false)
        plan.mounts.append(.init(followed, .readOnly(source: followed)))
        plan.environment = plan.environment.map { $0.hasPrefix("PATH=") ? "PATH=/usr/bin:/bin:\(entry)" : $0 }

        let script = """
            vs-show; echo "first $?"
            ln -sfn '\((b as NSString).lastPathComponent)' '\(builds)/current'; echo "ln $?"
            echo planted > '\(b)/Resources/bin/vs-show'; echo "write $?"
            echo "names $(readlink '\(builds)/current')"
            echo waiting
            while [ ! -e '\(box)/go' ]; do sleep 0.05; done
            vs-show; echo "then $?"
            """
        let output = outside.appendingPathComponent("launcher.out")
        let launcher = try RealBox.launch(plan, ["/bin/sh", "-c", script], in: outside, output: output)
        func text() -> String { (try? String(contentsOf: output, encoding: .utf8)) ?? "" }
        #expect(await eventually(timeout: 60) { text().contains("waiting") }, "\(text())")
        // The switch, outside: `current` renamed over, as the follow-up moves it.
        try FileManager.default.createSymbolicLink(atPath: builds + "/.current.tmp", withDestinationPath: (b as NSString).lastPathComponent)
        #expect(rename(builds + "/.current.tmp", builds + "/current") == 0)
        FileManager.default.createFile(atPath: box + "/go", contents: nil)
        let status = await offPool { collected(launcher, within: 120) }
        #expect(status == 0, "\(text())")
        let lines = text().split(separator: "\n").map(String.init)
        #expect(lines.contains("first 127"), "\(lines)")
        #expect(lines.contains { $0.hasPrefix("ln ") && $0 != "ln 0" }, "\(lines)")
        #expect(lines.contains { $0.hasPrefix("write ") && $0 != "write 0" }, "\(lines)")
        #expect(lines.contains("names " + (a as NSString).lastPathComponent), "\(lines)")
        #expect(lines.suffix(2) == ["B vs-show", "then 0"], "\(lines)")
        #expect(try String(contentsOfFile: b + "/Resources/bin/vs-show", encoding: .utf8) == "#!/bin/sh\necho 'B vs-show'\n")
    }
}
