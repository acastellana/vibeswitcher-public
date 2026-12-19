import Foundation
import Testing

/// No test builds a fake `.app` around a copied signed binary, or makes a folder named `VibeSwitcher*.app`, and every
/// other fake bundle a test makes is listed here with the reason it can't raise macOS's dialog. 2026-11-30 about 20:27:
/// SessionToolsPathTests built `<TMPDIR>/…/VibeSwitcher.app/` whose Contents/MacOS held copies of /usr/bin/true (an
/// Apple-signed binary whose signature doesn't seal that bundle: no Info.plist, no CodeResources), then ran
/// Contents/Resources/bin/vs-heavy from it by PATH; macOS showed the user "“VibeSwitcher” is damaged and can't be
/// opened. You should move it to the Trash." Best explanation (not proven): macOS assesses the enclosing .app when code
/// inside it runs, and found a signed main executable that doesn't validate for it. A source read: nothing here builds
/// or runs a bundle to see whether macOS complains.
struct FakeBundleLintTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let temp = Scratch()

    enum Rule: String, Hashable {
        /// (a) A system binary or a built product copied or linked in a file that makes a fake `.app`.
        case signedBinary = "a signed binary copied into a fake bundle"
        /// (b) A folder named `VibeSwitcher*.app`: the incident's name, and the user's app's.
        case vibeSwitcherApp = "a VibeSwitcher*.app folder"
        /// Any other `.app` path a test makes under its scratch folder, or a bundle's Contents/MacOS built from a name.
        case fakeBundle = "a fake .app bundle"
    }

    /// A use allowed in `file` (under Tests/), for `reason`: a `.fakeBundle` entry covers that file's fake bundles; a
    /// `.signedBinary` or `.vibeSwitcherApp` one only the lines containing `text`.
    struct Allowed: Hashable {
        let file: String, rule: Rule, text: String, reason: String
        init(_ file: String, _ rule: Rule, text: String = "", _ reason: String) {
            self.file = file
            self.rule = rule
            self.text = text
            self.reason = reason
        }
    }

    static let allowed: [Allowed] = [
        Allowed("VibeSwitcherTests/WalletDeskTests.swift", .fakeBundle, "Passage.app's main executable is a #!/bin/bash script the test writes (no Mach-O, no signature); PassageCommand finds an app's binary by its .app"),
        Allowed("VibeCoreTests/PassageLinkTests.swift", .fakeBundle, "Passage.app's main executable is a #!/bin/bash script the test writes (no Mach-O, no signature); PassageCommand.forPath runs a .app's binary with cli"),
        Allowed("VibeCoreTests/PassageContractTests.swift", .fakeBundle, "Passage.app's main executable is a #!/bin/bash script the test writes (no Mach-O, no signature); the script looks in .app bundles as PassageCommand.resolve does"),
        Allowed("VibeCoreTests/PassageCommandTests.swift", .fakeBundle, "Passage.app's binary is a #!/bin/sh script, never run (forPath and runnable only read paths); PassageCommand keys on the .app"),
        Allowed("VibeCoreTests/WalletAskTests.swift", .fakeBundle, "missing/Passage.app is never made: the app that isn't there"),
        Allowed("VibeCoreTests/DevCopyTests.swift", .fakeBundle, "empty files and a link to one, never run: DevCopy.isStray reads <name>.app/Contents/MacOS paths"),
        Allowed("VibeCoreTests/DevCopyTests.swift", .signedBinary, text: "createSymbolicLink(at: toBuild, withDestinationURL: build)",
                "a link to an empty file the test writes at a scratch .build/ path, never run: no binary at all"),
        Allowed("VibeSwitcherTests/HookBinaryLaunchTests.swift", .fakeBundle, "a text file, never run: HookInstaller.binaryRefusal reads <name>.app/Contents/MacOS paths"),
        Allowed("VibeCoreTests/LeadRemoteTests.swift", .fakeBundle, "a text file and an Info.plist, never run: ServerBuild.read reads <name>.app/Contents/MacOS paths"),
        Allowed("SecurityAudit/library-injection.test.mjs", .fakeBundle, "Audit.app is signed and sealed by build-app.sh's sign() (its Info.plist, CodeResources) before anything in it runs: the audit of that signing"),
        Allowed("SecurityAudit/library-injection.test.mjs", .signedBinary, text: "copyFile(binary, path.join(macOS, name))",
                "the debug host is copied in, then the whole bundle signed by sign() and verified (codesign --verify --strict) before it runs: never run unsealed"),
        Allowed("VibeCoreTests/MacNodeSetupTests.swift", .fakeBundle, "text files, never run: the copy script under test names Tailscale.app's paths, its ditto, codesign and every other program the test's own fakes"),
        Allowed("VibeNodeTests/TailnetPlaceTests.swift", .fakeBundle, "text files (its program a #!/bin/sh line), never run: TailnetMacCopy reads Tailscale.app's paths, owners and modes, the program's answer a fixture"),
        Allowed("VibeNodeTests/TailnetPlaceTests.swift", .signedBinary, text: "withDestinationPath: \"/bin/sh\"",
                "a link, no copy, never run: the program a link is what TailnetMacCopy refuses before anything runs"),
        Allowed("VibeCoreTests/InstallRelaunchTests.swift", .fakeBundle, "stand-ins for build-app.sh --install, which copies, seals and relaunches <name>.app bundles; each one's main executable is a #!/bin/bash script the test writes (no Mach-O, no signature, nothing linked or copied in)"),
    ]

    /// A `.app` path built under a variable (a scratch): appendingPathComponent, Scratch's url, an interpolation, a
    /// shell variable, a concatenation (`dir.path + "/X.app"`), an extension, a JavaScript path.join; or a bundle's Contents/MacOS built from an interpolated name (`"\(name)/Contents/MacOS"`, name
    /// "A.app"). A plain folder's `appendingPathComponent("Contents/MacOS")` isn't one.
    static let bundlePatterns: [Regex<AnyRegexOutput>] = [
        #"(?:appendingPathComponent\(|\.url\(|\\\([^)]*\))[^\n]*\.app["/]"#,
        #"\$\{?\w+\}?/[^\s"']*\.app(?:["'/\s]|$)"#,
        #"\\\([^)]*\)/Contents/MacOS"#,
        #"\w\s*\+\s*["']/[^"']*\.app["'/]"#,
        #"appendingPathExtension\("app"\)"#,
        #"join\([^)]*["'][^"']*\.app["'/]"#,
    ].map { try! Regex($0) }

    /// A VibeSwitcher*.app name, on a bundle line or handed to a call as a relative path.
    static let vibeSwitcherName = try! Regex(#"VibeSwitcher[^"'/\\]*\.app(?=["'/])"#)
    static let vibeSwitcherArgument = try! Regex(#"\w\((?:\w+:\s*)?"(?![/~$])[^"]*VibeSwitcher[^"/\\]*\.app(?=["/])"#)

    /// Copying or linking a file: FileManager's calls, the shell's tools. (Reading one's bytes: `readsSigned`.)
    static let copy = try! Regex(#"copyItem\(|linkItem\(|createSymbolicLink\(|copyFile(?:Sync)?\(|cpSync\(|symlink(?:Sync)?\(|shutil\.copy|(?:^|[\s"';&|(])(?:cp|ln|ditto|install|rsync)\s"#)
    /// What macOS signs or the build makes: a system binary, a build's product, the running test's own executable.
    static let systemPath = #"/(?:usr/(?:s?bin|libexec)|s?bin|System|Library/Apple)/"#
    static let signedSource = try! Regex(#"(?:^|["'\s(=:,])"# + systemPath + #"|\.build/|productsDirectory|Bundle\.main\.(?:executable|bundle)|arguments\[0\]"#)
    /// A string literal, so a name is looked for in code only.
    static let literal = try! Regex(#""(?:[^"\\]|\\.)*""#)

    /// `line` reads a signed source's bytes (`Data(contentsOf:)`, `String(contentsOfFile:)`): the literal, or one of `names`.
    static func readsSigned(_ line: String, names: [String]) -> Bool {
        let source = (["\"" + systemPath] + names.map { "\($0)\\b" }).joined(separator: "|")
        return line.contains(try! Regex(#"contentsOf(?:File)?:\s*(?:URL\(fileURLWithPath:\s*)?(?:"# + source + ")"))
    }

    /// `let name = …` naming such a source, so a copy of `name` counts too.
    static let sourceName = try! Regex(#"\b(?:let|var|const)\s+(\w+)\b[^=]*=(.*)"#)

    /// "file:line (rule)" for each line of `text` that isn't allowed, in order, and the allowed entries it used. A line
    /// that's only a comment names these, it doesn't make them.
    static func flagged(file: String, text: String, allowed: [Allowed]) -> (flagged: [String], used: Set<Allowed>) {
        let lines = text.components(separatedBy: "\n")
        let script = !file.hasSuffix(".swift") && !file.hasSuffix("js")
        let code = lines.map { line in
            let opening = line.trimmingCharacters(in: .whitespaces)
            return opening.hasPrefix("//") || (script && opening.hasPrefix("#")) ? "" : line
        }
        let bundles = code.map { line in bundlePatterns.contains { line.contains($0) } }
        let makesBundle = bundles.contains(true)
        var names: [String] = []
        for line in code where line.contains(signedSource) {
            if let match = line.firstMatch(of: sourceName), let name = match.output[1].substring { names.append(String(name)) }
        }
        var flagged: [String] = []
        var used: Set<Allowed> = []
        for (index, line) in code.enumerated() {
            var rules: [Rule] = []
            let bare = line.replacing(literal, with: "\"\"")
            if makesBundle, (line.contains(copy) && (line.contains(signedSource) || names.contains { bare.contains(try! Regex("\\b\($0)\\b")) }))
                || readsSigned(line, names: names) {
                rules.append(.signedBinary)
            }
            if (bundles[index] && line.contains(vibeSwitcherName)) || line.contains(vibeSwitcherArgument) { rules.append(.vibeSwitcherApp) }
            if bundles[index] { rules.append(.fakeBundle) }
            for rule in rules {
                let allowing = allowed.filter { $0.file == file && $0.rule == rule && (rule == .fakeBundle || line.contains($0.text)) }
                if allowing.isEmpty { flagged.append("Tests/\(file):\(index + 1) (\(rule.rawValue))") } else { used.formUnion(allowing) }
            }
        }
        return (flagged, used)
    }

    /// The kinds of file a test is written in.
    static let testSuffixes = [".swift", ".mjs", ".js", ".sh", ".py"]

    /// Each test file under `root`/Tests (Swift, JavaScript, shell, Python) but this one, by its path under Tests/.
    static func testFiles(under root: URL) throws -> [(name: String, text: String)] {
        let tests = root.appendingPathComponent("Tests")
        return try (FileManager.default.subpaths(atPath: tests.path) ?? [])
            .filter { path in testSuffixes.contains { path.hasSuffix($0) } && !path.hasSuffix("/FakeBundleLintTests.swift") }.sorted()
            .map { ($0, try String(contentsOf: tests.appendingPathComponent($0), encoding: .utf8)) }
    }

    static func scan(under root: URL, allowed: [Allowed]) throws -> (flagged: [String], used: Set<Allowed>) {
        var flagged: [String] = []
        var used: Set<Allowed> = []
        for (name, text) in try testFiles(under: root) {
            let found = Self.flagged(file: name, text: text, allowed: allowed)
            flagged += found.flagged
            used.formUnion(found.used)
        }
        return (flagged, used)
    }

    @Test func noTestBuildsAFakeBundleTheDialogCouldComeFrom() throws {
        let flagged = try Self.scan(under: Self.repo, allowed: Self.allowed).flagged
        #expect(flagged == [], """
            a copied signed binary in a fake .app, or a VibeSwitcher*.app folder, can put macOS's "damaged, move to Trash" \
            dialog on the user's screen: make it a plain folder (no .app) unless the code under test needs the suffix, \
            never copy a signed binary into one, and list a fake bundle in FakeBundleLintTests.allowed with why it can't:
            \(flagged.joined(separator: "\n"))
            """)
    }

    /// Each allowed use says why, and is still there (a test changed or gone would leave an entry that excuses nothing).
    @Test func everyAllowedUseHasAReasonAndIsStillThere() throws {
        #expect(Self.allowed.filter { $0.reason.trimmingCharacters(in: .whitespaces).isEmpty || ($0.rule != .fakeBundle && $0.text.isEmpty) } == [])
        let used = try Self.scan(under: Self.repo, allowed: Self.allowed).used
        #expect(Self.allowed.filter { !used.contains($0) }.map { "\($0.file) (\($0.rule.rawValue)) \($0.text)" } == [])
    }

    /// The incident's shapes are named with their lines; a plain folder, a mention of the installed app's path, a
    /// script as a fake bundle's main executable (listed) and what's only a comment aren't.
    @Test func aCopiedSignedBinaryOrAVibeSwitcherAppIsNamedWithItsLine() throws {
        let root = temp.url("lint")
        let folder = root.appendingPathComponent("Tests/VibeCoreTests")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let signed = """
            import Foundation
            let app = temp.url("X.app")
            try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: app.appendingPathComponent("Contents/MacOS/X"))
            """
        let named = """
            import Foundation
            let truth = URL(fileURLWithPath: "/bin/echo")
            let macOS = scratch.url("y").appendingPathComponent("Y.app/Contents/MacOS")
            try FileManager.default.copyItem(at: truth, to: macOS.appendingPathComponent("Y"))
            try Data(contentsOf: URL(fileURLWithPath: "/usr/bin/true")).write(to: macOS.appendingPathComponent("Z"))
            #expect(try Data(contentsOf: macOS.appendingPathComponent("Y")) == Data("the truth".utf8))
            """
        let ours = """
            import Foundation
            let tools = scratch.url("tools").appendingPathComponent("VibeSwitcher.app/Contents/Resources/bin")
            try FileManager.default.createDirectory(at: temp.url("VibeSwitcher Dev.app"), withIntermediateDirectories: true)
            try make(app("VibeSwitcher.app"))
            """
        let shell = """
            let script = \"\"\"
                mkdir -p "$root/Z.app/Contents/MacOS"
                cp /usr/bin/true "$root/Z.app/Contents/MacOS/Z"
                \"\"\"
            """
        let fine = """
            import Foundation
            // temp.url("VibeSwitcher.app") and copyItem(/usr/bin/true) in a comment
            let installed = "/Applications/VibeSwitcher.app/Contents/MacOS/VibeSwitcher"
            let plain = temp.url("install").appendingPathComponent("Contents/MacOS")
            try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: temp.url("bin/true"))
            let hook = temp.url("VibeSwitcher.app-hook")
            #expect(failed == "Only VibeSwitcher.app runs an installer.")
            """
        let joined = """
            import Foundation
            let dir = temp.url("t")
            try FileManager.default.createDirectory(atPath: dir.path + "/VibeSwitcher.app/Contents/MacOS", withIntermediateDirectories: true)
            try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: dir.path + "/VibeSwitcher.app/Contents/MacOS/VibeSwitcher")
            let other = dir.appendingPathComponent("W").appendingPathExtension("app")
            """
        let script = """
            const host = path.resolve('.build/debug/vibeswitcher-host');
            const bundle = path.join(folder, 'VibeSwitcher.app');
            await copyFile(host, path.join(bundle, 'Contents/MacOS/VibeSwitcher'));
            """
        let listed = """
            let binary = temp.url("P.app").appendingPathComponent("Contents/MacOS/P")
            try "#!/bin/bash\\nexit 0\\n".write(to: binary, atomically: true, encoding: .utf8)
            """
        for (name, text) in [("Signed", signed), ("Named", named), ("Ours", ours), ("Shell", shell), ("Fine", fine), ("Listed", listed), ("Joined", joined)] {
            try text.write(to: folder.appendingPathComponent("\(name)Tests.swift"), atomically: true, encoding: .utf8)
        }
        try script.write(to: folder.appendingPathComponent("audit.test.mjs"), atomically: true, encoding: .utf8)
        let allowed = [Allowed("VibeCoreTests/ListedTests.swift", .fakeBundle, "a script the test writes")]
        let found = try Self.scan(under: root, allowed: allowed)
        let file = "Tests/VibeCoreTests/"
        #expect(found.flagged == [
            "\(file)JoinedTests.swift:3 (a VibeSwitcher*.app folder)", "\(file)JoinedTests.swift:3 (a fake .app bundle)",
            "\(file)JoinedTests.swift:4 (a signed binary copied into a fake bundle)",
            "\(file)JoinedTests.swift:4 (a VibeSwitcher*.app folder)", "\(file)JoinedTests.swift:4 (a fake .app bundle)",
            "\(file)JoinedTests.swift:5 (a fake .app bundle)",
            "\(file)NamedTests.swift:3 (a fake .app bundle)",
            "\(file)NamedTests.swift:4 (a signed binary copied into a fake bundle)",
            "\(file)NamedTests.swift:5 (a signed binary copied into a fake bundle)",
            "\(file)OursTests.swift:2 (a VibeSwitcher*.app folder)", "\(file)OursTests.swift:2 (a fake .app bundle)",
            "\(file)OursTests.swift:3 (a VibeSwitcher*.app folder)", "\(file)OursTests.swift:3 (a fake .app bundle)",
            "\(file)OursTests.swift:4 (a VibeSwitcher*.app folder)",
            "\(file)ShellTests.swift:2 (a fake .app bundle)",
            "\(file)ShellTests.swift:3 (a signed binary copied into a fake bundle)", "\(file)ShellTests.swift:3 (a fake .app bundle)",
            "\(file)SignedTests.swift:2 (a fake .app bundle)",
            "\(file)SignedTests.swift:3 (a signed binary copied into a fake bundle)",
            "\(file)audit.test.mjs:2 (a VibeSwitcher*.app folder)", "\(file)audit.test.mjs:2 (a fake .app bundle)",
            "\(file)audit.test.mjs:3 (a signed binary copied into a fake bundle)",
        ])
        #expect(found.used == Set(allowed))
        // A fake bundle's entry doesn't excuse a signed binary copied into it, nor a VibeSwitcher.app.
        let lenient = [Allowed("VibeCoreTests/SignedTests.swift", .fakeBundle, "x"), Allowed("VibeCoreTests/OursTests.swift", .fakeBundle, "x")]
        let still = try Self.scan(under: root, allowed: allowed + lenient).flagged.filter { $0.contains("Signed") || $0.contains("Ours") }
        #expect(still == [
            "\(file)OursTests.swift:2 (a VibeSwitcher*.app folder)", "\(file)OursTests.swift:3 (a VibeSwitcher*.app folder)",
            "\(file)OursTests.swift:4 (a VibeSwitcher*.app folder)", "\(file)SignedTests.swift:3 (a signed binary copied into a fake bundle)",
        ])
    }
}
