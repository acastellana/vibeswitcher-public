import Foundation
import VibeCore

extension Requests {
    // MARK: start

    /// The node runs: its start time. Starting a stopped node is the bootstrap path's step 8's, without the server.
    func start(_ request: NodeWire.Request, reply: @escaping (NodeWire.Reply) -> Void) {
        reply(.init(re: request.id, typed: WireKinds.Start.Result(running: true, serverStartedAt: NodeWire.dateText(startedAt),
                                                                   hostStartedAt: link.hostStartedAt.map(NodeWire.dateText), epoch: epoch)))
    }

    // MARK: stop

    /// EN-D6: no other state-changing request from now on; the leads ended first, and once none is live every other
    /// session; at each change of the link's list until nothing is live, any live session not yet asked to end is (a
    /// worker a lead's tool server started meanwhile, a lead that came), the leads still first. Once nothing is live
    /// (at most `stopWait`, then it says which remain) the host is asked to shut down, and the reply says what it
    /// answered (the host ends this server a moment after it accepts).
    func stop(_ request: NodeWire.Request, reply: @escaping (NodeWire.Reply) -> Void) {
        stopping = true
        engine?.stopStarting()
        let live = link.sessions.filter(\.isLive)
        let leadCount = live.filter(Self.isLead).count
        note("stop: ending \(leadCount) leads and \(live.count - leadCount) other sessions")
        let waiting = Waiting()
        func look() {
            guard !waiting.answered else { return }
            let now = link.sessions.filter(\.isLive)
            guard !now.isEmpty else {
                waiting.answered = true
                waiting.watch = nil
                return shutDown(request, ended: waiting.ended.count, reply: reply)
            }
            let leads = now.filter(Self.isLead)
            for session in leads.isEmpty ? now : leads where !waiting.ended.contains(session.id) {
                waiting.ended.insert(session.id)
                link.kill(session.id)
            }
        }
        waiting.watch = link.changes.subscribe(on: queue) { _ in look() }
        queue.asyncAfter(deadline: .now() + Self.stopWait) { [weak self] in
            guard let self, !waiting.answered else { return }
            waiting.answered = true
            waiting.watch = nil
            let remaining = self.link.sessions.filter(\.isLive).map { "\($0.tty) (\(ConfigSeal.inert($0.label, limit: 80)))" }
            self.stopping = false
            self.engine?.startAgain()
            reply(.init(re: request.id, error: .init(.refused, "sessions still live after \(Int(Self.stopWait)) s: \(remaining.joined(separator: ", "))")))
        }
        look()
    }

    private static func isLead(_ session: HostSession) -> Bool { LeadTeams.role(label: session.label) == .lead }

    // MARK: lead

    /// `lead FOLDER [--goal TEXT] [--take-head] [--replace] [--resume]` (E4): the engine's start, its outcome as the result:
    /// the project's id, the lead's session, what happened (`started`, `shown`, `waiting`), the program's absolute path
    /// (EN-D13), and notes; a refusal is `refused` with the engine's reason.
    func lead(_ request: NodeWire.Request, reply: @escaping (NodeWire.Reply) -> Void) {
        guard let folder = RequestArguments.folder(request.args?["folder"]?.string, home: home) else {
            return reply(.init(re: request.id, error: .init(.badArgs, "lead needs folder, a full path (/… or ~/…)")))
        }
        let fromPage = request.action.map { pageMarks[$0.lowercased()] != nil } ?? false
        // The Mac's `lead --init`: the server makes the first commit it approved at the Mac, then starts the lead.
        if request.args?["firstCommit"] != nil { return leadWithFirstCommit(request, folder: folder, fromPage: fromPage, reply: reply) }
        // `initialized` is the command line's word that its own `lead --init` made the repository just now: the start
        // records the repository's hooks baseline empty before anything else (`LeadEngine.startLead`), replacing the
        // accepted copies. A page never says it (the independent review of 2026-11-29, round 2): on a listed repository
        // with accepted hooks, an acting page's start with it would rewrite them, even a start refused after. Refused
        // before the engine is asked, so nothing is written; a page's own make (`project.new`) derives it from the make.
        if request.args?["initialized"] != nil, fromPage {
            return reply(.init(re: request.id, error: .init(.refused, "initialized is the command line's own (`vibeswitcher lead FOLDER --init` sets it "
                + "for the repository it just made): a page never sends it, and nothing was done")))
        }
        // A line on the project allow-list only from a terminal's `lead --allow` (a page's add returns with the passkey,
        // the security document's S13): a page's start with it is refused, naming the command.
        let allow = request.args?["allow"]?.bool == true
        if allow, fromPage {
            return reply(.init(re: request.id, error: .init(.refused, "a folder is added to the project allow-list in a terminal: "
                + Self.leadCommand(folder, home: home, initialize: !Self.inRepository(folder), allow: true))))
        }
        let goal = request.args?["goal"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        guard let engine else { return reply(.init(re: request.id, error: .init(.refused, "this server starts no leads"))) }
        let initialized = request.args?["initialized"]?.bool == true
        let (list, home, vault, scratch, queue) = (allowList, home, link.vault, root.appendingPathComponent("scratch", isDirectory: true), queue)
        // What the start needs first, off the queue (it reads the folder): a repository (F2), a line on the allow-list (F7),
        // each said with the terminal's command; the line added when a terminal's start asks for it; then the engine's start.
        DispatchQueue.global(qos: .userInitiated).async {
            let first = Self.leadNeeds(folder, initialized: initialized, allow: allow, list: list, home: home, scratch: scratch,
                                       appWrite: { paths, write in try vault.appWrite(paths, home: home, write) })
            queue.async {
                switch first {
                case .needs(let words, let command):
                    var result = WireKinds.Lead.Result(happened: "needs", session: nil, program: nil, notes: [words])
                    result.command = command
                    reply(.init(re: request.id, typed: result))
                case .refused(let why): reply(.init(re: request.id, error: .init(.refused, why)))
                case .go:
                    engine.startLead(folder: folder, goal: goal, takeHead: request.args?["takeHead"]?.bool == true,
                                     replace: request.args?["replace"]?.bool == true, resume: request.args?["resume"]?.bool == true,
                                     initialized: initialized) { outcome in
                        reply(Self.reply(request.id, folder: folder, fromPage ? engine.pageWords(outcome) : outcome))
                    }
                }
            }
        }
    }

    /// The terminal's command that starts the lead in `folder`, making it a repository first (`initialize`) and adding it
    /// to the project allow-list (`allow`), the real folder in it, shell-quoted, `~` for the home (F14: never a literal
    /// FOLDER to type).
    public static func leadCommand(_ folder: String, home: String, initialize: Bool, allow: Bool) -> String {
        "vibeswitcher lead \(ShellWord.quote(folder, home: home))" + (initialize ? " --init" : "") + (allow ? " --allow" : "")
    }

    /// What a lead's start in `folder` needs before the engine's start (2026-11-29, F2 and F7): `.needs` when the folder
    /// is in no repository (and the terminal's `--init` didn't just make one) or isn't on the allow-list (and this start
    /// didn't ask to add it), with the words and the one terminal command that does both; `.refused` when the line it would
    /// add is refused (judged before anything is made) or adding it failed; `.go` otherwise.
    public enum LeadNeeds: Equatable {
        case needs(String, command: String)
        case refused(String)
        case go
    }

    /// Whether `folder` or a folder above it holds a `.git` (a folder or a worktree's file): read from the disk, no git run.
    static func inRepository(_ folder: String) -> Bool {
        var candidate = (folder as NSString).standardizingPath
        while true {
            var info = stat()
            if lstat(candidate + "/.git", &info) == 0 { return true }
            guard candidate != "/", !candidate.isEmpty else { return false }
            candidate = (candidate as NSString).deletingLastPathComponent
        }
    }

    /// Whether the first `.git` at or above `folder` is a file (a worktree's pointer), read from the disk.
    static func inWorktree(_ folder: String) -> Bool {
        var candidate = (folder as NSString).standardizingPath
        while true {
            var info = stat()
            if lstat(candidate + "/.git", &info) == 0 { return info.st_mode & S_IFMT == S_IFREG }
            guard candidate != "/", !candidate.isEmpty else { return false }
            candidate = (candidate as NSString).deletingLastPathComponent
        }
    }

    /// `toBeMade`: `folder` isn't made yet (`project.new` judges its project's folder before it makes it with its
    /// repository): read as it will be (`NodeAllowList.resolved`), a repository, never added to here; `command` the
    /// terminal's command for it then (`newProjectCommand`), else `leadCommand`'s.
    static func leadNeeds(_ folder: String, initialized: Bool, allow: Bool, list: URL?, home: String, scratch: URL, toBeMade: Bool = false,
                          command makeCommand: ((_ initialize: Bool, _ allow: Bool) -> String)? = nil,
                          appWrite: ([String], () throws -> Void) throws -> Void) -> LeadNeeds {
        let judged = leadFirstNeeds(folder, initialized: initialized, allow: allow, list: list, home: home, scratch: scratch, toBeMade: toBeMade,
                                    command: makeCommand)
        guard judged == .go else { return judged }
        let listed = NodeAllowList.allows(folder, list: list, toBeMade: toBeMade) || (!toBeMade && inWorktree(folder))
        // Nothing is added for a folder that isn't there yet: the terminal's own start adds it once made.
        if allow, !listed, toBeMade {
            return .refused("\(NodeAllowList.shown(folder, home: home)) isn't made yet: it is added to the project allow-list once it is")
        }
        if allow, !listed, let list {
            if case .failure(let why) = NodeAllowList.add(folder, list: list, home: home, scratch: scratch, appWrite: appWrite) {
                return .refused("\(NodeAllowList.shown(folder, home: home)) wasn't added to the project allow-list: \(why)")
            }
        }
        return .go
    }

    /// `leadNeeds`' judgment alone, reading only (the folder, the list): what the start needs first, or `.go` where it
    /// needs nothing (the line `allow` asks for not added yet). The command line asks it before its typed code, so a
    /// first start says the whole line for its folder ahead, not after the code (the user guide's dead end 5,
    /// 2026-12-04); the node asks it again, and decides.
    public static func leadFirstNeeds(_ folder: String, initialized: Bool, allow: Bool, list: URL?, home: String, scratch: URL, toBeMade: Bool = false,
                                      command makeCommand: ((_ initialize: Bool, _ allow: Bool) -> String)? = nil) -> LeadNeeds {
        let repository = initialized || toBeMade || inRepository(folder)
        // A worktree (a `.git` file, not a folder): the host reads it as allowed when its repository is (`ProjectAllowList
        // .isWorktree`), which this reading doesn't follow; left to the host, never offered a line it couldn't add.
        let listed = NodeAllowList.allows(folder, list: list, toBeMade: toBeMade) || (!toBeMade && inWorktree(folder))
        let shownFolder = NodeAllowList.shown(folder, home: home)
        let shownList = list.map { NodeAllowList.shown($0.path, home: home) } ?? NodeAllowList.relative
        // The line it would add judged before anything is made, by this start or by the terminal's command.
        let refused = listed || list == nil ? nil : NodeAllowList.addRefusal(folder, home: home, scratch: scratch, assumingRepository: !repository, toBeMade: toBeMade)
        if let refused { return .refused("\(shownFolder) isn't on the project allow-list (\(shownList)), and the node won't add it: \(refused)") }
        if !repository || (!listed && !allow) {
            let command = makeCommand?(!repository, !listed) ?? leadCommand(folder, home: home, initialize: !repository, allow: !listed)
            var words: [String] = []
            if !repository { words.append("\(shownFolder) isn't a git repository yet: a lead needs one") }
            if !listed { words.append("sessions start only in folders on the project allow-list (\(shownList))") }
            let does = [toBeMade ? "makes \(shownFolder) with its first commit" : nil, !repository ? "makes its first commit" : nil,
                        !listed ? "adds it to the allow-list" : nil].compactMap { $0 }.joined(separator: ", ")
            return .needs(words.joined(separator: "; ") + ". In a terminal, `\(command)` \(does) and starts the lead", command: command)
        }
        return .go
    }

    /// A start's outcome as `lead`'s reply.
    static func reply(_ id: String, folder: String, _ outcome: LeadEngine.StartOutcome) -> NodeWire.Reply {
        func result(_ happened: String, session: UUID?, program: String?, notes: [String]) -> NodeWire.Reply {
            .init(re: id, typed: WireKinds.Lead.Result(happened: happened, session: session.map { NodeIds.session(host: $0) }, program: program,
                                                       notes: notes))
        }
        switch outcome {
        case .started(let session, let program, let notes): return result("started", session: session, program: program, notes: notes)
        case .shown(let session, let notes): return result("shown", session: session, program: nil, notes: notes)
        case .waiting: return result("waiting", session: nil, program: nil, notes: ["the start goes on once the server's link to its host is welcomed"])
        case .refused(let why): return .init(re: id, error: .init(.refused, why))
        }
    }

    /// One wait of `stop`'s, on `queue`: whether it was answered, its watch of the link's changes, and the sessions
    /// it asked to end.
    final class Waiting: @unchecked Sendable {
        var answered = false
        var watch: Subscription?
        var ended: Set<UUID> = []
    }

    /// Nothing is live: the host is asked to shut down, and the reply says what it answered. Accepted, the host ends
    /// this server 0.1 s later, so the reply goes at once (should it not get out in time, the command line finds the
    /// node gone and says so). Refused (a session started meanwhile) or unanswered, `stop` is refused with the host's
    /// reason and requests are taken again.
    private func shutDown(_ request: NodeWire.Request, ended: Int, reply: @escaping (NodeWire.Reply) -> Void) {
        note("stop: \(ended) sessions ended; asking the host to shut down")
        let ask = shutdown
        let records = recordsWritten ?? { [engine] in engine?.recordsWritten() }
        DispatchQueue.global().async { [weak self] in
            // What a keystroke asked written (the Run-card shells typed into) is on disk before the host ends this
            // server: the next one's tidier reads it (`LeadEngine.recordsWritten`, bounded).
            records()
            let answer = ask()
            guard let self else { return }
            self.queue.async {
                guard case .ok? = answer else {
                    self.stopping = false
                    self.engine?.startAgain()
                    let why: String = { if case .error(let message)? = answer { return message } else { return "it didn't answer" } }()
                    self.note("stop: the host refused to shut down: \(why)")
                    return reply(.init(re: request.id, error: .init(.refused, "\(ended) sessions ended, but the host refused to shut down: \(ConfigSeal.inert(why, limit: .max))")))
                }
                reply(.init(re: request.id, typed: WireKinds.Stop.Result(sessionsEnded: ended, host: "shutting down")))
                self.note("stop: the host accepted; it ends this server")
            }
        }
    }
}
