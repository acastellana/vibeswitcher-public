import Foundation

/// A node's identity key (the two-node design, "Node identity"): a P-256 signing key, named by its fingerprint, the
/// whole SHA-256 of its public key's SPKI encoding, 64 lowercase hex digits. Identity, not trust: the other node pins
/// the fingerprint by hand, and a replaced key is a denial there. On Linux the endpoint holds it in its state folder
/// (`NodeKeyFile`); on the Mac it is sealed in the vault's record (`LeadVaultV2.Book.nodeKey`).
public struct NodeKey: Sendable {
    let key: P256.Signing.PrivateKey

    /// A new key.
    public init() { key = P256.Signing.PrivateKey() }

    /// The key kept as `stored` (base64url of the raw scalar, 32 bytes), nil for anything else.
    public init?(stored: String) {
        guard stored.utf8.count == 43, let raw = Base64URL.decode(stored), raw.count == 32,
              let key = try? P256.Signing.PrivateKey(rawRepresentation: raw) else { return nil }
        self.key = key
    }

    /// The key as it is kept: base64url of its raw scalar.
    public var stored: String { Base64URL.encode(key.rawRepresentation) }

    /// The public key's SubjectPublicKeyInfo, DER: what the link sends and the fingerprint is made of.
    public var spki: Data { key.publicKey.derRepresentation }

    public var fingerprint: String { Self.fingerprint(spki: spki) }

    /// A signature over `message` (SHA-256, ECDSA), raw `r ‖ s`, 64 bytes.
    public func sign(_ message: Data) -> Data? { try? key.signature(for: message).rawRepresentation }

    /// The fingerprint of an SPKI: SHA-256 of its bytes, lowercase hex.
    public static func fingerprint(spki: Data) -> String { BuildInfo.sha256(of: spki) }

    /// The bytes of a P-256 SPKI in its one encoding: 91 bytes that decode to a key whose own encoding is these bytes.
    /// Anything else (another curve, a compressed point, trailing bytes) is no key here.
    public static func canonical(spki: Data) -> Bool {
        guard spki.count == 91, let key = try? P256.Signing.PublicKey(derRepresentation: spki) else { return false }
        return key.derRepresentation == spki
    }

    /// Whether `signature` (raw `r ‖ s`) is `spki`'s over `message`.
    public static func verify(_ signature: Data, over message: Data, spki: Data) -> Bool {
        guard canonical(spki: spki), signature.count == 64, let key = try? P256.Signing.PublicKey(derRepresentation: spki),
              let ecdsa = try? P256.Signing.ECDSASignature(rawRepresentation: signature) else { return false }
        return key.isValidSignature(ecdsa, for: message)
    }

    /// A fingerprint in 16 groups of 4, for the eye: the `compare:` line, never part of what is pasted.
    public static func grouped(_ fingerprint: String) -> String {
        var groups: [String] = []
        var rest = Substring(fingerprint)
        while !rest.isEmpty {
            groups.append(String(rest.prefix(4)))
            rest = rest.dropFirst(4)
        }
        return groups.joined(separator: " ")
    }
}

/// A node as the other side pins it: its key's fingerprint, its Tailscale stable id and its MagicDNS name, each in
/// the trust file's canonical grammar (`TrustFile`).
public struct NodePin: Equatable, Hashable, Sendable {
    public var fingerprint: String
    public var stableID: String
    public var name: String

    /// Nil unless every field is in the canonical grammar.
    public init?(fingerprint: String, stableID: String, name: String) {
        guard TrustFile.isFingerprint(fingerprint), TrustFile.isStableID(stableID), TrustFile.isName(name) else { return nil }
        self.fingerprint = fingerprint
        self.stableID = stableID
        self.name = name
    }

    /// The line `nodes show` prints and the other side's helper takes verbatim: `node <64 hex> <stable id> <name>`.
    public var line: String { "node \(fingerprint) \(stableID) \(name)" }
    /// The grouped fingerprint, on a line of its own, marked so nobody pastes it.
    public var compareLine: String { "compare: \(NodeKey.grouped(fingerprint))" }

    /// The pin a displayed `node` line names, nil unless it is exactly that line.
    public init?(line: String) {
        let words = line.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard words.count == 4, words[0] == "node" else { return nil }
        self.init(fingerprint: words[1], stableID: words[2], name: words[3])
    }
}

/// The endpoint's key file on Linux (`/var/lib/vibeswitcher-endpoint/node-key`, `0600`, the endpoint account's, in
/// its `0700` state folder): made at the endpoint's first start, read at each later one. Refused when it is a link,
/// not a regular file, another account's, or readable by anyone else.
public enum NodeKeyFile {
    public struct Refusal: Error, Equatable, Sendable {
        public let why: String
        public init(_ why: String) { self.why = why }
    }

    /// The key at `path`, made there when there is none.
    public static func load(_ path: String, owner: uid_t = geteuid()) -> Result<NodeKey, Refusal> {
        let made = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if made >= 0 {
            let key = NodeKey()
            let bytes = Array((key.stored + "\n").utf8)
            let written = bytes.withUnsafeBytes { write(made, $0.baseAddress, $0.count) }
            let synced = fsync(made)
            _ = close(made)
            guard written == bytes.count, synced == 0 else {
                _ = unlink(path)
                return .failure(.init("\(path): the node's key couldn't be written (\(String(cString: strerror(errno))))"))
            }
            return .success(key)
        }
        guard errno == EEXIST else { return .failure(.init("\(path): the node's key can't be made (\(String(cString: strerror(errno))))")) }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return .failure(.init("\(path): the node's key can't be opened (\(String(cString: strerror(errno))))")) }
        defer { _ = close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, UInt32(info.st_mode) & UInt32(S_IFMT) == UInt32(S_IFREG) else {
            return .failure(.init("\(path): not a regular file"))
        }
        guard info.st_uid == owner, UInt32(info.st_mode) & 0o077 == 0 else {
            return .failure(.init("\(path): it must be this account's alone (mode 0600)"))
        }
        var buffer = [UInt8](repeating: 0, count: 128)
        let count = read(fd, &buffer, buffer.count)
        guard count > 0, let text = String(bytes: buffer[0..<count], encoding: .utf8),
              let key = NodeKey(stored: text.hasSuffix("\n") ? String(text.dropLast()) : text) else {
            return .failure(.init("\(path): it holds no node key this build can read"))
        }
        return .success(key)
    }
}

extension LeadVaultV2.Book {
    /// Where the Mac's node key is kept: inside `plugin`, the one field every build since `4040373f` (2026-11-22)
    /// decodes and re-encodes whole, under a prefix no other writer uses (`setPart` touches only its own). A field of
    /// its own would be dropped by an older build's save (it decodes the listed keys only), and the newer build would
    /// then make a new key, stranded behind linuxhost's pin (the two-node design, "The key"; `NodeKeyRollbackTests`).
    public static let nodeKeyField = "node:key"

    /// The node key this record holds, nil when it holds none (or one this build can't read: never replaced silently).
    public var nodeKey: NodeKey? { plugin[Self.nodeKeyField].flatMap(NodeKey.init(stored:)) }

    /// The record's node key, made and kept at the first ask. Nil when the field holds something this build can't
    /// read: a key is never made over one that may be another build's.
    public mutating func nodeKeyMadeAtFirstOpen() -> NodeKey? {
        if let kept = plugin[Self.nodeKeyField] { return NodeKey(stored: kept) }
        let key = NodeKey()
        plugin[Self.nodeKeyField] = key.stored
        return key
    }
}

extension NodePin {
    /// What `vibeswitcher nodes show` prints for linuxhost's public pin file (`/run/vibeswitcher-endpoint/pin`): the
    /// line as it is, then `compare:`. Nil when the file isn't exactly one pin line in the trust file's grammar.
    public static func shown(fileText: String?) -> String? {
        guard let fileText, fileText.hasSuffix("\n"), let pin = NodePin(line: String(fileText.dropLast())) else { return nil }
        return pin.line + "\n" + pin.compareLine + "\n"
    }
}
