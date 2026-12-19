#if os(Linux)
import Foundation
import Testing
import VibeCore

/// The pipes the test run holds: the test process's and those of what it started, each pipe once, as the kernel counts
/// them. Linux gives an account's pipes 16384 pages in all (fs.pipe-user-pages-soft), 1024 pipes of the usual 64 KiB;
/// past that, with no error, every new pipe is one page or two, and a test that writes more than that before anything
/// reads blocks for good. On 2026-12-04 two merges' runs hung so, 45 min each: the test process held over a thousand
/// pipes that nothing would read again, and only the tests that came after them paid for it.
///
/// What held them was Foundation: on Linux a `Process` that ran stays, with every `Pipe` given to it, until its
/// `waitUntilExit` (see `letGo` in TestSupport.swift), and the helpers here waited by looking at `isRunning`.
///
/// Started once, as the bundle loads (every target's tests run in this one process), it looks every
/// `PipeWatch.interval` and fails the run when there are more than `PipeWatch.bound`. Nothing waits on it, and no look
/// is judged by time: a pipe left behind is still there at the next look, so leaks add up until they pass the bound.
/// As the run ends it says the most it saw ("pipe peak: …"), in a run the scripts started.
struct PipeWatch {
    /// The most pipes a run may hold at once: under a third of the account's 1024, so a run leaves room for two more
    /// beside it and for the account's sessions. What a full run's tests really have going at once is some tens.
    static let bound = 300
    static let interval: TimeInterval = 2

    /// The most seen at one look.
    private(set) var peak = 0
    /// Whether the last look was over `bound` (one issue per time it goes over, not one per look).
    private var over = false

    /// One look, which found `count` pipes: whether to fail the run for it.
    mutating func look(_ count: Int) -> Bool {
        peak = max(peak, count)
        defer { over = count > Self.bound }
        return count > Self.bound && !over
    }

    /// The pipes `pid` has open, by their number (what /proc/<pid>/fd's links name); none when it's gone or another user's.
    static func pipes(of pid: pid_t = getpid()) -> Set<String> {
        let folder = "/proc/\(pid)/fd"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return [] }
        var found: Set<String> = []
        var link = [UInt8](repeating: 0, count: 64)
        for name in names {
            let length = readlink("\(folder)/\(name)", &link, link.count)
            guard length > 0 else { continue }
            let target = String(decoding: link[..<length], as: UTF8.self)
            if target.hasPrefix("pipe:") { found.insert(target) }
        }
        return found
    }

    /// `root` and every process under it.
    static func tree(of root: pid_t = getpid()) -> [pid_t] {
        var children: [pid_t: [pid_t]] = [:]
        for pid in Platform.Processes.allPids() ?? [] {
            if case .brief(let brief) = Platform.Processes.brief(pid) { children[brief.ppid, default: []].append(pid) }
        }
        var found = [root], index = 0
        while index < found.count {
            found += children[found[index]] ?? []
            index += 1
        }
        return found
    }

    /// The run's watch: started as the bundle loads, it looks until the runner exits.
    static func start() {
        let queue = DispatchQueue(label: "test-pipe-watch", qos: .utility)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(200))
        timer.setEventHandler {
            let own = pipes()
            let all = tree().reduce(into: own) { $0.formUnion($1 == getpid() ? [] : pipes(of: $1)) }
            guard lock.withLock({ watch.look(all.count) }) else { return }
            Issue.record(Comment(rawValue: "The test run holds \(all.count) pipes, over \(bound): \(own.count) in the test process, the rest "
                                 + "in what it started. Past 1024 the kernel gives the account pipes of a page or two, and a test that writes "
                                 + "more before anything reads blocks for good. Whatever starts a Process ends with exited, waitForEnd or "
                                 + "letGo: Foundation on Linux keeps its pipes until then (see PipeWatch)."))
        }
        timer.resume()
        running = timer
        guard getenv(HomeTripwire.runVariable) != nil else { return }
        atexit {
            let peak = PipeWatch.lock.withLock { PipeWatch.watch.peak }
            if peak > 0 { HomeTripwire.say("pipe peak: \(peak) pipes at once, of \(PipeWatch.bound) a run may hold\n") }
        }
    }

    private static let lock = NSLock()
    private nonisolated(unsafe) static var watch = PipeWatch()
    /// The watch's timer, kept for the run's life.
    private nonisolated(unsafe) static var running: DispatchSourceTimer?
}

/// Runs as the test bundle loads: the run's pipe watch (see `PipeWatch`).
@_used @_section(".init_array")
private let watchTheRunsPipes: @convention(c) () -> Void = { PipeWatch.start() }
#endif
