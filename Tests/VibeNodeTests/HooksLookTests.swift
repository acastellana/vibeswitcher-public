import Foundation
import Testing
@testable import VibeNode

/// `HooksLook`'s hash cache against a stat that can't tell (git's "racy clean" case): Linux stamps files from its coarse
/// clock, so a file rewritten in place with the same size within a tick of a look keeps its whole stat (the server
/// check of 2026-11-30, `HooksOutOfDateTests` red 2 runs in 3). Through the seams: the stat, the clock and the bytes.
struct HooksLookTests {
    /// A look over one fixed stat, its clock and its file's bytes set by the test; `hashes` counts the reads.
    final class Rig: @unchecked Sendable {
        let look = HooksLook()
        var bytes = "one"
        var clock: TimeInterval = 1_000
        var hashes = 0
        let newest: TimeInterval = 1_000
        init() {
            look.statOf = { [unowned self] _ in ("7 42 3 \(self.newest) \(self.newest)", self.newest) }
            look.now = { [unowned self] in self.clock }
            look.hashOf = { [unowned self] _ in
                self.hashes += 1
                return "sha of \(self.bytes)"
            }
        }
    }

    /// The same device, inode, size and times, other bytes, the look made within the timestamp's reach of them: the
    /// next look reads the new bytes, and keeps reading until the entry is older than the margin.
    @Test func aRewriteTheStatCantTellIsHashedAgain() {
        let rig = Rig()
        rig.clock = rig.newest + 0.0005
        #expect(rig.look.sha256("f") == "sha of one")
        rig.bytes = "two"
        #expect(rig.look.sha256("f") == "sha of two", "a racy entry is never kept as clean")
        rig.clock = rig.newest + HooksLook.racyMargin
        #expect(rig.look.sha256("f") == "sha of two")
        #expect(rig.hashes == 3, "hashed again at every look within the margin")
    }

    /// A look made clearly after the file's times keeps its hash: the same stat isn't read again (a debug build's
    /// programs are 70 MB each).
    @Test func anEntryRecordedWellAfterTheFilesTimesIsKept() {
        let rig = Rig()
        rig.clock = rig.newest + HooksLook.racyMargin + 1
        #expect(rig.look.sha256("f") == "sha of one")
        #expect(rig.look.sha256("f") == "sha of one")
        #expect(rig.hashes == 1)
    }

    /// A file time after the look's moment (a clock stepped back) is racy too: hashed again.
    @Test func aFileNewerThanTheLookIsHashedAgain() {
        let rig = Rig()
        rig.clock = rig.newest - 60
        _ = rig.look.sha256("f")
        rig.bytes = "two"
        #expect(rig.look.sha256("f") == "sha of two")
    }
}
