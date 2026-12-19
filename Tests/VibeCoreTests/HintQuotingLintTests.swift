import Foundation
import Testing

/// Every value put into a `vibeswitcher …` command a hint tells the user to run is one shell word built by
/// `ShellWord.quote` (the review of the first-visible branch, its third finding: a project named `Client Work` gave two
/// arguments, and a folder name with `$(…)` or `;` would have run as shell syntax under the user's terminal identity).
///
/// The rule reads the node's, the command line's and the core's sources (comments left out) for an interpolation right
/// after `vibeswitcher` and its subcommand words (`vibeswitcher lead \(…)`, `vibeswitcher config held\(…)`): its
/// expression must start with `ShellWord.quote(`. A value that is no path and can't hold a shell character (a card's or a
/// plugin's id, a commit, a settings key) is listed in `exemptions` by file and expression, with why; a listing that
/// matches nothing is stale and fails. The page builds its own copyable commands: WebApp/tests/shellword.test.mjs holds
/// them to the same rule (its `shellWord`, which writes what `ShellWord.quote` writes: Tests/Fixtures/shell-words.json).
struct HintQuotingLintTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static let folders = ["Sources/VibeNode", "Sources/vibeswitcher-cli", "Sources/VibeCore"]

    /// Interpolations left as they are: the file, the expression, and why it is no path.
    static let exemptions: [(path: String, expression: String, reason: String)] = [
        ("Sources/VibeNode/Plugins/PluginRuntime.swift", "card.id", "a card id the node makes (local:card:<uuid>)"),
        ("Sources/VibeNode/Plugins/ExternalPlugin.swift", "info.id", "a plugin id, checked to a name's characters when added"),
        ("Sources/VibeNode/Plugins/ExternalRequests.swift", "found.manifest.id", "a plugin id, checked to a name's characters when added"),
        ("Sources/VibeNode/Plugins/ExternalRequests.swift", "id", "a plugin id, checked to a name's characters when added"),
        ("Sources/VibeNode/Plugins/PluginListText.swift", "on ? \"off\" : \"on\"", "a fixed word"),
        ("Sources/VibeNode/Plugins/PluginListText.swift", "id", "a plugin id, checked to a name's characters when added"),
        ("Sources/VibeNode/Web/ActingPages.swift", "level", "a web_acts level (off, answers, acts)"),
        ("Sources/VibeNode/Errands/ErrandViews.swift", "$0", "an errand id the node makes"),
        ("Sources/VibeNode/Start/MacAgent.swift", "build.commit", "a commit's hex"),
        ("Sources/VibeNode/Engine/Answers.swift", "id", "a card id the node makes (local:card:<uuid>), found among its cards before it is said"),
        ("Sources/VibeNode/Stores/CardStore.swift", "id", "a card id the node makes (local:card:<uuid>)"),
        ("Sources/VibeNode/Start/BuildMismatch.swift", "own", "a build's commit hex"),
        ("Sources/VibeNode/Server/AnswerPrompt.swift", "id", "a card id the node makes (local:card:<uuid>)"),
        ("Sources/VibeNode/Server/CardText.swift", "id", "a card id the node makes (local:card:<uuid>)"),
        ("Sources/VibeNode/Server/UpdateRequest.swift", "commit", "a commit's hex, checked as one"),
        ("Sources/vibeswitcher-cli/Settings.swift", "key", "a settings key from the node's own table"),
        ("Sources/vibeswitcher-cli/Sessions.swift", "short", "a session's short id"),
        ("Sources/vibeswitcher-cli/PluginCommand.swift", "say(\"id\")", "a plugin id, checked to a name's characters when added"),
        ("Sources/vibeswitcher-cli/PluginCommand.swift", "ConfigSeal.inert(result[\"plugin\"]?.string ?? \"?\", limit: 40)", "a plugin id, checked to a name's characters when added"),
        ("Sources/vibeswitcher-cli/Switch.swift", "ConfigSeal.inert(target, limit: 64)", "a build's commit hex"),
        ("Sources/vibeswitcher-cli/Reopen.swift", "id", "a session's short id"),
        ("Sources/vibeswitcher-cli/BaseCommand.swift", "ConfigSeal.inert(card[\"id\"]?.string ?? \"\", limit: 80)", "a card id the node makes"),
        ("Sources/vibeswitcher-cli/ConfigCommand.swift", "ConfigSeal.inert(card[\"id\"]?.string ?? \"\", limit: 80)", "a card id the node makes"),
        ("Sources/vibeswitcher-cli/Update.swift", "ConfigSeal.inert(id, limit: 80)", "a card id the node makes"),
        ("Sources/vibeswitcher-cli/Errands.swift", "id", "an errand id the node makes"),
        ("Sources/VibeCore/V2/PluginGate.swift", "id", "a plugin id, checked to a name's characters when added"),
    ]

    /// Each interpolation in a command in `text` (comments left out): from `vibeswitcher` and its words to the command's
    /// end (a closing backtick, or the literal's closing quote), every `\(…)`'s expression.
    static func findings(in text: String) -> [String] {
        var found: [String] = []
        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("//") { continue }
            var rest = Substring(rawLine)
            while let range = rest.range(of: #"vibeswitcher(?: [a-z][a-z_-]*)+ ?\\\("#, options: .regularExpression) {
                var index = rest.index(before: range.upperBound)
                // Each interpolation up to the command's end: `\(` opens one; a backtick or a quote outside one ends it.
                commandLoop: while index < rest.endIndex {
                    let character = rest[index]
                    if character == "`" || character == "\"" { break }
                    if character == "(", index > rest.startIndex, rest[rest.index(before: index)] == "\\" {
                        var depth = 1
                        var expression = ""
                        index = rest.index(after: index)
                        while index < rest.endIndex {
                            let inner = rest[index]
                            if inner == "(" { depth += 1 }
                            if inner == ")" {
                                depth -= 1
                                if depth == 0 { break }
                            }
                            expression.append(inner)
                            index = rest.index(after: index)
                        }
                        found.append(expression)
                        if index >= rest.endIndex { break commandLoop }
                    }
                    index = rest.index(after: index)
                }
                rest = index < rest.endIndex ? rest[rest.index(after: index)...] : ""
            }
        }
        return found
    }

    /// A path made inert before it is quoted names another folder (a newline becomes a mark, a long one is cut): no
    /// quoting of `inert(…)` anywhere in the sources read (the blind check of round 4 found one in a `cd … &&` hint).
    @Test func noPathIsMadeInertBeforeItIsQuoted() throws {
        var found: [String] = []
        for folder in Self.folders {
            let base = Self.repo.appendingPathComponent(folder)
            let files = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
            for file in files where file.pathExtension == "swift" {
                let text = try String(contentsOf: file, encoding: .utf8)
                for (number, line) in text.components(separatedBy: "\n").enumerated()
                where line.range(of: #"(shellQuote|shellQuoted|shellWord|ShellWord\.quote)\((ConfigSeal\.)?inert\("#, options: .regularExpression) != nil {
                    found.append("\(file.path.dropFirst(Self.repo.path.count + 1)):\(number + 1)")
                }
            }
        }
        #expect(found.isEmpty, "a path made inert, then quoted:\n\(found.joined(separator: "\n"))")
    }

    /// Whether `expression` is a word `ShellWord.quote` built: its call, or an optional folder's (`folder.map { " " +
    /// ShellWord.quote($0) } ?? ""`, a space before or after).
    static func quoted(_ expression: String) -> Bool {
        expression.hasPrefix("ShellWord.quote(")
            || expression.range(of: #"^[A-Za-z_.]+\.map \{ (" " \+ )?ShellWord\.quote\(\$0\)( \+ " ")? \} \?\? ""$"#, options: .regularExpression) != nil
    }

    @Test func everyValueInAHintsCommandIsQuoted() throws {
        var unquoted: [String] = []
        var used = Set<Int>()
        for folder in Self.folders {
            let base = Self.repo.appendingPathComponent(folder)
            let files = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
            for file in files where file.pathExtension == "swift" {
                let path = String(file.path.dropFirst(Self.repo.path.count + 1))
                let text = try String(contentsOf: file, encoding: .utf8)
                for expression in Self.findings(in: text) where !Self.quoted(expression) {
                    if let exempt = Self.exemptions.firstIndex(where: { $0.path == path && $0.expression == expression }) {
                        used.insert(exempt)
                    } else {
                        unquoted.append("\(path): \\(\(expression))")
                    }
                }
            }
        }
        #expect(unquoted.isEmpty, "a value in a hint's command not built by ShellWord.quote:\n\(unquoted.joined(separator: "\n"))")
        let stale = Self.exemptions.indices.filter { !used.contains($0) }.map { "\(Self.exemptions[$0].path): \(Self.exemptions[$0].expression)" }
        #expect(stale.isEmpty, "exemptions that match nothing:\n\(stale.joined(separator: "\n"))")
    }

    /// The rule itself: what it finds and what it lets by.
    @Test func theRuleFindsTheInterpolationAfterTheCommandsWords() {
        #expect(Self.findings(in: #"x = "`vibeswitcher lead \(root) --replace`""#) == ["root"])
        #expect(Self.findings(in: #"x = "`vibeswitcher config held\(folder.map { " " + $0 } ?? "")`""#) == [#"folder.map { " " + $0 } ?? """#])
        #expect(Self.findings(in: #"x = "vibeswitcher set \(ShellWord.quote(root)) key""#) == ["ShellWord.quote(root)"])
        #expect(Self.findings(in: "// `vibeswitcher lead \\(root)`").isEmpty, "a comment")
        #expect(Self.findings(in: #"x = "vibeswitcher lead FOLDER""#).isEmpty)
        #expect(Self.findings(in: #"x = "`vibeswitcher set \(ShellWord.quote(root)) key \(value)` then \(other)""#) == ["ShellWord.quote(root)", "value"],
                "every operand to the command's end, nothing after it")
        #expect(Self.quoted(#"folder.map { " " + ShellWord.quote($0) } ?? """#) && Self.quoted(#"folder.map { ShellWord.quote($0) + " " } ?? """#))
        #expect(!Self.quoted(#"folder.map { " " + $0 } ?? """#) && !Self.quoted("ConfigSeal.inert(root, limit: 300)"))
    }
}
