import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// An unknown argument on a state change in the user's voice is refused, not ignored (`RequestArguments`, the
/// architecture review's row 11), and the command line says when its server runs another build (`BuildMismatch`).
@Suite(.timeLimit(.minutes(5)))
struct RequestArgumentsTests {
    private let scratch = Scratch()

    @Test func anArgumentTheKindDoesntTakeIsBadArgs() throws {
        let refused = try #require(RequestArguments.refusal(.init(id: "1", kind: "lead", args: ["folder": .string("/p"), "gaol": .string("typo")], action: "a")))
        #expect(refused.re == "1" && refused.error?.code == "bad-args", "\(refused)")
        #expect(refused.error?.message.contains("gaol") == true && refused.error?.message.contains("goal") == true, "\(refused)")
        // Every argument it takes, one given as null among them, passes; so does none.
        #expect(RequestArguments.refusal(.init(id: "2", kind: "answer", args: ["card": .string("c"), "code": .string("ABCD"), "text": .string("t"),
                                                                             "version": .null], action: "a")) == nil)
        #expect(RequestArguments.refusal(.init(id: "3", kind: "stop", action: "a")) == nil)
        #expect(RequestArguments.refusal(.init(id: "4", kind: "stop", args: ["now": .bool(true)], action: "a"))?.error?.code == "bad-args")
        // A read's arguments aren't checked here.
        #expect(RequestArguments.refusal(.init(id: "5", kind: "questions", args: ["anything": .bool(true)])) == nil)
    }

    /// Through the server's path: refused before the vault records it, so nothing is done and nothing recorded.
    @Test(NodeTraits.linuxOnly) func anUnknownArgumentIsRefusedBeforeTheVaultRecordsIt() async throws {
        let world = try await CardWorld.make(scratch)
        defer { world.stop() }
        let action = UUID().uuidString.lowercased()
        let reply = try #require(await world.ask("tell", ["folder": .string(world.repo), "text": .string("hello"), "urgent": .bool(true)], action: action))
        #expect(reply.error?.code == "bad-args" && reply.error?.message.contains("urgent") == true, "\(reply)")
        #expect(await world.actions().filter { $0.action == action }.isEmpty)
        #expect(world.queue.sync { world.requests.accepted.isEmpty })
    }

    @Test func aServerOnAnotherBuildIsSaid() throws {
        let (a, b) = (String(repeating: "a", count: 40), String(repeating: "b", count: 40))
        let said = try #require(BuildMismatch.warning(own: a, server: b))
        #expect(said.contains(String(b.prefix(12))) && said.contains("vibeswitcher switch \(a)"), "\(said)")
        #expect(BuildMismatch.warning(own: a, server: a) == nil)
        #expect(BuildMismatch.warning(own: nil, server: b) == nil)
        #expect(BuildMismatch.warning(own: a, server: "unknown") == nil)
    }

    /// The command line's own build: the commit its build folder's `build-info` names, read through its path's
    /// links; none for a program outside a build's `bin`.
    @Test func theCommandLinesOwnBuildIsItsFoldersCommit() throws {
        let commit = String(repeating: "c", count: 40)
        let root = scratch.url("own-build")
        let build = root.appendingPathComponent(commit)
        let bin = build.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let program = bin.appendingPathComponent("vibeswitcher")
        try Data().write(to: program)
        try Data(#"{"format":1,"commit":"\#(commit)","binaries":{},"swift":"6","resolved":"\#(String(repeating: "d", count: 64))"}"#.utf8).write(to: build.appendingPathComponent(BuildInfo.fileName))
        let link = root.appendingPathComponent("vs")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: program)
        #expect(BuildMismatch.own(executable: link.path) == commit)
        let loose = root.appendingPathComponent("loose")
        try Data().write(to: loose)
        #expect(BuildMismatch.own(executable: loose.path) == nil)
    }

    /// On macOS and Linux alike, `BuildMismatch.ownExecutable()` resolves the running binary (not Linux-only
    /// `/proc/self/exe`) so `warnOfBuild` can inspect the build folder on both platforms.
    @Test func ownExecutableResolvesOnThisPlatform() {
        let path = BuildMismatch.ownExecutable()
        #expect(FileManager.default.isExecutableFile(atPath: path), "ownExecutable() returned unreadable path: \(path)")
        #expect(NodeFolders.resolved(path) != nil, "ownExecutable() did not resolve: \(path)")
    }

    /// A line longer than `TypedWord.ask`'s buffer pasted into `/dev/tty` is drained through its newline so the trailing
    /// bytes never leak into the parent shell's input buffer after the command exits; the next line stays the shell's.
    @Test func typedWordDrainsOverlongLineFromTTY() async throws {
        let shown = try await Self.typedOnTerminal(scratch, "tty-drain", then: "IFS= read -r next; printf 'NEXT=[%s]\\n' \"$next\"",
                                                   until: "NEXT=[") { _ in String(repeating: "A", count: 80) + "LEAKED_TAIL\nCLEAN_NEXT\n" }
        #expect(shown.contains("NEXT=[CLEAN_NEXT]"), "trailing bytes leaked to shell:\n\(shown)")
        #expect(!shown.contains("LEAKED_TAIL]"), "leaked tail read by shell:\n\(shown)")
    }

    /// A line past what `TypedWord.ask` keeps whose kept bytes trim to the code shown (the code, then spaces, then more)
    /// is the wrong code, not the code: refused, and nothing reaches the shell after it.
    @Test func anOverlongLineStartingWithTheCodeIsWrong() async throws {
        let shown = try await Self.typedOnTerminal(scratch, "tty-overlong", then: "IFS= read -r next; printf 'NEXT=[%s]\\n' \"$next\"",
                                                   until: "NEXT=[", showsOutput: true) { code in
            code + String(repeating: " ", count: 70) + "TAIL\nCLEAN_NEXT\n"
        }
        #expect(shown.contains(TypedOutcome.wrong.refusal), "an overlong line was taken as the code:\n\(shown)")
        #expect(shown.contains("NEXT=[CLEAN_NEXT]") && !shown.contains("TAIL]"), "\(shown)")
    }

    /// `vibeswitcher status --ack` on a fresh fake terminal (its controlling terminal, the host's `--pty-exec`) of a
    /// scratch home, then `then` in the same shell; once its prompt shows, `answer` (given the code shown) is written to
    /// the terminal. What the terminal showed, read until `until` and the end of that line came (30 s at most).
    /// `showsOutput`: the command's own output goes to the terminal too (else to /dev/null).
    static func typedOnTerminal(_ scratch: Scratch, _ name: String, then: String, until: String, showsOutput: Bool = false,
                                answer: @escaping @Sendable (String) -> String) async throws -> String {
        let opened = Platform.Terminals.open(rows: 24, cols: 200)
        guard case .success(let pty) = opened else { throw CocoaError(.fileReadUnknown) }
        defer {
            Sys.close(pty.master)
            Sys.close(pty.slave)
        }
        let home = scratch.url(name)
        let testDir = home.appendingPathComponent("v2/test")
        try FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: true)
        // A journal stand-in, so `status --ack` goes on to `TypedWord.ask`'s prompt (an empty file: nothing is written to it).
        FileManager.default.createFile(atPath: testDir.appendingPathComponent("journal.sock").path, contents: nil)
        let cli = builtProducts.appendingPathComponent("vibeswitcher-cli").path
        let host = builtProducts.appendingPathComponent("vibeswitcher-host").path
        let script = "'\(cli)' status --ack\(showsOutput ? "" : " >/dev/null 2>&1"); \(then)"
        var spawn = Platform.Spawn(executable: host, arguments: [host, "--pty-exec", "/bin/sh", "-c", script])
        spawn.stdin = .path(pty.devicePath, flags: Platform.Terminals.launcherOpenFlags)
        spawn.stdout = .sameAsStdin
        spawn.stderr = .sameAsStdin
        spawn.group = .ownSession
        spawn.environment = ProcessInfo.processInfo.environment.merging(["VIBESWITCHER_HOME": home.path]) { $1 }.map { "\($0.key)=\($0.value)" }
        let pid = try await startRetrying(spawn)
        let master = pty.master
        let shown = await offPool { () -> String in
            var seen = Data()
            var sent = false
            var chunk = [UInt8](repeating: 0, count: 4096)
            var patience = Patience(30)
            let prompt = try! Regex(#"Type ([A-Z0-9]+) and Enter"#)
            while patience.lasts() {
                var watched = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
                if poll(&watched, 1, 100) <= 0 { continue }
                let count = Sys.read(master, &chunk, chunk.count)
                if count <= 0 { break }
                seen.append(contentsOf: chunk[0..<count])
                let text = String(decoding: seen, as: UTF8.self)
                if !sent, let match = text.firstMatch(of: prompt), let code = match.output[1].substring {
                    sent = true
                    let bytes = Array(answer(String(code)).utf8)
                    _ = bytes.withUnsafeBytes { Sys.write(master, $0.baseAddress!, bytes.count) }
                }
                if let at = text.range(of: until), text[at.upperBound...].contains("\n") { break }
            }
            return String(decoding: seen, as: UTF8.self)
        }
        _ = await offPool { collected(pid, within: 10) }
        return shown
    }
}
