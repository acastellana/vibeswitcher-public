import Foundation
import Testing
@testable import VibeCore

/// `ShellWord`, main's one shell quoting (v2's function, its vectors shared: Tests/Fixtures/shell-words.json): each text,
/// as a real shell reads the word back, is exactly that one argument, and nothing in it runs. Read by sh, bash and zsh
/// (and dash, where there is one, for `singleQuoted`, the POSIX form commands VibeSwitcher runs are built with).
struct ShellWordTests {
    private let scratch = Scratch()

    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// One shared vector: a text (a folder name, or a path under `home`) and the word `quote` writes for it.
    struct Vector: Decodable {
        let text: String
        let home: String?
        let word: String
    }

    static func vectors() throws -> [Vector] {
        struct File: Decodable { let cases: [Vector] }
        return try JSONDecoder().decode(File.self, from: Data(contentsOf: repo.appendingPathComponent("Tests/Fixtures/shell-words.json"))).cases
    }

    /// The texts among them that aren't paths under a home: what each quoting site is given.
    static var texts: [String] { ((try? vectors()) ?? []).filter { $0.home == nil }.map(\.text) }

    /// The shells a word is read back by: those a command VibeSwitcher runs or shows meets.
    static let shells = ["/bin/sh", "/bin/bash", "/bin/zsh"].filter { FileManager.default.isExecutableFile(atPath: $0) }
    /// The shells `quote`'s words are read back by: its `$'…'` form is bash's and zsh's, not POSIX. The Mac's /bin/sh is
    /// bash and reads it; Linux's is dash, which doesn't (the merge of 2026-12-01's server check: `$'a\nb'` read as `$a\nb`).
    static let quoteShells = shells.filter { $0 != "/bin/sh" || Platform.CodeIdentity.isAvailable }
    /// With dash, which has no `$'…'`: for POSIX words only.
    static let posixShells = shells + ["/bin/dash"].filter { FileManager.default.isExecutableFile(atPath: $0) }

    /// What `shell` makes of `words` (a command line's operands): the arguments `printf '%s\0'` got, split at the
    /// NULs, and whether anything ran (a file `ran` in the scratch folder the shell ran in).
    static func readBack(_ words: String, shell: String, in scratch: Scratch) throws -> (arguments: [String], ran: Bool) {
        let folder = scratch.url("shell-word")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-c", "printf '%s\\0' " + words]
        process.currentDirectoryURL = folder
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": "/home/someone", "LANG": "en_US.UTF-8"]
        let out = Pipe()
        process.standardOutput = out
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        #expect(waitForEnd(process), "\(shell) ended")
        var arguments = String(decoding: data, as: UTF8.self).components(separatedBy: "\0")
        if arguments.last == "" { arguments.removeLast() }
        return (arguments, FileManager.default.fileExists(atPath: folder.appendingPathComponent("ran").path))
    }

    /// Each shared vector is what `quote` writes, byte for byte (v2's function writes the same: its copy of this file).
    @Test func theSharedVectorsAreWhatQuoteWrites() throws {
        let vectors = try Self.vectors()
        #expect(vectors.count >= 20 && vectors.contains { $0.home != nil } && vectors.contains { $0.word.hasPrefix("$'") })
        for vector in vectors {
            let word = ShellWord.quote(vector.text, home: vector.home)
            #expect(Array(word.utf8) == Array(vector.word.utf8), "\(vector.text.debugDescription): \(word) ≠ \(vector.word)")
        }
    }

    @Test func quoteIsOnePrintableWordAShellReadsBackExactly() throws {
        // zsh where there is one (every Mac; a Linux node may have none): bash always.
        #expect(Self.shells.contains("/bin/bash") && (Self.shells.contains("/bin/zsh") || !Platform.CodeIdentity.isAvailable))
        for shell in Self.quoteShells {
            for text in Self.texts {
                let word = ShellWord.quote(text)
                #expect(!word.contains("\n") && ConfigSeal.inert(word, limit: .max) == word, "printable, so display cleaning keeps it: \(word)")
                let (arguments, ran) = try Self.readBack(word, shell: shell, in: scratch)
                #expect(arguments == [text], "\(shell): \(word) → \(arguments)")
                #expect(!ran, "\(shell): \(word) ran something")
            }
            for vector in try Self.vectors() where vector.home == "/home/someone" {
                let (arguments, ran) = try Self.readBack(vector.word, shell: shell, in: scratch)
                #expect(arguments == [vector.text], "\(shell): \(vector.word) → \(arguments)")
                #expect(!ran, "\(shell): \(vector.word) ran something")
            }
            // Under the home: `~/` unquoted, the rest quoted; the shell's own home put back (v2's checks).
            let (home, _) = try Self.readBack(ShellWord.quote("/home/someone/Client Work", home: "/home/someone"), shell: shell, in: scratch)
            #expect(home == ["/home/someone/Client Work"], "\(shell): \(home)")
            #expect(try Self.readBack(ShellWord.quote("/home/someone", home: "/home/someone"), shell: shell, in: scratch).arguments == ["/home/someone"])
        }
        #expect(ShellWord.quote("/srv/projects/site") == "/srv/projects/site", "a plain path as it is")
        #expect(ShellWord.quote("/home/someone/x", home: "/home/someone") == "~/x")
    }

    /// The POSIX form: always in single quotes, each `'` (by scalar) as `'\''`, read back by every shell, dash too.
    @Test func singleQuotedIsOneWordEveryShellReadsBackExactly() throws {
        for shell in Self.posixShells {
            for text in Self.texts {
                let word = ShellWord.singleQuoted(text)
                let (arguments, ran) = try Self.readBack(word, shell: shell, in: scratch)
                #expect(arguments == [text], "\(shell): \(word) → \(arguments)")
                #expect(!ran, "\(shell): \(word) ran something")
            }
        }
        // What the old replace wrote for every text it got right, byte for byte (a command already written into a
        // config still matches).
        #expect(ShellWord.singleQuoted("plain") == "'plain'")
        #expect(ShellWord.singleQuoted("/a b/c") == "'/a b/c'")
        #expect(ShellWord.singleQuoted("it's") == #"'it'\''s'"#)
        #expect(ShellWord.singleQuoted("café") == "'café'")
        #expect(ShellWord.singleQuoted("") == "''")
        #expect(ShellWord.singleQuoted("a\nb") == "'a\nb'")
        // The case it didn't: the apostrophe of `'` + U+0301 is escaped too.
        #expect(Array(ShellWord.singleQuoted("x'\u{301}y").unicodeScalars) == Array("'x'\\''\u{301}y'".unicodeScalars))
    }

    /// The plain test is by scalar: a Prepend letter and the `;` after it are one `Character` that `isLetter` passes.
    @Test func plainIsByScalarNeverByCharacter() {
        let glued = "\u{111C2};x"
        #expect(glued.count == 2 && glued.first!.isLetter, "the grapheme this guards against")
        #expect(!ShellWord.isPlain(glued) && !ShellWord.isPlain("\u{0D4E}'"))
        #expect(ShellWord.isPlain("/srv/projects/site-1.0") && !ShellWord.isPlain(""))
        #expect(!ShellWord.isPlain("a@b", within: Set("ab".unicodeScalars)) && ShellWord.isPlain("ab", within: Set("ab".unicodeScalars)))
    }

    @Test func unquotedIsSingleQuotedsInverse() {
        for text in Self.texts { #expect(ShellWord.unquoted(ShellWord.singleQuoted(text)) == text, "\(text.debugDescription)") }
        for word in ["", "'", "x", "'a'b'", "'a'\\'", "'a'\\''", "'a", "a'"] { #expect(ShellWord.unquoted(word) == nil, "\(word.debugDescription)") }
    }
}
