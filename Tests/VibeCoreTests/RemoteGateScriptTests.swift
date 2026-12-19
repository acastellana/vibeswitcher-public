import Foundation
import Testing

/// scripts/remote/remote-gate (the far end of every remote action, open mode), scripts/remote/remote-job (one job's run
/// in a warm lane) and scripts/remote/push-gate (puts the two on a machine): CONTRACT-remote-worker-1, the open far end
/// of docs/process/v2-remote-workers.md. Everything runs here, as the test's own user: `remote-gate open --by test …`
/// run directly with a scratch HOME (its ~/.vibeswitcher/remote is the gate's whole state), scratch copies of the
/// scripts, a scratch repository, and a fake `claude` first on PATH (it says its environment, makes one commit and
/// writes VSW_REPORT; the brief's words pick a variant: no report, 70 KiB, another shape, blocked on the fifo this test
/// owns, with a child). push-gate's ssh is a stand-in running the command in another scratch HOME. No machine, account
/// or address outside the scratch folder. Every wait is on its event: the job's answer to `status`, the fake's pid
/// files, the fifo the blocked fake reads.
struct RemoteGateScriptTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let scratch = Scratch()

    // MARK: - 1. The verb table

    /// `remote-gate verbs` is the table, every verb in it has its handler, and anything else is refused before the gate
    /// touches a job, a cache or a lane: an unknown verb (a shell, scp, git's transports), extra or missing arguments, a
    /// bad job id (a path), a bad `--by`, a newline, strict mode.
    @Test func theVerbTableIsTheWholeSurface() async throws {
        let rig = try GateRig(scratch)
        let table = try await rig.call(["verbs"], open: false)
        #expect(table.status == 0, "\(table.err)")
        let names = table.text.split(separator: "\n").map { String($0.split(separator: " ")[0]) }
        #expect(names == GateRig.verbs, "\(table.text)")
        let script = try String(contentsOf: Self.repo.appendingPathComponent("scripts/remote/remote-gate"), encoding: .utf8)
        for name in names { #expect(script.contains("\nverb_\(name)() {"), "no handler for \(name)") }

        // A job already there, so "unchanged" covers a folder with something in it.
        try await rig.put("kept")
        let before = rig.stateListing()
        let long = String(repeating: "a", count: 65)
        let refused: [[String]] = [
            [], ["strict", "--by", "test", "free"], ["open", "free"], ["open", "--by"], ["open", "--by", "", "free"],
            ["open", "--by", "a b", "free"], ["open", "--by", "a\nb", "free"], ["open", "--by", "a;b", "free"],
            ["open", "--by", String(repeating: "w", count: 121), "free"], ["open", "--by", "test"], ["-c", "id"],
            ["open", "--by", "test", "--", "free"], ["open", "--by", "test", "verbs"],
        ]
        let verbs: [[String]] = [
            ["bash"], ["sh", "-c", "id"], ["scp", "-t", "."], ["sftp"], ["git-upload-pack", "x"], ["git-receive-pack", "x"],
            ["rsync", "--server", "."], ["merge", "kept"], ["push", "kept"], ["shell"], ["FREE"], ["free", "extra"],
            ["have", "x"], ["list", "x"], ["put"], ["put", "../x"], ["put", "/etc/passwd"], ["put", "Job"], ["put", "-x"],
            ["put", ".x"], ["put", "a/b"], ["put", long], ["put", "job_1"], ["status", "kept\nx"], ["status", "kept;id"],
            ["status", "$(id)"], ["status", "kept", "x"], ["get", "kept"], ["get", "kept", "other"], ["get", "kept", "bundle", "x"],
            ["get", "../x", "bundle"], ["run", "kept", "now"], ["stop"], ["forget"], ["brief"],
        ]
        for arguments in refused + verbs.map({ ["open", "--by", "test"] + $0 }) {
            let answer = try await rig.call(arguments, open: false)
            let shown = String(reflecting: arguments)
            #expect(answer.status == 2, "\(shown): \(answer.status) \(answer.err)")
            let lines = answer.err.split(separator: "\n").filter { !$0.isEmpty }
            #expect(lines.count == 1 && lines[0].hasPrefix("remote-gate: refused:"), "\(shown): \(answer.err)")
            #expect(answer.out.isEmpty, "\(shown) answered on stdout")
            #expect(rig.stateListing() == before, "\(shown) changed the state folder")
        }
    }

    // MARK: - 2. free and have

    /// `free` says the machine's room, every key once; `agent` is ready when the config's agent (or claude on PATH)
    /// answers `--version`, missing when there is none.
    @Test func freeAnswersTheMachinesRoom() async throws {
        let rig = try GateRig(scratch)
        let keys = ["cores", "load1", "load5", "mem_avail_mb", "disk_free_mb", "jobs_running", "jobs_cap", "heavy_slots", "agent",
                    "system", "interop", "fence", "gate_version"]
        let answer = try await rig.call(["free"])
        #expect(answer.status == 0, "\(answer.err)")
        let lines = answer.text.split(separator: "\n").map(String.init)
        #expect(lines.map { String($0.split(separator: "=")[0]) } == keys, "\(answer.text)")
        let values = rig.keyValues(answer.text)
        for key in ["cores", "mem_avail_mb", "disk_free_mb", "jobs_running", "jobs_cap", "heavy_slots"] {
            #expect(Int(values[key] ?? "") != nil, "\(key): \(answer.text)")
        }
        #expect(Int(values["cores"] ?? "") ?? 0 > 0)
        #expect(Double(values["load1"] ?? "") != nil && Double(values["load5"] ?? "") != nil, "\(answer.text)")
        #expect(values["jobs_running"] == "0" && values["jobs_cap"] == "2" && values["heavy_slots"] == "1", "\(answer.text)")
        #expect(values["agent"] == "ready" && values["fence"] == "n/a", "\(answer.text)")
        #if os(Linux)
        #expect(values["system"] == "linux")
        #else
        #expect(values["system"] == "macos" && values["interop"] == "none")
        #endif
        #expect(values["gate_version"]?.range(of: "^[0-9a-f]{12}$", options: .regularExpression) != nil, "\(answer.text)")
        // The config's numbers.
        try rig.config("jobs_cap=3\nheavy_slots=2\n")
        let configured = rig.keyValues(try await rig.call(["free"]).text)
        #expect(configured["jobs_cap"] == "3" && configured["heavy_slots"] == "2", "\(configured)")
        // No claude on PATH, none in the config: missing. The config's path (as push-gate writes it): ready again.
        let bare = rig.keyValues(try await rig.call(["free"], path: GateRig.systemPath).text)
        #expect(bare["agent"] == "missing", "\(bare)")
        try rig.config("agent=\(rig.claude.path)\n")
        let named = rig.keyValues(try await rig.call(["free"], path: GateRig.systemPath).text)
        #expect(named["agent"] == "ready", "\(named)")
        try rig.config("agent=\(rig.root.path)/nothing-here/claude\n")
        #expect(rig.keyValues(try await rig.call(["free"]).text)["agent"] == "missing")
    }

    /// `have` answers the shas the repository cache holds as commits, of up to 2,000 on stdin; so a bundle can carry only
    /// what's missing, and such a thin bundle is taken.
    @Test func haveNamesOnlyItsCommits() async throws {
        let rig = try GateRig(scratch)
        let asked = [rig.rootCommit, rig.base, rig.tip, rig.treeOfTip, rig.unrelated, "not-a-sha", String(repeating: "0", count: 40)]
        let none = try await rig.call(["have"], stdin: Data(asked.joined(separator: "\n").utf8))
        #expect(none.status == 0 && none.text.isEmpty, "\(none.text) \(none.err)")
        try await rig.put("job-1")
        let some = try await rig.call(["have"], stdin: Data(asked.joined(separator: "\n").utf8))
        #expect(some.status == 0, "\(some.err)")
        #expect(some.text == [rig.rootCommit, rig.base, rig.tip].sorted().joined(separator: "\n") + "\n", "\(some.text)")
        let many = try await rig.call(["have"], stdin: Data(Array(repeating: rig.tip, count: 2001).joined(separator: "\n").utf8))
        #expect(many.status == 2 && many.err.hasPrefix("remote-gate: refused:"), "\(many.err)")
        // A thin bundle, the tip past the base the gate said it has.
        let thin = rig.root.appendingPathComponent("thin.bundle")
        try rig.git(["bundle", "create", "-q", thin.path, "main", "^\(rig.base)"], in: rig.source)
        let put = try await rig.call(["put", "job-2"], stdin: try Data(contentsOf: thin))
        #expect(put.status == 0 && put.text.contains(rig.tip), "\(put.err)")
    }

    // MARK: - 3. A whole job

    /// put, brief, run; `status` says done; the result bundle fetches into another clone, descends from the base and
    /// holds the fake's commit on the tip; the report is the fake's, byte for byte; the agent ran in its lane on `work`
    /// with the environment and the command line the contract gives it.
    @Test func aJobGoesFromBundleToBundleAndReport() async throws {
        let rig = try GateRig(scratch)
        try await rig.put("job-1")
        let briefed = try await rig.call(["brief", "job-1"], stdin: rig.brief(text: "make one commit"))
        #expect(briefed.status == 0, "\(briefed.err)")
        let ran = try await rig.call(["run", "job-1"])
        #expect(ran.status == 0, "\(ran.err)")
        let status = try await rig.waitForState("job-1", in: ["done"])
        #expect(status["state"] == "done" && status["exit"] == "0" && status["lane"] == "1", "\(status)")
        #expect(Int(status["started"] ?? "") != nil && Int(status["elapsed_s"] ?? "") != nil, "\(status)")
        #expect(status["log"]?.contains("agent: committed") == true, "\(status)")

        let bundle = try await rig.call(["get", "job-1", "bundle"])
        #expect(bundle.status == 0 && !bundle.out.isEmpty, "\(bundle.err)")
        let file = rig.root.appendingPathComponent("result.bundle")
        try bundle.out.write(to: file)
        let home = try rig.cloneOfSource("lead")
        try rig.git(["fetch", "-q", file.path, "refs/heads/work:refs/heads/result"], in: home)
        #expect(try rig.git(["merge-base", "--is-ancestor", rig.base, "result"], in: home, allowed: [0, 1]).status == 0)
        #expect(try rig.git(["rev-parse", "result~1"], in: home).out == rig.tip)
        #expect(try rig.git(["log", "-1", "--format=%s", "result"], in: home).out == "the fake agent's commit")

        let report = try await rig.call(["get", "job-1", "report"])
        #expect(report.status == 0 && report.text == GateRig.agentReport, "\(report.text)")

        let log = try await rig.call(["get", "job-1", "log"])
        #expect(log.status == 0, "\(log.err)")
        let lane = "\(rig.remote.path)/lanes/\(rig.rootCommit)/1"
        // Under `nice -n 5`: 5 more than this test's own niceness (a loaded run may be niced already), 19 at most.
        let pid = getpid(), folder = rig.root
        let own = try await offPool { try GateRig.run("/bin/ps", ["-o", "nice=", "-p", "\(pid)"], environment: ["PATH": "/usr/bin:/bin"], stdin: nil, in: folder) }
        let nice = min(19, (Int(String(decoding: own.out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0) + 5)
        #expect(log.text.contains("agent: env HOME=\(rig.home.path) VSW_REPORT=\(rig.remote.path)/jobs/job-1/agent-report.json heavy=1 pwd=\(lane) nice=\(nice) branch=work end"),
                "\(log.text)")
        #expect(log.text.contains("agent: args [-p] [--output-format] [stream-json] [--verbose] [--dangerously-skip-permissions] [--model] [fake-model] [--effort] [low] [--disallowedTools] [Bash(git push:*)]\n"),
                "\(log.text)")
        #expect(log.text.contains("agent: brief make one commit\n"), "\(log.text)")
        // Ran once: a second run is refused. list names it; forget removes it and its ref.
        let again = try await rig.call(["run", "job-1"])
        #expect(again.status == 2 && again.err.contains("already ran"), "\(again.err)")
        let list = try await rig.call(["list"])
        #expect(list.status == 0 && list.text.hasPrefix("job-1 done "), "\(list.text)")
        #expect(try await rig.call(["forget", "job-1"]).status == 0)
        #expect(!FileManager.default.fileExists(atPath: rig.remote.appendingPathComponent("jobs/job-1").path))
        #expect(try await rig.call(["list"]).text.isEmpty)
        let cache = rig.remote.appendingPathComponent("repos/\(rig.rootCommit).git")
        #expect(try rig.git(["for-each-ref", "refs/jobs"], in: cache).out.isEmpty)
    }

    // MARK: - 4. The warm lane

    /// The second job runs in the lane the first left: what the first put in .build is there for it; anything else the
    /// first left (an untracked file, its commit's file) is gone.
    @Test func aSecondJobReusesTheLanesBuild() async throws {
        let rig = try GateRig(scratch)
        try await rig.prepare("job-1", text: "build")
        #expect(try await rig.call(["run", "job-1"]).status == 0)
        let first = try await rig.waitForState("job-1", in: ["done"])
        #expect(first["log"]?.contains("agent: seen build=none leftover=gone change=gone") == true, "\(first)")
        try await rig.prepare("job-2", text: "make one commit")
        #expect(try await rig.call(["run", "job-2"]).status == 0)
        let second = try await rig.waitForState("job-2", in: ["done"])
        #expect(first["lane"] == "1" && second["lane"] == "1", "\(first) \(second)")
        #expect(second["log"]?.contains("agent: seen build=kept leftover=gone change=gone") == true, "\(second)")
    }

    // MARK: - 5. Bundles and briefs that don't fit; the jobs cap

    /// A bundle that isn't one, is empty, is over the cap, has two heads, or needs commits this machine doesn't have:
    /// refused, and no job folder is left.
    @Test func aBadBundleIsRefused() async throws {
        let rig = try GateRig(scratch)
        try rig.git(["branch", "other", "main~1"], in: rig.source)
        let twoHeads = rig.root.appendingPathComponent("two.bundle")
        try rig.git(["bundle", "create", "-q", twoHeads.path, "main", "other"], in: rig.source)
        let thin = rig.root.appendingPathComponent("thin.bundle")
        try rig.git(["bundle", "create", "-q", thin.path, "main", "^\(rig.base)"], in: rig.source)
        var damaged = try Data(contentsOf: rig.sourceBundle)
        damaged.removeLast(40)
        try rig.config("bundle_max_mb=1\n")
        let cases: [(String, Data, String)] = [
            ("empty", Data(), "no bundle"),
            ("junk", Data("not a bundle\n".utf8), "not a git bundle"),
            ("oversize", Data(repeating: 0x61, count: 1_048_577), "over the cap"),
            ("two heads", try Data(contentsOf: twoHeads), "more than one head"),
            ("thin", try Data(contentsOf: thin), "doesn't have"),
            ("damaged", damaged, "bundle"),
        ]
        for (name, data, words) in cases {
            let answer = try await rig.call(["put", "job-1"], stdin: data)
            #expect(answer.status == 2 && answer.err.hasPrefix("remote-gate: refused:") && answer.err.contains(words), "\(name): \(answer.err)")
            #expect(!FileManager.default.fileExists(atPath: rig.remote.appendingPathComponent("jobs/job-1").path), "\(name) left its folder")
        }
        // A job takes one bundle.
        try await rig.put("job-1")
        let twice = try await rig.call(["put", "job-1"], stdin: try Data(contentsOf: rig.sourceBundle))
        #expect(twice.status == 2 && twice.err.contains("there already"), "\(twice.err)")
    }

    /// Six first puts of one project at once (a lead dispatching jobs to a machine that has none of it yet): each job's
    /// ref ends up in the one cache, none in a repository nested inside it.
    @Test func firstPutsAtOnceShareOneCache() async throws {
        let rig = try GateRig(scratch)
        let bundle = try Data(contentsOf: rig.sourceBundle)
        let jobs = (1...6).map { "job-\($0)" }
        let answers = try await withThrowingTaskGroup(of: (String, GateRig.Answer).self) { group in
            for job in jobs { group.addTask { (job, try await rig.call(["put", job], stdin: bundle)) } }
            var all: [(String, GateRig.Answer)] = []
            for try await answer in group { all.append(answer) }
            return all
        }
        for (job, answer) in answers { #expect(answer.status == 0, "\(job): \(answer.err)") }
        let cache = rig.remote.appendingPathComponent("repos/\(rig.rootCommit).git")
        let refs = try rig.git(["for-each-ref", "--format=%(refname)", "refs/jobs"], in: cache).out.split(separator: "\n").map(String.init)
        #expect(refs.sorted() == jobs.map { "refs/jobs/\($0)" }, "\(refs)")
        let nested = try FileManager.default.contentsOfDirectory(atPath: cache.path).filter { $0.hasSuffix(".git") }
        #expect(nested.isEmpty, "\(nested)")
    }

    /// A brief whose tip isn't the bundle's head, whose base isn't an ancestor or isn't here, with a key too many or too
    /// few, a field of the wrong shape, not JSON, or over 64 KiB: refused, and the job can still take a good one, once.
    @Test func aBriefThatDoesntMatchItsBundleIsRefused() async throws {
        let rig = try GateRig(scratch)
        let none = try await rig.call(["brief", "job-1"], stdin: rig.brief())
        #expect(none.status == 2 && none.err.contains("no bundle"), "\(none.err)")
        try await rig.put("job-1")
        let cases: [(String, Data, String)] = [
            ("tip not the head", try rig.brief(tip: rig.base), "isn't the bundle's head"),
            ("base not here", try rig.brief(base: rig.unrelated), "isn't a commit here"),
            ("a key too many", try rig.brief(extra: ["shell": "id"]), "keys it does not take: shell"),
            ("a key too few", try rig.brief(dropping: "base"), "keys it lacks: base"),
            ("budget 0", try rig.brief(budget: 0), "budget_s"),
            ("budget as text", try rig.brief(budgetText: "60"), "budget_s"),
            ("an effort it doesn't take", try rig.brief(effort: "huge"), "effort"),
            ("a model with a space", try rig.brief(model: "fake model"), "model"),
            ("a slug with a slash", try rig.brief(slug: "../x"), "slug"),
            ("not JSON", Data("{not json".utf8), "not JSON"),
            ("an array", Data("[1, 2]".utf8), "not a JSON object"),
            ("over 64 KiB", try rig.brief(text: String(repeating: "x", count: 65_536)), "over 65536 bytes"),
        ]
        for (name, data, words) in cases {
            let answer = try await rig.call(["brief", "job-1"], stdin: data)
            #expect(answer.status == 2 && answer.err.hasPrefix("remote-gate: refused:") && answer.err.contains(words), "\(name): \(answer.err)")
        }
        // The base must precede the tip: a bundle whose head is the base, briefed with the tip as its base.
        let older = rig.root.appendingPathComponent("older.bundle")
        try rig.git(["tag", "older", "main~1"], in: rig.source)
        try rig.git(["bundle", "create", "-q", older.path, "older"], in: rig.source)
        #expect(try await rig.call(["put", "job-2"], stdin: try Data(contentsOf: older)).status == 0)
        let backwards = try await rig.call(["brief", "job-2"], stdin: rig.brief(base: rig.tip, tip: rig.base))
        #expect(backwards.status == 2 && backwards.err.contains("isn't an ancestor"), "\(backwards.err)")
        // Nothing run without a brief; then a good brief, once.
        let early = try await rig.call(["run", "job-1"])
        #expect(early.status == 2 && early.err.contains("no brief"), "\(early.err)")
        let good = try await rig.call(["brief", "job-1"], stdin: rig.brief())
        #expect(good.status == 0, "\(good.err)")
        let second = try await rig.call(["brief", "job-1"], stdin: rig.brief())
        #expect(second.status == 2 && second.err.contains("has a brief already"), "\(second.err)")
    }

    /// With one lane, a second job waits as queued while the first holds it, and runs once the first ends.
    @Test func theJobsCapHolds() async throws {
        let rig = try GateRig(scratch)
        try rig.config("jobs_cap=1\n")
        try await rig.prepare("job-1", text: "block")
        try await rig.prepare("job-2", text: "make one commit")
        #expect(try await rig.call(["run", "job-1"]).status == 0)
        _ = try await rig.waitForState("job-1", in: ["running"])
        #expect(await eventually { rig.pid("agent-job-1") != nil })
        #expect(try await rig.call(["run", "job-2"]).status == 0)
        var waiting: [String: String] = [:]
        #expect(await eventuallyAsync {
            waiting = (try? await rig.status("job-2")) ?? [:]
            return waiting["log"]?.contains("remote-job: waiting for a lane (1 of 1 taken)") == true
        }, "\(waiting)")
        #expect(waiting["state"] == "queued", "\(waiting)")
        #expect(rig.keyValues(try await rig.call(["free"]).text)["jobs_running"] == "1")
        // The first ends: the second takes its lane.
        #expect(await eventually { rig.release() })
        _ = try await rig.waitForState("job-1", in: ["done"])
        let second = try await rig.waitForState("job-2", in: ["done"])
        #expect(second["lane"] == "1", "\(second)")
    }

    /// What the gate's caller handed it beyond stdin, stdout and stderr (ssh's descriptors, the test process's own) stays
    /// out of the job it detaches: `run` returns, and the job (here blocked on the fifo, for as long as the test says) holds
    /// none of them, so nothing the caller waits on (a channel's end, a pipe's EOF) waits on the job.
    @Test func aRunLeavesTheJobHoldingNothingTheCallerGaveIt() async throws {
        let rig = try GateRig(scratch)
        try await rig.prepare("job-1", text: "block")
        let marker = rig.root.appendingPathComponent("inherited.fifo")
        try #require(mkfifo(marker.path, 0o600) == 0, "mkfifo: \(errno)")
        // The reader first (a writer's open waits for one), without blocking; the writer is the descriptor 7 the gate is given.
        let reader = open(marker.path, O_RDONLY | O_NONBLOCK)
        try #require(reader >= 0)
        defer { close(reader) }
        let gate = rig.gateBin.appendingPathComponent("remote-gate").path
        let environment = ["HOME": rig.home.path, "PATH": "\(rig.agentBin.path):\(GateRig.systemPath)", "USER": NSUserName(),
                           "LOGNAME": NSUserName(), "SHELL": "/bin/bash"]
        let run = try await offPool {
            try GateRig.run("/bin/bash", ["-c", "exec 7> \"$1\"; shift; exec \"$@\"", "gate", marker.path, gate, "open", "--by", "test", "run", "job-1"],
                            environment: environment, stdin: nil, in: rig.root)
        }
        #expect(run.status == 0, "\(String(decoding: run.err, as: UTF8.self))")
        _ = try await rig.waitForState("job-1", in: ["running"])
        #expect(await eventually { rig.pid("agent-job-1") != nil })
        // The gate is gone and the job is running: a descriptor of the job's on the fifo would keep it from ending.
        var byte: UInt8 = 0
        #expect(read(reader, &byte, 1) == 0, "the job holds the descriptor the gate was given (read: \(errno))")
        #expect(await eventually { rig.release() })
        _ = try await rig.waitForState("job-1", in: ["done"])
    }

    // MARK: - 6. stop, the budget

    @Test func stopEndsTheJobAndEveryChild() async throws {
        let rig = try GateRig(scratch)
        try await rig.prepare("job-1", text: "block child")
        let early = try await rig.call(["stop", "job-1"])
        #expect(early.status == 2 && early.err.contains("hasn't run"), "\(early.err)")
        #expect(try await rig.call(["run", "job-1"]).status == 0)
        _ = try await rig.waitForState("job-1", in: ["running"])
        // The agent and its child are both there, blocked on the fifo.
        #expect(await eventually { rig.pid("agent-job-1") != nil && rig.pid("child-job-1") != nil })
        let agent = try #require(rig.pid("agent-job-1")), child = try #require(rig.pid("child-job-1"))
        #expect(rig.markedProcesses().count >= 3, "\(rig.markedProcesses())")
        // Running: forget refuses it.
        let busy = try await rig.call(["forget", "job-1"])
        #expect(busy.status == 2 && busy.err.contains("stop it first"), "\(busy.err)")
        let stopped = try await rig.call(["stop", "job-1"])
        #expect(stopped.status == 0, "\(stopped.err)")
        #expect(try await rig.status("job-1")["state"] == "stopped")
        // Gone: the job script, the agent and its child.
        #expect(await eventually { kill(agent, 0) != 0 && kill(child, 0) != 0 && rig.markedProcesses().isEmpty },
                "\(rig.markedProcesses())")
        // Stopped is the end: stopping it again changes nothing, and forget takes it.
        #expect(try await rig.call(["stop", "job-1"]).status == 0)
        #expect(try await rig.status("job-1")["state"] == "stopped")
        #expect(try await rig.call(["forget", "job-1"]).status == 0)
    }

    @Test func theBudgetEndsAJob() async throws {
        let rig = try GateRig(scratch)
        try await rig.prepare("job-1", text: "block child", budget: 2)
        #expect(try await rig.call(["run", "job-1"]).status == 0)
        let status = try await rig.waitForState("job-1", in: ["over_budget"])
        #expect(status["log"]?.contains("the budget of 2 s is spent") == true, "\(status)")
        let agent = try #require(rig.pid("agent-job-1")), child = try #require(rig.pid("child-job-1"))
        #expect(await eventually { kill(agent, 0) != 0 && kill(child, 0) != 0 && rig.markedProcesses().isEmpty },
                "\(rig.markedProcesses())")
        // The commit the agent made before it blocked comes back, with the report the job writes for none.
        let bundle = try await rig.call(["get", "job-1", "bundle"])
        #expect(bundle.status == 0 && !bundle.out.isEmpty, "\(bundle.err)")
        let report = try await rig.call(["get", "job-1", "report"])
        #expect(report.status == 0 && report.text == GateRig.noReport, "\(report.text)")
    }

    // MARK: - 7. The report, a lost job

    @Test func aJobWithoutAReportSaysBlocked() async throws {
        let rig = try GateRig(scratch)
        try await rig.prepare("job-1", text: "noreport")
        #expect(try await rig.call(["run", "job-1"]).status == 0)
        _ = try await rig.waitForState("job-1", in: ["done"])
        let report = try await rig.call(["get", "job-1", "report"])
        #expect(report.status == 0 && report.text == GateRig.noReport, "\(report.text)")
    }

    /// A report over 64 KiB, or JSON of another shape, is replaced by the job's own.
    @Test func anOversizeReportIsReplaced() async throws {
        let rig = try GateRig(scratch)
        try await rig.prepare("job-1", text: "bigreport")
        #expect(try await rig.call(["run", "job-1"]).status == 0)
        _ = try await rig.waitForState("job-1", in: ["done"])
        let report = try await rig.call(["get", "job-1", "report"])
        #expect(report.status == 0 && report.text == GateRig.noReport, "\(report.text)")
        try await rig.prepare("job-2", text: "badreport")
        #expect(try await rig.call(["run", "job-2"]).status == 0)
        _ = try await rig.waitForState("job-2", in: ["done"])
        #expect(try await rig.call(["get", "job-2", "report"]).text == GateRig.noReport)
    }

    @Test func aJobWhoseProcessIsGoneIsLost() async throws {
        let rig = try GateRig(scratch)
        try await rig.prepare("job-1", text: "noreport")
        // A pid that was there and is gone: a child of this test, ended and reaped.
        let gone = try await rig.endedPid()
        let folder = rig.remote.appendingPathComponent("jobs/job-1")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("ran"), withIntermediateDirectories: true)
        try "state=running\npid=\(gone)\npidstart=Thu Jan  1 00:00:00 1970\nagent=\(gone)\nstarted=1700000000\nmark=0123456789abcdef0123456789abcdef\n"
            .write(to: folder.appendingPathComponent("state"), atomically: true, encoding: .utf8)
        let status = try await rig.status("job-1")
        #expect(status["state"] == "lost", "\(status)")
        // A lost job isn't running: it doesn't count, and forget takes it.
        #expect(rig.keyValues(try await rig.call(["free"]).text)["jobs_running"] == "0")
        #expect(try await rig.call(["forget", "job-1"]).status == 0)
    }

    // MARK: - 8. The log, root

    /// Every call is a line of ~/.vibeswitcher/remote/log: time, who, verb, job, outcome; refusals too; never stdin.
    @Test func everyCallIsLogged() async throws {
        let rig = try GateRig(scratch)
        let secret = "stdin-words-never-logged-7f3a"
        try await rig.put("job-1", by: "node-a/project/task-1")
        #expect(try await rig.call(["brief", "job-1"], stdin: rig.brief(text: secret), by: "node-a/project/task-1").status == 0)
        #expect(try await rig.call(["have"], stdin: Data("\(secret)\n".utf8)).status == 0)
        #expect(try await rig.call(["status", "nothing-here"]).status == 2)
        #expect(try await rig.call(["bash"]).status == 2)
        let log = try String(contentsOf: rig.remote.appendingPathComponent("log"), encoding: .utf8)
        let lines = log.split(separator: "\n").map(String.init)
        #expect(lines.count == 5, "\(log)")
        let fields = lines.map { $0.split(separator: " ", maxSplits: 4).map(String.init) }
        #expect(fields.allSatisfy { $0.count == 5 && Int($0[0]) != nil }, "\(log)")
        #expect(fields.map { $0[1] } == ["node-a/project/task-1", "node-a/project/task-1", "test", "test", "test"], "\(log)")
        #expect(fields.map { $0[2] } == ["put", "brief", "have", "status", "bash"], "\(log)")
        #expect(fields.map { $0[3] } == ["job-1", "job-1", "-", "nothing-here", "-"], "\(log)")
        #expect(fields.map { $0[4].hasPrefix("ok") || $0[4].hasPrefix("refused: ") } == [true, true, true, true, true], "\(log)")
        #expect(fields[3][4].hasPrefix("refused: no job") && fields[4][4].hasPrefix("refused: no verb"), "\(log)")
        #expect(!log.contains(secret), "\(log)")
    }

    /// Root is refused: the uid seam reports 0.
    @Test func itRefusesRoot() async throws {
        let rig = try GateRig(scratch)
        for uid in ["0", "00"] {
            let answer = try await rig.call(["free"], environment: ["REMOTE_GATE_UID": uid])
            #expect(answer.status == 2 && answer.err == "remote-gate: refused: the gate doesn't run as root (uid 0, REMOTE_GATE_UID)\n",
                    "\(answer.err)")
            #expect(answer.out.isEmpty)
        }
        #expect(try await rig.call(["free"], environment: ["REMOTE_GATE_UID": "501"]).status == 0)
    }

    // MARK: - 9. push-gate

    /// push-gate copies the two scripts when the far end's gate_version differs (none there, or an older one) and not
    /// when it's the same, writes the agent's path its login shell finds once, and says the version.
    @Test func pushGateInstallsOnce() async throws {
        let rig = try GateRig(scratch)
        let push = try PushRig(rig)
        // The far config is there already, its last line without a newline: the agent's line goes on a line of its own.
        try FileManager.default.createDirectory(at: push.config.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "jobs_cap=2".write(to: push.config, atomically: true, encoding: .utf8)
        let first = try await push.run()
        #expect(first.status == 0 && first.out.contains("copied (it had none)") && first.out.contains("agent=ready"), "\(first.out)")
        let version = try #require(first.out.range(of: "gate_version=[0-9a-f]{12}", options: .regularExpression).map { String(first.out[$0]) })
        for name in ["remote-gate", "remote-job"] {
            let installed = push.bin.appendingPathComponent(name)
            #expect(try Data(contentsOf: installed) == Data(contentsOf: Self.repo.appendingPathComponent("scripts/remote/\(name)")), "\(name)")
            #expect(FileManager.default.isExecutableFile(atPath: installed.path), "\(name)")
        }
        #expect(try String(contentsOf: push.config, encoding: .utf8) == "jobs_cap=2\nagent=\(rig.claude.path)\n")
        let copies = push.calls().filter { $0.contains("cat >") }.count
        #expect(copies == 2, "\(push.calls())")
        // The same version: nothing copied, the agent's path not asked again.
        let second = try await push.run()
        #expect(second.status == 0 && second.out.contains("\(version), already there"), "\(second.out)")
        #expect(push.calls().filter { $0.contains("cat >") }.count == copies, "\(push.calls())")
        #expect(push.calls().filter { $0.contains("-lc") }.count == 1, "\(push.calls())")
        // An older gate there: copied again.
        let job = push.bin.appendingPathComponent("remote-job")
        try (String(contentsOf: job, encoding: .utf8) + "# an older one\n").write(to: job, atomically: true, encoding: .utf8)
        let third = try await push.run()
        #expect(third.status == 0 && third.out.contains("\(version), copied"), "\(third.out)")
        #expect(push.calls().filter { $0.contains("cat >") }.count == copies + 2, "\(push.calls())")
        // A host that isn't one ssh takes as a word.
        let bad = try await push.run(host: "-oProxyCommand=x")
        #expect(bad.status == 2, "\(bad.out)")
    }
}

/// One scratch machine for the gate: a HOME whose ~/.vibeswitcher/remote is the gate's state, copies of remote-gate
/// and remote-job, the fake `claude` with its fifo and pid files, and the test's repository with a root, a base and a
/// tip (and a commit of another history).
final class GateRig: @unchecked Sendable {
    let root: URL, home: URL, remote: URL, gateBin: URL, agentBin: URL, claude: URL, source: URL, sourceBundle: URL
    let fifo: URL, pids: URL, marker: String
    private(set) var base = "", tip = "", unrelated = "", treeOfTip = "", rootCommit = ""

    static let verbs = ["free", "have", "put", "brief", "run", "status", "get", "stop", "list", "forget"]
    static let systemPath = "/usr/bin:/bin:/usr/sbin:/sbin"
    static let agentReport = "{\"status\":\"done\",\"summary\":\"the fake agent made one commit\"}\n"
    static let noReport = "{\"status\":\"blocked\",\"summary\":\"the worker wrote no report\"}\n"
    static let gitEnvironment = ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "GIT_AUTHOR_NAME": "Test",
                                 "GIT_AUTHOR_EMAIL": "test@example.invalid", "GIT_COMMITTER_NAME": "Test",
                                 "GIT_COMMITTER_EMAIL": "test@example.invalid", "LC_ALL": "C"]

    init(_ scratch: Scratch) throws {
        root = scratch.url("gate")
        marker = root.lastPathComponent
        home = root.appendingPathComponent("home")
        remote = home.appendingPathComponent(".vibeswitcher/remote")
        gateBin = root.appendingPathComponent("gatebin")
        agentBin = root.appendingPathComponent("agentbin")
        claude = agentBin.appendingPathComponent("claude")
        source = root.appendingPathComponent("source")
        sourceBundle = root.appendingPathComponent("source.bundle")
        pids = root.appendingPathComponent("pids")
        fifo = root.appendingPathComponent("fifo")
        for folder in [home, gateBin, agentBin, pids, root.appendingPathComponent("tmp")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        guard mkfifo(fifo.path, 0o600) == 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: fifo.path]) }
        let scripts = RemoteGateScriptTests.repo.appendingPathComponent("scripts/remote")
        for name in ["remote-gate", "remote-job"] {
            try installScript(try String(contentsOf: scripts.appendingPathComponent(name), encoding: .utf8), at: gateBin.appendingPathComponent(name))
        }
        try installScript(Self.fakeClaude(pids: pids.path, fifo: fifo.path), at: claude)
        _ = try repository("source", commits: ["the root", "the base", "the tip"])
        rootCommit = try git(["rev-list", "--max-parents=0", "main"], in: source).out
        base = try git(["rev-parse", "main~1"], in: source).out
        tip = try git(["rev-parse", "main"], in: source).out
        treeOfTip = try git(["rev-parse", "main^{tree}"], in: source).out
        try git(["bundle", "create", "-q", sourceBundle.path, "main"], in: source)
        let other = try repository("unrelated", commits: ["another root"])
        unrelated = try git(["rev-parse", "main"], in: other).out
    }

    deinit {
        // A reader still blocked on the fifo (a test that failed before its stop): let it go.
        _ = release()
    }

    /// One line to the fifo, when a reader is there: true when it went.
    @discardableResult
    func release() -> Bool {
        let writer = open(fifo.path, O_WRONLY | O_NONBLOCK)
        guard writer >= 0 else { return false }
        defer { close(writer) }
        return write(writer, "go\n", 3) == 3
    }

    /// The fake agent: answers `--version`; says its environment, its arguments, its brief and what its lane held;
    /// makes one commit; then does what the brief's words say: writes the report (by default), writes none, writes
    /// 70 KiB, writes JSON of another shape, leaves things in its lane, or blocks on the fifo (with a child blocked on it
    /// too). Its pid and its child's in `pids`, named by the job.
    static func fakeClaude(pids: String, fifo: String) -> String {
        """
        #!/bin/bash
        if [[ ${1:-} == --version ]]; then echo "2.1.337 (fake Claude Code)"; exit 0; fi
        brief=$(cat)
        job=${VSW_REPORT%/*} job=${job##*/}
        echo $$ > '\(pids)'/agent-$job
        # Its child first, its pid written here at once, then what the lane held and the commit: a 2 s budget on a loaded
        # Mac must find both made. Then the rest it says.
        if [[ $brief == *child* ]]; then
            bash -c 'cat "$1" > /dev/null; :' child '\(fifo)' &
            echo $! > '\(pids)'/child-$job
        fi
        seen="build=$([[ -f .build/kept ]] && echo kept || echo none) leftover=$([[ -e leftover.txt ]] && echo there || echo gone) change=$([[ -e agent-change.txt ]] && echo there || echo gone)"
        printf 'made by the fake agent: %s\\n' "$brief" > agent-change.txt
        git add agent-change.txt
        git -c user.name='Fake Agent' -c user.email=fake-agent@example.invalid commit -q -m "the fake agent's commit"
        echo "agent: committed $(git rev-parse HEAD)"
        echo "agent: seen $seen"
        echo "agent: env HOME=$HOME VSW_REPORT=$VSW_REPORT heavy=$VIBESWITCHER_HEAVY_SLOTS pwd=$PWD nice=$(ps -o nice= -p $$ | tr -d ' ') branch=$(git symbolic-ref --short HEAD) end"
        printf 'agent: args'; printf ' [%s]' "$@"; echo
        echo "agent: brief $brief"
        case $brief in
            noreport) exit 0 ;;
            bigreport) { printf '{"status":"done","summary":"'; head -c 71680 /dev/zero | tr '\\0' x; printf '"}\\n'; } > "$VSW_REPORT"; exit 0 ;;
            badreport) printf '{"status":"finished","summary":"not a status"}\\n' > "$VSW_REPORT"; exit 0 ;;
            build) mkdir -p .build && echo warm > .build/kept && echo left > leftover.txt ;;
            block*)
                read -r line < '\(fifo)'
                ;;
        esac
        printf '%s\\n' '{"status":"done","summary":"the fake agent made one commit"}' > "$VSW_REPORT"
        """
    }

    /// The config file, ~/.vibeswitcher/remote/config.
    func config(_ text: String) throws {
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        try text.write(to: remote.appendingPathComponent("config"), atomically: true, encoding: .utf8)
    }

    struct Answer {
        let status: Int32
        let out: Data
        let err: String
        var text: String { String(decoding: out, as: UTF8.self) }
    }

    /// `remote-gate open --by BY ARGUMENTS…` (or ARGUMENTS alone, `open` false), as ssh would start it in the account:
    /// the scratch HOME, the fake claude first on PATH (or `path`), `stdin` its input. Its stdout and stderr each a pipe
    /// read to the end: a run that left the job holding one would never end here.
    func call(_ arguments: [String], stdin: Data = Data(), by: String = "test", open: Bool = true, path: String? = nil,
              environment extra: [String: String] = [:]) async throws -> Answer {
        var environment = ["HOME": home.path, "PATH": path ?? "\(agentBin.path):\(Self.systemPath)", "USER": NSUserName(),
                           "LOGNAME": NSUserName(), "SHELL": "/bin/bash"]
        environment.merge(extra) { $1 }
        let input = root.appendingPathComponent("tmp/stdin-\(UUID().uuidString)")
        try stdin.write(to: input)
        defer { try? FileManager.default.removeItem(at: input) }
        let words = open ? ["open", "--by", by] + arguments : arguments
        let program = gateBin.appendingPathComponent("remote-gate").path
        let run = try await offPool { try Self.run(program, words, environment: environment, stdin: input, in: self.root) }
        return Answer(status: run.status, out: run.out, err: String(decoding: run.err, as: UTF8.self))
    }

    func keyValues(_ text: String) -> [String: String] {
        var values: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            if parts[0] == "log" { values["log", default: ""] += parts[1] + "\n" } else { values[parts[0]] = parts[1] }
        }
        return values
    }

    /// `status JOB` as key=value, the log's lines joined under "log".
    func status(_ job: String) async throws -> [String: String] {
        let answer = try await call(["status", job])
        var values = keyValues(answer.text)
        if answer.status != 0 { values["error"] = answer.err }
        return values
    }

    /// Waits for `status JOB` to say one of `states` (or an end it can't leave), and returns what it said last.
    func waitForState(_ job: String, in states: Set<String>) async throws -> [String: String] {
        var last: [String: String] = [:]
        let ends: Set<String> = ["done", "over_budget", "stopped", "failed", "lost"]
        let seen = await eventuallyAsync {
            last = (try? await self.status(job)) ?? [:]
            return states.contains(last["state"] ?? "") || ends.contains(last["state"] ?? "")
        }
        #expect(seen && states.contains(last["state"] ?? ""), "\(job): waited for \(states), saw \(last)")
        return last
    }

    func put(_ job: String, by: String = "test") async throws {
        let answer = try await call(["put", job], stdin: try Data(contentsOf: sourceBundle), by: by)
        #expect(answer.status == 0, "put \(job): \(answer.err)")
    }

    func prepare(_ job: String, text: String, budget: Int = 600) async throws {
        try await put(job)
        let answer = try await call(["brief", job], stdin: try brief(budget: budget, text: text))
        #expect(answer.status == 0, "brief \(job): \(answer.err)")
    }

    /// A brief as JSON: the rig's base and tip, unless told otherwise.
    func brief(base: String? = nil, tip: String? = nil, budget: Int = 600, budgetText: String? = nil, model: String = "fake-model",
               effort: String = "low", slug: String = "a-slug", text: String = "make one commit", extra: [String: String] = [:],
               dropping: String? = nil) throws -> Data {
        var object: [String: Any] = ["slug": slug, "base": base ?? self.base, "tip": tip ?? self.tip, "budget_s": budget,
                                     "model": model, "effort": effort, "brief": text]
        if let budgetText { object["budget_s"] = budgetText }
        for (key, value) in extra { object[key] = value }
        if let dropping { object[dropping] = nil }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// Every path under ~/.vibeswitcher/remote with its size, sorted, but the log: what "unchanged" compares.
    func stateListing() -> [String] {
        // The enumerator names its folder resolved (/private/var…, where the scratch folder may say /var…).
        let folder = remote.resolvingSymlinksInPath().path
        let enumerator = FileManager.default.enumerator(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: [.fileSizeKey])
        var listing: [String] = []
        while let url = enumerator?.nextObject() as? URL {
            let full = url.resolvingSymlinksInPath().path
            let path = full.hasPrefix(folder) ? String(full.dropFirst(folder.count)) : full
            guard path != "/log" else { continue }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
            listing.append("\(path) \(size)")
        }
        return listing.sorted()
    }

    func pid(_ name: String) -> pid_t? {
        guard let text = try? String(contentsOf: pids.appendingPathComponent(name), encoding: .utf8) else { return nil }
        return pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The processes whose command line names this rig's folder (each of the job's: the job script, the agent and its
    /// child read paths under it), but `ps` itself.
    func markedProcesses() -> [String] {
        guard let run = try? Self.run("/bin/ps", ["-A", "-o", "pid=,command="], environment: ["PATH": "/usr/bin:/bin"],
                                      stdin: nil, in: root) else { return ["ps failed"] }
        return String(decoding: run.out, as: UTF8.self).split(separator: "\n").map(String.init)
            .filter { $0.contains(marker) && !$0.contains(" ps -A") && !$0.contains("<defunct>") }
    }

    /// A pid that was a child of this test and is gone: started, ended and reaped.
    func endedPid() async throws -> pid_t {
        try await offPool {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
            try process.run()
            let pid = process.processIdentifier
            _ = waitForEnd(process)
            return pid
        }
    }

    /// A repository `name` under the rig's root, on branch main, one commit a message.
    @discardableResult
    func repository(_ name: String, commits: [String]) throws -> URL {
        let folder = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try git(["init", "-q"], in: folder)
        try git(["symbolic-ref", "HEAD", "refs/heads/main"], in: folder)
        for (index, message) in commits.enumerated() {
            try "\(message)\n".write(to: folder.appendingPathComponent("file-\(index).txt"), atomically: true, encoding: .utf8)
            try git(["add", "."], in: folder)
            try git(["commit", "-q", "-m", message], in: folder)
        }
        return folder
    }

    /// A repository holding the test's commits (the base and the tip), where the result bundle is fetched: made and
    /// fetched into, not cloned (AgentExportLint: this file locates the checkout, for its scripts).
    func cloneOfSource(_ name: String) throws -> URL {
        let folder = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try git(["init", "-q"], in: folder)
        try git(["fetch", "-q", source.path, "refs/heads/main:refs/heads/source"], in: folder)
        return folder
    }

    @discardableResult
    func git(_ arguments: [String], in folder: URL, allowed: Set<Int32> = [0]) throws -> (status: Int32, out: String) {
        var environment = Self.gitEnvironment
        environment["HOME"] = home.path
        environment["PATH"] = "/usr/bin:/bin"
        environment["TMPDIR"] = root.appendingPathComponent("tmp").path
        let run = try Self.run("/usr/bin/git", arguments, environment: environment, stdin: nil, in: folder)
        let out = String(decoding: run.out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard allowed.contains(run.status) else {
            throw CocoaError(.executableLoad, userInfo: [NSLocalizedDescriptionKey: "git \(arguments): \(run.status) \(String(decoding: run.err, as: UTF8.self))"])
        }
        return (run.status, out)
    }

    /// Runs `program` with exactly `environment`, stdin from `stdin` (or nothing), stdout and stderr each a pipe read to
    /// its end (stderr on a thread of its own), and waits for it, bounded. Blocking: call it through `offPool`.
    static func run(_ program: String, _ arguments: [String], environment: [String: String], stdin: URL?, in folder: URL) throws
        -> (status: Int32, out: Data, err: Data) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = folder
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let input = try stdin.map { try FileHandle(forReadingFrom: $0) }
        process.standardInput = input ?? FileHandle.nullDevice
        try process.run()
        defer { try? input?.close() }
        final class Box: @unchecked Sendable { var data = Data() }
        let errors = Box()
        let done = DispatchSemaphore(value: 0)
        Thread {
            errors.data = err.fileHandleForReading.readDataToEndOfFile()
            done.signal()
        }.start()
        let output = out.fileHandleForReading.readDataToEndOfFile()
        _ = patiently(done, hangGuard)
        // Foundation on Linux traps ("Illegal instruction", the whole test process) when asked the status of a process it
        // hasn't seen end, which a child that outlived `hangGuard` and its kill is: that one test fails with the text it
        // had written, and the run goes on (2026-12-06: a whole run died here, about 2,200 tests unrun).
        guard waitForEnd(process), !process.isRunning else {
            let said = String(decoding: output + errors.data, as: UTF8.self).suffix(600)
            throw CocoaError(.executableLoad, userInfo: [NSLocalizedDescriptionKey:
                "\(program) \(arguments.joined(separator: " ")) never ended; it had written: \(said)"])
        }
        return (process.terminationStatus, output, errors.data)
    }
}

/// push-gate against a stand-in ssh: it logs each command and runs it with bash in a scratch HOME of its own (the far
/// machine's), whose login shell (`$SHELL -lc`) has the rig's fake claude on PATH.
final class PushRig: @unchecked Sendable {
    let rig: GateRig, farHome: URL, bin: URL, config: URL, ssh: URL, callsFile: URL

    init(_ rig: GateRig) throws {
        self.rig = rig
        farHome = rig.root.appendingPathComponent("far-home")
        bin = farHome.appendingPathComponent(".vibeswitcher/remote/bin")
        config = farHome.appendingPathComponent(".vibeswitcher/remote/config")
        ssh = rig.root.appendingPathComponent("sshbin/ssh")
        callsFile = rig.root.appendingPathComponent("ssh-calls")
        try FileManager.default.createDirectory(at: farHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: ssh.deletingLastPathComponent(), withIntermediateDirectories: true)
        let login = rig.root.appendingPathComponent("sshbin/login-shell")
        try installScript("""
            #!/bin/bash
            [[ ${1:-} == -lc ]] || exit 64
            PATH='\(rig.agentBin.path):\(GateRig.systemPath)' exec /bin/bash -c "$2"
            """, at: login)
        try installScript("""
            #!/bin/bash
            while [[ ${1:-} == -o ]]; do shift 2; done
            [[ ${1:-} == test-host ]] || { echo "ssh stand-in: no host ${1:-}" >&2; exit 255; }
            shift
            printf '%s\\n' "$*" >> '\(callsFile.path)'
            cd '\(farHome.path)' || exit 255
            HOME='\(farHome.path)' SHELL='\(login.path)' PATH='\(GateRig.systemPath)' exec /bin/bash -c "$*"
            """, at: ssh)
    }

    func calls() -> [String] {
        ((try? String(contentsOf: callsFile, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    func run(host: String = "test-host") async throws -> (status: Int32, out: String) {
        let script = RemoteGateScriptTests.repo.appendingPathComponent("scripts/remote/push-gate").path
        let environment = ["HOME": rig.home.path, "PATH": GateRig.systemPath, "SSH": ssh.path, "LC_ALL": "C",
                           "TMPDIR": rig.root.appendingPathComponent("tmp").path]
        let run = try await offPool { try GateRig.run("/bin/bash", [script, host], environment: environment, stdin: nil, in: self.rig.root) }
        return (run.status, String(decoding: run.out + run.err, as: UTF8.self))
    }
}
