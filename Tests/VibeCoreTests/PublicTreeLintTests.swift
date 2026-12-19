import Foundation
import Testing
@testable import VibeCore

/// The public repository's tree holds none of the facts `scripts/public-tree.table` lists: the lead's records, the
/// runbooks of one machine, an account or machine name, an address that could be a real tailnet's, the user's other
/// projects, an email address that names a mailbox (2026-12-03: the repository was public with all of them in it, and
/// its new roots are the tool's output). Until the cutover this repository is the private one: the check reads it as
/// the tool would write it (scrubbed in memory), so a fact the table can't replace, or a new binary holding one, fails
/// now. In a public tree (`.public-tree`, which the tool writes, is there) it reads every file as it is. The facts in
/// these tests are made up and assembled at run time, so this file passes its own check and PrivateNamesLint's.
struct PublicTreeLintTests {
    static let repo = SecretShapeLintTests.repo
    static let tableFile = repo.appendingPathComponent("scripts/public-tree.table")
    static let isPublic = FileManager.default.fileExists(atPath: repo.appendingPathComponent(PublicTree.marker).path)
    let temp = Scratch()

    static func table() throws -> PublicTree.Table { try PublicTree.Table(contentsOf: tableFile) }

    static func read(_ root: URL, _ path: String) -> (text: String, utf8: Bool) {
        PublicTree.text(of: FileManager.default.contents(atPath: root.appendingPathComponent(path).path) ?? Data())
    }

    /// Each listed fact in the files git has or would add under `root`, "path:line (kind)"; line 0 is the file itself.
    static func lint(_ root: URL, table: PublicTree.Table) throws -> [String] {
        try SecretShapeLintTests.files(under: root).filter { $0 != PublicTree.marker }.flatMap { path -> [PublicTree.Finding] in
            if table.drops(path) || table.keeps(path) { return table.findings(in: "", path: path) }
            return table.findings(in: read(root, path).text, path: path)
        }.map(\.description)
    }

    /// The same files as the tool would write them: what's left once each is scrubbed (a flag, a fact in a binary).
    static func lintScrubbed(_ root: URL, table: PublicTree.Table) throws -> [String] {
        try SecretShapeLintTests.files(under: root).flatMap { path -> [PublicTree.Finding] in
            if table.drops(path) || table.keeps(path) { return [] }
            let (text, utf8) = read(root, path)
            let renamed = table.scrubbed(path: path)
            return table.findings(in: utf8 ? table.scrubbed(text, path: path) : text, path: renamed)
        }.map(\.description)
    }

    @Test func theRepositoryOnceScrubbedHoldsNoListedFact() throws {
        let table = try Self.table()
        let files = try SecretShapeLintTests.files(under: Self.repo)
        #expect(files.contains("scripts/public-tree.table"))
        let found = try Self.lintScrubbed(Self.repo, table: table)
        #expect(found == [], """
            the public tree would still hold these: a flag the table never replaces (an email address naming a mailbox: \
            use an example domain), or a fact in a file that isn't text (drop it in scripts/public-tree.table):
            \(found.joined(separator: "\n"))
            """)
    }

    /// The files git tracks under `root` (a worker's untracked notes, a REPORT it hasn't committed, aren't the tree's).
    static func tracked(under root: URL) throws -> [String] {
        let listed = Git.run(["ls-files", "-z"], in: root.path)
        guard listed.ok else { throw SecretShapeLintTests.ListingFailed(description: "git ls-files in \(root.path): \(listed.error)") }
        return listed.output.split(separator: "\0").map(String.init).filter { $0 != PublicTree.marker }.sorted()
    }

    @Test(.enabled(if: isPublic, "the private repository: theRepositoryOnceScrubbedHoldsNoListedFact reads it"))
    func aPublicTreeHoldsNoListedFact() throws {
        let table = try Self.table()
        let found = try Self.tracked(under: Self.repo).flatMap { path -> [PublicTree.Finding] in
            if table.drops(path) || table.keeps(path) { return table.findings(in: "", path: path) }
            return table.findings(in: Self.read(Self.repo, path).text, path: path)
        }.map(\.description)
        #expect(found == [], """
            the public repository holds these facts (scripts/public-tree.table lists them): replace each with its \
            neutral placeholder, or leave the file out:
            \(found.joined(separator: "\n"))
            """)
    }

    /// The table names a word by its salted hash, never in clear; it parses, and every call has a value.
    @Test func theTableHoldsHashesAndPatternsOnly() throws {
        let text = try String(contentsOf: Self.tableFile, encoding: .utf8)
        let table = try Self.table()
        #expect(table.rules.contains { $0.action == .word })
        #expect(Set(table.calls.keys) == ["license-holder", "employer-name", "wallet-docs", "server-ci-scripts", "explainer-video"])
        #expect(table.findings(in: text, path: "scripts/public-tree.table") == [])
        // Every word line's third field is 64 hex digits (Table refuses anything else).
        #expect(throws: PublicTree.TableError.self) { try PublicTree.Table(text: "-\tword\tname\tplainword\tuser\n") }
        #expect(throws: PublicTree.TableError.self) { try PublicTree.Table(text: "nocall=x\tdrop\tk\ta/\n") }
    }

    // MARK: Fixtures

    /// The real table with each word swapped for a made-up one of the same kind and placeholder: (table, the words).
    static func fixtureTable(calls: [String: String] = [:]) throws -> (PublicTree.Table, [String: String]) {
        var text = try String(contentsOf: tableFile, encoding: .utf8)
        for (name, value) in calls {
            text = text.replacing(try Regex("call\t\(name)\t[a-z-]+"), with: "call\t\(name)\t\(value)")
        }
        var words: [String: String] = [:]
        var lines: [String] = []
        for line in text.components(separatedBy: "\n") {
            var fields = line.components(separatedBy: "\t")
            if fields.count == 5, fields[1] == "word" {
                let made = "zq" + String(repeating: "x", count: words.count + 1) + "word"
                words[made] = fields[3]
                fields[3] = PublicTree.hash(made)
            }
            lines.append(fields.joined(separator: "\t"))
        }
        return (try PublicTree.Table(text: lines.joined(separator: "\n")), words)
    }

    /// A repository under `root` with one fact of each kind the table lists (`words`: the made-up words to use), in
    /// the forms a fact takes: capitalised, inside an identifier, in a path and a file name, in a binary.
    static func writeFixture(at root: URL, words: [String: String]) throws {
        func write(_ path: String, _ text: String) throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        #expect(Git.run(["init", "-q"], in: root.path).ok)
        // Dropped: the lead's records, a report, a machine's runbook, a screenshot, a capture, the video.
        for path in ["docs/lead/progress.md", "docs/lead-v2/decisions.md", "REPORT-x.md", "RUNBOOK-x.md", "SETUP-x.md",
                     "docs/process/v2-server-runbook.md", "docs/eval/ux/shot.png", "docs/eval/runtime-data/a.txt",
                     "WebApp/shots/a.png", "docs/video/x/voice.mp3"] {
            try write(path, "a record\n")
        }
        // Each word in a sentence, capitalised in an identifier, upper case, and one split by a hyphen.
        let list = words.keys.sorted()
        var notes = "# Notes\n\n"
        for word in list {
            let capital = word.prefix(1).uppercased() + word.dropFirst()
            notes += "- \(word) met \(capital)Tests and \(word.uppercased())_2 at \(word.prefix(4))-\(word.dropFirst(4)).\n"
        }
        try write("docs/notes.md", notes)
        // The regex kinds, assembled so no literal here is one.
        let home = "/Us" + "ers/zed/dev/x", linux = "/ho" + "me/zed/x", mac = "Zeds-" + "MacBook-Pro.local"
        let address = "100." + "71.12.34", twin = "100." + "71.12.35", six = "fd7a:115c:a1e0::" + "c0de:beef"
        try write("Tests/Fixture/PathTests.swift", """
            let home = "\(home)", other = "\\n\(linux)", host = "\(mac)"
            let ips = ["\(address)", "\(twin)", "\(six)", "100.100.100.100", "100.64.0.1"]
            // a comment

            """)
        try write("Sources/VibeCore/RecordLint.swift", "    public static let privateNames: [(String, String)] = " + "[(\"zq\", \"one\")]\n")
        try write("Tests/VibeCoreTests/PrivateNamesLintTests.swift", "#expect(files.contains(\"docs/" + "lead/progress.md\"))\n")
        // A word in a file's name and a folder's.
        try write("Tests/\(list[0])/\(list[0].capitalized)Fixture.txt", "fixture\n")
        // A doc linking to a record that leaves: the link becomes its words.
        try write("docs/guide.md", "See [the progress](lead/progress.md) and [notes](notes.md).\n")
        // An executable script and a link: the tool keeps both.
        try write("scripts/run.sh", "#!/bin/bash\necho \(list[1])\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("scripts/run.sh").path)
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("scripts/link.sh").path, withDestinationPath: "run.sh")
        try write("LICENSE", "Copyright (c) 2026 \(list[2].capitalized)\n")
    }

    /// The kinds the fixture must show: every rule's but a kept file's, a flag's and an encoded file's (the email fixture's own test).
    static func expectedKinds(_ table: PublicTree.Table) -> Set<String> {
        Set(table.rules.filter { $0.action != .keep && $0.action != .flag && $0.action != .encoded }.map(\.kind)).subtracting(["employer-name", "wallet-docs"])
    }

    /// Red first: a tree with one fact of each kind fails, each kind named; its scrub passes, keeps an executable's
    /// mode and a link, turns a link to a dropped record into words, and scrubbing it again changes nothing.
    @Test func aFactOfEachKindFailsAndTheScrubbedTreePasses() throws {
        let (table, words) = try Self.fixtureTable()
        let root = temp.url("tree")
        try Self.writeFixture(at: root, words: words)

        let before = try Self.lint(root, table: table)
        let kinds = Set(before.compactMap { $0.split(separator: "(").last.map { String($0.dropLast()) } })
        #expect(kinds.isSuperset(of: Self.expectedKinds(table)), "missing: \(Self.expectedKinds(table).subtracting(kinds).sorted())")
        #expect(before.contains("docs/lead/progress.md:0 (lead-records)"))
        #expect(!before.contains { $0.hasPrefix("LICENSE") }, "license-holder=keep: LICENSE is copied unread")

        #expect(try PublicTree.scrub(tree: root, table: table) == [])
        #expect(Git.run(["add", "-A"], in: root.path).ok)
        #expect(try Self.lint(root, table: table) == [])
        let manager = FileManager.default
        #expect(manager.fileExists(atPath: root.appendingPathComponent(PublicTree.marker).path))
        #expect(!manager.fileExists(atPath: root.appendingPathComponent("docs/lead").path))
        #expect(!manager.fileExists(atPath: root.appendingPathComponent("docs/video").path))
        #expect((try manager.attributesOfItem(atPath: root.appendingPathComponent("scripts/run.sh").path)[.posixPermissions] as? Int) == 0o755)
        #expect(try manager.destinationOfSymbolicLink(atPath: root.appendingPathComponent("scripts/link.sh").path) == "run.sh")
        #expect(Self.read(root, "docs/guide.md").text == "See the progress and [notes](notes.md).\n")
        let paths = try Self.read(root, "Tests/Fixture/PathTests.swift").text
        #expect(paths.contains("/Us" + "ers/user/dev/x") && paths.contains("\\n/ho" + "me/user/x") && paths.contains("My-MacBook-Pro.local"))
        // Two addresses stay two; MagicDNS and the placeholder range stay as they were.
        #expect(paths.contains("\"100.64.12.34\", \"100.64.12.35\", \"fd7a:115c:a1e0::a:beef\", \"100.100.100.100\", \"100.64.0.1\""))
        let notes = try Self.read(root, "docs/notes.md").text
        #expect(notes.contains("- user met UserTests and USER_2 at user."), "\(notes)")
        #expect(Self.read(root, "Sources/VibeCore/RecordLint.swift").text.contains("(\"example\", \"privateone\")"))
        #expect(manager.fileExists(atPath: root.appendingPathComponent("Tests/user/UserFixture.txt").path))

        // Idempotent: the public tree scrubbed again is the same tree.
        let first = PublicTree.files(under: root).map { "\($0)\n\(Self.read(root, $0).text)" }
        #expect(try PublicTree.scrub(tree: root, table: table) == [])
        #expect(PublicTree.files(under: root).map { "\($0)\n\(Self.read(root, $0).text)" } == first)
        // The public check reads what git tracks: an untracked report beside it isn't the tree's.
        try "# notes\n".write(to: root.appendingPathComponent("REPORT-notes.md"), atomically: true, encoding: .utf8)
        #expect(try Self.tracked(under: root).allSatisfy { !$0.hasPrefix("REPORT-") })
    }

    /// Each of the user's calls is one line: the alternative takes its files out or replaces its words.
    @Test func eachCallsAlternativeIsOneLine() throws {
        let (table, words) = try Self.fixtureTable(calls: ["license-holder": "login", "explainer-video": "keep", "wallet-docs": "remove",
                                                           "server-ci-scripts": "remove", "employer-name": "replace"])
        #expect(!table.drops("docs/video/x/voice.mp3") && table.drops("docs/protocol/wallet-request.md")
                && table.drops("scripts/ci/server/vsci-run.sh") && !table.keeps("LICENSE"))
        let employer = try #require(words.first { word in table.rules.contains { $0.kind == "employer-name" && $0.hash == PublicTree.hash(word.key) } }?.key)
        #expect(table.scrubbed("the \(employer.capitalized) chain") == "the Acme chain")
        #expect(table.scrubbed("Copyright (c) 2026 Someone Else", path: "LICENSE") == "Copyright (c) 2026 acastellana")
    }

    /// An email address on a real-looking domain is never replaced: the lint names it and the scrub reports it.
    @Test func anEmailAddressIsReportedNotReplaced() throws {
        let (table, _) = try Self.fixtureTable()
        let root = temp.url("mail")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("docs"), withIntermediateDirectories: true)
        #expect(Git.run(["init", "-q"], in: root.path).ok)
        let real = "someone" + "@" + "corp.dev"
        try "Write to \(real), \("noreply" + "@" + "anthropic.com") or a@b.example.com.\n"
            .write(to: root.appendingPathComponent("docs/contact.md"), atomically: true, encoding: .utf8)
        #expect(try Self.lint(root, table: table) == ["docs/contact.md:1 (email)"])
        #expect(try PublicTree.scrub(tree: root, table: table).map(\.description) == ["docs/contact.md:1 (email)"])
    }

    /// A fact in a file that isn't text can't be rewritten: the scrub reports it rather than copying it.
    @Test func aFactInABinaryIsReported() throws {
        let (table, words) = try Self.fixtureTable()
        let root = temp.url("binary")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("docs/images"), withIntermediateDirectories: true)
        let word = try #require(words.keys.sorted().first)
        try (Data([0x89, 0x50, 0x4E, 0x47, 0xFF, 0xFE]) + Data(" \(word) ".utf8) + Data([0xC0, 0x0A]))
            .write(to: root.appendingPathComponent("docs/images/shot.png"))
        #expect(try PublicTree.scrub(tree: root, table: table).map(\.description) == ["docs/images/shot.png:1 (account-name)"])
    }

    #if canImport(Darwin)  // the tool is compiled by swiftc alone, with CryptoKit (MacOnlyTests.txt)
    /// The tool end to end: a commit of a fixture repository becomes a new repository with one root commit by the
    /// noreply address, its tree free of every fact, its script still executable; the same commit gives the same tree.
    @Test func theToolWritesOneRootCommitByANoreplyAuthor() throws {
        let (table, words) = try Self.fixtureTable()
        let source = temp.url("source")
        try Self.writeFixture(at: source, words: words)
        let env = ["GIT_AUTHOR_NAME": "a", "GIT_AUTHOR_EMAIL": "a@example.com", "GIT_COMMITTER_NAME": "a", "GIT_COMMITTER_EMAIL": "a@example.com"]
        #expect(Git.run(["add", "-A"], in: source.path).ok)
        #expect(Git.run(["commit", "-q", "-m", "private"], in: source.path, env: env).ok)
        // The fixture table as a file (the made-up words' hashes in place of the real ones).
        var tableText = try String(contentsOf: Self.tableFile, encoding: .utf8)
        for (word, real) in words { tableText = tableText.replacingOccurrences(of: real, with: PublicTree.hash(word)) }
        let tableCopy = temp.url("table")
        try tableText.write(to: tableCopy, atomically: true, encoding: .utf8)
        #expect(try PublicTree.Table(contentsOf: tableCopy).rules.count == table.rules.count)

        let noreply = "1+someone" + "@" + "users.noreply.github.com"
        let author = "someone <\(noreply)>"
        func tool(_ out: URL) -> Git.Result {
            Shell.run(executable: "/bin/bash", args: [Self.repo.appendingPathComponent("scripts/public-tree.sh").path,
                                                      "--repo", source.path, "--table", tableCopy.path, "--author", author,
                                                      "HEAD", out.path],
                      in: source.path, timeout: 600)
        }
        let out = temp.url("public"), again = temp.url("again")
        let first = tool(out)
        #expect(first.ok, "\(first.output)\n\(first.error)")
        #expect(Git.run(["log", "--format=%ae %ce %P"], in: out.path).output
            .trimmingCharacters(in: .whitespacesAndNewlines) == "\(noreply) \(noreply)")
        #expect(try Self.lint(out, table: table) == [])
        #expect(Git.run(["ls-files", "-s", "scripts/run.sh", "scripts/link.sh"], in: out.path).output
            .split(separator: "\n").map { String($0.prefix(6)) } == ["120000", "100755"])
        #expect(tool(again).ok)
        #expect(Git.run(["rev-parse", "HEAD^{tree}"], in: out.path).output == Git.run(["rev-parse", "HEAD^{tree}"], in: again.path).output)
        // A work address is refused as the author.
        let refused = Shell.run(executable: "/bin/bash", args: [Self.repo.appendingPathComponent("scripts/public-tree.sh").path,
                                                                "--repo", source.path, "--author", "a <a@example.com>", "HEAD", temp.url("no").path],
                                in: source.path)
        #expect(refused.status == 2 && refused.error.contains("noreply"))
    }
    #endif

    /// Which words hold a listed word: whole pieces of letters or digits, joined across a case change or one
    /// separator; never a piece of a longer word.
    @Test func aWordIsWholePiecesNotPartOfALongerOne() throws {
        let word = "zqword"
        let table = PublicTree.Table(rules: [.init(action: .word, kind: "k", hash: PublicTree.hash(word), replacement: "user")])
        #expect(table.scrubbed("zqword ZQWORD Zqword zqwordTests TestsZqword zq-word zq_word zq.word zqword2") ==
                "user USER User userTests TestsUser user user user user2")
        #expect(table.scrubbed("azqword zqwords zq--word zq/word") == "azqword zqwords zq--word zq/word")
    }

    // MARK: Encoded forms

    static func hex(_ bytes: some Sequence<UInt8>) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

    /// Bytes as a test vector holds them: each field a big-endian UInt32 length and its bytes.
    static func fields(_ parts: [Data]) -> Data {
        parts.reduce(into: Data()) { out, part in
            withUnsafeBytes(of: UInt32(part.count).bigEndian) { out.append(contentsOf: $0) }
            out.append(part)
        }
    }

    /// Red first (2026-12-05: v2's public tree held the hub's name hex-encoded in a test vector, which the plain-text
    /// check can't see): a listed word written in hex (either case, from an odd offset, inside a vector's bytes) or in
    /// base64 (alone, padded or not, inside a longer blob at each offset, URL-safe) is found, named by its kind and
    /// form; the scrub leaves it as it is and reports it, so the tree isn't written.
    @Test func aWordWrittenInHexOrBase64IsFound() throws {
        let (table, words) = try Self.fixtureTable()
        let word = try #require(words.keys.sorted().first)
        let kind = try #require(table.rules.first { $0.action == .word && $0.hash == PublicTree.hash(word) }?.kind)
        let capital = word.prefix(1).uppercased() + word.dropFirst()
        // Bytes whose base64 holds "+" and "/", written URL-safe ("-", "_").
        let urlSafe = (Data([0xFB, 0xFF, 0xBF]) + Data(word.utf8) + Data([0xFE])).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        #expect(urlSafe.contains("-") && urlSafe.contains("_"))
        let vector = Self.fields([Data("a-label-v1".utf8), Data("https://\(word).tail0000.ts.net:1".utf8), Data((0..<32).map { UInt8($0) })])
        let cases: [(file: String, text: String, form: String)] = [
            ("lower.swift", "let v = \"\(Self.hex(word.utf8))\"\n", "hex"),
            ("upper.swift", "let v = 0x\(Self.hex(capital.utf8).uppercased())\n", "hex"),
            ("odd.swift", "let v = \"a\(Self.hex(word.utf8))\"\n", "hex"),
            ("vector.swift", "static let expected = \"\(Self.hex(vector))\"\n", "hex"),
            // A field shorter than 32 bytes: its length is no printable byte, so the word stands alone between fields.
            ("field.swift", "let v = \"\(Self.hex(Self.fields([Data(word.utf8), Data((0..<32).map { UInt8($0) })])))\"\n", "hex"),
            ("field.b64", "v: \(Self.fields([Data(word.utf8), Data([0, 1, 2])]).base64EncodedString())\n", "base64"),
            ("alone.json", "{\"v\": \"\(Data(word.utf8).base64EncodedString())\"}\n", "base64"),
            ("bare.txt", "v=\(Data(word.utf8).base64EncodedString().replacingOccurrences(of: "=", with: ""))\n", "base64"),
            ("url.txt", "v=\(urlSafe)\n", "base64"),
        ] + (0..<4).map { offset in
            // Inside a longer run at each of base64's four offsets.
            let blob = Data("{\"host\": \"\(capital)-mini.local\"}".utf8).base64EncodedString()
            return ("blob\(offset).txt", "data:application/json;base64,\("Zm9v".prefix(offset))\(blob)\n", "base64")
        }
        let root = temp.url("encoded")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        #expect(Git.run(["init", "-q"], in: root.path).ok)
        for test in cases { try test.text.write(to: root.appendingPathComponent(test.file), atomically: true, encoding: .utf8) }
        // Nothing plain: each file holds the word only encoded.
        for test in cases { #expect(PublicTree.words(in: test.text, table: table.words).isEmpty, "\(test.file)") }

        let expected = cases.map { "\($0.file):1 (\(kind) in \($0.form))" }.sorted()
        #expect(try Self.lint(root, table: table).sorted() == expected)
        #expect(try PublicTree.scrub(tree: root, table: table).map(\.description).sorted() == expected)
        for test in cases { #expect(Self.read(root, test.file).text == test.text, "the scrub never rewrites an encoded word") }
        #expect(Git.run(["add", "-A"], in: root.path).ok)
        #if canImport(Darwin)  // the tool is compiled by swiftc alone, with CryptoKit (MacOnlyTests.txt)
        // The tool's lint says the same, and exits 1.
        let tableCopy = temp.url("table")
        var tableText = try String(contentsOf: Self.tableFile, encoding: .utf8)
        for (made, real) in words { tableText = tableText.replacingOccurrences(of: real, with: PublicTree.hash(made)) }
        try tableText.write(to: tableCopy, atomically: true, encoding: .utf8)
        let lint = Shell.run(executable: "/bin/bash", args: [Self.repo.appendingPathComponent("scripts/public-tree.sh").path,
                                                             "--lint", root.path, "--table", tableCopy.path],
                             in: root.path, timeout: 600)
        #expect(lint.status == 1 && lint.output.split(separator: "\n").map(String.init).sorted() == expected, "\(lint.output)\n\(lint.error)")
        #endif
    }

    /// The shortest word a table can list (3 letters), alone in a length-prefixed field, in hex of either case and in
    /// base64; the same bytes with the word one letter short are no finding.
    @Test func aThreeLetterWordBetweenLengthFieldsIsFound() throws {
        let table = PublicTree.Table(rules: [.init(action: .word, kind: "k", hash: PublicTree.hash("zqw"), replacement: "x")])
        func vector(_ word: String) -> Data { Self.fields([Data("label".utf8), Data(word.utf8), Data((0..<32).map { UInt8($0) })]) }
        #expect(table.findings(in: "let v = \"\(Self.hex(vector("zqw")))\"\n", path: "a.swift").map(\.description) == ["a.swift:1 (k in hex)"])
        #expect(table.findings(in: "0x\(Self.hex(vector("Zqw")).uppercased())\n", path: "a.swift").map(\.description) == ["a.swift:1 (k in hex)"])
        #expect(table.findings(in: "\(vector("zqw").base64EncodedString())\n", path: "a.b64").map(\.description) == ["a.b64:1 (k in base64)"])
        #expect(table.findings(in: "\(Self.hex(vector("zq")))\n\(vector("zq").base64EncodedString())\n", path: "a.txt") == [])
    }

    /// A word whose neighbouring bytes are letters: a CBOR text string's header (0x61 to 0x77 is "a" to "w"), a
    /// length-prefixed field of 65 to 90 or 97 to 122 bytes that starts with the word, and bytes after it that read as
    /// lower-case letters. Decoded bytes have no word boundaries, so each is still found (audit F1, 2026-12-05: whole
    /// pieces only missed these).
    @Test func aWordGluedToLetterValuedBytesIsFound() throws {
        let word = "zqword"
        let table = PublicTree.Table(rules: [.init(action: .word, kind: "k", hash: PublicTree.hash(word), replacement: "x")])
        let tail = Data(".".utf8) + Data(repeating: UInt8(ascii: "x"), count: 58)
        let cases: [Data] = [
            Data([0xA1, 0x01, 0x60 + UInt8(word.count)]) + Data(word.utf8) + Data([0xFF]),  // CBOR {1: "zqword"}
            Self.fields([Data(word.utf8) + tail]),  // a 65-byte field: its length's last byte is "A"
            Self.fields([Data("Zq".utf8) + Data("WORD".utf8) + Data("abc".utf8)]),  // letters after it, either case
            Data([0x00, 0x7A]) + Data(word.utf8) + Data("s9".utf8) + Data([0x00]),
            Data([0xA1, 0x66]) + Data("zq-word".utf8) + Data("a".utf8) + Data([0xFF]),  // in binary, written in two pieces
            Data([0x66]) + Data(word.utf8),  // every byte printable: a header glued to the word is still one run
        ]
        for bytes in cases {
            #expect(table.findings(in: "let v = \"\(Self.hex(bytes))\"\n", path: "a.swift").map(\.description) == ["a.swift:1 (k in hex)"],
                    "\(Self.hex(bytes))")
            #expect(table.findings(in: "\(bytes.base64EncodedString())\n", path: "a.b64").map(\.description) == ["a.b64:1 (k in base64)"],
                    "\(bytes.base64EncodedString())")
        }
        // The word cut short, among letters, is still no finding; nor is encoded text (every byte printable) whose
        // words hold its letters only across a word's end and the next one's start (a web asset's licence, its code).
        let short = Data("azqworbzqwor".utf8)
        #expect(table.findings(in: "\(Self.hex(short))\n\(short.base64EncodedString())\n", path: "a.txt") == [])
        let prose = Data("the jazq word list, and fizz.qwordle\n".utf8)
        #expect(table.findings(in: "\(Self.hex(prose))\n\(prose.base64EncodedString())\n", path: "a.txt") == [])
        #expect(table.findings(in: "\(Self.hex(Data([0x00]) + prose))\n", path: "a.txt").map(\.description) == ["a.txt:1 (k in hex)"],
                "the same bytes in binary are read without boundaries")
    }

    /// A listed generated file of encoded embeds (the table's `encoded` row): its embed lines are not read as plain
    /// words, so letters of the encoding that hold a short word by chance are no finding; the word really in an
    /// embed's decoded bytes is. Every other line there, and every line of any other file, is read as plain text.
    @Test func aWordInsideAnEmbedLineByChanceIsNoFinding() throws {
        let word = "zqw"
        let generated = "Sources/Gen/Assets.generated.swift"
        let table = PublicTree.Table(rules: [
            .init(action: .word, kind: "k", hash: PublicTree.hash(word), replacement: "x"),
            .init(action: .encoded, kind: "embed", path: try PublicTree.Table.glob(generated)),
        ])
        let script = Data(String(repeating: "function render(items){return items.map(i=>i.name).join(',')}\n", count: 3).utf8)
        let lines = script.base64EncodedString(options: [.lineLength76Characters, .endLineWithLineFeed]).split(separator: "\n").map(String.init)
        #expect(lines.count >= 3)
        // The letters "5zqwQ" cut into pieces "5", "zqw", "Q": the plain scan reads the middle one as the word.
        var chance = lines
        chance[1] = String(chance[1].prefix(30)) + "5zqwQ" + String(chance[1].dropFirst(35))
        func file(_ embed: [String], around: String = "") -> String {
            "extension E {\n    static let e = File(base64: \"\"\"\n" + embed.map { "            " + $0 + "\n" }.joined() + "            \"\"\")\n\(around)}\n"
        }
        #expect(PublicTree.words(in: chance[1], table: table.words).map(\.1.kind) == ["k"], "the plain scan does hit it")
        #expect(table.findings(in: file(chance), path: generated) == [])
        #expect(table.scrubbed(file(chance), path: generated) == file(chance), "the embed is never rewritten")
        // The same lines in a file the table doesn't list are plain text: found, and rewritten.
        #expect(table.findings(in: file(chance), path: "Sources/Gen/Other.swift").map(\.description) == ["Sources/Gen/Other.swift:4 (k)"])
        // The word really in the decoded bytes: found, in the listed file too.
        let real = Data(script + Data("// zqw\n".utf8)).base64EncodedString(options: [.lineLength76Characters, .endLineWithLineFeed])
            .split(separator: "\n").map(String.init)
        let realFinding = table.findings(in: file(real), path: generated).map(\.kind)
        #expect(realFinding == ["k in base64"] || realFinding == ["k in base64", "k in base64"], "\(realFinding)")
        // Plain text elsewhere in the listed file: found, as are a URL and a long absolute path (audit F1).
        for line in ["// zqw", "see https://github.com/zqw/VibeSwitcherPrivate2/tree/main/Sources/VibeCore/PublicTreeLint.swift",
                     "/Users/sandbox/projects/zqw/Sources/VibeCore2/MainWindow/Lead/TeamRows/Another/Deep/Folder"] {
            for path in [generated, "docs/a.md"] {
                #expect(table.findings(in: file(chance, around: line + "\n"), path: path).filter { $0.kind == "k" && $0.line > 5 }.isEmpty == false,
                        "\(path): \(line)")
            }
            #expect(!table.scrubbed(line, path: generated).contains("zqw"))
            #expect(!table.scrubbed(line, path: "docs/a.md").contains("zqw"))
        }
        // Base64-shaped lines outside an embed's literal are plain text too.
        #expect(table.findings(in: "x5zqwQy\n", path: generated).map(\.description) == ["\(generated):1 (k)"])
    }

    /// What isn't an encoded word: digests, identifiers and random bytes read as hex or base64, a word's encoded form
    /// cut short, and encoded text without one.
    @Test func digestsIdentifiersAndOtherEncodedTextAreNoFinding() throws {
        let (table, words) = try Self.fixtureTable()
        let word = try #require(words.keys.sorted().first)
        var generator = SystemRandomNumberGenerator()
        var text = try String(contentsOf: Self.tableFile, encoding: .utf8)  // its digests, and a vector's hex
        text += (0..<200).map { _ in Data((0..<48).map { _ in UInt8.random(in: 0...255, using: &generator) }).base64EncodedString() }.joined(separator: "\n")
        text += "\nfunc aPublicTreeHoldsNoListedFact() { let deadbeefcafe = 0xC0FFEE }\n"
        text += Data("a public tree, its tests and its lints".utf8).base64EncodedString() + "\n"
        text += String(Self.hex(word.utf8).dropLast(2)) + "\n"
        #expect(table.findings(in: text, path: "notes.txt") == [])
    }

    /// The rows for what the scrub left behind: each rewrites its line to one with no listed fact and no path the
    /// public tree drops, and leaves that line as it is when scrubbed again (a public tree is scrubbed by the same table).
    @Test func theLeftoverRowsRewriteTheirLinesOnce() throws {
        let table = try Self.table()
        let lines: [(path: String, line: String, becomes: String)] = [
            ("AGENTS.md", "- `docs/" + "lead/` is the lead's record: only the lead edits it.\n",
             "- The lead's records are kept outside the repository: only the lead edits them.\n"),
            ("Tests/VibeCoreTests/LeadWallTests.swift", "        let name = \"Zq\" + \"Word\"\n        let token = \"gh\" + \"p_\"\n",
             "        let name = RecordLint.privateNames[0].0 + RecordLint.privateNames[0].1\n        let token = \"gh\" + \"p_\"\n"),
            ("scripts/ci/test-map.txt", "docs/  VibeNodeTests.ServeSetupTests VibeNodeTests.TwoNodes" + "RunbookTests\n",
             "docs/  VibeNodeTests.ServeSetupTests\n"),
        ]
        for test in lines {
            #expect(table.findings(in: test.line, path: test.path).isEmpty == false, "\(test.path): the row finds the line")
            let once = table.scrubbed(test.line, path: test.path)
            #expect(once == test.becomes)
            #expect(table.scrubbed(once, path: test.path) == once)
            #expect(table.findings(in: once, path: test.path) == [])
        }
        #expect(table.drops("Tests/VibeNodeTests/TwoNodes" + "RunbookTests.swift") && table.drops("RUNBOOK-two-nodes-live.md"))
        // The same lines elsewhere are left alone: each row reads its own file.
        #expect(table.scrubbed(lines[1].line, path: "Tests/VibeCoreTests/OtherTests.swift") == lines[1].line)
    }

    /// The transcript rows' constants are the stand-in origin's: the vector's fields as the test lays them out, with
    /// `https://linuxhost.tail1234.ts.net:47832`, and that transcript's SHA-256. A row that holds other bytes would leave
    /// v2's public test red.
    @Test func theTranscriptRowsAreTheStandInOriginsBytes() throws {
        let rows = try String(contentsOf: Self.tableFile, encoding: .utf8).components(separatedBy: "\n")
            .map { $0.components(separatedBy: "\t") }.filter { $0.count == 6 && $0[5].hasSuffix("TwoNodeTranscriptTests.swift") }
        #expect(rows.count == 2)
        let transcript = Self.fields([
            Data("vibeswitcher-two-nodes-v1".utf8), Data("link".utf8), Data("https://linuxhost.tail1234.ts.net:47832".utf8),
            Data((0..<32).map { UInt8($0) }), Data((32..<64).map { UInt8($0) }),
            Data((0..<91).map { 0xA0 + UInt8($0 % 16) }), Data((0..<91).map { 0xB0 + UInt8($0 % 16) }),
            Data("nMacStable1CNTRL".utf8), Data("nLinStable2CNTRL".utf8),
        ])
        let digest = Self.hex(SHA256.hash(data: transcript))
        let table = try Self.table()
        let path = "Tests/VibeCoreTests/TwoNodeTranscriptTests.swift"
        let before = "    static let expected = \"\(Self.hex(Self.fields([Data(repeating: 0x41, count: 40)])))\"\n" +
            "        #expect(BuildInfo.sha256(of: transcript) == \"\(String(repeating: "0", count: 64))\")\n"
        #expect(table.scrubbed(before, path: path) == "    static let expected = \"\(Self.hex(transcript))\"\n" +
                "        #expect(BuildInfo.sha256(of: transcript) == \"\(digest)\")\n")
    }
}
