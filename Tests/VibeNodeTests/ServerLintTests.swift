import Foundation
import Testing

/// The server never execs (the stage 2 plan's Task 8a, S2-D1; the security architecture document's S2): it is started
/// by the host from a sealed copy, non-dumpable from its exec, and holds the app's connector. An exec of anything
/// else would leave that process dumpable (a readable image) with whatever it hadn't closed, and an exec of its own
/// file would run what is on disk now, not the copy the host checked. So `Sources/vibeswitcher-server` and
/// `Sources/VibeNode` call no `execve` or `execv` (nor their `p`/`e` forms, nor `fexecve`), no
/// `Platform.Spawn(…).replaceProcess()`, no `HostHandover.exec`, no `BinaryWatch` (which restarts a process in place
/// when its file changes), and never ask the host for a connection by its path (`viaConnector: false`): its
/// connections are its connector's. Comments and string literals don't count. Since the engine's E1 it reads the server
/// that exists (`theServerIsThere`).
struct ServerLintTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The folders the rule covers, relative to the repository (one that doesn't exist yet holds nothing).
    static let covered = ["Sources/vibeswitcher-server", "Sources/VibeNode"]

    /// What the rule refuses, each with what it says.
    static let refused: [(pattern: String, what: String)] = [
        (#"\bf?execv[pe]*\s*\("#, "an exec"),
        (#"\bf?execve?\b"#, "an exec"),
        (#"\.replaceProcess\s*\("#, "a spawn that replaces the process"),
        (#"\bHostHandover\s*\.\s*exec\b"#, "a handover's exec"),
        (#"\bBinaryWatch\b"#, "a watch that restarts the process in place"),
        (#"\bviaConnector\s*:\s*false\b"#, "a connection by the host's path"),
    ]

    /// `text` with its comments and string literals blanked (each byte but a newline made a space), so a name in a doc
    /// comment or a message isn't a call, and lines keep their numbers.
    static func code(_ text: String) -> String {
        var bytes = Array(text.utf8)
        var index = 0
        func blank(_ from: Int, _ to: Int) {
            for at in from..<min(to, bytes.count) where bytes[at] != UInt8(ascii: "\n") { bytes[at] = UInt8(ascii: " ") }
        }
        while index < bytes.count {
            let byte = bytes[index], next = index + 1 < bytes.count ? bytes[index + 1] : 0
            if byte == UInt8(ascii: "/"), next == UInt8(ascii: "/") {
                let end = bytes[index...].firstIndex(of: UInt8(ascii: "\n")) ?? bytes.count
                blank(index, end)
                index = end
            } else if byte == UInt8(ascii: "/"), next == UInt8(ascii: "*") {
                var end = index + 2
                while end + 1 < bytes.count, !(bytes[end] == UInt8(ascii: "*") && bytes[end + 1] == UInt8(ascii: "/")) { end += 1 }
                blank(index, end + 2)
                index = end + 2
            } else if byte == UInt8(ascii: "\"") {
                // A string on one line (a multi-line one's lines are blanked line by line the same way), escapes kept
                // inside it.
                var end = index + 1
                while end < bytes.count, bytes[end] != UInt8(ascii: "\""), bytes[end] != UInt8(ascii: "\n") {
                    end += bytes[end] == UInt8(ascii: "\\") ? 2 : 1
                }
                blank(index + 1, end)
                index = end + 1
            } else {
                index += 1
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Each refused use in `text`, as "LINE: WHAT".
    static func findings(in text: String) -> [String] {
        let code = code(text)
        var found: [String] = []
        for (number, line) in code.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            // Simple word boundaries: Unicode's (the default) don't break a word at a dot between letters, so
            // `\b` would miss `Glibc.execve`.
            for (pattern, what) in refused where line.contains(try! Regex(pattern).wordBoundaryKind(.simple)) {
                found.append("\(number + 1): \(what)")
                break
            }
        }
        return found
    }

    /// The rule reads real code: the server's main and the engine's server are there.
    @Test func theServerIsThere() {
        for file in ["Sources/vibeswitcher-server/main.swift", "Sources/VibeNode/Server/ServerStart.swift", "Sources/VibeNode/Server/NodeServer.swift"] {
            #expect(FileManager.default.fileExists(atPath: Self.repo.appendingPathComponent(file).path), "\(file)")
        }
    }

    @Test func theServerNeverExecs() throws {
        var found: [String] = []
        for folder in Self.covered {
            let root = Self.repo.appendingPathComponent(folder)
            guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in walker where file.pathExtension == "swift" {
                let text = try String(contentsOf: file, encoding: .utf8)
                found += Self.findings(in: text).map { "\(folder)/\(file.path.dropFirst(root.path.count + 1)):\($0)" }
            }
        }
        #expect(found.isEmpty, "\(found.joined(separator: "\n"))")
    }

    /// The server's first statement, in every mode, is the clear of its exception ports (the Mac spec's "Phase 1's steps
    /// 10 and 11", "The server child's first statement"): the first line of `main.swift` that isn't a comment, an import
    /// or blank; SIGPIPE settled next (the proof mode may write its refusal); then its proof mode
    /// (`ServerHandout.takeIfAsked`), before anything else reads its arguments.
    @Test func theServersFirstStatementIsTheClear() throws {
        let text = try String(contentsOf: Self.repo.appendingPathComponent("Sources/vibeswitcher-server/main.swift"), encoding: .utf8)
        let statements = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("//") && !$0.hasPrefix("import ") }
        #expect(statements.first == "if !Platform.ChildProof.clearExceptionPorts() { _exit(71) }", "\(statements.prefix(3))")
        #expect(statements.dropFirst().first == "signal(SIGPIPE, SIG_IGN)", "\(statements.prefix(3))")
        #expect(statements.dropFirst(2).first == "let arguments = ServerHandout.takeIfAsked(CommandLine.arguments)", "\(statements.prefix(3))")
        #expect(!statements.dropFirst(3).contains { $0.contains("CommandLine.arguments") }, "the server reads its raw arguments after its proof")
        // Then its hardening statements, all four, in their canonical order, then its start (what PlatformLint's
        // SIGPIPE rule held before SIGPIPE moved up).
        #expect(Array(statements.dropFirst(3)) == ["Platform.ProcessSelf.closeInheritedImage()", "_ = Platform.ProcessSelf.harden()",
                                                  "if ServerStart.isTraced { _exit(75) }", "ServerStart.markConnector(arguments)",
                                                  "ServerStart.run(arguments)"], "\(statements)")
    }

    /// The genuine server proves itself before it forks or starts anything (the Mac spec's "Phase 1's steps 10 and
    /// 11": a registered port doesn't survive a fork, so a server that forked first could never prove, and would be
    /// refused at every start): its proof mode is `main`'s third statement (`theServersFirstStatementIsTheClear`), and
    /// the proof mode's own file starts no process, forks nothing and execs nothing. A change that does fails here, not
    /// silently at a node's start (the in-process checked host's tests, `CheckedServerChildTests`, would then time out).
    @Test func theServerProvesBeforeItForksAnything() throws {
        let text = try String(contentsOf: Self.repo.appendingPathComponent("Sources/VibeNode/Server/ServerHandout.swift"), encoding: .utf8)
        let code = Self.code(text)
        for call in ["fork(", "vfork(", "posix_spawn", "Platform.Spawn(", "Process(", "execv", "replaceProcess(", "system("] {
            #expect(!code.contains(call), "ServerHandout.swift calls \(call) before its proof")
        }
    }

    /// H1 (docs/process/v2-h1-plan.md): the server binds no web socket of its own; it takes the session host's
    /// (`WebBind.host`, over its connector). A listening socket is made in only two places, each for a process with no
    /// host (an in-process test): `WebBind.direct` and `WebListener.start` without a `bindWith`; and the server's start
    /// hands its web `WebBind.forServer`, the host's form on both systems (the Mac's H1, v2-mac-tasks.md item 9).
    @Test func theServerBindsNoWebSocketOfItsOwn() throws {
        var found: [String] = []
        let allowed: Set<String> = ["Sources/VibeNode/Web/WebBind.swift", "Sources/VibeNode/Web/WebListener.swift"]
        for folder in Self.covered {
            let root = Self.repo.appendingPathComponent(folder)
            guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in walker where file.pathExtension == "swift" {
                let path = "\(folder)/\(file.path.dropFirst(root.path.count + 1))"
                let code = Self.code(try String(contentsOf: file, encoding: .utf8))
                for pattern in [#"\bPlatform\s*\.\s*TCP\s*\.\s*listen(OnLoopback)?\s*\("#, #"(?<![.\w])bind\s*\([^()]*,[^()]*,"#]
                where code.range(of: pattern, options: .regularExpression) != nil && !allowed.contains(path) {
                    found.append("\(path): \(pattern)")
                }
            }
        }
        #expect(found.isEmpty, "\(found.joined(separator: "\n"))")
        let start = Self.code(try String(contentsOf: Self.repo.appendingPathComponent("Sources/VibeNode/Server/ServerStart.swift"), encoding: .utf8))
        #expect(start.range(of: #"bind:\s*\.forServer\(connector:\s*parsed\.connector"#, options: .regularExpression) != nil)
    }

    /// The rule on a fixture: each refused form found, on its line; a name in a comment or a string isn't.
    @Test func theRuleFindsEachForm() {
        let fixture = """
            execve(path, argv, envp)
            _ = execv(path, argv)
            _ = Platform.Spawn(executable: path, arguments: [path]).replaceProcess()
            throw HostHandover.exec(path, arguments: [], inherit: nil)
            let watch = BinaryWatch(path: path)
            let connection = try HostConnection(path: socket, viaConnector: false)
            // execve( in a comment, BinaryWatch too
            log("never execve(, never viaConnector: false")
            let fine = HostConnection(path: socket)
            _ = fexecve(fd, argv, envp)
            _ = Glibc.fexecve(fd, a, e)
            let exec = Glibc.fexecve
            _ = Glibc.execve(path, argv, envp)
            """
        #expect(Self.findings(in: fixture) == ["1: an exec", "2: an exec", "3: a spawn that replaces the process", "4: a handover's exec",
                                               "5: a watch that restarts the process in place", "6: a connection by the host's path",
                                               "10: an exec", "11: an exec", "12: an exec", "13: an exec"])
    }
}
