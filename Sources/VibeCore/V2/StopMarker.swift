import Foundation

/// A stop of the node's host that the owner's own command asked for (`stop`, and `start`, `switch` or `update` when they
/// unload the job: `MacAgent.bootout`), marked just before launchd is told, so the host's SIGTERM notice
/// (`StopNotice`, for the Login Items switch of 2026-12-08 12:57) stays silent for it. A file in the node's root,
/// `stopping`, the user's, a regular file, naming the host it stops (its pid) and when it was made, at most `life`
/// seconds before the signal; the host takes it (removes it) when it reads it, and it counts only for the host it names.
/// Logout and shutdown aren't marked: they may still post (a notification at shutdown isn't seen anyway). Only a notice
/// depends on it: a stale or forged marker silences one notification, nothing else.
public enum StopMarker {
    /// The marker's name in the node's root (beside `host.lock`).
    public static let name = "stopping"
    /// How long a marker counts: a bootout's signal comes within launchd's own seconds.
    public static let life: TimeInterval = 60

    /// Marks a stop of the host `host` (its pid; 0 when no host runs) whose root is `root` at `now`: the file made fresh
    /// (a temporary name renamed over it, no link followed), 0600. Whether it was.
    @discardableResult
    public static func write(root: String, host: pid_t, now: Date = Date()) -> Bool {
        let path = (root as NSString).appendingPathComponent(name)
        let temporary = path + ".\(getpid())"
        unlink(temporary)
        let fd = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        let text = "a stop of host \(host) asked by pid \(getpid()) at \(Int(now.timeIntervalSince1970))\n"
        let wrote = text.withCString { Sys.write(fd, $0, strlen($0)) } == text.utf8.count
        Sys.close(fd)
        guard wrote, rename(temporary, path) == 0 else {
            unlink(temporary)
            return false
        }
        return true
    }

    /// Whether a stop of the host `host` (this process, for the host itself) whose root is `root` was marked within `life`
    /// of `now`: the user's regular file, not a link, naming that host. A marker found is removed (fresh, stale or
    /// another host's): each counts for one signal at most.
    public static func take(root: String, host: pid_t = getpid(), now: Date = Date(), uid: uid_t = getuid()) -> Bool {
        let path = (root as NSString).appendingPathComponent(name)
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        unlink(path)
        guard fd >= 0 else { return false }
        defer { Sys.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == uid else { return false }
        var bytes = [UInt8](repeating: 0, count: 256)
        let got = bytes.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        guard got > 0 else { return false }
        let words = String(decoding: bytes[0..<got], as: UTF8.self).split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
        func after(_ word: String) -> String? { words.firstIndex(of: word).flatMap { $0 + 1 < words.count ? words[$0 + 1] : nil } }
        guard let named = after("host").flatMap({ pid_t($0) }), named == host, named > 0,
              let made = after("at").flatMap({ TimeInterval($0) }) else { return false }
        let age = now.timeIntervalSince1970 - made
        return age >= -5 && age <= life
    }
}
