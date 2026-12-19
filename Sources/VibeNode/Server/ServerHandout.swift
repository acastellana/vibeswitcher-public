import Foundation
import VibeCore

/// The server child's side of its proof (the Mac spec's "Phase 1's steps 10 and 11"): in the proof mode (`--host-proof`,
/// what a checked node host starts it with), right after `main`'s first statement (the clear), and before anything else
/// reads its arguments or environment:
/// 1. its registered ports read and cleared (`Platform.ChildProof.takeHostPort`): slot 0 the host's port, nothing else;
/// 2. its environment: no variable outside `Platform.ChildProof.serverEnvironmentNames` (it never execs, so it refuses
///    rather than starting again with the list);
/// 3. no test flag and no inherited connector (`--host-connector`): the proof mode is the only one a pinned host starts;
/// 4. the proof sent, the handout taken and judged by its own message (`NodeCheck.macHandoutRefusal`): its sender this
///    server's parent and, for a node server, its own row's host, hardened, by the kernel's record of the handout's token.
/// Each refusal is one line on stderr and an exit before anything is served or written: 78 for what it was started with,
/// 64 for its arguments, 77 for its host. What it returns is its arguments with the handout's descriptor as
/// `--host-connector`, so the rest of the start reads them as before. Without the flag, nothing is done.
public enum ServerHandout {
    /// The connector a handout this process judged gave it; nil: none (an inherited one, or none yet). A node server on
    /// the Mac takes no other (`inheritedRefusal`).
    public static var proven: Int32? { provenLock.withLock { provenConnector } }
    private static let provenLock = NSLock()
    nonisolated(unsafe) private static var provenConnector: Int32?

    /// `main`'s call after the clear: `arguments` as the rest of the start reads them. Never returns on a refusal.
    public static func takeIfAsked(_ arguments: [String]) -> [String] {
        guard arguments.contains(Platform.ChildProof.flag) else { return arguments }
        let host: UInt32
        switch Platform.ChildProof.takeHostPort() {
        case .failure(let why): refuse(78, why.description)
        case .success(let port): host = port
        }
        // The environment as the C library holds it, not Foundation's dictionary (one value per name): a name given
        // twice, an entry without `=` or not text is refused, and the binding covers every entry as it is.
        guard let entries = Platform.ChildProof.rawEnvironment() else { refuse(78, "its environment holds an entry that isn't text") }
        if let why = entriesRefusal(entries) { refuse(78, why) }
        if let why = argumentsRefusal(arguments) { refuse(64, why) }
        let node = arguments.contains("--node")
        // How it was started, as it was: the host requires the digest of what it gave (`ServerChildBinding`).
        let binding = ServerChildBinding.digest(arguments: arguments, environment: entries)
        switch Platform.ChildProof.prove(role: .server, to: host, binding: binding, limit: Platform.ChildProof.limit) {
        case .failure(let why): refuse(77, why.description)
        case .success(let handout):
            if let why = NodeCheck.macHandoutRefusal(sender: handout.token.pid, code: Platform.ChildProof.code(of: handout.token), parent: getppid(),
                                                     node: node, own: Platform.CodeIdentity.ownCdhash(), pins: node ? NodePins.read() : nil) {
                Sys.close(handout.fd)
                refuse(77, why)
            }
            provenLock.withLock { provenConnector = handout.fd }
            return arguments.filter { $0 != Platform.ChildProof.flag } + ["--host-connector", String(handout.fd)]
        }
    }

    /// Why an environment holding `names` isn't a proven server child's, or nil.
    public static func environmentRefusal(_ names: [String]) -> String? {
        let other = names.filter { !Platform.ChildProof.serverEnvironmentNames.contains($0) }.sorted()
        guard !other.isEmpty else { return nil }
        return "its environment holds what a server child's host never gives it (\(other.joined(separator: ", ")))"
    }

    /// Why an environment of `entries` (`NAME=value` each, as `environ` holds them) isn't a proven server child's, or
    /// nil: an entry without `=`, a name given twice, or a name outside its list.
    public static func entriesRefusal(_ entries: [String]) -> String? {
        var names: [String] = []
        for entry in entries {
            guard let equals = entry.firstIndex(of: "="), equals != entry.startIndex else { return "its environment holds an entry that isn't NAME=value" }
            let name = String(entry[..<equals])
            guard !names.contains(name) else { return "its environment gives \(name) twice" }
            names.append(name)
        }
        return environmentRefusal(names)
    }

    /// Why `arguments` aren't a proven server child's, or nil: no test flag (`--test-…`) and no `--host-connector`.
    public static func argumentsRefusal(_ arguments: [String]) -> String? {
        if arguments.contains("--host-connector") { return "\(Platform.ChildProof.flag) takes its connector from its host's handout, not --host-connector" }
        let tests = arguments.dropFirst().filter { $0.hasPrefix("--test-") }
        guard !tests.isEmpty else { return nil }
        return "a server started to prove itself takes no test flags (\(tests.joined(separator: ", ")))"
    }

    /// Why a server with `connector` may not start, or nil: a node server on the Mac (`node`, `mac`) takes only the
    /// connector a handout it judged gave it (`proven`).
    public static func inheritedRefusal(node: Bool, mac: Bool, connector: Int32, proven: Int32?) -> String? {
        guard node, mac, proven != connector else { return nil }
        return "a node server on the Mac takes its connector only from a handout it judged (\(Platform.ChildProof.flag)), never one it inherited"
    }

    private static func refuse(_ code: Int32, _ why: String) -> Never {
        Platform.Stdio.error("vibeswitcher-server: not started: \(why)\n")
        exit(code)
    }
}
