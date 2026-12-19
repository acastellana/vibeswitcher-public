import Foundation

/// The exclusive claim a host's lead holds on its project (the node on the Mac's design, row 14; the review of B4's I2):
/// an `flock` on `<folder>/<LeadVault.key(project)>.lock`, taken without waiting (`LOCK_EX | LOCK_NB`) before a lead
/// starts and held while that project's lead runs. The kernel drops it with the process that holds it, so a claim can't
/// be hidden or faked by a file's contents, and a held one refuses the start. Every VibeSwitcher that takes it in the same
/// folder (`~/.vibeswitcher/lead-claims`, the account's: `standardFolder`) leads a project only while no other does: two
/// nodes now; the app once its own start takes it too (row 14's follow-up, not built: the app is unchanged).
///
/// It fails closed: a claim file that can't be opened (or locked for another reason than another holder) refuses the
/// start too. Safe from any thread.
public final class LeadClaims: @unchecked Sendable {
    /// The folder of the claim files.
    public let folder: URL
    private let lock = NSLock()
    /// The claims held, keyed by `LeadVault.key(project)`: the project path as first taken, its descriptor, and the
    /// lead session it's held for once one started (`follow`).
    private var held: [String: (project: String, descriptor: Int32, lead: UUID?)] = [:]
    /// The projects whose lead runs here without its claim (taken again after a server restart, and refused), keyed by
    /// `LeadVault.key(project)`: the project path and why.
    private var lost: [String: (project: String, why: String)] = [:]

    public init(folder: URL) {
        self.folder = folder
    }

    deinit {
        for claim in held.values { Sys.close(claim.descriptor) }
    }

    /// The account's folder of claims, `<accountHome>/.vibeswitcher/lead-claims`, whatever `VIBESWITCHER_HOME` says: the
    /// one place the app's leads and the user's node's agree on.
    public static func standardFolder(accountHome: String = VibePaths.accountHome) -> URL {
        URL(fileURLWithPath: accountHome, isDirectory: true).appendingPathComponent(".vibeswitcher/lead-claims", isDirectory: true)
    }

    /// `project`'s claim file.
    public func file(_ project: String) -> URL { folder.appendingPathComponent("\(LeadVault.key(project)).lock") }

    /// Takes `project`'s claim (kept if this holds it already): nil, or why it can't be (another holds it; the file
    /// couldn't be opened), in words for the start's refusal.
    public func take(_ project: String) -> String? {
        let key = LeadVault.key(project)
        lock.lock()
        defer { lock.unlock() }
        if held[key] != nil { return nil }
        let path = file(project).path
        let name = LeadMail.project(of: project)
        do { try VibePaths.ensurePrivate(folder) } catch {
            return "the lead's claim on \(name) couldn't be taken (\(folder.path): \(error)), so this node doesn't start a lead there"
        }
        let descriptor = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            return "the lead's claim on \(name) couldn't be taken (\(path): \(String(cString: strerror(errno)))), so this node doesn't start a lead there"
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            Sys.close(descriptor)
            if code == EWOULDBLOCK {
                return "another VibeSwitcher (the app or another node) holds the lead's claim on \(name) on this Mac (\(path)): "
                    + "a project is led by one VibeSwitcher at a time, so this node doesn't start a lead there"
            }
            return "the lead's claim on \(name) couldn't be taken (\(path): \(String(cString: strerror(code)))), so this node doesn't start a lead there"
        }
        held[key] = (project, descriptor, nil)
        lost[key] = nil
        return nil
    }

    /// `project`'s lead runs without its claim: `why` it couldn't be taken again. Until it is (`take`), or that lead
    /// ends (`keepUnclaimed`), the project is shown as unclaimed and no new lead is granted there (`unclaimed`).
    public func markUnclaimed(_ project: String, why: String) {
        let key = LeadVault.key(project)
        lock.lock()
        defer { lock.unlock() }
        if held[key] == nil { lost[key] = (project, why) }
    }

    /// Why `project`'s running lead has no claim; nil when it has one, or none runs.
    public func unclaimed(_ project: String) -> String? {
        let key = LeadVault.key(project)
        lock.lock()
        defer { lock.unlock() }
        return lost[key]?.why
    }

    /// Every project whose running lead has no claim, and why.
    public var unclaimedProjects: [String: String] {
        lock.lock()
        defer { lock.unlock() }
        // One path under two keys (a link re-pointed between two marks) is said once, not a crash.
        return Dictionary(lost.values.map { ($0.project, $0.why) }, uniquingKeysWith: { first, _ in first })
    }

    /// Forgets the unclaimed projects but `running` (whose leads still run): a lead that ended needs no claim.
    public func keepUnclaimed(_ running: Set<String>) {
        let keys = Set(running.map(LeadVault.key))
        lock.lock()
        defer { lock.unlock() }
        lost = lost.filter { keys.contains($0.key) }
    }

    /// Why no new lead may be granted for `project` (a start's, a handover's): its running lead has no claim, and it
    /// still can't be taken. nil when it may (the claim held, or taken now).
    public func grantRefusal(_ project: String) -> String? {
        guard let lost = unclaimed(project) else { return nil }
        guard let why = take(project) else { return nil }
        return "the lead of \(LeadMail.project(of: project)) runs here without its claim (\(lost); now: \(why)): "
            + "no new lead is granted there until the claim is taken again or that lead ends"
    }

    /// Lets `project`'s claim go (nothing when it isn't held).
    public func release(_ project: String) {
        let key = LeadVault.key(project)
        lock.lock()
        defer { lock.unlock() }
        guard let claim = held.removeValue(forKey: key) else { return }
        Sys.close(claim.descriptor)
    }

    /// The projects whose claims this holds.
    public var projects: Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return Set(held.values.map(\.project))
    }

    /// `project`'s claim is held for the lead session `lead` (a start's, or the one that replaced it).
    public func assign(_ project: String, to lead: UUID) {
        let key = LeadVault.key(project)
        lock.lock()
        defer { lock.unlock() }
        if held[key] != nil { held[key]?.lead = lead }
    }

    /// The claims following the host's sessions: `live`, the running lead session of each project; `listed`, every
    /// session the host lists and whether it runs; `starting`, the projects whose start is under way. A claim follows its
    /// project's running lead (an idle handover's new one too). It's let go when its lead is listed as ended, or when it
    /// was taken for a start that is over and left no lead. A lead not listed yet (its start's reply came first) keeps it:
    /// the host lists a session until long after it ends, and a host gone takes this process with it. `holding`: projects
    /// whose claim stays while the user's end of their lead and team is under way (`lead.end`: let go once they've all
    /// ended, not when the lead alone has). The projects let go.
    @discardableResult
    public func follow(live: [String: UUID], listed: [UUID: Bool], starting: Set<String>, holding: Set<String> = []) -> [String] {
        let liveByKey = Dictionary(live.map { (LeadVault.key($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
        let startingKeys = Set(starting.map(LeadVault.key))
        let holdingKeys = Set(holding.map(LeadVault.key))
        lock.lock()
        defer { lock.unlock() }
        var gone: [String] = []
        for (key, claim) in held {
            // The spelling the claim was taken under first, when the host lists it so; else any spelling of the same key.
            if let running = live[claim.project] ?? liveByKey[key] {
                held[key]?.lead = running
                continue
            }
            let ended = claim.lead.map { listed[$0] == false } ?? !startingKeys.contains(key)
            guard ended, !holdingKeys.contains(key) else { continue }
            Sys.close(claim.descriptor)
            held[key] = nil
            gone.append(claim.project)
        }
        return gone.sorted()
    }
}
