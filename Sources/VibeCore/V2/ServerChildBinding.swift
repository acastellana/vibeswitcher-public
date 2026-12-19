import Foundation

/// What binds a server child's proof to how its host started it (the Mac spec's "Phase 1's steps 10 and 11"): a digest
/// of its argv and its environment, which the genuine server (its code proven by the kernel's record) puts in its
/// proof as it was started, and which the host requires to be the digest of what it spawned it with. So code at the
/// server's path that execs the genuine server with arguments or variables of its own choosing (another root, another
/// mode, `SWIFT_BACKTRACE`) gets a proof the host refuses. SHA-256 over `vsbind1\n`, the arguments' count and each
/// argument, then the variables' count and each `NAME=value` in byte order, every count and length an 8-byte big-endian
/// number.
public enum ServerChildBinding {
    public static func digest(arguments: [String], environment: [String]) -> Data {
        var bytes = Data("vsbind1\n".utf8)
        func number(_ value: Int) { withUnsafeBytes(of: UInt64(value).bigEndian) { bytes.append(contentsOf: $0) } }
        func text(_ value: String) {
            let utf8 = Data(value.utf8)
            number(utf8.count)
            bytes.append(utf8)
        }
        number(arguments.count)
        arguments.forEach(text)
        let sorted = environment.sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }
        number(sorted.count)
        sorted.forEach(text)
        return Data(SHA256.hash(data: bytes))
    }

    /// `environment` as `NAME=value` entries.
    public static func entries(_ environment: [String: String]) -> [String] { environment.map { "\($0.key)=\($0.value)" } }
}
