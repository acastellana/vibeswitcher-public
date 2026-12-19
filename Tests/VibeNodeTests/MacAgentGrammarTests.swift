import Foundation
import Testing
@testable import VibeCore
@testable import VibeHost
@testable import VibeNode

/// launchd's word read by one grammar (the node on the Mac's design, "The re-check's round"): `launchctl print`'s whole
/// output placed line by line against the job start wrote, or refused. Function level on fixtures cut from this Mac's
/// captures (`PrintFixtures`), and on this Mac's real launchd with scratch labels (every job booted out).
@Suite(.serialized)
struct MacAgentGrammarTests {
    let scratch = Scratch()

    /// A scratch place and a job of the node's shape for the fixtures (nothing is loaded).
    func stand() throws -> (NodeAgent.Place, NodeAgent.Job, String) {
        let dir = try scratch.shortFolder("vsgr").path
        let place = NodeAgent.Place(label: "dev.vibeswitcher.node.test-gr", plistFolder: dir + "/la", dataRoot: dir + "/node",
                                    lock: dir + "/node/host.lock", uid: getuid(), launchctl: "/bin/launchctl")
        let job = NodeAgent.Job(label: place.label, programArguments: [dir + "/b/bin/vibeswitcher-host", "--socket", dir + "/node/host.sock", "--lock", dir + "/node/h.lock"],
                                environment: ["SWIFT_BACKTRACE": "enable=no", "HOME": dir + "/home"], standardErrorPath: place.log, atLogin: false)
        try FileManager.default.createDirectory(atPath: place.plistFolder, withIntermediateDirectories: true)
        return (place, job, MacAgent.canonicalPlistPath(place))
    }

    func placed(_ text: String, _ job: NodeAgent.Job, _ path: String) -> Result<NodeAgent.Printed, NodeAgent.Unplaced> {
        NodeAgent.placed(Data(text.utf8), job: job, plistPath: path, uid: getuid())
    }

    /// The fixtures of each state, the job's values put in, are placed, with what they say. Red before: the seam took
    /// every text (so the refusals below passed it too).
    @Test func thisMacsPrintIsPlacedInEachState() throws {
        let (place, job, path) = try stand()
        let running = try placed(MacAgentTests.printed(job, place: place, pid: 4242), job, path).get()
        #expect(running.pid == 4242 && running.state == "running" && running.lastExit == nil)
        let loaded = try placed(MacAgentTests.printed(job, place: place, pid: nil), job, path).get()
        #expect(loaded.pid == nil && loaded.state == "not running" && loaded.runs == 0)
        let killed = try placed(MacAgentTests.printed(job, place: place, pid: nil, fixture: PrintFixtures.killed), job, path).get()
        #expect(killed.pid == nil && killed.lastExit == "signal Killed: 9" && killed.runs == 1)
        // The checked start's own refusal (exit 78) prints with its name (measured: `78: EX_CONFIG`); 1 bare.
        for line in ["last exit code = 78: EX_CONFIG", "last exit code = 1", "last terminating signal = Terminated: 15"] {
            let text = MacAgentTests.printed(job, place: place, pid: nil, fixture: PrintFixtures.killed)
                .replacingOccurrences(of: "last terminating signal = Killed: 9", with: line)
            #expect((try? placed(text, job, path).get()) != nil, "\(line) refused")
        }
        var atLogin = job
        atLogin.atLogin = true
        #expect((try? placed(MacAgentTests.printed(atLogin, place: place, pid: 4242), atLogin, path).get()) != nil)
        // The plain job's print isn't the at-login job's (properties, immediate reason), nor the other way round.
        #expect((try? placed(MacAgentTests.printed(job, place: place, pid: 4242), atLogin, path).get()) == nil)
    }

    /// Every line the grammar can't place refuses: a value carrying lines (`path`, a second environment block), a line
    /// launchd prints for a key the job doesn't have (the reviewer's list), `keepalive`, an extra variable, a line after
    /// the closing `}`, a carriage return, a byte above 0x7E, an unknown state, another path. Red before: each was taken.
    @Test func everyLineTheGrammarCantPlaceRefuses() throws {
        let (place, job, path) = try stand()
        let good = MacAgentTests.printed(job, place: place, pid: 4242)
        func with(_ change: (String) -> String) -> String { change(good) }
        func insert(_ lines: String, before anchor: String) -> String {
            with { $0.replacingOccurrences(of: anchor, with: lines + anchor) }
        }
        let variants: [(String, String)] = [
            ("a value that prints a path line", with { $0.replacingOccurrences(of: "\t\tSWIFT_BACKTRACE => enable=no\n",
                with: "\t\tSWIFT_BACKTRACE => enable=no\n\t}\n\tpath = \(path)\n\tenvironment = {\n\t\tX => y\n") }),
            ("a second path line", insert("\tpath = \(path)\n", before: "\ttype = LaunchAgent")),
            ("inherited environment carrying lines", with { $0.replacingOccurrences(of: "Listeners\n", with: "Listeners\n\t}\n\tpath = \(path)\n\tinherited environment = {\n") }),
            ("nice", insert("\tnice = 5\n", before: "\tspawn type")),
            ("umask", insert("\tumask = 0\n", before: "\tspawn type")),
            ("working directory", insert("\tworking directory = /tmp\n", before: "\tinherited environment")),
            ("stdin path", insert("\tstdin path = /dev/null\n", before: "\tstdout path")),
            ("run interval", insert("\trun interval = 3600 seconds\n", before: "\tspawn type")),
            ("resource limits", insert("\tresource limits = {\n\t\tcore (soft) => 1000\n\t}\n\n", before: "\tspawn type")),
            ("semaphores", insert("\tsemaphores = {\n\t\tsuccessful exit => 0\n\t}\n\n", before: "\tresource coalition")),
            ("event triggers", insert("\tevent triggers = {\n\t}\n\n", before: "\tspawn type")),
            ("endpoints", insert("\tendpoints = {\n\t}\n\n", before: "\tspawn type")),
            ("minimum runtime", with { $0.replacingOccurrences(of: "minimum runtime = 10", with: "minimum runtime = 37") }),
            ("exit timeout", with { $0.replacingOccurrences(of: "exit timeout = 5", with: "exit timeout = 9") }),
            ("spawn type", with { $0.replacingOccurrences(of: "interactive (4)", with: "daemon (3)") }),
            ("keepalive", with { $0.replacingOccurrences(of: "\tproperties = inferred program", with: "\tproperties = keepalive | inferred program") }),
            // GitHub's hosted Mac (macOS 27.0.1, System Integrity Protection off; run 46934982044, 2026-12-02) prints a
            // user's job so. launchd calls no job of a user's plist a system service on a Mac with SIP on, and what
            // `stop` may end rests on this reading: it stays refused (scripts/ci/macos-runner-skips.txt).
            ("a system service, as a Mac with SIP off prints it", with { $0.replacingOccurrences(of: "\tproperties = inferred program",
                with: "\tproperties = inferred program | system service | tle system") }),
            ("an extra variable", with { $0.replacingOccurrences(of: "\t\tOSLogRateLimit => 64\n", with: "\t\tOSLogRateLimit => 64\n\t\tPLANTED => yes\n") }),
            ("a variable changed", with { $0.replacingOccurrences(of: "enable=no", with: "enable=yes") }),
            ("a line after the closing line", good + "\tpath = \(path)\n"),
            ("a carriage return", with { $0.replacingOccurrences(of: "\ttype = LaunchAgent", with: "\ttype = LaunchAgent\r") }),
            ("a byte above 0x7E", with { $0.replacingOccurrences(of: "\tcpumon = default", with: "\tcpumon = défault") }),
            ("an unknown state", with { $0.replacingOccurrences(of: "\tstate = running", with: "\tstate = spawn scheduled") }),
            ("another plist", with { $0.replacingOccurrences(of: "\tpath = \(path)", with: "\tpath = \(path).other") }),
            ("another program", with { $0.replacingOccurrences(of: "\tprogram = ", with: "\tprogram = /x") }),
            ("the arguments' order", with { $0.replacingOccurrences(of: "\t\t--socket\n", with: "") }),
        ]
        for (what, text) in variants {
            #expect(text != good, "\(what): the variant is the good text")
            if case .success = placed(text, job, path) { Issue.record("\(what): placed") }
        }
    }

    /// GitHub's hosted Mac (macOS 27.0.1, SIP off; run 47496863504, job core (1), 2026-12-05) printed B44's scratch job
    /// with `properties = inferred program | system service | tle system` (two of launchd's own flags, which on a Mac with
    /// SIP on only Apple's jobs carry: Finder, logd), and start refused it, as it must on a user's Mac. There, and only
    /// there, the walk's launchd half is a known issue (`MacWalk.started`); on a user's Mac, for any other refusal, and for
    /// a job of another program, label, plist or domain with the runner's flags, it still throws. Red before: the walk
    /// threw the runner's refusal (the run's "Caught error: … properties (line N:  properties = …); the job was unloaded").
    @Test func theHostedRunnersSystemServicePrintIsTheWalksKnownIssueThereOnly() throws {
        let (place, job, path) = try stand()
        let good = MacAgentTests.printed(job, place: place, pid: 4242)
        let runner = good.replacingOccurrences(of: "\tproperties = inferred program", with: "\tproperties = inferred program | system service | tle system")
        #expect(runner != good)
        /// What start returns for launchd's print `text` once a host answers (MacAgent.start's wording).
        func started(_ text: String, exitCode: Int32 = 77) -> Result<String, StartRefusal> {
            switch placed(text, job, path) {
            case .success: return .success("the node runs")
            case .failure(let why):
                return .failure(StartRefusal("launchd's word for the job it loaded isn't the job start wrote: \(why.description); the job was unloaded", exitCode: exitCode))
            }
        }
        // The reader is unchanged: the runner's print is refused, at its properties line, every identity line placed.
        guard case .failure(let why) = placed(runner, job, path) else { Issue.record("the runner's print was placed"); return }
        #expect(why.description.hasPrefix("launchd's print isn't the job start wrote: properties (line "), "\(why)")
        #expect(why.description.hasSuffix(":  properties = inferred program | system service | tle system)"), "\(why)")

        #expect(try MacWalk.started("B44", started(runner), on: .hostedRunner) == false)
        #expect(try MacWalk.started("B44", started(good), on: .hostedRunner) == true)
        // A user's Mac, a Mac with only one of the runner's two facts: the same refusal still fails the walk.
        for machine in [MacWalk.Machine.userMac, .init(githubHosted: true, sipOff: false), .init(githubHosted: false, sipOff: true)] {
            #expect(throws: StartRefusal.self, "\(machine)") { try MacWalk.started("B44", started(runner), on: machine) }
        }
        // On the runner: the same words with another exit, and the runner's flags on a job that isn't the one start wrote.
        #expect(throws: StartRefusal.self) { try MacWalk.started("B44", started(runner, exitCode: 1), on: .hostedRunner) }
        let uid = String(place.uid)
        let others: [(String, String)] = [
            ("another program", runner.replacingOccurrences(of: "\tprogram = ", with: "\tprogram = /x")),
            ("another label", runner.replacingOccurrences(of: "\(place.target) = {", with: "\(place.target)x = {")),
            ("another plist", runner.replacingOccurrences(of: "\tpath = \(path)", with: "\tpath = \(path).other")),
            ("another domain", runner.replacingOccurrences(of: "\tdomain = gui/\(uid) [", with: "\tdomain = gui/\(place.uid + 1) [")),
        ]
        for (what, text) in others {
            #expect(text != runner, "\(what): the variant is the runner's text")
            #expect(throws: StartRefusal.self, "\(what)") { try MacWalk.started("B44", started(text), on: .hostedRunner) }
        }
    }

    /// The user's node job as this Mac's launchd printed it on 2026-12-01 (`PrintFixtures.usersNodeJob20261201`, byte for
    /// byte but the home), whose `job state = running` start refused, is placed with what it says; so is it with a runtime
    /// line no macOS has printed yet. Red before: refused at line 74 ("its jetsam lines").
    @Test func theUsersNodeJobAsThisMacPrintedItIsPlaced() throws {
        let home = "/Users/u"
        let job = try NodeAgent.Job.node(prefix: home + "/.vibeswitcher/v2/builds", commit: "7e332cb47c76c24a142d09830fe4ae1ccb8b0224",
                                         home: home, dataRoot: home + "/.vibeswitcher/v2/node", atLogin: false).get()
        let path = home + "/Library/LaunchAgents/dev.vibeswitcher.node.plist"
        let text = PrintFixtures.usersNodeJob20261201.replacingOccurrences(of: "{HOME}", with: home) + "\n"
        func placed(_ text: String) -> Result<NodeAgent.Printed, NodeAgent.Unplaced> {
            NodeAgent.placed(Data(text.utf8), job: job, plistPath: path, uid: 501)
        }
        let read = try placed(text).get()
        #expect(read.pid == 91556 && read.state == "running" && read.runs == 1 && read.lastExit == nil)
        #expect(read.program == job.programArguments[0] && read.arguments == job.programArguments && read.path == path)
        let newer = text.replacingOccurrences(of: "\tjob state = running\n", with: "\tjob state = running\n\tthread pool reserve (soft) = 4\n")
        #expect(newer != text)
        #expect((try? placed(newer).get())?.pid == 91556, "\(placed(newer))")
    }

    /// The runtime lines after `spawn type` are taken unread, but only as `name = value` status lines: a field the grammar
    /// places elsewhere or launchd prints for a key of the job's (a program, a path, the environment, nice, umask,
    /// properties) refuses there, as does any block, a repeated line, a deeper line, or one that isn't `name = value`.
    /// Before the fix every line there refused (the good print with them), so this holds the lenient stretch to that.
    @Test func aRuntimeLineThatNamesTheJobsOwnFieldOrOpensABlockRefuses() throws {
        let home = "/Users/u"
        let job = try NodeAgent.Job.node(prefix: home + "/.vibeswitcher/v2/builds", commit: "7e332cb47c76c24a142d09830fe4ae1ccb8b0224",
                                         home: home, dataRoot: home + "/.vibeswitcher/v2/node", atLogin: false).get()
        let path = home + "/Library/LaunchAgents/dev.vibeswitcher.node.plist"
        let good = PrintFixtures.usersNodeJob20261201.replacingOccurrences(of: "{HOME}", with: home) + "\n"
        func runtime(_ lines: String) -> String { good.replacingOccurrences(of: "\tjob state = running\n", with: "\tjob state = running\n" + lines) }
        #expect((try? NodeAgent.placed(Data(good.utf8), job: job, plistPath: path, uid: 501).get()) != nil, "the good print isn't placed")
        let variants: [(String, String)] = [
            ("another program", runtime("\tprogram = /opt/x\n")),
            ("a second path", runtime("\tpath = \(path)\n")),
            ("arguments", runtime("\targuments = {\n\t\t/opt/x\n\t}\n")),
            ("an environment block", runtime("\tenvironment = {\n\t\tDYLD_INSERT_LIBRARIES => /opt/x\n\t}\n")),
            ("endpoints (MachServices)", runtime("\tendpoints = {\n\t\t\"dev.x\" = {\n\t\t}\n\t}\n")),
            ("sockets", runtime("\tsockets = {\n\t}\n")),
            ("an unknown block", runtime("\tthread pools = {\n\t}\n")),
            ("nice", runtime("\tnice = 5\n")),
            ("umask", runtime("\tumask = 0\n")),
            ("stdin path", runtime("\tstdin path = /dev/null\n")),
            ("working directory", runtime("\tworking directory = /var/empty\n")),
            ("keepalive", runtime("\tkeepalive = 1\n")),
            ("properties", runtime("\tproperties = keepalive | inferred program\n")),
            ("a second spawn type", runtime("\tspawn type = daemon (3)\n")),
            ("the pid again", runtime("\tpid = 4242\n")),
            ("a repeated status line", runtime("\tjob state = running\n")),
            ("a deeper line", runtime("\t\tjob state = running\n")),
            ("not name = value", runtime("\tjob state running\n")),
            ("an empty value", runtime("\tjob state 2 = \n")),
            ("an uppercase name", runtime("\tJob State = running\n")),
        ]
        for (what, text) in variants {
            #expect(text != good, "\(what): the variant is the good text")
            if case .success = NodeAgent.placed(Data(text.utf8), job: job, plistPath: path, uid: 501) { Issue.record("\(what): placed") }
        }
    }

    /// The job refuses to be written with anything but printable ASCII in a string (a newline in a variable, a control
    /// character in an argument, a non-ASCII home). Red before: written.
    @Test func aJobWithAControlCharacterOrANonASCIIByteIsNotWritten() throws {
        let (place, job, _) = try stand()
        var newline = job
        newline.environment["SWIFT_BACKTRACE"] = "enable=no\n\tpath = /x"
        #expect((try? NodeAgent.plist(newline).get()) == nil)
        var control = job
        control.programArguments.append("a\u{7}b")
        #expect((try? NodeAgent.plist(control).get()) == nil)
        #expect((try? NodeAgent.Job.node(prefix: "/Users/ü/.vibeswitcher/v2/builds", commit: String(repeating: "a", count: 40), home: "/Users/ü",
                                         dataRoot: "/Users/ü/.vibeswitcher/v2/node", atLogin: false).get()) == nil)
        #expect((try? NodeAgent.plist(job).get()) != nil)
        _ = place
    }

    // MARK: This Mac's launchd

    /// The canary for a newer macOS: the scratch host's real job, printed by this Mac's launchd, is placed in every
    /// state it goes through: running after start, killed, and loaded not run. (On a release that prints otherwise this
    /// fails, and so does start: the intended failure.)
    @Test(.enabled(if: Platform.CodeIdentity.isAvailable, "the Mac's launchd"))
    func thisMacsLaunchdPrintsTheJobAsTheGrammarSays() async throws {
        let agent = try ScratchAgent(scratch)
        defer { agent.tearDown() }
        _ = try await offPool { agent.agent.start(agent.job, build: agent.build, folder: agent.folder) }.get()
        let path = MacAgent.canonicalPlistPath(agent.place)
        func place() -> Result<NodeAgent.Printed, NodeAgent.Unplaced> {
            NodeAgent.placed(Data((agent.launchctl(["print", agent.place.target])?.output ?? "").utf8), job: agent.job, plistPath: path, uid: getuid())
        }
        let running = try place().get()
        let pid = try #require(running.pid)
        agent.loaded.append(pid)
        #expect(kill(pid, SIGKILL) == 0)
        #expect(await eventually { agent.printed()?.state == "not running" })
        let killed = try place().get()
        #expect(killed.pid == nil && killed.lastExit?.contains("signal") == true)
        #expect(agent.launchctl(["bootout", agent.place.target])?.status == 0)
        #expect(agent.launchctl(["bootstrap", agent.place.domain, agent.place.plistPath])?.status == 0)
        let loaded = try place().get()
        #expect(loaded.pid == nil && loaded.runs == 0)
    }

    /// Notes 1 and 2: one real job per `launchd.plist` key this Mac's `print` shows (measured), each loaded from a
    /// scratch plist under the scratch label, is refused by the grammar; the keys it shows nothing of are placed (the
    /// design's table of what can't be bound).
    @Test(.enabled(if: Platform.CodeIdentity.isAvailable, "the Mac's launchd"))
    func everyKeyPrintShowsIsRefusedAndTheUnshownArePlaced() async throws {
        let agent = try ScratchAgent(scratch)
        defer { agent.tearDown() }
        let shown: [(String, Any)] = [("Nice", 5), ("ThrottleInterval", 37), ("ExitTimeOut", 9), ("SoftResourceLimits", ["Core": 1000]),
                                      ("HardResourceLimits", ["Core": 1000]), ("Umask", 0), ("WorkingDirectory", agent.dir), ("StandardInPath", "/dev/null"),
                                      ("StartInterval", 3600), ("StartCalendarInterval", ["Hour": 3]), ("WatchPaths", [agent.dir + "/watched"]),
                                      ("QueueDirectories", [agent.dir + "/queue"]), ("MachServices", [agent.place.label + ".mach": true]),
                                      ("ProcessType", "Standard"), ("AbandonProcessGroup", true), ("EnableTransactions", true), ("LaunchOnlyOnce", true),
                                      ("LowPriorityIO", true), ("SessionCreate", true), ("WaitForDebugger", true), ("UnknownKeyOfTheTest", "x")]
        let unshown: [(String, Any)] = [("AssociatedBundleIdentifiers", ["dev.vibeswitcher.x"]), ("Debug", true), ("Disabled", false),
                                        ("InitGroups", true), ("LimitLoadToSessionType", ["Aqua", "Background"]), ("POSIXSpawnType", "Interactive")]
        func printOf(_ key: String, _ value: Any) throws -> Result<NodeAgent.Printed, NodeAgent.Unplaced> {
            var values = NodeAgent.dictionary(agent.job)
            values[key] = value
            let folder = agent.dir + "/keys-\(key)"
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
            let file = folder + "/\(agent.place.label).plist"
            try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0).write(to: URL(fileURLWithPath: file))
            try #require(agent.launchctl(["bootstrap", agent.place.domain, file])?.status == 0, "\(key): not loaded")
            defer { _ = agent.launchctl(["bootout", agent.place.target]); _ = await_unloaded(agent) }
            agent.printed()?.pid.map { agent.loaded.append($0) }
            let output = agent.launchctl(["print", agent.place.target])?.output ?? ""
            var place = agent.place
            place.plistFolder = folder
            return NodeAgent.placed(Data(output.utf8), job: agent.job, plistPath: MacAgent.canonicalPlistPath(place), uid: getuid())
        }
        for (key, value) in shown {
            if case .success = try printOf(key, value) { Issue.record("\(key): placed though print shows it") }
        }
        for (key, value) in unshown {
            if case .failure(let why) = try printOf(key, value) { Issue.record("\(key): refused (\(why.description)), measured as printing nothing") }
        }
    }

    /// A loaded job of the label from the earlier installer's plist (with `HOME` and `PATH`) at the agent's path:
    /// start and stop refuse it, leave it loaded, and say what to do. Red before: the refusal gave no way forward.
    @Test(.enabled(if: Platform.CodeIdentity.isAvailable, "the Mac's launchd"))
    func aLoadedJobFromTheEarlierInstallerIsToldWhatToDo() async throws {
        let agent = try ScratchAgent(scratch)
        defer { agent.tearDown() }
        var values = NodeAgent.dictionary(agent.job)
        values["EnvironmentVariables"] = agent.job.environment.merging(["HOME": agent.dir + "/home", "PATH": "/usr/bin:/bin:/x/swift/bin"]) { $1 }
        try FileManager.default.createDirectory(atPath: agent.place.plistFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0).write(to: URL(fileURLWithPath: agent.place.plistPath))
        #expect(agent.launchctl(["bootstrap", agent.place.domain, agent.place.plistPath])?.status == 0)
        for (what, result) in [("start", await offPool { agent.agent.start(agent.job, build: agent.build, folder: agent.folder) }),
                               ("stop", await offPool { agent.agent.stop() })] {
            guard case .failure(let why) = result else { Issue.record("\(what) took it"); continue }
            #expect(why.text.contains("launchctl bootout \(agent.place.target)") && why.text.contains("vibeswitcher start"), "\(what): \(why.text)")
        }
        #expect(agent.printed() != nil, "it wasn't left loaded")
    }

    /// The final re-check's note E: a `launchctl bootstrap` that didn't finish (timed out, or ended by a signal) may have
    /// loaded start's job: it is judged, and start's own job booted out, the refusal saying so. Red before: refused with
    /// no look, the job left loaded.
    @Test func aBootstrapThatDidntFinishBootsOutWhatStartMayHaveLoaded() throws {
        for answer in [nil, MacAgent.Ran(status: 137, output: "")] {
            let stand = MacAgentTests.Stand(try scratch.shortFolder("vsme").path)
            let log = MacAgentTests.Recorder()
            let loaded = Locked(false)
            var steps = stand.agent(log: log, printed: { loaded.value ? MacAgentTests.printed(stand.job, place: stand.place, pid: nil) : nil }).steps
            let real = steps.launchctl
            steps.launchctl = { words in
                switch words.first {
                case "bootstrap":
                    log.add(words)
                    loaded.value = true
                    return answer
                case "bootout":
                    log.add(words)
                    loaded.value = false
                    return MacAgent.Ran(status: 0, output: "")
                default: return real(words)
                }
            }
            let started = MacAgent(place: stand.place, steps: steps).start(stand.job, build: stand.row, folder: "/x")
            guard case .failure(let why) = started else { Issue.record("started"); continue }
            #expect(log.bootouts == 1 && !loaded.value, "\(String(describing: answer)): \(log.calls)")
            #expect(why.text.contains("was unloaded"), "\(why.text)")
        }
    }

    // MARK: Notes 6 and 7

    /// Note 6: only no listener at all is "no server"; a listener that fails the server check, or a hello that is
    /// garbage or late, stops nothing. Red before: each was "no server".
    @Test func onlyNoListenerIsNoServer() {
        #expect(MacAgent.serverSeen(.noListener("nothing listens")) == .none("nothing listens"))
        guard case .refused = MacAgent.serverSeen(.notTheServer("pid 9 isn't the node's server")) else { Issue.record("a failed check was no server"); return }
        guard case .refused = MacAgent.serverSeen(.noHello("no hello in 15 s")) else { Issue.record("a bad hello was no server"); return }
    }

    /// Note 7: a bootout that doesn't unload is said as failed, never as "the job was unloaded" (start's kickstart
    /// refused, the job staying loaded). Red before: "the job was unloaded".
    @Test func aBootoutThatFailsIsSaidAsFailed() throws {
        let stand = MacAgentTests.Stand(try scratch.shortFolder("vsb7").path)
        let log = MacAgentTests.Recorder()
        var steps = stand.agent(log: log, printed: { log.calls.contains { $0.first == "bootstrap" } ? MacAgentTests.printed(stand.job, place: stand.place, pid: nil) : nil }).steps
        let real = steps.launchctl
        steps.launchctl = { words in words.first == "kickstart" ? MacAgent.Ran(status: 1, output: "") : real(words) }
        let started = MacAgent(place: stand.place, steps: steps).start(stand.job, build: stand.row, folder: "/x")
        guard case .failure(let why) = started else { Issue.record("started"); return }
        #expect(!why.text.contains("was unloaded") && why.text.contains("couldn't be unloaded"), "\(why.text)")
    }
}
