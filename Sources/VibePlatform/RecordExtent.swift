import Foundation

extension Platform.Files {
    /// The committed ciphertext extent on an already opened Mac vault inode.
    public static func recordExtent(_ fd: Int32) throws -> Data? {
        var data = Data(count: 16)
        #if canImport(Darwin)
        let count = data.withUnsafeMutableBytes { fgetxattr(fd, "dev.vibeswitcher.record.extent", $0.baseAddress, 16, 0, 0) }
        if count < 0, errno == ENOATTR { return nil }
        #else
        let count = data.withUnsafeMutableBytes { recordGetAttribute(fd, "user.dev.vibeswitcher.record.extent", $0.baseAddress, 16) }
        if count < 0, errno == ENODATA { return nil }
        #endif
        guard count == 16 else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }
    public static func commitRecordExtent(_ data: Data, fd: Int32) throws {
        #if canImport(Darwin)
        guard data.count == 16, data.withUnsafeBytes({ fsetxattr(fd, "dev.vibeswitcher.record.extent", $0.baseAddress, 16, 0, 0) }) == 0 else { throw CocoaError(.fileWriteUnknown) }
        #else
        guard data.count == 16, data.withUnsafeBytes({ recordSetAttribute(fd, "user.dev.vibeswitcher.record.extent", $0.baseAddress, 16, 0) }) == 0 else { throw CocoaError(.fileWriteUnknown) }
        #endif
    }
}

#if os(Linux)
// glibc and musl export these libc functions. Shared model tests use scratch inodes only.
@_silgen_name("fgetxattr") private func recordGetAttribute(_ fd: Int32, _ name: UnsafePointer<CChar>, _ bytes: UnsafeMutableRawPointer?, _ size: Int) -> Int
@_silgen_name("fsetxattr") private func recordSetAttribute(_ fd: Int32, _ name: UnsafePointer<CChar>, _ bytes: UnsafeRawPointer?, _ size: Int, _ flags: Int32) -> Int32
#endif
