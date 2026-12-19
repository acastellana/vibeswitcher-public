import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// `status` and `settings` say whether the leads a node starts can start Codex workers, and why not (2026-12-03: the
/// retire-v1 runbook's "confirm Codex is on" step had no line to read, only a real codex task). Both read the launcher's
/// own switch (`LeadLaunch.codexWorkersUsable` on the environment `LeadEngine.leadEnvironment` gives a lead) and its
/// reason (`LeadLaunch.codexUnusable`), never a copy of its rule.
struct CodexWorkersShownTests {
    private let scratch = Scratch()

    /// What the launcher itself decides for a lead this node starts, where Codex's sandbox is `measured` or not.
    static func launcher(measured: Bool) -> (on: Bool, why: String) {
        let lead = LeadEngine.leadEnvironment(ProcessInfo.processInfo.environment, program: "/node/claude", sessionRoot: nil, slots: nil,
                                              codexSandboxMeasured: measured)
        return (LeadLaunch.codexWorkersUsable(environment: lead, measured: measured), LeadLaunch.codexUnusable(measured: measured))
    }

    private func requests(measured: Bool) -> (Requests, DispatchQueue) {
        let queue = DispatchQueue(label: "engine")
        let link = HostLink(dialer: NoHost(), root: scratch.url("link-root"), queue: queue)
        let requests = Requests(link: link, sessions: nil, rule: VoiceRule(mode: .weaker, scopes: [], uid: getuid(), says: "a test's"),
                                root: scratch.url("node-root"), hostSocket: "/nonexistent/host.sock", commit: "abc123", hostPID: 1)
        requests.codexSandboxMeasured = measured
        return (requests, queue)
    }

    /// `status`: on where the launcher would start Codex workers (the Mac), off with decision 15's reason where it
    /// wouldn't (Linux); in the wire's shape, and said in one line.
    @Test(arguments: [true, false]) func statusSaysWhetherCodexWorkersAreOn(measured: Bool) throws {
        let (requests, queue) = requests(measured: measured)
        let launcher = Self.launcher(measured: measured)
        #expect(launcher.on == measured)
        let status = queue.sync { requests.statusValue() }
        let value = try #require(status["codexWorkers"], "\(status.object?.keys.sorted() ?? [])")
        #expect(WireSchema.check(value, as: "node.codexWorkers", strict: true) == nil, "\(value)")
        #expect(value["on"] == .bool(launcher.on), "\(value)")
        let typed = try #require(queue.sync { requests.statusResult() }.codexWorkers)
        if measured {
            #expect(value["why"] == nil && typed == .init(on: true, why: nil))
            #expect(LeadEngine.codexWorkersLine(typed) == "codex workers: on")
        } else {
            #expect(value["why"]?.string == launcher.why && typed.why == launcher.why, "\(value)")
            #expect(launcher.why.contains("decision 15"))
            #expect(LeadEngine.codexWorkersLine(typed) == "codex workers: off (\(launcher.why))")
        }
        #expect(LeadEngine.codexWorkersLine(nil) == "codex workers: not known (an older server)")
    }

    /// `settings`: the same answer, from the same switch, beside the node's settings.
    @Test(arguments: [true, false]) func settingsSaysWhetherCodexWorkersAreOn(measured: Bool) async throws {
        let (requests, queue) = requests(measured: measured)
        let launcher = Self.launcher(measured: measured)
        let reply: NodeWire.Reply = await withCheckedContinuation { continuation in
            queue.async { requests.settings(NodeWire.Request(id: "1", kind: "settings", args: [:])) { continuation.resume(returning: $0) } }
        }
        let result = try #require(reply.result, "\(reply)")
        #expect(WireSchema.check(result, as: "settings.result", strict: true) == nil, "\(WireSchema.check(result, as: "settings.result", strict: true) ?? "")")
        let value = try #require(result["codexWorkers"], "\(result.object?.keys.sorted() ?? [])")
        #expect(value["on"] == .bool(launcher.on), "\(value)")
        #expect(value["why"]?.string == (launcher.on ? nil : launcher.why), "\(value)")
    }

    /// The command line says it: `status` in its short form and `--long`, `settings` after the node's settings. A scratch
    /// node runs on Linux, where Codex workers are off (decision 15).
    @Test(NodeTraits.linuxOnly, .timeLimit(.minutes(5))) func theCommandLineSaysItInStatusAndSettings() async throws {
        let node = try await ScratchNode(scratch)
        defer { node.stop() }
        let line = LeadEngine.codexWorkersLine(.init(on: false, why: LeadLaunch.codexUnusable(measured: false)))
        let short = try await node.run(["status"])
        #expect(short.status == 0 && short.output.split(separator: "\n").contains { $0 == line } && short.output.split(separator: "\n").count <= 9,
                "\(short.output)\(short.errors)")
        let long = try await node.run(["status", "--long"])
        #expect(long.status == 0 && long.output.split(separator: "\n").contains { $0 == line }, "\(long.output)\(long.errors)")
        let settings = try await node.run(["settings"])
        #expect(settings.status == 0 && settings.output.split(separator: "\n").contains { $0 == line }, "\(settings.output)\(settings.errors)")
    }

    private struct NoHost: HostDialer {
        func connect(queue: DispatchQueue, patience: TimeInterval) throws -> HostConnection { throw HostLink.Failure("no host in this test") }
    }
}
