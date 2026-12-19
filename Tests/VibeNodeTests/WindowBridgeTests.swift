import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// What the page's script may ask the app (the bridge) and what the node then admits: the window's key proves the page at each
/// load, signed by the app for the node's own origin with the app's own nonce and clock; nothing the page says picks them.
struct WindowBridgeTests {
    private let scratch = Scratch()
    private let origin = "127.0.0.1:47830"

    private func bridge(_ store: MemoryWindowKeyStore, origin: String? = "127.0.0.1:47830", now: Date = Date(), ended: @escaping @Sendable () -> Void = {}) -> WindowBridge {
        WindowBridge(store: store, origin: { origin }, now: { now }, nonce: { WindowBridge.freshNonce() }, ended: ended)
    }

    @Test func aProofTheAppSignsIsAdmittedAsTheKeptWindowKeyAndNothingElseIs() throws {
        let vault = MemoryVaultV2()
        let clock = Locked(Date())
        let access = pageGate(vault, root: scratch.url("web-root"), now: { clock.value })
        let acting = try #require(access.acting)
        _ = try acting.set(level: "trust")
        _ = try acting.setPairing(mode: "lasting")
        let store = MemoryWindowKeyStore()
        let publicKey = try store.make()
        _ = try acting.keepLasting(publicKey: publicKey, origin: origin, window: "keychain")
        clock.value = clock.value.addingTimeInterval(LastingPairing.skew + 1)
        let live = bridge(store, now: clock.value)

        let answer = try #require(live.answer(["op": "proof"], frameTrusted: true) as? [String: Any])
        let proof: NodeWire.Value = .object(["id": .string(try #require(answer["id"] as? String)), "at": .int(try #require(answer["at"] as? Int)),
                                             "nonce": .string(try #require(answer["nonce"] as? String)), "sig": .string(try #require(answer["sig"] as? String))])
        let admission = try #require(access.admit(["lasting": proof, WebAccess.originArg: .string(origin)]))
        #expect(admission.rights == [.read, .draft, .watch, .act], "the window's own proof pairs the page")
        // The same proof again: its nonce was taken, so nothing is admitted.
        #expect(access.admit(["lasting": proof, WebAccess.originArg: .string(origin)]) == nil)
        // A key the node never kept, made by another app: refused for good.
        let stranger = MemoryWindowKeyStore(existing: true)
        let strangerAnswer = try #require(bridge(stranger, now: clock.value).answer(["op": "proof"], frameTrusted: true) as? [String: Any])
        let strangerProof: NodeWire.Value = .object(["id": .string(strangerAnswer["id"] as! String), "at": .int(strangerAnswer["at"] as! Int),
                                                     "nonce": .string(strangerAnswer["nonce"] as! String), "sig": .string(strangerAnswer["sig"] as! String)])
        #expect(access.admit(["lasting": strangerProof, WebAccess.originArg: .string(origin)])?.ended?.code == "lasting-ended")
    }

    @Test func theAppSignsOnlyForTheMainFrameOfTheNodesOriginAndItsOwnKey() throws {
        let store = MemoryWindowKeyStore(existing: true)
        let id = try #require(store.keyID)
        // Not the node's page's main frame: nothing is signed, nothing is answered.
        let outside = bridge(store).answer(["op": "proof"], frameTrusted: false) as? [String: Any]
        #expect(outside?["error"] != nil && store.signed == 0)
        // No located origin: no proof (the window is on a blank page).
        #expect((bridge(store, origin: nil).answer(["op": "proof"], frameTrusted: true) as? [String: Any])?["error"] != nil && store.signed == 0)
        // The page names another key: refused, not signed.
        #expect((bridge(store).answer(["op": "proof", "id": String(repeating: "0", count: 64)], frameTrusted: true) as? [String: Any])?["error"] != nil && store.signed == 0)
        // The page's own origin, time and nonce are never read: the proof is for the located origin, at the app's time.
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let signed = try #require(bridge(store, now: at).answer(["op": "proof", "origin": "evil.test:1", "at": 1, "nonce": "x", "id": id], frameTrusted: true) as? [String: Any])
        #expect(signed["at"] as? Int == 1_800_000_000_000 && (signed["nonce"] as? String) != "x")
        let message = LastingPairing.message(origin: origin, id: id, at: 1_800_000_000_000, nonce: try #require(signed["nonce"] as? String))
        let sigText = try #require(signed["sig"] as? String)
        let raw = try #require(LeadVaultV2.base64urlBytes(sigText))
        let key = try P256.Signing.PublicKey(x963Representation: try #require(store.publicKey()))
        #expect(key.isValidSignature(try P256.Signing.ECDSASignature(rawRepresentation: raw), for: message))
        // A page can't make or keep a key through the bridge: the window pairs itself.
        for op in ["make", "keep", "export", ""] { #expect((bridge(store).answer(["op": op], frameTrusted: true) as? [String: Any])?["error"] != nil, "\(op)") }
        #expect(store.signed == 1)
    }

    @Test func theAppForgetsAKeyTheNodeSaysItNoLongerKeeps() {
        let ended = Locked(0)
        let store = MemoryWindowKeyStore(existing: true)
        _ = bridge(store, ended: { ended.value += 1 }).answer(["op": "forget"], frameTrusted: true)
        #expect(ended.value == 1)
        _ = bridge(store, ended: { ended.value += 1 }).answer(["op": "forget"], frameTrusted: false)
        #expect(ended.value == 1, "only the node's page may say so")
    }
}
