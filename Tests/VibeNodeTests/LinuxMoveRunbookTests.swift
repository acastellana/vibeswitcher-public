import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// docs/process/v2-move-to-linux.md (moving one project to a Linux node, the readiness report's A4) says exactly what
/// the command line takes and prints, as `RetireRunbookTests` holds the Mac's runbook to it: every `vibeswitcher …` it
/// runs is a form the command's usage line allows (that suite's reader of the usage lines), every output line a paste
/// reads is one the command line prints, and the lines it quotes are the code's. The Linux facts it rests on are pinned
/// too: the installer's and `start`'s usage, the pairing address's 120 s, `web_acts` kept in the host's vault (lost at a
/// reboot) and raised from a terminal only. Nothing is run.
@Suite struct LinuxMoveRunbookTests {
    static let repo = RetireRunbookTests.repo
    static let runbook = (try? String(contentsOf: repo.appendingPathComponent("docs/process/v2-move-to-linux.md"), encoding: .utf8)) ?? ""

    static func source(_ path: String) -> String { RetireRunbookTests.source(path) }

    /// The usage lines as `RetireRunbookTests` reads them, a note after two spaces left out too (`reopen [all | SESSION... |
    /// --forget]  (no argument: …)`, which the Mac's runbook doesn't run).
    static func usages() -> [String] {
        RetireRunbookTests.usages().map { usage in usage.range(of: "  (").map { String(usage[..<$0.lowerBound]) } ?? usage }
    }

    @Test func everyCommandLineIsOneTheCommandLineTakes() {
        let text = Self.runbook
        #expect(!text.isEmpty, "docs/process/v2-move-to-linux.md is there")
        let usages = Self.usages()
        let commands = RetireRunbookTests.commands(text)
        #expect(commands.count >= 20, "too few command lines found: \(commands)")
        for command in commands {
            #expect(RetireRunbookTests.allowed(command, by: usages), "\(command) isn't a form any usage line of the command line allows")
        }
        // Each step the runbook is for is there: the build, the accepts, the lead, the page, a reboot's, going back.
        let shapes = Set(commands.map { $0.words.prefix(2).map(\.description).joined(separator: " ") })
        for needed in ["status --check-updates", "update ‹COMMIT›", "start", "start --interop-is-on", "start --at-login", "doctor", "status --long",
                       "config held", "config accept", "base show", "base accept", "lead \"$P\"", "lead --end", "web", "set web_acts",
                       "settings --find", "approve", "reopen"] {
            #expect(shapes.contains { $0.hasPrefix(needed) } || shapes.contains(needed), "no `\(needed)` in the runbook: \(shapes.sorted())")
        }
        // The lead resumes after a reboot; it starts with a goal at the move.
        #expect(commands.contains { $0.words.map(\.description) == ["lead", "\"$P\"", "--resume"] })
        #expect(commands.contains { $0.words.prefix(3).map(\.description) == ["lead", "\"$P\"", "--goal"] })
    }

    /// The output a paste reads to find a card: the prefix of each `sed -n 's/^…//p'` is printed by the command line.
    @Test func everyLineAPasteReadsIsPrinted() {
        let pattern = try! NSRegularExpression(pattern: #"sed -n 's/\^([^/]+)//p'"#)
        let text = Self.runbook
        let prefixes = Set(pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range(at: 1), in: text).map { String(text[$0]) } })
        #expect(prefixes == ["accept it with: vibeswitcher config accept ", "accept it with: vibeswitcher base accept "], "\(prefixes)")
        #expect(Self.source("vibeswitcher-cli/ConfigCommand.swift").contains("Say.out(\"accept it with: vibeswitcher config accept \\("))
        #expect(Self.source("vibeswitcher-cli/BaseCommand.swift").contains("Say.out(\"accept it with: vibeswitcher base accept \\("))
        // Nothing to accept prints no such line, and each paste then skips the accept and goes on.
        #expect(text.components(separatedBy: "{ [ -z \"$k\" ] || \"$").count - 1 == text.components(separatedBy: "sed -n 's/^accept it with").count - 1)
    }

    /// The lines the runbook quotes as what you see or type, each the code's own words.
    @Test func theQuotedLinesAreTheCodes() {
        let text = RetireRunbookTests.flat(Self.runbook)
        let quoted: [(said: String, file: String)] = [
            ("the lead started (session ", "vibeswitcher-cli/Lead.swift"),
            ("ended: the lead (session ", "vibeswitcher-cli/Lead.swift"),
            ("; the node and the other leads run on", "vibeswitcher-cli/Lead.swift"),
            ("Paired: the page showing “", "vibeswitcher-cli/Web.swift"),
            ("Type the three words your page shows", "vibeswitcher-cli/Web.swift"),
            ("I Moved It: Take ", "VibeSwitcher/MainWindow/Lead/LeadController.swift"),
            ("\"End Session…\"", "VibeSwitcher/MainWindow/MainMenu.swift"),
        ]
        for (said, file) in quoted {
            let shown = said.replacingOccurrences(of: "\"", with: "")
            #expect(text.contains(shown), "the runbook doesn't quote \(shown)")
            #expect(Self.source(file).contains(said), "\(file) doesn't say \(said)")
        }
        // The pairing address works 120 s, once.
        #expect(Self.source("vibeswitcher-cli/Web.swift").contains("the address printed works once, \"\n                + \"within 120 s"))
        #expect(text.contains("works once, within 120 s"))
        // Under WSL with interop on, `start` refuses without the flag, as 1.2 says.
        #expect(StartCheck.refusal(facts: NodeFacts(interop: true, automounts: [], kernelLines: [], manager: .extra([])), interopIsOn: false)?.contains("--interop-is-on") == true)
        #expect(StartCheck.refusal(facts: NodeFacts(interop: false, automounts: [], kernelLines: [], manager: .extra([])), interopIsOn: false) == nil)
    }

    /// The Linux facts the runbook rests on: the installer and `start` take what it gives them, and `web_acts` is the
    /// host vault's (so section 5 sets it again after a reboot) and raised only from a terminal.
    @Test func theLinuxFactsAreTheCodes() throws {
        let installer = try String(contentsOf: Self.repo.appendingPathComponent("scripts/install-node.sh"), encoding: .utf8)
        #expect(installer.contains("# scripts/install-node.sh COMMIT [--prefix DIR]"), "the installer's usage line")
        #expect(Self.runbook.contains("bash scripts/install-node.sh <COMMIT>"))
        #expect(StartArguments.usage == "usage: vibeswitcher start [--interop-is-on] [--at-login | --no-at-login] [--node-version vX.Y.Z]")
        let acts = try #require(NodeSettings.setting("web_acts"))
        #expect(acts.home == .acting, "web_acts is the host vault's: \(acts.home)")
        #expect(acts.choices.contains("trust") && acts.choices.contains("confirm") && acts.choices.contains("off"), "\(acts.choices)")
        if case .lowersOnly = acts.page {} else { Issue.record("web_acts is raised from a terminal only: \(acts.page)") }
        // Section 4 sets it, and section 5 sends you back to section 4 after a reboot.
        #expect(Self.runbook.contains("\"$V\" set web_acts trust"))
        #expect(Self.runbook.contains("Then section 4 again for the page."))
    }

    /// Neutral names only: a tracked file names no real machine, account or home path.
    @Test func noRealMachineAccountOrHomeIsNamed() {
        for pattern in [#"/Users/[A-Za-z]"#, #"/home/[A-Za-z]"#, #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, #"\b[a-z0-9-]+\.local\b"#] {
            #expect(Self.runbook.range(of: pattern, options: .regularExpression) == nil, "the runbook matches \(pattern)")
        }
    }
}
