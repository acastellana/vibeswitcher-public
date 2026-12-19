import Foundation
import VibeCore

/// The window's device key (docs/superpowers/specs/2026-12-08-v2-mac-window.md, "The proof the app is the owner's app"):
/// P-256, kept where the app's store keeps it (the Secure Enclave, else a login-keychain item; a test's is memory). Its use
/// is silent: the Touch ID is the node's, per act. The private half never leaves the store: it signs, nothing else.
public protocol WindowKeyStore: AnyObject, Sendable {
    /// Where the private half lives: `secure-enclave`, `keychain`, or (a test's) `memory`. What `window.pair` tells the node
    /// (`LeadVaultV2.windowKeyStores`) and the app's About shows.
    var holder: String { get }
    /// The public key (X9.63: 65 bytes), or nil when there is none.
    func publicKey() -> Data?
    /// Makes the key (when none is kept) and returns its public half; the one already kept when there is one.
    func make() throws -> Data
    /// A signature over `message`, raw (r then s, 64 bytes), by the kept key; throws when there is none or it can't sign.
    func sign(_ message: Data) throws -> Data
    /// The key forgotten.
    func forget()
}

public struct WindowKeyError: Error, Equatable, CustomStringConvertible, Sendable {
    public var description: String
    public init(_ description: String) { self.description = description }
}

extension WindowKeyStore {
    /// The key's id (`LastingPairing.id`: SHA-256 of the public key, hex), or nil with no key.
    public var keyID: String? { publicKey().map(LastingPairing.id(publicKey:)) }
}

/// A key held in memory: a test's, and the shots'. Nothing is kept past the object.
public final class MemoryWindowKeyStore: WindowKeyStore, @unchecked Sendable {
    public let holder: String
    private let lock = NSLock()
    private var key: P256.Signing.PrivateKey?
    public private(set) var signed = 0

    public init(holder: String = "memory", existing: Bool = false) {
        self.holder = holder
        if existing { key = P256.Signing.PrivateKey() }
    }

    public func publicKey() -> Data? { lock.withLock { key.map { Data($0.publicKey.x963Representation) } } }

    public func make() throws -> Data {
        lock.withLock {
            if key == nil { key = P256.Signing.PrivateKey() }
            return Data(key!.publicKey.x963Representation)
        }
    }

    public func sign(_ message: Data) throws -> Data {
        try lock.withLock {
            guard let key else { throw WindowKeyError("no key") }
            signed += 1
            return Data(try key.signature(for: message).rawRepresentation)
        }
    }

    public func forget() { lock.withLock { key = nil } }
}

/// What the page's script asks the app (`window.webkit.messageHandlers.vibeWindow`), as the shim sends it, and the app's
/// answer. The app, not the page, chooses the origin and the nonce and the time of a proof: the page's own words for them
/// are never read. Only the node's page's main frame is answered (`frameTrusted`, the view's check).
public struct WindowBridge: Sendable {
    public let store: any WindowKeyStore
    /// The node's origin as the app located it (`WindowAddress.origin`), nil while it holds none: no proof then.
    public let origin: @Sendable () -> String?
    public let now: @Sendable () -> Date
    public let nonce: @Sendable () -> String
    /// Called when the node says the key isn't its (the shim's `forget`): the app forgets it and pairs again.
    public let ended: @Sendable () -> Void
    /// Asked before each proof: why the page's server isn't the node (nil: it is). A program that took the node's port or socket gets no proof.
    public let serving: @Sendable () -> String?

    public init(store: any WindowKeyStore, origin: @escaping @Sendable () -> String?, now: @escaping @Sendable () -> Date = { Date() },
                nonce: @escaping @Sendable () -> String = { WindowBridge.freshNonce() }, ended: @escaping @Sendable () -> Void = {},
                serving: @escaping @Sendable () -> String? = { nil }) {
        self.serving = serving
        self.store = store
        self.origin = origin
        self.now = now
        self.nonce = nonce
        self.ended = ended
    }

    public static func freshNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        for index in bytes.indices { bytes[index] = UInt8.random(in: 0...255) }
        return WebTokens.base64url(Data(bytes))
    }

    /// The answer to `body` (`{op, …}`), as a value the shim returns to the page: `null` for no key; `{id}` for `load`;
    /// `{id, at, nonce, sig}` for `proof`; `{error}` for anything the app refuses. `frameTrusted`: the message came from the
    /// main frame of the node's origin; any other is refused with nothing signed.
    public func answer(_ body: [String: Any], frameTrusted: Bool) -> Any {
        guard frameTrusted else { return ["error": "refused: not the node's page"] }
        switch body["op"] as? String {
        case "load":
            return store.keyID.map { ["id": $0] as [String: Any] } ?? NSNull()
        case "proof":
            guard let id = store.keyID else { return NSNull() }
            // The id the page names is only checked: the app signs for its own key and its own origin.
            if let named = body["id"] as? String, named != id { return ["error": "refused: not this window's key"] }
            guard let origin = origin() else { return ["error": "refused: the node's address isn't known"] }
            if let why = serving() { return ["error": "refused: \(why)"] }
            let at = Int((now().timeIntervalSince1970 * 1000).rounded())
            let made = nonce()
            guard let signature = try? store.sign(LastingPairing.message(origin: origin, id: id, at: at, nonce: made)) else {
                return ["error": "refused: the key couldn't sign"]
            }
            return ["id": id, "at": at, "nonce": made, "sig": WebTokens.base64url(signature)] as [String: Any]
        case "forget":
            ended()
            return NSNull()
        default:
            // `make` and `keep` (a browser's pairing) are none of the window's: it pairs by `window.pair`, from the app.
            return ["error": "refused: the window pairs itself"]
        }
    }
}

/// Signature formats: the Security framework signs ECDSA in X9.62 DER (a SEQUENCE of two INTEGERs); the node's proofs carry
/// the raw form (r then s, 32 bytes each), as WebCrypto and CryptoKit write it.
public enum WindowSignature {
    /// The raw 64 bytes of a DER ECDSA P-256 signature, or nil when `der` is none.
    public static func raw(fromDER der: Data) -> Data? {
        let bytes = [UInt8](der)
        var index = 0
        func length() -> Int? {
            guard index < bytes.count else { return nil }
            let first = Int(bytes[index]); index += 1
            if first < 0x80 { return first }
            guard first == 0x81, index < bytes.count else { return nil }
            let value = Int(bytes[index]); index += 1
            return value
        }
        guard index < bytes.count, bytes[index] == 0x30 else { return nil }
        index += 1
        guard let total = length(), index + total == bytes.count else { return nil }
        var parts: [[UInt8]] = []
        for _ in 0..<2 {
            guard index < bytes.count, bytes[index] == 0x02 else { return nil }
            index += 1
            guard let size = length(), size > 0, index + size <= bytes.count else { return nil }
            var integer = Array(bytes[index..<(index + size)])
            index += size
            while integer.count > 32, integer.first == 0 { integer.removeFirst() }
            guard integer.count <= 32 else { return nil }
            parts.append([UInt8](repeating: 0, count: 32 - integer.count) + integer)
        }
        guard index == bytes.count else { return nil }
        return Data(parts[0] + parts[1])
    }
}
