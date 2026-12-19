import Foundation
import VibeCore

// MARK: network.peers

extension Requests {
    /// `network.peers` (the seamless design's part 3, links only): the user's other devices as this node's root-only
    /// `tailscale status --json` names them (`Tailnet.peers`), for the Network page's links. A read of the user's own
    /// (`webRead`: the terminal, or a page whose token reads; never a session's process). Its answer is `known: false`,
    /// with no list, whenever Tailscale's status can't be read or trusted. One read at a time, off `queue`: an ask while
    /// one runs waits for that one's answer (the page asks every 30 s, from each tab); the read is bounded by
    /// `Tailnet.patience`. Nothing is recorded or logged: it changes nothing.
    func networkPeers(_ request: NodeWire.Request, reply: @escaping (NodeWire.Reply) -> Void) {
        if case .failure(let failure) = request.typedArgs(WireKinds.NetworkPeers.Args.self) { return reply(.init(re: request.id, error: failure)) }
        let answer: (WireKinds.NetworkPeers.Result) -> Void = { reply(.init(re: request.id, typed: $0)) }
        if peersWaiting != nil { peersWaiting?.append(answer); return }
        peersWaiting = [answer]
        let (reader, queue) = (peersReader, self.queue)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = reader()
            queue.async {
                let waiting = self.peersWaiting ?? []
                self.peersWaiting = nil
                for each in waiting { each(result) }
            }
        }
    }
}
