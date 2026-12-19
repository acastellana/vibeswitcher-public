import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// The one reader's bounds (`PluginDesk.read`), whatever a folder holds: a look opens `examineAtMost` pairs at most and
/// logs a bounded number of lines; a forged pair is verified and removed whatever session it names; the host's pairs of
/// sessions that may not ask are kept but not opened again while so; a settled request's files go unread; a request the
/// host stamped that doesn't read as one goes, its asker named.
struct PluginReaderTests {
    private let scratch = Scratch()

    private struct Folder {
        let book = LeadVault.Book()
        let vaults: URL
        let folder: URL
        var vault: LeadVault { book.vault(folder: vaults, as: { .app }) }

        func names(_ suffix: String) -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(suffix) }.sorted()
        }
    }

    private func folder() -> Folder { Folder(vaults: scratch.url("vaults"), folder: scratch.url("probe-requests")) }

    /// One look, as `stamped` gives the next one what this one kept: the lines it logged too.
    private func look(_ at: Folder, opened: Set<String>, trusted: [String: WalletStamp], resume: String?,
                      settled: Set<String> = []) -> (found: PluginDesk.Found<ShellRequest>, lines: [String]) {
        var lines: [String] = []
        let found = PluginDesk.read(folder: at.folder, decode: { try ShellRequest.parse($0) }, trusted: trusted, vault: at.vault, opened: opened,
                                    settled: settled, resume: resume, now: Date(), plugin: "probe", note: { lines.append($0) })
        return (found, lines)
    }

    /// The looks a folder of `count` pairs takes to be read through at most.
    private func looks(_ count: Int) -> Int { (count + PluginDesk.examineAtMost - 1) / PluginDesk.examineAtMost }

    /// 10 × `readAtMost` pairs whose digest is of their own bytes, each with a forged seal and a random session (none
    /// the user's), and a live session's request after them: every look opens `examineAtMost` at most and logs a few
    /// lines; the forged ones are verified and removed as not the host's, all of them within the looks the flood takes;
    /// the live one is read.
    @Test func aFloodOfForgedPairsIsReadBoundedAndRemoved() throws {
        let at = folder()
        let flood = 10 * PluginDesk.readAtMost
        for _ in 0..<flood {
            try PluginLifecycleTests.file(UUID().uuidString.lowercased(), session: UUID().uuidString.lowercased(), in: at.folder, book: at.book,
                                          vaults: at.vaults, forged: true)
        }
        let live = UUID().uuidString.lowercased()
        try PluginLifecycleTests.file(PluginLifecycleTests.last, session: live, in: at.folder, book: at.book, vaults: at.vaults)
        var (trusted, resume): ([String: WalletStamp], String?) = ([:], nil)
        var (read, taken, lines) = ([String](), 0, [Int]())
        while taken < looks(flood + 1) {
            let (found, said) = look(at, opened: [live], trusted: trusted, resume: resume)
            taken += 1
            #expect(found.examined <= PluginDesk.examineAtMost, "look \(taken) opened \(found.examined)")
            lines.append(said.count)
            #expect(said.filter { $0.contains("isn't the session host's; removed") }.count <= PluginDesk.removedNamedAtMost)
            (trusted, resume) = (found.trusted, found.resume)
            read += found.requests.map(\.ask.id)
        }
        #expect(lines.allSatisfy { $0 <= PluginDesk.removedNamedAtMost + 3 }, "lines a look: \(lines)")
        #expect(at.names(".json") == ["\(PluginLifecycleTests.last).json"] && at.names(".seal") == ["\(PluginLifecycleTests.last).seal"],
                "\(at.names(".json").count) left after \(taken) looks")
        #expect(read.contains(PluginLifecycleTests.last))
    }

    /// 10 × `readAtMost` pairs the host stamped for sessions that ended, before a live session's request: kept (they're
    /// the host's), worked through within the looks they take, each look opening `examineAtMost` at most; after that a
    /// look opens the live one alone and logs nothing: however many of them, it is read at once.
    @Test func endedSessionsPairsAreNotOpenedAgainWhileTheirSessionCantAsk() throws {
        let at = folder()
        let flood = 10 * PluginDesk.readAtMost
        let ended = (0..<10).map { _ in UUID().uuidString.lowercased() }
        for index in 0..<flood {
            try PluginLifecycleTests.file(PluginLifecycleTests.early(index), session: ended[index % ended.count], in: at.folder, book: at.book, vaults: at.vaults)
        }
        let live = UUID().uuidString.lowercased()
        try PluginLifecycleTests.file(PluginLifecycleTests.last, session: live, in: at.folder, book: at.book, vaults: at.vaults)
        var (trusted, resume): ([String: WalletStamp], String?) = ([:], nil)
        var (read, taken) = ([String](), 0)
        while taken < looks(flood + 1) {
            let (found, _) = look(at, opened: [live], trusted: trusted, resume: resume)
            taken += 1
            #expect(found.examined <= PluginDesk.examineAtMost)
            (trusted, resume) = (found.trusted, found.resume)
            read += found.requests.map(\.ask.id)
        }
        #expect(read.contains(PluginLifecycleTests.last))
        let (found, said) = look(at, opened: [live], trusted: trusted, resume: resume)
        #expect(found.requests.map(\.ask.id) == [PluginLifecycleTests.last] && found.examined == 1, "opened \(found.examined)")
        #expect(said.isEmpty, "\(said)")
        #expect(at.names(".json").count == flood + 1, "the host's own pairs are kept")
        // One of those sessions may ask again (no longer a team's, say): its pairs are opened again, and read.
        let back = look(at, opened: [live, ended[0]], trusted: found.trusted, resume: found.resume).found
        #expect(back.requests.count == min(flood / ended.count + 1, PluginDesk.readAtMost), "\(back.requests.count)")
    }

    /// More of the user's requests than a look reads (answered shell requests keep their files a week), one of them with
    /// an open card: every look gives that one, wherever the look starts, so its card is never taken for gone.
    @Test func aRequestWithAnOpenCardIsReadAtEveryLook() throws {
        let at = folder()
        let live = UUID().uuidString.lowercased()
        for index in 0..<(PluginDesk.readAtMost + 6) {
            try PluginLifecycleTests.file(PluginLifecycleTests.early(index), session: live, in: at.folder, book: at.book, vaults: at.vaults)
        }
        try PluginLifecycleTests.file(PluginLifecycleTests.last, session: live, in: at.folder, book: at.book, vaults: at.vaults)
        var (trusted, resume): ([String: WalletStamp], String?) = ([:], nil)
        var starts: Set<String?> = []
        for _ in 0..<4 {
            starts.insert(resume)
            var lines: [String] = []
            let found = PluginDesk.read(folder: at.folder, decode: { try ShellRequest.parse($0) }, trusted: trusted, vault: at.vault, opened: [live],
                                        resume: resume, always: [PluginLifecycleTests.last], now: Date(), plugin: "probe", note: { lines.append($0) })
            #expect(found.requests.contains { $0.ask.id == PluginLifecycleTests.last }, "from \(String(describing: resume))")
            #expect(found.requests.count <= PluginDesk.readAtMost + 1)
            (trusted, resume) = (found.trusted, found.resume)
        }
        #expect(starts.count > 1, "the looks started from different names")
    }

    /// An external plugin's settled requests: their files go, unread, and don't count against a look.
    @Test func settledPairsAreRemovedUnread() throws {
        let at = folder()
        let live = UUID().uuidString.lowercased()
        var settled: Set<String> = []
        for index in 0..<(PluginDesk.examineAtMost + 6) {
            try PluginLifecycleTests.file(PluginLifecycleTests.early(index), session: live, in: at.folder, book: at.book, vaults: at.vaults)
            settled.insert("probe:\(PluginLifecycleTests.early(index))")
        }
        try PluginLifecycleTests.file(PluginLifecycleTests.last, session: live, in: at.folder, book: at.book, vaults: at.vaults)
        let (found, _) = look(at, opened: [live], trusted: [:], resume: nil, settled: settled)
        #expect(found.requests.map(\.ask.id) == [PluginLifecycleTests.last] && found.examined == 1)
        #expect(at.names(".json") == ["\(PluginLifecycleTests.last).json"] && at.names(".seal") == ["\(PluginLifecycleTests.last).seal"])
    }

    /// A pair the host stamped for a session that may ask, whose bytes don't read as a request, or name another id: removed
    /// (it was read again, and logged, at every look), and its asker named, to be told why (`stamped`).
    @Test func aStampedRequestThatDoesntReadIsRemovedAndItsAskerNamed() throws {
        let at = folder()
        let live = UUID().uuidString.lowercased()
        let garbled = UUID().uuidString.lowercased(), misnamed = UUID().uuidString.lowercased()
        try PluginLifecycleTests.file(garbled, session: live, in: at.folder, book: at.book, vaults: at.vaults, bytes: Data(#"{"not":"a request"}"#.utf8))
        let other = try ShellRequest(id: UUID().uuidString.lowercased(), session: live, cwd: at.folder.path, command: "echo hi", label: "probe",
                                     createdAt: Date()).encoded()
        try PluginLifecycleTests.file(misnamed, session: live, in: at.folder, book: at.book, vaults: at.vaults, bytes: other)
        let (found, said) = look(at, opened: [live], trusted: [:], resume: nil)
        #expect(found.requests.isEmpty)
        #expect(Set(found.rejected.map(\.id)) == [garbled, misnamed] && found.rejected.allSatisfy { $0.session == live }, "\(found.rejected)")
        #expect(found.rejected.first { $0.id == garbled }?.why.contains("didn't read as a request") == true)
        #expect(at.names(".json").isEmpty && at.names(".seal").isEmpty)
        #expect(said.filter { $0.contains("; removed") }.count == 2, "\(said)")
        #expect(found.trusted.isEmpty)
    }
}
