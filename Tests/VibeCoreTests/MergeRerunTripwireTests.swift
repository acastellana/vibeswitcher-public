import Foundation
import Testing
@testable import VibeCore

/// The test home tripwire's stop (v2's scripts/test.sh and HomeTripwire: the test process's home moved, or the
/// tripwire wasn't armed) ends the run with a line that starts `TRIPWIRE:` or says `HOME TRIPWIRE NOT ARMED`, exit 70.
/// A merge's rerun after it would run the failing tests only, or skip the suites that passed (the one that moved the
/// home among them), and pass: the stop is the failure, with no rerun. Found by a blind check on 2026-11-29.
struct MergeRerunTripwireTests {
    static let line = "TRIPWIRE: the test process's home moved (was /scratch/home, now /elsewhere): stopped, exit 70."
    /// What merge's own run adds when the test command exits 70 without the line (`MergeRerun.tripwireExitLine`).
    static let exited = "TRIPWIRE: the test command exited 70, the test home tripwire's stop, without its line."
    static let unarmed = "scripts/test.sh: HOME TRIPWIRE NOT ARMED: no test may run."

    /// A run that ended, one test failing: without the tripwire's line, a filtered rerun of `flaky()`.
    static let ended = MergeGateTests.failure
    static let again = "✔ Test flaky() passed after 0.010 seconds.\n✔ Test run with 1 test passed after 0.010 seconds."

    /// A merge of add-b whose `scripts/test.sh` prints `output` and exits `status` the first time, and passes after.
    func merge(_ output: String, status: Int32) throws -> (gate: MergeGateTests, root: String, said: String, failed: Bool) {
        let gate = MergeGateTests()
        let root = try gate.repo()
        try gate.commit(["scripts/test.sh": """
            #!/bin/bash
            echo "run $*" >> \(RecentProjects.shellQuote(gate.runs))
            if [[ "$*" == *--list-tests* ]]; then
                printf '%s\\n' \(MergeRerunSelectionTests.inventory.map(RecentProjects.shellQuote).joined(separator: " "))
                exit 0
            fi
            if [[ -e "$HOME/ran" ]]; then
                printf '%s\\n' \(Self.again.components(separatedBy: "\n").map(RecentProjects.shellQuote).joined(separator: " "))
                exit 0
            fi
            touch "$HOME/ran"
            printf '%s\\n' \(output.components(separatedBy: "\n").map(RecentProjects.shellQuote).joined(separator: " "))
            exit \(status)
            """], in: root, "a test command the tripwire stops")
        let runtime = FakeRuntime()
        let lead = try gate.lead(root, runtime)
        gate.configure(lead, ["test_command": "bash scripts/test.sh"])
        try gate.audited(lead, runtime, root: root)
        let merged = lead.call("merge", ["task": "add-b"])
        return (gate, root, merged.text, merged.isError)
    }

    /// Failed once, never run again, and the tripwire's line is the reason: in the merge's answer and the setback.
    func stopsTheMerge(_ output: String, status: Int32, reason: String) throws {
        let (gate, root, said, failed) = try merge(output, status: status)
        #expect(failed, "\(said)")
        #expect(gate.ran() == ["run "], "\(gate.ran())")
        #expect(said.contains(reason), "\(said)")
        let task = try #require(BoardStore(root: root).load().task("add-b"))
        #expect(task.merged == nil && task.status == .failed)
        #expect(task.setback?.reason.contains(reason) == true, "\(String(describing: task.setback))")
        #expect(gate.ledger(root).reruns.isEmpty && gate.ledger(root).flakes.isEmpty)
    }

    @Test func aRunThatEndsOnTheTripwiresLineIsFailedWithoutARerun() throws {
        try stopsTheMerge(Self.ended + "\n" + Self.line, status: 70, reason: Self.line)
    }

    @Test func aRunTheTripwireStoppedPartwayIsNotResumed() throws {
        try stopsTheMerge(MergeRerunSelectionTests.stopped + "\n" + Self.line, status: 70, reason: Self.line)
    }

    @Test func anUnarmedTripwireIsFailedWithoutARerun() throws {
        try stopsTheMerge(Self.ended + "\n" + Self.unarmed, status: 70, reason: Self.unarmed)
    }

    /// The line alone decides, whatever the exit code: a wrapper may change the code.
    @Test func theTripwiresLineStopsTheMergeWhateverTheExitCode() throws {
        try stopsTheMerge(Self.ended + "\n" + Self.line, status: 1, reason: Self.line)
    }

    /// Exit 70 alone decides too: the line may be lost with the process the tripwire killed.
    @Test func exit70WithoutTheLineIsFailedWithoutARerun() throws {
        try stopsTheMerge(Self.ended, status: 70, reason: Self.exited)
    }

    /// What counts as a flake otherwise is as it was: the same run without the line, exit 1, reruns `flaky()` and merges.
    @Test func theSameRunWithoutTheTripwireStillRerunsItsFailingTest() throws {
        let (gate, root, said, failed) = try merge(Self.ended, status: 1)
        #expect(!failed, "\(said)")
        #expect(gate.ran() == ["run ", #"run --filter /flaky\(\)(/|$)"#], "\(gate.ran())")
        #expect(gate.ledger(root).flakes.map(\.test) == ["flaky()"])
    }

    @Test func noRerunIsPlannedAfterATripwireLine() {
        var workflow = LeadWorkflow()
        workflow.testCommand = "bash scripts/test.sh"
        #expect(MergeRerun.plan(after: Self.ended, workflow: workflow)?.filtered == true)
        for said in [Self.line, Self.unarmed, "\u{1B}[31m" + Self.line + "\u{1B}[0m", "  " + Self.line, Self.exited] {
            #expect(MergeRerun.plan(after: Self.ended + "\n" + said + "\n", workflow: workflow) == nil, "\(said)")
            #expect(MergeRerun.plan(after: said + "\n" + Self.ended, workflow: workflow) == nil, "\(said)")
        }
        workflow.testCommand = "make test"
        #expect(MergeRerun.plan(after: Self.ended, workflow: workflow)?.filtered == false)
        #expect(MergeRerun.plan(after: Self.ended + "\n" + Self.line, workflow: workflow) == nil)
        // A line that only mentions the word isn't the tripwire's.
        workflow.testCommand = "bash scripts/test.sh"
        let mention = Self.ended + "\n↳ said \"TRIPWIRE: x\"\nno tripwire here"
        #expect(MergeRerun.plan(after: mention, workflow: workflow)?.filtered == true)
    }

    /// A rerun the tripwire stopped is no failure of its named tests alone: the base can't excuse it.
    @Test func aRerunTheTripwireStoppedIsNotExcusedByTheBase() {
        var workflow = LeadWorkflow()
        workflow.testCommand = "bash scripts/test.sh"
        let plan = MergeRerun.plan(after: Self.ended, workflow: workflow)!
        let rerun = "◇ Test flaky() started.\n" + Self.ended
        #expect(MergeRerun.redOnBranch(plan, first: Self.ended, rerun: rerun) == ["flaky()"])
        #expect(MergeRerun.redOnBranch(plan, first: Self.ended, rerun: rerun + "\n" + Self.line) == nil)
    }

    /// Nor does the base's red on the same tests keep the branch from being sent back with the tripwire's line.
    @Test func aRerunTheTripwireStoppedIsTheBranchsWhateverTheBaseFails() {
        let pairing = MergeRerun.Pairing()
        pairing.heard(red: ["flaky()"], output: Self.ended)
        #expect(MergeRerun.redOnBase(Self.ended, pairing: pairing)?.all == true)
        #expect(MergeRerun.redOnBase(Self.ended + "\n" + Self.line, pairing: pairing) == nil)
    }

    @Test func theTripwiresLineIsTheFailuresReason() {
        let output = Self.ended + "\n" + Self.line
        #expect(MergeFailure.reason(in: output).hasPrefix(Self.line))
        #expect(MergeFailure.detail(output).hasPrefix("The test home tripwire stopped the run: " + Self.line))
        #expect(MergeFailure.reason(in: Self.ended) == "flaky()")
    }
}
