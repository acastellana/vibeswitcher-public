import Foundation

/// What the node's server keeps in the host's vault (the engine plan's EN-D11, the security architecture document's S3
/// and T41): the user's actions it accepted, each recorded before it is acted on, and the `.user` seals the host made,
/// so a `.user` message can't be replayed into a lead's inbox for long. Linux only: the Mac's vault has no such record,
/// its host lists no `HostProtocol.Capability.vaultV2` and refuses `HostRequest.vaultV2`
/// (`Sources/VibeHost/V2/VaultV2Handler.swift`), and the two hooks in `LeadVault.Book`'s `.seal` and `.verify` do
/// nothing there.
///
/// The record is the vault's saved state's optional `v2` (so the vault's format stays and an older build reads it), a
/// handover carries it with the rest, and only the app (the server child on Linux) writes or reads it.
public enum LeadVaultV2 {
    /// One user's-voice request the server accepted: its action id (the command line's, sent again on a retry), its
    /// kind (`answer`, `hold`, …, or `message` for the `.user` message an answer sends the lead), what it named (a card,
    /// a project), the digest of what it carried (SHA-256 in hex: never the text), and when it was recorded.
    public struct UserAction: Codable, Equatable, Sendable {
        public var action: String
        public var kind: String
        public var subject: String?
        public var digest: String
        public var at: Double
        /// How the act went, written by the server once it finished (`finishUserAction`); nil: begun, and no outcome
        /// since (still being done, or the server ended in between). One optional field, so a record of a build before it
        /// reads here as begun, and a build before it reads this record as its own (JSON's unknown key is passed over):
        /// a handover from an older host and back loses the outcomes, nothing else.
        public var outcome: Outcome?
        /// Made from a page (acting from the page, the web UI design's step 2): which (its token's id, its origin); nil
        /// from a terminal. Optional, as `outcome` is: an older build passes over it.
        public var via: String?

        public init(action: String, kind: String, subject: String?, digest: String, at: Double = Date().timeIntervalSince1970,
                    outcome: Outcome? = nil, via: String? = nil) {
            self.action = action
            self.kind = kind
            self.subject = subject
            self.digest = digest
            self.at = at
            self.outcome = outcome
            self.via = via
        }

        /// A recorded action's end: done, with its answer when that fits (`outcomeBytes`); or failed, with why.
        public struct Outcome: Codable, Equatable, Sendable {
            public var done: Bool
            /// Done: the answer's result, one JSON line, when it fits `outcomeBytes` (nil: it didn't). Failed: why.
            public var note: String?
            /// Failed: the wire's error code.
            public var code: String?
            public var at: Double

            public init(done: Bool, note: String?, code: String? = nil, at: Double = Date().timeIntervalSince1970) {
                self.done = done
                self.note = note.flatMap { $0.utf8.count <= LeadVaultV2.outcomeBytes ? $0 : done ? nil : Self.cut($0) }
                self.code = code.map { String($0.prefix(32)) }
                self.at = at
            }

            /// `text` cut to `outcomeBytes` at a character's end.
            static func cut(_ text: String) -> String {
                var kept = ""
                for character in text {
                    guard kept.utf8.count + character.utf8.count <= LeadVaultV2.outcomeBytes else { break }
                    kept.append(character)
                }
                return kept
            }
        }
    }

    /// `HostRequest.vaultV2`'s requests, each the app's alone.
    public enum Request: Codable, Equatable, Sendable {
        /// Records an accepted request; answered `recorded(first:)`, false when that action of that kind was recorded
        /// already (a retry: it was done once).
        case recordUserAction(action: String, kind: String, subject: String?, digest: String)
        /// The actions recorded at or after `since`, oldest first.
        case userActions(since: Double)
        /// Whether an action `action` was recorded with `digest`.
        case holds(action: String, digest: String)
        /// The act of `action` of `kind`, recorded first, finished so: kept on its record unless one was kept already
        /// (the first outcome stands). Answered `ok`; refused when no such action is recorded. A host before this answers
        /// that it doesn't know the request: the record stays begun.
        case finishUserAction(action: String, kind: String, outcome: UserAction.Outcome)
        /// The record of `action` of `kind`, outcome and all: answered `actions`, empty when none (never recorded, or
        /// gone past `actionsKept`).
        case userAction(action: String, kind: String)
        /// Whether a held `.user` message may go as the user's after a server restart (the close-out review): an action
        /// `action` of kind `message` was recorded with `digest` for the project `subject`, and no message of it was
        /// posted since (`spendUserActions`). Answered `holds`.
        case vouches(action: String, digest: String, subject: String)
        /// The `.user` messages these actions made were posted to their lead: none vouches after a restart from now on.
        case spendUserActions([String])
        /// The `.user` seals with these message ids verify false from now on (the server saw the lead take them).
        case retireUserSeals([String])
        /// The `.user` messages with these ids still wait in their lead's inbox, untaken (the server reads it at each
        /// look, and names only lines that are still what it posted): each seal's life starts again, if it is live, not
        /// retired, no check has passed it yet (`Book.checked`), and it was first made less than `renewedLifeCap` ago
        /// (`Book.first`). A message that waits while its lead's tool call runs long stays the user's when taken.
        case renewUserSeals([String])
        /// The `.user` seals live and not retired (checked ones too: the lead may have taken them), each with what the host
        /// kept of the message when it sealed it (`PostedSeal`): a server that restarted takes back from these the messages
        /// it posted, so it renews those still waiting as sealed and retires those taken (docs/process/v2-seal-restart.md).
        /// Answered `postedUserSeals`; a host before this refuses it (the server then has none back, as before).
        case postedUserSeals
        /// Which feature plugins the user turned on or off (`vibeswitcher plugin on|off NAME`, the user's voice, recorded
        /// first as its own action), by id: answered `plugins`. A plugin with nothing here is as its plugin says by default.
        case plugins
        /// The user turned `id` on or off: kept here, where no session's write reaches (the plugins definition's rule 5).
        case setPlugin(id: String, on: Bool)
        /// The plugin requests settled (answered, withdrawn, expired, gone), by `<plugin>:<id>`: answered `settled`. A
        /// request still on disk is never drawn again once settled, across the server's restarts.
        case settledRequests
        /// These plugin requests are settled now (kept `settledKept` at most).
        case settleRequests([String])
        /// When this record began (its first request since the host's vault began: a host restart starts it over).
        /// Answered `since`.
        case recordSince
        /// The external plugins the user added (`vibeswitcher plugin add FOLDER`), by id: each one's record (its folder's
        /// resolved path and the SHA-256 of its manifest and program, as JSON). Answered `external`.
        case externalPlugins
        /// The user added (a record) or removed (nil) the external plugin `id`.
        case setExternalPlugin(id: String, record: String?)
        /// A step under a pending switch's approval (`Pending`: its install's record, its handover's use, the seal after
        /// it), judged here, under the vault's lock, against the vault's own record of the approval: `args` the approval's
        /// arguments exactly as its request carried them (their digest is the record's), `step` a `Pending.Step`. A use
        /// is recorded (`Pending.usedKind`) in the same act, so no cancel or replacement lands between the check and it
        /// (the re-review of round 3's N1). Answered `recorded(first: true)` for a use, `ok` for the other steps; else
        /// refused with why. A host before this refuses it: nothing goes under the approval.
        case pendingStep(approval: String, args: String, step: String)
        /// An approval's end (`Pending.endedKind`, `subject` how it ended): recorded unless one was (`recorded(first:
        /// false)`), refused once its handover's use is recorded and the end isn't one a use may have
        /// (`Pending.endsAfterUse`): the switch was asked already, so it can't be said cancelled, replaced or dropped.
        case endPending(approval: String, subject: String, digest: String)
        /// The feature plugins' settings the user set (`vibeswitcher set KEY VALUE` on a plugin's key), by key
        /// (`<plugin>.<name>`): answered `pluginSettings`.
        case pluginSettings
        /// The user set a plugin's setting `key` to `value` (nil: back to its default): kept here, where no session's write
        /// reaches, as on and off are.
        case setPluginSetting(key: String, value: String?)
        /// The open cards' file (`<root>/v2/cards.json`, `CardStore` in VibeNode) is the one of SHA-256 `digest` now (nil:
        /// none kept): a server restart or a switch takes the file back only while its bytes are these. Answered `ok`.
        case keepCards(digest: String?)
        /// The digest `keepCards` last kept: answered `cards`.
        case keptCards
        /// The Mac's node key (the two-node design, "Node identity"; `nodeAnswer`): its public half, the key made at
        /// this first ask of a record that holds none. Answered `nodeKey`; refused while node links are off, on a
        /// host that isn't a Mac's, or while the pins record names a build from before `4040373f` (`NodeKeyGate`).
        /// A host before this answers that it doesn't know the request.
        case nodeKey
        /// The node key's signature over `message` (base64url), which must be exactly a Mac's proof of a link's
        /// transcript under this key (`TwoNodeTranscript.isMacProof`). Answered `nodeSignature`. Makes no key.
        case nodeSign(message: String)
        /// Acting from the page (the web UI design's step 2): its level, since when it is above off, the acting pairings
        /// (by `ActingPages.key`) and every page token the node admits (by scope and SHA-256). Answered `pageActs`.
        case pageActs
        /// The user set acting from the page to `level` (`vibeswitcher set web_acts`, the user's voice, recorded first):
        /// `off`, `confirm` or `trust`. Off drops every acting pairing too, so on again needs a new pairing.
        case setPageActs(level: String)
        /// A pairing the user confirmed in a terminal: its key acts (and watches) until `until`. Refused while off for
        /// acting; kept for watching whatever the level (`watchOnly`).
        case addActingToken(sha256: String, until: Double)
        /// These acting pairings act no more (nil: every one: the user's revoke, which takes every lasting key too).
        case dropActingTokens([String]?)
        /// The user set how long a confirmed page stays paired (`vibeswitcher set web_pairing`, the user's voice, recorded
        /// first): `off` (a reload or `ActingPages.life` ends it, the default) or `lasting` (a page that kept a key at
        /// its confirmation is paired again by it, with no terminal step, until revoked). Off drops every lasting key
        /// and every pairing.
        case setPagePairing(mode: String)
        /// The user set which build of the Mac's window app may pair (`vibeswitcher set window_app CDHASH`, the user's voice,
        /// recorded first): the app's cdhash, 40 lower-case hex digits, or empty for none. Answered `pageActs`.
        case setWindowApp(cdhash: String)
        /// A key a page confirmed in a terminal made while lasting (`web.lasting`): its id (the SHA-256, hex, of its public
        /// key), its P-256 public key (X9.63, base64url) and the origin it was made on (`localhost:PORT`). Refused unless
        /// lasting. At most `lastingKeysKept`, the oldest dropped.
        case addLastingKey(id: String, publicKey: String, origin: String)
        /// A lasting key that is the Mac window's (`window.pair`, the user's Touch ID): kept as `addLastingKey` keeps one
        /// (it is a lasting key, so every rule of lasting keys holds), marked `window` so the node asks Touch ID for each act
        /// its pairing makes; `store`: where the app says the private half lives (`secure-enclave`, `keychain`).
        case addWindowKey(id: String, publicKey: String, origin: String, store: String, approvalKey: String?)
        /// These lasting keys dropped (nil: every one).
        case dropLastingKeys([String]?)
        /// A page token the node issued (a pairing code taken) for `scope` (`loopback`, `localhost`, or `tailnet:<id>`: the
        /// Tailscale login it was paired under): admitted until `until`. The vault is the only authority on page tokens: a token file any process writes is not.
        case addPageToken(scope: String, sha256: String, until: Double)
        /// These page tokens of `scope` are admitted no more (nil: every one: the user's revoke).
        case dropPageTokens(scope: String, tokens: [String]?)
        /// A passkey the user registered for the level `confirm` (`vibeswitcher web --passkey`, the user's voice, recorded
        /// first): its credential id and its P-256 public key (X9.63), both base64url. At most `passkeysKept`.
        case addPasskey(id: String, publicKey: String)
        /// These passkeys dropped (nil: every one).
        case dropPasskeys([String]?)
        /// An assertion by passkey `id` checked: its sign count, which must be past the one kept (both 0: an authenticator
        /// that doesn't count), kept with when it was used. Refused otherwise (a replay, a cloned key).
        case usePasskey(id: String, count: UInt32)
        /// `recordUserAction` for a request made from a page: `via` says which page (its token's id, its origin).
        case recordPageAction(action: String, kind: String, subject: String?, digest: String, via: String)
        /// The errands' gate as the user set it (`vibeswitcher set errands`) and the digest of the open errand cards' file
        /// (`<root>/v2/errand-cards.json`, `ErrandKeep` in VibeNode) the server last kept: answered `errands`.
        case errands
        /// The user set the errands' gate to `level` (`off` or `text`; recorded first, as every `set`). Answered `errands`.
        case setErrands(level: String)
        /// The open errand cards' file is the one of SHA-256 `digest` now (nil: none): a server restart takes it back only
        /// while its bytes are these; a host restart starts the vault over, and nothing is taken back. Answered `ok`.
        case keepErrands(digest: String?)
        /// The server found the errands' keep missing, changed outside the node or unreadable while this record vouched
        /// for one (the slice's review, finding 7): until the host restarts (this record starts over), errands are held;
        /// nothing else clears it (slice 1 has no re-arm: the round-four review's item 3, cut). Answered `ok`.
        case distrustErrands
        /// The shows' gate as the user set it (`vibeswitcher set show`; the errands design's slice 1a, independent of the
        /// errands' gate): answered `shows`.
        case shows
        /// The user set the shows' gate to `level` (`off` or `text`; recorded first, as every `set`). Answered `shows`.
        case setShows(level: String)
    }

    /// The errands' gate's levels, lowest first.
    public static let errandsLevels = ["off", "text"]
    /// The shows' gate's levels, lowest first.
    public static let showsLevels = ["off", "text"]

    /// Acting from the page as the record keeps it: its level (`off`, `confirm`, `trust`), since when it is above off,
    /// the confirmed pairings' keys (the SHA-256 of a page's token with its pairing secret, `ActingPages.key`) and every
    /// admitted page token (`<scope>:<sha256>`), each with its end, live ones only.
    public struct PageActs: Codable, Equatable, Sendable {
        public var level: String
        public var since: Double?
        public var tokens: [String: Double]
        public var pages: [String: Double]
        /// The passkeys registered for `confirm`, by credential id (base64url).
        public var keys: [String: Passkey]
        /// How long a confirmed page stays paired: `off` (the default) or `lasting` (`setPagePairing`).
        public var pairing: String
        /// The lasting keys, by id (`addLastingKey`): empty unless `pairing` is lasting.
        public var lasting: [String: LastingKey]
        /// The cdhash of the Mac window app the user named (`setWindowApp`); nil for none: then no window can pair.
        public var windowApp: String?
        public var on: Bool { level != "off" }
        public init(level: String = "off", since: Double? = nil, tokens: [String: Double] = [:], pages: [String: Double] = [:],
                    keys: [String: Passkey] = [:], pairing: String = "off", lasting: [String: LastingKey] = [:], windowApp: String? = nil) {
            self.windowApp = windowApp
            self.level = level
            self.since = since
            self.tokens = tokens
            self.pages = pages
            self.keys = keys
            self.pairing = pairing
            self.lasting = lasting
        }

        enum CodingKeys: String, CodingKey { case level, since, tokens, pages, keys, pairing, lasting, windowApp }

        /// An answer of a build before `pairing` reads as off with no key.
        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            level = try container.decode(String.self, forKey: .level)
            since = try container.decodeIfPresent(Double.self, forKey: .since)
            tokens = try container.decode([String: Double].self, forKey: .tokens)
            pages = try container.decode([String: Double].self, forKey: .pages)
            keys = try container.decode([String: Passkey].self, forKey: .keys)
            pairing = try container.decodeIfPresent(String.self, forKey: .pairing) ?? "off"
            lasting = try container.decodeIfPresent([String: LastingKey].self, forKey: .lasting) ?? [:]
            windowApp = try container.decodeIfPresent(String.self, forKey: .windowApp)
        }
    }

    /// A lasting key as the record keeps it (`addLastingKey`): the page's P-256 public key (X9.63, base64url), the origin
    /// it was made on, and when it was kept.
    public struct LastingKey: Codable, Equatable, Sendable {
        public var publicKey: String
        public var origin: String
        public var added: Double
        /// The Mac window's key (`addWindowKey`): its pairing's acts each ask Touch ID. Absent in a record from a build
        /// before the window: a browser's key.
        public var window: Bool?
        /// Where the window says its private half lives (`secure-enclave` or `keychain`); `status` shows it.
        public var store: String?
        /// The window's approval key (P-256, X9.63, base64url): the Secure Enclave key whose every use needs the person's
        /// presence, and which signs the approvals the node verifies (`ApprovalSignature`). Absent: the window has none (its
        /// approvals are the node's own Touch ID alone).
        public var approvalKey: String?
        public init(publicKey: String, origin: String, added: Double, window: Bool? = nil, store: String? = nil, approvalKey: String? = nil) {
            self.publicKey = publicKey
            self.origin = origin
            self.added = added
            self.window = window
            self.store = store
            self.approvalKey = approvalKey
        }
    }

    /// Where a window's key may live, as the app says.
    public static let windowKeyStores = ["secure-enclave", "keychain"]

    /// How a confirmed page stays paired, the default first.
    public static let pagePairingModes = ["off", "lasting"]
    /// How many lasting keys the record keeps (one per browser profile the user confirmed a page in).
    public static let lastingKeysKept = 8

    /// A lasting key's id: SHA-256, lower-case hex, of its public key's bytes (X9.63).
    public static func lastingID(publicKey: Data) -> String {
        SHA256.hash(data: publicKey).map { String(format: "%02x", $0) }.joined()
    }

    /// A passkey as the record keeps it: its P-256 public key (X9.63, base64url), its last sign count, when it was
    /// added and last used.
    public struct Passkey: Codable, Equatable, Sendable {
        public var publicKey: String
        public var count: UInt32
        public var added: Double
        public var lastUsed: Double?
        public init(publicKey: String, count: UInt32 = 0, added: Double, lastUsed: Double? = nil) {
            self.publicKey = publicKey
            self.count = count
            self.added = added
            self.lastUsed = lastUsed
        }
    }

    /// How many passkeys the record keeps.
    public static let passkeysKept = 5

    /// Acting from the page's levels, lowest first.
    public static let pageActsLevels = ["off", "confirm", "trust"]

    public enum Reply: Codable, Equatable, Sendable {
        /// `Request.errands`: the gate's level, the kept errand cards' digest, and since when errands are held
        /// (`distrustErrands`; nil: they aren't).
        case errands(level: String, kept: String?, distrusted: Double? = nil)
        /// `Request.shows`: the shows' gate's level.
        case shows(level: String)
        case recorded(first: Bool)
        case actions([UserAction])
        case holds(Bool)
        case ok
        case refused(String)
        case plugins([String: Bool])
        case settled([String])
        case since(Double)
        case external([String: String])
        case pluginSettings([String: String])
        case cards(String?)
        case pageActs(PageActs)
        case postedUserSeals([PostedSeal])
        /// `Request.nodeKey`: the node key's SPKI, DER, base64url.
        case nodeKey(spki: String)
        /// `Request.nodeSign`: the signature, raw `r ‖ s`, base64url.
        case nodeSignature(String)
    }

    /// A live `.user` seal as the host kept it when it made it (`sealed`): the message's id, the SHA-256 of the text it
    /// sealed, the agent pid it sealed it for, and the session the host found that agent in (`Book.targets`; nil: none).
    /// Only the host writes it, from the message it was signing; a restarted server compares an inbox line with it, never
    /// with what the inbox says, so a line rewritten under the id renews nothing (the security follow-ups' item 16 across
    /// a restart), and it reads the inbox of that session's terminal as the host lists it, not one a file names.
    public struct PostedSeal: Codable, Equatable, Sendable {
        public var id: String
        public var digest: String
        public var agentPid: Int32
        public var session: String?
        public init(id: String, digest: String, agentPid: Int32, session: String?) {
            self.id = id
            self.digest = digest
            self.agentPid = agentPid
            self.session = session
        }
    }

    /// The record in the vault's state (`LeadVault.Book`'s `v2`).
    public struct Book: Codable, Equatable, Sendable {
        /// Newest last, `actionsKept` at most.
        public var actions: [UserAction] = []
        /// Each `.user` seal the host made, by the message's id: when.
        public var seals: [String: Double] = [:]
        /// Each `.user` seal retired, by the message's id: when.
        public var retired: [String: Double] = [:]
        /// Each `.user` seal a check first passed (the lead's hook taking its inbox, or a handover), by the message's
        /// id: when. Never renewed from then on, so a copy put back after it was taken lives a seal's life at most.
        public var checked: [String: Double] = [:]
        /// Each `.user` seal's first making, by the message's id (the security follow-ups' item 16): no renewal takes it
        /// past `renewedLifeCap` from then, so a seal lives `renewedLifeCap` plus one life at most.
        public var first: [String: Double] = [:]
        /// Each action whose `.user` message was posted to its lead, by action id: when (the close-out review). A copy
        /// `engine.json` still holds after a restart is vouched for no more.
        public var spent: [String: Double] = [:]
        /// Each `.user` seal's recipient, by the message's id: the session the host found its agent pid running in when
        /// it sealed it (the security follow-ups' item 19). Only that session's own check, as a lead's, is a taking. None
        /// once a seal under the id was made for another while its earlier one lived (see `sealed`).
        public var targets: [String: String] = [:]
        /// The feature plugins' record in one field: on and off (`on:<id>`), the settled requests (`settled:<plugin>:<id>`,
        /// when), the settings (`setting:<plugin>.<name>`). One field, not three: a tenth stored field on this record made
        /// the host crash (SIGSEGV) on a config look (`config held`), which reads like a stack too near its end on that
        /// path; see the plugins report of 2026-11-22.
        public var plugin: [String: String] = [:]

        /// Each feature plugin the user turned on or off, by id (`setPlugin`).
        public var plugins: [String: Bool] {
            get { Self.part(plugin, "on:").mapValues { $0 == "true" } }
            set { Self.setPart(&plugin, "on:", newValue.mapValues { $0 ? "true" : "false" }) }
        }
        /// Each plugin request settled, by `<plugin>:<id>`: when (`settleRequests`).
        public var settledRequests: [String: Double] {
            get { Self.part(plugin, "settled:").compactMapValues(Double.init) }
            set { Self.setPart(&plugin, "settled:", newValue.mapValues { String($0) }) }
        }
        /// Each feature plugin's setting the user set, by key (`setPluginSetting`).
        public var pluginSettings: [String: String] {
            get { Self.part(plugin, "setting:") }
            set { Self.setPart(&plugin, "setting:", newValue) }
        }

        /// The names a build before the one field kept them under: read, never written.
        enum OldKeys: String, CodingKey { case plugins, settledRequests, pluginSettings }

        static func part(_ record: [String: String], _ prefix: String) -> [String: String] {
            Dictionary(uniqueKeysWithValues: record.filter { $0.key.hasPrefix(prefix) }.map { (String($0.key.dropFirst(prefix.count)), $0.value) })
        }

        static func setPart(_ record: inout [String: String], _ prefix: String, _ part: [String: String]) {
            record = record.filter { !$0.key.hasPrefix(prefix) }
            for (key, value) in part { record[prefix + key] = value }
        }

        public init() {}

        /// A record saved before `checked`, `first`, `spent` or `targets` reads with none.
        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            actions = try container.decodeIfPresent([UserAction].self, forKey: .actions) ?? []
            seals = try container.decodeIfPresent([String: Double].self, forKey: .seals) ?? [:]
            retired = try container.decodeIfPresent([String: Double].self, forKey: .retired) ?? [:]
            checked = try container.decodeIfPresent([String: Double].self, forKey: .checked) ?? [:]
            first = try container.decodeIfPresent([String: Double].self, forKey: .first) ?? [:]
            spent = try container.decodeIfPresent([String: Double].self, forKey: .spent) ?? [:]
            targets = try container.decodeIfPresent([String: String].self, forKey: .targets) ?? [:]
            if let one = try container.decodeIfPresent([String: String].self, forKey: .plugin) {
                plugin = one
            } else {
                // A record from a build that kept these as fields of their own (a handover carries it): taken as it was.
                let old = try decoder.container(keyedBy: OldKeys.self)
                plugins = try old.decodeIfPresent([String: Bool].self, forKey: .plugins) ?? [:]
                settledRequests = try old.decodeIfPresent([String: Double].self, forKey: .settledRequests) ?? [:]
                pluginSettings = try old.decodeIfPresent([String: String].self, forKey: .pluginSettings) ?? [:]
            }
        }
    }

    /// The kind the server records a `.user` message's digest under (beside its request's own kind).
    public static let messageKind = "message"

    /// How many actions the record keeps (the oldest go first).
    public static let actionsKept = 2_000
    /// The most an outcome's note keeps: a done act's longer answer isn't kept (its outcome says done, no more), a
    /// failure's why is cut. 2,000 records of it stay near a megabyte.
    public static let outcomeBytes = 512
    /// How long a `.user` seal verifies after it was made or last renewed while its message waited untaken (T41
    /// narrowed, EN-D11), unless a scratch host's test sets another (`--test-user-seal-life`).
    public static let defaultSealLife: TimeInterval = 15 * 60
    /// How long after a `.user` seal was first made it can still be renewed (the security follow-ups' item 16): an answer
    /// waits through a long tool call (a merge's tests), never for ever.
    public static let renewedLifeCap: TimeInterval = 2 * 60 * 60

    private static let lifeLock = NSLock()
    nonisolated(unsafe) private static var life = defaultSealLife

    /// How long a `.user` seal verifies after it was made: `defaultSealLife`, or a scratch host's test's.
    public static var sealLife: TimeInterval {
        get { lifeLock.withLock { life } }
        set { lifeLock.withLock { life = max(1, newValue) } }
    }

    private static let clockLock = NSLock()
    nonisolated(unsafe) private static var clock: (@Sendable () -> Double)?

    /// The time the `.user` seals are made, renewed, retired and checked at: the wall clock, unless a scratch host's test
    /// set another (`--test-vault-clock`: `HostHardening.vaultClock`), so a test steps a seal's life on instead of
    /// waiting it out on a loaded machine. Set once at the host's start, before any request; never on the user's host.
    public static func sealNow() -> Double { clockLock.withLock { clock }?() ?? Date().timeIntervalSince1970 }

    /// A scratch host's test's clock for the seals (`sealNow`); nil: the wall clock.
    public static var testSealClock: (@Sendable () -> Double)? {
        get { clockLock.withLock { clock } }
        set { clockLock.withLock { clock = newValue } }
    }

    /// Called with how many `.user` seals a `renewUserSeals` request renewed, when it renewed any: a scratch host's test
    /// notes it in its log (the event a test waits on before it steps the clock on again). nil on the user's host.
    nonisolated(unsafe) public static var testOnRenewed: (@Sendable (Int) -> Void)?

    /// The default of whether a record is kept, where no book says (a call without `on:`): on Linux, yes; on the Mac,
    /// no. A book says for itself (`LeadVault.Book.recordsActions`: on the Mac only a checked node host's book keeps it,
    /// the Mac's tasks, item 14), and its hooks and the host's handler pass that.
    public static var isOn: Bool { !Platform.CodeIdentity.isAvailable }

    /// The digest the record keeps of `text`: SHA-256, lower-case hex.
    public static func digest(_ text: String) -> String { BuildInfo.sha256(of: Data(text.utf8)) }

    // MARK: The book's side

    /// `request` from `caller` on `book` (made when there's none): the app's alone, on Linux alone.
    /// `on`: whether this host keeps the record (`isOn`; the host's handler passes its own answer).
    public static func answer(_ request: Request, from caller: LeadVault.Caller, book: inout Book?,
                              now: Double = Date().timeIntervalSince1970, on: Bool = isOn) -> Reply {
        guard on else { return .refused("This session host keeps no record of the user's actions (the Mac's).") }
        guard caller == .app else { return .refused("Only VibeSwitcher records and reads the user's actions.") }
        var record = book ?? Book()
        if record.plugin[sinceKey] == nil { record.plugin[sinceKey] = String(now) }
        defer { book = record }
        switch request {
        case .recordUserAction(let action, let kind, let subject, let digest),
             .recordPageAction(let action, let kind, let subject, let digest, _):
            guard !action.isEmpty, !kind.isEmpty else { return .refused("A user's action has an id and a kind.") }
            var via: String?
            if case .recordPageAction(_, _, _, _, let page) = request {
                guard !page.isEmpty, page.utf8.count <= 200 else { return .refused("A page's mark is 1 to 200 bytes.") }
                via = page
            }
            // An approval's end and use only through their checked requests (`pendingStep`, `endPending`).
            if Pending.checkedKinds.contains(kind) { return .refused("A pending switch's \(kind) is recorded only through its checked request.") }
            return record.append(UserAction(action: action, kind: kind, subject: subject, digest: digest, at: now, via: via))
        case .pendingStep(let approval, let args, let step):
            guard let step = Pending.Step(rawValue: step) else { return .refused("No pending switch's step is called \(step).") }
            if let why = Pending.refusal(of: step, approval: approval, args: args, in: record.actions, now: now) { return .refused(why) }
            guard step == .use else { return .ok }
            guard let commit = Pending.commit(args) else { return .refused("The approval's arguments name no commit.") }
            return record.append(UserAction(action: approval, kind: Pending.usedKind, subject: commit, digest: Pending.usedDigest(commit), at: now))
        case .endPending(let approval, let subject, let digest):
            guard !approval.isEmpty, !subject.isEmpty else { return .refused("An approval's end names the approval and how it ended.") }
            if record.actions.contains(where: { $0.action == approval && $0.kind == Pending.endedKind }) { return .recorded(first: false) }
            if let used = record.actions.last(where: { $0.action == approval && $0.kind == Pending.usedKind }), !Pending.endsAfterUse.contains(subject) {
                return .refused(Pending.usedAlready + " (at \(Int(used.at))): it can't be \(subject) now")
            }
            return record.append(UserAction(action: approval, kind: Pending.endedKind, subject: subject, digest: digest, at: now))
        case .userActions(let since):
            return .actions(record.actions.filter { $0.at >= since })
        case .holds(let action, let digest):
            return .holds(record.actions.contains { $0.action == action && $0.digest == digest })
        case .finishUserAction(let action, let kind, let outcome):
            guard let at = record.actions.lastIndex(where: { $0.action == action && $0.kind == kind }) else {
                return .refused("No action \(action) of \(kind) is recorded.")
            }
            if record.actions[at].outcome == nil { record.actions[at].outcome = outcome }
            return .ok
        case .userAction(let action, let kind):
            return .actions(record.actions.filter { $0.action == action && $0.kind == kind }.suffix(1))
        case .vouches(let action, let digest, let subject):
            guard record.spent[action] == nil else { return .holds(false) }
            return .holds(record.actions.contains { $0.action == action && $0.kind == messageKind && $0.subject == subject && $0.digest == digest })
        case .spendUserActions(let actions):
            let recorded = Set(record.actions.map(\.action))
            for action in actions where recorded.contains(action) && record.spent[action] == nil { record.spent[action] = now }
            return .ok
        case .retireUserSeals(let ids):
            for id in ids { record.retired[id] = now }
            prune(&record, now: now)
            return .ok
        case .renewUserSeals(let ids):
            // Only a live seal, and once a third of its life went (so a look every few seconds writes nothing new); none
            // past the cap from its first making (one recorded before `first` counts from its newest).
            let life = sealLife
            var renewed = 0
            for id in ids {
                guard let made = record.seals[id], record.retired[id] == nil, record.checked[id] == nil, now - made <= life, now - made >= life / 3 else {
                    continue
                }
                let first = record.first[id] ?? made
                record.first[id] = first
                guard now - first < renewedLifeCap else { continue }
                record.seals[id] = now
                renewed += 1
            }
            if renewed > 0 { testOnRenewed?(renewed) }
            return .ok
        case .postedUserSeals:
            let life = sealLife
            return .postedUserSeals(Book.part(record.plugin, postedSealPrefix).sorted { $0.key < $1.key }.compactMap { id, kept in
                guard let made = record.seals[id], now - made <= life, record.retired[id] == nil else { return nil }
                let parts = kept.split(separator: " ")
                guard parts.count == 2, hexDigest(String(parts[0])), let pid = Int32(parts[1]) else { return nil }
                return PostedSeal(id: id, digest: String(parts[0]), agentPid: pid, session: record.targets[id])
            })
        case .plugins:
            return .plugins(record.plugins)
        case .setPlugin(let id, let on):
            guard pluginID(id) else { return .refused("A plugin's id is a short lower-case word.") }
            record.plugins[id] = on
            return .plugins(record.plugins)
        case .externalPlugins:
            return .external(Book.part(record.plugin, "ext:"))
        case .setExternalPlugin(let id, let added):
            guard pluginID(id) else { return .refused("A plugin's id is a short lower-case word.") }
            guard (added?.utf8.count ?? 0) <= 4096 else { return .refused("A plugin's record is 4 KiB at most.") }
            // Removed, or added with another record (other bytes, another folder): nothing of the old one carries over,
            // so the plugin starts off with its default settings. The same record again (a retry) changes nothing.
            // Settled request names stay (`settled:<id>:<request>`, gone by age): a request answered, withdrawn or
            // expired is never drawn again, and its file may still be in the plugin's folder when an id is added back.
            if record.plugin["ext:" + id] != added {
                record.plugin["on:" + id] = nil
                for key in record.plugin.keys where key.hasPrefix("setting:" + id + ".") { record.plugin[key] = nil }
            }
            record.plugin["ext:" + id] = added
            return .external(Book.part(record.plugin, "ext:"))
        case .recordSince:
            return .since(record.plugin[sinceKey].flatMap(Double.init) ?? now)
        case .settledRequests:
            return .settled(record.settledRequests.keys.sorted())
        case .settleRequests(let keys):
            guard keys.count <= 1_000, keys.allSatisfy({ $0.utf8.count <= 80 }) else { return .refused("At most 1000 request names of 80 bytes.") }
            for key in keys { record.settledRequests[key] = now }
            // A request lives 7 days at most: its name is kept a day past that, then goes; the newest `settledKept` at most.
            record.settledRequests = record.settledRequests.filter { now - $0.value < 8 * 86_400 }
            if record.settledRequests.count > settledKept {
                let kept = record.settledRequests.sorted { $0.value > $1.value }.prefix(settledKept)
                record.settledRequests = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
            }
            return .ok
        case .pluginSettings:
            return .pluginSettings(record.pluginSettings)
        case .setPluginSetting(let key, let value):
            let parts = key.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 2, pluginID(String(parts[0])), pluginID(String(parts[1])) else {
                return .refused("A plugin's setting is named <plugin>.<name>, each a short lower-case word.")
            }
            guard (value?.utf8.count ?? 0) <= pluginSettingBytes else { return .refused("A plugin's setting is \(pluginSettingBytes / 1024) KiB at most.") }
            record.pluginSettings[key] = value
            return .pluginSettings(record.pluginSettings)
        case .keepCards(let digest):
            guard digest.map({ $0.utf8.count == 64 && $0.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } }) ?? true else {
                return .refused("A cards digest is 64 lower-case hex digits.")
            }
            record.plugin[cardsKey] = digest
            return .ok
        case .keptCards:
            return .cards(record.plugin[cardsKey])
        case .errands:
            return errandsReply(record)
        case .setErrands(let level):
            guard errandsLevels.contains(level) else { return .refused("Errands are off or text.") }
            record.plugin[errandsLevelKey] = level == "off" ? nil : level
            return errandsReply(record)
        case .keepErrands(let digest):
            guard digest.map({ hexDigest($0) }) ?? true else { return .refused("An errand cards digest is 64 lower-case hex digits.") }
            record.plugin[errandsKeptKey] = digest
            return .ok
        case .distrustErrands:
            if record.plugin[errandsDistrustedKey] == nil { record.plugin[errandsDistrustedKey] = String(now) }
            record.plugin[errandsKeptKey] = nil
            return .ok
        case .shows:
            return .shows(level: record.plugin[showsLevelKey] ?? "off")
        case .setShows(let level):
            guard showsLevels.contains(level) else { return .refused("Shows are off or text.") }
            record.plugin[showsLevelKey] = level == "off" ? nil : level
            return .shows(level: record.plugin[showsLevelKey] ?? "off")
        case .pageActs:
            return .pageActs(pageActs(&record, now: now))
        case .setPageActs(let level):
            guard pageActsLevels.contains(level) else { return .refused("Acting from the page is off, confirm or trust.") }
            if level == "off" {
                record.plugin[pageLevelKey] = nil
                record.plugin[pageSinceKey] = nil
                for key in record.plugin.keys where key.hasPrefix(pageTokenPrefix) { record.plugin[key] = nil }
            } else {
                if record.plugin[pageSinceKey] == nil { record.plugin[pageSinceKey] = String(now) }
                record.plugin[pageLevelKey] = level
            }
            return .pageActs(pageActs(&record, now: now))
        case .addActingToken(let sha256, let until):
            guard hexDigest(sha256) else { return .refused("A pairing is kept by its SHA-256, 64 lower-case hex digits.") }
            guard until > now else { return .refused("That pairing has run out.") }
            _ = pageActs(&record, now: now)
            record.plugin[pageTokenPrefix + sha256] = String(until)
            keepNewest(&record, pageTokenPrefix, actingTokensKept)
            return .pageActs(pageActs(&record, now: now))
        case .dropActingTokens(let tokens):
            for key in record.plugin.keys where key.hasPrefix(pageTokenPrefix) {
                if tokens.map({ $0.contains(String(key.dropFirst(pageTokenPrefix.count))) }) ?? true { record.plugin[key] = nil }
            }
            return .pageActs(pageActs(&record, now: now))
        case .setPagePairing(let mode):
            guard pagePairingModes.contains(mode) else { return .refused("web_pairing is off or lasting.") }
            if mode == "off" {
                record.plugin[pagePairingKey] = nil
                // Every pairing goes too: a pairing a lasting key made can't outlive the setting it was made under.
                for key in record.plugin.keys where key.hasPrefix(pageTokenPrefix) { record.plugin[key] = nil }
            } else {
                record.plugin[pagePairingKey] = mode
            }
            return .pageActs(pageActs(&record, now: now))
        case .setWindowApp(let cdhash):
            guard cdhash.isEmpty || (cdhash.utf8.count == 40 && cdhash.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }) else {
                return .refused("A window app is named by its cdhash: 40 lower-case hex digits.")
            }
            record.plugin[windowAppKey] = cdhash.isEmpty ? nil : cdhash
            return .pageActs(pageActs(&record, now: now))
        case .addLastingKey(let id, let publicKey, let origin):
            return addLasting(&record, id: id, publicKey: publicKey, origin: origin, window: false, store: nil, approvalKey: nil, now: now)
        case .addWindowKey(let id, let publicKey, let origin, let store, let approvalKey):
            guard windowKeyStores.contains(store) else { return .refused("A window key's store is secure-enclave or keychain.") }
            if let approvalKey {
                guard store == "secure-enclave", (1...200).contains(approvalKey.utf8.count), let bytes = base64urlBytes(approvalKey), bytes.count == 65, bytes.first == 0x04 else {
                    return .refused("A window's approval key is a P-256 public key (X9.63, base64url), kept in the Secure Enclave.")
                }
            }
            return addLasting(&record, id: id, publicKey: publicKey, origin: origin, window: true, store: store, approvalKey: approvalKey, now: now)
        case .dropLastingKeys(let ids):
            for (id, _) in lastingKeys(record) where ids.map({ $0.contains(id) }) ?? true { record.plugin[pageTokenPrefix + lastingPart + id] = nil }
            return .pageActs(pageActs(&record, now: now))
        case .addPageToken(let scope, let sha256, let until):
            guard ["loopback", "localhost", "tailnet"].contains(scope) || tailnetLogin(scope) else {
                return .refused("A page token's scope is loopback, localhost, or tailnet with the Tailscale login it was paired under.")
            }
            guard hexDigest(sha256) else { return .refused("A token is kept by its SHA-256, 64 lower-case hex digits.") }
            guard until > now else { return .refused("That token has run out.") }
            _ = pageActs(&record, now: now)
            record.plugin[pagesPrefix + scope + ":" + sha256] = String(until)
            keepNewest(&record, pagesPrefix + scope + ":", pageTokensKept)
            return .pageActs(pageActs(&record, now: now))
        case .addPasskey(let id, let publicKey):
            guard (1...200).contains(id.utf8.count), (1...200).contains(publicKey.utf8.count),
                  (id + publicKey).unicodeScalars.allSatisfy({ ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_" }) else {
                return .refused("A passkey is kept by its id and key, base64url.")
            }
            let keys = passkeys(record)
            guard keys[id] == nil else { return .refused("That passkey is registered already.") }
            guard keys.count < passkeysKept else { return .refused("At most \(passkeysKept) passkeys: forget one first (vibeswitcher web --passkey --forget ID).") }
            setPasskey(&record, id, Passkey(publicKey: publicKey, added: now))
            return .pageActs(pageActs(&record, now: now))
        case .dropPasskeys(let ids):
            for (id, _) in passkeys(record) where ids.map({ $0.contains(id) }) ?? true { record.plugin[passkeyPrefix + id] = nil }
            return .pageActs(pageActs(&record, now: now))
        case .usePasskey(let id, let count):
            guard var key = passkeys(record)[id] else { return .refused("No such passkey.") }
            guard count > key.count || (count == 0 && key.count == 0) else {
                return .refused("The passkey's count didn't move past \(key.count): a replay or a copied key. Not taken.")
            }
            key.count = count
            key.lastUsed = now
            setPasskey(&record, id, key)
            return .pageActs(pageActs(&record, now: now))
        case .dropPageTokens(let scope, let tokens):
            let prefix = pagesPrefix + scope + ":"
            for key in record.plugin.keys where key.hasPrefix(prefix) {
                if tokens.map({ $0.contains(String(key.dropFirst(prefix.count))) }) ?? true { record.plugin[key] = nil }
            }
            return .pageActs(pageActs(&record, now: now))
        case .nodeKey, .nodeSign:
            return nodeAnswer(request, record: &record)
        }
    }

    /// A lasting key kept (`addLastingKey`, and `addWindowKey` with `window`): the same checks and the same room.
    static func addLasting(_ record: inout Book, id: String, publicKey: String, origin: String, window: Bool, store: String?, approvalKey: String?, now: Double) -> Reply {
        guard record.plugin[pagePairingKey] == "lasting" else { return .refused("Pages aren't kept lasting on this node (web_pairing is off).") }
        guard hexDigest(id), (1...200).contains(publicKey.utf8.count), let bytes = base64urlBytes(publicKey), bytes.count == 65, bytes.first == 0x04,
              lastingID(publicKey: bytes) == id else {
            return .refused("A lasting key is kept by its id, the SHA-256 of its P-256 public key, base64url.")
        }
        guard (1...120).contains(origin.utf8.count), origin.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "." || $0 == ":" || $0 == "-" }) else {
            return .refused("A lasting key's origin is a host and port.")
        }
        _ = pageActs(&record, now: now)
        let key = LastingKey(publicKey: publicKey, origin: origin, added: now, window: window ? true : nil, store: store, approvalKey: approvalKey)
        record.plugin[pageTokenPrefix + lastingPart + id] = (try? JSONEncoder().encode(key)).map { String(decoding: $0, as: UTF8.self) }
        let kept = lastingKeys(record).sorted { ($0.value.added, $0.key) > ($1.value.added, $1.key) }
        for (old, _) in kept.dropFirst(lastingKeysKept) { record.plugin[pageTokenPrefix + lastingPart + old] = nil }
        return .pageActs(pageActs(&record, now: now))
    }

    /// The lasting keys the record keeps, by id.
    static func lastingKeys(_ record: Book) -> [String: LastingKey] {
        Book.part(record.plugin, pageTokenPrefix + lastingPart).compactMapValues { try? JSONDecoder().decode(LastingKey.self, from: Data($0.utf8)) }
    }

    /// `text` as base64url (no padding), or nil.
    public static func base64urlBytes(_ text: String) -> Data? {
        guard text.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_" }) else { return nil }
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        return Data(base64Encoded: base64)
    }

    static func passkeys(_ record: Book) -> [String: Passkey] {
        Book.part(record.plugin, passkeyPrefix).compactMapValues { try? JSONDecoder().decode(Passkey.self, from: Data($0.utf8)) }
    }

    static func setPasskey(_ record: inout Book, _ id: String, _ key: Passkey) {
        record.plugin[passkeyPrefix + id] = (try? JSONEncoder().encode(key)).map { String(decoding: $0, as: UTF8.self) }
    }

    /// The plugin record's key for the open cards' file's digest (in the one field, as `sinceKey`: no new stored field).
    static let cardsKey = "record:cards"
    /// The errands' gate (`setErrands`) and the kept errand cards' digest (`keepErrands`), in the one field.
    static let errandsLevelKey = "errands:level"
    static let errandsKeptKey = "errands:kept"
    static let errandsDistrustedKey = "errands:distrusted"
    /// The shows' gate (`setShows`), in the one field beside the errands'.
    static let showsLevelKey = "show:level"

    static func errandsReply(_ record: Book) -> Reply {
        .errands(level: record.plugin[errandsLevelKey] ?? "off", kept: record.plugin[errandsKeptKey],
                 distrusted: record.plugin[errandsDistrustedKey].flatMap(Double.init))
    }

    /// A tailnet page token's scope with the login it was paired under: `tailnet:<Tailscale's numeric user id>`.
    static func tailnetLogin(_ scope: String) -> Bool {
        guard scope.hasPrefix("tailnet:") else { return false }
        let id = scope.utf8.dropFirst("tailnet:".utf8.count)
        return (1...20).contains(id.count) && id.allSatisfy { (0x30...0x39).contains($0) }
    }

    static func hexDigest(_ text: String) -> Bool {
        text.utf8.count == 64 && text.unicodeScalars.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    /// The newest `kept` entries under `prefix` (by their end), the rest dropped.
    static func keepNewest(_ record: inout Book, _ prefix: String, _ kept: Int) {
        let entries = Book.part(record.plugin, prefix).compactMapValues(Double.init).sorted { $0.value > $1.value }
        for (old, _) in entries.dropFirst(kept) { record.plugin[prefix + old] = nil }
    }

    /// Acting from the page now: its tokens past their end dropped first.
    static func pageActs(_ record: inout Book, now: Double) -> PageActs {
        for prefix in [pageTokenPrefix, pagesPrefix] {
            // A lasting key (`page:act:last:`) has no end: it isn't a pairing's.
            for (key, until) in Book.part(record.plugin, prefix) where !(prefix == pageTokenPrefix && key.hasPrefix(lastingPart)) && (Double(until) ?? 0) <= now {
                record.plugin[prefix + key] = nil
            }
        }
        // Lasting keys are kept only while lasting (a record whose web_pairing is off can't hold any).
        let lasting = record.plugin[pagePairingKey] == "lasting" ? lastingKeys(record) : [:]
        if lasting.isEmpty { for (id, _) in lastingKeys(record) { record.plugin[pageTokenPrefix + lastingPart + id] = nil } }
        return PageActs(level: record.plugin[pageLevelKey] ?? "off", since: record.plugin[pageSinceKey].flatMap(Double.init),
                        tokens: Book.part(record.plugin, pageTokenPrefix).filter { !$0.key.hasPrefix(lastingPart) }.compactMapValues(Double.init),
                        pages: Book.part(record.plugin, pagesPrefix).compactMapValues(Double.init), keys: passkeys(record),
                        pairing: record.plugin[pagePairingKey] ?? "off", lasting: lasting, windowApp: record.plugin[windowAppKey])
    }

    /// Where acting from the page is kept, in the one plugin field (`Book.plugin`: no stored field of its own, see there).
    static let pageSinceKey = "page:since"
    static let pageLevelKey = "page:level"
    static let pageTokenPrefix = "page:act:"
    static let pagesPrefix = "page:tok:"
    static let passkeyPrefix = "page:key:"
    /// `web_pairing` (`setPagePairing`): absent for off.
    static let pagePairingKey = "page:pairing"
    /// The Mac window app's cdhash the user named (`setWindowApp`): absent for none.
    static let windowAppKey = "page:windowapp"
    /// A lasting key's part under `pageTokenPrefix` (`page:act:last:<id>`): a build before this one's revoke and off,
    /// which drop every `page:act:` entry, take the keys too, and its pruning drops them (not a number).
    static let lastingPart = "last:"
    /// How many page tokens of a scope the record keeps (a token store keeps fewer: `WebTokens.cap`).
    public static let pageTokensKept = 32
    /// How many acting tokens the record keeps (a token's own store keeps fewer: `WebTokens.cap`).
    public static let actingTokensKept = 32

    /// The plugin record's key for when the record began.
    static let sinceKey = "record:since"
    /// What the host kept of each `.user` message it sealed (`PostedSeal`: `<digest> <agent pid>`), by the message's id,
    /// in the one field (no stored field of its own), dropped with its seal (`prune`).
    static let postedSealPrefix = "seal:posted:"

    /// How many settled plugin requests the record keeps.
    public static let settledKept = 5_000

    /// The most a plugin's setting holds.
    public static let pluginSettingBytes = 8 * 1024

    /// A feature plugin's id as the record keeps it: 1 to 32 of a-z, 0-9 and -, starting with a letter.
    public static func pluginID(_ id: String) -> Bool {
        guard let first = id.unicodeScalars.first, ("a"..."z").contains(first), id.unicodeScalars.count <= 32 else { return false }
        return id.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }

    /// The `.seal` hook: a `.user` seal the host is about to make for `message` is recorded with its time and its
    /// recipient, `target`: the session the host found the message's agent pid running in (`agentSession`; nil: none it
    /// runs, so no session's check takes it), Linux only. The record is by the message's id, and an id can come back (a
    /// held message's, restored from `engine.json` after a server restart, which a same-uid process can rewrite): a seal
    /// under an id whose live seal was made for another recipient leaves it with none (the follow-up 19 review), so
    /// neither lead's check takes it; nor after any later seal under it while one lives (a recipient differs from none).
    /// Its renewal goes on until `renewedLifeCap`, and the app's check (a handover) still takes it.
    public static func sealed(_ message: SteerMessage, target: String? = nil, book: inout Book?, changed: inout Bool,
                              now: Double = sealNow(), on: Bool = isOn) {
        guard on, message.from == .user else { return }
        var record = book ?? Book()
        // The record begins with its first write, a seal's as a request's (`recordSince`): stamped here too, so a
        // later request that changes nothing leaves the book as it was (`aWaitingUserSealIsRenewedUntilItIsChecked`).
        if record.plugin[sinceKey] == nil { record.plugin[sinceKey] = String(now) }
        let contested = record.seals[message.id].map { now - $0 <= sealLife } == true && record.targets[message.id] != target
        record.seals[message.id] = now
        if record.first[message.id] == nil { record.first[message.id] = now }
        record.targets[message.id] = contested ? nil : target
        // What it sealed, for a server that restarts (`postedUserSeals`): kept by the host from the message it signs.
        record.plugin[postedSealPrefix + message.id] = "\(digest(message.text)) \(message.agentPid)"
        prune(&record, now: now)
        book = record
        changed = true
    }

    /// The `.verify` hook: `valid` (each message's seal checked against the key) with every `.user` one whose seal was
    /// retired, or made (or last renewed) more than `sealLife` ago, false (Linux only). When the seal was made is the
    /// record's, else the message's own time (which its seal covers). A recorded seal that passes is marked checked the
    /// first time (`Book.checked`): it is renewed no more. Only when `takes` (the security follow-ups' item 17): the
    /// check is a taking, the app's (a handover) or a lead's own hook taking its inbox; anyone else's check (a worker's,
    /// a process outside the sessions) reads and changes nothing, so it can't stop a waiting answer's renewal.
    public static func verified(_ messages: [SteerMessage], _ valid: [Bool], book: inout Book?, changed: inout Bool,
                                takes: Bool = true, now: Double = sealNow(), on: Bool = isOn) -> [Bool] {
        verified(messages, valid, book: &book, changed: &changed, taking: { _ in takes }, now: now, on: on)
    }

    /// As above, deciding for each message whether the check takes it: `taking` gets the session its seal was recorded
    /// for (`Book.targets`; nil: none recorded).
    static func verified(_ messages: [SteerMessage], _ valid: [Bool], book: inout Book?, changed: inout Bool,
                         taking: (_ target: String?) -> Bool, now: Double, on: Bool = isOn) -> [Bool] {
        guard on else { return valid }
        let life = sealLife
        var record = book
        let result = zip(messages, valid).map { message, valid -> Bool in
            guard valid, message.from == .user else { return valid }
            if record?.retired[message.id] != nil { return false }
            let made = record?.seals[message.id] ?? message.at
            guard now - made <= life else { return false }
            if record?.seals[message.id] != nil, record?.checked[message.id] == nil, taking(record?.targets[message.id]) {
                record?.checked[message.id] = now
                changed = true
            }
            return true
        }
        if record != book { book = record }
        return result
    }

    /// The `.verify` hook as the book calls it: a check by `caller` is a taking when it is the app's (a handover), for
    /// every message; or, for each message alone, when the caller is a session that holds a lead's role among `members`
    /// (every team's) and the message's seal was made for that same session (`Book.targets`): the lead's own hook taking
    /// its own inbox (the security follow-ups' items 17 and 19). Another project's lead checking this lead's message
    /// reads only, as does a lead's check of a seal recorded with no recipient. Who takes is decided here, not in the
    /// book's handler (the close-out review: the port map's kinds keep that hook to a line).
    public static func verified(_ messages: [SteerMessage], _ valid: [Bool], book: inout Book?, changed: inout Bool,
                                caller: LeadVault.Caller, members: [LeadVault.Member],
                                now: Double = sealNow(), on: Bool = isOn) -> [Bool] {
        guard on else { return valid }
        if caller == .app { return verified(messages, valid, book: &book, changed: &changed, taking: { _ in true }, now: now, on: on) }
        guard case .session(let session) = caller, members.contains(where: { $0.role == .lead && $0.session == session }) else {
            return verified(messages, valid, book: &book, changed: &changed, taking: { _ in false }, now: now, on: on)
        }
        return verified(messages, valid, book: &book, changed: &changed, taking: { target in
            target.map { $0.lowercased() == session.lowercased() } ?? false
        }, now: now, on: on)
    }

    /// Seals, retirements and checks older than a seal's life verify false by their age alone: they're dropped.
    static func prune(_ record: inout Book, now: Double) {
        let cutoff = now - max(sealLife, defaultSealLife) - 60
        record.seals = record.seals.filter { $0.value >= cutoff }
        record.retired = record.retired.filter { $0.value >= cutoff }
        let seals = record.seals
        record.checked = record.checked.filter { seals[$0.key] != nil || $0.value >= cutoff }
        record.first = record.first.filter { seals[$0.key] != nil }
        record.targets = record.targets.filter { seals[$0.key] != nil }
        for id in Book.part(record.plugin, postedSealPrefix).keys where seals[id] == nil { record.plugin[postedSealPrefix + id] = nil }
    }
}

/// The record of the user's actions as a client asks it (the node's server, through its connector): each call one
/// `HostRequest.vaultV2` (`ask`), refused as the host refuses it.
public struct LeadVaultV2Client: Sendable {
    public struct Refused: Error, CustomStringConvertible, Equatable {
        public var description: String
        /// The host gave no answer at all (it couldn't be asked, didn't answer in time, or closed the connection before
        /// it answered): nothing says the request was refused, so its asker may ask again. False: the host's own refusal.
        public var unanswered = false
        public init(_ description: String) { self.description = description }
        public init(unanswered description: String) {
            self.description = description
            unanswered = true
        }
    }

    let ask: @Sendable (LeadVaultV2.Request) throws -> LeadVaultV2.Reply

    public init(ask: @escaping @Sendable (LeadVaultV2.Request) throws -> LeadVaultV2.Reply) { self.ask = ask }

    private func call(_ request: LeadVaultV2.Request) throws -> LeadVaultV2.Reply {
        let reply: LeadVaultV2.Reply
        do { reply = try ask(request) } catch let refused as Refused { throw refused } catch { throw Refused(unanswered: "The session host didn't answer (\(error)).") }
        if case .refused(let why) = reply { throw Refused(why) }
        return reply
    }

    /// Records an accepted request (before it is acted on); false when that action of that kind was recorded already.
    @discardableResult
    public func recordUserAction(_ action: String, kind: String, subject: String?, digest: String) throws -> Bool {
        guard case .recorded(let first) = try call(.recordUserAction(action: action, kind: kind, subject: subject, digest: digest)) else {
            throw Refused("The session host answered something else.")
        }
        return first
    }

    /// Records an accepted request made from a page (`via`: which); false when that action of that kind was recorded already.
    @discardableResult
    public func recordPageAction(_ action: String, kind: String, subject: String?, digest: String, via: String) throws -> Bool {
        guard case .recorded(let first) = try call(.recordPageAction(action: action, kind: kind, subject: subject, digest: digest, via: via)) else {
            throw Refused("The session host answered something else.")
        }
        return first
    }

    /// Acting from the page, as the record keeps it.
    public func pageActs() throws -> LeadVaultV2.PageActs { try pageActsReply(.pageActs) }

    /// The user turned acting from the page on or off.
    public func setPageActs(level: String) throws -> LeadVaultV2.PageActs { try pageActsReply(.setPageActs(level: level)) }

    /// A page token the node issued for `scope`, admitted until `until`.
    public func addPageToken(scope: String, sha256: String, until: Double) throws -> LeadVaultV2.PageActs {
        try pageActsReply(.addPageToken(scope: scope, sha256: sha256, until: until))
    }

    /// A passkey registered (its credential id and X9.63 key, base64url).
    public func addPasskey(id: String, publicKey: String) throws -> LeadVaultV2.PageActs { try pageActsReply(.addPasskey(id: id, publicKey: publicKey)) }

    /// These passkeys dropped (nil: every one).
    public func dropPasskeys(_ ids: [String]?) throws -> LeadVaultV2.PageActs { try pageActsReply(.dropPasskeys(ids)) }

    /// An assertion by passkey `id` with sign count `count`: refused unless the count moved past the kept one.
    public func usePasskey(id: String, count: UInt32) throws -> LeadVaultV2.PageActs { try pageActsReply(.usePasskey(id: id, count: count)) }

    /// These page tokens of `scope` admitted no more (nil: every one).
    public func dropPageTokens(scope: String, _ tokens: [String]?) throws -> LeadVaultV2.PageActs {
        try pageActsReply(.dropPageTokens(scope: scope, tokens: tokens))
    }

    /// A page paired while acting is on: its token acts until `until`.
    public func addActingToken(sha256: String, until: Double) throws -> LeadVaultV2.PageActs {
        try pageActsReply(.addActingToken(sha256: sha256, until: until))
    }

    /// These acting tokens act no more (nil: every one).
    public func dropActingTokens(_ tokens: [String]?) throws -> LeadVaultV2.PageActs { try pageActsReply(.dropActingTokens(tokens)) }

    /// The user set how long a confirmed page stays paired (`off`, `lasting`).
    public func setPagePairing(mode: String) throws -> LeadVaultV2.PageActs { try pageActsReply(.setPagePairing(mode: mode)) }

    /// The user named the window app's cdhash (empty: none).
    public func setWindowApp(cdhash: String) throws -> LeadVaultV2.PageActs { try pageActsReply(.setWindowApp(cdhash: cdhash)) }

    /// A lasting key kept (its id, X9.63 public key in base64url, and origin).
    public func addLastingKey(id: String, publicKey: String, origin: String) throws -> LeadVaultV2.PageActs {
        try pageActsReply(.addLastingKey(id: id, publicKey: publicKey, origin: origin))
    }

    public func addWindowKey(id: String, publicKey: String, origin: String, store: String, approvalKey: String? = nil) throws -> LeadVaultV2.PageActs {
        try pageActsReply(.addWindowKey(id: id, publicKey: publicKey, origin: origin, store: store, approvalKey: approvalKey))
    }

    /// These lasting keys dropped (nil: every one).
    public func dropLastingKeys(_ ids: [String]?) throws -> LeadVaultV2.PageActs { try pageActsReply(.dropLastingKeys(ids)) }

    private func pageActsReply(_ request: LeadVaultV2.Request) throws -> LeadVaultV2.PageActs {
        guard case .pageActs(let acts) = try call(request) else { throw Refused("The session host answered something else.") }
        return acts
    }

    /// `step` under the pending switch's approval `approval` whose arguments are `args` (`LeadVaultV2.Request.pendingStep`):
    /// returns when the vault let it go (a use: recorded as used in the same act); throws its refusal (why) otherwise.
    public func pendingStep(_ approval: String, args: String, step: LeadVaultV2.Pending.Step) throws {
        switch try call(.pendingStep(approval: approval, args: args, step: step.rawValue)) {
        case .ok where step != .use, .recorded(first: true) where step == .use: return
        default: throw Refused("The session host answered something else.")
        }
    }

    /// The approval `approval`'s end (`LeadVaultV2.Request.endPending`): true when recorded now, false when one was;
    /// throws the vault's refusal (its use recorded first: `Pending.usedAlready`) or no answer.
    @discardableResult
    public func endPending(_ approval: String, subject: String, digest: String) throws -> Bool {
        guard case .recorded(let first) = try call(.endPending(approval: approval, subject: subject, digest: digest)) else {
            throw Refused("The session host answered something else.")
        }
        return first
    }

    /// The act of a recorded action finished so (`LeadVaultV2.Request.finishUserAction`).
    public func finishUserAction(_ action: String, kind: String, outcome: LeadVaultV2.UserAction.Outcome) throws {
        guard case .ok = try call(.finishUserAction(action: action, kind: kind, outcome: outcome)) else { throw Refused("The session host answered something else.") }
    }

    /// The record of `action` of `kind`, nil when none.
    public func userAction(_ action: String, kind: String) throws -> LeadVaultV2.UserAction? {
        guard case .actions(let actions) = try call(.userAction(action: action, kind: kind)) else { throw Refused("The session host answered something else.") }
        return actions.last
    }

    public func userActions(since: Double = 0) throws -> [LeadVaultV2.UserAction] {
        guard case .actions(let actions) = try call(.userActions(since: since)) else { throw Refused("The session host answered something else.") }
        return actions
    }

    public func holds(action: String, digest: String) throws -> Bool {
        guard case .holds(let holds) = try call(.holds(action: action, digest: digest)) else { throw Refused("The session host answered something else.") }
        return holds
    }

    /// Whether a held `.user` message, `digest` of its text, may go as the user's to the lead of project `subject` after a
    /// restart: recorded for that project as a message of `action`, and none of it posted since.
    public func vouches(action: String, digest: String, subject: String) throws -> Bool {
        guard case .holds(let holds) = try call(.vouches(action: action, digest: digest, subject: subject)) else {
            throw Refused("The session host answered something else.")
        }
        return holds
    }

    /// The `.user` messages of these actions were posted: none of them vouches after a restart any more.
    public func spendUserActions(_ actions: [String]) throws {
        guard !actions.isEmpty else { return }
        _ = try call(.spendUserActions(actions))
    }

    public func retireUserSeals(_ ids: [String]) throws {
        guard !ids.isEmpty else { return }
        _ = try call(.retireUserSeals(ids))
    }

    /// The `.user` seals live and not retired, with what the host kept of each message when it sealed it.
    public func postedUserSeals() throws -> [LeadVaultV2.PostedSeal] {
        guard case .postedUserSeals(let seals) = try call(.postedUserSeals) else { throw Refused("The session host answered something else.") }
        return seals
    }

    /// The `.user` messages `ids` still wait untaken in their lead's inbox: their seals' life starts again.
    public func renewUserSeals(_ ids: [String]) throws {
        guard !ids.isEmpty else { return }
        _ = try call(.renewUserSeals(ids))
    }

    /// The feature plugins the user turned on or off, by id (none: each as its plugin says by default).
    public func plugins() throws -> [String: Bool] {
        guard case .plugins(let plugins) = try call(.plugins) else { throw Refused("The session host answered something else.") }
        return plugins
    }

    /// The external plugins the user added, by id: each one's record (JSON).
    public func externalPlugins() throws -> [String: String] {
        guard case .external(let records) = try call(.externalPlugins) else { throw Refused("The session host answered something else.") }
        return records
    }

    /// Keeps that the user added (`record`) or removed (nil) the external plugin `id`; what is kept now.
    @discardableResult
    public func setExternalPlugin(_ id: String, record: String?) throws -> [String: String] {
        guard case .external(let records) = try call(.setExternalPlugin(id: id, record: record)) else {
            throw Refused("The session host answered something else.")
        }
        return records
    }

    /// When this record began: a host restart starts the vault, and it, over.
    public func recordSince() throws -> Date {
        guard case .since(let at) = try call(.recordSince) else { throw Refused("The session host answered something else.") }
        return Date(timeIntervalSince1970: at)
    }

    /// The plugin requests settled (`<plugin>:<id>`).
    public func settledRequests() throws -> [String] {
        guard case .settled(let keys) = try call(.settledRequests) else { throw Refused("The session host answered something else.") }
        return keys
    }

    /// These plugin requests are settled now.
    /// The open cards' file is of `digest` now (nil: none kept).
    public func keepCards(digest: String?) throws {
        guard case .ok = try call(.keepCards(digest: digest)) else { throw Refused("The session host answered something else.") }
    }

    /// The errands' gate's level and the kept errand cards' digest.
    public func errands() throws -> (level: String, kept: String?, distrusted: Double?) {
        guard case .errands(let level, let kept, let distrusted) = try call(.errands) else { throw Refused("The session host answered something else.") }
        return (level, kept, distrusted)
    }

    /// The user set the errands' gate.
    @discardableResult
    public func setErrands(level: String) throws -> String {
        guard case .errands(let level, _, _) = try call(.setErrands(level: level)) else { throw Refused("The session host answered something else.") }
        return level
    }

    /// The shows' gate's level.
    public func shows() throws -> String {
        guard case .shows(let level) = try call(.shows) else { throw Refused("The session host answered something else.") }
        return level
    }

    /// The user set the shows' gate.
    @discardableResult
    public func setShows(level: String) throws -> String {
        guard case .shows(let level) = try call(.setShows(level: level)) else { throw Refused("The session host answered something else.") }
        return level
    }

    /// The errands' keep can't be trusted: errands are held until the host restarts.
    public func distrustErrands() throws {
        guard case .ok = try call(.distrustErrands) else { throw Refused("The session host answered something else.") }
    }

    /// The open errand cards' file is of `digest` now (nil: none kept).
    public func keepErrands(digest: String?) throws {
        guard case .ok = try call(.keepErrands(digest: digest)) else { throw Refused("The session host answered something else.") }
    }

    /// What a `keepErrands` call came to (the errands design's round 4, the design read's A1): the vault took the digest,
    /// it answered that it didn't, or no answer came back (it may have taken it and lost the reply).
    public enum KeepOutcome: Equatable, Sendable {
        case kept
        case refused(String)
        case unknown(String)
    }

    /// `keepErrands`, its outcome told apart: only the vault's own refusal is one; a call that ends without its answer is
    /// unknown.
    public func keepErrandsOutcome(digest: String?) -> KeepOutcome {
        let reply: LeadVaultV2.Reply
        do { reply = try ask(.keepErrands(digest: digest)) } catch { return .unknown("\(error)") }
        switch reply {
        case .ok: return .kept
        case .refused(let why): return .refused(why)
        default: return .unknown("the session host answered something else")
        }
    }

    /// The open cards' file's digest the vault keeps, nil when none.
    public func keptCards() throws -> String? {
        guard case .cards(let digest) = try call(.keptCards) else { throw Refused("The session host answered something else.") }
        return digest
    }

    /// What a `keptCards` call came to: the vault's answer (its digest, nil when it keeps none), its refusal, or no answer
    /// (the host couldn't be reached or the connection ended first: the digest it keeps isn't known).
    public enum KeptCards: Equatable, Sendable {
        case digest(String?)
        case refused(String)
        case unknown(String)
    }

    /// `keptCards`, its outcome told apart (2026-12-02: a new server's one ask found the host's connection closed, and
    /// the cards were dropped as if the vault had refused their bytes): only an answer says what the vault keeps.
    public func keptCardsOutcome() -> KeptCards {
        let reply: LeadVaultV2.Reply
        do { reply = try ask(.keptCards) } catch let refused as Refused { return .refused(refused.description) } catch { return .unknown("\(error)") }
        switch reply {
        case .cards(let digest): return .digest(digest)
        case .refused(let why): return .refused(why)
        default: return .refused("The session host answered something else.")
        }
    }

    public func settleRequests(_ keys: [String]) throws {
        guard !keys.isEmpty else { return }
        _ = try call(.settleRequests(keys))
    }

    /// The feature plugins' settings the user set, by key (`<plugin>.<name>`).
    public func pluginSettings() throws -> [String: String] {
        guard case .pluginSettings(let settings) = try call(.pluginSettings) else { throw Refused("The session host answered something else.") }
        return settings
    }

    /// Keeps the user's `value` for a plugin's setting `key` (nil: its default); what is kept now.
    @discardableResult
    public func setPluginSetting(_ key: String, to value: String?) throws -> [String: String] {
        guard case .pluginSettings(let settings) = try call(.setPluginSetting(key: key, value: value)) else {
            throw Refused("The session host answered something else.")
        }
        return settings
    }

    /// Keeps that the user turned `id` on or off; what is kept now.
    @discardableResult
    public func setPlugin(_ id: String, on: Bool) throws -> [String: Bool] {
        guard case .plugins(let plugins) = try call(.setPlugin(id: id, on: on)) else { throw Refused("The session host answered something else.") }
        return plugins
    }
}
