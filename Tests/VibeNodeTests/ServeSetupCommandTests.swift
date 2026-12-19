import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode
@testable import vibeswitcher_cli

/// `vibeswitcher serve-setup` (the built command line, run as the user runs it) is replaced by linuxhost's endpoint: it
/// no longer prints seamless 5's line (the 127.0.0.1:47831 unit and serve's entry for https port 47830), it says so,
/// and it prints the runbook's and the guide's one line, root's helper turning reads on (`--remove`: off), with the
/// trust file's generation filled in once the endpoint is installed. A scratch node's `--test-root` stands for a Linux
/// node's root folder. (VibeCoreTests' `ServeSetupTests` holds seamless 5's own script; this suite, the command.)
@Suite struct ServeSetupTests {
    private let scratch = Scratch()
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The guide's line after `marker`, whole.
    static func guideLine(_ marker: String) throws -> String {
        let guide = try String(contentsOf: root.appendingPathComponent("docs/guide/v2-try-it.md"), encoding: .utf8)
        let after = try #require(guide.range(of: marker + "\n```sh\n"), "\(marker)")
        let rest = guide[after.upperBound...]
        let end = try #require(rest.range(of: "\n```"))
        return String(rest[..<end.lowerBound])
    }

    func serveSetup(_ arguments: [String], root: URL? = nil) async throws -> CommandRun {
        let folder = scratch.url("node")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("home"), withIntermediateDirectories: true)
        return try await run(commandLine, ["serve-setup"] + arguments + (root.map { ["--test-root", $0.path] } ?? []),
                             environment: scratchEnvironment(folder), limit: 60)
    }

    /// A Linux root folder with the endpoint's updater installed (no trust file yet: generation 0), or none.
    func linuxRoot(endpoint: Bool, trust: String? = nil) throws -> URL {
        let root = scratch.url("root")
        let tools = root.appendingPathComponent(String(EndpointSetup.toolFolder.dropFirst()))
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        if endpoint { try writeClosedOnExec("#!/usr/bin/python3\n", to: root.appendingPathComponent(String(EndpointSetup.updater.dropFirst())), mode: 0o644) }
        if let trust {
            let file = root.appendingPathComponent(TrustFile.components(side: .linux, uid: getuid()).joined(separator: "/"))
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try trust.write(to: file, atomically: true, encoding: .utf8)
        }
        return root
    }

    /// Red first: with the endpoint installed, serve-setup prints root's reads-on line with the trust file's generation,
    /// never the 47830 line; `--remove`, the reads-off line, never seamless 5's removal.
    @Test func itNoLongerPrintsThe47830LineOnceTheEndpointIsInstalled() async throws {
        let root = try linuxRoot(endpoint: true)
        let on = try await serveSetup([], root: root)
        #expect(on.status == 0, "\(on.errors)")
        #expect(on.output == Readers.readAgain(from: 0) + "\n", "\(on.output)")
        let off = try await serveSetup(["--remove"], root: root)
        #expect(off.status == 0, "\(off.errors)")
        #expect(off.output == Readers.readAgain(from: 0).replacingOccurrences(of: "--reads on", with: "--reads off") + "\n", "\(off.output)")
        for ran in [on, off] {
            #expect(!ran.output.contains(ServeSetup.line()) && !ran.output.contains(ServeSetup.line(remove: true)))
            #expect(!ran.output.contains("47830") && !ran.output.contains("47831") && !ran.output.contains("tailscale serve"), "\(ran.output)")
            #expect(ran.errors.contains("is replaced: the hub's endpoint serves your other devices now"), "\(ran.errors)")
        }
        #expect(on.errors.contains("RUNBOOK-two-nodes-live.md, sitting 4") && on.errors.contains("then `vibeswitcher nodes reload`"), "\(on.errors)")
        // The receipt of the real command: the endpoint is installed and its generation read, so the reads change is the
        // one thing to run, in this terminal (--remove: the off line).
        #expect(on.errors.split(separator: "\n").suffix(2).map(String.init) == ["Needs you: Run the reads change " + CLIOutcome.terminal + ".", Readers.readAgain(from: 0)], "\(on.errors)")
        #expect(off.errors.split(separator: "\n").last.map(String.init) == off.output.trimmingCharacters(in: .newlines), "\(off.errors)")
    }

    /// Not installed yet, or the trust file unreadable (here: not root's): the guide's line itself, `<generation>`
    /// unfilled, and what to do about it. Never the 47830 line either.
    @Test func withoutAGenerationItPrintsTheGuidesLine() async throws {
        let guideOn = try Self.guideLine("<!-- serve-setup -->"), guideOff = try Self.guideLine("<!-- serve-setup --remove -->")
        let absent = try linuxRoot(endpoint: false)
        let on = try await serveSetup([], root: absent)
        #expect(on.status == 0 && on.output == guideOn + "\n", "\(on.output)\(on.errors)")
        #expect(on.errors.contains("The endpoint isn't installed here yet: on the Mac, `vibeswitcher nodes setup-line hub <your checkout>` prints its setup line"), "\(on.errors)")
        let off = try await serveSetup(["--remove"], root: absent)
        #expect(off.status == 0 && off.output == guideOff + "\n", "\(off.output)\(off.errors)")
        let unreadable = try linuxRoot(endpoint: true, trust: "vibeswitcher-trust 1\ngeneration 3\n")
        let refused = try await serveSetup([], root: unreadable)
        #expect(refused.status == 0 && refused.output == guideOn + "\n", "\(refused.output)\(refused.errors)")
        #expect(refused.errors.contains("The trust file's generation couldn't be read ("), "\(refused.errors)")
        #expect(![on, off, refused].contains { $0.output.contains("47830") })
        // The receipts of these runs: no endpoint here sends the person to the Mac with a line that asks for the hub's
        // checkout (nothing to remove: no ask); an endpoint whose generation can't be read sends them to read it here.
        #expect(on.errors.split(separator: "\n").suffix(2).map(String.init)
                == ["Needs you: In Terminal.app on the Mac, run this and enter the checkout's full path on the hub.",
                    "(IFS= read -r checkout && vibeswitcher nodes setup-line hub \"$checkout\")"], "\(on.errors)")
        #expect(off.errors.split(separator: "\n").last == "Done: serve-setup completed.", "\(off.errors)")
        #expect(refused.errors.split(separator: "\n").suffix(2).map(String.init)
                == ["Needs you: Read the hub's current trust generation " + CLIOutcome.terminal + ".", "vibeswitcher nodes reload"], "\(refused.errors)")
    }

    /// On this machine as it is (the Mac, or a Linux node without the endpoint): the guide's line, byte for byte.
    @Test func theCommandPrintsTheGuidesLinesByteForByte() async throws {
        let guideOn = try Self.guideLine("<!-- serve-setup -->"), guideOff = try Self.guideLine("<!-- serve-setup --remove -->")
        #expect(guideOn == Readers.readAgain(from: 0).replacingOccurrences(of: "--from 0", with: "--from <generation>"))
        if Platform.Service.manager == .launchd {
            let on = try await serveSetup([])
            #expect(on.status == 0 && on.output == guideOn + "\n", "\(on.output)\(on.errors)")
            #expect(on.errors.hasPrefix("This line is for the hub, run there"), "\(on.errors)")
            let off = try await serveSetup(["--remove"])
            #expect(off.status == 0 && off.output == guideOff + "\n", "\(off.output)\(off.errors)")
        }
    }

    /// `--test-root` is a scratch node's alone: the user's node (no VIBESWITCHER_HOME) refuses it, printing no line.
    @Test func theTestRootIsAScratchNodesFlag() async throws {
        let root = try linuxRoot(endpoint: true)
        var environment = scratchEnvironment(scratch.url("user"))
        environment["VIBESWITCHER_HOME"] = nil
        let ran = try await run(commandLine, ["serve-setup", "--test-root", root.path], environment: environment, limit: 60)
        #expect(ran.status != 0 && ran.output.isEmpty, "\(ran.output)")
        #expect(ran.errors.contains("--test-root is a scratch node's test flag"), "\(ran.errors)")
    }
}
