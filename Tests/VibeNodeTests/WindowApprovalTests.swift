import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// No host: the handlers this file calls never reach it.
private struct NoHostHere: HostDialer {
    func connect(queue: DispatchQueue, patience: TimeInterval) throws -> HostConnection { throw HostLink.Failure("no host in this test") }
}

/// The signed approvals of the Mac window (docs/superpowers/specs/2026-12-08-v2-mac-window.md, Rules 1 to 4), on the node's own
/// handlers with a fake person at the Mac and fake keys (never a real keychain or Enclave): a tier (a) act passes with nothing
/// asked; a tier (b) act is held with the description the node built of it, goes on only with a signature over exactly that
/// description by the window's key (the Enclave's presence is then the one fingerprint; without an Enclave key the node's own
/// Touch ID follows), and no other signature, description, nonce or time lets it go.
struct WindowApprovalTests {
    private let scratch = Scratch()

    /// A node's handlers with a window key kept (`store`), the person at the Mac, and the window's two keys.
    struct Rig {
        let requests: Requests
        let queue: DispatchQueue
        let person: ApprovalVoiceTests.Person
        let proof: MemoryWindowKeyStore
        let enclave: MemoryEnclaveSigner
        let keyID: String
        let now: Locked<Date>
    }

    private func rig(store: String = "secure-enclave", withApprovalKey: Bool = true, person: ApprovalVoice.Authenticator? = nil) throws -> Rig {
        let name = UUID().uuidString.prefix(6)
        let queue = DispatchQueue(label: "engine-\(name)")
        let link = HostLink(dialer: NoHostHere(), root: scratch.url("link-\(name)"), queue: queue)
        let requests = Requests(link: link, sessions: nil, rule: VoiceRule(mode: .approval, scopes: [], uid: getuid(), says: VoiceRule.approvalSays),
                                root: scratch.url("node-\(name)"), hostSocket: "/nonexistent/host.sock", commit: "abc123", hostPID: 1)
        let vault = MemoryVaultV2()
        let now = Locked(Date())
        let acting = ActingPages(vault: vault.client, now: { now.value })
        acting.refreshLater()
        acting.settled()
        _ = try acting.setPairing(mode: "lasting")
        let proof = MemoryWindowKeyStore()
        let enclave = MemoryEnclaveSigner()
        let fake = ApprovalVoiceTests.Person(.approved)
        let keyID = try acting.keepLasting(publicKey: try proof.make(), origin: "127.0.0.1:47830", window: store,
                                           approvalKey: withApprovalKey ? try enclave.publicKey() : nil)
        queue.sync {
            requests.actingPages = acting
            requests.approvalNow = { now.value }
            requests.approval = ApprovalVoice(authenticator: person ?? fake, commandLine: Data(repeating: 0xc1, count: 20), coalition: ApprovalVoiceTests.nodeCoalition,
                                              runs: { _, _ in false }, hardened: { _ in true })
        }
        return Rig(requests: requests, queue: queue, person: fake, proof: proof, enclave: enclave, keyID: keyID, now: now)
    }

    private func setRequest(_ value: String = "off") -> NodeWire.Request {
        NodeWire.Request(id: UUID().uuidString, kind: "set", args: ["key": .string("lead_mail"), "value": .string(value)], action: UUID().uuidString.lowercased())
    }

    /// A page's act arriving at the window's voice: what `done` said, once it does.
    private func act(_ rig: Rig, _ request: NodeWire.Request) -> Locked<NodeWire.Failure??> {
        let said = Locked<NodeWire.Failure??>(nil)
        let (requests, key) = (rig.requests, rig.keyID)
        rig.queue.async { requests.windowAsk(request, key: key) { said.value = .some($0) } }
        return said
    }

    private func pending(_ rig: Rig) async throws -> [ApprovalDescription] {
        let got = Locked<NodeWire.Reply?>(nil)
        let (requests, queue) = (rig.requests, rig.queue)
        queue.async { requests.approvalPending(NodeWire.Request(id: "p", kind: "approval.pending")) { got.value = $0 } }
        _ = await eventually(timeout: 60) { got.value != nil }
        let list = try #require(got.value?.result?["approvals"]?.array)
        return try list.map { try JSONDecoder().decode(ApprovalDescription.self, from: try JSONEncoder().encode($0)) }
    }

    private func give(_ rig: Rig, _ nonce: String, signature: Data?) async throws -> NodeWire.Reply {
        let got = Locked<NodeWire.Reply?>(nil)
        var args: [String: NodeWire.Value] = ["nonce": .string(nonce)]
        if let signature { args["signature"] = .string(WebTokens.base64url(signature)) }
        let (requests, queue) = (rig.requests, rig.queue)
        let request = NodeWire.Request(id: UUID().uuidString, kind: "approval.give", args: args)
        queue.async { requests.approvalGive(request) { got.value = $0 } }
        _ = await eventually(timeout: 60) { got.value != nil }
        return try #require(got.value)
    }

    /// Whether `said` has been set (the act has been answered either way).
    private func answered(_ said: Locked<NodeWire.Failure??>) async -> Bool { await eventually(timeout: 60) { said.value != nil } }

    // MARK: Tiers

    @Test func aTierAActPassesAndAReadPassesWithNothingAskedOrHeld() async throws {
        let rig = try rig()
        let tell = NodeWire.Request(id: "t", kind: "tell", args: ["text": .string("hello")], action: UUID().uuidString.lowercased())
        let said = act(rig, tell)
        let did1 = await answered(said)
        #expect(did1 && said.value == .some(nil), "a word to a lead needs no fingerprint")
        let read = act(rig, NodeWire.Request(id: "s", kind: "status"))
        let did2 = await answered(read)
        #expect(did2 && read.value == .some(nil))
        let none = try await pending(rig)
        #expect(rig.person.asked.isEmpty && none.isEmpty)
    }

    @Test func everyKindTheUserChangesIsInExactlyOneTierAndAnUnknownKindIsSigned() {
        let changing = KindSpec.all.filter { $0.sender == .user && $0.changesState }.map(\.name)
        #expect(!changing.isEmpty)
        for kind in changing {
            #expect(ApprovalTiers.free.contains(kind) != ApprovalTiers.signed.contains(kind), "\(kind) must be in exactly one of the two tiers")
        }
        #expect(ApprovalTiers.free.isDisjoint(with: ApprovalTiers.signed))
        #expect(ApprovalTiers.free.union(ApprovalTiers.signed).isSubset(of: Set(KindSpec.all.map(\.name))), "a tier names a kind that no longer exists")
        #expect(ApprovalTiers.tier("a.kind.not.yet.invented") == .signed)
        // What installs or runs new code, loosens a rule, accepts a changed config or hooks, moves a base, or pushes needs the fingerprint.
        for kind in ["hooks.install", "plugin.add", "config.accept", "base.accept", "push", "build.switch", "update", "set", "lead", "window.pair"] {
            #expect(ApprovalTiers.tier(kind) == .signed, "\(kind)")
        }
        for kind in ["tell", "answer", "session.reply", "stop", "hold"] { #expect(ApprovalTiers.tier(kind) == .free, "\(kind)") }
    }

    // MARK: The signed approval

    @Test func whereAKeysStoreIsAttestedTheEnclavesPresenceIsTheOneFingerprint() async throws {
        let rig = try rig()
        // Nothing attests a key's store yet, so this node believes the claim only when told to (a later attestation sets it).
        rig.queue.sync { rig.requests.enclaveAttested = true }
        let said = act(rig, setRequest())
        let list = try await { () async throws -> [ApprovalDescription] in
            _ = await eventuallyAsync(timeout: 60) { ((try? await pending(rig)) ?? []).count == 1 }
            return try await pending(rig)
        }()
        let description = try #require(list.first)
        #expect(said.value == nil, "nothing is done before the owner answers")
        #expect(description.items.count == 1 && description.items[0].kind == "set" && description.items[0].card.contains("lead_mail"))
        #expect(description.items[0].params == ApprovalSignature.paramsDigest(setRequest().args), "the digest of the arguments the node will run with")
        #expect(description.node == NodeIds.node && description.expires > Int(rig.now.value.timeIntervalSince1970 * 1000))
        // The sheet's first line is the Enclave dialog's first line: one value builds both.
        #expect(description.reasonLines.first == description.headline && description.headline.hasPrefix("Approve: "))

        let signature = try #require(try? rig.enclave.sign(ApprovalSignature.message(description), reasonLines: description.reasonLines).get())
        let reply = try await give(rig, description.nonce, signature: signature)
        #expect(reply.ok && reply.result?["presence"]?.string == "secure-enclave", "\(reply)")
        let did3 = await answered(said)
        #expect(did3 && said.value == .some(nil), "the act goes on")
        #expect(rig.person.asked.isEmpty, "the Enclave's presence for that digest is the one fingerprint: the node asks nothing more")
        #expect(rig.enclave.asked.count == 1 && rig.enclave.asked[0].first == description.headline)
        // Taken once: the same signature again finds nothing waiting.
        let got4 = try await give(rig, description.nonce, signature: signature)
        #expect(got4.ok == false)
        let got5 = try await pending(rig)
        #expect(got5.isEmpty)
    }

    @Test func aSelfDeclaredEnclaveKeyDoesNotDropTheNodesOwnTouchIDAndNoDialogStatesItAsFact() async throws {
        // I1: a key claiming `secure-enclave` is only a claim: the signature is checked, and the node's own Touch ID follows, by default.
        let rig = try rig()
        let said = act(rig, setRequest())
        _ = await eventuallyAsync(timeout: 60) { ((try? await pending(rig)) ?? []).count == 1 }
        let description = try #require(try await pending(rig).first)
        let signature = try #require(try? rig.enclave.sign(ApprovalSignature.message(description), reasonLines: description.reasonLines).get())
        let reply = try await give(rig, description.nonce, signature: signature)
        #expect(reply.ok && reply.result?["presence"]?.string == "node", "\(reply)")
        let did = await answered(said)
        #expect(did && said.value == .some(nil))
        #expect(rig.person.asked.count == 1, "the node's own dialog is still asked: \(rig.person.asked)")
        // And the pairing dialog's words never say the key IS in the Enclave.
        let proofKey = try #require(try rig.proof.make()), approvalKey = try #require(try rig.enclave.publicKey())
        let pair = NodeWire.Request(id: "w", kind: "window.pair", args: ["publicKey": .string(WebTokens.base64url(proofKey)), "store": .string("secure-enclave"),
                                                                       "approvalKey": .string(WebTokens.base64url(approvalKey))], action: UUID().uuidString.lowercased())
        let made = rig.queue.sync { rig.requests.approvalCard(pair) }
        guard case .success(let card) = made else { Issue.record("no card: \(made)"); return }
        #expect(!card.contains("in the Secure Enclave") && card.contains("says") && card.contains("also asks Touch ID here"), "\(card)")
    }

    @Test func aDeclineStartsTheQuietTimeAndAnApprovalThatRanOutDoesToo() async throws {
        // I3: after a decline, the next sheet for the key waits; so after one nobody answered.
        let rig = try rig()
        let first = act(rig, setRequest())
        _ = await eventuallyAsync(timeout: 60) { ((try? await pending(rig)) ?? []).count == 1 }
        let one = try #require(try await pending(rig).first)
        let declined = try await give(rig, one.nonce, signature: nil)
        #expect(declined.ok)
        let did = await answered(first)
        #expect(did && first.value??.message.contains("declined in the window") == true)
        let again = act(rig, setRequest("on"))
        let did2 = await answered(again)
        let none = try await pending(rig)
        #expect(did2 && again.value??.message.contains("came to nothing") == true && none.isEmpty, "no new sheet is held while the key is quiet: \(String(describing: again.value))")
        // An approval nobody answered: it runs out, and the key is quiet again (after the first quiet time has gone by).
        rig.now.value = rig.now.value.addingTimeInterval(WindowCooldown.first + 1)
        let third = act(rig, setRequest("off"))
        _ = await eventuallyAsync(timeout: 60) { ((try? await pending(rig)) ?? []).count == 1 }
        rig.now.value = rig.now.value.addingTimeInterval(Double(ApprovalDescription.life) / 1000 + 1)
        let (requests, queue) = (rig.requests, rig.queue)
        queue.sync { requests.windowApprovalsSweep() }
        let did3 = await answered(third)
        #expect(did3 && third.value??.message.contains("no approval came in") == true)
        let fourth = act(rig, setRequest("on"))
        let did4 = await answered(fourth)
        #expect(did4 && fourth.value??.message.contains("came to nothing") == true, "a sheet nobody answered silences the key too")
    }

    @Test func aDeclineDropsTheKeysOtherHeldApprovalsSoNoSheetFollowsAtOnce() async throws {
        let rig = try rig()
        let first = act(rig, setRequest("off"))
        let second = act(rig, setRequest("on"))
        _ = await eventuallyAsync(timeout: 60) { ((try? await pending(rig)) ?? []).count == 2 }
        let one = try #require(try await pending(rig).first)
        _ = try await give(rig, one.nonce, signature: nil)
        let did1 = await answered(first)
        let did2 = await answered(second)
        #expect(did1 && did2)
        let held = try await pending(rig)
        #expect(held.isEmpty, "the queued approval is gone with the declined one: \(held.count) left")
        #expect(first.value??.message.contains("declined") == true || second.value??.message.contains("declined") == true)
        #expect(first.value??.message.contains("dropped") == true || second.value??.message.contains("dropped") == true)
    }

    @Test func aDeclinedNodeTouchIDDropsTheKeysQueuedApprovalsSoNoSecondFingerprintIsAsked() async throws {
        // The blind check of round 2: the node's own dialog declined (the usual path while no key's store is attested) is a no like the sheet's.
        let person = ApprovalVoiceTests.Person(.declined("cancelled at the Mac"))
        let rig = try rig(store: "keychain", withApprovalKey: false, person: person)
        let first = act(rig, setRequest("off"))
        let second = act(rig, setRequest("on"))
        _ = await eventuallyAsync(timeout: 60) { ((try? await pending(rig)) ?? []).count == 2 }
        let held = try await pending(rig)
        let one = try #require(held.first)
        let reply = try await give(rig, one.nonce, signature: try rig.proof.sign(ApprovalSignature.message(one)))
        #expect(reply.ok, "\(reply)")
        let did1 = await answered(first)
        let did2 = await answered(second)
        #expect(did1 && did2)
        let declined = [first.value??.message, second.value??.message].compactMap { $0 }
        #expect(declined.contains { $0.contains("declined at the Mac") } && declined.contains { $0.contains("dropped") }, "\(declined)")
        let left = try await pending(rig)
        #expect(left.isEmpty && person.asked.count == 1, "nothing is left to sheet and no second dialog was shown: \(left.count) held")
    }

    @Test func aSheetThatRanOutDropsTheKeysLaterQueuedApprovalsToo() async throws {
        let rig = try rig()
        let first = act(rig, setRequest("off"))
        _ = await eventuallyAsync(timeout: 60) { ((try? await pending(rig)) ?? []).count == 1 }
        // The second is asked 10 s later, so it would outlive the first.
        rig.now.value = rig.now.value.addingTimeInterval(10)
        let second = act(rig, setRequest("on"))
        _ = await eventuallyAsync(timeout: 60) { ((try? await pending(rig)) ?? []).count == 2 }
        rig.now.value = rig.now.value.addingTimeInterval(Double(ApprovalDescription.life) / 1000 - 5)
        let (requests, queue) = (rig.requests, rig.queue)
        queue.sync { requests.windowApprovalsSweep() }
        let did1 = await answered(first)
        let did2 = await answered(second)
        #expect(did1 && first.value??.message.contains("no approval came in") == true, "\(String(describing: first.value))")
        #expect(did2 && second.value??.message.contains("dropped") == true, "\(String(describing: second.value))")
        let left = try await pending(rig)
        #expect(left.isEmpty, "the later one isn't sheeted at once: \(left.count) held")
    }

    @Test func aSignedGiveWhileTheKeyIsQuietIsRefusedAndEndsTheAct() async throws {
        let rig = try rig()
        let said = act(rig, setRequest())
        _ = await eventuallyAsync(timeout: 60) { ((try? await pending(rig)) ?? []).count == 1 }
        let description = try #require(try await pending(rig).first)
        // A race's leftover: the key went quiet while this one was held.
        let (requests, key, now) = (rig.requests, rig.keyID, rig.now)
        rig.queue.sync { requests.windowCooldown.cameToNothing(key, now: now.value) }
        let signature = try #require(try? rig.enclave.sign(ApprovalSignature.message(description), reasonLines: ["x"]).get())
        let reply = try await give(rig, description.nonce, signature: signature)
        #expect(!reply.ok && reply.error?.message.contains("came to nothing") == true, "\(reply)")
        let did = await answered(said)
        #expect(did && said.value??.message.contains("came to nothing") == true, "\(String(describing: said.value))")
        #expect(rig.person.asked.isEmpty, "no dialog of the node's for an act that can't go on")
    }

    @Test func aDecisivePartTooLongToShowWholeOrAStrayArgumentIsRefusedNotCut() async throws {
        // I4: the window's description goes through the Touch ID card's gate: nothing is cut that the node will act on.
        let rig = try rig()
        let long = String(repeating: "A", count: 300) + " NODE_OPTIONS=--require /x"
        let big = NodeWire.Request(id: "1", kind: "set", args: ["key": .string("lead_mail"), "value": .string(long)], action: UUID().uuidString.lowercased())
        let stray = NodeWire.Request(id: "2", kind: "set", args: ["key": .string("lead_mail"), "value": .string("off"), "extra": .string("x")], action: UUID().uuidString.lowercased())
        for request in [big, stray] {
            let said = act(rig, request)
            let did = await answered(said)
            let none = try await pending(rig)
            #expect(did && said.value??.message.contains("nothing was asked") == true && none.isEmpty, "\(request.kind): \(String(describing: said.value))")
        }
        // Only the context may be cut: the decisive text of a described act is whole.
        let ok = rig.queue.sync { () -> ApprovalDescription? in
            if case .success(let made) = rig.requests.windowDescribe(setRequest(), nonce: "n", expires: 1) { return made }
            return nil
        }
        #expect(ok?.summarised == false)
    }

    @Test func approvalPendingNamesTheKeyEachDescriptionWasAskedBy() async throws {
        // N2: the app shows only the sheets its own key's page asked.
        let rig = try rig()
        _ = act(rig, setRequest())
        _ = await eventuallyAsync(timeout: 60) { ((try? await pending(rig)) ?? []).count == 1 }
        let got = Locked<NodeWire.Reply?>(nil)
        let (requests, queue) = (rig.requests, rig.queue)
        queue.async { requests.approvalPending(NodeWire.Request(id: "p", kind: "approval.pending")) { got.value = $0 } }
        _ = await eventually(timeout: 60) { got.value != nil }
        let owners = try #require(got.value?.result?["owners"]?.object)
        #expect(owners.values.compactMap(\.string) == [rig.keyID])
    }

    @Test func withNoEnclaveKeyTheNodesOwnTouchIDFollowsWhateverTheWindowSigned() async throws {
        let rig = try rig(store: "keychain", withApprovalKey: false)
        let said = act(rig, setRequest())
        _ = await eventuallyAsync(timeout: 60) { ((try? await pending(rig)) ?? []).count == 1 }
        let listed6 = try await pending(rig)
        let description = try #require(listed6.first)
        // The window's own key signs (no presence in it): verified, then the node's own dialog.
        let signature = try rig.proof.sign(ApprovalSignature.message(description))
        let reply = try await give(rig, description.nonce, signature: signature)
        #expect(reply.ok && reply.result?["presence"]?.string == "node", "\(reply)")
        let did7 = await answered(said)
        #expect(did7 && said.value == .some(nil))
        #expect(rig.person.asked.count == 1 && rig.person.asked[0].contains("lead_mail"), "\(rig.person.asked)")
    }

    @Test func aDeclinedOwnTouchIDStopsTheActAndSilencesThatWindowForAWhile() async throws {
        let person = ApprovalVoiceTests.Person(.declined("cancelled at the Mac"))
        let rig = try rig(store: "keychain", withApprovalKey: false, person: person)
        let said = act(rig, setRequest())
        _ = await eventuallyAsync(timeout: 60) { ((try? await pending(rig)) ?? []).count == 1 }
        let listed8 = try await pending(rig)
        let description = try #require(listed8.first)
        _ = try await give(rig, description.nonce, signature: try rig.proof.sign(ApprovalSignature.message(description)))
        let did9 = await answered(said)
        #expect(did9)
        #expect(said.value??.code == NodeWire.Code.voice.rawValue && said.value??.message.contains("declined at the Mac") == true)
        // The next dialog for this key waits: asked again at once, the refusal says how long and no dialog is shown.
        let again = act(rig, setRequest())
        let did11 = await answered(again)
        #expect(did11 && again.value??.message.contains("came to nothing") == true, "\(String(describing: again.value))")
        let held = try await pending(rig)
        #expect(held.isEmpty && person.asked.count == 1, "no sheet is held and no second dialog is shown while the key is quiet")
    }

    @Test func aSignatureWithoutTheWindowsKeyOrOverAnotherDescriptionIsRefusedAndNothingGoes() async throws {
        let rig = try rig()
        // The window's key over a description that differs by anything: another node, parameters, text, nonce, time. Each on an act of
        // its own, held alone (five wrong signatures drop an approval, and a decline drops the key's other held ones), declined after,
        // so nothing is left held.
        let mutations: [(inout ApprovalDescription) -> Void] = [
            { $0.node = "elsewhere" },
            { $0.items[0].params = String(repeating: "0", count: 64) },
            { $0.items[0].card = "something else entirely" },
            { $0.items[0].loosens = []; $0.items[0].agentText = ["go"] },
            { $0.expires += 60_000 },
            { $0.nonce = "another" },
        ]
        for mutate in mutations {
            let extra = act(rig, setRequest())
            _ = await eventuallyAsync(timeout: 60) { ((try? await pending(rig)) ?? []).count == 1 }
            let fresh = try #require(try await pending(rig).first)
            var variant = fresh
            mutate(&variant)
            let signature = try #require(try? rig.enclave.sign(ApprovalSignature.message(variant), reasonLines: ["x"]).get())
            let reply = try await give(rig, fresh.nonce, signature: signature)
            #expect(!reply.ok, "\(variant)")
            let declined = try await give(rig, fresh.nonce, signature: nil)
            #expect(declined.ok)
            let ended = await answered(extra)
            #expect(ended && extra.value??.message.hasPrefix("declined in the window") == true)
            // A decline starts the key's quiet time (its own test is above): forgotten here so the next variant gets its sheet.
            rig.queue.sync { rig.requests.windowCooldown.approved(rig.keyID) }
        }
        let said = act(rig, setRequest())
        _ = await eventuallyAsync(timeout: 60) { ((try? await pending(rig)) ?? []).count == 1 }
        let description = try #require(try await pending(rig).first)
        let stranger = MemoryEnclaveSigner()
        // A process without the device key: its own key over the right description.
        let forged = try #require(try? stranger.sign(ApprovalSignature.message(description), reasonLines: ["x"]).get())
        let refused = try await give(rig, description.nonce, signature: forged)
        #expect(!refused.ok && refused.error?.message.contains("isn't this window's") == true, "\(refused)")
        // The window's own key over another node's copy of it: refused too, and still below the limit.
        var elsewhere = description
        elsewhere.node = "elsewhere"
        let wrongNode = try #require(try? rig.enclave.sign(ApprovalSignature.message(elsewhere), reasonLines: ["x"]).get())
        let refused2 = try await give(rig, description.nonce, signature: wrongNode)
        #expect(!refused2.ok)
        #expect(said.value == nil, "none of them let the act go")
        // Garbled and short signatures too.
        let shortGot = try await give(rig, description.nonce, signature: Data(repeating: 1, count: 10))
        #expect(shortGot.ok == false)
        // The right one still works: wrong attempts below the limit don't burn it.
        let right = try #require(try? rig.enclave.sign(ApprovalSignature.message(description), reasonLines: ["x"]).get())
        let got13 = try await give(rig, description.nonce, signature: right)
        #expect(got13.ok == true)
        let did14 = await answered(said)
        #expect(did14 && said.value == .some(nil))
    }

    @Test func tooManyWrongSignaturesDropTheApproval() async throws {
        let rig = try rig()
        let said = act(rig, setRequest())
        _ = await eventuallyAsync(timeout: 60) { ((try? await pending(rig)) ?? []).count == 1 }
        let listed15 = try await pending(rig)
        let description = try #require(listed15.first)
        let stranger = MemoryEnclaveSigner()
        let wrong = try #require(try? stranger.sign(ApprovalSignature.message(description), reasonLines: ["x"]).get())
        for _ in 0..<WindowApprovals.wrongAtMost { _ = try await give(rig, description.nonce, signature: wrong) }
        let did16 = await answered(said)
        #expect(did16 && said.value??.message.contains("too many wrong signatures") == true)
        let got17 = try await pending(rig)
        #expect(got17.isEmpty)
    }

    @Test func aDeclineAndARunOutBothEndTheActWithTheirWords() async throws {
        let rig = try rig()
        let declined = act(rig, setRequest())
        _ = await eventuallyAsync(timeout: 60) { ((try? await pending(rig)) ?? []).count == 1 }
        let listed18 = try await pending(rig)
        let first = try #require(listed18.first)
        let got19 = try await give(rig, first.nonce, signature: nil)
        #expect(got19.ok)
        let did20 = await answered(declined)
        #expect(did20 && declined.value??.message.hasPrefix("declined in the window") == true)
        rig.queue.sync { rig.requests.windowCooldown.approved(rig.keyID) }

        let late = act(rig, setRequest("on"))
        _ = await eventuallyAsync(timeout: 60) { ((try? await pending(rig)) ?? []).count == 1 }
        let listed21 = try await pending(rig)
        let second = try #require(listed21.first)
        rig.now.value = rig.now.value.addingTimeInterval(Double(ApprovalDescription.life) / 1000 + 1)
        let (requests, queue) = (rig.requests, rig.queue)
        queue.sync { requests.windowApprovalsSweep() }
        let did22 = await answered(late)
        #expect(did22 && late.value??.message.contains("no approval came") == true)
        // A signature for it now finds nothing waiting.
        let signature = try #require(try? rig.enclave.sign(ApprovalSignature.message(second), reasonLines: ["x"]).get())
        let got23 = try await give(rig, second.nonce, signature: signature)
        #expect(got23.ok == false)
    }

    @Test func aPageThatAsksAgainAndAgainFillsOnlyItsOwnShare() async throws {
        let rig = try rig()
        for _ in 0..<WindowApprovals.perKey { _ = act(rig, setRequest()) }
        _ = await eventuallyAsync(timeout: 60) { ((try? await pending(rig)) ?? []).count == WindowApprovals.perKey }
        let over = act(rig, setRequest())
        let did24 = await answered(over)
        #expect(did24 && over.value??.message.contains("too many approvals") == true)
    }

    @Test func aKeyThatIsNoLongerKeptCantApprove() async throws {
        let rig = try rig()
        let said = act(rig, setRequest())
        _ = await eventuallyAsync(timeout: 60) { ((try? await pending(rig)) ?? []).count == 1 }
        let listed25 = try await pending(rig)
        let description = try #require(listed25.first)
        let signature = try #require(try? rig.enclave.sign(ApprovalSignature.message(description), reasonLines: ["x"]).get())
        // Another key id than the one kept (a revoked window's act arriving late): the record is gone.
        let (requests, queue) = (rig.requests, rig.queue)
        let held = queue.sync { requests.windowApprovals.take(description.nonce) }
        var moved = try #require(held)
        moved.key = String(repeating: "0", count: 64)
        #expect(requests.windowApprovals.add(moved))
        let reply = try await give(rig, description.nonce, signature: signature)
        let did = await answered(said)
        #expect(!reply.ok && did && said.value??.message.contains("no longer kept") == true)
    }

    // MARK: The window's one dialog at a time and its cooldown

    @Test func theCooldownIsPerKeyStartsAtThirtySecondsDoublesToItsCapAndAnApprovalClearsIt() {
        let cooldown = WindowCooldown()
        let start = Date(timeIntervalSince1970: 1_000_000)
        #expect(cooldown.remaining("a", now: start) == nil)
        cooldown.cameToNothing("a", now: start)
        #expect(cooldown.remaining("a", now: start) == WindowCooldown.first)
        #expect(cooldown.remaining("b", now: start) == nil, "one key's refusals never silence another's")
        #expect(cooldown.remaining("a", now: start.addingTimeInterval(WindowCooldown.first)) == nil)
        var wait = WindowCooldown.first
        var clock = start
        for _ in 0..<8 {
            clock = clock.addingTimeInterval(wait)
            cooldown.cameToNothing("a", now: clock)
            wait = min(wait * 2, WindowCooldown.cap)
            #expect(cooldown.remaining("a", now: clock) == wait)
        }
        #expect(wait == WindowCooldown.cap)
        cooldown.approved("a")
        #expect(cooldown.remaining("a", now: clock) == nil)
    }

    @Test func aSecondDialogWhileOneIsUpIsRefusedNotQueued() async throws {
        let slow = ApprovalRequestsTests.SlowPerson()
        let rig = try rig(store: "keychain", withApprovalKey: false, person: slow)
        let (requests, key, queue) = (rig.requests, rig.keyID, rig.queue)
        let first = Locked<NodeWire.Failure??>(nil)
        queue.async { requests.windowTouch(self.setRequest(), key: key) { first.value = .some($0) } }
        let asked = await offPool { patiently(slow.asking, 60) }
        #expect(asked == .success)
        let second = Locked<NodeWire.Failure??>(nil)
        queue.async { requests.windowTouch(self.setRequest("on"), key: key) { second.value = .some($0) } }
        let did26 = await answered(second)
        #expect(did26 && second.value??.message == Requests.approvalBusy)
        slow.release.signal()
        let did27 = await answered(first)
        #expect(did27 && first.value == .some(nil))
    }

    // MARK: The pairing's refusals before any dialog

    @Test func aPairingThatCantBeKeptIsRefusedBeforeAnyDialog() async throws {
        let rig = try rig()
        let key = WebTokens.base64url(try rig.proof.make())
        func refusal(_ args: [String: NodeWire.Value]) -> NodeWire.Reply? {
            let (requests, queue) = (rig.requests, rig.queue)
            return queue.sync { requests.windowPairRefusal(NodeWire.Request(id: "w", kind: "window.pair", args: args, action: UUID().uuidString.lowercased())) }
        }
        #expect(refusal(["publicKey": .string("nonsense"), "store": .string("keychain")])?.error?.code == NodeWire.Code.badArgs.rawValue)
        #expect(refusal(["publicKey": .string(key), "store": .string("floppy")])?.error?.code == NodeWire.Code.badArgs.rawValue)
        #expect(refusal(["publicKey": .string(key), "store": .string("keychain"), "approvalKey": .string(key)])?.error?.code == NodeWire.Code.badArgs.rawValue,
                "an approval key belongs to the Enclave's store")
        #expect(refusal(["publicKey": .string(key), "store": .string("secure-enclave"), "approvalKey": .string("short")])?.error?.code == NodeWire.Code.badArgs.rawValue)
        // A well-formed one on a node with no page to keep it on: refused in words, no dialog.
        #expect(refusal(["publicKey": .string(key), "store": .string("keychain")])?.error?.code == NodeWire.Code.refused.rawValue)
        #expect(rig.person.asked.isEmpty)
    }
}

/// Who may pair the window (the review's I1) and who may answer for the node (I5).
struct WindowIdentityTests {
    private let scratch = Scratch()

    private static let pin = Data(repeating: 0xab, count: 20)

    /// A voice whose `runs` says yes only for `runsPin` (the window app's code), with the owner's pin `pin`.
    private func voice(pin: Data?, runsPin: Data?) -> ApprovalVoice {
        ApprovalVoice(authenticator: ApprovalVoiceTests.Person(.approved), commandLine: ApprovalVoiceTests.commandLine, coalition: ApprovalVoiceTests.nodeCoalition,
                      runs: { _, hash in hash == runsPin }, hardened: { _ in true }, windowPin: { pin })
    }

    @Test func aHardenedProgramThatIsNotThePinnedAppIsRefusedWindowPairBeforeAnyDialogAndThePinnedAppPassesTheOtherLines() {
        let facts = ApprovalVoiceTests.facts(coalition: ApprovalVoiceTests.terminalCoalition)
        let token = ApprovalVoiceTests.token(900)
        func refusal(_ voice: ApprovalVoice, _ facts: PeerFacts) -> String? {
            voice.callerRefusal(kind: "window.pair", peer: token, facts: facts, live: ApprovalVoiceTests.live, uid: ApprovalVoiceTests.uid, window: true)
        }
        // No window app named: nothing can pair, and the refusal names the command.
        let none = refusal(voice(pin: nil, runsPin: Self.pin), facts)
        #expect(none?.contains("no window app is named") == true && none?.contains("vibeswitcher set window_app") == true, "\(String(describing: none))")
        // A hardened, ad hoc program the pin doesn't name (any session's own build): refused, with the command to run for a rebuilt app.
        let stranger = refusal(voice(pin: Self.pin, runsPin: Data(repeating: 1, count: 20)), facts)
        #expect(stranger?.contains("isn't the window app this node was told of") == true && stranger?.contains("set window_app") == true, "\(String(describing: stranger))")
        // The pinned app goes on to every other line: hardened, ancestry, terminal, coalition, marker.
        let app = voice(pin: Self.pin, runsPin: Self.pin)
        #expect(refusal(app, facts) == nil)
        var inNode = facts
        inNode.coalition = ApprovalVoiceTests.nodeCoalition
        #expect(refusal(app, inNode) != nil, "the pin doesn't excuse a process in the node's own coalition")
    }

    // MARK: window.pair through the server's whole judgment (build 13: the dialog's own caller check held the window to the command line)

    private static let windowPID: pid_t = 9_000_777
    private static let own = Data(repeating: 0x5e, count: 20)

    /// The node's handlers on the Mac's rule: a fake person, a page to keep a window's key on (`web_pairing` lasting), a record
    /// pinning one build (this server's own, its command line `ApprovalVoiceTests.commandLine`), the window app's pin `pin`, and
    /// the peer `windowPID` running `peerRuns` and no other code.
    private func node(pin: Data?, peerRuns: Data) throws -> (requests: Requests, person: ApprovalVoiceTests.Person) {
        let name = UUID().uuidString.prefix(6)
        let queue = DispatchQueue(label: "identity-\(name)")
        let link = HostLink(dialer: NoHostHere(), root: scratch.url("link-\(name)"), queue: queue)
        let requests = Requests(link: link, sessions: nil, rule: VoiceRule(mode: .approval, scopes: [], uid: getuid(), says: VoiceRule.approvalSays),
                                root: scratch.url("node-\(name)"), hostSocket: "/nonexistent/host.sock", commit: "abc123", hostPID: 1)
        let access = pageGate(MemoryVaultV2(), root: scratch.url("web-\(name)"))
        let acting = try #require(access.acting)
        _ = try acting.setPairing(mode: "lasting")
        let person = ApprovalVoiceTests.Person(.approved)
        let record = NodePins(uid: getuid(), builds: [.init(commit: String(repeating: "a", count: 40), host: Data(repeating: 2, count: 20), server: Self.own,
                                                            cli: ApprovalVoiceTests.commandLine)])
        queue.sync {
            requests.web = access
            requests.actingPages = acting
            requests.approvalLinkWelcomed = { true }
            requests.approval = ApprovalVoice(authenticator: person, commandLine: ApprovalVoiceTests.commandLine, coalition: ApprovalVoiceTests.nodeCoalition,
                                              runs: { token, code in token.pid == Self.windowPID && code == peerRuns }, hardened: { _ in true },
                                              pins: { .success(record) }, own: Self.own, windowPin: { pin })
        }
        return (requests, person)
    }

    /// The window app's facts: the server's user, from the Dock (no terminal), outside the node's coalition, no session's variable.
    private static let windowFacts = ApprovalVoiceTests.facts(pid: windowPID, uid: getuid(), ancestry: [windowPID, 800], terminal: .none,
                                                              coalition: ApprovalVoiceTests.terminalCoalition)

    /// `request` through the server's whole judgment (`approvalJudgment`: its checks, then the dialog): `done`'s answer (nil: approved).
    private func judged(_ requests: Requests, _ request: NodeWire.Request) async throws -> NodeWire.Reply? {
        let result = Locked<(Bool, NodeWire.Reply?)>((false, nil))
        let token = ApprovalVoiceTests.token(Self.windowPID)
        requests.queue.async { requests.approvalJudgment(request, from: Self.windowFacts, token: token) { result.value = (true, $0) } }
        let did = await eventually(timeout: 60) { result.value.0 }
        try #require(did, "no answer")
        return result.value.1
    }

    private func pairRequest() throws -> NodeWire.Request {
        let key = WebTokens.base64url(try MemoryWindowKeyStore().make())
        return NodeWire.Request(id: UUID().uuidString, kind: "window.pair", args: ["publicKey": .string(key), "store": .string("keychain")],
                                action: UUID().uuidString.lowercased())
    }

    @Test func windowPairFromThePinnedAppNotTheCommandLineReachesTheDialogAndIsApprovedThere() async throws {
        let (requests, person) = try node(pin: Self.pin, peerRuns: Self.pin)
        let reply = try await judged(requests, try pairRequest())
        #expect(reply == nil, "refused before the dialog: \(String(describing: reply?.error?.message))")
        #expect(person.asked.count == 1, "the one dialog is asked: \(person.asked)")
    }

    @Test func windowPairFromAProgramThatIsNotThePinnedAppOrWithNoPinIsRefusedBeforeTheDialog() async throws {
        // A hardened program the pin doesn't name: refused, nothing asked.
        let (stranger, asked1) = try node(pin: Self.pin, peerRuns: Data(repeating: 1, count: 20))
        let one = try await judged(stranger, try pairRequest())
        #expect(one?.error?.message.contains("isn't the window app this node was told of") == true, "\(String(describing: one))")
        // The command line itself is not the window app either.
        let (cli, asked2) = try node(pin: Self.pin, peerRuns: ApprovalVoiceTests.commandLine)
        let two = try await judged(cli, try pairRequest())
        #expect(two?.error?.message.contains("isn't the window app this node was told of") == true, "\(String(describing: two))")
        // No pin set: nothing pairs.
        let (unpinned, asked3) = try node(pin: nil, peerRuns: Self.pin)
        let three = try await judged(unpinned, try pairRequest())
        #expect(three?.error?.message.contains("no window app is named") == true, "\(String(describing: three))")
        #expect(asked1.asked.isEmpty && asked2.asked.isEmpty && asked3.asked.isEmpty)
    }

    @Test func thePinnedWindowAppIsNotTheCommandLineForAnyOtherKind() async throws {
        let (requests, person) = try node(pin: Self.pin, peerRuns: Self.pin)
        let set = NodeWire.Request(id: "s", kind: "set", args: ["key": .string("lead_mail"), "value": .string("off")], action: UUID().uuidString.lowercased())
        let reply = try await judged(requests, set)
        #expect(reply?.error?.message.contains(ApprovalVoice.notTheCommandLine) == true, "\(String(describing: reply))")
        for kind in ["approve", "update", "build.switch", "config.accept", "hooks.install", "journal.ack", "lead", "push", "stop"] {
            let other = NodeWire.Request(id: kind, kind: kind, args: [:], action: UUID().uuidString.lowercased())
            let refused = try await judged(requests, other)
            #expect(refused?.error != nil, "\(kind) from the window app was taken")
        }
        #expect(person.asked.isEmpty, "nothing but window.pair asks for the window app: \(person.asked)")
        #expect(person.asked.isEmpty)
    }

    @Test func theOwnersPinIsKeptInTheVaultOnlyAsFortyLowerCaseHexAndRemovedByEmpty() throws {
        let vault = MemoryVaultV2()
        let client = vault.client
        #expect(try client.pageActs().windowApp == nil)
        for bad in ["abc", String(repeating: "A", count: 40), String(repeating: "g", count: 40), String(repeating: "a", count: 41)] {
            #expect(throws: LeadVaultV2Client.Refused.self) { try client.setWindowApp(cdhash: bad) }
        }
        let hash = String(repeating: "ab", count: 20)
        #expect(try client.setWindowApp(cdhash: hash).windowApp == hash)
        let pages = ActingPages(vault: client)
        pages.refreshLater()
        pages.settled()
        #expect(pages.windowApp == hash)
        #expect(try pages.setWindowApp(cdhash: "").windowApp == nil && pages.windowApp == nil)
    }

    @Test(.enabled(if: Platform.CodeIdentity.isAvailable, "the Mac's code identity: a running cdhash and audit tokens"))
    func theAppTellsTheNodeByTheRecordsServerCdhashesAndNotByAFile() throws {
        let own = try #require(Platform.CodeIdentity.ownCdhash(), "this test needs a Mac")
        // A real audit token of this very process (the kernel's, read across a socket pair: `runs` checks the pid's version too).
        var pair: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, Platform.Sockets.stream, 0, &pair) == 0)
        defer { pair.forEach { Sys.close($0) } }
        let token = try #require(Platform.Sockets.peerToken(pair[0]))
        func build(_ server: Data) -> NodePins.Build { .init(commit: String(repeating: "a", count: 40), host: Data(repeating: 2, count: 20), server: server, cli: Data(repeating: 3, count: 20)) }
        // A record that can't be used: said, nothing trusted.
        let unusable = NodePeerRule.pinned(by: { .failure(.init("the record is gone")) })
        #expect(unusable.peer(token)?.contains("the record is gone") == true)
        // A record that names no server this process runs: it isn't the node.
        let other = NodePeerRule.pinned(by: { .success(NodePins(uid: getuid(), builds: [build(Data(repeating: 9, count: 20))])) })
        #expect(other.peer(token)?.contains("isn't a server of any build") == true)
        // One that names this process's own code gets past that line; this test process isn't hardened, so the next line refuses it.
        let named = NodePeerRule.pinned(by: { .success(NodePins(uid: getuid(), builds: [build(Data(repeating: 9, count: 20)), build(own)])) })
        let why = named.peer(token)
        #expect(why == nil || why?.contains("doesn't run hardened") == true, "\(String(describing: why))")
    }

    @Test func aProgramAtTheSocketThatIsNotTheNodeGetsNothingSent() throws {
        let root = try scratch.shortFolder("peer")
        let node = try FakeNode(root: root)
        try node.start()
        defer { node.stop() }
        let refusing = NodePeerRule(peer: { _ in "not the node: a test's reason" }, serves: { _, _ in true })
        let probe = WindowNodeClient.look(socket: node.path, rule: refusing)
        #expect(probe == .down("not the node: a test's reason"))
        #expect(node.requests.isEmpty, "not a word is sent to a program that isn't the node")
        // The default rule against this test process refuses it too (no record on this Mac names it).
        guard case .down = WindowNodeClient.look(socket: node.path) else { Issue.record("the installed rule took an unsigned program for the node"); return }
        let given = WindowNodeClient.give(socket: node.path, nonce: "n", signature: Data(repeating: 1, count: 64), rule: refusing)
        guard case .failure(let why) = given else { Issue.record("a signature was given"); return }
        #expect(why.text == "not the node: a test's reason" && node.requests.isEmpty)
    }

    @Test func aPortServedByAnotherProgramThanTheNodeAtTheSocketLoadsNothing() throws {
        let root = try scratch.shortFolder("port")
        let node = try FakeNode(root: root)
        try node.start()
        defer { node.stop() }
        let squatted = NodePeerRule(peer: { _ in nil }, serves: { _, _ in false })
        #expect(WindowNodeClient.look(socket: node.path, rule: squatted) == .down(NodePeerRule.notServing))
        #expect(WindowNodeClient.servingRefusal(socket: node.path, port: 47830, rule: squatted) == NodePeerRule.notServing)
        #expect(WindowNodeClient.servingRefusal(socket: node.path, port: 47830, rule: .unchecked) == nil)
    }

    @Test func aProofIsRefusedWhileTheServerOfThePageIsNotTheNode() throws {
        let store = MemoryWindowKeyStore()
        _ = try store.make()
        let refused = WindowBridge(store: store, origin: { "127.0.0.1:47830" }, serving: { "the page's port isn't served by the node" })
        let answer = refused.answer(["op": "proof"], frameTrusted: true) as? [String: Any]
        #expect(answer?["error"] as? String == "refused: the page's port isn't served by the node" && answer?["sig"] == nil)
        let served = WindowBridge(store: store, origin: { "127.0.0.1:47830" })
        #expect((served.answer(["op": "proof"], frameTrusted: true) as? [String: Any])?["sig"] != nil)
    }

    @Test func aListenerIsFoundByItsOwnerAndPort() throws {
        guard Platform.CodeIdentity.isAvailable else { return }  // the window is the Mac's
        let made = Platform.TCP.listen(family: .ipv4, address: "127.0.0.1", port: 0, backlog: 4)
        guard case .success(let fd) = made else { Issue.record("no listener"); return }
        defer { Sys.close(fd) }
        let port = try #require(Platform.TCP.localPort(fd))
        #expect(Platform.TCP.listens(pid: getpid(), port: port))
        #expect(!Platform.TCP.listens(pid: getpid(), port: port &+ 1))
        #expect(!Platform.TCP.listens(pid: 1, port: port), "another process's table doesn't hold it")
    }
}
