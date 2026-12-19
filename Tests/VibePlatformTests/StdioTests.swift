import Foundation
import Testing
import VibePlatform

/// `Platform.Stdio`: a failed write says false and never traps; a log past its limit is rotated, at a start by its
/// name and while running through the descriptor that appends to it. Files are a test's own, in the run's scratch folder.
struct StdioTests {
    /// A descriptor every write to fails: /dev/full (ENOSPC, what a full disk does to a log) where there is one; the Mac
    /// has none, so there a pipe whose reader has gone, without SIGPIPE (EPIPE). Nil when neither can be made.
    static func failingWrites() -> Int32? {
        if FileManager.default.fileExists(atPath: "/dev/full") {
            let fd = open("/dev/full", O_WRONLY | O_CLOEXEC)
            return fd >= 0 ? fd : nil
        }
        var fds: [Int32] = [-1, -1]
        guard Sys.pipeClosedOnExec(&fds) == 0 else { return nil }
        close(fds[0])
        Platform.Sockets.noSigPipe(fds[1])
        return fds[1]
    }

    /// Every write fails (`failingWrites`). `FileHandle.write(_:)` traps there.
    @Test func aWriteToAFullDeviceSaysFalseAndReturns() throws {
        let fd = try #require(Self.failingWrites(), "no descriptor that fails its writes: errno \(errno)")
        defer { close(fd) }
        #expect(!Platform.Stdio.write(fd, Data("a line\n".utf8)))
        #expect(Platform.Stdio.write(fd, Data()))
    }

    /// More than the pipe holds, so the write goes on as its reader reads: every byte arrives, in order. On Linux through a
    /// pipe of one page, as small as a new one may be there (`throughPipe`), where 10,000 bytes are more than it holds too.
    @Test(arguments: [10_000, 200_000]) func aWriteToAPipeWritesEveryByte(count: Int) async throws {
        let data = Data((0..<count).map { UInt8($0 % 251) })
        let sent = try await Self.sent(data)
        #expect(sent.wrote)
        #expect(sent.read == data)
    }

    /// The same write with nobody reading until it returns, as a test that reads afterwards has it: it blocks, and its
    /// test hears so and goes on, the write ended (false, its reader gone), instead of holding the whole run.
    @Test func aWriteNobodyReadsFailsItsTestAndEnds() async throws {
        let stuck = await #expect(throws: StuckPipe.self) {
            try await Self.sent(Data(count: 200_000), readingMeanwhile: false, within: 0.5)
        }
        #expect(stuck?.ended == "false" && stuck?.read == 0, "\(stuck?.description ?? "not stuck")")
    }

    static func sent(_ data: Data, readingMeanwhile: Bool = true, within limit: TimeInterval = hangGuard) async throws -> (wrote: Bool, read: Data) {
        try await TestScriptLinuxTests.offPool {
            Result { try throughPipe(room: 4_096, within: limit, readingMeanwhile: readingMeanwhile) { Platform.Stdio.write($0, data) } }
        }.get()
    }

    @Test func rotateMovesOnlyALogPastItsLimit() throws {
        let folder = try TestScriptLinuxTests.scratch("stdio")
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = folder.appendingPathComponent("host.log").path
        try Data(repeating: 0x61, count: 100).write(to: URL(fileURLWithPath: log))
        #expect(!Platform.Stdio.rotate(path: log, limit: 100))
        #expect(FileManager.default.fileExists(atPath: log))
        try Data(repeating: 0x62, count: 101).write(to: URL(fileURLWithPath: log))
        #expect(Platform.Stdio.rotate(path: log, limit: 100))
        #expect(!FileManager.default.fileExists(atPath: log))
        #expect(try Data(contentsOf: URL(fileURLWithPath: log + ".1")).count == 101)
        #expect(!Platform.Stdio.rotate(path: log, limit: 100), "nothing there")
    }

    /// The descriptor two processes append to (a host and its server child): past the limit its bytes go to `.1` and the
    /// file is emptied in place, so the next write starts it again, through the same descriptor.
    @Test func capErrorKeepsOneCopyAndEmptiesTheFileInPlace() throws {
        let folder = try TestScriptLinuxTests.scratch("stdio")
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = folder.appendingPathComponent("host.log").path
        let fd = open(log, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        try #require(fd >= 0)
        defer { close(fd) }
        #expect(Platform.Stdio.write(fd, Data(repeating: 0x61, count: 50)))
        #expect(!Platform.Stdio.capError(fd, path: log, limit: 100), "under the limit")
        #expect(Platform.Stdio.write(fd, Data(repeating: 0x62, count: 60)))
        #expect(Platform.Stdio.capError(fd, path: log, limit: 100))
        #expect(try Data(contentsOf: URL(fileURLWithPath: log + ".1")) == Data(repeating: 0x61, count: 50) + Data(repeating: 0x62, count: 60))
        #expect(Platform.Stdio.write(fd, Data("next\n".utf8)))
        #expect(try String(contentsOfFile: log, encoding: .utf8) == "next\n", "written from the start again")
    }

    /// Only the file the detached start named (its device and inode): standard error on any other file, a test's own
    /// output or a user's `2>>file`, is never emptied, however large.
    @Test func capErrorLeavesAnyOtherFile() throws {
        let folder = try TestScriptLinuxTests.scratch("stdio")
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = folder.appendingPathComponent("host.log").path, other = folder.appendingPathComponent("test-output").path
        let fd = open(other, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        try #require(fd >= 0)
        defer { close(fd) }
        #expect(Platform.Stdio.write(fd, Data(repeating: 0x61, count: 200)))
        FileManager.default.createFile(atPath: log, contents: Data())
        #expect(!Platform.Stdio.capError(fd, path: log, limit: 100))
        #expect(!Platform.Stdio.capError(fd, path: folder.appendingPathComponent("absent").path, limit: 100))
        #expect(try Data(contentsOf: URL(fileURLWithPath: other)).count == 200)
    }

    /// A file not opened to append is left alone: emptied, its writer would go on at its old offset.
    @Test func capErrorLeavesAFileNotOpenedToAppend() throws {
        let folder = try TestScriptLinuxTests.scratch("stdio")
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = folder.appendingPathComponent("plain.log").path
        let fd = open(log, O_WRONLY | O_CREAT | O_CLOEXEC, 0o600)
        try #require(fd >= 0)
        defer { close(fd) }
        #expect(Platform.Stdio.write(fd, Data(repeating: 0x61, count: 200)))
        #expect(!Platform.Stdio.capError(fd, path: log, limit: 100))
        #expect(!FileManager.default.fileExists(atPath: log + ".1"))
    }
}
