import CryptoKit
import Foundation
import LocalAuthentication
import VibeCore
import VibeNode

/// The window's keys on the Mac (docs/superpowers/specs/2026-12-08-v2-mac-window.md, Rule 3). Two, each a CryptoKit key whose
/// blob (or raw bytes) is kept in a login-keychain item of this app's own (`WindowKeychain.swift`), never in a plain file:
///
/// - the **proof key** (`AppWindowKeyStore`): signs the page's proofs at each load, so it is silent. A Secure Enclave key with no
///   presence requirement when the Enclave is there (it cannot be copied off this Mac), else a software P-256 key.
/// - the **approval key** (`EnclaveApprovalSigner`): a Secure Enclave key with `[.privateKeyUsage, .userPresence]`: every
///   signature needs the person's finger (or the Mac's password), enforced by the Enclave. Measured working with a
///   self-signed identity, no Developer ID (scripts/mac-measure/probes/se-probe.swift, 2026-12-08).
///
/// No test calls the real ones; the live check is the owner's first pairing, at the keyboard.
final class AppWindowKeyStore: WindowKeyStore, @unchecked Sendable {
    private static let account = "proof-key-v1"
    private let keeper: any SecretKeeper
    private let lock = NSLock()
    private var cached: (holder: String, signer: any WindowSigning)?

    private protocol WindowSigning { var publicKey: Data { get }; func sign(_ message: Data) throws -> Data }

    private struct EnclaveKey: WindowSigning {
        let key: SecureEnclave.P256.Signing.PrivateKey
        var publicKey: Data { Data(key.publicKey.x963Representation) }
        func sign(_ message: Data) throws -> Data { Data(try key.signature(for: message).rawRepresentation) }
    }

    private struct SoftwareKey: WindowSigning {
        let key: P256.Signing.PrivateKey
        var publicKey: Data { Data(key.publicKey.x963Representation) }
        func sign(_ message: Data) throws -> Data { Data(try key.signature(for: message).rawRepresentation) }
    }

    init(keeper: any SecretKeeper = KeychainKeeper()) { self.keeper = keeper }

    /// What the item holds: a tag byte (1 Enclave blob, 2 software raw) then the bytes.
    private func load() -> (holder: String, signer: any WindowSigning)? {
        if let cached { return cached }
        guard let item = keeper.read(Self.account), let tag = item.first else { return nil }
        let bytes = item.dropFirst()
        let made: (String, any WindowSigning)?
        if tag == 1, let key = try? SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: bytes, authenticationContext: Self.quiet()) {
            made = ("secure-enclave", EnclaveKey(key: key))
        } else if tag == 2, let key = try? P256.Signing.PrivateKey(rawRepresentation: bytes) {
            made = ("keychain", SoftwareKey(key: key))
        } else {
            made = nil
        }
        cached = made.map { (holder: $0.0, signer: $0.1) }
        return cached
    }

    /// An authentication context that may not interact: a use that would ask the person fails.
    static func quiet() -> LAContext {
        let context = LAContext()
        context.interactionNotAllowed = true
        return context
    }

    var holder: String { lock.withLock { load()?.holder ?? (SecureEnclave.isAvailable ? "secure-enclave" : "keychain") } }

    func publicKey() -> Data? { lock.withLock { load()?.signer.publicKey } }

    func make() throws -> Data {
        try lock.withLock {
            if let existing = load() { return existing.signer.publicKey }
            if SecureEnclave.isAvailable {
                guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage], nil) else {
                    throw WindowKeyError("couldn't create Secure Enclave access control for the window's key")
                }
                let key = try SecureEnclave.P256.Signing.PrivateKey(compactRepresentable: true, accessControl: access, authenticationContext: Self.quiet())
                guard keeper.write(Self.account, Data([1]) + key.dataRepresentation) else {
                    throw WindowKeyError("the login keychain wouldn't keep the window's Secure Enclave key without asking you (an app rebuilt under another signature can't open its older items: run `vibeswitcher web --revoke`, delete the \"Vibe Node\" items in Keychain Access, and pair again)")
                }
                cached = ("secure-enclave", EnclaveKey(key: key))
                return Data(key.publicKey.x963Representation)
            }
            let key = P256.Signing.PrivateKey()
            guard keeper.write(Self.account, Data([2]) + key.rawRepresentation) else {
                throw WindowKeyError("the login keychain wouldn't keep the window's key without asking you (an app rebuilt under another signature can't open its older items: run `vibeswitcher web --revoke`, delete the \"Vibe Node\" items in Keychain Access, and pair again)")
            }
            cached = ("keychain", SoftwareKey(key: key))
            return Data(key.publicKey.x963Representation)
        }
    }

    func sign(_ message: Data) throws -> Data {
        try lock.withLock {
            guard let current = load() else { throw WindowKeyError("no key") }
            return try current.signer.sign(message)
        }
    }

    func forget() { lock.withLock { keeper.delete(Self.account); cached = nil } }
}

/// The real approval signer: a Secure Enclave key whose use needs the person's presence. The first line of the sheet is the
/// first line of the Enclave's own dialog (`LAContext.localizedReason`).
final class EnclaveApprovalSigner: ApprovalSigner, @unchecked Sendable {
    private static let account = "approval-key-v1"
    private let keeper: any SecretKeeper
    private let lock = NSLock()

    init(keeper: any SecretKeeper = KeychainKeeper()) { self.keeper = keeper }

    var label: String { "your fingerprint signs this with the key this app made in the Secure Enclave; the Mac then asks once more, for the node (this node can't check where a key lives)" }
    var enclave: Bool { true }

    /// The blob, or nil.
    private func blob() -> Data? { keeper.read(Self.account) }

    /// The public half of the approval key, made first when there is none (a creation asks nothing). Nil with no Enclave.
    func publicKey() throws -> Data? {
        guard SecureEnclave.isAvailable else { return nil }
        return try lock.withLock {
            if let blob = blob(), let key = try? SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob, authenticationContext: AppWindowKeyStore.quiet()) {
                return Data(key.publicKey.x963Representation)
            }
            guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .userPresence], nil) else {
                throw WindowKeyError("no access control for the approval key")
            }
            let key = try SecureEnclave.P256.Signing.PrivateKey(compactRepresentable: true, accessControl: access, authenticationContext: AppWindowKeyStore.quiet())
            guard keeper.write(Self.account, key.dataRepresentation) else { throw WindowKeyError("the login keychain wouldn't keep the approval key without asking you (see the window key's message above)") }
            return Data(key.publicKey.x963Representation)
        }
    }

    func sign(_ message: Data, reasonLines: [String]) -> Result<Data, ApprovalDeclined> {
        // Read the blob under lock, then release the lock before blocking on Touch ID / Secure Enclave signing.
        guard let blob = lock.withLock({ blob() }) else {
            return .failure(.init("the approval key isn't kept: pair the window again"))
        }
        let context = LAContext()
        context.localizedReason = reasonLines.joined(separator: "\n")
        do {
            let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob, authenticationContext: context)
            return .success(Data(try key.signature(for: message).rawRepresentation))
        } catch {
            return .failure(.init("the Mac didn't give your fingerprint (\((error as NSError).localizedDescription))"))
        }
    }

    func forget() { lock.withLock { keeper.delete(Self.account) } }
}
