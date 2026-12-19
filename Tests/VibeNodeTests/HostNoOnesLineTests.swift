import Foundation
import Testing
import VibeCore
@testable import VibeHost

/// The host's line for a connection that became no one's (2026-12-06: the user's node logged "pid … is no longer the one
/// sending on its connection: it's no one to the vault now" a dozen times in a working day, for its server and for
/// leads' and workers' tool servers, and kept working; the same line had marked the 17-hour outage the day before). A
/// sender that can't be read (the caller's end closed before the host was done: a short-lived connection ending) reads
/// as that, naming nothing lost but the connection; another process sending keeps the fault's words and names it.
struct HostNoOnesLineTests {
    @Test func aClosedSenderReadsApartFromAnotherProcess() throws {
        let (end, peerEnd) = try #require(Platform.Sockets.pair(type: Platform.Sockets.stream))
        defer { Sys.close(end); Sys.close(peerEnd) }
        let me = try #require(UnixSocket.peerToken(end), "no token for this process")
        let closed = HostServer.noOnesLine(accepted: me, sender: nil, nilIsClosedEnd: true)
        #expect(closed.contains("can't be read") && closed.contains("next connection is checked afresh") && !closed.contains("no longer the one sending"),
                "\(closed)")
        // Linux can't tell a closed end from a forked writer that exited before the host's read (both nil): its line says
        // the sender is unknown and not the server's, and never calls the connection closed.
        let unknown = HostServer.noOnesLine(accepted: me, sender: nil, nilIsClosedEnd: false)
        #expect(unknown.contains("can't tell who sent its last bytes") && unknown.contains("treat as not the server's")
                && !unknown.contains("closed before the host was done"), "\(unknown)")
        let other = HostServer.noOnesLine(accepted: me, sender: me)
        #expect(other.contains("is no longer the one sending on its connection (pid \(getpid()) is)"), "\(other)")
    }
}
