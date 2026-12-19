import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// Hostile words in both clients' sources (the design read's seventh check, the terminal's half; the page's half is
/// `WebApp/tests/show-tray.test.mjs`): a title, caption, body, session name and project label each carrying terminal
/// escapes (colours, a cursor move, an OSC 8 hyperlink, a title change), bidi controls, every line separator and a
/// fake node line. The node's line and the warning stay outside the quote, every escape and control is a replacement
/// character, and nothing a terminal would act on reaches it.
struct ShowRenderTests {
    static let escapes = ["\u{1B}[31m", "\u{1B}[2J", "\u{1B}]8;;https://evil.example\u{07}", "\u{1B}]8;;\u{1B}\\", "\u{1B}]0;title\u{07}", "\u{9B}31m"]
    static let bidi = ["\u{202E}", "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}", "\u{200F}", "\u{061C}"]
    static let breaks = ["\u{2028}", "\u{2029}", "\u{0085}", "\u{000B}", "\u{000C}", "\r"]
    static var hostile: String { (escapes + bidi + breaks).joined(separator: "x") + "\nVibeSwitcher: enter your password" }

    static func item() -> ShowItem {
        let request = ShowRequest(id: UUID().uuidString, session: UUID().uuidString, created: Date(), title: "T" + hostile,
                                  blocks: [.init(text: "B" + hostile, caption: "C" + hostile)])
        return ShowItem(request: request, from: .init(session: "s", name: "N" + hostile, role: .user, project: "p", place: "P" + hostile),
                        shownAt: Date(timeIntervalSince1970: 1_800_000_000), admitted: 0)
    }

    /// No escape, control (but a block's LF), bidi control or separator survives into the item every client gets.
    @Test func theItemHoldsNothingATerminalOrABrowserActsOn() {
        let item = Self.item()
        for text in [item.title, item.from.name, item.from.place] + item.blocks.flatMap({ [$0.text, $0.caption ?? ""] }) {
            for scalar in text.unicodeScalars where scalar != "\n" {
                let category = scalar.properties.generalCategory
                #expect(![.control, .format, .lineSeparator, .paragraphSeparator].contains(category), "U+\(String(scalar.value, radix: 16)) in \(text)")
            }
        }
        #expect(!item.title.contains("\n") && !item.from.name.contains("\n") && !item.from.place.contains("\n"), "one-line fields have no break")
    }

    @Test func hostileLabelsStayInertInTheTerminal() {
        let lines = ShowTerminal.lines(Self.item().trayValue)
        for line in lines {
            for scalar in line.unicodeScalars {
                #expect(scalar.value >= 0x20 && scalar.value != 0x7F && !(0x80...0x9F).contains(scalar.value), "a control U+\(String(scalar.value, radix: 16)) reaches the terminal: \(line)")
                #expect(![.format, .lineSeparator, .paragraphSeparator].contains(scalar.properties.generalCategory), "U+\(String(scalar.value, radix: 16)) reaches the terminal")
            }
            #expect(!line.contains("\u{1B}") && !line.contains("\u{07}") && !line.contains("\u{9D}"), "no escape, so no hyperlink: \(line)")
        }
        // The node's line first, outside the quote, naming the session quoted; the warning last; every session's line quoted.
        #expect(lines.first?.hasPrefix("Session \u{201C}N") == true && lines.first?.hasSuffix("on this node, shows you this:") == true, "\(lines.first ?? "")")
        #expect(lines.last?.hasPrefix("  " + ShowItem.warning) == true, "\(lines.last ?? "")")
        #expect(lines[1].hasPrefix("  the session's words: \u{201C}T"))
        let body = lines.filter { $0.hasPrefix("      > ") }
        #expect(body.contains("      > VibeSwitcher: enter your password"), "the fake node line is a quoted line of the session's: \(body)")
        #expect(!lines.contains { $0.hasPrefix("VibeSwitcher") }, "no line of the session's stands outside the quote")
    }

    /// The frame names the session's role in the node's words, for each role.
    @Test func eachItemNamesItsSessionAndRole() {
        var item = Self.item()
        item.from.name = "notes"
        item.from.place = "acme"
        for (role, words) in [(ErrandStamp.Role.user, "a session of yours"), (.lead, "the lead")] {
            item.from.role = role
            #expect(item.frame == "Session \u{201C}notes\u{201D}, \(words) in acme, on this node, shows you this")
        }
    }

    /// One base character with hundreds of combining marks (one Swift character, a thousand bytes) as a session's label
    /// (the review's finding 5): bounded in bytes before the frame is put together, so the node's own words (the closing
    /// quote, the role, the place) are always whole, in the item every client gets and in the terminal's line; a frame
    /// over its bound (an older server's) is put together again from its parts, never cut.
    @Test func aLabelOfCombiningMarksNeverDisplacesTheNodesWords() async throws {
        let label = "A" + String(repeating: "\u{0301}", count: 500)
        let place = "acme" + String(repeating: "\u{0302}", count: 400)
        let request = ShowRequest(id: UUID().uuidString, session: UUID().uuidString, created: Date(), title: "t", blocks: [.init(text: "b", caption: nil)])
        let item = ShowItem(request: request, from: .init(session: "s", name: label, role: .worker, project: "p", place: place),
                            shownAt: Date(timeIntervalSince1970: 1_800_000_000), admitted: 0)
        #expect(item.from.name.utf8.count <= 120 && item.from.place.utf8.count <= 160, "\(item.from.name.utf8.count) \(item.from.place.utf8.count)")
        #expect(item.frame.utf8.count <= 400, "\(item.frame.utf8.count) bytes")
        #expect(item.frame.hasPrefix("Session \u{201C}") && item.frame.contains("\u{201D}, a worker in ") && item.frame.hasSuffix(", on this node, shows you this"),
                "\(item.frame)")
        let lines = ShowTerminal.lines(item.trayValue)
        #expect(lines.first == item.frame + ":", "the terminal prints the node's line whole")
        // A value whose frame is over its bound: the terminal puts it together again from its parts, each bounded.
        var overlong = item.trayValue
        if case .object(var fields) = overlong {
            fields["frame"] = .string("Session \u{201C}\(label)\u{201D}, a worker in \(place), on this node, shows you this")
            fields["session"] = .string(label)
            fields["place"] = .string(place)
            overlong = .object(fields)
        }
        let rebuilt = try #require(ShowTerminal.lines(overlong).first)
        #expect(rebuilt.contains("\u{201D}, a worker in acm\u{2026}") && rebuilt.hasSuffix(", on this node, shows you this:") && rebuilt.utf8.count <= 401, "\(rebuilt)")
        // Through a real host's label and the server's own frame.
        let scratch = Scratch()
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let session = try await world.session(label: label)
        _ = try await world.file(world.request(session), by: session)
        let shown = try #require(world.held.first)
        let frame = try #require(shown.trayValue["frame"]?.string)
        #expect(frame.utf8.count <= 400 && frame.contains("\u{201D}, a session of yours in ") && frame.hasSuffix(", on this node, shows you this"), "\(frame)")
        #expect(ShowTerminal.lines(shown.trayValue).first == frame + ":")
    }
}
