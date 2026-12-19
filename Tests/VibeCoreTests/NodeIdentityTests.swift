import Foundation
import Testing
@testable import VibeCore

/// A node's key and the line it is pinned by (the two-node design, "Node identity").
struct NodeIdentityTests {
    private let scratch = Scratch()

    @Test func theFingerprintIsTheWholeSHA256OfTheSPKI() throws {
        let key = NodeKey()
        #expect(key.spki.count == 91)
        #expect(key.fingerprint == BuildInfo.sha256(of: key.spki))
        #expect(key.fingerprint.utf8.count == 64)
        #expect(TrustFile.isFingerprint(key.fingerprint))
        let groups = NodeKey.grouped(key.fingerprint).split(separator: " ")
        #expect(groups.count == 16 && groups.allSatisfy { $0.count == 4 })
        #expect(groups.joined() == key.fingerprint)
    }

    @Test func aStoredKeyIsTheSameKey() throws {
        let key = NodeKey()
        let again = try #require(NodeKey(stored: key.stored))
        #expect(again.fingerprint == key.fingerprint)
        #expect(NodeKey(stored: "") == nil)
        #expect(NodeKey(stored: key.stored + "A") == nil)
        #expect(NodeKey(stored: String(key.stored.dropLast())) == nil)
    }

    @Test func aSignatureVerifiesOnlyUnderItsKeyAndBytes() throws {
        let key = NodeKey(), other = NodeKey()
        let message = Data("the transcript".utf8)
        let signature = try #require(key.sign(message))
        #expect(signature.count == 64)
        #expect(NodeKey.verify(signature, over: message, spki: key.spki))
        #expect(!NodeKey.verify(signature, over: message, spki: other.spki))
        #expect(!NodeKey.verify(signature, over: Data("another".utf8), spki: key.spki))
        #expect(!NodeKey.verify(signature + Data([0]), over: message, spki: key.spki))
    }

    @Test func onlyTheOneSPKIEncodingIsAKey() {
        let key = NodeKey()
        #expect(NodeKey.canonical(spki: key.spki))
        #expect(!NodeKey.canonical(spki: key.spki + Data([0])))
        #expect(!NodeKey.canonical(spki: key.spki.dropLast()))
        #expect(!NodeKey.canonical(spki: Data(repeating: 0x30, count: 91)))
    }

    /// `nodes show` prints the `node` line the other side's helper takes verbatim, ungrouped, and the grouped
    /// fingerprint on a line of its own that no grammar takes.
    @Test func thePinLineIsOneCanonicalLine() throws {
        let key = NodeKey()
        let pin = try #require(NodePin(fingerprint: key.fingerprint, stableID: "nAbC123CNTRL", name: "mac.tail1234.ts.net"))
        #expect(pin.line == "node \(key.fingerprint) nAbC123CNTRL mac.tail1234.ts.net")
        #expect(NodePin(line: pin.line) == pin)
        #expect(pin.compareLine.hasPrefix("compare: "))
        #expect(NodePin(line: pin.compareLine) == nil)
        #expect(NodePin(line: pin.line + " ") == nil)
        #expect(NodePin(line: "node  \(key.fingerprint) nAbC123CNTRL mac.tail1234.ts.net") == nil)
        #expect(NodePin(line: "peer \(key.fingerprint) nAbC123CNTRL mac.tail1234.ts.net") == nil)
        #expect(NodePin(fingerprint: key.fingerprint.uppercased(), stableID: "nAbC123CNTRL", name: "mac.tail1234.ts.net") == nil)
        #expect(NodePin(fingerprint: key.fingerprint, stableID: "n-1", name: "mac.tail1234.ts.net") == nil)
        #expect(NodePin(fingerprint: key.fingerprint, stableID: "nAbC123CNTRL", name: "mac.tail1234.ts.net.") == nil)
        #expect(NodePin(fingerprint: key.fingerprint, stableID: "nAbC123CNTRL", name: "Mac.tail1234.ts.net") == nil)
        #expect(NodePin(fingerprint: key.fingerprint, stableID: "nAbC123CNTRL", name: "mac.example.com") == nil)
        #expect(NodePin(fingerprint: key.fingerprint, stableID: "nAbC123CNTRL", name: "-mac.tail1234.ts.net") == nil)
    }

    /// The endpoint's key file: made 0600 at the first start, the same key at the next, and refused when anyone else
    /// could read it or it is a link.
    @Test func theKeyFileIsMadeOnceAndReadOnlyWhenItIsTheAccountsAlone() throws {
        let folder = scratch.url("node-key")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent("node-key").path
        let made = try NodeKeyFile.load(path).get()
        let mode = try #require(FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int)
        #expect(mode == 0o600)
        #expect(try NodeKeyFile.load(path).get().fingerprint == made.fingerprint)

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
        #expect(throws: NodeKeyFile.Refusal.self) { try NodeKeyFile.load(path).get() }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        #expect(throws: NodeKeyFile.Refusal.self) { try NodeKeyFile.load(path, owner: getuid() &+ 1).get() }

        let link = folder.appendingPathComponent("link").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: path)
        #expect(throws: NodeKeyFile.Refusal.self) { try NodeKeyFile.load(link).get() }

        let garbage = folder.appendingPathComponent("garbage").path
        FileManager.default.createFile(atPath: garbage, contents: Data("not a key\n".utf8), attributes: [.posixPermissions: 0o600])
        #expect(throws: NodeKeyFile.Refusal.self) { try NodeKeyFile.load(garbage).get() }
        // A file that holds no key is never replaced by a new one.
        #expect(FileManager.default.contents(atPath: garbage) == Data("not a key\n".utf8))
    }

    @Test func theKillSwitchIsOff() {
        #expect(NodeLinks.usersNode == false)
        #expect(NodeLinks.origin(name: "linuxhost.tail1234.ts.net") == "https://linuxhost.tail1234.ts.net:47832")
    }
}
