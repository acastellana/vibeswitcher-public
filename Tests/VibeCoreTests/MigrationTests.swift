import Foundation
import Testing
@testable import VibeCore

/// The endpoint's first setup and its migration from seamless 5 (scripts/endpoint/vibeswitcher-endpoint-update
/// `--setup`; the two-nodes design, "Migration from seamless 5, boot and recovery" and "A fresh origin"; the second
/// review's "establish the history of the fresh origin" and "confirmed termination of existing old streams"), the
/// updater's own bytes on a scratch root (`FakeRoot`): the old mapping withdrawn and read back first, the new
/// listener verified, the new mapping published last; nothing published after a failure at any step; cutover
/// complete only when no stream to the old backend remains; the origin's port from the recorded history, confirmed.
struct MigrationTests {
    private let scratch = Scratch()
    private let commit = FakeRoot.commit("a")
    private let publish = "tailscale serve --bg --yes --tls-terminated-tcp=47832 --proxy-protocol=2 tcp://127.0.0.1:847"

    /// A root with seamless 5 live, the commit to build, and `answer` typed at the terminal.
    private func before(answer: String = "yes\n") throws -> FakeRoot {
        let root = try FakeRoot(scratch)
        root.seamless5()
        try root.commit(commit)
        root.write("state/tty-in", answer)
        return root
    }

    @Test func anOutstandingOldCopyReceivesNothingAfterWithdrawal() throws {
        let root = try before()
        // A stream Serve already accepted for seamless 5's listener, still open: withdrawal doesn't end it.
        root.setTable(listening: [("127.0.0.1", 47831, 0)], established: [(local: 50123, remote: 47831, uid: 0)])
        let run = try root.setup(commit)
        #expect(run.status == 3, "pending: \(run.stdout)\n\(run.stderr)")
        #expect(run.stdout.contains("cutover pending: 1 old stream open to 127.0.0.1:47831"), "\(run.stdout)")
        // In this order: the old mapping off and read back, its units gone, the endpoint's socket then service, the
        // new mapping last.
        let steps = ["tailscale serve --tls-terminated-tcp=47830 off", "systemctl disable --now vibeswitcher-serve-1000.service vibeswitcher-serve-1000.socket",
                     "systemctl enable --now vibeswitcher-endpoint.socket", "systemctl is-active --quiet vibeswitcher-endpoint.socket",
                     "systemctl restart vibeswitcher-endpoint.service", publish]
        let indices = steps.map { root.at($0) }
        #expect(!indices.contains(nil), "\(root.log)")
        #expect(indices.compactMap { $0 } == indices.compactMap { $0 }.sorted(), "in this order: \(root.log)")
        let off = try #require(indices[0]), disabled = try #require(indices[1])
        #expect(root.log[(off + 1)..<disabled].contains("tailscale serve status --json"), "read back before the units go: \(root.log)")
        // Serve has no route left to the old listener: an outstanding copy of it receives nothing new.
        #expect(root.served == [443, 47832])
        #expect(root.read("state/serve.json")?.contains("47831") == false)
        #expect(!root.exists("etc/systemd/system/vibeswitcher-serve-1000.socket") && !root.exists("etc/systemd/system/vibeswitcher-serve-1000.service"))
        #expect(!root.exists("usr/local/lib/vibeswitcher/serve-pass.py"))
        #expect(root.history.contains { $0.hasPrefix("withdrawn 47830 verified") }, "\(root.history)")
        #expect(root.history.suffix(1) == ["published 47832 127.0.0.1:847"], "\(root.history)")
        #expect(root.log.filter { $0.hasPrefix("tailscale serve --bg") } == [publish], "one mapping: \(root.log)")
        // What it installed: the program built from the commit, the units rendered for the uid and the port, the guard
        // enabled before the migration.
        #expect(root.read("usr/local/libexec/vibeswitcher-endpoint") == "endpoint built from \(commit)\n")
        let service = try #require(root.read("etc/systemd/system/vibeswitcher-endpoint.service"))
        #expect(service.contains("\nEnvironment=VS_OWNER_UID=1000\n") && service.contains("\nEnvironment=VS_ORIGIN_PORT=47832\n"), "\(service)")
        #expect(try #require(root.at("systemctl enable --now vibeswitcher-endpoint-guard.timer")) < off)
        #expect(FileManager.default.fileExists(atPath: root.path("etc/vibeswitcher/1000")))
        #expect(root.log.filter { $0.hasPrefix("useradd") } == [
            "useradd --system --user-group --no-create-home --shell /usr/sbin/nologin vs-endpoint",
            "useradd --system --user-group --no-create-home --shell /usr/sbin/nologin vs-endpoint-build",
        ])

        // Still open: `--cutover` says pending again. Ended: complete; and the line run again says so too, asks
        // nothing again and publishes nothing again.
        root.setTable(listening: [("127.0.0.1", 847, 0)], established: [(local: 50123, remote: 47831, uid: 0)])
        let pending = try root.run(FakeRoot.updater, config: try root.updaterConfig(), ["--cutover"])
        #expect(pending.status == 3 && pending.stdout.contains("cutover pending: 1 old stream open"), "\(pending.stdout)")
        root.setTable(listening: [("127.0.0.1", 847, 0)])
        let done = try root.run(FakeRoot.updater, config: try root.updaterConfig(), ["--cutover"])
        #expect(done.status == 0 && done.stdout.contains("cutover complete"), "\(done.stdout)")
        root.write("state/tty-in", "")
        let again = try root.setup(commit)
        #expect(again.status == 0, "\(again.stdout)\n\(again.stderr)")
        #expect(again.stdout.contains("cutover complete") && again.stdout.contains("already published"), "\(again.stdout)")
        #expect(root.log.filter { $0.hasPrefix("tailscale serve --bg") } == [publish], "\(root.log)")
        #expect(root.history.filter { $0.hasPrefix("chosen") } == ["chosen 47832"])
    }

    /// The endpoint's listener doesn't come up as root's, or its service not as its account with its pin: nothing is
    /// published, whichever check fails.
    @Test func aFailedBindPublishesNothing() throws {
        for flag in ["bind-fails", "inactive", "service-fails", "no-pin", "no-main-pid", "endpoint-other-uid"] {
            let root = try before()
            root.flag(flag)
            let run = try root.setup(commit)
            #expect(run.status == 1, "\(flag): \(run.stdout)")
            #expect(run.stderr.contains("stopped at migration step 3") && run.stderr.contains("nothing is published"), "\(flag): \(run.stderr)")
            #expect(!root.log.contains { $0.hasPrefix("tailscale serve --bg") }, "\(flag): \(root.log)")
            #expect(root.served == [443], "\(flag): the old mapping is off, no new one: \(root.served)")
            #expect(!root.history.contains { $0.hasPrefix("published") }, "\(flag): \(root.history)")
        }
    }

    /// Seamless 5's mapping can't be read back as gone: its units stay (the port stays held), and nothing is published.
    @Test func aStillPresentOldMappingStopsBeforeItsUnitsGo() throws {
        for flag in ["off-ignored", "status-fails-after"] {
            let root = try before()
            if flag == "off-ignored" { root.flag(flag) } else { root.serve([443: "127.0.0.1:8443", 47830: "127.0.0.1:47831", 9000: "127.0.0.1:47831"]) }
            let run = try root.setup(commit)
            #expect(run.status == 1, "\(flag): \(run.stdout)")
            #expect(run.stderr.contains("stopped at migration step 1"), "\(flag): \(run.stderr)")
            #expect(root.exists("etc/systemd/system/vibeswitcher-serve-1000.socket") && root.exists("etc/systemd/system/vibeswitcher-serve-1000.service"), "\(flag)")
            #expect(!root.log.contains { $0.hasPrefix("systemctl disable") || $0.contains("vibeswitcher-endpoint.socket") || $0.hasPrefix("tailscale serve --bg") }, "\(flag): \(root.log)")
            #expect(root.history.contains { $0.hasPrefix("withdrawn 47830 unverified") }, "\(flag): \(root.history)")
            #expect(!root.history.contains { $0.hasPrefix("published") })
        }
    }

    /// 47832 only when no record shows it served: the root-owned record, a snapshot kept in the commit, the tailscaled
    /// journal, what is served now. Each one that names it moves the choice up, the choice is recorded, and the
    /// question states that no record reaches before the records began.
    @Test func aPortTheHistoryNamesIsNotPicked() throws {
        let sources: [(String, (FakeRoot) throws -> Void)] = [
            ("the record", { $0.record(["snapshot 443,47832"]) }),
            ("a withdrawn port of the record", { $0.record(["withdrawn 47832 verified the guard's"]) }),
            ("a snapshot in the commit", { try $0.commit(FakeRoot.commit("a"), files: ["docs/process/serve-snapshots/slice-1.json": #"{"TCP":{"47832":{"TCPForward":"127.0.0.1:9"}}}"#]) }),
            ("an unreadable snapshot in the commit", { try $0.commit(FakeRoot.commit("a"), files: ["docs/process/serve-snapshots/odd.json": "port 47832 was mapped once"]) }),
            ("the journal", { $0.write("state/journal", "boot\nserve: listening on :47832 for tcp forward\n") }),
            ("what is served now", { $0.serve([443: "127.0.0.1:8443", 47830: "127.0.0.1:47831", 47832: "127.0.0.1:3000"]) }),
        ]
        for (name, prepare) in sources {
            let root = try before()
            try prepare(root)
            let run = try root.setup(commit)
            #expect(run.status == 0, "\(name): \(run.stdout)\n\(run.stderr)")
            #expect(root.history.contains("chosen 47833") && root.history.contains("published 47833 127.0.0.1:847"), "\(name): \(root.history)")
            #expect(!root.log.contains(publish), "\(name): never 47832")
            let asked = try #require(root.read("state/tty-out"))
            #expect(asked.contains("will be port 47833") && asked.contains("No record can show what was served before"), "\(name): \(asked)")
            #expect(root.read("etc/systemd/system/vibeswitcher-endpoint.service")?.contains("VS_ORIGIN_PORT=47833\n") == true, "\(name)")
        }
        // A journal that can't be read is said, as a gap, in the question.
        let root = try before()
        root.flag("journal-fails")
        #expect(try root.setup(commit).status == 0)
        #expect(root.read("state/tty-out")?.contains("Not readable, so not counted: the tailscaled journal") == true)
        #expect(root.history.contains("chosen 47832"))
    }

    /// Anything but `yes` at the port's question: nothing published, seamless 5 untouched, no account, nothing built.
    @Test func aNoAtThePortPromptPublishesNothing() throws {
        for answer in ["no\n", "", "y\n", "yes please\n"] {
            let root = try before(answer: answer)
            let run = try root.setup(commit)
            #expect(run.status == 1, "\(answer)")
            #expect(run.stderr.contains("wasn't confirmed"), "\(run.stderr)")
            #expect(root.served == [443, 47830], "\(answer)")
            #expect(!root.log.contains { $0.hasPrefix("systemctl") || $0.hasPrefix("useradd") || $0.hasPrefix("swift") || $0.contains(" off") }, "\(answer): \(root.log)")
            #expect(!root.history.contains { $0.hasPrefix("chosen") || $0.hasPrefix("published") }, "\(root.history)")
            #expect(!root.exists("usr/local/libexec/vibeswitcher-endpoint"))
        }
    }

    /// Refused with nothing changed: an operator (C13), a sysctl that lets an account bind 847, the port taken.
    @Test func thePreconditionsRefuseBeforeAnythingChanges() throws {
        let cases: [(String, (FakeRoot) -> Void)] = [
            ("its operator", { $0.flag("operator") }),
            ("prefs can't be read", { $0.flag("prefs-fail") }),
            ("ip_unprivileged_port_start is 847", { $0.write("proc/sys/port_start", "847\n") }),
            ("ip_unprivileged_port_start isn't a number", { $0.write("proc/sys/port_start", "\n") }),
            ("port 847 is taken", { $0.setTable(listening: [("127.0.0.1", 847, 1000)]) }),
            ("port 847 is taken", { $0.setTable(listening: [("127.0.0.1", 847, 0)]) }),
            ("port 847 is taken", { $0.setTable(listening: [("0.0.0.0", 847, 0)]) }),
        ]
        for (words, prepare) in cases {
            let root = try before()
            prepare(root)
            let run = try root.setup(commit)
            #expect(run.status == 1, "\(words)")
            #expect(run.stderr.contains(words) && run.stderr.contains("nothing changed"), "\(words): \(run.stderr)")
            #expect(root.log.allSatisfy { $0 == "tailscale debug prefs" }, "\(words): \(root.log)")
            #expect(root.served == [443, 47830] && root.history.isEmpty && root.read("state/tty-out") == nil, "\(words)")
        }
        // Not through sudo from an account: refused too.
        let root = try before()
        let run = try root.setup(commit, extra: ["sudo_uid": "0"])
        #expect(run.status == 1 && run.stderr.contains("run it with sudo from your own account"), "\(run.stderr)")
        #expect(root.log.isEmpty)
    }
}
