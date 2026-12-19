import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode
@testable import VibePlatform

/// A hosted Claude session whose hooks deliver nothing is said, in `status` and the log, while it lasts
/// (`HookSilence`): the three days of 2026-12 in which no hosted session's hook state reached the Mac's node went
/// unseen. The store's own scan and clock (a stub host's sessions, a process table and a time the test gives).
@Suite(.timeLimit(.minutes(10)))
struct HookSilenceTests {
    private let scratch = Scratch()

    private func session(hosted: Bool = true, agent: Agent = .claude, hooks: Bool = false) -> Session {
        var session = Session(tty: "ttys004", agent: agent, pid: 7, startedAt: Date(timeIntervalSince1970: 0), cwd: "/r", project: "r", task: nil,
                              status: .working, statusSince: Date(timeIntervalSince1970: 0), detail: nil, hasHooks: hooks, inTerminalApp: false)
        session.hostID = hosted ? UUID() : nil
        return session
    }

    /// The rule: hosted, Claude, no hook state, and `grace` past the first prompt the node saw it take.
    @Test func silentIsAHostedClaudeWithNoStatePastItsFirstPromptsGrace() {
        let prompted = Date(timeIntervalSince1970: 1_000)
        let late = prompted.addingTimeInterval(HookSilence.grace)
        #expect(HookSilence.isSilent(session(), promptedAt: prompted, now: late))
        #expect(!HookSilence.isSilent(session(), promptedAt: prompted, now: late.addingTimeInterval(-1)), "within the grace")
        #expect(!HookSilence.isSilent(session(), promptedAt: nil, now: late), "no prompt seen yet")
        #expect(!HookSilence.isSilent(session(hooks: true), promptedAt: prompted, now: late), "its hooks deliver")
        #expect(!HookSilence.isSilent(session(hosted: false), promptedAt: prompted, now: late), "not this node's host's")
        #expect(!HookSilence.isSilent(session(agent: .codex), promptedAt: prompted, now: late), "Codex isn't judged")
    }

    /// One notice for all of them: how many, the first three terminals, what goes without.
    @Test func theNoticeCountsAndNamesThem() throws {
        #expect(HookSilence.notice(terminals: []) == nil)
        let one = try #require(HookSilence.notice(terminals: ["ttys004"]))
        #expect(one.hasPrefix("1 Claude session this node runs has sent no hook state since taking a prompt (ttys004): "), "\(one)")
        #expect(one.contains("lead --resume") && !one.contains("\n"))
        let many = try #require(HookSilence.notice(terminals: ["ttys009", "ttys004", "ttys006", "ttys005", "ttys012"]))
        #expect(many.hasPrefix("5 Claude sessions this node runs have sent no hook state since taking a prompt (ttys004, ttys005, ttys006 and 2 more): "), "\(many)")
    }

    /// The store's wiring, on its scans and its clock. Three hosted Claude sessions, each seen working (a spinner in
    /// its title), and one that never worked. None has hook state. Nothing is said within the grace; past it `status`'s
    /// notice counts the three and the log names each once, however many scans follow. One whose hook then writes its
    /// state drops out of the notice and the log says so; the idle one is never named.
    @Test func statusSaysAHostedClaudeWhoseHooksStaySilentAndStopsWhenTheyDeliver() async throws {
        let home = scratch.url("hook-silence").appendingPathComponent("home", isDirectory: true)
        let root = home.appendingPathComponent(".vibeswitcher", isDirectory: true)
        let state = root.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        let started = Date().addingTimeInterval(-3600)
        // tty, pid, title
        let rows: [(String, Int32, String)] = [("ttys990", 990, "⠋ Reading"), ("ttys991", 991, "⠙ Building"), ("ttys992", 992, "⠹ Testing"),
                                               ("ttys993", 993, "✳ Claude Code")]
        var procs = [Int32(960): ProcInfo(pid: 960, ppid: 1, tty: nil, comm: "vibeswitcher-hos", startTime: started, agent: nil)]
        for (tty, pid, _) in rows { procs[pid] = ProcInfo(pid: pid, ppid: 960, tty: tty, comm: "2.1.341", startTime: started, agent: .claude) }
        let hosted = rows.map { tty, pid, title in
            HostSession(id: UUID(), tty: tty, childPID: pid, cwd: "/r/acme", command: "claude", label: "Worker: \(pid)", agent: "claude",
                        title: title, startedAt: started, cols: 80, rows: 24, exit: nil)
        }
        let stub = try StubHost(scratch, sessions: hosted)
        defer { stub.quit() }
        let link = HostLink(dialer: stub.dialer, root: scratch.url("hook-silence-link"), queue: DispatchQueue(label: "engine"), sweep: { _ in })
        link.start()
        try #require(await eventually { link.queue.sync { link.state == .connected } })
        let clock = Locked(Date())
        let notes = Locked<[String]>([])
        let table = procs
        let nodes = NodeSessions(root: root, home: home.path, queue: link.queue, link: link,
                                 scanner: SessionScanner(processes: { table }, stateDir: { state }, cwd: { _ in "/r/acme" }, arguments: { _ in [] }),
                                 now: { clock.value }, note: { line in notes.mutate { $0.append(line) } })
        nodes.start()
        defer { nodes.stop() }
        func on<T>(_ body: () -> T) -> T { nodes.queue.sync(execute: body) }
        /// A scan that started after this was called has landed (no clock of the store's runs here). A scan reads the
        /// time as it starts, and one may be under way already (started before the test moved the time): the second to
        /// land from now is one that started after it.
        func scan() async throws {
            let before = on { nodes.scansApplied }
            try #require(await eventually {
                nodes.refresh()
                return on { nodes.scansApplied >= before + 2 }
            }, "no scan started from here landed")
        }
        func silenceLines() -> [String] { notes.value.filter { $0.hasPrefix("sessions: no hook state") } }

        // Seen: all four hosted, none with hooks, three working by their titles.
        try #require(await eventually {
            nodes.refresh()
            return on { nodes.sessions.count == 4 && nodes.sessions.allSatisfy { $0.hostID != nil && !$0.hasHooks }
                && nodes.sessions.filter { $0.status == .working }.count == 3 }
        }, "the store never listed the four sessions: \(on { nodes.sessions })")
        #expect(on { nodes.hookSilenceNotices() } == [], "within the grace")
        clock.mutate { $0 += HookSilence.grace - 1 }
        try await scan()
        #expect(on { nodes.hookSilenceNotices() } == [])
        #expect(silenceLines().isEmpty)

        clock.mutate { $0 += 2 }
        try await scan()
        let notice = try #require(on { nodes.hookSilenceNotices() }.first)
        #expect(notice.hasPrefix("3 Claude sessions this node runs have sent no hook state since taking a prompt (ttys990, ttys991, ttys992): "), "\(notice)")
        #expect(silenceLines().count == 3, "\(notes.value)")
        #expect(silenceLines().contains { $0.contains("ttys990 (pid 990)") && $0.contains(state.appendingPathComponent("ttys990.json").path) }, "\(notes.value)")
        try await scan()
        try await scan()
        #expect(silenceLines().count == 3, "named once each: \(notes.value)")

        // One's hook delivers: it's out of the notice, and the log says so.
        var hook = HookState(agent: .claude, tty: "ttys991", lastEvent: "UserPromptSubmit", lastEventAt: clock.value.timeIntervalSince1970)
        hook.agentPid = 991
        try hook.save(to: state.appendingPathComponent("ttys991.json"))
        try #require(await eventually {
            nodes.refresh()
            return on { nodes.sessions.first { $0.tty == "ttys991" }?.hasHooks == true }
        })
        try await scan()
        let after = try #require(on { nodes.hookSilenceNotices() }.first)
        #expect(after.hasPrefix("2 Claude sessions this node runs have sent no hook state since taking a prompt (ttys990, ttys992): "), "\(after)")
        #expect(notes.value.filter { $0 == "sessions: hook state from the Claude on ttys991 now" }.count == 1, "\(notes.value)")
        #expect(!notes.value.contains { $0.contains("ttys993") }, "the one that never took a prompt: \(notes.value)")
    }
}
