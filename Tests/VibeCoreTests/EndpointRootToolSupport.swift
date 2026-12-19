import Foundation
import Testing
@testable import VibeCore

/// A scratch stand-in for linuxhost's root, for the endpoint's root tools (scripts/endpoint/: the guard and the updater;
/// `GuardTests`, `UpdaterTests`, `MigrationTests`). Nothing of the machine's is touched: every path a tool's CONFIG names
/// is pointed into `root` (through Tests/Tools/endpoint-tool-harness.py, which runs the tool's own bytes), the uid its
/// root checks expect is the test's own, and every program is a fake in `root/bin` that logs its call to `root/log`
/// and answers from files in `root/state` and the flags in `root/flags`:
///
/// - `tailscale`: `serve status --json` prints `state/serve.json`; `serve … off` and `serve --bg …` change it;
///   `debug prefs`. Flags: `status-fails`, `status-hangs`, `status-garbage`, `off-ignored`, `off-fails`, `off-hangs`,
///   `publish-fails`, `operator`, `prefs-fail`.
/// - `systemctl`: `enable --now vibeswitcher-endpoint.socket` adds root's LISTEN row on 127.0.0.1:847 to `proc/net/tcp`
///   (flag `bind-fails`: it fails instead); starting the service makes `proc/4242` and writes the pin file (flags
///   `service-fails`, `no-pin`, `no-main-pid`); `is-active` (flag `inactive`).
/// - `getcap` prints `state/getcap` (flags `getcap-fails`, `getcap-hangs`); `journalctl` prints `state/journal` (flag
///   `journal-fails`); `getent passwd` reads `state/passwd`, which `useradd` appends to (the test's own uid, so the
///   tool's chown and its /proc owner check work unprivileged; flag `endpoint-other-uid`: another uid for vs-endpoint).
/// - `git`: a checkout is `state/commits/<id>/`; `checkout` copies it into the clone (flags `source-lacks-commit`,
///   `bad-pack`, `wrong-head`). `setpriv` logs the account and runs the rest. `swift` (in the toolchain archive the
///   test makes) writes the product (flags `build-fails`, `product-is-link`).
final class FakeRoot {
    let root: URL
    let uid = Int(getuid())

    /// The repository's folder (this file is Tests/VibeCoreTests/EndpointRootToolSupport.swift).
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let python = "/usr/bin/python3"
    static let harness = repo.appendingPathComponent("Tests/Tools/endpoint-tool-harness.py").path
    static func tool(_ name: String) -> String { repo.appendingPathComponent("scripts/endpoint/\(name)").path }

    /// A commit id of 40 hex digits, the digit `digit` repeated.
    static func commit(_ digit: Character) -> String { String(repeating: digit, count: 40) }

    /// What every fake starts with: its root (the nearest folder above it holding `flags`), its flags, its log line.
    static let prelude = #"""
        #!/usr/bin/python3
        import json, os, shutil, signal, sys
        root = os.path.dirname(os.path.abspath(__file__))
        while not os.path.isdir(os.path.join(root, "flags")):
            root = os.path.dirname(root)
        args = sys.argv[1:]
        def at(*parts): return os.path.join(root, *parts)
        def flag(name): return os.path.exists(at("flags", name))
        def log(line):
            with open(at("log"), "a") as handle: handle.write(line + "\n")
        def text(path, default=""):
            try:
                with open(path) as handle: return handle.read()
            except OSError: return default
        log(os.path.basename(__file__) + " " + " ".join(args))

        """#

    static let fakes: [String: String] = [
        "tailscale": #"""
            path = at("state", "serve.json")
            def save(config):
                with open(path + ".new", "w") as handle: json.dump(config, handle)
                os.replace(path + ".new", path)
            if args == ["serve", "status", "--json"]:
                if flag("status-hangs"): signal.pause()
                if flag("status-fails"): sys.exit(1)
                if flag("status-garbage"): print("no json here"); sys.exit(0)
                sys.stdout.write(text(path, "{}")); sys.exit(0)
            if args[:1] == ["serve"] and args[-1:] == ["off"]:
                if flag("off-hangs"): signal.pause()
                port = args[1].split("=")[1]
                config = json.loads(text(path, "{}"))
                if port not in (config.get("TCP") or {}): sys.stderr.write("error: handler does not exist\n"); sys.exit(1)
                if not flag("off-ignored"):
                    config["TCP"].pop(port)
                    save(config)
                sys.exit(1 if flag("off-fails") else 0)
            if args[:2] == ["serve", "--bg"]:
                if flag("publish-fails"): sys.stderr.write("error: serve failed\n"); sys.exit(1)
                port = [arg for arg in args if arg.startswith("--tls-terminated-tcp=")][0].split("=")[1]
                config = json.loads(text(path, "{}"))
                config.setdefault("TCP", {})[port] = {"TCPForward": args[-1].replace("tcp://", ""), "TerminateTLS": "linuxhost.tail1234.ts.net", "ProxyProtocol": 2}
                save(config)
                sys.exit(0)
            if args == ["debug", "prefs"]:
                if flag("prefs-fail"): sys.exit(1)
                prefs = {"ControlURL": "https://controlplane.tailscale.com"}
                if flag("operator"): prefs["OperatorUser"] = "someone"
                print(json.dumps(prefs, indent=2)); sys.exit(0)
            sys.exit(0)
            """#,
        "systemctl": #"""
            table = at("proc", "net", "tcp")
            if args[:2] == ["enable", "--now"] and "vibeswitcher-endpoint.socket" in args:
                if flag("bind-fails"): sys.stderr.write("Job failed: Address already in use\n"); sys.exit(1)
                row = "   9: 0100007F:034F 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 31337 1 0000000000000000 100 0 0 10 0\n"
                if "0100007F:034F 00000000:0000 0A" not in text(table):
                    with open(table, "a") as handle: handle.write(row)
            if "vibeswitcher-endpoint.service" in args and args[:1] in (["restart"], ["start"]):
                if flag("service-fails"): sys.stderr.write("Job failed\n"); sys.exit(1)
                os.makedirs(at("proc", "4242"), exist_ok=True)
                if not flag("no-pin"):
                    os.makedirs(at("run", "vibeswitcher-endpoint"), exist_ok=True)
                    with open(at("run", "vibeswitcher-endpoint", "pin"), "w") as handle: handle.write("node 00 nAbC linuxhost.tail1234.ts.net\n")
            if args[:1] == ["is-active"]: sys.exit(3 if flag("inactive") else 0)
            if args[:1] == ["show"]: print("0" if flag("no-main-pid") else "4242")
            sys.exit(0)
            """#,
        "getcap": #"""
            if flag("getcap-hangs"): signal.pause()
            if flag("getcap-fails"): sys.exit(1)
            sys.stdout.write(text(at("state", "getcap")))
            """#,
        "journalctl": #"""
            if flag("journal-fails"): sys.stderr.write("No journal files were found\n"); sys.exit(1)
            sys.stdout.write(text(at("state", "journal")))
            """#,
        "getent": #"""
            for line in text(at("state", "passwd")).split("\n"):
                fields = line.split(":")
                if len(fields) >= 4 and args[:1] == ["passwd"] and args[1] in (fields[0], fields[2]):
                    print(line); sys.exit(0)
            sys.exit(2)
            """#,
        "useradd": #"""
            uid = os.getuid() + (1 if args[-1] == "vs-endpoint" and flag("endpoint-other-uid") else 0)
            with open(at("state", "passwd"), "a") as handle:
                handle.write("%s:x:%d:%d::/nonexistent:/usr/sbin/nologin\n" % (args[-1], uid, os.getgid()))
            """#,
        "setpriv": #"""
            rest = args[args.index("--") + 1:]
            os.execv(rest[0], rest)
            """#,
        "git": #"""
            folder = None
            while args and args[0] in ("-C", "-c"):
                if args[0] == "-C": folder = args[1]
                args = args[2:]
            if args[:1] == ["init"]:
                os.makedirs(os.path.join(args[-1], ".git"), exist_ok=True)
            elif args[:1] == ["pack-objects"]:
                commit = sys.stdin.read().strip()
                if flag("source-lacks-commit"): sys.stderr.write("fatal: bad revision '%s'\n" % commit); sys.exit(128)
                with open(at("state", "packed-as"), "w") as handle: handle.write("%d\n" % os.getuid())
                sys.stdout.write("PACK of " + commit + " from " + folder)
            elif args[:1] == ["index-pack"]:
                if flag("bad-pack"): sys.stderr.write("fatal: pack has bad object\n"); sys.exit(128)
                with open(os.path.join(folder, ".git", "last-pack"), "w") as handle: handle.write(sys.stdin.read())
            elif args[:2] == ["cat-file", "-e"]:
                sys.exit(0 if os.path.isdir(at("state", "commits", args[2].split("^")[0])) else 1)
            elif args[:1] == ["checkout"]:
                for name in os.listdir(folder):
                    if name != ".git":
                        path = os.path.join(folder, name)
                        shutil.rmtree(path) if os.path.isdir(path) else os.unlink(path)
                shutil.copytree(at("state", "commits", args[-1]), folder, dirs_exist_ok=True)
                with open(os.path.join(folder, ".git", "HEAD-id"), "w") as handle:
                    handle.write(("f" * 40 if flag("wrong-head") else args[-1]) + "\n")
            elif args[:2] == ["rev-parse", "HEAD"]:
                sys.stdout.write(text(os.path.join(folder, ".git", "HEAD-id")))
            sys.exit(0)
            """#,
        "swift": #"""
            if flag("build-fails"): sys.stderr.write("error: fatalError\nerror: the compile failed\n"); sys.exit(1)
            scratch, package = args[args.index("--scratch-path") + 1], args[args.index("--package-path") + 1]
            os.makedirs(os.path.join(scratch, "release"), exist_ok=True)
            product = os.path.join(scratch, "release", "vibeswitcher-endpoint")
            if flag("product-is-link"):
                os.symlink(at("state", "serve.json"), product)
            else:
                with open(product, "w") as handle: handle.write("endpoint built from " + text(os.path.join(package, ".git", "HEAD-id")))
            with open(at("state", "built-with"), "w") as handle:
                handle.write(json.dumps({"home": os.environ.get("HOME"), "cache": os.environ.get("XDG_CACHE_HOME"), "tmp": os.environ.get("TMPDIR")}))
            """#,
    ]

    /// The header and the rows of `proc/net/tcp`.
    static let tableHeader = "  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n"

    init(_ scratch: Scratch, prefix: String = "endpoint-root") throws {
        root = scratch.url(prefix)
        for folder in ["bin", "flags", "state/commits", "proc/net", "proc/sys", "etc/vibeswitcher", "etc/systemd/system", "usr/bin", "usr/local/libexec",
                       "usr/local/src", "usr/local/lib", "var/lib", "home/user/bin", "home/user/checkout", "toolchain-src/swift-9.9.9/usr/bin"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        for (name, body) in Self.fakes where name != "swift" {
            try installScript(Self.script(body), at: root.appendingPathComponent("bin/\(name)"))
        }
        try installScript(Self.script(Self.fakes["swift"]!), at: root.appendingPathComponent("toolchain-src/swift-9.9.9/usr/bin/swift"))
        write("log", "")
        write("state/serve.json", "{}")
        write("state/passwd", "user:x:1000:1000::/home/user:/bin/bash\n")
        write("proc/sys/port_start", "1024\n")
        setTable(listening: [("127.0.0.1", 847, 0)])
    }

    /// A fake's text: the prelude and its body, each a Swift literal indented alike.
    static func script(_ body: String) -> String { prelude + body + "\n" }

    func path(_ relative: String) -> String { root.appendingPathComponent(relative).path }

    func write(_ relative: String, _ text: String) {
        let url = root.appendingPathComponent(relative)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: Data(text.utf8))
    }

    func read(_ relative: String) -> String? { try? String(contentsOfFile: path(relative), encoding: .utf8) }

    func exists(_ relative: String) -> Bool { FileManager.default.fileExists(atPath: path(relative)) }

    func flag(_ name: String, _ on: Bool = true) {
        if on { write("flags/\(name)", "") } else { try? FileManager.default.removeItem(atPath: path("flags/\(name)")) }
    }

    /// The fakes' calls so far, one a line.
    var log: [String] { (read("log") ?? "").split(separator: "\n").map(String.init) }

    /// The index of the first logged call starting with `prefix`.
    func at(_ prefix: String) -> Int? { log.firstIndex { $0.hasPrefix(prefix) } }

    /// The record's events, without their times.
    var history: [String] {
        (read("etc/vibeswitcher/serve-history") ?? "").split(separator: "\n").map { $0.split(separator: " ").dropFirst().joined(separator: " ") }
    }

    /// The record with `events` appended, each at a fixed time.
    func record(_ events: [String]) {
        write("etc/vibeswitcher/serve-history", (read("etc/vibeswitcher/serve-history") ?? "") + events.map { "2026-12-01T10:00:00Z \($0)\n" }.joined())
    }

    /// What the fake Tailscale serves: each port's TCP forward target.
    func serve(_ forwards: [Int: String]) {
        let tcp = forwards.mapValues { ["TCPForward": $0, "TerminateTLS": "linuxhost.tail1234.ts.net", "ProxyProtocol": 2] as [String: Any] }
        let config: [String: Any] = forwards.isEmpty ? [:] : ["TCP": Dictionary(uniqueKeysWithValues: tcp.map { (String($0.key), $0.value) })]
        write("state/serve.json", String(decoding: try! JSONSerialization.data(withJSONObject: config, options: [.sortedKeys]), as: UTF8.self))
    }

    /// The ports the fake Tailscale serves now.
    var served: [Int] {
        guard let data = read("state/serve.json")?.data(using: .utf8), let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tcp = config["TCP"] as? [String: Any] else { return [] }
        return tcp.keys.compactMap(Int.init).sorted()
    }

    static func hex(_ address: String, _ port: Int) -> String {
        let octets = address.split(separator: ".").compactMap { UInt32($0) }
        let word = octets[0] | octets[1] << 8 | octets[2] << 16 | octets[3] << 24
        return String(format: "%08X:%04X", word, UInt16(port))
    }

    /// `proc/net/tcp`: its LISTEN rows and its ESTABLISHED ones (client side: a local port, the remote it reaches).
    func setTable(listening: [(address: String, port: Int, uid: Int)], established: [(local: Int, remote: Int, uid: Int)] = []) {
        var text = Self.tableHeader
        var number = 0
        for row in listening {
            text += "   \(number): \(Self.hex(row.address, row.port)) 00000000:0000 0A 00000000:00000000 00:00000000 00000000  \(row.uid)        0 \(1000 + number) 1 0000000000000000 100 0 0 10 0\n"
            number += 1
        }
        for row in established {
            text += "   \(number): \(Self.hex("127.0.0.1", row.local)) \(Self.hex("127.0.0.1", row.remote)) 01 00000000:00000000 00:00000000 00000000  \(row.uid)        0 \(1000 + number) 1 0000000000000000 20 4 30 10 -1\n"
            number += 1
        }
        write("proc/net/tcp", text)
    }

    /// The guard's CONFIG on this root. `deadline`: 60 s, patience for the fakes (Python started on a loaded machine
    /// missed linuxhost's 5 s); the cases about the deadline itself pass linuxhost's 5 s.
    func guardConfig(deadline: Double = 60) -> [String: Any] {
        ["root_uid": uid, "proc_net_tcp": path("proc/net/tcp"), "port_start": path("proc/sys/port_start"),
         "rootlesskit_folders": [path("usr/bin"), path("home/*/bin")], "getcap": path("bin/getcap"), "tailscale": path("bin/tailscale"),
         "history": path("etc/vibeswitcher/serve-history"), "deadline": deadline, "environment": ["PATH": "/usr/bin:/bin", "LANG": "C"]]
    }

    /// One run of a tool: its status and what it said.
    struct Run {
        var status: Int32
        var stdout: String
        var stderr: String
    }

    /// `tool` (a name in scripts/endpoint) run through the harness with `config` laid over its CONFIG.
    func run(_ tool: String, config: [String: Any], _ arguments: [String] = []) throws -> Run {
        let id = UUID().uuidString
        let configPath = path("state/config-\(id).json")
        try JSONSerialization.data(withJSONObject: config).write(to: URL(fileURLWithPath: configPath))
        let out = path("state/stdout-\(id)"), err = path("state/stderr-\(id)")
        FileManager.default.createFile(atPath: out, contents: nil)
        FileManager.default.createFile(atPath: err, contents: nil)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Self.python)
        process.arguments = ["-I", "-S", Self.harness, Self.tool(tool), configPath] + arguments
        process.environment = ["PATH": "/nonexistent"]
        process.standardInput = FileHandle(forReadingAtPath: "/dev/null")
        process.standardOutput = FileHandle(forWritingAtPath: out)
        process.standardError = FileHandle(forWritingAtPath: err)
        try process.run()
        guard waitForEnd(process) else { throw CocoaError(.executableLoad) }
        return Run(status: process.terminationStatus, stdout: (try? String(contentsOfFile: out, encoding: .utf8)) ?? "",
                   stderr: (try? String(contentsOfFile: err, encoding: .utf8)) ?? "")
    }
}

// MARK: The updater's fixtures

extension FakeRoot {
    static let updater = "vibeswitcher-endpoint-update"

    /// The caller's checkout (any folder: the fake git only names it).
    var checkout: String { path("home/user/checkout") }

    /// A commit the fake git can check out: the repository's own unit templates in its tree, and `files` beside them.
    func commit(_ id: String, files: [String: String] = [:]) throws {
        for unit in ["vibeswitcher-endpoint.socket", "vibeswitcher-endpoint.service"] {
            write("state/commits/\(id)/scripts/endpoint/units/\(unit)", try String(contentsOfFile: Self.tool("units/\(unit)"), encoding: .utf8))
        }
        for (name, text) in files { write("state/commits/\(id)/\(name)", text) }
    }

    /// The toolchain archive (its `usr/bin/swift` the fake), made once: its path.
    func toolchainArchive() throws -> String {
        let archive = path("state/toolchain.tar.gz")
        guard !FileManager.default.fileExists(atPath: archive) else { return archive }
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-czf", archive, "-C", path("toolchain-src"), "swift-9.9.9"]
        tar.standardOutput = FileHandle(forWritingAtPath: "/dev/null")
        tar.standardError = FileHandle(forWritingAtPath: "/dev/null")
        try tar.run()
        guard waitForEnd(tar), tar.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
        return archive
    }

    /// The updater's CONFIG on this root: the caller uid 1000 (`state/passwd`), the terminal's answer in `state/tty-in`
    /// and its questions in `state/tty-out`, the toolchain the archive above under `digest` (nil: its real one), short waits.
    func updaterConfig(digest: String? = nil, extra: [String: Any] = [:]) throws -> [String: Any] {
        let archive = try toolchainArchive()
        let guardConfig = path("state/guard-config.json")
        try JSONSerialization.data(withJSONObject: self.guardConfig()).write(to: URL(fileURLWithPath: guardConfig))
        if !exists("state/tty-in") { write("state/tty-in", "") }
        let real = BuildInfo.sha256(of: try Data(contentsOf: URL(fileURLWithPath: archive)))
        let config: [String: Any] = [
            "root_uid": uid, "sudo_uid": 1000, "platform": "test",
            "toolchains": ["test": ["version": "9.9.9", "url": "file://" + archive, "sha256": digest ?? real]],
            "toolchain_folder": path("usr/local/lib/vibeswitcher-swift"), "clone": path("usr/local/src/vibeswitcher"),
            "source_staging": path("usr/local/src/.vibeswitcher-staging"), "build_folder": path("var/lib/vibeswitcher-build"),
            "libexec": path("usr/local/libexec"), "web_folder": path("usr/local/share/vibeswitcher-endpoint/web"),
            "unit_folder": path("etc/systemd/system"), "trust_folder": path("etc/vibeswitcher"),
            "history": path("etc/vibeswitcher/serve-history"), "pin_file": path("run/vibeswitcher-endpoint/pin"),
            "old_passer": path("usr/local/lib/vibeswitcher/serve-pass.py"), "proc": path("proc"), "port_start": path("proc/sys/port_start"),
            "tailscale": path("bin/tailscale"), "systemctl": path("bin/systemctl"), "git": path("bin/git"), "tar": "/usr/bin/tar",
            "setpriv": path("bin/setpriv"), "getent": path("bin/getent"), "useradd": path("bin/useradd"), "journalctl": path("bin/journalctl"),
            "guard": [Self.python, "-I", "-S", Self.harness, Self.tool("vibeswitcher-endpoint-guard"), guardConfig],
            "tty_in": path("state/tty-in"), "tty_out": path("state/tty-out"),
            "start_wait": 0.2, "cutover_wait": 0.2, "poll": 0.05, "environment": ["PATH": "/usr/bin:/bin", "LANG": "C"],
            // Patience for the fakes, as the guard's: no case here is about a command's deadline.
            "deadline": 60.0,
        ]
        return config.merging(extra) { $1 }
    }

    /// Seamless 5 as its setup line left it for uid 1000: its mapping, its units and passer; port 847 free.
    func seamless5() {
        serve([443: "127.0.0.1:8443", 47830: "127.0.0.1:47831"])
        write("etc/systemd/system/vibeswitcher-serve-1000.socket", "[Socket]\nListenStream=127.0.0.1:47831\n")
        write("etc/systemd/system/vibeswitcher-serve-1000.service", "[Service]\nUser=1000\n")
        write("usr/local/lib/vibeswitcher/serve-pass.py", "# passer\n")
        setTable(listening: [("127.0.0.1", 47831, 0)])
    }

    /// The endpoint as an earlier setup left it: its program and units (an older version's), its accounts, its service
    /// running with its pin written, published on `port` and recorded.
    func installed(port: Int = 47832) {
        write("usr/local/libexec/vibeswitcher-endpoint", "an older endpoint\n")
        write("etc/systemd/system/vibeswitcher-endpoint.socket", "an older socket unit\n")
        write("etc/systemd/system/vibeswitcher-endpoint.service", "an older service unit\n")
        write("etc/vibeswitcher/1000/.keep", "")
        write("state/passwd", (read("state/passwd") ?? "") + "vs-endpoint:x:\(uid):\(getgid())::/nonexistent:/usr/sbin/nologin\n"
            + "vs-endpoint-build:x:\(uid):\(getgid())::/nonexistent:/usr/sbin/nologin\n")
        write("proc/4242/.keep", "")
        write("run/vibeswitcher-endpoint/pin", "node 00 nAbC linuxhost.tail1234.ts.net\n")
        serve([443: "127.0.0.1:8443", port: "127.0.0.1:847"])
        record(["snapshot 443,\(port)", "chosen \(port)", "published \(port) 127.0.0.1:847"])
        setTable(listening: [("127.0.0.1", 847, 0)])
    }

    /// What is installed now, to compare before and after a run that must change nothing: the program, both units.
    var installedNow: [String?] {
        ["usr/local/libexec/vibeswitcher-endpoint", "etc/systemd/system/vibeswitcher-endpoint.socket",
         "etc/systemd/system/vibeswitcher-endpoint.service"].map(read)
    }

    func setup(_ commit: String, extra: [String: Any] = [:], digest: String? = nil) throws -> Run {
        try run(Self.updater, config: try updaterConfig(digest: digest, extra: extra), ["--setup", commit, "--from", checkout])
    }

    func update(_ commit: String, extra: [String: Any] = [:], digest: String? = nil) throws -> Run {
        try run(Self.updater, config: try updaterConfig(digest: digest, extra: extra), [commit, "--from", checkout])
    }
}
