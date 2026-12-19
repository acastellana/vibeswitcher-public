import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// E6, the design read's sixth check (the errands design's slice 1a): through filing, listing and dismissing, each
/// succeeding and failing, no show's text, item id or act reaches anything but the tray, its authorised views and the
/// filer's own reply: not the drafts, `accepted` or `status`, the cards or `questions`, the brief or the board, the
/// settings or their records, an export or a file, the logs or the health digest, a notice, a delivery, the vault's
/// approvals or record, or any request's handling. The only thing ever on disk is the filed pair, until it is read.
@Suite(.timeLimit(.minutes(5)))
struct ShowLeakTests {
    private let scratch = Scratch()
    static let marker = "LEAK-MARKER-a-session-wrote"

    /// Every file under `root` holding `needle` (no link followed).
    static func files(under root: URL, holding needles: [String]) -> [String] {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return [] }
        var found: [String] = []
        for case let url as URL in walker {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values?.isRegularFile == true, values?.isSymbolicLink != true, let data = try? Data(contentsOf: url), data.count < 64 * 1024 * 1024 else { continue }
            let text = String(decoding: data, as: UTF8.self)
            if needles.contains(where: { text.contains($0) }) { found.append(url.path) }
        }
        return found
    }

    @Test func noShowEscapesAnyOtherReader() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        world.errands.reviewed = true
        world.errands.stored = "text"
        let live = world.live()
        let page = Recorder()
        world.queue.sync { _ = live.hub.handle(NodeWire.Request(id: "1", kind: "subscribe", args: ["sub": .string("s"), "collection": .string("shows")]), on: page, rights: [.read, .shows]) }
        let lead = try await world.session(label: "Lead")
        try await world.makeLead(lead)
        let worker = try await world.session(label: "Worker")
        try await world.makeWorker(worker, lead: lead)
        let session = try await world.session()
        let words = { (n: Int) in world.request(session, title: "\(Self.marker) title \(n)", blocks: [.init(text: "\(Self.marker) body \(n)", caption: "\(Self.marker) caption")]) }

        // Filing: shown twice, then each refusal with the marker in it.
        #expect(try await world.file(words(1), by: session)?.result?["state"]?.string == "shown")
        #expect(try await world.file(words(2), by: session)?.result?["state"]?.string == "shown")
        #expect(try await world.file(words(3), by: session)?.error?.code == "busy")
        #expect(try await world.file(world.request(worker, title: Self.marker), by: worker)?.error?.code == "role")
        #expect(try await world.file(world.request(lead, title: Self.marker + String(repeating: "x", count: 300)), by: lead)?.error?.code == "bad-args")
        let ids = world.held.map(\.id)
        #expect(ids.count == 2)
        try #require(await eventually(timeout: 30) { ids.allSatisfy { ShowWorld.text(.array(page.messages)).contains($0) } }, "the authorised view has them")
        // Listing: the terminal's and a page's, and a session's refused.
        #expect(await world.socket("show.list", [:])?.result?["shows"]?.array?.count == 2)
        #expect(await world.socket("show.list", [:], from: ErrandWorld.process)?.ok != true)
        // Dismissing: one, one nobody holds, and one from a page that only reads.
        #expect(await world.dismiss(ids[0])?.result?["dismissed"]?.bool == true)
        #expect(await world.dismiss("local:show:\(UUID().uuidString.lowercased())")?.result?["dismissed"]?.bool == false)
        #expect(await world.dismiss(ids[1], rights: .read)?.error?.code == "voice")
        world.queue.sync {}

        let needles = [Self.marker] + ids
        func none(_ text: String, _ reader: String, sourceLocation: SourceLocation = #_sourceLocation) {
            for needle in needles { #expect(!text.contains(needle), "\(reader) holds \(needle)", sourceLocation: sourceLocation) }
        }
        func reply(_ reply: NodeWire.Reply?) -> String { ShowWorld.text(reply?.result ?? reply.map { .string($0.error?.message ?? "") }) }
        // Every other reader.
        let status = await world.socket("status", [:], from: ErrandWorld.process)
        none(reply(status), "status")
        #expect(status?.result?["accepted"]?.array == [])
        none(reply(await world.socket("status", ["health": .bool(true)], from: ErrandWorld.process)), "status --health")
        none(reply(await world.socket("questions", ["all": .bool(true)], from: ErrandWorld.process)), "questions")
        none(reply(await world.socket("board", [:], from: ErrandWorld.process)), "board")
        none(reply(await world.socket("brief", [:])), "the brief")
        none(reply(await world.socket("approve.list", [:])), "approve.list")
        none(reply(await world.socket("settings", [:], from: ErrandWorld.process)), "settings")
        none(reply(await world.socket("errand.cards", ["all": .bool(true)])), "errand.cards")
        none(reply(await world.socket("recent", [:])), "recent")
        none(reply(await world.socket("logs", [:])), "logs")
        none(ShowWorld.text(.array(world.queue.sync { world.engine.cards.cards.values.map(\.value) })), "the engine's cards and their drafts")
        none(ShowWorld.text(.array(world.queue.sync { world.errands.cards.all.map(\.userValue) })), "the errand cards")
        // The vault: no act recorded, no approval, no audit grant.
        #expect(try world.memory.client.userActions(since: 0).isEmpty, "nothing of a show is recorded as the user's")
        // The lines: the health digest's hearer, the log's, the shows' own.
        none(world.serverNotes.value.joined(separator: "\n"), "the health digest's lines")
        none(world.privateNotes.value.joined(separator: "\n"), "the log's lines")
        none(world.showNotes.value.joined(separator: "\n"), "the shows' lines")
        #expect(!world.serverNotes.value.contains { $0.contains("show.") }, "no line about a show kind reaches the health digest: \(world.serverNotes.value)")
        // Nothing on disk: the pairs were removed once read; no file of the node's or the home's holds a word or an id (a
        // delivery, an export, a notice, a record, a keep would be one).
        // The paths found must be none at all (the code review's E6: searching the found paths for the words again let
        // a neutral-named file through); and the search itself finds a neutral-named file that holds one.
        #expect(Self.files(under: world.host.root, holding: needles).isEmpty, "a file under the node's root: \(Self.files(under: world.host.root, holding: needles))")
        #expect(Self.files(under: world.host.home, holding: needles).isEmpty, "a file under the home: \(Self.files(under: world.host.home, holding: needles))")
        let probe = scratch.url("probe-tree")
        try VibePaths.ensurePrivate(probe.appendingPathComponent("export"))
        try VibePaths.writePrivate(Data("a b \(needles[0]) c".utf8), to: probe.appendingPathComponent("export").appendingPathComponent("data-001.bin"))
        #expect(Self.files(under: probe, holding: needles).count == 1, "the search finds a neutral-named file holding a show's word")
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: world.folder.path)) ?? []).isEmpty)
        withExtendedLifetime(live) {}
    }
}
