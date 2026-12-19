import Foundation
import Testing
@testable import VibeCore
@testable import VibeHost

struct MacRecordStorageTests {
    let scratch = Scratch()
    let key = SymmetricKey(size: .bits256)
    let file: URL
    let path: String
    init() throws {
        let root = scratch.url("node-record")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        file = root.appendingPathComponent("vault.sealed")
        path = root.appendingPathComponent("host.lock").path
    }
    func heldLock() throws -> FileHandle {
        let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        let handle = FileHandle(fileDescriptor: try #require(fd >= 0 ? fd : nil), closeOnDealloc: true)
        try #require(flock(fd, LOCK_EX | LOCK_NB) == 0)
        return handle
    }
    func record(_ lock: FileHandle, create: Bool = false) throws -> MacRecordStorage {
        try MacRecordStorage(file: file, key: key, create: create, lock: lock, lockPath: path)
    }

    @Test func competingColdStartNeverRequestsTheKey() throws {
        let held = try MacRecordStorage.coldLock(path)
        var reads = 0
        func competing() throws {
            _ = try MacRecordStorage.coldStart(file: file, lockPath: path, logPath: nil,
                                               receive: { _ in reads += 1; return key }, wait: { Issue.record("waited") }, notice: { _ in })
        }
        withExtendedLifetime(held) { #expect(throws: (any Error).self) { try competing() } }
        #expect(reads == 0)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func aLoginWaitsForTheNextTerminalOffer() throws {
        var reads = 0
        var waits = 0
        var notices: [String] = []
        let started = try MacRecordStorage.coldStart(file: file, lockPath: path, logPath: nil, receive: { use in
            #expect(use == .create)
            reads += 1
            return reads == 1 ? nil : key
        }, wait: {
            waits += 1
            try #require(waits == 1)
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }, notice: { notices.append($0) })
        #expect(reads == 2 && waits == 1)
        #expect(notices.count == 1 && notices[0].contains("vibeswitcher start"))
        #expect(started.record.ready)
    }

    @Test func restartsRecoverTheCommittedBook() throws {
        let held = try heldLock()
        #expect(throws: (any Error).self) { _ = try self.record(held) }
        let record = try self.record(held, create: true)
        let value = Data(repeating: 9, count: 32)
        #expect(record.ready)
        #expect(record.book.adoptAppKey(value))
        let book = record.book
        let client = LeadVaultV2Client { request in book.v2 { LeadVaultV2.answer(request, from: .app, book: &$0, now: 100, on: true) } }
        _ = try client.setPageActs(level: "trust")
        _ = try client.addActingToken(sha256: String(repeating: "a", count: 64), until: 200)
        book.v2 {
            $0?.actions = [.init(action: "approved", kind: "change", subject: nil, digest: "digest", at: 100)]
            $0?.seals["approved"] = 100
        }
        let reopened = try self.record(held).book
        #expect(reopened.appKey?.data == value)
        #expect(reopened.v2 { $0 } == book.v2 { $0 })
        #expect(throws: (any Error).self) {
            _ = try MacRecordStorage(file: file, key: SymmetricKey(size: .bits256), create: false, lock: held, lockPath: path)
        }
    }

    @Test func conflictsLeaveTheDestinationUntouched() throws {
        let held = try heldLock()
        let other = Data("a restored or damaged vault".utf8)
        try other.write(to: file)
        #expect(throws: (any Error).self) { _ = try record(held, create: true) }
        #expect(try Data(contentsOf: file) == other)
        let names = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
        #expect(!names.contains { $0.contains("didnt-open") })
    }

    @Test func finalCheckRefusesAChangedRecord() throws {
        let held = try heldLock()
        let record = try self.record(held, create: true)
        #expect(record.ready)
        let replacement = Data("a different file".utf8)
        try replacement.write(to: file, options: .atomic)
        #expect(!record.ready)
        #expect(record.book.adoptAppKey(Data(repeating: 8, count: 32)))
        #expect(try Data(contentsOf: file) == replacement)
    }

    @Test func unprovedRestoreNeverOpensTheRecord() throws {
        let held = try heldLock()
        var state = HostHandover.State(fromBuild: 1, startedAt: .distantPast, lockFD: held.fileDescriptor, listenFD: -1, secretFD: nil, sessions: [])
        state.fromCheckedNode = true
        let original = Data("the saved record".utf8)
        try original.write(to: file)
        let result = MacHandoverProof.adopt(state, bytes: Data(), claim: nil, lockPath: path, key: key, vaultFile: file, logPath: nil)
        #expect(throws: (any Error).self) { _ = try result.get() }
        // Even a valid sender's MAC cannot promote a handover with no authenticated book.
        let bytes = try #require(MacHandoverKeeper.encode(state))
        let claim = try #require(MacHandoverProof.make(vaultKey: key, state: bytes, secrets: nil, lockFD: held.fileDescriptor, lockPath: path))
        let missing = MacHandoverProof.adopt(state, bytes: bytes, claim: claim, lockPath: path, key: key, vaultFile: file, logPath: nil)
        #expect(throws: (any Error).self) { _ = try missing.get() }
        #expect(try Data(contentsOf: file) == original)
    }
}
