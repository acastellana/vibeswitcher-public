import Foundation
import VibeCore

/// A show held in the tray (the errands design's slice 1a): what a session filed, as every client gets it, with who filed
/// it in the node's words. In memory only: nothing writes one to disk, and `trayValue` is the only way one leaves the tray
/// (`ShowItemLint`).
public struct ShowItem: Equatable, Sendable {
    /// Who filed it, from the host's stamp and record, never the session's words: its session's id and name (the host's
    /// label, which a session may influence, so drawn quoted and inert), its role and project, and where it works (its
    /// project's folder name, or its own folder's for a user's own session).
    public struct From: Equatable, Sendable {
        public var session: String
        public var name: String
        public var role: ErrandStamp.Role
        public var project: String
        public var place: String
    }

    public struct Block: Equatable, Sendable {
        public var text: String
        public var caption: String?
    }

    /// `<node>:show:<uuid>`, made at admission (never the request's id, which the filer knows).
    public var id: String
    public var from: From
    public var title: String
    public var blocks: [Block]
    /// When it was admitted, by the wall clock: shown, never judged by.
    public var shownAt: Date
    /// When it was admitted, on the continuous clock (`Platform.Clock.continuousSeconds`): what its life is counted on.
    var admitted: TimeInterval

    static func newID() -> String { "\(NodeIds.node):show:\(UUID().uuidString.lowercased())" }

    /// The item for an admitted request: every word the session wrote made inert here, once, for every client (line
    /// breaks the only control kept in a block's text; every other control, format or separator character, bidi controls
    /// and escapes included, a replacement character).
    init(request: ShowRequest, from: From, shownAt: Date, admitted: TimeInterval) {
        id = Self.newID()
        // The label and the place bounded in bytes, in whole grapheme clusters, before the frame is assembled (round
        // seven's finding 5): the node's words around them are never what is cut.
        self.from = From(session: from.session, name: ShowText.label(from.name, bytes: ShowText.nameBytes), role: from.role,
                         project: from.project, place: ShowText.label(from.place, bytes: ShowText.placeBytes))
        title = ShowText.line(request.title, limit: ShowRequest.titleBytes)
        blocks = request.blocks.map { Block(text: ShowText.block($0.text), caption: $0.caption.map { ShowText.line($0, limit: ShowRequest.captionBytes) }) }
        self.shownAt = shownAt
        self.admitted = admitted
    }

    /// The node's line, in its own words, above the session's: who shows this. The session's name is quoted. Never more
    /// than `frameBytes`, since its two variable parts are bounded before it is put together; no client cuts it.
    public var frame: String { Self.frame(name: from.name, role: from.role.rawValue, place: from.place) }

    /// The frame's bound in UTF-8 bytes (and so in code points and characters): the label's and the place's bounds plus
    /// the node's words, whole.
    public static let frameBytes = 400

    /// The frame for a label, a role and a place already bounded (`ShowText.label`).
    public static func frame(name: String, role: String, place: String) -> String {
        "Session \u{201C}\(name)\u{201D}, \(roleWords(role)) in \(place), on this node, shows you this"
    }

    /// The node's words for a role (`a session` for one it doesn't know).
    public static func roleWords(_ role: String) -> String {
        switch ErrandStamp.Role(rawValue: role) {
        case .user?: return "a session of yours"
        case .lead?: return "the lead"
        case .worker?: return "a worker"
        case .verifier?: return "a verifier"
        case nil: return "a session"
        }
    }

    /// Beneath every item, always.
    public static let warning = "A session wrote this. VibeSwitcher never asks for a password or a code here."
    /// The tray's header, the node's words.
    public static let header = "Shown by sessions; VibeSwitcher didn't write it"

    /// The item as the user's clients get it (a page whose token reads, the terminal): what the session wrote under
    /// `words`, which every client shows marked as the session's, inert.
    public var trayValue: NodeWire.Value {
        .object([
            "id": .string(id),
            "frame": .string(frame),
            "warning": .string(Self.warning),
            "session": .string(from.name),
            "role": .string(from.role.rawValue),
            "place": .string(from.place),
            "shownAt": .date(shownAt),
            "endsAt": .date(shownAt.addingTimeInterval(Shows.life)),
            "words": .object([
                "title": .string(title),
                "blocks": .array(blocks.map { .object(["text": .string($0.text), "caption": $0.caption.map(NodeWire.Value.string) ?? .null]) }),
            ]),
        ])
    }
}

/// A session's words made inert for every client (the errands design's slice 1a, its threat notes, and the design read's
/// seventh check).
public enum ShowText {
    /// The most of a session's label, and of its place, in UTF-8 bytes (round seven's finding 5): bounded in bytes, not
    /// in characters, since one character can carry hundreds of combining marks.
    public static let nameBytes = 120
    public static let placeBytes = 160

    /// `text` as one inert line (`line`) of at most `bytes` UTF-8 bytes, cut only between grapheme clusters, an ellipsis
    /// marking a cut; a cluster larger than the room left (one base character with hundreds of combining marks) is cut
    /// with everything after it.
    public static func label(_ text: String, bytes: Int) -> String {
        let whole = ConfigSeal.inert(text, limit: Int.max)
        guard whole.utf8.count > bytes else { return whole }
        let room = bytes - "…".utf8.count
        var kept = "", used = 0
        for cluster in whole {
            let count = String(cluster).utf8.count
            guard used + count <= room else { break }
            kept.append(cluster)
            used += count
        }
        return kept + "…"
    }

    /// Every visual line break a client could draw: LF, CR alone and CR LF, VT, FF, NEL, the line and paragraph separators.
    static let breaks: Set<Unicode.Scalar> = ["\n", "\r", "\u{0B}", "\u{0C}", "\u{85}", "\u{2028}", "\u{2029}"]

    /// One line: every break, control, format (bidi controls among them), separator, private-use or unassigned character a
    /// replacement character (`ConfigSeal.inert`), at most `limit` characters.
    public static func line(_ text: String, limit: Int) -> String { ConfigSeal.inert(text, limit: limit) }

    /// A block's text: each visual line break one LF (a CR LF one), and each line inert as `line` makes it.
    public static func block(_ text: String) -> String {
        var lines: [String] = []
        var current = String.UnicodeScalarView()
        var afterCR = false
        for scalar in text.unicodeScalars {
            if scalar == "\n", afterCR {
                afterCR = false
                continue
            }
            afterCR = scalar == "\r"
            if breaks.contains(scalar) {
                lines.append(String(current))
                current = String.UnicodeScalarView()
            } else {
                current.append(scalar)
            }
        }
        lines.append(String(current))
        return lines.map { ConfigSeal.inert($0, limit: ShowRequest.blockBytes) }.joined(separator: "\n")
    }
}

/// A show as the terminal prints it (`vibeswitcher shows`): the node's line first, then the session's words quoted line by
/// line, each line made inert again here (a server's word is never trusted to be: every control, escape, bidi control and
/// separator a replacement character, so no terminal sequence, hyperlink or colour reaches the screen), then the warning.
public enum ShowTerminal {
    public static func lines(_ show: NodeWire.Value) -> [String] {
        func inert(_ value: NodeWire.Value?, _ limit: Int) -> String { ConfigSeal.inert(value?.string ?? "", limit: limit) }
        // The node's line whole, never cut (round seven's finding 5): the server's when it is within its bound, else put
        // together here from its parts, each bounded first.
        let given = ConfigSeal.inert(show["frame"]?.string ?? "", limit: Int.max)
        let frame = !given.isEmpty && given.utf8.count <= ShowItem.frameBytes ? given
            : ShowItem.frame(name: ShowText.label(show["session"]?.string ?? "", bytes: ShowText.nameBytes), role: show["role"]?.string ?? "",
                             place: ShowText.label(show["place"]?.string ?? "", bytes: ShowText.placeBytes))
        var lines = [frame + ":"]
        let words = show["words"]
        lines.append("  the session's words: \u{201C}\(inert(words?["title"], ShowRequest.titleBytes))\u{201D}")
        for block in words?["blocks"]?.array ?? [] {
            lines.append("    text" + (block["caption"]?.string.map { " (\u{201C}\(ConfigSeal.inert($0, limit: ShowRequest.captionBytes))\u{201D})" } ?? "") + ":")
            lines += ShowText.block(block["text"]?.string ?? "").split(separator: "\n", omittingEmptySubsequences: false).map { "      > " + $0 }
        }
        lines.append("  " + inert(show["warning"], 200) + " Shown at \(inert(show["shownAt"], 40)), until \(inert(show["endsAt"], 40)).")
        return lines
    }
}
