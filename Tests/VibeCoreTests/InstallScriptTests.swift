import Foundation
import Testing
import VibeCore

/// `installScript`: a fake command it has just installed runs at once while the process starts children meanwhile, as
/// a full run's other tests do. Linux won't run a file that any process holds open for writing ("Text file busy",
/// ETXTBSY), and a child keeps every descriptor of this process that isn't close-on-exec: a script written here could
/// be held so (LoadHarnessTests' fake xcode-select, linux CI 43840361847). Here each child keeps them for 50 ms.
@Suite struct InstallScriptTests {
    let temp = Scratch()

    @Test func aScriptJustInstalledRunsWhileTheProcessStartsChildren() async throws {
        let folder = temp.url("install-script")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let children = Children()
        let spawning = Thread { children.spawnUntilStopped() }
        spawning.start()
        let refused = await offPool { () -> [String] in
            defer { children.stopAndWait() }
            var refused: [String] = []
            for index in 0..<60 {
                let script = folder.appendingPathComponent("tool-\(index)")
                do {
                    try installScript("#!/bin/sh\necho ran-\(index)\n", at: script)
                    let run = Process()
                    run.executableURL = script
                    let pipe = Pipe()
                    run.standardOutput = pipe
                    try run.run()
                    let said = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    waitForEnd(run)
                    if run.terminationStatus != 0 || said != "ran-\(index)\n" { refused.append("\(index): said \(said)") }
                } catch {
                    refused.append("\(index): \(error)")
                }
            }
            return refused
        }
        #expect(refused.isEmpty, "\(refused.count) of 60 scripts didn't run, the first: \(refused.first ?? "")")
        #expect(children.started > 0)
    }

    /// The product's own writer, `VibePaths.writePrivate`, the same: a program it has just written (a repository hook's
    /// copy and its shim in the git guard's store, which git runs at the next commit) is held by none of the children
    /// the process started meanwhile, which keep every descriptor they inherit. One that held it open for writing would
    /// make every commit there fail ("Text file busy") for as long as it lives: five GitGuard tests so, in a full run on
    /// 24 cores. Each program is run too; a refusal fails the test when a started child holds the file then. One no
    /// started child holds is a child caught between its clone and its exec, which holds every descriptor, close-on-exec
    /// ones too, for those microseconds: no writer can prevent that, and it is over by the time `posix_spawn` returns.
    /// Linux only: the Mac runs a file open for writing, and has no /proc to look in.
    @Test(.enabled(if: !Platform.CodeIdentity.isAvailable, "Linux only: the Mac runs a file another process holds open for writing"))
    func aProgramWritePrivateJustWroteIsHeldByNoChildStartedMeanwhile() async throws {
        let folder = temp.url("write-private")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let children = Children()
        let spawning = Thread { children.spawnUntilStopped() }
        spawning.start()
        let refused = await offPool { () -> [String] in
            defer { children.stopAndWait() }
            var refused: [String] = []
            for index in 0..<60 {
                let program = folder.appendingPathComponent("hook-\(index)")
                do {
                    try VibePaths.writePrivate(Data("#!/bin/sh\nexit 0\n".utf8), to: program)
                    let held = children.holding(program.path)
                    guard held.isEmpty else {
                        refused.append("\(index): held by started children (pid fd): \(held)")
                        continue
                    }
                    guard chmod(program.path, 0o700) == 0 else { throw Platform.Errno(code: errno) }
                    var run = Platform.Spawn(executable: program.path, arguments: [program.path])
                    run.stdin = .path("/dev/null", flags: O_RDONLY)
                    let pid: pid_t
                    switch run.start() {
                    case .success(let started): pid = started
                    case .failure(let failure) where failure.code == ETXTBSY:
                        let held = children.holding(program.path)
                        if !held.isEmpty { refused.append("\(index): Text file busy, held by started children (pid fd): \(held)") }
                        continue
                    case .failure(let failure): throw failure
                    }
                    var status: Int32 = 0
                    var reaped: pid_t = 0
                    var patience = Patience()
                    repeat {
                        reaped = waitpid(pid, &status, WNOHANG)
                    } while (reaped == 0 || (reaped < 0 && errno == EINTR)) && patience.waited(0.001)
                    if reaped == 0 {
                        kill(pid, SIGKILL)
                        _ = waitpid(pid, &status, 0)
                    }
                    if reaped != pid || status != 0 { refused.append("\(index): ended with status \(status)") }
                } catch {
                    refused.append("\(index): \(error)")
                }
            }
            return refused
        }
        #expect(refused.isEmpty, "\(refused.count) of 60 programs were held or didn't run, the first: \(refused.first ?? "")")
        #expect(children.started > 0)
    }

    /// Children started with `posix_spawn` and nothing closed: each keeps every descriptor of this process that isn't
    /// close-on-exec, for its 50 ms. At most 64 at once.
    private final class Children: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        private var live: [pid_t] = []
        private var count = 0
        private let done = DispatchSemaphore(value: 0)
        var started: Int { lock.withLock { count } }

        func spawnUntilStopped() {
            let arguments: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sleep"), strdup("0.05"), nil]
            let environment: [UnsafeMutablePointer<CChar>?] = [nil]
            defer { arguments.forEach { free($0) } }
            while !lock.withLock({ stopped }) {
                reap(blocking: false)
                guard lock.withLock({ live.count }) < 64 else { sched_yield(); continue }
                var pid = pid_t()
                if posix_spawn(&pid, "/bin/sleep", nil, nil, arguments, environment) == 0 {
                    lock.withLock {
                        live.append(pid)
                        count += 1
                    }
                }
            }
            reap(blocking: true)
            done.signal()
        }

        /// The children started so far (their `posix_spawn` returned, so each has exec'd: what it still holds it
        /// inherited, not close-on-exec) that have the file at `path` open, as "pid fd" each. /proc: Linux only.
        func holding(_ path: String) -> [String] {
            var file = stat()
            guard stat(path, &file) == 0 else { return [] }
            var found: [String] = []
            for pid in lock.withLock({ live }) {
                // A child that ends meanwhile has nothing to list.
                for fd in (try? FileManager.default.contentsOfDirectory(atPath: "/proc/\(pid)/fd")) ?? [] {
                    var opened = stat()
                    if stat("/proc/\(pid)/fd/\(fd)", &opened) == 0, opened.st_dev == file.st_dev, opened.st_ino == file.st_ino {
                        found.append("\(pid) \(fd)")
                    }
                }
            }
            return found
        }

        /// Stops the spawning, and returns once every child has ended and been waited for (bounded by the hang guard).
        func stopAndWait() {
            lock.withLock { stopped = true }
            _ = patiently(done, hangGuard)
        }

        private func reap(blocking: Bool) {
            for pid in lock.withLock({ live }) {
                var status: Int32 = 0
                let got = waitpid(pid, &status, blocking ? 0 : WNOHANG)
                if got == pid || (got < 0 && errno == ECHILD) { lock.withLock { live.removeAll { $0 == pid } } }
            }
        }
    }
}
