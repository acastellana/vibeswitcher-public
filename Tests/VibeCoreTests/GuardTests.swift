import Foundation
import Testing
@testable import VibeCore

/// The endpoint's root guard (scripts/endpoint/vibeswitcher-endpoint-guard; the two-nodes design, "A backend the user's
/// account can't take", and the second review's "Root guard and privileged port"), its own bytes run on a scratch root
/// (`FakeRoot`): unhealthy for a stopped socket unit, a lowered sysctl and a rootlesskit with a bind capability; **fail
/// closed** for a probe that can't be read and one that hangs; the withdrawal read back, one that doesn't verify
/// recorded as doubt and tried again; every cause and withdrawal in the root-owned record; a healthy pass changing
/// nothing. It never publishes.
struct GuardTests {
    private let scratch = Scratch()

    /// A root whose endpoint is published on 47832 and healthy.
    private func published() throws -> FakeRoot {
        let root = try FakeRoot(scratch)
        root.serve([443: "127.0.0.1:8443", 47832: "127.0.0.1:847"])
        root.record(["snapshot 443,47832", "chosen 47832", "published 47832 127.0.0.1:847"])
        return root
    }

    /// The deadline of the cases about a hung command: long enough for every other command of the pass on a loaded
    /// machine, short enough to wait out.
    static let hung: Double = 15

    private func pass(_ root: FakeRoot, deadline: Double = 60, _ arguments: [String] = []) throws -> FakeRoot.Run {
        try root.run("vibeswitcher-endpoint-guard", config: root.guardConfig(deadline: deadline), arguments)
    }

    /// Unhealthy for `cause`: the mapping withdrawn and read back, both in the record, other entries left alone.
    private func expectWithdrawn(_ root: FakeRoot, _ run: FakeRoot.Run, cause: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(run.status == 1, "\(run.stderr)", sourceLocation: sourceLocation)
        #expect(root.served == [443], "only the endpoint's mapping is taken off: \(root.served)", sourceLocation: sourceLocation)
        #expect(root.log.contains("tailscale serve --tls-terminated-tcp=47832 off"), "\(root.log)", sourceLocation: sourceLocation)
        let off = root.at("tailscale serve --tls-terminated-tcp=47832 off") ?? 0
        #expect(root.log.dropFirst(off + 1).contains("tailscale serve status --json"), "read back after it: \(root.log)", sourceLocation: sourceLocation)
        #expect(root.history.contains { $0.hasPrefix("unhealthy ") && $0.contains(cause) }, "\(root.history)", sourceLocation: sourceLocation)
        #expect(root.history.contains { $0.hasPrefix("withdrawn 47832 verified") }, "\(root.history)", sourceLocation: sourceLocation)
        #expect(run.stderr.contains(cause), "the journal says why: \(run.stderr)", sourceLocation: sourceLocation)
        #expect(!root.log.contains { $0.hasPrefix("tailscale serve --bg") }, "it never publishes", sourceLocation: sourceLocation)
    }

    @Test func aHealthyPassChangesNothing() throws {
        let root = try published()
        let before = root.history
        let run = try pass(root)
        #expect(run.status == 0, "\(run.stderr)")
        #expect(root.served == [443, 47832])
        #expect(root.history == before, "nothing recorded: \(root.history)")
        #expect(!root.log.contains { $0.contains(" off") }, "\(root.log)")
        // A second pass too: the snapshot is recorded only when it changes.
        #expect(try pass(root).status == 0)
        #expect(root.history == before)
    }

    @Test func aStoppedSocketUnitWithdrawsTheMapping() throws {
        let root = try published()
        root.setTable(listening: [])
        expectWithdrawn(root, try pass(root), cause: "socket-unit: no uid-0 LISTEN row on 127.0.0.1:847")
        // The next pass: still unhealthy, nothing left to withdraw, and the same cause isn't recorded twice.
        let again = try pass(root)
        #expect(again.status == 1)
        #expect(root.history.filter { $0.hasPrefix("unhealthy ") }.count == 1, "\(root.history)")
        #expect(root.history.filter { $0.hasPrefix("withdrawn ") }.count == 1, "\(root.history)")
        #expect(root.history.last == "snapshot 443", "what is served now, once it changed: \(root.history)")
        // Back: one `healthy` line, and still nothing published (only the setup or updater line republishes).
        root.setTable(listening: [("127.0.0.1", 847, 0)])
        #expect(try pass(root).status == 0)
        #expect(root.history.last == "healthy")
        #expect(root.served == [443])
    }

    /// Another account's socket on the port (the privileged port's protection gone) is not the socket unit.
    @Test func anotherAccountsListenerWithdrawsTheMapping() throws {
        for rows in [[("127.0.0.1", 847, 1000)], [("127.0.0.1", 847, 0), ("0.0.0.0", 847, 1000)]] {
            let root = try published()
            root.setTable(listening: rows.map { (address: $0.0, port: $0.1, uid: $0.2) })
            expectWithdrawn(root, try pass(root), cause: "socket-unit: uid 1000 listens on")
        }
    }

    @Test func aLoweredSysctlWithdrawsTheMapping() throws {
        for value in ["847", "80", "0"] {
            let root = try published()
            root.write("proc/sys/port_start", value + "\n")
            expectWithdrawn(root, try pass(root), cause: "sysctl: ip_unprivileged_port_start is \(value)")
        }
        // 848 is above the port: healthy.
        let fine = try published()
        fine.write("proc/sys/port_start", "848\n")
        #expect(try pass(fine).status == 0)
    }

    @Test func aRootlesskitWithABindCapabilityWithdrawsTheMapping() throws {
        // In the system's folder or an account's own; in getcap's newer and older spellings; or every capability.
        for (file, caps) in [("usr/bin/rootlesskit", "cap_net_bind_service=ep"), ("home/user/bin/rootlesskit", "= cap_net_bind_service+ep"),
                             ("usr/bin/rootlesskit-docker-proxy", "cap_net_admin,cap_net_bind_service=eip"), ("usr/bin/rootlesskit", "=ep")] {
            let root = try published()
            root.write(file, "binary")
            root.write("state/getcap", "\(root.path(file)) \(caps)\n")
            expectWithdrawn(root, try pass(root), cause: "rootlesskit: \(root.path(file)) carries a bind capability")
        }
        // A rootlesskit with no capability, or with another one, is healthy.
        for caps in [nil, "cap_net_admin=ep"] {
            let root = try published()
            root.write("usr/bin/rootlesskit", "binary")
            if let caps { root.write("state/getcap", "\(root.path("usr/bin/rootlesskit")) \(caps)\n") }
            let run = try pass(root)
            #expect(run.status == 0, "\(caps ?? "none"): \(run.stderr)")
            #expect(root.served == [443, 47832])
        }
    }

    /// Fail closed: a probe that can't be read, or answers something this build doesn't know, is unhealthy.
    @Test func anUnreadableProbeWithdrawsTheMapping() throws {
        let cases: [(String, (FakeRoot) -> Void)] = [
            ("socket-unit: unknown", { try? FileManager.default.removeItem(atPath: $0.path("proc/net/tcp")) }),
            ("socket-unit: unknown", { $0.write("proc/net/tcp", "something else\n") }),
            ("socket-unit: unknown", { $0.write("proc/net/tcp", FakeRoot.tableHeader + "   0: garbage\n") }),
            ("sysctl: unknown", { try? FileManager.default.removeItem(atPath: $0.path("proc/sys/port_start")) }),
            ("sysctl: unknown", { $0.write("proc/sys/port_start", "many\n") }),
            ("rootlesskit: unknown", { $0.write("usr/bin/rootlesskit", "binary"); $0.flag("getcap-fails") }),
            ("rootlesskit: unknown", { $0.write("usr/bin/rootlesskit", "binary"); $0.write("state/getcap", "who knows\n") }),
            ("rootlesskit: unknown", { $0.write("usr/bin/rootlesskit", "binary"); try? FileManager.default.removeItem(atPath: $0.path("bin/getcap")) }),
        ]
        for (cause, breakIt) in cases {
            let root = try published()
            breakIt(root)
            expectWithdrawn(root, try pass(root), cause: cause)
        }
    }

    /// A probe that hangs is unhealthy once its deadline passes (5 s on linuxhost; 15 s here: the one deadline covers
    /// every command of the pass, and at 0.5 s, then at 5 s at a load of 140, the withdrawal's own fakes missed it):
    /// the pass ends, and the mapping is withdrawn. The test waits on the guard's own exit.
    @Test func aHungProbeWithdrawsTheMapping() throws {
        let root = try published()
        root.write("usr/bin/rootlesskit", "binary")
        root.flag("getcap-hangs")
        let run = try pass(root, deadline: Self.hung)
        expectWithdrawn(root, run, cause: "rootlesskit: unknown: no answer within 15 s")
    }

    /// A withdrawal that can't be read back as gone (the mapping still there, the status unreadable, or hung) is
    /// recorded as unverified, exits 2 and is tried again at the next pass, until it verifies.
    @Test func aWithdrawalThatDoesNotVerifyIsRecordedAndRetried() throws {
        let root = try published()
        root.setTable(listening: [])
        root.flag("off-ignored")
        let first = try pass(root)
        #expect(first.status == 2, "\(first.stderr)")
        #expect(root.served == [443, 47832])
        #expect(root.history.contains { $0.hasPrefix("withdrawn 47832 unverified") && $0.contains("still served") }, "\(root.history)")
        // Again at the next pass, and recorded again.
        let second = try pass(root)
        #expect(second.status == 2)
        #expect(root.history.filter { $0.hasPrefix("withdrawn 47832 unverified") }.count == 2, "\(root.history)")
        // The readback itself unreadable, or hung: unverified too, though the mapping went.
        root.flag("off-ignored", false)
        root.flag("status-hangs")
        let hung = try pass(root, deadline: Self.hung)
        #expect(hung.status == 2, "\(hung.stderr)")
        #expect(root.history.last?.hasPrefix("withdrawn 47832 unverified") == true, "\(root.history)")
        root.flag("status-hangs", false)
        root.serve([443: "127.0.0.1:8443", 47832: "127.0.0.1:847"])
        root.flag("status-fails")
        #expect(try pass(root).status == 2)
        root.flag("status-fails", false)
        // Then it verifies.
        let last = try pass(root)
        #expect(last.status == 1, "\(last.stderr)")
        #expect(root.served == [443])
        #expect(root.history.last?.hasPrefix("withdrawn 47832 verified") == true, "\(root.history)")
    }

    /// A withdrawal the record shows unverified is tried again at the next pass even when every probe passes again
    /// (the blind check: a healthy pass left it served), until it verifies.
    @Test func anUnverifiedWithdrawalIsRetriedOnAHealthyPass() throws {
        let root = try published()
        root.record(["unhealthy socket-unit: no uid-0 LISTEN row on 127.0.0.1:847 (the socket unit isn't listening)", "withdrawn 47832 unverified port 47832 is still served"])
        root.flag("off-ignored")
        let still = try pass(root)
        #expect(still.status == 2, "\(still.stderr)")
        #expect(root.served == [443, 47832])
        #expect(root.history.last?.hasPrefix("withdrawn 47832 unverified") == true, "\(root.history)")
        root.flag("off-ignored", false)
        let gone = try pass(root)
        #expect(gone.status == 0, "\(gone.stderr)")
        #expect(root.served == [443])
        #expect(root.history.last?.hasPrefix("withdrawn 47832 verified") == true, "\(root.history)")
        // Verified, it isn't tried again.
        let before = root.log.count
        #expect(try pass(root).status == 0)
        #expect(!root.log.dropFirst(before).contains { $0.contains(" off") })
    }

    /// Another kind of entry naming the backend (a foreground session's forward) isn't the endpoint's route and can't
    /// be taken off by port: unhealthy, its TCP mapping withdrawn, and the pass in doubt.
    @Test func anotherEntryNamingTheBackendIsUnhealthyAndInDoubt() throws {
        let root = try published()
        root.write("state/serve.json", #"{"TCP":{"443":{"HTTPS":true},"47832":{"TCPForward":"127.0.0.1:847","TerminateTLS":"linuxhost.tail1234.ts.net","ProxyProtocol":2}},"Foreground":{"session1":{"TCP":{"9000":{"TCPForward":"127.0.0.1:847"}}}}}"#)
        let run = try pass(root)
        #expect(run.status == 2, "\(run.stderr)")
        #expect(root.history.contains { $0.hasPrefix("unhealthy ") && $0.contains("1 other entry name the backend") }, "\(root.history)")
        #expect(root.history.contains { $0.hasPrefix("withdrawn 47832 verified") }, "\(root.history)")
    }

    /// Unhealthy, what is served unreadable and the record naming nothing published: nothing is known to be off, so
    /// the pass is in doubt, not "every withdrawal verified" (the blind check: it exited 1).
    @Test func anUnreadableServeStatusWithNothingOnRecordIsDoubt() throws {
        let root = try FakeRoot(scratch)
        root.setTable(listening: [])
        root.flag("status-fails")
        let run = try pass(root)
        #expect(run.status == 2, "\(run.stderr)")
        #expect(run.stderr.contains("the record names no published port"), "\(run.stderr)")
    }

    /// A mapping to the backend the record doesn't name (another port, or no record at all) is withdrawn too.
    @Test func aMappingTheRecordDoesNotNameIsWithdrawnToo() throws {
        let root = try FakeRoot(scratch)
        root.serve([443: "127.0.0.1:8443", 50001: "127.0.0.1:847"])
        root.setTable(listening: [])
        let run = try pass(root)
        #expect(run.status == 1, "\(run.stderr)")
        #expect(root.served == [443])
        #expect(root.history.contains { $0.hasPrefix("withdrawn 50001 verified") }, "\(root.history)")
    }

    /// `--check` (the updater's question before it publishes) only probes: no withdrawal, no record.
    @Test func checkOnlyProbes() throws {
        let root = try published()
        let before = root.history
        #expect(try pass(root, ["--check"]).status == 0)
        root.write("proc/sys/port_start", "80\n")
        let run = try pass(root, ["--check"])
        #expect(run.status == 1)
        #expect(run.stdout.contains("sysctl: ip_unprivileged_port_start is 80"), "\(run.stdout)")
        #expect(root.served == [443, 47832] && root.history == before)
        #expect(!root.log.contains { $0.hasPrefix("tailscale") }, "\(root.log)")
        #expect(try pass(root, ["--republish"]).status == 64)
    }
}
