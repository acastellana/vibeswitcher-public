import Foundation
import VibeCore

/// The errands' record (the errands design's slice 1): append-only, in the node's state folder
/// (`<root>/v2/errand-record.jsonl`): each ask with the stamp's asker, each settle with who and when, the answer and the act.
/// Never a draft (a draft is in the server's memory only). A private record of the user's: never the board, `LeadMail` or
/// the brief. It is a file: where sessions aren't boxed (any Mac; a Linux node in plain mode) a session can read it.
///
/// Each line has a key (`asked:<card>`, `settled:<card>`: the design read's A4) and is appended once: every append goes
/// through one serial queue that checks its line against an index of what the record holds under its key, by content
/// (built at the restore by reading the record back from its end to a day before the oldest card still owed a line), so
/// an effect run again after a restart doesn't write its line twice, and a line someone else wrote under its key doesn't
/// stand for it (the round-five review's item 5).
public final class ErrandRecord: @unchecked Sendable {
    public let url: URL
    private let root: URL
    private let writes = DispatchQueue(label: "vibenode.errands.record", qos: .utility)
    private let note: (String) -> Void
    /// The irreversible steps' boundaries (`Errands.steps`).
    var steps = ErrandSteps()
    /// The lines the record holds, by key, each its bytes without its line break (on `writes`).
    private var index: [String: [Data]] = [:]
    /// Where the index is read back from (nil: nothing was owed a line at the restore), and whether that read failed.
    private var indexSince: Date?
    private var indexFailed = false
    /// How the record's bytes are read (a test's seam: a read that fails).
    var read: @Sendable (Int32, UnsafeMutableRawPointer?, Int, off_t) -> Int = { pread($0, $1, $2, $3) }

    public init(root: URL, note: @escaping (String) -> Void) {
        self.root = root
        self.url = root.appendingPathComponent("v2", isDirectory: true).appendingPathComponent("errand-record.jsonl")
        self.note = note
    }

    /// `card` admitted; `then` (on the record's queue) whether its line is in the record.
    func asked(_ card: ErrandCard, then: @escaping @Sendable (Bool) -> Void = { _ in }) {
        var line: [String: NodeWire.Value] = [
            "event": .string("asked"), "key": .string("asked:\(card.id)"), "id": .string(card.id), "request": .string(card.request),
            "kind": .string(card.ask.kind.rawValue), "question": .string(card.ask.question), "options": .array(card.ask.options.map(NodeWire.Value.string)),
            "blocks": .int(card.ask.blocks.count), "at": .date(card.admittedAt),
            "asker": .object(["session": .string(card.asker.session), "startedAt": .double(card.asker.startedAt),
                              "role": .string(card.asker.role.rawValue), "project": .string(card.asker.project)]),
        ]
        if let after = card.ask.after { line["after"] = .string(after) }
        append(key: "asked:\(card.id)", .object(line), then: then)
    }

    /// `card` settled by `act` (its state, answer and who answered: the record's, never its draft).
    func settled(_ card: ErrandCard, act: String, then: @escaping @Sendable (Bool) -> Void = { _ in }) {
        var line: [String: NodeWire.Value] = ["event": .string("settled"), "key": .string("settled:\(card.id)"), "id": .string(card.id),
                                              "state": .string(card.state.rawValue), "act": .string(act),
                                              "by": card.answeredBy.map(NodeWire.Value.string) ?? .string("nobody"),
                                              "at": .date(card.closedAt ?? card.admittedAt)]
        if let text = card.answerText { line["answer"] = .string(text) }
        append(key: "settled:\(card.id)", .object(line), then: then)
    }

    /// Every line so far (tests).
    public func lines() -> [String] {
        writes.sync {}
        guard let data = PluginDesk.bounded(url, limit: 64 * 1024 * 1024) else { return [] }
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    /// Waits for the appends so far.
    func flush() { writes.sync {} }

    /// The index read back from the record's end to the first line older than `since` (at the restore, for the cards still
    /// owed a line). A read that fails leaves the index failed: no line is appended (each stays owed) until a later append
    /// reads it back.
    func loadIndex(since: Date) {
        writes.async { [self] in
            indexSince = min(indexSince ?? since, since)
            readIndex()
        }
    }

    /// The index read back (on `writes`); false when it couldn't be.
    @discardableResult
    private func readIndex() -> Bool {
        guard let since = indexSince else { return true }
        switch Self.lines(of: url, since: since, read: read) {
        case .success(let found):
            for (key, lines) in found {
                for line in lines where !(index[key] ?? []).contains(where: { Self.same($0, line) }) { index[key, default: []].append(line) }
            }
            indexFailed = false
            closeWholeTail()
            return true
        case .failure(let failure):
            if !indexFailed { note("errands: the record couldn't be read back (\(failure)): its owed lines wait until it can") }
            indexFailed = true
            return false
        }
    }

    /// A whole object at the record's end without its line break (a stop between the line and its break) gets its break
    /// now: it was read back as a line, and the next line starts on its own. A partial one is left (the next append starts
    /// on a fresh line). On `writes`.
    private func closeWholeTail() {
        let descriptor = open(url.path, O_RDWR | O_APPEND | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        var last: UInt8 = 0
        guard fstat(descriptor, &info) == 0, info.st_size > 0, read(descriptor, &last, 1, info.st_size - 1) == 1, last != Self.newline,
              let tail = tail(descriptor, size: Int64(info.st_size)), Self.object(tail) != nil, steps.at(.recordAppend) else { return }
        do { try handle.write(contentsOf: Data([Self.newline])) } catch { note("errands: the record's last line wasn't closed (\(error))") }
    }

    /// Why the record couldn't be read back.
    struct ReadFailure: Error, CustomStringConvertible {
        var description: String
    }

    /// The record's lines by key (each its bytes, without its line break), read backward from its end in chunks until a
    /// line older than `since`. A last line without its line break counts when it is a whole object (a stop between the
    /// line and its break); a partial one is torn, and absent. A missing record holds none; any other failure, a short read
    /// included, is a failure (never an empty index: the round-five review's item 5).
    static func lines(of url: URL, since: Date, read: (Int32, UnsafeMutableRawPointer?, Int, off_t) -> Int) -> Result<[String: [Data]], ReadFailure> {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            let error = errno
            return error == ENOENT ? .success([:]) : .failure(.init(description: "\(url.lastPathComponent) not opened (errno \(error))"))
        }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return .failure(.init(description: "\(url.lastPathComponent) isn't a file")) }
        var end = Int64(info.st_size)
        var carry = Data()
        var found: [String: [Data]] = [:]
        let chunk: Int64 = 256 * 1024
        while end > 0 {
            let start = max(0, end - chunk)
            var bytes = [UInt8](repeating: 0, count: Int(end - start))
            let got = bytes.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count, off_t(start)) }
            guard got == bytes.count else { return .failure(.init(description: "\(url.lastPathComponent): \(got) of \(bytes.count) bytes read at \(start)")) }
            var lines = (Data(bytes) + carry).split(separator: newline, omittingEmptySubsequences: false)
            // The first piece may be a line cut by the chunk: carried into the next read (unless at the file's start).
            carry = start > 0 ? Data(lines.removeFirst()) : Data()
            var older = false
            // The last piece (after the last line break) is parsed too: a whole object is a line, a torn one isn't.
            for line in lines.reversed() where !line.isEmpty {
                guard let object = Self.object(Data(line)), let key = Self.key(object) else { continue }
                found[key, default: []].append(Data(line))
                if let at = (object["at"] as? String).flatMap(NodeWire.date), at < since { older = true }
            }
            if older { break }
            end = start
        }
        return .success(found)
    }

    private static let newline = UInt8(ascii: "\n")

    static func object(_ line: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] }

    /// A line's key (an older line without one: its event and card).
    static func key(_ object: [String: Any]) -> String? {
        (object["key"] as? String) ?? (object["event"] as? String).flatMap { event in (object["id"] as? String).map { "\(event):\($0)" } }
    }

    /// Whether two lines say the same (their objects equal, whatever their keys' order or their numbers' spelling).
    static func same(_ one: Data, _ other: Data) -> Bool {
        guard let one = object(one), let other = object(other) else { return false }
        return NSDictionary(dictionary: one).isEqual(to: other)
    }

    /// The bytes after the record's last line break (nil: none within its last MiB, or unreadable).
    private func tail(_ descriptor: Int32, size: Int64) -> Data? {
        let length = Int(min(size, 1024 * 1024))
        var bytes = [UInt8](repeating: 0, count: length)
        let got = bytes.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count, off_t(size) - off_t(length)) }
        guard got == length else { return nil }
        guard let cut = bytes.lastIndex(of: Self.newline) else { return length == size ? Data(bytes) : nil }
        return Data(bytes[(cut + 1)...])
    }

    private func append(key: String, _ value: NodeWire.Value, then: @escaping @Sendable (Bool) -> Void) {
        let line = NodeWire.line(value)
        let body = line.dropLast()
        let (url, root, note, steps) = (url, root, note, steps)
        writes.async { [self] in
            // An index that couldn't be read back is read again; until it can be, nothing is appended (owed, not done).
            if indexFailed, !readIndex() { return then(false) }
            // Done only when the record holds this very line (its key alone isn't enough: another line under it may say
            // something else).
            if index[key]?.contains(where: { Self.same($0, body) }) == true { return then(true) }
            do {
                try VibePaths.ensurePrivate(url.deletingLastPathComponent(), within: root)
                let descriptor = open(url.path, O_RDWR | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
                guard descriptor >= 0 else { throw CocoaError(.fileWriteNoPermission) }
                let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
                var bytes = line
                var ours = false
                var info = stat()
                if fstat(descriptor, &info) == 0, info.st_size > 0 {
                    var last: UInt8 = 0
                    if read(descriptor, &last, 1, info.st_size - 1) == 1, last != Self.newline {
                        // The record ends without its line break: a whole object there is a line (a stop between it and its
                        // break): it gets its break and counts, and if it is this very line nothing more is written. A
                        // partial one is torn: this line starts on its own. Either way a break goes first.
                        if let tail = tail(descriptor, size: Int64(info.st_size)), let object = Self.object(tail) {
                            if let tailKey = Self.key(object) { index[tailKey, default: []].append(tail) }
                            ours = index[key]?.contains(where: { Self.same($0, body) }) == true
                        }
                        bytes = Data([Self.newline]) + (ours ? Data() : bytes)
                    }
                }
                // The write is the irreversible step (the tail's break with it): a server stopped here wrote none of it
                // (or, a test's torn write, part of it).
                guard steps.at(.recordAppend) else {
                    if let cut = steps.torn(.recordAppend, bytes), !cut.isEmpty { try? handle.write(contentsOf: cut) }
                    return
                }
                try handle.write(contentsOf: bytes)
                if !ours { index[key, default: []].append(Data(body)) }
                then(true)
            } catch {
                note("errands: the record wasn't written (\(error))")
                then(false)
            }
        }
    }
}
