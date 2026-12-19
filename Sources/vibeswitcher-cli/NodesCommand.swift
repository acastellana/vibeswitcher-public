import Foundation
import VibeCore
import VibeNode

/// `vibeswitcher nodes …` (the two-node design): this node's half of pinning the other one by hand.
///
/// - `show`: this node's pin line, the one the other side's helper takes verbatim, and the same fingerprint in groups
///   of four for comparing ("Showing it"). On the hub the line is the endpoint's public file; the endpoint holds the
///   key. On the Mac the checked host holds the key and the node's server builds the line (`network.peer`), after
///   checking the root-owned copy of Tailscale (T0): what is missing is said with the one line that fixes it.
/// - `pin -- <the sudo line>`, or `pin --add '<node line>'` / `pin --remove <stable id>` (the line is built with the
///   trust file's generation): runs the root helper on this terminal, then asks the node to read the trust again and
///   says what is durable and what the node saw, apart (`NodePinFlow`).
/// - `reload`: the node reads its trust file now.
/// - `helper-digest`: the SHA-256 of the hub's five root tools as this build's commit holds them, to compare with
///   what the hub's setup line prints. `build-commit`: the commit of this pinned command line's build, for
///   the hub's updater.
/// - `setup-line` (the Mac's, whose command line is the pinned one): the one line that makes the root-owned copy of
///   Tailscale (T0), to paste on this Mac; `setup-line hub <checkout>`: the hub's first setup line, for the
///   checkout at that full path on the hub and this build's commit, to paste there. Printed, never run.
enum NodesCommand {
    static let usage = """
        usage: vibeswitcher nodes show
               vibeswitcher nodes pin --add '<the other node's line>' | --remove <stable id> | -- <the sudo line a node shows>
               vibeswitcher nodes reload
               vibeswitcher nodes helper-digest
               vibeswitcher nodes build-commit
               vibeswitcher nodes setup-line [hub <the checkout's full path on the hub>]
        """
    static let pinFile = "/run/vibeswitcher-endpoint/pin"
    static let off = "Node links are off in this build."

    static var isMac: Bool { Platform.Service.manager == .launchd }
    static var helper: String { isMac ? MacNodeSetup.helper : NodePinFlow.linuxHelper }

    static func run(_ arguments: [String]) -> Int32 {
        switch arguments.first {
        case "show" where arguments.count == 1: return isMac ? showMac() : showLinux()
        case "pin": return pin(Array(arguments.dropFirst()))
        case "reload" where arguments.count == 1: return reload()
        case "helper-digest" where arguments.count == 1: return helperDigest()
        case "build-commit" where arguments.count == 1: return buildCommit()
        case "setup-line" where arguments.count == 1: return setupLine(hub: nil)
        case "setup-line" where arguments.count == 3 && hubWords.contains(arguments[1]): return setupLine(hub: arguments[2])
        default: return Say.usage(usage)
        }
    }

    // MARK: show

    static func showLinux() -> Int32 {
        guard let shown = NodePin.shown(fileText: try? String(contentsOfFile: pinFile, encoding: .utf8)) else {
            Say.err("No pin line at \(pinFile): the endpoint isn't set up or isn't running (`systemctl status vibeswitcher-endpoint`).")
            CLIOutcome.needs("Check the endpoint service " + CLIOutcome.terminal + ".", "systemctl status vibeswitcher-endpoint", onFailure: true)
            return 1
        }
        guard Say.written(shown) == 0 else { return 1 }
        // With links on, who is pinned and whether the link is up, from the node's server (said apart, on stderr; the
        // line above is the endpoint's own file and stands without it).
        if NodeLinks.usersNode {
            switch quietPeer(reload: false) {
            case .success(let result):
                if let trust = result.trust { Say.err("trust: \(ConfigSeal.inert(trust, limit: .max))") }
                Say.err(state(result))
            case .failure(let why): Say.err("the node's server didn't say who is pinned: \(ConfigSeal.inert(why.description, limit: .max))")
            }
        }
        return 0
    }

    static func showMac() -> Int32 {
        guard NodeLinks.usersNode else {
            // Off: no key is made and no line exists yet; what can be checked now is the root-owned copy of Tailscale.
            switch Tailnet.macStatus() {
            case .success: Say.out("Tailscale's root-owned copy answers and is the running version.")
            case .failure(let refusal): NodePinFlow.shown(refusal.description).forEach { Say.err($0) }
            }
            Say.err("\(off) This Mac makes its node key, and `nodes show` prints its pin line, once a build with them on is installed.")
            return 1
        }
        switch peer(reload: false) {
        case .failure(let failure): return failure.code
        case .success(let result):
            if let pin = result.pin, let compare = result.compare { Say.out(pin); Say.out(compare) }
            if let needs = result.needs { NodePinFlow.shown(needs).forEach { Say.err($0) } }
            if let trust = result.trust { Say.err("trust: \(ConfigSeal.inert(trust, limit: .max))") }
            Say.err(state(result))
            if result.pin == nil {
                if let needs = result.needs, needs.contains(MacNodeSetup.tailscaleCopyLine) {
                    CLIOutcome.needs("Set up Tailscale in Terminal.app on this Mac.", MacNodeSetup.tailscaleCopyLine, onFailure: true)
                } else {
                    CLIOutcome.diagnostic(result.needs ?? "The Mac has no pin line yet.")
                }
            }
            return result.pin == nil ? 1 : 0
        }
    }

    /// The peer's state in one line, for the terminal.
    static func state(_ result: WireKinds.NetworkPeer.Result) -> String {
        guard let peer = result.peer else {
            return "no node is pinned here yet: `vibeswitcher nodes pin --add '<the other node's line>'` pins one (it asks for your password)"
        }
        let since = NodePinFlow.clock(Date(timeIntervalSince1970: TimeInterval(peer.since)))
        let name = ConfigSeal.inert(peer.name, limit: 253)
        let trust = result.generation.map { ", trust generation \($0)" } ?? ""
        return peer.reachable ? "pinned: \(name), linked since \(since)\(trust)" : "pinned: \(name), unreachable since \(since)\(trust)"
    }

    /// `network.peer` from the node's server, or the exit code after saying why not.
    static func peer(reload: Bool) -> Result<WireKinds.NetworkPeer.Result, Failure> {
        let context = NodeContext.current()
        context.sayScratch()
        let client: NodeClient
        switch NodeClient.connect(context) {
        case .failure(let failure): return .failure(Failure(code: Say.failed(failure), why: failure.message))
        case .success(let connected): client = connected
        }
        switch client.read(WireKinds.NetworkPeer.self, .init(reload: reload ? true : nil)) {
        case .failure(let failure): return .failure(Failure(code: Say.failed(failure), why: failure.message))
        case .refused(let reply): return .failure(Failure(code: Say.replyError(reply), why: reply.error?.message ?? "refused"))
        case .success(let result, _): return .success(result)
        }
    }

    struct Failure: Error {
        var code: Int32
        var why: String
    }

    // MARK: pin, reload

    static func pin(_ arguments: [String]) -> Int32 {
        // Off, no node would read a pin: nothing is asked of root for it.
        guard NodeLinks.usersNode else {
            Say.err("\(off) No node reads a pin until a build with them on is installed: nothing was run.")
            return 1
        }
        var words: [String]
        switch arguments.first {
        case "--" where arguments.count > 1:
            words = Array(arguments.dropFirst())
        case "--add" where arguments.count == 2, "--remove" where arguments.count == 2:
            switch NodePinFlow.generation(side: isMac ? .mac : .linux) {
            case .failure(let why):
                Say.err("vibeswitcher: the trust file gives no generation to change from: \(ConfigSeal.inert(why.description, limit: .max))")
                return 1
            case .success(let from): words = ["sudo", "-k", helper, arguments[0], arguments[1], "--from", String(from)]
            }
        default:
            return Say.usage(usage)
        }
        let line: NodePinFlow.Line
        switch NodePinFlow.parse(words, helper: helper, linux: !isMac) {
        case .failure(let refused):
            Say.err("vibeswitcher: \(refused.description)")
            return 64
        case .success(let parsed): line = parsed
        }
        Say.err("running: \(line.arguments.map(ShellWord.singleQuoted).joined(separator: " "))")
        var seams = NodePinFlow.Seams(run: NodePinFlow.onTerminal, reload: { quietPeer(reload: true) })
        seams.read = { quietPeer(reload: false) }
        let done = NodePinFlow.run(line, seams: seams)
        done.lines.forEach { Say.out(ConfigSeal.inert($0, limit: .max)) }
        if done.status != 0, let why = done.lines.last { CLIOutcome.diagnostic(why) }
        return done.status
    }

    /// `peer(reload:)` without a word said: the pin flow says its own.
    static func quietPeer(reload: Bool) -> Result<WireKinds.NetworkPeer.Result, NodePinFlow.Refused> {
        let context = NodeContext.current()
        guard case .success(let client) = NodeClient.connect(context, warn: false) else { return .failure(.init("the node isn't running")) }
        switch client.read(WireKinds.NetworkPeer.self, .init(reload: reload ? true : nil)) {
        case .failure(let failure): return .failure(.init(failure.message))
        case .refused(let reply): return .failure(.init(reply.error?.message ?? "refused"))
        case .success(let result, _): return .success(result)
        }
    }

    static func reload() -> Int32 {
        guard NodeLinks.usersNode else {
            Say.err(off)
            return 1
        }
        switch peer(reload: true) {
        case .failure(let failure): return failure.code
        case .success(let result):
            if let generation = result.generation { Say.out("trust: generation \(generation)") }
            if let trust = result.trust { Say.err("trust: \(ConfigSeal.inert(trust, limit: .max))") }
            Say.out(state(result))
            return result.trust == nil ? 0 : 1
        }
    }

    // MARK: what the hub's root steps are compared with

    static func helperDigest() -> Int32 {
        guard let lines = EndpointSetup.digestLines else {
            Say.err("vibeswitcher: this build holds no digests of the hub's root tools: it wasn't built from a checked commit")
            return 1
        }
        return Say.written(lines)
    }

    /// The commit of the pinned build this command line is: the row of root's pins record whose command line's code is
    /// this running process's own. Never a commit read from the user's folders.
    static func buildCommit() -> Int32 {
        switch pinnedCommit(for: "nodes build-commit") {
        case .failure(let failure): return failure.code
        case .success(let commit): return Say.written(commit + "\n")
        }
    }

    /// The commit of this command line's build, by the root-owned pins record; said and refused anywhere else.
    static func pinnedCommit(for what: String) -> Result<String, Failure> {
        func refused(_ why: String) -> Result<String, Failure> {
            Say.err("vibeswitcher: \(why)")
            return .failure(Failure(code: 1, why: why))
        }
        guard isMac else {
            CLIOutcome.needs("Read the pinned build in Terminal.app on the Mac.", "vibeswitcher nodes build-commit", onFailure: true)
            return refused("`\(what)` is the Mac's: its pinned command line names the commit the hub's updater builds.")
        }
        func needsInstalledBuild() {
            let prefix = NodeFolders.defaultPrefix(accountHome: VibePaths.accountHome)
            let program = (prefix as NSString).appendingPathComponent("current/bin/vibeswitcher")
            CLIOutcome.needs("Use the installed command in Terminal.app on this Mac.",
                             CLIOutcome.command([program] + CommandLine.arguments.dropFirst()), onFailure: true)
        }
        guard let own = Platform.CodeIdentity.ownCdhash() else {
            needsInstalledBuild()
            return refused("this command line's code can't be read: run the installed one (~/.vibeswitcher/v2/builds/current/bin/vibeswitcher).")
        }
        switch NodePins.read() {
        case .failure(let why): return refused(why.description)
        case .success(let pins):
            guard let build = pins.builds.first(where: { $0.cli == own }) else {
                needsInstalledBuild()
                return refused("this command line isn't one of this Mac's pinned builds: run the installed one (~/.vibeswitcher/v2/builds/current/bin/vibeswitcher).")
            }
            return .success(build.commit)
        }
    }

    // MARK: setup-line

    /// The word before the hub's checkout: `hub`, and the machine's name the first runbooks wrote (assembled, so no
    /// tracked file holds it; the user guide's dead end 11, 2026-12-04).
    static let hubWords: Set<String> = ["hub", ["home", "base"].joined()]

    /// A checkout's path as the setup line takes it: absolute, of plain path characters, nothing to step out with.
    static func isCheckoutPath(_ path: String) -> Bool {
        path.hasPrefix("/") && path.utf8.count <= 512 && !path.hasSuffix("/") && !path.contains("//")
            && !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
            && path.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 47 || $0 == 45 || $0 == 46 || $0 == 95 }
    }

    static func setupLine(hub checkout: String?) -> Int32 {
        guard isMac else {
            Say.err("vibeswitcher: `nodes setup-line` is the Mac's: its pinned command line prints the lines, the hub's included (`vibeswitcher nodes setup-line hub <checkout>` there, pasted here).")
            CLIOutcome.needs("Generate the setup line in Terminal.app on the Mac.", CLIOutcome.command(["vibeswitcher"] + CommandLine.arguments.dropFirst()), onFailure: true)
            return 1
        }
        guard let checkout else {
            CLIOutcome.needs("Set up the node in Terminal.app on this Mac.", MacNodeSetup.tailscaleCopyLine)
            return Say.written(MacNodeSetup.tailscaleCopyLine + "\n")
        }
        guard isCheckoutPath(checkout) else {
            Say.err("vibeswitcher: the checkout is its full path on the hub (letters, digits, `/`, `-`, `.`, `_`), such as /home/you/dev/vibeswitcher.")
            return 64
        }
        switch pinnedCommit(for: "nodes setup-line hub") {
        case .failure(let failure): return failure.code
        case .success(let commit):
            let line = EndpointSetup.line(checkout: checkout, commit: commit)
            CLIOutcome.needs("Run this on the hub, in a terminal there, to set it up.", line)
            return Say.written(line + "\n")
        }
    }
}
