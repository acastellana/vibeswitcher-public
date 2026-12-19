import Foundation

/// Two VibeSwitchers on one Mac, each leading its own projects (the node on the Mac's design, row 14; the user's answer
/// Q4 (a)). The node's `lead` refuses a project another VibeSwitcher's team works on (`LeadEngine.begin`), from what
/// neither a board edit nor a process's name can hide or fake into a start (the review of b4's I2):
///
/// - The kernel's record of each process: its arguments as it was started (`Platform.Processes.arguments`, which only
///   the process itself could rewrite) and its parent (`ppid`), never the board's `leadPid`/`leadTTY` or a terminal's
///   agent. A team of another host runs a tool server started for the project (`--role ROLE ... --root ROOT`, the
///   command line every VibeSwitcher's launch gives its `vibeswitcher-mcp`), and the app's lead and workers run their
///   agent with `--mcp-config` in the app's run folder for that project (`<account>/.vibeswitcher/lead/run/<key>/`,
///   `LeadVault.runFolder`). The process counts unless it's under one of this node's own live sessions (the host's own
///   list: its program's pid and what it started).
/// - It fails closed: with the table unread, or this node's sessions unknown, the start is refused as "can't tell";
///   so is a process of the account's still there whose command line couldn't be read whole (mid-exec, cut short),
///   never skipped (the review of B4's fix, I2 (a)). A process whose read failed and that is gone by then (no such
///   pid, or another start time under it: `gone`) runs nothing and is passed over, as are another account's process
///   and a zombie (`outside`): no team of this account runs in any of them. The table is read again after the command
///   lines, and each process new in it (another pid, start time or kernel name: an exec shows) is read and checked the
///   same way, so a replacement team that started meanwhile is seen. Each look is tried `Look.attempts` times before it
///   answers "can't tell". A faked process can only make the node refuse; a live team can't be hidden while its tool
///   server or agent runs.
/// - What it can still miss: a team that starts after the table's second read (a replacement after a handover, or an
///   app start a moment later). The app's half of the lead claim (`LeadClaims`, row 14's follow-up) closes that: with
///   it the claim decides, and this rule is the second check.
///
/// *Doesn't promise* (the app's leads are unchanged, so it can't): that the app won't start a lead on a project the
/// node already leads, or that an app lead and a node lead started at the same moment can't both start. The app's start
/// looks only at its own sessions. Until the app takes the same claim (row 14's proposal: an exclusive lock both hosts
/// take before a lead's grant), leading one project from both sides is the user's to avoid (the operational rule
/// before switch-on).
public enum LeadBeside {
    /// Whether the rule applies here: the Mac, where the node's root is beside the app's folder
    /// (`Platform.Service.nodeRootIsTheAccountRoot` false). Linux has no app, so nothing changes there.
    public static var enabled: Bool { !Platform.Service.nodeRootIsTheAccountRoot }

    /// What the rule reads: whether it applies, the process table (nil when it can't be read: the start is refused,
    /// as nobody can tell then), a process's arguments, and the app's folder (`<account>/.vibeswitcher`).
    public struct Look: Sendable {
        public var enabled: Bool
        public var processes: @Sendable () -> [Int32: ProcInfo]?
        /// A process's command line read whole; empty when it couldn't be (which makes the look "can't tell" unless the
        /// process is `outside`).
        public var arguments: @Sendable (Int32) -> [String]
        /// Whether a process can't be one of this account's teams: another account's, or a zombie.
        public var outside: @Sendable (Int32) -> Bool
        /// Whether a process (as a table read it) has ended since: no such pid, or another start time under it.
        public var gone: @Sendable (ProcInfo) -> Bool
        public var appRoot: String
        /// How many times a look is tried before it answers "can't tell".
        public var attempts: Int

        public init(enabled: Bool, processes: @escaping @Sendable () -> [Int32: ProcInfo]?,
                    arguments: @escaping @Sendable (Int32) -> [String] = { Platform.Processes.wholeArguments($0) ?? [] },
                    outside: @escaping @Sendable (Int32) -> Bool = { LeadBeside.outside($0) },
                    gone: @escaping @Sendable (ProcInfo) -> Bool = { LeadBeside.gone($0) },
                    appRoot: String = VibePaths.accountHome + "/.vibeswitcher", attempts: Int = 3) {
            self.enabled = enabled
            self.processes = processes
            self.arguments = arguments
            self.outside = outside
            self.gone = gone
            self.appRoot = appRoot
            self.attempts = attempts
        }

        /// This machine's: on with `enabled`, the process table read when asked.
        public static var live: Look { Look(enabled: LeadBeside.enabled, processes: { ProcessTable.trySnapshot() }) }
    }

    /// What the rule found for a project.
    public enum Finding: Equatable, Sendable {
        /// No other team's process: the start may go on.
        case nobody
        /// Another VibeSwitcher's team works on it: `pid`, its terminal, and what it is ("a lead's tool server", …).
        case other(pid: Int32, tty: String?, what: String)
        /// It can't be told: `why`. The start is refused.
        case unknown(String)
    }

    /// Whether another VibeSwitcher's team works on `root`, as `look` reads this Mac: `otherTeam` on the process table,
    /// then the table read again and each process new in it (`new(in:since:)`) read and checked the same way; up to
    /// `look.attempts` looks, the last one's "can't tell" said when none told. `own`: this node's live sessions (nil:
    /// unknown).
    public static func find(root: String, own: [HostSession]?, look: Look) -> Finding {
        var last = Finding.unknown("this Mac's process list couldn't be read")
        for _ in 0..<max(1, look.attempts) {
            guard let own else { return .unknown("this node's own sessions aren't known yet") }
            guard let first = look.processes() else { return .unknown("this Mac's process list couldn't be read") }
            let found = otherTeam(root: root, processes: first, own: own, appRoot: look.appRoot, outside: look.outside, gone: look.gone,
                                  arguments: look.arguments)
            guard found == .nobody else {
                if case .other = found { return found }
                last = found
                continue
            }
            guard let second = look.processes() else { return .unknown("this Mac's process list couldn't be read") }
            let fresh = new(in: second, since: first, own: own)
            guard !fresh.isEmpty else { return .nobody }
            let again = otherTeam(root: root, processes: second, own: own, appRoot: look.appRoot, outside: look.outside, gone: look.gone,
                                  arguments: look.arguments, only: fresh)
            guard again == .nobody else {
                if case .other = again { return again }
                last = again
                continue
            }
            return .nobody
        }
        return last
    }

    /// The processes in `second` that aren't in `first` as they are there (another pid, start time or kernel name: a
    /// process that exec'd another program shows), outside this node's own sessions.
    static func new(in second: [Int32: ProcInfo], since first: [Int32: ProcInfo], own: [HostSession]) -> Set<Int32> {
        let ours = descendants(of: Set(own.filter(\.isLive).map(\.childPID)), in: second).union([getpid()])
        return Set(second.compactMap { pid, info -> Int32? in
            guard !ours.contains(pid) else { return nil }
            if let before = first[pid], before.startTime == info.startTime, before.comm == info.comm { return nil }
            return pid
        })
    }

    /// Whether `pid` can't be one of this account's teams: another account's process (whose command line the Mac
    /// doesn't give), or a zombie (it runs nothing). A process gone or unreadable isn't: its read fails, then `gone`.
    public static func outside(_ pid: Int32) -> Bool {
        guard case .brief(let brief) = Platform.Processes.brief(pid) else { return false }
        return brief.uid != geteuid() || brief.state == .zombie
    }

    /// Whether the process a table read as `info` has ended: no such pid, a zombie or on its way out, or another start
    /// time under its number. One that can't be told (unreadable; its start unknown to the table) hasn't.
    public static func gone(_ info: ProcInfo) -> Bool {
        switch Platform.Processes.brief(info.pid) {
        case .gone: return true
        case .unreadable: return false
        case .brief(let brief): if brief.state == .zombie || brief.exiting { return true }
        }
        guard !info.identityUnknown, info.startTime != .distantPast, let record = Platform.Processes.kernelRecord(info.pid) else { return false }
        let start = Date(timeIntervalSince1970: Double(record.start.tv_sec) + Double(record.start.tv_usec) / 1_000_000)
        return start != info.startTime
    }

    /// Whether another VibeSwitcher's team works on `root`: a process in `processes` (nil: unread; `only`: those of it
    /// alone) outside `own` (this node's live sessions; nil: unknown), started as a tool server for `root` or as an agent
    /// with its tool config in the app's run folder for `root` (`appRoot`), as `arguments` reads it. A process whose
    /// command line couldn't be read whole (`arguments` empty) makes it "can't tell", unless it's `outside` or `gone`.
    public static func otherTeam(root: String, processes: [Int32: ProcInfo]?, own: [HostSession]?, appRoot: String,
                                 outside: (Int32) -> Bool = { _ in false }, gone: (ProcInfo) -> Bool = { _ in false },
                                 arguments: (Int32) -> [String], only: Set<Int32>? = nil) -> Finding {
        guard let processes else { return .unknown("this Mac's process list couldn't be read") }
        guard let own else { return .unknown("this node's own sessions aren't known yet") }
        let ours = descendants(of: Set(own.filter(\.isLive).map(\.childPID)), in: processes).union([getpid()])
        let project = LeadVault.canonical(root)
        let runFolder = URL(fileURLWithPath: appRoot, isDirectory: true).appendingPathComponent("lead/run/\(LeadVault.key(root))").standardizedFileURL.path + "/"
        var unread: Int32?
        for pid in (only.map(Array.init) ?? Array(processes.keys)).sorted() where !ours.contains(pid) {
            let words = arguments(pid)
            if words.isEmpty {
                if unread == nil, !outside(pid), !(processes[pid].map(gone) ?? true) { unread = pid }
                continue
            }
            guard words.count > 1 else { continue }
            if let given = value(after: "--root", in: words), words.contains("--role"), LeadVault.canonical(given) == project {
                let role = value(after: "--role", in: words) ?? "team"
                return .other(pid: pid, tty: processes[pid]?.tty, what: "a \(role)'s tool server")
            }
            if let config = value(after: "--mcp-config", in: words), config.hasPrefix("/"),
               URL(fileURLWithPath: config).standardizedFileURL.path.hasPrefix(runFolder) {
                return .other(pid: pid, tty: processes[pid]?.tty, what: "an agent of the app's team")
            }
        }
        // A team told wins over a process unread; with none, one unread can't tell.
        if let unread { return .unknown("the command line of process \(unread) couldn't be read whole") }
        return .nobody
    }

    /// `roots` and every process under them in `processes` (by each one's parent).
    static func descendants(of roots: Set<Int32>, in processes: [Int32: ProcInfo]) -> Set<Int32> {
        var children: [Int32: [Int32]] = [:]
        for info in processes.values { children[info.ppid, default: []].append(info.pid) }
        var found = roots
        var queue = Array(roots)
        while let next = queue.popLast() {
            for child in children[next] ?? [] where found.insert(child).inserted { queue.append(child) }
        }
        return found
    }

    private static func value(after flag: String, in words: [String]) -> String? {
        guard let index = words.firstIndex(of: flag), words.indices.contains(index + 1) else { return nil }
        return words[index + 1]
    }

    /// What the node's `lead` says when it refuses `project` for `finding` (nil for `.nobody`).
    public static func refusal(project: String, _ finding: Finding) -> String? {
        switch finding {
        case .nobody:
            return nil
        case .other(let pid, let tty, let what):
            let place = tty.map { "\($0), " } ?? ""
            return "the VibeSwitcher app (or another VibeSwitcher) leads \(project) on this Mac: \(what) runs for it (\(place)pid \(pid)). "
                + "A project is led by the app or by this node, never both: end that lead and its team in the app (or keep leading the project there), "
                + "then start it here with `vibeswitcher lead`"
        case .unknown(let why):
            return "can't tell whether the VibeSwitcher app leads \(project) on this Mac (\(why)), so this node doesn't start a lead there: try again"
        }
    }
}
