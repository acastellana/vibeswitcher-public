import Foundation
import Testing
@testable import VibeCore
@testable import VibeHost

/// `HostRequest.watchedInput` (`Sources/VibeHost/V2/HostWatchedInput.swift`, typing from the page, phase 1): keys from
/// the node's connection that watches a session, taken only from the app's connection and only while its watch stands,
/// answered once written. Scratch programs only (`/bin/sh -c`), on a scratch host: never a real session.
@Suite(hostTestLimit) struct HostWatchedInputTests {
    /// Reads five keys raw and prints them, then says it is done.
    static let reader = "stty raw -echo; echo WAITING; dd bs=1 count=5 2>/dev/null | od -An -c; echo DONE; stty sane; \(keepRunning)"

    private func ask(_ client: TestClient, _ request: HostRequest) async -> HostEvent? {
        let seq = client.send(request)
        _ = await eventually { client.reply(to: seq) != nil }
        return client.reply(to: seq)
    }

    @Test func theWelcomeListsWatchedInput() async throws {
        let host = try TestHost()
        let client = try TestClient(host)
        guard case .welcome(_, _, _, let capabilities, _, _)? = await ask(client, .hello(protocolVersion: HostProtocol.version, app: "test")) else {
            Issue.record("no welcome")
            return
        }
        #expect(capabilities?.contains(HostProtocol.Capability.watchedInput) == true)
    }

    /// Refused before the connection watches the session; taken (and answered) while it does; refused again once it
    /// detached; and never from a connection that isn't the app's.
    @Test func keysOnlyFromTheNodesWatchingConnection() async throws {
        let host = try TestHost()
        let node = try TestClient(host)
        let session = try await node.spawn(Self.reader)
        #expect(await eventually { node.screen(session.id)?.contains("WAITING") == true })
        #expect(await ask(node, .watchedInput(id: session.id, bytes: Data("x".utf8))) == .error(HostServer.notWatching))

        let other = try TestClient(host, asApp: false)
        #expect(await ask(other, .watchedInput(id: session.id, bytes: Data("x".utf8))) == .error(HostProtocol.unauthorized))

        #expect(await ask(node, .watch(id: session.id)) == .attached(id: session.id))
        #expect(await ask(node, .watchedInput(id: session.id, bytes: Data("hello".utf8))) == .ok)
        #expect(await eventually { node.text(session.id).contains("DONE") }, "\(node.text(session.id).debugDescription)")
        #expect(node.text(session.id).filter { $0 != " " }.contains("hello"), "\(node.text(session.id).debugDescription)")
        let attached = host.server.queue.sync { host.server.sessions[session.id]?.clientsAttached }
        #expect(attached == false, "typing never makes the watcher the session's")

        #expect(await ask(node, .detach(id: session.id)) == .ok)
        #expect(await ask(node, .watchedInput(id: session.id, bytes: Data("x".utf8))) == .error(HostServer.notWatching))
    }
}
