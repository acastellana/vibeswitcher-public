import Foundation
import Testing
@testable import VibeCore
@testable import VibeHost

/// The server child's first statement in the proof mode (the Mac spec's "Phase 1's steps 10 and 11", "The server child's
/// first statement"): the built `vibeswitcher-server` started with `--host-proof` as a checked host starts it, on a
/// scratch home, refuses before anything else when it was given no host port, an environment outside its list, or a
/// test flag: each exit and its line, nothing served. (The clear before them is K-M16's measured call, pinned as `main`'s
/// first statement by `ServerLintTests.theServersFirstStatementIsTheClear`.) Mac only.
@Suite(.enabled(if: Platform.ChildProof.isAvailable, "the Mac's child proof: Mach messages"), .serialized, hostTestLimit)
struct ServerFirstStatementTests {
    let scratch = Scratch()
    var server: String { (hostLauncher as NSString).deletingLastPathComponent + "/" + BuildInfo.server }

    /// The server started with `arguments` and `environment` (a scratch home's), given a port of this process's as its
    /// registered port when `port`: its exit status and what it wrote.
    func run(_ arguments: [String], extra: [String: String] = [:], port: Bool = true) throws -> (status: Int32, said: String) {
        let folder = scratch.url("vsfs")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("home"), withIntermediateDirectories: true)
        let out = folder.appendingPathComponent("out").path
        var spawn = Platform.Spawn(executable: server, arguments: [server] + arguments)
        var environment = ["HOME": folder.appendingPathComponent("home").path, "PATH": "/usr/bin:/bin", "TMPDIR": scratchRoot.path]
        environment.merge(extra) { $1 }
        spawn.environment = environment.map { "\($0.key)=\($0.value)" }
        spawn.stdin = .path("/dev/null", flags: O_RDONLY)
        spawn.stdout = .path(out, flags: O_WRONLY | O_CREAT | O_APPEND, mode: 0o600)
        spawn.stderr = .path(out, flags: O_WRONLY | O_CREAT | O_APPEND, mode: 0o600)
        let held = port ? Platform.ChildProof.Port.make() : nil
        defer { held?.destroy() }
        // No port: an empty slot 0 given, not this process's own registered ports (which a spawn passes on otherwise).
        spawn.registeredPort = held?.name ?? 0
        guard case .success(let pid) = spawn.start() else { throw CocoaError(.executableLoad) }
        var status: Int32 = 0
        var patience = Patience(60)
        while waitpid(pid, &status, WNOHANG) == 0 {
            guard patience.waited(0.01) else { kill(pid, SIGKILL); waitpid(pid, &status, 0); break }
        }
        return (status & 0x7f == 0 ? (status >> 8) & 0xff : -1, ProofImpostor.said(out))
    }

    let base = [Platform.ChildProof.flag, "--host-socket", "/nonexistent/host.sock", "--root", "/nonexistent"]

    @Test func aProofModeServerWithoutItsPortRefuses() throws {
        let (status, said) = try run(base, port: false)
        #expect(status == 78, "\(said)")
        #expect(said.contains("not started: it was given no host port"), "\(said)")
    }

    @Test func aProofModeServerRefusesAnEnvironmentOutsideItsList() throws {
        let (status, said) = try run(base, extra: ["DYLD_PRINT_LIBRARIES": "1"])
        #expect(status == 78, "\(said)")
        #expect(said.contains("its environment holds what a server child's host never gives it (DYLD_PRINT_LIBRARIES)"), "\(said)")
    }

    /// A listed name given twice (Foundation's dictionary would show one): refused.
    @Test func aProofModeServerRefusesANameGivenTwice() throws {
        let folder = scratch.url("vsfs2")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("home"), withIntermediateDirectories: true)
        let out = folder.appendingPathComponent("out").path
        var spawn = Platform.Spawn(executable: server, arguments: [server] + base)
        spawn.environment = ["HOME=\(folder.appendingPathComponent("home").path)", "PATH=/usr/bin:/bin", "TMPDIR=\(scratchRoot.path)",
                             "SWIFT_BACKTRACE=enable=no", "SWIFT_BACKTRACE=enable=yes"]
        spawn.stdin = .path("/dev/null", flags: O_RDONLY)
        spawn.stdout = .path(out, flags: O_WRONLY | O_CREAT | O_APPEND, mode: 0o600)
        spawn.stderr = .path(out, flags: O_WRONLY | O_CREAT | O_APPEND, mode: 0o600)
        let held = try #require(Platform.ChildProof.Port.make())
        defer { held.destroy() }
        spawn.registeredPort = held.name
        guard case .success(let pid) = spawn.start() else { throw CocoaError(.executableLoad) }
        var status: Int32 = 0
        var patience = Patience(60)
        while waitpid(pid, &status, WNOHANG) == 0 {
            guard patience.waited(0.01) else { kill(pid, SIGKILL); waitpid(pid, &status, 0); break }
        }
        #expect(status & 0x7f == 0 && (status >> 8) & 0xff == 78, "\(ProofImpostor.said(out))")
        #expect(ProofImpostor.said(out).contains("gives SWIFT_BACKTRACE twice"), "\(ProofImpostor.said(out))")
    }

    @Test(arguments: ["--test-no-inotify", "--test-lists-unhosted"]) func aProofModeServerRefusesTestFlags(_ flag: String) throws {
        let (status, said) = try run(base + [flag])
        #expect(status == 64, "\(said)")
        #expect(said.contains("takes no test flags (\(flag))"), "\(said)")
    }

    @Test func aProofModeServerTakesNoInheritedConnector() throws {
        let (status, said) = try run(base + ["--host-connector", "3"])
        #expect(status == 64, "\(said)")
        #expect(said.contains("takes its connector from its host's handout"), "\(said)")
    }
}
