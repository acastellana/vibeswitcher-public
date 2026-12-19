import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// docs/process/v2-retire-v1.md (the user's runbook for moving every project to the node and retiring v1's app) says
/// exactly what the command line takes and prints: every `vibeswitcher …` it runs, in a paste or quoted in its text, is
/// a form the command's own usage line allows; every output line a paste reads (`sed -n 's/^…//p'`) is one the command
/// line prints; and the lines it quotes as passes and refusals are the code's. A change to one without the other fails
/// here. Nothing is run: the command line is read, never started (on the Mac a start would ask Touch ID).
@Suite struct RetireRunbookTests {
    let scratch = Scratch()
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let runbook = (try? String(contentsOf: repo.appendingPathComponent("docs/process/v2-retire-v1.md"), encoding: .utf8)) ?? ""

    /// `text` with each run of spaces and line breaks one space: a quote the runbook wraps over two lines, read whole.
    static func flat(_ text: String) -> String {
        text.split(whereSeparator: { $0 == " " || $0 == "\n" }).joined(separator: " ")
    }

    static func source(_ path: String) -> String {
        (try? String(contentsOf: repo.appendingPathComponent("Sources").appendingPathComponent(path), encoding: .utf8)) ?? ""
    }

    // MARK: The usage lines, as a grammar

    indirect enum Piece: Equatable {
        case word(String)
        case slot(String)
        /// Alternatives; `optional`: `[…]`, else one of `a|b`.
        case group([[Piece]], optional: Bool)
    }

    /// Every usage text of the command line: each command's own (`static let usage = "…"` in `Sources/vibeswitcher-cli`,
    /// the more complete), `start`'s (`StartArguments.usage`), and `main.swift`'s summary.
    static func usages() -> [String] {
        var texts = [StartArguments.usage]
        let folder = repo.appendingPathComponent("Sources/vibeswitcher-cli")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let pattern = try! NSRegularExpression(pattern: #"static let usage = "((?:[^"\\]|\\.)*)""#)
        for file in files.sorted() where file.hasSuffix(".swift") {
            let text = (try? String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)) ?? ""
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let range = Range(match.range(at: 1), in: text) { texts.append(String(text[range])) }
            }
        }
        return texts.map { $0.replacingOccurrences(of: "\\n", with: "") }
    }

    /// One usage text's alternatives, each starting at its command word.
    static func forms(_ usage: String) -> [[Piece]] {
        var text = usage.hasPrefix("usage: ") ? String(usage.dropFirst(7)) : usage
        // A trailing note after three spaces: `set [FOLDER] KEY VALUE   (VALUE: default puts it back; …)`.
        if let note = text.range(of: "   (") { text = String(text[..<note.lowerBound]) }
        let tokens = text.replacingOccurrences(of: "[", with: " [ ").replacingOccurrences(of: "]", with: " ] ")
            .split(separator: " ").map(String.init).filter { $0 != "..." && $0 != "vibeswitcher" }
        var index = 0
        func sequence(until stops: Set<String>) -> [[Piece]] {
            var alternatives: [[Piece]] = [[]]
            while index < tokens.count, !stops.contains(tokens[index]) {
                let token = tokens[index]
                index += 1
                switch token {
                case "|": alternatives.append([])
                case "[":
                    let inner = sequence(until: ["]"])
                    index += 1
                    alternatives[alternatives.count - 1].append(.group(inner, optional: true))
                default:
                    alternatives[alternatives.count - 1].append(piece(token))
                }
            }
            return alternatives
        }
        return sequence(until: [])
    }

    static func piece(_ token: String) -> Piece {
        if token.contains("|") { return .group(token.split(separator: "|").map { [piece(String($0))] }, optional: false) }
        let isSlot = token.first.map { !$0.isLowercase && $0 != "-" } ?? false || token.hasPrefix("vX")
        return isSlot ? .slot(token) : .word(token)
    }

    // MARK: The runbook's command lines

    /// A word of a runbook command line: a literal, or what a variable or quoted text stands for.
    enum Word: Equatable, CustomStringConvertible {
        case literal(String)
        case folder(String)
        case card(String)
        case text(String)
        /// `<SLOTS>` (read as `‹SLOTS›`): a value the lead fills in.
        case filled(String)
        /// `FOLDER`, `CARD`: a usage slot quoted in the runbook's text.
        case named(String)

        var description: String {
            switch self {
            case .literal(let raw), .folder(let raw), .card(let raw), .text(let raw), .filled(let raw), .named(let raw): return raw
            }
        }
    }

    static let cards: Set<String> = ["\"$k\""]

    static func word(_ raw: String) -> Word {
        if cards.contains(raw) { return .card(raw) }
        if raw.hasPrefix("\"$") || raw.hasPrefix("~") || raw.hasPrefix("/") || raw.hasPrefix("\"/") || raw.hasPrefix("\"~") { return .folder(raw) }
        if raw.hasPrefix("\"") || raw.hasPrefix("'") { return .text(raw) }
        if raw.hasPrefix("‹"), raw.hasSuffix("›") { return .filled(raw) }
        if let first = raw.first, first.isUppercase, raw == raw.uppercased() { return .named(raw) }
        return .literal(raw)
    }

    /// The shell's words of `line` and where its commands end (`;`, `&&`, `|`, `(`, `)`, `{`, `}`, `<`, `>`), quotes kept.
    static func lex(_ text: String) -> [String?] {
        // A value the lead fills in (`<SLOTS>`) is one word, not a redirection.
        let line = text.replacingOccurrences(of: #"<([A-Z][A-Z_]*)>"#, with: "‹$1›", options: .regularExpression)
        var out: [String?] = []
        var current = ""
        var quote: Character?
        func flush() { if !current.isEmpty { out.append(current); current = "" } }
        for character in line {
            if let open = quote {
                current.append(character)
                if character == open { quote = nil }
                continue
            }
            switch character {
            case "\"", "'": quote = character; current.append(character)
            case " ", "\t": flush()
            case ";", "&", "|", "(", ")", "{", "}", "<", ">", "`": flush(); out.append(nil)
            default: current.append(character)
            }
        }
        flush()
        return out
    }

    struct Command: CustomStringConvertible {
        var line: Int
        var words: [Word]
        var description: String { "line \(line): vibeswitcher \(words.map(\.description).joined(separator: " "))" }
    }

    /// Each `vibeswitcher` the runbook runs: in a code block, after `"$V"`, `"$OLD"` or a path ending `bin/vibeswitcher`;
    /// in its text, an inline span starting with one of those or a bare `vibeswitcher`.
    static func commands(_ text: String) -> [Command] {
        var found: [Command] = []
        var inBlock = false
        let span = try! NSRegularExpression(pattern: "`([^`]+)`")
        func program(_ token: String) -> Bool {
            ["\"$V\"", "\"$OLD\"", "vibeswitcher"].contains(token) || token.hasSuffix("bin/vibeswitcher") || token.hasSuffix("bin/vibeswitcher\"")
        }
        func scan(_ code: String, line: Int) {
            let tokens = lex(code)
            var index = 0
            while index < tokens.count {
                defer { index += 1 }
                guard let token = tokens[index], program(token) else { continue }
                var words: [Word] = []
                var next = index + 1
                while next < tokens.count, let raw = tokens[next] {
                    words.append(Self.word(raw))
                    next += 1
                }
                if !words.isEmpty { found.append(Command(line: line, words: words)) }
            }
        }
        for (number, line) in text.components(separatedBy: "\n").enumerated() {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { inBlock.toggle(); continue }
            if inBlock {
                // A lead's line ends at its comment.
                scan(line.components(separatedBy: "   # ").first ?? line, line: number + 1)
                continue
            }
            for match in span.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                if let range = Range(match.range(at: 1), in: line) { scan(String(line[range]), line: number + 1) }
            }
        }
        return found
    }

    // MARK: Matching

    static func fits(_ word: Word, slot: String) -> Bool {
        switch (slot, word) {
        case (_, .named(let name)): return name == slot
        case ("FOLDER", .folder), ("PATH", .folder), ("LOCATION", .folder): return true
        case ("CARD", .card): return true
        case ("TEXT", .text): return true
        case ("KEY", .literal(let key)): return NodeSettings.setting(key) != nil
        case ("VALUE", .literal), ("VALUE", .filled), ("VALUE", .text): return true
        case ("WORDS", .literal), ("WORDS", .text): return true
        case ("COMMIT", .filled), ("N", .filled): return true
        default: return false
        }
    }

    static func matches(_ pieces: ArraySlice<Piece>, _ words: ArraySlice<Word>) -> Bool {
        guard let first = pieces.first else { return words.isEmpty }
        let rest = pieces.dropFirst()
        switch first {
        case .word(let literal):
            guard let word = words.first, word == .literal(literal) else { return false }
            return matches(rest, words.dropFirst())
        case .slot(let slot):
            guard let word = words.first, fits(word, slot: slot) else { return false }
            return matches(rest, words.dropFirst())
        case .group(let alternatives, let optional):
            if optional, matches(rest, words) { return true }
            return alternatives.contains { matches(ArraySlice($0) + rest, words) }
        }
    }

    static func allowed(_ command: Command, by usages: [String]) -> Bool {
        usages.contains { usage in forms(usage).contains { matches(ArraySlice($0), ArraySlice(command.words)) } }
    }

    // MARK: The tests

    @Test func theGrammarReadsTheUsageLines() {
        let usages = Self.usages()
        #expect(usages.count > 30, "the usage lines weren't found: \(usages.count)")
        // The reader itself: what it must take, and what it must refuse.
        let take = ["config held \"$P\" --long", "config accept \"$k\"", "base show \"$P\"", "lead \"$P\" --goal \"x\"", "lead --end \"$P\"",
                    "set node_heavy_slots <N>", "start", "status --long", "web --localhost"]
        let refuse = ["config held --long --long --long", "lead --end \"$P\" --goal \"x\"", "base accept \"$P\"", "set no_such_key 1",
                      "web --local", "status --longer", "conifg held \"$P\""]
        for line in take { #expect(Self.allowed(.init(line: 0, words: Self.lex(line).compactMap { $0 }.map(Self.word)), by: usages), "\(line)") }
        for line in refuse { #expect(!Self.allowed(.init(line: 0, words: Self.lex(line).compactMap { $0 }.map(Self.word)), by: usages), "\(line)") }
    }

    @Test func everyCommandLineIsOneTheCommandLineTakes() {
        let text = Self.runbook
        #expect(!text.isEmpty, "docs/process/v2-retire-v1.md is there")
        let usages = Self.usages()
        let commands = Self.commands(text)
        #expect(commands.count >= 25, "too few command lines found: \(commands)")
        for command in commands {
            #expect(Self.allowed(command, by: usages), "\(command) isn't a form any usage line of the command line allows")
        }
        // Every kind of step the runbook is for is there (a paste dropped or renamed fails here).
        let shapes = Set(commands.map { $0.words.prefix(2).map(\.description).joined(separator: " ") })
        for needed in ["config held", "config accept", "base show", "base accept", "lead \"$P\"", "lead --end", "start", "stop",
                       "status --long", "approve --long", "web --localhost", "set node_heavy_slots", "settings --find"] {
            #expect(shapes.contains { $0.hasPrefix(needed) } || shapes.contains(needed), "no `\(needed)` in the runbook: \(shapes.sorted())")
        }
    }

    /// The keys a `set` names are the node's, and a value is one its setting takes.
    @Test func everySettingNamedIsTheNodes() {
        for command in Self.commands(Self.runbook) where command.words.first == .literal("set") || command.words.first == .literal("settings") {
            let at = command.words.first == .literal("set") ? 1 : 2
            guard at < command.words.count, case .literal(let key) = command.words[at] else { continue }
            #expect(NodeSettings.setting(key) != nil, "\(command): no setting \(key)")
        }
        #expect(NodeSettings.setting("keep_awake")?.choices.contains(NodeKeepAwake.defaultMode.rawValue) == true)
        #expect(NodeKeepAwake.defaultMode == .onPower && Self.runbook.contains("# onPower (or always)"))
    }

    /// The output a paste reads to find a card: the prefix of each `sed -n 's/^…//p'` is printed by the command line,
    /// whole, before the card's id.
    @Test func everyLineAPasteReadsIsPrinted() {
        let pattern = try! NSRegularExpression(pattern: #"sed -n 's/\^([^/]+)//p'"#)
        let text = Self.runbook
        let prefixes = Set(pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range(at: 1), in: text).map { String(text[$0]) } })
        #expect(prefixes == ["accept it with: vibeswitcher config accept ", "accept it with: vibeswitcher base accept "], "\(prefixes)")
        #expect(Self.source("vibeswitcher-cli/ConfigCommand.swift").contains("Say.out(\"accept it with: vibeswitcher config accept \\("))
        #expect(Self.source("vibeswitcher-cli/BaseCommand.swift").contains("Say.out(\"accept it with: vibeswitcher base accept \\("))
        // Nothing to accept prints no such line, so a paste skips the accept (`[ -z "$k" ] ||`) and goes on.
        #expect(Self.source("vibeswitcher-cli/ConfigCommand.swift").contains("Nothing is held and nothing waits to be recorded: nothing to accept."))
        #expect(Self.source("vibeswitcher-cli/BaseCommand.swift").contains("it hasn't moved from there, so there's nothing to accept."))
        #expect(text.components(separatedBy: "{ [ -z \"$k\" ] || \"$").count - 1 == text.components(separatedBy: "sed -n 's/^accept it with").count - 1)
    }

    /// The lines the runbook quotes as what you see, each the code's own words.
    @Test func theQuotedLinesAreTheCodes() {
        let text = Self.runbook
        let quoted: [(said: String, file: String)] = [
            ("the lead started (session ", "vibeswitcher-cli/Lead.swift"),
            ("ended: the lead (session ", "vibeswitcher-cli/Lead.swift"),
            ("the VibeSwitcher app (or another VibeSwitcher) leads ", "VibeCore/V2/LeadBeside.swift"),
            ("can't tell whether the VibeSwitcher app leads ", "VibeCore/V2/LeadBeside.swift"),
            ("the record was not unlocked", "vibeswitcher-cli/MacAgentCommand.swift"),
            ("the node runs already", "VibeNode/Start/MacAgent.swift"),
            ("keep awake: holding for ", "VibeNode/Engine/SettingsWatch.swift"),
            ("VibeSwitcher node: team working on", "VibeNode/Engine/KeepAwake.swift"),
            ("dev.vibeswitcher.record.extent", "VibePlatform/RecordExtent.swift"),
            ("lead/vault.sealed", "vibeswitcher-cli/MacAgentCommand.swift"),
            ("dev.vibeswitcher.node", "VibeNode/Start/NodeAgent.swift"),
            ("RunAtLoad", "VibeNode/Start/NodeAgent.swift"),
            // The app's labels, in the join's copy of the app.
            ("Button(\"Uninstall\")", "VibeSwitcher/SettingsWindow.swift"),
            ("\"Open at login\"", "VibeSwitcher/SettingsCatalog.swift"),
            ("\"End Session…\"", "VibeSwitcher/MainWindow/MainMenu.swift"),
            ("\"Quit VibeSwitcher\"", "VibeSwitcher/MainWindow/MainMenu.swift"),
            ("I Moved It: Take ", "VibeSwitcher/MainWindow/Lead/LeadController.swift"),
            ("--uninstall-hooks", "VibeSwitcher/main.swift"),
        ]
        for (said, file) in quoted {
            let shown = said.replacingOccurrences(of: "Button(\"", with: "").replacingOccurrences(of: "\")", with: "").replacingOccurrences(of: "\"", with: "")
            #expect(Self.flat(text).contains(shown), "the runbook doesn't quote \(shown)")
            #expect(Self.source(file).contains(said), "\(file) doesn't say \(said)")
        }
        // Codex workers: the refusal the runbook quotes is the Mac's, and the Mac's Codex workers are on.
        #expect(Self.flat(text).contains(LeadLaunch.codexUnusable(measured: true)), "\(LeadLaunch.codexUnusable(measured: true))")
        #if canImport(Darwin)
        #expect(Platform.Tools.codexSandboxMeasured, "Codex workers are on on the Mac node (decision 2026-12-01 18:51:08, choice 1)")
        #endif
        // `lead --end` is the terminal's, and it leaves the other leads running.
        let end = KindSpec.all.first { $0.name == "lead.end" }
        if case .terminalOnly = end?.page {} else { Issue.record("lead.end isn't the terminal's alone: \(String(describing: end?.page))") }
        #expect(Self.source("vibeswitcher-cli/Lead.swift").contains("; the node and the other leads run on\")"))
        // The app takes the node's claim (7's "it can't take the lead's claim"), by the commit the lead checks.
        #expect(Self.source("VibeCore/AppLeadClaims.swift").contains("Another VibeSwitcher (v2's node) leads"))
        #expect(text.contains("merge-base --is-ancestor abdb80b0"))
    }

    /// 1.4 copies the policy file because `set policy` puts the whole policy in the Mac's dialog, which takes 200
    /// characters: the default policy alone is longer. When that changes, so does 1.4.
    @Test func thePolicyIsCopiedBecauseTheDialogCantShowIt() {
        #expect(ApprovalVoice.cardLimit == 200 && Self.runbook.contains("dialog's 200 characters"))
        #expect(WorkingPolicy.defaultText.count > ApprovalVoice.cardLimit)
        #expect(Self.source("VibeNode/Server/ApprovalCard.swift").contains("return .success((\"set \\(setting.key) to \\(whole(value))\""))
        #expect(NodeSettings.Files(root: URL(fileURLWithPath: "/n")).policy.path == "/n/policy.md")
        #expect(Self.runbook.contains("\"$HOME/.vibeswitcher/v2/node/policy.md\"") && Self.runbook.contains("\"$HOME/.vibeswitcher/policy.md\""))
        #expect(Self.source("VibeCore/WorkingPolicy.swift").contains("VibePaths.root.appendingPathComponent(\"policy.md\")"))
    }
    /// The lead runs "For the lead"'s lines in its own Bash, where its role's guard (`ReadOnlyCommand.hookAnswer`:
    /// `RefusedGit.refusal` with the lead's git rules) refuses `git -C` and a program named by a variable: every line
    /// there passes it whole (the blind check's finding: `"$V" status` and `git -C "$P" …` were refused), the node's
    /// reads inside a shell card's request.
    @Test func theLeadsLinesPassItsOwnGuard() throws {
        let text = Self.runbook
        let start = try #require(text.range(of: "\n## For the lead\n"))
        let section = text[start.upperBound...].components(separatedBy: "\n## ").first ?? ""
        var inBlock = false
        var lines: [String] = []
        for line in section.components(separatedBy: "\n") {
            if line.hasPrefix("```") { inBlock.toggle(); continue }
            if inBlock, !line.trimmingCharacters(in: .whitespaces).isEmpty { lines.append(line) }
        }
        #expect(lines.count >= 12, "\(lines.count) lines")
        // The node's reads run directly, the home written out (`<HOME>`): on a scratch account whose builds folder
        // holds a pinned build that `current` names (the guard's `NodeCLI`, its code read as the file's bytes).
        let commit = String(repeating: "a", count: 40)
        let made = scratch.url("account")
        try FileManager.default.createDirectory(at: made.appendingPathComponent(".vibeswitcher/v2/builds/\(commit)/bin"), withIntermediateDirectories: true)
        let home = made.resolvingSymlinksInPath().path
        try Data(commit.utf8).write(to: URL(fileURLWithPath: home + "/.vibeswitcher/v2/builds/\(commit)/bin/vibeswitcher"))
        try FileManager.default.createSymbolicLink(atPath: home + "/.vibeswitcher/v2/builds/current", withDestinationPath: commit)
        let pins = [NodePins.Build(commit: commit, host: Data(repeating: 1, count: 20), server: Data(repeating: 2, count: 20), cli: Data(commit.utf8))]
        let node = RefusedGit.NodeCLI(home: home, resolve: RefusedGit.NodeCLI.live.resolve, pinned: { pins }, cdhash: { path in
            guard (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType == .typeRegular else { return nil }
            return FileManager.default.contents(atPath: path)
        })
        let rules = LeadLaunch.gitRules(.lead)
        var direct = 0
        for written in lines {
            let line = written.replacingOccurrences(of: "<HOME>", with: home)
            if written.hasPrefix("<HOME>/.vibeswitcher/v2/builds/current/bin/vibeswitcher ") { direct += 1 }
            let refusal = RefusedGit.refusal(in: line, rules: rules, node: node)
            #expect(refusal == nil, "the lead's guard refuses: \(line): \(refusal?.reason ?? "")")
        }
        #expect(direct == 5, "the node's five reads run directly: \(direct)")
        #expect(!section.contains("vs-shell run"), "a node read is still a shell card")
        // The guard does refuse what the lines avoid: the node's command line by a variable's path among them.
        for avoided in ["git -C \"$P\" branch --list", "\"$V\" status", "git worktree list",
                        "\"$HOME/.vibeswitcher/v2/builds/current/bin/vibeswitcher\" status"] {
            #expect(RefusedGit.refusal(in: avoided, rules: rules, node: node) != nil, "\(avoided)")
        }
    }

    /// Codex workers are confirmed on before the first project by `status`'s own line.
    @Test func codexIsConfirmedOnByStatusLine() {
        #expect(LeadEngine.codexWorkersLine(WireKinds.Status.CodexWorkers(on: true, why: nil)) == "codex workers: on")
        #expect(Self.runbook.contains("`vibeswitcher status` says `codex workers: on`"))
        #expect(Self.runbook.contains("vibeswitcher status   # the node runs: build <that commit>; codex workers: on"))
    }

    /// Keep-awake's line is `status --long`'s alone (the short form leaves it out: `Status.swift`), so the runbook reads
    /// it there (the blind check's finding: plain `status` would show no holding while a team works).
    @Test func keepAwakeIsReadFromTheLongStatus() {
        let status = Self.source("vibeswitcher-cli/Status.swift")
        let short = status.components(separatedBy: "static func short(").last ?? ""
        #expect(status.contains("LeadEngine.keepAwakeLine(") && !short.contains("keepAwakeLine"))
        #expect(Self.runbook.contains("vibeswitcher status --long   # while its team works: keep awake: holding for"))
        #expect(Self.runbook.contains("`status --long` says `keep awake: holding for"))
        #expect(!Self.flat(Self.runbook).contains("`status` says `keep awake"))
        #expect(!Self.runbook.contains("vibeswitcher status   # while its team works"))
    }
}
