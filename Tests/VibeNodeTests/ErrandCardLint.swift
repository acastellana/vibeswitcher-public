import Foundation
import Testing
@testable import VibeNode

/// Nothing but the two views and the keep serializes an errand card (the errands design's slice 1): `ErrandCard` is no
/// `Codable` anywhere; `userValue` is read only where the user's clients get it (the `errandCards` stream, `errand.cards`);
/// `ErrandStatus` is built only by the desk (the stamped asker's answer); a card's draft is touched only where it is set,
/// cleared, shown to the user, or taken by the terminal's answer; the keep holds no draft at all; and no file outside the
/// errands' own (and the three that wire them) names the card. Comments don't count.
struct ErrandCardLint {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Every Swift source under `Sources/`, by its path from the repository, without its comment lines.
    static func sources() throws -> [(path: String, code: String)] {
        let root = repo.appendingPathComponent("Sources")
        let files = (FileManager.default.enumerator(atPath: root.path)?.allObjects as? [String] ?? []).filter { $0.hasSuffix(".swift") }
        return try files.sorted().map { file in
            let text = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            let code = text.split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
            return ("Sources/" + file, code)
        }
    }

    static func matches(_ pattern: String, _ text: String) -> Bool {
        (try? NSRegularExpression(pattern: pattern))?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    @Test func onlyTheViewsAndTheKeepEncodeIt() throws {
        let sources = try Self.sources()
        #expect(sources.count > 100, "read the sources")
        let errands = "Sources/VibeNode/Errands/"
        let wiring: Set<String> = ["Sources/VibeNode/Server/ErrandRequests.swift", "Sources/VibeNode/Server/NodeLive.swift"]
        // The wire's schema and its samples (`WireVectors`: a card as a reading page gets it, through `userValue`).
        let wire: Set<String> = ["Sources/VibeNode/Live/Wire/WireSchema.swift", "Sources/VibeNode/Live/Wire/WireVectors.swift"]
        for (path, code) in sources {
            #expect(!Self.matches(#"(struct|extension)\s+ErrandCard\b[^{]*\b(Codable|Encodable|Decodable)\b"#, code), "\(path) makes an errand card Codable")
            if Self.matches(#"\bErrandCard\b"#, code) {
                #expect(path.hasPrefix(errands) || wiring.contains(path) || wire.contains(path), "\(path) names ErrandCard")
            }
            if Self.matches(#"\.userValue\b"#, code) {
                #expect(["Sources/VibeNode/Errands/ErrandViews.swift", "Sources/VibeNode/Server/NodeLive.swift",
                         "Sources/VibeNode/Server/ErrandRequests.swift", "Sources/VibeNode/Live/Wire/WireVectors.swift"].contains(path), "\(path) reads an errand card's userValue")
            }
            if Self.matches(#"\bErrandStatus\("#, code) {
                #expect(["Sources/VibeNode/Errands/ErrandViews.swift", "Sources/VibeNode/Errands/ErrandDesk.swift"].contains(path), "\(path) builds an ErrandStatus")
            }
            if path.hasPrefix(errands) || wiring.contains(path), Self.matches(#"\bcard\??\.draft\b|\bdraft\s*:\s*\.init"#, code) {
                #expect(["Sources/VibeNode/Errands/Errands.swift", "Sources/VibeNode/Errands/ErrandAnswers.swift",
                         "Sources/VibeNode/Server/ErrandRequests.swift"].contains(path), "\(path) touches an errand card's draft")
            }
            if path.hasPrefix(errands), Self.matches(#"JSONEncoder\(\)|\.encode\("#, code) {
                #expect(path == "Sources/VibeNode/Errands/ErrandKeep.swift", "\(path) encodes in the errands' folder")
            }
        }
        let keep = try #require(sources.first { $0.path == "Sources/VibeNode/Errands/ErrandKeep.swift" })
        #expect(!keep.code.contains("draft"), "the keep names no draft")
        let record = try #require(sources.first { $0.path == "Sources/VibeNode/Errands/ErrandRecord.swift" })
        #expect(!record.code.contains("draft"), "the record names no draft")
    }
}
