import Foundation
import Testing

/// The v2 user's guide (docs/guide/v2-user-guide.md) and its refusal index (docs/guide/v2-refusals.md) stay the code's:
/// a guide that quotes a command the command line doesn't take, an output it never prints, or a refusal it no longer
/// says, misleads the one reader it is for. Part of DocLinksLint, the docs' lint. What it holds:
///
/// - Every `vibeswitcher …` line in a `sh` block names a command `main.swift` dispatches, and each `--flag` on it is one
///   that command's file (or its line of the usage) spells; a `scripts/…` path in such a block is in the repository.
/// - Every `text` block after `<!-- from: FILE… -->` is printed so by the named files: each run of text between
///   placeholders (`<…>`, `…`) lies in their string literals, cut only where the code cuts them (`quoteProblems`).
/// - The refusal index has one entry, `` refused: TEXT ``, for each `Say.refused("…")` the command line makes (its
///   literal text, each interpolation or other operand a `<…>`), and none the code no longer makes; the typed code's
///   own refusals (`TypedOutcome.refusal`) word for word; and each `Say.refused(EXPRESSION)` whose words come from
///   elsewhere named by a `<!-- site: FILE: EXPRESSION -->` beside the entry that explains it. A new one is named here.
/// - Each "switched off in this build" carries `<!-- off: FILE NAME -->`, and FILE still says `static let NAME = false`.
/// - The glossary names every state word of the app's glossary (`GlossaryTests`' `StateWord.allCases` line).
/// - No home path and no real tailnet name: placeholders only.
extension DocLinksLintTests {
    static let userGuide = "docs/guide/v2-user-guide.md"
    static let refusalIndex = "docs/guide/v2-refusals.md"
    static let cliFolder = "Sources/vibeswitcher-cli"

    static func repoText(_ path: String) throws -> String {
        try String(contentsOf: repo.appendingPathComponent(path), encoding: .utf8)
    }

    // MARK: Reading Swift

    /// One operand of a call's argument: a string literal (its text, each `\(…)` as `\u{0}`) or anything else.
    enum Operand: Equatable {
        case literal(String)
        case expression(String)
    }

    /// The argument of the call whose `(` ends just before `start` in `chars`: its operands joined by `+` at the outer
    /// level (a literal inside parentheses, a ternary's, belongs to an expression), the raw text, and where it ends.
    static func callArgument(_ chars: [Character], from start: Int) -> (operands: [Operand], raw: String, end: Int) {
        var operands: [Operand] = []
        var expression = ""
        var depth = 0
        var index = start
        func flush() {
            let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { operands.append(.expression(trimmed)) }
            expression = ""
        }
        /// Past a literal's opening quote: its text, `index` left past its closing quote.
        func literal() -> String {
            var text = ""
            while index < chars.count, chars[index] != "\"" {
                if chars[index] == "\\", index + 1 < chars.count {
                    if chars[index + 1] == "(" {
                        index += 2
                        var level = 1
                        var quoted = false
                        while index < chars.count, level > 0 {
                            let char = chars[index]
                            if char == "\"", chars[index - 1] != "\\" { quoted.toggle() } else if !quoted, char == "(" { level += 1 } else if !quoted, char == ")" { level -= 1 }
                            index += 1
                        }
                        text.append("\u{0}")
                        continue
                    }
                    let escaped = chars[index + 1]
                    text.append(escaped == "n" ? "\n" : escaped)
                    index += 2
                    continue
                }
                text.append(chars[index])
                index += 1
            }
            index += 1
            return text
        }
        while index < chars.count {
            let char = chars[index]
            if char == "\"" {
                index += 1
                let text = literal()
                if depth == 0 {
                    flush()
                    operands.append(.literal(text))
                } else {
                    expression += "\"" + text.replacingOccurrences(of: "\u{0}", with: "\\(…)") + "\""
                }
                continue
            }
            if char == "(" || char == "[" || char == "{" { depth += 1 }
            if char == ")" || char == "]" || char == "}" {
                if depth == 0 {
                    flush()
                    let raw = String(chars[start..<index])
                    return (operands, raw, index + 1)
                }
                depth -= 1
            }
            if char == "+", depth == 0 {
                flush()
                index += 1
                continue
            }
            expression.append(char)
            index += 1
        }
        flush()
        return (operands, String(chars[start...]), chars.count)
    }

    /// Text with each interpolation or placeholder made `<>`, runs of them one.
    static func shape(_ operands: [Operand]) -> String {
        let joined = operands.map { if case .literal(let text) = $0 { return text } else { return "\u{0}" } }.joined()
        return collapse(joined.replacingOccurrences(of: "\u{0}", with: "<>"))
    }

    static func collapse(_ text: String) -> String {
        var result = text
        while result.contains("<><>") { result = result.replacingOccurrences(of: "<><>", with: "<>") }
        return result
    }

    /// A guide's text with each `<placeholder>` made `<>`.
    static func docShape(_ text: String) -> String {
        collapse(text.replacingOccurrences(of: #"<[^<>]*>"#, with: "<>", options: .regularExpression))
    }

    /// A refusal the command line makes: where, its shape (`nil` when its argument starts with no literal: its words come
    /// from elsewhere) and its raw argument.
    struct CodeRefusal: Equatable {
        var file: String
        var shape: String?
        var raw: String
        var site: String { "\(file): \(raw.split(whereSeparator: \.isWhitespace).joined(separator: " "))" }
    }

    /// Every `Say.refused(…)` in the command line's sources, and every line it prints with `vibeswitcher: refused: ` by
    /// hand (`Switch.swift`'s).
    static func codeRefusals() throws -> [CodeRefusal] {
        let folder = repo.appendingPathComponent(cliFolder)
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".swift") }.sorted()
        var found: [CodeRefusal] = []
        for file in files {
            let chars = Array(try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8))
            let text = String(chars)
            for marker in ["Say.refused(", "Say.err(\"vibeswitcher: refused: "] {
                var searchFrom = text.startIndex
                while let range = text.range(of: marker, range: searchFrom..<text.endIndex) {
                    searchFrom = range.upperBound
                    let offset = text.distance(from: text.startIndex, to: range.upperBound)
                    if marker.hasPrefix("Say.err") {
                        // Past `Say.err("vibeswitcher: refused: `: the rest of that literal and its operands.
                        let argument = callArgument(chars, from: offset - "\"vibeswitcher: refused: ".count)
                        guard case .literal(let first)? = argument.operands.first, first.hasPrefix("vibeswitcher: refused: ") else { continue }
                        var operands = argument.operands
                        operands[0] = .literal(String(first.dropFirst("vibeswitcher: refused: ".count)))
                        found.append(CodeRefusal(file: file, shape: shape(operands), raw: argument.raw))
                        continue
                    }
                    // The helper itself: `static func refused(_ why: String) -> Int32 { err("vibeswitcher: refused: \(why)") …`.
                    if text[range.upperBound...].hasPrefix("_ why: String)") { continue }
                    let argument = callArgument(chars, from: offset)
                    if case .literal? = argument.operands.first {
                        found.append(CodeRefusal(file: file, shape: shape(argument.operands), raw: argument.raw))
                    } else {
                        found.append(CodeRefusal(file: file, shape: nil, raw: argument.raw))
                    }
                }
            }
        }
        return found
    }

    /// `TypedOutcome.refusal`'s texts: what the typed code's prompt says when it isn't answered with the code.
    static func typedCodeRefusals() throws -> [String] {
        let text = try repoText("Sources/VibeNode/Start/StartSequence.swift")
        guard let start = text.range(of: "public var refusal: String {"), let end = text.range(of: "\n    }\n", range: start.upperBound..<text.endIndex) else { return [] }
        let body = String(text[start.upperBound..<end.lowerBound])
        return body.split(separator: "\n").compactMap { line in
            guard let open = line.range(of: "return \""), line.hasSuffix("\"") else { return nil }
            let literal = String(line[open.upperBound...].dropLast())
            return literal.isEmpty ? nil : literal
        }
    }

    // MARK: Reading the guide

    /// The refusal index's entries: each list item `` - `` refused: TEXT `` …``, its TEXT.
    static func indexEntries(_ text: String) -> [String] {
        text.components(separatedBy: "\n").compactMap { line in
            let opening = "- `` refused: "
            guard line.hasPrefix(opening), let close = line.range(of: " ``", range: line.index(line.startIndex, offsetBy: opening.count)..<line.endIndex) else { return nil }
            return String(line[line.index(line.startIndex, offsetBy: opening.count)..<close.lowerBound])
        }
    }

    /// The `<!-- site: FILE: EXPRESSION -->` comments.
    static func namedSites(_ text: String) -> [String] {
        text.matches(of: try! Regex(#"<!-- site: (.+?) -->"#)).compactMap { $0.output[1].substring.map(String.init) }
    }

    /// What's wrong with the refusal index, one line each.
    static func refusalIndexProblems(index: String, code: [CodeRefusal], typed: [String]) -> [String] {
        var problems: [String] = []
        let entries = indexEntries(index)
        let shapes = Set(entries.map(docShape))
        let codeShapes = Set(code.compactMap(\.shape))
        for refusal in code {
            guard let shape = refusal.shape else { continue }
            if !shapes.contains(shape) { problems.append("missing from the index: \(refusal.file): refused: \(shape)") }
        }
        for text in typed where !entries.contains(text) { problems.append("missing from the index (the typed code's): refused: \(text)") }
        // An entry that is a placeholder alone explains refusals whose words come from elsewhere (its `site` comments).
        for entry in entries where docShape(entry) != "<>" && !codeShapes.contains(docShape(entry)) && !typed.contains(entry) {
            problems.append("in the index but the command line no longer says it: refused: \(entry)")
        }
        let sites = Set(code.filter { $0.shape == nil }.map(\.site))
        let named = Set(namedSites(index))
        for site in sites.subtracting(named).sorted() { problems.append("a refusal whose words come from elsewhere, not named by a `<!-- site: \(site) -->`") }
        for site in named.subtracting(sites).sorted() { problems.append("`<!-- site: \(site) -->` names no refusal the command line makes now") }
        return problems
    }

    /// The command line's commands: `main.swift`'s `case "NAME":` and the type whose `run` it calls.
    static func dispatchedCommands() throws -> [String: String] {
        let main = try repoText("\(cliFolder)/main.swift")
        var commands: [String: String] = [:]
        for match in main.matches(of: try! Regex(#"case \"([a-z-]+)\":\s*(?://[^\n]*\n\s*)*(?:status = |exit\()(\w+)\."#)) {
            if let name = match.output[1].substring, let type = match.output[2].substring { commands[String(name)] = String(type) }
        }
        return commands
    }

    /// What's wrong with `line`, a `vibeswitcher …` command in the guide: an unknown command, or a flag neither its file
    /// nor its usage line spells; nil when nothing is.
    static func commandProblem(_ line: String, commands: [String: String], files: [String: String], usage: String) -> String? {
        var command = line
        if let comment = command.range(of: "  #") { command = String(command[..<comment.lowerBound]) }
        // Quoted words are the user's text, not flags.
        command = command.replacingOccurrences(of: #""[^"]*"|'[^']*'"#, with: "TEXT", options: .regularExpression)
        let words = command.split(separator: " ").map(String.init)
        guard words.count >= 2, words[0] == "vibeswitcher" else { return "\(line): not a vibeswitcher command" }
        let name = words[1]
        guard let type = commands[name] else { return "\(line): no command \(name) (main.swift dispatches \(commands.keys.sorted().joined(separator: ", ")))" }
        let source = files.first { $0.value.contains("enum \(type)") || $0.value.contains("struct \(type)") }?.value ?? ""
        let usageLines = usage.components(separatedBy: "\n").filter { $0.contains("vibeswitcher \(name) ") || $0.contains("| \(name) ") || $0.hasSuffix(" \(name)") }
        let usageFlags = Set(usageLines.joined(separator: " ").matches(of: try! Regex(#"--[a-z][a-z-]*"#)).map { String($0.output[0].substring ?? "") })
        for word in words.dropFirst(2) where word.hasPrefix("--") {
            let flag = word.split(separator: "=").first.map(String.init) ?? word
            if !source.contains("\"\(flag)\"") && !usageFlags.contains(flag) { return "\(line): \(name) takes no \(flag)" }
        }
        // A command with sub-commands: its second word is one its file spells.
        if ["config", "base", "plugin", "nodes", "readers", "preset", "hooks"].contains(name), words.count >= 3 {
            let sub = words[2]
            if sub.range(of: #"^[a-z][a-z-]*$"#, options: .regularExpression) != nil, !source.contains("\"\(sub)\"") {
                return "\(line): \(name) has no \(sub)"
            }
        }
        return nil
    }

    /// The lines of every fenced block whose info string is `language`, with the line before each block.
    static func blocks(_ text: String, language: String) -> [(before: String, lines: [String])] {
        var found: [(String, [String])] = []
        let lines = text.components(separatedBy: "\n")
        var index = 0
        while index < lines.count {
            if lines[index].trimmingCharacters(in: .whitespaces) == "```\(language)" {
                let before = lines[..<index].last { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
                var body: [String] = []
                index += 1
                while index < lines.count, lines[index].trimmingCharacters(in: .whitespaces) != "```" {
                    body.append(lines[index])
                    index += 1
                }
                found.append((before, body))
            }
            index += 1
        }
        return found
    }

    /// The text of every string literal in Swift `source`, cut where it interpolates (`\(…)`) or breaks a line (`\n`):
    /// the pieces a printed line is made of. Literals joined by `+` are one; a literal inside an interpolation is its own;
    /// a `//` comment's quotes aren't literals.
    static func literalSegments(swift source: String) -> [String] {
        let chars = Array(source.replacingOccurrences(of: #""\s*\+\s*""#, with: "", options: .regularExpression))
        var segments: [String] = []
        var index = 0
        func literal() {
            var current = ""
            while index < chars.count, chars[index] != "\"" {
                if chars[index] == "\\", index + 1 < chars.count {
                    let next = chars[index + 1]
                    index += 2
                    if next == "(" {
                        segments.append(current)
                        current = ""
                        scan(interpolation: true)
                    } else if next == "n" {
                        segments.append(current)
                        current = ""
                    } else {
                        current.append(next)
                    }
                    continue
                }
                current.append(chars[index])
                index += 1
            }
            segments.append(current)
            index += 1
        }
        func scan(interpolation: Bool) {
            var depth = 0
            while index < chars.count {
                let char = chars[index]
                if char == "/", index + 1 < chars.count, chars[index + 1] == "/" {
                    while index < chars.count, chars[index] != "\n" { index += 1 }
                    continue
                }
                if char == "\"", index + 2 < chars.count, chars[index + 1] == "\"", chars[index + 2] == "\"" {
                    index += 3
                    var body = ""
                    while index + 2 < chars.count, !(chars[index] == "\"" && chars[index + 1] == "\"" && chars[index + 2] == "\"") {
                        body.append(chars[index])
                        index += 1
                    }
                    index += 3
                    for line in body.components(separatedBy: "\n") {
                        segments += line.trimmingCharacters(in: .whitespaces)
                            .replacingOccurrences(of: #"\\\([^)]*\)"#, with: "\u{0}", options: .regularExpression)
                            .components(separatedBy: "\u{0}")
                    }
                    continue
                }
                if char == "\"" {
                    index += 1
                    literal()
                    continue
                }
                if interpolation {
                    if char == "(" { depth += 1 }
                    if char == ")" {
                        if depth == 0 { index += 1; return }
                        depth -= 1
                    }
                }
                index += 1
            }
        }
        scan(interpolation: false)
        return segments.filter { !$0.isEmpty }
    }

    /// The quoted strings of a shell script (comment lines left out), cut at `%s`-style formats, `\n` and `$` expansions.
    static func literalSegments(shell source: String) -> [String] {
        var segments: [String] = []
        for line in source.components(separatedBy: "\n") where !line.trimmingCharacters(in: .whitespaces).hasPrefix("#") {
            for match in line.matches(of: try! Regex(#"'([^']*)'|"((?:[^"\\]|\\.)*)""#)) {
                let text = String(match.output[1].substring ?? match.output[2].substring ?? "")
                segments += text.replacingOccurrences(of: #"%[sqd]|\\n|\$\{[^}]*\}|\$\w+|\$\([^)]*\)"#, with: "\u{0}", options: .regularExpression)
                    .components(separatedBy: "\u{0}")
            }
        }
        return segments.filter { !$0.isEmpty }
    }

    /// What's wrong with a quoted output block, one line each. Each run of text between placeholders (`<…>`, `…`) is
    /// either inside one literal piece of `segments`, or made of pieces as the code prints them: the end of one, then
    /// whole ones, then the start of one, each with a letter four characters or more. A word changed, or a run that
    /// crosses what the code prints between two pieces, is named.
    static func quoteProblems(_ lines: [String], segments: [String], named: String) -> [String] {
        let separator = "\u{1}"
        let corpus = separator + segments.joined(separator: separator) + separator
        let whole = Set(segments)
        func long(_ stretch: String) -> Bool { stretch.count >= 4 || !stretch.contains(where: \.isLetter) }
        func held(_ run: String) -> Bool {
            if segments.contains(where: { $0.contains(run) }) { return true }
            let chars = Array(run)
            var reached = [Bool](repeating: false, count: chars.count + 1)
            for stop in 1..<max(chars.count, 1) {
                let stretch = String(chars[0..<stop])
                if long(stretch), corpus.contains(stretch + separator) { reached[stop] = true }
            }
            for start in 1..<max(chars.count, 1) where reached[start] {
                let rest = String(chars[start...])
                if long(rest), corpus.contains(separator + rest) { return true }
                for stop in (start + 1)..<chars.count where !reached[stop] {
                    let stretch = String(chars[start..<stop])
                    if long(stretch), whole.contains(stretch) { reached[stop] = true }
                }
            }
            return false
        }
        var problems: [String] = []
        for line in lines {
            let runs = line.replacingOccurrences(of: #"<[^<>]*>|…"#, with: "\u{0}", options: .regularExpression)
                .split(separator: "\u{0}").map { $0.trimmingCharacters(in: .whitespaces) }
            for run in runs where !run.isEmpty && !held(run) {
                problems.append("quoted from \(named) but not printed so there: \"\(run.prefix(60))\" (in: \(line))")
            }
        }
        return problems
    }

    // MARK: The checks

    @Test func theGuidesCommandsAreTheCommandLines() throws {
        let commands = try Self.dispatchedCommands()
        #expect(commands.count > 40, "main.swift's dispatch wasn't read: \(commands.count) commands")
        let folder = Self.repo.appendingPathComponent(Self.cliFolder)
        var files: [String: String] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where name.hasSuffix(".swift") {
            files[name] = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
        }
        // The usage lines are main.swift's (`commandProblem` takes the lines naming the command).
        let usage = files["main.swift"] ?? ""
        var problems: [String] = []
        var checked = 0
        for page in [Self.userGuide, Self.refusalIndex] {
            for block in Self.blocks(try Self.repoText(page), language: "sh") {
                for raw in block.lines {
                    let line = raw.trimmingCharacters(in: .whitespaces)
                    if line.hasPrefix("vibeswitcher ") {
                        checked += 1
                        if let problem = Self.commandProblem(line, commands: commands, files: files, usage: usage) { problems.append("\(page): \(problem)") }
                    }
                    for match in line.matches(of: try! Regex(#"scripts/[A-Za-z0-9_./-]+\.sh"#)) {
                        let path = String(match.output[0].substring ?? "")
                        if !FileManager.default.fileExists(atPath: Self.repo.appendingPathComponent(path).path) { problems.append("\(page): \(path): no such script") }
                    }
                }
            }
        }
        #expect(checked > 30, "the guide's command lines weren't found: \(checked)")
        #expect(problems == [], Comment(rawValue: "commands in the guide the command line doesn't take:\n" + problems.joined(separator: "\n")))
    }

    /// The check itself: a wrong flag, an unknown command and an unknown sub-command are each named; a right line isn't.
    @Test func theCommandCheckNamesAWrongLine() throws {
        let commands = ["lead": "LeadCommand", "config": "ConfigCommand"]
        let files = ["Lead.swift": "enum LeadCommand { case \"--init\": case \"--goal\": }",
                     "ConfigCommand.swift": "enum ConfigCommand { case \"held\": case \"accept\": }"]
        let usage = "vibeswitcher lead FOLDER [--goal TEXT | --resume]"
        #expect(Self.commandProblem("vibeswitcher lead ~/projects/shop --init --goal \"a --wrong goal\"", commands: commands, files: files, usage: usage) == nil)
        #expect(Self.commandProblem("vibeswitcher lead ~/projects/shop --resume", commands: commands, files: files, usage: usage) == nil)
        #expect(Self.commandProblem("vibeswitcher lead ~/projects/shop --initialize", commands: commands, files: files, usage: usage)?.contains("takes no --initialize") == true)
        #expect(Self.commandProblem("vibeswitcher launch ~/projects/shop", commands: commands, files: files, usage: usage)?.contains("no command launch") == true)
        #expect(Self.commandProblem("vibeswitcher config hold", commands: commands, files: files, usage: usage)?.contains("config has no hold") == true)
    }

    @Test func theGuidesQuotedOutputsAreTheCodes() throws {
        var problems: [String] = []
        var quoted = 0
        for page in [Self.userGuide, Self.refusalIndex] {
            for block in Self.blocks(try Self.repoText(page), language: "text") {
                guard let match = block.before.firstMatch(of: try! Regex(#"<!-- from: (.+?) -->"#)), let named = match.output[1].substring else {
                    problems.append("\(page): a text block without a `<!-- from: FILE -->` line above it: \(block.lines.first ?? "")")
                    continue
                }
                let paths = named.split(separator: " ").map(String.init)
                var segments: [String] = []
                for path in paths {
                    guard let text = try? Self.repoText(path) else { problems.append("\(page): \(path): no such file"); continue }
                    segments += path.hasSuffix(".sh") ? Self.literalSegments(shell: text) : Self.literalSegments(swift: text)
                }
                quoted += 1
                problems += Self.quoteProblems(block.lines, segments: segments, named: String(named)).map { "\(page): \($0)" }
            }
        }
        #expect(quoted > 15, "the guide's quoted outputs weren't found: \(quoted)")
        #expect(problems == [], Comment(rawValue: "outputs in the guide that aren't the code's:\n" + problems.joined(separator: "\n")))
    }

    /// The quote check: a line printed from the source's literals passes, the parts a ternary or a `+` joins included;
    /// a word changed, in a literal or in a comment's copy, is named.
    @Test func theQuoteCheckNamesAChangedWord() {
        let source = #"""
            /// Says "every session ends" in a comment, which isn't what is printed.
            Say.out("This updates the node from build \(old) to \(new): it builds \(new), then switches; every session stays.")
            Say.out("Paired: the page showing “\(phrase)” \(acts ? "acts as you" : "watches the terminals; it acts only when web_acts is above off")")
            what += "This code also accepts \(accepts), nothing else" + (others > 0 ? "; more" : ".")
            let accepts = "the new build and the node's start line"
            """#
        let segments = Self.literalSegments(swift: source)
        #expect(Self.quoteProblems(["This updates the node from build <old> to <new>: it builds <new>, then switches; every session stays."], segments: segments, named: "x").isEmpty)
        #expect(Self.quoteProblems(["Paired: the page showing “<words>” watches the terminals; it acts only when web_acts is above off"], segments: segments, named: "x").isEmpty)
        #expect(Self.quoteProblems(["This code also accepts the new build and the node's start line, nothing else."], segments: segments, named: "x").isEmpty)
        #expect(Self.quoteProblems(["This updates the node from build <old> to <new>: it builds <new>, then switches; every session ends."], segments: segments, named: "x").count == 1)
        #expect(Self.quoteProblems(["Confirmed: the page showing “<words>” watches the terminals; it acts only when web_acts is above off"], segments: segments, named: "x").count == 1)
        let shell = Self.literalSegments(shell: "# installed nothing\nprintf 'installed %s in %s; current names it\\n' \"$commit\" \"$final\"")
        #expect(Self.quoteProblems(["installed <commit> in <folder>; current names it"], segments: shell, named: "x").isEmpty)
        #expect(Self.quoteProblems(["installed <commit> in <folder>; current is it"], segments: shell, named: "x").count == 1)
    }

    @Test func theRefusalIndexCoversEveryRefusal() throws {
        let code = try Self.codeRefusals()
        let typed = try Self.typedCodeRefusals()
        #expect(code.filter { $0.shape != nil }.count > 50, "the command line's refusals weren't read: \(code.count)")
        #expect(typed.count == 3, "TypedOutcome.refusal's texts weren't read: \(typed)")
        let problems = Self.refusalIndexProblems(index: try Self.repoText(Self.refusalIndex), code: code, typed: typed)
        #expect(problems == [], Comment(rawValue: "the refusal index (\(Self.refusalIndex)) and the code disagree:\n" + problems.joined(separator: "\n")))
    }

    /// The index check: a refusal the index lacks, one it has that the code doesn't make, and a site not named are each said.
    @Test func theIndexCheckNamesWhatIsMissing() {
        let chars = Array(#"Say.refused("no plugin \(name) in this build: `x` lists them") Say.refused(why.message)"#)
        let first = Self.callArgument(chars, from: "Say.refused(".count)
        #expect(Self.shape(first.operands) == "no plugin <> in this build: `x` lists them")
        let code = [CodeRefusal(file: "P.swift", shape: Self.shape(first.operands), raw: first.raw),
                    CodeRefusal(file: "L.swift", shape: nil, raw: "why.message")]
        let whole = "- `` refused: no plugin <NAME> in this build: `x` lists them `` — meaning\n<!-- site: L.swift: why.message -->\n- `` refused: typed `` — t"
        #expect(Self.refusalIndexProblems(index: whole, code: code, typed: ["typed"]) == [])
        let lacking = Self.refusalIndexProblems(index: "- `` refused: typed `` — t\n- `` refused: gone `` — g", code: code, typed: ["typed"])
        #expect(lacking.contains { $0.hasPrefix("missing from the index: P.swift") })
        #expect(lacking.contains { $0.contains("no longer says it: refused: gone") })
        #expect(lacking.contains { $0.contains("L.swift: why.message") })
        let ternary = Array(#""nothing to " + (approve ? "push" : "decline"))"#)
        #expect(Self.shape(Self.callArgument(ternary, from: 0).operands) == "nothing to <>")
    }

    @Test func whatIsSwitchedOffIsStillOff() throws {
        let page = try Self.repoText(Self.userGuide)
        var problems: [String] = []
        var marked = 0
        for line in page.components(separatedBy: "\n") where line.contains("switched off in this build") {
            let markers = line.matches(of: try! Regex(#"<!-- off: (\S+) (\w+) -->"#))
            if markers.isEmpty { problems.append("\"switched off in this build\" without an `<!-- off: FILE NAME -->`: \(line.prefix(100))") }
            for marker in markers {
                marked += 1
                let file = String(marker.output[1].substring ?? ""), name = String(marker.output[2].substring ?? "")
                let source = (try? Self.repoText(file)) ?? ""
                if !source.contains("static let \(name) = false") {
                    problems.append("\(file) no longer says `static let \(name) = false`: the guide says it's switched off; say what it does now")
                }
            }
        }
        // Two on v2: node links and reading from other devices. The join has four (the Mac's two are off there).
        #expect(marked >= 2)
        #expect(problems == [], Comment(rawValue: problems.joined(separator: "\n")))
    }

    @Test func theGlossaryHasTheAppsStateWords() throws {
        let page = try Self.repoText(Self.userGuide)
        let glossary = String(page[(page.range(of: "\n## Glossary")?.upperBound ?? page.endIndex)...])
        let tests = try Self.repoText("Tests/VibeSwitcherTests/GlossaryTests.swift")
        let line = try #require(tests.components(separatedBy: "\n").first { $0.contains("#expect(StateWord.allCases.map(\\.label) == [") })
        let words = line.matches(of: try! Regex(#""([^"]+)""#)).compactMap { $0.output[1].substring.map(String.init) }
        #expect(words.count == 8, "GlossaryTests' state words weren't read: \(words)")
        for word in words { #expect(glossary.contains("**\(word)**"), "the glossary doesn't name the state \(word)") }
    }

    @Test func theGuideNamesNoRealMachineOrHome() throws {
        for page in [Self.userGuide, Self.refusalIndex] {
            let text = try Self.repoText(page)
            for (number, line) in text.components(separatedBy: "\n").enumerated() {
                for named in ["/Users/", "/home/", "@"] where line.contains(named) && !(named == "@" && line.contains("<")) {
                    Issue.record("\(page):\(number + 1): \(named) in a guide that uses placeholders: \(line.prefix(100))")
                }
                if line.range(of: #"[A-Za-z0-9-]+\.[A-Za-z0-9-]+\.ts\.net"#, options: .regularExpression) != nil {
                    Issue.record("\(page):\(number + 1): a real-looking tailnet name: \(line.prefix(100))")
                }
            }
        }
    }
}
