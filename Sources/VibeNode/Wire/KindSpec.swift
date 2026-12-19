import Foundation

/// Every request kind, declared once (the architecture review's row 1): its name, who may send it, whether it changes
/// state, what serves it, and its typed arguments and result. The server's lists are views of this table, not lists of
/// their own: who may send a kind (`NodeWire.kinds`), the user's-voice kinds that change nothing (`changesNothing`,
/// `changesState`), the kinds this server takes (`NodeWire.taken`), the live hub's (`LiveHub.kinds`), the terminal's
/// (`NodeLive.terminalKinds`), the typed kinds the command line asks and sends (`WireKinds.typed`, `changes`,
/// `leftOut`), and the kinds table of docs/guide/v2-architecture.md (`KindsTable`). A kind is one entry here, and an
/// entry with a field left out doesn't compile (`KindSpec.init` has no defaults).
///
/// The table's order is the order the server lists kinds in (`NodeWire.taken`, a page's `hello.kinds`).
public struct KindSpec: Sendable {
    /// What a kind does, as the voice rule counts it (EN-D5: a user's-voice kind that changes state needs its typed
    /// word; a page's that does is a draft or a terminal's).
    public enum Effect: Sendable, Equatable {
        /// Changes nothing a person decides on: a read, or a user's-voice request that only makes the card or the list
        /// the next request takes.
        case read
        /// Changes state.
        case change
        /// A lead's tool server's post of its own question (sealed by the host as the lead's, EN-D10): it changes the
        /// cards, but under the post's seal, not the user's voice; `changesState` is false for it, as it always was.
        case toolPost
    }

    /// What answers a kind: `Requests` (its `act`, `questionPost` or `draft`, by who sends it), the live hub, or the
    /// terminal relay (a page's, on a server that opens terminals).
    public enum Server: Sendable, Equatable {
        case requests
        case hub
        case terminalRelay
    }

    /// A kind's typed arguments and result (`WireKind`), or why it has none here: a shape a page or a tool server sends,
    /// which `WireSchema` checks (`page`), or a kind the command line uses that isn't typed yet (`notYet`).
    public enum Wire: Sendable {
        case typed(any WireKind.Type)
        case page(String)
        case notYet(String)
    }

    /// Whether the vault records a kind before it acts (EN-D11: every state-changing user's-voice kind, and `start`),
    /// and if so all that goes with it; a kind that isn't recorded may still have a phrase for the Mac's dialog (a read
    /// in the user's voice, which asks no dialog).
    public enum Voiced: Sendable {
        case notRecorded(phrase: String?)
        case recorded(Recorded)
    }

    /// What a recorded kind declares: every field required (`Recorded.init` has no defaults).
    public struct Recorded: Sendable {
        /// The keys it takes (`RequestArguments` refuses any other, naming it): its typed arguments' (`WireArgs.keys`), or
        /// listed for a kind not typed yet.
        public enum Arguments: Sendable {
            case ofType
            case keys(Set<String>)
        }

        /// The keys the Mac's approval dialog takes (`Requests.approvalArguments`): the kind's arguments, some left out
        /// (one only `approve`'s batch sets) or one more (asked for the dialog's text).
        public enum Dialog: Sendable {
            case asArguments
            case argumentsWithout(Set<String>)
            case argumentsWith(Set<String>)
        }

        public let arguments: Arguments
        /// Its retry (`Requests.RetryRule`): whether the vault's record keeps its result for a retry (none with a secret
        /// in it), and whether a retry begun with no outcome is done again (only what leaves things as one does).
        public let keepsResult: Bool
        public let rerun: Bool
        /// It acts on a card, whose code (EN-D5), typed by the user, is checked first.
        public let carded: Bool
        /// It may be an item of `approve`'s batch (one code for several plain accepts).
        public let batch: Bool
        /// What it does, after "<program> is trying to " in the Mac's dialog (`ApprovalVoice.action`).
        public let phrase: String
        public let dialog: Dialog

        public init(arguments: Arguments, keepsResult: Bool, rerun: Bool, carded: Bool, batch: Bool, phrase: String, dialog: Dialog) {
            self.arguments = arguments
            self.keepsResult = keepsResult
            self.rerun = rerun
            self.carded = carded
            self.batch = batch
            self.phrase = phrase
            self.dialog = dialog
        }
    }

    /// Whether an acting page may send a user's-voice kind (acting from the page, the web UI design's step 2: `web_acts`
    /// on, a loopback page paired while it is): each user's kind says, and why when it may not; another kind's sender
    /// says who sends it, a page or not.
    public enum Page: Sendable, Equatable {
        case bySender
        case acts
        /// The terminal's alone even then: why.
        case terminalOnly(String)
    }

    public let name: String
    public let sender: NodeWire.Voice
    public let effect: Effect
    public let servedBy: Server
    public let page: Page
    public let wire: Wire
    public let voiced: Voiced

    /// Every field required: a kind can't be added with one left to a default.
    public init(_ name: String, sender: NodeWire.Voice, effect: Effect, servedBy: Server, page: Page, wire: Wire, voiced: Voiced) {
        self.name = name
        self.sender = sender
        self.effect = effect
        self.servedBy = servedBy
        self.page = page
        self.wire = wire
        self.voiced = voiced
    }

    /// Its record's declaration, when it is recorded.
    public var recorded: Recorded? { if case .recorded(let recorded) = voiced { return recorded } else { return nil } }

    /// Its phrase for the Mac's dialog, when it has one.
    public var phrase: String? {
        switch voiced {
        case .recorded(let recorded): return recorded.phrase
        case .notRecorded(let phrase): return phrase
        }
    }

    /// The keys a recorded kind takes; nil for one that isn't recorded (a read's arguments aren't checked so), but a
    /// user's typed state change the vault doesn't record (`web.typing.on`), whose keys are its type's as ever.
    public var arguments: Set<String>? {
        guard let recorded else {
            guard sender == .user, effect == .change, let type = typed as? any WireChangeKind.Type else { return nil }
            return Self.keys(of: type)
        }
        switch recorded.arguments {
        case .keys(let keys): return keys
        case .ofType:
            guard let type = typed as? any WireChangeKind.Type else { return [] }
            return Self.keys(of: type)
        }
    }

    private static func keys<K: WireChangeKind>(of _: K.Type) -> Set<String> { K.Args.keys }

    /// The keys the Mac's dialog takes for it; nil for one with no dialog.
    public var dialogArguments: Set<String>? {
        guard let recorded, let arguments else { return nil }
        switch recorded.dialog {
        case .asArguments: return arguments
        case .argumentsWithout(let without): return arguments.subtracting(without)
        case .argumentsWith(let more): return arguments.union(more)
        }
    }

    /// Its wire type, when it has one.
    public var typed: (any WireKind.Type)? { if case .typed(let type) = wire { return type } else { return nil } }

    /// Whether it changes state (`NodeWire.changesState`).
    public var changesState: Bool { effect == .change }

    private static let page = Wire.page("a page's: WireSchema checks it")
    private static let pageRead = Wire.page("a page's read: WireSchema checks it")
    private static let live = Wire.page("the live protocol's (the live wire contract): WireSchema checks it")
    private static let post = Wire.page("the lead's tool server's post (QuestionPost)")
    private static let plugins = Wire.notYet("the external plugins' (the plugins lane's, to follow the pattern)")
    private static let errands = Wire.notYet("an errand's filer's (vs-errand, the errands design's slice 1): the host's stamp in it")
    private static let errandCardsRead = Wire.notYet("the user's errand cards (vibeswitcher errands; a reading page follows errandCards): not typed yet")
    private static let errandActs = Wire.notYet("the user's errand acts (vibeswitcher errand, an acting page's): not typed yet")
    private static let shows = Wire.notYet("a show's filer's (vs-show, the errands design's slice 1a): the host's show stamp in it")
    private static let showsRead = Wire.notYet("the shows the user sees (vibeswitcher shows; a reading page follows shows): not typed yet")

    /// The table.
    public static let all: [KindSpec] = [
        KindSpec("status", sender: .anyone, effect: .read, servedBy: .requests, page: .bySender, wire: .typed(WireKinds.Status.self),
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("start", sender: .user, effect: .read, servedBy: .requests, page: .terminalOnly("it starts a node, which no page's server is before it"), wire: .typed(WireKinds.Start.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: true, carded: false, batch: false, phrase: "start your VibeSwitcher node", dialog: .asArguments))),
        KindSpec("stop", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.Stop.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: false, carded: false, batch: false, phrase: "stop your VibeSwitcher node", dialog: .asArguments))),
        KindSpec("lead", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.Lead.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: false, carded: false, batch: false, phrase: "start a project's lead for you", dialog: .asArguments))),
        // One project's lead and team ended, the node and the other projects' leads running (the move-over runbook's
        // "Back to v1", 2026-12-01): the terminal's alone, as `stop` would be if a page's token could end a whole project.
        KindSpec("lead.end", sender: .user, effect: .change, servedBy: .requests,
                 page: .terminalOnly("it ends a project's lead and its team, which a page's token never does"), wire: .typed(WireKinds.LeadEnd.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: true, carded: false, batch: false, phrase: "end a project's lead and its team", dialog: .asArguments))),
        // A new project (the no-terminal inventory's C1): its folder, repository and first commit, then its lead; `lead`'s
        // rule, the kind that starts a project's lead for the user (a page's that acts, recorded, never done again).
        KindSpec("project.new", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.ProjectNew.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: false, carded: false, batch: false, phrase: "make a new project and start its lead for you", dialog: .asArguments))),
        KindSpec("questions", sender: .anyone, effect: .read, servedBy: .requests, page: .bySender, wire: .typed(WireKinds.Questions.self),
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("draft", sender: .webDraft, effect: .change, servedBy: .requests, page: .bySender, wire: page,
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("draft.clear", sender: .webDraft, effect: .change, servedBy: .requests, page: .bySender, wire: page,
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("answer", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.Answer.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: false, carded: true, batch: false, phrase: "answer a lead's question for you", dialog: .asArguments))),
        KindSpec("answer.replace", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.AnswerReplace.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: false, carded: true, batch: false, phrase: "change your answer before the lead has it", dialog: .asArguments))),
        KindSpec("hold", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.Hold.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: false, carded: true, batch: false, phrase: "hold a lead's question for you", dialog: .asArguments))),
        KindSpec("config.held", sender: .user, effect: .read, servedBy: .requests, page: .acts, wire: .typed(WireKinds.ConfigHeld.self),
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("config.accept", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.ConfigAccept.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: false, carded: true, batch: true, phrase: "accept a change to a watched file", dialog: .argumentsWithout(["batch"])))),
        KindSpec("base.show", sender: .user, effect: .read, servedBy: .requests, page: .acts, wire: .typed(WireKinds.BaseShow.self),
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("base.accept", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.BaseAccept.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: false, carded: true, batch: true, phrase: "accept a moved base branch", dialog: .asArguments))),
        KindSpec("base.keep", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.BaseKeep.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: false, carded: true, batch: false, phrase: "keep a base branch where it was", dialog: .asArguments))),
        KindSpec("question.post", sender: .leadToolServer, effect: .toolPost, servedBy: .requests, page: .bySender, wire: post,
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("question.revise", sender: .leadToolServer, effect: .toolPost, servedBy: .requests, page: .bySender, wire: post,
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("question.withdraw", sender: .leadToolServer, effect: .toolPost, servedBy: .requests, page: .bySender, wire: post,
                 voiced: .notRecorded(phrase: nil)),
        // The lead's answer to the user (`NodeReplyPost`, 2026-12-05), sealed as a question's post.
        KindSpec("reply.post", sender: .leadToolServer, effect: .toolPost, servedBy: .requests, page: .bySender, wire: post,
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("hooks.install", sender: .user, effect: .change, servedBy: .requests, page: .terminalOnly("it writes the agents' own settings (~/.claude, ~/.codex), which outlive any page's token"), wire: .typed(WireKinds.HooksInstall.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: true, carded: false, batch: true, phrase: "install VibeSwitcher's hooks", dialog: .asArguments))),
        KindSpec("hooks.remove", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.HooksRemove.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: true, carded: false, batch: false, phrase: "remove VibeSwitcher's hooks", dialog: .asArguments))),
        KindSpec("build.switch", sender: .user, effect: .change, servedBy: .requests, page: .terminalOnly("it runs another commit's code as the node: a page's token would choose the code that judges it"), wire: .typed(WireKinds.BuildSwitch.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: false, carded: false, batch: false, phrase: "switch your node to another build", dialog: .asArguments))),
        KindSpec("build.seal", sender: .user, effect: .change, servedBy: .requests, page: .terminalOnly("it seals the unit that starts the node's build: only the switch's own code, from a terminal, may"), wire: .typed(WireKinds.BuildSeal.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: false, carded: false, batch: false, phrase: "accept the node's unit naming the build you switched to", dialog: .asArguments))),
        KindSpec("build.pending", sender: .user, effect: .change, servedBy: .requests, page: .terminalOnly("it approves running another commit's code as the node: a page's token would choose the code that judges it"), wire: .typed(WireKinds.BuildPending.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: false, carded: false, batch: false, phrase: "switch your node to another build at its next quiet moment", dialog: .asArguments))),
        KindSpec("build.installed", sender: .user, effect: .change, servedBy: .requests, page: .terminalOnly("it records the builds folder as an install left it: only the install's own command line, under its approval, may"), wire: .typed(WireKinds.BuildInstalled.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: false, carded: false, batch: false, phrase: "record the build you installed", dialog: .asArguments))),
        // G3 (D1, D2): `vibeswitcher update` and `rollback` up to the handover, done by the server (`UpdateRequest`): a guarded change, no page's until slices 14–15.
        KindSpec("update", sender: .user, effect: .change, servedBy: .requests, page: .terminalOnly("a guarded change: it installs and runs another commit's code as the node, and no page makes one until each asks a biometric of its own (device keys, slices 14 and 15)"), wire: .typed(WireKinds.Update.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: false, carded: false, batch: false, phrase: "install another build and switch your node to it", dialog: .asArguments))),
        KindSpec("subscribe", sender: .anyone, effect: .read, servedBy: .hub, page: .bySender, wire: live,
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("unsubscribe", sender: .anyone, effect: .read, servedBy: .hub, page: .bySender, wire: live,
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("web.open", sender: .user, effect: .change, servedBy: .requests, page: .terminalOnly("it pairs a page or opens the tailnet's: a page would widen its own reach"), wire: .typed(WireKinds.WebOpen.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: false, rerun: false, carded: false, batch: false, phrase: "open the web page to a device", dialog: .asArguments))),
        KindSpec("web.revoke", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.WebRevoke.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: true, carded: false, batch: false, phrase: "revoke a device's web access", dialog: .asArguments))),
        // The level `confirm`'s passkeys: registered and forgotten from a terminal only; a confirmed page's challenge
        // for an act and its registration's answer.
        KindSpec("web.passkey", sender: .user, effect: .read, servedBy: .requests, page: .terminalOnly("it asks a page to register a passkey: a page would choose its own"),
                 wire: .typed(WireKinds.WebPasskey.self), voiced: .notRecorded(phrase: nil)),
        KindSpec("web.passkey.add", sender: .user, effect: .change, servedBy: .requests, page: .terminalOnly("it keeps a passkey that approves acts as you"),
                 wire: .typed(WireKinds.WebPasskeyAdd.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: false, carded: false, batch: false, phrase: "add a passkey for acting from the page", dialog: .asArguments))),
        // The Mac window's pairing (docs/superpowers/specs/2026-12-08-v2-mac-window.md): the node asks the person itself, the
        // window's key kept as a lasting key marked `window`; never a page's (a page would pair its own key).
        KindSpec("window.pair", sender: .user, effect: .change, servedBy: .requests, page: .terminalOnly("it keeps a key that acts as you: the window pairs itself, a page would pair its own"),
                 wire: .typed(WireKinds.WindowPair.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: false, carded: false, batch: false, phrase: "pair this Mac's Vibe Node window", dialog: .asArguments))),
        // The Mac window's signed approvals: the descriptions the node holds for the owner's sheet, and the owner's signature (or a
        // decline). Reads of the node's own state and the signature's check: the signature, not the sender, is the credential.
        KindSpec("approval.pending", sender: .anyone, effect: .read, servedBy: .requests, page: .bySender,
                 wire: Wire.notYet("the Mac window's: it reads the node's descriptions directly (spec 2026-12-08-v2-mac-window)"),
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("approval.give", sender: .anyone, effect: .read, servedBy: .requests, page: .bySender,
                 wire: Wire.notYet("the Mac window's: it gives its signature directly (spec 2026-12-08-v2-mac-window)"),
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("web.passkey.forget", sender: .user, effect: .change, servedBy: .requests, page: .terminalOnly("it forgets a passkey"),
                 wire: .typed(WireKinds.WebPasskeyForget.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: true, carded: false, batch: false, phrase: "forget a passkey for acting from the page", dialog: .asArguments))),
        KindSpec("act.challenge", sender: .webPaired, effect: .read, servedBy: .requests, page: .bySender, wire: page, voiced: .notRecorded(phrase: nil)),
        KindSpec("passkey.ask", sender: .webPaired, effect: .read, servedBy: .requests, page: .bySender, wire: page, voiced: .notRecorded(phrase: nil)),
        KindSpec("passkey.registered", sender: .webPaired, effect: .read, servedBy: .requests, page: .bySender, wire: page, voiced: .notRecorded(phrase: nil)),
        // `web_pairing lasting`: the key a page confirmed with lasting words keeps (once, on that connection: the user's
        // voice was the confirmation's).
        KindSpec("web.lasting", sender: .webPaired, effect: .read, servedBy: .requests, page: .bySender, wire: page, voiced: .notRecorded(phrase: nil)),
        // A page's pairing, confirmed in the terminal that made its address (the acting review's fix A): never a page's.
        KindSpec("web.pairing", sender: .user, effect: .read, servedBy: .requests, page: .terminalOnly("it is the terminal's side of a pairing"),
                 wire: .typed(WireKinds.WebPairing.self), voiced: .notRecorded(phrase: nil)),
        KindSpec("web.confirm", sender: .user, effect: .change, servedBy: .requests, page: .terminalOnly("it pairs a page: a page would pair itself"),
                 wire: .typed(WireKinds.WebConfirm.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: false, carded: false, batch: false, phrase: "confirm a web page's pairing", dialog: .asArguments))),
        // Typing from the page, phase 1 (the v2 design's section): a switch in the node's memory, off at every start, which
        // only a terminal sets. Neither kind is recorded in the vault nor journaled: a record of it would be the stored
        // state phase 1 does without. `on` is a state change (the typed code, the Mac's dialog); `off` takes the voice
        // alone and can only turn off.
        KindSpec("web.typing.on", sender: .user, effect: .change, servedBy: .requests, page: .terminalOnly("it lets this machine's page type into your terminals: a page would widen its own reach"),
                 wire: .typed(WireKinds.WebTypingOn.self), voiced: .notRecorded(phrase: "let this machine's page type into your terminals")),
        KindSpec("web.typing.off", sender: .user, effect: .read, servedBy: .requests, page: .terminalOnly("it is the terminal's switch"),
                 wire: .typed(WireKinds.WebTypingOff.self), voiced: .notRecorded(phrase: nil)),
        KindSpec("chat.page", sender: .anyone, effect: .read, servedBy: .hub, page: .bySender, wire: live,
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("tell", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.Tell.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: false, carded: false, batch: false, phrase: "tell a lead something for you", dialog: .asArguments))),
        KindSpec("tell.retract", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.TellRetract.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: false, carded: false, batch: false, phrase: "take back a message before the lead has it", dialog: .asArguments))),
        KindSpec("board", sender: .anyone, effect: .read, servedBy: .requests, page: .bySender, wire: .typed(WireKinds.Board.self),
                 voiced: .notRecorded(phrase: nil)),
        // A finished session seen (the parity gaps of 2026-11-19): it changes nothing but the seen mark, so no voice.
        KindSpec("seen", sender: .anyone, effect: .read, servedBy: .requests, page: .bySender, wire: pageRead,
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("send", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.Send.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: false, carded: false, batch: false, phrase: "type into a session for you", dialog: .asArguments))),
        KindSpec("session.new", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.SessionNew.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: false, carded: false, batch: false, phrase: "start a session for you", dialog: .argumentsWith(["values"])))),
        KindSpec("session.end", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.SessionEnd.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: true, carded: false, batch: false, phrase: "end a session", dialog: .asArguments))),
        KindSpec("session.reply", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.SessionReply.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: false, carded: false, batch: false, phrase: "answer a session's question for you", dialog: .asArguments))),
        KindSpec("session.draft", sender: .webDraft, effect: .change, servedBy: .requests, page: .bySender, wire: page,
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("session.draft.clear", sender: .webDraft, effect: .change, servedBy: .requests, page: .bySender, wire: page,
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("session.presets", sender: .anyone, effect: .read, servedBy: .requests, page: .bySender, wire: .typed(WireKinds.Presets.self),
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("session.complete", sender: .anyone, effect: .read, servedBy: .requests, page: .bySender, wire: pageRead,
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("session.attach", sender: .webDraft, effect: .change, servedBy: .requests, page: .bySender, wire: page,
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("session.usage", sender: .anyone, effect: .read, servedBy: .hub, page: .bySender, wire: live,
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("chat.image", sender: .anyone, effect: .read, servedBy: .hub, page: .bySender, wire: live,
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("stats", sender: .anyone, effect: .read, servedBy: .requests, page: .bySender, wire: .typed(WireKinds.Stats.self),
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("session.ports", sender: .anyone, effect: .read, servedBy: .requests, page: .bySender, wire: pageRead,
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("board.task", sender: .anyone, effect: .read, servedBy: .requests, page: .bySender, wire: pageRead,
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("board.image", sender: .anyone, effect: .read, servedBy: .requests, page: .bySender, wire: pageRead,
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("settings", sender: .anyone, effect: .read, servedBy: .requests, page: .bySender, wire: .typed(WireKinds.Settings.self),
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("set", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.SetSetting.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: true, carded: false, batch: false, phrase: "change a VibeSwitcher setting", dialog: .asArguments))),
        KindSpec("push", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.Push.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: false, carded: false, batch: false, phrase: "push a lead's branch for you", dialog: .asArguments))),
        KindSpec("push.decline", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.PushDecline.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: true, carded: false, batch: false, phrase: "decline a lead's push", dialog: .asArguments))),
        KindSpec("session.reopen", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.SessionReopen.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: false, carded: false, batch: false, phrase: "reopen your sessions after a restart", dialog: .asArguments))),
        // Between leads: a read, but the projects' private record of their leads' messages, so never a session's.
        KindSpec("mail", sender: .webRead, effect: .read, servedBy: .requests, page: .bySender, wire: .typed(WireKinds.Mail.self),
                 voiced: .notRecorded(phrase: nil)),
        // The user's other devices as this node's Tailscale names them, for the Network page's links (the seamless
        // design's part 3): the user's own (a device list), so never a session's process; read from no other node.
        KindSpec("network.peers", sender: .webRead, effect: .read, servedBy: .requests, page: .bySender, wire: .typed(WireKinds.NetworkPeers.self),
                 voiced: .notRecorded(phrase: nil)),
        // This node › Reading from your devices (the seamless design's slice 6). The state: the user's own read, the
        // node's own page's alone among pages (`Principal.loopbackKinds`), never a session's, never a serve reader's.
        KindSpec("readers.state", sender: .webRead, effect: .read, servedBy: .requests, page: .bySender, wire: .typed(WireKinds.ReadersState.self),
                 voiced: .notRecorded(phrase: nil)),
        // Stop reading from this device, Turn off: the user's voice, recorded; done again on a retry (a closing twice
        // is one closing). No reopening kind exists: that is root's helper's.
        KindSpec("readers.close", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.ReadersClose.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: true, carded: false, batch: false, phrase: "stop your other devices reading this node", dialog: .asArguments))),
        KindSpec("prompt-audit", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.PromptAudit.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: true, carded: false, batch: false, phrase: "change a project's prompt-audit reminder", dialog: .asArguments))),
        KindSpec("session.rename", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.SessionRename.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: true, carded: false, batch: false, phrase: "rename a session", dialog: .asArguments))),
        KindSpec("session.pause", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.SessionPause.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: true, carded: false, batch: false, phrase: "pause a session's reminders", dialog: .asArguments))),
        KindSpec("session.resume", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.SessionResume.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: true, carded: false, batch: false, phrase: "resume an ended session", dialog: .asArguments))),
        KindSpec("shells", sender: .user, effect: .read, servedBy: .requests, page: .acts, wire: .typed(WireKinds.Shells.self),
                 voiced: .notRecorded(phrase: nil)),
        // The sub-folders of one folder of the node's home, for the page's folder picker (the v2 design's "Browsing the
        // node's folders"): a read of the user's own, as `shells` is. A terminal's, or a page's that acts; never a page
        // that only reads (the tailnet's, the phone's), nor a session's process.
        KindSpec("folder.list", sender: .user, effect: .read, servedBy: .requests, page: .acts, wire: .typed(WireKinds.FolderList.self),
                 voiced: .notRecorded(phrase: "list the folders in a folder of your home")),
        KindSpec("session.close-shells", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.CloseShells.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: true, carded: false, batch: false, phrase: "close finished shells", dialog: .argumentsWith(["folder"])))),
        KindSpec("presets.edit", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.PresetsEdit.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: false, carded: false, batch: false, phrase: "edit your launch presets", dialog: .asArguments))),
        // The folders Claude Code and Codex know, the user's other projects among them: never a session's.
        KindSpec("recent", sender: .webRead, effect: .read, servedBy: .requests, page: .bySender, wire: pageRead,
                 voiced: .notRecorded(phrase: nil)),
        // Brief me: a read of the user's own, which may ask the summaries' model: never a session's.
        KindSpec("brief", sender: .webRead, effect: .read, servedBy: .requests, page: .bySender, wire: .typed(WireKinds.Brief.self),
                 voiced: .notRecorded(phrase: nil)),
        // The node's logs, masked as `vibeswitcher logs` masks them (the no-terminal inventory's C8): a read of the
        // user's, which names every project's sessions and who asked for them: never a session's.
        KindSpec("logs", sender: .webRead, effect: .read, servedBy: .requests, page: .bySender, wire: .typed(WireKinds.Logs.self),
                 voiced: .notRecorded(phrase: nil)),
        // Check for Updates now: it asks GitHub and keeps only its answer; the user's, never a session's or a page's.
        KindSpec("update.check", sender: .user, effect: .read, servedBy: .requests, page: .acts, wire: .typed(WireKinds.UpdateCheck.self),
                 voiced: .notRecorded(phrase: nil)),
        // G3 (C9, N6): the journal's acknowledgment, recorded in the vault as the user's (`JournalAckRequest`): the server writes no journal entry and clears no journal mark (`status --ack` in a terminal does until slices 14–15 change the reader); approved at the Mac's dialog it clears the host restart's line (the owner's report of 2026-12-08); a guarded change, no page's until then.
        KindSpec("journal.ack", sender: .user, effect: .change, servedBy: .requests, page: .terminalOnly("a guarded change: it records that you have seen the starts and requests nobody explained (the marks stay until vibeswitcher status --ack in a terminal: on the Mac, approved at its Touch ID dialog, it clears the node's restart line), and no page makes one until each asks a biometric of its own (device keys, slices 14 and 15)"), wire: .typed(WireKinds.JournalAck.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: true, carded: false, batch: false, phrase: "acknowledge the starts, stops and restarts the journal shows", dialog: .asArguments))),
        // G3 (E8, N8): Claude Code's self-update switch in its own settings (`ClaudeAutoUpdate`): a guarded change, no page's until slices 14–15.
        KindSpec("claude.autoupdate", sender: .user, effect: .change, servedBy: .requests, page: .terminalOnly("a guarded change: it writes an agent's own settings (~/.claude), as hooks.install does, and no page makes one until each asks a biometric of its own (device keys, slices 14 and 15)"), wire: .typed(WireKinds.ClaudeAutoUpdateSwitch.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: true, carded: false, batch: false, phrase: "turn Claude Code's self-update on or off", dialog: .asArguments))),
        KindSpec("approve.list", sender: .user, effect: .read, servedBy: .requests, page: .acts, wire: .typed(WireKinds.ApproveList.self),
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("approve", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.Approve.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: false, carded: false, batch: false, phrase: "accept the batch you listed", dialog: .asArguments))),
        KindSpec("plugin.list", sender: .anyone, effect: .read, servedBy: .requests, page: .bySender, wire: .typed(WireKinds.PluginList.self),
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("plugin.on", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.PluginOn.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: true, carded: false, batch: false, phrase: "turn a plugin on for this node", dialog: .asArguments))),
        KindSpec("plugin.off", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: .typed(WireKinds.PluginOff.self),
                 voiced: .recorded(.init(arguments: .ofType, keepsResult: true, rerun: true, carded: false, batch: false, phrase: "turn a plugin off for this node", dialog: .asArguments))),
        // External plugins: what an add shows a read of the user's; add and remove the user's voice; an agent's vs-ask
        // files through its tool server (the host stamps it there), never a page (`WebAccess` refuses it by name).
        KindSpec("plugin.inspect", sender: .user, effect: .read, servedBy: .requests, page: .terminalOnly("what an add shows, and adding is the terminal's"), wire: plugins,
                 voiced: .notRecorded(phrase: "read a plugin's folder")),
        KindSpec("plugin.add", sender: .user, effect: .change, servedBy: .requests, page: .terminalOnly("it adds a program that runs outside the record, and stays"), wire: plugins,
                 voiced: .recorded(.init(arguments: .keys(["folder", "manifest", "program"]), keepsResult: true, rerun: false, carded: false, batch: false, phrase: "add a program as a plugin of this node", dialog: .asArguments))),
        KindSpec("plugin.remove", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: plugins,
                 voiced: .recorded(.init(arguments: .keys(["plugin"]), keepsResult: true, rerun: true, carded: false, batch: false, phrase: "remove a plugin from this node", dialog: .asArguments))),
        KindSpec("plugin.file", sender: .anyone, effect: .read, servedBy: .requests, page: .bySender, wire: plugins,
                 voiced: .notRecorded(phrase: nil)),
        // Errands (the errands design's slice 1): a session's ask of the user, filed with the host's stamp (the stamp is the
        // authority, as plugin.file's); asked after and cancelled with a fresh stamp; the user's errand cards a private read;
        // drafts a page's, in memory; the user's acts recorded, with their own check (`errandRefusal`), never carded, and
        // their retries decided by the errands' committed state (`Requests.errandRetry`), never by the rerun rule.
        KindSpec("errand.file", sender: .anyone, effect: .read, servedBy: .requests, page: .bySender, wire: errands,
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("errand.status", sender: .anyone, effect: .read, servedBy: .requests, page: .bySender, wire: errands,
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("errand.cancel", sender: .anyone, effect: .read, servedBy: .requests, page: .bySender, wire: errands,
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("errand.cards", sender: .webRead, effect: .read, servedBy: .requests, page: .bySender, wire: errandCardsRead,
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("errand.draft", sender: .webDraft, effect: .change, servedBy: .requests, page: .bySender, wire: page,
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("errand.draft.clear", sender: .webDraft, effect: .change, servedBy: .requests, page: .bySender, wire: page,
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("errand.answer", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: errandActs,
                 voiced: .recorded(.init(arguments: .keys(["card", "code", "version", "choice", "text", "draft", "draftRevision", "draftDigest", "confirmed"]), keepsResult: true, rerun: false,
                                         carded: false, batch: false, phrase: "answer a session's question for you", dialog: .asArguments))),
        KindSpec("errand.decline", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: errandActs,
                 voiced: .recorded(.init(arguments: .keys(["card", "code", "version"]), keepsResult: true, rerun: false, carded: false, batch: false,
                                         phrase: "decline a session's question for you", dialog: .asArguments))),
        KindSpec("errand.mute", sender: .user, effect: .change, servedBy: .requests, page: .acts, wire: errandActs,
                 voiced: .recorded(.init(arguments: .keys(["card", "code"]), keepsResult: true, rerun: true, carded: false, batch: false,
                                         phrase: "mute a session's questions for a day", dialog: .asArguments))),
        // Shows (the errands design's slice 1a, in memory): a session's text filed with the host's show stamp (the stamp is
        // the authority, as errand.file's; never a page); the tray a private read; a dismissal a page's that drafts, told
        // to nobody, never recorded, never `Requests.draft`'s.
        KindSpec("show.file", sender: .anyone, effect: .read, servedBy: .requests, page: .bySender, wire: shows,
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("show.list", sender: .webRead, effect: .read, servedBy: .requests, page: .bySender, wire: showsRead,
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("show.dismiss", sender: .webDraft, effect: .change, servedBy: .requests, page: .bySender, wire: page,
                 voiced: .notRecorded(phrase: nil)),
        // A page's terminal: watched on the user's node, typed into on a scratch node only (LW-D12).
        KindSpec("term.open", sender: .webTerminal, effect: .change, servedBy: .terminalRelay, page: .bySender, wire: page,
                 voiced: .notRecorded(phrase: nil)),
        KindSpec("term.close", sender: .webTerminal, effect: .change, servedBy: .terminalRelay, page: .bySender, wire: page,
                 voiced: .notRecorded(phrase: nil)),
    ] + NodeLinkKinds.specs()

    /// The table by name.
    public static let byName: [String: KindSpec] = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })

    public static func spec(_ name: String) -> KindSpec? { byName[name] }
}
