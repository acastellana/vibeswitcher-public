import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// One browser profile as the node meets it (`web_pairing lasting`): the key its page made at its confirmation (the
/// stand-in for the page's non-extractable WebCrypto key in IndexedDB, js/lasting.js), the origin it was made on, and
/// one tab's session token (sessionStorage: gone when the browser restarts).
private final class Profile {
    let key = P256.Signing.PrivateKey()
    let origin: String
    var token: String?
    init(origin: String = "localhost:47831") { self.origin = origin }

    var publicKey: Data { key.publicKey.x963Representation }
    var id: String { LastingPairing.id(publicKey: publicKey) }

    /// The `lasting` argument of an `auth`, signed now (`at`) with a fresh nonce, as js/lasting.js signs it.
    func proof(at: Date, nonce: String = WebTokens.randomText(bytes: 16), origin: String? = nil) throws -> NodeWire.Value {
        let millis = Int((at.timeIntervalSince1970 * 1000).rounded())
        let message = LastingPairing.message(origin: origin ?? self.origin, id: id, at: millis, nonce: nonce)
        let signature = try key.signature(for: message).rawRepresentation
        return .object(["id": .string(id), "at": .int(millis), "nonce": .string(nonce), "sig": .string(WebTokens.base64url(signature))])
    }

    /// An `auth`'s arguments as the page sends them after a reload (its tab's token, if it has one, and the proof), the
    /// listener's own origin put in.
    func auth(at: Date, withToken: Bool = true, nonce: String = WebTokens.randomText(bytes: 16), on origin: String? = nil) throws -> [String: NodeWire.Value] {
        var args: [String: NodeWire.Value] = ["lasting": try proof(at: at, nonce: nonce), WebAccess.originArg: .string(origin ?? self.origin)]
        if withToken, let token { args["token"] = .string(token) }
        return args
    }
}

/// A lasting pairing on the user's own machine (`web_pairing lasting`, the task of 2026-12-05): a page confirmed once in
/// a terminal keeps watching and acting after a reload, a browser restart and 12 hours, with no terminal step, until the
/// user revokes it or turns the setting off. With the setting at its default (`off`) a reload and 12 hours end a
/// pairing, as before.
struct LastingPairingTests {
    private let scratch = Scratch()

    /// A gate on `vault` at `clock`, acting at `trust`, and a page that took a code on `origin` and was confirmed.
    private func confirmedPage(_ vault: MemoryVaultV2, clock: Locked<Date>, origin: String = "localhost:47831",
                               root: URL? = nil) throws -> (access: WebAccess, token: String, secret: String) {
        let access = pageGate(vault, root: root ?? scratch.url("web-root"), now: { clock.value })
        let acting = try #require(access.acting)
        _ = try acting.set(level: "trust")
        let admitted = try #require(access.admit(["pair": .string(access.openCode(now: clock.value)), WebAccess.originArg: .string(origin)]))
        acting.settled()
        let secret = try pageConfirmed(access, try #require(admitted.pairing))
        // Past the gate's first `skew` (a proof from its first seconds could have been the last server's: none taken).
        clock.value = clock.value.addingTimeInterval(LastingPairing.skew + 1)
        return (access, admitted.token, secret)
    }

    /// The node's request handlers with no host (each test sets what it reaches).
    private func handlers(_ name: String) -> Requests {
        let queue = DispatchQueue(label: "engine-\(name)")
        let link = HostLink(dialer: NoHostHere(), root: scratch.url("link-\(name)"), queue: queue)
        return Requests(link: link, sessions: nil, rule: VoiceRule(mode: .weaker, scopes: [], uid: getuid(), says: "a test's"),
                        root: scratch.url("node-\(name)"), hostSocket: "/nonexistent/host.sock", commit: "abc123", hostPID: 1)
    }

    /// One handler's reply, waited for.
    private func handled(_ requests: Requests, _ run: @escaping (@escaping (NodeWire.Reply) -> Void) -> Void) async throws -> NodeWire.Reply {
        let got = Locked<NodeWire.Reply?>(nil)
        requests.queue.async { run { reply in got.value = reply } }
        _ = await eventually(timeout: 60) { got.value != nil }
        return try #require(got.value)
    }

    // MARK: Today, the default (`web_pairing off`)

    /// Today's end of a pairing, kept as the default: a reload (the token alone: the secret lived in the tab's memory)
    /// reads and drafts, and 12 hours end its watching and acting.
    @Test func byDefaultAReloadAndTwelveHoursEndAPairing() throws {
        let vault = MemoryVaultV2()
        let clock = Locked(Date())
        let (access, token, secret) = try confirmedPage(vault, clock: clock)
        let acting = try #require(access.acting)
        #expect(acting.pairing == "off")
        let origin = NodeWire.Value.string("localhost:47831")
        #expect(try #require(access.admit(["token": .string(token), "act": .string(secret), WebAccess.originArg: origin])).rights == [.read, .draft, .watch, .act])
        #expect(try #require(access.admit(["token": .string(token), WebAccess.originArg: origin])).rights == [.read, .draft], "a reload loses the secret")
        clock.value = clock.value.addingTimeInterval(ActingPages.life + 1)
        #expect(!acting.watches(token: token, secret: secret), "12 hours end it")
        // A page's key is no credential while the setting is off: nothing can be kept, nothing admitted, and a page that
        // still holds one is told its lasting pairing ended (it forgets the key).
        let profile = Profile()
        #expect(throws: (any Error).self) { try acting.keepLasting(publicKey: profile.publicKey, origin: profile.origin) }
        let refused = try #require(access.admit(try profile.auth(at: clock.value)))
        #expect(refused.rights.isEmpty && refused.ended?.code == "lasting-ended")
    }

    // MARK: With the setting on

    /// The same browser profile, its key kept at the confirmation, stays confirmed: after a reload (its tab's token and
    /// the proof), after the browser restarts (no token: the proof alone), after the clock passes 12 hours and 7 days,
    /// and after the node's server restarts (the vault outlives it). Each admission watches and acts, with a secret the
    /// page keeps in its memory as a confirmed pairing's.
    @Test func aLastingPageStaysConfirmedAcrossReloadsRestartsAndDays() throws {
        let vault = MemoryVaultV2()
        let clock = Locked(Date())
        let root = scratch.url("web-root")
        let (access, token, _) = try confirmedPage(vault, clock: clock, root: root)
        let acting = try #require(access.acting)
        _ = try acting.setPairing(mode: "lasting")
        let profile = Profile()
        profile.token = token
        _ = try acting.keepLasting(publicKey: profile.publicKey, origin: profile.origin)

        func admitted(_ gate: WebAccess, withToken: Bool = true, _ why: Comment) throws {
            let admission = try #require(gate.admit(try profile.auth(at: clock.value, withToken: withToken)), why)
            #expect(admission.rights == [.read, .draft, .watch, .act], why)
            let secret = try #require(admission.auth["act"]?.string, why)
            #expect(admission.act == secret && gate.acting?.acts(token: admission.token, secret: secret, origin: profile.origin) == true, why)
            #expect(admission.auth["lasting"]?.bool == true && admission.auth["phrase"]?.string == PagePairing.phrase(token: admission.token), why)
            profile.token = admission.token
            gate.acting?.settled()
        }
        try admitted(access, "a reload")
        #expect(profile.token == token, "a reload keeps its tab's live token")
        try admitted(access, withToken: false, "the browser restarted: no session token, the stored key alone")
        clock.value = clock.value.addingTimeInterval(ActingPages.life + 60)
        try admitted(access, withToken: false, "past 12 hours")
        clock.value = clock.value.addingTimeInterval(7 * 86_400)
        // The listener stays wanted with every token run out: the page's address opens again.
        #expect(access.tokens.live(now: clock.value) == 0 && access.sweep(), "a kept key keeps the listener wanted")
        try admitted(access, "7 days later")
        let restarted = pageGate(vault, root: root, now: { clock.value })
        clock.value = clock.value.addingTimeInterval(LastingPairing.skew + 1)
        try admitted(restarted, "after the node's server restarted (past its first `skew`)")
    }

    /// Another browser or profile (no key, or a key never kept) is refused, and told so for good; a proof made for
    /// another origin, a replayed nonce, a stale or future time, a bad signature and a time before this server started
    /// are each refused, and none of them ends the kept key.
    @Test func onlyTheKeptKeyOnItsOriginIsAdmitted() throws {
        let vault = MemoryVaultV2()
        let clock = Locked(Date())
        let (access, _, _) = try confirmedPage(vault, clock: clock)
        let acting = try #require(access.acting)
        _ = try acting.setPairing(mode: "lasting")
        let profile = Profile()
        _ = try acting.keepLasting(publicKey: profile.publicKey, origin: profile.origin)

        let stranger = Profile()
        let refused = try #require(access.admit(try stranger.auth(at: clock.value)), "a definitive refusal is an admission that ends")
        #expect(refused.ended?.code == "lasting-ended", "a second profile needs its own pairing, and its page is told")
        #expect(access.admit(try profile.auth(at: clock.value, on: "127.0.0.1:47831"))?.ended?.code == "lasting-ended",
                "the key was kept for its own origin alone")
        let nonce = WebTokens.randomText(bytes: 16)
        #expect(access.admit(try profile.auth(at: clock.value, nonce: nonce))?.ended == nil)
        #expect(access.admit(try profile.auth(at: clock.value, nonce: nonce)) == nil, "a nonce is taken once")
        #expect(access.admit(try profile.auth(at: clock.value.addingTimeInterval(-LastingPairing.window - 1))) == nil, "stale")
        #expect(access.admit(try profile.auth(at: clock.value.addingTimeInterval(LastingPairing.window + 1))) == nil, "from the future")
        #expect(access.admit(try profile.auth(at: clock.value.addingTimeInterval(LastingPairing.skew + 1))) == nil, "ahead past the skew")
        var forged = try profile.auth(at: clock.value)
        if case .object(var proof)? = forged["lasting"] {
            proof["sig"] = .string(WebTokens.base64url(try stranger.key.signature(for: Data("x".utf8)).rawRepresentation))
            forged["lasting"] = .object(proof)
        }
        #expect(access.admit(forged) == nil, "a signature by another key")
        // A proof made before this server started (a restart) isn't taken: its nonces were in the last one's memory.
        let earlier = clock.value
        clock.value = clock.value.addingTimeInterval(30)
        let restarted = pageGate(vault, root: scratch.url("web-root-2"), now: { clock.value })
        #expect(restarted.admit(try profile.auth(at: earlier)) == nil)
        // Nor one from its first `skew` (the last server may have taken one made then, `skew` ahead of its clock).
        #expect(restarted.admit(try profile.auth(at: clock.value)) == nil, "made as it started")
        clock.value = clock.value.addingTimeInterval(LastingPairing.skew + 1)
        #expect(restarted.admit(try profile.auth(at: clock.value))?.rights.contains(.act) == true, "still kept")
    }

    /// `web --revoke`, web_pairing off, and web_acts off each end every lasting pairing at once: the kept
    /// keys are gone, the pairings they made watch no more, and the next proof is told it ended.
    @Test func revokeSessionAndOffEndEveryLastingPairing() throws {
        for end in ["revoke", "web_pairing off", "web_acts off"] {
            let vault = MemoryVaultV2()
            let clock = Locked(Date())
            let (access, _, _) = try confirmedPage(vault, clock: clock)
            let acting = try #require(access.acting)
            _ = try acting.setPairing(mode: "lasting")
            let profile = Profile()
            _ = try acting.keepLasting(publicKey: profile.publicKey, origin: profile.origin)
            let admission = try #require(access.admit(try profile.auth(at: clock.value)))
            let secret = try #require(admission.act)
            acting.settled()
            switch end {
            case "revoke": _ = access.revoke()
            case "web_pairing off": _ = try acting.setPairing(mode: "off")
            default: _ = try acting.set(level: "off")
            }
            #expect(!acting.watches(token: admission.token, secret: secret), "\(end): its pairing ends at once")
            #expect(acting.state?.lasting.isEmpty == true, "\(end): no key kept in the cache")
            acting.settled()
            #expect(try vault.client.pageActs().lasting.isEmpty, "\(end): none in the vault")
            #expect(access.admit(try profile.auth(at: clock.value))?.ended?.code == "lasting-ended", "\(end): the page is told")
        }
    }

    /// A page over the tailnet is unchanged: its gate takes no lasting proof (it has no acting pages), whatever it carries.
    @Test func theTailnetGateTakesNoLastingProof() throws {
        let vault = MemoryVaultV2()
        let clock = Locked(Date())
        let (access, _, _) = try confirmedPage(vault, clock: clock)
        let acting = try #require(access.acting)
        _ = try acting.setPairing(mode: "lasting")
        let profile = Profile()
        _ = try acting.keepLasting(publicKey: profile.publicKey, origin: profile.origin)
        let tailnet = WebAccess(tokens: WebTokens.tailnet(root: scratch.url("web-root")), now: { clock.value }, bindsLogin: true)
        tailnet.tokenAuthority = (acting, "tailnet")
        var args = try profile.auth(at: clock.value)
        args[WebAccess.loginArg] = .string("12345")
        #expect(tailnet.admit(args) == nil)
    }

    /// Before the vault first answered (a cold start) a proof is refused without ending anything: the page keeps its key
    /// and tries again.
    @Test func aColdCacheRefusesWithoutEnding() throws {
        let vault = MemoryVaultV2()
        let clock = Locked(Date())
        let (access, _, _) = try confirmedPage(vault, clock: clock)
        let acting = try #require(access.acting)
        _ = try acting.setPairing(mode: "lasting")
        let profile = Profile()
        _ = try acting.keepLasting(publicKey: profile.publicKey, origin: profile.origin)
        let cold = WebAccess(tokens: WebTokens(root: scratch.url("web-root")), now: { clock.value })
        let coldActing = ActingPages(vault: vault.client, now: { clock.value })
        cold.acting = coldActing
        cold.tokenAuthority = (coldActing, "loopback")
        clock.value = clock.value.addingTimeInterval(LastingPairing.skew + 1)
        #expect(cold.admit(try profile.auth(at: clock.value)) == nil, "refused, nothing said to end")
        coldActing.refreshLater()
        coldActing.settled()
        #expect(cold.admit(try profile.auth(at: clock.value))?.rights.contains(.watch) == true)
    }

    // MARK: The vault

    /// The vault keeps the mode and the keys: a key only while lasting, its id the SHA-256 of its public key, at most
    /// `lastingKeysKept`; web_pairing off, web_acts off and the revoke's drop each take every key. Kept under `page:act:`, so a build
    /// before this one's revoke and off (which drop every `page:act:` entry) take them too.
    /// The node's own handlers, as a terminal and a page reach them: `set web_pairing lasting` says what it means and
    /// the Mac's dialog asks for it in those words; a page can't set it; a confirmed page keeps one key only while
    /// lasting; `web --revoke` and `set web_pairing off` each drop every key at once, in the vault too; the lasting
    /// confirmation's dialog says "until revoked", the default's says 12 hours, both in the dialog's budget with the
    /// longest words a page can show.
    @Test func theSettingTheKeyAndTheirEndsThroughTheNodesHandlers() async throws {
        let queue = DispatchQueue(label: "engine")
        let link = HostLink(dialer: NoHostHere(), root: scratch.url("link-root"), queue: queue)
        let requests = Requests(link: link, sessions: nil, rule: VoiceRule(mode: .weaker, scopes: [], uid: getuid(), says: "a test's"),
                                root: scratch.url("node-root"), hostSocket: "/nonexistent/host.sock", commit: "abc123", hostPID: 1)
        let vault = MemoryVaultV2()
        let clock = Locked(Date())
        let (access, token, secret) = try confirmedPage(vault, clock: clock)
        let acting = try #require(access.acting)
        queue.sync { requests.actingPages = acting }
        func handled(_ run: @escaping (@escaping (NodeWire.Reply) -> Void) -> Void) async throws -> NodeWire.Reply {
            let got = Locked<NodeWire.Reply?>(nil)
            queue.async { run { reply in got.value = reply } }
            _ = await eventually(timeout: 60) { got.value != nil }
            return try #require(got.value)
        }
        func set(_ value: String) async throws -> NodeWire.Reply {
            let request = NodeWire.Request(id: "s", kind: "set", args: ["key": .string("web_pairing"), "value": .string(value)], action: UUID().uuidString)
            return try await handled { requests.setPairing(request, reply: $0) }
        }
        func keep(_ profile: Profile, token: String, secret: String) async throws -> NodeWire.Reply {
            let request = NodeWire.Request(id: "k", kind: "web.lasting", args: ["publicKey": .string(WebTokens.base64url(profile.publicKey))])
            let page = PageCredentials(token: token, act: secret, origin: profile.origin, connection: 1)
            return try await handled { requests.lastingKeep(request, credentials: page, reply: $0) }
        }
        let said = { (reply: NodeWire.Reply) in (reply.result?["say"]?.array ?? []).compactMap(\.string).joined(separator: " ") }

        // Off: no key is kept, whatever a confirmed page sends.
        let early = try await keep(Profile(), token: token, secret: secret)
        #expect(early.error != nil && acting.state?.lasting.isEmpty == true, "\(early)")

        // The terminal's dialog, then the setting: what it means, plainly.
        let action = UUID().uuidString.lowercased()
        let dialog = queue.sync { requests.approvalCard(NodeWire.Request(id: "d", kind: "set", args: ["key": .string("web_pairing"), "value": .string("lasting")], action: action)) }
        let asked = try dialog.get()
        #expect(asked.contains("stay yours there until revoked") && asked.contains("anything that can drive that browser profile types and acts as you"), "\(asked)")
        #expect(NodeSettings.lastingMeans.contains("until `vibeswitcher web --revoke`") && NodeSettings.lastingMeans.contains("types and acts as you on this node"))
        #expect(NodeSettings.setting("web_pairing")?.about.contains("anything that can drive that browser profile types and acts as you") == true)
        let on = try await set("lasting")
        #expect(on.ok && on.result?["value"]?.string == "lasting" && on.result?["was"]?.string == "off", "\(on)")
        let saidOn = said(on)
        #expect(saidOn.contains("stays yours there") && saidOn.contains("acts as you") && saidOn.contains("web --revoke"), "\(saidOn)")
        let actsOn = try vault.client.pageActs()
        #expect(acting.pairing == "lasting" && actsOn.pairing == "lasting")
        // A page never sets it, not even off.
        for value in ["lasting", "off", "default"] {
            let refusal = queue.sync { requests.pageSetRefusal(NodeWire.Request(id: "p", kind: "set", args: ["key": .string("web_pairing"), "value": .string(value)])) }
            #expect(refusal?.contains("from a terminal") == true, "\(value): \(String(describing: refusal))")
        }

        // The confirmed page keeps its key; a page that doesn't watch keeps none.
        let profile = Profile()
        let kept = try await keep(profile, token: token, secret: secret)
        #expect(kept.ok && kept.result?["id"]?.string == profile.id, "\(kept)")
        #expect(try vault.client.pageActs().lasting[profile.id] != nil)
        let stranger = try await keep(Profile(), token: token, secret: "not-its-secret")
        #expect(stranger.error != nil)

        // `vibeswitcher web --revoke`: every key, in the cache and the vault, at once; the page is told.
        let revoked = try await handled { requests.webRevoke(NodeWire.Request(id: "r", kind: "web.revoke", action: UUID().uuidString), web: access, reply: $0) }
        #expect(revoked.ok, "\(revoked)")
        acting.settled()
        let actsRevoked = try vault.client.pageActs()
        #expect(acting.state?.lasting.isEmpty == true && actsRevoked.lasting.isEmpty)
        #expect(access.admit(try profile.auth(at: clock.value))?.ended?.code == "lasting-ended")

        // Paired again, kept again; then `set web_pairing off`: every key and every pairing, at once.
        let token2 = "a-page-paired-again"
        let secret2 = acting.confirmed(token: token2, tokenEnds: clock.value.addingTimeInterval(3_600))
        acting.settled()
        let again = Profile()
        #expect(try await keep(again, token: token2, secret: secret2).ok)
        let off = try await set("off")
        #expect(off.ok && off.result?["value"]?.string == "off", "\(off)")
        let saidOff = said(off)
        #expect(saidOff.contains("dropped"), "\(saidOff)")
        acting.settled()
        let actsOff = try vault.client.pageActs()
        #expect(acting.state?.lasting.isEmpty == true && actsOff.lasting.isEmpty && actsOff.pairing == "off")
        #expect(!acting.watches(token: token2, secret: secret2), "every pairing ended")

        // The confirmations' dialogs, with the longest words: lasting says until revoked, the default 12 hours.
        let words = "mountain sapphire fountain"
        let lasting = queue.sync { requests.approvalCard(NodeWire.Request(id: "c", kind: "web.confirm", args: ["code": .string("c0de"), "phrase": .string(words), "lasting": .bool(true)], action: action)) }
        let lastingText = try lasting.get()
        #expect(lastingText.contains("as yours in its browser until revoked") && !lastingText.contains("12 hours"), "\(lastingText)")
        let today = try queue.sync { requests.approvalCard(NodeWire.Request(id: "c", kind: "web.confirm", args: ["code": .string("c0de"), "phrase": .string(words)], action: action)) }.get()
        #expect(today.contains("until it is reloaded or 12 hours pass"), "\(today)")
        #expect(lastingText.count <= Requests.approvalBudget && asked.count <= Requests.approvalBudget)
    }

    /// A page confirmed with lasting words, its connection left open: past 12 hours it still watches and acts (its
    /// pairing lives until its token's end, `web.confirm` asked it lasting), where today's confirmation ends at 12 hours.
    @Test func aLastingConfirmationOutlivesTwelveHoursOnItsOpenConnection() async throws {
        for lasting in [true, false] {
            let vault = MemoryVaultV2()
            let clock = Locked(Date())
            let access = pageGate(vault, root: scratch.url("web-root-\(lasting)"), now: { clock.value })
            let acting = try #require(access.acting)
            _ = try acting.set(level: "trust")
            _ = try acting.setPairing(mode: "lasting")
            let (paired, code) = try pagePairs(access)
            let requests = handlers("confirm-\(lasting)")
            requests.queue.sync {
                requests.web = access
                requests.actingPages = acting
                requests.pairings = PairingSeat(holds: { _ in true }, confirm: { _, _, _ in true }, confirmLasting: { _, _, _ in true })
            }
            let phrase = PagePairing.phrase(token: paired.token)
            var args: [String: NodeWire.Value] = ["code": .string(code), "phrase": .string(phrase)]
            if lasting { args["lasting"] = .bool(true) }
            let request = NodeWire.Request(id: "c", kind: "web.confirm", args: args, action: UUID().uuidString)
            let reply = try await handled(requests) { answer in requests.webConfirm(request, reply: answer) }
            #expect(reply.ok && reply.result?["lasting"]?.bool == (lasting ? true : nil), "\(reply)")
            // The confirmed pairing's end, as the vault keeps it (its key: SHA-256 of the token and the page's secret).
            let until = try #require(try vault.client.pageActs().tokens.values.first)
            let twelveHoursOn = clock.value.addingTimeInterval(ActingPages.life + 60).timeIntervalSince1970
            #expect((until > twelveHoursOn) == lasting, "\(lasting): its pairing lives past 12 hours only when lasting")
            #expect(until <= clock.value.timeIntervalSince1970 + WebTokens.life + 1, "never past its token's end")
        }
    }

    /// `web --revoke` with a host that doesn't keep the lasting keys' drop says so (run it again), and the cache has
    /// none meanwhile; run again with the host answering, every key is gone from the vault too.
    @Test func aRevokeTheVaultDidntKeepSaysSo() async throws {
        let vault = MemoryVaultV2()
        let failing = Locked(false)
        let client = LeadVaultV2Client { request in
            if failing.value {
                switch request {
                case .dropActingTokens, .dropLastingKeys: return .refused("the host is restarting")
                default: break
                }
            }
            return vault.answer(request)
        }
        let clock = Locked(Date())
        let access = WebAccess(tokens: WebTokens(root: scratch.url("web-root")), now: { clock.value })
        let acting = ActingPages(vault: client, now: { clock.value })
        access.acting = acting
        access.tokenAuthority = (acting, "loopback")
        acting.settled()
        _ = try acting.set(level: "trust")
        _ = try acting.setPairing(mode: "lasting")
        let profile = Profile()
        _ = try acting.keepLasting(publicKey: profile.publicKey, origin: profile.origin)
        let requests = handlers("revoke")
        requests.queue.sync { requests.actingPages = acting }
        let revoke = { () async throws -> NodeWire.Reply in
            try await self.handled(requests) { reply in
                requests.webRevoke(NodeWire.Request(id: "r", kind: "web.revoke", action: UUID().uuidString), web: access, reply: reply)
            }
        }
        failing.value = true
        let unsaved = try await revoke()
        #expect(unsaved.error?.message.contains("Run `vibeswitcher web --revoke` again") == true, "\(unsaved)")
        #expect(acting.state?.lasting.isEmpty == true, "none in the cache meanwhile")
        #expect(vault.record?.plugin.keys.contains { $0.hasPrefix("page:act:last:") } == true, "the vault kept it: the user is told")
        failing.value = false
        let saved = try await revoke()
        #expect(saved.ok, "\(saved)")
        #expect(try vault.client.pageActs().lasting.isEmpty)
    }

    /// Typing from the page under a lasting pairing: on while the vault keeps a lasting key, with no `--typing on`; still
    /// on after the node restarts (a new process: a new switch and a new cache over the same vault) and after a terminal's
    /// `--typing off`, which says so; told to the open streams as it moves; off once the setting is off or a revoke takes
    /// the keys. With the setting off, the switch is today's: off at every start, the terminal's alone.
    @Test func typingLastsWithTheLastingPairing() async throws {
        let vault = MemoryVaultV2()
        let clock = Locked(Date())
        func node() -> (access: WebAccess, acting: ActingPages, typing: PageTyping, told: Locked<[Bool]>) {
            let access = pageGate(vault, root: scratch.url("web-root"), now: { clock.value })
            let acting = try! #require(access.acting)
            let typing = PageTyping()
            let told = Locked<[Bool]>([])
            typing.onChange = { told.value.append($0) }
            typing.lasting = { [weak acting] in acting?.keepsLasting ?? false }
            acting.published = { typing.barrier(); typing.refresh() }
            typing.refresh()
            return (access, acting, typing, told)
        }
        // Today: off, and the terminal's switch alone.
        var (access, acting, typing, told) = node()
        _ = try acting.set(level: "trust")
        #expect(!typing.isOn && !typing.allows { true })
        typing.set(true)
        #expect(typing.isOn && told.value == [true])
        typing.set(false)
        #expect(!typing.isOn && told.value == [true, false])

        // Lasting, a key kept: on, told once, no switch turned.
        _ = try acting.setPairing(mode: "lasting")
        #expect(!typing.isOn, "the setting alone: no page keeps a key yet")
        let profile = Profile()
        _ = try acting.keepLasting(publicKey: profile.publicKey, origin: profile.origin)
        #expect(typing.isOn && typing.allows(judging: { $0 }) && told.value == [true, false, true])
        // On by the lasting pairing alone: a check that can't tell the lasting browser's pairing passes nothing.
        #expect(!typing.allows { true })

        // The terminal's off: still on, and said so.
        let requests = handlers("typing")
        requests.queue.sync { requests.pageTyping = typing }
        let off = try await handled(requests) { answer in
            requests.webTyping(NodeWire.Request(id: "t", kind: "web.typing.off", action: UUID().uuidString), reply: answer)
        }
        let offSaid = (off.result?["say"]?.array ?? []).compactMap(\.string).joined(separator: " ")
        #expect(off.ok && off.result?["on"]?.bool == true && offSaid.contains("still on") && offSaid.contains("web_pairing off"), "\(off)")
        #expect(typing.isOn)

        // A node restart (a new process over the same vault; the clock past 12 hours and on to 7 days): on again once
        // the vault answered, with no terminal step.
        for later: TimeInterval in [ActingPages.life + 60, 7 * 24 * 3600] {
            clock.value = clock.value.addingTimeInterval(later)
            (access, acting, typing, told) = node()
            #expect(typing.isOn && told.value == [true], "after a restart, \(Int(later / 3600)) hours on")
        }

        // The setting off: off at once, told.
        _ = try acting.setPairing(mode: "off")
        #expect(!typing.isOn && told.value == [true, false])
        // Lasting again, a key again, then `web --revoke`: off.
        _ = try acting.setPairing(mode: "lasting")
        _ = try acting.keepLasting(publicKey: Profile().publicKey, origin: "localhost:47831")
        #expect(typing.isOn)
        _ = access.revoke()
        #expect(!typing.isOn && told.value.last == false)
    }

    /// Loads and tabs of one lasting browser share one token and one pairing while they live: forty proofs (reloads,
    /// new tabs with no token, a browser restart) spend no page token and no pairing of the caps another page needs, so
    /// a page confirmed today's way keeps its token; past the token's end, the next proof makes them anew.
    @Test func aLastingBrowsersLoadsShareOneTokenAndOnePairing() throws {
        let vault = MemoryVaultV2()
        let clock = Locked(Date())
        let (access, other, _) = try confirmedPage(vault, clock: clock)
        let acting = try #require(access.acting)
        _ = try acting.setPairing(mode: "lasting")
        let profile = Profile()
        _ = try acting.keepLasting(publicKey: profile.publicKey, origin: profile.origin)
        acting.settled()
        let pairingsBefore = try vault.client.pageActs().tokens.count
        var seen: Set<String> = []
        var secrets: Set<String> = []
        for load in 0..<40 {
            clock.value = clock.value.addingTimeInterval(60)
            let admitted = try #require(access.admit(try profile.auth(at: clock.value, withToken: load % 2 == 0)), "load \(load)")
            #expect(admitted.rights.contains(.watch) && admitted.rights.contains(.act))
            seen.insert(admitted.token)
            secrets.insert(try #require(admitted.act))
            profile.token = admitted.token
        }
        acting.settled()
        #expect(seen.count == 1 && secrets.count == 1, "one token, one pairing: \(seen.count), \(secrets.count)")
        #expect(try vault.client.pageActs().tokens.count == pairingsBefore + 1)
        #expect(access.admit(["token": .string(other), WebAccess.originArg: .string("localhost:47831")]) != nil, "the other page's token stands")
        // Past the token's end: a new token and pairing.
        clock.value = clock.value.addingTimeInterval(WebTokens.life + 60)
        let next = try #require(access.admit(try profile.auth(at: clock.value, withToken: false)))
        #expect(!seen.contains(next.token) && next.rights.contains(.watch))
    }

    /// `web --revoke` on a node whose vault hasn't answered yet (a cold start, the host slow): this server can't see the
    /// lasting keys, so it checks their drop in the vault too, and says when the host didn't keep it.
    @Test func aRevokeOnAColdCacheChecksTheVaultToo() async throws {
        let answering = Locked(false)
        let vault = MemoryVaultV2()
        let client = LeadVaultV2Client { request in answering.value ? vault.answer(request) : .refused("the host is starting") }
        let access = WebAccess(tokens: WebTokens(root: scratch.url("web-root")))
        let acting = ActingPages(vault: client)
        access.acting = acting
        access.tokenAuthority = (acting, "loopback")
        #expect(!acting.vaultAnswered)
        let requests = handlers("cold-revoke")
        requests.queue.sync { requests.actingPages = acting }
        let unsaved = try await handled(requests) { answer in
            requests.webRevoke(NodeWire.Request(id: "r", kind: "web.revoke", action: UUID().uuidString), web: access, reply: answer)
        }
        #expect(unsaved.error?.message.contains("Run `vibeswitcher web --revoke` again") == true, "\(unsaved)")
        answering.value = true
        let saved = try await handled(requests) { answer in
            requests.webRevoke(NodeWire.Request(id: "r2", kind: "web.revoke", action: UUID().uuidString), web: access, reply: answer)
        }
        #expect(saved.ok, "\(saved)")
    }

    /// The loopback screen offers a key's keeping only to the connection a lasting confirmation was given, once: its
    /// `paired` says lasting, its first `web.lasting` goes on, a second is refused; a confirmation in today's words says
    /// nothing of lasting, and its connection's `web.lasting` is refused.
    @Test func theScreenOffersTheKeyOnceToTheLastingConfirmationAlone() throws {
        let vault = MemoryVaultV2()
        let access = pageGate(vault, root: scratch.url("web-root"))
        let acting = try #require(access.acting)
        _ = try acting.set(level: "trust")
        _ = try acting.setPairing(mode: "lasting")
        let admissions = Locked<[ObjectIdentifier: WebAdmission]>([:])
        let screen = WebRequestScreen(ActingPageTests.Inner(), terminals: true, admissionOf: { admissions.value[ObjectIdentifier($0)] })
        screen.acting = acting
        let handed = Locked<[String]>([])
        screen.onPagePaired = { request, _, _ in handed.value.append(request.kind) }
        let keep = Data(NodeWire.line(NodeWire.Request(id: "k", kind: "web.lasting", args: ["publicKey": .string("x")])).dropLast())
        for lasting in [true, false] {
            let (paired, code) = try pagePairs(access)
            let page = Recorder()
            admissions.value[ObjectIdentifier(page)] = paired
            screen.opened(page, rights: paired.rights)
            let pairing = try #require(access.takePairing(code: code))
            let secret = acting.confirmed(token: pairing.token, tokenEnds: pairing.tokenEnds)
            #expect(screen.confirmPairing(code, secret: secret, rights: [.read, .draft, .watch, .act], lasting: lasting))
            let given = try #require(page.messages.last)
            #expect(given["kind"]?.string == "paired" && given["lasting"]?.bool == (lasting ? true : nil), "\(given)")
            #expect(given["kinds"]?.array?.contains(.string("web.lasting")) == true, "the kind is listed to a confirmed page")
            handed.value = []
            screen.text(keep, on: page)
            #expect(handed.value == (lasting ? ["web.lasting"] : []), "\(lasting): \(handed.value)")
            if !lasting { #expect(page.messages.last?["error"]?["code"]?.string == "voice", "\(page.messages)") }
            screen.text(keep, on: page)
            #expect(handed.value.count == (lasting ? 1 : 0), "once")
            #expect(page.messages.last?["error"]?["code"]?.string == "voice")
        }
    }

    /// A proof the page's own code made (js/lasting.js on WebCrypto, `WebApp/tests/lasting.test.mjs` checks it there):
    /// the node reads its key, its id and its signature as the browser wrote them, for its own origin alone.
    @Test func aBrowsersProofIsReadAsItWasSigned() throws {
        let made: [String: NodeWire.Value] = [
            "id": .string("42bd0710494f6e829373f8fb9605b58f5652361c70a48584cae1d6e19d0e4df8"), "at": .int(1_764_925_200_000),
            "nonce": .string("vLflZS-x-2LNbkaZWOLYcQ"),
            "sig": .string("Zr7btIdaVC5WrdOu6moGgQOEjepOkpWC6eNY2SxxChuSEdq6afnlcDQVPxpY3oMr67xPuz33uQV7dlf-cQSVtg")]
        let publicKey = try #require(LeadVaultV2.base64urlBytes("BHE71ffFOe-h4OMGhgmcxBq4kFWxI0Srn0SCCqgNLMzycOR2wDGVU3fsNxUBkKXX1CJdfcIhQEc4jPm7rx25DsI"))
        #expect(LastingPairing.id(publicKey: publicKey) == made["id"]?.string)
        let key = try P256.Signing.PublicKey(x963Representation: publicKey)
        let proof = try #require(LastingPairing.Proof(.object(made)))
        #expect(proof.signed(by: key, origin: "localhost:47831"))
        #expect(!proof.signed(by: key, origin: "127.0.0.1:47831"))
        var moved = made
        moved["at"] = .int(1_764_925_200_001)
        #expect(try #require(LastingPairing.Proof(.object(moved))).signed(by: key, origin: "localhost:47831") == false)
    }

    @Test func theVaultKeepsTheModeAndTheKeys() throws {
        let vault = MemoryVaultV2()
        let client = vault.client
        let profile = Profile()
        let key = WebTokens.base64url(profile.publicKey)
        #expect(try client.pageActs().pairing == "off")
        #expect(throws: LeadVaultV2Client.Refused.self) { try client.addLastingKey(id: profile.id, publicKey: key, origin: profile.origin) }
        #expect(throws: LeadVaultV2Client.Refused.self) { try client.setPagePairing(mode: "forever") }
        #expect(try client.setPagePairing(mode: "lasting").pairing == "lasting")
        #expect(throws: LeadVaultV2Client.Refused.self) { try client.addLastingKey(id: String(repeating: "0", count: 64), publicKey: key, origin: profile.origin) }
        let kept = try client.addLastingKey(id: profile.id, publicKey: key, origin: profile.origin)
        #expect(kept.lasting[profile.id]?.origin == profile.origin && kept.tokens.isEmpty, "a key is no pairing of its own")
        #expect(try client.dropActingTokens([String(repeating: "a", count: 64)]).lasting.count == 1, "dropping one pairing keeps the keys")
        #expect(try client.dropActingTokens(nil).lasting.isEmpty, "the revoke's drop takes them")
        _ = try client.addLastingKey(id: profile.id, publicKey: key, origin: profile.origin)
        #expect(try client.setPageActs(level: "off").lasting.isEmpty)
        _ = try client.addLastingKey(id: profile.id, publicKey: key, origin: profile.origin)
        let session = try client.setPagePairing(mode: "off")
        #expect(session.pairing == "off" && session.lasting.isEmpty)
        for _ in 0...LeadVaultV2.lastingKeysKept {
            _ = try client.setPagePairing(mode: "lasting")
            let other = Profile()
            _ = try client.addLastingKey(id: other.id, publicKey: WebTokens.base64url(other.publicKey), origin: other.origin)
        }
        #expect(try client.pageActs().lasting.count == LeadVaultV2.lastingKeysKept)
    }

    // MARK: The independent review's probes (review-lasting-2, I1-I3)

    /// I1: another browser's lasting key doesn't make a page confirmed today's way type. A page confirmed in a terminal on
    /// 127.0.0.1 at `trust`, with no key of its own, stays not typing (the switch never turned) after a key of another
    /// browser profile is kept for localhost.
    @Test func reviewI1AnotherBrowsersKeyDoesntMakeAPageType() throws {
        let vault = MemoryVaultV2()
        let clock = Locked(Date())
        let (access, token, secret) = try confirmedPage(vault, clock: clock, origin: "127.0.0.1:47831")
        let acting = try #require(access.acting)
        let typing = PageTyping()
        typing.lasting = { [weak acting] in acting?.keepsLasting ?? false }
        acting.published = { typing.barrier(); typing.refresh() }
        #expect(!typing.allows { acting.typesNow(token: token, secret: secret) }, "before")
        _ = try acting.setPairing(mode: "lasting")
        _ = try acting.keepLasting(publicKey: Profile().publicKey, origin: "localhost:47831")
        #expect(!typing.allows { acting.typesNow(token: token, secret: secret) }, "a page that never proved a key doesn't type on another's")
    }

    /// I1 through the node's own wiring (`NodeLive.wireTyping`: the real screen and relay in their watch mode, a fake tty,
    /// `PageTypingTests.Rig`): with the terminal's switch off and a lasting key kept by one page's connection, that page
    /// types and is told so; a page confirmed today's way on the same node doesn't, and is told it doesn't. The terminal's
    /// on lets both type, as ever; its off, the lasting browser's alone; a revoke, neither.
    @Test func reviewI1OnlyTheLastingBrowsersPageTypesThroughTheNodesWiring() throws {
        let rig = try PageTypingTests.Rig(scratch)
        NodeLive.wireTyping(rig.typing, acting: rig.acting, screen: rig.screen, relay: rig.relay)
        _ = try rig.acting.setPairing(mode: "lasting")
        let lasting = try rig.page(), other = try rig.page()
        let lastingStream = try rig.watch(lasting.socket), otherStream = try rig.watch(other.socket)
        #expect(!lasting.socket.toldAny && !other.socket.toldAny, "off: nothing said")
        let profile = Profile(origin: PageTypingTests.Rig.origin)
        _ = try rig.acting.keepLasting(publicKey: profile.publicKey, origin: profile.origin,
                                       keptBy: ActingPages.key(token: lasting.token, secret: lasting.secret))
        rig.settle()
        #expect(lasting.socket.told == 1, "the page whose connection kept the key types, and is told so")
        #expect(other.socket.told == 0, "another page on the same node doesn't: it never kept or proved a key")
        rig.type("a", on: lastingStream, lasting.socket)
        rig.type("b", on: otherStream, other.socket)
        rig.settle()
        #expect(rig.link.text == "a")

        rig.typing.set(true)
        rig.settle()
        #expect(other.socket.told == 1, "the terminal's on: every confirmed page, as ever")
        rig.type("c", on: otherStream, other.socket)
        rig.settle()
        #expect(rig.link.text == "ac")

        rig.typing.set(false)
        rig.settle()
        #expect(other.socket.told == 0 && lasting.socket.told == 1, "the terminal's off: the lasting browser's alone")
        rig.type("d", on: otherStream, other.socket)
        rig.type("e", on: lastingStream, lasting.socket)
        rig.settle()
        #expect(rig.link.text == "ace")

        _ = rig.access.revoke()
        rig.settle()
        rig.type("f", on: lastingStream, lasting.socket)
        rig.settle()
        #expect(rig.link.text == "ace", "revoked: neither")
    }

    /// I1 at the gate: a pairing a lasting key's proof made is the lasting browser's (it types on the lasting pairing
    /// alone); one confirmed today's way, on the same node, isn't; a revoke ends the mark with the pairing.
    @Test func reviewI1AProvenPairingIsTheLastingBrowsers() throws {
        let vault = MemoryVaultV2()
        let clock = Locked(Date())
        let (access, token, secret) = try confirmedPage(vault, clock: clock)
        let acting = try #require(access.acting)
        _ = try acting.setPairing(mode: "lasting")
        let profile = Profile()
        _ = try acting.keepLasting(publicKey: profile.publicKey, origin: profile.origin)
        let proven = try #require(access.admit(try profile.auth(at: clock.value, withToken: false)))
        let provenSecret = try #require(proven.act)
        #expect(acting.typesNow(token: proven.token, secret: provenSecret, lastingOnly: true), "proven: the lasting browser's")
        #expect(!acting.typesNow(token: token, secret: secret, lastingOnly: true), "confirmed today's way: not")
        #expect(acting.typesNow(token: token, secret: secret), "with the terminal's switch on, as ever")
        _ = access.revoke()
        #expect(!acting.typesNow(token: proven.token, secret: provenSecret, lastingOnly: true))
    }

    /// I2: a proof isn't taken again by the next server. One signed 90 s ahead, taken by a gate and refused there the
    /// second time, is refused by a gate started 30 s later; one signed 0.9 s before a gate started is refused by it.
    @Test func reviewI2NoProofIsTakenAgainAcrossARestart() throws {
        let vault = MemoryVaultV2()
        let clock = Locked(Date())
        let root = scratch.url("web-root")
        let (access, _, _) = try confirmedPage(vault, clock: clock, root: root)
        let acting = try #require(access.acting)
        _ = try acting.setPairing(mode: "lasting")
        let profile = Profile()
        _ = try acting.keepLasting(publicKey: profile.publicKey, origin: profile.origin)
        let ahead = try profile.auth(at: clock.value.addingTimeInterval(90), withToken: false)
        let first = access.admit(ahead)
        acting.settled()
        #expect(access.admit(ahead) == nil, "taken once on its server")
        clock.value = clock.value.addingTimeInterval(30)
        let restarted = pageGate(vault, root: root, now: { clock.value })
        let replayed = restarted.admit(ahead)
        #expect(replayed == nil, "replayed after a restart: \(String(describing: replayed?.rights)) (first: \(String(describing: first?.rights)))")
        let justBefore = try profile.auth(at: clock.value.addingTimeInterval(-0.9), withToken: false)
        let later = pageGate(vault, root: root, now: { clock.value })
        #expect(later.admit(justBefore) == nil, "signed before the server started")
        // Within the skew: one 3 s ahead, taken by a gate, is refused by one started 1 s later (its first `skew`).
        clock.value = clock.value.addingTimeInterval(LastingPairing.skew + 1)
        let near = try profile.auth(at: clock.value.addingTimeInterval(3), withToken: false)
        #expect(later.admit(near)?.rights.contains(.watch) == true, "within the skew: taken")
        later.acting?.settled()
        clock.value = clock.value.addingTimeInterval(1)
        let quick = pageGate(vault, root: root, now: { clock.value })
        #expect(quick.admit(near) == nil, "a restart 1 s later: not taken again")
    }

    /// I3: `web --revoke` doesn't say it worked while the vault still keeps a lasting key. Lasting, a key kept, the host
    /// gone: `set web_pairing off` isn't saved (the cache says off), and the revoke that follows, the host still gone,
    /// says it wasn't kept; with the host back, it is, and the vault keeps no key.
    @Test func reviewI3ARevokeAfterAnUnsavedOffChecksTheVault() async throws {
        let vault = MemoryVaultV2()
        let away = Locked(false)
        let client = LeadVaultV2Client { request in away.value ? .refused("the host is away") : vault.answer(request) }
        let clock = Locked(Date())
        let access = WebAccess(tokens: WebTokens(root: scratch.url("web-root")), now: { clock.value })
        let acting = ActingPages(vault: client, now: { clock.value })
        access.acting = acting
        access.tokenAuthority = (acting, "loopback")
        acting.refreshLater()
        acting.settled()
        _ = try acting.set(level: "trust")
        _ = try acting.setPairing(mode: "lasting")
        _ = try acting.keepLasting(publicKey: Profile().publicKey, origin: "localhost:47831")
        away.value = true
        #expect(throws: ActingPages.UnsavedPairing.self) { try acting.setPairing(mode: "off") }
        #expect(acting.pairing == "off")
        let requests = handlers("unsaved-off-revoke")
        requests.queue.sync { requests.actingPages = acting }
        let revoked = try await handled(requests) { answer in
            requests.webRevoke(NodeWire.Request(id: "r", kind: "web.revoke", action: UUID().uuidString), web: access, reply: answer)
        }
        #expect(try vault.client.pageActs().lasting.count == 1, "the vault still keeps the key")
        #expect(!revoked.ok && revoked.error?.message.contains("Run `vibeswitcher web --revoke` again") == true, "\(revoked)")
        away.value = false
        let again = try await handled(requests) { answer in
            requests.webRevoke(NodeWire.Request(id: "r2", kind: "web.revoke", action: UUID().uuidString), web: access, reply: answer)
        }
        #expect(again.ok, "\(again)")
        #expect(try vault.client.pageActs().lasting.isEmpty)
    }
}

/// No host: the handlers this file calls never reach it.
private struct NoHostHere: HostDialer {
    func connect(queue: DispatchQueue, patience: TimeInterval) throws -> HostConnection { throw HostLink.Failure("no host in this test") }
}
