import Foundation
import Testing
@testable import VibeCore

/// `vibeswitcher nodes helper-digest` (the two-node design, "The root helper": the Linux tools' expected SHA-256 is
/// compiled into the Mac's signed command line): the compiled digests are the checkout's own five files', in the
/// order linuxhost's setup line prints the staged ones, so the user compares line by line.
struct HelperDigestTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Stale: the checked-in digests are what scripts/endpoint-digests.sh makes of scripts/endpoint/ today.
    @Test func theCompiledDigestsAreTheCheckoutsFiles() throws {
        #expect(Set(EndpointSetup.digests.keys) == Set(EndpointSetup.files.map(\.name)))
        for file in EndpointSetup.files {
            let bytes = try Data(contentsOf: Self.repo.appendingPathComponent("scripts/endpoint/\(file.name)"))
            #expect(EndpointSetup.digests[file.name] == BuildInfo.sha256(of: bytes),
                    "\(file.name): EndpointToolDigests.generated.swift is stale: run scripts/endpoint-digests.sh")
        }
    }

    /// All five, in the setup line's order, each as `sha256sum` writes it: what the staged files' lines are held beside.
    @Test func theFiveArePrintedInTheSetupLinesOrder() throws {
        let printed = try #require(EndpointSetup.digestLines)
        let lines = printed.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(printed.hasSuffix("\n") && lines.count == 6 && lines.last == "")
        #expect(lines.dropLast().map { String($0.dropFirst(66)) } == ["vibeswitcher-trust", "vibeswitcher-endpoint-update", "vibeswitcher-endpoint-guard",
                                                                    "vibeswitcher-endpoint-guard.service", "vibeswitcher-endpoint-guard.timer"])
        for (line, file) in zip(lines, EndpointSetup.files) {
            #expect(line == "\(EndpointSetup.digests[file.name] ?? "")  \(file.name)")
            #expect(TrustFile.isFingerprint(String(line.prefix(64))))
        }
        // The setup line hashes the staged copies in the same order and names this command.
        let script = EndpointSetup.script(tools: false)
        #expect(script.contains("for f in \(EndpointSetup.files.map(\.name).joined(separator: " ")); do /usr/bin/sha256sum"))
        #expect(script.contains("vibeswitcher nodes helper-digest"))
    }

    /// The generator's own run gives the checked-in file, byte for byte.
    @Test func theGeneratorWritesTheCheckedInFile() async throws {
        let scratch = Scratch()
        let out = scratch.url("digests")
        let script = Self.repo.appendingPathComponent("scripts/endpoint-digests.sh").path
        let status: Int32 = try await offPool {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [script, "--out", out.path]
            process.standardOutput = FileHandle(forWritingAtPath: "/dev/null")
            try process.run()
            guard waitForEnd(process) else { throw CocoaError(.executableLoad) }
            return process.terminationStatus
        }
        #expect(status == 0)
        let fresh = try Data(contentsOf: out)
        let checkedIn = try Data(contentsOf: Self.repo.appendingPathComponent("Sources/VibeCore/V2/Nodes/EndpointToolDigests.generated.swift"))
        #expect(fresh == checkedIn, "EndpointToolDigests.generated.swift is stale: run scripts/endpoint-digests.sh")
    }
}
