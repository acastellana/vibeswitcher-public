import Foundation
import Testing
@testable import VibeCore
@testable import VibeSwitcher

struct HostHandoverFallbackTests {
    @Test func receiverAndWelcomeMustConfirmTheFallbackWhileTheV1KeyHandoffIsParked() throws {
        let scratch = Scratch()
        let root = scratch.url("handover")
        let socket = root.appendingPathComponent("host.sock").path
        let debug = root.appendingPathComponent("debug")
        try FileManager.default.createDirectory(at: debug, withIntermediateDirectories: true)
        let file = debug.appendingPathComponent("host.log")
        let refusal = "2026-11-29 16:19:37.090 [1293] host: handover refused: this host has no vault key to check its proof with\n"
        let started = "2026-11-29 16:19:37.370 [1293] host: started, build 8, socket " + socket + "\n"
        // A previous install had the same PID, build and cause. Its log cannot explain a later request.
        try Data((refusal + started).utf8).write(to: file)
        let writer = try FileHandle(forWritingTo: file)
        defer { try? writer.close() }
        try writer.seekToEnd()
        let session = HostSession(id: UUID(), tty: "ttys001", childPID: 42, cwd: root.path, command: nil, label: "Shell",
                                  agent: nil, title: "", startedAt: Date(), cols: 80, rows: 24, exit: nil)
        func attempt() throws -> HostHandoverFallback {
            try #require(HostHandoverFallback(pid: 1293, build: 8, sessions: [session], socket: socket))
        }
        func outcome(append: String, pid: Int32? = 1293, build: Int = 8, compatible: Bool = true,
                     sessions: [HostSession]? = nil) throws -> String? {
            let pending = try attempt()
            try writer.write(contentsOf: Data(append.utf8))
            return pending.notice(pid: pid, build: build, requested: 9, compatible: compatible, sessions: sessions ?? [session])
        }

        let recovered = try #require(try outcome(append: refusal + started))
        #expect(recovered.contains("2026-11-27 22:41"))
        #expect(AppHealth.cause(ofLine: recovered, at: "") == nil)
        #expect(try outcome(append: started) == nil)
        #expect(try outcome(append: refusal.replacingOccurrences(of: "[1293]", with: "[1294]") + started) == nil)
        #expect(try outcome(append: refusal.replacingOccurrences(of: "no vault key", with: "no lock") + started) == nil)
        #expect(try outcome(append: refusal + started, pid: nil) == nil)
        #expect(try outcome(append: refusal + started, pid: 1294) == nil)
        #expect(try outcome(append: refusal + started, build: 7) == nil)
        #expect(try outcome(append: refusal + started, compatible: false) == nil)
        #expect(try outcome(append: refusal + started, sessions: []) == nil)
        var pending = try attempt()
        var extra = session
        extra.id = UUID()
        pending.remember([session, extra])
        try writer.write(contentsOf: Data((refusal + started).utf8))
        #expect(pending.notice(pid: 1293, build: 8, requested: 9, compatible: true, sessions: [session]) == nil)
        var ended = session
        ended.exit = .init(status: -1, at: Date())
        #expect(try outcome(append: refusal + started, sessions: [ended]) == nil)
    }
}
