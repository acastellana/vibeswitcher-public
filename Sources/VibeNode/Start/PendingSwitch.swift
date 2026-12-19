import Foundation
import VibeCore

/// A switch the user approved once, made by the node at its first quiet moment (2026-12-05: on a node that always has
/// workers, `switch` was refused "no switch of builds while a worker or verifier runs" and nothing said "switch when
/// quiet"). `vibeswitcher switch --when-quiet COMMIT`, and `vibeswitcher update` by default, ask the node's server for
/// `build.pending` in the user's voice, the one approval (the Mac's dialog, Linux's typed code); the server keeps it
/// here, bound to exactly that commit and to that request's action id, until `expires`. The follow-ups that name it
/// (`pending`: the action id) are taken without a second dialog: `build.installed` (the install's change of the builds
/// folder recorded, not held), `build.switch` (at the quiet moment) and `build.seal` (the switch's follow-up). Any
/// other commit, another action, a cancelled or expired approval: refused, and a new approval is needed.
///
/// Every lead is told when it is approved (so it can hold off starting workers), when the node switches, and by the
/// new build's server once it runs (`started`), or when the window ends with no quiet moment. The record is a file of the
/// node's own root (`<root>/pending-switch.json`), so the server of the build switched to reads it at its start. That file
/// is the user's to write, so a session could write one: a record read from it binds nothing, is shown nowhere and tells
/// no lead until `verify` finds its approval in the vault's record of the user's requests (`build.pending` under its
/// action id, the digest of exactly its commit and window, its window from the vault's time), and is dropped otherwise.
/// Its phase is the vault's too: each end of an approval (cancelled, replaced, switched, failed, expired) is recorded
/// there under its action id by the server (`ended`, and the server's own cancel and replace), so a file rewritten to
/// an open phase can't reopen an approval that ended (the review's I1).
///
/// Pure but for that file and the injected clock and `tell`: a test drives it with its own.
public struct PendingSwitch: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable {
        /// Approved; the build may still be installing.
        case approved
        /// Installed, the builds folder's change recorded (`build.installed`): waiting for a quiet moment.
        case installed
        /// The handover was asked (no worker or verifier ran).
        case switching
        /// The build switched to runs (said by its own server at its start).
        case switched
        /// The window ended with no quiet moment, or the user cancelled it.
        case expired, cancelled
        /// The handover was asked and the node came back on the build it switched from (or the window ended first).
        case failed
    }

    public var commit: String
    /// The approving request's action id: what the follow-ups name as `pending`.
    public var action: String
    /// The build that ran when it was approved.
    public var from: String?
    public var approvedAt: Date
    public var expires: Date
    /// The window as the approval asked it (seconds; nil: the default): with `commit`, what its record in the vault digests.
    public var within: Int?
    public var phase: Phase
    public var installedAt: Date?
    public var switchedAt: Date?
    /// What the switch waits on, as the last look said it (the sessions that hold it).
    public var waitingOn: [String]?
    /// The command line that approved it and waits for the quiet moment (its pid, and its start as
    /// `Platform.Processes.Link.startTicks` reads it, so a pid given again isn't taken for it): nothing else switches, so
    /// once it is gone before the handover the switch won't come, and it ends (`PendingSwitches.expireIfDue`). A liveness
    /// hint only, never a vouch: rewritten in the file it can only keep a switch shown until its window ends, as before.
    public var waiter: Int32?
    public var waiterStart: UInt64?

    public init(commit: String, action: String, from: String?, approvedAt: Date, expires: Date, phase: Phase = .approved) {
        self.commit = commit
        self.action = action
        self.from = from
        self.approvedAt = approvedAt
        self.expires = expires
        self.phase = phase
    }

    /// Whether it still binds follow-ups: approved, installed or switching (the handover's follow-up), and not past its window.
    public func open(at now: Date) -> Bool {
        switch phase {
        case .approved, .installed, .switching: return now < expires
        case .switched, .expired, .cancelled, .failed: return false
        }
    }
}

public final class PendingSwitches: @unchecked Sendable {
    /// The window a pending switch is approved for when none is asked, and the longest one taken.
    public static let defaultWindow: TimeInterval = LeadVaultV2.Pending.defaultWindow
    public static let longestWindow: TimeInterval = LeadVaultV2.Pending.longestWindow
    /// How long an ended one (switched, expired, cancelled) is still shown on the page and in `status`.
    public static let shownFor: TimeInterval = 60 * 60
    /// The record's file name in the node's root.
    public static let fileName = "pending-switch.json"
    /// The kinds a pending approval binds (`bound`).
    public static let boundKinds: Set<String> = ["build.installed", "build.switch", "build.seal"]

    private let file: URL?
    private let now: () -> Date
    private let tell: (String) -> Void
    private let lock = NSLock()
    private var record: PendingSwitch?
    /// A record read from the file, not yet found in the vault (`verifyLoaded`): bound, shown and told nowhere meanwhile.
    private var unverified: PendingSwitch?
    /// The build a start said runs (`started`) while the record wasn't verified yet.
    private var startedPending: String?
    private let verify: ((PendingSwitch) -> Vouch?)?
    /// Whether the process `pid`, started at `start`, still runs (`processRuns`; a test's fact).
    private let runs: (Int32, UInt64) -> Bool
    private let ended: ((PendingSwitch) -> Void)?

    /// What the vault says of a record read from the file (`verify`): no approval of it recorded (or not as it is), its
    /// approval open, or its approval ended so (the end the server recorded under its action id).
    public enum Vouch: Equatable, Sendable {
        case none
        case open
        /// Its handover was asked (`build.pending.used` in the vault): it switches nothing again; the new build's start, or
        /// the file's switched or failed, says how it went.
        case used
        case ended(PendingSwitch.Phase)
    }

    /// The phase an end recorded in the vault (its subject) stands for: a replaced approval is a cancelled one; a word
    /// this build doesn't know ends it too.
    public static func endPhase(_ word: String?) -> PendingSwitch.Phase {
        switch word {
        case PendingSwitch.Phase.switched.rawValue: return .switched
        case PendingSwitch.Phase.failed.rawValue: return .failed
        case PendingSwitch.Phase.expired.rawValue: return .expired
        default: return .cancelled
        }
    }

    /// `file`: where the record is kept (nil: memory only); `now`: the clock; `tell`: tells every lead a line; `verify`:
    /// what the vault says of a record read from the file (nil: it couldn't be asked yet); `ended`: an approval ended by
    /// the node (switched, failed, expired), for the server to record in the vault. Without `verify` (a test's), a record
    /// read is taken as it is.
    public init(file: URL?, now: @escaping () -> Date = Date.init, tell: @escaping (String) -> Void,
                vouch: ((PendingSwitch) -> Vouch?)?, ended: ((PendingSwitch) -> Void)? = nil,
                runs: @escaping (Int32, UInt64) -> Bool = PendingSwitches.processRuns) {
        self.runs = runs
        self.file = file
        self.now = now
        self.tell = tell
        self.verify = vouch
        self.ended = ended
        if let file, let data = try? Data(contentsOf: file), let read = try? Self.decoder.decode(PendingSwitch.self, from: data) {
            if verify == nil { record = read } else { unverified = read }
        }
    }

    /// As above, with `verify` saying only whether the record is an open approval (true), none (false), or nil while the
    /// vault can't be asked: a test's.
    public convenience init(file: URL?, now: @escaping () -> Date = Date.init, tell: @escaping (String) -> Void, verify: ((PendingSwitch) -> Bool?)? = nil) {
        let vouch: ((PendingSwitch) -> Vouch?)? = verify.map { verify in
            { (pending: PendingSwitch) -> Vouch? in verify(pending).map { $0 ? Vouch.open : Vouch.none } }
        }
        self.init(file: file, now: now, tell: tell, vouch: vouch)
    }

    /// The record as it stands (nil while one read from the file isn't verified).
    public var current: PendingSwitch? { lock.withLock { record } }

    /// Whether a record read from the file waits on `verifyLoaded`.
    public var awaitsVerification: Bool { lock.withLock { unverified != nil } }

    /// Checks a record read from the file against the vault (`verify`): found, it is the record, in the phase the vault
    /// says (an ended approval stays ended whatever the file says), and a start said meanwhile applies; not found, it is
    /// dropped and its file removed. False while the vault can't be asked yet.
    @discardableResult
    public func verifyLoaded() -> Bool {
        guard let candidate = lock.withLock({ unverified }), let verify else { return true }
        guard let vouch = verify(candidate) else { return false }
        var taken: PendingSwitch?
        // An end the file holds that the vault doesn't (a server that ended before it recorded it): recorded now.
        var unrecorded: PendingSwitch?
        switch vouch {
        case .none: taken = nil
        case .open:
            taken = candidate
            if [.switched, .failed, .expired, .cancelled].contains(candidate.phase) { unrecorded = candidate }
        case .used:
            var used = candidate
            if used.phase != .switched, used.phase != .failed {
                used.phase = .switching
                used.waitingOn = nil
            }
            taken = used
        case .ended(let phase):
            var ended = candidate
            if ended.phase != phase {
                ended.phase = phase
                ended.switchedAt = ended.switchedAt ?? now()
                ended.waitingOn = nil
            }
            taken = ended
        }
        let (running, kept): (String?, Bool) = lock.withLock {
            unverified = nil
            var kept = false
            if let taken, record == nil { record = taken; kept = true }
            defer { startedPending = nil }
            return (startedPending, kept)
        }
        if taken != nil {
            if kept, taken != candidate { save() }
            if kept, let unrecorded { ended?(unrecorded) }
            if let running { started(running: running) }
        } else if let file {
            try? FileManager.default.removeItem(at: file)
        }
        return true
    }

    // MARK: The approval

    /// Approves a switch to `commit` from `from` under `action` for `within` seconds (`defaultWindow` when nil, at most
    /// `longestWindow`): it replaces any other (that one's follow-ups are refused from now on). Every lead is told.
    /// `waiter`: the approving command line's process, which waits and switches (nil: none known, never ended for it).
    public func approve(commit: String, action: String, from: String?, within: TimeInterval?,
                        waiter: Platform.Processes.Link? = nil) -> Result<PendingSwitch, StartRefusal> {
        if let refused = Self.approvalRefusal(commit: commit, action: action, from: from, within: within) { return .failure(refused) }
        let window = within ?? Self.defaultWindow
        let at = now()
        var pending = PendingSwitch(commit: commit, action: action.lowercased(), from: from, approvedAt: at, expires: at.addingTimeInterval(window))
        pending.within = within.map { Int($0) }
        (pending.waiter, pending.waiterStart) = (waiter?.pid, waiter?.startTicks)
        lock.withLock { record = pending; unverified = nil }
        save()
        tell(Self.toldApproved(pending))
        return .success(pending)
    }

    /// Why `approve` would refuse an approval of `commit` (`from`: the build that runs) for `within`; nil: it wouldn't.
    public static func approvalRefusal(commit: String, action: String, from: String?, within: TimeInterval?) -> StartRefusal? {
        guard NodeUnit.isCommit(commit) else { return StartRefusal("build.pending needs commit, 40 lowercase hex digits") }
        guard UUID(uuidString: action) != nil else { return StartRefusal("build.pending needs an action id (a UUID)") }
        let window = within ?? defaultWindow
        guard window >= LeadVaultV2.Pending.shortestWindow, window <= longestWindow else {
            return StartRefusal("a pending switch waits between 1 minute and \(Int(longestWindow / 3600)) hours: asked \(Int(window)) s")
        }
        if let from, from == commit { return StartRefusal("build \(commit.prefix(12)) runs already: nothing to switch to") }
        return nil
    }

    /// The user's cancel, once the vault recorded it (`action`: the approval it ended; nil: whichever is open): nothing
    /// switches; the leads are told.
    @discardableResult
    public func cancel(action: String? = nil) -> PendingSwitch? {
        let ended: PendingSwitch? = lock.withLock {
            guard var pending = record, action.map({ $0 == pending.action }) ?? true, pending.open(at: now()), pending.phase != .switching else { return nil }
            pending.phase = .cancelled
            pending.switchedAt = now()
            record = pending
            return pending
        }
        guard let ended else { return nil }
        save()
        tell("The switch to build \(ended.commit.prefix(12)) was cancelled by the user: nothing switches. Start workers as usual.")
        return ended
    }

    // MARK: Its follow-ups

    /// What a follow-up of `kind` (`boundKinds`) with `args` is to the approval: not bound (no `pending`), bound to it, or
    /// refused with why (another action or commit, past its window, an ended one, a phase it doesn't take).
    public enum Bound: Equatable, Sendable {
        case unbound
        case bound(PendingSwitch)
        case refused(String)
    }

    public func bound(kind: String, args: [String: NodeWire.Value]?) -> Bound {
        guard let named = args?["pending"] else { return .unbound }
        guard Self.boundKinds.contains(kind) else { return .refused("\(kind) takes no pending switch") }
        guard let action = named.string?.lowercased(), UUID(uuidString: action) != nil else { return .refused("pending must be the pending switch's action id (a UUID)") }
        let commit = args?["commit"]?.string
        expireIfDue()
        return lock.withLock {
            guard let pending = record, pending.action == action else {
                return .refused("no pending switch of the node's has that approval (it was replaced, or never made): approve one with `vibeswitcher switch --when-quiet COMMIT`")
            }
            guard commit == pending.commit else {
                return .refused("the approval is for build \(pending.commit.prefix(12)), not \(ConfigSeal.inert(commit ?? "none", limit: 64)): a different build needs its own approval (`vibeswitcher switch --when-quiet COMMIT`)")
            }
            switch pending.phase {
            case .expired: return .refused(Self.expiredText(pending))
            case .cancelled: return .refused("the pending switch to \(pending.commit.prefix(12)) was cancelled: approve it again to switch")
            case .failed: return .refused("the pending switch to \(pending.commit.prefix(12)) didn't complete: approve it again to switch")
            case .switched: return kind == "build.seal" ? .bound(pending) : .refused("build \(pending.commit.prefix(12)) runs already: its pending switch is done")
            case .approved, .installed, .switching:
                guard now() < pending.expires else { return .refused(Self.expiredText(pending)) }
                if kind == "build.installed", pending.phase != .approved { return .refused("the install of \(pending.commit.prefix(12)) was recorded once already") }
                if kind == "build.seal", pending.phase != .switching { return .refused("build.seal follows the pending switch's handover, which hasn't been asked") }
                // Its handover asked once (recorded in the vault before it went): another switch needs another approval.
                if kind == "build.switch", pending.phase == .switching {
                    return .refused("the switch to \(pending.commit.prefix(12)) under this approval was asked already: approve it again to switch (`vibeswitcher switch --when-quiet \(pending.commit)`)")
                }
                return .bound(pending)
            }
        }
    }

    /// The install's change recorded: now it waits for a quiet moment.
    public func installed() {
        let changed: Bool = lock.withLock {
            guard var pending = record, pending.phase == .approved else { return false }
            pending.phase = .installed
            pending.installedAt = now()
            record = pending
            return true
        }
        if changed { save() }
    }

    /// The handover is asked now, its use recorded in the vault (which judged it open): written before it goes (the new
    /// server reads it), and the leads told.
    public func handingOver(_ commit: String) {
        let told: PendingSwitch? = lock.withLock {
            guard var pending = record, pending.commit == commit, pending.phase == .approved || pending.phase == .installed else { return nil }
            pending.phase = .switching
            pending.waitingOn = nil
            record = pending
            return pending
        }
        guard let told else { return }
        save()
        tell("No worker or verifier runs now, so the node switches to build \(told.commit.prefix(12)) as approved. Sessions stay; "
             + "the node's server restarts in a moment, and its new build tells you once it runs.")
    }

    /// The handover asked under the approval didn't complete (the host said no, or the node came back on the build before):
    /// the approval is spent (its use is in the vault), so it ends as failed and every lead is told. One whose handover
    /// was never asked (refused before: a worker began, a held change, the vault's no) stays as it was.
    public func handOverEnded(_ commit: String) {
        // Its use is recorded in the vault (one use an approval has): it didn't complete, and nothing switches under it again.
        let ended: PendingSwitch? = lock.withLock {
            guard var pending = record, pending.commit == commit, pending.phase == .switching else { return nil }
            pending.phase = .failed
            pending.switchedAt = now()
            pending.waitingOn = nil
            record = pending
            return pending
        }
        guard let ended else { return }
        save()
        self.ended?(ended)
        tell(Self.failedText(ended) + ". Start workers as usual.")
    }

    /// What the switch waits on now (the sessions that hold it), for the page and `status`.
    public func waiting(on blockers: [String]) {
        lock.withLock {
            guard var pending = record, pending.phase == .approved || pending.phase == .installed, pending.waitingOn != blockers else { return }
            pending.waitingOn = blockers
            record = pending
        }
    }

    /// At a server's start: a switch handed over to the build that runs now (`running`) is done, and every lead told so;
    /// one whose handover was asked but whose start runs another build didn't complete, and every lead is told that.
    public func started(running: String?) {
        let ended: PendingSwitch? = lock.withLock {
            if unverified != nil { startedPending = running; return nil }
            guard var pending = record, let running else { return nil }
            if pending.commit == running, pending.phase == .switching || pending.phase == .installed || pending.phase == .approved {
                pending.phase = .switched
            } else if pending.commit != running, pending.phase == .switching {
                pending.phase = .failed
            } else {
                return nil
            }
            pending.switchedAt = now()
            record = pending
            return pending
        }
        guard let ended else { return }
        save()
        self.ended?(ended)
        if ended.phase == .failed { return tell(Self.failedText(ended) + ". Start workers as usual.") }
        tell("The node switched to build \(ended.commit.prefix(12))" + (ended.from.map { " (from \($0.prefix(12)))" } ?? "")
             + " at \(Self.clock(ended.switchedAt ?? now())). It runs now. " + Self.restartedByTheNode)
    }

    /// What every lead is told once the node switched by itself (the hold fix's rule, `NodeTexts.restartLeads`): a lead
    /// started before the switch launches the old build's way, which the new build's seal may hold, so the node restarts
    /// it on the new build at its next quiet moment (`BuildRotation.swift`, which tells each such lead so), and asks the
    /// user nothing.
    static let restartedByTheNode = "A lead started before the switch launches workers the old build's way, which the new build's seal may hold: "
        + "the node restarts each such lead itself at its next quiet moment (its note, questions and cards carried) and tells it so. "
        + "If you were started before the switch, start no worker or verifier until then: the node refuses them."

    /// What a lead the node couldn't restart after a switch is told (`BuildRotation.fallback`, after why): the to-do.
    static let restartBeforeWorkers = "Before you start a worker or verifier, ask the user to restart you once (ask_user_to_do): "
        + "until then you launch them the old build's way, which the new build's seal may hold, and a hold stops every project's launches."

    static func failedText(_ pending: PendingSwitch) -> String {
        "The switch to build \(pending.commit.prefix(12)) didn't complete" + (pending.from.map { ": the node runs build \($0.prefix(12)) still" } ?? "")
    }

    /// Past its window with no switch, or its waiting command line gone before the handover (nothing else switches):
    /// ended, and every lead told it's fine to start workers again. A handover asked before the window's end has the
    /// handover's longest wait after it to be said by the new build's start (`started`) before it counts as failed.
    public func expireIfDue() {
        let ended: (pending: PendingSwitch, waiterGone: Bool)? = lock.withLock {
            guard var pending = record, pending.phase == .approved || pending.phase == .installed || pending.phase == .switching else { return nil }
            let at = now()
            if pending.phase != .switching, let pid = pending.waiter, let start = pending.waiterStart, !runs(pid, start) {
                pending.phase = .failed
                pending.switchedAt = at
                pending.waitingOn = nil
                record = pending
                return (pending, true)
            }
            let due = pending.phase == .switching ? pending.expires.addingTimeInterval(Self.handoverGrace) : pending.expires
            guard at >= due else { return nil }
            // A handover asked and never followed by the new build's start (`started`): it didn't complete.
            pending.phase = pending.phase == .switching ? .failed : .expired
            record = pending
            return (pending, false)
        }
        guard let ended else { return }
        save()
        self.ended?(ended.pending)
        if ended.waiterGone { return tell(Self.waiterGoneText(ended.pending)) }
        tell((ended.pending.phase == .failed ? Self.failedText(ended.pending) : Self.expiredText(ended.pending)) + ". Start workers as usual.")
    }

    /// How long after its window a handover asked within it may still be said done by the new build's start.
    public static let handoverGrace: TimeInterval = SwitchRequest.longestWait + 60

    /// Whether process `pid` runs still, the one that started at `start` (not another given its number since).
    public static func processRuns(_ pid: Int32, _ start: UInt64) -> Bool {
        Platform.Processes.link(pid)?.startTicks == start
    }

    static func waiterGoneText(_ pending: PendingSwitch) -> String {
        "The switch to build \(pending.commit.prefix(12)) won't happen: the command line waiting for its quiet moment (pid \(pending.waiter ?? 0)) "
            + "ended before one came, and nothing switched. Start workers as usual. To switch, run `vibeswitcher update` again "
            + "(or `vibeswitcher switch --when-quiet \(pending.commit)`)."
    }

    // MARK: What the page and status show

    /// The state in a word (`available` is the update watch's, not this), a line, and when; nil when none is to be shown.
    public struct Shown: Codable, Equatable, Sendable {
        public var state: String
        public var commit: String
        public var line: String
        public var expires: String?
        public var waitingOn: [String]?
    }

    public func shown() -> Shown? {
        expireIfDue()
        guard let pending = current else { return nil }
        let at = now()
        let short = String(pending.commit.prefix(12))
        switch pending.phase {
        case .approved:
            return Shown(state: "approved", commit: pending.commit, line: "approved: build \(short) is installing; the node switches to it at the first quiet moment, until \(Self.clock(pending.expires))",
                         expires: NodeWire.dateText(pending.expires), waitingOn: pending.waitingOn)
        case .installed:
            let waits = (pending.waitingOn ?? []).isEmpty ? "" : " (waiting on \(pending.waitingOn!.count) worker\(pending.waitingOn!.count == 1 ? "" : "s") or verifiers)"
            return Shown(state: "installed", commit: pending.commit, line: "installed, switching when quiet: build \(short), until \(Self.clock(pending.expires))" + waits,
                         expires: NodeWire.dateText(pending.expires), waitingOn: pending.waitingOn)
        case .switching:
            return Shown(state: "switching", commit: pending.commit, line: "switching to build \(short) now", expires: NodeWire.dateText(pending.expires))
        case .switched:
            guard at.timeIntervalSince(pending.switchedAt ?? at) < Self.shownFor else { return nil }
            return Shown(state: "switched", commit: pending.commit, line: "switched to build \(short) at \(Self.clock(pending.switchedAt ?? at))")
        case .expired:
            guard at.timeIntervalSince(pending.expires) < Self.shownFor else { return nil }
            return Shown(state: "expired", commit: pending.commit, line: Self.expiredText(pending))
        case .cancelled:
            guard at.timeIntervalSince(pending.switchedAt ?? at) < Self.shownFor else { return nil }
            return Shown(state: "cancelled", commit: pending.commit, line: "the switch to build \(short) was cancelled")
        case .failed:
            guard at.timeIntervalSince(pending.switchedAt ?? pending.expires) < Self.shownFor else { return nil }
            return Shown(state: "failed", commit: pending.commit, line: Self.failedText(pending))
        }
    }

    // MARK: Words

    static func toldApproved(_ pending: PendingSwitch) -> String {
        "The user approved switching the node to build \(pending.commit.prefix(12)) at its first quiet moment: the first moment no worker "
            + "or verifier runs, until \(clock(pending.expires)). Please hold off starting new workers and verifiers that can wait, so it comes "
            + "sooner; running work is never interrupted (a worker idle since its last report is parked, and start_worker continues it). "
            + "You will be told when it switches."
    }

    static func expiredText(_ pending: PendingSwitch) -> String {
        "the approval to switch to build \(pending.commit.prefix(12)) expired at \(clock(pending.expires)) with no quiet moment: nothing switched; "
            + "approve it again with `vibeswitcher switch --when-quiet \(pending.commit)`"
    }

    public static func clock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    // MARK: The file

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()
    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private func save() {
        guard let file, let record = current, let data = try? Self.encoder.encode(record) else { return }
        try? VibePaths.writePrivate(data, to: file)
    }
}
