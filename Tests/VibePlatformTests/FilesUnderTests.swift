import Foundation
import Testing
import VibePlatform

/// `Platform.Files.readRegular(in:path:limit:)`: refuses NUL bytes, traversal components, separators, symlinks,
/// and oversized files while reading plain regular files under `root`.
struct FilesUnderTests {
    @Test func readRegularRefusesNulBytesAndUnsafePaths() throws {
        let folder = try TestScriptLinuxTests.scratch("files-under")
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appendingPathComponent("secret.txt")
        try Data("ok".utf8).write(to: target)

        #expect(Platform.Files.readRegular(in: folder.path, path: ["secret.txt"], limit: 1024) == .data(Data("ok".utf8)))

        // NUL bytes in components or root must be refused before reaching C open/openat (no truncation at NUL).
        for bad in [["secret.txt\0ignored"], ["\0"], ["sub\0dir", "secret.txt"], [], [""], ["."], [".."], ["a/b"]] {
            guard case .refused = Platform.Files.readRegular(in: folder.path, path: bad, limit: 1024) else {
                Issue.record("expected refusal for path \(bad)")
                continue
            }
        }
        for badRoot in ["", "\(folder.path)\0ignored"] {
            guard case .refused = Platform.Files.readRegular(in: badRoot, path: ["secret.txt"], limit: 1024) else {
                Issue.record("expected refusal for root \(badRoot)")
                continue
            }
        }

        // Missing file reports absent.
        #expect(Platform.Files.readRegular(in: folder.path, path: ["missing.txt"], limit: 1024) == .absent)

        // Symlink is refused.
        let link = folder.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: target.path)
        guard case .refused = Platform.Files.readRegular(in: folder.path, path: ["link.txt"], limit: 1024) else {
            return _ = Issue.record("expected refusal for symlink")
        }

        // Over limit is refused.
        guard case .refused = Platform.Files.readRegular(in: folder.path, path: ["secret.txt"], limit: 1) else {
            return _ = Issue.record("expected refusal for oversized file")
        }
    }
}
