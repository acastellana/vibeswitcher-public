import Foundation
import Testing

/// scripts/ci/server-check.sh (the lead's one command, on the Mac) and scripts/ci/server/vsci-run.sh with its
/// scripts/ci/server/lib.sh (the server side, as the account vsci): the Linux suites on the server before a push,
/// beside the user's live node (docs/process/v2-server-ci.md). Nothing here contacts the server: the dry runs, the
/// argument handling, the refusals, and the checks the server side makes, on made-up inputs.
struct ServerCheckScriptTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let scratch = Scratch()

    /// `bash ARGUMENTS` from the repository's root: its status and its output (stdout and stderr together).
    func bash(_ arguments: [String], environment: [String: String] = [:]) throws -> (status: Int32, said: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = arguments
        process.currentDirectoryURL = Self.repo
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        #expect(waitForEnd(process))
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// A stand-in ssh that only leaves a mark when it's run.
    func standInSSH() throws -> (program: String, mark: String) {
        let folder = scratch.url("ssh")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let mark = folder.appendingPathComponent("ran").path
        let program = folder.appendingPathComponent("ssh").path
        try installScript("#!/bin/bash\necho \"$*\" >> '\(mark)'\n", atPath: program)
        return (program, mark)
    }

    static var swiftVersion: String {
        (try? String(contentsOf: repo.appendingPathComponent(".swift-version"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// The dry run says each step, on the Mac and on the server, and runs none: ssh is never started. Every container
    /// it would start runs as vsci's uid (keep-id), not root; the test containers have --network=none, no capability and
    /// the caps, and mount the run's folder, the toolchain read-only and the cache volume alone.
    @Test func theDryRunSaysEveryStepAndContactsNothing() throws {
        let ssh = try standInSSH()
        let ran = try bash(["scripts/ci/server-check.sh", "--dry-run"], environment: ["SSH": ssh.program])
        #expect(ran.status == 0, "\(ran.said)")
        #expect(!FileManager.default.fileExists(atPath: ssh.mark), "a dry run started ssh")
        let lines = ran.said.components(separatedBy: "\n")
        let tests = lines.filter { $0.contains("podman run") && $0.contains("scripts/test.sh") }
        #expect(tests.count == 4, "\(ran.said)")
        for line in tests {
            #expect(line.contains("podman run --rm --userns=keep-id --user UID:GID --label vsci-ci-lane=1 --network=none --cap-drop=all --security-opt=no-new-privileges --security-opt seccomp=/home/vsci/ci/seccomp-no-userns.json --cpus=12 --memory=24g --pids-limit=8192 --ulimit nofile=65536:65536 --shm-size=2g "), "\(line)")
            #expect(line.contains("-e LANG=C.UTF-8 -e HOME=/home/vsci -e SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=12 -w /home/vsci/ci/work "), "\(line)")
            #expect(!line.contains("VIBESWITCHER_HEAVY_"), "the tests inherit it: \(line)")
            // Every test the server skips, skipped in every group, each named in skips.txt with its reason.
            #expect(line.contains("--skip ProcessTableTests/aSnapshotIsWholeAndWithinItsLimit"), "\(line)")
            #expect(line.contains("bash scripts/ci/server/probe.sh 47830"), "\(line)")
            // The probe gates the tests inside the container: no test runs when it says the network is there, or root.
            let gate = try #require(line.range(of: "container_unfit"), "\(line)")
            #expect(line[gate.upperBound...].contains(#"|| { echo "server-check: UNFIT: $unfit: no test runs"; exit 99; }; bash scripts/test.sh"#), "\(line)")
        }
        let resolve = lines.filter { $0.contains("podman run") && $0.contains("swift package") }
        #expect(resolve.count == 1 && resolve[0].contains("podman run --rm --userns=keep-id --user UID:GID --label vsci-ci-lane=1 --network=pasta:--no-map-gw "), "\(resolve)")
        #expect(ran.said.contains("podman build -q --build-arg CI_UID=UID --build-arg CI_GID=GID "), "\(ran.said)")
        let toolchain = "/opt/swift-\(Self.swiftVersion)"
        for line in lines where line.contains("podman run") {
            let mounts = line.components(separatedBy: " -v ").dropFirst().map { $0.components(separatedBy: " ")[0] }
            #expect(mounts.count == 3, "\(line)")
            for mount in mounts {
                #expect(mount == "/home/vsci/ci/work:/home/vsci/ci/work:rw" || mount == "\(toolchain):\(toolchain):ro" || mount == "vsci-ci-cache:/cache", "\(mount)")
            }
        }
        for group in ["platform", "core", "pages", "host"] { #expect(ran.said.contains("server-check: \(group): (dry run)"), "\(group)") }
        // One checkout kept from run to run, its build folder with it: fetched, checked out over, cleaned but .build.
        for step in ["git -C /home/vsci/ci/work fetch -q origin +refs/heads/check-", "git -C /home/vsci/ci/work checkout -q --force --detach ",
                     "git -C /home/vsci/ci/work clean -q -ffdx -e /.build", "lane 1 of 1: lock /home/vsci/ci/work.lock",
                     // The commit's own bundle, whole or not there, removed once fetched.
                     "mv -f ci/incoming/", "bundle verify -q /home/vsci/ci/incoming/", "rm -f /home/vsci/ci/incoming/",
                     "cat scripts/ci/server/lanes.sh scripts/ci/server/vsci-run.sh | "] {
            #expect(ran.said.contains(step), "\(step): \(ran.said)")
        }
    }

    /// The test containers' priority: nice 0 by default, --nice N (0 to 19) when asked, anything else refused before
    /// ssh; the level is said with the machine's load at the start, and in each group's cost line inside the container.
    @Test func theNiceLevelIsZeroUnlessAsked() throws {
        let ssh = try standInSSH()
        let plain = try bash(["scripts/ci/server-check.sh", "--dry-run", "core"], environment: ["SSH": ssh.program])
        #expect(plain.said.contains("bash -s -- --nice 0 --width 12 ") && plain.said.contains(" nice -n 0 podman run --rm "), "\(plain.said)")
        #expect(plain.said.contains("server-check: the test containers at nice 0, 12 tests at once, 12 cpus and 24g (lane 1 of 1); the machine's load as this run starts: "), "\(plain.said)")
        #expect(plain.said.contains(#"server-check: load $(cut -d" " -f1-3 /proc/loadavg), nice $(nice), width $SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH; cgroup:"#), "\(plain.said)")
        let polite = try bash(["scripts/ci/server-check.sh", "--dry-run", "--nice", "10", "core"], environment: ["SSH": ssh.program])
        #expect(polite.said.contains("bash -s -- --nice 10 ") && polite.said.contains(" nice -n 10 podman run --rm "), "\(polite.said)")
        for bad in ["20", "-1", "x", ""] {
            let refused = try bash(["scripts/ci/server-check.sh", "--nice", bad], environment: ["SSH": ssh.program])
            #expect(refused.status == 2 && refused.said.contains("--nice takes 0 to 19"), "\(bad): \(refused.said)")
        }
        // The width: 12 unless asked, 1 to 12 when asked, Swift Testing's in the test containers.
        let narrow = try bash(["scripts/ci/server-check.sh", "--dry-run", "--width", "8", "core"], environment: ["SSH": ssh.program])
        #expect(narrow.said.contains("bash -s -- --nice 0 --width 8 ") && narrow.said.contains("-e SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=8 ")
                && narrow.said.contains("at nice 0, 8 tests at once, "), "\(narrow.said)")
        for bad in ["0", "13", "x", ""] {
            let refused = try bash(["scripts/ci/server-check.sh", "--width", bad], environment: ["SSH": ssh.program])
            #expect(refused.status == 2 && refused.said.contains("--width takes 1 to 12"), "\(bad): \(refused.said)")
        }
        let server = try bash(["scripts/ci/server/vsci-run.sh", "--nice", "99", String(repeating: "a", count: 40), "core"])
        #expect(server.status == 2 && server.said.contains("--nice takes 0 to 19"), "\(server.said)")
        #expect(!FileManager.default.fileExists(atPath: ssh.mark))
    }

    /// --stop ends the server's run (its dry run says how, and contacts nothing); the server side refuses any account
    /// but vsci before it looks at a process.
    @Test func theStopIsOneCommandAndVsciAlone() throws {
        let ssh = try standInSSH()
        let dry = try bash(["scripts/ci/server-check.sh", "--dry-run", "--stop"], environment: ["SSH": ssh.program])
        #expect(dry.status == 0 && dry.said.contains("cat scripts/ci/server/lanes.sh scripts/ci/server/stop.sh | \(ssh.program) vsci@linuxhost bash -s   (the run of every lane)"), "\(dry.said)")
        // One lane's run alone, so another worker's check in the other lane goes on.
        let one = try bash(["scripts/ci/server-check.sh", "--dry-run", "--stop", "--lane", "2"], environment: ["SSH": ssh.program])
        #expect(one.status == 0 && one.said.contains("stop.sh | \(ssh.program) vsci@linuxhost bash -s -- 2   (the run of lane 2 alone)"), "\(one.said)")
        #expect(!FileManager.default.fileExists(atPath: ssh.mark), "a dry run started ssh")
        guard NSUserName() != "vsci" else { return }
        let here = try bash(["scripts/ci/server/stop.sh"])
        #expect(here.status == 3 && here.said.contains("runs as vsci alone"), "\(here.said)")
    }

    @Test func theCommandRefusesWhatItDoesntTake() throws {
        let ssh = try standInSSH()
        for (arguments, said) in [(["--host", "user@linuxhost"], "runs as vsci alone"), (["--host", "root@linuxhost"], "runs as vsci alone"),
                                  (["--host"], "--host needs"), (["bogus"], "no option or CI job bogus"),
                                  (["--host", "vsci@home;rm"], "runs as vsci alone")] {
            let ran = try bash(["scripts/ci/server-check.sh"] + arguments, environment: ["SSH": ssh.program])
            #expect(ran.status == 2 && ran.said.contains(said), "\(arguments): \(ran.status) \(ran.said)")
        }
        #expect(!FileManager.default.fileExists(atPath: ssh.mark))
    }

    /// The server side refuses a bad commit or job first, and anything but the account vsci before it touches anything.
    @Test func theServerSideRefusesBeforeItActs() throws {
        let commit = String(repeating: "a", count: 40)
        let bad = try bash(["scripts/ci/server/vsci-run.sh", "abc", "core"])
        #expect(bad.status == 2 && bad.said.contains("40 lowercase hex"), "\(bad.said)")
        let job = try bash(["scripts/ci/server/vsci-run.sh", commit, "app"])
        #expect(job.status == 2 && job.said.contains("no CI job app"), "\(job.said)")
        // Not on vsci's own account (the server check's container runs as vsci's uid, CI as runner, the Mac as its user).
        guard NSUserName() != "vsci" else { return }
        let account = try bash(["scripts/ci/server/vsci-run.sh", commit, "core"])
        #expect(account.status == 3 && account.said.contains("runs as vsci alone"), "\(account.said)")
    }

    /// `source lib.sh; CALL`: whether it returned 0.
    func lib(_ call: String) throws -> Bool {
        try bash(["-c", "source scripts/ci/server/lib.sh && \(call)"]).status == 0
    }

    @Test func theToolchainMustBeTheOneSwiftVersionNames() throws {
        #expect(try lib(#"swift_matches 6.4.2 "Swift version 6.4.2 (swift-6.4.2-RELEASE)""#))
        #expect(try lib(#"swift_matches 6.4.2 $'Apple Swift version 6.4.2\nTarget: x86_64'"#))
        #expect(try !lib(#"swift_matches 6.4.2 "Swift version 6.4.20 (swift-6.4.20-RELEASE)""#))
        #expect(try !lib(#"swift_matches 6.4.2 "Swift version 6.4.1 (swift-6.4.1-RELEASE)""#))
        #expect(try !lib(#"swift_matches "6.4.2 x" "Swift version 6.4.2 x""#))
        #expect(try !lib(#"swift_matches "" "Swift version 6.4.2""#))
    }

    /// Only the run's own folders, vsci's, and the toolchain under /opt, root's and read-only: nothing of another account.
    @Test func onlyTheRunsFoldersAndTheToolchainAreMounted() throws {
        let allowed = ["/home/vsci/ci/run-abc rw vsci", "/home/vsci/ci/run-abc ro vsci", "/opt/swift-6.4.2 ro root"]
        let refused = ["/home/user/.vibeswitcher rw user", "/home/user ro user", "/home/vsci/.ssh rw vsci", "/home/vsci/ci/run rw user",
                       "/opt/swift-6.4.2 rw root", "/opt/swift-6.4.2 ro vsci", "/home/vsci/ci/../../user ro vsci", "relative ro vsci",
                       "/run/user/1000/vibeswitcher rw user", "/var/run/docker.sock rw root", "/opt/other ro root", "/home/vsci/ci/run-abc xx vsci"]
        for mount in allowed { #expect(try lib("mount_allowed \(mount) vsci /home/vsci"), "\(mount)") }
        for mount in refused { #expect(try !lib("mount_allowed \(mount) vsci /home/vsci"), "\(mount)") }
    }

    /// The probe's word decides: only lo, and the node's port refused; anything else voids the group.
    @Test func theNetworkCutIsCheckedNotAssumed() throws {
        #expect(try lib(#"network_isolated $'interfaces: lo\nport 47830: refused'"#))
        #expect(try !lib(#"network_isolated $'interfaces: eth0 lo\nport 47830: refused'"#))
        #expect(try !lib(#"network_isolated $'interfaces: lo\nport 47830: open'"#))
        #expect(try !lib(#"network_isolated $'interfaces: lo tap0\nport 47830: refused'"#))
        #expect(try !lib(#"network_isolated ''"#))
        // The probe itself, on a port this test owns (never the node's: this Mac's own node may answer on 47830): open
        // while the test listens, refused once it has closed; and its output here, on a machine with a network, is
        // never taken for a cut-off container's.
        #if canImport(Darwin)
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        #else
        let listener = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        try #require(listener >= 0)
        var address = sockaddr_in()
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, size) == 0 && listen(listener, 4) == 0 && getsockname(listener, $0, &size) == 0 }
        }
        try #require(bound)
        let port = String(UInt16(bigEndian: address.sin_port))
        let open = try bash(["scripts/ci/server/probe.sh", port])
        #expect(open.said.hasPrefix("interfaces: ") && open.said.contains("port \(port): open"), "\(open.said)")
        close(listener)
        let refused = try bash(["scripts/ci/server/probe.sh", port])
        #expect(refused.said.contains("port \(port): refused"), "\(refused.said)")
        #expect(try !lib("network_isolated \"$(bash scripts/ci/server/probe.sh \(port))\""))
    }

    /// A probe of a container fit for the tests: cut off, vsci's uid with no capability, a home, dumpable told.
    static let fitProbe = """
        interfaces: lo
        port 47830: refused
        uid: 1001 gid: 1001 user: vsci
        CapInh: 0000000000000000
        CapPrm: 0000000000000000
        CapEff: 0000000000000000
        CapBnd: 0000000000000000
        CapAmb: 0000000000000000
        NoNewPrivs: 1
        home: /home/vsci writable
        fd owner: 1001 0 (dumpable, then not)
        userns: refused
        ptrace_scope: 1
        """

    /// `container_unfit` on PROBE: what it says, and whether it passed.
    func unfit(_ probe: String) throws -> (fit: Bool, said: String) {
        let file = scratch.url("probe.txt")
        try probe.write(to: file, atomically: true, encoding: .utf8)
        let ran = try bash(["-c", "source scripts/ci/server/lib.sh && container_unfit \"$(cat '\(file.path)')\""])
        return (ran.status == 0, ran.said.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The tests run as an ordinary user, as on GitHub's runner: root, any capability left, no home in the user
    /// database, or a host that can't tell a dumpable process (round 1's 689 failures, cb3490b6) and no test runs.
    @Test func onlyAnOrdinaryUserWithNoCapabilityRunsTheTests() throws {
        let fit = try unfit(Self.fitProbe)
        #expect(fit.fit && fit.said.isEmpty, "\(fit.said)")
        let unfitting: [(String, String, String)] = [
            ("uid: 1001 gid: 1001 user: vsci", "uid: 0 gid: 0 user: root", "root, or a capability left"),
            ("CapEff: 0000000000000000", "CapEff: 000001ffffffffff", "root, or a capability left"),
            ("CapPrm: 0000000000000000", "CapPrm: 0000000000000400", "root, or a capability left"),
            ("CapBnd: 0000000000000000", "CapBnd: 00000000a80425fb", "root, or a capability left"),
            ("CapAmb: 0000000000000000\n", "", "root, or a capability left"),
            ("home: /home/vsci writable", "home: /home/vsci unusable", "no writable home"),
            ("home: /home/vsci writable", "home: none unusable", "no writable home"),
            // Root unmapped in the user namespace (65534), or root reading root's: "can't be told", the host refuses.
            ("fd owner: 1001 0", "fd owner: 1001 65534", "can't tell a dumpable process"),
            ("fd owner: 1001 0", "fd owner: 0 0", "can't tell a dumpable process"),
            ("fd owner: 1001 0", "fd owner: unread", "can't tell a dumpable process"),
            ("interfaces: lo", "interfaces: eth0 lo", "not cut off"),
            // A nested user namespace, which GitHub's runner refuses: the suites would run what GitHub skips (172e418b).
            ("userns: refused", "userns: allowed", "a user namespace is allowed"),
        ]
        for (from, to, why) in unfitting {
            let probe = Self.fitProbe.replacingOccurrences(of: from, with: to)
            #expect(probe != Self.fitProbe, "\(from)")
            let said = try unfit(probe)
            #expect(!said.fit && said.said.contains(why), "\(to): \(said.said)")
        }
        // The probe itself, here: whatever this machine is, its output parses, and a Mac or a runner with a network is
        // never taken for a fit container.
        let here = try bash(["scripts/ci/server/probe.sh", "1"])
        #expect(here.said.contains("uid: \(getuid()) "), "\(here.said)")
        #expect(try !unfit(here.said).fit, "\(here.said)")
    }

    /// The progress counts each test once: its ✔ or ✘ line, not its suite's, the ✘ line of each issue, or the run's.
    @Test func progressCountsTestsNotSuitesOrIssues() throws {
        let log = scratch.url("group.log")
        try """
            ✔ Test aPlainOne() passed after 0.010 seconds.
            ✔ Test hostileInputIsMaskedQuickly(_:) with 111 test cases passed after 1.2 seconds.
            ✘ Test aFailingOne() recorded an issue at X.swift:3:5: Expectation failed
            ✘ Test aFailingOne() failed after 120.004 seconds with 2 issues.
            ✔ Suite PassingTests passed after 3.0 seconds.
            ✘ Suite FailingTests failed after 121.0 seconds with 2 issues.
            ➜ Test skipped() skipped: "the Mac's"
            ✘ Test run with 4 tests in 2 suites failed after 121.0 seconds with 2 issues.
            ✔ Test run with 3 tests in 1 suite passed after 3.0 seconds.
            """.write(to: log, atomically: true, encoding: .utf8)
        let counts = try bash(["-c", "source scripts/ci/server/lib.sh && test_counts '\(log.path)'"])
        #expect(counts.said == "2 1\n", "\(counts.said)")
        let none = try bash(["-c", "source scripts/ci/server/lib.sh && test_counts '\(scratch.url("absent").path)'"])
        #expect(none.said == "0 0\n", "\(none.said)")
    }

    /// The skip list: every line a test's name and what the isolation removes that it needs; one without a reason is
    /// refused. The dry run says the list, as every run does, at its start and in its summary.
    @Test func everySkipHasAReasonAndIsSaid() throws {
        let listed = try bash(["-c", "source scripts/ci/server/lib.sh && skipped_tests scripts/ci/server/skips.txt"])
        #expect(listed.status == 0, "\(listed.said)")
        let names = listed.said.split(separator: "\n").map(String.init)
        #expect(names.contains("ProcessTableTests/aSnapshotIsWholeAndWithinItsLimit"), "\(names)")
        let file = scratch.url("skips.txt")
        try "# a comment\nGood/one  a reason\nNoReason\nBad/two  \n".write(to: file, atomically: true, encoding: .utf8)
        let bad = try bash(["-c", "source scripts/ci/server/lib.sh && skipped_tests '\(file.path)'"])
        #expect(bad.status == 1 && bad.said.contains("Good/one\n") && bad.said.contains("in: NoReason") && bad.said.contains("in: Bad/two"), "\(bad.said)")
        let dry = try bash(["scripts/ci/server-check.sh", "--dry-run", "platform"], environment: ["SSH": try standInSSH().program])
        let said = "server-check: skipped here, run by GitHub (scripts/ci/server/skips.txt): \(names.count): \(names.joined(separator: " "))"
        #expect(dry.said.components(separatedBy: said).count == 3, "at the start and in the summary: \(dry.said)")
    }

    /// The seccomp profile: Podman's default with unshare and clone allowed only without CLONE_NEWUSER and clone3
    /// answering ENOSYS; every other rule kept; a profile that allows by default is refused.
    @Test func theProfileRefusesANewUserNamespaceOnly() throws {
        let given = scratch.url("default.json"), made = scratch.url("made.json")
        try #"""
            {"defaultAction": "SCMP_ACT_ERRNO", "defaultErrnoRet": 1, "syscalls": [
              {"names": ["read", "clone", "unshare", "write"], "action": "SCMP_ACT_ALLOW"},
              {"names": ["clone3"], "action": "SCMP_ACT_ERRNO", "errnoRet": 38, "excludes": {"caps": ["CAP_SYS_ADMIN"]}},
              {"names": ["clone3"], "action": "SCMP_ACT_ALLOW", "includes": {"caps": ["CAP_SYS_ADMIN"]}},
              {"names": ["ptrace"], "action": "SCMP_ACT_ALLOW"}]}
            """#.write(to: given, atomically: true, encoding: .utf8)
        let ran = try bash(["-c", "/usr/bin/python3 -I scripts/ci/server/seccomp-no-userns.py '\(given.path)' '\(made.path)'"])
        #expect(ran.status == 0 && ran.said.contains("4 entries"), "\(ran.said)")
        let profile = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: made)) as? [String: Any])
        let rules = try #require(profile["syscalls"] as? [[String: Any]])
        #expect(profile["defaultAction"] as? String == "SCMP_ACT_ERRNO")
        let names = rules.map { ($0["names"] as? [String]) ?? [] }
        #expect(names == [["read", "write"], ["ptrace"], ["unshare", "clone"], ["clone3"]], "\(names)")
        let args = try #require((rules[2]["args"] as? [[String: Any]])?.first)
        #expect(rules[2]["action"] as? String == "SCMP_ACT_ALLOW" && args["value"] as? Int == 0x10000000 && args["valueTwo"] as? Int == 0
                && args["op"] as? String == "SCMP_CMP_MASKED_EQ" && args["index"] as? Int == 0, "\(rules[2])")
        #expect(rules[3]["action"] as? String == "SCMP_ACT_ERRNO" && rules[3]["errnoRet"] as? Int == 38, "\(rules[3])")
        try #"{"defaultAction": "SCMP_ACT_ALLOW", "syscalls": []}"#.write(to: given, atomically: true, encoding: .utf8)
        let open = try bash(["-c", "/usr/bin/python3 -I scripts/ci/server/seccomp-no-userns.py '\(given.path)' '\(made.path)'"])
        #expect(open.status != 0 && open.said.contains("isn't an allow-list profile"), "\(open.said)")
    }

    /// A build that failed is told as one, with its first error line, never as "0 passed, 0 failed"; a run whose tests
    /// ran isn't, whatever error lines its tests printed; a module cache made at another path is recognised (its folder
    /// is set aside, never built on). And the dry run says the build folder's rule.
    @Test func aFailedBuildIsToldAsOne() throws {
        let failed = scratch.url("failed.log"), ran = scratch.url("ran.log"), crashed = scratch.url("crashed.log")
        // A test process that died mid-run: tests started, no run's last line, SwiftPM's error line. A failure, not a build's.
        try """
            ◇ Test run started.
            ◇ Test a() started.
            ✔ Test b() passed after 0.1 seconds.
            error: Exited with unexpected signal code 4
            """.write(to: crashed, atomically: true, encoding: .utf8)
        try """
            Compiling VibeCore x.swift
            <unknown>:0: error: precompiled file /home/vsci/ci/work/.build/m/SwiftShims-2.pcm was compiled with module cache path /work/.build/m, but the path is currently /home/vsci/ci/work/.build/m
            <unknown>:0: error: missing required module SwiftShims
            security socket/signing tests: skipped, the build failed (above): they need its vibeswitcher-host
            """.write(to: failed, atomically: true, encoding: .utf8)
        try """
            ✘ Test a() recorded an issue at A.swift:3:5: Expectation failed: said contains "error: nope"
            error: a line some test printed
            ✘ Test run with 2 tests in 1 suite failed after 1.0 seconds with 1 issue.
            """.write(to: ran, atomically: true, encoding: .utf8)
        func lib(_ call: String, _ file: URL) throws -> (status: Int32, said: String) {
            try bash(["-c", "source scripts/ci/server/lib.sh && \(call) '\(file.path)'"])
        }
        let told = try lib("build_failure", failed)
        #expect(told.status == 0 && told.said.hasPrefix("<unknown>:0: error: precompiled file") && told.said.split(separator: "\n").count == 1, "\(told.said)")
        #expect(try lib("module_cache_moved", failed).status == 0)
        #expect(try lib("build_failure", ran).status == 1)
        #expect(try lib("build_failure", crashed).status == 1)
        #expect(try lib("module_cache_moved", ran).status == 1)
        #expect(try lib("build_failure", scratch.url("absent")).status == 1)
        let dry = try bash(["scripts/ci/server-check.sh", "--dry-run", "platform"], environment: ["SSH": try standInSSH().program])
        #expect(dry.said.contains("the build folder: kept when /home/vsci/ci/work/.build/server-check-built-at says /home/vsci/ci/work, else set aside as /home/vsci/ci/build-set-aside-DATE"), "\(dry.said)")
    }

    /// The image's account is the runner's kind: vsci's uid and gid, never 0, a home of its own, /cache its own.
    @Test func theImageHasAnOrdinaryAccount() throws {
        let file = try String(contentsOf: Self.repo.appendingPathComponent("scripts/ci/server/Containerfile"), encoding: .utf8)
        #expect(file.contains(#"test -n "$CI_UID" && test "$CI_UID" != 0"#), "\(file)")
        #expect(file.contains(#"useradd --uid "$CI_UID" --gid "$CI_GID" --create-home --home-dir /home/vsci"#), "\(file)")
        #expect(file.contains("install -d -m 0700 -o vsci -g vsci /cache"), "\(file)")
        // Node where GitHub's image has it, /usr/local/bin, and none at /usr/bin/node (TestScriptWebTests needs that).
        #expect(file.contains("test -x /usr/local/bin/node && test ! -e /usr/bin/node") && !file.contains("nodesource"), "\(file)")
    }

    // MARK: Lanes (scripts/ci/server/lanes.sh)

    /// A stand-in server: a ~/ci folder with LANES in its `lanes` file (none: no file), and a podman whose `ps` lists
    /// the containers written in `containers` ("ID LABEL" a line).
    func standInServer(lanes: Int?) throws -> (ci: URL, environment: [String: String]) {
        let ci = scratch.url("ci"), bin = scratch.url("bin")
        for folder in [ci, bin] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        if let lanes { try "\(lanes)\n".write(to: ci.appendingPathComponent("lanes"), atomically: true, encoding: .utf8) }
        let containers = ci.appendingPathComponent("containers").path
        try installScript("#!/bin/bash\n[[ $1 == ps ]] && cat '\(containers)' 2> /dev/null\nexit 0\n", at: bin.appendingPathComponent("podman"))
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        return (ci, ["PATH": "\(bin.path):\(path)"])
    }

    /// A check as scripts/ci/server/vsci-run.sh takes its lane: lanes.sh's claim_lane for its own pid, among the lanes
    /// the server's `lanes` file allows, waiting WAIT seconds at most. It writes "lane N FOLDER" (or "refused") in
    /// `NAME.took` once it knows, what claim_lane said in `NAME.said`, holds its lane until `NAME.release` is there,
    /// then gives its lock back, as a run does at its end.
    final class StandInCheck {
        let process = Process()
        let took: URL, said: URL, release: URL

        init(_ name: String, server: (ci: URL, environment: [String: String]), wait: Int, in scratch: Scratch) throws {
            took = scratch.url("\(name).took"); said = scratch.url("\(name).said"); release = scratch.url("\(name).release")
            let script = """
                source scripts/ci/server/lanes.sh || exit 9
                ci=$1 took=$2 said=$3 release=$4 wait=$5
                candidates=(1)
                [[ $(lane_count "$ci") == 2 ]] && candidates=(1 2)
                if claim_lane "$ci" $$ "$wait" 0.05 "${candidates[@]}" > "$said" 2>&1; then
                    echo "lane $lane $(lane_folder "$ci" "$lane")" > "$took.new" && mv "$took.new" "$took"
                else
                    echo "refused" > "$took.new" && mv "$took.new" "$took"
                    exit 5
                fi
                until [[ -e $release ]]; do sleep 0.05; done
                rm -f "$(lane_folder "$ci" "$lane").lock"
                """
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = ["-c", script, "check", server.ci.path, took.path, said.path, release.path, String(wait)]
            process.currentDirectoryURL = ServerCheckScriptTests.repo
            process.environment = ProcessInfo.processInfo.environment.merging(server.environment) { $1 }
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
        }

        /// What it took, once it knows: "lane N FOLDER" or "refused"; "ended without a word" when its script ended
        /// before it said (lanes.sh missing or broken), which no wait would mend.
        func outcome() async -> String {
            var read = ""
            let look = { read = (try? String(contentsOf: self.took, encoding: .utf8)) ?? ""; return !read.isEmpty }
            _ = await eventually { look() || !self.process.isRunning }
            return look() ? read.trimmingCharacters(in: .whitespacesAndNewlines) : "ended without a word"
        }

        var words: String { (try? String(contentsOf: said, encoding: .utf8)) ?? "" }

        /// Lets it end, as a run that finished: its lane is free again once it has.
        func finish() async {
            FileManager.default.createFile(atPath: release.path, contents: nil)
            _ = await waitForEnd(process)
        }
    }

    /// Two checks started together both run, each in a lane of its own (its own work folder); a third that won't wait
    /// is refused with a line naming who holds each lane; a fourth waits, saying so, and takes the lane the first run
    /// to end gives back.
    @Test func twoChecksRunSideBySideAndAThirdWaitsOrIsRefused() async throws {
        let server = try standInServer(lanes: 2)
        let first = try StandInCheck("first", server: server, wait: 0, in: scratch)
        let second = try StandInCheck("second", server: server, wait: 0, in: scratch)
        let work = server.ci.appendingPathComponent("work").path
        let (one, two) = (await first.outcome(), await second.outcome())
        #expect(Set([one, two]) == ["lane 1 \(work)", "lane 2 \(work)-2"], "\(one) | \(two): \(first.words)\(second.words)")

        let third = try StandInCheck("third", server: server, wait: 0, in: scratch)
        #expect(await third.outcome() == "refused", "\(third.words)")
        #expect(await waitForEnd(third.process) && third.process.terminationStatus == 5)
        let pids = [first.process.processIdentifier, second.process.processIdentifier].sorted()
        for said in ["server-check: refused: no free lane (", "lane 1: another server check (pid ", ") is running in \(work);",
                     "lane 2: another server check (pid ", ") is running in \(work)-2)"] {
            #expect(third.words.contains(said), "\(said): \(third.words)")
        }
        #expect(pids.allSatisfy { third.words.contains("(pid \($0))") }, "\(pids): \(third.words)")

        let fourth = try StandInCheck("fourth", server: server, wait: 3600, in: scratch)
        // Its minutes left aren't matched: 60, or 59 once a second has passed since it started (under load it had).
        let waiting = { fourth.words.hasPrefix("server-check: waiting for a lane, ") && fourth.words.contains(" min more at most (lane 1: another server check") }
        #expect(await eventually { waiting() || !fourth.process.isRunning } && waiting(), "\(fourth.words)")
        #expect(!FileManager.default.fileExists(atPath: fourth.took.path), "it took a lane while both were held")
        await first.finish()
        #expect(await fourth.outcome() == one, "the lane the first run gave back: \(fourth.words)")
        await second.finish()
        await fourth.finish()
        for name in ["work.lock", "work-2.lock"] { #expect(!FileManager.default.fileExists(atPath: server.ci.appendingPathComponent(name).path), "\(name)") }
    }

    /// One lane until the server's `lanes` file says 2 (not there, or anything else: one, as before lanes): the second
    /// check is refused, naming lane 1's run alone.
    @Test func thereIsOneLaneUntilTheServerSaysTwo() async throws {
        for lanes in [nil, 1, 3] as [Int?] {
            let server = try standInServer(lanes: lanes)
            let first = try StandInCheck("first-\(lanes ?? 0)", server: server, wait: 0, in: scratch)
            #expect(await first.outcome() == "lane 1 \(server.ci.path)/work")
            let second = try StandInCheck("second-\(lanes ?? 0)", server: server, wait: 0, in: scratch)
            #expect(await second.outcome() == "refused" && second.words.contains("refused: no free lane (lane 1: another server check") && !second.words.contains("lane 2"), "\(second.words)")
            _ = await waitForEnd(second.process)
            await first.finish()
        }
    }

    /// A lane whose container still runs isn't free, whatever its lock says (a stopped script's container outlives
    /// it): a labelled one holds its lane, an unlabelled one (a run of the script from before lanes) lane 1. A lock
    /// whose process is gone is taken over.
    @Test func aLaneIsBusyWhileItsContainerRunsAndAStaleLockIsTakenOver() async throws {
        let server = try standInServer(lanes: 2)
        let containers = server.ci.appendingPathComponent("containers"), work = server.ci.appendingPathComponent("work").path
        // A pid nothing has: a process that has ended.
        let gone = try bash(["-c", "echo $$"]).said.trimmingCharacters(in: .whitespacesAndNewlines)
        for lock in ["work.lock", "work-2.lock"] { try "\(gone)\n".write(to: server.ci.appendingPathComponent(lock), atomically: true, encoding: .utf8) }

        try "abc123 2\n".write(to: containers, atomically: true, encoding: .utf8)
        let first = try StandInCheck("first", server: server, wait: 0, in: scratch)
        #expect(await first.outcome() == "lane 1 \(work)", "\(first.words)")
        let second = try StandInCheck("second", server: server, wait: 0, in: scratch)
        #expect(await second.outcome() == "refused", "\(second.words)")
        #expect(second.words.contains("lane 2: a container of an earlier run still runs (abc123): scripts/ci/server-check.sh --stop ends it"), "\(second.words)")
        _ = await waitForEnd(second.process)
        await first.finish()

        try "def456 \n".write(to: containers, atomically: true, encoding: .utf8)
        let third = try StandInCheck("third", server: server, wait: 0, in: scratch)
        #expect(await third.outcome() == "lane 2 \(work)-2", "an unlabelled container is lane 1's: \(third.words)")
        await third.finish()
    }

    /// What a lane's test containers may take: 12 cpus and 24g alone, half the cores and 20g each when there are two.
    @Test func eachOfTwoLanesHasHalfTheCores() throws {
        for (call, said) in [("lane_limits 1 20", "12 24g"), ("lane_limits 2 20", "10 20g"), ("lane_limits 2 8", "4 20g"), ("lane_limits 2 1", "1 20g")] {
            #expect(try bash(["-c", "source scripts/ci/server/lanes.sh && \(call)"]).said == "\(said)\n", "\(call)")
        }
    }

    /// Lane 2's run shares nothing a run writes with lane 1's: its own checkout (and build folder), lock, dependency
    /// cache, seccomp profile, logs and container label; half the cores, a width no wider, and --nice kept. A lane the
    /// server doesn't have, and a wait it doesn't take, are refused before ssh.
    @Test func laneTwoSharesNothingARunWritesWithLaneOne() throws {
        let ssh = try standInSSH()
        let ran = try bash(["scripts/ci/server-check.sh", "--dry-run", "--lane", "2", "--nice", "10", "--wait", "5", "core"], environment: ["SSH": ssh.program])
        #expect(ran.status == 0, "\(ran.said)")
        #expect(ran.said.contains("bash -s -- --nice 10 --width 12 --wait 5 --lane 2 "), "\(ran.said)")
        for said in ["lane 2 of 2: lock /home/vsci/ci/work-2.lock (waits up to 5 min, then is refused", "server-check: lane 2 of 2: /home/vsci/ci/work-2\n",
                     "server-check: logs: ci/logs/", "/lane-2\n", "git -C /home/vsci/ci/work-2 checkout -q --force --detach ",
                     "kept when /home/vsci/ci/work-2/.build/server-check-built-at says /home/vsci/ci/work-2, else set aside as /home/vsci/ci/build-set-aside-2-DATE",
                     "server-check: 12 tests at once is more than this lane's 10 cpus: 10 at once",
                     "at nice 10, 10 tests at once, 10 cpus and 20g (lane 2 of 2);"] {
            #expect(ran.said.contains(said), "\(said): \(ran.said)")
        }
        let containers = ran.said.components(separatedBy: "\n").filter { $0.contains("podman run") }
        #expect(containers.count == 2, "the resolve and core's tests: \(ran.said)")
        for line in containers {
            #expect(line.contains(" --label vsci-ci-lane=2 ") && line.contains(" -v /home/vsci/ci/work-2:/home/vsci/ci/work-2:rw ")
                    && line.contains(" -v vsci-ci-cache-2:/cache ") && line.contains(" -w /home/vsci/ci/work-2 "), "\(line)")
        }
        let tests = try #require(containers.last)
        #expect(tests.contains(" nice -n 10 podman run ") && tests.contains(" --security-opt seccomp=/home/vsci/ci/seccomp-no-userns-2.json --cpus=10 --memory=20g ")
                && tests.contains("-e SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=10 "), "\(tests)")
        // Nothing of lane 1's: its folder, its lock, its cache volume, its profile.
        for other in ["/home/vsci/ci/work ", "/home/vsci/ci/work:", "/home/vsci/ci/work/", "work.lock", "vsci-ci-cache:", "seccomp-no-userns.json", "vsci-ci-lane=1"] {
            #expect(!ran.said.contains(other), "\(other): \(ran.said)")
        }
        for (arguments, said) in [(["--lane", "3"], "--lane takes 1 or 2"), (["--lane"], "--lane takes 1 or 2"), (["--wait", "121"], "--wait takes 0 to 120 minutes"),
                                  (["--wait", "x"], "--wait takes 0 to 120 minutes")] {
            let refused = try bash(["scripts/ci/server-check.sh"] + arguments, environment: ["SSH": ssh.program])
            #expect(refused.status == 2 && refused.said.contains(said), "\(arguments): \(refused.said)")
        }
        #expect(!FileManager.default.fileExists(atPath: ssh.mark), "a dry run or a refusal started ssh")
        // The server side alone, without lanes.sh ahead of it on stdin (an old server-check.sh's way), says what it lacks.
        let alone = try bash(["-c", "/bin/bash -s -- \(String(repeating: "a", count: 40)) core < scripts/ci/server/vsci-run.sh"], environment: ["HOME": scratch.url("home").path])
        #expect(alone.status == 2 && alone.said.contains("no scripts/ci/server/lanes.sh"), "\(alone.said)")
    }

    /// Each group runs the `v2 linux` job's own scripts/test.sh options.
    @Test func theGroupsAreTheLinuxJobs() throws {
        let workflow = try String(contentsOf: Self.repo.appendingPathComponent(".github/workflows/v2-linux.yml"), encoding: .utf8)
        var jobs: [String: String] = [:], job = ""
        for line in workflow.components(separatedBy: "\n") {
            if line.hasPrefix("  "), !line.hasPrefix("   "), line.hasSuffix(":") { job = line.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ":", with: "") }
            if let range = line.range(of: "run: bash scripts/test.sh ") { jobs[job] = String(line[range.upperBound...]).replacingOccurrences(of: "'", with: "") }
            // Core's shards (scripts/ci/core-shard.sh): the job's options are that script's Linux line without the
            // shard's own --skip; the server's core group runs them whole, every shard's suites at once.
            if line.contains("run: bash scripts/ci/core-shard.sh linux ") {
                let script = try String(contentsOf: Self.repo.appendingPathComponent("scripts/ci/core-shard.sh"), encoding: .utf8)
                let own = try #require(script.components(separatedBy: "\n").first { $0.contains("linux) exec bash scripts/test.sh ") }, "core-shard.sh has no Linux line")
                let options = own.components(separatedBy: "exec bash scripts/test.sh ")[1].components(separatedBy: " ;;")[0]
                jobs[job] = options.replacingOccurrences(of: #" --skip "$skip""#, with: "").replacingOccurrences(of: "'", with: "")
            }
        }
        #expect(Set(jobs.keys) == ["platform", "core", "pages", "host"], "\(jobs)")
        for (group, options) in jobs {
            let ours = try bash(["-c", "source scripts/ci/server/lib.sh && group_options \(group)"]).said
                .components(separatedBy: "\n").filter { !$0.isEmpty }.joined(separator: " ")
            #expect(ours == options, "\(group): \(ours) vs the workflow's \(options)")
        }
    }
}
