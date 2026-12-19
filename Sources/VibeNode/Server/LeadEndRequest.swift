import Foundation
import VibeCore

// MARK: lead.end

extension Requests {
    /// `lead.end` with `folder` and `lead` (`vibeswitcher lead --end FOLDER`, 2026-12-01): one project's lead and its team
    /// ended, the node and every other project's lead, team and ordinary session left running, so the move-over runbook's
    /// "Back to v1" hands one project back without stopping the node (`session.end` refuses a lead and its team; `stop`
    /// ends every session). The terminal's alone (`KindSpec`: no page's token, and as every user's-voice kind, no session).
    ///
    /// Bound to the lead instance the user confirmed (the security review of slice 10): `lead` is the session the command
    /// line showed before the typed code (`NodeIds.session`, or its bare host id), and nothing is ended unless it is the
    /// live lead of this very folder, the one the engine names for the project now. So a delayed or retried end of a lead
    /// that has since ended or been replaced is refused, and its successor keeps running.
    ///
    /// What ends: that lead, then its team, the live workers and verifiers in the project's task worktrees
    /// (`<folder>/.vibeswitcher/worktrees/…`, a project nested in one of them keeping its own): at each change of the
    /// link's list while that lead still runs, a team member that came meanwhile joins them; once it's gone, nothing more
    /// does (what starts after is a successor's). Under the project's rotation gate, taken exclusively (`LeadRotation.gate`,
    /// held shared by every merge, audit and revert, exclusively by a rotation): refused while one of them is under way,
    /// nothing ended. The reply comes once they are gone (at most twice `endWait`; `gone` false then, with what remains).
    /// Once the lead is gone the engine forgets it for a host restart's resume and lets its claim go (`leadEnded`).
    /// Nothing of the project's is written: its board, records, branches and worktrees stay as they are.
    func endLead(_ request: NodeWire.Request, reply: @escaping (NodeWire.Reply) -> Void) {
        guard let folder = RequestArguments.folder(request.args?["folder"]?.string, home: home) else {
            return reply(.init(re: request.id, error: .init(.badArgs, "lead.end needs folder, a full path (/… or ~/…)")))
        }
        let given = request.args?["lead"]?.string?.lowercased() ?? ""
        let bare = given.hasPrefix(NodeIds.node + ":") ? String(given.dropFirst(NodeIds.node.count + 1)) : given
        guard let bound = UUID(uuidString: bare) else {
            return reply(.init(re: request.id, error: .init(.badArgs, "lead.end needs lead, the lead's session as the command line showed it before the code")))
        }
        let root = Self.canonical(folder)
        let shown = ConfigSeal.inert(folder, limit: 200)
        let project = ConfigSeal.inert((root as NSString).lastPathComponent, limit: 80)
        func short(_ id: UUID) -> String { String(id.uuidString.lowercased().prefix(8)) }
        let isLead = { (session: HostSession) in session.isLive && LeadTeams.role(label: session.label) == .lead && Self.canonical(session.cwd) == root }
        // The lead of the folder now: the engine's, else the one live lead session there.
        let named = engine?.leads.leads.values.first { Self.canonical($0.root) == root }?.session
        let liveLeads = link.sessions.filter(isLead)
        let current = named.flatMap { id in liveLeads.first { $0.id == id } } ?? (liveLeads.count == 1 ? liveLeads.first : nil)
        guard let lead = link.sessions.first(where: { $0.id == bound }), isLead(lead), current?.id == bound else {
            let now = current.map { "; session \(short($0.id)) leads \(project) now, and keeps running" } ?? ""
            let why = link.sessions.first { $0.id == bound }.map { session in
                !session.isLive ? "has ended" : isLead(session) ? "was replaced" : "isn't the lead of \(project) (\(shown))"
            } ?? "isn't one the node's host runs"
            return reply(.init(re: request.id, error: .init(.refused, "the lead you confirmed (session \(short(bound))) \(why)\(now): nothing was ended")))
        }
        // The projects a worktree may belong to: the engine's, each live lead's folder, and this one.
        var roots = Set(engine?.leads.leads.values.map { Self.canonical($0.root) } ?? [])
        roots.formUnion(link.sessions.filter { $0.isLive && LeadTeams.role(label: $0.label) == .lead }.map { Self.canonical($0.cwd) })
        roots.insert(root)
        let fixedRoots = roots
        let team = { (session: HostSession) -> Bool in
            guard session.isLive, let role = LeadTeams.role(label: session.label), role == .worker || role == .verifier else { return false }
            return Self.teamRoot(of: Self.canonical(session.cwd), among: fixedRoots) == root
        }
        // A merge, audit, revert or rotation under way holds the gate: never cut short (its branches stay as it leaves them).
        var gate: FileLock?
        if FileManager.default.fileExists(atPath: BoardStore(root: root).folder) {
            guard let taken = FileLock.attempt(LeadRotation.gate(root), shared: false) else {
                return reply(.init(re: request.id, error: .init(.refused, "a merge, audit, revert or rotation of \(project) is under way (it holds the "
                                                                + "project's rotation gate): nothing was ended; ask again once it's done")))
            }
            gate = taken
        }
        let ending = LeadEnding(gate: gate)
        // Its claim stays until the lead and its team have all ended (the engine's refresh would let it go with the lead).
        engine?.endingLeads.insert(root)
        let leadGone = { [link] in !link.sessions.contains { $0.id == bound && $0.isLive } }
        let finish = { [link, weak engine = self.engine] (gone: Bool) in
            guard !ending.answered else { return }
            ending.answered = true
            ending.watch = nil
            ending.gate?.release()
            ending.gate = nil
            let asked = Set(ending.order)
            let remaining = link.sessions.filter { $0.isLive && asked.contains($0.id) }.map { "\($0.tty) (\(ConfigSeal.inert($0.label, limit: 80)))" }
            engine?.endingLeads.remove(root)
            if leadGone() { engine?.leadEnded(root: root, session: bound) } else { engine?.holdClaims() }
            reply(.init(re: request.id, typed: WireKinds.LeadEnd.Result(lead: NodeIds.session(host: bound), ended: ending.order.map { NodeIds.session(host: $0) },
                                                                       gone: gone, remaining: remaining)))
        }
        let look = { [link] in
            guard !ending.answered else { return }
            // The team that came while its lead still ran joins it; once the lead is gone, nothing more does.
            if !leadGone() {
                if !ending.order.contains(bound) {
                    ending.order.append(bound)
                    link.kill(bound)
                }
                ending.team.formUnion(link.sessions.filter(team).map(\.id))
            } else {
                for id in link.sessions.filter({ $0.isLive && ending.team.contains($0.id) }).map(\.id).sorted(by: { $0.uuidString < $1.uuidString })
                where !ending.order.contains(id) {
                    ending.order.append(id)
                    link.kill(id)
                }
            }
            let asked = Set(ending.order)
            let waits = link.sessions.contains { $0.isLive && (asked.contains($0.id) || ending.team.contains($0.id)) }
            if !waits { finish(true) }
        }
        note("lead.end: ending \(project)'s lead session \(short(bound)) and its team (\(root))")
        ending.watch = link.changes.subscribe(on: queue) { _ in look() }
        queue.asyncAfter(deadline: .now() + endWait * 2) { finish(false) }
        look()
    }

    /// One `lead.end`'s wait, on `queue`: whether it was answered, its watch of the link's changes, the sessions it asked
    /// to end (in that order, the lead first), the team it ends once the lead is gone, and the project's rotation gate it
    /// holds until then.
    final class LeadEnding: @unchecked Sendable {
        var answered = false
        var watch: Subscription?
        var order: [UUID] = []
        var team: Set<UUID> = []
        var gate: FileLock?
        init(gate: FileLock?) { self.gate = gate }
    }

    /// `path` with its symbolic links resolved and standardized: the same folder however it was spelled.
    public static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// The project a worker's or verifier's folder belongs to: the deepest of `roots` whose task worktrees hold it
    /// (`<root>/.vibeswitcher/worktrees/…`), so a project nested in another's worktree keeps its own team; nil for none.
    static func teamRoot(of folder: String, among roots: Set<String>) -> String? {
        roots.filter { folder.hasPrefix($0 + "/.vibeswitcher/worktrees/") }.max { $0.count < $1.count }
    }
}

extension LeadEngine {
    /// The lead of `root` (`session`) the user ended (`lead.end`), now gone: the store reads the host's list again (no
    /// lead runs there now), a later host restart doesn't count it as a lead it ended (`knownLeads`), so neither `status`'s
    /// restart notice nor `lead --resume` offers it back, its reopen record goes, and its claim is let go
    /// (`holdClaims`: the claim follows its lead, listed as ended). A lead started there since is the store's again at
    /// the next refresh. On `queue`.
    func leadEnded(root: String, session: UUID) {
        dispatchPrecondition(condition: .onQueue(queue))
        leads.update(sessions: link.sessions, holders: holders)
        let ours = { (path: String) in Requests.canonical(path) == root }
        let stillLed = leads.leads.values.contains { ours($0.root) && $0.session != nil }
        if !stillLed { knownLeads = knownLeads.filter { !ours($0) } }
        for key in reopen.keys where ours(key) && reopen[key]?.session.lowercased() == session.uuidString.lowercased() {
            reopen[key] = nil
        }
        holdClaims()
        saveState()
        note("lead: the user ended the lead of \(LeadMail.project(of: root)) (session \(session.uuidString.prefix(8))) and its team: "
             + "no host restart offers it back, and its claim is let go")
    }
}
