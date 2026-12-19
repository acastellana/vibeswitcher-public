import Foundation
import VibeCore
import VibeNode

/// One receipt per hand-run invocation. Keep stdout available for JSON, scripts and copyable data.
enum CLIOutcome {
    struct Step: Equatable {
        let reason: String
        /// Empty when the reason itself says what to do (a slash command inside another program is no shell command).
        let command: String
    }

    private struct Notes {
        var diagnostic: String?
        var continuation: [String]?
        var onSuccess: Step?
        var onFailure: Step?
        var unknown: String?
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var notes = Notes()

    static func diagnostic(_ text: String) {
        guard let first = text.split(separator: "\n").first else { return }
        lock.withLock {
            notes.diagnostic = String(first)
        }
    }

    static func needs(_ reason: String, _ command: String, onFailure: Bool = false) {
        let step = Step(reason: reason, command: command)
        lock.withLock {
            if onFailure { notes.onFailure = step } else { notes.onSuccess = step }
        }
    }

    static func needs(_ step: NextStep.Step, onFailure: Bool = false) {
        guard let made = made(from: step) else { return }
        needs(made.reason, made.command, onFailure: onFailure)
    }

    /// The receipt's step for a server's next step: its reason as one sentence ending with where to run the command.
    static func made(from step: NextStep.Step) -> Step? {
        guard var command = step.command else { return nil }
        if command.hasPrefix("https://") {
            let open = Platform.Service.manager == .launchd ? "open" : "xdg-open"
            command = open + " " + ShellWord.quote(command)
        } else if step.kind == .prerequisite, step.values["name"] == "node", command.hasPrefix("install nvm (") {
            command = "xdg-open https://github.com/nvm-sh/nvm#installing-and-updating"
        }
        // Every step with a command says where to run it (`nothing` has none, and returned above).
        return Step(reason: sentence(ConfigSeal.inert(step.reason, limit: 340), then: "Run this " + terminal + "."), command: command)
    }

    /// `reason` ended with a full stop, then `addition`: the two never run together as one sentence.
    static func sentence(_ reason: String, then addition: String?) -> String {
        guard let addition else { return reason }
        let trimmed = reason.trimmingCharacters(in: .whitespaces)
        return trimmed + (".!?".contains(trimmed.last ?? ".") ? "" : ".") + " " + addition
    }

    /// The person is at the terminal the command ran in: on a Linux node that is this one, never "that machine".
    static var terminal: String {
        Platform.Service.manager == .launchd ? "in Terminal.app on this Mac" : "in this terminal"
    }

    /// Whether `receipt` lines are printed (every entry but a Linux node's `vs-node`).
    static var printsReceipt: Bool { CommandLine.arguments.dropFirst().first != RefusedGit.NodeCLI.entryFlag }

    /// How the command line is named in a line to copy: an absolute path (a selected installed build, e.g. a rollback)
    /// stays. A path with a folder in it that isn't absolute (`./vibeswitcher`) works only from where the person is, so
    /// the bare name stands for it when `vibeswitcher` resolves on `path`; where it doesn't, the bare name would fail
    /// ("command not found") and the path the person used stays. A bare name (found on the PATH) stays bare.
    static func executable(_ argv0: String, path: String? = ProcessInfo.processInfo.environment["PATH"]) -> String {
        if argv0.hasPrefix("/") && argv0.hasSuffix("/vibeswitcher") { return argv0 }
        guard argv0.contains("/") else { return "vibeswitcher" }
        return resolves("vibeswitcher", on: path) ? "vibeswitcher" : argv0
    }

    /// Whether `name` is an executable regular file in one of `path`'s folders (an empty entry is the current folder).
    static func resolves(_ name: String, on path: String?) -> Bool {
        (path ?? "").split(separator: ":", omittingEmptySubsequences: false).contains { folder in
            var info = stat()
            let candidate = (folder.isEmpty ? "." : String(folder)) + "/" + name
            return stat(candidate, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && access(candidate, X_OK) == 0
        }
    }

    static func command(_ words: [String]) -> String { words.map { ShellWord.quote($0) }.joined(separator: " ") }

    /// A command that has already made its project continues with the lead. Retrying project creation would fail.
    static func continuing(with arguments: [String]) {
        lock.withLock { notes.continuation = [executable(CommandLine.arguments[0])] + arguments }
    }

    static var retry: String { retry(lock.withLock { notes.continuation } ?? CommandLine.arguments) }

    private static func retry(_ argv: [String]) -> String {
        // An explicitly selected installed build (e.g. a rollback) must still be the one that runs.
        return command([executable(argv[0])] + argv.dropFirst())
    }

    /// The server's voice refusal retains its reason even when a command wraps it in its own diagnostic.
    static func keyboardStep(_ message: String, argv: [String], terminal: String) -> Step? {
        guard let prefix = message.range(of: "not the user's voice: ") else { return nil }
        let refusal = message[prefix.upperBound...]
        let reasons = [ApprovalVoice.carriesSession, ApprovalVoice.environmentUnread, Voice.carriesSession,
                       "it runs under the session host (pid ", "it runs under the server (pid ",
                       "it runs under a live session's program (pid ", "it runs in the node's own launchd coalition (",
                       "it runs under a branch code runner", "needs the controlling terminal its typed code is asked on"]
        guard reasons.contains(where: { refusal.hasPrefix($0) }) || (refusal.hasPrefix("its terminal ") && refusal.hasSuffix("is a live session's")) else {
            return nil
        }
        return Step(reason: "Run this " + terminal + ".", command: retry(argv))
    }

    /// Colour only where the line goes (stderr) is a terminal that shows it: not with `NO_COLOR` set to anything
    /// (an empty one is unset: no-color.org) and not on `TERM=dumb`.
    static func colored(stderrIsTerminal: Bool, noColor: String?, term: String?) -> Bool {
        stderrIsTerminal && (noColor ?? "").isEmpty && term != "dumb"
    }

    static func headline(_ line: String, color: Int) -> String {
        colored(stderrIsTerminal: isatty(STDERR_FILENO) == 1, noColor: getenv("NO_COLOR").map { String(cString: $0) },
                term: getenv("TERM").map { String(cString: $0) })
            ? "\u{1b}[\(color)m" + line + "\u{1b}[0m" : line
    }

    /// The reason as the red line says it: without the `vibeswitcher: refused: ` that stderr's own line starts with.
    static func plain(_ reason: String) -> String {
        for prefix in ["vibeswitcher: refused: ", "vibeswitcher: "] where reason.hasPrefix(prefix) {
            return String(reason.dropFirst(prefix.count))
        }
        return reason
    }

    static let helpWords: Set<String> = ["help", "-h", "--help"]

    /// Said by the dispatch when the first word names no command.
    static func unknown(command: String?) { lock.withLock { notes.unknown = command } }

    /// The red line for a usage failure, naming what was wrong when it can: the command no one has (the dispatch's
    /// default), or the first option the command's own usage line (the diagnostic) doesn't list. A failure of some other
    /// part of the arguments names the command only.
    static func invalid(command: String?, arguments: [String], usage: String, unknown: String?) -> String {
        if let unknown { return "Unknown command " + quoted(unknown) + ". See the usage above." }
        let name = command.map { quoted($0) }
        let listed = optionWords(in: usage)
        let bad = arguments.first { isBadOption($0, listed: listed) }
        if let name, let bad { return "Invalid arguments to " + name + ": " + quoted(bad) + " is not one of its options. See the usage above." }
        if let name { return "Invalid arguments to " + name + ". See the usage above." }
        return "Invalid command or arguments. See the usage above."
    }

    /// The option words a usage line lists, whole: each run of letters, digits, `-`, `_` and `.` that starts with a dash
    /// (`[--long]`, `status --health`, `[--only config,base,hooks]` list `--long`, `--health`, `--only`). A substring of one
    /// (`--lo`, `-h` inside `--health`) is not listed.
    static func optionWords(in usage: String) -> Set<String> {
        let word = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        return Set(usage.unicodeScalars.split { !word.contains($0) }.map { String(String.UnicodeScalarView($0)) }.filter { $0.hasPrefix("-") && $0.count > 1 })
    }

    /// An argument to name as "not one of its options": an option word of the `--` kind or a single-dash letter flag
    /// (`-x`) that the usage doesn't list, taken before any `=`. A help flag is never one; and a dash-leading argument that is
    /// no flag (`-5`, `-notes`, a folder or a name that starts with a dash) is a legitimate argument whose failure is
    /// something else, so it isn't named as an option.
    static func isBadOption(_ argument: String, listed: Set<String>) -> Bool {
        guard !helpWords.contains(argument) else { return false }
        let name = argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? argument
        let letterFlag = name.count == 2 && name.hasPrefix("-") && name.last?.isLetter == true
        let longFlag = name.hasPrefix("--") && name.count > 2
        return (longFlag || letterFlag) && !listed.contains(name)
    }

    private static func quoted(_ word: String) -> String { "\u{2018}" + ConfigSeal.inert(word, limit: 80) + "\u{2019}" }

    static func finish(_ status: Int32) -> Never {
        let argv = CommandLine.arguments.dropFirst()
        if printsReceipt {
            let saved = lock.withLock { notes }
            let name = ConfigSeal.inert(argv.first ?? "command")
            let verb = ["config", "base", "hooks", "nodes", "plugin", "preset", "errand"].contains(name)
                ? argv.dropFirst().first.map { name + " " + ConfigSeal.inert($0, limit: 80) } ?? name : name
            var step = status == 0 ? saved.onSuccess : saved.onFailure
            let reason = saved.diagnostic ?? "The command could not finish (exit \(status))."
            if step == nil, status != 0 {
                step = keyboardStep(reason, argv: saved.continuation ?? CommandLine.arguments, terminal: terminal)
            }
            let line: String
            let color: Int
            // A usage failure is a request for help only when the help flag is the one thing after the command
            // (`start --help`): `errand foo -h` or `status --bogus -h` also failed something else.
            let helpFlag = argv.count == 2 && (argv.last == "--help" || argv.last == "-h")
            let asksForHelp = argv.first.map(helpWords.contains) == true || (reason.hasPrefix("usage:") && helpFlag)
            if asksForHelp, status == 0 || reason.hasPrefix("usage:") {
                line = "Done: usage shown."
                color = 32
            } else if let step {
                line = "Needs you: " + ConfigSeal.inert(step.reason, limit: 400)
                color = 33
            } else if status == 0 {
                line = "Done: \(verb) completed."
                color = 32
            } else {
                line = "Failed: " + (reason.hasPrefix("usage:")
                    ? invalid(command: argv.first, arguments: Array(argv.dropFirst()), usage: reason, unknown: saved.unknown)
                    : ConfigSeal.inert(plain(reason), limit: 400))
                color = 31
            }
            Platform.Stdio.error(headline(line, color: color) + "\n")
            if let step, !step.command.isEmpty { Platform.Stdio.error(ConfigSeal.inert(step.command, limit: .max) + "\n") }
        }
        exit(status)
    }
}
