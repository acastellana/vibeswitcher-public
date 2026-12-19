import Foundation
import VibeCore
import VibeNode

/// `vibeswitcher serve-setup [--remove]`: replaced (the seamless design's slice 7, the two-node design's "Reads with no
/// terminal"). Seamless 5's line (`ServeSetup.line`: a socket unit holding 127.0.0.1:47831 and serve's entry for https
/// port 47830) is no longer printed: linuxhost's endpoint serves the user's other devices on its own origin, and its
/// setup takes seamless 5's entry and units off. What turns reads on is root's helper, one line
/// (RUNBOOK-two-nodes-live.md, sitting 4; the user guide's "Reading from your other devices"), which this prints and
/// never runs: with the trust file's generation filled in once the endpoint is installed here, `<generation>` before.
/// `--remove` prints the same line with `--reads off`. The line on stdout alone (so it can be copied or compared with
/// the guide's), what it does on stderr.
///
/// A scratch node takes `--test-root DIR`: the machine read as a Linux node whose root folder is DIR (the endpoint's
/// updater and trust file under it); the user's node refuses it.
enum ServeSetupCommand {
    static let usage = "usage: vibeswitcher serve-setup [--remove]"

    /// Linuxhost's endpoint as this machine shows it.
    enum Endpoint: Equatable {
        /// No endpoint installed here (or a Mac).
        case absent
        /// The endpoint's updater is installed; the trust file's generation, or why it couldn't be read.
        case installed(generation: Result<UInt64, NodePinFlow.Refused>)
    }

    static func run(_ arguments: [String]) -> Int32 {
        var words = arguments
        var root: String?
        if words.count >= 2, words[words.count - 2] == "--test-root" {
            root = words.removeLast()
            words.removeLast()
            guard NodeContext.current().isScratch, root?.hasPrefix("/") == true else {
                return Say.refused("serve-setup: --test-root is a scratch node's test flag, with a full path")
            }
        }
        guard words.isEmpty || words == ["--remove"] else { return Say.usage(usage) }
        let onTheMac = root == nil && Platform.Service.manager == .launchd
        let remove = words == ["--remove"]
        let state: Endpoint = onTheMac ? .absent : endpoint(base: root ?? "/")
        let said = say(remove: remove, onTheMac: onTheMac, endpoint: state)
        Platform.Stdio.error(said.about + "\n")
        if onTheMac {
            CLIOutcome.needs("Run this on the hub, in a terminal there, to get its reads command.", remove ? "vibeswitcher serve-setup --remove" : "vibeswitcher serve-setup")
        } else {
            switch state {
            case .absent:
                if !remove {
                    CLIOutcome.needs("In Terminal.app on the Mac, run this and enter the checkout's full path on the hub.",
                                     "(IFS= read -r checkout && vibeswitcher nodes setup-line hub \"$checkout\")")
                }
            case .installed(.failure):
                CLIOutcome.needs("Read the hub's current trust generation " + CLIOutcome.terminal + ".", "vibeswitcher nodes reload")
            case .installed(.success):
                CLIOutcome.needs("Run the reads change " + CLIOutcome.terminal + ".", said.line)
            }
        }
        return Say.written(said.line + "\n")
    }

    /// The endpoint here: its updater a regular file where the setup line installs it, and the trust file's generation
    /// read the way `nodes pin` reads it. `base` and `uid`: a test's.
    static func endpoint(base: String = "/", uid: uid_t = getuid()) -> Endpoint {
        let updater = (base == "/" ? "" : base) + EndpointSetup.updater
        var found = stat()
        guard lstat(updater, &found) == 0, found.st_mode & S_IFMT == S_IFREG else { return .absent }
        return .installed(generation: NodePinFlow.generation(side: .linux, uid: uid, base: base))
    }

    /// Root's line: reads on (or off) from `generation` (a number, or `<generation>`). The same bytes as the page's Read
    /// again (`Readers.readAgain`).
    static func readsLine(on: Bool, from generation: String) -> String {
        "sudo -k \(Readers.helper) --reads \(on ? "on" : "off") --from \(generation)"
    }

    /// The runbook's and the guide's line, as they print it.
    static func guideLine(remove: Bool) -> String { readsLine(on: !remove, from: "<generation>") }

    /// What is said (stderr) and the line printed (stdout).
    static func say(remove: Bool, onTheMac: Bool, endpoint: Endpoint) -> (about: String, line: String) {
        var lines = [remove
            ? "`serve-setup --remove` is replaced: the hub's endpoint serves your other devices now, and its setup takes seamless 5's entry for https port \(ServeBackend.httpsPort) and its units off where they exist. To stop your devices reading, Turn off on the hub's page, or run this line yourself as root (it asks for your password, shows the new trust file and writes it only on `yes`):"
            : "`serve-setup` is replaced: the hub's endpoint serves your other devices now, on its own https origin, with nothing typed on them (RUNBOOK-two-nodes-live.md, sitting 4; the user guide, docs/guide/v2-try-it.md). Reads go on with this line, run yourself as root (it asks for your password, shows the new trust file and writes it only on `yes`; nothing runs it for you), then `vibeswitcher nodes reload`:"]
        var generation = "<generation>"
        if onTheMac {
            lines.insert("This line is for the hub, run there: reading from your other devices isn't available on a Mac node yet.", at: 0)
        } else {
            switch endpoint {
            case .absent:
                lines.append("The endpoint isn't installed here yet: on the Mac, `vibeswitcher nodes setup-line hub <your checkout>` prints its setup line (the runbook's sitting 2). Then put the number `vibeswitcher nodes reload` prints in place of <generation>.")
            case .installed(.success(let number)):
                generation = String(number)
            case .installed(.failure(let why)):
                lines.append("The trust file's generation couldn't be read (\(ConfigSeal.inert(why.description, limit: 300))): put the number `vibeswitcher nodes reload` prints in place of <generation>.")
            }
        }
        return (lines.joined(separator: "\n"), readsLine(on: !remove, from: generation))
    }
}
