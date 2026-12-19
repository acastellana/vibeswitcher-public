import Foundation
import Testing
@testable import VibeCore
@testable import VibeHost

/// The seals' test seams (`HostHardening.takesSealSeams`): a scratch host's test sets a `.user` seal's life and steps the
/// seals' clock on (`--test-user-seal-life`, `--test-vault-clock`); the user's host and a checked node host take neither,
/// on both platforms (a seal tells the user's answer from a copy put back: no seam of its life reaches a host of theirs).
struct SealSeamsTests {
    private let scratch = Scratch()

    @Test func onlyAScratchHostTakesTheSealSeams() throws {
        let clock = scratch.url("clock")
        try "100".write(to: clock, atomically: true, encoding: .utf8)
        let given = ["--log", "l", HostHardening.sealLifeFlag, "9", HostHardening.vaultClockFlag, clock.path]
        // The user's host (its own lock) and a checked node host: neither, whatever they are given.
        for (owns, checked) in [(true, false), (false, true), (true, true)] {
            #expect(!HostHardening.takesSealSeams(ownsLaunchers: owns, checkedNode: checked))
            #expect(HostHardening.sealLife(in: given, ownsLaunchers: owns, checkedNode: checked) == nil, "\(owns) \(checked)")
            #expect(HostHardening.vaultClock(in: given, ownsLaunchers: owns, checkedNode: checked) == nil, "\(owns) \(checked)")
        }
        // A scratch host: both.
        #expect(HostHardening.sealLife(in: given, ownsLaunchers: false, checkedNode: false) == 9)
        let stepped = try #require(HostHardening.vaultClock(in: given, ownsLaunchers: false, checkedNode: false))
        let before = Date().timeIntervalSince1970
        let read = stepped()
        #expect(read >= before + 100 && read <= Date().timeIntervalSince1970 + 100, "\(read - before)")
        // Without the flags, or with a clock that isn't an absolute path: none.
        #expect(HostHardening.sealLife(in: ["--log", "l"], ownsLaunchers: false, checkedNode: false) == nil)
        #expect(HostHardening.vaultClock(in: ["--log", "l"], ownsLaunchers: false, checkedNode: false) == nil)
        #expect(HostHardening.vaultClock(in: [HostHardening.vaultClockFlag, "clock"], ownsLaunchers: false, checkedNode: false) == nil)
    }

    /// The clock file is read at each call: a test steps it on while the host runs; missing or not a number, no offset.
    @Test func theClockFollowsItsFile() throws {
        let clock = scratch.url("clock")
        let stepped = try #require(HostHardening.vaultClock(in: [HostHardening.vaultClockFlag, clock.path], ownsLaunchers: false, checkedNode: false))
        let wall = { Date().timeIntervalSince1970 }
        var before = wall()
        var read = stepped()
        #expect(read >= before && read <= wall(), "missing: the wall clock")
        try "3600\n".write(to: clock, atomically: true, encoding: .utf8)
        before = wall()
        read = stepped()
        #expect(read >= before + 3600 && read <= wall() + 3600, "\(read - before)")
        for junk in ["soon", "nan", "inf", ""] {
            try junk.write(to: clock, atomically: true, encoding: .utf8)
            before = wall()
            read = stepped()
            #expect(read >= before && read <= wall(), "\(junk): \(read - before)")
        }
    }
}
