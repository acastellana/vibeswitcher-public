import Foundation
import VibeCore

/// What a signed approval binds besides its words: a **SHA-256 of content**, never a git commit id alone (a commit id is SHA-1 of a
/// description of content; this is SHA-256 of the content). The acting node computes it itself, before it asks (`Requests.windowContent`),
/// shows it shortened on the sheet (`short`: first and last 8 hex), puts it in the description the Enclave key signs, and recomputes it
/// from the act it is about to take: a signature over anything else, or content that moved between the sheet and the act, is refused.
/// Portable code: `Tests/Fixtures/content-vectors.json` holds vectors computed by an independent program (docs/superpowers/specs/2026-12-08-v2-mac-window.md, "Content").
public struct ApprovalContent: Codable, Equatable, Sendable {
    /// `tree` (SHA-256 over a commit's whole tree, file by file), `files` (over a list of named SHA-256 digests: a build's files as
    /// root recorded them, the held items a config accept would seal), or `range` (over each commit of a pushed range and its tree).
    public var kind: String
    /// Lower-case hex.
    public var sha256: String
    /// The commit the content is of (the tip, for a range), 40 hex, when it names one.
    public var commit: String?
    /// A range's base (the remote's tip the range starts after), 40 hex.
    public var base: String?

    public init(kind: String, sha256: String, commit: String? = nil, base: String? = nil) {
        self.kind = kind
        self.sha256 = sha256
        self.commit = commit
        self.base = base
    }

    /// What the sheet shows: the first 8 and the last 8 hex digits.
    public var short: String { ContentDigest.short(sha256) }
}

public enum ContentDigest {
    public static let treeScheme = "vibeswitcher-tree-v1"
    public static let filesScheme = "vibeswitcher-files-v1"
    public static let rangeScheme = "vibeswitcher-range-v1"

    public static func short(_ digest: String) -> String {
        digest.count > 16 ? String(digest.prefix(8)) + "…" + String(digest.suffix(8)) : digest
    }

    static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
    public static func sha256(_ data: Data) -> String { hex(Data(SHA256.hash(data: data))) }

    /// One entry of a commit's tree as `git ls-tree -r -z --full-tree` lists it: its mode (`100644`), type (`blob`, or `commit` for a
    /// submodule's pinned commit), object id and path bytes.
    public struct TreeEntry: Equatable, Sendable {
        public var mode: String
        public var type: String
        public var object: String
        public var path: Data
        public init(mode: String, type: String, object: String, path: Data) {
            self.mode = mode
            self.type = type
            self.object = object
            self.path = path
        }
    }

    /// `files`: SHA-256 of `filesScheme`, a newline, then each `name NUL sha256 LF` in the order of the names' UTF-8 bytes.
    public static func files(_ entries: [String: String]) -> String {
        var data = Data((filesScheme + "\n").utf8)
        for name in entries.keys.sorted(by: { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }) {
            data += Data(name.utf8) + Data([0]) + Data((entries[name] ?? "").utf8) + Data("\n".utf8)
        }
        return sha256(data)
    }

    /// `tree`: SHA-256 of `treeScheme`, a newline, then each entry as `mode SP type SP digest TAB path LF`, in the order of the paths'
    /// bytes, where `digest` is the SHA-256 of a blob's content (`blobDigest(object)`; a symlink's blob is its target's text) and, for a
    /// submodule's `commit` entry, the pinned commit's id as listed. nil when a blob's digest can't be had: nothing is bound to a part.
    public static func tree(_ entries: [TreeEntry], blobDigest: (String) -> String?) -> String? {
        var data = Data((treeScheme + "\n").utf8)
        for entry in entries.sorted(by: { Array($0.path).lexicographicallyPrecedes(Array($1.path)) }) {
            let digest: String
            if entry.type == "blob" {
                guard let found = blobDigest(entry.object) else { return nil }
                digest = found
            } else {
                digest = entry.object
            }
            data += Data("\(entry.mode) \(entry.type) \(digest)\t".utf8) + entry.path + Data("\n".utf8)
        }
        return sha256(data)
    }

    /// `range`: SHA-256 of `rangeScheme`, a newline, `base ID LF` (`-` for none), then each commit of the range, oldest first, as
    /// `id SP treeDigest LF` (`tree` of that commit). Every commit's whole content is in it, so a range can't change without it.
    public static func range(base: String?, commits: [(id: String, tree: String)]) -> String {
        var text = rangeScheme + "\nbase \(base ?? "-")\n"
        for commit in commits { text += "\(commit.id) \(commit.tree)\n" }
        return sha256(Data(text.utf8))
    }
}
