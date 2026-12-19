import Foundation
import Testing
@testable import VibeCore

/// The trust file's one grammar and how a host reads it (the two-node design, "The pins"): whole or nothing, missing or
/// malformed is no trust, and a generation lower than the host has read is no trust.
struct TrustFileTests {
    private let scratch = Scratch()
    static let key = String(repeating: "9d41", count: 16)
    static let other = String(repeating: "0a1b", count: 16)

    static func linux(_ lines: [String] = ["peer \(key) nAbC123CNTRL mac.tail1234.ts.net"], generation: Int = 3, reads: String = "off") -> String {
        (["vibeswitcher-trust 1", "generation \(generation)", "owner 1234567890123456 user@example.com", "reads \(reads)"] + lines)
            .joined(separator: "\n") + "\n"
    }

    private func parse(_ text: String, _ side: TrustFile.Side = .linux) -> Result<TrustFile, TrustFile.Refusal> {
        TrustFile.parse(Data(text.utf8), side: side)
    }

    @Test func theCanonicalFileReadsWhole() throws {
        let text = Self.linux(["peer \(Self.key) nAbC123CNTRL mac.tail1234.ts.net", "block nPhone1CNTRL", "hint-folded 7"])
        let file = try parse(text).get()
        #expect(file.generation == 3)
        #expect(file.ownerID == 1_234_567_890_123_456 && file.ownerLogin == "user@example.com")
        #expect(file.reads == false)
        #expect(file.peers == [NodePin(fingerprint: Self.key, stableID: "nAbC123CNTRL", name: "mac.tail1234.ts.net")])
        #expect(file.blocks == ["nPhone1CNTRL"] && file.hintFolded == 7)
        #expect(file.text == text)
        #expect(file.peer(stableID: "nAbC123CNTRL") != nil && file.peer(stableID: "nOther1CNTRL") == nil)
        #expect(file.isOwner(id: 1_234_567_890_123_456, login: "user@example.com"))
        #expect(!file.isOwner(id: 1_234_567_890_123_456, login: "User@example.com"))
        #expect(!file.isOwner(id: 1, login: "user@example.com"))
        // No peers is a file too: the generation is kept when the peer set becomes empty.
        #expect(try parse(Self.linux([], generation: 4)).get().peers.isEmpty)
    }

    /// Numbers up to 2^63 - 1 (19 digits) read, as the helper writes them; past it, or 20 digits, the file is refused.
    @Test func numbersReadUpTo2To63Less1() throws {
        let widest = "vibeswitcher-trust 1\ngeneration 9223372036854775807\nowner 9223372036854775807 user@example.com\nreads off\nhint-folded 9223372036854775807\n"
        let file = try parse(widest).get()
        #expect(file.generation == UInt64(Int64.max) && file.ownerID == Int(Int64.max) && file.hintFolded == UInt64(Int64.max))
        for over in ["9223372036854775808", "12345678901234567890"] {
            #expect(throws: TrustFile.Refusal.self) { try parse(widest.replacingOccurrences(of: "owner 9223372036854775807", with: "owner \(over)")).get() }
            #expect(throws: TrustFile.Refusal.self) { try parse(widest.replacingOccurrences(of: "generation 9223372036854775807", with: "generation \(over)")).get() }
        }
    }

    @Test func theMacsFileHasNoReaderLines() throws {
        let mac = "vibeswitcher-trust 1\ngeneration 1\nowner 12 user@example.com\npeer \(Self.key) nAbC123CNTRL linuxhost.tail1234.ts.net\n"
        let file = try parse(mac, .mac).get()
        #expect(file.reads == nil && file.text == mac)
        #expect(throws: TrustFile.Refusal.self) { try parse(Self.linux(), .mac).get() }
        #expect(throws: TrustFile.Refusal.self) { try parse(mac, .linux).get() }
        #expect(throws: TrustFile.Refusal.self) { try parse(mac + "block nPhone1CNTRL\n", .mac).get() }
    }

    /// The cases of the test below, typed on their own: as one argument of `@Test` Linux's type checker gives up on them.
    static let cases1: [String] = [
        "",
        "vibeswitcher-trust 2\ngeneration 3\nowner 1 a\nreads off\n",
        "generation 3\nowner 1 a\nreads off\n",
        linux().dropLast().description,                                       // the last line doesn't end
        linux() + "\n",                                                       // an empty line
        linux().replacingOccurrences(of: "generation 3", with: "generation 03"),
        linux().replacingOccurrences(of: "generation 3", with: "generation 0"),
        linux().replacingOccurrences(of: "generation 3", with: "generation -1"),
        linux().replacingOccurrences(of: "owner 1234567890123456 user@example.com", with: "owner user@example.com"),
        linux().replacingOccurrences(of: "owner 1234567890123456 user@example.com", with: "owner 0 user@example.com"),
        linux().replacingOccurrences(of: "user@example.com", with: "user example.com"),
        linux().replacingOccurrences(of: "reads off", with: "reads maybe"),
        linux().replacingOccurrences(of: "reads off\n", with: ""),
        linux().replacingOccurrences(of: "peer ", with: "peer  "),            // two spaces
        linux().replacingOccurrences(of: " mac.tail1234.ts.net", with: " mac.tail1234.ts.net "),
        linux().replacingOccurrences(of: key, with: key.uppercased()),
        linux().replacingOccurrences(of: key, with: String(key.dropLast())),
        linux().replacingOccurrences(of: "nAbC123CNTRL", with: "n-1"),
        linux().replacingOccurrences(of: "mac.tail1234.ts.net", with: "mac.tail1234.ts.net."),
        linux().replacingOccurrences(of: "mac.tail1234.ts.net", with: "mac.example.com"),
        linux(["peer \(key) nAbC123CNTRL mac.tail1234.ts.net", "peer \(key) nOther1CNTRL two.tail1234.ts.net"]),      // a key twice
        linux(["peer \(key) nAbC123CNTRL mac.tail1234.ts.net", "peer \(other) nAbC123CNTRL two.tail1234.ts.net"]),    // an id twice
        linux(["peer \(key) nAbC123CNTRL mac.tail1234.ts.net", "peer \(other) nOther1CNTRL mac.tail1234.ts.net"]),    // a name twice
        linux(["block nPhone1CNTRL", "peer \(key) nAbC123CNTRL mac.tail1234.ts.net"]),                                // out of order
        linux(["block nPhone1CNTRL", "block nPhone1CNTRL"]),
        linux(["hint-folded 0"]),
        linux(["hint-folded 7", "hint-folded 8"]),
        linux(["allow everyone"]),
        linux().replacingOccurrences(of: "user@example.com", with: "us\u{e9}r@example.com"),
        linux().replacingOccurrences(of: "\n", with: "\r\n"),
    ]

    @Test(arguments: cases1)
    func anythingElseIsNoTrust(_ text: String) {
        #expect(throws: TrustFile.Refusal.self) { try parse(text).get() }
    }

    @Test func fivePeersOrSixtyFiveBlocksAreRefused() {
        func peers(_ count: Int) -> [String] {
            (0..<count).map { "peer \(String(format: "%064x", $0 + 1)) nPeer\($0)CNTRL p\($0).tail1234.ts.net" }
        }
        #expect((try? parse(Self.linux(peers(4))).get()) != nil)
        #expect(throws: TrustFile.Refusal.self) { try parse(Self.linux(peers(5))).get() }
        let blocks = (0..<65).map { "block nPhone\($0)CNTRL" }
        #expect((try? parse(Self.linux(Array(blocks.prefix(64)))).get()) != nil)
        #expect(throws: TrustFile.Refusal.self) { try parse(Self.linux(blocks)).get() }
    }

    // MARK: The reader

    /// A scratch base holding `etc/vibeswitcher/<uid>/trust`, every folder and the file this account's, 0755 and 0644:
    /// what root's are, with the test's own uid standing for root's.
    private func base(_ text: String?) throws -> (base: String, file: URL) {
        let base = scratch.url("trust-base")
        let folder = base.appendingPathComponent("etc/vibeswitcher/\(getuid())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: base.path)
        let file = folder.appendingPathComponent("trust")
        if let text { try write(text, to: file) }
        return (base.path, file)
    }

    private func write(_ text: String, to file: URL) throws {
        try Data(text.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
    }

    private func reader(_ base: String) -> TrustReader {
        TrustReader(side: .linux, uid: getuid(), base: base, owner: { _, uid in uid == getuid() ? 0 : uid })
    }

    @Test func missingIsNoTrust() throws {
        let (base, file) = try base(nil)
        let reader = reader(base)
        #expect(throws: TrustFile.Refusal.self) { try reader.read().get() }
        try write(Self.linux(), to: file)
        #expect(try reader.read().get().generation == 3)
    }

    @Test func malformedIsNoTrust() throws {
        let (base, _) = try base(Self.linux().replacingOccurrences(of: "reads off", with: "reads perhaps"))
        #expect(throws: TrustFile.Refusal.self) { try reader(base).read().get() }
    }

    @Test func aFileAnotherAccountCouldWriteIsNoTrust() throws {
        let (base, file) = try base(Self.linux())
        let reader = reader(base)
        #expect(try reader.read().get().generation == 3)
        try FileManager.default.setAttributes([.posixPermissions: 0o664], ofItemAtPath: file.path)
        #expect(throws: TrustFile.Refusal.self) { try reader.read().get() }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        // Root's by the seam only: read as the account it really is, it is refused.
        #expect(throws: TrustFile.Refusal.self) { try TrustReader(side: .linux, uid: getuid(), base: base).read().get() }
    }

    @Test func aLinkInTheChainIsNoTrust() throws {
        let (base, file) = try base(Self.linux())
        let real = file.deletingLastPathComponent().appendingPathComponent("real")
        try FileManager.default.moveItem(at: file, to: real)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: real)
        #expect(throws: TrustFile.Refusal.self) { try reader(base).read().get() }
    }

    @Test func aLowerGenerationIsNoTrust() throws {
        let (base, file) = try base(Self.linux(generation: 3))
        let reader = reader(base)
        #expect(try reader.read().get().generation == 3)
        try write(Self.linux(generation: 4), to: file)
        #expect(try reader.read().get().generation == 4)
        // Rolled back: refused for as long as this host runs, and again once the newer one is back.
        try write(Self.linux(generation: 3), to: file)
        #expect(throws: TrustFile.Refusal.self) { try reader.read().get() }
        #expect(reader.highest == 4)
        try write(Self.linux(generation: 4), to: file)
        #expect(try reader.read().get().generation == 4)
    }
}
