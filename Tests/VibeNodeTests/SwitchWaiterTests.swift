import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// The pending switch's waiting command line and what follows its end (the blind check of 2026-12-05): its approval ends
/// once it is gone before a handover, and every lead is told to start workers again; a failed look is looked past for a
/// while, an ended approval isn't; and `update` on the Mac asks only the switch for a build installed already.
@Suite(.timeLimit(.minutes(2)))
struct SwitchWaiterTests {
    static let (a, b) = (String(repeating: "a", count: 40), String(repeating: "b", count: 40))

    @Test func aWaiterGoneEndsTheSwitchAndTheLeadsAreToldToStartWorkersAgain() throws {
        let clock = PendingSwitchTests.Clock()
        let told = Locked<[String]>([])
        let ended = Locked<[PendingSwitch.Phase]>([])
        let runs = Locked(true)
        let pending = PendingSwitches(file: nil, now: { clock.now }, tell: { line in told.mutate { $0.append(line) } }, vouch: nil,
                                      ended: { record in ended.mutate { $0.append(record.phase) } },
                                      runs: { pid, start in pid == 4242 && start == 7 && runs.value })
        let waiter = Platform.Processes.Link(pid: 4242, parent: 1, startTicks: 7, terminal: nil)
        _ = try pending.approve(commit: Self.b, action: UUID().uuidString.lowercased(), from: Self.a, within: 3600, waiter: waiter).get()
        pending.installed()
        clock.advance(600)
        #expect(pending.shown()?.state == "installed" && told.value.count == 1, "\(told.value)")
        // The command line ends (or its pid is another process's now).
        runs.value = false
        #expect(pending.shown()?.state == "failed", "\(String(describing: pending.current))")
        #expect(told.value.count == 2 && told.value[1].contains("won't happen") && told.value[1].contains("pid 4242")
                && told.value[1].contains("Start workers as usual") && told.value[1].contains("vibeswitcher update"), "\(told.value)")
        #expect(ended.value == [.failed])
        if case .refused = pending.bound(kind: "build.switch", args: ["commit": .string(Self.b), "pending": .string(pending.current!.action)]) {} else {
            Issue.record("a switch under an ended approval was taken")
        }

        // In its handover the switch isn't ended for its waiter: the new build's start says how it went.
        runs.value = true
        _ = try pending.approve(commit: Self.b, action: UUID().uuidString.lowercased(), from: Self.a, within: 3600, waiter: waiter).get()
        pending.installed()
        pending.handingOver(Self.b)
        runs.value = false
        #expect(pending.shown()?.state == "switching")
        pending.started(running: Self.b)
        #expect(pending.current?.phase == .switched)

        // With no waiter known, it isn't ended for one.
        _ = try pending.approve(commit: Self.b, action: UUID().uuidString.lowercased(), from: Self.a, within: 3600).get()
        #expect(pending.shown()?.state == "approved")
    }

    /// A process the test runs is found running, and not once it has ended.
    @Test func aProcessIsRunningUntilItEnds() async throws {
        // Off the pool: the wait for its end blocks.
        try await offPool {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/cat")
            let input = Pipe()
            process.standardInput = input
            process.standardOutput = FileHandle.nullDevice
            try process.run()
            let link = try #require(Platform.Processes.link(process.processIdentifier))
            #expect(PendingSwitches.processRuns(link.pid, link.startTicks))
            #expect(!PendingSwitches.processRuns(link.pid, link.startTicks &+ 1), "another start is another process")
            try input.fileHandleForWriting.close()
            process.waitUntilExit()
            #expect(!PendingSwitches.processRuns(link.pid, link.startTicks))
        }
    }

    /// `update` approves from `current`'s command line, then becomes the new build's by `execv`: the same process to the
    /// node, its start unchanged, so the approval isn't ended for it.
    @Test func aProcessIsTheSameAfterItsExec() async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "read line; exec /bin/cat"]
        let input = Pipe()
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        let before = try #require(Platform.Processes.link(process.processIdentifier))
        try input.fileHandleForWriting.write(contentsOf: Data("go\n".utf8))
        let execd = await eventually(timeout: 30) { Platform.Processes.executable(process.processIdentifier)?.hasSuffix("/cat") == true }
        #expect(execd, "the shell never became cat: \(String(describing: Platform.Processes.executable(process.processIdentifier)))")
        #expect(PendingSwitches.processRuns(before.pid, before.startTicks), "after its exec: \(String(describing: Platform.Processes.link(before.pid)))")
        try input.fileHandleForWriting.close()
        await offPool { process.waitUntilExit() }
        #expect(!PendingSwitches.processRuns(before.pid, before.startTicks))
    }

    /// The wait looks past a node that doesn't answer for `patience`, not past an ended approval.
    @Test func theWaitLooksPastANodeThatDoesntAnswerForAWhile() {
        let clock = PendingSwitchTests.Clock()
        let deadline = clock.now.addingTimeInterval(3600)
        var looks = 0
        var lines: [String] = []
        // Two failed looks (a server restarting), then quiet.
        let quiet = QuietWait.run(until: deadline, every: 5, patience: 60, look: {
            looks += 1
            return looks <= 2 ? .failure(StartRefusal("the node didn't answer")) : .success([])
        }, pause: { clock.advance($0) }, now: { clock.now }, say: { lines.append($0) })
        #expect(quiet == .quiet && looks == 3 && lines.count == 1, "\(quiet) \(looks) \(lines)")
        // Failing longer than that: stopped.
        looks = 0
        let stopped = QuietWait.run(until: deadline, every: 5, patience: 60, look: {
            looks += 1
            return .failure(StartRefusal("the node didn't answer"))
        }, pause: { clock.advance($0) }, now: { clock.now }, say: { _ in })
        #expect(stopped == .stopped("the node didn't answer") && looks == 13, "\(stopped) \(looks)")
        // An ended approval: at once.
        looks = 0
        let ended = QuietWait.run(until: deadline, every: 5, patience: 60, final: { $0.text.contains("cancelled") }, look: {
            looks += 1
            return .failure(StartRefusal("the switch was cancelled"))
        }, pause: { clock.advance($0) }, now: { clock.now }, say: { _ in })
        #expect(ended == .stopped("the switch was cancelled") && looks == 1)
    }

    /// The blind check: after an install whose wait ended, `update` from the user's `vibeswitcher` (the installed build's,
    /// `current` having moved at the install) was refused by the installer's checks ("is installed"); now it asks only
    /// the switch. MacUpdate's own path needs a pinned Mac node and its running host: this is its decision.
    @Test func updateOnTheMacAsksOnlyTheSwitchForItsOwnInstalledBuild() {
        #expect(UpdateInstall.macStep(target: Self.b, running: Self.a, own: Self.b) == .switchOnly)
        #expect(UpdateInstall.macStep(target: Self.b, running: Self.a, own: Self.a) == .install)
        #expect(UpdateInstall.macStep(target: Self.a, running: Self.a, own: Self.a) == .runsAlready)
        #expect(UpdateInstall.macStep(target: Self.b, running: Self.b, own: Self.a) == .runsAlready)
    }
}
