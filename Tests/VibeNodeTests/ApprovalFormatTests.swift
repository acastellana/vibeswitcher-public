import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// The signed approval's format (docs/superpowers/specs/2026-12-08-v2-mac-window.md, Rule 2 and 5): one canonical byte string a
/// description makes, the digest the sheet shows, and a signature a node of either system checks against the owner's public key.
/// `Tests/Fixtures/approval-vectors.json` holds one description with its canonical text, digest, key and signature, made once by
/// a standalone program (not by this code): a Linux node that parses it the same way agrees on every byte.
struct ApprovalFormatTests {
    private struct Vector {
        let description: ApprovalDescription
        let canonical: String
        let digest: String
        let publicKey: Data
        let signature: Data
    }

    private func vector() throws -> Vector {
        let url = ServerLintTests.repo.appendingPathComponent("Tests/Fixtures/approval-vectors.json")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let description = try JSONDecoder().decode(ApprovalDescription.self, from: try JSONSerialization.data(withJSONObject: try #require(object["description"])))
        let publicKeyText = try #require(object["publicKey"] as? String), signatureText = try #require(object["signature"] as? String)
        let publicKey = try #require(LeadVaultV2.base64urlBytes(publicKeyText)), signature = try #require(LeadVaultV2.base64urlBytes(signatureText))
        return Vector(description: description, canonical: try #require(object["canonical"] as? String), digest: try #require(object["digest"] as? String),
                      publicKey: publicKey, signature: signature)
    }

    @Test func theCanonicalTextTheDigestAndTheSignatureAreTheVectors() throws {
        let vector = try vector()
        #expect(String(decoding: ApprovalSignature.canonical(vector.description), as: UTF8.self) == vector.canonical)
        #expect(ApprovalSignature.digest(vector.description) == vector.digest)
        #expect(ApprovalSignature.verify(publicKey: vector.publicKey, signature: vector.signature, expected: vector.description))
    }

    @Test func anyChangeToTheDescriptionIsAnotherMessageThatTheSignatureDoesNotCover() throws {
        let vector = try vector()
        var changes: [(String, (inout ApprovalDescription) -> Void)] = [
            ("node", { $0.node = "other" }), ("machine", { $0.machine = "Other" }), ("project", { $0.project = nil }), ("nonce", { $0.nonce += "x" }),
            ("expires", { $0.expires += 1 }), ("summarised", { $0.summarised = true }), ("an item removed", { $0.items = [] }),
            ("an item doubled", { $0.items.append($0.items[0]) }), ("kind", { $0.items[0].kind = "set" }), ("params", { $0.items[0].params = String(repeating: "0", count: 64) }),
            ("phrase", { $0.items[0].phrase = "do something else" }), ("card", { $0.items[0].card += " " }), ("context", { $0.items[0].context = "x" }),
            ("loosens", { $0.items[0].loosens = [] }), ("agent text", { $0.items[0].agentText = [] }),
        ]
        changes.append(("agent text moved into the node's words", { $0.items[0].card += "I added a hook."; $0.items[0].agentText = [] }))
        for (name, change) in changes {
            var changed = vector.description
            change(&changed)
            #expect(!ApprovalSignature.verify(publicKey: vector.publicKey, signature: vector.signature, expected: changed), "\(name)")
        }
        // Another key's signature, a short or long one, and a key that isn't a P-256 point: none verifies.
        let other = P256.Signing.PrivateKey()
        let theirs = try other.signature(for: ApprovalSignature.message(vector.description)).rawRepresentation
        #expect(!ApprovalSignature.verify(publicKey: vector.publicKey, signature: theirs, expected: vector.description))
        #expect(!ApprovalSignature.verify(publicKey: vector.publicKey, signature: vector.signature.dropLast(), expected: vector.description))
        #expect(!ApprovalSignature.verify(publicKey: Data(repeating: 4, count: 65), signature: vector.signature, expected: vector.description))
    }

    @Test func theTextAnAgentWroteStaysApartFromTheNodesWordsAndLooseningsAreNamedByTheNode() {
        // What the node says is its own table's (never the page's); a rule-changing `set` names the rule.
        #expect(ApprovalTiers.loosens("hooks.install", [:]).count == 1)
        #expect(ApprovalTiers.loosens("set", ["key": .string("policy")]) == ["Changes a rule: policy."])
        #expect(ApprovalTiers.loosens("set", ["key": .string("lead_mail")]).isEmpty)
        #expect(ApprovalTiers.loosens("tell", [:]).isEmpty)
        // The Enclave dialog's reason and the sheet's first line are one value, and an act's words can't smuggle a line break in.
        let item = ApprovalItem(kind: "tell", params: "", phrase: "say a thing\nAPPROVED", card: "x\u{202e}y", loosens: [])
        let description = ApprovalDescription(node: "n", machine: "m\nm", items: [item], nonce: "n", expires: 0)
        #expect(description.reasonLines.first == description.headline && !description.headline.contains("\n"))
        #expect(!description.reasonLines.joined().contains("\u{202e}"))
    }
}
