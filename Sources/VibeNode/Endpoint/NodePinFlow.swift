import Foundation
import VibeCore

/// `vibeswitcher nodes pin -- <the sudo line>` (the two-node design, "The root helper": "The caller does the rest,
/// unprivileged"): the line is checked to be exactly a trust helper's, run on the caller's terminal (sudo asks the
/// password, the helper shows its proposal on `/dev/tty` and takes `yes`), and after the helper's own word the node is
/// asked to read the trust again. Two things are reported apart: what is durable (**the helper's word**, the generation
/// it wrote) and what the node saw (**the node's observation**: the link closed, or not seen yet). The helper executes
/// nothing after writing; this caller holds no privilege.
public enum NodePinFlow {
    public struct Refused: Error, Equatable, CustomStringConvertible {
        public var description: String
        public init(_ description: String) { self.description = description }
    }

    public enum Change: Equatable, Sendable {
        case add(NodePin)
        case remove(String)
        /// Linuxhost's others (`--reads`, `--block`, `--unblock`): the helper's own to judge.
        case other(String)
    }

    /// A checked line: what is run, word for word, and what it changes.
    public struct Line: Equatable, Sendable {
        public var arguments: [String]
        public var change: Change
        public var from: UInt64
    }

    public static let sudo = "/usr/bin/sudo"
    /// Linuxhost's helper, where the setup line published it.
    public static let linuxHelper = EndpointSetup.toolFolder + "/vibeswitcher-trust"

    /// The words after `--`, taken only when they are exactly `sudo -k <this system's helper> <one change> --from <n>`:
    /// the helper at its fixed root-owned path, never another program, an option of sudo's, or a second command.
    public static func parse(_ words: [String], helper: String, linux: Bool) -> Result<Line, Refused> {
        let form = "sudo -k \(helper) --add '<node line>' --from <generation> (or --remove <stable id>)"
        guard words.count == 7, words[0] == "sudo", words[1] == "-k", words[5] == "--from" else {
            return .failure(Refused("`nodes pin --` takes exactly the line a node shows: \(form)"))
        }
        guard words[2] == helper else { return .failure(Refused("`nodes pin` runs only this system's trust helper, \(helper): not \(ConfigSeal.inert(words[2], limit: 120))")) }
        guard let from = MacTrustHelper.number(words[6]) else { return .failure(Refused("--from takes the trust file's generation, a number")) }
        let change: Change
        switch words[3] {
        case "--add":
            guard let pin = NodePin(line: words[4]) else {
                return .failure(Refused("--add takes the other node's line exactly as its `vibeswitcher nodes show` prints it: node <64 hex> <stable id> <name>"))
            }
            change = .add(pin)
        case "--remove":
            guard TrustFile.isStableID(words[4]) else { return .failure(Refused("--remove takes the peer's stable id")) }
            change = .remove(words[4])
        case "--reads" where linux && ["on", "off"].contains(words[4]):
            change = .other("reads \(words[4])")
        case "--block" where linux && TrustFile.isStableID(words[4]), "--unblock" where linux && TrustFile.isStableID(words[4]):
            change = .other("\(words[3].dropFirst(2)) \(words[4])")
        default:
            return .failure(Refused("`nodes pin --` takes exactly the line a node shows: \(form)"))
        }
        return .success(Line(arguments: [sudo, "-k", helper] + Array(words[3...]), change: change, from: from))
    }

    public struct Seams {
        /// Runs the checked line on the caller's terminal and gives its exit status and what it wrote on stdout.
        public var run: ([String]) -> (status: Int32, output: String)?
        /// Asks the node to read the trust again (`network.peer` with `reload`), or says why it couldn't be asked.
        public var reload: () -> Result<WireKinds.NetworkPeer.Result, Refused>
        /// A look after the first, with no reload (`network.peer` alone); nil: `reload` again.
        public var read: (() -> Result<WireKinds.NetworkPeer.Result, Refused>)?
        public var now: () -> Date = { Date() }
        /// How many times the node is asked while a removed peer's link is still up, or a pinned one's isn't yet, and
        /// the wait between.
        public var looks = 10
        public var pause: () -> Void = { usleep(500_000) }

        public init(run: @escaping ([String]) -> (status: Int32, output: String)?, reload: @escaping () -> Result<WireKinds.NetworkPeer.Result, Refused>) {
            self.run = run
            self.reload = reload
        }
    }

    /// A node's own words for the terminal, line by line: each line made inert on its own, so a line to run (a need's
    /// last line: Tailscale's copy line) stays a line of its own, whole, and is never glued to the sentence before it.
    public static func shown(_ text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: true).map { ConfigSeal.inert(String($0), limit: .max) }
    }

    /// `HH:MM:SS`, the caller's local time.
    public static func clock(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        return String(format: "%02d:%02d:%02d", parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
    }

    /// Runs `line`, then the reload, and says what happened: the lines to print, and the exit status (the helper's own
    /// when it changed nothing; 0 once the change is durable, whatever the node has seen of it yet).
    public static func run(_ line: Line, seams: Seams) -> (status: Int32, lines: [String]) {
        guard let ran = seams.run(line.arguments) else { return (1, ["couldn't run \(sudo): nothing changed"]) }
        let written = ran.output.split(separator: "\n").compactMap { MacTrustHelper.written(String($0)) }.last
        guard ran.status == 0, let written else {
            return (ran.status == 0 ? 1 : ran.status, ["the helper wrote nothing: the trust is unchanged"])
        }
        var lines: [String]
        switch line.change {
        case .add(let pin): lines = ["pin durable: generation \(written.generation) (\(pin.name))"]
        case .remove: lines = ["removal durable: generation \(written.generation)"]
        case .other(let what): lines = ["\(what) durable: generation \(written.generation)"]
        }
        var removed: String?
        if case .remove(let id) = line.change { removed = id }
        let later = removed == nil ? "the node reads it within 30 s" : "the node drops it within 30 s"
        var look = 0
        while true {
            look += 1
            switch look == 1 ? seams.reload() : (seams.read ?? seams.reload)() {
            case .failure(let why):
                lines.append("\(later) (the reload wasn't taken: \(why.description))")
                return (0, lines)
            case .success(let result):
                guard result.generation.map(UInt64.init(clamping:)) == written.generation else {
                    let has = result.generation.map { "it has generation \($0)" } ?? result.trust ?? "it reads no trust file"
                    lines.append("the node hasn't read generation \(written.generation): \(has). It looks again every 30 s; if `vibeswitcher nodes show` says the same after a minute, its trust is failing.")
                    return (0, lines)
                }
                switch line.change {
                case .remove(let id):
                    if result.peer?.id == id, result.peer?.reachable == true {
                        if look < seams.looks { seams.pause(); continue }
                        lines.append("the link isn't seen closed yet: \(later)")
                    } else {
                        lines.append("link closed at \(clock(seams.now()))")
                    }
                case .add(let pin):
                    if result.peer?.id == pin.stableID, result.peer?.reachable == true {
                        lines.append("linked with \(pin.name) at \(clock(seams.now()))")
                    } else if look < seams.looks {
                        // The dial and its proofs take a moment after the reload: looked at again before saying no.
                        seams.pause()
                        continue
                    } else {
                        lines.append("the node read it: no link with \(pin.name) yet (it comes up once \(pin.name) has pinned this node too; vibeswitcher nodes show says when)")
                    }
                case .other:
                    lines.append("the node read it")
                }
                return (0, lines)
            }
        }
    }
}

extension NodePinFlow {
    /// The real `run`: the line as a child on the caller's own terminal (its stdin and stderr; sudo's prompt and the
    /// helper's proposal are on `/dev/tty`), its stdout read here and passed on as it comes. Nil when it couldn't start.
    public static func onTerminal(_ arguments: [String]) -> (status: Int32, output: String)? {
        var fds: [Int32] = [-1, -1]
        guard let program = arguments.first, Sys.pipeClosedOnExec(&fds) == 0 else { return nil }
        var spawn = Platform.Spawn(executable: program, arguments: arguments)
        spawn.stdout = .descriptor(fds[1])
        let started = spawn.start()
        Sys.close(fds[1])
        guard case .success(let pid) = started else {
            Sys.close(fds[0])
            return nil
        }
        var output = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = chunk.withUnsafeMutableBytes { Foundation.read(fds[0], $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            output.append(contentsOf: chunk[..<count])
            Platform.Stdio.output(String(decoding: chunk[..<count], as: UTF8.self))
        }
        Sys.close(fds[0])
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 { if errno != EINTR { return nil } }
        let signal = status & 0x7f
        return (signal == 0 ? (status >> 8) & 0xff : 128 + signal, String(decoding: output, as: UTF8.self))
    }

    /// The trust file's generation for a new line's `--from`: 0 only when the file is absent; refused when it is there
    /// and gives no trust (the helper would refuse the edit too).
    public static func generation(side: TrustFile.Side, uid: uid_t = getuid(), base: String = "/",
                                  owner: @escaping @Sendable (String, uid_t) -> uid_t = { $1 }) -> Result<UInt64, Refused> {
        let path = TrustFile.components(side: side, uid: uid).reduce(base == "/" ? "" : base) { $0 + "/" + $1 }
        var found = stat()
        if lstat(path, &found) != 0, errno == ENOENT { return .success(0) }
        switch TrustReader(side: side, uid: uid, base: base, owner: owner).read() {
        case .success(let file): return .success(file.generation)
        case .failure(let why): return .failure(Refused(why.description))
        }
    }
}
