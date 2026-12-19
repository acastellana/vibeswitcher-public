import Foundation

/// What both ends of a node link sign (the two-node design, "Then both keys"): one transcript `T`, built by each end
/// from its own checks, every field prefixed with its length in 4 bytes (big-endian), in this order: the label
/// `vibeswitcher-two-nodes-v1`, `link`, the Linux service origin (`https://<linux name>:<port>`), linuxhost's challenge
/// `C_L`, the Mac's `C_M`, the Mac's SPKI, the Linux SPKI, the Mac's stable id, the Linux stable id. Linuxhost signs
/// `L("linux") ‖ T`, the Mac `L("mac") ‖ T`: a signature under one role never verifies under the other. One shared
/// test vector holds both builders to the same bytes (`TwoNodeTranscriptTests.bothRolesBuildTheVectorsBytes`).
public enum TwoNodeTranscript {
    public enum Role: String, Sendable {
        case mac, linux
        public var other: Role { self == .mac ? .linux : .mac }
    }

    /// A challenge's length: 32 random bytes.
    public static let challengeBytes = 32

    public struct Inputs: Equatable, Sendable {
        public var origin: String
        public var challengeLinux: Data
        public var challengeMac: Data
        public var macSPKI: Data
        public var linuxSPKI: Data
        public var macStableID: String
        public var linuxStableID: String

        public init(origin: String, challengeLinux: Data, challengeMac: Data, macSPKI: Data, linuxSPKI: Data,
                    macStableID: String, linuxStableID: String) {
            self.origin = origin
            self.challengeLinux = challengeLinux
            self.challengeMac = challengeMac
            self.macSPKI = macSPKI
            self.linuxSPKI = linuxSPKI
            self.macStableID = macStableID
            self.linuxStableID = linuxStableID
        }
    }

    /// `bytes` after its length, 4 bytes, big-endian.
    public static func field(_ bytes: Data) -> Data {
        var count = UInt32(bytes.count).bigEndian
        return Data(bytes: &count, count: 4) + bytes
    }

    static func field(_ text: String) -> Data { field(Data(text.utf8)) }

    /// `T`.
    public static func transcript(_ inputs: Inputs) -> Data {
        field(NodeLinks.transcriptLabel) + field("link") + field(inputs.origin) + field(inputs.challengeLinux)
            + field(inputs.challengeMac) + field(inputs.macSPKI) + field(inputs.linuxSPKI) + field(inputs.macStableID)
            + field(inputs.linuxStableID)
    }

    /// What `role` signs: its label's field, then `T`.
    public static func signed(by role: Role, _ inputs: Inputs) -> Data { field(role.rawValue) + transcript(inputs) }

    /// `role`'s proof over the transcript, by `key`.
    public static func proof(by role: Role, _ inputs: Inputs, key: NodeKey) -> Data? { key.sign(signed(by: role, inputs)) }

    /// Whether `signature` is `role`'s proof: made by that role's SPKI in `inputs`, over that role's bytes. A node's own
    /// key as the peer's is refused before any signature is looked at.
    public static func verifies(_ signature: Data, by role: Role, _ inputs: Inputs) -> Bool {
        guard inputs.macSPKI != inputs.linuxSPKI else { return false }
        return NodeKey.verify(signature, over: signed(by: role, inputs), spki: role == .mac ? inputs.macSPKI : inputs.linuxSPKI)
    }
}
