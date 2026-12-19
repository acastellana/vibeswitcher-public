import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// A show's request is closed and bounded (the errands design's slice 1a): an unknown field, a missing one, a value of
/// another type is malformed; a size past its limit in UTF-8 bytes is too large; an image or a link field is refused as
/// any unknown field is. And a session's words are made inert once, for every client.
struct ShowRequestTests {
    static let id = "7d2e4f60-1a3b-4c5d-8e9f-0a1b2c3d4e5f"
    static let session = "9a4e7c21-3b6d-4f80-a1c2-5d8e0f3b7a64"

    static func object(_ change: (inout [String: Any]) -> Void = { _ in }) -> Data {
        var object: [String: Any] = ["version": 1, "id": id, "session": session, "created": "2026-11-30T10:00:00Z", "title": "A title",
                                     "blocks": [["text": "some text", "caption": "a caption"]]]
        change(&object)
        return try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    static func refusal(_ data: Data) -> ShowRequest.Refusal? {
        do { _ = try ShowRequest.decode(data); return nil } catch let refusal as ShowRequest.Refusal { return refusal } catch { return nil }
    }

    @Test func aWellFormedRequestReadsAndRoundTrips() throws {
        let request = try ShowRequest.decode(Self.object())
        #expect(request.title == "A title" && request.blocks == [.init(text: "some text", caption: "a caption")])
        #expect(try ShowRequest.decode(request.encoded()) == request)
    }

    @Test func anUnknownFieldIsRefused() {
        for extra in ["kind", "question", "options", "after", "x"] {
            #expect(Self.refusal(Self.object { $0[extra] = "y" }) == .malformed, "\(extra)")
        }
        #expect(Self.refusal(Self.object { $0["blocks"] = [["text": "t", "link": "https://example.com"]] }) == .malformed)
        // Missing fields, other types, a version not 1 (true is no 1), an id that isn't a UUID, an empty blocks list.
        for field in ShowRequest.fields { #expect(Self.refusal(Self.object { $0[field] = nil }) == .malformed, "without \(field)") }
        #expect(Self.refusal(Self.object { $0["version"] = 2 }) == .malformed)
        #expect(Self.refusal(Self.object { $0["version"] = true }) == .malformed)
        #expect(Self.refusal(Self.object { $0["id"] = "../etc" }) == .malformed)
        #expect(Self.refusal(Self.object { $0["title"] = 5 }) == .malformed)
        #expect(Self.refusal(Self.object { $0["blocks"] = [] }) == .malformed)
        #expect(Self.refusal(Self.object { $0["blocks"] = [["text": 1]] }) == .malformed)
        #expect(Self.refusal(Self.object { $0["blocks"] = [["text": "t", "caption": 3]] }) == .malformed)
        #expect(Self.refusal(Data("[]".utf8)) == .malformed)
        #expect(Self.refusal(Data("not json".utf8)) == .malformed)
    }

    @Test func anImageFieldIsRefused() {
        for image in ["image", "images", "png", "imageData", "imageURL"] {
            #expect(Self.refusal(Self.object { $0[image] = "AAAA" }) == .malformed, "\(image)")
            #expect(Self.refusal(Self.object { $0["blocks"] = [["text": "t", image: "AAAA"]] }) == .malformed, "a block's \(image)")
        }
    }

    /// Each limit in UTF-8 bytes: at it, taken; one byte past, too large (a two-byte letter counts two).
    @Test func eachSizeLimitHolds() {
        let e = "é"  // two bytes
        #expect(Self.refusal(Self.object { $0["title"] = String(repeating: "a", count: ShowRequest.titleBytes) }) == nil)
        #expect(Self.refusal(Self.object { $0["title"] = String(repeating: "a", count: ShowRequest.titleBytes + 1) }) == .tooLarge)
        #expect(Self.refusal(Self.object { $0["title"] = String(repeating: e, count: ShowRequest.titleBytes / 2) + "a" }) == .tooLarge)
        #expect(Self.refusal(Self.object { $0["blocks"] = [["text": String(repeating: "a", count: ShowRequest.blockBytes)]] }) == nil)
        #expect(Self.refusal(Self.object { $0["blocks"] = [["text": String(repeating: "a", count: ShowRequest.blockBytes + 1)]] }) == .tooLarge)
        #expect(Self.refusal(Self.object { $0["blocks"] = [["text": "t", "caption": String(repeating: "a", count: ShowRequest.captionBytes)]] }) == nil)
        #expect(Self.refusal(Self.object { $0["blocks"] = [["text": "t", "caption": String(repeating: "a", count: ShowRequest.captionBytes + 1)]] }) == .tooLarge)
        #expect(Self.refusal(Self.object { $0["blocks"] = Array(repeating: ["text": "t"], count: ShowRequest.blocksAtMost) }) == nil)
        #expect(Self.refusal(Self.object { $0["blocks"] = Array(repeating: ["text": "t"], count: ShowRequest.blocksAtMost + 1) }) == .tooLarge)
        // The largest request fits the file's bound; escaped to six bytes a character, it doesn't (the read refuses it).
        let largest = Self.object { $0["title"] = String(repeating: "a", count: 200); $0["blocks"] = Array(repeating: ["text": String(repeating: "a", count: 8192), "caption": String(repeating: "a", count: 200)], count: 4) }
        #expect(largest.count <= ShowRequest.fileBytes)
        let escaped = Self.object { $0["blocks"] = Array(repeating: ["text": String(repeating: "\u{01}", count: 8192)], count: 4) }
        #expect(escaped.count > ShowRequest.fileBytes)
    }

    /// Every visual line break becomes one LF in a block, and nothing in a one-line field: one case per character.
    @Test func lineSeparatorsAreNormalised() {
        for separator in ["\u{2028}", "\u{2029}", "\u{0085}", "\u{000B}", "\u{000C}", "\r"] {
            #expect(ShowText.block("one\(separator)two") == "one\ntwo", "\(separator.unicodeScalars.first!.value)")
            #expect(!ShowText.line("one\(separator)two", limit: 100).unicodeScalars.contains { ShowText.breaks.contains($0) }, "\(separator.unicodeScalars.first!.value)")
        }
        #expect(ShowText.block("one\r\ntwo") == "one\ntwo", "CR LF is one break")
        #expect(ShowText.block("a\n\nb") == "a\n\nb")
    }
}
