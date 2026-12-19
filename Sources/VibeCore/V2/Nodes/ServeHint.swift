import Foundation

/// The endpoint's turned-off hint (the two-node design, "Reopening, and who prunes the hint"; the reviews' F4 and
/// round 5's repeated closure): the reader closures made from the page (Turn off, Stop reading from this device), kept
/// in the endpoint's state folder so they hold at once and across its restarts, until the root helper folds them into
/// the trust file. Reader closures only, never node trust.
///
/// Each closing takes a number from a counter kept in the snapshot itself (`next`), which only rises, survives an
/// empty hint and every restart and is never reused. A repeated closing always gets a new number, while storage is
/// coalesced: a device already closed, or `off` while off, keeps one entry, whose number is replaced by the new one. At most `mostEntries` are kept: one more replaces them all with one `overflow` entry, numbered
/// like any other, which closes all reads. The helper folds the entries numbered above the trust file's `hint-folded`
/// and writes the highest number it read there; after a reload the endpoint drops every entry numbered at most
/// `hint-folded` (`prune`).
public struct ServeHint: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case device(String)
        case off
        case overflow
    }

    public struct Entry: Equatable, Sendable {
        public var n: UInt64
        public var kind: Kind
        public init(n: UInt64, kind: Kind) {
            self.n = n
            self.kind = kind
        }
    }

    public static let mostEntries = 64
    /// The counter's last value, kept for a final `overflow`: reaching it closes all reads until the endpoint's state
    /// is reset by the setup line.
    public static let lastNumber = UInt64(Int64.max)

    /// The number the next closing takes.
    public var next: UInt64 = 1
    /// Ascending by number.
    public var entries: [Entry] = []

    public init() {}

    /// The counter ran out: all reads closed for good.
    public var exhausted: Bool { next >= Self.lastNumber }
    /// Every reader is closed (`off`, or an overflow).
    public var allClosed: Bool { entries.contains { $0.kind == .off || $0.kind == .overflow } }
    public func closes(_ device: String) -> Bool { allClosed || entries.contains { $0.kind == .device(device) } }

    /// A closing.
    public mutating func close(_ kind: Kind) {
        if next >= Self.lastNumber {
            next = Self.lastNumber
            entries = [Entry(n: Self.lastNumber, kind: .overflow)]
            return
        }
        let n = next
        next += 1
        // A repeated closing always takes a new number, while storage stays one entry: the entry already kept moves
        // to the new number, so a closing made after the helper read the snapshot is never pruned under the old one
        // (round 5's review: close 7, snapshot, a second close, reload).
        if let kept = entries.firstIndex(where: { $0.kind == kind }) {
            entries.remove(at: kept)
            entries.append(Entry(n: n, kind: kind))
        } else if entries.count >= Self.mostEntries {
            entries = [Entry(n: n, kind: .overflow)]
        } else {
            entries.append(Entry(n: n, kind: kind))
        }
    }

    /// After a reload: every entry numbered at most the trust file's `hint-folded` is dropped (the final overflow never).
    /// A counter at or below `hint-folded` first rises above it (`lift`).
    public mutating func prune(folded: UInt64) {
        if next <= folded { lift(above: folded) }
        entries.removeAll { $0.n <= folded && $0.n != Self.lastNumber }
    }

    /// The helper folds only numbers this counter gave, all below `next`, so `next` at or below the trust file's
    /// `hint-folded` is a counter that started again (its snapshot lost or reset) while the file kept its watermark:
    /// every entry it holds is newer than the fold. They're numbered again just above it, in their order, and the
    /// counter goes on from there; without this the next prune dropped them and the device read again (the blind
    /// check). Past the counter's end, all reads close for good.
    public mutating func lift(above folded: UInt64) {
        let kept = entries.filter { $0.n != Self.lastNumber }
        guard folded < Self.lastNumber - UInt64(Self.mostEntries) - 2 else {
            next = Self.lastNumber
            entries = [Entry(n: Self.lastNumber, kind: .overflow)]
            return
        }
        var n = folded
        entries = kept.map { entry in
            n += 1
            return Entry(n: n, kind: entry.kind)
        } + entries.filter { $0.n == Self.lastNumber }
        next = n + 1
    }

    // MARK: The snapshot

    /// The snapshot's bytes: `{"version":1,"next":9,"entries":[{"n":7,"device":"nAbC123CNTRL"},{"n":8,"off":true}]}`.
    public var encoded: Data {
        let rows = entries.map { entry -> String in
            switch entry.kind {
            case .device(let id): return "{\"n\":\(entry.n),\"device\":\"\(id)\"}"
            case .off: return "{\"n\":\(entry.n),\"off\":true}"
            case .overflow: return "{\"n\":\(entry.n),\"overflow\":true}"
            }
        }
        return Data("{\"version\":1,\"next\":\(next),\"entries\":[\(rows.joined(separator: ","))]}\n".utf8)
    }

    /// The hint a snapshot holds: nil unless it is exactly what `encoded` writes.
    public static func decode(_ data: Data) -> ServeHint? {
        guard data.count <= 64 * 1024, let top = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              Set(top.keys) == ["version", "next", "entries"], (top["version"] as? Int) == 1,
              let next = (top["next"] as? NSNumber)?.uint64Value, next >= 1, next <= lastNumber,
              let rows = top["entries"] as? [[String: Any]], rows.count <= mostEntries else { return nil }
        var hint = ServeHint()
        hint.next = next
        for row in rows {
            guard row.count == 2, let n = (row["n"] as? NSNumber)?.uint64Value else { return nil }
            if let id = row["device"] as? String, TrustFile.isStableID(id) {
                hint.entries.append(Entry(n: n, kind: .device(id)))
            } else if row["off"] as? Bool == true {
                hint.entries.append(Entry(n: n, kind: .off))
            } else if row["overflow"] as? Bool == true {
                hint.entries.append(Entry(n: n, kind: .overflow))
            } else {
                return nil
            }
        }
        guard hint.encoded == data else { return nil }
        // Numbers the counter gave: each below `next` (or the last one), rising.
        guard hint.entries.allSatisfy({ $0.n >= 1 && ($0.n < next || $0.n == lastNumber) }),
              zip(hint.entries, hint.entries.dropFirst()).allSatisfy({ $0.n < $1.n }) else { return nil }
        return hint
    }
}

/// The hint's one writer (the endpoint): every change made on one queue and published as a new snapshot (a temporary
/// file, `fsync`, rename, `fsync` of the folder) before it answers. A snapshot that can't be read at the start closes
/// all reads in memory and is left as it is (the setup line resets the endpoint's state); a change that can't be
/// published still holds in memory. Thread-safe.
public final class ServeHintStore: @unchecked Sendable {
    private let queue = DispatchQueue(label: "vibeswitcher.endpoint.hint")
    private let path: String
    private var hint: ServeHint
    private var unreadable: Bool

    public init(path: String) {
        self.path = path
        if let data = FileManager.default.contents(atPath: path) {
            let read = ServeHint.decode(data)
            hint = read ?? ServeHint()
            unreadable = read == nil
        } else {
            hint = ServeHint()
            unreadable = FileManager.default.fileExists(atPath: path)
        }
    }

    public var snapshot: ServeHint { queue.sync { hint } }
    /// The snapshot couldn't be read at the start: all reads are closed.
    public var isUnreadable: Bool { queue.sync { unreadable } }
    public var allClosed: Bool { queue.sync { unreadable || hint.exhausted || hint.allClosed } }
    public func closes(_ device: String) -> Bool { queue.sync { unreadable || hint.exhausted || hint.closes(device) } }

    /// A closing, published. False when the snapshot couldn't be written (it holds in memory all the same).
    @discardableResult
    public func close(_ kind: ServeHint.Kind) -> Bool {
        queue.sync {
            hint.close(kind)
            return publish()
        }
    }

    /// After a reload, with the trust file's `hint-folded`.
    @discardableResult
    public func prune(folded: UInt64) -> Bool {
        queue.sync {
            let before = hint
            hint.prune(folded: folded)
            return hint == before || publish()
        }
    }

    /// The snapshot written whole and renamed into place. On `queue`.
    private func publish() -> Bool {
        guard !unreadable else { return false }
        let folder = (path as NSString).deletingLastPathComponent
        let partial = path + ".new"
        let fd = open(partial, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        let bytes = Array(hint.encoded)
        let written = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        let synced = fsync(fd)
        Sys.close(fd)
        guard written == bytes.count, synced == 0, rename(partial, path) == 0 else {
            _ = unlink(partial)
            return false
        }
        let held = open(folder, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        if held >= 0 {
            _ = fsync(held)
            Sys.close(held)
        }
        return true
    }
}
