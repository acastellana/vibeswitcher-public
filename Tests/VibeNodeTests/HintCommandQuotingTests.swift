import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// The review of the first-visible branch, its third finding: a hint's command named a project's folder unquoted, so
/// `Client Work` gave two arguments and a session-chosen name with `$(…)`, `;`, a quote or a newline would have been
/// read as shell syntax. Each command here, read back by bash (`vibeswitcher` in it replaced by `printf '%s\0'`), is
/// exactly its words and that one folder, and nothing in it ran. (HintQuotingLint keeps every other hint so.)
struct HintCommandQuotingTests {
    private let scratch = Scratch()

    static let folders = ["/home/u/Client Work", "/home/u/x$(touch ran)", "/home/u/a;touch ran", "/home/u/it's", "/home/u/new\nline",
                          "/home/u/plain"]

    /// The arguments bash gives `command` (from its `vibeswitcher` on, to its end or its closing backtick), and whether
    /// anything ran in the scratch folder it was read in.
    private func readBack(_ command: String) async throws -> (arguments: [String], ran: Bool) {
        let folder = scratch.url("hint-quoting")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let words = try #require(command.components(separatedBy: "vibeswitcher ").dropFirst().first, "no command in \(command)")
        let script = "cd \(RecentProjects.shellQuote(folder.path)) && printf '%s\\0' " + words
        let ran = try await run(URL(fileURLWithPath: "/bin/bash"), ["-f", "-c", script], environment: ["PATH": "/usr/bin:/bin", "HOME": "/home/u"])
        #expect(ran.status == 0, "\(ran.errors)")
        var arguments = ran.output.components(separatedBy: "\0")
        if arguments.last == "" { arguments.removeLast() }
        return (arguments, FileManager.default.fileExists(atPath: folder.appendingPathComponent("ran").path))
    }

    /// The backticked commands in `text`.
    private func commands(in text: String) -> [String] {
        text.components(separatedBy: "`").enumerated().filter { $0.offset % 2 == 1 }.map(\.element).filter { $0.hasPrefix("vibeswitcher ") }
    }

    @Test func eachHintsCommandNamesExactlyItsFolder() async throws {
        for root in Self.folders {
            // The first look's refusal: its two commands.
            let owed = LeadEngine.FirstLookOwed(project: "x", root: root, branch: "main", held: 2, headOwed: true).description
            let first = commands(in: owed)
            #expect(first.count == 2, "\(owed)")
            for (command, words) in zip(first, [["config", "held"], ["base", "show"]]) {
                let (arguments, ran) = try await readBack(command)
                #expect(arguments == words + [root] + (words == ["config", "held"] ? ["--long"] : []), "\(command) → \(arguments)")
                #expect(!ran, "\(command) ran something")
            }
            // A page's base accept refused to the terminal: the command at its end.
            let base = try await readBack(LeadEngine.baseTerminalsWords(branch: "main", root: root))
            #expect(base.arguments == ["base", "show", root] && !base.ran, "\(base)")
            // Starting a lead from a terminal (`~` for the home): the shell's home put back.
            let lead = try await readBack(Requests.leadCommand(root, home: "/home/u", initialize: true, allow: false))
            #expect(lead.arguments == ["lead", root, "--init"] && !lead.ran, "\(lead)")
        }
    }
}
