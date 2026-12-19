import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// `vibeswitcher lead FOLDER --init` where the Mac asks its approval (2026-12-03: it was refused there): the terminal
/// lists the plan and sends its digest with `lead` (`LeadInit.terminalStep`), the server plans again with the same
/// `LeadInit` before its dialog and refuses a different plan, asks one dialog naming the repository, the file count and
/// the plan's digest, and only once it is approved plans once more, makes that exact commit and starts the lead. On a
/// fake person (`ApprovalVoiceTests.Person`), a link with no host, a scratch folder and home: no dialog is ever shown,
/// and runs on the Mac. Every refusal leaves the folder byte for byte as it was.
@Suite(.serialized, .timeLimit(.minutes(5)))
struct LeadInitApprovalTests {
    private let scratch = Scratch()

    private struct NoHost: HostDialer {
        func connect(queue: DispatchQueue, patience: TimeInterval) throws -> HostConnection { throw HostLink.Failure("no host in this test") }
    }

    /// A person who runs `during` when asked (the folder changed while the dialog is open), then answers `answer`.
    final class Changing: ApprovalVoice.Authenticator, @unchecked Sendable {
        let during: @Sendable () -> Void
        let answer: Platform.Approval.Outcome
        init(_ answer: Platform.Approval.Outcome, during: @escaping @Sendable () -> Void) {
            self.answer = answer
            self.during = during
        }
        func ask(_ reason: String) -> Platform.Approval.Outcome {
            during()
            return answer
        }
    }

    struct World {
        let requests: Requests
        let engine: LeadEngine
        let home: String
        let probes: URL
    }

    /// A home whose global git config names the user.
    private func home() throws -> String {
        let home = scratch.url("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try "[user]\n\tname = The User\n\temail = user@example.invalid\n".write(to: home.appendingPathComponent(".gitconfig"), atomically: true, encoding: .utf8)
        return home.resolvingSymlinksInPath().path
    }

    /// A `Requests` on `mode` (the Mac's rule) asking `person`, over a link with no host, with an engine whose claude is a
    /// script of the test's (the start is held for the host's welcome: `waiting`), the server's home `home`.
    private func world(_ person: any ApprovalVoice.Authenticator, mode: VoiceRule.Mode = .approval) throws -> World {
        let home = try home()
        let queue = DispatchQueue(label: "lead-init-approval")
        let root = scratch.url("root")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let claude = root.appendingPathComponent("claude")
        try writeClosedOnExec("#!/bin/sh\nexit 0\n", to: claude)
        let link = HostLink(dialer: NoHost(), root: root, queue: queue)
        let requests = Requests(link: link, sessions: nil, rule: VoiceRule(mode: mode, scopes: [], uid: getuid(), says: VoiceRule.approvalSays),
                                root: root, hostSocket: scratch.url("h.sock").path, commit: "test", hostPID: 1)
        var options = LeadEngine.Options()
        options.claudeLink = claude.path
        options.home = home
        let engine = LeadEngine(root: root, nodeRoot: nil, link: link, clock: nil, options: options)
        requests.engine = engine
        requests.home = home
        requests.approval = ApprovalVoice(authenticator: person, commandLine: ApprovalJudgmentTests.commandLine, coalition: ApprovalVoiceTests.nodeCoalition,
                                          runs: { token, code in code == ApprovalJudgmentTests.commandLine && token.pid == ApprovalJudgmentTests.pid },
                                          hardened: { _ in true })
        requests.approvalLinkWelcomed = { true }
        let probes = scratch.url("probes")
        try FileManager.default.createDirectory(at: probes, withIntermediateDirectories: true)
        return World(requests: requests, engine: engine, home: home, probes: probes)
    }

    /// A folder in the world's home (shown `~/…` in the dialog, as a project under the user's home is) with `files`
    /// (name: contents), its path resolved; `name` its last part (a new one each time by default).
    private func folder(_ world: World, _ files: [String: String] = ["a.txt": "a\n", "src/b.swift": "let b = 1\n"], name: String? = nil) throws -> String {
        let url = URL(fileURLWithPath: world.home).appendingPathComponent(name ?? "p-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for (path, text) in files {
            let file = url.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        return url.resolvingSymlinksInPath().path
    }

    /// The terminal's step under the Mac's rule: the plan it lists and the digest it sends, or why none.
    private func step(_ folder: String, _ world: World) -> Result<(plan: LeadInit.Plan, digest: String), LeadInit.Refusal> {
        LeadInit.terminalStep(folder, approval: true, home: world.home, scratch: world.probes).flatMap {
            guard case .sendDigest(let plan, let digest) = $0 else { return .failure(LeadInit.Refusal("the terminal would commit itself: \($0)")) }
            return .success((plan, digest))
        }
    }

    /// The Mac's judgment of a `lead` request with `args` (`approvalJudgment`): nil once approved, else its refusal.
    private func judge(_ world: World, _ args: [String: NodeWire.Value], action: String) async -> NodeWire.Reply? {
        let result = Locked<(Bool, NodeWire.Reply?)>((false, nil))
        let request = NodeWire.Request(id: UUID().uuidString, kind: "lead", args: args, action: action)
        let token = ApprovalVoiceTests.token(ApprovalJudgmentTests.pid)
        world.requests.queue.async { world.requests.approvalJudgment(request, from: ApprovalJudgmentTests.user, token: token) { result.value = (true, $0) } }
        _ = await eventually(timeout: 120) { result.value.0 }
        return result.value.1
    }

    /// The `lead` request's own act (what `voiced` runs after the approval and the vault's record): its reply.
    private func act(_ world: World, _ args: [String: NodeWire.Value], action: String) async -> NodeWire.Reply? {
        let reply = Locked<NodeWire.Reply?>(nil)
        let request = NodeWire.Request(id: UUID().uuidString, kind: "lead", args: args, action: action)
        world.requests.queue.async { world.requests.lead(request) { reply.value = $0 } }
        _ = await eventually(timeout: 120) { reply.value != nil }
        return reply.value
    }

    private func git(_ args: [String], _ folder: String, _ world: World) -> LeadInit.Ran {
        LeadInit.git(args, in: folder, home: world.home, scratch: world.probes)
    }

    /// Everything under `folder`, not following a link: each path's kind, mode and bytes (a link's target).
    static func snapshot(_ folder: String) -> [String: String] {
        var seen: [String: String] = [:]
        func walk(_ relative: String) {
            let path = relative.isEmpty ? folder : folder + "/" + relative
            var info = stat()
            guard lstat(path, &info) == 0 else { return }
            let mode = String(info.st_mode & 0o7777, radix: 8)
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                seen[relative] = "folder \(mode)"
                for name in ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted() {
                    walk(relative.isEmpty ? name : relative + "/" + name)
                }
            case S_IFLNK: seen[relative] = "link " + ((try? FileManager.default.destinationOfSymbolicLink(atPath: path)) ?? "?")
            default: seen[relative] = "file \(mode) " + ((FileManager.default.contents(atPath: path))?.base64EncodedString() ?? "?")
            }
        }
        walk("")
        return seen
    }

    /// The dialog's text for a first commit of `files` files with `digest` in `folder` (`goal` its goal), the folder
    /// shown under `~` for `home`.
    private func dialog(_ folder: String, home: String, files: Int, digest: String, action: String, goal: String? = nil) -> String {
        "start a project's lead for you: \(NodeIds.code(action: action)) · make a git repository in \(ProjectCreation.tildePath(folder, home: home)) "
            + "with a first commit of \(files) files (plan \(digest.prefix(12)) as your terminal lists), then start its lead" + (goal.map { " with the goal “\($0)”" } ?? "")
    }

    // MARK: The Mac's --init

    /// Red first (2026-12-03: "refused: --init isn't offered where the Mac asks its approval yet"): the terminal's step
    /// sends the plan's digest; with the person approving, the server asks one dialog naming it, then makes exactly the
    /// planned first commit and starts the lead (held for the host's welcome here: `waiting`).
    @Test func theMacsRuleMakesThePlannedFirstCommitOnceApprovedAndStartsTheLead() async throws {
        let person = ApprovalVoiceTests.Person(.approved)
        let world = try world(person)
        let folder = try folder(world)
        let planned = step(folder, world)
        guard case .success(let (plan, digest)) = planned else {
            Issue.record("the Mac's --init was refused: \(planned)")
            return
        }
        #expect(plan.folder == folder && plan.files == [".gitignore", "a.txt", "src/b.swift"], "\(plan)")
        #expect(digest.count == 64 && digest.allSatisfy(\.isHexDigit), "\(digest)")
        let action = UUID().uuidString.lowercased()
        // A goal of a real sentence's length fits beside the first commit.
        let goal = "Build the first version of the shop app"
        let args: [String: NodeWire.Value] = ["folder": .string(folder), "goal": .string(goal), "firstCommit": .string(digest)]
        let judged = await judge(world, args, action: action)
        #expect(judged == nil, "\(String(describing: judged))")
        let shown = dialog(folder, home: world.home, files: 3, digest: digest, action: action, goal: goal)
        #expect(person.asked == [shown], "\(person.asked)")
        // Whole: the dialog's head (after its phrase) is within the budget, nothing cut.
        let dialogHead = shown.dropFirst("start a project's lead for you: ".count)
        #expect(dialogHead.count <= ApprovalVoice.cardLimit && !dialogHead.hasSuffix("…"), "\(dialogHead.count): \(dialogHead)")
        // Nothing is written before the approval's act.
        #expect(!FileManager.default.fileExists(atPath: folder + "/.git"))

        let reply = try #require(await act(world, args, action: action))
        #expect(reply.ok && reply.result?["happened"]?.string == "waiting", "\(reply)")
        let head = git(["rev-parse", "--verify", "HEAD"], folder, world).trimmed
        #expect(reply.result?["commit"]?.string == head, "\(reply)")
        let tree = git(["ls-tree", "-r", "-z", "--name-only", "HEAD"], folder, world).output.split(separator: "\0").map(String.init).sorted()
        #expect(tree == plan.files)
        #expect(git(["rev-list", "--count", "HEAD"], folder, world).trimmed == "1")
        #expect(git(["log", "-1", "--format=%an <%ae>|%s"], folder, world).trimmed == "The User <user@example.invalid>|\(ProjectCreation.commitMessage)")
        #expect(git(["show", "HEAD:a.txt"], folder, world).output == "a\n")
        #expect(git(["status", "--porcelain"], folder, world).trimmed.isEmpty)
        // The lead's start was taken, as `lead` takes one (held for the host's welcome on this hostless link).
        #expect(world.requests.queue.sync { world.engine.pendingStarts[folder]?.starts.count } == 1)
    }

    /// The person declines: nothing is written, the folder byte for byte as it was.
    @Test func declinedNothingIsWritten() async throws {
        let person = ApprovalVoiceTests.Person(.declined("cancelled at the Mac"))
        let world = try world(person)
        let folder = try folder(world)
        let planned = step(folder, world)
        guard case .success(let (_, digest)) = planned else {
            Issue.record("the Mac's --init was refused: \(planned)")
            return
        }
        let before = Self.snapshot(folder)
        let refused = await judge(world, ["folder": .string(folder), "firstCommit": .string(digest)], action: UUID().uuidString.lowercased())
        #expect(refused?.error?.code == NodeWire.Code.voice.rawValue, "\(String(describing: refused))")
        #expect(person.asked.count == 1)
        #expect(Self.snapshot(folder) == before)
    }

    // MARK: Refusals, before any commit

    /// The plan changed since the terminal listed it (a file changed, added or removed): refused before the dialog, and
    /// nothing written.
    @Test func aPlanThatChangedSinceTheTerminalListedItIsRefused() async throws {
        let changes: [(String, (String) throws -> Void)] = [
            ("changed", { try "A\n".write(toFile: $0 + "/a.txt", atomically: true, encoding: .utf8) }),
            ("added", { try "c\n".write(toFile: $0 + "/c.txt", atomically: true, encoding: .utf8) }),
            ("removed", { try FileManager.default.removeItem(atPath: $0 + "/src/b.swift") }),
        ]
        for (what, change) in changes {
            let person = ApprovalVoiceTests.Person(.approved)
            let world = try world(person)
            let folder = try folder(world)
            let planned = step(folder, world)
            guard case .success(let (_, digest)) = planned else {
                Issue.record("the Mac's --init was refused: \(planned)")
                return
            }
            try change(folder)
            let before = Self.snapshot(folder)
            let args: [String: NodeWire.Value] = ["folder": .string(folder), "firstCommit": .string(digest)]
            let refused = await judge(world, args, action: UUID().uuidString.lowercased())
            #expect(refused?.error?.code == NodeWire.Code.refused.rawValue && refused?.error?.message.contains("isn't the plan your terminal listed") == true,
                    "\(what): \(String(describing: refused))")
            #expect(person.asked.isEmpty, "\(what)")
            #expect(Self.snapshot(folder) == before, "\(what)")
        }
    }

    /// Changed while the dialog was open: the act plans again, and a plan that isn't the approved one makes nothing.
    @Test func aChangeDuringTheDialogMakesNothing() async throws {
        let folderHolder = Locked<String>("")
        let person = Changing(.approved) { try? "c\n".write(toFile: folderHolder.value + "/c.txt", atomically: true, encoding: .utf8) }
        let world = try world(person)
        let folder = try folder(world)
        folderHolder.value = folder
        let planned = step(folder, world)
        guard case .success(let (_, digest)) = planned else {
            Issue.record("the Mac's --init was refused: \(planned)")
            return
        }
        let action = UUID().uuidString.lowercased()
        let args: [String: NodeWire.Value] = ["folder": .string(folder), "firstCommit": .string(digest)]
        let judged = await judge(world, args, action: action)
        #expect(judged == nil, "\(String(describing: judged))")
        let before = Self.snapshot(folder)
        #expect(before["c.txt"] != nil)
        let reply = try #require(await act(world, args, action: action))
        #expect(reply.error?.code == NodeWire.Code.refused.rawValue && reply.error?.message.contains("isn't the plan your terminal listed") == true, "\(reply)")
        #expect(Self.snapshot(folder) == before)
        #expect(world.requests.queue.sync { world.engine.pendingStarts.isEmpty })
    }

    /// A folder with a repository already, or inside one: refused before the dialog, nothing written.
    @Test func aFolderWithARepositoryIsRefused() async throws {
        let person = ApprovalVoiceTests.Person(.approved)
        let world = try world(person)
        let folder = try folder(world)
        let planned = step(folder, world)
        guard case .success(let (_, digest)) = planned else {
            Issue.record("the Mac's --init was refused: \(planned)")
            return
        }
        #expect(git(["init", "--quiet", folder], folder, world).ok)
        let before = Self.snapshot(folder)
        let refused = await judge(world, ["folder": .string(folder), "firstCommit": .string(digest)], action: UUID().uuidString.lowercased())
        #expect(refused?.error?.code == NodeWire.Code.refused.rawValue && refused?.error?.message.contains("has a .git already") == true,
                "\(String(describing: refused))")
        #expect(person.asked.isEmpty)
        #expect(Self.snapshot(folder) == before)

        let inner = folder + "/src"
        let innerBefore = Self.snapshot(folder)
        let inside = await judge(world, ["folder": .string(inner), "firstCommit": .string(digest)], action: UUID().uuidString.lowercased())
        #expect(inside?.error?.message.contains("is inside the repository") == true, "\(String(describing: inside))")
        #expect(person.asked.isEmpty)
        #expect(Self.snapshot(folder) == innerBefore)
    }

    /// A link in the plan (here one leading out of the folder) is refused, by the terminal and by the server; so is a
    /// folder given by a link to it. Nothing written.
    @Test func aLinkInThePlanOrAFolderByALinkIsRefused() async throws {
        let person = ApprovalVoiceTests.Person(.approved)
        let world = try world(person)
        let folder = try folder(world)
        let outside = (folder as NSString).deletingLastPathComponent + "/outside.txt"
        try "secret\n".write(toFile: outside, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: folder + "/out", withDestinationPath: "../outside.txt")
        let before = Self.snapshot(folder)
        guard case .failure(let terminal) = step(folder, world) else {
            Issue.record("the terminal planned a link")
            return
        }
        #expect(terminal.message.contains("is a link"), "\(terminal)")
        let refused = await judge(world, ["folder": .string(folder), "firstCommit": .string(String(repeating: "0", count: 64))], action: UUID().uuidString.lowercased())
        #expect(refused?.error?.code == NodeWire.Code.refused.rawValue && refused?.error?.message.contains("is a link") == true, "\(String(describing: refused))")
        #expect(person.asked.isEmpty)
        #expect(Self.snapshot(folder) == before)

        let plain = try self.folder(world)
        let byLink = (plain as NSString).deletingLastPathComponent + "/by-link"
        try FileManager.default.createSymbolicLink(atPath: byLink, withDestinationPath: plain)
        let plainBefore = Self.snapshot(plain)
        let linked = await judge(world, ["folder": .string(byLink), "firstCommit": .string(String(repeating: "0", count: 64))], action: UUID().uuidString.lowercased())
        #expect(linked?.error?.code == NodeWire.Code.refused.rawValue && linked?.error?.message.contains("is a link to one") == true, "\(String(describing: linked))")
        #expect(person.asked.isEmpty)
        #expect(Self.snapshot(plain) == plainBefore)
    }

    /// What the dialog must name whole doesn't fit it (a long folder name): nothing asked, nothing written.
    @Test func aDecisivePartPastTheDialogsBudgetIsRefused() async throws {
        let person = ApprovalVoiceTests.Person(.approved)
        let world = try world(person)
        let folder = try folder(world, name: String(repeating: "long-name-", count: 8))
        let planned = step(folder, world)
        guard case .success(let (_, digest)) = planned else {
            Issue.record("the Mac's --init was refused: \(planned)")
            return
        }
        let before = Self.snapshot(folder)
        let action = UUID().uuidString.lowercased()
        let args: [String: NodeWire.Value] = ["folder": .string(folder), "firstCommit": .string(digest)]
        let refused = await judge(world, args, action: action)
        #expect(refused?.error?.code == NodeWire.Code.refused.rawValue && refused?.error?.message.contains("too long to show whole in the Mac's dialog") == true,
                "\(String(describing: refused))")
        #expect(person.asked.isEmpty)
        // The act alone, never approved, makes nothing either.
        let reply = try #require(await act(world, args, action: action))
        #expect(reply.error?.code == NodeWire.Code.refused.rawValue, "\(reply)")
        #expect(Self.snapshot(folder) == before)
    }

    /// `firstCommit` only from the terminal on the Mac's rule, alone: with `initialized` or `resume`, from a page, not
    /// 64 hex digits, or where no dialog is asked (Linux keeps its own path: the terminal commits) refuses, nothing written.
    @Test func firstCommitOnlyFromTheMacsTerminalAndAlone() async throws {
        let person = ApprovalVoiceTests.Person(.approved)
        let world = try world(person)
        let folder = try folder(world)
        let planned = step(folder, world)
        guard case .success(let (_, digest)) = planned else {
            Issue.record("the Mac's --init was refused: \(planned)")
            return
        }
        let before = Self.snapshot(folder)
        for extra: [String: NodeWire.Value] in [["initialized": .bool(true)], ["resume": .bool(true)]] {
            let args = extra.merging(["folder": .string(folder), "firstCommit": .string(digest)]) { $1 }
            let refused = await judge(world, args, action: UUID().uuidString.lowercased())
            #expect(refused?.error?.code == NodeWire.Code.refused.rawValue, "\(extra): \(String(describing: refused))")
        }
        let odd = await judge(world, ["folder": .string(folder), "firstCommit": .string("ABC")], action: UUID().uuidString.lowercased())
        #expect(odd?.error?.code == NodeWire.Code.badArgs.rawValue || odd?.error?.code == NodeWire.Code.refused.rawValue, "\(String(describing: odd))")
        #expect(person.asked.isEmpty)
        let page = UUID().uuidString.lowercased()
        world.requests.queue.sync { world.requests.pageMarks[page] = "page" }
        let fromPage = try #require(await act(world, ["folder": .string(folder), "firstCommit": .string(digest)], action: page))
        #expect(fromPage.error?.code == NodeWire.Code.refused.rawValue, "\(fromPage)")

        let linux = try self.world(ApprovalVoiceTests.Person(.approved), mode: .weaker)
        let elsewhere = try #require(await act(linux, ["folder": .string(folder), "firstCommit": .string(digest)], action: UUID().uuidString.lowercased()))
        #expect(elsewhere.error?.code == NodeWire.Code.refused.rawValue, "\(elsewhere)")
        #expect(Self.snapshot(folder) == before)
        // Linux's terminal step is as before: the terminal commits.
        guard case .success(.commitHere) = LeadInit.terminalStep(folder, approval: false, home: world.home, scratch: world.probes) else {
            Issue.record("Linux's step changed")
            return
        }
    }
}
