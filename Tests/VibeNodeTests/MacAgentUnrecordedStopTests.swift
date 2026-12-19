import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// `stop` on a node whose server answers but can't record anything in its host's vault (2026-12-06: the server's
/// host link half-broken for 17 hours, every state change answered "not recorded in the host's vault"; `stop` said
/// "the node's server didn't take the stop: internal: not recorded in the host's vault … nothing was stopped", and only
/// `launchctl bootout gui/$UID/dev.vibeswitcher.node` typed by hand ended it). Now: one sentence saying so, the Mac's
/// ask once (Touch ID as for any stop) naming the unload and the sessions that end, then the bootout, saying what
/// ended. A server of this build says it in its `status` (`host.vaultUnanswered`, `ServerSeen.unrecording`), so the
/// server's own stop isn't asked first; one of an earlier build is asked and its refusal's words are known. Every other
/// refusal still stops nothing. A scratch label and a stand-in `launchctl` only (MacAgentTests' `Stand`): no launchd,
/// no user's LaunchAgents, no real ask.
@Suite(.enabled(if: Platform.CodeIdentity.isAvailable, "the Mac's agent"))
struct MacAgentUnrecordedStopTests {
    let scratch = Scratch()

    /// What one stop did: launchctl's calls, the lines said, and each kind of ask.
    final class Run: @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [[String]] = []
        private var lines: [String] = []
        private var asks: [String: [String]] = [:]
        func add(_ words: [String]) { lock.withLock { calls.append(words) } }
        func say(_ line: String) { lock.withLock { lines.append(line) } }
        func asked(_ kind: String, _ what: String) { lock.withLock { asks[kind, default: []].append(what) } }
        var bootouts: Int { lock.withLock { calls.filter { $0.first == "bootout" }.count } }
        var said: [String] { lock.withLock { lines } }
        func asked(_ kind: String) -> [String] { lock.withLock { asks[kind] ?? [] } }
    }

    /// The node running at pid 4242 as `stand`'s job, unloaded by a bootout; its server seen as `server`, its own stop
    /// answering `serverStop`, the Mac's unload ask answering `unload`.
    func agent(_ stand: MacAgentTests.Stand, _ run: Run, server: MacAgent.ServerSeen, serverStop: MacAgent.ServerStop = .stopped,
               unload: Result<Void, StartRefusal> = .success(())) -> MacAgent {
        let row = stand.row, job = stand.job
        let printed = MacAgentTests.printed(job, place: stand.place, pid: 4242)
        var steps = MacAgent.Steps(launchctl: { words in
                                       run.add(words)
                                       if words.first == "print" {
                                           return run.bootouts > 0 ? MacAgent.Ran(status: 113, output: "") : MacAgent.Ran(status: 0, output: printed)
                                       }
                                       return MacAgent.Ran(status: words.first == "getenv" ? 1 : 0, output: "")
                                   },
                                   pins: { .success(NodePins(uid: getuid(), builds: [row])) },
                                   cdhashOf: { $0.hasSuffix("vibeswitcher-host") ? row.host : row.server },
                                   see: { _, pid, _ in .host(MacAgent.Host(commit: row.commit, pid: pid, startedAt: nil)) },
                                   say: { run.say($0) },
                                   confirm: { run.asked("typed", $0); return .success(()) },
                                   serverStop: { run.asked("server", $0); return serverStop },
                                   children: { _ in [] }, alive: { _ in false }, lockFree: { _ in true }, patience: 2,
                                   arguments: { _ in job.programArguments }, job: { $0 == row ? job : nil }, server: { server })
        steps.executable = { _ in job.programArguments[0] }
        steps.unloadConfirm = { what in run.asked("unload", what); return unload }
        return MacAgent(place: stand.place, steps: steps)
    }

    static let buildSevenRefusal = "internal: not recorded in the host's vault, so not done: The session host didn't answer "
        + "(The session host closed the connection before answering (it may be restarting).)."

    /// This build's server says in its status that its vault answers nothing: its stop isn't asked; one sentence, the
    /// Mac asked once naming the unload and the 3 sessions, the bootout, and what ended said.
    @Test func aServerThatCantRecordIsUnloadedAfterOneAsk() throws {
        let stand = MacAgentTests.Stand(try scratch.shortFolder("vsmu").path)
        let run = Run()
        let why = "5 calls in 40 s, none answered: The session host closed the connection before answering (it may be restarting)."
        let said = try agent(stand, run, server: .unrecording(sessions: 3, why: why)).stop().get()
        #expect(run.asked("unload") == ["stop the node by unloading it: its 3 sessions end"], "\(run.asked("unload"))")
        #expect(run.asked("server").isEmpty && run.asked("typed").isEmpty, "asked more than once")
        #expect(run.bootouts == 1)
        #expect(said.contains("stopped by unloading it") && said.contains("its 3 sessions ended") && said.contains(stand.place.label), "\(said)")
        let sentence = run.said.filter { $0.contains("can't record anything in its host's vault") }
        #expect(sentence.count == 1 && sentence[0].contains(why), "\(run.said)")
    }

    /// A server of an earlier build (build 7: no `vaultUnanswered`) is asked its stop, and its refusal's words, not
    /// recorded in the host's vault, lead to the same unload after the Mac's ask. Red before: "the node's server didn't
    /// take the stop: … nothing was stopped".
    @Test func anEarlierBuildsStopRefusedAsNotRecordedIsUnloaded() throws {
        let stand = MacAgentTests.Stand(try scratch.shortFolder("vsmv").path)
        let run = Run()
        let result = agent(stand, run, server: .answered(sessions: 2), serverStop: .refused(StartRefusal(Self.buildSevenRefusal))).stop()
        let said = try result.get()
        #expect(run.asked("server").count == 1 && run.asked("unload") == ["stop the node by unloading it: its 2 sessions end"], "\(run.asked("unload"))")
        #expect(run.bootouts == 1 && said.contains("its 2 sessions ended"), "\(said)")
    }

    /// The Mac's ask not approved stops nothing; another refusal of the server's stop stops nothing and asks nothing more.
    @Test func aDeclinedAskOrAnotherRefusalStopsNothing() throws {
        let stand = MacAgentTests.Stand(try scratch.shortFolder("vsmw").path)
        let declined = Run()
        let refusal = StartRefusal("the Mac's ask wasn't approved: nothing was stopped", exitCode: 77)
        guard case .failure(let why) = agent(stand, declined, server: .unrecording(sessions: 1, why: "closed"), unload: .failure(refusal)).stop() else {
            Issue.record("stopped without the ask approved"); return
        }
        #expect(why == refusal && declined.bootouts == 0 && declined.asked("unload").count == 1)
        let other = Run()
        guard case .failure(let refused) = agent(stand, other, server: .answered(sessions: 1), serverStop: .refused(StartRefusal("voice: the code wasn't typed"))).stop() else {
            Issue.record("another refusal unloaded the node"); return
        }
        #expect(refused.text.contains("didn't take the stop") && other.bootouts == 0 && other.asked("unload").isEmpty, "\(refused.text)")
    }

    /// The words every build's server says when it couldn't record a request (`Requests`), and only those.
    @Test func theUnrecordedWordsAreKnown() {
        #expect(MacAgent.unrecorded(Self.buildSevenRefusal))
        #expect(!MacAgent.unrecorded("voice: the code wasn't typed"))
        #expect(!MacAgent.unrecorded("internal: the host refused the shutdown"))
    }
}
