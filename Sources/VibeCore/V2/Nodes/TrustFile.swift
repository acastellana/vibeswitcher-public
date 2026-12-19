import Foundation

/// A node's pins (the two-node design, "The pins"): the root-owned file that names the nodes this one links with, by
/// hand, like ssh's `known_hosts`. Replaced whole under a rising `generation` by the root helper (`vibeswitcher-trust`)
/// and read here, never written. One canonical grammar, checked whole before anything is used or shown: the file is
/// taken only when writing it out again gives the same bytes.
///
///     vibeswitcher-trust 1
///     generation 3
///     owner 1234567890123456 user@example.com
///     reads off                                   (Linux only: the reader grant, T3)
///     peer <64 hex> <stable id> <MagicDNS name>   (at most 4)
///     block <stable id>                           (Linux only, at most 64)
///     hint-folded <n>                             (Linux only, last, written when above 0)
public struct TrustFile: Equatable, Sendable {
    /// Which node's file: linuxhost's carries the reader grant, the blocks and the hint's watermark; the Mac's doesn't.
    public enum Side: Sendable { case linux, mac }

    public struct Refusal: Error, Equatable, Sendable, CustomStringConvertible {
        public let description: String
        public init(_ description: String) { self.description = description }
    }

    public static let header = "vibeswitcher-trust 1"
    /// What turning reads off or blocking a device does, as the helper says it at the prompt and the page will: the
    /// live stream ends and no new read is admitted. Nothing more is claimed (the second review, round 5): delivered
    /// bytes can't be recalled, so a page already open or saved keeps what it showed.
    public static let revocationWords = "This ends the live stream and admits no new reads. It can't recall what was already delivered: a page already open, or one a browser saved, keeps what it showed."
    public static let mostBytes = 4096
    public static let mostPeers = 4
    public static let mostBlocks = 64

    public var generation: UInt64
    /// The Tailscale login the file is bound to: its numeric user id and its login name, byte for byte.
    public var ownerID: Int
    public var ownerLogin: String
    /// The reader grant (Linux): nil on the Mac.
    public var reads: Bool?
    public var peers: [NodePin]
    public var blocks: [String]
    public var hintFolded: UInt64

    public init(generation: UInt64, ownerID: Int, ownerLogin: String, reads: Bool? = nil, peers: [NodePin] = [],
                blocks: [String] = [], hintFolded: UInt64 = 0) {
        self.generation = generation
        self.ownerID = ownerID
        self.ownerLogin = ownerLogin
        self.reads = reads
        self.peers = peers
        self.blocks = blocks
        self.hintFolded = hintFolded
    }

    /// The file's bytes in the canonical grammar.
    public var text: String {
        var lines = [Self.header, "generation \(generation)", "owner \(ownerID) \(ownerLogin)"]
        if let reads { lines.append("reads \(reads ? "on" : "off")") }
        lines += peers.map { "peer \($0.fingerprint) \($0.stableID) \($0.name)" }
        lines += blocks.map { "block \($0)" }
        if hintFolded > 0 { lines.append("hint-folded \(hintFolded)") }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The pinned peer with `stableID`.
    public func peer(stableID: String) -> NodePin? { peers.first { $0.stableID == stableID } }

    /// Whether the file is bound to this login: the numeric id equal and the login name the same bytes.
    public func isOwner(id: Int, login: String) -> Bool { id == ownerID && login.utf8.elementsEqual(ownerLogin.utf8) }

    // MARK: The grammar

    public static func isFingerprint(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// A Tailscale stable id: 4 to 40 ASCII letters and digits.
    public static func isStableID(_ text: String) -> Bool {
        (4...40).contains(text.utf8.count) && text.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
    }

    /// A MagicDNS name: lowercase labels of `a-z`, `0-9` and `-` (1 to 63, not starting or ending with `-`), at least
    /// three of them, ending `.ts.net`, 253 bytes at most, no final dot.
    public static func isName(_ text: String) -> Bool {
        guard text.utf8.count <= 253, text.hasSuffix(".ts.net") else { return false }
        let labels = text.utf8.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
        return labels.count >= 3 && labels.allSatisfy { label in
            (1...63).contains(label.count) && label.first != UInt8(ascii: "-") && label.last != UInt8(ascii: "-")
                && label.allSatisfy { (48...57).contains($0) || (97...122).contains($0) || $0 == UInt8(ascii: "-") }
        }
    }

    /// A decimal number as the file writes one: digits, no leading zero (but `0` itself), at most 19 of them and at
    /// most 2^63 - 1: the helper's one bound too (its `NUMBER` and `OWNER_ID`), so neither writes what the other refuses.
    static func number(_ text: Substring) -> UInt64? {
        guard (1...19).contains(text.utf8.count), text.utf8.allSatisfy({ (48...57).contains($0) }),
              text == "0" || text.utf8.first != UInt8(ascii: "0"), let value = UInt64(text), value <= UInt64(Int64.max) else { return nil }
        return value
    }

    /// A login name: printable ASCII with no space, 1 to 254 bytes.
    static func isLogin(_ text: Substring) -> Bool {
        (1...254).contains(text.utf8.count) && text.utf8.allSatisfy { (0x21...0x7E).contains($0) }
    }

    /// The file `data` holds for `side`, or why it isn't one. Whole or nothing.
    public static func parse(_ data: Data, side: Side) -> Result<TrustFile, Refusal> {
        guard data.count <= mostBytes else { return .failure(.init("larger than \(mostBytes) bytes")) }
        guard data.allSatisfy({ $0 == 0x0A || (0x20...0x7E).contains($0) }), let text = String(data: data, encoding: .utf8) else {
            return .failure(.init("not printable ASCII"))
        }
        guard text.hasSuffix("\n") else { return .failure(.init("its last line doesn't end")) }
        var lines = text.dropLast().split(separator: "\n", omittingEmptySubsequences: false)[...]
        func word(_ line: Substring, _ name: String) -> Substring? {
            line.hasPrefix(name + " ") ? line.dropFirst(name.utf8.count + 1) : nil
        }
        guard lines.popFirst() == Substring(header) else { return .failure(.init("not a trust file of this format (`\(header)`)")) }
        guard let generation = lines.popFirst().flatMap({ word($0, "generation") }).flatMap(number), generation > 0 else {
            return .failure(.init("no generation"))
        }
        guard let owner = lines.popFirst().flatMap({ word($0, "owner") }) else { return .failure(.init("no owner")) }
        let parts = owner.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 2, let id = number(parts[0]), id > 0, id <= UInt64(Int.max), isLogin(parts[1]) else {
            return .failure(.init("the owner isn't a numeric id and a login"))
        }
        var file = TrustFile(generation: generation, ownerID: Int(id), ownerLogin: String(parts[1]))
        if side == .linux {
            switch lines.popFirst() {
            case "reads on": file.reads = true
            case "reads off": file.reads = false
            default: return .failure(.init("no `reads on` or `reads off`"))
            }
        }
        while let line = lines.first, let rest = word(line, "peer") {
            lines.removeFirst()
            let fields = rest.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 3, let pin = NodePin(fingerprint: fields[0], stableID: fields[1], name: fields[2]) else {
                return .failure(.init("a peer line isn't a key, a stable id and a name"))
            }
            file.peers.append(pin)
        }
        if side == .linux {
            while let line = lines.first, let id = word(line, "block") {
                lines.removeFirst()
                guard isStableID(String(id)) else { return .failure(.init("a block line names no stable id")) }
                file.blocks.append(String(id))
            }
            if let line = lines.first, let folded = word(line, "hint-folded") {
                lines.removeFirst()
                guard let n = number(folded), n > 0 else { return .failure(.init("hint-folded isn't a number above 0")) }
                file.hintFolded = n
            }
        }
        guard lines.isEmpty else { return .failure(.init("a line this build doesn't know, or one out of order")) }
        guard file.peers.count <= mostPeers else { return .failure(.init("more than \(mostPeers) peers")) }
        guard file.blocks.count <= mostBlocks else { return .failure(.init("more than \(mostBlocks) blocks")) }
        guard Set(file.peers.map(\.fingerprint)).count == file.peers.count, Set(file.peers.map(\.stableID)).count == file.peers.count,
              Set(file.peers.map(\.name)).count == file.peers.count else {
            return .failure(.init("a key, stable id or name is there twice"))
        }
        guard Set(file.blocks).count == file.blocks.count else { return .failure(.init("a block is there twice")) }
        // One spelling only: what was read is what this build would write.
        guard Data(file.text.utf8) == data else { return .failure(.init("not in the canonical form")) }
        return .success(file)
    }

    /// Where the file is, as the root walk takes it (`Platform.Files.readRootRecord`'s components).
    public static func components(side: Side, uid: uid_t) -> [String] {
        switch side {
        case .linux: return ["etc", "vibeswitcher", String(uid), "trust"]
        case .mac: return ["Library", "Application Support", "VibeSwitcher", "node-\(uid).trust"]
        }
    }
}

/// A host's reading of its trust file (the endpoint on linuxhost; the checked host on the Mac): by the descriptor walk
/// (`Platform.Files.readRootRecord`: every folder and the file root's, no group or other write, no ACL, a regular file,
/// 4 KiB at most), parsed whole, at the host's start, every 30 s and on a reload. **Missing or refused: no link, no
/// reads. A lower generation than this host has seen while it runs: no link, no reads.** Thread-safe.
public final class TrustReader: @unchecked Sendable {
    private let lock = NSLock()
    private let side: TrustFile.Side
    private let components: [String]
    private let base: String
    private let owner: @Sendable (String, uid_t) -> uid_t
    private var seen: UInt64 = 0

    /// `base` and `owner`: the walk's seams (a test's scratch folder, and its own uid standing for root's).
    public init(side: TrustFile.Side, uid: uid_t, base: String = "/", owner: @escaping @Sendable (String, uid_t) -> uid_t = { $1 }) {
        self.side = side
        self.components = TrustFile.components(side: side, uid: uid)
        self.base = base
        self.owner = owner
    }

    /// The highest generation this host has read.
    public var highest: UInt64 { lock.withLock { seen } }

    /// The file now, or why there is no trust.
    public func read() -> Result<TrustFile, TrustFile.Refusal> {
        let path = components.reduce(base == "/" ? "" : base) { $0 + "/" + $1 }
        let data: Data
        switch Platform.Files.readRootRecord(components, base: base, maxBytes: TrustFile.mostBytes, owner: owner) {
        case .failure(let why): return .failure(.init(why.description))
        case .success(let found): data = found
        }
        switch TrustFile.parse(data, side: side) {
        case .failure(let why): return .failure(.init("\(path): \(why.description)"))
        case .success(let file):
            return lock.withLock {
                guard file.generation >= seen else {
                    return .failure(.init("\(path): generation \(file.generation) is lower than \(seen), which this host has read: a rolled-back file is no trust"))
                }
                seen = file.generation
                return .success(file)
            }
        }
    }
}
