import Foundation
import Testing

/// scripts/ci/test-map.txt, by which a selected CI run (`v2 linux selected`, `v2 macos selected`: a push to any branch but
/// v2) chooses its tests, and scripts/ci/select-tests.sh, which reads it. A selected run that runs too few tests passes a
/// change that breaks one, so the map must fail open, and this checks it does: every Sources and Tests folder has a line;
/// a source folder's line selects every test target that depends on it in Package.swift or runs a product built from it;
/// a line that isn't `everything` selects the suites whose code names its path; shared test support (a load-time hook
/// in the one test process every target shares, the build, the runner's scripts, the workflows) is `everything`.
/// The full runs (`v2 linux`, `v2 macos`), the only ones the installers accept, read none of this.
struct CITestMapLintTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let scratch = Scratch()

    // MARK: The map

    /// The map's lines: each path's selectors (a path on several lines: all of them).
    static func entries(_ text: String) -> [String: Set<String>] {
        var entries: [String: Set<String>] = [:]
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            let words = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            entries[words[0], default: []].formUnion(words.dropFirst())
        }
        return entries
    }

    static var map: [String: Set<String>] {
        get throws { entries(try String(contentsOf: repo.appendingPathComponent("scripts/ci/test-map.txt"), encoding: .utf8)) }
    }

    /// What decides for `path`: the longest line that holds it (a folder ending in /, or the file itself); nil for none.
    static func line(for path: String, in map: [String: Set<String>]) -> (path: String, selectors: Set<String>)? {
        map.keys.filter { ($0.hasSuffix("/") && path.hasPrefix($0)) || path == $0 }.max { $0.count < $1.count }.map { ($0, map[$0]!) }
    }

    // MARK: The package and the tests

    /// Package.swift's targets (both of its lists, Linux's and the Mac's): each one's kind and its dependencies among them.
    static func targets() throws -> [String: (kind: String, dependencies: Set<String>)] {
        let text = try String(contentsOf: repo.appendingPathComponent("Package.swift"), encoding: .utf8)
        let pattern = try NSRegularExpression(pattern: #"\.(target|executableTarget|testTarget)\(name:\s*"([^"]+)"(?:,\s*dependencies:\s*\[([^\]]*)\])?"#)
        var found: [String: (String, Set<String>)] = [:]
        let range = NSRange(text.startIndex..., in: text)
        for match in pattern.matches(in: text, range: range) {
            let kind = String(text[Range(match.range(at: 1), in: text)!]), name = String(text[Range(match.range(at: 2), in: text)!])
            var dependencies = Set<String>()
            if let list = Range(match.range(at: 3), in: text) {
                for quoted in text[list].split(separator: "\"").enumerated() where quoted.offset % 2 == 1 { dependencies.insert(String(quoted.element)) }
            }
            found[name] = (kind, found[name].map { $0.1.union(dependencies) } ?? dependencies)
        }
        let names = Set(found.keys)
        return found.mapValues { (kind: $0.0, dependencies: $0.1.intersection(names)) }
    }

    /// Each Swift file of each test target: its path from the repository's root and its text without comment lines.
    static func testFiles() throws -> [(target: String, path: String, code: String)] {
        var files: [(String, String, String)] = []
        let tests = repo.appendingPathComponent("Tests")
        for target in try FileManager.default.contentsOfDirectory(atPath: tests.path).sorted() where target.hasSuffix("Tests") {
            for file in (FileManager.default.subpaths(atPath: tests.appendingPathComponent(target).path) ?? []).sorted() where file.hasSuffix(".swift") {
                let text = try String(contentsOf: tests.appendingPathComponent(target).appendingPathComponent(file), encoding: .utf8)
                let code = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
                files.append((target, "Tests/\(target)/\(file)", code))
            }
        }
        return files
    }

    /// The suites a file declares: the types (and extensions) at its top level named as suites are (…Tests, …Snapshots),
    /// when it has a test.
    static func suites(in code: String) -> Set<String> {
        guard code.contains("@Test") else { return [] }
        let pattern = try! NSRegularExpression(pattern: #"(?m)^(?:@\w+(?:\([^)]*\))?\s+)*(?:final\s+|private\s+|fileprivate\s+)*(?:struct|class|enum|extension|actor)\s+(\w+(?:Tests|Snapshots))\b"#)
        return Set(pattern.matches(in: code, range: NSRange(code.startIndex..., in: code)).map { String(code[Range($0.range(at: 1), in: code)!]) })
    }

    /// Whether `code` names `path` (a file, or a folder ending in /): as a path of its own, not the end of another
    /// (`Web/` isn't named by `Tests/Web/` or `WebApp/`), or as a string that is the bare folder.
    static func names(_ code: String, _ path: String) -> Bool {
        let bare = path.hasSuffix("/") ? String(path.dropLast()) : path
        let escaped = NSRegularExpression.escapedPattern(for: path)
        return code.range(of: #"(^|[^A-Za-z0-9_./-])"# + escaped, options: .regularExpression) != nil || code.contains("\"\(bare)\"")
    }

    /// A file with a load-time hook: `@_used @_section(…)` on a line of its own.
    static func hasLoadTimeHook(_ code: String) -> Bool {
        code.range(of: #"(?m)^[ \t]*@_?used[ \t]+@_?section\("#, options: .regularExpression) != nil
    }

    /// Whether `selectors` run the tests of `file` (in `target`, declaring `suites`): everything, its target, or (when it
    /// declares suites) each of them.
    static func covers(_ selectors: Set<String>, target: String, suites: Set<String>) -> Bool {
        if selectors.contains("everything") || selectors.contains(target) { return true }
        return !suites.isEmpty && suites.allSatisfy { selectors.contains("\(target).\($0)") }
    }

    // MARK: The checks

    @Test func everySourcesAndTestsFolderHasALine() throws {
        let map = try Self.map
        for folder in ["Sources", "Tests"] {
            let root = Self.repo.appendingPathComponent(folder)
            for name in try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() {
                var directory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: root.appendingPathComponent(name).path, isDirectory: &directory), directory.boolValue else { continue }
                #expect(map["\(folder)/\(name)/"] != nil, "scripts/ci/test-map.txt has no line for \(folder)/\(name)/ (its tests, or everything)")
            }
        }
    }

    /// A source folder's line selects each test target that depends on its module in Package.swift, or runs a product
    /// built from it (`.build/debug/vibeswitcher-host`, named in its code as a path's last part).
    @Test func aSourceFoldersLineSelectsWhatDependsOnIt() throws {
        let map = try Self.map, targets = try Self.targets(), files = try Self.testFiles()
        #expect(targets.count >= 15, "Package.swift read as \(targets.keys.sorted()): its form changed, and this check reads too little")
        func closure(_ name: String) -> Set<String> {
            var seen = Set<String>(), next = [name]
            while let one = next.popLast() {
                if seen.insert(one).inserted { next += targets[one]?.dependencies ?? [] }
            }
            return seen
        }
        for module in targets.keys.sorted() where targets[module]!.kind != "testTarget" {
            guard let selectors = map["Sources/\(module)/"] else { continue }
            let built = Set(targets.keys.filter { closure($0).contains(module) })
            var needed = Set(built.filter { targets[$0]!.kind == "testTarget" })
            for product in built where targets[product]!.kind == "executableTarget" {
                for file in files where ["/\(product)\"", "Component(\"\(product)\")", "\"\(product)\")"].contains(where: file.code.contains) {
                    needed.insert(file.target)
                }
            }
            let missing = needed.filter { !selectors.contains("everything") && !selectors.contains($0) }.sorted()
            #expect(missing.isEmpty, "Sources/\(module)/ (built into \(built.sorted())) selects \(selectors.sorted()), not \(missing)")
        }
    }

    @Test func aTestTargetsLineSelectsIt() throws {
        let map = try Self.map, targets = try Self.targets()
        for target in targets.keys.sorted() where targets[target]!.kind == "testTarget" {
            let selectors = map["Tests/\(target)/"] ?? []
            #expect(selectors.contains(target) || selectors.contains("everything"), "Tests/\(target)/ selects \(selectors.sorted())")
        }
    }

    /// What every run shares is `everything`: the build, its toolchain, the runner's scripts, the workflows, the keeper's
    /// package, this map; fixtures and tools the tests share; and a file with a load-time hook, which runs in the one test
    /// process all targets share (`__mod_init_func`, `.init_array`) whatever the filter.
    @Test func sharedTestSupportSelectsEverything() throws {
        let map = try Self.map
        var shared = ["Package.swift", "Package.resolved", ".swift-version", ".github/workflows/v2-linux.yml", "scripts/test.sh",
                      "scripts/lib/scratch.sh", "scripts/ci/test-map.txt", "scripts/ci/select-tests.sh", "scripts/ci/selected-job.sh",
                      "Resources/bin/vs-heavy", "Keeper/Package.swift", "Tests/Fixtures/kind-tables.json", "Tests/Tools/terminal-app-reference.py"]
        for file in try Self.testFiles() where Self.hasLoadTimeHook(file.code) { shared.append(file.path) }
        for path in shared {
            let decided = Self.line(for: path, in: map)
            #expect(decided?.selectors == ["everything"], "\(path) is shared by every run, and selects \(decided.map { "\($0.selectors.sorted()) (\($0.path))" } ?? "nothing")")
        }
    }

    /// A line that isn't `everything` selects each suite whose code names its path (a file a test reads: `WebApp/`, or
    /// `"WebApp"`), or the suite's whole target when the file that names it declares no suite (a helper, used anywhere in
    /// it). The lint suites (…LintTests) every selected run has anyway.
    @Test func whatATestReadsSelectsIt() throws {
        let map = try Self.map, files = try Self.testFiles()
        var missing: [String] = []
        for (path, selectors) in map.sorted(by: { $0.key < $1.key }) where !selectors.contains("everything") {
            if let target = path.split(separator: "/").dropFirst().first, path.hasPrefix("Tests/"), path.hasSuffix("/"), selectors.contains(String(target)) { continue }
            // Not the lints (every selected run has them), nor this suite, whose cases name paths of their own.
            for file in files where !file.path.hasSuffix("LintTests.swift") && !file.path.hasSuffix("/CITestMapLintTests.swift") && !file.path.hasPrefix(path) {
                guard Self.names(file.code, path) else { continue }
                let suites = Self.suites(in: file.code)
                if !Self.covers(selectors, target: file.target, suites: suites) {
                    missing.append("\(path)  \(suites.isEmpty ? file.target : suites.sorted().map { "\(file.target).\($0)" }.joined(separator: " "))  # \(file.path)")
                }
            }
        }
        #expect(missing.isEmpty, "a line of scripts/ci/test-map.txt doesn't select a test that reads its path:\n\(missing.joined(separator: "\n"))")
    }

    /// Every selector names a test target, or a suite of one, or is `everything` or `lints`.
    @Test func everySelectorNamesATestOrASuite() throws {
        let map = try Self.map, targets = try Self.targets(), files = try Self.testFiles()
        let testTargets = Set(targets.keys.filter { targets[$0]!.kind == "testTarget" })
        var suites = Set<String>()
        for file in files { for suite in Self.suites(in: file.code) { suites.insert("\(file.target).\(suite)") } }
        for (path, selectors) in map {
            for selector in selectors {
                #expect(["everything", "lints"].contains(selector) || testTargets.contains(selector) || suites.contains(selector),
                        "\(path): \(selector) is no test target or suite")
            }
        }
    }

    // MARK: select-tests.sh

    /// scripts/ci/select-tests.sh's answer for `paths` (one a line on its input), with MAP set to `map` when given.
    static func select(_ arguments: [String], paths: [String], map: String? = nil, scratch: Scratch) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [repo.appendingPathComponent("scripts/ci/select-tests.sh").path] + arguments
        if let map {
            let file = scratch.url("map-\(UUID().uuidString).txt")
            try map.write(to: file, atomically: true, encoding: .utf8)
            process.environment = ProcessInfo.processInfo.environment.merging(["MAP": file.path]) { $1 }
        }
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        // The throwing write: a script that has already chosen (a map it can't read: everything) quits without reading
        // its input, and the older `write(_:)` raised for that broken pipe and ended the whole test process (under load); no SIGPIPE either.
        // What it printed is the check.
        #if canImport(Darwin)
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        #endif
        try? input.fileHandleForWriting.write(contentsOf: Data(paths.map { $0 + "\n" }.joined().utf8))
        try? input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        #expect(waitForEnd(process))
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
    }

    @Test func aPathNoLineHoldsSelectsEverything() throws {
        #expect(try Self.select(["selectors"], paths: ["docs/x.md", "somewhere/new.txt"], scratch: scratch) == "everything")
        #expect(try Self.select(["job", "linux", "host"], paths: ["somewhere/new.txt"], scratch: scratch) == "full")
    }

    @Test func aMapThatCantBeReadSelectsEverything() throws {
        #expect(try Self.select(["selectors"], paths: ["docs/x.md"], map: "docs/ lints\n", scratch: scratch) == "everything", "one space")
        #expect(try Self.select(["selectors"], paths: ["docs/x.md"], map: "# nothing\n", scratch: scratch) == "everything", "no line")
        #expect(try Self.select(["job", "macos", "app"], paths: ["docs/x.md"], map: "docs/ lints\n", scratch: scratch) == "full")
    }

    @Test func theLongestLineDecidesAndLinesAddUp() throws {
        let map = """
            Tests/VibeNodeTests/  VibeNodeTests
            Tests/VibeNodeTests/Shared.swift  everything
            WebApp/  VibeNodeTests.PageCheckTests
            WebApp/  VibeNodeTests.WebAssetsTests
            docs/  lints
            """
        #expect(try Self.select(["selectors"], paths: ["Tests/VibeNodeTests/A.swift", "docs/a.md"], map: map, scratch: scratch) == "VibeNodeTests\nlints")
        #expect(try Self.select(["selectors"], paths: ["Tests/VibeNodeTests/Shared.swift"], map: map, scratch: scratch) == "everything")
        #expect(try Self.select(["selectors"], paths: ["WebApp/js/app.js"], map: map, scratch: scratch)
                == "VibeNodeTests.PageCheckTests\nVibeNodeTests.WebAssetsTests\nlints")
        #expect(try Self.select(["selectors"], paths: [], map: map, scratch: scratch) == "lints")
    }

    /// Each job's options: the lints in each runner's core job, the page checks in Linux's pages job, a target's job
    /// skipped when nothing of it is chosen, and a full job's options when everything is.
    @Test func eachJobRunsItsShareOrSkips() throws {
        let map = "WebApp/  VibeNodeTests.PageCheckTests VibeNodeTests.WebAssetsTests\nTests/VibeHostTests/  VibeHostTests\ndocs/  lints\nPackage.swift  everything\n"
        func job(_ os: String, _ job: String, _ paths: [String]) throws -> String {
            try Self.select(["job", os, job], paths: paths, map: map, scratch: scratch).replacingOccurrences(of: "\n", with: " ")
        }
        #expect(try job("linux", "core", ["docs/a.md"]) == "--filter LintTests --skip PageCheckTests")
        #expect(try job("macos", "core", ["docs/a.md"]) == "--filter LintTests")
        for (os, name) in [("linux", "platform"), ("linux", "pages"), ("linux", "host"), ("macos", "platform"), ("macos", "host"), ("macos", "app")] {
            #expect(try job(os, name, ["docs/a.md"]) == "skip", "\(os) \(name)")
        }
        #expect(try job("linux", "pages", ["WebApp/x.js"]) == #"--filter ^VibeNodeTests\.PageCheckTests/"#)
        #expect(try job("linux", "core", ["WebApp/x.js"]) == #"--filter LintTests --filter ^VibeNodeTests\.WebAssetsTests/ --skip PageCheckTests"#)
        #expect(try job("macos", "core", ["WebApp/x.js"]) == #"--filter LintTests --filter ^VibeNodeTests\.PageCheckTests/ --filter ^VibeNodeTests\.WebAssetsTests/"#)
        #expect(try job("linux", "host", ["Tests/VibeHostTests/A.swift"]) == #"--filter ^VibeHostTests\."#)
        #expect(try job("macos", "app", ["Package.swift", "docs/a.md"]) == "full")
    }
}
