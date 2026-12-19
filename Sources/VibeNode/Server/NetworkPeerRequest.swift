import Foundation
import VibeCore

// MARK: network.peer

extension Requests {
    /// `network.peer` (the two-node design, "The pages"): the pinned peer's card and this node's own half of the
    /// pinning (`NodeLinkService.answer`). A read of the user's own (`webRead`: the terminal, or a page whose token
    /// reads; never a session's process). With `reload`, the trust file is read again first (`nodes reload`, and
    /// `nodes pin` after its helper): it changes nothing a caller chooses, only when the node looks at root's file.
    ///
    /// **Off** (no `nodeLink`: `NodeLinks.usersNode` false), it is answered as any kind this server doesn't take, in
    /// `act`'s own words. One read at a time, off `queue`: an ask before a read begins shares that read's answer (a
    /// reload among them makes it a reload), so a page asking from every tab costs one read, and a reload asked after
    /// a read began gets a read of its own, never an answer from before its trust change. Nothing is recorded.
    func networkPeer(_ request: NodeWire.Request, reply: @escaping (NodeWire.Reply) -> Void) {
        guard let nodeLink else { return reply(.init(re: request.id, error: .init(.unknownKind, "this server doesn't take \(request.kind)"))) }
        let reload: Bool
        switch request.typedArgs(WireKinds.NetworkPeer.Args.self) {
        case .failure(let failure): return reply(.init(re: request.id, error: failure))
        case .success(let args): reload = args.reload == true
        }
        let answer: (WireKinds.NetworkPeer.Result) -> Void = { reply(.init(re: request.id, typed: $0)) }
        if peerPending != nil {
            peerPending?.waiting.append(answer)
            if reload { peerPending?.reload = true }
            return
        }
        peerPending = (reload, [answer])
        let queue = self.queue
        peerReads.async { [weak self] in
            let taken = queue.sync { () -> (reload: Bool, waiting: [(WireKinds.NetworkPeer.Result) -> Void])? in
                defer { self?.peerPending = nil }
                return self?.peerPending
            }
            guard let taken else { return }
            let result = nodeLink.answer(reload: taken.reload)
            queue.async { for each in taken.waiting { each(result) } }
        }
    }
}
