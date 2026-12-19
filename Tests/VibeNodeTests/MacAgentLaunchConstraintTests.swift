import Foundation
import Testing
@testable import VibeCore
@testable import VibeHost
@testable import VibeNode

/// The node's own job as launchd loads it at a login and runs it (`start --at-login`'s plist, `RunAtLoad` true): its
/// print carries the job's launch constraint, an `LWCR = { … }` block between the environment and `domain`, and `start`
/// and `status` refused the user's job as foreign for it, "domain (line 33: LWCR = {)" (2026-12-10, build af00cf5c).
/// Placed now in that one place, once, by its own rule, and only with launchd's flags for it on `properties`; every
/// field the plist decides still refuses as before. Fixtures and stand-ins only: no test here touches launchd, the
/// user's LaunchAgents or the user's node.
@Suite
struct MacAgentLaunchConstraintTests {
    let scratch = Scratch()
    static let home = "/Users/u"
    static let path = home + "/Library/LaunchAgents/dev.vibeswitcher.node.plist"
    static let commit = "af00cf5c07c09b0d0f8ba6809271fbd6ca02a39f"
    static let good = PrintFixtures.usersNodeJobAfterLogin20261210.replacingOccurrences(of: "{HOME}", with: home) + "\n"
    static let block = "\tLWCR = {\n\t\t\"reqs\" => {\n\t\t\t\"signing-identifier\" => \"vibeswitcher-host-55554944f8b3ce1b7566303d8392fa1a13beab4b\"\n"
        + "\t\t\t\"validation-category\" => 0\n\t\t}\n\t\t\"vers\" => 1\n\t\t\"comp\" => 1\n\t\t\"ccat\" => 0\n\t}\n\n"
    static let flags = "runatload | inferred program | managed LWCR | has LWCR"

    static func job(atLogin: Bool = true) throws -> NodeAgent.Job {
        try NodeAgent.Job.node(prefix: home + "/.vibeswitcher/v2/builds", commit: commit, home: home, dataRoot: home + "/.vibeswitcher/v2/node",
                               atLogin: atLogin).get()
    }

    static func placed(_ text: String, _ job: NodeAgent.Job, plistPath: String = path) -> Result<NodeAgent.Printed, NodeAgent.Unplaced> {
        NodeAgent.placed(Data(text.utf8), job: job, plistPath: plistPath, uid: 501)
    }

    /// The user's job loaded and run at the login, with its launch constraint where the user's print had it (line 33),
    /// is placed as the node's job. Red before: refused "launchd's print isn't the job start wrote: domain (line 33:
    /// LWCR = {)", the user's words.
    @Test func theNodesJobRunAtALoginWithItsLaunchConstraintIsPlaced() throws {
        let job = try Self.job()
        let lines = Self.good.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines[32] == "\tLWCR = {" && lines[42].hasPrefix("\tdomain = "))
        let read = Self.placed(Self.good, job)
        guard case .success(let printed) = read else { Issue.record("refused: \(read)"); return }
        #expect(printed.pid == 6141 && printed.state == "running" && printed.runs == 1 && printed.lastExit == nil)
        #expect(printed.program == job.programArguments[0] && printed.arguments == job.programArguments && printed.path == Self.path)
        #expect(printed.environment?["SWIFT_BACKTRACE"] == "enable=no" && printed.properties == Self.flags)
        // The same print without the block and its flags (as start bootstraps the job: this Mac's capture) still places.
        let plain = Self.good.replacingOccurrences(of: Self.block, with: "").replacingOccurrences(of: Self.flags, with: "runatload | inferred program")
        #expect((try? Self.placed(plain, job).get())?.pid == 6141, "\(Self.placed(plain, job))")
    }

    /// A job that differs in anything the plist decides still refuses with the block there: program, arguments, a
    /// variable, the label, the plist's path, run-at-load, the output paths.
    @Test func aConstrainedJobThatIsntTheNodesStillRefuses() throws {
        let job = try Self.job()
        let good = Self.good
        func with(_ old: String, _ new: String) -> String {
            let text = good.replacingOccurrences(of: old, with: new)
            #expect(text != good, "\(old): not in the fixture")
            return text
        }
        let build = Self.home + "/.vibeswitcher/v2/builds/" + Self.commit
        let variants: [(String, String)] = [
            ("another program", with("\tprogram = \(build)/bin/vibeswitcher-host", "\tprogram = /opt/x/bin/vibeswitcher-host")),
            ("other arguments", with("\t\t--node\n\t\t--node-root\n", "\t\t--node-root\n")),
            ("another argument value", with("\t\t\(build)\n", "\t\t/opt/x\n")),
            ("another variable", with("\t\tSWIFT_BACKTRACE => enable=no\n", "\t\tSWIFT_BACKTRACE => enable=no\n\t\tDYLD_INSERT_LIBRARIES => /opt/x\n")),
            ("a variable gone", with("\t\tSWIFT_BACKTRACE => enable=no\n", "")),
            ("another label", good.replacingOccurrences(of: "dev.vibeswitcher.node", with: "dev.vibeswitcher.nodf")),
            ("another plist", with("\tpath = \(Self.path)", "\tpath = \(Self.home)/Library/LaunchAgents/x.plist")),
            ("another stderr path", with("\tstderr path = \(Self.home)/.vibeswitcher/v2/node/node.log", "\tstderr path = /opt/x/node.log")),
            ("keepalive with the flags", with("\tproperties = runatload", "\tproperties = keepalive | runatload")),
        ]
        for (what, text) in variants {
            if case .success = Self.placed(text, job) { Issue.record("\(what): placed") }
        }
        // Run-at-load: the plist without it (RunAtLoad false) isn't the job launchd printed.
        if case .success = Self.placed(good, try Self.job(atLogin: false)) { Issue.record("run-at-load off: placed") }
    }

    /// The block can't stand in for or hide a placed field: a job field inside it (quoted, bare, or one tab in), a
    /// second block, a block left open, the block anywhere but between the environment and `domain`, any other block in
    /// its place, the block without launchd's flags for it or the flags without it (or out of launchd's order, or with
    /// another), and its own bounds (a key twice, an array, a dictionary nested deeper than measured, a value opening a
    /// block, too many lines) all refuse.
    @Test func theLaunchConstraintIsPlacedOnlyByItsRule() throws {
        let job = try Self.job()
        let good = Self.good
        let block = Self.block
        let without = good.replacingOccurrences(of: block, with: "")
        func with(_ old: String, _ new: String, in text: String = good) -> String {
            let changed = text.replacingOccurrences(of: old, with: new)
            #expect(changed != text, "\(old): not in the fixture")
            return changed
        }
        let inside = "\t\t\"vers\" => 1\n"
        let reqs = "\t\t\t\"validation-category\" => 0\n"
        let long = (0..<60).map { "\t\t\"k\($0)\" => 1\n" }.joined()
        let variants: [(String, String)] = [
            ("a quoted job field inside", with(inside, inside + "\t\t\"program\" => \"/opt/x\"\n")),
            ("a quoted path inside", with(inside, inside + "\t\t\"path\" => \"/opt/x.plist\"\n")),
            ("a bare job field inside", with(inside, inside + "\t\tprogram = /opt/x\n")),
            ("a job field one tab in inside", with(inside, inside + "\tprogram = /opt/x\n")),
            ("an argument inside", with(inside, inside + "\t\t--node\n")),
            ("a second block", with(block, block + block)),
            ("left open", with("\t\t\"ccat\" => 0\n\t}\n", "\t\t\"ccat\" => 0\n")),
            ("a nested dictionary left open", with("\t\t}\n\t\t\"vers\"", "\t\t\"vers\"")),
            ("closed one tab too deep", with("\t\t\"ccat\" => 0\n\t}\n", "\t\t\"ccat\" => 0\n\t\t}\n")),
            ("cut at the end", String(good[..<good.range(of: "\t\t\"vers\"")!.lowerBound])),
            ("no blank line after it", with("\t}\n\n\tdomain", "\t}\n\tdomain")),
            ("after domain", with("\tasid = ", String(block.dropLast()) + "\tasid = ", in: without)),
            ("before the environment", with("\tenvironment = {", block + "\tenvironment = {", in: without)),
            ("before the default environment", with("\tdefault environment = {", block + "\tdefault environment = {", in: without)),
            ("among the runtime lines", with("\tcpumon = default\n", "\tcpumon = default\n" + String(block.dropLast()), in: without)),
            ("after properties", with("\tproperties = \(Self.flags)\n", "\tproperties = \(Self.flags)\n" + block, in: without)),
            ("inside the environment", with("\t\tXPC_SERVICE_NAME => dev.vibeswitcher.node\n", "\t\tXPC_SERVICE_NAME => dev.vibeswitcher.node\n" + String(block.dropLast()), in: without)),
            ("another block in its place", with("\tLWCR = {", "\tendpoints = {")),
            ("an unknown block in its place", with("\tLWCR = {", "\tLWCR2 = {")),
            ("the name in lowercase", with("\tLWCR = {", "\tlwcr = {")),
            ("a bare line in its place", with(block, "\tLWCR = 1\n\n")),
            ("the block without its flags", with(Self.flags, "runatload | inferred program")),
            ("the flags in another order", with(Self.flags, "runatload | inferred program | has LWCR | managed LWCR")),
            ("a flag twice", with(Self.flags, "runatload | inferred program | managed LWCR | has LWCR | has LWCR")),
            ("another flag among them", with(Self.flags, "runatload | inferred program | managed LWCR | keepalive | has LWCR")),
            ("an unknown flag after them", with(Self.flags, Self.flags + " | planted")),
            ("the job's own flags after them", with(Self.flags, "managed LWCR | has LWCR | runatload | inferred program")),
            ("an empty flag", with(Self.flags, Self.flags + " | ")),
            ("an array index", with(inside, inside + "\t\t0 = 1\n")),
            ("an array", with(inside, inside + "\t\t\"$or\" => {\n\t\t\t0 = \"one\"\n\t\t}\n")),
            ("a job field in the nested dictionary", with(reqs, reqs + "\t\t\t\"program\" => \"/opt/x\"\n")),
            ("a key twice in the nested dictionary", with(reqs, reqs + reqs)),
            ("a bare line in the nested dictionary", with(reqs, reqs + "\t\t\tpath = /opt/x.plist\n")),
            ("a key twice", with(inside, inside + inside)),
            ("a value opening a block", with(inside, "\t\t\"vers\" => x {\n")),
            ("an unquoted key", with(inside, "\t\tvers => 1\n")),
            ("a key with a space", with(inside, "\t\t\"ve rs\" => 1\n")),
            ("an empty value", with(inside, "\t\t\"vers\" => \n")),
            ("nested deeper than measured", with(reqs, reqs + "\t\t\t\"k\" => {\n\t\t\t\t\"j\" => 1\n\t\t\t}\n")),
            ("too many lines", with(inside, long)),
        ]
        for (what, text) in variants {
            #expect(text != good, "\(what): the variant is the good text")
            if case .success = Self.placed(text, job) { Issue.record("\(what): placed") }
        }
        // The flags without the block: the fixture with the block taken out and its properties line left.
        let flagsAlone = without
        #expect(flagsAlone.contains("\tproperties = \(Self.flags)\n") && !flagsAlone.contains("LWCR = {"))
        if case .success = Self.placed(flagsAlone, job) { Issue.record("the flags without the block: placed") }
        // Within bounds the block places: 64 lines, its closing line counted; a team identifier in `reqs` (a signed
        // program's, as measured).
        let many = (0..<56).map { "\t\t\"k\($0)\" => 1\n" }.joined()
        #expect((try? Self.placed(with(inside, inside + many), job).get()) != nil, "\(Self.placed(with(inside, inside + many), job))")
        let team = with(reqs, reqs + "\t\t\t\"team-identifier\" => \"XXXXXXXXXX\"\n")
        #expect((try? Self.placed(team, job).get()) != nil, "\(Self.placed(team, job))")
        // launchd's state, not the plist's: with the block, any run of its three flags in its order places.
        for flags in ["has LWCR", "needs LWCR update | managed LWCR | has LWCR", "needs LWCR update | managed LWCR", "managed LWCR"] {
            let text = with(Self.flags, "runatload | inferred program | " + flags)
            #expect((try? Self.placed(text, job).get())?.properties == "runatload | inferred program | " + flags, "\(flags): \(Self.placed(text, job))")
        }
        // A refusal inside the block names the line it stopped at.
        guard case .failure(let why) = Self.placed(with(inside, inside + "\t\t\"program\" => \"/opt/x\"\n"), job) else { return }
        #expect(why.description.contains("LWCR") && why.description.contains("line 39"), "\(why.description)")
    }

    /// `start` and `status` take the node's running job with its launch constraint as the node's (stand-ins:
    /// `MacAgentTests.Stand`, no launchd): start says it runs already and loads nothing; status says it runs. Red before:
    /// "a job labelled … is loaded that isn't the node's: … domain (line …: LWCR = {)".
    @Test(.enabled(if: Platform.CodeIdentity.isAvailable, "the Mac's agent")) func startAndStatusTakeTheNodesConstrainedJob() throws {
        let stand = MacAgentTests.Stand(try scratch.shortFolder("vslc").path)
        let constrained = Self.constrained(MacAgentTests.printed(stand.job, place: stand.place, pid: 4242))
        #expect(constrained.contains("\tLWCR = {"))
        let log = MacAgentTests.Recorder()
        let agent = stand.agent(log: log, printed: { constrained })
        let started = agent.start(stand.job, build: stand.row, folder: "/x")
        guard case .success(let said) = started else { Issue.record("refused: \(started)"); return }
        #expect(said.contains("the node runs already"), "\(said)")
        #expect(log.bootouts == 0 && !log.calls.contains { $0.first == "bootstrap" }, "\(log.calls)")
        let status = agent.status()
        guard case .success(let runs) = status else { Issue.record("status refused: \(status)"); return }
        #expect(runs.contains("the node runs"), "\(runs)")
    }

    /// `start` and `status` on a constrained job that isn't the node's, by program, arguments or plist path: refused as
    /// foreign and left as it is (no bootout, no bootstrap).
    @Test(.enabled(if: Platform.CodeIdentity.isAvailable, "the Mac's agent")) func startAndStatusLeaveAForeignConstrainedJobAlone() throws {
        let stand = MacAgentTests.Stand(try scratch.shortFolder("vslf").path)
        let constrained = Self.constrained(MacAgentTests.printed(stand.job, place: stand.place, pid: 4242))
        let variants: [(String, String)] = [
            ("another program", constrained.replacingOccurrences(of: "\tprogram = /bin/sleep", with: "\tprogram = /bin/cat")),
            ("other arguments", constrained.replacingOccurrences(of: "\t\t--node\n", with: "\t\t--other\n")),
            ("another plist", constrained.replacingOccurrences(of: "\tpath = \(MacAgent.canonicalPlistPath(stand.place))", with: "\tpath = /elsewhere/x.plist")),
            ("a job field in the block", constrained.replacingOccurrences(of: "\t\t\"vers\" => 1\n", with: "\t\t\"vers\" => 1\n\t\t\"program\" => \"/bin/cat\"\n")),
        ]
        for (what, text) in variants {
            #expect(text != constrained, "\(what): the variant is the good text")
            let log = MacAgentTests.Recorder()
            let agent = stand.agent(log: log, printed: { text })
            let started = agent.start(stand.job, build: stand.row, folder: "/x")
            guard case .failure(let why) = started else { Issue.record("\(what): started"); continue }
            #expect(why.text.contains("isn't the node's") && why.text.contains("left as it is"), "\(what): \(why.text)")
            guard case .failure(let refused) = agent.status() else { Issue.record("\(what): status took it"); continue }
            #expect(refused.text.contains("isn't the node's"), "\(what): \(refused.text)")
            #expect(log.bootouts == 0 && !log.calls.contains { $0.first == "bootstrap" }, "\(what): \(log.calls)")
        }
    }

    /// `print`'s text for a job launchd loaded at a login and ran: its launch constraint before `domain`, launchd's flags
    /// for it after the job's own.
    static func constrained(_ text: String) -> String {
        text.replacingOccurrences(of: "\t}\n\n\tdomain = ", with: "\t}\n\n" + block + "\tdomain = ")
            .replacingOccurrences(of: "\tproperties = inferred program", with: "\tproperties = inferred program | managed LWCR | has LWCR")
    }
}
