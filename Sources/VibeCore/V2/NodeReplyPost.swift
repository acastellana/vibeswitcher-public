import Foundation

/// The lead's answer to the user, as its tool server posts it to the node's server (`reply_user`, 2026-12-05: the user
/// asked the lead "tell me what your plan is" from the page and nothing it said back showed there). Posted as the
/// lead's questions are (`NodeQuestionPost`): one request on `<root>/v2/server.sock` carrying the host's seal of a
/// `.lead` message over the post's digest, the kind in it, so the server takes it only from the session the vault binds
/// to the project's lead role, under no branch code runner (`Requests.poster`, `sealRefusal`). The node keeps it
/// (`LeadEngine.replyPosted`) and the page shows it under the user's message as the lead's. Never written to
/// `board.json`, which any session can write: what a page shows as the lead's answer is only what the lead posted.
public enum NodeReplyPost {
    /// The request kind on the server's socket.
    public static let kind = "reply.post"
    /// The most a reply may hold, in UTF-8 bytes: the tool refuses more before posting, the server too.
    public static let bytesAtMost = 16_000

    /// What the post carries and its digest covers: the reply's id (the tool's, so a post sent twice is kept once) and
    /// its words. When it was said is the node's clock, never the poster's.
    public struct Reply: Codable, Equatable, Sendable {
        public var id: String
        public var text: String

        public init(id: String = UUID().uuidString.lowercased(), text: String) {
            self.id = id
            self.text = text
        }
    }

    /// The reply as the post carries it and its digest covers: JSON with sorted keys.
    public static func encoded(_ reply: Reply) -> Data { NodeQuestionPost.encodedSorted(reply) }

    /// The post's digest (`NodeQuestionPost.digest(kind:root:payload:)`).
    public static func digest(root: String, reply: Data) -> String { NodeQuestionPost.digest(kind: kind, root: root, payload: reply) }

    /// Posts `reply` for the lead of `root`, as `NodeQuestionPost.post` posts a question: nothing switched off
    /// (`enabled`), with no socket (the Mac app's leads), or when the seal is refused. Whether the server took it.
    @discardableResult
    public static func post(_ reply: Reply, root: String, vault: LeadVault = .standard, socket: String = NodeQuestionPost.socket(),
                            enabled: Bool = true, limit: TimeInterval = NodeQuestionPost.limit) -> Bool {
        NodeQuestionPost.send(encoded(reply), kind: kind, field: "reply", root: root, vault: vault, socket: socket, enabled: enabled, limit: limit)
    }
}
