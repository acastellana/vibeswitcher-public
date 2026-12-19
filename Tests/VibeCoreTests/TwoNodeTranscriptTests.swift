import Foundation
import Testing
@testable import VibeCore

/// The link's transcript (the two-node design, "Then both keys"): one vector both builders must give, and proofs that
/// hold only under their own role, key and bytes.
struct TwoNodeTranscriptTests {
    /// Fixed inputs. The expected bytes below were computed apart from this code (Python's `struct.pack(">I", …)`).
    static let vector = TwoNodeTranscript.Inputs(
        origin: "https://linuxhost.tail1234.ts.net:47832",
        challengeLinux: Data((0..<32).map { UInt8($0) }), challengeMac: Data((32..<64).map { UInt8($0) }),
        macSPKI: Data((0..<91).map { 0xA0 + UInt8($0 % 16) }), linuxSPKI: Data((0..<91).map { 0xB0 + UInt8($0 % 16) }),
        macStableID: "nMacStable1CNTRL", linuxStableID: "nLinStable2CNTRL")
    static let expected = "000000197669626573776974636865722d74776f2d6e6f6465732d7631000000046c696e6b0000002768747470733a2f2f6c696e7578686f73742e7461696c313233342e74732e6e65743a343738333200000020000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f00000020202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f0000005ba0a1a2a3a4a5a6a7a8a9aaabacadaeafa0a1a2a3a4a5a6a7a8a9aaabacadaeafa0a1a2a3a4a5a6a7a8a9aaabacadaeafa0a1a2a3a4a5a6a7a8a9aaabacadaeafa0a1a2a3a4a5a6a7a8a9aaabacadaeafa0a1a2a3a4a5a6a7a8a9aa0000005bb0b1b2b3b4b5b6b7b8b9babbbcbdbebfb0b1b2b3b4b5b6b7b8b9babbbcbdbebfb0b1b2b3b4b5b6b7b8b9babbbcbdbebfb0b1b2b3b4b5b6b7b8b9babbbcbdbebfb0b1b2b3b4b5b6b7b8b9babbbcbdbebfb0b1b2b3b4b5b6b7b8b9ba000000106e4d6163537461626c6531434e54524c000000106e4c696e537461626c6532434e54524c"

    static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    @Test func bothRolesBuildTheVectorsBytes() {
        let transcript = TwoNodeTranscript.transcript(Self.vector)
        #expect(Self.hex(transcript) == Self.expected)
        #expect(BuildInfo.sha256(of: transcript) == "d64f2748ff143ec9ce736466186a055610f62902fa5673a318e6e348c600d964")
        // Each role signs its own label's field, then the same T.
        #expect(Self.hex(TwoNodeTranscript.signed(by: .linux, Self.vector)) == "000000056c696e7578" + Self.expected)
        #expect(Self.hex(TwoNodeTranscript.signed(by: .mac, Self.vector)) == "000000036d6163" + Self.expected)
    }

    private func inputs(mac: NodeKey, linux: NodeKey) -> TwoNodeTranscript.Inputs {
        var inputs = Self.vector
        inputs.macSPKI = mac.spki
        inputs.linuxSPKI = linux.spki
        return inputs
    }

    @Test func aProofHoldsOnlyUnderItsOwnRole() throws {
        let mac = NodeKey(), linux = NodeKey()
        let inputs = inputs(mac: mac, linux: linux)
        let fromLinux = try #require(TwoNodeTranscript.proof(by: .linux, inputs, key: linux))
        let fromMac = try #require(TwoNodeTranscript.proof(by: .mac, inputs, key: mac))
        #expect(TwoNodeTranscript.verifies(fromLinux, by: .linux, inputs))
        #expect(TwoNodeTranscript.verifies(fromMac, by: .mac, inputs))
        // A signature under the verifier's own role, or the other key's under this role.
        #expect(!TwoNodeTranscript.verifies(fromLinux, by: .mac, inputs))
        #expect(!TwoNodeTranscript.verifies(fromMac, by: .linux, inputs))
        let macUnderLinuxLabel = try #require(TwoNodeTranscript.proof(by: .linux, inputs, key: mac))
        #expect(!TwoNodeTranscript.verifies(macUnderLinuxLabel, by: .linux, inputs))
        #expect(!TwoNodeTranscript.verifies(macUnderLinuxLabel, by: .mac, inputs))
    }

    @Test func everyFieldIsBound() throws {
        let mac = NodeKey(), linux = NodeKey()
        let inputs = inputs(mac: mac, linux: linux)
        let proof = try #require(TwoNodeTranscript.proof(by: .linux, inputs, key: linux))
        var changed: [TwoNodeTranscript.Inputs] = []
        var one = inputs; one.origin = "https://linuxhost.tail1234.ts.net:47830"; changed.append(one)
        one = inputs; one.challengeLinux[0] ^= 1; changed.append(one)
        one = inputs; one.challengeMac[31] ^= 1; changed.append(one)
        one = inputs; one.macSPKI = NodeKey().spki; changed.append(one)
        one = inputs; one.macStableID = "nMacStable1CNTRX"; changed.append(one)
        one = inputs; one.linuxStableID = "nLinStable2CNTRX"; changed.append(one)
        for other in changed { #expect(!TwoNodeTranscript.verifies(proof, by: .linux, other)) }
        // Lengths are bound too: moving a byte between two fields changes the bytes signed.
        var moved = inputs
        moved.macStableID = inputs.macStableID + "n"
        moved.linuxStableID = String(inputs.linuxStableID.dropFirst())
        #expect(TwoNodeTranscript.transcript(moved) != TwoNodeTranscript.transcript(inputs))
    }

    @Test func aSelfKeyIsRefused() throws {
        let key = NodeKey()
        let inputs = inputs(mac: key, linux: key)
        let proof = try #require(TwoNodeTranscript.proof(by: .linux, inputs, key: key))
        #expect(!TwoNodeTranscript.verifies(proof, by: .linux, inputs))
    }
}
