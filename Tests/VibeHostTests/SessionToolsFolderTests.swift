import Foundation
import Testing
@testable import VibeCore
@testable import VibeHost

/// Two builds A and B installed in a scratch builds folder (`<dir>/builds/<commit>`), each with a `Resources/bin` of
/// stub tools: A's `vs-heavy` and `vs-ask`, B's the same and a `vs-show` A lacks (linuxhost, 2026-11-30: a lead started
/// on 50ba647d, whose tools were vs-ask, vs-heavy and vs-shell, got `vs-show: command not found` after the node was
/// updated to 2371e282). Each stub says its build: "B vs-show". `current` names A, as an install leaves it.
struct ToolBuilds {
    static let aCommit = String(repeating: "a", count: 40)
    static let bCommit = String(repeating: "b", count: 40)

    let dir: String
    /// The builds folder, its links followed (what the host reads `--node-root`'s parent as).
    let prefix: String
    let a: String
    let b: String

    /// `installed`: each build's `bin/` holds the host and server as `InstalledBuild` lays them out (a scratch host's
    /// switch hands over to them); else only the tools.
    init(installed: Bool = false) throws {
        dir = "\(shortScratchRoot)/vstf-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: dir + "/builds", withIntermediateDirectories: true)
        prefix = SandboxPolicy.resolved(dir + "/builds")
        a = prefix + "/" + Self.aCommit
        b = prefix + "/" + Self.bCommit
        if installed {
            let binary = try #require(Bundle.main.executablePath)
            _ = try InstalledBuild(in: prefix, Self.aCommit, server: binary)
            _ = try InstalledBuild(in: prefix, Self.bCommit, appending: "\n", server: binary, serverAppending: "\n")
        }
        for (folder, name, tools) in [(a, "A", ["vs-heavy", "vs-ask"]), (b, "B", ["vs-heavy", "vs-ask", "vs-show"])] {
            try FileManager.default.createDirectory(atPath: folder + "/Resources/bin", withIntermediateDirectories: true)
            for tool in tools { try installScript("#!/bin/sh\necho '\(name) \(tool)'\n", atPath: folder + "/Resources/bin/" + tool) }
        }
        try point(at: Self.aCommit)
    }

    /// `current` moved to `commit` as the switch's follow-up and the installer move it: a relative link made beside it
    /// and renamed over it.
    func point(at commit: String) throws {
        let temporary = prefix + "/.current.\(UUID().uuidString.prefix(8)).tmp"
        try FileManager.default.createSymbolicLink(atPath: temporary, withDestinationPath: commit)
        guard rename(temporary, prefix + "/current") == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    /// The build's own tool `name`, its links followed.
    func tool(_ name: String, of build: String) -> String { SandboxPolicy.resolved(build + "/Resources/bin/" + name) }

    func remove() { try? FileManager.default.removeItem(atPath: dir) }

    /// `/bin/sh -c script` in exactly `environment`: its status and what it wrote.
    static func run(_ script: String, in environment: [String: String]) async throws -> (status: Int32, output: String) {
        try await offPool { try runNow(script, in: environment) }
    }

    static func runNow(_ script: String, in environment: [String: String]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: output, as: UTF8.self))
    }

    /// The file `name` resolves to by PATH in `environment`, its links followed; nil when none.
    static func found(_ name: String, in environment: [String: String]) async throws -> String? {
        let ran = try await run("command -v \(name)", in: environment)
        let path = ran.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return ran.status == 0 && path.hasPrefix("/") ? SandboxPolicy.resolved(path) : nil
    }
}

struct SessionToolsFolderTests {
    /// A Linux node's session environment for a host on the build at `nodeRoot`, as `vibeswitcher-host` makes it
    /// (`HostImages.folders`' command folder, last on PATH), read on the Mac too.
    static func sessionEnvironment(nodeRoot: String) -> [String: String] {
        let folders = HostImages.folders(arguments: ["vibeswitcher-host", HostImages.nodeFlag, HostImages.nodeRootFlag, nodeRoot],
                                         executable: "/nonexistent/bin/vibeswitcher-host", linux: true)
        return HostImages.sessionEnvironment(["PATH": "/usr/bin:/bin"], adding: folders.commandFolder, last: true)
    }

    /// A session's environment made by the host on build A finds the tools of the build `current` names whenever it
    /// runs one: on A no `vs-show` (127) and A's `vs-ask`; once `current` is moved to B (the switch), B's `vs-show` and
    /// `vs-ask`, by the files they resolve to; once it is moved back (`vs switch` to A), A's again. A session made by
    /// the host on B (one started after the switch) gets the same.
    @Test func aRunningSessionFindsTheToolsOfTheBuildCurrentNames() async throws {
        let builds = try ToolBuilds()
        defer { builds.remove() }
        let onA = Self.sessionEnvironment(nodeRoot: builds.a)
        #expect(try await ToolBuilds.run("vs-show", in: onA).status == 127)
        #expect(try await ToolBuilds.found("vs-show", in: onA) == nil)
        #expect(try await ToolBuilds.found("vs-ask", in: onA) == builds.tool("vs-ask", of: builds.a))

        try builds.point(at: ToolBuilds.bCommit)
        let onB = Self.sessionEnvironment(nodeRoot: builds.b)
        for (environment, which) in [(onA, "started on A"), (onB, "started on B")] {
            let ran = try await ToolBuilds.run("vs-show", in: environment)
            #expect(ran.status == 0 && ran.output == "B vs-show\n", "\(which): \(ran) PATH=\(environment["PATH"] ?? "")")
            #expect(try await ToolBuilds.found("vs-show", in: environment) == builds.tool("vs-show", of: builds.b), "\(which)")
            #expect(try await ToolBuilds.found("vs-ask", in: environment) == builds.tool("vs-ask", of: builds.b), "\(which)")
        }

        try builds.point(at: ToolBuilds.aCommit)
        for (environment, which) in [(onA, "started on A"), (onB, "started on B")] {
            #expect(try await ToolBuilds.run("vs-show", in: environment).status == 127, "\(which)")
            #expect(try await ToolBuilds.found("vs-ask", in: environment) == builds.tool("vs-ask", of: builds.a), "\(which)")
        }
    }
}

// MARK: A scratch node's session across a real switch

extension ServerChildTests {
    /// The symptom end to end on a scratch node: a host on build A (`--node-root`, `--install-root`, its server child
    /// the helper, standing in for the app) starts a session; the helper asks the host to hand over to B's image (what
    /// `vs switch` and `update` ask), and `current` is moved to B as the follow-up moves it. The session started on A
    /// then runs B's `vs-show` (before the fix: `command not found`, 127, its PATH holding A's own `Resources/bin`), and
    /// so does a session started after the switch; switched back to A (a second handover, `current` moved back), both
    /// find A's tools again and no `vs-show`.
    @Test(.enabled(if: !Platform.CodeIdentity.isAvailable, "Linux's node host: --node-root, installed builds, its server child"))
    func aSessionStartedBeforeASwitchRunsTheNewBuildsTools() async throws {
        let builds = try ToolBuilds(installed: true)
        defer { builds.remove() }
        let binary = try #require(Bundle.main.executablePath)
        let host = try await ServerChildHost(actions: ["sleep"], extra: ["--install-root", builds.prefix, "--node-root", builds.a], server: binary)
        defer { host.stop() }
        let first = try #require(await host.firstHelper(), "\(host.said)")

        // Each session: its PATH, then a round of answers each time its go file is there.
        func script(_ name: String) throws -> (path: String, out: String) {
            let out = host.dir + "/" + name
            try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
            let path = out + ".sh"
            try installScript("""
                out='\(out)'
                printf '%s\\n' "$PATH" > "$out/path.partial" && mv "$out/path.partial" "$out/path"
                for n in 1 2 3; do
                    while [ ! -e "$out/go$n" ]; do sleep 0.05; done
                    { vs-show; echo "rc=$?"; command -v vs-show; command -v vs-ask; } > "$out/round$n.partial" 2>&1
                    mv "$out/round$n.partial" "$out/round$n"
                done
                exec sleep 3600
                """, atPath: path)
            return (path, out)
        }
        func round(_ n: Int, of out: String) async throws -> [String] {
            FileManager.default.createFile(atPath: "\(out)/go\(n)", contents: nil)
            try #require(await eventually(timeout: 60) { FileManager.default.fileExists(atPath: "\(out)/round\(n)") }, "\(host.said)")
            return try String(contentsOfFile: "\(out)/round\(n)", encoding: .utf8).split(separator: "\n").map(String.init)
        }
        func resolved(_ line: String?) -> String? { line.map(SandboxPolicy.resolved) }

        // The session started on A, and one the next helper (B's server, after the switch) starts at its own start.
        let early = try script("early"), late = try script("late")
        let actions = try FirstHelperActions(host)
        defer { actions.close() }
        try host.replaceActions(["call spawn-run \(host.dir)/work \(late.path)"])
        try actions.send("call spawn-run \(host.dir)/work \(early.path)")
        #expect(await eventually(timeout: 60) { host.lines(of: first).contains("spawn-run ok") }, "\(host.results)\n\(host.said)")
        #expect(await eventually(timeout: 60) { FileManager.default.fileExists(atPath: early.out + "/path") }, "\(host.said)")
        let earlyPath = (try? String(contentsOfFile: early.out + "/path", encoding: .utf8)) ?? ""
        let a = try await round(1, of: early.out)
        #expect(a.first?.contains("vs-show") == true && a.contains("rc=127"), "\(a)")
        #expect(resolved(a.last) == builds.tool("vs-ask", of: builds.a), "\(a)")

        // The switch to B: the handover, then `current`.
        try actions.send("handover \(builds.b + "/bin/" + BuildInfo.host)")
        #expect(await eventually(timeout: 60) { host.lines(of: first).contains("handover ok") }, "\(host.results)\n\(host.said)")
        #expect(await eventually(timeout: 60) { host.said.contains("took over") }, "\(host.said)")
        #expect(!host.said.contains("couldn't take over"), "\(host.said)")
        try builds.point(at: ToolBuilds.bCommit)
        let b = try await round(2, of: early.out)
        #expect(b.first == "B vs-show" && b.contains("rc=0"), "the session started on A, PATH=\(earlyPath): \(b)")
        #expect(resolved(b.dropFirst(2).first) == builds.tool("vs-show", of: builds.b), "\(b)")
        #expect(resolved(b.last) == builds.tool("vs-ask", of: builds.b), "\(b)")

        // The session started after the switch, by B's server child.
        #expect(await eventually(timeout: 60) { host.started.count >= 2 }, "\(host.results)\n\(host.said)")
        let second = try #require(host.started.dropFirst().first)
        #expect(await eventually(timeout: 60) { host.lines(of: second.pid).contains("spawn-run ok") }, "\(host.results)\n\(host.said)")
        _ = try await round(1, of: late.out)
        let lateB = try await round(2, of: late.out)
        #expect(lateB.first == "B vs-show" && resolved(lateB.dropFirst(2).first) == builds.tool("vs-show", of: builds.b), "\(lateB)")

        // Back to A (`vs switch` to it): the handover, asked by B's helper, then `current`.
        let back = try FirstHelperActions(host)
        defer { back.close() }
        try back.send("handover \(builds.a + "/bin/" + BuildInfo.host)")
        #expect(await eventually(timeout: 60) { host.lines(of: second.pid).contains("handover ok") }, "\(host.results)\n\(host.said)")
        #expect(await eventually(timeout: 60) { host.said.components(separatedBy: "took over").count >= 3 }, "\(host.said)")
        try builds.point(at: ToolBuilds.aCommit)
        for out in [early.out, late.out] {
            let again = try await round(3, of: out)
            #expect(again.contains("rc=127") && resolved(again.last) == builds.tool("vs-ask", of: builds.a), "\(out): \(again)")
        }
    }
}
