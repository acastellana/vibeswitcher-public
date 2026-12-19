import Foundation
import Testing
@testable import VibeNode

/// One path for a state change in the command line (the architecture review's row 5, 2026-11-22): a state change goes
/// out only through `NodeClient.change`, which takes the token only `TypedWord.said` makes and writes the request's
/// journal entry itself. This keeps the command line's files to it: no journal entry written elsewhere (but a
/// `VibeNode` sequence's own, through its `journal` step, and `status --ack`'s), no state-changing kind sent as a plain
/// `request`, and no read sent through `change`.
@Suite struct CLIChangeLintTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let cli = "Sources/vibeswitcher-cli"

    /// The journal writes allowed outside `NodeClient.swift`, each a line's text (trimmed) and the file it is in: the
    /// start and stop sequences' own entries (`not-promised-ack`, the fallback's `stop`), asked through their `typed`
    /// step, and `status --ack`'s acknowledgement, which is no request.
    static let allowedJournal: Set<String> = [
        "Start.swift: journal: { context.writeJournal($0) },",
        "Stop.swift: journal: { context.writeJournal($0) },",
        "Status.swift: guard context.writeJournal(JournalAck.entry(action: action)) else {",
    ]

    /// The files that may pass `TypedWord.said`'s `also:`: a switch's code accepts its follow-up's `build.seal`.
    static let alsoAllowed: Set<String> = ["Switch.swift", "Update.swift"]

    static func sources() throws -> [(name: String, text: String)] {
        let folder = repo.appendingPathComponent(cli)
        return try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".swift") }.sorted().map {
            ($0, try String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8))
        }
    }

    /// What breaks the rule in `text` (a file named `name`).
    static func problems(_ name: String, _ text: String) throws -> [String] {
        var found: [String] = []
        let sent = try Regex(#"\.(request|change)\("([^"]+)""#)
        let inlineUUIDAction = try Regex(#"\.change\([^)]*\baction:\s*UUID\("#)
        let also = try Regex(#"\balso:"#)
        for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("///") || trimmed.hasPrefix("//") { continue }
            let at = "\(name):\(number + 1)"
            if name != "NodeClient.swift", trimmed.contains("writeJournal("), !allowedJournal.contains("\(name): \(trimmed)") {
                found.append("\(at): a journal entry written outside NodeClient.change: \(trimmed)")
            }
            // `TypedWord.said`'s `also:` (the seal a switch's prompt vouches for too): passed by `switch` and `update`
            // alone, declared in TypedWord.swift's `said` alone.
            if String(line).contains(also), !alsoAllowed.contains(name), !(name == "TypedWord.swift" && trimmed.hasPrefix("static func said(")) {
                found.append("\(at): also: (the seal a switch's code vouches for too) passed outside Switch.swift and Update.swift: \(trimmed)")
            }
            if String(line).contains(inlineUUIDAction) {
                found.append("\(at): change() passes an inline UUID() action id not vouched by TypedWord.said: \(trimmed)")
            }
            for match in String(line).matches(of: sent) {
                guard let how = match.output[1].substring, let kind = match.output[2].substring.map(String.init) else { continue }
                let changes = NodeWire.changesState(kind) || Requests.recorded.contains(kind)
                if how == "request", changes { found.append("\(at): \(kind) changes state, sent without the typed code (use NodeClient.change)") }
                if how == "change", !changes { found.append("\(at): \(kind) changes nothing, sent through change (use request)") }
            }
        }
        return found
    }

    @Test func aStateChangeGoesOnlyThroughChange() throws {
        let files = try Self.sources()
        #expect(files.count > 20)
        let found = try files.flatMap { try Self.problems($0.name, $0.text) }
        #expect(found.isEmpty, Comment(rawValue: found.joined(separator: "\n")))
        // Every state change the command line sends goes through `change` somewhere.
        let changes = files.reduce(0) { $0 + $1.text.components(separatedBy: ".change(").count - 1 }
        #expect(changes >= 14, "\(changes)")
    }

    /// The lint fires on each thing it forbids.
    @Test func theLintFindsEachBreak() throws {
        let fixture = """
        context.writeJournal(NodeJournal.entry(event: "request", action: action, kind: "tell", epoch: epoch))
        switch client.request("tell", args: args) {
        switch client.change("status", action: action, typed: typed) {
        switch client.change(WireKinds.BuildSeal.self, seal, action: UUID().uuidString.lowercased(), typed: typed) {
        switch client.request("status") {
        let said = TypedWord.said(approval: client.approvalRule, action: action, also: .seal(action: other, commit: commit), what: what)
        /// client.request("stop") in a comment is no call
        """
        let found = try Self.problems("Tell.swift", fixture)
        #expect(found.count == 5, Comment(rawValue: found.joined(separator: "\n")))
        #expect(try Self.problems("Switch.swift", "let said = TypedWord.said(approval: a, action: action, also: .seal(action: s, commit: target), what: what)").isEmpty)
        #expect(try Self.problems("TypedWord.swift", "    static func said(approval: Bool, action: String, also seal: AlsoSeal? = nil, what: String) {").isEmpty)
        #expect(try Self.problems("TypedWord.swift", "        return said(approval: a, action: b, also: .seal(action: c, commit: d), what: w)").count == 1)
        #expect(try Self.problems("Start.swift", "            journal: { context.writeJournal($0) },").isEmpty)
    }

    /// `NodeClient.change`'s one gate is the typed code's `TypedVouch` (kind, arguments and action: `TypedVouchTests`),
    /// and the token's only check is that one: no word-only check is left to send the seal's action as anything else.
    @Test func changesGateIsTheTypedVouch() throws {
        let files = Dictionary(uniqueKeysWithValues: try Self.sources().map { ($0.name, $0.text) })
        let client = try #require(files["NodeClient.swift"])
        #expect(client.contains("if NodeWire.changesState(kind), typed?.vouches(kind: kind, args: args, action: action) != true {"))
        let typed = try #require(files["TypedWord.swift"])
        #expect(typed.contains("func vouches(kind: String, args: [String: NodeWire.Value]?, action: String) -> Bool { vouch.vouches(kind: kind, args: args, action: action) }"))
        #expect(!typed.contains("func vouches(for"), "a word-only check is back on Typed")
        #expect(!files.values.contains { $0.contains(".vouches(for:") }, "a word-only check is used in the command line")
    }

    /// What was typed before a prompt is never its answer (F5 of 2026-11-29): in `TypedWord.ask` and `TypedWord.line`,
    /// the type-ahead is flushed (`flushTypedAhead`) before the prompt is written and before the line is read.
    @Test func eachPromptFlushesTheTypeAheadFirst() throws {
        let text = try #require(try Self.sources().first { $0.name == "TypedWord.swift" }?.text)
        for start in ["static func ask(", "static func line("] {
            let body = try #require(text.range(of: start).map { String(text[$0.lowerBound...].prefix(2_500)) }, "\(start) is gone")
            let flush = try #require(body.range(of: "guard flushTypedAhead(fd) else"), "\(start): no flush of the type-ahead")
            let prompt = try #require(body.range(of: ".withCString { Sys.write(fd"), "\(start): no prompt written")
            let read = try #require(body.range(of: "readLine(fd: fd"), "\(start): no line read")
            #expect(flush.lowerBound < prompt.lowerBound && prompt.lowerBound < read.lowerBound, "\(start): the flush must precede the prompt and the read")
        }
    }
}
