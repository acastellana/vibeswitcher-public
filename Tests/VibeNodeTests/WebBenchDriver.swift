import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// `scripts/web-bench.sh --node`'s scratch node (the live plan's Task G1, cut to the readiness report's S1, S2, S3 and
/// S5): a `ScratchNode` with its web on, the page's files as the server embeds them (or WebApp/ itself, read at each
/// request, when `VIBESWITCHER_WEB_BENCH_WEB_ROOT` names it), a project's lead (started as the user starts one, so the
/// left column lists a project), and two of Your own sessions: `example-small`, with a short conversation, and
/// `example-big`, whose transcript holds 10,000 rows. Then `scripts/e2e/web-bench.cjs node` measures the page in headless
/// Chrome, and asks this driver to change `example-small`'s status through `<folder>/control` (`flip-<n>`): its hook's
/// state is written as its hook writes it, and the answer (`flipped-<n>`) is the wall time in ms just before. **Not a
/// test:** it runs only when the script names its folder (`VIBESWITCHER_WEB_BENCH`), and judges nothing; the bench's
/// numbers are in `<folder>/out/web-bench.json`. Everything is the tests' own: the scratch host and server built from
/// this worktree, `FakeClaude` as the lead, stage 1's fake agent as the sessions; nothing reaches the user's
/// `~/.vibeswitcher`, `~/.claude` or node.
@Suite(NodeTraits.linuxOnly)
struct WebBenchDriver {
    static let folderKey = "VIBESWITCHER_WEB_BENCH"
    static var folder: URL? { ProcessInfo.processInfo.environment[folderKey].map { URL(fileURLWithPath: $0, isDirectory: true) } }
    /// The rows of the big session's chat.
    static let bigRows = 10_000

    @Test(.enabled(if: WebBenchDriver.folder != nil, "only scripts/web-bench.sh --node runs it"), .timeLimit(.minutes(60)))
    func bench() async throws {
        let folder = try #require(Self.folder)
        let environment = ProcessInfo.processInfo.environment
        let chrome = try #require(PageCheckBrowser.chrome, "no Chrome here ($CHROME, google-chrome or chromium): the web bench needs one")
        let control = folder.appendingPathComponent("control", isDirectory: true)
        let out = folder.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: control, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var arguments = LiveScratch.webArguments
        if let root = environment["VIBESWITCHER_WEB_BENCH_WEB_ROOT"] { arguments += ["--server-arg", ServerArguments.testWebRootFlag + root] }
        let scratch = Scratch()
        let node = try await ScratchNode(scratch, holdFirstLook: true, hostArguments: arguments)
        defer { node.stop() }

        // Two of Your own sessions, each with its transcript: a short one, and one of 10,000 rows.
        let small = try await HookedAgent.start(node, project: "example-small")
        let smallTranscript = try Self.transcript(node, project: "example-small", lines: SandboxChat(folder: small.folder.path).opening)
        try small.hook(node, "Stop", transcript: smallTranscript)
        let big = try await HookedAgent.start(node, project: "example-big")
        let bigTranscript = try Self.transcript(node, project: "example-big", lines: Self.longChat(rows: Self.bigRows, folder: big.folder.path))
        try big.hook(node, "Stop", transcript: bigTranscript)

        // A project's lead, started as the user starts one (the accepts, then `lead`, each code typed): the left column's row.
        let repo = node.root.appendingPathComponent("example-app")
        try await scratchRepository(repo)
        try EngineEndToEndTests.workflow(repo)
        let head = Git.run(["rev-parse", "main"], in: repo.path).output
        try await node.acceptConfig(repo)
        try await node.acceptBase(repo, from: head)
        let started = try await node.runOnTerminal(["lead", repo.path, "--goal", "Ship the onboarding page"])
        try #require(started.status == 0, "the lead didn't start: \(started.output)\n\(node.said)")

        let expect = scratch.url("web-bench-expect.json")
        try JSONSerialization.data(withJSONObject: ["small": NodeIds.session(host: small.session.id), "big": NodeIds.session(host: big.session.id), "flip": NodeIds.session(host: small.session.id), "control": control.path]).write(to: expect)
        let opened = try await LiveScratch.open(node)
        let runs = environment["VIBESWITCHER_WEB_BENCH_RUNS"].flatMap(Int.init) ?? 20
        let said = out.appendingPathComponent("web-bench.out")
        _ = FileManager.default.createFile(atPath: said.path, contents: nil)
        let script = ServerLintTests.repo.appendingPathComponent("scripts/e2e/web-bench.cjs").path

        // The bench runs while this answers its flips: `example-small` done and working by turns, as its hook says.
        let finished = Finished()
        let path = environment["PATH"] ?? "/usr/bin:/bin", home = node.home.path
        let bench = Task { () async throws -> Int32 in
            defer { finished.set() }
            return try await offPool {
                try runToEnd("/usr/bin/env", ["node", script, "node", opened.url, expect.path, out.path, chrome, String(runs)],
                             environment: ["PATH": path, "HOME": home], output: .path(said.path, flags: O_WRONLY | O_TRUNC), limit: 3000)
            }
        }
        var working = false
        while !finished.done {
            let asked = ((try? FileManager.default.contentsOfDirectory(atPath: control.path)) ?? []).filter { $0.hasPrefix("flip-") }.sorted()
            for name in asked {
                try? FileManager.default.removeItem(at: control.appendingPathComponent(name))
                working.toggle()
                let stamp = Date().timeIntervalSince1970 * 1000
                try small.hook(node, working ? "UserPromptSubmit" : "Stop", transcript: smallTranscript)
                let answer = control.appendingPathComponent("flipped-" + name.dropFirst(5))
                try Data(String(format: "%.3f", stamp).utf8).write(to: answer.appendingPathExtension("part"))
                try FileManager.default.moveItem(at: answer.appendingPathExtension("part"), to: answer)
            }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        let ran = try await bench.value
        let table = (try? String(contentsOf: said, encoding: .utf8)) ?? ""
        print(table)
        #expect(ran == 0, "the web bench couldn't take every measure:\n\(table)\n\(node.said)")
    }

    /// `lines` as `project`'s transcript in the node's home, as Claude Code keeps one.
    static func transcript(_ node: ScratchNode, project: String, lines: [String]) throws -> URL {
        let file = node.home.appendingPathComponent(".claude/projects/-\(project)/\(UUID().uuidString.lowercased()).jsonl")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(lines.map { $0 + "\n" }.joined().utf8).write(to: file)
        return file
    }

    /// A conversation of `rows` rows, as the mock's ?rows=10000 makes one: a request, a command and its output, a reply,
    /// by turns.
    static func longChat(rows: Int, folder: String) -> [String] {
        func line(_ object: [String: Any]) -> String {
            String(decoding: (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data(), as: UTF8.self)
        }
        let stamp = NodeWire.dateText(Date())
        func user(_ uuid: String, _ content: Any) -> String {
            line(["type": "user", "uuid": uuid, "timestamp": stamp, "cwd": folder, "message": ["role": "user", "content": content]])
        }
        func assistant(_ uuid: String, _ content: [[String: Any]]) -> String {
            line(["type": "assistant", "uuid": uuid, "timestamp": stamp, "cwd": folder, "message": ["id": "msg-\(uuid)", "role": "assistant", "content": content]])
        }
        var lines: [String] = []
        for row in 0..<rows {
            switch row % 3 {
            case 0: lines.append(user("r\(row)", "Earlier request \(row / 3 + 1): check the contrast of token \(row)."))
            case 1:
                lines.append(assistant("r\(row)", [["type": "tool_use", "id": "t\(row)", "name": "Bash", "input": ["command": "npm test -- contrast-\(row)"]]]))
                lines.append(user("r\(row)-r", [["type": "tool_result", "tool_use_id": "t\(row)", "content": "PASS contrast-\(row)", "is_error": false]]))
            default: lines.append(assistant("r\(row)", [["type": "text", "text": "Token \(row) passes at 4.5:1 in light and dark."]]))
            }
        }
        return lines
    }
}

/// Set once the bench's run has ended.
private final class Finished: @unchecked Sendable {
    private let lock = NSLock()
    private var ended = false
    var done: Bool { lock.withLock { ended } }
    func set() { lock.withLock { ended = true } }
}
