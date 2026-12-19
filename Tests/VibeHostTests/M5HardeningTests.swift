import Foundation
import Testing
import VibeCore
@testable import VibeHost

struct M5HardeningTests {
    @Test func egressProxyRejectsSmugglingHeadersAndRequestLineTab() {
        let bad: [String] = [
            "GET\thttp://plain.example/ HTTP/1.1\r\nHost: plain.example\r\n\r\n",
            "GET http://plain.example/ HTTP/1.1\r\nHost: plain.example\r\nUpgrade: websocket\r\n\r\n",
            "GET http://plain.example/ HTTP/1.1\r\nHost: plain.example\r\nTE: trailers\r\n\r\n",
            "GET http://plain.example/ HTTP/1.1\r\nHost: plain.example\r\nTrailer: X-Foo\r\n\r\n",
            "GET http://plain.example/ HTTP/1.1\r\nHost: plain.example\r\nExpect: 100-continue\r\n\r\n",
            "GET http://plain.example/ HTTP/1.1\r\nHost: plain.example\r\nHTTP2-Settings: AAMAAABk\r\n\r\n",
            "POST http://plain.example/ HTTP/1.1\r\nContent-Length: 4\r\nTransfer-Encoding: chunked\r\n\r\n",
            "POST http://plain.example/ HTTP/1.1\r\nContent-Length: 4\r\nContent-Length: 4\r\n\r\n",
            "POST http://plain.example/ HTTP/1.1\r\nTransfer-Encoding: gzip, chunked\r\n\r\n",
            "POST http://plain.example/ HTTP/1.1\r\nContent-Length: -1\r\n\r\n",
        ]
        for raw in bad {
            let parsed = EgressProxy.Server.request(Array(raw.utf8))
            if case .success = parsed {
                Issue.record("expected refusal for: \(raw)")
            }
        }
        // Valid Content-Length and single Transfer-Encoding: chunked are accepted.
        let cl = EgressProxy.Server.request(Array("POST http://plain.example/a HTTP/1.1\r\nContent-Length: 5\r\n\r\nhello".utf8))
        if case .success(let req) = cl {
            #expect(req.body == .length(5))
            #expect(req.rest == Array("hello".utf8))
        } else {
            Issue.record("expected valid Content-Length request to parse: \(cl)")
        }
        let ch = EgressProxy.Server.request(Array("POST http://plain.example/a HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n".utf8))
        if case .success(let req) = ch {
            #expect(req.body == .chunked)
        } else {
            Issue.record("expected valid chunked request to parse: \(ch)")
        }
    }

    @Test func parserRepliesChecksEnabledByDefault() {
        var replies = ParserReplies()
        #expect(replies.checks)
        // Unsolicited CR with no pending query must be dropped.
        #expect(replies.admit(Data("\r".utf8), from: 1, clientsAttached: false, log: nil) == nil)
    }

    @Test func macHandoverKeeperRenumberRejectsDuplicateOldDescriptors() {
        var state = HostHandover.State(format: 1, fromBuild: 1, startedAt: Date(), lockFD: 10, listenFD: 10, secretFD: nil,
                                       sessions: [], testAppConnector: nil, serverChild: nil, tally: nil)
        #expect(MacHandoverKeeper.renumber(&state, to: [20, 21]) == nil)
    }

    @Test func inputOrderRejectsInvalidDelays() async throws {
        let host = try TestHost()
        let client = try TestClient(host)
        let session = try await client.spawn("exec cat > /dev/null")
        for badDelay in [-0.1, 10.0] {
            let seq = client.send(.inputUnit(id: session.id, writes: [HostInput.Write(bytes: [0x61], delay: badDelay)], more: false))
            #expect(await eventually { client.reply(to: seq) != nil })
            if case .error(let msg)? = client.reply(to: seq) {
                #expect(msg.contains("delay"), "\(msg)")
            } else {
                Issue.record("expected error for delay \(badDelay), got \(String(describing: client.reply(to: seq)))")
            }
        }
    }
}
