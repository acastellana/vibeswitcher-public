import Foundation
import Testing
import VibeCore
@testable import VibeSwitcher

/// 2026-11-29: a worker typed `.build/debug/vibeswitcher wire-vectors …`; on this case-insensitive disk that is the Mac
/// app's binary, which ran with the worker's environment (the user's HOME, no sandbox home) and wrote the real state
/// folder: its log, the hook binary, shell requests. The real app binary of this build, started as the worker started
/// it, refuses at its first statement: one line on stderr, a non-zero exit, nothing written. The "real" state folder
/// here is a scratch stand-in (`DevCopy.standInVariable`, which can only add refusals): no run ever has the user's home.
@Suite struct DevCopyLaunchTests {
    private final class Anchor {}
    let temp = Scratch()

    static let app = Bundle(for: Anchor.self).bundleURL.deletingLastPathComponent().appendingPathComponent("VibeSwitcher")

    /// The app binary run with `arguments` in `environment`: its exit status, stdout and stderr.
    func run(_ arguments: [String], _ environment: [String: String]) async throws -> (status: Int32, out: String, err: String) {
        let process = Process()
        process.executableURL = Self.app
        process.arguments = arguments
        process.environment = environment
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        // Read as it writes, so a full pipe can't hold it; the wait is bounded (`exited` kills it past the hang guard).
        let read = DispatchGroup()
        nonisolated(unsafe) var outData = Data(), errData = Data()
        read.enter()
        Thread.detachNewThread { outData = out.fileHandleForReading.readDataToEndOfFile(); read.leave() }
        read.enter()
        Thread.detachNewThread { errData = err.fileHandleForReading.readDataToEndOfFile(); read.leave() }
        let ended = await exited(process)
        let readDone = await offPool { read.wait(timeout: .now() + 10) == .success }
        try #require(ended, "the app never ended within \(Int(hangGuard)) s: \(arguments)")
        try #require(readDone, "the app's output never ended after it did")
        return (process.terminationStatus, String(decoding: outData, as: UTF8.self), String(decoding: errData, as: UTF8.self))
    }

    /// Everything under `folder`, by path.
    func contents(_ folder: URL) -> [String] {
        (FileManager.default.enumerator(atPath: folder.path)?.allObjects as? [String] ?? []).sorted()
    }

    @Test(hostTestLimit) func aBuildOnTheAccountsStateRefusesAndWritesNothing() async throws {
        #expect(FileManager.default.isExecutableFile(atPath: Self.app.path))
        #expect(DevCopy.isStray(executable: Self.app.path))
        let standIn = temp.url("stand-in-home")
        try FileManager.default.createDirectory(at: standIn, withIntermediateDirectories: true)
        // The worker's environment: HOME the "user's" (the stand-in), no VIBESWITCHER_HOME, no sandbox.
        var worker = ProcessInfo.processInfo.environment
        worker["VIBESWITCHER_HOME"] = nil
        worker[MallocMode.variable] = nil
        worker["HOME"] = standIn.path
        worker["CFFIXED_USER_HOME"] = standIn.path
        worker[DevCopy.standInVariable] = standIn.path

        func refused(_ result: (status: Int32, out: String, err: String)) -> Bool {
            let lines = result.err.split(separator: "\n")
            return result.status == 78 && lines.count == 1 && lines[0].contains("refusing to run \(Self.app.path)")
                && lines[0].contains("not the installed app") && lines[0].contains(standIn.path + "/.vibeswitcher")
                && lines[0].contains("bash scripts/sandbox-app.sh run") && result.out.isEmpty
        }
        // First a mode that, without the refusal, only prints and exits (`--new` on a folder that isn't there): a
        // build missing the refusal fails here and the incident's command below never runs (it would start the app).
        let probe = try await run(["--new", "claude", standIn.appendingPathComponent("no-such-folder").path], worker)
        try #require(refused(probe), "status \(probe.status), stderr: \(probe.err), stdout: \(probe.out)")
        // The incident's own command, which fell through to the app's launch.
        let incident = try await run(["wire-vectors", "--out", standIn.appendingPathComponent("vectors").path], worker)
        #expect(refused(incident), "status \(incident.status), stderr: \(incident.err)")
        let installHooks = try await run(["--install-hooks"], worker)
        #expect(refused(installHooks), "status \(installHooks.status), stderr: \(installHooks.err)")
        // Nothing written in the stand-in home: no log, no hook, no state.
        #expect(contents(standIn).isEmpty, "\(contents(standIn))")

        // With the sandbox's variables (scripts/sandbox-app.sh: HOME, CFFIXED_USER_HOME, VIBESWITCHER_HOME in its state
        // folder), the same build runs as today: `--new` says the folder isn't there.
        let state = temp.url("sandbox-state")
        var sandbox = worker
        sandbox["HOME"] = state.appendingPathComponent("home").path
        sandbox["CFFIXED_USER_HOME"] = state.appendingPathComponent("home").path
        sandbox["VIBESWITCHER_HOME"] = state.appendingPathComponent("home/.vibeswitcher").path
        let missing = standIn.appendingPathComponent("no-such-folder").path
        let runs = try await run(["--new", "claude", missing], sandbox)
        #expect(runs.status == 1 && runs.out.contains("error: no such folder: \(missing)") && runs.err.isEmpty,
                "status \(runs.status), stdout: \(runs.out), stderr: \(runs.err)")
        #expect(contents(standIn).isEmpty, "\(contents(standIn))")
    }
}
