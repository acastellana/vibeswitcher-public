import Foundation
import Testing
import VibePlatform

/// `Platform.Files.hasExtendedACL` and `Platform.Files.readRootRecord`: plain files have no extended ACL, invalid
/// descriptors fail closed (`nil`), symlinks/unsafe paths are refused, and Linux POSIX ACLs are detected via fgetxattr.
struct RootRecordTests {
    @Test func hasExtendedACLReturnsFalseForPlainFileAndNilForBadDescriptor() throws {
        let folder = try TestScriptLinuxTests.scratch("root-record")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("plain")
        try Data("hello".utf8).write(to: file)
        let fd = Sys.open(file.path, O_RDONLY | O_CLOEXEC)
        try #require(fd >= 0)
        defer { Sys.close(fd) }
        #expect(Platform.Files.hasExtendedACL(fd) == false)
        // Invalid descriptor must fail closed (nil, never false).
        #expect(Platform.Files.hasExtendedACL(-1) == nil)
    }

    @Test func readRootRecordRejectsSymlinksAndBadPaths() throws {
        let folder = try TestScriptLinuxTests.scratch("root-record-paths")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("record")
        try Data("ok".utf8).write(to: file)
        let link = folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: file.path)

        for bad in [[], [""], [".."], ["record\0tail"], ["link"]] {
            let result = Platform.Files.readRootRecord(bad, base: folder.path, maxBytes: 1024, owner: { _, _ in getuid() })
            guard case .failure = result else {
                Issue.record("expected refusal for \(bad)")
                continue
            }
        }
    }

    #if os(Linux)
    @Test func hasExtendedACLDetectsPosixACLOnLinux() async throws {
        let setfacl = "/usr/bin/setfacl"
        guard FileManager.default.isExecutableFile(atPath: setfacl) else { return }
        let folder = try TestScriptLinuxTests.scratch("root-record-acl")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("record")
        try Data("secret".utf8).write(to: file)
        let ran = try await TestScriptLinuxTests.run(setfacl, ["-m", "u:\(getuid()):rw", file.path])
        // Some container/tmpfs filesystems don't enable POSIX ACLs; only assert when setfacl succeeded.
        guard ran.status == 0 else { return }
        let fd = Sys.open(file.path, O_RDONLY | O_CLOEXEC)
        try #require(fd >= 0)
        defer { Sys.close(fd) }
        #expect(Platform.Files.hasExtendedACL(fd) == true)
    }
    #endif
}
