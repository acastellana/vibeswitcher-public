import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// A page paired in a terminal (the default pairing: its token in the tab, its secret in the tab's memory) across a
/// restart of the node (2026-12-06: after the node restarted onto build 7 the page came back "Not paired"). A new
/// server's view of the vault is empty until the vault first answers; a page that reconnects in that window was told
/// `auth`, which the page takes as final (it forgets its token). Now it is told to connect again (`starting`) and is
/// paired as before once the vault answers. A vault that really started over (a host keeping it in memory only) knows
/// the token no more: the page is told so in its own word (`forgotten`), not a bare refusal.
struct NodeRestartPairingTests {
    private let scratch = Scratch()

    /// A server's gate on `vault` as `NodeLive` wires it at its start: the vault not asked yet (a cold cache).
    private func coldGate(_ vault: MemoryVaultV2, root: URL, now: @escaping @Sendable () -> Date) -> WebAccess {
        let access = WebAccess(tokens: WebTokens(root: root), now: now)
        let acting = ActingPages(vault: vault.client, now: now)
        access.acting = acting
        access.tokenAuthority = (acting, "loopback")
        return access
    }

    /// A page confirmed in a terminal on a gate whose cache is loaded: its token and secret.
    private func pairedPage(_ vault: MemoryVaultV2, root: URL, now: @escaping @Sendable () -> Date) throws -> (token: String, secret: String) {
        let access = pageGate(vault, root: root, now: now)
        _ = try #require(access.acting).set(level: "trust")
        let admitted = try #require(access.admit(["pair": .string(access.openCode(now: now())), WebAccess.originArg: .string("localhost:47831")]))
        access.acting?.settled()
        let secret = try pageConfirmed(access, try #require(admitted.pairing))
        return (admitted.token, secret)
    }

    private func reconnect(_ gate: WebAccess, token: String, secret: String) -> WebAdmission? {
        gate.admit(["token": .string(token), "act": .string(secret), WebAccess.originArg: .string("localhost:47831")])
    }

    /// `stop` then `start` (the server restarted, the host and its vault kept) and a host restart that keeps its vault
    /// (the Mac's checked node: its record on disk): either way the page's reconnect before the vault's first answer is
    /// told to connect again, never refused for good, and once the vault answers it watches and acts as before.
    @Test(arguments: ["server restart (stop, start)", "host restart, vault kept"])
    func aPairedPageIsStillPairedAfterTheNodeRestarts(_ how: String) throws {
        let vault = MemoryVaultV2()
        let clock = Locked(Date())
        let now: @Sendable () -> Date = { clock.value }
        let root = scratch.url("web-root")
        let (token, secret) = try pairedPage(vault, root: root, now: now)

        let restarted = coldGate(vault, root: root, now: now)
        // A host restart: its welcome says it started after the page paired (the Mac's vault kept on disk, so the token
        // is still the vault's and nothing is forgotten); a server restart alone keeps the host and its start.
        clock.value = clock.value.addingTimeInterval(60)
        if how == "host restart, vault kept" { restarted.acting?.hostStarted(at: clock.value) }
        let early = try #require(reconnect(restarted, token: token, secret: secret), "\(how): refused for good before the vault answered")
        #expect(early.ended?.code == "starting", "\(how): told to connect again")
        #expect(early.ended?.code != "auth" && early.ended?.code != "revoked")

        restarted.acting?.refreshLater()
        restarted.acting?.settled()
        let admitted = try #require(reconnect(restarted, token: token, secret: secret), "\(how): refused after the vault answered")
        #expect(admitted.ended == nil)
        #expect(admitted.rights == [.read, .draft, .watch, .act], "\(how): watches and acts as before")
        #expect(admitted.token == token)
    }

    /// A host whose vault started over under a running server (on Linux the vault lives in the host's memory only): the
    /// token the vault held is known to it no more, so the page is told `forgotten` (it says why, with `vibeswitcher
    /// web`), with no rights; a token only the token file holds (anyone may write one there) is refused as ever, nothing
    /// said; and after `stop` and `start` (a new server, a new host whose vault started over), a token issued before the
    /// host started is told `forgotten` too.
    @Test func aVaultThatStartedOverSaysSoInItsOwnWord() throws {
        let vault = MemoryVaultV2()
        let clock = Locked(Date())
        let now: @Sendable () -> Date = { clock.value }
        let root = scratch.url("web-root")
        let gate = pageGate(vault, root: root, now: now)
        _ = try #require(gate.acting).set(level: "trust")
        let admitted = try #require(gate.admit(["pair": .string(gate.openCode(now: now())), WebAccess.originArg: .string("localhost:47831")]))
        gate.acting?.settled()
        let secret = try pageConfirmed(gate, try #require(admitted.pairing))
        let planted = try gate.tokens.issue(now: now()).token

        vault.restart()
        gate.acting?.refreshLater()
        gate.acting?.settled()
        let told = try #require(reconnect(gate, token: admitted.token, secret: secret))
        #expect(told.ended?.code == "forgotten" && told.rights == [])
        #expect(told.ended?.reason.contains("vibeswitcher web") == true)
        #expect(reconnect(gate, token: planted, secret: secret) == nil, "a token in the file alone: refused, nothing said")

        // `stop` and `start` on Linux: a new server and a new host, whose vault started over. The host's welcome says when
        // it started; a token issued before then that the vault doesn't hold was forgotten. One issued since is refused.
        clock.value = clock.value.addingTimeInterval(60)
        let later = coldGate(vault, root: root, now: now)
        later.acting?.hostStarted(at: clock.value)
        later.acting?.refreshLater()
        later.acting?.settled()
        let toldLater = try #require(reconnect(later, token: admitted.token, secret: secret), "a new server: the vault started over, said")
        #expect(toldLater.ended?.code == "forgotten" && toldLater.rights == [])
        clock.value = clock.value.addingTimeInterval(1)
        let since = try later.tokens.issue(now: clock.value).token
        #expect(reconnect(later, token: since, secret: secret) == nil, "issued since the host started, not the vault's: refused, nothing said")
    }

    /// The tailnet's gate too (the security review's N5): a page whose token is live in the file and that reconnects
    /// before the vault's first answer is told to connect again, not `auth` (which the page takes as final).
    @Test func aTailnetPageIsToldToConnectAgainBeforeTheVaultAnswers() throws {
        let vault = MemoryVaultV2()
        let clock = Locked(Date())
        let now: @Sendable () -> Date = { clock.value }
        let root = scratch.url("web-root")
        let (token, secret) = try pairedPage(vault, root: root, now: now)
        let tailnet = WebAccess(tokens: WebTokens(root: root), now: now, bindsLogin: true)
        let acting = ActingPages(vault: vault.client, now: now)
        tailnet.acting = acting
        tailnet.tokenAuthority = (acting, "tailnet")
        let early = tailnet.admit(["token": .string(token), "act": .string(secret), WebAccess.originArg: .string("devbox.tail0000.ts.net"),
                                    WebAccess.loginArg: .string("1234567")])
        #expect(early?.ended?.code == "starting", "\(String(describing: early))")
    }
}
