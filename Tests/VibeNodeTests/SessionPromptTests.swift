import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// The question a session's `prompt` carries, read off its screen (`SessionPrompt.menu(on:)`): Claude's numbered
/// questions and its own first-run dialogs, the folder-trust one drawn without numbers (acceptance run, 2026-11-20).
struct SessionPromptTests {
    // The headline is the real ScratchRunTests capture. All choice labels are synthetic.
    @Test(arguments: [["Synthetic hold", "Synthetic stop"], ["Synthetic A", "Synthetic B", "Synthetic C"]])
    func usageLimitMenuStartsAtTheRefusalAndKeepsTheScreensChoices(labels: [String]) throws {
        let headline = "You've hit your weekly limit · resets Nov 18, 6pm (Europe/Madrid)"
        let rows = labels.enumerated().map { "\($0.offset == 0 ? "❯" : " ") \($0.offset + 1). \($0.element)" }
        let menu = try #require(SessionPrompt.menu(on: (["● Working", headline] + rows).joined(separator: "\n")))
        #expect(menu.question == headline)
        #expect(menu.options == labels)
        #expect(SessionPrompt(menu: menu, at: .distantPast).value["usageLimit"]?.bool == true)
    }

    @Test func inventedLimitNamesAndDialogsWithOtherInstructionsStayGeneric() throws {
        for block in [
            "You've hit your fake limit\n❯ 1. Synthetic A\n  2. Synthetic B",
            "You've hit your weekly limit · resets Nov 18, 6pm (Europe/Madrid)\n❯ 1. Synthetic A\n  2. Synthetic B\nExtra dialog instructions"
        ] {
            let menu = try #require(SessionPrompt.menu(on: block))
            #expect(!menu.usageLimit)
            #expect(menu.options == ["Synthetic A", "Synthetic B"])
        }
    }

    @Test func aLimitMenuLeftAboveAnIdlePromptIsClosed() {
        let stale = """
        You've hit your weekly limit · resets Nov 18, 6pm (Europe/Madrid)
        ❯ 1. Synthetic A
          2. Synthetic B

        ─────────────────
        ❯
        ─────────────────
        ? for shortcuts
        """
        #expect(SessionPrompt.menu(on: stale) == nil)
    }

    /// Claude Code 2.1.30x in a folder it hasn't been trusted in, as `vibeswitcher new ~/projects/vs-acceptance` showed
    /// it on the acceptance run (2026-11-20): the session needs-you, and its rows have no numbers.
    static let trust = """
     Accessing workspace:

     /home/user/projects/vs-acceptance

     Quick safety check: Is this a project you created or one you trust? (Like your own code, a well-known open source
     project, or work from your team). If not, take a moment to review what's in this folder first.

     Claude Code'll be able to read, edit, and execute files here.

     Security guide

     ❯ No, exit
       Yes, I trust this folder

     Enter to confirm · Esc to cancel



    """

    @Test func claudesFolderTrustQuestionIsAPromptWithItsRowsInScreenOrder() throws {
        let menu = try #require(SessionPrompt.menu(on: Self.trust))
        #expect(menu.options == ["No, exit", "Yes, I trust this folder"])
        #expect(menu.selected == 0 && !menu.multiSelect && menu.hint == "Enter to confirm · Esc to cancel")
        #expect(menu.question.hasPrefix("Accessing workspace:\n/home/user/projects/vs-acceptance\nQuick safety check:"), "\(menu.question)")
        #expect(menu.question.hasSuffix("Security guide"), "\(menu.question)")
        // `reply S 2`: one down, then Enter, as the app's card answers.
        #expect(menu.keys(toChoose: 1).map(\.bytes) == [[27, 91, 66], [13]])
        // The cursor moved: the same question, its cursor on Yes.
        let moved = Self.trust.replacingOccurrences(of: " ❯ No, exit\n   Yes,", with: "   No, exit\n ❯ Yes,")
        let after = try #require(SessionPrompt.menu(on: moved))
        #expect(after.selected == 1 && after.sameQuestion(as: menu) && after.keys(toChoose: 1).map(\.bytes) == [[13]])
    }

    /// Inside a box, with a row's second line further in.
    @Test func aBoxedDialogsRowsAndTheirSecondLines() throws {
        let screen = """
        ╭──────────────────────────────────────────────╮
        │ Use this API key?                            │
        │                                              │
        │ ❯ Yes                                        │
        │   No (recommended)                           │
        │       keep using your claude.ai sign-in      │
        ╰──────────────────────────────────────────────╯
          Enter to confirm · Esc to cancel
        """
        let menu = try #require(SessionPrompt.menu(on: screen))
        #expect(menu.question == "Use this API key?")
        #expect(menu.options == ["Yes", "No (recommended)"])
        #expect(menu.descriptions == [nil, "keep using your claude.ai sign-in"])
    }

    /// Claude's other first-run dialogs number their rows: read as its questions are.
    @Test func numberedFirstRunDialogsAreReadAsQuestions() throws {
        let theme = """
         Let's get started.

         Choose the text style that looks best with your terminal
         To change this later, run /theme

         ❯ 1. Dark mode ✔
           2. Light mode
           3. Dark mode (colorblind-friendly)

         Enter to confirm · Esc to cancel
        """
        let themeMenu = try #require(SessionPrompt.menu(on: theme))
        #expect(themeMenu.options == ["Dark mode ✔", "Light mode", "Dark mode (colorblind-friendly)"] && themeMenu.selected == 0)

        let mcp = """
        ╭──────────────────────────────────────────────────────────╮
        │ New MCP server found in .mcp.json: scratch-tools          │
        │                                                           │
        │ MCP servers may execute code or access system resources.  │
        │                                                           │
        │ ❯ 1. Use this and all future MCP servers in this project  │
        │   2. Use this MCP server                                  │
        │   3. Continue without using this MCP server               │
        ╰──────────────────────────────────────────────────────────╯
           Enter to confirm · Esc to reject all
        """
        let mcpMenu = try #require(SessionPrompt.menu(on: mcp))
        #expect(mcpMenu.options.count == 3 && mcpMenu.options[2] == "Continue without using this MCP server")
        #expect(mcpMenu.question.contains("New MCP server found"))

        let proceed = """
        ╭──────────────────────────────────────────╮
        │ Edit file                                │
        │ Do you want to make this edit to a.txt?  │
        │ ❯ 1. Yes                                 │
        │   2. Yes, allow all edits during session │
        │   3. No, and tell Claude what to do      │
        ╰──────────────────────────────────────────╯
        """
        #expect(SessionPrompt.menu(on: proceed)?.options.count == 3)
    }

    /// Not questions: a fullscreen Claude's local picker (`▔▔▔`), the slash-command menu, a marked list with no footer
    /// saying Enter chooses, a lone row.
    @Test func picksCommandsAndBareListsAreNot() {
        let picker = """
        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
         Theme
          ❯ Dark mode
            Light mode
         Enter to confirm · Esc to cancel
        """
        #expect(SessionPrompt.menu(on: picker) == nil)
        let commands = """
        ────────────────────────────────────
        ❯ /mo
        ────────────────────────────────────
          ❯ /model     Set the AI model
            /mcp       Manage MCP servers
        """
        #expect(SessionPrompt.menu(on: commands) == nil)
        #expect(SessionPrompt.menu(on: " ❯ No, exit\n   Yes, I trust this folder\n") == nil)
        #expect(SessionPrompt.menu(on: " Trust it?\n\n ❯ Yes\n\n Enter to confirm · Esc to cancel") == nil)
    }
}

/// A permission prompt whose word-wrapped last question line starts at the limit's headline is not the usage-limit
/// menu: a click there would type its first row, a Yes (security review of build 11, I2).
struct LimitHeadlinePermissionPromptTests {
    static let wrapped = """
    ● Working
     Do you want to create
     /repo/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
     You've hit your limit · resets 3pm.plist?
     ❯ 1. Yes
       2. Yes, allow all edits during this session (shift+tab)
       3. No, and tell Claude what to do differently (esc)
    """

    @Test func aPermissionPromptWrappedAtTheHeadlineStaysAnOrdinaryMenuWithItsWholeQuestion() throws {
        let menu = try #require(SessionPrompt.menu(on: Self.wrapped))
        #expect(!menu.usageLimit)
        #expect(menu.question.contains("Do you want to create"), "\(menu.question)")
        #expect(menu.options.first == "Yes")
        #expect(SessionPrompt(menu: menu, at: .distantPast).value["usageLimit"] == nil)
    }

    @Test func aPromptWithAYesRowAfterTheHeadlineAloneIsNotTheLimitMenuEither() throws {
        let menu = try #require(SessionPrompt.menu(on: "You've hit your limit · resets 3pm\n❯ 1. Yes\n  2. No"))
        #expect(!menu.usageLimit)
    }

    /// The limit's headline is the last line of its question block, and nothing above it asks anything (security re-review
    /// of build 11): scrollback directly above it is no question, so the real capture (no rule drawn between "● Working" and the
    /// headline) is the limit menu; a line above that asks, or a block too long to be whole, is another dialog's question and
    /// stays the ordinary menu with that line in `prompt.question`.
    @Test(arguments: [
        ["Some context line"], ["● Working"], ["● Working", "  Ran 3 shell commands"], ["a", "b", "c", "d"]
    ])
    func aHeadlineAfterScrollbackThatAsksNothingIsStillTheLimitMenu(above: [String]) throws {
        let headline = "You've hit your weekly limit · resets Nov 18, 6pm (Europe/Madrid)"
        let menu = try #require(SessionPrompt.menu(on: (above + [headline, "❯ 1. Synthetic A", "  2. Synthetic B"]).joined(separator: "\n")))
        #expect(menu.usageLimit, "\(menu.question)")
        #expect(menu.question == headline && menu.options == ["Synthetic A", "Synthetic B"])
    }

    @Test(arguments: [
        ["Do you want to proceed with the next step", "and write the file"],
        ["Would you like to proceed", "(it is read only)"],
        ["Allow Claude to run this command"],
        ["Pick one?"],
        ["a", "b", "c", "d", "e"],
        ["1", "2", "3", "4", "5", "6", "7"]
    ])
    func aHeadlineAfterALineThatAsksOrAFullBlockIsNotTheLimitMenu(above: [String]) throws {
        let headline = "You've hit your weekly limit · resets Nov 18, 6pm (Europe/Madrid)"
        let menu = try #require(SessionPrompt.menu(on: (above + [headline, "❯ 1. Synthetic A", "  2. Synthetic B"]).joined(separator: "\n")))
        #expect(!menu.usageLimit, "\(above)")
        #expect(menu.question.contains(above[0]) || above.count > 4, "\(menu.question)")
        #expect(SessionPrompt(menu: menu, at: .distantPast).value["usageLimit"] == nil)
    }

    /// Claude Code's plan-mode question and a Codex proceed prompt are no limit menu either: a Yes row, or their question.
    @Test func planModeAndCodexProceedPromptsAreNeverTheLimitMenu() throws {
        let headline = "You've hit your limit · resets 3pm"
        for screen in [
            "Would you like to proceed?\n\(headline)\n❯ 1. Yes, and auto-accept edits\n  2. No, keep planning",
            "\(headline)\n❯ 1. Yes, proceed\n  2. No, and tell Codex what to do differently",
        ] {
            let menu = try #require(SessionPrompt.menu(on: screen))
            #expect(!menu.usageLimit, "\(screen)")
        }
    }

    /// A Yes row is a Yes in any case, with or without the cursor's glyph in front of it.
    @Test(arguments: ["yes", "YES, allow it", "❯Yes", "❯ yes, and don't ask again", "› Yes"])
    func aRowThatSaysYesInAnyCaseOrBehindACursorMakesItNotTheLimitMenu(row: String) throws {
        let menu = try #require(SessionPrompt.menu(on: "You've hit your limit · resets 3pm\n❯ 1. \(row)\n  2. No"))
        #expect(!menu.usageLimit, "\(menu.options)")
    }

    @Test func thePermissionPromptIsStillDeclinedNotSkippedAsTheLimitMenu() {
        #expect(LeadWitness.permissionMenu(Self.wrapped) != nil)
        #expect(!PromptDecline.limitMenuOwns(Self.wrapped))
        let real = "You've hit your weekly limit · resets Nov 18, 6pm (Europe/Madrid)\n❯ 1. Synthetic A\n  2. Synthetic B"
        #expect(PromptDecline.limitMenuOwns(real))
    }
}

/// The journal's record of the usage-limit menus it already wrote (`SessionPrompt.LimitLog`) stays bounded: a screen is the
/// session's to paint (security review of build 11).
struct LimitLogTests {
    @Test func aMenuIsNewOnceAndOnlyTheLastFewAreKept() {
        var log = SessionPrompt.LimitLog()
        let first = ["You've hit your limit", "a", "b"]
        let newFirst = log.isNew(first)
        let again = log.isNew(first)
        #expect(newFirst && !again)
        let limit = SessionPrompt.LimitLog.limit
        var allNew = true
        for number in 0..<(limit * 3) { allNew = log.isNew(["You've hit your limit · resets \(number)", "a", "b"]) && allNew }
        #expect(allNew)
        #expect(log.kept.count == limit, "never more than the last \(limit): \(log.kept.count)")
        // The newest is still known; the first, long forgotten, is new again.
        let newest = log.isNew(["You've hit your limit · resets \(limit * 3 - 1)", "a", "b"])
        let forgotten = log.isNew(first)
        #expect(!newest && forgotten)
    }
}
