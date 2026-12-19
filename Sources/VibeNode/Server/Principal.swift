import Foundation
import VibeCore

/// What the peer of a connection is, resolved once when it connects (the architecture review's row 1), and the one
/// decision of where each of its requests goes (`route`), made from the kinds' table (`KindSpec`): the Unix socket's
/// server (`NodeServer`), its requests (`Requests.handle`), a page's screen (`WebRequestScreen`, `WebAccess.refusal`) and
/// the hub's hand-off of a page's requests (`NodeLive`) ask it, instead of each judging a kind's voice its own way.
///
/// A process's user's voice isn't resolved here: the rule judges the sender as it is when it asks (its ancestry, its
/// terminal, read again; Touch ID for a state change on the Mac), so `route` says only that a kind needs it
/// (`usersVoice`), and `Requests` judges it then.
public enum Principal: Sendable, Equatable {
    /// A process on the node's Unix socket, as read at its accept: its `anyone` reads are taken as that process (every
    /// read's sender is checked against it, `NodeServer`).
    case process(PeerFacts)
    /// A web page, with its token's rights; `terminals`: this server opens a page's terminals (LW-D12).
    case page(LiveRights, terminals: Bool)
    /// One of the user's devices reading over `tailscale serve` (`ServeGate`, the seamless design's I1): deny by default,
    /// its reads on `readerKinds` alone, each pushed event through its projection (`ServeProjection`). Not a page's
    /// read-and-draft: no draft, no seen marks, no model calls, no opaque content, nothing that changes access.
    case serveReader

    /// The kinds a serve reader may send (the seamless design's allowlist, from `KindSpec` at `8c393895`): the page's read
    /// view (sessions, cards, questions, boards, transcripts) and the subscriptions to its streams; and the pinned peer's
    /// card, `network.peer` (the two-node design's T2b, Q4 (a)), a read that is in the table only while node links are
    /// on (`NodeLinkKinds`): off, it is unknown to a reader as to anyone. Every other kind, `seen` and `brief` included,
    /// is refused before dispatch; a terminal's is unknown.
    public static let readerKinds: Set<String> = ["status", "questions", "board", "board.task", "stats", "session.usage", "chat.page",
                                                  "subscribe", "unsubscribe", WireKinds.NetworkPeer.kind]

    /// The reads that are the node's own page's alone among pages (the loopback page: `WebRequestScreen.loopback`):
    /// what says who reads this node from elsewhere (`readers.state`). Another screen's page (the tailnet's) is refused
    /// them before dispatch and its hello doesn't list them; a serve reader's allowlist never holds them.
    public static let loopbackKinds: Set<String> = ["readers.state"]
    /// What a page that isn't the node's own is told for one of them.
    public static func loopbackRefusal(_ kind: String) -> String {
        "\(ConfigSeal.inert(kind, limit: 80)) is read on the node's own page only (on this computer)"
    }

    /// Where a request of a kind goes, or why it goes nowhere.
    public enum Route: Sendable, Equatable {
        /// A kind this server doesn't take from this peer: answered as an unknown kind.
        case unknown
        /// Refused, with its code and why.
        case refused(NodeWire.Code, String)
        /// The live hub's.
        case hub
        /// A page's terminal (the hub's relay).
        case terminal
        /// A read anyone may ask: `Requests.act`, no voice.
        case read
        /// The user's voice, judged when it is asked (`Voice.judge`, or the Mac's dialog), then `Requests.voiced`.
        case usersVoice
        /// The lead's tool server's post, its host's seal checked (`questionPost`).
        case toolPost
        /// A page's draft (`Requests.draft`).
        case draft
        /// A page's read of a private record (`Requests.webRead`).
        case privateRead
        /// A user's kind from an acting page (`LiveRights.act`): `PageVoice` confirms it, then `Requests.voiced`, recorded
        /// as the user's, marked as the page's.
        case pageVoice
        /// A confirmed pairing's passkey request (`act.challenge`, `passkey.ask`, `passkey.registered`): `Requests.pagePaired`.
        case pagePaired
    }

    /// Where `kind` from this peer goes.
    public func route(_ kind: String) -> Route {
        let shown = ConfigSeal.inert(kind, limit: 80)
        guard let spec = KindSpec.spec(kind) else { return .unknown }
        switch self {
        case .process:
            switch spec.sender {
            case .anyone: return spec.servedBy == .hub ? .hub : .read
            // A private record's read on the socket is the user's alone, as a user's-voice read (no typed word).
            case .user, .webRead: return .usersVoice
            case .leadToolServer: return .toolPost
            case .webDraft:
                return .refused(.voice, "a draft comes from a web page; in a terminal, `vibeswitcher answer CARD TEXT` answers and `vibeswitcher send SESSION TEXT` sends")
            // A page's alone: the socket doesn't take it.
            case .webTerminal, .webPaired: return .unknown
            }
        case .page(let rights, let terminals):
            let noRead = Route.refused(.voice, "this page's token doesn't read")
            // An agent's vs-ask files through its tool server, stamped by the host: a page files nothing.
            if kind == "plugin.file" { return .refused(.voice, "a page files nothing") }
            // An errand is filed, asked after and cancelled by its stamped asker alone: a page does none of them (an
            // `.anyone` kind would route as a page's read without this line).
            if ["errand.file", "errand.status", "errand.cancel"].contains(kind) { return .refused(.voice, "a page files, asks after and cancels no errand") }
            // A show is filed by its stamped session alone (the errands design's slice 1a): an `.anyone` kind, routed as a
            // page's read without this line.
            if kind == "show.file" { return .refused(.voice, "a page files no show") }
            // The Mac window's own socket's: its descriptions are read and its signatures given there, never through a page
            // (an `.anyone` kind, routed as a page's read without this line).
            if kind == "approval.pending" || kind == "approval.give" { return .refused(.voice, "the Mac window's alone, over its own socket: a page neither reads nor answers an approval") }
            // A show is dismissed by a page that reads shows too (round seven's finding 4): a token that only drafts sees
            // no show, and its dismissal's reply (the stream's sequence, whether one was held) would tell it of the
            // tray's activity without the right to read it.
            if kind == "show.dismiss", !rights.contains(.read) { return noRead }
            switch spec.sender {
            case .anyone: return !rights.contains(.read) ? noRead : spec.servedBy == .hub ? .hub : .read
            case .webRead: return rights.contains(.read) ? .privateRead : noRead
            case .webDraft: return rights.contains(.draft) ? .draft : .refused(.voice, "this page's token doesn't draft")
            case .user:
                guard rights.contains(.act) else {
                    return .refused(.voice, "\(shown) is the user's voice: a web page is never that; run it with `vibeswitcher` in a terminal")
                }
                switch spec.page {
                case .acts: return .pageVoice
                case .terminalOnly(let why): return .refused(.voice, "\(shown) is the terminal's alone: \(why); run it with `vibeswitcher` in a terminal")
                case .bySender: return .refused(.voice, "\(shown) is the user's voice")
                }
            case .leadToolServer: return .refused(.voice, "\(shown) is the lead's tool server's alone")
            case .webPaired:
                return rights.contains(.watch) ? .pagePaired : .refused(.voice, "\(shown) needs this page's pairing confirmed in a terminal")
            case .webTerminal:
                guard terminals else { return .unknown }
                // Watching needs a pairing the user confirmed in a terminal (the acting review's fix C).
                return rights.contains(.watch) ? .terminal : .refused(.voice, "watching a terminal needs this page's pairing confirmed in a terminal (`vibeswitcher web`)")
            }
        case .serveReader:
            return Self.readerRoute(kind, spec: spec, shown: shown)
        }
    }

    /// A serve reader's route: on the allowlist, the same as a reading page's; a terminal's kind unknown; anything else
    /// refused before dispatch.
    static func readerRoute(_ kind: String, spec: KindSpec, shown: String) -> Route {
        guard readerKinds.contains(kind) else {
            if spec.sender == .webTerminal { return .unknown }
            return .refused(.voice, "\(shown) isn't one of the reads a device over Tailscale may ask: it reads only")
        }
        return spec.servedBy == .hub ? .hub : .read
    }

    /// Whether it is an acting page (`LiveRights.act`).
    public var acts: Bool { if case .page(let rights, _) = self { return rights.contains(.act) } else { return false } }

    /// A page's refusal of `request`, or nil when it goes on (`WebAccess.refusal`).
    public func refusal(_ request: NodeWire.Request) -> NodeWire.Reply? {
        switch route(request.kind) {
        case .unknown:
            return .init(re: request.id, error: .init(.unknownKind, "this server doesn't take \(ConfigSeal.inert(request.kind, limit: 80))"))
        case .refused(let code, let why): return .init(re: request.id, error: .init(code, why))
        case .hub, .terminal, .read, .usersVoice, .toolPost, .draft, .privateRead, .pageVoice, .pagePaired: return nil
        }
    }

    /// The kinds this peer may send, in the table's order: a page's `hello.kinds`.
    public var kinds: [String] {
        KindSpec.all.map(\.name).filter { refusal(NodeWire.Request(id: "", kind: $0)) == nil }
    }
}
