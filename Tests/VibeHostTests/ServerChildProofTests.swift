import Foundation
import Testing
@testable import VibeCore
@testable import VibeHost

/// A checked node host's proof of its server child (the Mac spec's "Phase 1's steps 10 and 11", "Every path, and its
/// test"), at function level with this Mac's real images: the impostor (`ProofImpostor`, a hardened ad hoc C program)
/// plays the code at the server's path, and a second copy of it under another identifier plays the server the record
/// pins, so each case's expected cdhash is a real one and each token a real process's. `ServerChildProof.start` is what
/// `ServerChild` calls; the handout is `Platform.ChildProof.handOut`. Mac only (no Mach messages on Linux).
@Suite(.enabled(if: Platform.ChildProof.isAvailable, "the Mac's child proof: Mach messages"), .serialized, hostTestLimit)
struct ServerChildProofTests {
    let scratch = Scratch()

    /// Two impostor copies, each with a cdhash of its own (`other` plays code at the path, `pinned` the record's server),
    /// a scratch home and a report path.
    final class Scene: @unchecked Sendable {
        var other = ""
        var otherCode = Data()
        var pinned = ""
        var pinnedCode = Data()
        var home = ""
        var report = ""
    }

    func scene() throws -> Scene {
        let folder = scratch.url("vsproof")
        let scene = Scene()
        (scene.other, scene.otherCode) = try ProofImpostor.build(in: folder, name: "other", identifier: "dev.vibeswitcher.test.proof.other")
        (scene.pinned, scene.pinnedCode) = try ProofImpostor.build(in: folder, name: "pinned", identifier: "dev.vibeswitcher.test.proof.pinned")
        #expect(scene.otherCode != scene.pinnedCode)
        scene.home = folder.appendingPathComponent("home").path
        try FileManager.default.createDirectory(atPath: scene.home, withIntermediateDirectories: true)
        scene.report = folder.appendingPathComponent("report").path
        return scene
    }

    /// `spawn` started and judged against `expected`: its outcome, waited for on its own event.
    func outcome(_ spawn: Platform.Spawn, expected: Data, limit: TimeInterval = ServerChildProof.limit) async -> ServerChildProof.Outcome? {
        let queue = DispatchQueue(label: "test.server-child-proof")
        let box = ProofBox<ServerChildProof.Outcome?>(nil)
        let attempt = ServerChildProof.start(spawn, expected: expected, limit: limit, on: queue) { box.set($0) }
        defer { _ = attempt }
        _ = await eventually(timeout: 60) { box.get() != nil }
        return box.get()
    }

    func gone(_ pid: pid_t) async -> Bool { await eventually(timeout: 30) { kill(pid, 0) != 0 } }

    /// The pinned code itself proves: proven, its pid and token named; its handout (a socket pair's end) reaches it, and
    /// the byte it writes on it comes back. The control for the refusals below.
    @Test func thePinnedCodeIsProvenAndItsHandoutReachesIt() async throws {
        let scene = try scene()
        let spawn = ProofImpostor.spawn(scene.pinned, ["prove", "1", scene.report], home: scene.home)
        guard case .proven(let pid, let token, let reply)? = await outcome(spawn, expected: scene.pinnedCode) else {
            Issue.record("not proven: \(ProofImpostor.said(scene.report))")
            return
        }
        defer { kill(pid, SIGKILL); waitpid(pid, nil, 0) }
        #expect(token.pid == pid)
        let (mine, theirs) = try #require(Platform.Sockets.pair(type: Platform.Sockets.stream))
        defer { Sys.close(mine) }
        #expect(Platform.ChildProof.handOut(theirs, role: .server, to: reply) == nil)
        Sys.close(theirs)
        #expect(await eventually(timeout: 30) { ProofImpostor.said(scene.report).contains("handout\n") }, "\(ProofImpostor.said(scene.report))")
        var byte: UInt8 = 0
        #expect(Sys.read(mine, &byte, 1) == 1 && byte == UInt8(ascii: "k"))
    }

    /// Code that isn't the record's server proves itself (the server's file swapped between the host's check and its
    /// spawn): refused by the kernel's record, the child ended, nothing handed out. Red before: the connector was handed
    /// to the spawned pid on the file's cdhash read before the spawn.
    @Test func aServerChildThatIsntThePinnedCodeGetsNoConnector() async throws {
        let scene = try scene()
        let spawn = ProofImpostor.spawn(scene.other, ["prove", "1", scene.report], home: scene.home)
        guard case .refused(let why, let timedOut)? = await outcome(spawn, expected: scene.pinnedCode) else {
            Issue.record("not refused: \(ProofImpostor.said(scene.report))")
            return
        }
        #expect(!timedOut)
        #expect(why.contains("not the server the node's record pins"), "\(why)")
        let pid = try #require(ProofImpostor.pid(in: scene.report))
        #expect(await gone(pid), "the refused child runs on")
        #expect(!ProofImpostor.said(scene.report).contains("handout\n"))
    }

    /// Code at the path sends a proof, then execs the pinned code, which proves in turn: the first message is the one
    /// judged, and it names the image before the exec (stale by the kernel's record, or the other code): refused.
    @Test func aProofSentAndThenExecdIsRefused() async throws {
        let scene = try scene()
        let spawn = ProofImpostor.spawn(scene.other, ["send-then-exec", "1", scene.report, scene.pinned, "prove", "1", scene.report], home: scene.home)
        guard case .refused(let why, _)? = await outcome(spawn, expected: scene.pinnedCode) else {
            Issue.record("not refused: \(ProofImpostor.said(scene.report))")
            return
        }
        #expect(why.contains("no longer runs the code that sent it") || why.contains("not the server the node's record pins"), "\(why)")
        if let pid = ProofImpostor.pid(in: scene.report) { #expect(await gone(pid)) }
        #expect(!ProofImpostor.said(scene.report).contains("handout\n"), "the exec'd image got the handout")
    }

    /// Code at the path that execs the pinned server with arguments of its own choosing (another root, another mode:
    /// the blind check's case): the proof is the pinned code's, from the spawned pid, hardened, but what it says it was
    /// started with isn't what the host gave it (`ServerChildBinding`): refused, nothing handed out. Red before: passed.
    @Test func aServerStartedWithArgumentsItsHostDidntGiveIsRefused() async throws {
        let scene = try scene()
        let spawn = ProofImpostor.spawn(scene.other, ["exec", scene.pinned, "prove", "1", scene.report], home: scene.home)
        guard case .refused(let why, _)? = await outcome(spawn, expected: scene.pinnedCode) else {
            Issue.record("not refused: \(ProofImpostor.said(scene.report))")
            return
        }
        #expect(why.contains("other arguments or another environment"), "\(why)")
        if let pid = ProofImpostor.pid(in: scene.report) { #expect(await gone(pid)) }
        #expect(!ProofImpostor.said(scene.report).contains("handout\n"))
    }

    /// The measured fact under the refusal above, at the platform's level: a message sent before its sender's exec
    /// names the image before it, and once the exec is done the kernel's record refuses that token (K-M1 (n2), K-M16
    /// (d3)); the message is taken here and judged only after the exec'd image has run (its `pid` line).
    @Test func aMessageSentBeforeAnExecIsStaleByTheKernelsRecord() async throws {
        let scene = try scene()
        let port = try #require(Platform.ChildProof.Port.make())
        var spawn = ProofImpostor.spawn(scene.other, ["send-then-exec", "1", scene.report, scene.pinned, "prove", "1", scene.report], home: scene.home)
        spawn.registeredPort = port.name
        let box = ProofBox<Platform.ChildProof.Received?>(nil)
        let wait = Platform.ChildProof.awaitProof(on: port, queue: DispatchQueue(label: "test.stale"), limit: 30) { box.set($0) }
        defer { wait.cancel() }
        guard case .success(let pid) = spawn.start() else { Issue.record("not started"); return }
        defer { kill(pid, SIGKILL); waitpid(pid, nil, 0) }
        #expect(await eventually(timeout: 30) { box.get() != nil })
        guard let got = box.get(), case .proof(let proof) = got else { Issue.record("no proof: \(String(describing: box.get()))"); return }
        proof.reply.discard()
        #expect(proof.token.pid == pid)
        // The exec'd image has run: its own first line.
        #expect(await eventually(timeout: 30) { ProofImpostor.pid(in: scene.report) == pid }, "\(ProofImpostor.said(scene.report))")
        #expect(Platform.ChildProof.code(of: proof.token) == nil, "a token from before the exec still names code")
        let binding = ServerChildBinding.digest(arguments: spawn.arguments, environment: spawn.environment ?? [])
        #expect(ServerChildProof.refusal(.proof(proof), pid: pid, expected: scene.pinnedCode, binding: binding)?.contains("no longer runs the code that sent it") == true)
    }

    /// A holder forked by code at the path sends the proof: a registered port doesn't survive a fork (measured: the
    /// forked child's slot 0, and its parent's, name other ports after it, and what is sent there never arrives), so
    /// nothing reaches the host's port and the start is refused at the limit, nothing handed out. Were it to arrive,
    /// its trailer would name the holder: `aProofFromAnotherPidIsRefused`.
    @Test func aForkedHolderIsNamedAsItselfAndRefused() async throws {
        let scene = try scene()
        let spawn = ProofImpostor.spawn(scene.other, ["fork-prove", "1", scene.report, scene.pinned, "silent", scene.report + ".exec"], home: scene.home)
        guard case .refused(let why, _)? = await outcome(spawn, expected: scene.pinnedCode, limit: 3) else {
            Issue.record("not refused: \(ProofImpostor.said(scene.report))")
            return
        }
        #expect(why == ServerChildProofTests.timedOut || why.contains("came from pid"), "\(why)")
        if let holder = ProofImpostor.said(scene.report).components(separatedBy: "\n").first(where: { $0.hasPrefix("holder ") }).flatMap({ pid_t($0.dropFirst(7)) }) {
            kill(holder, SIGKILL)
        }
    }

    /// A holder started by `posix_spawn` (a spawn passes registered ports on, measured, where a fork loses them) sends
    /// the proof: its message arrives, and its trailer names the holder, not the spawned pid: refused, nothing handed out.
    @Test func aSpawnedHolderIsNamedAsItselfAndRefused() async throws {
        let scene = try scene()
        let spawn = ProofImpostor.spawn(scene.other, ["spawn-prove", "1", scene.report, scene.pinned, "silent", scene.report + ".exec"], home: scene.home)
        guard case .refused(let why, _)? = await outcome(spawn, expected: scene.pinnedCode) else {
            Issue.record("not refused: \(ProofImpostor.said(scene.report))")
            return
        }
        let holder = try #require(ProofImpostor.said(scene.report).components(separatedBy: "\n").first { $0.hasPrefix("holder ") }
            .flatMap { pid_t($0.dropFirst(7)) })
        defer { kill(holder, SIGKILL) }
        #expect(why.contains("came from pid \(holder)"), "\(why)")
    }

    static let timedOut = ServerChildProof.timeoutWords

    /// A proof whose trailer names another pid than the spawned child's (a forked holder's, were its message to
    /// arrive) is refused by the judge, on a real proof's token.
    @Test func aProofFromAnotherPidIsRefused() async throws {
        let scene = try scene()
        let port = try #require(Platform.ChildProof.Port.make())
        var spawn = ProofImpostor.spawn(scene.pinned, ["prove", "1", scene.report], home: scene.home)
        spawn.registeredPort = port.name
        let box = ProofBox<Platform.ChildProof.Received?>(nil)
        let wait = Platform.ChildProof.awaitProof(on: port, queue: DispatchQueue(label: "test.another-pid"), limit: 30) { box.set($0) }
        defer { wait.cancel() }
        guard case .success(let pid) = spawn.start() else { Issue.record("not started"); return }
        defer { kill(pid, SIGKILL); waitpid(pid, nil, 0) }
        #expect(await eventually(timeout: 30) { box.get() != nil })
        guard let got = box.get(), case .proof(let proof) = got else { Issue.record("no proof"); return }
        proof.reply.discard()
        let binding = ServerChildBinding.digest(arguments: spawn.arguments, environment: spawn.environment ?? [])
        #expect(ServerChildProof.refusal(got, pid: pid, expected: scene.pinnedCode, binding: binding) == nil, "the control")
        #expect(ServerChildProof.refusal(got, pid: pid + 1, expected: scene.pinnedCode, binding: binding)?.contains("came from pid \(pid)") == true)
    }

    /// A silent holder forked before the exec of the pinned code: after the fork the exec'd image's registered port no
    /// longer reaches the host either (measured), so its proof never comes: refused at the limit, nothing handed out to
    /// it or to the holder, whose own send later reaches nothing.
    @Test func aSilentHolderGetsNothing() async throws {
        let scene = try scene()
        let spawn = ProofImpostor.spawn(scene.other, ["silent-holder", scene.report, scene.pinned, "prove", "1", scene.report], home: scene.home)
        guard case .refused(let why, let timedOut)? = await outcome(spawn, expected: scene.pinnedCode, limit: 3) else {
            Issue.record("not refused: \(ProofImpostor.said(scene.report))")
            return
        }
        #expect(timedOut, "\(why)")
        if let pid = ProofImpostor.pid(in: scene.report) { #expect(await gone(pid)) }
        #expect(!ProofImpostor.said(scene.report).contains("handout\n"), "\(ProofImpostor.said(scene.report))")
    }

    /// Messages of another form: a parser's role, a proof with 8 bytes more, the keeper protocol's prefix: refused.
    @Test(arguments: ["role2", "size", "keeper"]) func aMessageOfAnotherFormIsRefused(_ kind: String) async throws {
        let scene = try scene()
        let spawn = ProofImpostor.spawn(scene.pinned, ["bad", kind, scene.report], home: scene.home)
        guard case .refused(let why, let timedOut)? = await outcome(spawn, expected: scene.pinnedCode) else {
            Issue.record("not refused: \(ProofImpostor.said(scene.report))")
            return
        }
        #expect(!timedOut)
        #expect(why.contains("another role") || why.contains("isn't a server child's proof"), "\(why)")
        if let pid = ProofImpostor.pid(in: scene.report) { #expect(await gone(pid)) }
    }

    /// A child that never proves: refused at the limit with the timeout's words (which accuse nothing), ended and reaped.
    @Test func aProofThatNeverComesIsRefusedAtTheLimit() async throws {
        let scene = try scene()
        let spawn = ProofImpostor.spawn(scene.pinned, ["silent", scene.report], home: scene.home)
        guard case .refused(let why, let timedOut)? = await outcome(spawn, expected: scene.pinnedCode, limit: 1) else {
            Issue.record("not refused")
            return
        }
        #expect(timedOut)
        #expect(why == ServerChildProof.timeoutWords)
        // Plain words: what happened and what to do, accusing nothing, never a password or an install.
        #expect(why.hasPrefix("the node's server didn't prove itself in time"))
        #expect(why.contains("restart your node (vibeswitcher stop, then vibeswitcher start)"))
        for word in ["replaced", "password", "install", "attack", "something on your Mac"] { #expect(!why.contains(word), "\(word)") }
        if let pid = ProofImpostor.pid(in: scene.report) { #expect(await gone(pid)) }
    }

    /// A start called off before its outcome (a stop, a switch): nothing is told, and its child is ended.
    @Test func aProofThatOutlivesItsStartEndsItsChild() async throws {
        let scene = try scene()
        let told = ProofBox(false)
        let spawn = ProofImpostor.spawn(scene.pinned, ["silent", scene.report], home: scene.home)
        let attempt = ServerChildProof.start(spawn, expected: scene.pinnedCode, on: DispatchQueue(label: "test.cancelled")) { _ in told.set(true) }
        let pid = try #require(await eventually(timeout: 30) { ProofImpostor.pid(in: scene.report) != nil } ? ProofImpostor.pid(in: scene.report) : nil)
        attempt.cancel()
        #expect(await gone(pid), "the child of a start called off runs on")
        #expect(!told.get())
    }

    /// A system that can't give the child its port (the SPI missing, or its call failing): refused with words, nothing
    /// started.
    @Test func aSpawnWhoseRegisteredPortCantBeSetIsRefused() async throws {
        let scene = try scene()
        var refusing = ProofImpostor.spawn(scene.pinned, ["silent", scene.report], home: scene.home)
        refusing.testRefusesRegisteredPort = true
        var bare = refusing
        bare.registeredPort = 1
        guard case .failure(let error) = bare.start() else { Issue.record("started"); return }
        #expect(error.code == ENOTSUP)
        guard case .refused(let why, _)? = await outcome(refusing, expected: scene.pinnedCode) else {
            Issue.record("not refused")
            return
        }
        #expect(why.contains("can't give a child the port"), "\(why)")
        #expect(ProofImpostor.pid(in: scene.report) == nil, "a child started")
    }
}
