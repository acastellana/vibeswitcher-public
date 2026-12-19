import Foundation
import Testing
@testable import VibeCore
@testable import VibeHost
@testable import VibeNode

/// The node's own job as launchd loads it at a login and never runs it (the plist's `RunAtLoad` false: the runbook's
/// 5.4): its print's properties line carries launchd's two flags for the job's launch constraint, `needs LWCR update |
/// managed LWCR`, and `start` refused the user's untouched job as foreign for them (2026-12-03, build db80dbe3). Placed
/// now in that state only (no pid, never run), those two flags only; every identity line (the program, its arguments,
/// the plist's path and bytes, the environment) still refuses as before. Fixtures and stand-ins only: no test here
/// touches launchd, the user's LaunchAgents or the user's node.
@Suite
struct MacStartAfterLoginTests {
    let scratch = Scratch()
    static let home = "/Users/u"
    static let path = home + "/Library/LaunchAgents/dev.vibeswitcher.node.plist"
    static let neverRun = PrintFixtures.usersNodeJobAfterLogin20261203.replacingOccurrences(of: "{HOME}", with: home) + "\n"
    static let flags = "inferred program | needs LWCR update | managed LWCR"

    static func job(atLogin: Bool = false) throws -> NodeAgent.Job {
        try NodeAgent.Job.node(prefix: home + "/.vibeswitcher/v2/builds", commit: "db80dbe3ee420d46edc5b8450edc0712bda2fe56",
                               home: home, dataRoot: home + "/.vibeswitcher/v2/node", atLogin: atLogin).get()
    }

    static func placed(_ text: String, _ job: NodeAgent.Job) -> Result<NodeAgent.Printed, NodeAgent.Unplaced> {
        NodeAgent.placed(Data(text.utf8), job: job, plistPath: path, uid: 501)
    }

    /// The user's job loaded at the login and never run is placed as the node's job, with what it says. Red before:
    /// refused at line 50, "properties", the user's words.
    @Test func theNodesJobLoadedAtALoginAndNeverRunIsPlaced() throws {
        let job = try Self.job()
        #expect(Self.neverRun.split(separator: "\n", omittingEmptySubsequences: false)[49] == "\tproperties = \(Self.flags)")
        let read = Self.placed(Self.neverRun, job)
        guard case .success(let printed) = read else { Issue.record("refused: \(read)"); return }
        #expect(printed.pid == nil && printed.state == "not running" && printed.runs == 0 && printed.lastExit == nil)
        #expect(printed.program == job.programArguments[0] && printed.arguments == job.programArguments && printed.path == Self.path)
        #expect(printed.properties == Self.flags)
        // The same job loaded so with `start --at-login`'s plist (`RunAtLoad` true; one launchd didn't run) is placed by the
        // same rule, `runatload` first.
        let atLogin = try Self.job(atLogin: true)
        let text = Self.neverRun.replacingOccurrences(of: "\tproperties = inferred program", with: "\tproperties = runatload | inferred program")
        #expect((try? Self.placed(text, atLogin).get())?.properties == "runatload | \(Self.flags)", "\(Self.placed(text, atLogin))")
    }

    /// The never-run print of a job that isn't the node's still refuses, each identity line pinned: another program,
    /// other arguments, another plist, another variable; and the loosened line takes nothing else: any other flag with
    /// the two (keepalive, a system service, runatload on a plain job), the two in another order or one alone, and the two
    /// on a job that runs or ran (only the never-run state was measured with them; a job start ran prints none).
    @Test func aJobAfterALoginThatIsntTheNodesStillRefuses() throws {
        let job = try Self.job()
        let good = Self.neverRun
        func with(_ old: String, _ new: String) -> String { good.replacingOccurrences(of: old, with: new) }
        let build = "/.vibeswitcher/v2/builds/db80dbe3ee420d46edc5b8450edc0712bda2fe56"
        let running = PrintFixtures.usersNodeJob20261201.replacingOccurrences(of: "{HOME}", with: Self.home)
            .replacingOccurrences(of: "7e332cb47c76c24a142d09830fe4ae1ccb8b0224", with: "db80dbe3ee420d46edc5b8450edc0712bda2fe56") + "\n"
        #expect((try? Self.placed(running, job).get())?.pid == 91556, "the running print isn't placed")
        let variants: [(String, String)] = [
            ("another program", with("\tprogram = \(Self.home)\(build)/bin/vibeswitcher-host", "\tprogram = /opt/x/bin/vibeswitcher-host")),
            ("other arguments", with("\t\t--node\n\t\t--node-root\n", "\t\t--node-root\n")),
            ("another argument value", with("\t\t\(Self.home)\(build)\n", "\t\t/opt/x\n")),
            ("another plist", with("\tpath = \(Self.path)", "\tpath = \(Self.home)/Library/LaunchAgents/x.plist")),
            ("another variable", with("\t\tSWIFT_BACKTRACE => enable=no\n", "\t\tSWIFT_BACKTRACE => enable=no\n\t\tDYLD_INSERT_LIBRARIES => /opt/x\n")),
            ("keepalive with the two", with("\tproperties = inferred", "\tproperties = keepalive | inferred")),
            ("a system service with the two", with(Self.flags, Self.flags + " | system service | tle system")),
            ("runatload on a plain job", with("\tproperties = inferred", "\tproperties = runatload | inferred")),
            ("the two in another order", with(Self.flags, "inferred program | managed LWCR | needs LWCR update")),
            ("one of the two alone", with(Self.flags, "inferred program | managed LWCR")),
            ("an unknown flag", with(Self.flags, Self.flags + " | planted")),
            ("the two on a job that ran", with("\truns = 0\n\tlast exit code = (never exited)", "\truns = 1\n\tlast exit code = 1")),
            ("the two on a running job", running.replacingOccurrences(of: "\tproperties = inferred program", with: "\tproperties = \(Self.flags)")),
        ]
        for (what, text) in variants {
            #expect(text != good && text != running, "\(what): the variant is a good text")
            if case .success = Self.placed(text, job) { Issue.record("\(what): placed") }
        }
        // The job that ran once and ended (`killed`) still places with the plain line: the variant above fails on the flags.
        #expect((try? Self.placed(with("\truns = 0\n\tlast exit code = (never exited)", "\truns = 1\n\tlast exit code = 1")
            .replacingOccurrences(of: Self.flags, with: "inferred program"), job).get()) != nil)
    }

    /// `start` finds the node's own job loaded at a login and never run: it boots it out, bootstraps its checked plist and
    /// the host comes (stand-ins: `MacAgentTests.Stand`, no launchd). Red before: refused, "a job labelled … is loaded
    /// that isn't the node's: … properties", the job left as it is.
    @Test func startTakesTheNodesNeverRunJobAfterALogin() throws {
        let stand = MacAgentTests.Stand(try scratch.shortFolder("vsal").path)
        let neverRun = Self.afterLogin(MacAgentTests.printed(stand.job, place: stand.place, pid: nil))
        let running = MacAgentTests.printed(stand.job, place: stand.place, pid: 4242)
        let log = MacAgentTests.Recorder()
        let agent = stand.agent(log: log, printed: {
            if log.calls.contains(where: { $0.first == "bootstrap" }) { return running }
            return log.bootouts > 0 ? nil : neverRun
        })
        let started = agent.start(stand.job, build: stand.row, folder: "/x")
        guard case .success(let said) = started else { Issue.record("refused: \(started)"); return }
        #expect(said.contains("the node runs"), "\(said)")
        let order = log.calls.compactMap { ["bootout", "bootstrap"].contains($0.first) ? $0.first : nil }
        #expect(order == ["bootout", "bootstrap"], "\(log.calls)")
    }

    /// `start` on a never-run job after a login that isn't the node's, by program, arguments, plist path, or a plist on
    /// disk that isn't start's: refused as foreign and left as it is (no bootout, no bootstrap).
    @Test func startLeavesAForeignNeverRunJobAfterALoginAlone() throws {
        let stand = MacAgentTests.Stand(try scratch.shortFolder("vsaf").path)
        let neverRun = Self.afterLogin(MacAgentTests.printed(stand.job, place: stand.place, pid: nil))
        let variants: [(String, String)] = [
            ("another program", neverRun.replacingOccurrences(of: "\tprogram = /bin/sleep", with: "\tprogram = /bin/cat")),
            ("other arguments", neverRun.replacingOccurrences(of: "\t\t--node\n", with: "\t\t--other\n")),
            ("another plist", neverRun.replacingOccurrences(of: "\tpath = \(MacAgent.canonicalPlistPath(stand.place))", with: "\tpath = /elsewhere/x.plist")),
        ]
        for (what, text) in variants {
            #expect(text != neverRun, "\(what): the variant is the good text")
            let log = MacAgentTests.Recorder()
            let started = stand.agent(log: log, printed: { text }).start(stand.job, build: stand.row, folder: "/x")
            guard case .failure(let why) = started else { Issue.record("\(what): started"); continue }
            #expect(why.text.contains("isn't the node's") && why.text.contains("left as it is"), "\(what): \(why.text)")
            #expect(log.bootouts == 0 && !log.calls.contains { $0.first == "bootstrap" }, "\(what): \(log.calls)")
        }
        // The plist on disk changed (another program in it): the job launchd prints is start's, but the file isn't.
        var other = stand.job
        other.programArguments = ["/bin/cat", "--node"]
        try NodeAgent.plist(other).get().write(to: URL(fileURLWithPath: stand.place.plistPath))
        let log = MacAgentTests.Recorder()
        let started = stand.agent(log: log, printed: { neverRun }).start(stand.job, build: stand.row, folder: "/x")
        guard case .failure(let why) = started else { Issue.record("a changed plist: started"); return }
        #expect(why.text.contains("isn't the node's") && why.text.contains("plist"), "\(why.text)")
        #expect(log.bootouts == 0 && !log.calls.contains { $0.first == "bootstrap" }, "\(log.calls)")
    }

    /// `print`'s text for a job loaded at a login and never run: launchd's flags after the job's own.
    static func afterLogin(_ text: String) -> String {
        text.replacingOccurrences(of: "\tproperties = inferred program", with: "\tproperties = \(flags)")
            .replacingOccurrences(of: "\tcpumon = default\n", with: "\tcpumon = default\n\tjob state = uninitialized\n")
    }
}
