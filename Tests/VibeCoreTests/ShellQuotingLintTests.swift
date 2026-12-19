import Foundation
import Testing

/// Text is made a shell word only by `ShellWord` (Sources/VibeCore/ShellWord.swift), never by a hand-rolled apostrophe
/// replace: a string replace of `'` works by grapheme, and a `'` followed by a combining mark is one grapheme that isn't
/// `'`, so it went through unescaped and closed the word (2026-11-30: the same replace in seven places on main, one of
/// them every session's `cd … &&`; `x'\u{301}$(touch ran)'\u{301}` ran `touch`).
///
/// Two rules, over the Swift sources and tests (comment lines left out):
/// - `replace`: replacing, splitting at or searching for a lone `'` (`replacingOccurrences(of: "'"`, `#"'"#`,
///   `.replacing("'"`, `separatedBy: "'"`, `split(separator: "'"`), anywhere;
/// - `escape`: in Sources, writing a quote-inside-quotes idiom (`'\''` or `'"'"'` as a Swift literal), the escape a
///   hand-rolled loop appends.
/// A use that builds no shell word is listed in `exemptions` by file, rule and its line's text, with why; a listing
/// that matches no line (stale) or more than one (a copy) fails.
struct ShellQuotingLintTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static let folders = ["Sources", "Tests"]

    /// Each names one line, by its text (trimmed): another hit in the same file, even a copy of that line, isn't let by.
    static let exemptions: [(path: String, rule: String, line: String, reason: String)] = [
        ("Sources/VibeCore/ShellWord.swift", "escape",
         #"if scalar == "'" { word.append(contentsOf: "'\\''".unicodeScalars) } else { word.append(scalar) }"#,
         "the one quoting function itself (by scalar)"),
        ("Sources/VibeCore/ShellWord.swift", "escape",
         #"let scalars = Array(word.unicodeScalars), escape = Array("'\\''".unicodeScalars)"#,
         "the one quoting function's inverse (by scalar)"),
        ("Sources/VibeCore/BackgroundJobs.swift", "escape",
         #"body = body.replacingOccurrences(of: "'\\''", with: "'").replacingOccurrences(of: "'\"'\"'", with: "'")"#,
         "reads a quote back out of Claude's own shell wrapper, for display; builds no word"),
        ("Sources/VibeCore/BackgroundJobs.swift", "replace",
         #"if let end = body.range(of: "' < /dev/null", options: .backwards) ?? body.range(of: "'", options: .backwards) {"#,
         "finds the end of Claude's own shell wrapper's quoted command, for display; builds no word"),
        ("Tests/VibeCoreTests/AgentExportLintTests.swift", "replace",
         #"let path = word.replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "'", with: "")"#,
         "strips quotes from a script's word to read the path in it; builds no word"),
        ("Tests/VibeHostTests/VerifierBranchCodeHostTests.swift", "replace",
         #"return "'" + word.replacingOccurrences(of: "'", with: "'\"'\"'") + "'""#,
         "mimics how Claude Code itself quotes a command line (`'\"'\"'`), the input under test; its texts are fixed"),
        ("Sources/VibePlatform/Tools.swift", "escape",
         #"if scalar == "'" { word.append(contentsOf: "'\\''".unicodeScalars) } else { word.append(scalar) }"#,
         "`ShellWord.singleQuoted`'s loop (by scalar) in the platform layer, below VibeCore, which can't call it"),
        ("Tests/VibeCoreTests/ServerCheckScriptTests.swift", "replace",
         #"if let range = line.range(of: "run: bash scripts/test.sh ") { jobs[job] = String(line[range.upperBound...]).replacingOccurrences(of: "'", with: "") }"#,
         "strips the quotes from a CI job's test options to compare them; builds no word"),
        ("Tests/VibeCoreTests/ServerCheckScriptTests.swift", "replace",
         ##"jobs[job] = options.replacingOccurrences(of: #" --skip "$skip""#, with: "").replacingOccurrences(of: "'", with: "")"##,
         "strips the quotes from core-shard.sh's test options to compare them; builds no word"),
    ]

    /// A lone apostrophe as a Swift literal: `"'"`, `#"'"#`, `"\'"`, `"\u{27}"`.
    static let apostrophe = ##"(?:#"'"#|"'"|"\\'"|"\\u\{27\}")"##

    static let rules: [(name: String, pattern: String, sourcesOnly: Bool)] = [
        ("replace", #"(?:replacingOccurrences\(of:\s*|\.replacing\(\s*|separatedBy:\s*|split\(separator:\s*|\.ranges?\(of:\s*)"# + apostrophe, false),
        ("escape", ##"(?:"'\\\\''"|#"'\\''"#|"'\\"'\\"'"|#"'"'"'"#)"##, true),
    ]

    /// Each rule's hits in `text` (a file at `path`, repository-relative): line numbers by rule.
    static func findings(in text: String, path: String) -> [(rule: String, line: Int, text: String)] {
        var found: [(String, Int, String)] = []
        for (number, line) in text.components(separatedBy: "\n").enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("//") { continue }
            for rule in rules where !rule.sourcesOnly || path.hasPrefix("Sources/") {
                if line.range(of: rule.pattern, options: .regularExpression) != nil { found.append((rule.name, number + 1, trimmed)) }
            }
        }
        return found
    }

    @Test func noHandRolledShellQuoting() throws {
        var hits: [String] = []
        var used: [Int: Int] = [:]
        for folder in Self.folders {
            let base = Self.repo.appendingPathComponent(folder)
            let files = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
            for file in files where file.pathExtension == "swift" {
                let path = String(file.path.dropFirst(Self.repo.path.count + 1))
                // This file holds the patterns, and the planted examples below.
                if path == "Tests/VibeCoreTests/ShellQuotingLintTests.swift" { continue }
                let text = try String(contentsOf: file, encoding: .utf8)
                for hit in Self.findings(in: text, path: path) {
                    if let exempt = Self.exemptions.firstIndex(where: { $0.path == path && $0.rule == hit.rule && $0.line == hit.text }) {
                        used[exempt, default: 0] += 1
                    } else {
                        hits.append("\(path):\(hit.line) (\(hit.rule))")
                    }
                }
            }
        }
        #expect(hits.isEmpty, "a hand-rolled shell quote: use ShellWord.singleQuoted (a command VibeSwitcher runs) or ShellWord.quote (one shown):\n\(hits.joined(separator: "\n"))")
        // Each exemption lets by its one line: one that matches none is stale, one that matches two is a copied line.
        let wrong = Self.exemptions.indices.filter { used[$0] != 1 }
            .map { "\(Self.exemptions[$0].path) (\(Self.exemptions[$0].rule)): \(used[$0] ?? 0) lines" }
        #expect(wrong.isEmpty, "exemptions that match no line, or more than one:\n\(wrong.joined(separator: "\n"))")
    }

    /// The rules themselves, on planted hand-rolled quotes and on what they let by.
    @Test func theRulesFindAPlantedHandRolledQuote() {
        let source = "Sources/VibeCore/X.swift", test = "Tests/VibeCoreTests/XTests.swift"
        let planted = [
            #"let q = "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'""#,
            ##"return "'" + word.replacingOccurrences(of: "'", with: #"'\''"#) + "'""##,
            #"return "'" + word.replacingOccurrences(of: "'", with: "'\"'\"'") + "'""#,
            ##"let q = s.replacingOccurrences(of: #"'"#, with: "x")"##,
            #"let q = "'" + s.replacing("'", with: "'\\''") + "'""#,
            #"let q = s.components(separatedBy: "'").joined(separator: "'\\''")"#,
            #"let q = s.split(separator: "'").joined(separator: "x")"#,
        ]
        for line in planted {
            #expect(!Self.findings(in: line, path: source).isEmpty, "Sources: \(line)")
            #expect(Self.findings(in: line, path: test).contains { $0.rule == "replace" }, "Tests: \(line)")
        }
        // A loop that appends the escape itself: in Sources.
        let loop = #"for c in s { if c == "'" { out += "'\\''" } else { out.append(c) } }"#
        #expect(Self.findings(in: loop, path: source).map(\.rule) == ["escape"])
        #expect(Self.findings(in: ##"out += #"'\''"#"##, path: source).map(\.rule) == ["escape"])
        // Let by: the shared function, a comment, an expected word in a test, other replaces.
        #expect(Self.findings(in: "let q = ShellWord.singleQuoted(s)", path: source).isEmpty)
        #expect(Self.findings(in: #"// each `'` as `'\''`: s.replacingOccurrences(of: "'", with: "'\\''")"#, path: source).isEmpty)
        #expect(Self.findings(in: #"#expect(word == "'it'\\''s'")"#, path: test).isEmpty)
        #expect(Self.findings(in: #"let x = s.replacingOccurrences(of: "\"", with: "")"#, path: source).isEmpty)
    }
}
