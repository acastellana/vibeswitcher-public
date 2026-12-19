import Foundation
import Testing
import VibeCore
@testable import VibeNode

private struct NoHostHere: HostDialer {
    func connect(queue: DispatchQueue, patience: TimeInterval) throws -> HostConnection { throw HostLink.Failure("no host in this test") }
}

/// Browser pages are view-only once the Vibe Node app is paired (docs/superpowers/specs/2026-12-08-v2-mac-window.md): until then nothing
/// changes for them; from then on a page that isn't the window's reads everything and every acting request from it is refused with one
/// plain line, while the window's own page acts as before.
struct ViewOnlyTests {
    private let scratch = Scratch()

    private func acting() throws -> (ActingPages, Locked<Date>) {
        let now = Locked(Date())
        let acting = ActingPages(vault: MemoryVaultV2().client, now: { now.value })
        acting.refreshLater()
        acting.settled()
        _ = try acting.set(level: "trust")
        _ = try acting.setPairing(mode: "lasting")
        return (acting, now)
    }

    @Test func untilAWindowIsPairedABrowserPageIsAsItWasAndAfterItOnlyTheWindowActs() throws {
        let (acting, now) = try acting()
        let ends = now.value.addingTimeInterval(3600)
        let browser = (token: "browser-token", secret: acting.confirmed(token: "browser-token", tokenEnds: ends))
        #expect(!acting.viewOnly && !acting.browserBlocked(token: browser.token, secret: browser.secret), "no window paired: nothing changes")
        #expect(acting.acts(token: browser.token, secret: browser.secret))
        #expect(acting.value(pages: 0)["viewOnly"] == nil, "status says nothing of it")

        // A browser's own lasting key is not a window's: still not view-only.
        let someone = MemoryWindowKeyStore()
        _ = try acting.keepLasting(publicKey: try someone.make(), origin: "127.0.0.1:47830")
        #expect(!acting.viewOnly)

        // The first successful window pairing turns it on.
        let proof = MemoryWindowKeyStore()
        let id = try acting.keepLasting(publicKey: try proof.make(), origin: "127.0.0.1:47830", window: "secure-enclave")
        #expect(acting.viewOnly)
        #expect(acting.value(pages: 0)["viewOnly"]?.bool == true, "status shows it")
        #expect(acting.browserBlocked(token: browser.token, secret: browser.secret))
        let window = (token: "window-token", secret: acting.confirmed(token: "window-token", tokenEnds: ends, lasting: true, provenBy: id))
        #expect(!acting.browserBlocked(token: window.token, secret: window.secret), "the window's own page, proven by its key, still acts")
        #expect(acting.windowKey(token: window.token, secret: window.secret) == id)

        // It goes only with the key: web_pairing off drops every lasting key.
        _ = try acting.setPairing(mode: "off")
        #expect(!acting.viewOnly)
    }

    @Test func typingIsActingSoABrowserCantTypeOnceAWindowIsPairedAndPairingTheWindowSwitchesNothingOn() throws {
        let (acting, now) = try acting()
        let ends = now.value.addingTimeInterval(3600)
        let browser = (token: "browser-token", secret: acting.confirmed(token: "browser-token", tokenEnds: ends))
        #expect(acting.typesNow(token: browser.token, secret: browser.secret), "no window paired: typing is as it was")
        let proof = MemoryWindowKeyStore()
        let id = try acting.keepLasting(publicKey: try proof.make(), origin: "127.0.0.1:47830", window: "keychain")
        #expect(!acting.keepsLastingBrowser, "a window's key alone doesn't turn typing on by itself")
        #expect(!acting.typesNow(token: browser.token, secret: browser.secret), "a browser page can't type into the owner's sessions while a window is paired")
        #expect(!acting.typesNow(token: browser.token, secret: browser.secret, lastingOnly: true))
        let window = (token: "window-token", secret: acting.confirmed(token: "window-token", tokenEnds: ends, lasting: true, provenBy: id))
        #expect(acting.typesNow(token: window.token, secret: window.secret), "the window's page types when a terminal turned typing on")
        #expect(!acting.typesNow(token: window.token, secret: window.secret, lastingOnly: true), "its pairing alone doesn't switch typing on")
        // A browser's own lasting key still does what it did.
        _ = try acting.keepLasting(publicKey: try MemoryWindowKeyStore().make(), origin: "127.0.0.1:47830")
        #expect(acting.keepsLastingBrowser)
    }

    @Test func aBrowsersActingRequestIsRefusedWithTheOneLineAndReadsAreNot() async throws {
        let (acting, now) = try acting()
        let proof = MemoryWindowKeyStore()
        _ = try acting.keepLasting(publicKey: try proof.make(), origin: "127.0.0.1:47830", window: "keychain")
        let secret = acting.confirmed(token: "browser-token", tokenEnds: now.value.addingTimeInterval(3600))

        let name = UUID().uuidString.prefix(6)
        let queue = DispatchQueue(label: "engine-\(name)")
        let link = HostLink(dialer: NoHostHere(), root: scratch.url("link-\(name)"), queue: queue)
        let requests = Requests(link: link, sessions: nil, rule: VoiceRule(mode: .approval, scopes: [], uid: getuid(), says: VoiceRule.approvalSays),
                                root: scratch.url("node-\(name)"), hostSocket: "/nonexistent/host.sock", commit: "abc123", hostPID: 1)
        queue.sync { requests.actingPages = acting }
        let got = Locked<NodeWire.Reply?>(nil)
        for kind in ["tell", "send", "answer", "approve", "set"] {
            got.value = nil
            let request = NodeWire.Request(id: kind, kind: kind, args: [:], action: UUID().uuidString.lowercased())
            let credentials = PageCredentials(token: "browser-token", act: secret, origin: "127.0.0.1:47830")
            queue.async { requests.pageVoiced(request, credentials: credentials, origin: "127.0.0.1:47830") { got.value = $0 } }
            #expect(await eventually(timeout: 60) { got.value != nil })
            #expect(got.value?.error?.message == ActingPages.viewOnlyLine, "\(kind): \(String(describing: got.value))")
        }
        #expect(ActingPages.viewOnlyLine == "acting from a browser is off on this node: use the Vibe Node app or a terminal")
    }
}
