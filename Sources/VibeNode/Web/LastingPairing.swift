import Foundation
import VibeCore

/// A lasting pairing (`web_pairing lasting`, the user's setting of 2026-12-05): a page the user confirmed in a terminal
/// while lasting makes a P-256 key in its browser, non-extractable (WebCrypto, kept in the origin's IndexedDB: no script
/// can read it out, and it never travels), and the node keeps its public half in the host's vault (`web.lasting`,
/// `ActingPages.keepLasting`). From then on the page's `auth` carries a proof (`lasting`): its key's signature over
/// this origin, the key's id, the time and a fresh nonce. The node checks it (`WebAccess.admit`) and pairs the page
/// again as if confirmed, with no terminal step, until the user revokes it (`vibeswitcher web --revoke`), turns the
/// setting off or web_acts off.
///
/// What a proof is worth: it is good once (its nonce), from `window` before the node's clock to `skew` after it, and
/// only from `skew` after this server started (the nonces it took died with the last one: a proof the last server took
/// was made at most `skew` after that server's clock, so before this one started, and so `skew` before this one may take
/// any), on its own origin alone. Whatever can run the page's own
/// script on that origin (or read the browser profile's files) holds the key's use, and so acts as the user while
/// web_acts allows: the setting's own words say so.
public enum LastingPairing {
    /// How far a proof's time may be behind the node's clock.
    public static let window: TimeInterval = 120
    /// How far a proof's time may be ahead of the node's clock (the page's clock is the same machine's, or one a tunnel
    /// reaches, both kept to time), and how long after this server started it takes none (a page tries again).
    public static let skew: TimeInterval = 5
    /// The most nonces held (one per admission in the last `window` twice over).
    static let noncesKept = 4096

    /// The bytes a proof signs: the scheme's name, the origin (`host:port`, as the listener names it), the key's id, the
    /// time in milliseconds and the nonce, one per line.
    public static func message(origin: String, id: String, at: Int, nonce: String) -> Data {
        Data("vibeswitcher-lasting-v1\n\(origin)\n\(id)\n\(at)\n\(nonce)".utf8)
    }

    /// A key's id: SHA-256, lower-case hex, of its public key's bytes (X9.63), as the page computes it.
    public static func id(publicKey: Data) -> String { LeadVaultV2.lastingID(publicKey: publicKey) }

    /// A proof as an `auth`'s `lasting` carries it: nil unless every field is there and of its shape.
    struct Proof: Equatable {
        var id: String
        var at: Int
        var nonce: String
        var signature: Data

        init?(_ value: NodeWire.Value?) {
            guard let value, let id = value["id"]?.string, let at = value["at"]?.int, let nonce = value["nonce"]?.string,
                  let sig = value["sig"]?.string, id.utf8.count == 64, (16...64).contains(nonce.utf8.count), sig.utf8.count <= 128,
                  nonce.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_" }),
                  let signature = LeadVaultV2.base64urlBytes(sig), signature.count == 64 else { return nil }
            self.id = id
            self.at = at
            self.nonce = nonce
            self.signature = signature
        }

        /// Whether `key` signed this proof for `origin`.
        func signed(by key: P256.Signing.PublicKey, origin: String) -> Bool {
            guard let signature = try? P256.Signing.ECDSASignature(rawRepresentation: signature) else { return false }
            return key.isValidSignature(signature, for: LastingPairing.message(origin: origin, id: id, at: at, nonce: nonce))
        }
    }

    /// The nonces this server took, each until its proof's time is out of `window`: a proof is taken once. From any
    /// thread.
    final class Nonces: @unchecked Sendable {
        private let lock = NSLock()
        /// Per-key seen nonces mapped to monotonic intake + proof timestamps.
        private var seen: [String: [String: (mono: Date, at: Date)]] = [:]
        /// When this server started: a proof from before it is refused (the last one's nonces are gone).
        let since: Date
        static let perKeyCap = 512

        init(since: Date) { self.since = since }

        /// Whether a proof made at `at` with `nonce` may be taken at `now`: from `window` before `now` to `skew` after it,
        /// from `skew` after `since` (no proof the last server could have taken), its nonce new (then held).
        func take(_ nonce: String, keyID: String = "", at: Date, now: Date) -> Bool {
            guard now.timeIntervalSince(at) <= LastingPairing.window, at.timeIntervalSince(now) <= LastingPairing.skew,
                  at >= since.addingTimeInterval(LastingPairing.skew) else { return false }
            let mono = Platform.Clock.steadyDate()
            return lock.withLock {
                var total = 0
                for key in Array(seen.keys) {
                    let live = (seen[key] ?? [:]).filter {
                        mono.timeIntervalSince($0.value.mono) <= 2 * LastingPairing.window
                            && now.timeIntervalSince($0.value.at) <= 2 * LastingPairing.window
                    }
                    if live.isEmpty { seen.removeValue(forKey: key) } else { seen[key] = live; total += live.count }
                }
                var bucket = seen[keyID] ?? [:]
                guard bucket[nonce] == nil, bucket.count < Self.perKeyCap, total < LastingPairing.noncesKept else { return false }
                bucket[nonce] = (mono, at)
                seen[keyID] = bucket
                return true
            }
        }
    }
}
