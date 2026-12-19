import Foundation
import VibeCore

extension LeadEngine {
    /// The host welcomed the link (each welcome, `HostLink.onWelcome`): what waited for its sessions goes on. On `queue`.
    public func welcomed() {
        room.look(checkWaits: false)
        askPlugins()
        startPending()
        sessionsChanged()
        restartLook()
    }

    /// `stop` is under way: no start goes on from now, and what waits for one is refused. On `queue`.
    public func stopStarting() {
        stopping = true
        // Nothing keeps the machine awake for a node that stops (`NodeKeepAwake.stop`).
        keepAwake?.stop()
        if !pendingStarts.isEmpty {
            note("lead: \(pendingStarts.values.map(\.starts.count).reduce(0, +)) starts that waited for the host's welcome dropped: the node is stopping")
        }
        pendingStarts = [:]
        noteStoppedLeads()
    }

    /// `stop` was refused: starts are taken again. On `queue`.
    public func startAgain() {
        stopping = false
        keepAwake?.resume()
    }

    static let stoppingRefusal = "the node is stopping: no lead starts"

    /// The host's list changed: each project's lead sessions again.
    func sessionsChanged() {
        leads.update(sessions: link.sessions, holders: holders)
        noteKnownLeads()
        holdClaims()
    }

    /// The lead claims (`LeadClaims`) follow the leads this host runs: each running lead's claim taken again (a server
    /// started anew while its leads ran, `restoreState`), said when another holds it; each one whose lead ended, or
    /// whose start is over and left none, let go (`LeadClaims.follow`). On `queue`.
    /// What `status` says of each project whose running lead has no claim (`LeadClaims.unclaimed`).
    public var claimNotices: [String] {
        (claims?.unclaimedProjects ?? [:]).sorted { $0.key < $1.key }.map { project, why in
            "the lead of \(LeadMail.project(of: project)) runs unclaimed: \(why). No new lead is granted there until its claim is taken again or it ends"
        }
    }

    func holdClaims() {
        guard let claims else { return }
        let live = LeadStore.leadSessions(link.sessions) { [holders] in holders[$0]?.uuidString }.mapValues(\.id)
        for project in Set(live.keys).subtracting(claims.projects).sorted() {
            guard let why = claims.take(project) else { continue }
            // Shown as unclaimed (`status`'s notices), and no new lead granted there until it's taken or the lead ends.
            if claims.unclaimed(project) == nil {
                note("lead: \(LeadMail.project(of: project)): its lead runs unclaimed (\(why)): no new lead is granted there until its claim is taken again or it ends")
            }
            claims.markUnclaimed(project, why: why)
        }
        claims.keepUnclaimed(Set(live.keys))
        let listed = Dictionary(link.sessions.map { ($0.id, $0.isLive) }) { first, _ in first }
        let holding = claims.projects.filter { project in endingLeads.contains(Requests.canonical(project)) }
        for project in claims.follow(live: live, listed: listed, starting: Set(starting.keys).union(pendingStarts.keys), holding: holding) {
            note("lead: \(LeadMail.project(of: project)): no lead of this node runs there now: its claim let go")
        }
    }
}
