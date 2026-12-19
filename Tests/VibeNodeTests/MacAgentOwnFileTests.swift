import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// `start` over the node's own agent file from another build, and the start at login (2026-12-06: after a bootout by
/// hand, the newly installed build's `start` refused "the agent's file …/dev.vibeswitcher.node.plist isn't the one
/// start writes for this build … remove it (`rm …`) and run start again", and the node didn't come back after the Mac
/// restarted, its `RunAtLoad` false). The installed build's `start` (the record's first) replaces a file that is
/// exactly another build's job (its label, its program under the same builds folder, nothing else), saying so; an
/// older build's command line is refused and told the installed build's line; a file that isn't the node's own is
/// refused as before. `--at-login` writes `RunAtLoad` true, `--no-at-login` false, a plain start keeps what the file
/// says. A scratch label, plist folder and builds folder, and a stand-in `launchctl`: no launchd, no user's LaunchAgents.
@Suite(.enabled(if: Platform.CodeIdentity.isAvailable, "the Mac's agent"))
struct MacAgentOwnFileTests {
    let scratch = Scratch()

    struct Two {
        let old = NodePins.Build(commit: String(repeating: "1", count: 40), host: Data(repeating: 1, count: 20), server: Data(repeating: 2, count: 20),
                                 cli: Data(repeating: 3, count: 20))
        let new = NodePins.Build(commit: String(repeating: "2", count: 40), host: Data(repeating: 4, count: 20), server: Data(repeating: 5, count: 20),
                                 cli: Data(repeating: 6, count: 20))
        let place: NodeAgent.Place
        let prefix: String

        init(_ dir: String) {
            place = NodeAgent.Place(label: "dev.vibeswitcher.node.test-of", plistFolder: dir + "/la", dataRoot: dir + "/node",
                                    lock: dir + "/node/host.lock", uid: getuid(), launchctl: "/bin/launchctl")
            prefix = dir + "/builds"
            try? FileManager.default.createDirectory(atPath: place.plistFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
            // Each build's programs as plain empty files (never a copy of a binary): what `runsTheProgram` compares by
            // identity, the started job's process "running" its program.
            for build in [old, new] {
                let bin = prefix + "/" + build.commit + "/bin"
                try? FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
                for name in [BuildInfo.host, BuildInfo.server] { FileManager.default.createFile(atPath: bin + "/" + name, contents: Data()) }
            }
        }

        /// A build's job as `NodeAgent.Job.node` makes it, on the scratch label.
        func job(_ build: NodePins.Build, atLogin: Bool = false) -> NodeAgent.Job {
            NodeAgent.Job(label: place.label, programArguments: NodeUnit.execStart(prefix: prefix, commit: build.commit),
                          environment: ["SWIFT_BACKTRACE": "enable=no"], standardErrorPath: place.log, atLogin: atLogin)
        }

        func write(_ job: NodeAgent.Job) throws { try NodeAgent.plist(job).get().write(to: URL(fileURLWithPath: place.plistPath)) }
        func write(_ data: Data) throws { try data.write(to: URL(fileURLWithPath: place.plistPath)) }
        var onDisk: Data? { try? Data(contentsOf: URL(fileURLWithPath: place.plistPath)) }
        func dictionary() -> [String: Any]? {
            onDisk.flatMap { (try? PropertyListSerialization.propertyList(from: $0, options: [], format: nil)) as? [String: Any] }
        }

        /// The agent for the record `installed` first; launchd's job `running` (nil: none until `bootstrap`, then the
        /// started job's, running as pid 4242).
        func agent(_ log: MacAgentTests.Recorder, installed: NodePins.Build, starting: NodeAgent.Job, running: NodeAgent.Job? = nil) -> MacAgent {
            let (old, new) = (old, new)
            let place = place
            let builds = installed == new ? [new, old] : [old, new]
            let jobs = [old.commit: job(old), new.commit: job(new)]
            var steps = MacAgent.Steps(launchctl: { words in
                                           log.add(words)
                                           if words.first == "print" {
                                               if let running { return MacAgent.Ran(status: 0, output: MacAgentTests.printed(running, place: place, pid: 4242)) }
                                               if log.calls.contains(where: { $0.first == "bootstrap" }) {
                                                   return MacAgent.Ran(status: 0, output: MacAgentTests.printed(starting, place: place, pid: 4242))
                                               }
                                               return MacAgent.Ran(status: 113, output: "")
                                           }
                                           return MacAgent.Ran(status: words.first == "getenv" ? 1 : 0, output: "")
                                       },
                                       pins: { .success(NodePins(uid: getuid(), builds: builds)) },
                                       cdhashOf: { path in
                                           let row = path.contains("/" + new.commit + "/") ? new : old
                                           return path.hasSuffix(BuildInfo.host) ? row.host : row.server
                                       },
                                       see: { _, pid, _ in .host(MacAgent.Host(commit: (running ?? starting).programArguments[0].contains(new.commit) ? new.commit : old.commit,
                                                                                pid: pid, startedAt: nil)) },
                                       say: { log.say($0) }, confirm: { log.say($0); return .failure(StartRefusal("not typed")) },
                                       serverStop: { _ in .none("no server answers") },
                                       children: { _ in [] }, alive: { _ in false }, lockFree: { _ in true }, patience: 2,
                                       arguments: { _ in (running ?? starting).programArguments },
                                       job: { build in jobs[build.commit].map { var job = $0; job.atLogin = starting.atLogin; return job } })
            steps.executable = { _ in (running ?? starting).programArguments[0] }
            return MacAgent(place: place, steps: steps)
        }

        func start(_ log: MacAgentTests.Recorder, installed: NodePins.Build, build: NodePins.Build, atLogin: Bool = false,
                   running: NodeAgent.Job? = nil) -> Result<String, StartRefusal> {
            let job = job(build, atLogin: atLogin)
            return agent(log, installed: installed, starting: job, running: running).start(job, build: build, folder: prefix + "/" + build.commit)
        }
    }

    /// The installed build's start over the older build's own file: replaced, said, loaded and started. Red before: the
    /// refusal "isn't the one start writes for this build … remove it".
    @Test func theInstalledBuildsStartReplacesAnOlderBuildsOwnFile() throws {
        let two = Two(try scratch.shortFolder("vsoa").path)
        try two.write(two.job(two.old))
        let log = MacAgentTests.Recorder()
        let started = two.start(log, installed: two.new, build: two.new)
        #expect((try? started.get())?.contains("the node runs") == true, "\(started) \(log.lines)")
        #expect(two.onDisk == (try NodeAgent.plist(two.job(two.new)).get()), "the file isn't the new build's job")
        #expect(log.lines.contains { $0.contains("the node's own for build \(two.old.commit): replaced by this build's") }, "\(log.lines)")
        #expect(log.calls.contains { $0.first == "bootstrap" })
    }

    /// An older build's command line over the installed build's file is refused, the file left, and the installed
    /// build's own line named; a file that isn't recognisably the node's own (a key added, another program, another
    /// builds folder) is refused as before, by any build's start, and left as it is.
    @Test func anOlderCommandLineOrAForeignFileIsRefusedAndLeft() throws {
        let two = Two(try scratch.shortFolder("vsob").path)
        try two.write(two.job(two.new))
        let before = two.onDisk
        let log = MacAgentTests.Recorder()
        guard case .failure(let older) = two.start(log, installed: two.new, build: two.old) else { Issue.record("an older build's start replaced the file"); return }
        #expect(older.exitCode == 77 && older.text.contains("isn't the one start writes for this build")
                && older.text.contains("`" + two.prefix + "/" + two.new.commit + "/bin/vibeswitcher start`"), "\(older.text)")
        #expect(two.onDisk == before && !log.calls.contains { $0.first == "bootstrap" })

        var keyAdded = try #require(two.dictionary())
        keyAdded["WatchPaths"] = [two.prefix]
        var elsewhere = two.job(two.old)
        elsewhere.programArguments = elsewhere.programArguments.map { $0.replacingOccurrences(of: two.prefix, with: "/opt/other/builds") }
        var otherProgram = two.job(two.old)
        otherProgram.programArguments[0] = "/bin/sh"
        let foreign: [Data] = [try PropertyListSerialization.data(fromPropertyList: keyAdded, format: .xml, options: 0),
                               try NodeAgent.plist(elsewhere).get(), try NodeAgent.plist(otherProgram).get()]
        for data in foreign {
            try two.write(data)
            let refusedLog = MacAgentTests.Recorder()
            guard case .failure(let why) = two.start(refusedLog, installed: two.new, build: two.new) else {
                Issue.record("a foreign file was replaced: \(String(decoding: data, as: UTF8.self))"); continue
            }
            #expect(why.exitCode == 77 && why.text.contains("isn't the one start writes for this build") && why.text.contains("remove it"), "\(why.text)")
            #expect(two.onDisk == data && !refusedLog.calls.contains { $0.first == "bootstrap" })
        }
    }

    /// The at-login setting: off by default (no file: a first start writes `RunAtLoad` false); `--at-login` writes it true
    /// and a plain start keeps it; `--no-at-login` writes it false again. On a running node the file is rewritten for the
    /// next login and the job left loaded.
    @Test func atLoginIsOffByDefaultOnWritesRunAtLoadOffClearsIt() throws {
        let two = Two(try scratch.shortFolder("vsoc").path)
        #expect(!MacAgent.atLogin(plistAt: two.place.plistPath, label: two.place.label))
        let first = MacAgentTests.Recorder()
        _ = try two.start(first, installed: two.new, build: two.new).get()
        #expect(two.dictionary()?["RunAtLoad"] as? Bool == false)
        #expect(!MacAgent.atLogin(plistAt: two.place.plistPath, label: two.place.label))

        // On, while it runs: the file says so, nothing is unloaded.
        let on = MacAgentTests.Recorder()
        let said = try two.start(on, installed: two.new, build: two.new, atLogin: true, running: two.job(two.new)).get()
        #expect(said.contains("from the next login it starts at login"), "\(said)")
        #expect(two.dictionary()?["RunAtLoad"] as? Bool == true && MacAgent.atLogin(plistAt: two.place.plistPath, label: two.place.label))
        #expect(on.bootouts == 0 && !on.calls.contains { $0.first == "bootstrap" })
        #expect(two.onDisk == (try NodeAgent.plist(two.job(two.new, atLogin: true)).get()))
        // launchd still holds the job as loaded (RunAtLoad false) under the rewritten file: still the node's, for start,
        // status and stop alike (the blind check's finding 1: judged another's, every command refused it).
        let judged = MacAgentTests.Recorder()
        let flippedAgent = two.agent(judged, installed: two.new, starting: two.job(two.new, atLogin: true), running: two.job(two.new))
        #expect((try? flippedAgent.start(two.job(two.new, atLogin: true), build: two.new, folder: two.prefix + "/" + two.new.commit).get())?
            .contains("the node runs already") == true)
        #expect((try? flippedAgent.status().get()) != nil, "\(flippedAgent.status())")
        #expect((try? flippedAgent.runningHost().get())?.pid == 4242, "\(flippedAgent.runningHost())")
        #expect(judged.bootouts == 0)

        // Stopped, then a start with the setting on (as a plain start reads it): loaded, no kickstart (launchd runs it).
        let again = MacAgentTests.Recorder()
        _ = try two.start(again, installed: two.new, build: two.new, atLogin: MacAgent.atLogin(plistAt: two.place.plistPath, label: two.place.label)).get()
        #expect(again.calls.contains { $0.first == "bootstrap" } && !again.calls.contains { $0.first == "kickstart" }, "\(again.calls)")
        #expect(two.dictionary()?["RunAtLoad"] as? Bool == true)

        // Off: written false (the key kept, as every build's check reads it).
        let off = MacAgentTests.Recorder()
        _ = try two.start(off, installed: two.new, build: two.new, atLogin: false, running: two.job(two.new, atLogin: true)).get()
        #expect(two.dictionary()?["RunAtLoad"] as? Bool == false && !MacAgent.atLogin(plistAt: two.place.plistPath, label: two.place.label))
    }

    /// `--at-login` and `--no-at-login` parse, each alone; both together aren't the usage.
    @Test func theAtLoginFlagsParse() {
        #expect(StartArguments.parse(["--at-login"])?.atLogin == true)
        #expect(StartArguments.parse(["--no-at-login"])?.notAtLogin == true)
        #expect(StartArguments.parse(["--at-login", "--no-at-login"]) == nil)
        #expect(StartArguments.parse([]).map { !$0.atLogin && !$0.notAtLogin } == true)
    }
}
