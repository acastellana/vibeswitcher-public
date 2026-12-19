import Foundation
import VibeCore
import VibeNode

/// `vibeswitcher shows` (the errands design's slice 1a): the text sessions are showing you now, each session's words
/// printed inert and marked as the session's. A read in your voice (a session's `show.list` is refused). Shows end on
/// their own after 30 minutes; a page dismisses one.
enum ShowsCommand {
    static let usage = "usage: vibeswitcher shows"

    static func run(_ arguments: [String]) -> Int32 {
        guard arguments.isEmpty else { return Say.usage(usage) }
        let context = NodeContext.current()
        context.sayScratch()
        let client: NodeClient
        switch NodeClient.connect(context) {
        case .failure(let failure): return Say.failed(failure)
        case .success(let connected): client = connected
        }
        switch client.request("show.list", args: [:]) {
        case .failure(let failure): return Say.failed(failure)
        case .success(let reply):
            guard reply.ok, let shows = reply.result?["shows"]?.array else { return Say.replyError(reply) }
            if reply.result?["on"]?.bool == false { Say.out("showing sessions' text is off on this node (`vibeswitcher set show text` turns it on)") }
            Say.out(ConfigSeal.inert(reply.result?["header"]?.string ?? ShowItem.header, limit: 200))
            if shows.isEmpty { Say.out("no session is showing you anything") }
            for show in shows { ShowTerminal.lines(show).forEach(Say.out) }
            return 0
        }
    }
}
