import Foundation
import VibeCore

/// The two sides of the user's conversation with a lead as the node keeps them (2026-12-05: the user asked the lead
/// "tell me what your plan is" from the page; their message left the feed once read, and nothing the lead said back
/// showed there).
///
/// - **The lead's answers** (`reply.post`, `NodeReplyPost`): taken only from the lead's tool server under the host's
///   seal (`Requests.replyPost`), kept by root, the newest `repliesKept`, each stamped with the node's clock. Never read
///   from `board.json`, which any session can write.
/// - **Across a restart**: the answers and the tells the lead had read (their words and when) ride in `cards.json`
///   (`CardKeep.File.talk`), taken back only while the vault vouches for its bytes, as the open cards are. A tell not yet
///   read when the server stopped isn't kept (its mark would be a guess, `UserDeliveries.swift`); a host restart starts
///   the vault over, and nothing comes back then.
///
/// Both go on the lead's value (`Requests.leadValue`: `told`, `replies`), read by whoever reads the lead's value already,
/// the newest within `talkBudget` bytes each.
public struct LeadReply: Codable, Equatable, Sendable {
    public var id: String
    public var text: String
    public var at: Date
}

/// A tell the lead had read, as a server before this one kept it.
public struct KeptTell: Codable, Equatable, Sendable {
    public var action: String
    public var at: Date
    public var delivered: Date
    public var text: String
}

/// A root's conversation as `cards.json` keeps it.
public struct KeptTalk: Codable, Equatable, Sendable {
    public var replies: [LeadReply] = []
    public var told: [KeptTell] = []
}

extension LeadEngine {
    /// How many of a root's answers the node keeps and the lead's value lists (the newest).
    static let repliesKept = 20
    /// An answer's words in the lead's value: at most this many bytes and lines (inert, as the tells').
    static let replyBytes = NodeReplyPost.bytesAtMost
    static let replyLines = 200
    /// The most bytes the lead's value gives its answers, and its tells, each: the newest that fit, so the value stays
    /// well inside one entry of a snapshot in parts (`NodeWire.entryBytes`; past it the page would drop the whole lead).
    static let talkBudget = 48 * 1024

    /// `items`' values, the newest that fit in `talkBudget` bytes (one at least), oldest first.
    static func budgeted(_ items: [NodeWire.Value]) -> [NodeWire.Value] {
        var kept: [NodeWire.Value] = []
        var bytes = 2
        for item in items.reversed() {
            let size = ((try? JSONEncoder().encode(item))?.count ?? Int.max) + 1
            guard kept.isEmpty || bytes + size <= talkBudget else { break }
            kept.append(item)
            bytes += size
        }
        return kept.reversed()
    }

    /// The answers as the lead's value carries them: inert, each at most `replyBytes`, the newest within `talkBudget`.
    static func repliesValue(_ replies: [LeadReply]) -> [NodeWire.Value] {
        budgeted(replies.suffix(repliesKept).map { reply in
            .object(["id": .string(BoardValue.text(reply.id, limit: 80, lines: 1)), "text": .string(BoardValue.text(reply.text, limit: replyBytes, lines: replyLines)),
                     "at": .date(reply.at)])
        })
    }

    /// The root a post names, as the leads are kept by it (`questionPosted` too).
    static func talkRoot(_ root: String) -> String { (root as NSString).standardizingPath }

    /// `list` with `reply` added, unless one of its id is there (a post sent again), the newest `repliesKept`.
    static func adding(_ reply: LeadReply, to list: [LeadReply]) -> [LeadReply] {
        guard !list.contains(where: { $0.id == reply.id }) else { return list }
        return Array((list + [reply]).suffix(repliesKept))
    }

    /// The lead of `root` answered the user (its sealed post): kept, said on its value, and written with the cards. On
    /// `queue`.
    @discardableResult
    func replyPosted(_ posted: NodeReplyPost.Reply, root: String, at: Date = Date()) -> LeadReply {
        let root = Self.talkRoot(root)
        let reply = LeadReply(id: posted.id, text: posted.text, at: at)
        leadReplies[root] = Self.adding(reply, to: leadReplies[root] ?? [])
        publishMarks(root: root)
        keepCards()
        return reply
    }

    /// Each root's conversation to keep across a restart: its answers, and the tells the lead read (with their words),
    /// those this server followed and those a server before it kept, the newest `toldKept`. On `queue`.
    func keptTalk() -> [String: KeptTalk] {
        // Only roots that have a lead here: talk never grows past the projects, nor crowds the cards out of the file.
        let roots = Set(leads.leads.values.map { Self.talkRoot($0.root) })
        return keptTalk(roots: roots)
    }

    func keptTalk(roots: Set<String>) -> [String: KeptTalk] {
        var talk: [String: KeptTalk] = [:]
        for (root, replies) in leadReplies where !replies.isEmpty { talk[root, default: KeptTalk()].replies = replies }
        var told = keptTold
        for entry in userDeliveries.values where entry.kind == .tell && entry.withdrawn == nil {
            guard let delivered = entry.delivered, let text = entry.text else { continue }
            told[Self.talkRoot(entry.root), default: []].append(KeptTell(action: entry.action, at: entry.at, delivered: delivered, text: text))
        }
        for (root, tells) in told {
            var seen: Set<String> = []
            let kept = tells.sorted { ($0.at, $0.action) < ($1.at, $1.action) }.filter { seen.insert($0.action).inserted }.suffix(Self.toldKept)
            if !kept.isEmpty { talk[root, default: KeptTalk()].told = Array(kept) }
        }
        return talk.filter { roots.contains(Self.talkRoot($0.key)) }
    }

    /// The most bytes the conversation takes in `cards.json` (whose `CardKeep.bytesAtMost` the open cards share): past
    /// it the oldest answers go first, then the oldest read tells, so talk never stops the cards being kept (the audit's
    /// nit, 2026-12-05).
    static let talkKeptBytes = 1024 * 1024

    /// `talk` within `budget` bytes: the oldest answers, of any root, left out first, then the oldest read tells.
    static func trimmed(_ talk: [String: KeptTalk], budget: Int = talkKeptBytes) -> [String: KeptTalk] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        func size(_ item: some Encodable) -> Int { ((try? encoder.encode(item))?.count ?? budget) + 1 }
        // Each item's own bytes, and some for its root's key and lists.
        var bytes = talk.reduce(2) { sum, entry in
            sum + entry.key.utf8.count + 32 + entry.value.replies.map(size).reduce(0, +) + entry.value.told.map(size).reduce(0, +)
        }
        guard bytes > budget else { return talk }
        var talk = talk
        let replies = talk.flatMap { root, kept in kept.replies.map { (root, $0) } }.sorted { ($0.1.at, $0.1.id) < ($1.1.at, $1.1.id) }
        let told = talk.flatMap { root, kept in kept.told.map { (root, $0) } }.sorted { ($0.1.at, $0.1.action) < ($1.1.at, $1.1.action) }
        for (root, reply) in replies where bytes > budget {
            talk[root]?.replies.removeAll { $0.id == reply.id }
            bytes -= size(reply)
        }
        for (root, tell) in told where bytes > budget {
            talk[root]?.told.removeAll { $0.action == tell.action }
            bytes -= size(tell)
        }
        return talk.filter { !$0.value.replies.isEmpty || !$0.value.told.isEmpty }
    }

    /// `talk`, as a server before this one kept it, taken back: each root's answers ahead of any posted meanwhile, its
    /// read tells as history. On `queue`.
    func takeBackTalk(_ talk: [String: KeptTalk]) {
        guard !talk.isEmpty else { return }
        for (named, kept) in talk {
            let root = Self.talkRoot(named)
            var replies = leadReplies[root] ?? []
            for reply in kept.replies.reversed() where !replies.contains(where: { $0.id == reply.id }) { replies.insert(reply, at: 0) }
            leadReplies[root] = Array(replies.sorted { $0.at < $1.at }.suffix(Self.repliesKept))
            keptTold[root] = Array(kept.told.suffix(Self.toldKept))
            publishMarks(root: root)
        }
        note("talk: \(talk.values.map(\.replies.count).reduce(0, +)) answer(s) of the leads and \(talk.values.map(\.told.count).reduce(0, +)) read message(s) taken back across the restart")
    }
}
