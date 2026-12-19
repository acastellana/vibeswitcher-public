import Foundation

/// `vs-errand` (Resources/bin/vs-errand, through the tool server's filing mode; the errands design's slice 1, "The seam"):
/// a session asks the user a question (`ask.user`) or shows the user text it made (`ui.show`), on its own node. It asks
/// the session host which session this process runs in, writes the request (version 1, closed: the node refuses any
/// other field), has the host stamp its bytes for that session (`LeadVault.sealErrand`: the host's facts, never the
/// filer's), writes the two files in `<root>/errands/` (a preflight's in `check/` under it, stamped under its own digest
/// so it can file nothing), and sends `errand.file`. `status` and `cancel` go on the socket with a fresh stamp each (its
/// operation, the errand's id, a nonce, the host's clock). No call waits for the user: the answer comes to this session
/// as a message from `errand`. A file a `ui.show` shows is read here, with this session's own rights.
///
/// The gate first (the review of slice 1, finding 1): this build's (`ErrandGate.reviewed`), then the node's setting (an
/// `errand.file` asking only `gate`, which reads no file), before any input is read, any stamp made or any file written.
/// And every pair this filer writes is its own to remove unless the node took it: a refused or failed filing leaves
/// nothing of the question on disk.
public enum ErrandFiling {
    public static let usage = """
        usage: vs-errand ask (--question TEXT | --question-file PATH) [--option TEXT]... [--text] [--proposal N|TEXT]
                         [--why-now TEXT] [--decide-in SECONDS] [--deadline SECONDS] [--priority low|normal|high] [--after ID] [--check]
               vs-errand show --question TEXT (--block-file PATH [--caption TEXT])... [the same options as ask]
               vs-errand status ID | vs-errand cancel ID

        Asks the user something (ask), or shows the user text you made (show), on this node. Nothing waits: the user's
        reply comes to this session as a message from errand, and it is data that approves nothing. A worker or verifier
        asks its lead instead; a lead asks with its own ask_user and may show. --check says whether it would be asked,
        filing nothing. Exit status: 0 filed (or answered), 1 refused, 2 usage.
        """

    public struct Refusal: Error, CustomStringConvertible {
        public var description: String
        public init(_ description: String) { self.description = description }
    }

    /// What the node says when whether a change was kept isn't known yet (a keep write whose vault answer was lost: the
    /// errands design's round 4, A1), and what the filer then says it is: not a refusal.
    public static let unknownWords = "whether this was kept on the node isn't known yet: don't do it again now; if it was, its outcome comes as it would have"

    /// An option as the terminal prints it (`ErrandTerminal.lines`): inert, on one line, cut at 200 characters. Filing
    /// refuses two options that print the same here (the third review's F4b), as well as two the page folds alike.
    public static func terminalOption(_ option: String) -> String { ConfigSeal.inert(option, limit: 200) }

    /// What the filer says while errands are off (the node's `Errands.offWords`).
    public static let offWords = "errands are off on this node"

    /// `<root>/errands/` (the node's `Errands.folder`).
    public static func folder(root: URL) -> URL { root.appendingPathComponent("errands", isDirectory: true) }

    /// A preflight's digest of its request's bytes (the node's `Errands.checkDigest`).
    public static func checkDigest(_ bytes: Data) -> String { WalletStamp.digest(Data("vibeswitcher-errand-check\0".utf8) + bytes) }
    /// A status or cancel stamp's digest (the node's `Errands.opDigest`).
    public static func opDigest(_ op: ErrandStamp.Op, errand: String) -> String { WalletStamp.digest(Data("errand.\(op.rawValue)\0\(errand)".utf8)) }

    /// `vs-errand …`: what to print and the exit status. `ask`: one request to the node's server (its kind and args).
    /// `reviewed`: this build's errands' review (`ErrandGate.reviewed`; a test's seam).
    public static func run(_ arguments: [String], vault: LeadVault, root: URL = VibePaths.root, now: Date = Date(), reviewed: Bool = ErrandGate.reviewed,
                           read: (String) -> Data? = { try? Data(contentsOf: URL(fileURLWithPath: $0)) },
                           ask given: ((String, [String: Any]) -> Result<[String: Any], PluginAsk.Refusal>)? = nil)
        -> (status: Int32, output: String, error: String) {
        // Every request goes to the server the host says it runs, checked before anything is sent (no stamp to a listener
        // that took the socket's name: the slice's review, finding 11).
        let ask = given ?? { kind, args in
            PluginAsk.askServer(kind: kind, args, peer: { pid in serverCheck(pid: pid, identity: { try hostsServer() }) })
        }
        guard let verb = arguments.first else { return (2, "", usage) }
        if ["help", "--help", "-h"].contains(verb) { return (0, usage, "") }
        let rest = Array(arguments.dropFirst())
        guard ["ask", "show", "status", "cancel"].contains(verb) else { return (2, "", usage) }
        do {
            // Off: nothing read, nothing stamped, nothing written.
            guard reviewed else { throw Refusal(offWords) }
            switch ask("errand.file", ["gate": true]) {
            case .failure(let why): throw Refusal(why.description)
            case .success(let gate): guard gate["on"] as? Bool == true else { throw Refusal(offWords) }
            }
            let session: String
            do { session = try vault.walletSession().lowercased() } catch {
                throw Refusal("VibeSwitcher's session host didn't say which of its sessions this process runs in (\(error)): run it from a session VibeSwitcher started")
            }
            switch verb {
            case "status", "cancel":
                guard rest.count == 1 else { return (2, "", usage) }
                let op: ErrandStamp.Op = verb == "status" ? .status : .cancel
                let stamp = try vault.sealErrand(session: session, digest: opDigest(op, errand: rest[0]), op: op, errand: rest[0], nonce: ErrandStamp.newNonce())
                guard let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(stamp)) as? [String: Any] else { throw Refusal("the stamp didn't encode") }
                switch ask("errand.\(verb)", ["stamp": object]) {
                case .failure(let why) where why.unknown:
                    return (1, "", "vs-errand: outcome unknown: the node didn't say whether the \(verb) of errand \(rest[0]) was done (\(why.description)); "
                                   + "`vs-errand status \(rest[0])` says where it is")
                case .failure(let why): throw Refusal(why.description)
                case .success(let result):
                    let data = (try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])) ?? Data()
                    return (0, String(decoding: data, as: UTF8.self), "")
                }
            case "ask", "show":
                let (request, check) = try request(rest, kind: verb == "ask" ? "ask.user" : "ui.show", session: session, now: now, read: read)
                let bytes = try JSONSerialization.data(withJSONObject: request, options: [.sortedKeys])
                guard let id = request["id"] as? String else { throw Refusal("no id") }
                let stamp = try vault.sealErrand(session: session, digest: check ? checkDigest(bytes) : WalletStamp.digest(bytes))
                let into = check ? folder(root: root).appendingPathComponent("check", isDirectory: true) : folder(root: root)
                let pair = ["\(id).seal", "\(id).json"].map { into.appendingPathComponent($0) }
                // This filer's to remove: a preflight's pair always (the node never removes one), a filing's unless the node
                // took it (a refusal, a failure, a throw after the first write: nothing of the question stays on disk).
                var taken = false
                defer { if check || !taken { for url in pair { unlink(url.path) } } }
                try VibePaths.ensurePrivate(into)
                try VibePaths.writePrivate(JSONEncoder().encode(stamp), to: pair[0])
                try VibePaths.writePrivate(bytes, to: pair[1])
                var args: [String: Any] = ["id": id]
                if check { args["check"] = true }
                let answered = ask("errand.file", args)
                if case .success = answered { taken = true }
                switch answered {
                case .failure(let why) where why.unknown && !check:
                    return (1, "", "vs-errand: outcome unknown: the node didn't say whether errand \(id) was filed (\(why.description)); if it was, "
                                   + "the user's reply comes to this session as a message from errand. Don't file it again now.")
                case .failure(let why): throw Refusal(why.description)
                case .success(let result):
                    if check { return (0, "Would be asked: \(result["would"] as? String ?? "yes"). Nothing was filed.", "") }
                    let errand = result["id"] as? String ?? id
                    return (0, "Filed errand \(errand): it waits for the user. Their reply (or that nobody answered) comes to this session as a message "
                               + "from errand; `vs-errand status \(errand)` says where it is. Don't file it again.", "")
                }
            default:
                return (2, "", usage)
            }
        } catch let refusal as Refusal {
            return (1, "", "vs-errand: refused: \(refusal.description)")
        } catch {
            return (1, "", "vs-errand: refused: \(error)")
        }
    }

    /// Why the process on the server's socket (`pid`, nil when it can't be read) isn't the server the session host says it
    /// runs (`identity`: its pid and start, the host's own record, and the host's pid), or nil. Fails closed: a pid that
    /// can't be read, a host that doesn't say, or a process that isn't that one (another, one with that pid started at
    /// another time, or one whose parent isn't that host).
    public static func serverCheck(pid: pid_t?, identity: () throws -> (pid: Int32, startTicks: UInt64, host: pid_t),
                                   link: (pid_t) -> Platform.Processes.Link? = { Platform.Processes.link($0) }) -> String? {
        guard let pid else { return "the process on VibeSwitcher's server socket can't be read: nothing was sent to it" }
        let server: (pid: Int32, startTicks: UInt64, host: pid_t)
        do { server = try identity() } catch {
            return "VibeSwitcher's session host didn't say which process its server is (\(error)): nothing was sent to the socket"
        }
        guard server.pid == pid, let running = link(pid), running.startTicks == server.startTicks, running.parent == server.host else {
            return "the process on VibeSwitcher's server socket isn't the session host's server: nothing was sent to it"
        }
        return nil
    }

    /// Which process the session host says its server is, asked over a connection to a host that is this process's own
    /// ancestor (`hostCheck`): the second review's F11. The vault client reaches the host by its socket's path and checks
    /// nothing further, so in plain mode another process of the user's that took both names could answer for the host;
    /// the host starts every session and gives it its pid, so the filer knows which ancestor is its host, and no other
    /// process of the user's can make itself that one. A filer whose host isn't that ancestor refuses, sending nothing.
    static func hostsServer(socket: String = VibePaths.hostSocket.path, hostPID: @escaping () -> pid_t? = { ErrandFiling.sessionHostPID() }) throws
        -> (pid: Int32, startTicks: UInt64, host: pid_t) {
        var host: pid_t = 0
        let reply = try HostCall.vault(.serverIdentity, socket: socket, peer: { pid in
            if let why = hostCheck(pid: pid, hostPID: hostPID) { return why }
            host = pid ?? 0
            return nil
        })
        switch reply {
        case .server(let pid, let startTicks): return (pid, startTicks, host)
        case .refused(let why): throw LeadVault.Refused(why)
        default: throw LeadVault.Refused("The session host answered something else.")
        }
    }

    /// The environment name the host gives every session its own pid under (`HostedSession.environment`).
    public static let hostPIDVariable = "VIBESWITCHER_HOST_PID"

    /// The host's pid as this process's session was given it; nil outside a session (or one started before it was given).
    public static func sessionHostPID(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> pid_t? {
        environment[hostPIDVariable].flatMap { pid_t($0) }.flatMap { $0 > 1 ? $0 : nil }
    }

    /// Why the process at the other end of the host's socket (`pid`, nil when it can't be read) isn't this process's
    /// session host, or nil: it must be exactly the host this session was started by (`hostPID`, from the session's
    /// environment, which no process outside the session sets) and one of this process's ancestors (`ancestors`: so a
    /// live process, its pid no other's). Any other ancestor isn't (the user's service manager is one, and can be made to
    /// listen on any path: the second review's F11).
    public static func hostCheck(pid: pid_t?, hostPID: () -> pid_t? = { ErrandFiling.sessionHostPID() },
                                 ancestors: () -> [pid_t] = { ErrandFiling.ancestors() }) -> String? {
        guard let pid else { return "the process on VibeSwitcher's host socket can't be read: nothing was sent to it" }
        guard let host = hostPID() else {
            return "this process doesn't say which session host started its session (\(hostPIDVariable)): start a new session; nothing was sent"
        }
        guard pid == host, ancestors().contains(pid) else {
            return "the process on VibeSwitcher's host socket isn't the session host this process runs under: nothing was sent to it"
        }
        return nil
    }

    /// This process's ancestors, its parent first, as the system tells them (never pid 1, which is everyone's), at most 64.
    public static func ancestors(link: (pid_t) -> Platform.Processes.Link? = { Platform.Processes.link($0) }) -> [pid_t] {
        var found: [pid_t] = []
        var next = getppid()
        while next > 1, found.count < 64, !found.contains(next) {
            found.append(next)
            guard let parent = link(next)?.parent else { break }
            next = parent
        }
        return found
    }

    /// The request's fields from the words after `ask` or `show`, and whether it is a preflight.
    static func request(_ words: [String], kind: String, session: String, now: Date, read: (String) -> Data?) throws -> ([String: Any], Bool) {
        var request: [String: Any] = ["version": 1, "id": UUID().uuidString.lowercased(), "session": session, "kind": kind,
                                      "created": ISO8601DateFormatter().string(from: now), "answer": "choice", "priority": "normal"]
        var options: [String] = []
        var blocks: [[String: Any]] = []
        var check = false
        var text = false
        var index = 0
        func value() throws -> String {
            index += 1
            guard index < words.count else { throw Refusal("\(words[index - 1]) needs a value") }
            return words[index]
        }
        while index < words.count {
            switch words[index] {
            case "--question": request["question"] = try value()
            case "--question-file":
                let path = try value()
                guard let data = read(path), data.count <= 2048 else { throw Refusal("\(path) isn't a readable file of 2 KiB at most") }
                request["question"] = String(decoding: data, as: UTF8.self)
            case "--option": options.append(try value())
            case "--text": text = true
            case "--proposal":
                let given = try value()
                request["proposal"] = Int(given).map { $0 as Any } ?? given
            case "--why-now": request["whyNow"] = try value()
            case "--decide-in": request["decideIn"] = Double(try value()) ?? -1
            case "--deadline": request["deadline"] = Double(try value()) ?? -1
            case "--priority": request["priority"] = try value()
            case "--after": request["after"] = try value()
            case "--check": check = true
            case "--block-file":
                let path = try value()
                guard let data = read(path), data.count <= 16 * 1024 else { throw Refusal("\(path) isn't a readable file of 16 KiB at most") }
                blocks.append(["text": String(decoding: data, as: UTF8.self)])
            case "--caption":
                guard !blocks.isEmpty else { throw Refusal("--caption follows the --block-file it captions") }
                blocks[blocks.count - 1]["caption"] = try value()
            case let other: throw Refusal("\(ConfigSeal.inert(other, limit: 40)) isn't an option of vs-errand \(kind == "ask.user" ? "ask" : "show")")
            }
            index += 1
        }
        guard request["question"] != nil else { throw Refusal("--question is needed") }
        if text || options.count < 2 { request["answer"] = "text" }
        if !options.isEmpty { request["options"] = options }
        if !blocks.isEmpty { request["blocks"] = blocks }
        return (request, check)
    }
}
