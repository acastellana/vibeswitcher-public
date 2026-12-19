import Foundation
import Testing
@testable import VibeCore
@testable import VibeHost

/// A checked node host's server child, end to end (the Mac spec's "Phase 1's steps 10 and 11"): an in-process host
/// holding a checked start (`Config.checkedNode`, made by hand as `MacCheckedStartTests` makes one: `isCheckedMacNode`
/// is off) starts a hardened copy of the built server on a scratch root (`--root`, never `--node`: a node server's root
/// is the account's) with the record injected (`ServerChild.checkedRecord`); the child proves itself, gets its
/// connector by the handout, judges the host by it, and asks for an app connection through it. Mac only.
@Suite(.enabled(if: Platform.ChildProof.isAvailable, "the Mac's child proof: Mach messages"), .serialized, hostTestLimit)
struct CheckedServerChildTests {
    let scratch = Scratch()

    final class Scene: @unchecked Sendable {
        var host: TestHost!
        var child: ServerChild?
        var log = ""
        var server = ""
        var row = NodePins.Build(commit: "", host: Data(), server: Data(), cli: Data())
        func said() -> String { (try? String(contentsOfFile: log, encoding: .utf8)) ?? "" }
        /// The pids the log says were proven, in order.
        func proven() -> [pid_t] {
            said().components(separatedBy: "\n").filter { $0.contains(", proven (") }
                .compactMap { $0.components(separatedBy: "server child pid ").last?.split(separator: " ").first.flatMap { pid_t(String($0)) } }
        }
    }

    /// The host and its server's copy; `record`: the record as the host reads it before each start (default: the row).
    func scene(record: ((NodePins.Build) -> Result<NodePins, NodePins.Refused>)? = nil) throws -> Scene {
        let root = URL(fileURLWithPath: shortScratchRoot).appendingPathComponent("vsc-\(UUID().uuidString.prefix(6))")
        scratch.adopt(root)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("home"), withIntermediateDirectories: true)
        let scene = Scene()
        scene.server = root.appendingPathComponent("server/vibeswitcher-server").path
        let built = (hostLauncher as NSString).deletingLastPathComponent + "/" + BuildInfo.server
        try #require(FileManager.default.fileExists(atPath: built), "the built server isn't beside the host: \(built)")
        let serverCode = try ProofImpostor.hardenedCopy(of: built, at: scene.server, identifier: "dev.vibeswitcher.test.proof.server")
        scene.row = NodePins.Build(commit: "c0ffee0", host: Data(repeating: 0x5a, count: 20), server: serverCode, cli: Data(repeating: 0x5b, count: 20))
        let row = scene.row
        ServerChild.checkedRecord = record.map { make in { make(row) } } ?? { .success(NodePins(uid: getuid(), builds: [row])) }
        scene.log = root.appendingPathComponent("host.log").path
        scene.host = try TestHost(log: scene.log, checkedNode: HostImages.CheckedNode(build: row, serverPath: scene.server, server: serverCode),
                                  socket: root.appendingPathComponent("host.sock").path)
        let launch = ServerChild.Launch(image: scene.server, socketPath: scene.host.socket,
                                        arguments: ["--root", root.path, "--node-root", root.path],
                                        environment: ["HOME": root.appendingPathComponent("home").path, "PATH": "/usr/bin:/bin",
                                                      "TMPDIR": scratchRoot.path, "VIBESWITCHER_HOME": root.path,
                                                      // Not one of a server child's names: left out of its spawn.
                                                      "SSH_AUTH_SOCK": "/nonexistent"])
        scene.child = ServerChild.start(launch, server: scene.host.server)
        return scene
    }

    func end(_ scene: Scene) {
        scene.child?.stop()
        ServerChild.checkedRecord = { NodePins.read() }
    }

    /// The checked host's child is proven before it has a connector, and then is the app through it. Red before: the
    /// child was spawned holding its connector, answered on the pid and the file's cdhash read before the spawn.
    @Test func aCheckedHostsServerChildIsProvenBeforeItsConnector() async throws {
        let scene = try scene()
        defer { end(scene) }
        #expect(await eventually(timeout: 120) { scene.said().contains("app connection made through connector") }, "\(scene.said())")
        let said = scene.said()
        let proven = try #require(said.range(of: ", proven ("), "\(said)")
        let connection = try #require(said.range(of: "app connection made through connector"))
        #expect(proven.lowerBound < connection.lowerBound)
        #expect(!said.contains("its cdhash checked, connector"), "a child started the old way")
        #expect(!said.contains("refused an app connection"), "\(said)")
    }

    /// After a switch's end of the child (`endForHandover`) and its start again (`resumeAfterHandover`, as a failed
    /// switch, or the new image's start, makes one), the server is a new process, proven again before its connector.
    @Test func afterASwitchTheServerIsStartedAndProvenAgain() async throws {
        let scene = try scene()
        defer { end(scene) }
        #expect(await eventually(timeout: 120) { scene.proven().count == 1 }, "\(scene.said())")
        let first = try #require(scene.proven().first)
        let child = try #require(scene.child)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            scene.host.server.queue.async {
                #expect(child.endForHandover() == first)
                child.resumeAfterHandover()
                done.resume()
            }
        }
        #expect(await eventually(timeout: 120) { scene.proven().count == 2 }, "\(scene.said())")
        let second = try #require(scene.proven().last)
        #expect(second != first)
        #expect(kill(first, 0) != 0, "the first child runs on")
    }

    @Test func unreadyTargetLeavesTheProvenServerChildServing() async throws {
        let scene = try scene()
        defer { end(scene) }
        try #require(await eventually(timeout: 120) { scene.said().contains("app connection made through connector") })
        let before = try #require(scene.child?.pid)
        let target = scratch.url("unready-target").path
        try installProgram(hostLauncher, atPath: target)
        let pinned = try MacKeeperHandoverTests.sign(target, "dev.vibeswitcher.test.keeper.unready")
        let host = scene.host.server
        let answer: HostEvent = await withCheckedContinuation { done in
            host.queue.async {
                host.handoverKey = SymmetricKey(size: .bits256)
                host.handOverThroughKeeper(to: target, expected: pinned) { done.resume(returning: $0) }
            }
        }
        guard case .error = answer else { Issue.record("accepted an unready target"); return }
        #expect(scene.child?.pid == before)
        let (_, _, _, _, _, pid, _) = try await TestClient.welcomed(scene.host.socket, appKey: scene.host.appKey)
        #expect(pid == getpid())
    }

    /// A record that no longer pins this host's build's server starts no child, and says why.
    @Test func aCheckedHostWhoseRecordNoLongerPinsItsServerStartsNoChild() async throws {
        let scene = try scene(record: { row in
            var other = row
            other.server = Data(repeating: 0x77, count: 20)
            return .success(NodePins(uid: getuid(), builds: [other]))
        })
        defer { end(scene) }
        #expect(await eventually(timeout: 60) { scene.said().contains("the node's record no longer pins this server") }, "\(scene.said())")
        #expect(scene.proven().isEmpty)
        #expect(!scene.said().contains("app connection made through connector"))
    }
}
