import Foundation
import VibeCore

/// The host's session log (`~/.vibeswitcher/debug/host.log`): each session started and how it ended, each kill and
/// shutdown, with the client that asked. Each line is written at once (the host may be killed next); it keeps about
/// `maxBytes` and one older file (`.1`). Any thread.
///
/// A line is written by its file's writer, off its noter's thread, and the noter waits for it: `patience` at most.
/// The host notes on its one queue, which answers every client and the server's connector, and a file that doesn't
/// take a line held that queue for as long (2026-12-02, the Linux server check under its own disk load: one line's
/// write took 58 s, then 17 s twice, each longer than a vault call waits for the host, so a switch's records weren't
/// written and its `build.seal` was refused). While a line is late none of the file's noters wait (they'd each wait
/// in turn); its lines are written in the order noted, with their own times, and the writer says how late it was.
final class HostLog: @unchecked Sendable {
    private let path: String?
    private let maxBytes: Int
    private let patience: TimeInterval
    private let lock = NSLock()
    private let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    /// How long a noter waits for its line to be written, and how many lines may wait for a file that takes none
    /// (the lines past them are counted, not kept: the host's memory isn't the disk's queue).
    static let patience: TimeInterval = 1
    static let mostWaiting = 10_000

    /// One file's writer: its lines in the order noted. Its counts are under `writersLock`.
    private final class Writer {
        let queue = DispatchQueue(label: "vibehost.log.writer", qos: .userInitiated)
        /// Lines noted and not yet written.
        var waiting = 0
        /// A noter gave up waiting for its line, and lines still wait: no noter waits until none does.
        var late = false
        /// Lines not kept (`mostWaiting`), said with the next line written.
        var dropped = 0
    }
    private static let writersLock = NSLock()
    /// The writers with lines waiting, by their file's path (each made at a line, gone with its last).
    nonisolated(unsafe) private static var writers: [String: Writer] = [:]
    /// A process that exits gives its waiting lines `exitWait` first (once registered, at the first line).
    private static let drainsAtExit: Void = { atexit { _ = HostLog.drain(within: HostLog.exitWait) } }()
    static let exitWait: TimeInterval = 2
    /// What a handover's exec gives them: the new image's lines follow the old one's.
    static let execWait: TimeInterval = 5

    /// `path` nil: logs nothing.
    init(path: String?, maxBytes: Int = 1_000_000, patience: TimeInterval = HostLog.patience) {
        self.path = path
        self.maxBytes = maxBytes
        self.patience = patience
    }

    func note(_ text: String) {
        guard let path else { return }
        _ = Self.drainsAtExit
        let now = lock.withLock { stamp.string(from: Date()) }
        let line = Data("\(now) [\(getpid())] \(Redaction.secrets(in: text))\n".utf8)
        let written = DispatchSemaphore(value: 0)
        let taken = Self.writersLock.withLock { () -> (writer: Writer, waits: Bool)? in
            let writer = Self.writers[path] ?? Writer()
            guard writer.waiting < Self.mostWaiting else {
                writer.dropped += 1
                return nil
            }
            Self.writers[path] = writer
            writer.waiting += 1
            return (writer, !writer.late)
        }
        guard let (writer, waits) = taken else { return }
        writer.queue.async { [maxBytes, patience] in
            let dropped = Self.writersLock.withLock { () -> Int in
                defer { writer.dropped = 0 }
                return writer.dropped
            }
            let began = Platform.Clock.steadyDate()
            if dropped > 0 {
                Self.write(Data("\(now) [\(getpid())] host: \(dropped) lines before this weren't kept: this file took none while \(Self.mostWaiting) waited\n".utf8),
                           to: path, maxBytes: maxBytes)
            }
            Self.write(line, to: path, maxBytes: maxBytes)
            let took = Platform.Clock.steadyDate().timeIntervalSince(began)
            if took > patience {
                Self.write(Data("\(now) [\(getpid())] host: this file took \(String(format: "%.1f", took)) s to take the line before this: lines noted meanwhile are written late, with their own times\n".utf8),
                           to: path, maxBytes: maxBytes)
            }
            Self.writersLock.withLock {
                writer.waiting -= 1
                guard writer.waiting == 0 else { return }
                writer.late = false
                if Self.writers[path] === writer, writer.dropped == 0 { Self.writers[path] = nil }
            }
            written.signal()
        }
        guard waits, written.wait(timeout: .now() + patience) == .timedOut else { return }
        Self.writersLock.withLock { if writer.waiting > 0 { writer.late = true } }
    }

    /// One line into the file, at once: on its writer's queue alone.
    private static func write(_ line: Data, to path: String, maxBytes: Int) {
        let folder = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var info = stat()
        if stat(path, &info) == 0, Int(info.st_size) + line.count > maxBytes { rename(path, path + ".1") }
        let fd = open(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        _ = line.withUnsafeBytes { Foundation.write(fd, $0.baseAddress, $0.count) }
        Sys.close(fd)
    }

    /// Waits until every line noted before this call is written, `seconds` at most (false: some still wait): before
    /// the process ends or becomes another image (a handover's exec ends the writers' threads with their lines).
    @discardableResult
    static func drain(within seconds: TimeInterval) -> Bool {
        let queues = writersLock.withLock { writers.values.map(\.queue) }
        let done = DispatchGroup()
        for queue in queues { queue.async(group: done) {} }
        return done.wait(timeout: .now() + seconds) == .success
    }

    /// "peer pid 4242 (vibeswitcher-mcp)": the process on the other end of a client's connection.
    static func peer(_ pid: pid_t?) -> String {
        guard let pid else { return "peer pid unknown" }
        return "peer pid \(pid)" + (ProcessTable.info(pid: pid).map { " (\($0.comm))" } ?? "")
    }

    /// "wait status 0x000f, signal 15 (SIGTERM), no core" or "wait status 0x8f00, exit code 143".
    static func waitStatus(_ status: Int32) -> String {
        let raw = "wait status " + String(format: "0x%04x", status)
        let signal = status & 0x7f
        guard signal != 0 else { return "\(raw), exit code \((status >> 8) & 0xff)" }
        return "\(raw), signal \(signal) (\(HostSession.Exit.signalName(signal))), \(status & 0x80 != 0 ? "core dumped" : "no core")"
    }
}
