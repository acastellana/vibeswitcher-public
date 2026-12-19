import Foundation

/// `vs-show` (Resources/bin/vs-show, through the tool server's filing mode; the errands design's slice 1a, "show, in
/// memory"): a session shows the user text it wrote, on its own node, for 30 minutes. The text comes from a file or
/// standard input, never the command line (every process of the user's can read another's arguments).
///
/// In order, and nothing of the next before the last passed:
/// 1. the gate: this build's (`ShowGate.reviewed`), then the node's (`show.file` asking only `gate`, which reads no file),
///    before any input is read, any stamp made or any file written;
/// 2. every request goes to the server the session host says it runs, the host being the one this session descends from
///    (`ErrandFiling.serverCheck`, `hostsServer`): no stamp to a listener that took either socket's name;
/// 3. the request is written (version 1, closed), the host stamps its bytes for this process's session as a `show` stamp
///    (its id, a nonce, the host's clocks: the server takes it once, fresh), and the pair is published whole: written in a
///    private `shows/.<id>.partial/`, then that folder renamed to `shows/<id>/` at once;
/// 4. `show.file` is sent; anything but `shown` and the pair is this filer's to remove, wherever it is.
///
/// The session is told `shown` or one fixed refusal, never more: no id to ask after, nothing about any page.
public enum ShowFiling {
    public static let usage = """
        usage: vs-show [FILE]

        Shows the user text you wrote, on this node's pages, for 30 minutes. FILE (or standard input) is one JSON object:
          {"title": "…", "blocks": [{"text": "…", "caption": "…"}]}
        with a title of 200 bytes at most and 1 to 4 blocks of 8 KiB each (a caption of 200 bytes at most, optional).
        Nothing comes back from the user: you are told only that it was shown, or why not. A worker or verifier tells its
        lead instead. Exit status: 0 shown, 1 refused (or its outcome unknown), 2 usage.
        """

    /// What the filer says while shows are off (the node's `Shows.Refusal.off`).
    public static let offWords = "showing sessions' text is off on this node"
    /// The most of FILE or standard input read.
    public static let inputBytes = 128 * 1024
    /// The most a request file may be (the node's `ShowRequest.fileBytes`).
    public static let fileBytes = 64 * 1024

    /// `<root>/shows/` (the node's `Shows.folder`).
    public static func folder(root: URL) -> URL { root.appendingPathComponent("shows", isDirectory: true) }

    /// A show stamp's digest of its request's bytes (the node's `Shows.digest`): its own domain.
    public static func digest(_ bytes: Data) -> String { WalletStamp.digest(Data("vibeswitcher-show\0".utf8) + bytes) }

    /// The session host's vault as the filer reaches it (round seven's finding 3): every call (which session this process
    /// runs in, the stamp) goes only to the process at the host's socket that is this process's own session host
    /// (`ErrandFiling.hostCheck`: the host its session's environment names, and one of its ancestors), checked on each
    /// connection, so a process that took the host's socket after the gate's probe is sent nothing and answers nothing.
    public static func hostVault(socket: String = VibePaths.hostSocket.path,
                                 hostPID: @escaping @Sendable () -> pid_t? = { ErrandFiling.sessionHostPID() },
                                 ancestors: @escaping @Sendable () -> [pid_t] = { ErrandFiling.ancestors() }) -> LeadVault {
        LeadVault(folder: VibePaths.root.appendingPathComponent("lead", isDirectory: true)) { request in
            try HostCall.vault(request, socket: socket, peer: { pid in ErrandFiling.hostCheck(pid: pid, hostPID: hostPID, ancestors: ancestors) })
        }
    }

    /// The most of a diagnostic printed: every word that came from outside the filer (the host's, the server's, a
    /// listener's) is printed on one line, inert (`ConfigSeal.inert`: no break, control, escape or bidi control).
    public static let diagnosticCharacters = 400

    struct Refusal: Error, CustomStringConvertible {
        var description: String
        init(_ description: String) { self.description = description }
    }

    /// `vs-show …`: what to print and the exit status. `reviewed`: this build's shows' review (a test's seam); `input`:
    /// standard input; `read`: a file; `ask`: one request to the node's server; `published`: a test's look between the
    /// publish and the send.
    public static func run(_ arguments: [String], vault: LeadVault, root: URL = VibePaths.root, now: Date = Date(), reviewed: Bool = ShowGate.reviewed,
                           input: () -> Data? = { FileHandle.standardInput.readData(ofLength: ShowFiling.inputBytes + 1) },
                           read: (String) -> Data? = { path in
                               guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
                               defer { try? handle.close() }
                               return try? handle.read(upToCount: ShowFiling.inputBytes + 1)
                           },
                           ask given: ((String, [String: Any]) -> Result<[String: Any], PluginAsk.Refusal>)? = nil,
                           serverPath: String = VibePaths.root.appendingPathComponent("v2/server.sock").path,
                           published: (URL) -> Void = { _ in })
        -> (status: Int32, output: String, error: String) {
        // `serverPath`: the server's socket (a test's listener); every request to it judged first by the process listening.
        let ask = given ?? { kind, args in
            PluginAsk.askServer(kind: kind, args, path: serverPath, peer: { pid in ErrandFiling.serverCheck(pid: pid, identity: { try ErrandFiling.hostsServer() }) })
        }
        if let first = arguments.first, ["help", "--help", "-h"].contains(first) { return (0, usage, "") }
        guard arguments.count <= 1, !(arguments.first?.hasPrefix("-") ?? false) else { return (2, "", usage) }
        do {
            // Off: nothing read, nothing stamped, nothing written.
            guard reviewed else { throw Refusal(offWords) }
            switch ask("show.file", ["gate": true]) {
            case .failure(let why): throw Refusal(why.description)
            case .success(let gate): guard gate["on"] as? Bool == true else { throw Refusal(offWords) }
            }
            let session: String
            do { session = try vault.walletSession().lowercased() } catch {
                throw Refusal("VibeSwitcher's session host didn't say which of its sessions this process runs in (\(error)): run it from a session VibeSwitcher started")
            }
            let source = arguments.first.map { read($0) } ?? input()
            guard let data = source else { throw Refusal(arguments.first.map { "\(ConfigSeal.inert($0, limit: 80)) can't be read" } ?? "nothing came on standard input") }
            guard data.count <= inputBytes else { throw Refusal("the show is larger than a show may be") }
            let id = UUID().uuidString.lowercased()
            let bytes = try request(data, id: id, session: session, now: now)
            guard bytes.count <= fileBytes else { throw Refusal("the show is larger than a show may be") }
            let stamp = try vault.sealErrand(session: session, digest: digest(bytes), op: .show, errand: id, nonce: ErrandStamp.newNonce())
            let shows = folder(root: root)
            let final = shows.appendingPathComponent(id, isDirectory: true)
            let partialName = ".\(id).partial"
            // Every write, the rename that publishes and the cleanup go through the staging folder's own descriptor
            // (`ShowStaging`): one that is a link to another tree, or isn't this user's alone, refuses the show before
            // anything is written.
            // Opened first: an existing staging folder is never made private here (a chmod through a link would change
            // another tree of the user's); only one that isn't there is made, new and private, then opened the same way.
            var opened = ShowStaging.open(shows)
            if case .absent = opened {
                if !FileManager.default.fileExists(atPath: root.path) { try VibePaths.ensurePrivate(root) }
                guard mkdir(shows.path, 0o700) == 0 || errno == EEXIST else { throw Refusal("the shows' folder couldn't be made (errno \(errno))") }
                opened = ShowStaging.open(shows)
            }
            guard case .opened(let staging) = opened else { throw Refusal(ShowStaging.untrustedWords) }
            // This filer's to remove unless the node said shown: a refusal, a failure, an unknown outcome, a throw after the
            // first write (the node removes a pair it read; whatever is left is this filer's, partial or published).
            var shown = false
            defer {
                if !shown { for name in [partialName, id] { ShowStaging.removePair(root: staging, name: name, id: id) } }
                close(staging)
            }
            guard mkdirat(staging, partialName, 0o700) == 0, let partial = ShowStaging.openFolder(staging, partialName) else {
                throw Refusal("the show's folder couldn't be made (errno \(errno))")
            }
            defer { close(partial) }
            // Written in place in the private folder, never under a temporary name (the folder's rename is what publishes
            // the pair whole, and a filer killed here leaves only the two names the collector knows).
            try writeNew(JSONEncoder().encode(stamp), in: partial, name: "\(id).seal")
            try writeNew(bytes, in: partial, name: "\(id).json")
            guard renameat(staging, partialName, staging, id) == 0 else { throw Refusal("the show couldn't be published (errno \(errno))") }
            published(final)
            switch ask("show.file", ["id": id]) {
            case .failure(let why) where why.unknown:
                return (1, "", "vs-show: outcome unknown: the node didn't say whether it was shown (\(ConfigSeal.inert(why.description, limit: diagnosticCharacters))). Don't show it again now.")
            case .failure(let why): throw Refusal(why.description)
            case .success(let result):
                guard result["state"] as? String == "shown" else { throw Refusal("the node answered something else") }
                shown = true
                return (0, "Shown to the user on this node's pages, for 30 minutes. Nothing comes back from them.", "")
            }
        } catch let refusal as Refusal {
            return (1, "", "vs-show: refused: \(ConfigSeal.inert(refusal.description, limit: diagnosticCharacters))")
        } catch {
            return (1, "", "vs-show: refused: \(ConfigSeal.inert("\(error)", limit: diagnosticCharacters))")
        }
    }

    /// `data` written to a new file `name` in the open folder `folder` (owner-only, never through a link, never over a
    /// file already there).
    static func writeNew(_ data: Data, in folder: Int32, name: String) throws {
        let fd = openat(folder, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Refusal("the show's file couldn't be written (errno \(errno))") }
        defer { close(fd) }
        var written = 0
        while written < data.count {
            let count = data.withUnsafeBytes { write(fd, $0.baseAddress!.advanced(by: written), data.count - written) }
            guard count > 0 else { throw Refusal("the show's file couldn't be written (errno \(errno))") }
            written += count
        }
    }

    /// The request's bytes (version 1, keys sorted) from the filer's input: one JSON object of `title` and `blocks` (each
    /// `text` and an optional `caption`), and nothing else.
    static func request(_ input: Data, id: String, session: String, now: Date) throws -> Data {
        let malformed = Refusal(#"the input isn't one JSON object of "title" and "blocks" (each "text", and "caption" if any)"#)
        guard let object = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any], Set(object.keys) == ["title", "blocks"],
              let title = object["title"] as? String, let blocks = object["blocks"] as? [Any], !blocks.isEmpty else { throw malformed }
        var written: [[String: Any]] = []
        for block in blocks {
            guard let block = block as? [String: Any], Set(block.keys).isSubset(of: ["text", "caption"]), let text = block["text"] as? String else { throw malformed }
            var kept: [String: Any] = ["text": text]
            if let caption = block["caption"] {
                guard let caption = caption as? String else { throw malformed }
                kept["caption"] = caption
            }
            written.append(kept)
        }
        let request: [String: Any] = ["version": 1, "id": id, "session": session, "created": ISO8601DateFormatter().string(from: now),
                                      "title": title, "blocks": written]
        return try JSONSerialization.data(withJSONObject: request, options: [.sortedKeys])
    }
}
