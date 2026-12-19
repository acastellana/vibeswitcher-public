import Foundation
import Testing
@testable import VibeNode

/// The headers of the endpoint's own page (the two-node design's "Readers: trusted page, relayed data, revocation that
/// holds"; the seamless design's slice 6): the policy byte for byte, and what goes with it on every file.
struct WebSecurityHeadersTests {
    /// The design's text, typed here a second time: a change to either is seen.
    static let serve = "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; "
        + "worker-src 'none'; base-uri 'none'; frame-ancestors 'none'"

    @Test func theServeOriginsCSPIsExact() async throws {
        #expect(WebSecurityHeaders.servePolicy == Self.serve)
        let headers = WebSecurityHeaders.serve(contentType: "text/html; charset=utf-8")
        #expect(headers.filter { $0.0 == "Content-Security-Policy" }.map(\.1) == [Self.serve], "sent once, as it is")
        // No worker may register, nothing of another origin loads, and no address of the node's own listener is in it.
        #expect(Self.serve.contains("worker-src 'none'"))
        #expect(!Self.serve.contains("ws:") && !Self.serve.contains("blob:") && !Self.serve.contains("127.0.0.1"))
        // The same text on the endpoint's real answers to an admitted reader: the page, a file, and a worker's 404.
        let served = try ServeAssetsTests.Served()
        defer { served.world.stopAll() }
        for (target, more) in [("/", []), ("/style.css", []), ("/app.js", [("Service-Worker", "script")])] as [(String, [(String, String)])] {
            let answer = try #require(await served.ask(target, more), "\(target): closed unread")
            let policies = answer.fields.filter { $0.lowercased().hasPrefix("content-security-policy:") }
            #expect(policies == ["Content-Security-Policy: " + Self.serve], "\(target): \(answer.status)")
        }
    }

    @Test func theServeOriginsFilesAreNeverKept() {
        let headers = WebSecurityHeaders.serve(contentType: "text/javascript; charset=utf-8")
        let named = Dictionary(headers, uniquingKeysWith: { first, _ in first })
        #expect(headers.count == named.count, "no header twice")
        #expect(named["Content-Type"] == "text/javascript; charset=utf-8")
        // A browser keeps no copy: a device closed later has no cached page to open.
        #expect(named["Cache-Control"] == "no-store")
        #expect(named["ETag"] == nil)
        #expect(named["X-Content-Type-Options"] == "nosniff")
        #expect(named["X-Frame-Options"] == "DENY")
        #expect(named["Referrer-Policy"] == "no-referrer")
        #expect(named["Cross-Origin-Opener-Policy"] == "same-origin")
        #expect(named["Cross-Origin-Resource-Policy"] == "same-origin")
        #expect(!headers.contains { $0.0.lowercased() == "set-cookie" || $0.0.lowercased() == "service-worker-allowed" })
    }

    @Test func theLoopbackPagesPolicyIsUnchanged() {
        #expect(WebSecurityHeaders.policy(port: 47999).contains("worker-src 'self'"))
        #expect(WebSecurityHeaders.policy(port: 47999).contains("connect-src 'self' ws://127.0.0.1:47999"))
    }
}
