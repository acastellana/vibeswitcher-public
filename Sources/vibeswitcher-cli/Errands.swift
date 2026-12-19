import Foundation
import VibeCore
import VibeNode

/// `vibeswitcher errands [--all]` and `vibeswitcher errand answer|decline|mute ID` (the errands design's slice 1): the
/// errand cards sessions filed for you, every word of a session's printed inert and marked as the session's; and your
/// reply in your own voice, after the card's code is typed, recorded in the vault before it settles the card. The reply
/// is the draft you left on a page or the text on standard input, never an argument (`ErrandAnswerInput`).
enum ErrandCommand {
    static let usage = "usage: vibeswitcher errands [--all | ID] | errand answer ID [--choice N] [--confirmed] | errand decline ID | errand mute ID"

    static func list(_ arguments: [String]) -> Int32 {
        // One card by its whole id (it always fits a reply), or the list (bounded: a card past its room stands as its stub).
        let ids = arguments.filter { !$0.hasPrefix("-") }
        guard ids.count <= 1, arguments.allSatisfy({ $0 == "--all" || !$0.hasPrefix("-") }), ids.isEmpty || !arguments.contains("--all") else {
            return Say.usage(usage)
        }
        let context = NodeContext.current()
        context.sayScratch()
        let client: NodeClient
        switch NodeClient.connect(context) {
        case .failure(let failure): return Say.failed(failure)
        case .success(let connected): client = connected
        }
        let args: [String: NodeWire.Value] = ids.first.map { ["card": .string($0)] } ?? (arguments.isEmpty ? [:] : ["all": .bool(true)])
        switch client.request("errand.cards", args: args) {
        case .failure(let failure): return Say.failed(failure)
        case .success(let reply):
            guard reply.ok, let cards = reply.result?["cards"]?.array else { return Say.replyError(reply) }
            if reply.result?["on"]?.bool == false { Say.out("errands are off on this node (`vibeswitcher set errands text` turns them on)") }
            if cards.isEmpty { Say.out(ids.first.map { "no errand card \(ConfigSeal.inert($0, limit: 80))" } ?? "no errand card") }
            for card in cards { lines(card).forEach(Say.out) }
            return 0
        }
    }

    /// A card as the terminal prints it (`ErrandTerminal.lines`).
    static func lines(_ card: NodeWire.Value) -> [String] { ErrandTerminal.lines(card) }

    static func run(_ arguments: [String]) -> Int32 {
        guard let verb = arguments.first, ["answer", "decline", "mute"].contains(verb) else { return Say.usage(usage) }
        let confirmed = arguments.contains("--confirmed")
        let rest = Array(arguments.dropFirst()).filter { $0 != "--confirmed" }
        let input: ErrandAnswerInput
        if verb == "answer" {
            // Standard input is read only when it isn't a terminal (a pipe, a file), bounded to prevent OOM.
            let piped: Data?
            if isatty(0) == 0 {
                let limit = 1 << 20
                let read = (try? FileHandle.standardInput.read(upToCount: limit + 1)) ?? Data()
                guard read.count <= limit else { return Say.refused("errand answer: standard input exceeds 1 MiB") }
                piped = read
            } else {
                piped = nil
            }
            do { input = try ErrandAnswerInput.args(rest, standardInput: piped) } catch { return Say.usage("\(error)") }
        } else {
            guard rest.count == 1, !rest[0].hasPrefix("-") else { return Say.usage(usage) }
            input = .draft(card: rest[0])
        }
        let context = NodeContext.current()
        context.sayScratch()
        let client: NodeClient
        switch NodeClient.connect(context) {
        case .failure(let failure): return Say.failed(failure)
        case .success(let connected): client = connected
        }
        let card: NodeWire.Value
        // The one card, looked up by its id (never the whole list: the review's finding 9).
        switch client.request("errand.cards", args: ["card": .string(input.card)]) {
        case .failure(let failure): return Say.failed(failure)
        case .success(let reply):
            guard reply.ok else { return Say.replyError(reply) }
            guard let found = reply.result?["cards"]?.array?.first(where: { $0["id"]?.string == input.card.lowercased() && $0["open"]?.bool == true }) else {
                return Say.refused("no open errand card \(ConfigSeal.inert(input.card, limit: 80)) (`vibeswitcher errands` lists them; its whole id)")
            }
            card = found
        }
        guard let id = card["id"]?.string, let version = card["version"]?.int else { return Say.refused("the server's errand card has no id") }
        lines(card).forEach(Say.out)
        if case .draft = input, verb == "answer", card["draft"]?["text"]?.string == nil {
            return Say.refused("errand card \(ConfigSeal.inert(id, limit: 80)) has no draft: pipe your reply on standard input")
        }
        let code = NodeIds.code(card: id)
        var args: [String: NodeWire.Value] = ["card": .string(id), "code": .string(code)]
        if verb != "mute" { args["version"] = .int(version) }
        let what: String
        switch verb {
        case "answer":
            args.merge(input.replyArgs) { $1 }
            // The draft as printed above, by its revision and digest: a draft changed while the code is typed isn't sent.
            if case .draft = input {
                guard let revision = card["draft"]?["revision"]?.int, let digest = card["draft"]?["digest"]?.string else {
                    return Say.refused("errand card \(ConfigSeal.inert(id, limit: 80))'s draft has no revision: read it again")
                }
                args["draftRevision"] = .int(revision)
                args["draftDigest"] = .string(digest)
            }
            if confirmed { args["confirmed"] = .bool(true) }
            // Where the reply ends up, said before the code is typed (the slice's review, finding 3).
            what = "This sends your reply to the session as data; it approves nothing. "
                + ConfigSeal.inert(card["conversation"]?.string ?? "Your answer becomes part of that session's conversation, which pages that can read its chat can read.", limit: 300)
        case "decline": what = "This declines the session's question."
        default: what = "This mutes this session's errands for a day; its open cards stay."
        }
        let action = UUID().uuidString.lowercased()
        let said = TypedWord.said(approval: client.approvalRule, action: action, code: code, what: what)
        guard case .success(let typed) = said else { return Say.refused(said.refusal) }
        switch client.change(["answer": "errand.answer", "decline": "errand.decline", "mute": "errand.mute"][verb] ?? "errand.mute", args: args, action: action, typed: typed, timeout: 120) {
        case .failure(let failure): return Say.failed(failure)
        case .success(let reply):
            guard reply.ok else {
                if reply.error?.code == NodeWire.Code.confirm.rawValue {
                    Say.out(ConfigSeal.inert(reply.error?.message ?? "", limit: 400) + " To send it anyway, pipe it again to `vibeswitcher errand answer \(id) --confirmed`.")
                }
                return Say.replyError(reply)
            }
            Say.out("errand \(ConfigSeal.inert(id, limit: 80)): \(ConfigSeal.inert(reply.result?["state"]?.string ?? "done", limit: 20))")
            return 0
        }
    }
}
