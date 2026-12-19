import Foundation
import Testing
@testable import VibeCore

/// A scratch node's trust folder and the Linux root helper run on it (`scripts/endpoint/vibeswitcher-trust`, the two-node
/// design's "The root helper"): the helper's own bytes, loaded by `Tests/Tools/endpoint-tool-harness.py` with this
/// fixture's values over its `CONFIG` (a scratch `base`, this test's uid as the one every root check expects, a fixture
/// `tailscale`, a scratch hint, files or a pipe for the terminal). Nothing here needs root or touches `/etc`.
final class TrustHelperFixture: @unchecked Sendable {
    static let python = "/usr/bin/python3"
    /// The repository's root, from this file's place in it.
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let helper = repo.appendingPathComponent("scripts/endpoint/vibeswitcher-trust").path
    static let harness = repo.appendingPathComponent("Tests/Tools/endpoint-tool-harness.py").path
    /// Whether the helper can run here at all (a machine without the system's python3 skips its tests).
    static let available = FileManager.default.isExecutableFile(atPath: python)

    /// A key's fingerprint: 64 lowercase hex, `digit` repeated.
    static func key(_ digit: Character = "9") -> String { String(repeating: digit, count: 64) }
    /// The line `nodes show` prints for a peer.
    static func node(_ key: String = key(), id: String = "nMac123CNTRL", name: String = "mac.tail1234.ts.net") -> String {
        "node \(key) \(id) \(name)"
    }

    private let scratch = Scratch()
    let root: URL
    /// The account whose trust this is (sudo's `SUDO_UID`).
    let uid: String
    /// Laid over each run's config (a test's own seams: `root_uid`, `sudo_uid`, `tailscale`…).
    var overrides: [String: Any] = [:]
    private var runs = 0

    var base: URL { root.appendingPathComponent("base") }
    var folder: URL { base.appendingPathComponent("etc/vibeswitcher/\(uid)") }
    var trust: URL { folder.appendingPathComponent("trust") }
    var lock: URL { folder.appendingPathComponent(".trust.lock") }
    var hint: URL { root.appendingPathComponent("serve-closed") }
    var tailscale: URL { root.appendingPathComponent("tailscale") }
    /// Each call the fixture `tailscale` got, one a line.
    var tailscaleLog: URL { root.appendingPathComponent("tailscale.log") }

    /// The folder chain `base/etc/vibeswitcher/<uid>` (0755, this test's), and a fixture `tailscale` whose
    /// `status --json` is `status` (by default: running, untagged, user 12345 `user@example.com`).
    init(uid: String = "1000", status: String = TrustHelperFixture.status()) throws {
        self.uid = uid
        root = scratch.url("trust-helper")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        for url in [root, base, base.appendingPathComponent("etc"), base.appendingPathComponent("etc/vibeswitcher"), folder] {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        try setStatus(status)
    }

    /// A `status --json` answer.
    static func status(state: String = "Running", user: Int = 12345, login: String = "user@example.com", tags: String? = nil) -> String {
        "{\"BackendState\":\"\(state)\",\"Self\":{\"ID\":\"nSelf12CNTRL\",\"UserID\":\(user)\(tags.map { ",\"Tags\":\($0)" } ?? "")},"
            + "\"User\":{\"\(user)\":{\"LoginName\":\"\(login)\"}}}"
    }

    /// The fixture `tailscale` answers `status --json` with `status` from now on (and fails anything else).
    func setStatus(_ status: String) throws {
        let answer = root.appendingPathComponent("status.json")
        try Data(status.utf8).write(to: answer)
        try? FileManager.default.removeItem(at: tailscale)
        try installScript("""
            #!/bin/sh
            echo "$*" >> '\(tailscaleLog.path)'
            [ "$*" = "status --json" ] || exit 2
            exec /bin/cat '\(answer.path)'
            """, at: tailscale)
    }

    func trustText() -> String? { try? String(contentsOf: trust, encoding: .utf8) }

    func writeTrust(_ text: String) throws {
        try Data(text.utf8).write(to: trust)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: trust.path)
    }

    /// The endpoint's hint snapshot: its counter and its entries, each as JSON (`{"n":7,"device":"nAbC123CNTRL"}`).
    func writeHint(next: Int, _ entries: [String]) throws {
        try Data("{\"version\":1,\"next\":\(next),\"entries\":[\(entries.joined(separator: ","))]}".utf8).write(to: hint)
    }

    /// Starts the helper with `arguments`, its terminal's input a pipe: the test does what it wants between
    /// `waitForProposal` and `answer`, then `finish`.
    func start(_ arguments: [String], lockWait: Double = 10, environment: [String: String] = [:]) throws -> TrustHelperRun {
        try launch(arguments, answer: nil, pipe: true, lockWait: lockWait, environment: environment)
    }

    /// One whole run: the terminal answers `answer` (nil: nothing, the input ends).
    func run(_ arguments: [String], answer: String? = "yes\n", lockWait: Double = 10, environment: [String: String] = [:]) async throws -> TrustHelperRun.Result {
        try await launch(arguments, answer: answer, pipe: false, lockWait: lockWait, environment: environment).finish()
    }

    private func launch(_ arguments: [String], answer: String?, pipe: Bool, lockWait: Double, environment: [String: String]) throws -> TrustHelperRun {
        runs += 1
        let folder = root.appendingPathComponent("run-\(runs)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ttyIn = folder.appendingPathComponent("tty-in"), ttyOut = folder.appendingPathComponent("tty-out")
        if pipe {
            guard mkfifo(ttyIn.path, 0o600) == 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: ttyIn.path]) }
        } else {
            try Data((answer ?? "").utf8).write(to: ttyIn)
        }
        var config: [String: Any] = [
            "base": base.path, "root_uid": Int(getuid()), "tailscale": tailscale.path, "hint": hint.path,
            "tty_in": ttyIn.path, "tty_out": ttyOut.path, "lock_wait": lockWait, "sudo_uid": uid,
        ]
        config.merge(overrides) { $1 }
        let configURL = folder.appendingPathComponent("config.json")
        try JSONSerialization.data(withJSONObject: config).write(to: configURL)
        let out = folder.appendingPathComponent("stdout"), errors = folder.appendingPathComponent("stderr")
        for url in [out, errors] { FileManager.default.createFile(atPath: url.path, contents: nil) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Self.python)
        process.arguments = ["-I", "-S", Self.harness, Self.helper, configURL.path] + arguments
        process.environment = ProcessInfo.processInfo.environment.filter { $0.key != "SUDO_UID" }.merging(environment) { $1 }
        process.standardInput = FileHandle(forReadingAtPath: "/dev/null")
        process.standardOutput = try FileHandle(forWritingTo: out)
        process.standardError = try FileHandle(forWritingTo: errors)
        try process.run()
        return TrustHelperRun(process: process, ttyIn: ttyIn, ttyOut: ttyOut, stdout: out, stderr: errors, pipe: pipe)
    }
}

/// One run of the helper (`TrustHelperFixture.start` or `.run`).
final class TrustHelperRun: @unchecked Sendable {
    /// What the helper's prompt ends with: the proposal is whole once the terminal shows it.
    static let prompt = "Type yes to write it: "
    static let opens = "----- the new file, exactly -----\n"

    struct Result {
        var status: Int32
        var stdout: String
        var stderr: String
        /// Everything the helper showed on its terminal.
        var terminal: String

        /// The new file as the terminal showed it, between the proposal's two marks.
        var proposed: String? { TrustHelperRun.proposed(in: terminal) }
        /// The SHA-256 the terminal showed.
        var shownDigest: String? {
            terminal.split(separator: "\n").first { $0.hasPrefix("sha256 ") }.map { String($0.dropFirst(7)) }
        }
    }

    let process: Process
    private let ttyIn: URL, ttyOut: URL, stdout: URL, stderr: URL
    private let pipe: Bool

    init(process: Process, ttyIn: URL, ttyOut: URL, stdout: URL, stderr: URL, pipe: Bool) {
        self.process = process
        self.ttyIn = ttyIn
        self.ttyOut = ttyOut
        self.stdout = stdout
        self.stderr = stderr
        self.pipe = pipe
    }

    static func proposed(in terminal: String) -> String? {
        guard let start = terminal.range(of: opens), let end = terminal.range(of: "----- end (", range: start.upperBound..<terminal.endIndex) else { return nil }
        return String(terminal[start.upperBound..<end.lowerBound])
    }

    private var terminal: String { (try? String(contentsOf: ttyOut, encoding: .utf8)) ?? "" }

    /// The terminal's text once the whole proposal and its prompt are shown: the helper then holds the lock, has read
    /// the trust file and the hint, and waits for the answer. Nil when the helper ended without asking.
    func waitForProposal() async -> String? {
        let asked = await eventually { self.terminal.hasSuffix(Self.prompt) || !self.process.isRunning }
        let shown = terminal
        return asked && shown.hasSuffix(Self.prompt) ? shown : nil
    }

    /// Types `text` at the helper's terminal (a run made by `start`): false when the helper ended before it read.
    @discardableResult
    func answer(_ text: String = "yes\n") async -> Bool {
        precondition(pipe, "answer is for a run made by start: run takes its answer itself")
        // The pipe opens for writing only once the helper has it open for reading (after it showed the proposal).
        var fd: Int32 = -1
        _ = await eventually {
            fd = open(self.ttyIn.path, O_WRONLY | O_NONBLOCK)
            return fd >= 0 || !self.process.isRunning
        }
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return text.utf8CString.withUnsafeBufferPointer { write(fd, $0.baseAddress, text.utf8.count) } == text.utf8.count
    }

    /// The run's end: its status and everything it said.
    func finish() async -> Result {
        if !(await exited(process)) { Issue.record("the trust helper never ended") }
        let read = { (url: URL) in (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
        return Result(status: process.terminationStatus, stdout: read(stdout), stderr: read(stderr), terminal: terminal)
    }
}
