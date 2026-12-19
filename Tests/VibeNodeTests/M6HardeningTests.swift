import Foundation
import Testing
import VibeCore
@testable import VibeNode

struct M6HardeningTests {
    let temp = Scratch()

    @Test func nodeWireUnwrapRejectsDeepNestingAndNonPositiveVersion() {
        let deep = Data((String(repeating: "[", count: 64) + String(repeating: "]", count: 64)).utf8)
        if case .refused(_, let code, _) = NodeWire.unwrap(deep) {
            #expect(code == "not-object")
        } else {
            Issue.record("expected refusal for deep JSON nesting")
        }
        let v0 = Data(#"{"v":0,"id":"1","kind":"status"}"#.utf8)
        if case .refused(_, let code, _) = NodeWire.unwrap(v0) {
            #expect(code == "version")
        } else {
            Issue.record("expected version refusal for v=0")
        }
        let vNeg = Data(#"{"v":-5,"id":"1","kind":"status"}"#.utf8)
        if case .refused(_, let code, _) = NodeWire.unwrap(vNeg) {
            #expect(code == "version")
        } else {
            Issue.record("expected version refusal for v=-5")
        }
    }

    @Test func pluginProgramRejectsNonASCIIDigitsAndUntrustedSymlinkHops() throws {
        #expect(PluginProgram.isPython3N("/usr/bin/python3.12"))
        #expect(!PluginProgram.isPython3N("/usr/bin/python3.\u{0663}")) // Arabic-Indic digit 3
        #expect(!PluginProgram.isPython3N("/usr/bin/python3.\u{FF11}")) // Fullwidth digit 1

        // Symlink hop test: link1 -> link2 -> /bin/sh where link2 lives in a non-root directory.
        let dir = temp.url("hops")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let hop2 = dir.appendingPathComponent("hop2")
        let hop1 = dir.appendingPathComponent("hop1")
        try FileManager.default.createSymbolicLink(atPath: hop2.path, withDestinationPath: "/bin/sh")
        try FileManager.default.createSymbolicLink(atPath: hop1.path, withDestinationPath: hop2.path)
        // Pretend hop1 and its parent are root-owned, while hop2 is user-owned (uid 1000).
        let why = PluginProgram.trusted(hop1.path) { path, _ in
            path == hop2.path ? 1000 : 0
        }
        #expect(why != nil, "intermediate symlink hop owned by non-root must be rejected")
    }

    @Test func pluginProgramELFRejectsDuplicateStrtab() {
        // Minimal 64-bit LE ELF with 1 PT_LOAD + 1 PT_DYNAMIC containing two DT_STRTAB entries.
        var bytes = [UInt8](repeating: 0, count: 512)
        bytes[0] = 0x7F; bytes[1] = 0x45; bytes[2] = 0x4C; bytes[3] = 0x46
        bytes[4] = 2; bytes[5] = 1
        func put64(_ at: Int, _ val: UInt64) {
            for i in 0..<8 { bytes[at + i] = UInt8((val >> (8 * i)) & 0xFF) }
        }
        func put32(_ at: Int, _ val: UInt32) {
            for i in 0..<4 { bytes[at + i] = UInt8((val >> (8 * i)) & 0xFF) }
        }
        func put16(_ at: Int, _ val: UInt16) {
            bytes[at] = UInt8(val & 0xFF); bytes[at + 1] = UInt8((val >> 8) & 0xFF)
        }
        put64(0x20, 64)   // e_phoff
        put16(0x36, 56)   // e_phentsize
        put16(0x38, 2)    // e_phnum
        // PT_LOAD: offset 0, vaddr 0x1000, filesz 512
        put32(64, 1); put64(64 + 8, 0); put64(64 + 16, 0x1000); put64(64 + 32, 512)
        // PT_DYNAMIC: offset 256, vaddr 0x1100, filesz 64
        put32(120, 2); put64(120 + 8, 256); put64(120 + 16, 0x1100); put64(120 + 32, 64)
        // Two DT_STRTAB (tag 5) entries
        put64(256, 5); put64(264, 0x1180)
        put64(272, 5); put64(280, 0x1190)
        let why = PluginProgram.elfRefusal(Data(bytes))
        #expect(why?.contains("duplicate") == true, "\(String(describing: why))")
    }

    @Test func lastingPairingNoncesPartitionsCapPerKey() {
        let base = Date()
        let nonces = LastingPairing.Nonces(since: base.addingTimeInterval(-20))
        // Fill key A up to its per-key cap.
        for i in 0..<LastingPairing.Nonces.perKeyCap {
            #expect(nonces.take("nonce-a-\(i)", keyID: "keyA", at: base, now: base))
        }
        // Key A is now capped, but Key B must still be admitted.
        #expect(!nonces.take("nonce-a-overflow", keyID: "keyA", at: base, now: base))
        #expect(nonces.take("nonce-b-0", keyID: "keyB", at: base, now: base))
    }

    @Test func endpointControlLinesNextHonorsSteadyDeadline() throws {
        var pair: [Int32] = [-1, -1]
        #expect(socketpair(AF_UNIX, Platform.Sockets.stream, 0, &pair) == 0)
        defer { Sys.close(pair[0]); Sys.close(pair[1]) }
        _ = fcntl(pair[0], F_SETFL, fcntl(pair[0], F_GETFL) | O_NONBLOCK)
        let lines = EndpointControl.Lines(fd: pair[0])
        var polls = 0
        let start = Platform.Clock.steadyDate()
        let line = lines.next(stopped: { polls += 1; return false }, idle: 5, deadline: start.addingTimeInterval(0.15))
        #expect(line == nil && polls > 0, "deadline should abort read without returning a line")
    }

    @Test func pluginDeskReadBoundsInvalidNamedJsonFiles() throws {
        let folder = temp.url("plugin-reqs")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let total = PluginDesk.examineAtMost + 20
        for i in 0..<total {
            FileManager.default.createFile(atPath: folder.appendingPathComponent("bad name \(i).json").path, contents: Data("{}".utf8))
        }
        struct DummyAsk: StampedAsk {
            var id: String
            var session: String
            var created: Date
        }
        let vault = LeadVault.Book().vault(folder: temp.url("vaults"), as: { .app })
        let found: PluginDesk.Found<DummyAsk> = PluginDesk.read(
            folder: folder,
            decode: { _ in DummyAsk(id: "x", session: "s", created: Date()) },
            trusted: [:],
            vault: vault,
            opened: [],
            now: Date(),
            plugin: "p",
            note: { _ in }
        )
        #expect(found.examined == PluginDesk.examineAtMost)
        #expect(found.resume != nil)
    }
}
