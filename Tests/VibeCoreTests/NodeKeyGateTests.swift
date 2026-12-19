import Foundation
import Testing
@testable import VibeCore

/// The Mac's node key in the checked host's vault (the two-node design, "Node identity"): made at the record's first
/// ask under a build with links on, never while the pins record names a build from before `4040373f`; only its public
/// half and a link's proof leave the host.
struct NodeKeyGateTests {
    static func pins(_ commits: [String]) -> Result<NodePins, NodePins.Refused> {
        .success(NodePins(uid: 501, builds: commits.enumerated().map { index, commit in
            NodePins.Build(commit: commit, host: Data(repeating: UInt8(index), count: 20), server: Data(repeating: UInt8(index + 50), count: 20),
                           cli: Data(repeating: UInt8(index + 100), count: 20))
        }))
    }

    static let after = "db80dbe3ee420d46edc5b8450edc0712bda2fe56"

    static func inputs(mac: NodeKey, linux: NodeKey = NodeKey()) -> TwoNodeTranscript.Inputs {
        .init(origin: NodeLinks.origin(name: "linuxhost.tail1234.ts.net"), challengeLinux: Data(repeating: 1, count: 32),
              challengeMac: Data(repeating: 2, count: 32), macSPKI: mac.spki, linuxSPKI: linux.spki,
              macStableID: "nMacStable1CNTRL", linuxStableID: "nLinuxStab2CNTRL")
    }

    /// No key is made while the pins record names a build that lacks the fix, or can't be read; one that names only
    /// later builds makes it.
    @Test func noKeyWhileAPinnedBuildLacksTheFix() throws {
        #expect(NodeKeyGate.lacking.count == 289 && NodeKeyGate.lacking.allSatisfy { $0.count == 40 })
        #expect(NodeKeyGate.lacking.contains(NodeKeyGate.firstMacInstall) && !NodeKeyGate.lacking.contains(NodeKeyGate.fix))
        let old = try #require(NodeKeyGate.lacking.sorted().first)
        #expect(NodeKeyGate.refusal(pins: Self.pins([Self.after, NodeKeyGate.fix])) == nil)
        let named = try #require(NodeKeyGate.refusal(pins: Self.pins([Self.after, old])))
        #expect(named.contains(String(old.prefix(12))) && named.contains("--keep 1") && named.contains("4040373f"), "\(named)")
        #expect(NodeKeyGate.refusal(pins: .failure(NodePins.Refused("the node's record of its builds can't be taken")))?.contains("no node key is made") == true)

        for (gate, made) in [({ "refused here" } as () -> String?, false), ({ nil }, true)] {
            var record = LeadVaultV2.Book()
            let reply = LeadVaultV2.nodeAnswer(.nodeKey, record: &record, links: true, mac: true, gate: gate)
            #expect((record.nodeKey != nil) == made)
            if made {
                guard case .nodeKey(let spki) = reply else { Issue.record("\(reply)"); continue }
                #expect(Base64URL.decode(spki) == record.nodeKey?.spki)
            } else {
                #expect(reply == .refused("refused here"))
                #expect(record.plugin[LeadVaultV2.Book.nodeKeyField] == nil)
            }
        }
    }

    /// A key the record holds already is answered whatever the pins say (the gate is on making one), the same key at
    /// every ask; a field this build can't read is never made over.
    @Test func theKeyIsMadeOnceAndNeverOverAnother() throws {
        var record = LeadVaultV2.Book()
        guard case .nodeKey(let first) = LeadVaultV2.nodeAnswer(.nodeKey, record: &record, links: true, mac: true, gate: { nil }) else { return _ = Issue.record("no key") }
        guard case .nodeKey(let again) = LeadVaultV2.nodeAnswer(.nodeKey, record: &record, links: true, mac: true, gate: { "refused" }) else { return _ = Issue.record("no key") }
        #expect(first == again)
        var other = LeadVaultV2.Book()
        other.plugin[LeadVaultV2.Book.nodeKeyField] = "p256v9:another-builds"
        guard case .refused(let why) = LeadVaultV2.nodeAnswer(.nodeKey, record: &other, links: true, mac: true, gate: { nil }) else { return _ = Issue.record("made") }
        #expect(why.contains("nothing was made over it") && other.plugin[LeadVaultV2.Book.nodeKeyField] == "p256v9:another-builds")
    }

    /// With links off (the kill switch as shipped), or on a host that isn't a Mac's, nothing is made and nothing is
    /// signed: through the vault's own `answer` too.
    @Test func offNothingIsMadeOrSigned() throws {
        var record = LeadVaultV2.Book()
        for request in [LeadVaultV2.Request.nodeKey, .nodeSign(message: "AAAA")] {
            #expect(LeadVaultV2.nodeAnswer(request, record: &record, links: false, mac: true, gate: { nil }) == .refused(LeadVaultV2.nodeLinksOff))
            guard case .refused = LeadVaultV2.nodeAnswer(request, record: &record, links: true, mac: false, gate: { nil }) else { Issue.record("answered"); continue }
        }
        #expect(record.plugin.isEmpty)
        #expect(!NodeLinks.usersNode)
        var book: LeadVaultV2.Book?
        #expect(LeadVaultV2.answer(.nodeKey, from: .app, book: &book, now: 10, on: true) == .refused(LeadVaultV2.nodeLinksOff))
        #expect(book?.plugin[LeadVaultV2.Book.nodeKeyField] == nil)
        guard case .refused = LeadVaultV2.answer(.nodeKey, from: .session("s1"), book: &book, now: 10, on: true) else { return _ = Issue.record("answered a session") }
    }

    /// The host signs exactly a Mac's proof under its own key: the transcript's fields in their forms, this key as the
    /// Mac's. Any other bytes are refused, and so is everything before a key exists.
    @Test func theKeySignsALinksProofAndNothingElse() throws {
        var record = LeadVaultV2.Book()
        func sign(_ bytes: Data) -> LeadVaultV2.Reply {
            LeadVaultV2.nodeAnswer(.nodeSign(message: Base64URL.encode(bytes)), record: &record, links: true, mac: true, gate: { nil })
        }
        guard case .refused(let none) = sign(Data("x".utf8)) else { return _ = Issue.record("signed with no key") }
        #expect(none.contains("holds no node key") && record.nodeKey == nil)
        _ = LeadVaultV2.nodeAnswer(.nodeKey, record: &record, links: true, mac: true, gate: { nil })
        let key = try #require(record.nodeKey)
        let inputs = Self.inputs(mac: key)
        let proof = TwoNodeTranscript.signed(by: .mac, inputs)
        guard case .nodeSignature(let signature) = sign(proof) else { return _ = Issue.record("a proof refused") }
        let raw = try #require(Base64URL.decode(signature))
        #expect(TwoNodeTranscript.verifies(raw, by: .mac, inputs))

        var refused: [(String, Data)] = [
            ("the Linux role's bytes", TwoNodeTranscript.signed(by: .linux, inputs)),
            ("the transcript with no role", TwoNodeTranscript.transcript(inputs)),
            ("another key as the Mac's", TwoNodeTranscript.signed(by: .mac, Self.inputs(mac: NodeKey()))),
            ("this key as the peer's too", TwoNodeTranscript.signed(by: .mac, Self.inputs(mac: key, linux: key))),
            ("bytes after the proof", proof + Data([0])),
            ("a field more", proof + TwoNodeTranscript.field(Data("x".utf8))),
            ("a cut proof", proof.dropLast()),
            ("other words", Data("pay 100 to someone".utf8)),
            ("nothing", Data()),
        ]
        var short = inputs
        short.challengeMac = Data(repeating: 2, count: 31)
        refused.append(("a short challenge", TwoNodeTranscript.signed(by: .mac, short)))
        var origin = inputs
        origin.origin = "http://linuxhost.tail1234.ts.net:47832"
        refused.append(("an origin that isn't https", TwoNodeTranscript.signed(by: .mac, origin)))
        var label = proof
        label[label.startIndex + 4 + 3 + 4] ^= 1
        refused.append(("another label", label))
        for (what, bytes) in refused {
            #expect(sign(bytes) == .refused("The node key signs a link's proof and nothing else."), "\(what)")
            #expect(!TwoNodeTranscript.isMacProof(bytes, spki: key.spki), "\(what)")
        }
        #expect(sign(Data("not base64 !".utf8)) == .refused("The node key signs a link's proof and nothing else."))
    }

    /// git's exit status and output in `root`; nil when it couldn't be run or didn't end. Called off the pool.
    static func git(_ root: String, _ arguments: [String]) -> (status: Int32, out: String)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", root] + arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard waitForEnd(process) else { return nil }
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// The compiled list is the history's own: every commit of HEAD's history that descends from the Mac install's
    /// first and doesn't contain the fix (scripts/node-key-gate-commits.sh prints it), when this checkout has that
    /// history whole. Not the fix's ancestors alone: the blind check found 173 more on branches merged after the fix.
    @Test func theListIsTheHistorysOwn() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path
        let git = { (arguments: [String]) in Self.git(root, arguments) }
        let read: (with: Set<String>, fixed: Set<String>, ancestors: Set<String>)? = await offPool {
            guard FileManager.default.isExecutableFile(atPath: "/usr/bin/git"),
                  git(["cat-file", "-e", NodeKeyGate.fix + "^{commit}"])?.status == 0,
                  git(["cat-file", "-e", NodeKeyGate.firstMacInstall + "^{commit}"])?.status == 0,
                  git(["rev-parse", "--is-shallow-repository"])?.out.trimmingCharacters(in: .whitespacesAndNewlines) == "false",
                  git(["merge-base", "--is-ancestor", NodeKeyGate.fix, "HEAD"])?.status == 0 else { return nil }
            func commits(_ arguments: [String]) -> Set<String>? {
                guard let listed = git(["rev-list"] + arguments), listed.status == 0 else { return nil }
                return Set(listed.out.split(separator: "\n").map(String.init))
            }
            guard let with = commits(["--ancestry-path", NodeKeyGate.firstMacInstall + "..HEAD"]),
                  let fixed = commits(["--ancestry-path", NodeKeyGate.fix + "..HEAD"]),
                  let ancestors = commits([NodeKeyGate.firstMacInstall + "^.." + NodeKeyGate.fix + "^"]) else { return nil }
            return (with.union([NodeKeyGate.firstMacInstall]), fixed.union([NodeKeyGate.fix]), ancestors)
        }
        // A checkout without that history (a shallow one) has nothing to compare with.
        guard let read else { return }
        let lacking = read.with.subtracting(read.fixed)
        #expect(lacking == NodeKeyGate.lacking, """
            NodeKeyGate.lacking isn't the history's: \(lacking.subtracting(NodeKeyGate.lacking).count) commits with the Mac's install and without \
            4040373f aren't listed, \(NodeKeyGate.lacking.subtracting(lacking).count) listed ones aren't such commits. \
            Paste the output of `bash scripts/node-key-gate-commits.sh` over the list.
            """)
        // The fix's own ancestors since the first install are among them, and more than those: branches merged later.
        #expect(read.ancestors.intersection(read.with).isSubset(of: NodeKeyGate.lacking) && NodeKeyGate.lacking.count > read.ancestors.intersection(read.with).count)
        #expect(!NodeKeyGate.lacking.contains(NodeKeyGate.fix) && NodeKeyGate.lacking.contains(NodeKeyGate.firstMacInstall))
    }

    /// The blind check's three: commits of 2026-11-22 and 2026-11-25 on branches merged after the fix, each with the
    /// Mac's install and without the fix. A pins record naming one makes no key.
    @Test func aBuildOnABranchMergedAfterTheFixIsKeptOffToo() {
        for commit in ["06542a317", "082b569cb", "c0ec30b47"] {
            #expect(NodeKeyGate.lacking.contains { $0.hasPrefix(commit) }, "\(commit)")
        }
    }
}
