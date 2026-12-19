import Foundation

/// How a program on disk is signed, read from its code signature (`SecStaticCode`, which reads the file and no
/// Keychain): ad hoc or by a certificate, and the certificate's name. For the seal's card on a changed hook binary
/// (`ConfigSeal.likelySource`), never for a decision: a label of what the file says.
public struct CodeSignature: Equatable, Sendable {
    /// Signed ad hoc (no certificate: a local build's, SwiftPM's linker signature included).
    public var adhoc: Bool
    /// The signing certificate's name (`VibeSwitcher Local Signing`), when there's one.
    public var identity: String?

    public init(adhoc: Bool, identity: String?) {
        self.adhoc = adhoc
        self.identity = identity
    }

    /// The signature of the file at `path`; nil when it has none or can't be read.
    public static func read(path: String) -> CodeSignature? {
        Platform.CodeIdentity.signature(atPath: path).map { CodeSignature(adhoc: $0.adhoc, identity: $0.identity) }
    }

    /// As a card says it: "ad hoc (a local build's signature)", "as VibeSwitcher Local Signing".
    public var said: String { adhoc ? "ad hoc (a local build's signature)" : "as \(identity ?? "a certificate")" }
}
