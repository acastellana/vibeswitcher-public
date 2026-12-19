import Foundation
import VibeCore

/// A show a session files for the user (the errands design's slice 1a, "show, in memory"), version 1: a title and one to
/// four text blocks, each with an optional caption. A closed shape, decoded closed: a field this version doesn't name, a
/// field missing, or a value of another type is `malformed`; a size over its limit is `too large`. Nothing is named in the
/// refusal (the asker's replies are fixed words: `Shows.Refusal`).
///
/// Everything in it is the session's words: pages and the terminal show it marked so, inert.
public struct ShowRequest: Equatable, Sendable {
    public struct Block: Equatable, Sendable {
        public var text: String
        public var caption: String?

        public init(text: String, caption: String? = nil) {
            self.text = text
            self.caption = caption
        }
    }

    /// The request's id (its folder's name and its stamp's `errand`, a UUID, lower case), the filing session (lower case)
    /// and when it was filed (the filer's clock: shown nowhere, a request dated ahead is malformed).
    public var id: String
    public var session: String
    public var created: Date
    public var title: String
    public var blocks: [Block]

    public init(id: String, session: String, created: Date, title: String, blocks: [Block]) {
        self.id = id.lowercased()
        self.session = session.lowercased()
        self.created = created
        self.title = title
        self.blocks = blocks
    }

    // MARK: Limits (in UTF-8 bytes)

    public static let version = 1
    public static let titleBytes = 200
    public static let blocksAtMost = 4
    public static let blockBytes = 8 * 1024
    public static let captionBytes = 200
    /// The most a request file is read: four blocks at their limit in the characters JSON escapes to six bytes
    /// (`\u0001`) would be about 196 KiB; a request that large is refused `too large` without being read whole (the bounded
    /// read stops here), and one that fits has text far within it.
    public static let fileBytes = 64 * 1024

    public static let fields: Set<String> = ["version", "id", "session", "created", "title", "blocks"]
    public static let blockFields: Set<String> = ["text", "caption"]

    /// Why bytes aren't a show: a shape outside version 1, or a size over a limit.
    public enum Refusal: Error, Equatable {
        case malformed
        case tooLarge
    }

    // MARK: Decoding, closed

    /// `bytes` as version 1, or why not.
    public static func decode(_ bytes: Data) throws -> ShowRequest {
        guard let object = (try? JSONSerialization.jsonObject(with: bytes, options: [])) as? [String: Any] else { throw Refusal.malformed }
        guard Set(object.keys) == fields else { throw Refusal.malformed }
        // A number that is a whole 1, never `true` (which JSONSerialization also gives as an NSNumber).
        guard let version = object["version"] as? NSNumber, !Platform.isBoolean(version), version.doubleValue == 1 else {
            throw Refusal.malformed
        }
        guard let id = object["id"] as? String, WalletRequestFormat.isID(id),
              let session = object["session"] as? String, UUID(uuidString: session) != nil,
              let createdText = object["created"] as? String, createdText.utf8.count <= 40, let created = NodeWire.date(createdText),
              let title = object["title"] as? String,
              let blocks = object["blocks"] as? [Any] else { throw Refusal.malformed }
        guard !blocks.isEmpty, blocks.count <= blocksAtMost else { throw blocks.isEmpty ? Refusal.malformed : Refusal.tooLarge }
        var decoded: [Block] = []
        for block in blocks {
            guard let block = block as? [String: Any], Set(block.keys).isSubset(of: blockFields), let text = block["text"] as? String else {
                throw Refusal.malformed
            }
            let caption: String?
            switch block["caption"] {
            case nil: caption = nil
            case let given as String: caption = given
            default: throw Refusal.malformed
            }
            guard text.utf8.count <= blockBytes, (caption?.utf8.count ?? 0) <= captionBytes else { throw Refusal.tooLarge }
            decoded.append(Block(text: text, caption: caption))
        }
        guard title.utf8.count <= titleBytes else { throw Refusal.tooLarge }
        return ShowRequest(id: id, session: session, created: created, title: title, blocks: decoded)
    }

    /// As the filer writes it (keys sorted): what its stamp's digest is of.
    public func encoded() throws -> Data {
        var object: [String: Any] = ["version": Self.version, "id": id, "session": session, "created": NodeWire.dateText(created), "title": title]
        object["blocks"] = blocks.map { block -> [String: Any] in
            var value: [String: Any] = ["text": block.text]
            if let caption = block.caption { value["caption"] = caption }
            return value
        }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}
