import Foundation
import VibeCore

/// The question open on a hosted agent session's screen (2026-11-20, the parity table's gap 6): a permission prompt,
/// Claude's own question, a plan to approve, its trust question, as `ScreenMenu` reads it, and when it was first seen.
/// `NodeSessions.prompts` holds them; a session's live value carries one as `prompt`; `session.reply` answers it.
public struct SessionPrompt: Equatable, Sendable {
    public var menu: ScreenMenu
    public var at: Date

    public init(menu: ScreenMenu, at: Date) {
        self.menu = menu
        self.at = at
    }

    /// The question open on `screen` that takes an answer: an agent's numbered menu read off its last 40 lines as the
    /// app's chat reads it (`ChatSync.menu`), else one of Claude's own dialogs whose rows have no numbers (`select`: its
    /// folder-trust question); never the slash-command menu or a local command's picker. Nil when none is.
    public static func menu(on screen: String) -> ScreenMenu? {
        var lines = Platform.lines(screen.replacingOccurrences(of: "\u{0}", with: " "))
        while let last = lines.last, last.allSatisfy(\.isWhitespace) { lines.removeLast() }
        let bottom = Array(lines.suffix(40))
        if var menu = ScreenMenu.parse(bottom) {
            guard !menu.commands, !menu.picker else { return nil }
            let asked = menu.question.components(separatedBy: "\n")
            // Only the limit's own menu: the headline is the last line of the question block, the block is whole (under
            // the 6 lines `ScreenMenu` keeps, so nothing above it was cut off), no line above it asks anything, and no row is
            // a Yes, whatever its case or a cursor glyph in front of it. Scrollback directly above the headline ("● Working")
            // is no question. A permission prompt's own question wraps at the headline only with its "Do you want…" above it
            // and a "?" ending it, and its rows start with a Yes: a click there would type that Yes, so that one stays the
            // ordinary menu, its whole question in `prompt.question`.
            if let headline = asked.last, asked.count <= maxContext + 1, isLimitHeadline(headline), !headline.hasSuffix("?"),
               !asked.dropLast().contains(where: asksSomething), !asksSomething(headline),
               !menu.options.contains(where: { isYes($0) }) {
                // A numbered menu may remain in scrollback above an idle composer. Only its live block can take a digit.
                guard !menu.multiSelect, menu.options.count <= 9,
                      let start = bottom.lastIndex(where: { clean($0) == headline }) else { return menu }
                let block = bottom[(start + 1)...].map(clean).filter { !$0.isEmpty }
                // A fresh input box under the rows closes the old menu. A different live dialog with
                // extra instructions keeps its ordinary menu semantics.
                if let lastRow = block.lastIndex(where: { $0.contains("\(menu.options.count). ") }),
                   block[(lastRow + 1)...].contains(where: { $0 == "❯" || $0 == "›" }) { return nil }
                var labels: [String] = []
                var next = 1
                for line in block {
                    let row = line.drop(while: { "❯›> ".contains($0) })
                    if next <= menu.options.count && row.hasPrefix("\(next). ") {
                        labels.append(String(row.dropFirst(3)).trimmingCharacters(in: .whitespaces))
                        next += 1
                    } else if line != menu.hint && !line.allSatisfy({ "─━═╭╮╰╯┌┐└┘-▔╌ ".contains($0) }) { return menu }
                }
                guard next == menu.options.count + 1 else { return menu }
                menu.question = headline
                menu.options = labels
                menu.descriptions = Array(repeating: nil, count: labels.count)
                menu.usageLimit = true
            }
            return menu
        }
        guard ScreenMenu.parsePicker(bottom) == nil, ScreenMenu.parseCommands(bottom) == nil else { return nil }
        return select(bottom)
    }

    /// The bounded block validated by menu(on:), including the visible cursor and keyboard hint.
    static func limitCapture(_ menu: ScreenMenu, screen: String) -> String? {
        guard menu.usageLimit else { return nil }
        var lines = Platform.lines(screen.replacingOccurrences(of: "\u{0}", with: " "))
        while lines.last?.allSatisfy(\.isWhitespace) == true { lines.removeLast() }
        guard let start = lines.lastIndex(where: { clean($0) == menu.question }) else { return nil }
        return lines[start...].map { ConfigSeal.inert($0, limit: 400) }.joined(separator: "\n")
    }

    /// The usage-limit menus already written to the journal (`NodeSessions`): each headline and rows once, at most `limit` of
    /// them kept, the oldest forgotten first. A screen is a session's to paint, so a set that only grew would grow with every
    /// new headline one painted.
    struct LimitLog: Equatable {
        static let limit = 32
        private(set) var kept: [[String]] = []

        /// Whether `menu` is new (not among the last `limit`): remembered then.
        mutating func isNew(_ menu: [String]) -> Bool {
            guard !kept.contains(menu) else { return false }
            kept.append(menu)
            if kept.count > Self.limit { kept.removeFirst(kept.count - Self.limit) }
            return true
        }
    }

    /// How many lines of scrollback may sit above the limit's headline in its question block. `ScreenMenu` keeps six lines,
    /// so a block of that many may have lost the line that asks.
    private static let maxContext = 4

    /// A line that asks something of the person: a question, or the start of a permission prompt's.
    private static func asksSomething(_ line: String) -> Bool {
        line.contains("?") || ["Do you want", "Would you like", "Allow"].contains { line.localizedCaseInsensitiveContains($0) }
    }

    /// A row that says Yes: its first word, in any case, after any cursor glyph.
    private static func isYes(_ row: String) -> Bool {
        row.drop(while: { "❯›> ".contains($0) }).lowercased().hasPrefix("yes")
    }

    private static func clean(_ line: String) -> String {
        line.trimmingCharacters(in: CharacterSet(charactersIn: "│┃║").union(.whitespaces))
    }

    private static func isLimitHeadline(_ text: String) -> Bool {
        text.range(of: #"^You've hit your (?:(?:weekly|5-hour) )?limit(?:$| · resets .+$)"#, options: .regularExpression) != nil
    }

    /// One of Claude's own dialogs drawn with rows that have no numbers, as 2.1.30x draws its folder-trust question at
    /// the start (acceptance run, 2026-11-20: `vibeswitcher new` in a new folder was stuck on it, needs-you with no
    /// `prompt`, so `reply` refused):
    ///
    ///      Quick safety check: Is this a project you created or one you trust? …
    ///
    ///      ❯ No, exit
    ///        Yes, I trust this folder
    ///
    ///     Enter to confirm · Esc to cancel
    ///
    /// Or 2.1.329's "Teach auto mode about your environment?", its rows toggles with their settings in a column
    /// (`❯ Also scan shell history     on`, the setting read as the row's description) and a Continue, its footer
    /// `↑/↓ to navigate · Space to toggle · Esc to cancel` (on a team session the engine declines it: `ClaudePopup`).
    ///
    /// The footer (the last line) says Enter chooses or the arrows move; one row is marked ❯ / ›, the others start where its text does
    /// (a line further in is the row above's second line), with no blank line between; the question is the text above,
    /// up to a rule (at most 12 lines: the trust question's path and its wrapped sentences). Options in screen order,
    /// the cursor's as `selected`, so `keys(toChoose:)` answers it as the app's keys do (arrows, then Enter). A local
    /// command's picker (under a fullscreen Claude's `▔▔▔`) isn't one: `menu(on:)` asks `parsePicker` first.
    static func select(_ screen: [String]) -> ScreenMenu? {
        let lines = screen.map(unboxed)
        guard let footer = lines.lastIndex(where: { !$0.allSatisfy(\.isWhitespace) }) else { return nil }
        let hint = lines[footer].trimmingCharacters(in: .whitespaces)
        guard hint.range(of: #"\bEnter to (confirm|select|continue)\b|↑/↓ to navigate"#, options: .regularExpression) != nil else { return nil }
        let indent = { (line: String) in line.prefix { $0 == " " }.count }
        let blank = { (line: String) in line.allSatisfy(\.isWhitespace) }
        let isMarked = { (line: String) in line.drop { $0 == " " }.first.map { "❯›".contains($0) } == true }
        guard let marked = lines[max(0, footer - 20)..<footer].lastIndex(where: isMarked) else { return nil }
        let marker = indent(lines[marked])
        let text = marker + 1 + lines[marked].dropFirst(marker + 1).prefix { $0 == " " }.count
        var first = marked, last = marked
        while first > 0, !blank(lines[first - 1]), !isMarked(lines[first - 1]), indent(lines[first - 1]) >= text { first -= 1 }
        // A row's second line can't come before the first row.
        while first < marked, indent(lines[first]) > text { first += 1 }
        while last + 1 < footer, !blank(lines[last + 1]), !isMarked(lines[last + 1]), indent(lines[last + 1]) >= text { last += 1 }
        var rows: [(label: String, detail: [String])] = []
        var selected = 0
        for index in first...last {
            let line = lines[index]
            let content = line.dropFirst(index == marked ? text : indent(line)).trimmingCharacters(in: .whitespaces)
            if index != marked, indent(line) > text {
                rows[rows.count - 1].detail.append(content)
                continue
            }
            if index == marked { selected = rows.count }
            // `Also scan shell history     on`: a row's setting in a column of its own, as its description.
            if let gap = content.range(of: "  +", options: .regularExpression), !content[gap.upperBound...].isEmpty {
                rows.append((content[..<gap.lowerBound].trimmingCharacters(in: .whitespaces), [String(content[gap.upperBound...])]))
            } else {
                rows.append((content, []))
            }
        }
        guard rows.count >= 2, rows.allSatisfy({ !$0.label.isEmpty }) else { return nil }
        var question: [String] = []
        for line in lines[..<first].reversed() {
            let words = line.trimmingCharacters(in: .whitespaces)
            if words.isEmpty { continue }
            if words.allSatisfy({ "─━═╭╮╰╯┌┐└┘-▔╌ ".contains($0) }) || question.count == 12 { break }
            question.insert(words, at: 0)
        }
        return ScreenMenu(question: question.joined(separator: "\n"), options: rows.map(\.label),
                          descriptions: rows.map { $0.detail.isEmpty ? nil : $0.detail.joined(separator: " ") }, selected: selected, hint: hint)
    }

    /// `  │ ❯ No   │` → `    ❯ No`: a box's sides as blanks, so its rows keep their columns.
    private static func unboxed(_ line: String) -> String {
        var characters = Array(line)
        while characters.last == " " { characters.removeLast() }
        guard let left = characters.firstIndex(where: { $0 != " " }), "│┃".contains(characters[left]) else { return String(characters) }
        characters[left] = " "
        if let right = characters.indices.last, right > left, "│┃".contains(characters[right]) { characters[right] = " " }
        while characters.last == " " { characters.removeLast() }
        return String(characters)
    }

    /// Whether option `index` of `menu` is a setting toggled with Space (2.1.329's auto-mode popup: `Also scan shell
    /// history  on`), which Enter mightn't choose: `reply` leaves it to the terminal.
    public static func toggles(_ menu: ScreenMenu, _ index: Int) -> Bool {
        (menu.hint?.contains("Space to toggle") ?? false) && menu.descriptions.indices.contains(index) && menu.descriptions[index] != nil
    }

    /// Whether option `index` of `menu` is a free-text one ("Type something."): it takes the answer's words.
    public static func takesText(_ menu: ScreenMenu, _ index: Int) -> Bool {
        !menu.usageLimit && menu.options.indices.contains(index) && menu.options[index].lowercased().hasPrefix("type something")
    }

    /// As a session's `prompt` carries it: the question and its options as the screen shows them (an agent's words:
    /// a client shows them as text only), each option's description, the options that take words (`text`, by index),
    /// whether it takes several ticks, and when it was first seen.
    public var value: NodeWire.Value {
        var fields: [String: NodeWire.Value] = [
            "question": .string(menu.question),
            "options": .array(menu.options.map(NodeWire.Value.string)),
            "descriptions": .array(menu.descriptions.map { $0.map(NodeWire.Value.string) ?? .null }),
            "text": .array(menu.options.indices.filter { Self.takesText(menu, $0) }.map(NodeWire.Value.int)),
            "multiSelect": .bool(menu.multiSelect),
            "at": .date(at),
        ]
        if menu.usageLimit { fields["usageLimit"] = .bool(true) }
        return .object(fields)
    }
}
