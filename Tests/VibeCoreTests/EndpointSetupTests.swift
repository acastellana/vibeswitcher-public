import Foundation
import Testing
@testable import VibeCore

/// The endpoint's setup line (`EndpointSetup`; the two-nodes design's first setup, the second review's "authenticate
/// the guard at first setup"): its script run as it is under `/bin/sh`, with every root path pointed at a scratch
/// folder, an empty PATH (only a program named by absolute path can run) and fakes that log each call, as
/// `ServeSetupTests` runs seamless 5's. Nothing is installed without `yes`; what is installed is the bytes that were
/// hashed, even when the checkout's file changes after staging; the guard's script, service and timer are among the
/// five; the line enables no unit; a folder another account could write stops it.
struct EndpointSetupTests {
    private let scratch = Scratch()
    private let commit = String(repeating: "a", count: 40)

    struct Run {
        var status: Int32
        var stdout: String
        var stderr: String
        var log: [String]
        var root: URL

        func file(_ path: String) -> String? { try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
        func at(_ prefix: String) -> Int? { log.firstIndex { $0.hasPrefix(prefix) } }
    }

    /// The fakes: each logs its name and arguments. `install` copies (or makes a folder), `sha256sum` hashes for real
    /// and then, with FAKE_SWAP, rewrites the checkout's copy of the file it hashed; `python3` stands for the updater.
    static let fakes: [String: String] = [
        "stat": """
            #!/bin/sh
            echo "stat $*" >> "$FAKE_LOG"
            for last in "$@"; do :; done
            if [ "$last" = "${FAKE_BAD_DIR:-}" ]; then echo "$FAKE_BAD_MODE"; exit 0; fi
            case $last in */staging) echo 0:700 ;; *) echo 0:755 ;; esac
            """,
        "install": """
            #!/bin/sh
            echo "install $*" >> "$FAKE_LOG"
            for last in "$@"; do :; done
            case "$*" in
            "-d "*) PATH=/usr/bin:/bin exec mkdir -p "$last" ;;
            esac
            prev=; for arg in "$@"; do source=$prev; prev=$arg; done
            PATH=/usr/bin:/bin cp "$source" "$last"
            """,
        "sha256sum": """
            #!/bin/sh
            echo "sha256sum $*" >> "$FAKE_LOG"
            if [ -x /usr/bin/sha256sum ]; then /usr/bin/sha256sum "$1"; else /usr/bin/shasum -a 256 "$1"; fi
            if [ -n "${FAKE_SWAP:-}" ]; then echo "# swapped after it was hashed" >> "$FAKE_CHECKOUT/scripts/endpoint/${1##*/}"; fi
            """,
        "rm": """
            #!/bin/sh
            echo "rm $*" >> "$FAKE_LOG"
            PATH=/usr/bin:/bin exec rm "$@"
            """,
        "mv": """
            #!/bin/sh
            echo "mv $*" >> "$FAKE_LOG"
            PATH=/usr/bin:/bin exec mv "$@"
            """,
        "systemctl": """
            #!/bin/sh
            echo "systemctl $*" >> "$FAKE_LOG"
            """,
        "python3": """
            #!/bin/sh
            echo "python3 $*" >> "$FAKE_LOG"
            """,
    ]

    /// `script` with its root paths pointed into `root`.
    static func pointed(_ script: String, at root: URL) -> String {
        script.replacingOccurrences(of: EndpointSetup.staging, with: root.appendingPathComponent("staging").path)
            .replacingOccurrences(of: EndpointSetup.toolFolder, with: root.appendingPathComponent("libexec").path)
            .replacingOccurrences(of: EndpointSetup.trustFolder, with: root.appendingPathComponent("trust").path)
            .replacingOccurrences(of: EndpointSetup.unitFolder + "/", with: root.appendingPathComponent("units").path + "/")
            .replacingOccurrences(of: "/usr/bin/", with: root.appendingPathComponent("bin").path + "/")
            .replacingOccurrences(of: "/dev/tty", with: root.appendingPathComponent("tty").path)
    }

    /// Runs the setup's (or the `--tools`) script as sudo would from uid 1000, the user typing `answer`.
    func run(tools: Bool = false, answer: String = "yes\n", uid: String? = "1000", arguments: [String]? = nil, env: [String: String] = [:],
             prepare: (URL) throws -> Void = { _ in }) throws -> Run {
        let root = scratch.url("endpoint-setup")
        for folder in ["bin", "units", "checkout/scripts/endpoint"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        for (name, text) in Self.fakes { try installScript(text, at: root.appendingPathComponent("bin/\(name)")) }
        for file in EndpointSetup.files {
            try "the \(file.name) of the checkout\n".write(to: root.appendingPathComponent("checkout/scripts/endpoint/\(file.name)"), atomically: true, encoding: .utf8)
        }
        try answer.write(to: root.appendingPathComponent("tty"), atomically: true, encoding: .utf8)
        try prepare(root)
        let log = root.appendingPathComponent("log"), out = root.appendingPathComponent("stdout"), errors = root.appendingPathComponent("stderr")
        for file in [log, out, errors] { FileManager.default.createFile(atPath: file.path, contents: nil) }
        let checkout = root.appendingPathComponent("checkout").path
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", Self.pointed(EndpointSetup.script(tools: tools), at: root), "endpoint-setup"] + (arguments ?? (tools ? [checkout] : [checkout, commit]))
        var environment = ["PATH": "/nonexistent", "FAKE_LOG": log.path, "FAKE_CHECKOUT": checkout].merging(env) { $1 }
        if let uid { environment["SUDO_UID"] = uid }
        process.environment = environment
        process.standardInput = FileHandle(forReadingAtPath: "/dev/null")
        process.standardOutput = try FileHandle(forWritingTo: out)
        process.standardError = try FileHandle(forWritingTo: errors)
        try process.run()
        guard waitForEnd(process) else { throw CocoaError(.executableLoad) }
        return Run(status: process.terminationStatus, stdout: (try? String(contentsOf: out, encoding: .utf8)) ?? "",
                   stderr: (try? String(contentsOf: errors, encoding: .utf8)) ?? "",
                   log: ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init), root: root)
    }

    /// Where each of the five lands under the scratch root.
    private func installedPath(_ file: EndpointSetup.File) -> String {
        (file.folder == EndpointSetup.toolFolder ? "libexec/" : "units/") + file.name
    }

    @Test func theFiveAreInstalledFromTheStagedBytesThenTheUpdaterTakesOver() throws {
        let run = try run()
        #expect(run.status == 0, "\(run.stderr)\n\(run.log)")
        // The five: the helper, the updater, and the guard's script, service and timer.
        #expect(EndpointSetup.files.map(\.name) == ["vibeswitcher-trust", "vibeswitcher-endpoint-update", "vibeswitcher-endpoint-guard",
                                                    "vibeswitcher-endpoint-guard.service", "vibeswitcher-endpoint-guard.timer"])
        for file in EndpointSetup.files {
            #expect(run.file(installedPath(file)) == "the \(file.name) of the checkout\n", "\(file.name)")
            // Hashed where it was staged, then installed from there with its mode, by a rename.
            let staged = run.root.appendingPathComponent("staging/\(file.name)").path
            let hashed = try #require(run.at("sha256sum \(staged)"), "\(run.log)")
            let installed = try #require(run.at("install -o root -g root -m \(file.mode) \(staged) "), "\(run.log)")
            let staging = try #require(run.at("install -o root -g root -m 0600 \(run.root.path)/checkout/scripts/endpoint/\(file.name) \(staged)"), "\(run.log)")
            #expect(staging < hashed && hashed < installed, "\(file.name): \(run.log)")
            #expect(run.stdout.contains("  \(staged)\n"), "its digest is shown: \(run.stdout)")
            #expect(run.file("staging/\(file.name)") == nil, "nothing left staged")
        }
        // Every digest before the question, the question before any install into place.
        let lastHash = try #require(run.log.lastIndex { $0.hasPrefix("sha256sum ") })
        let firstInstall = try #require(run.log.firstIndex { $0.hasPrefix("install -o root -g root -m 0755 ") })
        #expect(lastHash < firstInstall)
        #expect(run.stdout.contains("vibeswitcher nodes helper-digest") && run.stdout.contains("Type yes if all five match"))
        // The line enables and starts nothing itself: it reloads, then hands over to the published updater.
        #expect(run.log.filter { $0.hasPrefix("systemctl") } == ["systemctl daemon-reload"], "\(run.log)")
        #expect(run.log.last == "python3 -I -S \(run.root.path)/libexec/vibeswitcher-endpoint-update --setup \(commit) --from \(run.root.path)/checkout", "\(run.log)")
        // The staging folder is root-only, and the whole chain was checked first.
        #expect(run.at("install -d -o root -g root -m 0700 \(run.root.path)/staging") != nil)
        #expect(EndpointSetup.chain.allSatisfy { run.log.contains("stat -c %u:%a \($0)") }, "\(run.log)")
        #expect(run.log.contains { $0.hasPrefix("stat -L -c %u:%a ") && $0.hasSuffix("/python3") })
    }

    @Test func nothingIsInstalledWithoutYes() throws {
        for answer in ["no\n", "", "y\n", "YES\n"] {
            let run = try run(answer: answer)
            #expect(run.status != 0, "\(answer)")
            #expect(run.stderr.contains("stopped, nothing installed"), "\(run.stderr)")
            #expect((try? FileManager.default.contentsOfDirectory(atPath: run.root.appendingPathComponent("libexec").path)) ?? [] == [], "\(answer)")
            #expect(try FileManager.default.contentsOfDirectory(atPath: run.root.appendingPathComponent("units").path).isEmpty, "\(answer)")
            #expect(try FileManager.default.contentsOfDirectory(atPath: run.root.appendingPathComponent("staging").path).isEmpty, "\(answer)")
            #expect(!run.log.contains { $0.hasPrefix("systemctl") || $0.hasPrefix("python3") || $0.hasPrefix("mv") }, "\(answer): \(run.log)")
            // The digests were shown before it asked.
            #expect(run.log.filter { $0.hasPrefix("sha256sum") }.count == 5)
        }
    }

    /// The checkout's files change right after each was hashed (a program of the account's racing the line): what is
    /// installed is still exactly what was staged, hashed and compared.
    @Test func whatIsInstalledIsWhatWasHashed() throws {
        let run = try run(env: ["FAKE_SWAP": "1"])
        #expect(run.status == 0, "\(run.stderr)")
        for file in EndpointSetup.files {
            #expect(run.file("checkout/scripts/endpoint/\(file.name)")?.contains("# swapped after it was hashed") == true, "the checkout did change")
            let installed = try #require(run.file(installedPath(file)))
            #expect(installed == "the \(file.name) of the checkout\n", "\(file.name): \(installed)")
            // The digest shown is the installed bytes'.
            let digest = BuildInfo.sha256(of: Data(installed.utf8))
            #expect(run.stdout.contains("\(digest)  "), "\(file.name): \(run.stdout)")
        }
    }

    /// A link or a missing file among the five in the checkout: stopped before anything is hashed or installed.
    @Test func aFileThatIsNotRegularStopsTheLine() throws {
        for name in ["vibeswitcher-endpoint-guard.timer", "vibeswitcher-trust"] {
            for link in [true, false] {
                let run = try run { root in
                    let file = root.appendingPathComponent("checkout/scripts/endpoint/\(name)")
                    try FileManager.default.removeItem(at: file)
                    if link { try FileManager.default.createSymbolicLink(at: file, withDestinationURL: root.appendingPathComponent("tty")) }
                }
                #expect(run.status != 0 && run.stderr.contains("\(name) is not a regular file"), "\(run.stderr)")
                #expect(!run.log.contains { $0.hasPrefix("sha256sum") || $0.hasPrefix("mv") || $0.hasPrefix("systemctl") || $0.hasPrefix("python3") }, "\(run.log)")
            }
        }
    }

    /// A folder above where root writes or runs from that another account could change: stopped, nothing staged.
    @Test func aChainFolderWritableByOthersStopsTheLine() throws {
        for (folder, mode) in [("/usr/local", "0:775"), ("/usr/bin", "0:757"), ("/etc", "1000:755"), ("/etc/systemd", "0:777"), ("/", "0:1777")] {
            let run = try run(env: ["FAKE_BAD_DIR": folder, "FAKE_BAD_MODE": mode])
            #expect(run.status != 0, "\(folder) \(mode)")
            #expect(run.stderr.contains("endpoint-setup: stopped: \(folder) is"), "\(run.stderr)")
            #expect(!run.log.contains { $0.hasPrefix("install") || $0.hasPrefix("sha256sum") || $0.hasPrefix("systemctl") || $0.hasPrefix("python3") }, "\(folder): \(run.log)")
        }
        // The interpreter the tools run under.
        let interpreter = try run(env: ["FAKE_BAD_MODE": "1000:755"]) { root in
            try installScript(Self.fakes["stat"]!.replacingOccurrences(of: "${FAKE_BAD_DIR:-}", with: root.appendingPathComponent("bin/python3").path),
                              at: root.appendingPathComponent("bin/stat"))
        }
        #expect(interpreter.status != 0 && interpreter.stderr.contains("python3 is not owned by root"), "\(interpreter.stderr)")
        #expect(!interpreter.log.contains { $0.hasPrefix("install") }, "\(interpreter.log)")
        // A link where a folder of root's is to be made.
        let linked = try run { root in
            let elsewhere = root.appendingPathComponent("elsewhere")
            try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("libexec"), withDestinationURL: elsewhere)
        }
        #expect(linked.status != 0 && linked.stderr.contains("is a link"), "\(linked.stderr)")
        #expect(try FileManager.default.contentsOfDirectory(atPath: linked.root.appendingPathComponent("elsewhere").path).isEmpty)
    }

    /// `--tools`: the same staging, comparison and publication of the five, and nothing else: no updater run.
    @Test func toolsReplacesTheFiveOnly() throws {
        let run = try run(tools: true)
        #expect(run.status == 0, "\(run.stderr)")
        for file in EndpointSetup.files { #expect(run.file(installedPath(file)) == "the \(file.name) of the checkout\n") }
        #expect(!run.log.contains { $0.hasPrefix("python3") }, "\(run.log)")
        #expect(run.log.filter { $0.hasPrefix("systemctl") } == ["systemctl daemon-reload"])
        #expect(try self.run(tools: true, answer: "no\n").status != 0)
    }

    /// Not from sudo, no checkout path, or no 40-digit commit: stopped before anything.
    @Test func itsArgumentsAreChecked() throws {
        let checkout = "/somewhere/checkout"
        for (uid, arguments) in [(nil, [checkout, commit]), ("0", [checkout, commit]), ("1000", ["checkout", commit]), ("1000", [checkout]),
                                 ("1000", [checkout, "abc"]), ("1000", [checkout, String(repeating: "A", count: 40)]), ("1000", [])] as [(String?, [String])] {
            let run = try run(uid: uid, arguments: arguments)
            #expect(run.status != 0, "\(String(describing: uid)) \(arguments)")
            #expect(run.log.isEmpty, "\(arguments): \(run.log)")
        }
    }

    /// The printed lines: fixed text in single quotes (so the script holds none), `sudo -k`, the arguments quoted.
    @Test func theLinesAreOneQuotedWord() {
        for tools in [false, true] { #expect(!EndpointSetup.script(tools: tools).contains("'")) }
        let line = EndpointSetup.line(checkout: "/home/al/dev/vibe switcher", commit: commit)
        #expect(line.hasPrefix("sudo -k sh -c 'set -eu; ") && line.hasSuffix("' endpoint-setup '/home/al/dev/vibe switcher' '\(commit)'"), "\(line.suffix(120))")
        #expect(EndpointSetup.toolsLine(checkout: "/c").hasSuffix("' endpoint-setup '/c'"))
        #expect(EndpointSetup.updateLine(checkout: "/c", commit: commit) == "sudo -k /usr/local/libexec/vibeswitcher-endpoint-update '\(commit)' --from '/c'")
        // Every program the script runs is one of `programs`, by absolute path.
        let script = EndpointSetup.script(tools: false)
        for word in script.split(whereSeparator: { " ;()\"".contains($0) }) where word.hasPrefix("/usr/") && !word.hasPrefix("/usr/local") && word != "/usr/bin" && word != "/usr" {
            #expect(EndpointSetup.programs.contains(String(word)), "\(word)")
        }
    }
}
