import Foundation
import Testing
import VibePlatform

/// The installers' voucher (2026-12-05, option A of the CI-at-the-end design): scripts/install-node.sh and
/// scripts/install-node-mac.sh install a commit the repository's owner pushed to v2 as the push's tip (a plain push, by
/// GitHub's push log of v2), and refuse one with a failed full run (`v2 linux`, `v2 macos`). The rule is one jq program,
/// `voucher_rule`, byte for byte the same in both scripts. Here it is read from each script exactly as bash reads it
/// (the script's own `local -r voucher_rule='…'` run by bash), then run by jq on GitHub's answers as each script feeds
/// them: the push log's entries, then the runs of the commit. Runs on the Mac and on Linux: Linux's end-to-end runs
/// are InstallTests', the Mac's InstallMacPreflightTests'.
struct VoucherRuleTests {
    static let repo = ServerLintTests.repo
    let scratch = Scratch()

    static let owner = "acastellana"
    static let commit = String(repeating: "c", count: 40)
    static let other = String(repeating: "d", count: 40)
    static let pushedAt = "2026-12-05T07:51:11Z"

    /// One entry of GitHub's push log of v2 (`repos/R/activity`), as GitHub writes it.
    static func entry(_ after: String, type: String = "push", actor: String? = owner, ref: String = "refs/heads/v2",
                      before: String = String(repeating: "b", count: 40), at: String = pushedAt) -> String {
        let who = actor.map { #"{"login":"\#($0)","id":1,"type":"User"}"# } ?? "null"
        return #"{"id":1,"before":"\#(before)","after":"\#(after)","ref":"\#(ref)","timestamp":"\#(at)","activity_type":"\#(type)","actor":\#(who)}"#
    }

    /// One run of GitHub's `actions/runs?head_sha=` answer.
    static func run(_ name: String, _ id: Int, _ conclusion: String?, status: String = "completed", event: String = "workflow_dispatch",
                    on sha: String = commit, branch: String = "v2", attempt: Int = 1) -> String {
        #"{"id":\#(id),"name":"\#(name)","head_sha":"\#(sha)","head_branch":"\#(branch)","status":"\#(status)","conclusion":\#(conclusion.map { "\"\($0)\"" } ?? "null"),"event":"\#(event)","run_attempt":\#(attempt)}"#
    }

    /// The push log (one page's list of `entries`) and the runs answer (`total_count` the runs' count unless given).
    static func answers(_ entries: [String], _ runs: [String] = [], total: Int? = nil) -> (log: String, runs: String) {
        ("[" + entries.joined(separator: ",") + "]", #"{"total_count":\#(total ?? runs.count),"workflow_runs":["# + runs.joined(separator: ",") + "]}")
    }

    /// `script`'s `voucher_rule`, as bash reads the script's own assignment.
    func rule(_ script: String) throws -> String {
        let text = try String(contentsOf: Self.repo.appendingPathComponent(script), encoding: .utf8)
        let start = try #require(text.range(of: "    local -r voucher_rule='"), "\(script) has no voucher_rule")
        let end = try #require(text.range(of: "          end'\n", range: start.upperBound..<text.endIndex), "\(script)'s voucher_rule has no end")
        let snippet = scratch.url("rule-\(UUID().uuidString).sh")
        try "f() {\n\(text[start.lowerBound..<end.upperBound])    printf '%s' \"$voucher_rule\"\n}\nf\n".write(to: snippet, atomically: true, encoding: .utf8)
        let output = scratch.url("rule-\(UUID().uuidString).out")
        FileManager.default.createFile(atPath: output.path, contents: nil)
        #expect(try runToEnd("/bin/bash", [snippet.path], output: .path(output.path, flags: O_WRONLY), limit: 60) == 0)
        return try String(contentsOf: output, encoding: .utf8)
    }

    static var jq: String? { ["/usr/bin/jq", "/opt/homebrew/bin/jq", "/usr/local/bin/jq"].first { FileManager.default.isExecutableFile(atPath: $0) } }

    /// The rule's verdict on `answers` for `commit`, as the scripts run it (`jq -r -s --arg c --arg owner`, the two
    /// answers one after the other): its first field (`ok`, `refused`, `unreadable`) and the rest.
    func verdict(_ program: String, _ answers: (log: String, runs: String), commit: String = commit) throws -> (kind: String, said: String) {
        let path = try #require(Self.jq, "no jq: both installers judge GitHub's answers with it")
        let log = scratch.url("log-\(UUID().uuidString).json"), runs = scratch.url("runs-\(UUID().uuidString).json")
        try answers.log.write(to: log, atomically: true, encoding: .utf8)
        try answers.runs.write(to: runs, atomically: true, encoding: .utf8)
        let output = scratch.url("verdict-\(UUID().uuidString).out")
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let status = try runToEnd(path, ["-r", "-s", "--arg", "c", commit, "--arg", "owner", Self.owner, program, log.path, runs.path],
                                  output: .path(output.path, flags: O_WRONLY), limit: 60)
        let said = try String(contentsOf: output, encoding: .utf8).trimmingCharacters(in: .newlines)
        #expect(status == 0, "\(said)")
        let parts = said.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        return (parts[0], parts.count > 1 ? parts[1] : "")
    }

    static let scripts = ["scripts/install-node.sh", "scripts/install-node-mac.sh"]

    /// Each case, judged by each script's rule.
    func eachScript(_ body: (String, String) throws -> Void) throws {
        for script in Self.scripts { try body(script, try rule(script)) }
    }

    @Test func bothInstallersHoldTheSameRule() throws {
        let rules = try Self.scripts.map(rule)
        #expect(!rules[0].isEmpty && rules[0] == rules[1])
        // The owner it's given is the repository's, from the constant both scripts name.
        for script in Self.scripts {
            let text = try String(contentsOf: Self.repo.appendingPathComponent(script), encoding: .utf8)
            #expect(text.contains("    local -r repository=acastellana/vibeswitcher\n    local -r owner=${repository%%/*}\n"), "\(script)")
        }
    }

    /// The owner's push of the commit as v2's tip installs it with no CI run at all, and says when it was pushed and
    /// that full CI hasn't run.
    @Test func aTipTheOwnerPushedInstallsWithNoCIRun() throws {
        try eachScript { script, program in
            let judged = try verdict(program, Self.answers([Self.entry(Self.other), Self.entry(Self.commit, before: Self.other)]))
            #expect(judged.kind == "ok", "\(script): \(judged)")
            #expect(judged.said == "\(Self.pushedAt)\tv2 linux not run yet, v2 macos not run yet", "\(script): \(judged)")
        }
    }

    /// A run still going, or one cancelled, doesn't hold a pushed tip back; a pass is said.
    @Test func anUnfinishedOrCancelledRunDoesntHoldATipBack() throws {
        try eachScript { script, program in
            let runs = [Self.run("v2 linux", 10, nil, status: "in_progress"), Self.run("v2 macos", 11, "cancelled")]
            let judged = try verdict(program, Self.answers([Self.entry(Self.commit)], runs))
            #expect(judged.kind == "ok" && judged.said.hasSuffix("v2 linux in_progress (run 10), v2 macos cancelled (run 11)"), "\(script): \(judged)")
            let passed = try verdict(program, Self.answers([Self.entry(Self.commit)], [Self.run("v2 linux", 10, "success"), Self.run("v2 macos", 11, "success")]))
            #expect(passed.kind == "ok" && passed.said.hasSuffix("v2 linux success (run 10), v2 macos success (run 11)"), "\(script): \(passed)")
        }
    }

    /// The case the rule exists for: X is on v2 and both full runs on it passed, but it was never a push's tip (a
    /// commit inside a promotion, written by the node's join). Refused, saying what installs instead.
    @Test func aCommitInsideAPushIsRefusedThoughBothRunsPassed() throws {
        try eachScript { script, program in
            let judged = try verdict(program, Self.answers([Self.entry(Self.other, before: Self.commit)],
                                                           [Self.run("v2 linux", 10, "success"), Self.run("v2 macos", 11, "success")]))
            #expect(judged.kind == "refused", "\(script): \(judged)")
            #expect(judged.said == "\(Self.commit) was never the tip of a push to v2 by the repository's owner (acastellana): a node installs "
                    + "only a commit the owner pushed as v2's tip, never one inside a push. Install that push's tip: `vibeswitcher update` names the newest",
                    "\(script): \(judged)")
        }
    }

    /// Another actor's push of the commit to v2 vouches for nothing, nor does an entry with no actor GitHub names.
    @Test func anotherActorsPushIsRefusedSayingWho() throws {
        try eachScript { script, program in
            let judged = try verdict(program, Self.answers([Self.entry(Self.commit, actor: "someone-else")]))
            #expect(judged.kind == "refused" && judged.said.hasPrefix("\(Self.commit) was pushed to v2 by someone-else, not by the repository's owner (acastellana): "
                                                                     + "only the owner's push vouches for a build."), "\(script): \(judged)")
            let nobody = try verdict(program, Self.answers([Self.entry(Self.commit, actor: nil)]))
            #expect(nobody.kind == "refused" && nobody.said.contains("pushed to v2 by an unnamed actor"), "\(script): \(nobody)")
        }
    }

    /// A force-push of the commit, even the owner's, is no voucher.
    @Test func aForcePushIsRefusedEvenTheOwners() throws {
        try eachScript { script, program in
            let judged = try verdict(program, Self.answers([Self.entry(Self.commit, type: "force_push")]))
            #expect(judged.kind == "refused" && judged.said.hasPrefix("\(Self.commit) was force-pushed to v2 (\(Self.pushedAt), by acastellana), "
                                                                     + "and a force-push vouches for nothing."), "\(script): \(judged)")
        }
    }

    /// The query's filters are never trusted (GitHub ignores one it doesn't know): the owner's push of the commit to
    /// another branch, a branch's creation at it, or the log's other kinds vouch for nothing.
    @Test func entriesOfAnotherRefOrKindVouchForNothing() throws {
        try eachScript { script, program in
            for entry in [Self.entry(Self.commit, ref: "refs/heads/v2-phase1-join"), Self.entry(Self.commit, type: "branch_creation"),
                          Self.entry(Self.commit, type: "pr_merge"), Self.entry(Self.commit, ref: "refs/tags/v2")] {
                let judged = try verdict(program, Self.answers([entry]))
                #expect(judged.kind == "refused" && judged.said.contains("was never the tip of a push to v2"), "\(script), \(entry): \(judged)")
            }
        }
    }

    /// A failed full run refuses a tip the owner pushed, naming the run and the way out; a newer run of that workflow
    /// that passed (a re-run or a run by hand) clears it.
    @Test func aFailedFullRunRefusesATipTheOwnerPushed() throws {
        try eachScript { script, program in
            let judged = try verdict(program, Self.answers([Self.entry(Self.commit)], [Self.run("v2 linux", 10, "success"), Self.run("v2 macos", 11, "failure")]))
            #expect(judged.kind == "refused", "\(script): \(judged)")
            #expect(judged.said == "CI: v2 macos's latest finished full run on \(Self.commit.prefix(12)) (run 11) ended failure, and a failed full run refuses "
                    + "the build until a later run of that workflow passes (a cancelled or unfinished one doesn't clear it). Fix it and push a new tip to v2, "
                    + "or, if the failure isn't the build's, start that workflow on \(Self.commit.prefix(12)) again by hand and install once it has passed",
                    "\(script): \(judged)")
            for conclusion in ["timed_out", "startup_failure", "action_required"] {
                let other = try verdict(program, Self.answers([Self.entry(Self.commit)], [Self.run("v2 linux", 10, conclusion)]))
                #expect(other.kind == "refused" && other.said.contains("ended \(conclusion)"), "\(script), \(conclusion): \(other)")
            }
            let cleared = try verdict(program, Self.answers([Self.entry(Self.commit)], [Self.run("v2 macos", 11, "failure"), Self.run("v2 macos", 12, "success")]))
            #expect(cleared.kind == "ok", "\(script): \(cleared)")
            // Only a later run that passes clears a failure: a newer one still going, cancelled, skipped or neutral doesn't.
            for (conclusion, status) in [(nil, "in_progress"), (nil, "queued"), ("cancelled", "completed"), ("skipped", "completed"), ("neutral", "completed")] as [(String?, String)] {
                let held = try verdict(program, Self.answers([Self.entry(Self.commit)], [Self.run("v2 macos", 11, "failure"), Self.run("v2 macos", 12, conclusion, status: status)]))
                #expect(held.kind == "refused" && held.said.contains("v2 macos's latest finished full run on \(Self.commit.prefix(12)) (run 11) ended failure"),
                        "\(script), \(status) \(conclusion ?? ""): \(held)")
            }
            // A re-run in place keeps the run's id and shows only its newest attempt: until that attempt passes, the run
            // refuses (an earlier attempt may have failed), whether it goes on, was cancelled or failed again.
            for (conclusion, status) in [(nil, "in_progress"), ("cancelled", "completed"), ("failure", "completed")] as [(String?, String)] {
                let rerun = try verdict(program, Self.answers([Self.entry(Self.commit)], [Self.run("v2 linux", 10, "success"), Self.run("v2 macos", 11, conclusion, status: status, attempt: 2)]))
                #expect(rerun.kind == "refused" && rerun.said.contains("v2 macos's run 11 on \(Self.commit.prefix(12)) is re-run attempt 2"), "\(script), \(status): \(rerun)")
            }
            let rerunPassed = try verdict(program, Self.answers([Self.entry(Self.commit)], [Self.run("v2 macos", 11, "success", attempt: 2)]))
            #expect(rerunPassed.kind == "ok", "\(script): \(rerunPassed)")
            // The refusal's own next step (the audit's F1, 2026-12-05): a re-run in place failed again, then the workflow
            // started again by hand passes: cleared. A re-run of that later run that hasn't passed refuses again.
            let byHandAfter = try verdict(program, Self.answers([Self.entry(Self.commit)], [Self.run("v2 macos", 100, "failure", attempt: 2), Self.run("v2 macos", 200, "success")]))
            #expect(byHandAfter.kind == "ok", "\(script): \(byHandAfter)")
            let rerunOfThat = try verdict(program, Self.answers([Self.entry(Self.commit)], [Self.run("v2 macos", 100, "failure", attempt: 2),
                                                                                            Self.run("v2 macos", 200, nil, status: "in_progress", attempt: 2)]))
            #expect(rerunOfThat.kind == "refused" && rerunOfThat.said.contains("v2 macos's run 200 on \(Self.commit.prefix(12)) is re-run attempt 2, in_progress"),
                    "\(script): \(rerunOfThat)")
        }
    }

    /// A run started by hand on another branch (a join's ref) at a commit vouches for nothing: runs never vouch, only
    /// the owner's push does. A selected run (`… selected`) is never read, its failure included.
    @Test func aHandStartedRunOnAnotherBranchOrASelectedRunVouchesForNothing() throws {
        try eachScript { script, program in
            let runs = [Self.run("v2 linux", 10, "success", branch: "v2-phase1-join"), Self.run("v2 macos", 11, "success", branch: "v2-phase1-join")]
            let judged = try verdict(program, Self.answers([Self.entry(Self.commit, actor: "someone-else", ref: "refs/heads/v2-phase1-join")], runs))
            #expect(judged.kind == "refused" && judged.said.contains("was never the tip of a push to v2"), "\(script): \(judged)")
            let selected = try verdict(program, Self.answers([Self.entry(Self.commit)], [Self.run("v2 linux selected", 20, "failure"),
                                                                                         Self.run("v2 macos selected", 21, "failure")]))
            #expect(selected.kind == "ok" && selected.said.hasSuffix("v2 linux not run yet, v2 macos not run yet"), "\(script): \(selected)")
        }
    }

    /// What can't be read whole refuses (the script exits 1): a log that isn't a list of entries, runs of another shape,
    /// or more runs of the commit than the one page read.
    @Test func whatCantBeReadWholeRefuses() throws {
        try eachScript { script, program in
            let cases: [(String, (log: String, runs: String))] = [
                ("a log that's an object", (#"{"message":"Not Found"}"#, Self.answers([]).runs)),
                ("a log of strings", (#"["x"]"#, Self.answers([]).runs)),
                ("runs with no list", (Self.answers([Self.entry(Self.commit)]).log, #"{"message":"Resource not accessible"}"#)),
                ("more runs than one page", Self.answers([Self.entry(Self.commit)], [Self.run("v2 linux", 10, "success")], total: 101)),
            ]
            for (what, answers) in cases {
                let judged = try verdict(program, answers)
                #expect(judged.kind == "unreadable", "\(script), \(what): \(judged)")
            }
        }
    }
}
