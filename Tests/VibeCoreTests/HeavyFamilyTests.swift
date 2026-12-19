import Foundation
import Testing
@testable import VibeCore

#if os(Linux)
/// vs-heavy's supervisor on Linux knows its run's processes by their start in kernel ticks. By ps's start text, worked
/// out from a boot time that moves with the wall clock, a process was dropped at one look and "new" at the next once the
/// clock was stepped: a hung run never stalled, and a stop missed a helper whose parent had gone (2026-12-04, in a
/// merge's full run: `StallWatchTests.vsHeavyStoppingARunEndsAGrandchildInAGroupOfItsOwn`, twice).
///
/// Each test is a real run (COMMAND, its child, that child's helper in a group of its own) under a stand-in process
/// table (`VIBESWITCHER_HEAVY_PROC`) that gives every process another start text at each look, as a clock stepped
/// between all of them would. It writes a line a look, which the tests wait on: no test waits for the clock.
struct HeavyFamilyTests {
    let temp = Scratch()

    /// A look the supervisor took: each process of the run in it, as the stand-in gave it.
    struct Look {
        struct Member { var pid: pid_t, parent: pid_t, line: String }
        var members: [String: Member] = [:]
        /// Whether the supervisor then took the run to have made progress (it touched its `.active` note): nil at the
        /// last look, not yet known.
        var busy: Bool?
    }

    /// A run under the stand-in table, in a folder of its own.
    final class Run {
        let folder: URL
        let process: Process
        init(folder: URL, process: Process) { (self.folder, self.process) = (folder, process) }

        var output: String { (try? String(contentsOf: folder.appendingPathComponent("out"), encoding: .utf8)) ?? "" }
        /// Its last line, which vs-heavy writes once the run's tree is gone.
        var ended: Bool { output.contains(": ended: ") }

        /// A file the run or its stand-in table waits for or reads.
        func set(_ name: String, _ text: String = "") throws {
            try Data(text.utf8).write(to: folder.appendingPathComponent(name), options: .atomic)
        }

        /// How the stand-in gives `who`'s stat line from its next look on: "true", "other" (the same pid with other
        /// ticks: given again) or "broken" (cut short: can't be parsed).
        func give(_ who: String, _ line: String) throws { try set(who + ".line", line) }

        var looks: [Look] {
            let text = (try? String(contentsOf: folder.appendingPathComponent("looks"), encoding: .utf8)) ?? ""
            // Only whole lines. Each starts with what the look before came to.
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map { $0.split(separator: " ").map(String.init) }
            return lines.indices.map { index in
                var look = Look(busy: index + 1 < lines.count ? lines[index + 1].first == "busy" : nil)
                for field in lines[index].dropFirst() {
                    let parts = field.split(separator: ":").map(String.init)
                    if parts.count == 4, let pid = pid_t(parts[1]), let parent = pid_t(parts[2]) {
                        look.members[parts[0]] = Look.Member(pid: pid, parent: parent, line: parts[3])
                    }
                }
                return look
            }
        }

        /// Waits for `count` looks in a row that `matches`, the supervisor done with each (one more was taken), and
        /// returns them; nil when the run ended first, or never.
        func looks(_ count: Int, _ matches: @escaping (Look) -> Bool) async -> [Look]? {
            var found: [Look]?
            _ = await eventually {
                let looks = self.looks.filter { $0.busy != nil }
                if let first = looks.firstIndex(where: matches), looks.count >= first + count { found = Array(looks[first ..< first + count]) }
                return found != nil || !self.process.isRunning
            }
            return found
        }
    }

    /// COMMAND: starts its child, which starts the helper (a group of its own) once there's a file "helper" and goes once
    /// there's a file "part"; then sleeps. The helper ignores TERM if there's a file "deaf".
    /// None of them holds what it inherited past its outputs: Foundation takes a process to run on while a descendant
    /// holds its end of a socket, so a helper that outlived a run made the run look hung for the helper's whole sleep.
    /// They sleep past any wait here, so none ends by itself and reads as signalled.
    static let command = """
        use POSIX; my $dir = shift; m{(\\d+)$} && $1 > 2 && POSIX::close($1) for glob("/dev/fd/*");
        sub await { select(undef, undef, undef, 0.02) until -e "$dir/$_[0]" }
        unless (my $parent = fork) {
            await("helper");
            unless (my $helper = fork) { setpgrp(0, 0); $SIG{TERM} = "IGNORE" if -e "$dir/deaf"; sleep \(3 * Int(hangGuard)); POSIX::_exit(0) }
            await("part"); POSIX::_exit(0);
        }
        wait; sleep \(3 * Int(hangGuard));
        """

    /// The stand-in for ps: /bin/ps's rows, each with another start text than at the look before. The run's processes it
    /// finds by whose child each is (the supervisor is its own parent), gives each a stat line with no CPU used (what the
    /// looks see is then only what they take each process for), and notes the look before: its supervisor touched
    /// `.active` (whose time this sets back) or not.
    static let ps = #"""
        #!/usr/bin/perl
        use strict; use warnings;
        my $dir = $0 =~ s{/[^/]*$}{}r;
        my $active = "ACTIVE";
        sub text { open(my $in, "<", "$dir/$_[0]") or return undef; local $/; my $text = <$in>; $text }
        sub put { my ($name, $text) = @_; open(my $to, ">", "$dir/$name.new") or die; print $to $text; close $to; rename("$dir/$name.new", "$dir/$name") or die }
        my $busy = ((stat($active))[9] // 1000) != 1000;
        utime(1000, 1000, $active);
        my $number = (() = (text("looks") // "") =~ /\n/g) + 1;
        my @rows = grep { $_->[0] != $$ && $_->[1] != $$ } map { [split] } do { open(my $real, "-|", "/bin/ps", @ARGV) or die; <$real> };
        # The parent goes by itself, once the supervisor has seen its helper: at the look before.
        put("part", "") if defined text("part.seen") && defined text("helper.pid");
        my %who = map { $_ => text("$_.pid") } qw(command parent helper);
        my $above = getppid();
        for my $name (qw(command parent helper)) {
            unless (defined $who{$name}) {
                my ($row) = grep { defined $above && $_->[1] == $above } @rows;
                if ($row) { $who{$name} = $row->[0]; put("$name.pid", $row->[0]); }
            }
            $above = $who{$name};
        }
        # A clock put back may give two processes one start text: the same at every look.
        $number = 0 if defined text("steady");
        my $line = $busy ? "busy" : "quiet";
        # Once COMMAND has gone, the stranger is in a group of that number.
        my $gone = defined $who{command} && !grep { $_->[0] == $who{command} } @rows;
        $who{stranger} = $gone ? text("stranger.pid") : undef;
        for my $name (qw(command parent helper stranger)) {
            my ($row) = grep { defined $who{$name} && $_->[0] == $who{$name} } @rows or next;
            my $pid = $row->[0];
            $row->[2] = $who{command} if $name eq "stranger";
            open(my $in, "<", "/proc/$pid/stat") or next;
            my $stat = <$in> // next;
            my ($head, $rest) = $stat =~ /^(.*\)) (.*)$/s or die;
            my @fields = split " ", $rest;
            my $given = text("$name.line") // "true";
            # User and system time, and the start.
            @fields[11, 12] = (0, 0);
            $fields[2] = $row->[2] if $name eq "stranger";
            $fields[19] += 1 if $given eq "other";
            $#fields = 5 if $given eq "broken";
            mkdir "$dir/$pid";
            put("$pid/stat", "$head @fields\n");
            $line .= " $name:$pid:$row->[1]:$given";
        }
        open(my $looks, ">>", "$dir/looks") or die;
        print $looks "$line\n";
        close $looks;
        printf "%s %s %s %s Fri Dec  4 %02d:%02d:%02d 2026\n", @$_[0 .. 3], $number / 3600 % 24, $number / 60 % 60, $number % 60 for @rows;
        """#

    /// Starts the run under `vs-heavy arguments`, with `files` there before it starts (`Run.set`).
    func start(_ arguments: [String], files: [String: String] = [:]) throws -> Run {
        let folder = temp.url("run"), locks = folder.appendingPathComponent("locks").path
        try FileManager.default.createDirectory(atPath: locks, withIntermediateDirectories: true)
        let ps = folder.appendingPathComponent("ps")
        try Self.ps.replacingOccurrences(of: "ACTIVE", with: locks + "/test-build.lock.active").write(to: ps, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ps.path)
        for (name, text) in files { try Data(text.utf8).write(to: folder.appendingPathComponent(name)) }
        let process = try TestLockTests.runVsHeavy(["--as", "family"] + arguments + ["/usr/bin/perl", "-e", Self.command, folder.path],
                                                   lockDirectory: locks, output: folder.appendingPathComponent("out").path,
                                                   environment: [TestLock.sampleVariable: "0.1", "VIBESWITCHER_HEAVY_LOAD": "1", "VIBESWITCHER_HEAVY_PROC": folder.path])
        return Run(folder: folder, process: process)
    }

    /// Ends whatever a test left of its run: vs-heavy's status, nil when it wasn't seen to end (Foundation on Linux traps
    /// when asked for that one's, which ends the whole test run).
    func end(_ run: Run) async -> Int32? {
        // First a helper left alive, when the test means it to be or a check failed: nothing else ends it.
        if run.ended, let helper = run.looks.last?.members["helper"]?.pid, kill(helper, 0) == 0 { kill(helper, SIGKILL) }
        kill(run.process.processIdentifier, SIGTERM)
        return await exited(run.process) ? run.process.terminationStatus : nil
    }

    /// The run as it stands once its helper's parent has gone: the helper's pid. `line` is what the looks are then given
    /// for it.
    func orphaned(_ run: Run, given line: String = "true") async throws -> pid_t {
        try run.set("helper")
        let with = try #require(await run.looks(2) { $0.members["helper"] != nil }, "\(run.output)")
        let helper = try #require(with.first?.members["helper"])
        try run.set("part")
        let alone: (Look) -> Bool = { $0.members["helper"].map { $0.parent != helper.parent } ?? false }
        _ = try #require(await run.looks(2, alone), "\(run.output)")
        if line != helper.line {
            try run.give("helper", line)
            _ = try #require(await run.looks(2) { $0.members["helper"]?.line == line }, "\(run.output)")
        }
        #expect(kill(helper.pid, 0) == 0)
        return helper.pid
    }

    /// The bug itself: one live process, its start text another at each look and its ticks the same, is one member, not
    /// "new" (progress) at every other look.
    @Test func aProcessIsOneMemberAcrossLooksThoughItsStartTextMoves() async throws {
        let run = try start(["--stall", "off"])
        // The first look only sets where it starts from, and the child may come after it.
        let looks = await run.looks(10) { $0.members["parent"] != nil }
        #expect(looks?.dropFirst().map(\.busy) == Array(repeating: false, count: 9), "\(run.output)")
        #expect(await end(run) == 128 + SIGTERM, "\(run.output)")
    }

    /// A pid given again (the same pid, other ticks) is a new process: progress once, at the look that finds it.
    @Test func aPidGivenAgainIsANewMember() async throws {
        let run = try start(["--stall", "off"])
        _ = await run.looks(2) { $0.members["parent"] != nil }
        try run.give("parent", "other")
        let looks = await run.looks(6) { $0.members["parent"]?.line == "other" }
        #expect(looks?.map(\.busy) == [true, false, false, false, false, false], "\(run.output)")
        #expect(await end(run) == 128 + SIGTERM, "\(run.output)")
    }

    /// A stat line that can't be parsed is no progress: not while it can't (a member's, or that of a process first seen
    /// so), nor when a member's can again. The process first seen so is new once, when its line is first read.
    @Test func aStatLineThatCantBeParsedIsNoProgress() async throws {
        let run = try start(["--stall", "off"], files: ["helper.line": "broken"])
        _ = await run.looks(2) { $0.members["parent"] != nil }
        try run.give("parent", "broken")
        let member = await run.looks(4) { $0.members["parent"]?.line == "broken" }
        #expect(member?.map(\.busy) == [false, false, false, false], "\(run.output)")
        try run.give("parent", "true")
        let again = await run.looks(4) { $0.members["parent"]?.line == "true" && $0.members["helper"] == nil }
        #expect(again != nil, "\(run.output)")
        try run.set("helper")
        let first = await run.looks(4) { $0.members["helper"] != nil }
        #expect(first?.map(\.busy) == [false, false, false, false], "\(run.output)")
        try run.give("helper", "true")
        let read = await run.looks(4) { $0.members["helper"]?.line == "true" }
        #expect(read?.map(\.busy) == [true, false, false, false], "\(run.output)")
        #expect(await end(run) == 128 + SIGTERM, "\(run.output)")
    }

    /// A run that makes no progress is stopped at --stall though its processes' start text moves at every look, and the
    /// stop reaches its helper, in a group of its own with its parent gone.
    @Test func aStalledRunIsStoppedThoughItsStartTextMoves() async throws {
        let run = try start(["--stall", "2s"], files: ["helper": "", "part.seen": ""])
        // 2 s is 20 looks at most: 600 without a stall is never (a look on a starved machine takes longer, so there are fewer).
        #expect(await eventually { run.ended || run.looks.count > 600 })
        #expect(run.ended, "no stall in \(run.looks.count) looks: \(run.output)")
        #expect(run.output.contains("vs-heavy: family: no progress for ") && run.output.contains("(--stall), stopped with everything it started (exit 125)."), "\(run.output)")
        let helpers = run.looks.compactMap { $0.members["helper"] }
        #expect(helpers.last.map { $0.parent != helpers.first?.parent && kill($0.pid, 0) != 0 } == true, "the helper outlived its run, or its parent never went: \(helpers)")
        #expect(await end(run) == 125, "\(run.output)")
    }

    /// A stop reaches a descendant in a group of its own whose parent has gone, though its start text moved since: its
    /// stat line read, cut short once it was alone, or never once read.
    @Test(arguments: [("true", "true"), ("true", "broken"), ("broken", "broken")])
    func aStopReachesAHelperWhoseParentHasGone(first: String, then: String) async throws {
        let run = try start(["--stall", "off"], files: ["helper.line": first])
        let helper = try await orphaned(run, given: then)
        kill(run.process.processIdentifier, SIGTERM)
        #expect(await eventually { run.ended })
        #expect(kill(helper, 0) != 0, "the helper outlived its run: \(run.output)")
        #expect(await end(run) == 128 + SIGTERM, "\(run.output)")
    }

    /// Only the run's own processes are signalled: one with the pid a member had and other ticks, no child of the run's,
    /// is another process, and a stop leaves it alone, though its start text is the member's (the clock was put back
    /// meanwhile): by the text, it was signalled.
    @Test(arguments: ["true", "broken"])
    func aStopLeavesAnotherProcessWithAMembersPidAlone(first: String) async throws {
        let run = try start(["--stall", "off"], files: ["helper.line": first, "steady": ""])
        let helper = try await orphaned(run, given: "other")
        kill(run.process.processIdentifier, SIGTERM)
        #expect(await eventually { run.ended })
        #expect(kill(helper, 0) == 0, "a process that isn't the run's was signalled: \(run.output)")
        #expect(await end(run) == 128 + SIGTERM, "\(run.output)")
    }

    /// When ps doesn't answer at a stop, what's signalled is what an earlier look left: each still by its start, read again
    /// then. The helper is reached, and left alone once its pid is another process's.
    @Test(arguments: [false, true])
    func aStopWithoutPsSignalsOnlyTheSameProcess(givenAgain: Bool) async throws {
        let run = try start(["--stall", "off"])
        let helper = try await orphaned(run)
        // No ps to start: each look from here on fails, which counts as progress, so `.active` (set back by the stand-in
        // at each look) is touched, and no look is left that could read the helper's other start.
        let active = run.folder.appendingPathComponent("locks/test-build.lock.active").path
        try FileManager.default.removeItem(at: run.folder.appendingPathComponent("ps"))
        #expect(await eventually {
            ((try? FileManager.default.attributesOfItem(atPath: active))?[.modificationDate] as? Date).map { $0.timeIntervalSince1970 > 1000 } ?? false
        })
        if givenAgain {
            let stat = "\(helper)/stat"
            var fields = try String(contentsOf: run.folder.appendingPathComponent(stat), encoding: .utf8).split(separator: " ").map(String.init)
            // Field 22, its start.
            fields[21] = String(try #require(Int(fields[21])) + 1)
            try run.set(stat, fields.joined(separator: " "))
        }
        kill(run.process.processIdentifier, SIGTERM)
        #expect(await eventually { run.ended })
        if givenAgain { #expect(kill(helper, 0) == 0, "a process that isn't the run's was signalled: \(run.output)") } else {
            #expect(await eventually { kill(helper, 0) != 0 }, "the helper outlived its run: \(run.output)")
        }
        #expect(await end(run) == 128 + SIGTERM, "\(run.output)")
    }

    /// The state of process `pid` ("S" asleep, "T" stopped, "Z" ended and not waited for).
    static func state(_ pid: pid_t) -> Character? {
        (try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8))?.components(separatedBy: ") ").last?.first
    }

    /// COMMAND ends by itself just as the stop comes: its status is taken before anything is signalled, so already the
    /// first signal leaves a group given its number since alone.
    @Test func aStopAsCommandEndsLeavesAGroupGivenItsNumberAlone() async throws {
        let stranger = Process()
        stranger.executableURL = URL(fileURLWithPath: "/bin/sleep")
        stranger.arguments = ["\(3 * Int(hangGuard))"]
        try stranger.run()
        defer { kill(stranger.processIdentifier, SIGKILL); await waitForEnd(stranger) }
        let run = try start(["--stall", "off"], files: ["stranger.pid": "\(stranger.processIdentifier)"])
        let look = try #require(await run.looks(1) { $0.members["parent"] != nil }?.first, "\(run.output)")
        let command = try #require(look.members["command"]), parent = try #require(look.members["parent"])
        // Both happen while the supervisor (COMMAND's parent) stands still.
        kill(command.parent, SIGSTOP)
        #expect(await eventually { Self.state(command.parent) == "T" })
        // The child first, which COMMAND waits for: none of the group is left but COMMAND.
        kill(parent.pid, SIGKILL)
        #expect(await eventually { Self.state(parent.pid) == nil })
        kill(command.pid, SIGKILL)
        #expect(await eventually { Self.state(command.pid) == "Z" })
        kill(command.parent, SIGTERM)
        kill(command.parent, SIGCONT)
        #expect(await eventually { run.ended })
        #expect(run.looks.contains { $0.members["stranger"] != nil })
        #expect(Self.state(stranger.processIdentifier) == "S", "a process that isn't the run's was signalled: \(run.output)")
        #expect(await end(run) == 128 + SIGTERM, "\(run.output)")
    }

    /// COMMAND's number is the run's only while COMMAND or its group is there: a process in a group given the same number
    /// since, while the stop waits for a helper that ignores TERM, isn't killed with that helper.
    @Test func aStopLeavesAGroupGivenCommandsNumberAlone() async throws {
        let stranger = Process()
        stranger.executableURL = URL(fileURLWithPath: "/bin/sleep")
        stranger.arguments = ["\(3 * Int(hangGuard))"]
        try stranger.run()
        defer { kill(stranger.processIdentifier, SIGKILL); await waitForEnd(stranger) }
        let run = try start(["--stall", "off"], files: ["deaf": "", "stranger.pid": "\(stranger.processIdentifier)"])
        let helper = try await orphaned(run)
        kill(run.process.processIdentifier, SIGTERM)
        #expect(await eventually { run.ended })
        #expect(kill(helper, 0) != 0, "the helper outlived its run: \(run.output)")
        #expect(run.looks.contains { $0.members["stranger"] != nil })
        // Its state, as a killed one is a zombie until it's waited for.
        #expect(Self.state(stranger.processIdentifier) == "S", "a process that isn't the run's was signalled: \(run.output)")
        #expect(await end(run) == 128 + SIGTERM, "\(run.output)")
    }
}
#endif
