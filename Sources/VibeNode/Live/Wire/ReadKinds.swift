import Foundation

// The read kinds the command line uses most, typed (`WireKind`, WireKinds.swift): each one's arguments and result, the
// result's fields in the order nothing (the encoder sorts them), each optional so an older server's reply decodes.
// `@WireNull`: a key the server writes as `null` when it has nothing; a plain optional: one it leaves out.

extension WireKinds {
    /// `status`: the node, its server and host, the sessions, leads and cards, what was accepted, the notices, and what a
    /// switch waits on (`Requests.statusResult`).
    public enum Status: WireKind {
        public static let kind = "status"
        public typealias Args = WireNoArgs

        public struct Result: Codable, Sendable {
            public var node: String?
            public var epoch: String?
            public var root: String?
            public var server: Server?
            public var host: Host?
            public var rule: Rule?
            /// The live wire's entities: each session's value (`Session.liveValue`), each lead's (`Requests.leadValue`).
            public var sessions: [NodeWire.Value]?
            public var leads: [NodeWire.Value]?
            public var cards: CardCounts?
            /// The feature plugins that are on (absent from a server before them).
            public var plugins: NodeWire.Value?
            /// The accepted requests, as the journal's entries carry them.
            public var accepted: [NodeWire.Value]?
            public var notices: [String]?
            public var reminders: [NodeWire.Value]?
            @WireNull public var restart: NodeWire.Value?
            public var reopen: NodeWire.Value?
            /// The restart's offer to reopen the user's sessions (`LeadEngine.reopenOffer`), null while none; and each
            /// project due a prompt audit (`PromptAuditWatch.value`). Both absent from a node before them (2026-11-26).
            /// `@WireNull`, as `restart` is: the server writes null while there is none, and a client that reads a
            /// status and writes it again keeps the key (the captured reply, byte for byte).
            @WireNull public var reopenOffer: NodeWire.Value?
            public var promptAudits: NodeWire.Value?
            public var ended: NodeWire.Value?
            public var ending: NodeWire.Value?
            @WireNull public var builds: Builds?
            public var web: NodeWire.Value?
            @WireNull public var usage: NodeWire.Value?
            @WireNull public var boost: NodeWire.Value?
            /// Keep-awake (`NodeKeepAwake.State.value`): the setting, whether an assertion is held and for which
            /// projects, and why. The user's node's alone; absent from a node before it (2026-12-01).
            public var keepAwake: NodeWire.Value?
            public var switchBlockers: [String]?
            public var switchParks: [String]?
            /// The pending switch (`PendingSwitches.Shown`: its state, commit, line, window and what it waits on), absent
            /// while there is none to show (2026-12-05).
            public var pendingSwitch: NodeWire.Value?
            /// The user's node's alone, each when it has one.
            public var webTailnet: NodeWire.Value?
            public var update: NodeWire.Value?
            public var health: NodeWire.Value?
            /// The machine the node runs on, as the page names it (`NodeMachine`, 2026-11-29); absent from a node before it.
            public var machine: Machine?
            public var room: NodeWire.Value?
            /// What the node has to work with (`NodeTools`, the Network page, 2026-11-29); absent from a node before it.
            public var tools: Tools?
            /// Whether this node's leads start Codex workers, and why not (`LeadEngine.codexWorkers`, 2026-12-03); absent
            /// from a node before it.
            public var codexWorkers: CodexWorkers?
            /// The one next thing the user should do (`NextStep.now` over the server's facts; `NextStep.Step`'s value):
            /// `status`'s first line and the page's banner. Absent from a node before it (2026-12-03).
            public var next: NodeWire.Value?
            /// What waits on the user, as the page needs it (`UserWaits`, 2026-12-05): the node's threshold, in minutes, past
            /// which a wait is late (`wait_alert_minutes`). Absent from a node before it.
            public var waits: NodeWire.Value?

            public init() {}
        }

        /// Whether a lead this node starts can start Codex workers: the launcher's own switch
        /// (`LeadLaunch.codexWorkersUsable`) on the environment the node's engine gives its lead (`LeadEngine.leadEnvironment`),
        /// and when it can't, the reason start_worker gives (`LeadLaunch.codexUnusable`). `settings` carries it too.
        public struct CodexWorkers: Codable, Sendable, Equatable {
            public var on: Bool
            /// Left out while `on`.
            public var why: String?
            public init(on: Bool, why: String?) {
                self.on = on
                self.why = why
            }
        }

        /// The agents a node starts (each found or not, Claude Code's version when its install names it) and whether
        /// git is there (`NodeTools`). Nothing is run to know it.
        public struct Tools: Codable, Sendable, Equatable {
            public var agents: [Agent]
            public var git: Bool
            public init(agents: [Agent], git: Bool) {
                self.agents = agents
                self.git = git
            }

            public struct Agent: Codable, Sendable, Equatable {
                /// `claude` or `codex`.
                public var agent: String
                public var found: Bool
                /// Left out when not known.
                public var version: String?
                public init(agent: String, found: Bool, version: String?) {
                    self.agent = agent
                    self.found = found
                    self.version = version
                }
            }
        }

        /// The machine's name (its host name, inert and cut) and its system, `linux` or `macos` (`NodeMachine`).
        public struct Machine: Codable, Sendable, Equatable {
            public var name: String
            public var system: String
            public init(name: String, system: String) {
                self.name = name
                self.system = system
            }
        }

        public struct Server: Codable, Sendable, Equatable {
            public var pid: Int?
            public var startedAt: String?
            public var commit: String?
            public init(pid: Int?, startedAt: String?, commit: String?) {
                self.pid = pid
                self.startedAt = startedAt
                self.commit = commit
            }
        }

        public struct Host: Codable, Sendable, Equatable {
            @WireNull public var startedAt: String?
            @WireNull public var pid: Int?
            public var state: String?
            public var liveSessions: Int?
            @WireNull public var notes: Notes?
            /// This server's vault calls failing with none answered since (`VaultCallWatch.unanswered`): how many, how
            /// long, why. Absent while the last one was answered, and from a server before 2026-12-06.
            public var vaultUnanswered: String?
            public init(startedAt: String?, pid: Int?, state: String?, liveSessions: Int?, notes: Notes?, vaultUnanswered: String? = nil) {
                self.startedAt = startedAt
                self.pid = pid
                self.state = state
                self.liveSessions = liveSessions
                self.notes = notes
                self.vaultUnanswered = vaultUnanswered
            }
        }

        /// The host's notes as last asked (`HostNotes`), and when.
        public struct Notes: Codable, Sendable, Equatable {
            public var startedAt: String?
            public var serverRestarts: Int?
            public var replacedPaths: [String]?
            public var refusedAppConnections: Int?
            @WireNull public var lockHeldElsewhere: String?
            @WireNull public var build: String?
            public var at: String?
            public init(startedAt: String?, serverRestarts: Int?, replacedPaths: [String]?, refusedAppConnections: Int?, lockHeldElsewhere: String?,
                        build: String?, at: String?) {
                self.startedAt = startedAt
                self.serverRestarts = serverRestarts
                self.replacedPaths = replacedPaths
                self.refusedAppConnections = refusedAppConnections
                self.lockHeldElsewhere = lockHeldElsewhere
                self.build = build
                self.at = at
            }
        }

        public struct Rule: Codable, Sendable, Equatable {
            public var mode: String?
            public var says: String?
            public var scopes: [String]?
            public init(mode: String?, says: String?, scopes: [String]?) {
                self.mode = mode
                self.says = says
                self.scopes = scopes
            }
        }

        /// The open cards, counted by kind.
        public struct CardCounts: Codable, Sendable, Equatable {
            public var questions: Int?
            public var approvals: Int?
            public var config: Int?
            public var base: Int?
            /// The held config and base moves `vibeswitcher approve` sets aside, each with the one command that settles it
            /// (`CardStore.Card.settle`): `status` names each so.
            public var own: [Own]?
            public struct Own: Codable, Sendable, Equatable {
                public var folder: String
                /// `config` or `base`.
                public var kind: String
                public var settle: String
                public init(folder: String, kind: String, settle: String) {
                    self.folder = folder
                    self.kind = kind
                    self.settle = settle
                }
            }
            public init(questions: Int?, approvals: Int?, config: Int?, base: Int?, own: [Own]? = nil) {
                self.questions = questions
                self.approvals = approvals
                self.config = config
                self.base = base
                self.own = own
            }
        }

        /// The install root's builds and the rollback's target (`SwitchRequest.buildsValue`).
        public struct Builds: Codable, Sendable, Equatable {
            public var installRoot: String?
            public var installed: [String]?
            @WireNull public var rollback: Rollback?
            /// The build the host runs, as a checked Mac node's server verified it (the Mac spec's "S2"); absent where
            /// the host's notes say it (Linux).
            public var running: String?
            public init(installRoot: String?, installed: [String]?, rollback: Rollback?, running: String? = nil) {
                self.installRoot = installRoot
                self.installed = installed
                self.rollback = rollback
                self.running = running
            }
        }

        public struct Rollback: Codable, Sendable, Equatable {
            public var commit: String?
            public var line: String?
            public init(commit: String?, line: String?) {
                self.commit = commit
                self.line = line
            }
        }
    }

    /// `questions [FOLDER] [--all | --wait]`, or one card by `card`: the cards (each `CardStore.Card.value`, an entity),
    /// how many closed ones were left out, and with `wait` whether it waited with none.
    public enum Questions: WireKind {
        public static let kind = "questions"

        /// With `card` (its whole id) and `part` (from 0), and after the first part the `version` it gave: that part of the
        /// card as `card` alone gives it whole (the no-terminal inventory's C7, 2026-11-26): a card too large for a
        /// snapshot's part read in parts.
        public struct Args: Codable, Sendable, Equatable {
            public var card: String?
            public var folder: String?
            public var all: Bool?
            public var wait: Bool?
            public var limit: Int?
            public var seconds: Int?
            public var part: Int?
            public var version: String?
            public init(card: String? = nil, folder: String? = nil, all: Bool? = nil, wait: Bool? = nil, limit: Int? = nil, seconds: Int? = nil,
                        part: Int? = nil, version: String? = nil) {
                self.card = card
                self.folder = folder
                self.all = all
                self.wait = wait
                self.limit = limit
                self.seconds = seconds
                self.part = part
                self.version = version
            }
        }

        /// One part of a card's bytes (`CardStore.Card.value` as the wire writes it, the bytes `cards`' entry for it
        /// takes): `card` its whole id, `version` the SHA-256 (lower-case hex) of all of its bytes, which every part
        /// carries; `part` of `parts`, `bytes` the whole's length, `data` this part's bytes in base64 (at most
        /// `Requests.cardPartBytes` of them).
        public struct CardPart: Codable, Sendable, Equatable {
            public var card: String?
            public var version: String?
            public var part: Int?
            public var parts: Int?
            public var bytes: Int?
            public var data: String?
            public init(card: String, version: String, part: Int, parts: Int, bytes: Int, data: String) {
                self.card = card
                self.version = version
                self.part = part
                self.parts = parts
                self.bytes = bytes
                self.data = data
            }
        }

        public struct Result: Codable, Sendable {
            public var cards: [NodeWire.Value]?
            public var more: Int?
            public var waited: Bool?
            public var part: CardPart?
            public init(cards: [NodeWire.Value], more: Int, waited: Bool? = nil) {
                self.cards = cards
                self.more = more
                self.waited = waited
            }
            public init(part: CardPart) { self.part = part }
        }
    }

    /// `board [FOLDER]`: the boards (each `BoardValue`, an entity).
    public enum Board: WireKind {
        public static let kind = "board"

        public struct Args: Codable, Sendable, Equatable {
            public var folder: String?
            public init(folder: String? = nil) { self.folder = folder }
        }

        public struct Result: Codable, Sendable {
            public var boards: [NodeWire.Value]?
            public init(boards: [NodeWire.Value]) { self.boards = boards }
        }
    }

    /// `config held FOLDER [--diff NAME] [--long]`: the held config's card (an entity) and, with `diff`, what changed in
    /// that thing (its lines) or why there's nothing to show (a sentence). `long`: every held thing's difference (with
    /// `diff`, that one's), every changed line whole, what can't be shown named, unmasked only for the user's terminal
    /// (`ConfigHoldStore.longLines`), in `whole`: part `part` of `parts` (`ConfigHoldStore.page`), each asked in turn.
    public enum ConfigHeld: WireKind {
        public static let kind = "config.held"

        public struct Args: Codable, Sendable, Equatable {
            public var folder: String?
            public var diff: String?
            public var long: Bool?
            public var part: Int?
            /// A card of that one held thing alone (`ConfigHoldStore.Shown.only`).
            public var only: String?
            public init(folder: String? = nil, diff: String? = nil, long: Bool? = nil, part: Int? = nil, only: String? = nil) {
                self.folder = folder
                self.diff = diff
                self.long = long
                self.part = part
                self.only = only
            }
        }

        public struct Result: Codable, Sendable {
            public var card: NodeWire.Value?
            public var difference: NodeWire.Value?
            /// With `diff`, beside its lines: what they show of the thing (`ConfigHoldStore.Read.value`: `shown`, whole,
            /// partial or none, and `linesShown` of `linesChanged`), computed from the same reading.
            public var shown: NodeWire.Value?
            /// With `long`: this part's lines of the whole differences, and which part of how many.
            public var whole: NodeWire.Value?
            public var part: Int?
            public var parts: Int?
            /// `card`: closed ("nothing to accept"), never kept, when nothing is held and nothing waits to be recorded.
            public init(card: NodeWire.Value?, difference: NodeWire.Value? = nil, whole: NodeWire.Value? = nil, part: Int? = nil, parts: Int? = nil) {
                self.card = card
                self.difference = difference
                self.whole = whole
                self.part = part
                self.parts = parts
            }
        }
    }

    /// `settings [FOLDER]`: the node's settings, a project's with a folder, what a node leaves out, the account's usage.
    public enum Settings: WireKind {
        public static let kind = "settings"

        public struct Args: Codable, Sendable, Equatable {
            public var folder: String?
            public init(folder: String? = nil) { self.folder = folder }
        }

        public struct Result: Codable, Sendable {
            public var node: Node?
            @WireNull public var project: Project?
            public var leftOut: [LeftOut]?
            public var usage: NodeWire.Value?
            /// Whether this node's leads start Codex workers (`WireKinds.Status.CodexWorkers`); absent from a node before it.
            public var codexWorkers: Status.CodexWorkers?
            public init(node: Node, project: Project?, leftOut: [LeftOut], usage: NodeWire.Value) {
                self.node = node
                self.project = project
                self.leftOut = leftOut
                self.usage = usage
            }
        }

        public struct Node: Codable, Sendable, Equatable {
            public var root: String?
            public var settings: [Setting]?
            public init(root: String, settings: [Setting]) {
                self.root = root
                self.settings = settings
            }
        }

        public struct Project: Codable, Sendable, Equatable {
            public var project: String?
            public var root: String?
            public var settings: [Setting]?
            public init(project: String, root: String, settings: [Setting]) {
                self.project = project
                self.root = root
                self.settings = settings
            }
        }

        /// One setting as shown (`NodeSettings.Shown.typed`).
        public struct Setting: Codable, Sendable, Equatable {
            public var key: String?
            public var title: String?
            public var about: String?
            public var section: String?
            public var scope: String?
            public var form: String?
            public var home: String?
            public var choices: [String]?
            @WireNull public var limits: String?
            public var value: String?
            public var `default`: String?
            public var isDefault: Bool?
            public var `where`: String?
            public var guardRail: Bool?
            @WireNull public var note: String?
            /// Whether an acting page may set it (`NodeSettings.Page.word`: sets, lowersOnly, terminalOnly), and why not
            /// (2026-11-26, the no-terminal inventory's B10): the page offers Set by it, the node still refuses what the
            /// rule forbids. Both absent from a node before it (the page then offers no Set); `pageWhy` absent for `sets`.
            public var page: String?
            public var pageWhy: String?
            public init(key: String, title: String, about: String, section: String, scope: String, form: String, home: String, choices: [String],
                        limits: String?, value: String, default: String, isDefault: Bool, where: String, guardRail: Bool, note: String?,
                        page: String? = nil, pageWhy: String? = nil) {
                self.key = key
                self.title = title
                self.about = about
                self.section = section
                self.scope = scope
                self.form = form
                self.home = home
                self.choices = choices
                self.limits = limits
                self.value = value
                self.default = `default`
                self.isDefault = isDefault
                self.where = `where`
                self.guardRail = guardRail
                self.note = note
                self.page = page
                self.pageWhy = pageWhy
            }
        }

        public struct LeftOut: Codable, Sendable, Equatable {
            public var title: String?
            public var why: String?
            public init(title: String, why: String) {
                self.title = title
                self.why = why
            }
        }
    }

    /// `plugin list`: each plugin's entry (the registry's value, an entity of the plugins' own).
    public enum PluginList: WireKind {
        public static let kind = "plugin.list"
        public typealias Args = WireNoArgs

        public struct Result: Codable, Sendable {
            public var plugins: [NodeWire.Value]?
            public init(plugins: [NodeWire.Value]) { self.plugins = plugins }
        }
    }

    /// `approve.list [only]`: what one code would settle (`items`, with the batch's id and code when there are any), what
    /// needs the user's own decision (`own`, `decide`: open questions and plugin cards, `pushes`: leads' roots).
    /// `web.pairing` (the user's, from the terminal that ran `vibeswitcher web`): whether a page took its address, the
    /// phrase that page shows, and whether another tried the address after.
    public enum WebPairing: WireKind {
        public static let kind = "web.pairing"
        public struct Args: Codable, Sendable, Equatable {
            public var code: String?
            public init(code: String) { self.code = code }
        }
        public struct Result: Codable, Sendable, Equatable {
            /// `waiting`, `taken`, or `gone` (its page closed before the confirmation).
            public var state: String?
            public var phrase: String?
            public var contested: Bool?
            public init(state: String, phrase: String?, contested: Bool?) {
                self.state = state
                self.phrase = phrase
                self.contested = contested
            }
        }
    }

    /// `web.passkey` (the user's, from a terminal): with no `register`, a registration asked of the confirmed page on
    /// localhost that shows `phrase` (its id); with one, where it stands: `waiting`, `asked` (a tab asked for the offer),
    /// `received` (never the credential's id: the user types it off the page), `contested` or `gone`.
    /// `web.typing.off` (typing from the page, phase 1): the switch in the node's memory turned off, the voice alone; it
    /// takes no argument and can only turn off.
    public enum WebTypingOff: WireKind {
        public static let kind = "web.typing.off"
        public typealias Args = WireNoArgs
        public struct Result: Codable, Sendable, Equatable {
            /// The switch now.
            public var on: Bool
            /// What it means, said to the terminal.
            public var say: [String]
            public init(on: Bool, say: [String]) {
                self.on = on
                self.say = say
            }
        }
    }

    public enum WebPasskey: WireKind {
        public static let kind = "web.passkey"
        public struct Args: Codable, Sendable, Equatable {
            public var register: String?
            /// The page to register on, by the three words its pairing shows.
            public var phrase: String?
            public init(register: String? = nil, phrase: String? = nil) {
                self.register = register
                self.phrase = phrase
            }
        }
        public struct Result: Codable, Sendable, Equatable {
            public var register: String?
            public var pages: Int?
            /// `waiting`, `asked`, `received`, `contested` (another page or tab asked or answered, or it was answered twice:
            /// nothing kept), `gone`.
            public var state: String?
            public var id: String?
            public var why: String?
            public var phrase: String?
            public init(register: String, pages: Int? = nil, state: String, id: String? = nil, why: String? = nil, phrase: String? = nil) {
                self.register = register
                self.pages = pages
                self.state = state
                self.id = id
                self.why = why
                self.phrase = phrase
            }
        }
    }

    public enum ApproveList: WireKind {
        public static let kind = "approve.list"

        public struct Args: Codable, Sendable, Equatable {
            public var only: [String]?
            public init(only: [String]? = nil) { self.only = only }
        }

        public struct Result: Codable, Sendable {
            public var items: [Item]?
            public var decide: [NodeWire.Value]?
            public var pushes: [NodeWire.Value]?
            public var own: [Own]?
            public var batch: String?
            public var code: String?
            /// An acting page's list: how many items it left out (a page may not approve them) and what runs them.
            public var terminal: Terminal?
            public init(items: [Item], decide: [NodeWire.Value], pushes: [NodeWire.Value], own: [Own], batch: String? = nil, code: String? = nil) {
                self.items = items
                self.decide = decide
                self.pushes = pushes
                self.own = own
                self.batch = batch
                self.code = code
            }
        }

        public struct Terminal: Codable, Sendable, Equatable {
            public var count: Int?
            public var command: String?
            public init(count: Int, command: String) {
                self.count = count
                self.command = command
            }
        }

        public struct Item: Codable, Sendable {
            public var kind: String?
            public var subject: String?
            @WireNull public var card: NodeWire.Value?
            public var reasons: [String]?
            /// What an acting page names for it in `approve`'s `seen` (its card's `seen`, or the item's own digest).
            public var seen: String?
            public init(kind: String, subject: String, card: NodeWire.Value?, reasons: [String], seen: String? = nil) {
                self.kind = kind
                self.subject = subject
                self.card = card
                self.reasons = reasons
                self.seen = seen
            }
        }

        public struct Own: Codable, Sendable, Equatable {
            public var text: String?
            public var command: String?
            public init(text: String, command: String) {
                self.text = text
                self.command = command
            }
        }
    }
}
