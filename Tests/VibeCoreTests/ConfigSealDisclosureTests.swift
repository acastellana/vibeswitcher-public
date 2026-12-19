import Foundation
import Testing
@testable import VibeCore

/// What a card can show of a held thing (`ConfigSeal.disclosure`; the user's decision of 2026-11-29: "keep the click, but
/// make the card honest: it says exactly what it shows and doesn't"): whole only when every changed file's difference is
/// there whole; some of it, with the changed lines shown and how many there are; or none. Never more than it is.
extension ConfigSealTests {
    @Test func aHeldThingIsShownWholeOnlyWhenEveryFilesWholeDifferenceIsThere() throws {
        let runtime = FakeRuntime()
        let (root, asLead) = try runningTeam(Self.syncFiles, runtime: runtime)
        try syncRound()
        _ = try asLead.checkConfig(root: root)
        let held = try detail(root)
        // Three small text files changed, each with an earlier copy: whole, every changed line counted.
        let (whole, shown, changed) = ConfigSeal.disclosure(name: Self.skillsName, files: held.files, more: held.more, home: home)
        #expect(whole == .whole)
        #expect(shown == changed && (changed ?? 0) >= 4, "\(String(describing: shown)) of \(String(describing: changed))")
        // One listed past the files: not whole, whatever the rest.
        #expect(ConfigSeal.disclosure(name: Self.skillsName, files: held.files, more: 1, home: home).0 == .partial)
        // A thing with no file to compare (a settings file, a plugin): none.
        #expect(ConfigSeal.disclosure(name: "~/.claude/settings.json", files: [], more: 0, home: home).0 == .none)
        // The same files under another thing's name: no earlier text is kept for it, so none.
        #expect(ConfigSeal.disclosure(name: "~/.claude/agents", files: held.files, more: 0, home: home).0 == .none)
    }

    /// A long change shows 300 changed lines: partial, with how many were shown and how many there are; a file added
    /// beside a whole one leaves it partial without counts (the added one's lines aren't counted).
    @Test func aLongChangeOrAnAddedFileIsShownInPart() throws {
        let runtime = FakeRuntime()
        let (root, asLead) = try runningTeam(Self.syncFiles, runtime: runtime)
        try write("name: browser\n" + (1...400).map { "line \($0)\n" }.joined() + "end\n", syncFolder + "built-in-browser/SKILL.md")
        _ = try asLead.checkConfig(root: root)
        let long = try detail(root)
        let (state, shown, changed) = ConfigSeal.disclosure(name: Self.skillsName, files: long.files, more: long.more, home: home)
        #expect(state == .partial)
        #expect((shown ?? 0) == 300 && (changed ?? 0) == 401, "\(String(describing: shown)) of \(String(describing: changed))")

        #expect(try vault.checkConfig(root: root).resealed == [Self.skillsName])
        try write("licence three\n", syncFolder + "built-in-browser/LICENSE.txt")
        try write("new\n", syncFolder + "built-in-browser/NOTES.md")
        _ = try asLead.checkConfig(root: root)
        let added = try detail(root)
        #expect(added.files.contains { $0.change == .added })
        let (mixed, mixedShown, mixedChanged) = ConfigSeal.disclosure(name: Self.skillsName, files: added.files, more: added.more, home: home)
        #expect(mixed == .partial && mixedShown == nil && mixedChanged == nil)
    }

    /// The review of the first-visible branch: "shown whole" is what survives rendering, never counts alone. A skill
    /// whose one long line changes past character 300 (the line shown is cut before the change), one whose changed line
    /// holds a masked value beside a visible edit (raw and masked differences count the same), and one whose text and
    /// permissions both change (no row for the mode) are each partial, uncounted: the card's "can't be shown whole" line
    /// counts them and a page's batch leaves their card out (`ConfigHoldStore.shownWhole`). A short plain edit stays whole.
    @Test func wholeIsWhatSurvivesRendering() throws {
        var seen: [String: (ConfigSeal.Disclosure, Int?)] = [:]
        try eachRenderingCase { name, file in
            let (state, shown, _) = ConfigSeal.disclosure(name: Self.skillsName, files: [file], more: 0, home: home)
            seen[name] = (state, shown)
        }
        #expect(seen["plain"]?.0 == .whole, "\(seen)")
        for name in ["cut", "masked", "mode", "respelled"] {
            #expect(seen[name]?.0 == .partial && seen[name]?.1 == nil, "\(name): \(String(describing: seen[name]))")
        }
    }

    /// One skill sealed, then changed and accepted in turn (plain, cut, masked, mode): `look` sees each change as a card
    /// would, with its held SKILL.md.
    func eachRenderingCase(_ look: (String, ConfigSeal.HeldFile) throws -> Void) throws {
        let skill = Self.account + "built-in-browser/SKILL.md"
        let long = String(repeating: "a", count: 340)
        let token = "ghp_" + String(repeating: "Ab1", count: 12)
        #expect(ConfigSeal.maskedText("colour=red key " + token) != "colour=red key " + token, "the fixture's token is masked")
        var current = ["name: browser", "old line", long + "x", "colour=red key " + token, "path /srv/caf\u{E9}", "end"]
        var files = Self.syncFiles
        files[skill] = current.joined(separator: "\n") + "\n"
        let (root, asLead) = try runningTeam(files, runtime: FakeRuntime())
        let steps: [(String, (inout [String]) -> Void, mode_t?)] = [
            ("plain", { $0[1] = "new line" }, nil),
            ("cut", { $0[2] = long + "y" }, nil),
            ("masked", { $0[3] = "colour=blue key " + token }, nil),
            ("mode", { $0[1] = "newer line" }, 0o755),
            // The same name spelled decomposed (other bytes, another file on Linux) beside a plain edit.
            ("respelled", { $0[4] = "path /srv/cafe\u{301}"; $0[1] = "newest line" }, nil),
        ]
        for (name, edit, mode) in steps {
            _ = try? vault.checkConfig(root: root)
            edit(&current)
            try write(current.joined(separator: "\n") + "\n", home + "/" + skill)
            if let mode { #expect(chmod(home + "/" + skill, mode) == 0) }
            _ = try asLead.checkConfig(root: root)
            try look(name, try file(try detail(root), "SKILL.md"))
        }
    }
}
