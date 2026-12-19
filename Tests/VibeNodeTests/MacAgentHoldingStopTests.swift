import Foundation
import Testing
@testable import VibeCore
@testable import VibeHost
@testable import VibeNode

/// `stop` on a host that takes no connection (the switch-on of 2026-12-02 14:50: after a cancelled empty-record
/// creation the checked node's host held with its record locked, no listener and no server, and `stop` refused it, "a
/// job labelled dev.vibeswitcher.node runs pid N, which isn't the node's host: nothing takes a connection at
/// …/host.sock; nothing was stopped", so `launchctl bootout` was typed by hand; runbook 4.7c says stop asks once and
/// boots the job out). Scratch jobs in this Mac's launchd, as `MacAgentTests`: the scratch label's job runs the pinned
/// scratch host with the job's exact command line, listening somewhere else than the node's socket, which is what a
/// holding host is from outside: launchd's job, the pinned code, nothing at the socket.
@Suite(.serialized, .enabled(if: Platform.CodeIdentity.isAvailable, "the Mac's launchd"))
struct MacAgentHoldingStopTests {
    let scratch = Scratch()

    /// What `stop` asked the user.
    final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [String] = []
        private var answer: Result<Void, StartRefusal> = .success(())
        func refuse(_ why: String?) { lock.withLock { answer = why.map { .failure(StartRefusal($0)) } ?? .success(()) } }
        func ask(_ what: String) -> Result<Void, StartRefusal> { lock.withLock { asked.append(what); return answer } }
        var all: [String] { lock.withLock { asked } }
    }

    /// The scratch job loaded as `start` loads it (its plist written, `bootstrap`, `kickstart`), its host up on its own
    /// socket and nothing at the node's: the pid launchd names.
    private func held(_ agent: ScratchAgent) async throws -> pid_t {
        try FileManager.default.createDirectory(atPath: agent.place.plistFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try NodeAgent.plist(agent.job).get().write(to: URL(fileURLWithPath: agent.place.plistPath))
        #expect(agent.launchctl(["bootstrap", agent.place.domain, agent.place.plistPath])?.status == 0)
        #expect(agent.launchctl(["kickstart", agent.place.target])?.status == 0)
        let own = agent.job.programArguments[2]
        // The host is up once it takes a connection on its own socket.
        #expect(await eventually { (try? UnixSocket.connect(path: own)).map { Sys.close($0); return true } ?? false }, "no host: \(agent.log)")
        let pid = try #require(agent.printed()?.pid, "no pid: \(agent.log)")
        agent.loaded.append(pid)
        #expect((try? UnixSocket.connect(path: agent.place.socket)) == nil, "something listens at the node's socket")
        return pid
    }

    /// An agent on `scratch`'s place with its own record, prompt and server.
    private func agent(_ scratch: ScratchAgent, pins: NodePins, asked: Asked, server: @escaping () -> MacAgent.ServerSeen = { .none("no server answers") }) -> MacAgent {
        let job = scratch.job, commit = scratch.build.commit
        return MacAgent(place: scratch.place, steps: .system(place: scratch.place, pins: { .success(pins) }, say: { _ in }, confirm: { asked.ask($0) },
                                                             serverStop: { _ in .none("no server answers") },
                                                             job: { $0.commit == commit ? job : nil }, server: server))
    }

    /// A holding host is stopped: asked once, with the pid and the build, and booted out; nothing of it is left. An
    /// answer that isn't the code stops nothing. Red before: `stop` refused it ("isn't the node's host: nothing takes a
    /// connection"), without asking.
    @Test func stopAsksOnceAndBootsOutAHostThatTakesNoConnection() async throws {
        let scratchAgent = try ScratchAgent(scratch, hostSocket: "node/elsewhere.sock")
        defer { scratchAgent.tearDown() }
        let pid = try await held(scratchAgent)
        let asked = Asked()
        let agent = agent(scratchAgent, pins: NodePins(uid: getuid(), builds: [scratchAgent.build]), asked: asked)
        // `status` doesn't take it for a running node.
        if case .success(let said) = await offPool({ agent.status() }) { Issue.record("status says it runs: \(said)") }
        asked.refuse("the code wasn't typed")
        let declined = await offPool { agent.stop() }
        guard case .failure(let why) = declined else { Issue.record("stopped without the user's word"); return }
        #expect(why.text == "the code wasn't typed", "\(why.text)")
        #expect(scratchAgent.printed()?.pid == pid && kill(pid, 0) == 0, "a declined stop ended the host")
        #expect(asked.all.count == 1, "\(asked.all)")
        asked.refuse(nil)
        let stopped = await offPool { agent.stop() }
        let said = try stopped.get()
        #expect(said.contains("the node stopped") && said.contains("bootout"), "\(said)")
        #expect(asked.all.count == 2, "asked more than once a stop: \(asked.all)")
        let what = try #require(asked.all.last)
        #expect(what.contains("pid \(pid)") && what.contains(scratchAgent.build.commit) && what.contains("takes no connection") && what.contains("bootout"), "\(what)")
        #expect(scratchAgent.printed() == nil, "the job is still loaded")
        #expect(await eventually { kill(pid, 0) != 0 && errno == ESRCH }, "the host runs on")
    }

    /// A job of the label that takes no connection and isn't the pinned host is refused and left alone, the user never
    /// asked: one whose running code the record doesn't pin (the same job and program path, a record pinning another
    /// host's code); and the pinned host itself while a server answers at the node's server's socket (a holding host
    /// runs none).
    @Test func aJobThatTakesNoConnectionAndIsntThePinnedHostIsLeftAlone() async throws {
        let scratchAgent = try ScratchAgent(scratch, hostSocket: "node/elsewhere.sock")
        defer { scratchAgent.tearDown() }
        let pid = try await held(scratchAgent)
        let asked = Asked()
        var other = scratchAgent.build
        other.host = scratchAgent.build.server
        let unpinned = agent(scratchAgent, pins: NodePins(uid: getuid(), builds: [other]), asked: asked)
        guard case .failure(let why) = await offPool({ unpinned.stop() }) else { Issue.record("stopped a process the record doesn't pin"); return }
        #expect(why.exitCode == 77 && why.text.contains("isn't the node's host") && why.text.contains("isn't the host the node's record pins")
                    && why.text.contains("nothing was stopped"), "\(why.text)")
        let served = agent(scratchAgent, pins: NodePins(uid: getuid(), builds: [scratchAgent.build]), asked: asked) { .answered(sessions: 0) }
        guard case .failure(let answered) = await offPool({ served.stop() }) else { Issue.record("stopped a holding host whose server answers"); return }
        #expect(answered.exitCode == 77 && answered.text.contains("a server answers") && answered.text.contains("nothing was stopped"), "\(answered.text)")
        #expect(asked.all.isEmpty, "the user was asked: \(asked.all)")
        #expect(scratchAgent.printed()?.pid == pid && kill(pid, 0) == 0, "the job wasn't left alone")
    }

    /// The kernel's record of a running process's code (`Platform.CodeIdentity.running`, what `holding` reads): this
    /// process's is its own cdhash; a pid that is no process has none.
    @Test func theKernelsRecordOfRunningCode() throws {
        let own = try #require(Platform.CodeIdentity.ownCdhash())
        #expect(Platform.CodeIdentity.running(getpid())?.cdhash == own)
        #expect(Platform.CodeIdentity.running(0) == nil && Platform.CodeIdentity.running(-1) == nil)
    }
}
