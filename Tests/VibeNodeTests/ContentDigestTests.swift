import Foundation
import Testing
import VibeCore
@testable import VibeNode

private struct NoHostHere: HostDialer {
    func connect(queue: DispatchQueue, patience: TimeInterval) throws -> HostConnection { throw HostLink.Failure("no host in this test") }
}

/// What a signed approval binds besides its words (docs/superpowers/specs/2026-12-08-v2-mac-window.md, "Content"): a SHA-256 of the
/// exact content an act takes (a build's files, a commit's tree, a pushed range, the held config), computed by the acting node, shown
/// shortened, signed inside the description, and recomputed before the act. `Tests/Fixtures/content-vectors.json` was made by an
/// independent program (python's hashlib), not by this code.
struct ContentDigestTests {
    private let scratch = Scratch()

    private func fixture() throws -> [String: Any] {
        let url = ServerLintTests.repo.appendingPathComponent("Tests/Fixtures/content-vectors.json")
        return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func bytes(_ hex: String) -> Data {
        var data = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            data.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        return data
    }

    // MARK: Vectors

    @Test func theFilesTreeAndRangeDigestsAreTheIndependentVectors() throws {
        let object = try fixture()
        for vector in try #require(object["files"] as? [[String: Any]]) {
            let entries = try #require(vector["entries"] as? [String: String])
            #expect(ContentDigest.files(entries) == vector["digest"] as? String)
        }
        for vector in try #require(object["tree"] as? [[String: Any]]) {
            let entries = try #require(vector["entries"] as? [[String: String]]).map {
                ContentDigest.TreeEntry(mode: $0["mode"]!, type: $0["type"]!, object: $0["object"]!, path: bytes($0["pathHex"]!))
            }
            let blobs = try #require(vector["blobs"] as? [String: String])
            #expect(ContentDigest.tree(entries, blobDigest: { blobs[$0].map { ContentDigest.sha256(bytes($0)) } }) == vector["digest"] as? String)
            // A blob whose digest isn't known binds nothing.
            #expect(ContentDigest.tree(entries, blobDigest: { _ in nil }) == nil)
        }
        for vector in try #require(object["range"] as? [[String: Any]]) {
            let commits = try #require(vector["commits"] as? [[String: String]]).map { (id: $0["id"]!, tree: $0["tree"]!) }
            #expect(ContentDigest.range(base: vector["base"] as? String, commits: commits) == vector["digest"] as? String)
        }
        for example in try #require(object["shortExamples"] as? [[String: String]]) {
            #expect(ContentDigest.short(example["sha256"]!) == example["short"])
        }
    }

    @Test func theDescriptionWithContentIsTheVectorAndAnyChangeToTheContentIsAnotherMessage() throws {
        let object = try fixture()
        let vector = try #require(object["description"] as? [String: Any])
        let description = try JSONDecoder().decode(ApprovalDescription.self, from: try JSONSerialization.data(withJSONObject: try #require(vector["description"])))
        #expect(String(decoding: ApprovalSignature.canonical(description), as: UTF8.self) == vector["canonical"] as? String)
        #expect(ApprovalSignature.digest(description) == vector["digest"] as? String)
        #expect(description.items[0].content?.kind == "files")
        let signer = MemoryEnclaveSigner()
        let signature = try #require(try? signer.sign(ApprovalSignature.message(description), reasonLines: ["x"]).get())
        let key = try #require(try signer.publicKey())
        #expect(ApprovalSignature.verify(publicKey: key, signature: signature, expected: description))
        let changes: [(String, (inout ApprovalDescription) -> Void)] = [
            ("digest", { $0.items[0].content?.sha256 = String(repeating: "0", count: 64) }),
            ("commit", { $0.items[0].content?.commit = String(repeating: "d", count: 40) }),
            ("kind", { $0.items[0].content?.kind = "tree" }),
            ("removed", { $0.items[0].content = nil }),
            ("base", { $0.items[0].content?.base = String(repeating: "e", count: 40) }),
        ]
        for (name, change) in changes {
            var changed = description
            change(&changed)
            #expect(!ApprovalSignature.verify(publicKey: key, signature: signature, expected: changed), "\(name)")
        }
        // The sheet and the Enclave's dialog show it shortened.
        let short = try #require(description.items[0].content?.short)
        #expect(short.count == 17 && description.reasonLines.contains { $0.contains("content sha256 " + short) })
    }

    // MARK: Read from git

    private func git(_ folder: String, _ args: [String]) -> String {
        let run = Git.run(["-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false"] + args, in: folder)
        #expect(run.ok, "\(args): \(run.error)")
        return run.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Test func aCommitsTreeAndARangeAreReadFromGitAndMoveWithAnyByte() throws {
        let folder = try scratch.shortFolder("tree")
        _ = git(folder.path, ["init", "-q", "-b", "main"])
        try Data("hello\n".utf8).write(to: folder.appendingPathComponent("a.txt"))
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("d"), withIntermediateDirectories: true)
        try Data([0, 255, 254, 10]).write(to: folder.appendingPathComponent("d/b.bin"))
        _ = git(folder.path, ["add", "-A"])
        _ = git(folder.path, ["commit", "-q", "-m", "one"])
        let first = git(folder.path, ["rev-parse", "HEAD"])
        let blob = git(folder.path, ["rev-parse", "HEAD:a.txt"])
        let binary = git(folder.path, ["rev-parse", "HEAD:d/b.bin"])
        // The digest equals the pure function over the listing, with each blob's own SHA-256.
        let expected = ContentDigest.tree([
            .init(mode: "100644", type: "blob", object: blob, path: Data("a.txt".utf8)),
            .init(mode: "100644", type: "blob", object: binary, path: Data("d/b.bin".utf8)),
        ], blobDigest: { $0 == blob ? ContentDigest.sha256(Data("hello\n".utf8)) : ContentDigest.sha256(Data([0, 255, 254, 10])) })
        let one = try #require(ContentGit.tree(first, in: folder.path))
        #expect(one == expected)

        try Data("hello!\n".utf8).write(to: folder.appendingPathComponent("a.txt"))
        _ = git(folder.path, ["commit", "-q", "-am", "two"])
        let second = git(folder.path, ["rev-parse", "HEAD"])
        let two = try #require(ContentGit.tree(second, in: folder.path))
        #expect(two != one, "one byte of one file moves the tree digest")
        let range = try #require(ContentGit.range(base: first, tip: second, in: folder.path))
        #expect(range.count == 1)
        #expect(range.sha256 == ContentDigest.range(base: first, commits: [(second, two)]))
        let whole = try #require(ContentGit.range(base: nil, tip: second, in: folder.path))
        #expect(whole.count == 2 && whole.sha256 != range.sha256)

        // Anything that isn't a commit id, or isn't there, binds nothing.
        #expect(ContentGit.tree("main", in: folder.path) == nil)
        #expect(ContentGit.tree("--help", in: folder.path) == nil)
        #expect(ContentGit.tree(String(repeating: "0", count: 40), in: folder.path) == nil)
        #expect(ContentGit.range(base: second, tip: first, in: folder.path) == nil, "an empty range binds nothing")
    }

    // MARK: Bound to the act

    private func handlers() -> Requests {
        let name = UUID().uuidString.prefix(6)
        let queue = DispatchQueue(label: "engine-\(name)")
        let link = HostLink(dialer: NoHostHere(), root: scratch.url("link-\(name)"), queue: queue)
        return Requests(link: link, sessions: nil, rule: VoiceRule(mode: .approval, scopes: [], uid: getuid(), says: VoiceRule.approvalSays),
                        root: scratch.url("node-\(name)"), hostSocket: "/nonexistent/host.sock", commit: "abc123", hostPID: 1)
    }

    private let commit = String(repeating: "a", count: 40)

    @Test func aBuildActCarriesTheCommitAndTheDigestOfRootsFileListAndAnotherListIsAnotherDescription() throws {
        let requests = handlers()
        let list = Locked<BuildFiles.Read>(.list(["bin/vibeswitcher-host": ContentDigest.sha256(Data("h".utf8)), "build-info": ContentDigest.sha256(Data("i".utf8))]))
        requests.buildFileList = { _ in list.value }
        let ask = NodeWire.Request(id: "1", kind: "build.switch", args: ["commit": .string(commit)])
        func described() throws -> ApprovalDescription {
            switch requests.windowDescribe(ask, nonce: "n", expires: 1) {
            case .success(let made): return made
            case .failure(let refusal): throw Failure(refusal.why)
            }
        }
        let first = try described()
        let content = try #require(first.items[0].content)
        #expect(content.kind == "files" && content.commit == commit && content.sha256.count == 64)
        #expect(try described() == first, "the same list is the same description")
        // A file of the build swapped between the sheet and the act: the acting node recomputes another digest.
        list.value = .list(["bin/vibeswitcher-host": ContentDigest.sha256(Data("swapped".utf8)), "build-info": ContentDigest.sha256(Data("i".utf8))])
        let moved = try described()
        #expect(moved != first && moved.items[0].content?.sha256 != content.sha256)
        // No list kept by root, or none that can be read: not described, so nothing is asked.
        for unreadable in [BuildFiles.Read.absent, .refused("a test's reason")] {
            list.value = unreadable
            guard case .failure(let refusal) = requests.windowDescribe(ask, nonce: "n", expires: 1) else { Issue.record("described without content"); continue }
            #expect(refusal.why.contains("nothing was asked"))
        }
        // A cancel of a pending switch runs no code: no content.
        let cancel = NodeWire.Request(id: "2", kind: "build.pending", args: ["commit": .string(commit), "cancel": .bool(true)])
        guard case .success(let none) = requests.windowDescribe(cancel, nonce: "n", expires: 1) else { Issue.record("a cancel wasn't described"); return }
        #expect(none.items[0].content == nil)
    }

    @Test func anUpdateIsBoundToItsTreeReadBeforeInstallAndNoCopyMeansNoDescription() throws {
        let requests = handlers()
        let ask = NodeWire.Request(id: "1", kind: "update", args: ["commit": .string(commit)])
        guard case .failure(let refusal) = requests.windowDescribe(ask, nonce: "n", expires: 1) else { Issue.record("an update with no copy to read was described"); return }
        #expect(refusal.why.contains("no copy of build") && refusal.why.contains("nothing was asked"))
        // With a copy of the commit to read, the tree's digest is in the description.
        let folder = try scratch.shortFolder("update")
        _ = git(folder.path, ["init", "-q", "-b", "main"])
        try Data("x".utf8).write(to: folder.appendingPathComponent("f"))
        _ = git(folder.path, ["add", "-A"])
        _ = git(folder.path, ["commit", "-q", "-m", "one"])
        let real = git(folder.path, ["rev-parse", "HEAD"])
        requests.contentRepository = { _ in folder.path }
        let ask2 = NodeWire.Request(id: "2", kind: "update", args: ["commit": .string(real)])
        guard case .success(let made) = requests.windowDescribe(ask2, nonce: "n", expires: 1) else { Issue.record("not described with a copy"); return }
        #expect(made.items[0].content?.kind == "tree" && made.items[0].content?.commit == real)
        #expect(made.items[0].content?.sha256 == ContentGit.tree(real, in: folder.path))
    }

    @Test func theHeldConfigIsBoundToTheHashesItsAcceptWouldSeal() {
        var shown = ConfigHoldStore.Shown(items: [], hashes: ["settings.json": String(repeating: "1", count: 64)], floor: nil, rails: ["policy": String(repeating: "2", count: 64)],
                                          baseBranch: "main", guarded: [], lastAccept: nil)
        let before = ContentDigest.files(Requests.configEntries(shown))
        shown.hashes["settings.json"] = String(repeating: "3", count: 64)
        #expect(ContentDigest.files(Requests.configEntries(shown)) != before, "a held item's hash moves it")
        shown.hashes["settings.json"] = String(repeating: "1", count: 64)
        shown.baseBranch = "other"
        #expect(ContentDigest.files(Requests.configEntries(shown)) != before, "the base branch moves it")
    }

    @Test func aBatchOfHeldCardsIsBoundToItsItemsAndAnUnlistedBatchIsNotDescribed() {
        let requests = handlers()
        requests.approveBatches = [.init(id: "b1", items: [.init(kind: "plugin.add", args: [:], subject: "a plugin", card: nil, reasons: ["first"])], at: Platform.Clock.steadyDate())]
        let ask = NodeWire.Request(id: "1", kind: "approve", args: ["batch": .string("b1")])
        guard case .success(let first) = requests.windowContent(ask), let content = first else { Issue.record("a listed batch carried no content"); return }
        #expect(content.kind == "files" && content.sha256.count == 64)
        // An item whose listing changed is another digest; a batch this node never listed is not described at all.
        requests.approveBatches[0].items[0].reasons = ["second"]
        guard case .success(let moved) = requests.windowContent(ask) else { Issue.record("not described"); return }
        #expect(moved?.sha256 != content.sha256)
        let unlisted = NodeWire.Request(id: "2", kind: "approve", args: ["batch": .string("none")])
        guard case .failure = requests.windowContent(unlisted) else { Issue.record("an unlisted batch was described"); return }
    }

    @Test func everyBoundKindIsAKindThatInstallsRunsAcceptsOrPushes() {
        #expect(ApprovalTiers.bound.isSubset(of: ApprovalTiers.signed))
        for kind in ["update", "build.switch", "build.pending", "build.installed", "build.seal", "config.accept", "hooks.install", "push", "approve"] {
            #expect(ApprovalTiers.bound.contains(kind), "\(kind)")
        }
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ text: String) { description = text }
    }
}
