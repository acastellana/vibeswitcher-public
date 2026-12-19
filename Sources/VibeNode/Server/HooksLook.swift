import Foundation
import VibeCore

/// The hooks in `status` (2026-11-24, after the user's first switch on the real node: `approve` said the hooks were out
/// of date, `status` didn't): what `vibeswitcher approve` would list of them (`HooksRequest.outOfDate`), read off the
/// queue at each `refreshNotes` (each `status`, each housekeeping), and said as one notice with its command. Each
/// program's SHA-256 is kept by its file's stat (device, inode, size, change and modification times), so a look
/// that finds the same files hashes nothing again (a debug build's programs are 70 MB each), unless the file changed
/// too close to the look that hashed it for its stat to tell (`racyMargin`).
final class HooksLook: @unchecked Sendable {
    private let lock = NSLock()
    private var reasons: [String] = []
    private var agents: [Agent] = []
    private var hashes: [String: (stat: String, sha: String?, recorded: TimeInterval)] = [:]
    /// The file's stat as the cache keys it and its newest time (modification or change, seconds since 1970); nil when
    /// it can't be read. A test's seam.
    var statOf: (String) -> (key: String, newest: TimeInterval)? = HooksLook.stat
    /// Now, seconds since 1970, on the clock the file times are on (the wall clock). A test's seam.
    var now: () -> TimeInterval = { Date().timeIntervalSince1970 }
    /// The file's SHA-256. A test's seam.
    var hashOf: (String) -> String? = { HooksRequest.sha256($0) }
    let reads = DispatchQueue(label: "vibenode.status-hooks", qos: .utility)

    /// The notice, nil while the hooks are up to date (or not looked at yet).
    var notice: String? {
        let (reasons, agents) = lock.withLock { (self.reasons, self.agents) }
        guard !reasons.isEmpty else { return nil }
        return Self.notice(reasons: reasons, agents: agents)
    }

    static func notice(reasons: [String], agents: [Agent]) -> String {
        "the hooks are out of date: " + reasons.joined(separator: "; ") + ": " + HooksRequest.installCommand
            + " (or `vibeswitcher approve`, with what else waits)"
    }

    func set(reasons: [String], agents: [Agent]) { lock.withLock { (self.reasons, self.agents) = (reasons, agents) } }

    /// How long before a look a file's newest time must be for the look's hash to be kept: more than any timestamp's
    /// granularity can hide. Linux stamps files from its coarse clock (a tick, 1 to 10 ms, behind the fine one), so a
    /// file rewritten in place with the same size within one tick of a look keeps its whole stat (the server check of
    /// 2026-11-30: 74 rewrites of 200); HFS+ stamps whole seconds and FAT two. 3 s is past all of them.
    static let racyMargin: TimeInterval = 3

    /// `path`'s SHA-256, from the last look when its stat is the same and that look was made clearly after the file's
    /// newest time (git's "racy clean" rule): an entry recorded within `racyMargin` of the file's modification or change
    /// time, or before it (a clock stepped back), is hashed again at every look until it ages out. On `reads`.
    func sha256(_ path: String) -> String? {
        // The moment is taken before the stat and the read, so a write after it is never older than it by the margin.
        let moment = now()
        guard let seen = statOf(path) else { return nil }
        if let kept = lock.withLock({ hashes[path] }), kept.stat == seen.key, kept.recorded - seen.newest > Self.racyMargin { return kept.sha }
        let sha = hashOf(path)
        lock.withLock { hashes[path] = (seen.key, sha, moment) }
        return sha
    }

    /// `path`'s stat key (device, inode, size, modification and change times) and its newest time.
    static func stat(_ path: String) -> (key: String, newest: TimeInterval)? {
        var info = Foundation.stat()
        guard lstat(path, &info) == 0 else { return nil }
        let modified = Platform.Files.modified(info), changed = Platform.Files.changed(info)
        let key = "\(info.st_dev) \(info.st_ino) \(info.st_size) \(modified.tv_sec).\(modified.tv_nsec) \(changed.tv_sec).\(changed.tv_nsec)"
        let seconds = { (time: timespec) in TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1_000_000_000 }
        return (key, max(seconds(modified), seconds(changed)))
    }
}

extension Requests {
    /// The hooks looked at again on `hooksLook`'s queue, as `approve` looks (the build's programs by the host's notes,
    /// Claude's config, and Codex's when it has one), then `done` on `queue`. Nothing on a server with no build folder
    /// (as `approve`'s hooks: a scratch server not installed).
    func refreshHooks(_ done: @escaping () -> Void = {}) {
        let (look, home, binaries, vault, queue) = (hooksLook, home, notes?.notes.binaries, link.vault, queue)
        // On the Mac the hooks are the app's (`HooksRequest.besideAppRefusal`): no install asked for, nothing looked at.
        guard !hooksBeside else {
            look.set(reasons: [], agents: [])
            return done()
        }
        guard let nodeRoot, !nodeRoot.isEmpty else { return done() }
        look.reads.async {
            var agents: [Agent] = [.claude]
            if FileManager.default.fileExists(atPath: HookInstaller.configURL(for: .codex, home: home).path) { agents.append(.codex) }
            var hooks = HooksRequest(nodeRoot: nodeRoot, home: home, binaries: binaries, vault: vault)
            hooks.beside = false  // past `hooksBeside` above: this server's rule, not the build's
            let reasons = hooks.outOfDate(agents: agents, hash: look.sha256)
            look.set(reasons: reasons, agents: agents)
            queue.async { done() }
        }
    }
}
