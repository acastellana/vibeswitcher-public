import Foundation
import VibeCore

/// The show kinds (the errands design's slice 1a, "show, in memory"): `show.file` (any process: the host's show stamp
/// inside is the authority; never a page), `show.list` (a private read: a page that reads, or the socket's user's voice),
/// and `show.dismiss` (a page that drafts: the item gone for every page, nothing recorded, nobody told). None is recorded
/// or appended to `Requests.accepted`. On the engine's queue.
extension Requests {
    /// The show kinds, all of them.
    public static let showKinds: Set<String> = Set(KindSpec.all.map(\.name).filter { $0.hasPrefix("show.") })

    private func showRefusal(_ request: NodeWire.Request, _ refusal: Shows.Refusal) -> NodeWire.Reply {
        .init(re: request.id, error: .init(refusal.code, refusal.words))
    }

    /// `show.file` and `show.list` as `act` hands them.
    func showAct(_ request: NodeWire.Request, reply: @escaping (NodeWire.Reply) -> Void) {
        switch request.kind {
        case "show.file":
            guard let shows else { return reply(showRefusal(request, .off)) }
            // The filer's first question (`ShowFiling.run`): whether shows are on, before it reads, stamps or writes
            // anything. Reads no file.
            if request.args?["gate"]?.bool == true { return reply(.init(re: request.id, result: .object(["on": .bool(shows.isOn)]))) }
            guard let id = request.args?["id"]?.string else { return reply(showRefusal(request, .malformed)) }
            shows.file(id: id) { [weak self] answer in
                guard let self else { return }
                switch answer {
                case .shown: reply(.init(re: request.id, result: .object(["state": .string("shown")])))
                case .refused(let refusal): reply(self.showRefusal(request, refusal))
                }
            }
        case "show.list": reply(showList(request))
        default: reply(.init(re: request.id, error: .init(.unknownKind, "this server doesn't take \(request.kind)")))
        }
    }

    /// `show.list`: the held shows as the user's clients see them, oldest first; none while off. Bounded by the node's cap
    /// (`Shows.perNode` items of `ShowRequest`'s limits), so one reply always holds them all.
    func showList(_ request: NodeWire.Request) -> NodeWire.Reply {
        guard let shows, shows.isOn else { return .init(re: request.id, result: .object(["shows": .array([]), "on": .bool(false), "header": .string(ShowItem.header)])) }
        return .init(re: request.id, result: .object(["shows": .array(shows.held.map(\.trayValue)), "on": .bool(true), "header": .string(ShowItem.header)]))
    }

    /// A page's `show.dismiss` (`NodeLive` hands it here, never to `draft`): the item gone for every page; its admission
    /// still counts; nothing recorded; nobody told. The reply's `applied` is the `shows` stream's `seq`.
    public func showDismiss(_ request: NodeWire.Request, reply: @escaping (NodeWire.Reply) -> Void) {
        guard let shows, shows.isOn else { return reply(showRefusal(request, .off)) }
        guard let id = request.args?["show"]?.string else { return reply(.init(re: request.id, error: .init(.badArgs, "show.dismiss needs show"))) }
        let dropped = shows.dismiss(id)
        reply(.init(re: request.id, result: .object(["applied": .object([LiveHub.showCollection: .int(liveSeq?(LiveHub.showCollection) ?? 0)]),
                                                     "show": .string(id), "dismissed": .bool(dropped)])))
    }
}

extension Shows {
    /// The node's shows joined to its server: the host's sessions and stamps, the vault's level, the engine's leads for
    /// a lead's place, the engine's clock for the sweeps. An unreviewed build (`ShowGate.reviewed` false) attaches nothing:
    /// no tray, no sweep, no collector, no look in the folder; every show kind answers off. The collector runs only at a
    /// sweep while the level is on (`Shows.sweep`). On `requests.queue`'s turn at the server's start.
    public static func attach(to requests: Requests, engine: LeadEngine, clock: NodeClock, reviewed: Bool = ShowGate.reviewed,
                              note: @escaping (String) -> Void) -> Shows? {
        guard reviewed else { return nil }
        let shows = Shows(queue: requests.queue, root: requests.root, note: note)
        shows.reviewed = reviewed
        let link = requests.link
        shows.sessions = { link.sessions }
        let vault = link.vault
        shows.verify = { try vault.verifyErrand($0) }
        shows.currentFacts = { try vault.errandFacts(session: $0) }
        shows.vaultV2 = link.vaultV2
        shows.projectRoot = { [weak engine] project in engine?.leads.leads[project]?.root }
        requests.shows = shows
        requests.showSweep = clock.every(Self.sweepEvery) { [weak shows] in shows?.sweep() }
        shows.refreshLevel()
        return shows
    }
}
