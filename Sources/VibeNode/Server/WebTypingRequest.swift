import Foundation
import VibeCore

/// `web.typing.on` and `web.typing.off` (the v2 design's "Typing from the page, phase 1"): the switch in this process's
/// memory (`PageTyping`), set from a terminal on this machine alone (both kinds are terminal-only: a page is refused
/// before it reaches here). Neither is recorded in the vault nor journaled, and nothing of it is written anywhere but one
/// line of the node's log, never read back. `off` reads no argument at all: it can only turn the switch off. On `queue`.
extension Requests {
    func webTyping(_ request: NodeWire.Request, reply: @escaping (NodeWire.Reply) -> Void) {
        let on = request.kind == "web.typing.on"
        guard let typing = pageTyping else {
            return reply(.init(re: request.id, error: .init(.refused, "this server has no web page to type from")))
        }
        // `on` takes no argument either: whatever it carries is refused, never read.
        if on, let args = request.args, !args.isEmpty {
            return reply(.init(re: request.id, error: .init(.badArgs, "web.typing.on takes no argument")))
        }
        typing.set(on)
        note("typing from the page turned \(on ? "on" : "off") from a terminal (in the node's memory only: off again at its next start)")
        // A lasting pairing keeps it on whatever this switch says (`web_pairing lasting`): said, with what ends it.
        let lasting = !on && typing.lastingKeepsOn
        reply(.init(re: request.id, typed: WireKinds.WebTypingOff.Result(on: on || lasting, say: on ? Self.typingOnSaid
            : lasting ? Self.typingLastingSaid : Self.typingOffSaid)))
    }

    /// What a terminal is told as it turns typing on.
    static let typingOnSaid = [
        "Typing from the page: on, until `vibeswitcher web --typing off` or the node's next start (a restart or an update turns it off).",
        "A page on this machine, paired with `vibeswitcher web` and confirmed here by its phrase, may type into the terminals it watches",
        "while web_acts is trust: its keys go in as yours. Each frame is checked as it is handed to the session; a key handed off just",
        "before an off may still land.",
    ]

    /// What a terminal is told as it turns typing off while a lasting pairing keeps it on.
    static let typingLastingSaid = [
        "Typing from the page: still on. web_pairing is lasting, and a browser here keeps its lasting key: its page types into the",
        "terminals it watches while web_acts is trust; other pages don't. `vibeswitcher set web_pairing off` or `vibeswitcher web",
        "--revoke` ends it.",
    ]

    /// What a terminal is told as it turns typing off.
    static let typingOffSaid = [
        "Typing from the page: off. No key from a page is handed to a session from here on (one handed off just before may still land).",
    ]
}
