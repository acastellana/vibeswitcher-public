import Foundation
import VibeCore

/// `vibeswitcher tell FOLDER TEXT` in the engine (2026-11-19): something the user tells a project's running lead that
/// isn't an answer to any card. It goes the way an answer's message goes (`tellAsUser`): its digest recorded in the vault
/// under the request's action as the user's message, then delivered from `.user` to the session the vault binds the
/// lead's role to, or held in order until that lead can take it (EN-D9, EN-D14). Refused when no lead runs for the root.
///
/// The reply says how it went (2026-12-03, the v2 node: four tells said "on its way" while each waited for hours behind
/// a dialog on the lead's screen, and nothing said so): it waits, at most `tellBound`, for the delivery's first word.
/// The lead between turns: typed in as its next prompt. At work: in its inbox, its hook hands it over at its next step.
/// Neither within the bound: not delivered yet, and why (what was last in the way, the question on its screen with the
/// command that answers it); it keeps waiting and goes in once the lead can take it.
extension LeadEngine {
    /// What the lead reads: the user's words, said to be the user's and not an answer, and how its answer reaches them
    /// (`reply_user`: the node keeps it and the project's page shows it under their message).
    public static func toldText(_ text: String) -> String {
        "A message from the user (not an answer to any question of yours): \(text)\n\n"
            + "(Answer them with reply_user: they read it on the project's page, under their message.)"
    }

    /// Tells `root`'s running lead `text` as the user's, under the request's `action`. `then` hears on `queue` the
    /// project, the lead's session and how the delivery went (`delivery`), or why not: a lead runs for `root` when the
    /// session host lists a live session labelled as its lead started there (`LeadStore.update`, as each refresh reads
    /// it). From any thread.
    public func tellLead(_ text: String, root: String, action: String?, then: @escaping (Result<WireKinds.Tell.Result, CardFailure>) -> Void) {
        queue.async { [self] in
            guard link.state == .connected else {
                return then(.failure(.refused("the server's link to its host isn't welcomed yet, so whether a lead runs can't be told: try again")))
            }
            leads.update(sessions: link.sessions, holders: holders)
            let project = NodeIds.project(root: root)
            guard let session = leads.leads[project]?.session else {
                return then(.failure(.refused("no lead runs in \(ConfigSeal.inert(root, limit: 400)): nothing was sent "
                                              + "(`vibeswitcher lead \(ShellWord.quote(root))` starts one)")))
            }
            let told = NodeIds.session(host: session)
            let id = UUID()
            tellWaits[root, default: []].append(TellWait(id: id, action: action) { [weak self] delivery in
                self?.note("lead: the user's message for \(LeadMail.project(of: root)) (action \(action ?? "none")): \(delivery)")
                var result = WireKinds.Tell.Result(project: project, session: told)
                result.delivery = delivery
                then(.success(result))
            })
            queue.asyncAfter(deadline: .now() + tellBound) { [weak self] in self?.tellBoundReached(root: root, id: id) }
            tellAsUser(Self.toldText(text), root: root, action: action, about: .tell, words: text)
        }
    }

    /// The bound passed with no word of `root`'s tell `id`: its reply says it isn't delivered yet, and what was last in
    /// the way. On `queue`. (Not private: a test ends the bound itself once what's in the way is noted.)
    func tellBoundReached(root: String, id: UUID) {
        guard let wait = tellWaits[root]?.first(where: { $0.id == id }) else { return }
        let why = wait.why ?? "nothing has taken it yet"
        finishTell(root: root, id: id, "not delivered within \(Int(tellBound.rounded())) s: \(why). It waits, and goes in as the lead's "
                   + "next prompt once it can take it (`vibeswitcher status --long` shows it; `tell.retract` takes it back)")
    }

    /// The tells waiting on `root` that the delivery has its first word for: each typed as part of `taken` (the message
    /// ids typed in), or, with `taken` nil, every one. On `queue`.
    func tellWent(root: String, taken ids: Set<String>?, _ delivery: String) {
        for wait in tellWaits[root] ?? [] {
            // A tell sent under no action can't be told apart: any prompt typed for the lead is its word.
            let message = wait.action.flatMap { userDeliveries[$0]?.message }
            guard let ids, wait.action != nil else {
                // Only one posted to the lead's inbox: one still being recorded, or held here, isn't there yet.
                if wait.action == nil || message.map({ postedUser[$0] != nil }) == true { finishTell(root: root, id: wait.id, delivery) }
                continue
            }
            if let message, ids.contains(message) { finishTell(root: root, id: wait.id, delivery) }
        }
    }

    /// What's in the way of `root`'s waiting tells now (said when the bound passes, unless a word comes first). On `queue`.
    func tellBlocked(root: String, _ why: String) {
        guard tellWaits[root] != nil else { return }
        tellWaits[root] = tellWaits[root]?.map { var wait = $0; wait.why = why; return wait }
    }

    private func finishTell(root: String, id: UUID, _ delivery: String) {
        guard let index = tellWaits[root]?.firstIndex(where: { $0.id == id }), let wait = tellWaits[root]?.remove(at: index) else { return }
        if tellWaits[root]?.isEmpty == true { tellWaits[root] = nil }
        wait.then(delivery)
    }

    /// Why nothing was typed when `screen` shows a question in place of the box: the question, and the command that
    /// answers it; nil when none reads there.
    static func questionInTheWay(_ screen: LeadDelivery.Screen?, session: UUID) -> String? {
        guard let text = screen?.text, let menu = SessionPrompt.menu(on: text) else { return nil }
        // Its title: a known popup's, else the question's first line that isn't the conversation above it (the reader
        // may take the lead's last reply in with it).
        let lines = menu.question.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let title = ClaudePopup.on(text)?.rawValue ?? lines.first { !$0.isEmpty && !$0.hasPrefix("⏺") } ?? menu.question
        let options = menu.options.enumerated().map { "\($0.offset + 1) \(ConfigSeal.inert($0.element, limit: 60))" }.joined(separator: ", ")
        return "a question is open on its screen, “\(ConfigSeal.inert(title, limit: 200))” (\(options)): "
            + "`vibeswitcher reply \(ShellWord.quote(NodeIds.session(host: session))) N` answers it"
    }
}

/// A tell whose reply waits for its delivery's first word (`LeadEngine.tellLead`).
struct TellWait {
    let id: UUID
    let action: String?
    /// What was last in the way.
    var why: String?
    let then: (String) -> Void

    init(id: UUID, action: String?, then: @escaping (String) -> Void) {
        self.id = id
        self.action = action
        self.then = then
    }
}
