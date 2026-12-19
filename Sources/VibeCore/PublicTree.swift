import Foundation

/// What the public repository's tree must not hold, and the scrub that writes a public tree from a private one: one
/// table (`scripts/public-tree.table`) read by the tool (`scripts/public-tree.sh`, which writes the tree) and by
/// `PublicTreeLintTests` (which fails when a file holds a listed fact). The table is public itself, so it names a
/// private value by a generic pattern or by a salted SHA-256 of the word, never in clear. A hash of a short word
/// resists reading and search engines, not guessing: anyone with a list of candidates can test them.
///
/// Table lines, tab-separated, `#` starts a comment line:
///
///     call  NAME  VALUE                       the setting of one of the user's calls (one line each)
///     WHEN  drop  KIND  GLOB                  the file is removed ("dir/" a folder, `*` within a name, `**` across)
///     WHEN  keep  KIND  GLOB                  the file is copied as it is and not read (LICENSE)
///     WHEN  encoded KIND GLOB                 a generated file whose embed lines (see `embedLines`) hold encoded files: the
///                                         plain-word pass skips those lines, whose decoded bytes `encodedWords` reads
///     WHEN  regex KIND  PATTERN  TEMPLATE [GLOB]   each match is replaced by TEMPLATE ($1…), in GLOB's files only
///                                         when GLOB is given; ICU syntax. A match that its template leaves as it is
///                                         is no fact (a placeholder already in place).
///     WHEN  word  KIND  SHA256  PLACEHOLDER   a word whose salted hash is SHA256 is replaced, in the word's case
///     WHEN  flag  KIND  PATTERN               a match is reported and never replaced: the scrub fails on it
///
/// WHEN is `-` (always) or `NAME=VALUE` (only while that call has that value).
///
/// A word is found written plain, hex- or base64-encoded (`encodedWords`); only the plain form is replaced, so an encoded
/// one fails the scrub until a row rewrites the line that holds it.
public enum PublicTree {
    /// The salt in front of a lower-cased word before hashing: `PublicTree.hash("word")`.
    public static let salt = "vibeswitcher-public-tree:"

    /// The file the scrub writes at the root of a public tree: with it, PublicTreeLintTests reads the whole
    /// repository; without it (the private repository before the cutover) it reads the scrub's output instead.
    public static let marker = ".public-tree"

    public static func hash(_ word: String) -> String {
        SHA256.hash(data: Data((salt + word.lowercased()).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public struct Finding: Equatable, CustomStringConvertible, Sendable {
        public var path: String
        public var line: Int
        public var kind: String
        public var description: String { "\(path):\(line) (\(kind))" }
        public init(path: String, line: Int, kind: String) {
            self.path = path
            self.line = line
            self.kind = kind
        }
    }

    public struct TableError: Error, CustomStringConvertible {
        public var description: String
    }

    public struct Table: Sendable {
        public struct Rule: @unchecked Sendable {
            public enum Action: Sendable { case drop, keep, regex, word, flag, encoded }
            public var action: Action
            public var kind: String
            public var path: NSRegularExpression?
            public var pattern: NSRegularExpression?
            public var hash: String = ""
            public var replacement: String = ""

            /// A regex rule with a glob reads only the files it names; every other rule reads every file.
            func applies(to file: String) -> Bool {
                guard action == .regex, let path else { return true }
                return path.firstMatch(in: file, range: NSRange(file.startIndex..., in: file)) != nil
            }
        }

        public var calls: [String: String] = [:]
        public var rules: [Rule] = []

        public init(rules: [Rule] = [], calls: [String: String] = [:]) {
            self.rules = rules
            self.calls = calls
        }

        /// Parses the table; a rule whose call has another value is left out. Throws on a line it can't read.
        public init(text: String) throws {
            var pending: [(when: String, fields: [String], line: Int)] = []
            for (index, raw) in text.components(separatedBy: "\n").enumerated() {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.isEmpty || line.hasPrefix("#") { continue }
                let fields = raw.components(separatedBy: "\t").filter { !$0.isEmpty }
                if fields.first == "call" {
                    guard fields.count == 3 else { throw TableError(description: "line \(index + 1): call NAME VALUE") }
                    calls[fields[1]] = fields[2]
                    continue
                }
                guard fields.count >= 4 else { throw TableError(description: "line \(index + 1): WHEN ACTION KIND …") }
                pending.append((fields[0], Array(fields.dropFirst()), index + 1))
            }
            for (when, fields, line) in pending {
                if when != "-" {
                    let parts = when.split(separator: "=", maxSplits: 1).map(String.init)
                    guard parts.count == 2, calls[parts[0]] != nil else {
                        throw TableError(description: "line \(line): \(when) names no call")
                    }
                    if calls[parts[0]] != parts[1] { continue }
                }
                let kind = fields[1]
                func regex(_ text: String) throws -> NSRegularExpression {
                    do { return try NSRegularExpression(pattern: text) } catch {
                        throw TableError(description: "line \(line): \(error)")
                    }
                }
                switch (fields[0], fields.count) {
                case ("drop", 3): rules.append(Rule(action: .drop, kind: kind, path: try Self.glob(fields[2])))
                case ("encoded", 3): rules.append(Rule(action: .encoded, kind: kind, path: try Self.glob(fields[2])))
                case ("keep", 3): rules.append(Rule(action: .keep, kind: kind, path: try Self.glob(fields[2])))
                case ("flag", 3): rules.append(Rule(action: .flag, kind: kind, pattern: try regex(fields[2])))
                case ("regex", 4), ("regex", 5):
                    rules.append(Rule(action: .regex, kind: kind, path: fields.count == 5 ? try Self.glob(fields[4]) : nil,
                                      pattern: try regex(fields[2]), replacement: fields[3]))
                case ("word", 4):
                    guard fields[2].count == 64, fields[2].allSatisfy(\.isHexDigit) else {
                        throw TableError(description: "line \(line): a word is its SHA-256, 64 hex digits")
                    }
                    rules.append(Rule(action: .word, kind: kind, hash: fields[2].lowercased(), replacement: fields[3]))
                default: throw TableError(description: "line \(line): can't read \(fields.joined(separator: " "))")
                }
            }
        }

        public init(contentsOf url: URL) throws {
            try self.init(text: String(contentsOf: url, encoding: .utf8))
        }

        /// "docs/lead/" a folder and all under it; `*` any characters but "/", `**` any; anchored at the root.
        static func glob(_ text: String) throws -> NSRegularExpression {
            var pattern = "^"
            var characters = Array(text)[...]
            while let character = characters.popFirst() {
                if character == "*", characters.first == "*" {
                    characters = characters.dropFirst()
                    pattern += ".*"
                } else if character == "*" {
                    pattern += "[^/]*"
                } else {
                    pattern += NSRegularExpression.escapedPattern(for: String(character))
                }
            }
            pattern += text.hasSuffix("/") ? "" : "$"
            return try NSRegularExpression(pattern: pattern)
        }

        func first(_ action: Rule.Action, path: String) -> Rule? {
            rules.first { $0.action == action && $0.path?.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)) != nil }
        }

        /// Whether the public tree leaves `path` out.
        public func drops(_ path: String) -> Bool { first(.drop, path: path) != nil }
        /// The UTF-16 ranges of `text`'s embed lines when the table lists `path` as a generated file of encoded embeds.
        func embeds(in text: String, path: String) -> [Range<Int>] {
            first(.encoded, path: path) == nil ? [] : PublicTree.embedLines(in: text)
        }

        /// Whether the public tree takes `path` as it is, unread.
        public func keeps(_ path: String) -> Bool { first(.keep, path: path) != nil }

        var words: [String: Rule] {
            Dictionary(rules.filter { $0.action == .word }.map { ($0.hash, $0) }, uniquingKeysWith: { first, _ in first })
        }

        /// The listed facts in `text`, the file at `path`: (line, kind), in order.
        public func findings(in text: String, path: String) -> [Finding] {
            if drops(path) { return [Finding(path: path, line: 0, kind: first(.drop, path: path)!.kind)] }
            if keeps(path) { return [] }
            var found = Set<[String]>()
            func add(_ location: Int, _ kind: String) {
                let line = text.utf16.prefix(location).count { $0 == 10 } + 1
                found.insert([String(line), kind])
            }
            let range = NSRange(text.startIndex..., in: text)
            for rule in rules where (rule.action == .regex || rule.action == .flag) && rule.applies(to: path) {
                for match in rule.pattern!.matches(in: text, range: range) {
                    if rule.action == .regex {
                        let matched = (text as NSString).substring(with: match.range)
                        let replaced = rule.pattern!.replacementString(for: match, in: text, offset: 0, template: rule.replacement)
                        if matched == replaced { continue }
                    }
                    add(match.range.location, rule.kind)
                }
            }
            let table = words
            for (span, rule) in PublicTree.words(in: text, table: table, skipping: embeds(in: text, path: path)) {
                add(span.location, rule.kind)
            }
            // A word written hex- or base64-encoded (a test vector's bytes, a fixture's blob): reported, never
            // replaced (its lengths and digests would be wrong), so the scrub fails on it and the table needs a row.
            for (location, kind) in PublicTree.encodedWords(in: text, table: table) { add(location, kind) }
            // A fact in the file's own path counts too, as line 0.
            var named: [Finding] = []
            if scrubbed(path: path, scope: "") != path { named.append(Finding(path: path, line: 0, kind: "path")) }
            return named + found.map { Finding(path: path, line: Int($0[0])!, kind: $0[1]) }
                .sorted { ($0.line, $0.kind) < ($1.line, $1.kind) }
        }

        /// `text`, the file at `path`, with every regex and word rule applied; flags are left for `findings` to report.
        public func scrubbed(_ text: String, path: String = "") -> String {
            var text = text
            for rule in rules where rule.action == .regex && rule.applies(to: path) {
                text = rule.pattern!.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                                              withTemplate: rule.replacement)
            }
            let table = words
            let spans = PublicTree.words(in: text, table: table, skipping: embeds(in: text, path: path))
            guard !spans.isEmpty else { return text }
            let utf16 = Array(text.utf16)
            var out: [UInt16] = []
            out.reserveCapacity(utf16.count)
            var at = 0
            for (span, rule) in spans {
                out += utf16[at..<span.location]
                let original = String(decoding: utf16[span.location..<(span.location + span.length)], as: UTF16.self)
                out += PublicTree.cased(rule.replacement, like: original).utf16
                at = span.location + span.length
            }
            out += utf16[at...]
            return String(decoding: out, as: UTF16.self)
        }

        /// A path with its folders' and its name's facts replaced the same way.
        public func scrubbed(path: String, scope: String = "") -> String {
            path.split(separator: "/", omittingEmptySubsequences: false).map { scrubbed(String($0), path: scope) }
                .joined(separator: "/")
        }
    }

    /// `placeholder` in the case of `original`: all lower, ALL UPPER, or Capitalised.
    static func cased(_ placeholder: String, like original: String) -> String {
        let letters = original.filter(\.isLetter)
        if !letters.isEmpty, letters.allSatisfy(\.isUppercase), letters.count > 1 { return placeholder.uppercased() }
        if let first = letters.first, first.isUppercase { return placeholder.prefix(1).uppercased() + placeholder.dropFirst() }
        return placeholder
    }

    /// Where the listed words are in `text`, as UTF-16 ranges, in order and not overlapping. A word is one to three
    /// pieces in a row: a piece is a run of ASCII letters or digits, cut where a lower-case letter meets a capital and
    /// where a letter meets a digit; pieces join when nothing or one of "-", "_", ".", " " stands between them. So
    /// "Name", "nameTests", "NAME_2" and "na-me" all hold the word "name" (the last as two pieces joined).
    static func words(in text: String, table: [String: Table.Rule], skipping: [Range<Int>] = []) -> [(NSRange, Table.Rule)] {
        words(in: text, matcher: WordMatcher(table), skipping: skipping)
    }

    /// The table's words as `words(in:)` compares them: built once for many texts (`encodedWords` reads many short ones).
    struct WordMatcher {
        let rules: [Table.Rule]
        /// Digests as bytes: a window's digest is compared without writing it out in hex.
        let index: [Data: Int]
        init(_ table: [String: Table.Rule]) {
            rules = Array(table.values)
            index = Dictionary(uniqueKeysWithValues: rules.enumerated().map { (PublicTree.bytes(hex: $0.element.hash), $0.offset) })
        }
    }

    static func words(in text: String, matcher: WordMatcher, skipping: [Range<Int>] = []) -> [(NSRange, Table.Rule)] {
        guard !matcher.rules.isEmpty else { return [] }
        let units = Array(text.utf16)
        func isAlnum(_ u: UInt16) -> Bool { (u >= 48 && u <= 57) || (u >= 65 && u <= 90) || (u >= 97 && u <= 122) }
        func isDigit(_ u: UInt16) -> Bool { u >= 48 && u <= 57 }
        func isUpper(_ u: UInt16) -> Bool { u >= 65 && u <= 90 }
        func isLower(_ u: UInt16) -> Bool { u >= 97 && u <= 122 }
        // Pieces: (start, end), and whether the next one may join this one.
        var pieces: [(start: Int, end: Int, joinsNext: Bool)] = []
        var at = 0
        while at < units.count {
            guard isAlnum(units[at]) else { at += 1; continue }
            var end = at + 1
            while end < units.count, isAlnum(units[end]) {
                let (a, b) = (units[end - 1], units[end])
                if (isLower(a) && isUpper(b)) || (isDigit(a) != isDigit(b)) { break }
                end += 1
            }
            if let last = pieces.last {
                // Joins when adjacent (a cut inside a run) or one separator apart.
                let gap = at - last.end
                let joins = gap == 0 || (gap == 1 && [45, 95, 46, 32].contains(units[last.end]))
                pieces[pieces.count - 1].joinsNext = joins
            }
            pieces.append((at, end, false))
            at = end
        }
        // FNV-1a of the lower-cased letters of a window, so most windows are tested without building a string; a
        // window's verdict (the rule's index, or -1) is kept by that hash. A word is 3 to 40 letters.
        let rules = matcher.rules, index = matcher.index
        let salted = Array(salt.utf8)
        var verdicts: [UInt64: Int] = [:]
        var found: [(NSRange, Table.Rule)] = []
        var letters: [UInt16] = []
        var piece = 0
        while piece < pieces.count {
            var matched: (end: Int, rule: Int)?
            var hash: UInt64 = 0xcbf29ce484222325
            letters.removeAll(keepingCapacity: true)
            var last = piece
            while last < pieces.count, last < piece + 3 {
                for u in units[pieces[last].start..<pieces[last].end] {
                    let lower = isUpper(u) ? u + 32 : u
                    letters.append(lower)
                    hash = (hash ^ UInt64(lower)) &* 0x100000001b3
                }
                guard letters.count <= 40 else { break }
                if letters.count >= 3 {
                    let verdict: Int
                    if let known = verdicts[hash] { verdict = known } else {
                        var input = salted
                        input.append(contentsOf: letters.map { UInt8(truncatingIfNeeded: $0) })
                        verdict = index[Data(SHA256.hash(data: input))] ?? -1
                        verdicts[hash] = verdict
                    }
                    if verdict >= 0 { matched = (last, verdict) }
                }
                guard pieces[last].joinsNext else { break }
                last += 1
            }
            if let matched {
                let start = pieces[piece].start
                if skipping.contains(where: { $0.contains(start) }) { piece += 1; continue }
                found.append((NSRange(location: start, length: pieces[matched.end].end - start), rules[matched.rule]))
                piece = matched.end + 1
            } else {
                piece += 1
            }
        }
        return found
    }

    /// The embed lines of a generated file: inside a triple-quoted `base64:` literal (scripts/webapp-embed.sh writes an embedded
    /// file so, base64 in lines of 76), each line that is indented base64 characters only, "=" padding at the end of
    /// the last, and nothing else. Their UTF-16 ranges, line ends left out. A line outside such a literal is never one.
    static func embedLines(in text: String) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var at = 0
        var inside = false
        for line in text.utf16.split(separator: 10, omittingEmptySubsequences: false) {
            defer { at += line.count + 1 }
            var body = line.drop { $0 == 32 }
            while body.last == 13 { body = body.dropLast() }
            let trimmed = String(decoding: body, as: UTF16.self)
            if !inside {
                inside = trimmed.hasSuffix("base64: \"\"\"")
                continue
            }
            if trimmed.hasPrefix("\"\"\"") { inside = false; continue }
            let letters = body.prefix { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 43 || $0 == 47 }
            let padding = body.dropFirst(letters.count)
            if letters.count >= 4, padding.count <= 2, padding.allSatisfy({ $0 == 61 }) { ranges.append(at..<(at + line.count)) }
        }
        return ranges
    }

    /// Where a listed word is in `text` hex- or base64-encoded: (the UTF-16 offset of the run that holds it, "KIND in
    /// hex" or "KIND in base64"), a run once. A run is 6 or more hex digits (either case, read from both offsets) or 4
    /// or more characters of base64's alphabets, standard and URL-safe (read from each of the 4 offsets, padding
    /// optional). In its bytes a word is any 3 to 40 letters or digits in a row, either case: encoded alone, inside a
    /// vector's bytes between length fields, or right after a header or length byte that reads as a letter (a CBOR
    /// text string's, a 65-byte field's), which a word's boundaries in plain text would miss. Encoded text (every byte
    /// printable: a web asset, a JSON blob) keeps the boundaries a separator makes, so no word there spans the end of
    /// one English word and the start of the next.
    static func encodedWords(in text: String, table: [String: Table.Rule]) -> [(Int, String)] {
        guard !table.isEmpty else { return [] }
        let matcher = WordMatcher(table)
        let units = Array(text.utf16)
        func hexValue(_ u: UInt16) -> UInt8? {
            switch u {
            case 48...57: UInt8(u - 48)
            case 65...70: UInt8(u - 55)
            case 97...102: UInt8(u - 87)
            default: nil
            }
        }
        func base64Value(_ u: UInt16) -> UInt8? {
            switch u {
            case 65...90: UInt8(u - 65)
            case 97...122: UInt8(u - 71)
            case 48...57: UInt8(u + 4)
            case 43, 45: 62  // "+", "-"
            case 47, 95: 63  // "/", "_"
            default: nil
            }
        }
        func isAlnum(_ b: UInt8) -> Bool { (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122) }
        let rules = matcher.rules, index = matcher.index
        let salted = Array(salt.utf8)
        // A window's verdict (the rule's index, or -1) by the FNV-1a hash of its letters, kept for the whole text.
        var verdicts: [UInt64: Int] = [:]
        var letters: [UInt8] = []
        /// The first listed word that is any 3 to 40 letters in a row of `letters`: decoded bytes have no word
        /// boundaries, so a header or length byte that reads as a letter may stand right before the word, and the
        /// next field's bytes right after it.
        func listed(in letters: [UInt8]) -> Table.Rule? {
            guard letters.count >= 3 else { return nil }
            for start in 0..<(letters.count - 2) {
                var hash: UInt64 = 0xcbf29ce484222325
                for end in start..<min(letters.count, start + 40) {
                    hash = (hash ^ UInt64(letters[end])) &* 0x100000001b3
                    guard end - start >= 2 else { continue }
                    let verdict: Int
                    if let known = verdicts[hash] { verdict = known } else {
                        var input = salted
                        input.append(contentsOf: letters[start...end])
                        verdict = index[Data(SHA256.hash(data: input))] ?? -1
                        verdicts[hash] = verdict
                    }
                    if verdict >= 0 { return rules[verdict] }
                }
            }
            return nil
        }
        func isPrintable(_ b: UInt8) -> Bool { (b >= 0x20 && b <= 0x7E) || b == 9 || b == 10 || b == 13 }
        /// The first listed word in `bytes`, any 3 to 40 letters or digits in a row, lower-cased. In binary bytes (one
        /// not printable) a single "-", "_", "." or " " between two of them joins the run, as it joins a word's pieces
        /// in plain text. Bytes that are all printable are text, whose words have boundaries: there a run is letters
        /// and digits only (a lone header byte glued to the word still counts), and whole pieces join as in plain text.
        func word(in bytes: [UInt8]) -> Table.Rule? {
            let binary = bytes.contains { !isPrintable($0) }
            letters.removeAll(keepingCapacity: true)
            for (at, byte) in bytes.enumerated() {
                if isAlnum(byte) {
                    letters.append(byte >= 65 && byte <= 90 ? byte + 32 : byte)
                } else if binary, [45, 95, 46, 32].contains(byte), at > 0, isAlnum(bytes[at - 1]), at + 1 < bytes.count,
                          isAlnum(bytes[at + 1]) {
                    continue
                } else {
                    if let rule = listed(in: letters) { return rule }
                    letters.removeAll(keepingCapacity: true)
                }
            }
            if let rule = listed(in: letters) { return rule }
            if binary { return nil }
            return words(in: String(decoding: bytes, as: UTF8.self), matcher: matcher).first?.1
        }
        var found: [(Int, String)] = []
        var digits: [UInt8] = []
        var bytes: [UInt8] = []
        for (form, value, minimum, offsets) in [("hex", hexValue, 6, 2), ("base64", base64Value, 4, 4)]
            as [(String, (UInt16) -> UInt8?, Int, Int)] {
            var at = 0
            while at < units.count {
                guard value(units[at]) != nil else { at += 1; continue }
                var end = at + 1
                while end < units.count, value(units[end]) != nil { end += 1 }
                defer { at = end }
                guard end - at >= minimum else { continue }
                digits.removeAll(keepingCapacity: true)
                for unit in units[at..<end] { digits.append(value(unit)!) }
                for offset in 0..<offsets {
                    bytes.removeAll(keepingCapacity: true)
                    if form == "hex" {
                        var index = offset
                        while index + 1 < digits.count { bytes.append(digits[index] << 4 | digits[index + 1]); index += 2 }
                    } else {
                        // Four characters make three bytes; a tail of two or three (no padding) makes one or two.
                        var bits: UInt32 = 0, count = 0
                        for digit in digits[offset...] {
                            bits = bits << 6 | UInt32(digit)
                            count += 6
                            if count >= 8 { count -= 8; bytes.append(UInt8(truncatingIfNeeded: bits >> UInt32(count))) }
                        }
                    }
                    if bytes.count >= 3, let rule = word(in: bytes) {
                        found.append((at, "\(rule.kind) in \(form)"))
                        break
                    }
                }
            }
        }
        return found
    }

    static func bytes(hex: String) -> Data {
        var data = Data()
        var characters = hex[...]
        while characters.count >= 2 {
            data.append(UInt8(characters.prefix(2), radix: 16) ?? 0)
            characters = characters.dropFirst(2)
        }
        return data
    }

    /// The files of a tree at `root`: relative path → contents, every regular file under it but `.git`.
    public static func files(under root: URL) -> [String] {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return [] }
        var found: [String] = []
        let base = root.standardizedFileURL.path
        for case let url as URL in walker {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            let path = String(url.standardizedFileURL.path.dropFirst(base.count + 1))
            if path == ".git" || path.hasPrefix(".git/") { walker.skipDescendants(); continue }
            if values?.isRegularFile == true || values?.isSymbolicLink == true { found.append(path) }
        }
        return found.sorted()
    }

    /// A file's text: UTF-8, or Latin-1 a byte a character (so a fact in a binary is still found), and whether it was UTF-8.
    public static func text(of data: Data) -> (text: String, utf8: Bool) {
        if let text = String(data: data, encoding: .utf8) { return (text, true) }
        return (String(data: data, encoding: .isoLatin1) ?? "", false)
    }

    /// Scrubs the tree at `root` in place: drops, renames and rewrites files, then writes the marker. Returns what it
    /// couldn't fix: a flag's match, or a fact in a file that isn't text (a picture can't be rewritten: drop it).
    @discardableResult
    public static func scrub(tree root: URL, table: Table) throws -> [Finding] {
        let manager = FileManager.default
        var unfixed: [Finding] = []
        let all = files(under: root)
        let dropped = Set(all.filter(table.drops))
        for path in all {
            let url = root.appendingPathComponent(path)
            if table.drops(path) { try manager.removeItem(at: url); continue }
            if table.keeps(path) { continue }
            var target = url
            let renamed = table.scrubbed(path: path)
            if renamed != path {
                target = root.appendingPathComponent(renamed)
                try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try manager.moveItem(at: url, to: target)
            }
            if (try? manager.destinationOfSymbolicLink(atPath: target.path)) != nil {
                let destination = try manager.destinationOfSymbolicLink(atPath: target.path)
                let fixed = table.scrubbed(path: destination)
                if fixed != destination {
                    try manager.removeItem(at: target)
                    try manager.createSymbolicLink(atPath: target.path, withDestinationPath: fixed)
                }
                continue
            }
            guard let data = manager.contents(atPath: target.path) else { continue }
            let (text, utf8) = Self.text(of: data)
            guard utf8 else {
                unfixed += table.findings(in: text, path: renamed).filter { $0.kind != "path" }
                continue
            }
            var fixed = table.scrubbed(text, path: path)
            if path.hasSuffix(".md") { fixed = unlinked(fixed, in: path, dropped: dropped) }
            if fixed != text {
                // Write in place, so the file's mode (an executable script) stays.
                let handle = try FileHandle(forWritingTo: target)
                try handle.truncate(atOffset: 0)
                try handle.write(contentsOf: Data(fixed.utf8))
                try handle.close()
            }
            unfixed += table.findings(in: fixed, path: renamed)
        }
        try pruneEmptyFolders(under: root)
        try "This tree is the public one: PublicTreeLintTests reads every file of it (scripts/public-tree.table).\n"
            .write(to: root.appendingPathComponent(marker), atomically: true, encoding: .utf8)
        return unfixed
    }

    /// `[text](target)` → `text` (and `![alt](target)` → `alt`) where target is a file the public tree drops, or a
    /// folder all of whose files it drops: a public doc keeps its words, not a dead link.
    static let markdownLink = try! NSRegularExpression(pattern: #"!?\[([^\]]*)\]\(\s*<?([^)\s>#]*)(#[^)\s>]*)?>?(?:\s+"[^"]*")?\s*\)"#)

    static func unlinked(_ text: String, in file: String, dropped: Set<String>) -> String {
        guard !dropped.isEmpty else { return text }
        let folder = (file as NSString).deletingLastPathComponent
        var result = text
        for match in markdownLink.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            let target = (text as NSString).substring(with: match.range(at: 2))
            guard !target.isEmpty, !target.contains("://"), !target.hasPrefix("mailto:") else { continue }
            let resolved = normalized(target.hasPrefix("/") ? String(target.dropFirst()) : (folder as NSString).appendingPathComponent(target))
            let prefix = resolved.hasSuffix("/") ? resolved : resolved + "/"
            let inside = dropped.filter { $0.hasPrefix(prefix) }
            guard dropped.contains(resolved) || !inside.isEmpty else { continue }
            let words = (text as NSString).substring(with: match.range(at: 1))
            result = (result as NSString).replacingCharacters(in: match.range, with: words)
        }
        return result
    }

    /// "a/b/../c/./d" → "a/c/d".
    static func normalized(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/") {
            if part == "." { continue }
            if part == "..", !parts.isEmpty, parts.last != ".." { parts.removeLast(); continue }
            parts.append(part)
        }
        return parts.joined(separator: "/")
    }

    static func pruneEmptyFolders(under root: URL) throws {
        let manager = FileManager.default
        guard let walker = manager.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        var folders: [URL] = []
        for case let url as URL in walker where (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            if url.lastPathComponent == ".git" { walker.skipDescendants(); continue }
            folders.append(url)
        }
        for folder in folders.sorted(by: { $0.path.count > $1.path.count }) where (try? manager.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
            try manager.removeItem(at: folder)
        }
    }
}
