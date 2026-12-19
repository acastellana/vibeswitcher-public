import Foundation
import VibeCore

/// What the owner's fingerprint signs (docs/superpowers/specs/2026-12-08-v2-mac-window.md, Rule 2, "what you see is what you
/// sign"): the structured description the node built of an act from **its own** state, which the window's native sheet
/// renders and the Enclave key signs, and which the acting node recomputes from the act it is about to take before it
/// accepts the signature. Portable code (Linux nodes take the same signature once they hold the owner's public key):
/// `Tests/Fixtures/approval-vectors.json` is the format both systems check.
public struct ApprovalItem: Codable, Equatable, Sendable {
    /// The request kind (`config.accept`).
    public var kind: String
    /// SHA-256 (lower-case hex) of the canonical JSON of the arguments the node will run with.
    public var params: String
    /// The node's plain words for what the kind does (`KindSpec.phrase`).
    public var phrase: String
    /// What it covers, in the node's words (the decisive part of today's Touch ID dialog, unabridged up to `ApprovalDescription.cardRoom`).
    public var card: String
    /// The context the node adds (the project, what it touches), or empty.
    public var context: String
    /// The rules this act loosens, in words; each is shown in amber. Empty for an act that loosens none.
    public var loosens: [String]
    /// Text an agent wrote (a lead's reason, a worker's question), shown apart under "the lead says". Never merged with the node's words.
    public var agentText: [String]
    /// For an act that installs or runs a build, accepts held config or hooks, or pushes: the SHA-256 of the exact content it takes, which the acting
    /// node computed itself (`ApprovalContent`). Absent (not `null`) for every other act.
    public var content: ApprovalContent?

    public init(kind: String, params: String, phrase: String, card: String, context: String = "", loosens: [String] = [], agentText: [String] = [],
                content: ApprovalContent? = nil) {
        self.content = content
        self.kind = kind
        self.params = params
        self.phrase = phrase
        self.card = card
        self.context = context
        self.loosens = loosens
        self.agentText = agentText
    }
}

public struct ApprovalDescription: Codable, Equatable, Sendable {
    /// The most characters of one item's card or context a description carries; more is cut by the node and `summarised` says so.
    public static let cardRoom = 1_200
    /// How long a description is good, in milliseconds.
    public static let life = 90_000
    public static let scheme = "vibeswitcher-approval-v1"

    /// The node (`NodeIds.node`) and machine that will act: an acting node refuses a description for another.
    public var node: String
    public var machine: String
    /// The project the act is about, when it names one.
    public var project: String?
    /// The acts, in order: one, or the owner's several selected together under one fingerprint (each acting node checks its own).
    public var items: [ApprovalItem]
    /// True when the node cut a card to fit (`cardRoom`): the sheet says "summarised by the node".
    public var summarised: Bool
    /// The node's, 128 bits, base64url: one use.
    public var nonce: String
    /// Epoch milliseconds.
    public var expires: Int

    public init(node: String, machine: String, project: String? = nil, items: [ApprovalItem], summarised: Bool = false, nonce: String, expires: Int) {
        self.node = node
        self.machine = machine
        self.project = project
        self.items = items
        self.summarised = summarised
        self.nonce = nonce
        self.expires = expires
    }
}

public enum ApprovalSignature {
    /// The canonical JSON of `value`: keys sorted, no escaped slashes, UTF-8.
    public static func canonical<T: Encodable>(_ value: T) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)) ?? Data()
    }

    /// The bytes the owner's key signs: the scheme's name, a newline, the canonical description.
    public static func message(_ description: ApprovalDescription) -> Data {
        Data((ApprovalDescription.scheme + "\n").utf8) + canonical(description)
    }

    /// SHA-256 of `message`, lower-case hex: the description's digest, what the sheet shows beside the buttons.
    public static func digest(_ description: ApprovalDescription) -> String { hex(Data(SHA256.hash(data: message(description)))) }

    /// SHA-256 of the canonical JSON of a request's arguments, lower-case hex: an item's `params`.
    public static func paramsDigest(_ args: [String: NodeWire.Value]?) -> String { hex(Data(SHA256.hash(data: canonical(args ?? [:])))) }

    /// Whether `signature` (raw, r then s, 64 bytes) by the P-256 public key `publicKey` (X9.63, 65 bytes) signs exactly `expected`:
    /// the description the acting node recomputed. Any other description (another node, kind, parameters, text, nonce or time)
    /// is another message and fails here.
    public static func verify(publicKey: Data, signature: Data, expected: ApprovalDescription) -> Bool {
        guard let key = try? P256.Signing.PublicKey(x963Representation: publicKey), let sig = try? P256.Signing.ECDSASignature(rawRepresentation: signature) else { return false }
        return key.isValidSignature(sig, for: message(expected))
    }

    static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
}

/// Which acts the owner's fingerprint covers (Rule 4). (a) needs none: viewing, talking to a lead, answering its question and
/// ending what runs. (b): anything that installs or runs new code, loosens a rule, accepts a changed config or hooks, moves a base,
/// or pushes, and a pairing: the native sheet and the fingerprint. A kind in neither is (b): a kind added later is signed until
/// someone decides otherwise (`ApprovalTiersTests` fails until it is placed).
public enum ApprovalTiers {
    public enum Tier: Equatable, Sendable { case free, signed }

    /// (a) No fingerprint.
    public static let free: Set<String> = [
        "tell", "tell.retract", "send", "answer", "answer.replace", "session.reply", "session.new", "session.end", "session.rename",
        "session.pause", "session.resume", "session.reopen", "session.close-shells", "hold", "stop", "lead.end", "push.decline",
        "errand.decline", "errand.mute", "web.revoke", "readers.close", "prompt-audit", "journal.ack",
    ]

    /// (b) A native sheet and the fingerprint.
    public static let signed: Set<String> = [
        "config.accept", "base.accept", "base.keep", "hooks.install", "hooks.remove", "push", "approve", "set", "lead", "presets.edit",
        "project.new", "plugin.add", "plugin.on", "plugin.off", "plugin.remove", "errand.answer", "update", "build.pending", "build.switch",
        "build.seal", "build.installed", "claude.autoupdate", "web.open", "web.confirm", "web.passkey.add", "web.passkey.forget",
        "web.typing.on", "window.pair",
    ]

    public static func tier(_ kind: String) -> Tier { free.contains(kind) ? .free : .signed }

    /// The acts whose description carries a SHA-256 of the content they take (`ApprovalContent`): they install or run a build, accept held
    /// config or hooks, or push. One the node can't compute a digest for is not described, so nothing is asked (`Requests.windowContent`).
    public static let bound: Set<String> = ["update", "build.pending", "build.switch", "build.seal", "build.installed", "config.accept", "hooks.install", "push", "approve"]

    /// The rules an act loosens, in the words the sheet shows in amber. The node's own table, judged from the kind and the arguments it
    /// will run with, never from the page's words.
    public static func loosens(_ kind: String, _ args: [String: NodeWire.Value]) -> [String] {
        switch kind {
        case "hooks.install": return ["Installs hooks that run inside every session."]
        case "plugin.add": return ["Adds a plugin: code that runs on this node."]
        case "plugin.on": return ["Turns a plugin on: its code runs on this node."]
        case "config.accept": return ["Accepts a changed watched file: its new content is what runs from now on."]
        case "base.accept": return ["Accepts a moved base branch: later work builds on it."]
        case "base.keep": return ["Keeps a moved base as it is."]
        case "push": return ["Pushes work to a remote: it leaves this Mac."]
        case "update", "build.pending", "build.switch", "build.seal", "build.installed": return ["Installs or switches the node's own code."]
        case "claude.autoupdate": return ["Lets the Claude program update itself."]
        case "web.open", "web.confirm", "web.passkey.add", "web.typing.on": return ["Widens what a page may do as you."]
        case "presets.edit": return ["Changes the commands a new session starts with."]
        case "lead": return ["Starts a lead: an agent that runs commands in a project."]
        case "set":
            let key = args["key"]?.string ?? ""
            return ["policy", "floor_", "web_acts", "web_pairing", "window_app", "approval"].contains(where: { key.hasPrefix($0) }) ? ["Changes a rule: \(ConfigSeal.inert(key, limit: 40))."] : []
        default: return []
        }
    }
}

extension ApprovalDescription {
    /// The sheet's first line, which is also the first line of the Enclave's own dialog: what happens, in the node's plain words,
    /// and where. Both are built from this one value, so they never differ.
    public var headline: String {
        let where_ = ConfigSeal.inert(machine, limit: 60)
        guard let first = items.first else { return "Approve on \(where_)" }
        if items.count == 1 { return "Approve: \(ConfigSeal.inert(first.phrase, limit: 100)) on \(where_)" }
        return "Approve \(items.count) acts on \(where_)"
    }

    /// The reason lines the Enclave's dialog shows: the headline, then what each act covers (the node's words, cut to fit a dialog), and
    /// under an act that binds content the digest shortened, as the sheet shows it.
    public var reasonLines: [String] {
        [headline] + items.prefix(3).flatMap { item -> [String] in
            ["• " + ConfigSeal.inert(item.card, limit: 110)] + (item.content.map { ["  content sha256 " + $0.short] } ?? [])
        }
    }
}
