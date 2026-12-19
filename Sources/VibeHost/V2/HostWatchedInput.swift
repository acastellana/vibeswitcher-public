import Foundation
import VibeCore

/// The host's half of `HostRequest.watchedInput` (the node's loopback page typing, the v2 design's "Typing from the
/// page, phase 1"): keys from the node's connection that only watches a session (`watch`, `HostWatch.swift`), with a
/// receipt.
///
/// - From the app's connection alone (the node's server: `authorized`), never a session's or another process's.
/// - Taken only while this connection's watch of the session stands (`attached` and `watchOnly`): a watch the host
///   dropped (it fell behind) or the client detached, or one never made, refuses it.
/// - The same gates as any input (`admitInput`: a session in a lead's team takes keys only from the app, itself or its
///   lead; never a reply, so it never makes the watcher primary), in order with the session's other input
///   (`inputOrder`).
/// - Answered `ok` only once its bytes are written; an error otherwise, with none of them in. The node never sends
///   again what wasn't answered `ok` (`TerminalRelay` stops typing on that stream).
extension HostServer {
    static let notWatching = "Input refused: this connection doesn't watch that session (now)."

    func watchedInput(_ id: UUID, _ bytes: Data, from client: ClientConnection, reply: @escaping (HostEvent) -> Void) {
        guard let session = sessions[id], session.info.isLive else { return reply(.error(HostProtocol.noSuchSession)) }
        guard client.attached.contains(id), client.watchOnly.contains(id) else { return reply(.error(Self.notWatching)) }
        guard !bytes.isEmpty else { return reply(.error("Input refused: no keys.")) }
        guard admitInput(to: id, from: client, reply: false) else { return reply(.error(HostProtocol.unauthorized)) }
        let refused = HostEvent.error("Input refused: the program isn't reading it and the host's buffer is full. None of these \(bytes.count) bytes went in.")
        let write = { (taken: Bool) in
            reply((taken ? session.writeTaken(bytes) : session.write(bytes)) ? .ok : refused)
        }
        guard inputOrder(id, session).input(from: ObjectIdentifier(client), bytes: bytes.count, write) else { return reply(refused) }
    }
}
