import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// The server's checks of a lead's `question.post` (S3), on both systems: since 2026-12-05 a node's lead on the Mac posts
/// its questions too (`NodeQuestionPost`, its Mac gate dropped: the user's ethpq lead asked three and the page said
/// "Needs you 0"), so what the server refuses is checked where it now runs. The poster's checks (`Requests.poster`) and
/// the seal's (`Requests.sealRefusal`) each refuse in their words; the facts a real process gives on this system
/// (`PeerFacts.read`) are what those checks read: a process under a real branch code runner reads as under one, one
/// beside it doesn't. The Linux suite (`QuestionCardTests`) runs the whole request on a scratch host.
struct QuestionPostCheckTests {
    private let root = "/home/dev/projects/ethpq"
    private var name: String { NodeQuestionPost.leadName(root: root) }

    private static func session(pid: Int32, ended: Bool = false) -> HostSession {
        HostSession(id: UUID(), tty: "ttys009", childPID: pid, cwd: "/home/dev/projects/ethpq", command: nil, label: "Lead · ethpq", agent: "claude",
                    title: "", startedAt: Date(), cols: 80, rows: 24, exit: ended ? .init(status: 0, at: Date()) : nil)
    }

    private static func facts(pid: pid_t = 4242, underRunner: Bool? = false, ancestry: [pid_t]? = [4242, 4200, 1]) -> PeerFacts {
        PeerFacts(pid: pid, uid: getuid(), cgroup: nil, ancestry: ancestry.map { $0.map { .init(pid: $0, startTicks: 7) } }, terminal: .named("ttys009"),
                  sessionMarker: true, underRunner: underRunner)
    }

    private func refusal(_ result: Result<HostSession, Requests.PostRefusal>) -> Requests.PostRefusal? {
        if case .failure(let refusal) = result { return refusal }
        return nil
    }

    @Test func theLeadsPostFromItsLiveSessionPasses() throws {
        let lead = Self.session(pid: 4200)
        let passed = Requests.poster(Self.facts(), name: name, root: root, linked: true, sessions: [Self.session(pid: 99), lead])
        #expect((try? passed.get()) == lead)
        #expect(Requests.sealRefusal(valid: true, bound: true, root: root) == nil)
    }

    @Test func eachPosterCheckRefusesInItsWords() {
        let lead = [Self.session(pid: 4200)]
        #expect(refusal(Requests.poster(Self.facts(), name: "lead of other", root: root, linked: true, sessions: lead))
                == .init(code: .voice, why: "seal: it names lead of other, not this project's lead"))
        #expect(refusal(Requests.poster(Self.facts(underRunner: true), name: name, root: root, linked: true, sessions: lead))
                == .init(code: .voice, why: "the poster runs under a branch code runner"))
        #expect(refusal(Requests.poster(Self.facts(underRunner: nil), name: name, root: root, linked: true, sessions: lead))
                == .init(code: .voice, why: "whether the poster runs under branch code can't be read"))
        #expect(refusal(Requests.poster(Self.facts(ancestry: nil), name: name, root: root, linked: true, sessions: lead))
                == .init(code: .voice, why: "the poster's ancestry can't be read"))
        #expect(refusal(Requests.poster(Self.facts(), name: name, root: root, linked: false, sessions: lead))?.code == .notYet)
        // In no session, or in one that ended: refused.
        #expect(refusal(Requests.poster(Self.facts(), name: name, root: root, linked: true, sessions: [Self.session(pid: 99)]))
                == .init(code: .voice, why: "the poster runs in no live session"))
        #expect(refusal(Requests.poster(Self.facts(), name: name, root: root, linked: true, sessions: [Self.session(pid: 4200, ended: true)]))
                == .init(code: .voice, why: "the poster runs in no live session"))
    }

    @Test func aSealNotTheHostsOrASessionNotTheBoundLeadsIsRefused() {
        #expect(Requests.sealRefusal(valid: false, bound: true, root: root) == .init(code: .voice, why: "seal: the post's seal isn't the host's for ethpq's lead"))
        #expect(Requests.sealRefusal(valid: true, bound: false, root: root)
                == .init(code: .voice, why: "the poster's session isn't the one the vault binds to ethpq's lead role"))
    }

    /// On this system, a real process: one started under the branch code runner's wrapper (as a merge's test command
    /// runs under the lead's tool server) reads as under a runner and is refused; one started beside it reads as under
    /// none, with its ancestry, and passes in a session holding it. The runners this test itself runs under (a merge's
    /// test run) are left out, as a scratch server leaves out its own.
    @Test func aRealProcessUnderABranchCodeRunnerIsRefusedAndOneBesideItIsNot() async throws {
        let above = PeerFacts.runners(above: getpid())
        // `BranchCode.wrapper`, as VoiceRuleTests spells it.
        let wrapper = Platform.Tools.branchShell + ["-c", "\"$@\"; exit $?", "vibeswitcher-branch-code"]
        #expect(BranchCode.isRunner(wrapper + ["/bin/cat"]))
        let wrapped = try Waiting(wrapper + ["/bin/cat"])
        defer { wrapped.end() }
        let plain = try Waiting(["/bin/cat"])
        defer { plain.end() }
        // The wrapper's shell starts cat as its child: wait for it.
        let catPID = Locked<pid_t?>(nil)
        try #require(await eventually {
            catPID.value = Platform.Processes.children(wrapped.pid).first { Platform.Processes.arguments($0) == ["/bin/cat"] }
            return catPID.value != nil
        }, "the runner's command never showed")
        let underRunner = PeerFacts.read(pid: try #require(catPID.value), runnersAbove: above)
        #expect(underRunner.underRunner == true)
        #expect(refusal(Requests.poster(underRunner, name: name, root: root, linked: true, sessions: [Self.session(pid: wrapped.pid)]))
                == .init(code: .voice, why: "the poster runs under a branch code runner"))

        let beside = PeerFacts.read(pid: plain.pid, runnersAbove: above)
        #expect(beside.underRunner == false)
        #expect(beside.ancestry?.first?.pid == plain.pid && beside.ancestry?.contains { $0.pid == getpid() } == true)
        let session = Self.session(pid: plain.pid)
        #expect((try? Requests.poster(beside, name: name, root: root, linked: true, sessions: [session]).get()) == session)
    }

    /// A process that waits on its stdin, a pipe this test holds, until `end` closes it.
    private final class Waiting {
        let process = Process()
        let input = Pipe()
        var pid: pid_t { process.processIdentifier }

        init(_ arguments: [String]) throws {
            process.executableURL = URL(fileURLWithPath: arguments[0])
            process.arguments = Array(arguments.dropFirst())
            process.standardInput = input
            process.standardOutput = FileHandle.nullDevice
            try process.run()
        }

        func end() {
            try? input.fileHandleForWriting.close()
            process.waitUntilExit()
        }
    }
}
