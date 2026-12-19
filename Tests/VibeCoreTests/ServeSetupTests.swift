import Foundation
import Testing
@testable import VibeCore

/// The seamless design's one-line setup (`ServeSetup`, slice 5): its script run as it is, with every root path pointed
/// at a scratch folder and fake `tailscale`, `systemctl` and `install` that log each call (no real systemd, Tailscale or
/// root), and an empty PATH, so a program not named by absolute path can't run. The unit is written and started before
/// the entry, a failed bind publishes nothing, an operator stops the line changing nothing, `--remove` takes the entry
/// off before the unit and keeps the unit while anything still serves the port, and the backend is spelled
/// 127.0.0.1 everywhere, the user guide's copy included.
struct ServeSetupTests {
    private let scratch = Scratch()

    /// A run of the script: its status, what it said on stderr, the fakes' log, and the scratch root.
    struct Run {
        var status: Int32
        var stderr: String
        var log: [String]
        var root: URL

        /// The index of the first log line starting with `prefix`.
        func at(_ prefix: String) -> Int? { log.firstIndex { $0.hasPrefix(prefix) } }
        func file(_ path: String) -> String? { try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
    }

    /// The fakes. Each logs its name and arguments; `FAKE_*` variables choose what they answer.
    static let fakes: [String: String] = [
        "tailscale": """
            #!/bin/sh
            echo "tailscale $*" >> "$FAKE_LOG"
            case "$*" in
            "debug prefs")
                [ -n "${FAKE_PREFS_FAIL:-}" ] && exit 1
                if [ -n "${FAKE_OPERATOR:-}" ]; then printf '{\\n  "ControlURL": "x",\\n  "OperatorUser": "someone"\\n}\\n'; else printf '{\\n  "ControlURL": "x"\\n}\\n'; fi ;;
            "serve status --json")
                [ -n "${FAKE_STATUS_FAIL:-}" ] && exit 1
                printf '%s\\n' "${FAKE_SERVE_STATUS:-{\\}}" ;;
            "serve --bg"*)
                if [ -e "$FAKE_ROOT/etc/vibeswitcher-serve-1000.socket" ]; then echo "tailscale saw the socket unit" >> "$FAKE_LOG"; fi ;;
            esac
            exit 0
            """,
        "systemctl": """
            #!/bin/sh
            echo "systemctl $*" >> "$FAKE_LOG"
            case "$*" in
            "enable --now "*.socket) [ -n "${FAKE_BIND_FAILS:-}" ] && { echo "Job failed: Address already in use" >&2; exit 1; } ;;
            "is-active "*) [ -n "${FAKE_INACTIVE:-}" ] && exit 3 ;;
            esac
            exit 0
            """,
        "install": """
            #!/bin/sh
            echo "install $*" >> "$FAKE_LOG"
            for last in "$@"; do :; done
            PATH=/usr/bin:/bin exec mkdir -p "$last"
            """,
        "stat": """
            #!/bin/sh
            echo "stat $*" >> "$FAKE_LOG"
            for last in "$@"; do :; done
            bad=${FAKE_BAD_DIR:-}
            case $bad in ROOT/*) bad="$FAKE_ROOT/${bad#ROOT/}" ;; esac
            if [ "$last" = "$bad" ]; then echo "$FAKE_BAD_MODE"; else echo 0:755; fi
            """,
        "grep": """
            #!/bin/sh
            echo "grep $*" >> "$FAKE_LOG"
            PATH=/usr/bin:/bin exec grep "$@"
            """,
        "rm": """
            #!/bin/sh
            echo "rm $*" >> "$FAKE_LOG"
            PATH=/usr/bin:/bin exec rm "$@"
            """,
        "rmdir": """
            #!/bin/sh
            echo "rmdir $*" >> "$FAKE_LOG"
            for last in "$@"; do :; done
            PATH=/usr/bin:/bin rmdir "$last" 2>/dev/null
            exit 0
            """,
    ]

    /// `script` with its root paths pointed into `root`.
    static func pointed(_ script: String, at root: URL) -> String {
        script.replacingOccurrences(of: ServeSetup.passerFolder, with: root.appendingPathComponent("lib").path)
            .replacingOccurrences(of: ServeSetup.unitFolder, with: root.appendingPathComponent("etc").path)
            .replacingOccurrences(of: "/usr/bin/", with: root.appendingPathComponent("bin").path + "/")
    }

    /// Runs the setup's (or with `remove` the removal's) script under `/bin/sh`, as sudo would from uid 1000 (`uid`).
    func run(remove: Bool = false, uid: String? = "1000", env: [String: String] = [:], prepare: (URL) throws -> Void = { _ in }) throws -> Run {
        let root = scratch.url("serve-setup")
        for folder in ["bin", "etc"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        for (name, text) in Self.fakes { try installScript(text, at: root.appendingPathComponent("bin/\(name)")) }
        try prepare(root)
        let log = root.appendingPathComponent("log"), errors = root.appendingPathComponent("stderr")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        FileManager.default.createFile(atPath: errors.path, contents: nil)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", Self.pointed(ServeSetup.script(remove: remove), at: root)]
        // No PATH to find a program by: only what the script names by absolute path runs.
        var environment = ["PATH": "/nonexistent", "FAKE_LOG": log.path, "FAKE_ROOT": root.path].merging(env) { $1 }
        if let uid { environment["SUDO_UID"] = uid }
        process.environment = environment
        process.standardInput = FileHandle(forReadingAtPath: "/dev/null")
        process.standardOutput = FileHandle(forWritingAtPath: "/dev/null")
        process.standardError = try FileHandle(forWritingTo: errors)
        try process.run()
        guard waitForEnd(process) else { throw CocoaError(.executableLoad) }
        let logged = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        return Run(status: process.terminationStatus, stderr: (try? String(contentsOf: errors, encoding: .utf8)) ?? "",
                   log: logged.split(separator: "\n").map(String.init), root: root)
    }

    @Test func theUnitIsWrittenBeforeTheEntry() throws {
        let run = try run()
        #expect(run.status == 0, "\(run.stderr)\n\(run.log)")
        let steps = ["tailscale debug prefs", "stat -c %u:%a /usr/local/lib", "install -d -o root -g root -m 0755", "stat -c %u:%a \(run.root.path)/lib", "systemctl daemon-reload",
                     "systemctl enable --now vibeswitcher-serve-1000.socket", "systemctl is-active --quiet vibeswitcher-serve-1000.socket",
                     "systemctl enable --now vibeswitcher-serve-1000.service",
                     "tailscale serve --bg --yes --tls-terminated-tcp=47830 --proxy-protocol=2 tcp://127.0.0.1:47831", "tailscale saw the socket unit"]
        let indices = steps.map { run.at($0) }
        #expect(!indices.contains(nil), "\(run.log)")
        #expect(indices.compactMap { $0 } == indices.compactMap { $0 }.sorted(), "in this order: \(run.log)")
        #expect(run.log.filter { $0.hasPrefix("tailscale serve") }.count == 1, "one entry: \(run.log)")
        #expect(ServeSetup.parentChain.dropFirst().allSatisfy { run.log.contains("stat -c %u:%a \($0)") }, "the whole chain: \(run.log)")
        // What it wrote: the units from the line's literals, the uid in them; the passer exactly.
        let socket = try #require(run.file("etc/vibeswitcher-serve-1000.socket"))
        #expect(socket.contains("\n[Socket]\nListenStream=127.0.0.1:47831\nAccept=no\n"), "\(socket)")
        #expect(socket.contains("for uid 1000 "))
        // Neither unit can be rate-limited into stopping the socket and freeing the port.
        #expect(socket.contains("\nTriggerLimitIntervalSec=0\n"), "\(socket)")
        let service = try #require(run.file("etc/vibeswitcher-serve-1000.service"))
        #expect(service.contains("\nUser=1000\n") && service.contains("\nRequires=vibeswitcher-serve-1000.socket\n"), "\(service)")
        #expect(service.contains("\nStartLimitIntervalSec=0\n") && service.contains("\nRestart=always\n"), "\(service)")
        #expect(service.contains("ExecStart=\(run.root.path)/bin/python3 -I \(run.root.path)/lib/serve-pass.py /run/user/1000/vibeswitcher-serve.sock\n"), "\(service)")
        #expect(run.file("lib/serve-pass.py") == ServeSetup.passer.joined(separator: "\n") + "\n")
    }

    @Test func anOperatorStopsTheLineChangingNothing() throws {
        for env in [["FAKE_OPERATOR": "1"], ["FAKE_PREFS_FAIL": "1"]] {
            let run = try run(env: env)
            #expect(run.status != 0, "\(env)")
            #expect(run.log.filter { !$0.hasPrefix("grep ") } == ["tailscale debug prefs"], "\(env): \(run.log)")
            #expect(run.stderr.contains("nothing changed"), "\(run.stderr)")
            #expect(try FileManager.default.contentsOfDirectory(atPath: run.root.appendingPathComponent("etc").path).isEmpty, "\(env)")
            #expect(!FileManager.default.fileExists(atPath: run.root.appendingPathComponent("lib").path), "\(env)")
        }
        let named = try run(env: ["FAKE_OPERATOR": "1"])
        #expect(named.stderr.contains("\"OperatorUser\": \"someone\""), "who: \(named.stderr)")
        #expect(named.stderr.contains("/bin/tailscale set --operator= and run this line again"), "\(named.stderr)")
    }

    /// A folder above where root writes the passer that isn't root-only (another owner, or group or other write):
    /// the line stops there, nothing written into it, no unit, no entry.
    @Test func aParentNotRootOnlyStopsTheLine() throws {
        for (folder, mode) in [("/usr/local", "0:775"), ("/usr/local/lib", "0:757"), ("/usr", "1000:755"), ("/", "0:1777")] {
            let run = try run(env: ["FAKE_BAD_DIR": folder, "FAKE_BAD_MODE": mode])
            #expect(run.status != 0, "\(folder) \(mode)")
            #expect(run.at("stat -c %u:%a \(folder)") != nil, "\(run.log)")
            #expect(!run.log.contains { $0.hasPrefix("install") || $0.hasPrefix("systemctl") || $0.hasPrefix("tailscale serve") }, "nothing changed: \(folder): \(run.log)")
            #expect(run.file("lib/serve-pass.py") == nil && run.file("etc/vibeswitcher-serve-1000.socket") == nil, "\(folder)")
            #expect(run.stderr.contains("serve-setup: stopped: \(folder) is"), "\(run.stderr)")
        }
        // The new folder itself, once made, not root-only: stopped before anything is written in it.
        let made = try run(env: ["FAKE_BAD_DIR": "ROOT/lib", "FAKE_BAD_MODE": "0:777"])
        #expect(made.status != 0 && made.stderr.contains("is writable by others than root (0:777)"), "\(made.stderr)")
        #expect(made.file("lib/serve-pass.py") == nil && !made.log.contains { $0.hasPrefix("systemctl") || $0.hasPrefix("tailscale serve") }, "\(made.log)")
        // Already a link (install -d would follow it and change what it points at): stopped before install.
        let linked = try run { root in
            let elsewhere = root.appendingPathComponent("elsewhere")
            try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("lib"), withDestinationURL: elsewhere)
        }
        #expect(linked.status != 0 && linked.stderr.contains("is a link"), "\(linked.stderr)")
        #expect(!linked.log.contains { $0.hasPrefix("install") || $0.hasPrefix("systemctl") || $0.hasPrefix("tailscale serve") }, "\(linked.log)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: linked.root.appendingPathComponent("elsewhere").path).isEmpty)
        // Root's own, other write off (sticky bits aside): it goes on.
        let fine = try run(env: ["FAKE_BAD_DIR": "/usr", "FAKE_BAD_MODE": "0:2755"])
        #expect(fine.status == 0, "\(fine.stderr)")
    }

    /// The socket unit's bind fails (another account holds the port), or the unit isn't active: the line stops there,
    /// and serve's entry is never set.
    @Test func aFailedBindNeverPublishes() throws {
        for env in [["FAKE_BIND_FAILS": "1"], ["FAKE_INACTIVE": "1"]] {
            let run = try run(env: env)
            #expect(run.status != 0, "\(env)")
            #expect(run.at("systemctl enable --now vibeswitcher-serve-1000.socket") != nil, "\(env): \(run.log)")
            #expect(!run.log.contains { $0.hasPrefix("tailscale serve") }, "never published: \(env): \(run.log)")
        }
    }

    @Test func removeTakesTheEntryBeforeTheUnit() throws {
        let run = try run(remove: true) { root in
            try "unit".write(to: root.appendingPathComponent("etc/vibeswitcher-serve-1000.socket"), atomically: true, encoding: .utf8)
            try "unit".write(to: root.appendingPathComponent("etc/vibeswitcher-serve-1000.service"), atomically: true, encoding: .utf8)
            try FileManager.default.createDirectory(at: root.appendingPathComponent("lib"), withIntermediateDirectories: true)
            try "passer".write(to: root.appendingPathComponent("lib/serve-pass.py"), atomically: true, encoding: .utf8)
        }
        #expect(run.status == 0, "\(run.stderr)\n\(run.log)")
        let steps = ["tailscale serve --tls-terminated-tcp=47830 off", "tailscale serve status --json",
                     "systemctl disable --now vibeswitcher-serve-1000.service vibeswitcher-serve-1000.socket", "rm -f", "systemctl daemon-reload"]
        let indices = steps.map { run.at($0) }
        #expect(!indices.contains(nil), "\(run.log)")
        #expect(indices.compactMap { $0 } == indices.compactMap { $0 }.sorted(), "in this order: \(run.log)")
        #expect(!run.log.contains { $0.contains("serve reset") })
        #expect(run.file("etc/vibeswitcher-serve-1000.socket") == nil && run.file("etc/vibeswitcher-serve-1000.service") == nil)
        #expect(run.file("lib/serve-pass.py") == nil, "the passer goes with the last unit")
    }

    /// Anything still serving port 47830, or a route to port 47831 in any spelling, or what serve holds unreadable: the
    /// unit stays, holding the port.
    @Test func removeKeepsTheUnitWhileAnythingServesThePort() throws {
        let still = [
            #"{"TCP": {"47830": {"TCPForward": "127.0.0.1:47831", "TerminateTLS": "linuxhost.example.ts.net", "ProxyProtocol": 2}}}"#,
            #"{"TCP": {"443": {"HTTPS": true}}, "Web": {"linuxhost.example.ts.net:443": {"Handlers": {"/x": {"Proxy": "http://localhost:47831"}}}}}"#,
            #"{"TCP": {"9000": {"TCPForward": "127.0.0.1:47831"}}}"#,
        ]
        for status in still {
            let run = try run(remove: true, env: ["FAKE_SERVE_STATUS": status])
            #expect(run.status != 0, "\(status)")
            #expect(!run.log.contains { $0.hasPrefix("systemctl") || $0.hasPrefix("rm ") }, "\(status): \(run.log)")
            #expect(run.stderr.contains("the unit stays"), "\(run.stderr)")
        }
        let unreadable = try run(remove: true, env: ["FAKE_STATUS_FAIL": "1"])
        #expect(unreadable.status != 0 && !unreadable.log.contains { $0.hasPrefix("systemctl") || $0.hasPrefix("rm ") }, "\(unreadable.log)")
        // What else linuxhost serves (443's handlers) doesn't keep it.
        let others = try run(remove: true, env: ["FAKE_SERVE_STATUS": #"{"TCP": {"443": {"HTTPS": true}}, "Web": {"linuxhost.example.ts.net:443": {"Handlers": {"/": {"Proxy": "http://localhost:3000"}}}}}"#])
        #expect(others.status == 0, "\(others.stderr)")
    }

    /// Run as root itself, or with no uid from sudo: nothing runs.
    @Test func theLineNeedsTheUsersOwnUid() throws {
        for uid in [nil, "0", "", "10x0"] as [String?] {
            let run = try run(uid: uid)
            #expect(run.status != 0 && run.log.isEmpty, "\(String(describing: uid)): \(run.log)")
        }
    }

    /// Fixed text: one `sudo sh -c '…'` holding no `'` of its own; every program named by an absolute path of
    /// `ServeSetup.programs` (the runs above have no PATH: a bare name would fail them); nothing of the uid's home.
    @Test func theLineRunsOnlyRootOwnedProgramsWithLiterals() {
        for remove in [false, true] {
            let script = ServeSetup.script(remove: remove), line = ServeSetup.line(remove: remove)
            #expect(line == "sudo sh -c '\(script)'")
            #expect(!script.contains("'"), "no quote of its own")
            #expect(!line.contains("\n"), "one line")
            for word in ["~", "$HOME", "/home/", "/Users/", ".vibeswitcher", "$PATH", "$(cat", "eval ", ". /", "source "] {
                #expect(!script.contains(word), "\(word)")
            }
            // Each absolute program the script names is one of the fixed set (python3 only in the unit's ExecStart).
            let paths = script.matches(of: try! Regex("/usr/bin/[a-z0-9]+")).map { String(script[$0.range]) }
            for path in Set(paths) {
                #expect(ServeSetup.programs.contains(path) || path == ServeSetup.python, "\(path)")
            }
            #expect(!script.contains("serve reset"))
        }
        #expect(ServeSetup.passer.allSatisfy { !$0.contains("'") && !$0.contains("$") && !$0.contains("\\") && !$0.contains("`") })
    }

    /// The user guide's two lines are the endpoint's now (the seamless design's slice 7): root's helper turning reads on
    /// and off, byte for byte what `vibeswitcher serve-setup` and `--remove` print (VibeNodeTests' `ServeSetupTests` runs
    /// the command against the same blocks), each in its own block after its marker. Seamless 5's two lines are gone
    /// from the guide: no 47830 entry, no 127.0.0.1:47831 unit.
    @Test func theGuidesLinesAreTheCommandsByteForByte() throws {
        let guide = try String(contentsOf: Self.guide, encoding: .utf8)
        let helper = EndpointSetup.toolFolder + "/vibeswitcher-trust"
        for (marker, line) in [("<!-- serve-setup -->", "sudo -k \(helper) --reads on --from <generation>"),
                               ("<!-- serve-setup --remove -->", "sudo -k \(helper) --reads off --from <generation>")] {
            let after = try #require(guide.range(of: marker + "\n```sh\n"), "\(marker)")
            let rest = guide[after.upperBound...]
            let end = try #require(rest.range(of: "\n```"))
            #expect(String(rest[..<end.lowerBound]) == line, "\(marker)")
        }
        #expect(!guide.contains(ServeSetup.line()) && !guide.contains(ServeSetup.line(remove: true)))
        #expect(!guide.contains(ServeSetup.entry) && !guide.contains("--tls-terminated-tcp=47830"))
    }

    /// Never `localhost` or `[::1]`: another account can bind `[::1]` at the port. The script, the units, the passer, the
    /// guide's section and the host's check.
    @Test func theBackendIsSpelled127001Everywhere() throws {
        let guide = try String(contentsOf: Self.guide, encoding: .utf8)
        let section = try #require(guide.range(of: "### Reading from your other devices").map { String(guide[$0.lowerBound...].prefix(6000)) })
        for text in [ServeSetup.script(remove: false), ServeSetup.script(remove: true), ServeSetup.passer.joined(separator: "\n"), section] {
            #expect(!text.contains("localhost") && !text.contains("::1"), "\(text.prefix(80))")
            // Each 47831 is 127.0.0.1's, but the removal's pattern for any route to the port.
            for range in text.ranges(of: "47831") {
                let start = text.index(range.lowerBound, offsetBy: -10, limitedBy: text.startIndex) ?? text.startIndex
                let before = String(text[start..<range.lowerBound])
                #expect(before.hasSuffix("127.0.0.1:") || before.hasSuffix(" *:") || before.hasSuffix("port "), "\(before)")
            }
        }
        #expect(ServeSetup.script(remove: false).contains("ListenStream=127.0.0.1:47831"))
        #expect(ServeSetup.entry.hasSuffix("tcp://127.0.0.1:47831"))
        #expect(ServeBackend.address == "127.0.0.1" && ServeBackend.port == 47831)
        for address in ["localhost", "::1", "0.0.0.0", "127.0.0.2"] {
            #expect(HostWebListen.refusal(.serve, address: address, port: 47831, usersHost: true) != nil, "\(address)")
        }
        #expect(HostWebListen.refusal(.serve, address: "127.0.0.1", port: 47831, usersHost: true) == nil)
        #expect(HostWebListen.refusal(.serve, address: "127.0.0.1", port: 47830, usersHost: true) != nil)
    }

    static let guide = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("docs/guide/v2-try-it.md")
}

/// `ServeBackend`'s reading of `/proc/net/tcp`: root's listening row at 127.0.0.1:47831 is the unit's; another uid's
/// on that address or every address is someone else's; none is none; unreadable is unknown.
struct ServeBackendTests {
    static func row(_ local: String, uid: Int, inode: Int, state: String = "0A") -> String {
        "   0: \(local) 00000000:0000 \(state) 00000000:00000000 00:00000000 00000000  \(uid)        0 \(inode) 1 0000000000000000 100 0 0 10 0"
    }
    static let header = "  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode"

    @Test func theRowsAreRead() {
        // 127.0.0.1 is 0100007F as this machine stores it; 47831 is BAD7.
        let text = [Self.header, Self.row("0100007F:BAD7", uid: 0, inode: 4242), Self.row("00000000:0050", uid: 33, inode: 7),
                    Self.row("0100007F:BAD7", uid: 1000, inode: 9, state: "01"), "garbage"].joined(separator: "\n")
        #expect(ServeBackend.listenRows(text) == [.init(address: "127.0.0.1", port: 47831, uid: 0, inode: 4242), .init(address: "0.0.0.0", port: 80, uid: 33, inode: 7)])
        #expect(ServeBackend.holder(procNetTCP: text) == .root(inode: 4242))
    }

    @Test func theHolderIsTold() {
        #expect(ServeBackend.holder(procNetTCP: Self.header) == .none)
        #expect(ServeBackend.holder(procNetTCP: nil) == .unknown("/proc/net/tcp can't be read"))
        #expect(ServeBackend.holder(procNetTCP: [Self.header, Self.row("0100007F:BAD7", uid: 1000, inode: 5)].joined(separator: "\n")) == .other(uid: 1000, address: "127.0.0.1"))
        #expect(ServeBackend.holder(procNetTCP: [Self.header, Self.row("00000000:BAD7", uid: 1001, inode: 5)].joined(separator: "\n")) == .other(uid: 1001, address: "0.0.0.0"))
        // Root on every address isn't the unit's 127.0.0.1 socket.
        #expect(ServeBackend.holder(procNetTCP: [Self.header, Self.row("00000000:BAD7", uid: 0, inode: 5)].joined(separator: "\n")) == .other(uid: 0, address: "0.0.0.0"))
        #expect(ServeBackend.statusLine(.root(inode: 1)).contains("held by the system's socket unit"))
        #expect(ServeBackend.statusLine(.none).contains("isn't held") && ServeBackend.statusLine(.none).contains("vibeswitcher serve-setup"))
        #expect(ServeBackend.statusLine(.other(uid: 1000, address: "127.0.0.1")).contains("won't serve"))
    }
}
