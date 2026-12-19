import Foundation
import Testing

/// What the command line and the installers print, kept to one set of words (the user guide's dead ends, 2026-12-04):
///
/// - One name for the command: every command a printed string names is `vibeswitcher …`, never `vs …` (no `vs` is
///   installed: the guide had to tell the user to make an alias for it). Read from the string literals of the sources
///   whose words the command line prints (`Sources/vibeswitcher-cli`, `Sources/VibeNode`, `Sources/VibeCore/V2`,
///   `Sources/VibeHost/V2`) and of the installers, comments left out (a comment's `vs switch` is no one's instruction).
/// - The usage lists every flag each command's parser takes, and names no flag no parser takes (`main.swift`'s usage
///   against each command's own type: the flags it spells).
/// - No string the command line or an installer prints names the hub by one machine's name: "the hub", or the name the
///   node's own record holds. The endpoint's page words (`NodeEndpoint.nodeDownWords`) are the endpoint's, not here.
struct CommandWordsLintTests {
    static let repo = DocLinksLintTests.repo

    /// The installers' scripts, read as `DocLinksLintTests.literalSegments(shell:)` reads them.
    static let installers = ["scripts/install-node.sh", "scripts/install-node-mac.sh", "scripts/first-install.sh"]

    /// Every `.swift` file under `folder` (relative to the repository), recursively, as (path, text).
    static func swiftFiles(_ folder: String) throws -> [(String, String)] {
        let root = repo.appendingPathComponent(folder)
        guard let walker = FileManager.default.enumerator(atPath: root.path) else { return [] }
        var found: [(String, String)] = []
        for case let name as String in walker where name.hasSuffix(".swift") {
            found.append(("\(folder)/\(name)", try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)))
        }
        return found.sorted { $0.0 < $1.0 }
    }

    /// The printed pieces of each file: its string literals' (Swift) or its quoted strings' (shell), comments left out.
    static func printedPieces(swiftFolders: [String], shellFiles: [String]) throws -> [(file: String, piece: String)] {
        var pieces: [(String, String)] = []
        for folder in swiftFolders {
            for (path, text) in try swiftFiles(folder) {
                pieces += DocLinksLintTests.literalSegments(swift: text).map { (path, $0) }
            }
        }
        for path in shellFiles {
            guard let text = try? DocLinksLintTests.repoText(path) else { continue }
            pieces += DocLinksLintTests.literalSegments(shell: text).map { (path, $0) }
        }
        return pieces
    }

    // MARK: One name

    /// The pieces that name a command as `vs …` (or the bare `` `vs` ``), given the command line's command names.
    static func vsCommands(_ pieces: [(file: String, piece: String)], commands: Set<String>) -> [String] {
        let names = commands.sorted { $0.count > $1.count }.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        let pattern = try! Regex(#"(^|[^A-Za-z0-9_./-])vs (\#(names))([^A-Za-z0-9-]|$)|`vs`"#)
        return pieces.filter { $0.piece.contains(pattern) }.map { "\($0.file): \($0.piece.prefix(120))" }
    }

    static func commandNames() throws -> Set<String> {
        Set(try DocLinksLintTests.dispatchedCommands().keys).union(["help"])
    }

    @Test func everyPrintedCommandIsNamedVibeswitcher() throws {
        let commands = try Self.commandNames()
        #expect(commands.count > 40)
        let pieces = try Self.printedPieces(swiftFolders: ["Sources/vibeswitcher-cli", "Sources/VibeNode", "Sources/VibeCore/V2", "Sources/VibeHost/V2"],
                                            shellFiles: Self.installers)
        #expect(pieces.count > 2000, "the sources' strings weren't read: \(pieces.count)")
        let found = Self.vsCommands(pieces, commands: commands)
        #expect(found == [], Comment(rawValue: "printed as `vs …`, a name nothing installs (write `vibeswitcher …`):\n" + found.joined(separator: "\n")))
    }

    /// The check itself: a string's `vs switch` and a bare `` `vs` `` are named; a comment's, `vs-node`, `vs-heavy` and
    /// a word ending in "vs" aren't.
    @Test func theNameCheckFindsAPrintedVs() {
        let swift = #"""
            // `vs switch COMMIT` in a comment
            Say.out("run `vs switch \(commit)` again")
            Say.out("the node's tools: vs-node, vs-heavy; devs status")
            let alias = "make `vs` an alias"
            """#
        let shell = "# `vs config accept` in a comment\nprintf 'the seal holds until `vs config accept`\\n'\nprintf 'vs-show: ok\\n'\n"
        let pieces = DocLinksLintTests.literalSegments(swift: swift).map { (file: "a.swift", piece: $0) }
            + DocLinksLintTests.literalSegments(shell: shell).map { (file: "b.sh", piece: $0) }
        let found = Self.vsCommands(pieces, commands: ["switch", "config", "status"])
        #expect(found.count == 3, "\(found)")
        #expect(found.contains { $0.hasPrefix("a.swift: run `vs switch") } && found.contains { $0.hasPrefix("b.sh: the seal holds") })
        #expect(found.contains { $0.contains("make `vs` an alias") })
    }

    // MARK: The usage and the parsers

    /// The usage text of `main.swift` (its `let usage = """ … """`).
    static func mainUsage() throws -> String {
        let main = try DocLinksLintTests.repoText("\(DocLinksLintTests.cliFolder)/main.swift")
        guard let start = main.range(of: "let usage = \"\"\""), let end = main.range(of: "\n    \"\"\"", range: start.upperBound..<main.endIndex) else { return "" }
        return String(main[start.upperBound..<end.lowerBound])
    }

    /// The commands `main.swift` dispatches that its comments keep out of the usage ("Not in the usage text").
    static func hiddenCommands() throws -> Set<String> {
        let main = try DocLinksLintTests.repoText("\(DocLinksLintTests.cliFolder)/main.swift")
        return Set(main.matches(of: try! Regex(#"case \"([a-z-]+)\":\s*//[^\n]*Not in the usage text"#)).compactMap { $0.output[1].substring.map(String.init) })
    }

    /// A type's body in `text`: from its `enum`/`struct` line at a line's start to the first `}` at a line's start.
    static func body(of type: String, in text: String) -> String? {
        guard let start = text.firstMatch(of: try! Regex("(?m)^(public )?(enum|struct) \(type)\\b")) else { return nil }
        let rest = text[start.range.lowerBound...]
        guard let end = rest.firstMatch(of: try! Regex("(?m)^\\}")) else { return String(rest) }
        return String(rest[..<end.range.upperBound])
    }

    /// The parsers a command's type hands its words to (outside its own body).
    static let parsers: [String: [String]] = ["start": ["StartArguments"], "errand": ["ErrandAnswerInput"], "update": ["MacUpdate"]]

    /// Literals in a parser's body that aren't the user's flags: `systemctl --user`, the command line's own call; and,
    /// by command, the root helper's `--from`, which `nodes pin` puts in the line it builds (`base show --from` is the
    /// user's), and the Mac update's `--check-only`, which it gives the installer.
    static let notFlags: Set<String> = ["--user"]
    static let notFlagsOf: [String: Set<String>] = ["nodes": ["--from"], "update": ["--check-only"]]

    /// The flags each dispatched command's parser takes: the `"--flag"` literals in its type's body and its parsers'
    /// (the test-only `--test-…` left out: no user types them).
    static func parserFlags() throws -> [String: Set<String>] {
        let commands = try DocLinksLintTests.dispatchedCommands()
        let sources = try swiftFiles(DocLinksLintTests.cliFolder) + swiftFiles("Sources/VibeNode") + swiftFiles("Sources/VibeCore")
        var flags: [String: Set<String>] = [:]
        for (name, type) in commands {
            var found = Set<String>()
            for wanted in [type] + (parsers[name] ?? []) {
                guard let text = sources.lazy.compactMap({ body(of: wanted, in: $0.1) }).first else { continue }
                found.formUnion(text.matches(of: try! Regex(#""(--[a-z][a-z-]*)""#)).compactMap { $0.output[1].substring.map(String.init) })
            }
            flags[name] = found.filter { !$0.hasPrefix("--test-") && !notFlags.contains($0) && !(notFlagsOf[name] ?? []).contains($0) }
        }
        return flags
    }

    /// What's wrong with `usage` for `flags` (each command's), one line each: a command it doesn't name, a flag a
    /// command's parser takes that its lines don't spell, a flag a line spells that none of its commands takes.
    static func usageProblems(usage: String, flags: [String: Set<String>], hidden: Set<String>) -> [String] {
        // A line that goes on from the one above (it starts with `[`) is that line's.
        var lines: [String] = []
        for raw in usage.components(separatedBy: "\n") {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("["), !lines.isEmpty { lines[lines.count - 1] += " " + trimmed } else { lines.append(raw) }
        }
        func names(_ line: String) -> Set<String> {
            Set(flags.keys.filter { line.contains(try! Regex(#"(vibeswitcher |\| )\#(NSRegularExpression.escapedPattern(for: $0))( |$)"#)) })
        }
        func spelled(_ line: String) -> Set<String> {
            Set(line.matches(of: try! Regex(#"--[a-z][a-z-]*"#)).map { String($0.output[0].substring ?? "") })
        }
        var problems: [String] = []
        for (name, taken) in flags.sorted(by: { $0.key < $1.key }) where !hidden.contains(name) {
            let own = lines.filter { names($0).contains(name) }
            if own.isEmpty { problems.append("\(name): the usage has no line for it"); continue }
            let missing = taken.subtracting(own.reduce(into: Set<String>()) { $0.formUnion(spelled($1)) })
            if !missing.isEmpty { problems.append("\(name): its parser takes \(missing.sorted().joined(separator: ", ")), which the usage doesn't list") }
        }
        for line in lines {
            let named = names(line)
            guard !named.isEmpty else { continue }
            let taken = named.reduce(into: Set<String>()) { $0.formUnion(flags[$1] ?? []) }
            let stray = spelled(line).subtracting(taken).subtracting(["--long"])
            if !stray.isEmpty { problems.append("the usage line `\(line.trimmingCharacters(in: .whitespaces).prefix(80))` spells \(stray.sorted().joined(separator: ", ")), which none of its commands' parsers takes") }
        }
        return problems
    }

    @Test func theUsageListsEveryFlagTheParsersTake() throws {
        let usage = try Self.mainUsage()
        #expect(usage.contains("vibeswitcher status"), "main.swift's usage wasn't read")
        let flags = try Self.parserFlags()
        #expect(flags["web"]?.contains("--tailnet") == true && flags["start"]?.contains("--at-login") == true, "the parsers weren't read: \(flags)")
        let problems = Self.usageProblems(usage: usage, flags: flags, hidden: try Self.hiddenCommands())
        #expect(problems == [], Comment(rawValue: "main.swift's usage and the parsers disagree:\n" + problems.joined(separator: "\n")))
    }

    /// The check itself: a flag left out, a command left out, and a flag no parser takes are each named.
    @Test func theUsageCheckNamesWhatIsMissing() {
        let flags: [String: Set<String>] = ["web": ["--tailnet", "--passkey"], "lead": ["--goal"], "stop": []]
        let usage = "usage: vibeswitcher web [--tailnet]\n       vibeswitcher lead FOLDER [--goal TEXT | --resume]"
        let problems = Self.usageProblems(usage: usage, flags: flags, hidden: [])
        #expect(problems.contains("web: its parser takes --passkey, which the usage doesn't list"), "\(problems)")
        #expect(problems.contains("stop: the usage has no line for it"), "\(problems)")
        #expect(problems.contains { $0.contains("--resume") }, "\(problems)")
        #expect(Self.usageProblems(usage: usage + "\n       vibeswitcher stop", flags: ["web": ["--tailnet"], "lead": ["--goal", "--resume"], "stop": []], hidden: []) == [])
    }

    // MARK: No machine's name

    /// One machine's name, assembled so this file doesn't hold it.
    static let machineName = "home" + "base"

    /// The sources whose lines the command line prints about the hub, beside its own folder (the root helpers' own
    /// words, `MacTrustHelper` and scripts/endpoint/vibeswitcher-trust, are theirs: pinned tools, not the command line's).
    static let hubWords = ["Sources/VibeCore/V2/Nodes/EndpointSetup.swift", "Sources/VibeNode/Endpoint/NodePinFlow.swift"]

    @Test func noPrintedStringNamesTheHubByAMachinesName() throws {
        var pieces = try Self.printedPieces(swiftFolders: [DocLinksLintTests.cliFolder], shellFiles: Self.installers)
        for path in Self.hubWords {
            pieces += DocLinksLintTests.literalSegments(swift: try DocLinksLintTests.repoText(path)).map { (path, $0) }
        }
        let found = pieces.filter { $0.piece.lowercased().contains(Self.machineName) }.map { "\($0.file): \($0.piece.prefix(120))" }
        #expect(found == [], Comment(rawValue: "printed with one machine's name (say \"the hub\", or the name the node's record holds):\n" + found.joined(separator: "\n")))
    }
}
