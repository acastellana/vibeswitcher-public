import Foundation
import Testing

/// No test resets the test process's own home. On 2026-11-28 a test called the Mac's checked node start
/// (`HostImages.startAsNode`) in the test process with the checked node switched on: it made that process's environment
/// the account's, and the rest of the run wrote into the user's real ~/.vibeswitcher/v2/node. The home tripwire
/// (HomeTripwire.swift) stops such a run within milliseconds; this lint keeps the call from being written. In a test
/// file, each of these is a finding wherever it stands:
/// - `startAsNode(…)` without `checked: false` (off, it is refused before anything is read or changed; with the
///   compiled value or `checked: true`, a command line that parses is a checked start);
/// - `NodeReset.processState(…)`, the reset itself (umask, folder, core limit, every inherited descriptor closed);
/// - `ServerStart.run(…)`, the server's start, which sets the three homes for `--node` and never returns;
/// - `CheckedSessions.takeTestShape(…)`, the other caller of the checked environment and the reset;
/// - `setenv`, `unsetenv` or `putenv` of HOME, CFFIXED_USER_HOME or VIBESWITCHER_HOME, or of a name the lint can't
///   read (anything but a plain string literal).
/// What is right today is in `allowed`, each with its reason: a helper that runs only in a child of the test (the test
/// binary started again, served as it loads and gone before any test), or a call refused before anything is changed.
/// A new one is added there with its reason, or the call takes `checked: false`, or moves into a child.
struct TestProcessHomeLintTests {
    private let scratch = Scratch()

    static let repo = KeychainLintTests.repo
    static let homes = ["HOME", "CFFIXED_USER_HOME", "VIBESWITCHER_HOME"]

    /// Today's findings that are right, as "PATH: CALL" (the call as written, its spaces single), each with why.
    static let allowed: [String: String] = [
        // NodeEnvironmentHelper.serveIfAsked: runs only in a child (it returns at once unless
        // VIBE_NODE_ENVIRONMENT_TEST_HELPER is set, which only `NodeEnvironmentHelper.run` sets, for the child it
        // starts with VIBESWITCHER_TEST_TRIPWIRE=off), writes its environment to its stdout and `_exit`s.
        "Tests/VibeHostTests/HostHardeningTests.swift: unsetenv(variable)":
            "child only (NodeEnvironmentHelper): the helper's own variable, not a home",
        #"Tests/VibeHostTests/HostHardeningTests.swift: startAsNode(arguments: ["host", "--node", "--node-root", root, "--server", root + "/bin/vibeswitcher-server"])"#:
            "child only (NodeEnvironmentHelper): the one place a start that parses runs whole, in a process that then exits",
        // HostHardeningTests.theNodesRootIsNeverFromTheEnvironment, in the test process: none parses into a checked start.
        #"Tests/VibeHostTests/HostHardeningTests.swift: startAsNode(arguments: ["host"])"#:
            "no --node: nil at the first guard, before the switch is read",
        #"Tests/VibeHostTests/HostHardeningTests.swift: startAsNode(arguments: ["host", "--node"], checked: true)"#:
            "no --node-root: the parser refuses it, the arm's first statement, before the environment is touched",
        #"Tests/VibeHostTests/HostHardeningTests.swift: startAsNode(arguments: ["host", "--node"])"#:
            "Linux only (inside `if !Platform.CodeIdentity.isAvailable`), where the switch isn't read; refused for --node-root",
        #"Tests/VibeHostTests/HostHardeningTests.swift: startAsNode(arguments: ["host", "--node", "--node-root", "/nonexistent/build"])"#:
            "Linux only (the same block); refused for --server",
        #"Tests/VibeHostTests/HostHardeningTests.swift: startAsNode(arguments: ["host", "--node", "--node-root", dir + "/node", "--server", dir + "/vibeswitcher-server"])"#:
            "Linux only (the same block); refused as not the node's own server, HOME checked unchanged after",
        // CheckedProofOffTests.withNoCheckedStartNothingChangesForm: `bare` is the host and --node alone.
        "Tests/VibeHostTests/CheckedProofOffTests.swift: startAsNode(arguments: bare, checked: true)":
            "--node alone: the parser refuses it for --node-root before the environment or a descriptor is touched",
        "Tests/VibeHostTests/CheckedProofOffTests.swift: startAsNode(arguments: bare)":
            "--node alone with the compiled value: off, refused; on, the parser's refusal as above",
        // NodeResetHelper.runIfAsked: runs only in a child given VIBE_NODE_RESET_TEST_HELPER, and `_exit`s.
        "Tests/VibeHostTests/MacCheckedLastTests.swift: NodeReset.processState(keeping: [])":
            "child only (NodeResetHelper): the reset is what the child is for, and it changes no home",
        // MacCheckedSessionsRoundTests.theTestShapeIsRefusedForTheUsersHostAndTheNode, in the test process.
        "Tests/VibeHostTests/MacCheckedSessionsRoundTests.swift: CheckedSessions.takeTestShape(arguments: arguments, isMacNode: node, lock: lock, usersLock: users)":
            "only argument sets a guard refuses above the reset (with --node, no lock, the user's lock, a relative home, no home)",
        // TripwireDemo: runs only with VIBESWITCHER_TRIPWIRE_DEMO_HOME set, in a child of TripwireRunTests (or a whole
        // run by hand), to a scratch folder standing in for the account's home: the breach the tripwire is shown stopping.
        #"Tests/VibeCoreTests/HomeTripwire.swift: setenv("HOME", stand, 1)"#:
            "child only (TripwireDemo, behind VIBESWITCHER_TRIPWIRE_DEMO_HOME): the tripwire's own demonstration, on a stand-in",
    ]

    // MARK: Reading a file

    /// `text` with every comment and the inside of every string literal blanked (newlines kept, so places agree with
    /// `text`'s): a call named in a comment or a string isn't a call. The code inside a string's `\( … )` stays.
    static func code(of text: String) -> [Character] {
        let characters = Array(text)
        var out = characters
        var index = 0
        func isNewline(_ character: Character) -> Bool { character == "\n" || character == "\r\n" || character == "\r" }
        func blank(_ place: Int) { if place < out.count, !isNewline(out[place]) { out[place] = " " } }
        func at(_ place: Int, _ expected: String) -> Bool {
            let wanted = Array(expected)
            return place + wanted.count <= characters.count && Array(characters[place..<place + wanted.count]) == wanted
        }
        func hashes(from place: Int) -> Int {
            var count = 0
            while place + count < characters.count, characters[place + count] == "#" { count += 1 }
            return count
        }
        func string() {
            let marks = hashes(from: index)
            index += marks
            let quote = at(index, "\"\"\"") ? "\"\"\"" : "\""
            index += quote.count
            let closing = quote + String(repeating: "#", count: marks)
            while index < characters.count {
                if at(index, closing) { index += closing.count; return }
                if characters[index] == "\\", hashes(from: index + 1) == marks || (marks == 0) {
                    let after = index + 1 + marks
                    if hashes(from: index + 1) >= marks, after < characters.count, characters[after] == "(" {
                        for place in index...after { blank(place) }
                        index = after + 1
                        scan(untilClosingParenthesis: true)
                        blank(index)
                        index += 1
                        continue
                    }
                    if hashes(from: index + 1) >= marks {
                        for place in index...min(after, characters.count - 1) { blank(place) }
                        index = after + 1
                        continue
                    }
                }
                if quote.count == 1, isNewline(characters[index]) { return }
                blank(index)
                index += 1
            }
        }
        func scan(untilClosingParenthesis: Bool) {
            var depth = 0
            while index < characters.count {
                let character = characters[index]
                if at(index, "//") {
                    while index < characters.count, !isNewline(characters[index]) { blank(index); index += 1 }
                    continue
                }
                if at(index, "/*") {
                    var nested = 0
                    while index < characters.count {
                        if at(index, "/*") { nested += 1; blank(index); blank(index + 1); index += 2; continue }
                        if at(index, "*/") { nested -= 1; blank(index); blank(index + 1); index += 2; if nested == 0 { break }; continue }
                        blank(index)
                        index += 1
                    }
                    continue
                }
                if character == "\"" || (character == "#" && index + hashes(from: index) < characters.count && characters[index + hashes(from: index)] == "\"") {
                    string()
                    continue
                }
                if untilClosingParenthesis {
                    if character == "(" { depth += 1 } else if character == ")" {
                        if depth == 0 { return }
                        depth -= 1
                    }
                }
                index += 1
            }
        }
        scan(untilClosingParenthesis: false)
        return out
    }

    /// The calls a test may not make in the test process: what names each in code.
    /// `\b` as a letter beside what isn't one: Swift's own default takes `HostImages.startAsNode` for one word.
    static let calls: [(rule: String, pattern: Regex<AnyRegexOutput>)] = [
        ("startAsNode", #"\b(startAsNode)\("#),
        ("processState", #"\b(NodeReset\.processState)\("#),
        ("ServerStart.run", #"\b(ServerStart\.run)\("#),
        ("takeTestShape", #"\b((?:CheckedSessions\.)?takeTestShape)\("#),
        ("setenv", #"\b(setenv|unsetenv|putenv)\("#),
    ].map { ($0.0, try! Regex($0.1).wordBoundaryKind(.simple)) }
    /// What a file holds when it may have one (read before the file is taken apart).
    static let words = ["startAsNode(", "processState(", "ServerStart.run(", "takeTestShape(", "setenv(", "putenv("]

    struct Finding: Hashable {
        var rule: String
        /// "CALLEE(ARGUMENTS)", as written, its runs of spaces and line ends single.
        var call: String
    }

    /// A plain string literal naming a variable ("NAME", or putenv's "NAME=value"), nothing joined to it or put into it.
    static let plainName = try! Regex(#""([A-Za-z_][A-Za-z0-9_]*)(=[^"\\]*)?""#)
    static let checkedOff = try! Regex(#"\bchecked:\s*false\b"#).wordBoundaryKind(.simple)

    /// Whether a `setenv`, `unsetenv` or `putenv` whose first argument is written `argument` may change a home: a
    /// plain string literal naming another variable can't; one naming a home, or anything the lint can't read, may.
    static func mayChangeAHome(firstArgument argument: String) -> Bool {
        guard let match = argument.wholeMatch(of: plainName), let name = match.output[1].substring else { return true }
        return homes.contains(String(name))
    }

    /// The findings in one file's `text`.
    static func findings(in text: String) -> [Finding] {
        guard words.contains(where: text.contains) else { return [] }
        let original = Array(text)
        let code = code(of: text)
        let masked = String(code)
        var found: [Finding] = []
        for (rule, pattern) in calls {
            for match in masked.matches(of: pattern) {
                let start = masked.distance(from: masked.startIndex, to: match.range.lowerBound)
                let open = masked.distance(from: masked.startIndex, to: match.range.upperBound) - 1
                // A declaration isn't a call.
                if String(code[max(0, start - 5)..<start]).hasSuffix("func ") { continue }
                // To the parenthesis that closes it; the first argument ends at the first comma outside any bracket.
                var depth = 0
                var close = open
                var firstEnd: Int?
                for place in open..<code.count {
                    let character = code[place]
                    if "([{".contains(character) { depth += 1 } else if ")]}".contains(character) { depth -= 1 }
                    if depth == 1, character == ",", firstEnd == nil { firstEnd = place }
                    if depth == 0 { close = place; break }
                }
                guard close > open else { continue }
                guard let callee = match.output[1].substring.map(String.init) else { continue }
                let arguments = String(original[(open + 1)..<close])
                let shape = String(code[(open + 1)..<close])
                switch rule {
                case "startAsNode":
                    if shape.contains(checkedOff) { continue }
                case "setenv":
                    let first = String(original[(open + 1)..<(firstEnd ?? close)]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !mayChangeAHome(firstArgument: first) { continue }
                default:
                    break
                }
                let written = arguments.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                found.append(Finding(rule: rule, call: "\(callee)(\(written))"))
            }
        }
        return found
    }

    /// Every finding in the test files of the repository, or of `root` (a test's tree), as "PATH: CALL" with its rule.
    static func findings(root: URL = repo) -> [(key: String, rule: String)] {
        let top = root.appendingPathComponent("Tests")
        let files = (FileManager.default.enumerator(atPath: top.path)?.compactMap { $0 as? String } ?? []).filter { $0.hasSuffix(".swift") }.sorted()
        return files.flatMap { file -> [(key: String, rule: String)] in
            let text = (try? String(contentsOf: top.appendingPathComponent(file), encoding: .utf8)) ?? ""
            return findings(in: text).map { ("Tests/\(file): \($0.call)", $0.rule) }
        }
    }

    // MARK: The repository

    @Test func noTestResetsTheTestProcesssHome() {
        let found = Self.findings()
        let unexpected = found.filter { Self.allowed[$0.key] == nil }.map { "[\($0.rule)] \($0.key)" }
        #expect(unexpected == [], """
            a test file calls what resets a process's home (or may): in the test process it would put the rest of the run on \
            the account's real files (2026-11-28). Pass `checked: false`, or move the call into a child of the test (the \
            test binary started again, as NodeEnvironmentHelper is); if it is right as it stands, add it to `allowed` with why.
            """)
        // The allowed ones are still there, as written (an edit to one is looked at again; a removed one leaves no excuse).
        #expect(Set(Self.allowed.keys).subtracting(found.map(\.key)).sorted() == [])
        for (key, why) in Self.allowed { #expect(why.count > 20, "\(key) is allowed without a reason") }
        // The files are read: each allowed file was found under Tests/.
        #expect(Set(found.map(\.rule)) == ["startAsNode", "processState", "takeTestShape", "setenv"])
    }

    // MARK: Each rule, on a planted violation

    /// The findings in a sample tree whose one test file is `body`.
    func planted(_ body: String, name: String = "PlantedTests") throws -> [String] {
        let tree = scratch.url("planted-" + UUID().uuidString.prefix(8))
        let file = tree.appendingPathComponent("Tests/SomeTests/\(name).swift")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try body.write(to: file, atomically: true, encoding: .utf8)
        return Self.findings(root: tree).map { "[\($0.rule)] \($0.key)" }
    }

    /// The incident's own line: the compiled value with a command line that parses.
    @Test func aCheckedStartInATestIsFound() throws {
        let incident = """
            struct PlantedTests {
                @Test func theNodesRootIsNeverFromTheEnvironment() {
                    #expect(HostImages.startAsNode(arguments: ["host", "--node", "--node-root", "/nonexistent/build", "--server", "/nonexistent/build/bin/vibeswitcher-server"])
                        == HostImages.macNodeRefusal)
                }
            }
            """
        #expect(try planted(incident) == [#"[startAsNode] Tests/SomeTests/PlantedTests.swift: startAsNode(arguments: ["host", "--node", "--node-root", "/nonexistent/build", "--server", "/nonexistent/build/bin/vibeswitcher-server"])"#])
        // On, over two lines; and a `checked:` that isn't the literal false.
        #expect(try planted("let refused = HostImages.startAsNode(arguments: line,\n                                      checked: true)\n")
            == ["[startAsNode] Tests/SomeTests/PlantedTests.swift: startAsNode(arguments: line, checked: true)"])
        #expect(try planted("_ = HostImages.startAsNode(arguments: line, checked: HostImages.isCheckedMacNode)\n")
            == ["[startAsNode] Tests/SomeTests/PlantedTests.swift: startAsNode(arguments: line, checked: HostImages.isCheckedMacNode)"])
        // "checked: false" in a string of its arguments isn't the argument.
        #expect(try planted(#"_ = HostImages.startAsNode(arguments: ["host", "--node", "checked: false"])"# + "\n").count == 1)
        // Off is refused before anything is read or changed: no finding, on one line or two.
        #expect(try planted("""
            #expect(HostImages.startAsNode(arguments: ["host", "--node"], checked: false) == HostImages.macNodeRefusal)
            #expect(HostImages.startAsNode(arguments: ["host", "--node", "--node-root", "/nonexistent/build"],
                                           checked: false) == HostImages.macNodeRefusal)
            """) == [])
    }

    @Test func theResetItselfInATestIsFound() throws {
        #expect(try planted("let why = Platform.NodeReset.processState(keeping: [3, 4])\n")
            == ["[processState] Tests/SomeTests/PlantedTests.swift: NodeReset.processState(keeping: [3, 4])"])
    }

    @Test func theServersStartInATestIsFound() throws {
        #expect(try planted("func start() -> Never { ServerStart.run(arguments) }\n")
            == ["[ServerStart.run] Tests/SomeTests/PlantedTests.swift: ServerStart.run(arguments)"])
    }

    @Test func theTestShapesResetInATestIsFound() throws {
        #expect(try planted("_ = CheckedSessions.takeTestShape(arguments: [flag, home], isMacNode: false, lock: lock, usersLock: users)\n")
            == ["[takeTestShape] Tests/SomeTests/PlantedTests.swift: CheckedSessions.takeTestShape(arguments: [flag, home], isMacNode: false, lock: lock, usersLock: users)"])
    }

    @Test(arguments: ["HOME", "CFFIXED_USER_HOME", "VIBESWITCHER_HOME"])
    func aHomeSetOrUnsetInATestIsFound(name: String) throws {
        #expect(try planted("setenv(\"\(name)\", scratch.path, 1)\n") == ["[setenv] Tests/SomeTests/PlantedTests.swift: setenv(\"\(name)\", scratch.path, 1)"])
        #expect(try planted("defer { unsetenv(\"\(name)\") }\n") == ["[setenv] Tests/SomeTests/PlantedTests.swift: unsetenv(\"\(name)\")"])
        #expect(try planted("putenv(strdup(\"\(name)=/elsewhere\"))\n") == ["[setenv] Tests/SomeTests/PlantedTests.swift: putenv(strdup(\"\(name)=/elsewhere\"))"])
        #expect(try planted("putenv(\"\(name)=/elsewhere\")\n").count == 1)
    }

    /// A name the lint can't read may be a home; a plain literal naming another variable isn't one.
    @Test func aNameTheLintCantReadIsFoundAndAnotherVariableIsnt() throws {
        #expect(try planted("for name in names { setenv(name, value, 1) }\n") == ["[setenv] Tests/SomeTests/PlantedTests.swift: setenv(name, value, 1)"])
        #expect(try planted(#"unsetenv("VIBESWITCHER_" + "HOME")"# + "\n").count == 1)
        #expect(try planted(#"setenv("\(prefix)HOME", value, 1)"# + "\n").count == 1)
        #expect(try planted("""
            setenv("TZ", "UTC", 1)
            unsetenv("VIBE_NODE_ENVIRONMENT_TEST_HELPER")
            setenv("HOMEBREW_PREFIX", "/opt", 1)
            putenv("TERM=dumb")
            """) == [])
        #expect(Self.mayChangeAHome(firstArgument: #""HOME""#) && Self.mayChangeAHome(firstArgument: "variable"))
        #expect(!Self.mayChangeAHome(firstArgument: #""PATH""#) && Self.mayChangeAHome(firstArgument: #""HOME=/x""#))
    }

    /// A call that is only named (a comment, a string, a multi-line or raw string, a declaration) isn't one; one inside
    /// a string's interpolation is.
    @Test func onlyCodeIsRead() throws {
        let named = [
            "// HostImages.startAsNode(arguments: line) made this process's environment the account's.",
            "/* setenv(\"HOME\", home, 1) /* nested */ ServerStart.run(arguments) */",
            "let statement = \"ServerStart.run(arguments)\"",
            "let pattern = #\"setenv(\"HOME\", \\(x), 1)\"#",
            "let sample = \"\"\"",
            "    setenv(\"HOME\", stand, 1)",
            "    let why = Platform.NodeReset.processState(keeping: [])",
            "    \"\"\"",
            "func startAsNode(arguments: [String]) -> String? { nil }",
        ].joined(separator: "\n") + "\n"
        #expect(try planted(named) == [])
        #expect(try planted("let said = \"refused: \\(HostImages.startAsNode(arguments: line) ?? \"nothing\")\"\n")
            == ["[startAsNode] Tests/SomeTests/PlantedTests.swift: startAsNode(arguments: line)"])
        // After a string with a quote in its interpolation, and after a comment's apostrophe, code is still code.
        #expect(try planted("let key = \"\\(names[\"home\"] ?? \"\")\" // the test's own\nunsetenv(\"HOME\")\n")
            == ["[setenv] Tests/SomeTests/PlantedTests.swift: unsetenv(\"HOME\")"])
    }

    /// Every test file is read, whatever its target or folder.
    @Test func everyTestFolderIsRead() throws {
        let tree = scratch.url("planted-folders")
        for path in ["Tests/VibeHostTests/Deep/Helper.swift", "Tests/VibeNodeTests/OtherTests.swift"] {
            let file = tree.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "unsetenv(\"CFFIXED_USER_HOME\")\n".write(to: file, atomically: true, encoding: .utf8)
        }
        #expect(Self.findings(root: tree).map(\.key) == ["Tests/VibeHostTests/Deep/Helper.swift: unsetenv(\"CFFIXED_USER_HOME\")",
                                                          "Tests/VibeNodeTests/OtherTests.swift: unsetenv(\"CFFIXED_USER_HOME\")"])
    }
}
