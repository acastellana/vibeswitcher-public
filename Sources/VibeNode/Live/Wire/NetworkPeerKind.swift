import Foundation
import VibeCore

extension WireKinds {
    /// `network.peer` (the two-node design, "The pages"): the pinned peers' cards as this node holds them, and this node's
    /// own half of the pinning: its pin line, what it still needs, and the trust file's generation as it read it. A
    /// read of the user's own (`webRead`). Declared only while node links are on (`NodeLinkKinds.specs`).
    public enum NetworkPeer: WireKind {
        public static let kind = "network.peer"

        public struct Args: Codable, Sendable, Equatable {
            /// True (`vibeswitcher nodes reload`, and `nodes pin` after its helper): the trust file is read again
            /// before the answer, and the link dials or closes by it at once.
            public var reload: Bool?
            public init(reload: Bool? = nil) { self.reload = reload }
        }

        public struct Result: Codable, Sendable, Equatable {
            /// This node's pin line, `node <64 hex> <stable id> <name>`: what the other side's helper takes verbatim.
            /// Absent while this node has no key or its Tailscale identity can't be read.
            public var pin: String?
            /// The same fingerprint grouped for comparing, `compare: …`: never pasted.
            public var compare: String?
            /// What this node needs before it can link, one line with what to run; absent: nothing.
            public var needs: String?
            /// The trust file's generation as this node read it now; absent when there is no file or it gives no trust.
            public var generation: Int?
            /// Why the trust file gives no trust; absent when it was read (or names nobody yet).
            public var trust: String?
            /// The first pinned peer (a spoke's one); absent: none is pinned.
            public var peer: Peer?
            /// Every pinned peer's card, in the pins' order, `peer` the first; empty: none is pinned. Absent only from a
            /// server older than it.
            public var peers: [Peer]?

            public init(pin: String? = nil, compare: String? = nil, needs: String? = nil, generation: Int? = nil, trust: String? = nil, peer: Peer? = nil,
                        peers: [Peer]? = nil) {
                self.pin = pin
                self.compare = compare
                self.needs = needs
                self.generation = generation
                self.trust = trust
                self.peer = peer
                self.peers = peers
            }
        }

        /// A peer's card: its id and name from the pin, never from the link; every text masked by this node.
        public struct Peer: Codable, Sendable, Equatable {
            public var id: String
            public var name: String
            /// `https://<pinned name>:<port>/`: on the Mac only.
            public var open: String?
            public var reachable: Bool
            /// Linked since, or unreachable since: seconds since 1970.
            public var since: Int
            /// The words under the card: a refused summary, or what the endpoint needs.
            public var note: String?
            /// Its sessions, read-only; absent: unknown (the link is down).
            public var sessions: [Session]?
            /// Whether the peer left sessions out to fit.
            public var cut: Bool
            /// Its projects with their leads, read-only; absent: unknown (the link is down).
            public var projects: [Project]?
            /// Whether the peer left projects out to fit.
            public var projectsCut: Bool?
            /// Its open cards, read-only; absent: unknown.
            public var cards: [Card]?
            public var cardsCut: Bool?
            /// Its load; absent: unknown.
            public var load: Load?
            /// Its system, build and start; absent: unknown.
            public var node: Node?

            public init(id: String, name: String, open: String?, reachable: Bool, since: Int, note: String?, sessions: [Session]?, cut: Bool,
                        projects: [Project]? = nil, projectsCut: Bool? = nil, cards: [Card]? = nil, cardsCut: Bool? = nil, load: Load? = nil, node: Node? = nil) {
                self.id = id
                self.name = name
                self.open = open
                self.reachable = reachable
                self.since = since
                self.note = note
                self.sessions = sessions
                self.cut = cut
                self.projects = projects
                self.projectsCut = projectsCut
                self.cards = cards
                self.cardsCut = cardsCut
                self.load = load
                self.node = node
            }

            public init(_ card: PeerStore.Card) {
                let known = card.sessions != nil
                self.init(id: card.id, name: card.name, open: card.open, reachable: card.reachable, since: card.since, note: card.note,
                          sessions: card.sessions?.map(Session.init), cut: card.sessionsCut, projects: card.projects?.map(Project.init),
                          projectsCut: known ? card.projectsCut : nil, cards: card.cards?.map(Card.init), cardsCut: known ? card.cardsCut : nil,
                          load: card.load.map(Load.init), node: card.node.map(Node.init))
            }
        }

        /// A peer's project: a remote node's words (its name, its folder under that node's home), shown as text only.
        public struct Project: Codable, Sendable, Equatable {
            public var id: String
            public var name: String
            public var folder: String
            /// `running`, `held` or `none`.
            public var lead: String
            public var team: Int
            /// How many of its cards are open.
            public var cards: Int

            public init(_ project: NodeSummary.Project) {
                id = project.id
                name = project.name
                folder = project.folder
                lead = project.lead.rawValue
                team = project.team
                cards = project.cards
            }
        }

        /// A peer's open card: its project's id, its title and its column, shown as text only.
        public struct Card: Codable, Sendable, Equatable {
            public var project: String
            public var title: String
            public var column: String

            public init(_ card: NodeSummary.Card) {
                project = card.project
                title = card.title
                column = card.column
            }
        }

        /// A peer's load: the 1- and 5-minute averages in hundredths, its cores, memory used in percent, sessions running.
        public struct Load: Codable, Sendable, Equatable {
            public var load1: Int
            public var load5: Int
            public var cores: Int
            public var memory: Int
            public var running: Int

            public init(_ load: NodeSummary.Load) {
                load1 = load.load1
                load5 = load.load5
                cores = load.cores
                memory = load.memory
                running = load.running
            }
        }

        /// A peer's facts: `macos` or `linux` (absent: not known), its build's commit, when its server started.
        public struct Node: Codable, Sendable, Equatable {
            public var system: String?
            public var commit: String?
            public var started: Int

            public init(_ node: NodeSummary.Node) {
                system = node.system?.rawValue
                commit = node.commit
                started = node.started
            }
        }

        /// A peer's session: an agent's and a remote node's words, shown as text only.
        public struct Session: Codable, Sendable, Equatable {
            public var id: String
            public var project: String?
            public var title: String
            /// `working`, `waiting`, `idle` or `ended`.
            public var state: String
            public var question: String?
            /// Its last activity: seconds since 1970.
            public var activity: Int
            /// `lead`, `worker` or `plain`.
            public var kind: String

            public init(_ session: NodeSummary.Session) {
                id = session.id
                project = session.project
                title = session.title
                state = session.state.rawValue
                question = session.question
                activity = session.activity
                kind = session.kind.rawValue
            }
        }
    }
}

/// The link's kinds in the node's table (`KindSpec.all`), there only while node links are on: off, the table, the
/// kinds a page is told and every answer are today's (`NodeLinksGateTests.offIsByteIdentical`).
public enum NodeLinkKinds {
    /// The kinds, whatever the switch says.
    public static let names = [WireKinds.NetworkPeer.kind]

    public static func specs(on: Bool = NodeLinks.usersNode) -> [KindSpec] {
        guard on else { return [] }
        // The peers' cards and this node's pin line: the user's own (a device's name, a peer's session titles), so a
        // read of the terminal's or of a page whose token reads; never a session's process. Changes nothing.
        return [KindSpec(WireKinds.NetworkPeer.kind, sender: .webRead, effect: .read, servedBy: .requests, page: .bySender,
                         wire: .typed(WireKinds.NetworkPeer.self), voiced: .notRecorded(phrase: nil))]
    }
}
