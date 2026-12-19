import Foundation
import VibeCore

extension Requests {
    /// `reply.post` (`NodeReplyPost`, 2026-12-05): the lead's answer to the user, taken as a question's post is
    /// (`questionPost`): the seal names this project's lead, the poster runs under no branch code runner and in a live
    /// session (`poster`), the host's `.lead` seal over the post's digest verifies and that session is the one the vault
    /// binds to the project's lead role (`sealRefusal`). Then the engine keeps it (`LeadEngine.replyPosted`) and the page
    /// shows it under the user's message. A field that can't be read, or words past `NodeReplyPost.bytesAtMost`, refuse it.
    func replyPost(_ request: NodeWire.Request, from facts: PeerFacts, reply: @escaping (NodeWire.Reply) -> Void) {
        let note = self.note
        let refuse: @Sendable (NodeWire.Code, String) -> Void = { code, why in
            note("refused \(request.kind) from pid \(facts.pid): \(why)")
            reply(.init(re: request.id, error: .init(code, why)))
        }
        guard let engine else { return refuse(.refused, "this server keeps no leads") }
        guard let args = request.args, let root = args["root"]?.string, root.hasPrefix("/"), let text = args["reply"]?.string,
              let posted = try? JSONDecoder().decode(NodeReplyPost.Reply.self, from: Data(text.utf8)),
              let seal = args["seal"], let id = seal["id"]?.string, let at = seal["at"]?.string.flatMap(Double.init),
              let name = seal["name"]?.string, let sealed = seal["seal"]?.string else {
            return refuse(.badArgs, "reply.post needs root, reply (its JSON: id and text) and seal (id, at, name, seal)")
        }
        let words = posted.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, posted.text.utf8.count <= NodeReplyPost.bytesAtMost, !posted.id.isEmpty, posted.id.utf8.count <= 80 else {
            return refuse(.badArgs, "a reply is 1 to \(NodeReplyPost.bytesAtMost) bytes of words, its id 1 to 80")
        }
        let session: HostSession
        switch Self.poster(facts, name: name, root: root, linked: link.state == .connected, sessions: link.sessions) {
        case .failure(let refusal): return refuse(refusal.code, refusal.why)
        case .success(let found): session = found
        }
        var message = NodeQuestionPost.sealed(digest: NodeReplyPost.digest(root: root, reply: Data(text.utf8)), root: root, id: id, at: at)
        message.seal = sealed
        let vault = link.vault
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let valid = (try? vault.verify([message])) == [true]
            let bound = vault.current(.lead, root: root, task: nil)?.session?.lowercased() == session.id.uuidString.lowercased()
            guard let self else { return }
            self.queue.async {
                if let refusal = Self.sealRefusal(valid: valid, bound: bound, root: root) { return refuse(refusal.code, refusal.why) }
                let kept = engine.replyPosted(posted, root: root)
                reply(.init(re: request.id, result: .object(["reply": .string(kept.id)])))
            }
        }
    }
}
