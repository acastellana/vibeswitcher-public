import Foundation

/// The session host's stamp on an errand a session files (the errands design's slice 1, `ErrandStamp`): who asks, in the
/// host's words and never the filer's. The session the filing process runs in, as the host tells from that process; the
/// host's start instant for that session; its role and project as the vault's team record says (a session holding no
/// role is the user's own: `user`); whether the user opened it and nobody else typed into it last (`isYours`); and the
/// digest of the request's bytes. The host's HMAC over all of them, under a key of its own derived from the vault's and a
/// domain line of its own (`vibeswitcher-errand-stamp-v1`), so an errand stamp is never a `WalletStamp` and a wallet
/// stamp never an errand's.
///
/// A stamp for `status` or `cancel` also binds `op`, the errand's id, a fresh 128-bit `nonce` and `at` (the host's
/// clock): the node takes one at most once (the nonce), and for a minute (`at`).
public struct ErrandStamp: Codable, Equatable, Sendable {
    /// The roles an errand can be asked in: a team's, or none (the user's own session).
    public enum Role: String, Codable, Sendable, CaseIterable {
        case user, lead, worker, verifier
    }

    /// The operations a stamp binds besides filing an errand: an errand's `status` and `cancel`, and `show` (the errands
    /// design's slice 1a: a show's filing, bound to its request's id, a nonce and the host's clocks, so it is taken once,
    /// fresh, by the server that was running when it was made; never an errand's filing, which binds no operation).
    public enum Op: String, Codable, Sendable, CaseIterable {
        case status, cancel, show
    }

    /// The filing process's session id, lower case.
    public var session: String
    /// The host's start instant for that session's process, seconds since 1970 (`HostSession.startedAt`).
    public var startedAt: Double
    public var role: Role
    /// The project the session works in (`ErrandStamp.project(root:)` of the vault's team root, or of the session's own
    /// folder for a user's own session).
    public var project: String
    /// The host's: started by the app, and last typed into by no other session.
    public var isYours: Bool
    /// SHA-256 of the request's bytes, lower-case hex (for `status` and `cancel`: of the request's arguments).
    public var digest: String
    public var op: Op?
    public var errand: String?
    public var nonce: String?
    /// When the host stamped it (its clock), for `status`, `cancel` and `show`.
    public var at: Double?
    /// The machine's awake clock when the host stamped it (`Platform.Clock.awakeSeconds`, which no wall-clock step
    /// moves and which the server on the same machine reads too), for `status` and `cancel`: what the server judges a
    /// stamp's freshness by, and its start (a stamp made before the server started is dead: the review's finding 6). For
    /// `show` too.
    public var awake: Double?
    /// The host's HMAC over every field above, lower-case hex.
    public var seal: String

    public init(session: String, startedAt: Double, role: Role, project: String, isYours: Bool, digest: String, op: Op? = nil,
                errand: String? = nil, nonce: String? = nil, at: Double? = nil, awake: Double? = nil, seal: String = "") {
        self.session = session.lowercased()
        self.startedAt = startedAt
        self.role = role
        self.project = project
        self.isYours = isYours
        self.digest = digest
        self.op = op
        self.errand = errand
        self.nonce = nonce
        self.at = at
        self.awake = awake
        self.seal = seal
    }

    /// What the host knows of the calling process's session when it stamps (`HostServer`, from its own record).
    public struct HostFacts: Equatable, Sendable {
        public var startedAt: Date
        /// The session's working folder, as the host started it.
        public var cwd: String
        public var isYours: Bool
        public init(startedAt: Date, cwd: String, isYours: Bool) {
            self.startedAt = startedAt
            self.cwd = cwd
            self.isYours = isYours
        }
    }

    /// The node's id of the project at `root` (`NodeIds.project` calls this): `local:project:` and 9 bytes of SHA-256 of
    /// `lead|` and the standardized root, base64url. Stable for every spelling of one folder; holds no path.
    public static func project(root: String) -> String {
        "local:project:" + Base64URL.encode(Data(SHA256.hash(data: Data(("lead|" + (root as NSString).standardizingPath).utf8))).prefix(9))
    }

    /// Whether `text` is a nonce as `newNonce` writes it: 32 lower-case hex digits (128 bits).
    public static func isNonce(_ text: String) -> Bool {
        text.utf8.count == 32 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// A fresh 128-bit nonce, lower-case hex.
    public static func newNonce() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &generator)) }.joined()
    }

    // MARK: The seal (the vault's side)

    /// `stamp` sealed under the vault's `senderKey`.
    static func sealed(_ stamp: ErrandStamp, senderKey: Data) -> ErrandStamp {
        var sealed = stamp
        sealed.seal = WalletStamp.hex(Data(HMAC<SHA256>.authenticationCode(for: message(stamp), using: key(senderKey))))
        return sealed
    }

    /// Whether `stamp`'s seal is the one `sealed` makes (compared in constant time).
    static func isValid(_ stamp: ErrandStamp, senderKey: Data) -> Bool {
        guard stamp.seal.utf8.count == 64, let code = bytes(stamp.seal) else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(code, authenticating: message(stamp), using: key(senderKey))
    }

    private static func key(_ senderKey: Data) -> SymmetricKey {
        SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(for: Data("vibeswitcher-errand-stamp-key".utf8), using: SymmetricKey(data: senderKey))))
    }

    /// Every field but the seal, in order, under the domain line: a field can't slide into its neighbour (each is
    /// NUL-separated, and none holds a NUL a stamp could carry: `session`, `digest`, `nonce` are checked words, `project`
    /// the host's).
    static func message(_ stamp: ErrandStamp) -> Data {
        let fields = ["vibeswitcher-errand-stamp-v1", stamp.session.lowercased(), String(stamp.startedAt), stamp.role.rawValue, stamp.project,
                      stamp.isYours ? "yours" : "not-yours", stamp.digest, stamp.op?.rawValue ?? "", stamp.errand ?? "", stamp.nonce ?? "",
                      stamp.at.map { String($0) } ?? "", stamp.awake.map { String($0) } ?? ""]
        return Data(fields.joined(separator: "\0").utf8)
    }

    private static func bytes(_ hex: String) -> Data? {
        let digits = Array(hex.utf8)
        guard digits.count % 2 == 0 else { return nil }
        func value(_ digit: UInt8) -> UInt8? {
            switch digit {
            case 48...57: return digit - 48
            case 97...102: return digit - 87
            default: return nil
            }
        }
        var data = Data(capacity: digits.count / 2)
        for at in stride(from: 0, to: digits.count, by: 2) {
            guard let high = value(digits[at]), let low = value(digits[at + 1]) else { return nil }
            data.append(high << 4 | low)
        }
        return data
    }
}
