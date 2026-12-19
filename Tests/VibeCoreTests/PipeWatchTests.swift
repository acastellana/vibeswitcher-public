#if os(Linux)
import Foundation
import Testing

/// The run's pipe watch (`PipeWatch`): what it counts and when it fails the run; and that the helpers that wait for a
/// process give back its pipes, which Foundation on Linux otherwise keeps until the test process ends.
struct PipeWatchTests {
    /// Starts `/bin/echo` on a pipe, reads what it said and waits for it with `wait`: the pipe's number, nothing of it
    /// kept here.
    func pipeOfARun(_ wait: (Process) async -> Bool) async throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/echo")
        process.arguments = ["said"]
        let output = Pipe()
        process.standardOutput = output
        let before = PipeWatch.pipes()
        let descriptor = output.fileHandleForReading.fileDescriptor
        var status = stat()
        try #require(fstat(descriptor, &status) == 0)
        let pipe = "pipe:[\(status.st_ino)]"
        try #require(before.contains(pipe), "the watch doesn't see a pipe this process holds")
        try process.run()
        let said = await offPool { output.fileHandleForReading.readDataToEndOfFile() }
        #expect(said == Data("said\n".utf8))
        #expect(await wait(process), "pid \(process.processIdentifier) still running")
        return pipe
    }

    @Test func aProcessThatExitedGivesItsPipeBack() async throws {
        let pipe = try await pipeOfARun { await exited($0) }
        // Awaited: the thread that read it lets go of its end a moment after it handed over what it read.
        #expect(await eventually(timeout: 30) { !PipeWatch.pipes().contains(pipe) }, "the test process still holds the pipe of a process it waited for")
    }

    @Test func aProcessWaitedForGivesItsPipeBack() async throws {
        let pipe = try await pipeOfARun { await waitForEnd($0) }
        // Awaited: the thread that read it lets go of its end a moment after it handed over what it read.
        #expect(await eventually(timeout: 30) { !PipeWatch.pipes().contains(pipe) }, "the test process still holds the pipe of a process it waited for")
    }

    /// What a child holds is counted too, and what it holds in common with this process once.
    @Test func thePipesOfWhatTheRunStartedCount() async throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        child.arguments = ["-c", "read line"]
        let input = Pipe()
        child.standardInput = input
        try child.run()
        defer { try? input.fileHandleForWriting.close(); await waitForEnd(child) }
        let pid = child.processIdentifier
        #expect(PipeWatch.tree().contains(pid))
        var status = stat()
        try #require(fstat(input.fileHandleForWriting.fileDescriptor, &status) == 0)
        let pipe = "pipe:[\(status.st_ino)]"
        #expect(PipeWatch.pipes(of: pid).contains(pipe) && PipeWatch.pipes().contains(pipe))
    }

    /// Over the bound fails the run, once each time it goes over; at it, never.
    @Test func aRunOverTheBoundFailsOnce() {
        var watch = PipeWatch()
        let looks = [0, 1, 2, 0, 1].map { watch.look(PipeWatch.bound + $0) }
        // At the bound, over it, still over (said once), back at it, over again.
        #expect(looks == [false, true, false, false, true])
        #expect(watch.peak == PipeWatch.bound + 2)
    }
}
#endif
