import Foundation
import VibeCore

/// What signs the owner's approvals (docs/superpowers/specs/2026-12-08-v2-mac-window.md, Rule 3): one small seam, two
/// implementations. The real one is the Secure Enclave's, whose every use needs the person's presence (the Mac's app: `vibe-node-window`);
/// the fallback, for a Mac without an Enclave, is `SoftwareApprovalSigner`, whose signature proves nothing of presence, which the
/// node knows (the pairing says so) and so asks its own Touch ID after it.
public protocol ApprovalSigner: AnyObject, Sendable {
    /// What enforces presence, for About and `status`: "the Secure Enclave" or "the node's own Touch ID, not the Enclave".
    var label: String { get }
    /// Whether presence is the Enclave's (the node then needs no second fingerprint).
    var enclave: Bool { get }
    /// The approval key's public half (X9.63) to pair with the node, or nil when this signer has none of its own.
    func publicKey() throws -> Data?
    /// Signs `message` (raw, 64 bytes): `reasonLines`' first line is the sheet's first line, which the Enclave's own dialog shows.
    func sign(_ message: Data, reasonLines: [String]) -> Result<Data, ApprovalDeclined>
}

public struct ApprovalDeclined: Error, Equatable, Sendable {
    public var why: String
    public init(_ why: String) { self.why = why }
}

/// The fallback: the window's own silent key signs, the node's Touch ID follows.
public final class SoftwareApprovalSigner: ApprovalSigner, @unchecked Sendable {
    private let store: any WindowKeyStore
    public init(store: any WindowKeyStore) { self.store = store }
    public var label: String { "presence is checked by the node's own Touch ID, not by the Enclave" }
    public var enclave: Bool { false }
    public func publicKey() throws -> Data? { nil }
    public func sign(_ message: Data, reasonLines: [String]) -> Result<Data, ApprovalDeclined> {
        do { return .success(try store.sign(message)) } catch { return .failure(.init("the window's key couldn't sign: \(error)")) }
    }
}

/// The Enclave's stand-in for a test: a P-256 key in memory whose use needs `allow` (a fake person), asking once per signature.
public final class MemoryEnclaveSigner: ApprovalSigner, @unchecked Sendable {
    private let key = P256.Signing.PrivateKey()
    private let lock = NSLock()
    private let allow: @Sendable ([String]) -> Bool
    public private(set) var asked: [[String]] = []
    public init(allow: @escaping @Sendable ([String]) -> Bool = { _ in true }) { self.allow = allow }
    public var label: String { "the Secure Enclave" }
    public var enclave: Bool { true }
    public func publicKey() throws -> Data? { Data(key.publicKey.x963Representation) }
    public func sign(_ message: Data, reasonLines: [String]) -> Result<Data, ApprovalDeclined> {
        lock.withLock { asked.append(reasonLines) }
        guard allow(reasonLines) else { return .failure(.init("declined at the Mac")) }
        guard let signature = try? key.signature(for: message) else { return .failure(.init("the key couldn't sign")) }
        return .success(Data(signature.rawRepresentation))
    }
}
