#if os(Linux)
import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

// glibc and musl both export fgetxattr(2) in libc, though <sys/xattr.h> is outside Swift's Glibc/Musl modules
// (matching Sources/VibePlatform/RecordExtent.swift).
@_silgen_name("fgetxattr")
private func keepFgetxattr(_ fd: Int32, _ name: UnsafePointer<CChar>, _ value: UnsafeMutableRawPointer?, _ size: Int) -> Int

extension Keep.Files {
    /// Whether the file `fd` names carries an extended ACL (`system.posix_acl_access`, `system.posix_acl_default`, or
    /// `system.nfs4_acl`): mode bits alone don't show ACL grants. Returns `false` only when each attribute is absent
    /// (`ENODATA`) or unsupported by the filesystem (`ENOTSUP`/`EOPNOTSUPP`); returns `nil` (fail-closed) on any
    /// other error.
    public static func hasExtendedACL(_ fd: Int32) -> Bool? {
        for name in ["system.posix_acl_access", "system.posix_acl_default", "system.nfs4_acl"] {
            let (length, code): (Int, Int32) = name.withCString { pointer in
                while true {
                    let n = keepFgetxattr(fd, pointer, nil, 0)
                    if n < 0 && errno == EINTR { continue }
                    return (n, n < 0 ? errno : 0)
                }
            }
            if length >= 0 { return true }
            if code == ENODATA || code == ENOTSUP || code == EOPNOTSUPP { continue }
            return nil
        }
        return false
    }
}
#endif
