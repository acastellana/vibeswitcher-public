import Foundation
import VibeCore

/// `vibeswitcher start`, `stop` and `status` on the Mac, as the user's LaunchAgent (the node on the Mac's design, "The
/// LaunchAgent: start, stop and status"), with every step injected: the command line wires `Steps` for the user's node
/// (`Place.user`, refused before it by `NodeSystem.macUnbuilt`), and the tests give a scratch label, plist folder and
/// data root, a scratch record, and this Mac's real `launchctl`.
public struct MacAgent {
    /// What `launchctl` printed and its exit status.
    public struct Ran: Equatable, Sendable {
        public var status: Int32
        public var output: String
        public init(status: Int32, output: String) {
            self.status = status
            self.output = output
        }
    }

    /// The node's host as its socket showed it: the connection's audit token running a host the record pins.
    public struct Host: Equatable, Sendable {
        /// The record's build whose host its running code is.
        public var commit: String
        public var pid: pid_t
        public var startedAt: Date?

        public init(commit: String, pid: pid_t, startedAt: Date?) {
            self.commit = commit
            self.pid = pid
            self.startedAt = startedAt
        }
    }

    /// What is at the node's host socket, for the job's pid.
    public enum Seen: Equatable, Sendable {
        /// The node's host, by token and code.
        case host(Host)
        /// Nothing takes a connection there: why.
        case nothing(String)
        /// Something that isn't the node's host: why.
        case other(String)
    }

    /// What the node's server said of `stop` (`Steps.serverStop`).
    public enum ServerStop: Equatable, Sendable {
        /// It took the stop: the leads and every session end, and the host shuts down, in order.
        case stopped
        /// It answered and refused, or its answer couldn't be read: why, in the user's words.
        case refused(StartRefusal)
        /// No server answered: why.
        case none(String)
    }

    /// What asking the node's server for `status` came to, before a stop.
    public enum ServerSeen: Equatable, Sendable {
        /// It answered, and runs this many sessions (`host.liveSessions`).
        case answered(sessions: Int)
        /// It answered, runs this many sessions, and its host's vault answers none of its calls (`host.vaultUnanswered`):
        /// it can record nothing, so it can't take a stop (2026-12-06). Why, in its words.
        case unrecording(sessions: Int, why: String)
        /// It answered and refused, or its answer couldn't be read: why. Nothing is stopped then.
        case refused(StartRefusal)
        /// Nothing answered as the node's server (nothing listens, no hello, a listener that fails the server check): why.
        case none(String)
    }

    public struct Steps {
        /// Runs `/bin/launchctl` with these arguments (the place's `launchctl` first); nil when it couldn't run.
        public var launchctl: ([String]) -> Ran?
        /// The node's root-owned record (`NodePins.read`).
        public var pins: () -> Result<NodePins, NodePins.Refused>
        /// A file's cdhash for this Mac's slice (`Platform.CodeIdentity.cdhash(atPath:)`).
        public var cdhashOf: (String) -> Data?
        /// What is at `socket` for the job's process `pid`, checked against `builds` (`MacAgent.see`).
        public var see: (_ socket: String, _ pid: pid_t, _ builds: [NodePins.Build]) -> Seen
        /// Says a line to the user.
        public var say: (String) -> Void
        /// `stop`'s confirmation, `what` shown (the typed code); a failure stops nothing.
        public var confirm: (_ what: String) -> Result<Void, StartRefusal>
        /// The server's own stop, `what` shown, asked under the rule the other commands use (the typed code, or the Mac's
        /// dialog), and its answer.
        public var serverStop: (_ what: String) -> ServerStop
        /// A process's children, by pid and start (`Platform.Processes.children` and `link`).
        public var children: (pid_t) -> [Platform.Processes.Link]
        /// The process `link` names still runs (the same pid and start).
        public var alive: (Platform.Processes.Link) -> Bool
        /// No process holds the lock at this path.
        public var lockFree: (String) -> Bool
        /// How long a start waits for its host, and a stop for its processes to go.
        public var patience: TimeInterval
        public var now: () -> Date
        /// Between two looks.
        public var pause: () -> Void
        /// A process's command line as the kernel gives it to its user (`Platform.Processes.arguments`).
        public var arguments: (pid_t) -> [String]
        /// The job for a build of the record, as `start` writes its plist (the user's node: `NodeAgent.Job.node`, a checked
        /// node's command line; a test's scratch job: its own), `RunAtLoad` as `start` without `--at-login` writes it;
        /// nil for a build it has none for.
        public var job: (NodePins.Build) -> NodeAgent.Job?
        /// Every process in these POSIX sessions, by pid and start (`Platform.Processes.allPids`, `getsid`).
        public var inSessions: (Set<pid_t>) -> [Platform.Processes.Link] = MacAgent.processes(inSessions:)
        /// Marks the stop a bootout is about to make of the host `host` (its pid, launchd's word; 0 when none runs):
        /// `StopMarker.write` in the node's root, so that host's SIGTERM notice stays silent for the owner's own command.
        public var markStop: (_ root: String, _ host: pid_t) -> Void = { StopMarker.write(root: $0, host: $1) }
        /// An authenticated node vault for the plist writer and the home its book watches.
        /// The CLI has no such connection, so its writes wait for the user's accept.
        var plistVault: (home: String, vault: LeadVault)?
        /// The node's server asked for `status` (its `host.liveSessions`: the host's own welcome lists only the sessions
        /// its caller may end, none for the command line).
        public var server: () -> ServerSeen
        /// The Mac's own ask (Touch ID or the login password, its dialog naming `what`) before `stop` unloads a node whose
        /// server can't record the stop (`ServerSeen.unrecording`, or its stop refused as not recorded); a failure stops
        /// nothing. The command line's: `Platform.Approval`; a test's: its own. Refuses by default.
        public var unloadConfirm: (_ what: String) -> Result<Void, StartRefusal> = { _ in
            .failure(StartRefusal("nothing asks the Mac here: nothing was stopped", exitCode: 1))
        }
        /// The session id (`VIBESWITCHER_SESSION`) in a process's environment, where it can be read.
        public var sessionID: (pid_t) -> String? = MacAgent.sessionID(of:)
        /// The user's processes carrying one of these session ids (`SessionStrays.carrying`), by pid and start.
        public var carrying: (Set<String>) -> [Platform.Processes.Link] = MacAgent.carrying
        /// The file a process runs (`Platform.Processes.executable`: the kernel's path of its image).
        public var executable: (pid_t) -> String? = Platform.Processes.executable
        /// The code a process runs now, as the kernel holds it (`Platform.CodeIdentity.running`): its cdhash, and
        /// whether it is valid, hardened and not debuggable. For a host that takes no connection (`holding`).
        public var code: (pid_t) -> (cdhash: Data, hardened: Bool)? = Platform.CodeIdentity.running
        /// A process by its pid and start (`Platform.Processes.link`); nil when there is none.
        public var link: (pid_t) -> Platform.Processes.Link? = Platform.Processes.link

        public init(launchctl: @escaping ([String]) -> Ran?, pins: @escaping () -> Result<NodePins, NodePins.Refused>,
                    cdhashOf: @escaping (String) -> Data?,
                    see: @escaping (_ socket: String, _ pid: pid_t, _ builds: [NodePins.Build]) -> Seen,
                    say: @escaping (String) -> Void, confirm: @escaping (_ what: String) -> Result<Void, StartRefusal>,
                    serverStop: @escaping (_ what: String) -> ServerStop, children: @escaping (pid_t) -> [Platform.Processes.Link],
                    alive: @escaping (Platform.Processes.Link) -> Bool, lockFree: @escaping (String) -> Bool,
                    patience: TimeInterval = 30, now: @escaping () -> Date = Platform.Clock.steadyDate, pause: @escaping () -> Void = { usleep(50_000) },
                    arguments: @escaping (pid_t) -> [String] = Platform.Processes.arguments,
                    job: @escaping (NodePins.Build) -> NodeAgent.Job? = { _ in nil }, server: @escaping () -> ServerSeen = { .none("no server is asked") }) {
            self.launchctl = launchctl
            self.pins = pins
            self.cdhashOf = cdhashOf
            self.see = see
            self.say = say
            self.confirm = confirm
            self.serverStop = serverStop
            self.children = children
            self.alive = alive
            self.lockFree = lockFree
            self.patience = patience
            self.now = now
            self.pause = pause
            self.arguments = arguments
            self.job = job
            self.server = server
        }
    }

    public let place: NodeAgent.Place
    public let steps: Steps

    public init(place: NodeAgent.Place, steps: Steps) {
        self.place = place
        self.steps = steps
    }

    /// `start` for `job`, the build `build` of the record in `folder` (`<builds>/<commit>`), in the design's order: the
    /// record pins the build and its files; a job of the label already there (the node's host: it runs already; another
    /// program: refused, left alone; loaded and not running: unloaded); the plist written when there is none, else
    /// checked; `launchctl getenv` refusing a loader variable; then `bootstrap` (and `kickstart`), and the wait for the
    /// host by token and code. Every refusal after the load boots out what it loaded.
    public func start(_ job: NodeAgent.Job, build: NodePins.Build, folder: String,
                      unlock: ((NodePins.Build, pid_t) -> StartRefusal?)? = nil) -> Result<String, StartRefusal> {
        let pins: NodePins
        switch steps.pins() {
        case .failure(let why): return .failure(StartRefusal("the node's record can't be read: \(why.description); nothing was started", exitCode: 1))
        case .success(let read): pins = read
        }
        guard pins.builds.contains(build) else {
            return .failure(StartRefusal("the node's record doesn't pin build \(build.commit): nothing was started", exitCode: 1))
        }
        if let why = filesRefusal(build, folder: folder) { return .failure(StartRefusal("\(why): nothing was started", exitCode: 1)) }
        // A job launchd has switched off can't be bootstrapped (and `--at-login`'s RunAtLoad true would never run).
        if disabled() == true {
            return .failure(StartRefusal("\(Self.disabledCause(place.target)); nothing was written or started", exitCode: 1))
        }
        // A job of the label already there, judged by launchd's whole word (the design's "The re-check's round"), a
        // switched one's too (`switched`).
        switch judge(candidates(pins.builds), switchedFrom: pins.builds) {
        case .notLoaded: break
        case .notOurs(let why):
            return .failure(StartRefusal("a job labelled \(place.label) is loaded that isn't the node's: \(why); it was left as it is", exitCode: 77))
        case .ours(let printed, let loaded, let onDisk):
            if let pid = printed.pid {
                if let unlock {
                    let seen = steps.see(place.socket, pid, pins.builds)
                    if let waiting = recordToUnlock(seen, pid: pid, loaded: loaded.build, targets: [build]) {
                        if let why = unlock(waiting.build, pid) { return .failure(why) }
                        let deadline = steps.now().addingTimeInterval(steps.patience)
                        while true {
                            if case .host = steps.see(place.socket, pid, pins.builds) { break }
                            guard steps.now() < deadline else {
                                return .failure(StartRefusal("The node did not unlock. Run this build's vibeswitcher start in Terminal and check its startup log.", exitCode: 77))
                            }
                            steps.pause()
                        }
                        if waiting.use == .resume { return switched(to: build, folder: folder) }
                    }
                }
                switch node(pid, builds: pins.builds, loaded: loaded, onDisk: onDisk, stale: unlock != nil) {
                case .success(let host):
                    // `--at-login` or `--no-at-login` on a running node: its file's `RunAtLoad` rewritten for the next
                    // login (launchd reads it then); the running job is left as it is.
                    if onDisk.build == build, onDisk.job.atLogin != job.atLogin {
                        if let why = replacePlist(with: job) {
                            return .failure(StartRefusal("the node runs, and its agent's file couldn't be rewritten to \(job.atLogin ? "start" : "not start") it at login: \(why)", exitCode: 1))
                        }
                        return .success(say("the node runs already: \(Self.describe(host)); from the next login it \(job.atLogin ? "starts at login" : "no longer starts at login")"))
                    }
                    if onDisk.build != build, onDisk.job.atLogin != job.atLogin {
                        return .success(say("the node runs already: \(Self.describe(host)); its agent's file is build \(String(onDisk.build.commit.prefix(12)))'s, "
                                            + "so whether it starts at login wasn't changed: run that build's start to change it"))
                    }
                    return .success(say("the node runs already: \(Self.describe(host))"))
                case .failure(let why):
                    return .failure(StartRefusal("a job labelled \(place.label) runs pid \(pid), which isn't the node's host: \(why.text); it was left as it is", exitCode: 77))
                }
            }
            // The agent's own job, not running: unloaded, so the plist checked below is what launchd loads.
            if let why = bootout() { return .failure(why) }
        }
        for name in NodeAgent.refusedManagerNames {
            if let ran = steps.launchctl(["getenv", name]), ran.status == 0, !ran.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .failure(StartRefusal("the user's launchd gives every job \(name) (launchctl setenv): `launchctl unsetenv \(name)` first; nothing was started", exitCode: 1))
            }
        }
        // The folder launchd opens the job's stderr in, made private on a first install and checked, before anything
        // is written or loaded (the switch-on review's "First install and logs").
        if let why = dataRootRefusal(job) { return .failure(why) }
        // The plist checked, its descriptor held: what launchd reads next must be this file, unchanged (the review's I1).
        let held: HeldPlist
        switch writtenPlist(job, replaces: pins.builds.first == build ? .anyBuilds : .thisBuilds(installed: pins.builds.first?.commit)) {
        case .failure(let why): return .failure(why)
        case .success(let checked): held = checked
        }
        defer { Sys.close(held.fd) }
        // A bootstrap that failed with an answer loaded nothing of this start's: what is there (another start's job, a
        // login's) is left alone. One that didn't finish (no answer within its limit, or ended by a signal) may have loaded
        // start's own job: judged, and booted out when it is start's (the final re-check's note E).
        let bootstrapped = steps.launchctl(["bootstrap", place.domain, place.plistPath])
        guard let bootstrapped, bootstrapped.status == 0 else {
            if bootstrapped == nil || (bootstrapped?.status ?? 0) >= 128 {
                let what: String
                switch judge([Candidate(build: build, job: job)], held: held.fd) {
                case .notLoaded: what = "nothing of it is loaded"
                case .ours: what = unloaded(bootout())
                case .notOurs(let why): what = "a job of the label that isn't start's is loaded (\(why)): it was left as it is"
                }
                return .failure(StartRefusal("launchctl bootstrap \(place.domain) \(ConfigSeal.inert(place.plistPath, limit: .max)) didn't finish: \(what)", exitCode: 1))
            }
            return .failure(StartRefusal("launchctl bootstrap \(place.domain) \(ConfigSeal.inert(place.plistPath, limit: .max)) failed (a job of the label may have been loaded meanwhile): nothing of it was touched", exitCode: 1))
        }
        if !job.atLogin, steps.launchctl(["kickstart", place.target])?.status != 0 {
            return .failure(StartRefusal("launchctl kickstart \(place.target) failed: \(unloaded(bootout()))", exitCode: 1))
        }
        var deadline = steps.now().addingTimeInterval(steps.patience)
        var last = "no host took a connection"
        var offered = false
        while true {
            switch judge([Candidate(build: build, job: job)], held: held.fd) {
            case .notLoaded:
                return .failure(StartRefusal("the job \(place.target) went from launchd while start waited for its host", exitCode: 1))
            case .notOurs(let why):
                // Not yet while nothing answers (launchd's transient states are placed, measured); once a host answers at
                // the socket the job is up, and a word that isn't the job's is refused now. The pid read here decides
                // only when to stop waiting, never an accept.
                if let pid = printed()?.pid, case .host = steps.see(place.socket, pid, [build]) {
                    return .failure(StartRefusal("launchd's word for the job it loaded isn't the job start wrote: \(why); \(unloaded(bootout()))", exitCode: 77))
                }
                last = why
            case .ours(let printed, _, _):
                if let pid = printed.pid {
                    switch steps.see(place.socket, pid, [build]) {
                    case .host(let host):
                        // Its code is the pinned host's; its command line and program the job's; the file launchd read the
                        // one start checked and holds, unchanged; launchd's word the job's (placed above).
                        if let why = runsTheJob(pid, job: job, switched: .no) ?? runsTheProgram(pid, job: job) ?? held.changed(place: place) {
                            return .failure(StartRefusal("the job's process (pid \(pid)) isn't the host start meant: \(why); \(unloaded(bootout()))", exitCode: 77))
                        }
                        return .success(say("the node runs: \(Self.describe(host))"))
                    case .other(let why):
                        return .failure(StartRefusal("the job's process (pid \(pid)) isn't the host start meant: \(why); \(unloaded(bootout()))", exitCode: 77))
                    case .nothing(let why):
                        last = why
                        if let unlock, !offered, recordJobPID(for: .open, build: build) == pid {
                            if let refusal = unlock(build, pid) { return .failure(refusal) }
                            offered = true
                            deadline = steps.now().addingTimeInterval(steps.patience)
                        }
                    }
                } else if printed.state == "not running", (printed.runs ?? 0) > 0 {
                    let ended = printed.lastExit ?? "it ended"
                    return .failure(StartRefusal("the node's host ended at its start (\(ended)); \(unloaded(bootout())). Its log, \(place.log), ends: \(logTail())", exitCode: 1))
                }
            }
            guard steps.now() < deadline else {
                if offered {
                    return .failure(StartRefusal("the node did not unlock its saved record. Check its startup log and run vibeswitcher start again in Terminal", exitCode: 77))
                }
                return .failure(StartRefusal("no host came within \(Int(steps.patience)) s (\(last)); \(unloaded(bootout()))", exitCode: 1))
            }
            steps.pause()
        }
    }

    /// `stop`: the job of the label judged by launchd's whole word, its host checked (another program refused and left
    /// alone); everything the host started taken at each look (its descendants, the sessions they lead, the session ids
    /// they carry); with a server that answers, its own stop asked once, by its rule, and its answer kept (refused:
    /// nothing is stopped); with none, what ends said and the typed code asked, then the bootout; then the wait until no
    /// job, none of those processes and no socket is left, or what is left named. A host that takes no connection at
    /// all (it holds with its record locked and runs no server: the switch-on of 2026-12-02, where `stop` refused it
    /// and `launchctl bootout` was needed by hand) is the node's by its job and running code (`holding`): what ends
    /// said and the typed code asked once, the look repeated, then the bootout.
    public func stop() -> Result<String, StartRefusal> {
        if notLoaded() { return .failure(StartRefusal("the node isn't running: no job labelled \(place.label) is loaded", exitCode: 69)) }
        let builds: [NodePins.Build]
        switch steps.pins() {
        case .failure(let why): return .failure(StartRefusal("the node's record can't be read: \(why.description); nothing was stopped", exitCode: 1))
        case .success(let read): builds = read.builds
        }
        let pid: pid_t
        let judged: (loaded: Candidate, onDisk: Candidate)
        switch judge(candidates(builds), switchedFrom: builds) {
        case .notLoaded:
            return .failure(StartRefusal("the node isn't running: no job labelled \(place.label) is loaded", exitCode: 69))
        case .notOurs(let why):
            return .failure(StartRefusal("a job labelled \(place.label) is loaded that isn't the node's: \(why); nothing was stopped", exitCode: 77))
        case .ours(let printed, let loaded, let onDisk):
            guard let running = printed.pid else {
                if let why = bootout() { return .failure(why) }
                removeStaleSocket()
                return .success(say("the node wasn't running (\(printed.lastExit ?? "not started")): its job was unloaded"))
            }
            pid = running
            judged = (loaded, onDisk)
        }
        let host: Host
        // The host takes no connection (it holds with its record locked, runbook 4.7c): known by the job and its code.
        var holds: String?
        // A host that switched in place whose plist wasn't rewritten yet is still the node to stop (`node`'s `stale`).
        switch node(pid, builds: builds, loaded: judged.loaded, onDisk: judged.onDisk, stale: true) {
        case .success(let seen): host = seen
        case .failure(let why):
            switch holding(pid, builds: builds, loaded: judged.loaded) {
            case .success(let held):
                host = held
                holds = why.text
            case .failure(let more):
                let text = more.text.isEmpty ? why.text : "\(why.text), and \(more.text)"
                return .failure(StartRefusal("a job labelled \(place.label) runs pid \(pid), which isn't the node's host: \(text); nothing was stopped", exitCode: 77))
            }
        }
        // Everything the host started, taken while it runs and again after the prompts, with the session ids each look
        // reads (a process that leaves its session between two looks still carries one): after the bootout its sessions
        // and server are launchd's children, outside the job's group.
        var processes: [Platform.Processes.Link] = []
        var ids = Set<String>()
        func look() {
            let found = descendants(of: pid)
            processes = Self.union(processes, found)
            ids.formUnion(found.compactMap { steps.sessionID($0.pid) })
        }
        look()
        var ordered = false
        var withoutServer: String?
        // The server answers but can't record anything in its host's vault: its sessions, and why (2026-12-06).
        var unrecording: (sessions: Int, why: String)?
        if let holds {
            // A host that takes no connection has no server child: one that answers anyway is nothing stop knows.
            guard case .none = steps.server() else {
                return .failure(StartRefusal("a job labelled \(place.label) runs pid \(pid), which isn't the node's host: \(holds), yet a server answers at the node's server's socket; "
                                             + "nothing was stopped; `launchctl bootout \(place.target)` ends the job by hand", exitCode: 77))
            }
            let what = "the node's host (pid \(host.pid), build \(host.commit)) takes no connection (\(holds)): it holds with its record locked, or is still starting, "
                + "and runs no server. stop ends it by launchd's bootout, any session it holds loses its terminal (a hangup) and ends, and \(place.label) is unloaded"
            if case .failure(let refused) = steps.confirm(what) { return .failure(refused) }
            // The same process, its code and launchd's word once more after the prompt: the bootout ends the job as it is then.
            if case .failure(let more) = holding(pid, builds: builds, loaded: judged.loaded) {
                return .failure(StartRefusal("the job's process changed while stop asked (\(more.text.isEmpty ? "it takes connections now, or something else does" : more.text)): nothing was stopped; run `vibeswitcher stop` again", exitCode: 1))
            }
            guard case .ours(let again, let still, _) = judge(candidates(builds), switchedFrom: builds), again.pid == pid, still == judged.loaded else {
                return .failure(StartRefusal("launchd's word for the job changed while stop asked: nothing was stopped; run `vibeswitcher stop` again", exitCode: 1))
            }
            look()
        } else {
            switch steps.server() {
            case .refused(let why):
                return .failure(StartRefusal("the node's server answered and refused (\(why.text)): nothing was stopped; if it is wedged, `launchctl bootout \(place.target)` ends it by hand", exitCode: why.exitCode))
            case .none(let why):
                withoutServer = why
            case .unrecording(let live, let why):
                unrecording = (live, why)
            case .answered(let live):
                let what = "stop ends the node's host (pid \(host.pid), build \(host.commit)), its server and its \(live) session\(live == 1 ? "" : "s") "
                    + "in order, through its server, and unloads \(place.label)"
                look()
                switch steps.serverStop(what) {
                case .stopped: ordered = true
                // A server of any build that couldn't record the stop (its reply's words since build 1): unloaded instead.
                case .refused(let why) where Self.unrecorded(why.text): unrecording = (live, why.text)
                case .refused(let why):
                    return .failure(StartRefusal("the node's server didn't take the stop: \(why.text); nothing was stopped", exitCode: why.exitCode))
                case .none(let why): withoutServer = why
                }
            }
        }
        if let unrecording {
            let sessions = "\(unrecording.sessions) session\(unrecording.sessions == 1 ? "" : "s")"
            _ = say("the node's server can't record anything in its host's vault (\(unrecording.why)), so it can't take the stop: stop unloads the node instead")
            if case .failure(let refused) = steps.unloadConfirm("stop the node by unloading it: its \(sessions) end") { return .failure(refused) }
            // The same job, its launchd word and its host's code once more after the ask: the bootout ends it as it is then.
            guard case .ours(let again, let still, _) = judge(candidates(builds), switchedFrom: builds), again.pid == pid, still == judged.loaded,
                  case .success = node(pid, builds: builds, loaded: judged.loaded, onDisk: judged.onDisk, stale: true) else {
                return .failure(StartRefusal("the node's job changed while stop asked: nothing was stopped; run `vibeswitcher stop` again", exitCode: 1))
            }
            look()
            if let why = bootout() { return .failure(why) }
            return waitGone(processes: processes, ids: ids, done: "the node stopped by unloading it: its host and its \(sessions) ended (their terminals hung up), and \(place.label) is unloaded")
        }
        if let why = withoutServer {
            let what = "nothing listens at the node's server's socket (\(why)): stop ends the node's host (pid \(host.pid), build \(host.commit)) by launchd's bootout, "
                + "its sessions lose their terminal (a hangup) and end, and \(place.label) is unloaded"
            if case .failure(let refused) = steps.confirm(what) { return .failure(refused) }
            look()
        }
        if let why = bootout() { return .failure(why) }
        return waitGone(processes: processes, ids: ids,
                        done: ordered ? "the node stopped: its server ended its sessions in order, the host shut down, every process of it stop could find has ended, and \(place.label) is unloaded"
                                      : "the node stopped: its host ended by launchd's bootout, every process of it stop could find has ended, and \(place.label) is unloaded")
    }

    /// Whether a server's refusal of `stop` says it couldn't record it in its host's vault (`Requests`' words, every
    /// build's): the node is unloaded instead, after the Mac's ask.
    static func unrecorded(_ text: String) -> Bool {
        // Its code and sentence's start (`Requests`, every build's): the host's own words after it are not looked at.
        text.hasPrefix("internal: not recorded in the host's vault, so not done")
    }

    /// After the bootout: the wait until no job, none of `processes` (nor of `ids`' carriers) and no socket is left, then
    /// `done` said; or what is left named.
    private func waitGone(processes: [Platform.Processes.Link], ids: Set<String>, done: String) -> Result<String, StartRefusal> {
        let deadline = steps.now().addingTimeInterval(steps.patience)
        while true {
            let left = Self.union(processes.filter(steps.alive), ids.isEmpty ? [] : steps.carrying(ids).filter(steps.alive))
            if left.isEmpty, !listening() {
                removeStaleSocket()
                return .success(say(done))
            }
            guard steps.now() < deadline else {
                let names = left.map { "pid \($0.pid)" }.joined(separator: ", ")
                return .failure(StartRefusal("\(place.label) is unloaded, but after \(Int(steps.patience)) s \(names.isEmpty ? "something still listens on \(place.socket)" : "still running: \(names)")", exitCode: 1))
            }
            steps.pause()
        }
    }

    /// `status`, from the host itself: not loaded or not running (69, with launchd's last exit), a job of the label that
    /// isn't the node's (77), or the job's host checked as `node` checks it.
    public func status() -> Result<String, StartRefusal> {
        let running = runningHost()
        if case .failure = running, let waiting = recordWaiting() {
            let message = waiting.use == .resume
                ? "The switched host is holding its sessions. Run build \(waiting.build.commit)'s vibeswitcher start in Terminal to unlock its record."
                : "the node is locked, waiting for Touch ID: its host has not opened for requests. Run vibeswitcher start in Terminal to unlock its record"
            return .failure(StartRefusal(message, exitCode: 69))
        }
        if case .failure(let why) = running, why.exitCode == 69, disabled() == true {
            return .failure(StartRefusal("\(why.text); \(Self.disabledCause(place.target))", exitCode: 69))
        }
        return running.map { say("the node runs: \(Self.describe($0))") }
    }

    /// Whether launchd has the job of the label switched off (System Settings › General › Login Items turns off the
    /// program's name there, `vibeswitcher-host`), from `launchctl print-disabled <domain>` (read only); nil when it
    /// couldn't be read or doesn't list the label. Both of launchd's spellings: `=> disabled` and `=> true`.
    public func disabled() -> Bool? {
        guard let ran = steps.launchctl(["print-disabled", place.domain]), ran.status == 0 else { return nil }
        return Self.disabled(label: place.label, in: ran.output)
    }

    static func disabled(label: String, in output: String) -> Bool? {
        for line in output.split(separator: "\n") {
            let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard words.count == 3, words[0] == "\"\(label)\"", words[1] == "=>" else { continue }
            switch words[2] {
            case "disabled", "true": return true
            case "enabled", "false": return false
            default: return nil
            }
        }
        return nil
    }

    /// What `status` and `start` say of a job launchd has switched off.
    static func disabledCause(_ target: String) -> String {
        "launchd has the job \(target) switched off (usually 'vibeswitcher-host' turned off in System Settings › General › Login Items): "
            + "turn it on there, or `launchctl enable \(target)`, then run vibeswitcher start --at-login"
    }

    /// The job loaded by launchd (at login, or a switch's) whose host waits for its record to be unlocked by a
    /// `vibeswitcher start` in Terminal: the build whose start unlocks it, and how. Nil when no host waits so (or the
    /// Mac's node isn't the checked one). Reads only: `NextStep`'s `unlock` and `status`'s refusal both say it.
    public func recordWaiting() -> (build: NodePins.Build, use: MacRecordKey.Use)? {
        guard MacRecordKey.isCheckedMacNode, case .success(let pins) = steps.pins(),
              case .ours(let printed, let loaded, _) = judge(candidates(pins.builds), switchedFrom: pins.builds),
              let pid = printed.pid else { return nil }
        return recordToUnlock(steps.see(place.socket, pid, pins.builds), pid: pid, loaded: loaded.build, targets: pins.builds)
    }

    /// The node's host as `status` finds it, said to no one: the job of the label judged by launchd's whole word, its
    /// process the node's host by the connection's audit token and running code (`node`), the build the agent's plist
    /// names. The command line's server check takes the host's pid from this (`ServerCheck`), never from `launchctl
    /// print`'s text alone, with `afterASwitch`: a host that switched in place before its plist was rewritten (between
    /// a switch's handover and its follow-up, `switched`) is taken too, as `stop` takes it; `status` doesn't.
    public func runningHost(afterASwitch stale: Bool = false) -> Result<Host, StartRefusal> {
        if notLoaded() { return .failure(StartRefusal("the node isn't running: no job labelled \(place.label) is loaded", exitCode: 69)) }
        let builds: [NodePins.Build]
        switch steps.pins() {
        case .failure(let why): return .failure(StartRefusal("the node's record can't be read: \(why.description)", exitCode: 1))
        case .success(let read): builds = read.builds
        }
        switch judge(candidates(builds), switchedFrom: builds) {
        case .notLoaded:
            return .failure(StartRefusal("the node isn't running: no job labelled \(place.label) is loaded", exitCode: 69))
        case .notOurs(let why):
            return .failure(StartRefusal("a job labelled \(place.label) is loaded that isn't the node's: \(why)", exitCode: 77))
        case .ours(let printed, let loaded, let onDisk):
            guard let pid = printed.pid else {
                return .failure(StartRefusal("the node isn't running: its job is loaded and not running (\(printed.lastExit ?? "never started"))", exitCode: 69))
            }
            switch node(pid, builds: builds, loaded: loaded, onDisk: onDisk, stale: stale) {
            case .success(let host): return .success(host)
            case .failure(let why):
                return .failure(StartRefusal("a job labelled \(place.label) runs pid \(pid), which isn't the node's host: \(why.text)", exitCode: 77))
            }
        }
    }

    /// A held receiver keeps the listener but cannot send a welcome yet. The arguments and
    /// executable select the offer. Only the Mach request can authorize its release.
    private func recordToUnlock(_ seen: Seen, pid: pid_t, loaded: NodePins.Build,
                                targets: [NodePins.Build]) -> (build: NodePins.Build, use: MacRecordKey.Use)? {
        if case .host = seen { return nil }
        if case .nothing = seen, recordJobPID(for: .open, build: loaded) == pid { return (loaded, .open) }
        guard let target = targets.first(where: { recordJobPID(for: .resume, build: $0) == pid }) else { return nil }
        return (target, .resume)
    }

    /// The canonical job before its listener is up. The Mach proof independently identifies the
    /// requesting image. During a switch the caller also pins the running job's process lifetime.
    public func recordJobPID(for use: MacRecordKey.Use, build: NodePins.Build) -> pid_t? {
        guard case .success(let pins) = steps.pins(), pins.builds.contains(build),
              case .ours(let printed, let loaded, _) = judge(candidates(pins.builds), switchedFrom: pins.builds),
              let pid = printed.pid, pid > 0 else { return nil }
        if use == .open || use == .create {
            guard loaded.build == build, runsTheJob(pid, job: loaded.job, switched: .no) == nil,
                  runsTheProgram(pid, job: loaded.job) == nil else { return nil }
        } else if use == .resume {
            guard let target = steps.job(build), runsTheJob(pid, job: target, switched: .must) == nil,
                  runsTheProgram(pid, job: target) == nil else { return nil }
        }
        return pid
    }

    /// The command line's server check's look at the node's host (`ServerCheck`): `runningHost(afterASwitch: true)`'s
    /// pid, or the line the check says, in the user's words: why the host isn't known as the node's, and what to do.
    public func serverCheckHost() -> Result<pid_t, StartRefusal> {
        switch runningHost(afterASwitch: true) {
        case .success(let host) where host.pid > 0: return .success(host.pid)
        case .success: return .failure(StartRefusal("the node's server can't be trusted: its host's pid can't be read", exitCode: 77))
        case .failure(let why):
            let remedy = why.exitCode == 69 ? "; `vibeswitcher start` starts it" : ""
            return .failure(StartRefusal("the node's server can't be trusted, because its host isn't known as the node's: \(why.text)\(remedy)", exitCode: why.exitCode))
        }
    }

    /// The switch's follow-up on the Mac (`vibeswitcher switch`, once the host handed over; item 15's owed "a switch must
    /// rewrite the plist"): the agent's plist rewritten for the build `target` (in `folder`) the host now runs, by the
    /// job start writes for it (`Steps.job`: `NodeAgent.Job.node` for the user's node), its `RunAtLoad` kept. In order:
    /// the record pins `target` and its files; launchd's word for the job of the label judged as `start` judges it (the
    /// job it loaded, a build's of the record; the plist on disk, a build's of the record); the job's process the
    /// target's host by token and code, its command line the target's job's (the keeper's flags after it when it
    /// switched in place) and its program that job's; then the plist replaced (a new file renamed over it: a reader sees
    /// the old bytes or the new, never a mix), checked as `start` checks it with its descriptor held, and launchd's word
    /// and the host looked at again. Anything unusual refuses; a refusal after the rename puts the old plist's bytes back
    /// (said whether it could). It loads and unloads nothing: launchd's job, loaded as the build the host was started as,
    /// runs on untouched whatever happens.
    public func switched(to target: NodePins.Build, folder: String) -> Result<String, StartRefusal> {
        func refused(_ why: String, _ code: Int32 = 1) -> Result<String, StartRefusal> { .failure(StartRefusal(why, exitCode: code)) }
        if notLoaded() { return refused("no job labelled \(place.label) is loaded: no plist was rewritten (`vibeswitcher start` writes the plist for the build it starts)", 69) }
        let pins: NodePins
        switch steps.pins() {
        case .failure(let why): return refused("the node's record can't be read: \(why.description); no plist was rewritten")
        case .success(let read): pins = read
        }
        guard pins.builds.contains(target) else { return refused("the node's record doesn't pin build \(target.commit): no plist was rewritten") }
        if let why = filesRefusal(target, folder: folder) { return refused("\(why): no plist was rewritten") }
        let printed: NodeAgent.Printed, loaded: Candidate, onDisk: Candidate
        switch judge(candidates(pins.builds), switchedFrom: pins.builds) {
        case .notLoaded: return refused("no job labelled \(place.label) is loaded: no plist was rewritten", 69)
        case .notOurs(let why):
            return refused("a job labelled \(place.label) is loaded that isn't the node's: \(why); it and its plist were left as they are", 77)
        case .ours(let read, let job, let disk): (printed, loaded, onDisk) = (read, job, disk)
        }
        guard let pid = printed.pid else {
            return refused("the node's job is loaded and not running (\(printed.lastExit ?? "not started")): no plist was rewritten", 69)
        }
        guard var made = steps.job(target) else { return refused("there is no job for build \(target.commit): no plist was rewritten") }
        made.atLogin = onDisk.job.atLogin
        let goal = Candidate(build: target, job: made)
        if let why = hostRuns(goal, pid: pid, builds: pins.builds, loaded: loaded) {
            return refused("the job's process (pid \(pid)) isn't build \(target.commit)'s host: \(why); the plist was left as build \(onDisk.build.commit)'s", 77)
        }
        if onDisk == goal { return .success(say("the agent's plist already names build \(target.commit): nothing to rewrite")) }
        if let why = replacePlist(with: goal.job) {
            return refused("the agent's plist couldn't be rewritten for build \(target.commit) (\(why)): it was left as build \(onDisk.build.commit)'s, and launchd's job runs on untouched")
        }
        func putBack(_ why: String) -> Result<String, StartRefusal> {
            let back = replacePlist(with: onDisk.job)
            // What is at the plist's path then isn't a plist start wrote, so no command of this program can tell the job
            // is the node's (each judges the plist): launchd's own bootout is the only way out, and it ends the sessions.
            return refused("the agent's plist was rewritten for build \(target.commit), but \(why): "
                           + (back.map { "the old one couldn't be put back (\($0)), and what is at \(ConfigSeal.inert(place.plistPath, limit: .max)) now isn't a plist "
                                + "vibeswitcher wrote, so no vibeswitcher command can tell the running job is the node's. Remove it, then end the job by hand with "
                                + "`launchctl bootout \(place.target)` (it ends the node's host and its sessions), then run `vibeswitcher start`" }
                              ?? "it was put back as build \(onDisk.build.commit)'s; launchd's job runs on untouched"), 77)
        }
        let held: HeldPlist
        switch writtenPlist(goal.job) {
        case .failure(let why): return putBack("start's check of it refused it (\(why.text))")
        case .success(let checked): held = checked
        }
        defer { Sys.close(held.fd) }
        switch judge([goal], held: held.fd, switchedFrom: pins.builds) {
        case .ours(let again, let still, let disk) where still == loaded && disk == goal && again.pid == pid: break
        case .ours: return putBack("launchd's word for the job changed meanwhile")
        case .notLoaded: return putBack("the job went from launchd meanwhile")
        case .notOurs(let why): return putBack("launchd's word for the job isn't the one it loaded with this plist: \(why)")
        }
        if let why = hostRuns(goal, pid: pid, builds: pins.builds, loaded: loaded) ?? held.changed(place: place) { return putBack(why) }
        return .success(say("the agent's plist names build \(target.commit) now: the next start runs it (launchd's job, loaded as build \(loaded.build.commit)'s, runs on untouched)"))
    }

    /// The build the command line `own` (its running code) is in the record `pins` (the row whose `cli` it is), and its
    /// folder under `prefix`: no path chooses it.
    public static func ownBuild(own: Data?, pins: Result<NodePins, NodePins.Refused>, prefix: String) -> Result<(build: NodePins.Build, folder: String), StartRefusal> {
        let record: NodePins
        switch pins {
        case .failure(let why): return .failure(StartRefusal("the node's record can't be read: \(why.description); \(NodePins.remedy)", exitCode: 1))
        case .success(let read): record = read
        }
        guard let own else { return .failure(StartRefusal("this command line's own code can't be read", exitCode: 1)) }
        guard let build = record.builds.first(where: { $0.cli == own }) else {
            return .failure(StartRefusal("this command line (\(NodePins.hex(own))) is no build's the node's record pins; \(NodePins.remedy)", exitCode: 1))
        }
        return .success((build, NodeFolders.join(prefix, build.commit)))
    }

    /// What is at `socket` for the job's process `pid` (the design's "How start knows the host is the one it meant"):
    /// the connection's audit token, its pid the job's, running (Security's dynamic check) a host of `builds`, hardened,
    /// the same process before and after the reads, and then its welcome, whose pid is the token's. Every reader is a
    /// parameter.
    public static func see(socket: String, pid: pid_t, builds: [NodePins.Build],
                           connect: (String) -> Int32? = { try? UnixSocket.connect(path: $0) },
                           token: (Int32) -> Platform.PeerToken? = Platform.Sockets.peerToken,
                           link: (pid_t) -> Platform.Processes.Link? = Platform.Processes.link,
                           runs: (Platform.PeerToken, Data) -> Bool = { Platform.CodeIdentity.runs($0, cdhash: $1) },
                           hardened: (Platform.PeerToken) -> Bool? = Platform.CodeIdentity.isHardened,
                           bound: (Platform.Processes.Link, Platform.PeerToken) -> Bool = { $0.isProcess(of: $1) },
                           welcome: (Int32) -> Welcome? = MacAgent.welcome,
                           close: (Int32) -> Void = { Sys.close($0) }) -> Seen {
        guard let fd = connect(socket) else { return .nothing("nothing takes a connection at \(socket)") }
        defer { close(fd) }
        guard let peer = token(fd) else { return .other("the process at \(socket) can't be told (no audit token)") }
        guard peer.pid == pid else { return .other("the process at \(socket) is pid \(peer.pid), not the job's process (pid \(pid))") }
        guard let first = link(pid) else { return .other("pid \(pid) can't be read") }
        guard let build = builds.first(where: { runs(peer, $0.host) }) else {
            return .other("pid \(pid) doesn't run a host the node's record pins")
        }
        guard hardened(peer) == true else { return .other("pid \(pid) doesn't run with the Hardened Runtime") }
        guard let again = link(pid), again == first, bound(again, peer) else { return .other("pid \(pid) changed while it was read") }
        guard let said = welcome(fd) else { return .other("pid \(pid) sent no welcome") }
        if let told = said.pid, told != pid { return .other("pid \(pid)'s welcome names pid \(told)") }
        return .host(Host(commit: build.commit, pid: pid, startedAt: said.startedAt))
    }

    /// Says hello on `fd` and reads the host's welcome, within 5 s; nil without one.
    public static func welcome(_ fd: Int32) -> Welcome? {
        guard let payload = try? HostCoding.encode(HostRequestEnvelope(seq: 1, request: .hello(protocolVersion: HostProtocol.version, app: "vibeswitcher"))) else { return nil }
        let frame = [UInt8](HostFrame.encode(.control, payload))
        var sent = 0
        while sent < frame.count {
            let wrote = frame[sent...].withUnsafeBytes { Platform.Sockets.send(fd, $0.baseAddress, $0.count) }
            if wrote < 0, errno == EINTR { continue }
            guard wrote > 0 else { return nil }
            sent += wrote
        }
        var decoder = HostFrameDecoder()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        let deadline = Platform.Clock.steadyDate().addingTimeInterval(5)
        while Platform.Clock.steadyDate() < deadline {
            var watched = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let woke = poll(&watched, 1, 200)
            if woke < 0, errno == EINTR { continue }
            if woke == 0 { continue }
            let got = Sys.read(fd, &chunk, chunk.count)
            if got < 0, errno == EINTR || errno == EAGAIN { continue }
            guard got > 0 else { return nil }
            decoder.append(Data(chunk[0..<got]))
            while let next = try? decoder.next() {
                guard next.kind == .control, let envelope = try? HostCoding.decode(HostEventEnvelope.self, from: next.payload) else { continue }
                if case .welcome(_, _, _, _, let pid, let startedAt) = envelope.event {
                    return Welcome(pid: pid, startedAt: startedAt)
                }
            }
        }
        return nil
    }

    /// The agent's plist as launchd prints it: the folder's links resolved (`realpath`), then the file's name.
    public static func canonicalPlistPath(_ place: NodeAgent.Place) -> String {
        guard let real = realpath(place.plistFolder, nil) else { return place.plistPath }
        defer { free(real) }
        return (String(cString: real) as NSString).appendingPathComponent("\(place.label).plist")
    }

    /// How a connection to the node's server failed, as the command line's client says it.
    public enum ConnectFailure: Equatable, Sendable {
        /// Nothing listens at the server's socket.
        case noListener(String)
        /// What listens fails the server check.
        case notTheServer(String)
        /// What listens took the connection and sent no hello, or garbage, or one too late.
        case noHello(String)
    }

    /// What a connection that failed so says of the server before a stop (the re-check's note 6): only no listener at all
    /// is no server (the typed code and the bootout follow); a listener that fails the server check, or a hello that is
    /// garbage or late, stops nothing.
    public static func serverSeen(_ failure: ConnectFailure) -> ServerSeen {
        switch failure {
        case .noListener(let why): return .none(why)
        case .notTheServer(let why): return .refused(StartRefusal("what listens isn't the node's server (\(why))", exitCode: 77))
        case .noHello(let why): return .refused(StartRefusal("the node's server sent no hello that could be read (\(why))", exitCode: 1))
        }
    }

    /// Whether `status` checks the node's host first (the user's node on the Mac, past its refusal), with `--json` too.
    public static func statusChecksHost(onTheMac: Bool, isScratch: Bool, refused: Bool, json: Bool) -> Bool {
        onTheMac && !isScratch && !refused
    }

    // MARK: Helpers

    /// The node's host in the job of the label running at `pid` (the review's I2, the job already judged ours by
    /// launchd's whole word, launchd having loaded `loaded` and the agent's plist on disk being `onDisk`): the process at
    /// the socket runs a pinned host by token and code (`see`), and that host's build must be the plist's (what the next
    /// `start` starts); then its command line that job's and its program that job's program by device and inode. Where
    /// launchd's job is another build's than the plist's (a switch's rewrite, `switched`), the process must have
    /// switched in place: the keeper's two flags follow its command line. `stale` (a stop's look, and the command line's
    /// server check between a switch's handover and its follow-up) also takes a host whose build isn't the plist's when
    /// it switched in place (keeper's flags), whatever build launchd's job and the plist are of (a switch, a second one
    /// or a rollback whose rewrite didn't happen yet), or when it runs launchd's own job (a plist another process
    /// replaced with another build's), so that `stop` and `vibeswitcher switch`, the remedy `status` names, can run.
    /// Anything else is refused, the builds named.
    func node(_ pid: pid_t, builds: [NodePins.Build], loaded: Candidate, onDisk: Candidate, stale: Bool = false) -> Result<Host, StartRefusal> {
        switch steps.see(place.socket, pid, builds) {
        case .nothing(let why), .other(let why): return .failure(StartRefusal(why))
        case .host(let host):
            guard let build = builds.first(where: { $0.commit == host.commit }) else { return .failure(StartRefusal("its build isn't the record's")) }
            let job: NodeAgent.Job
            let switched: Switched
            if build == onDisk.build {
                // The same build loaded with the other `RunAtLoad` (`--at-login` or `--no-at-login` while it ran) is
                // launchd's job as loaded, not a switch.
                (job, switched) = (onDisk.job, loaded.build == onDisk.build ? .may : .must)
            } else if stale, build == loaded.build {
                // The host runs launchd's own job (or switched back to it) while the plist names another build's.
                (job, switched) = (loaded.job, .may)
            } else if stale, var other = steps.job(build) {
                other.atLogin = onDisk.job.atLogin
                (job, switched) = (other, .must)
            } else {
                return .failure(StartRefusal("it runs build \(build.commit) while the agent's plist is build \(onDisk.build.commit)'s job, so the next start "
                                             + "would start \(onDisk.build.commit): `vibeswitcher switch \(build.commit)` rewrites the plist for the build that runs"))
            }
            if let why = runsTheJob(pid, job: job, switched: switched) ?? runsTheProgram(pid, job: job) { return .failure(StartRefusal(why)) }
            return .success(host)
        }
    }

    /// The node's host in the job of the label running at `pid` when nothing takes a connection at its socket, so no
    /// audit token says what it is (a checked node's host holding with its record locked: no listener, no server; or a
    /// host still starting): for `stop` alone, which ends launchd's job by its label, never a pid. The job was judged
    /// ours by launchd's whole word (`loaded`); then, the process pinned by its start before and after the reads: its
    /// command line launchd's job's exactly, or a pinned build's job's followed by the keeper's flags (a switched host
    /// holding its sessions), its program that job's by device and inode (`runsTheProgram`), and the code it runs now,
    /// as the kernel holds it (`Steps.code`), that build's pinned host, valid, hardened and not debuggable. Anything
    /// else is refused with why; with "" when something does take a connection there (`node`'s refusal says it).
    func holding(_ pid: pid_t, builds: [NodePins.Build], loaded: Candidate) -> Result<Host, StartRefusal> {
        guard case .nothing = steps.see(place.socket, pid, builds) else { return .failure(StartRefusal("")) }
        guard let before = steps.link(pid) else { return .failure(StartRefusal("pid \(pid) can't be read")) }
        var jobs: [(candidate: Candidate, switched: Switched)] = [(loaded, .no)]
        for build in builds {
            guard var job = steps.job(build) else { continue }
            job.atLogin = loaded.job.atLogin
            jobs.append((Candidate(build: build, job: job), .must))
        }
        guard let found = jobs.first(where: { runsTheJob(pid, job: $0.candidate.job, switched: $0.switched) == nil && runsTheProgram(pid, job: $0.candidate.job) == nil }) else {
            return .failure(StartRefusal(runsTheJob(pid, job: loaded.job, switched: .no) ?? runsTheProgram(pid, job: loaded.job) ?? "pid \(pid) runs no job of the record's"))
        }
        let build = found.candidate.build
        guard let code = steps.code(pid) else { return .failure(StartRefusal("the code pid \(pid) runs can't be read")) }
        guard code.cdhash == build.host else {
            return .failure(StartRefusal("the code pid \(pid) runs (\(NodePins.hex(code.cdhash))) isn't the host the node's record pins for build \(build.commit)"))
        }
        guard code.hardened else { return .failure(StartRefusal("the code pid \(pid) runs isn't valid and hardened, or it is being debugged")) }
        guard steps.alive(before), runsTheProgram(pid, job: found.candidate.job) == nil else {
            return .failure(StartRefusal("pid \(pid) became another process during the look"))
        }
        return .success(Host(commit: build.commit, pid: pid, startedAt: nil))
    }

    /// Why the job's process `pid` isn't `goal`'s host (the switch's target, `switched`), or nil: by token and code
    /// (`see`) a host of `goal`'s build, its command line `goal`'s job's (the keeper's flags after it unless launchd's
    /// job, `loaded`, is that build's) and its program that job's.
    func hostRuns(_ goal: Candidate, pid: pid_t, builds: [NodePins.Build], loaded: Candidate) -> String? {
        switch steps.see(place.socket, pid, builds) {
        case .nothing(let why), .other(let why): return why
        case .host(let host):
            guard host.commit == goal.build.commit else { return "it runs build \(host.commit), not \(goal.build.commit)" }
            return runsTheJob(pid, job: goal.job, switched: loaded.build == goal.build ? .may : .must) ?? runsTheProgram(pid, job: goal.job)
        }
    }

    /// Why a build's files in `folder` aren't the ones the record pins for it (its host and server, by cdhash), or nil.
    func filesRefusal(_ build: NodePins.Build, folder: String) -> String? {
        for (name, cdhash) in [(BuildInfo.host, build.host), (BuildInfo.server, build.server)] {
            let path = NodeFolders.join(folder, "bin/" + name)
            guard steps.cdhashOf(path) == cdhash else {
                return "\(ConfigSeal.inert(path, limit: .max)) isn't the \(name) the node's record pins for build \(build.commit)"
            }
        }
        return nil
    }

    /// A job `start` writes, and the build of the record it is for.
    struct Candidate: Equatable {
        let build: NodePins.Build
        let job: NodeAgent.Job
    }

    /// What launchd's word for the job of the label came to (the design's "The re-check's round": one reader).
    enum Judged {
        /// `print` said "Could not find service" (exit 113, measured): no job of the label.
        case notLoaded
        /// The whole output placed as `loaded`'s job, its plist the agent's by `lstat` and file, whose bytes on disk are
        /// `onDisk`'s job: the same, or, after a switch's rewrite (`switched`), another build's of the record.
        case ours(NodeAgent.Printed, loaded: Candidate, onDisk: Candidate)
        /// Loaded, and not placed as any job start writes (or `print` failed otherwise): why.
        case notOurs(String)
    }

    /// The jobs a job of the label may be of ours: start's for a pinned build whose bytes the agent's plist on disk is
    /// (`RunAtLoad` either way); none when the plist is another's or unreadable.
    func candidates(_ builds: [NodePins.Build]) -> [Candidate] {
        guard let data = Self.readPlist(place.plistPath) else { return [] }
        return builds.flatMap { build -> [Candidate] in
            guard let job = steps.job(build) else { return [] }
            var other = job
            other.atLogin = !job.atLogin
            return [Candidate(build: build, job: job), Candidate(build: build, job: other)]
        }.filter { NodeAgent.check(data, job: $0.job) == nil }
    }

    /// The job of the label judged by launchd's whole word against `candidates`, its plist's path then compared by
    /// `lstat` (no link followed) with the file `held` (start's descriptor) or the agent's plist, by device and inode.
    /// With `switchedFrom` (the record's builds), a word placed as none of them may be placed as another of those
    /// builds' jobs, the same `RunAtLoad`, when exactly one candidate is the plist on disk: launchd holds the job it
    /// loaded across an in-place switch, and a switch's follow-up rewrites the plist for the build it went to. What the
    /// host then must be is `node`'s to say.
    func judge(_ candidates: [Candidate], held: Int32? = nil, switchedFrom builds: [NodePins.Build] = []) -> Judged {
        guard let ran = steps.launchctl(["print", place.target]) else { return .notOurs("launchctl print couldn't run") }
        if ran.status == 113 { return .notLoaded }
        guard ran.status == 0 else { return .notOurs("launchctl print exited \(ran.status)") }
        guard !candidates.isEmpty else {
            return .notOurs("the agent's plist isn't the one start writes for any build the node's record pins (if it is an earlier install's or "
                            + "another build's: `launchctl bootout \(place.target)`, remove \(ConfigSeal.inert(place.plistPath, limit: .max)), and run `vibeswitcher start` again)")
        }
        let path = Self.canonicalPlistPath(place)
        let output = Data(ran.output.utf8)
        var first: String?
        for candidate in candidates {
            switch NodeAgent.placed(output, job: candidate.job, plistPath: path, uid: place.uid) {
            case .success(let printed):
                if let why = pathIsTheAgents(path, held: held) { return .notOurs(why) }
                return .ours(printed, loaded: candidate, onDisk: candidate)
            case .failure(let why): first = first ?? why.description
            }
        }
        // The plist's own build loaded with the other `RunAtLoad`: `start --at-login` or `--no-at-login` rewrote the file
        // while the node ran, and launchd keeps the job as it loaded it until the next load (2026-12-06).
        for disk in candidates {
            var flipped = disk.job
            flipped.atLogin = !disk.job.atLogin
            guard case .success(let printed) = NodeAgent.placed(output, job: flipped, plistPath: path, uid: place.uid) else { continue }
            if let why = pathIsTheAgents(path, held: held) { return .notOurs(why) }
            return .ours(printed, loaded: Candidate(build: disk.build, job: flipped), onDisk: disk)
        }
        if candidates.count == 1, let disk = candidates.first {
            for build in builds where build != disk.build {
                for atLogin in [disk.job.atLogin, !disk.job.atLogin] {
                    guard var job = steps.job(build) else { continue }
                    job.atLogin = atLogin
                    guard case .success(let printed) = NodeAgent.placed(output, job: job, plistPath: path, uid: place.uid) else { continue }
                    if let why = pathIsTheAgents(path, held: held) { return .notOurs(why) }
                    return .ours(printed, loaded: Candidate(build: build, job: job), onDisk: disk)
                }
            }
        }
        return .notOurs(first ?? "launchd's print isn't the job start wrote")
    }

    /// Why `path` (launchd's, already the agent's plist's text) isn't the agent's plist file, or nil: by `lstat` (no link
    /// followed) a regular file, the same device and inode as the descriptor `held` or the agent's plist by `lstat`.
    func pathIsTheAgents(_ path: String, held: Int32?) -> String? {
        var named = stat(), ours = stat()
        guard lstat(path, &named) == 0, named.st_mode & S_IFMT == S_IFREG else { return "launchd's plist \(ConfigSeal.inert(path, limit: .max)) isn't a regular file (a link, or gone)" }
        if let held {
            guard fstat(held, &ours) == 0 else { return "the plist start holds can't be read" }
        } else {
            guard lstat(place.plistPath, &ours) == 0, ours.st_mode & S_IFMT == S_IFREG else { return "the agent's plist isn't a regular file" }
        }
        guard named.st_dev == ours.st_dev, named.st_ino == ours.st_ino else { return "launchd's plist isn't the agent's plist file" }
        return nil
    }

    /// Whether a job's process may, or must, have switched in place (`runsTheJob`).
    enum Switched {
        /// Started by launchd from the job: exactly its command line.
        case no
        /// Either.
        case may
        /// Handed over in place to the job's build (launchd's job is another build's): the keeper's flags after it.
        case must
    }

    /// Why `pid` doesn't run `job`'s command line, or nil: exactly that, or, where it may have switched in place, that
    /// followed by the keeper's two flags and their numbers (a checked node's next image is started so:
    /// `NodeAgent.keeperFlags`); where it must have, only the latter.
    func runsTheJob(_ pid: pid_t, job: NodeAgent.Job, switched: Switched) -> String? {
        let expected = job.programArguments
        let given = steps.arguments(pid)
        if given == expected {
            return switched == .must ? "pid \(pid) runs the job's command line without the keeper's flags: it didn't switch in place, so it isn't the host launchd's job started" : nil
        }
        let rest = Array(given.dropFirst(expected.count))
        if switched != .no, Array(given.prefix(expected.count)) == expected, rest.count == 4, rest[0] == NodeAgent.keeperFlags.channel,
           rest[2] == NodeAgent.keeperFlags.pid, [rest[1], rest[3]].allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) { return nil }
        return "pid \(pid) runs \(ConfigSeal.inert(given.joined(separator: " "), limit: 512)), not the job's command line"
    }

    /// Why `pid`'s program (the kernel's path of its image) isn't `job`'s program by device and inode, or nil: a byte
    /// copy of the pinned host elsewhere is another file (the review's I2).
    func runsTheProgram(_ pid: pid_t, job: NodeAgent.Job) -> String? {
        guard let expected = job.programArguments.first else { return "the job has no program" }
        guard let running = steps.executable(pid) else { return "pid \(pid)'s program can't be read" }
        var a = stat(), b = stat()
        guard stat(running, &a) == 0, stat(expected, &b) == 0, a.st_dev == b.st_dev, a.st_ino == b.st_ino else {
            return "pid \(pid) runs \(ConfigSeal.inert(running, limit: 512)), not the job's program \(ConfigSeal.inert(expected, limit: 512))"
        }
        return nil
    }

    /// The agent's plist replaced by `job`'s bytes, start's own (`NodeAgent.plist`): written to a new file beside it
    /// (`O_EXCL`, no link followed, `0644`), synced, then renamed over it, in a folder of the user's only the user can
    /// write that stayed the same folder meanwhile; never written in place, so a reader sees the old bytes or the new.
    /// Why not, or nil. What is there after is for `writtenPlist` to check.
    func replacePlist(with job: NodeAgent.Job) -> String? {
        appWrite(succeeded: { $0 == nil }) { didWrite in
            replacePlist(with: job, didWrite: didWrite)
        }
    }

    private func replacePlist(with job: NodeAgent.Job, didWrite: (Int32, Data) -> Void) -> String? {
        let data: Data
        switch NodeAgent.plist(job) {
        case .failure(let why): return why.text
        case .success(let made): data = made
        }
        let folder = place.plistFolder
        var before = stat(), existing = stat(), after = stat()
        guard lstat(folder, &before) == 0, before.st_mode & S_IFMT == S_IFDIR, before.st_uid == place.uid, before.st_mode & 0o022 == 0, !Self.hasACL(folder) else {
            return "the agent's folder isn't a folder of the user's that only the user can write"
        }
        guard lstat(place.plistPath, &existing) == 0, existing.st_mode & S_IFMT == S_IFREG else { return "the agent's plist isn't a regular file" }
        let temporary = NodeFolders.join(folder, ".\(place.label).plist.\(UUID().uuidString.prefix(8).lowercased())")
        let fd = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return "a new plist couldn't be made beside it (errno \(errno))" }
        let wrote = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        let synced = fsync(fd) == 0
        defer { Sys.close(fd) }
        guard wrote == data.count, synced else {
            unlink(temporary)
            return "the new plist couldn't be written"
        }
        guard lstat(folder, &after) == 0, after.st_dev == before.st_dev, after.st_ino == before.st_ino else {
            unlink(temporary)
            return "the agent's folder changed while the new plist was written"
        }
        guard rename(temporary, place.plistPath) == 0 else {
            let failed = errno
            unlink(temporary)
            return "the new plist couldn't be renamed over the old (errno \(failed))"
        }
        didWrite(fd, data)
        return nil
    }

    /// The host and everything it started, by pid and start: its descendants by parent links, every level, and every
    /// process in a POSIX session one of them leads (a session's program that forked and lost its parent but kept its
    /// session). A process that left its session and lost its parent before this look can't be found.
    func descendants(of pid: pid_t) -> [Platform.Processes.Link] {
        var found: [Platform.Processes.Link] = Platform.Processes.link(pid).map { [$0] } ?? []
        var seen: Set<pid_t> = [pid]
        var queue = [pid]
        while let next = queue.first {
            queue.removeFirst()
            for child in steps.children(next) where seen.insert(child.pid).inserted {
                found.append(child)
                queue.append(child.pid)
            }
        }
        for member in steps.inSessions(seen) where seen.insert(member.pid).inserted { found.append(member) }
        return found
    }

    /// `a` and the processes of `b` it doesn't hold (by pid and start).
    static func union(_ a: [Platform.Processes.Link], _ b: [Platform.Processes.Link]) -> [Platform.Processes.Link] {
        a + b.filter { link in !a.contains { $0.pid == link.pid && $0.startTicks == link.startTicks } }
    }

    /// The `VIBESWITCHER_SESSION` in `pid`'s environment (the kernel's, to its own user; not for Apple's platform
    /// binaries), nil without one.
    public static func sessionID(of pid: pid_t) -> String? {
        (Platform.Processes.environment(pid) ?? []).first { $0.hasPrefix("VIBESWITCHER_SESSION=") }.map { String($0.dropFirst("VIBESWITCHER_SESSION=".count)) }
    }

    /// The user's processes carrying one of `ids` (`SessionStrays.carrying`), by pid and start.
    public static func carrying(_ ids: Set<String>) -> [Platform.Processes.Link] {
        ids.compactMap(UUID.init(uuidString:)).flatMap { SessionStrays.carrying(session: $0) }.compactMap { Platform.Processes.link($0.pid) }
    }

    /// Every process whose POSIX session is one of `leaders` (`getsid`), by pid and start.
    public static func processes(inSessions leaders: Set<pid_t>) -> [Platform.Processes.Link] {
        (Platform.Processes.allPids() ?? []).filter { leaders.contains(getsid($0)) }.compactMap(Platform.Processes.link)
    }

    /// Something takes a connection at the host's socket.
    func listening() -> Bool { (try? UnixSocket.connect(path: place.socket)).map { Sys.close($0); return true } ?? false }

    /// The socket's file removed when it is a socket nothing listens on and the host's lock is free (the review's N3).
    func removeStaleSocket() {
        var status = stat()
        if lstat(place.socket, &status) == 0, status.st_mode & S_IFMT == S_IFSOCK, !listening(), steps.lockFree(place.lock) { unlink(place.socket) }
    }

    /// What launchd says of the job read leniently, for what decides nothing (a test's look); nil while none is loaded.
    func printed() -> NodeAgent.Printed? {
        guard let ran = steps.launchctl(["print", place.target]), ran.status == 0 else { return nil }
        return NodeAgent.printed(ran.output)
    }

    /// Whether launchd holds no job of the label: only `print`'s measured "Could not find service" (exit 113) says so.
    func notLoaded() -> Bool { steps.launchctl(["print", place.target])?.status == 113 }

    /// Boots the job out and waits until launchd says it has none of the label; why not, or nil.
    func bootout() -> StartRefusal? {
        // stop, start, switch and update all unload the job here: the host's SIGTERM comes from this command, not from
        // Login Items or someone else's launchctl, and its notice says nothing (`StopNotice`).
        steps.markStop(place.dataRoot, printed()?.pid ?? 0)
        _ = steps.launchctl(["bootout", place.target])
        let deadline = steps.now().addingTimeInterval(steps.patience)
        while !notLoaded() {
            guard steps.now() < deadline else {
                return StartRefusal("\(place.target) couldn't be unloaded: launchd still holds a job of the label after \(Int(steps.patience)) s", exitCode: 1)
            }
            steps.pause()
        }
        return nil
    }

    /// What a refusal says of its bootout: unloaded, or why it couldn't be.
    func unloaded(_ failed: StartRefusal?) -> String { failed.map { "and the job couldn't be unloaded (\($0.text))" } ?? "the job was unloaded" }

    /// The plist `start` checked, its descriptor held open until the host is seen (the review's I1): the file's and its
    /// folder's facts as they were after start's own write and read-back.
    struct HeldPlist {
        let fd: Int32
        let file: stat
        let folder: stat
        let bytes: Data

        /// Why what launchd read may not have been this file as start checked it, or nil: the path still names its
        /// inode, its ctime and size unchanged (a rename away and back, a link, a write and a write back all move the
        /// ctime), its bytes read again from the descriptor the same, and its folder the same with its ctime unchanged (a
        /// folder swapped away and back). A folder above it is not checked (its ctime moves with every file made in it).
        func changed(place: NodeAgent.Place) -> String? {
            var now = stat(), named = stat(), folderNow = stat()
            guard fstat(fd, &now) == 0, lstat(place.plistPath, &named) == 0, named.st_dev == now.st_dev, named.st_ino == now.st_ino else {
                return "the agent's plist was replaced while launchd read it"
            }
            let before = Platform.Files.changed(file), after = Platform.Files.changed(now)
            guard before.tv_sec == after.tv_sec, before.tv_nsec == after.tv_nsec, Platform.Files.byteSize(file) == Platform.Files.byteSize(now) else {
                return "the agent's plist was changed while launchd read it (its ctime or size moved)"
            }
            var again = [UInt8](repeating: 0, count: bytes.count + 1)
            let got = again.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, 0) }
            guard got == bytes.count, Data(again[0..<got]) == bytes else { return "the agent's plist's bytes changed while launchd read it" }
            let folderWas = Platform.Files.changed(folder)
            guard lstat(place.plistFolder, &folderNow) == 0, folderNow.st_dev == folder.st_dev, folderNow.st_ino == folder.st_ino,
                  Platform.Files.changed(folderNow).tv_sec == folderWas.tv_sec, Platform.Files.changed(folderNow).tv_nsec == folderWas.tv_nsec else {
                return "the agent's plist folder was changed while launchd read it"
            }
            return nil
        }
    }

    /// The agent's plist for `job`, checked and held (`HeldPlist`), or why not: its folder a real folder (no link) of
    /// the user's that neither group nor others can write (made `0755` when there is none: the review's N4); the plist
    /// written when there is none (a new file, `0644`, `O_EXCL`), else read as it is (no link followed, a regular file of
    /// the user's that neither group nor others can write, at most 64 KiB) and never replaced; its bytes exactly start's.
    /// The folder launchd opens the job's stderr in (`job.standardErrorPath`, the data root's `node.log`,
    /// `NodeAgent.serverLog`), before the load (the switch-on review's "First install and logs"): made private when there
    /// is none (0700, with the folders above it it had to make, as the host makes its own: `VibePaths.ensurePrivate`), so
    /// launchd can open the job's stderr on a first install. Then every folder from the account's home (`place.home`;
    /// without one, the data root's own folder above it) down to the data root is opened by name from the one above it,
    /// never through a link, and must be a real folder of the user's that no other user can rewrite: no group or others
    /// write bit, no access control list (the re-check's A1: another user who could rename an entry in any of them could
    /// put another folder where launchd opens the stderr, after this look). The home itself and what is above it aren't
    /// looked at. The data root's log must be no link and no one else's file; a data root others may only read (0755)
    /// is made 0700 through its own descriptor. Why not, or nil; what is refused is left as it is. What stays (phase 2):
    /// a process running as the user can still rearrange the user's own folders between this look and launchd's open.
    func dataRootRefusal(_ job: NodeAgent.Job) -> StartRefusal? {
        let log = job.standardErrorPath
        let folder = (log as NSString).deletingLastPathComponent
        let shown = ConfigSeal.inert(folder, limit: .max)
        func refused(_ why: String, _ code: Int32 = 1) -> StartRefusal { StartRefusal("\(why): nothing was started", exitCode: code) }
        let anchor = place.home ?? (folder as NSString).deletingLastPathComponent
        let parts = folder.hasPrefix(anchor == "/" ? "/" : anchor + "/")
            ? folder.dropFirst(anchor == "/" ? 1 : anchor.count + 1).split(separator: "/", omittingEmptySubsequences: false).map(String.init) : []
        guard !parts.isEmpty, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
            return refused("the node's data root \(shown) isn't a folder under the account's home \(ConfigSeal.inert(anchor, limit: .max))")
        }
        var status = stat()
        if lstat(folder, &status) != 0 {
            guard errno == ENOENT else { return refused("the node's data root \(shown) can't be read (errno \(errno))") }
            do {
                try VibePaths.ensurePrivate(URL(fileURLWithPath: folder, isDirectory: true))
            } catch {
                return refused("the node's data root \(shown) couldn't be made (\(error.localizedDescription))")
            }
        }
        var fd = open(anchor, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return refused("the account's home \(ConfigSeal.inert(anchor, limit: .max)) can't be opened (errno \(errno))") }
        defer { Sys.close(fd) }
        var walked = anchor == "/" ? "" : anchor
        for (index, part) in parts.enumerated() {
            walked += "/" + part
            let last = index == parts.count - 1
            let named = last ? "the node's data root \(shown)" : "the folder \(ConfigSeal.inert(walked, limit: .max)) above the node's data root"
            let next = openat(fd, part, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)
            let failure = errno
            guard next >= 0 else { return refused("\(named) isn't a folder (a link, or errno \(failure)): it was left as it is", 77) }
            Sys.close(fd)
            fd = next
            guard fstat(fd, &status) == 0, status.st_mode & S_IFMT == S_IFDIR, status.st_uid == place.uid, status.st_mode & 0o022 == 0,
                  Platform.Files.hasExtendedACL(fd) == false else {
                return refused("\(named) isn't a folder of the user's that only the user can write (another owner, writable by group or others, or an access control list): another user could put another folder where launchd writes the node's log; it was left as it is", 77)
            }
        }
        if status.st_mode & 0o077 != 0, fchmod(fd, 0o700) != 0 {
            return refused("the node's data root \(shown) couldn't be made private (errno \(errno))")
        }
        var file = stat()
        if fstatat(fd, (log as NSString).lastPathComponent, &file, AT_SYMLINK_NOFOLLOW) == 0 {
            guard file.st_mode & S_IFMT == S_IFREG, file.st_uid == place.uid else {
                return refused("the node's log \(ConfigSeal.inert(log, limit: .max)) in its data root isn't a file of the user's (a link, or another's): it was left as it is", 77)
            }
        } else if errno != ENOENT {
            return refused("the node's log \(ConfigSeal.inert(log, limit: .max)) in its data root can't be read (errno \(errno))")
        }
        return nil
    }

    /// `replaces`: which of the node's own files that aren't `job`'s exactly are rewritten as `job`'s (`ownOtherBuild`)
    /// rather than refused.
    func writtenPlist(_ job: NodeAgent.Job, replaces: Replaces = .none) -> Result<HeldPlist, StartRefusal> {
        appWrite(succeeded: { if case .success = $0 { return true }; return false }) { didWrite in
            writtenPlist(job, replaces: replaces, didWrite: didWrite)
        }
    }

    /// Which of the node's own agent files `start` rewrites as its own job's (2026-12-06).
    enum Replaces: Equatable {
        /// None: each is refused, as before.
        case none
        /// This build's with the other `RunAtLoad` (`--at-login`, `--no-at-login`); another build's is refused, naming
        /// the installed build's command line (the record's first: its commit), which replaces it.
        case thisBuilds(installed: String?)
        /// That, and another build's: the record's installed build's `start` (`NodePins.builds.first`) over the file an
        /// earlier build's start or switch wrote. An older build's command line still can't undo a switch.
        case anyBuilds
    }

    private func appWrite<T>(succeeded: (T) -> Bool, _ write: (_ didWrite: (Int32, Data) -> Void) -> T) -> T {
        guard let seal = steps.plistVault, place.plistPath == NodeFolders.join(seal.home, MacSealList.plist) else {
            return write { _, _ in }
        }
        return seal.vault.appWrite(macAgentPlistIn: seal.home, succeeded: succeeded, write)
    }

    private func writtenPlist(_ job: NodeAgent.Job, replaces: Replaces, didWrite: (Int32, Data) -> Void) -> Result<HeldPlist, StartRefusal> {
        let path = place.plistPath, folder = place.plistFolder
        func refused(_ why: String, _ code: Int32 = 1) -> Result<HeldPlist, StartRefusal> { .failure(StartRefusal("\(why): nothing was started", exitCode: code)) }
        var folderStatus = stat()
        if lstat(folder, &folderStatus) != 0 {
            guard errno == ENOENT else { return refused("the agent's folder \(ConfigSeal.inert(folder, limit: .max)) can't be read (errno \(errno))") }
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
            guard lstat(folder, &folderStatus) == 0 else { return refused("the agent's folder \(ConfigSeal.inert(folder, limit: .max)) couldn't be made") }
        }
        guard folderStatus.st_mode & S_IFMT == S_IFDIR, folderStatus.st_uid == place.uid, folderStatus.st_mode & 0o022 == 0, !Self.hasACL(folder) else {
            return refused("the agent's folder \(ConfigSeal.inert(folder, limit: .max)) isn't a folder of the user's that only the user can write (a link, another owner, writable by group or others, or an access control list)", 77)
        }
        var status = stat()
        if lstat(path, &status) != 0 {
            guard errno == ENOENT else { return refused("the agent's file \(ConfigSeal.inert(path, limit: .max)) can't be read (errno \(errno))") }
            let data: Data
            switch NodeAgent.plist(job) {
            case .failure(let why): return .failure(why)
            case .success(let made): data = made
            }
            let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
            guard fd >= 0 else { return refused("the agent's file \(ConfigSeal.inert(path, limit: .max)) couldn't be made (errno \(errno))") }
            let wrote = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            let synced = fsync(fd) == 0
            defer { Sys.close(fd) }
            guard wrote == data.count, synced else { return refused("the agent's file \(ConfigSeal.inert(path, limit: .max)) couldn't be written") }
            didWrite(fd, data)
        }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return refused("the agent's file \(ConfigSeal.inert(path, limit: .max)) can't be opened (a link, or errno \(errno))") }
        var file = stat()
        guard fstat(fd, &file) == 0, file.st_mode & S_IFMT == S_IFREG, file.st_size <= 64 * 1024 else {
            Sys.close(fd)
            return refused("the agent's file \(ConfigSeal.inert(path, limit: .max)) isn't a regular file of at most 64 KiB")
        }
        guard file.st_uid == place.uid, file.st_mode & 0o022 == 0, Platform.Files.hasExtendedACL(fd) == false else {
            Sys.close(fd)
            return refused("the agent's file \(ConfigSeal.inert(path, limit: .max)) is another user's, writable by group or others (launchd refuses such a plist) or carries an access control list: `chmod 644` it if it is start's", 77)
        }
        var read = [UInt8](repeating: 0, count: Int(file.st_size) + 1)
        let got = read.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, 0) }
        let bytes = got >= 0 ? Data(read[0..<got]) : Data()
        if replaces != .none, NodeAgent.check(bytes, job: job) != nil, let other = Self.ownOtherBuild(bytes, job: job),
           replaces == .anyBuilds || other == Self.commit(of: job) {
            // The node's own file from another build (or this build's with the other `RunAtLoad`): replaced by this
            // build's, under the same checks as a switch's rewrite, and the new file checked from the start (2026-12-06).
            Sys.close(fd)
            if let why = replacePlist(with: job, didWrite: didWrite) { return refused("the agent's file \(ConfigSeal.inert(path, limit: .max)) couldn't be replaced: \(why)") }
            _ = say(other == Self.commit(of: job)
                    ? "the agent's file was this build's with \(job.atLogin ? "no start" : "a start") at login: rewritten to \(job.atLogin ? "start" : "not start") the node at login"
                    : "the agent's file was the node's own for build \(other): replaced by this build's")
            // Checked from the start once more, replacing nothing this time.
            return writtenPlist(job, replaces: .none, didWrite: didWrite)
        }
        if let why = NodeAgent.check(bytes, job: job) {
            Sys.close(fd)
            // The node's own file for another build, refused to a command line that isn't the installed build's: the
            // installed build's start, which replaces it, named.
            if case .thisBuilds(let installed) = replaces, let other = Self.ownOtherBuild(bytes, job: job), let installed,
               let own = Self.commit(of: job), let program = job.programArguments.first, let range = program.range(of: "/" + own + "/bin/", options: .backwards) {
                let line = String(program[..<range.lowerBound]) + "/" + installed + "/bin/vibeswitcher"
                return refused("the agent's file \(ConfigSeal.inert(path, limit: .max)) isn't the one start writes for this build: it is the node's own for build \(other), "
                               + "and this command line is build \(own)'s, not the installed build's (\(installed)): "
                               + "only the installed build's start replaces it, so a switch isn't undone by an older command line. Run `\(ConfigSeal.inert(line, limit: .max)) start`; "
                               + "the file was left as it is", 77)
            }
            return refused("the agent's file \(ConfigSeal.inert(path, limit: .max)) isn't the one start writes for this build: \(why). If it is an earlier install's "
                           + "(its environment holds HOME and PATH) or another build's, remove it (`rm \(ConfigSeal.inert(path, limit: .max))`) and run `vibeswitcher start` again: start writes its own; it was left as it is", 77)
        }
        // Its folder looked at again, after the write: the same folder as checked, still a real folder of the user's.
        var after = stat()
        guard lstat(folder, &after) == 0, after.st_dev == folderStatus.st_dev, after.st_ino == folderStatus.st_ino,
              after.st_mode & S_IFMT == S_IFDIR, after.st_uid == place.uid, after.st_mode & 0o022 == 0, !Self.hasACL(folder) else {
            Sys.close(fd)
            return refused("the agent's folder \(ConfigSeal.inert(folder, limit: .max)) changed while start wrote the plist", 77)
        }
        return .success(HeldPlist(fd: fd, file: file, folder: after, bytes: bytes))
    }

    /// Whether the agent's file at `path` starts the node at login (`RunAtLoad` true in a file of `label`): what a plain
    /// `start` keeps. False for no file, another label's or one that can't be read (`start` checks the file itself).
    public static func atLogin(plistAt path: String, label: String) -> Bool {
        guard let data = readPlist(path),
              let read = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
              read["Label"] as? String == label else { return false }
        return read["RunAtLoad"] as? Bool ?? false
    }

    /// The build a job's program is under (`<prefix>/<commit>/bin/<program>`, as `NodeUnit.execStart` makes it), or nil
    /// when it isn't so.
    static func commit(of job: NodeAgent.Job) -> String? {
        guard let program = job.programArguments.first else { return nil }
        let parts = program.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 4, parts[parts.count - 2] == "bin", NodeUnit.isCommit(String(parts[parts.count - 3])) else { return nil }
        return String(parts[parts.count - 3])
    }

    /// The commit whose job the property list `data` is exactly (`NodeAgent.check`), `job`'s with only its build changed
    /// (every `<prefix>/<commit>` of it naming another build folder under the same prefix) and `RunAtLoad` either way:
    /// the node's own agent file as an earlier or later build's `start` (or a switch) wrote it, which `start` replaces
    /// with its own. Nil for anything else: another label, a program elsewhere, a key or value added or changed.
    static func ownOtherBuild(_ data: Data, job: NodeAgent.Job) -> String? {
        guard let own = commit(of: job), let program = job.programArguments.first,
              let read = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
              let arguments = read["ProgramArguments"] as? [String], let theirs = arguments.first else { return nil }
        guard let range = program.range(of: "/" + own + "/bin/", options: .backwards) else { return nil }
        let prefix = String(program[..<range.lowerBound])
        guard !prefix.isEmpty, theirs.hasPrefix(prefix + "/"), let other = commit(of: NodeAgent.Job(label: job.label, programArguments: [theirs], environment: [:],
                                                                                     standardErrorPath: "", atLogin: false)) else { return nil }
        var candidate = job
        candidate.programArguments = job.programArguments.map { $0.replacingOccurrences(of: prefix + "/" + own, with: prefix + "/" + other) }
        for atLogin in [false, true] {
            candidate.atLogin = atLogin
            if NodeAgent.check(data, job: candidate) == nil { return other }
        }
        return nil
    }

    /// Whether the folder at `path` carries an extended access control list (or that can't be told): no link followed.
    static func hasACL(_ path: String) -> Bool {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return true }
        defer { Sys.close(fd) }
        return Platform.Files.hasExtendedACL(fd) != false
    }

    /// The file at `path` when it is a regular file (no link followed) of at most 64 KiB, read from the descriptor checked.
    static func readPlist(_ path: String) -> Data? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { Sys.close(fd) }
        var status = stat()
        guard fstat(fd, &status) == 0, status.st_mode & S_IFMT == S_IFREG, status.st_size <= 64 * 1024 else { return nil }
        var data = [UInt8](repeating: 0, count: Int(status.st_size) + 1)
        var total = 0
        while total < data.count {
            let got = data[total...].withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if got < 0, errno == EINTR { continue }
            guard got > 0 else { break }
            total += got
        }
        return total <= 64 * 1024 ? Data(data[0..<total]) : nil
    }

    /// The last lines of the host's log (its stderr), inert.
    func logTail() -> String {
        guard let data = FileManager.default.contents(atPath: place.log), !data.isEmpty else { return "(nothing)" }
        let text = String(decoding: data.suffix(2_000), as: UTF8.self)
        return ConfigSeal.inert(text.split(whereSeparator: \.isNewline).suffix(3).joined(separator: " / "), limit: 600)
    }

    @discardableResult
    func say(_ line: String) -> String {
        steps.say(line)
        return line
    }

    static func describe(_ host: Host) -> String {
        "build \(host.commit), host pid \(host.pid)" + (host.startedAt.map { " since \(ISO8601DateFormatter().string(from: $0))" } ?? "")
    }

    /// The host's welcome, as `see` reads it.
    public struct Welcome: Equatable, Sendable {
        public var pid: pid_t?
        public var startedAt: Date?
        public init(pid: pid_t?, startedAt: Date?) {
            self.pid = pid
            self.startedAt = startedAt
        }
    }
}

// MARK: This Mac's readers

extension MacAgent.Steps {
    /// This Mac's readers for `place`: its `launchctl` (no environment of this process's), Security's cdhash of a
    /// file, the host checked by `MacAgent.see`, the process table and the lock; the record (`pins`), what is said, the
    /// confirmation and the server's stop as the caller gives them.
    public static func system(place: NodeAgent.Place, pins: @escaping () -> Result<NodePins, NodePins.Refused>, say: @escaping (String) -> Void,
                              confirm: @escaping (_ what: String) -> Result<Void, StartRefusal>, serverStop: @escaping (_ what: String) -> MacAgent.ServerStop,
                              job: @escaping (NodePins.Build) -> NodeAgent.Job?, server: @escaping () -> MacAgent.ServerSeen = { .none("no server is asked") }) -> MacAgent.Steps {
        MacAgent.Steps(
            launchctl: { arguments in
                NodeStarter.run(place.launchctl, arguments, environment: ["PATH=/usr/bin:/bin"], timeout: 30).map { MacAgent.Ran(status: $0.status, output: $0.output) }
            },
            pins: pins, cdhashOf: { Platform.CodeIdentity.cdhash(atPath: $0) },
            see: { socket, pid, builds in MacAgent.see(socket: socket, pid: pid, builds: builds) },
            say: say, confirm: confirm, serverStop: serverStop,
            children: { pid in Platform.Processes.children(pid).compactMap(Platform.Processes.link) },
            alive: { link in Platform.Processes.link(link.pid).map { $0.startTicks == link.startTicks } ?? false },
            lockFree: { path in
                let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                guard fd >= 0 else { return errno == ENOENT }
                defer { Sys.close(fd) }
                guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return false }
                flock(fd, LOCK_UN)
                return true
            }, job: job, server: server)
    }
}
