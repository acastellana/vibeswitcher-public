import Darwin
import Foundation
import VibeCore

/// Evidence between a handover request and its next welcome. An old sender cannot relay the
/// receiver's refusal across exec, but the receiver appends its own decision to debug/host.log.
struct HostHandoverFallback {
    private let pid: Int32
    private let build: Int
    private var listed = Set<UUID>()
    private var live = Set<UUID>()
    private let log: FileHandle
    private let socket: String

    init?(pid: Int32?, build: Int, sessions: [HostSession], socket: String) {
        guard let pid, !sessions.isEmpty else { return nil }
        let path = URL(fileURLWithPath: socket).deletingLastPathComponent().appendingPathComponent("debug/host.log").path
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let log = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              (try? log.seekToEnd()) != nil else { return nil }
        self.log = log
        self.pid = pid
        self.build = build
        self.socket = socket
        remember(sessions)
    }

    /// Sessions can start while the receiver is being probed. Include the last list before disconnect.
    mutating func remember(_ sessions: [HostSession]) {
        listed.formUnion(sessions.map(\.id))
        live.formUnion(sessions.filter(\.isLive).map(\.id))
    }

    /// While v1's vault-key handoff is parked (docs/lead/decisions.md, 2026-11-27 22:41),
    /// this verified fallback is expected. Make it actionable again when the key handoff ships.
    func notice(pid: Int32?, build: Int, requested: Int, compatible: Bool, sessions: [HostSession]) -> String? {
        guard compatible, pid == self.pid, build == self.build, build != requested,
              listed.isSubset(of: sessions.map(\.id)), live.isSubset(of: sessions.filter(\.isLive).map(\.id)) else { return nil }

        // Hold the inode and start at the request's EOF. Missing, rotated-away or ambiguous evidence
        // leaves the ordinary error intact. Bound the read on the main thread.
        let limit = 64 * 1024
        guard let data = try? log.read(upToCount: limit + 1), data.count <= limit,
              let text = String(data: data, encoding: .utf8) else { return nil }
        let peer = " [\(self.pid)] host: "
        let refusal = peer + "handover refused: this host has no vault key to check its proof with"
        let started = peer + "started, build \(build), socket \(socket)"
        let events = text.components(separatedBy: "\n").dropLast().compactMap { line -> Substring? in
            let message = line.dropFirst(23) // HostLog's yyyy-MM-dd HH:mm:ss.SSS
            guard message.hasPrefix(peer + "handover refused:") || message.hasPrefix(peer + "started,"),
                  line.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3} "#,
                             options: .regularExpression) != nil else { return nil }
            return message
        }
        guard events == [Substring(refusal), Substring(started)] else { return nil }
        return "\(AppHealth.parkedVaultFallback) (pid \(self.pid), build \(build), requested \(requested)). Sessions preserved; v1 key handoff parked by the 2026-11-27 22:41 decision."
    }
}
