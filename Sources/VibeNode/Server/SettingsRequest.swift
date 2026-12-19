import Foundation
import VibeCore

/// `settings` and `set` (the parity table's gap 9; `NodeSettings`).
///
/// - `settings [folder]`: a read (anyone of the uid, no code; a web page's token reads it): the node's settings and,
///   with a folder, those of the project holding it (its repository's top), each with its value, its default, where it
///   lives and whether it is a guard rail; and what the app has that a node leaves out. A folder no lead has worked in
///   is `gone`. And the account's usage as the node keeps it (`NodeUsage`), read-only.
/// - `set [folder] key value`: the user's voice, recorded in the vault before it acts (`Requests.recorded`), its typed
///   code the command line's (as `tell`'s: no card). A page never sets: it drafts the `vibeswitcher set …` line for a
///   terminal. The change is written where the app writes it; a guard rail's hash recorded as the user's; then the
///   engine tells: the policy to every running lead, a project's change to its lead, and boost and the room looked at
///   again after a limit's.
extension Requests {
    func settings(_ request: NodeWire.Request, reply: @escaping (NodeWire.Reply) -> Void) {
        let files = NodeSettings.Files(root: root)
        let folder: String?
        switch request.typedArgs(WireKinds.Settings.Args.self) {
        case .failure(let failure): return reply(.init(re: request.id, error: failure))
        case .success(let typed): folder = typed.folder
        }
        if let folder, !folder.hasPrefix("/") { return reply(.init(re: request.id, error: .init(.badArgs, "folder is an absolute path"))) }
        let (find, vault, home, queue) = (repositoryOf, link.vault, self.home, self.queue)
        let codexWorkers = LeadEngine.codexWorkers(codexSandboxMeasured: codexSandboxMeasured)
        // Read off the queue, answered on it (`Requests` answers on `queue`: the server writes the reply from there). It
        // answered from the reading queue until 2026-11-22, racing the server's own writes on the connection: the
        // server crashed under load ("Can't remove more items", `NodeServer.flush`), and the CLI found it gone.
        let reply = { (answer: NodeWire.Reply) in queue.async { reply(answer) } }
        // The plugins that are on add their own sections (`PluginSettings.swift`); an off one's are absent.
        let plugins = engine?.pluginSettingsShown ?? []
        let acting = self.actingPages
        let errandsLevel = errands?.level.rawValue ?? "off"
        let showsLevel = shows?.level.rawValue ?? "off"
        (engine?.work ?? DispatchQueue.global(qos: .userInitiated)).async {
            // Acting from the page as the vault says (asked here, off the queue), never a file.
            let actingNow = acting.map { $0.refreshLater(); $0.settled(); return $0.level } ?? "off"
            let pairingNow = acting?.pairing ?? "off"
            let windowAppNow = acting?.windowApp ?? ""
            let node = NodeSettings.node(files: files).map { shown in
                var shown = shown
                if shown.setting.home == .acting { shown.value = actingNow }
                if shown.setting.home == .pairing { shown.value = pairingNow }
                if shown.setting.home == .windowApp { shown.value = windowAppNow }
                if shown.setting.home == .errands { shown.value = errandsLevel }
                if shown.setting.home == .shows { shown.value = showsLevel }
                return shown
            }
            var result = WireKinds.Settings.Result(
                node: .init(root: files.root.path, settings: (node + plugins).map(\.typed)), project: nil,
                leftOut: NodeSettings.leftOut.map { .init(title: $0.title, why: $0.why) },
                // The account's usage, read here (off the engine's queue) as the account watch reads it.
                usage: NodeUsage.value(NodeUsage.read(files: files, home: home)))
            result.codexWorkers = codexWorkers
            if let folder {
                let root = find(folder)
                let path = NodeSettings.workflowPath(project: root)
                guard FileManager.default.fileExists(atPath: path) else {
                    let shown = ConfigSeal.inert(root, limit: 200)
                    return reply(.init(re: request.id, error: .init(.gone, "no lead has worked in \(shown) yet: `vibeswitcher lead \(ShellWord.quote(root))` starts one")))
                }
                let floor = Result { try vault.reviewFloor(root: root) }
                let problem: String? = { if case .failure(let error) = floor { return "\(error)" } else { return nil } }()
                let shown = NodeSettings.project(root: root, workflow: LeadWorkflow.load(from: path), floor: (try? floor.get()) ?? nil,
                                                 floorProblem: problem, workerModel: Self.workerModel(home: home), files: files)
                result.project = .init(project: NodeIds.project(root: root), root: root, settings: shown.map(\.typed))
            }
            reply(.init(re: request.id, typed: result))
        }
    }

    /// The setting `set` takes `key` for: the node's (an alias its own key), else an on plugin's (`<plugin>_<name>`); nil
    /// for none. The one resolution: `set` and an acting page's refusal (`pageSetRefusal`) both ask it. On `queue`.
    func setting(named key: String) -> NodeSettings.Setting? {
        if let setting = NodeSettings.setting(key) { return setting }
        return engine?.pluginSetting(key).map { LeadEngine.catalogSetting($0.plugin, $0.setting) }
    }

    func set(_ request: NodeWire.Request, reply: @escaping (NodeWire.Reply) -> Void) {
        let refuse = { (code: NodeWire.Code, why: String) in reply(.init(re: request.id, error: .init(code, why))) }
        // Asked again here for a request an acting page made (its mark kept while it is done): the same resolution as
        // the refusal before its record, so no spelling gets past.
        if let action = request.action?.lowercased(), pageMarks[action] != nil, let why = pageSetRefusal(request) {
            return refuse(.voice, why)
        }
        // A plugin's setting (one that is on): kept in the vault (`LeadEngine.setPluginSetting`).
        if let asked = request.args?["key"]?.string, NodeSettings.setting(asked) == nil, let engine, engine.pluginSetting(asked) != nil {
            guard request.args?["folder"] == nil else { return refuse(.badArgs, "\(asked) is the node's, for every project: name no folder") }
            guard let given = request.args?["value"]?.string else { return refuse(.badArgs, "set needs value (default puts it back)") }
            return engine.setPluginSetting(asked, given: given) { result in
                switch result {
                case .failure(.badArgs(let why)): refuse(.badArgs, why)
                case .failure(.gone(let why)), .failure(.refused(let why)), .failure(.delivered(let why)): refuse(.refused, why)
                case .success(let applied):
                    reply(.init(re: request.id, typed: WireKinds.SetSetting.Result(key: asked, value: Self.capped(applied.value), was: Self.capped(applied.was),
                                                                                scope: "node", project: nil, told: nil)))
                }
            }
        }
        guard let asked = request.args?["key"]?.string, let setting = NodeSettings.setting(asked) else {
            return refuse(.badArgs, "set needs key, one of `vibeswitcher settings`'s")
        }
        // An alias (`NodeSettings.aliases`: the app's mac_… names) is the setting's own key from here on.
        let key = setting.key
        if setting.home == .acting { return setActing(request, reply: reply) }
        if setting.home == .pairing { return setPairing(request, reply: reply) }
        if setting.home == .windowApp { return setWindowApp(request, reply: reply) }
        if setting.home == .errands { return setErrands(request, reply: reply) }
        if setting.home == .shows { return setShows(request, reply: reply) }
        guard let given = request.args?["value"]?.string else { return refuse(.badArgs, "set needs value (default puts it back)") }
        let folder = request.args?["folder"]?.string
        switch (setting.scope, folder) {
        case (.project, nil): return refuse(.badArgs, "\(key) is a project's: name its folder (`vibeswitcher set FOLDER \(key) VALUE`)")
        case (.node, _?): return refuse(.badArgs, "\(key) is the node's, for every project: name no folder")
        case (.project, let folder?) where !folder.hasPrefix("/"): return refuse(.badArgs, "folder is an absolute path")
        default: break
        }
        let value: String?
        switch NodeSettings.parse(setting, given) {
        case .failure(let refusal): return refuse(.badArgs, refusal.description)
        case .success(let taken): value = taken
        }
        let files = NodeSettings.Files(root: root)
        let (find, vault, home, engine, queue, note) = (repositoryOf, link.vault, self.home, self.engine, self.queue, self.note)
        (engine?.work ?? DispatchQueue.global(qos: .userInitiated)).async {
            let root = folder.map(find)
            let applied = Result {
                try root.map { try NodeSettings.setProject(setting, to: value, root: $0, vault: vault, workerModel: Self.workerModel(home: home), files: files) }
                    ?? NodeSettings.setNode(setting, to: value, files: files)
            }
            queue.async {
                switch applied {
                case .failure(let error):
                    note("set \(key): not changed: \(error)")
                    refuse(.refused, ConfigSeal.inert("\(error)", limit: 2_000))
                case .success(let applied):
                    note("set \(key)" + (root.map { " in \(LeadMail.project(of: $0))" } ?? "") + ": changed")
                    var result = WireKinds.SetSetting.Result(key: key, value: Self.capped(applied.value), was: Self.capped(applied.was),
                                                             scope: setting.scope.rawValue, project: root.map { NodeIds.project(root: $0) }, told: nil)
                    guard let engine else { return reply(.init(re: request.id, typed: result)) }
                    engine.settingChanged(key, root: root, told: applied.told) { told in
                        result.told = told ? (setting.scope == .node ? "leads" : "lead") : nil
                        reply(.init(re: request.id, typed: result))
                    }
                }
            }
        }
    }

    /// The model the workers start with, as the floor compares a verifier with: `home`'s Claude settings' (the lead's
    /// tool server reads its command's), else nil (Claude's default, which the floor counts as opus).
    static func workerModel(home: String) -> String? { LeadWorkflow.claudeModel(command: "claude", home: home) }

    /// A value as sent: at most the working policy's limit.
    static func capped(_ text: String) -> String { String(text.prefix(NodeSettings.policyLimit)) }

    /// `set web_acts on|off` (the user's voice, recorded first): kept in the vault (`ActingPages.set`), never a file. On
    /// says what it means; off closes the acting pages' connections and drops their tokens' acting, so on again needs a
    /// new pairing. A page never turns it on (`pageSetRefusal`). On `queue`.
    func setActing(_ request: NodeWire.Request, reply: @escaping (NodeWire.Reply) -> Void) {
        let refuse = { (code: NodeWire.Code, why: String) in reply(.init(re: request.id, error: .init(code, why))) }
        guard request.args?["folder"] == nil else { return refuse(.badArgs, "web_acts is the node's: name no folder") }
        guard let given = request.args?["value"]?.string, (ActingPages.levels + ["default"]).contains(given) else {
            return refuse(.badArgs, "web_acts is off, confirm or trust (default: off)")
        }
        let level = given == "default" ? "off" : given
        guard level != "confirm" || ActingPages.confirmBuilt else {
            return refuse(.refused, "web_acts confirm asks for your passkey at each act, and that check isn't built yet: off or trust for now")
        }
        guard let acting = actingPages else { return refuse(.refused, "this server has no web page") }
        // `confirm` needs a passkey to confirm with.
        guard level != "confirm" || !(acting.state?.keys.isEmpty ?? true) else {
            return refuse(.refused, "web_acts confirm needs a passkey first: pair a page at http://localhost (`vibeswitcher web --localhost`), then `vibeswitcher web --passkey`")
        }
        let queue = self.queue, note = self.note
        let was = acting.level
        // A page's request lowers only, judged again where the terminals' sets run one at a time (a terminal's off may
        // land before it).
        let fromPage = request.action.map { pageMarks[$0.lowercased()] != nil } ?? false
        DispatchQueue.global(qos: .userInitiated).async {
            let kept = Result { try acting.set(level: level, lowersOnly: fromPage) }
            queue.async {
                switch kept {
                // Lowered here, and the vault didn't keep it: said so, in its own words.
                case .failure(let error as ActingPages.Unsaved):
                    note("set web_acts: \(error.level) here, not saved: \(error.why)")
                    refuse(.refused, error.description)
                case .failure(let error):
                    note("set web_acts: not changed: \(error)")
                    refuse(.refused, ConfigSeal.inert("\(error)", limit: 2_000))
                case .success(let acts):
                    var result = WireKinds.SetSetting.Result(key: "web_acts", value: acts.level, was: was, scope: "node", project: nil, told: nil)
                    result.say = Self.actingSaid[acts.level] ?? []
                    reply(.init(re: request.id, typed: result))
                }
            }
        }
    }

    /// `set web_pairing off|lasting` (the user's voice, recorded first): kept in the vault (`ActingPages.setPairing`),
    /// never a file. Lasting says what it means; off ends every lasting pairing at once (every key and every
    /// pairing dropped, the pages that watch closed). A page never sets it (`pageSetRefusal`: terminal only). On `queue`.
    func setPairing(_ request: NodeWire.Request, reply: @escaping (NodeWire.Reply) -> Void) {
        let refuse = { (code: NodeWire.Code, why: String) in reply(.init(re: request.id, error: .init(code, why))) }
        guard request.args?["folder"] == nil else { return refuse(.badArgs, "web_pairing is the node's: name no folder") }
        guard let given = request.args?["value"]?.string, (LeadVaultV2.pagePairingModes + ["default"]).contains(given) else {
            return refuse(.badArgs, "web_pairing is off or lasting (default: off)")
        }
        let mode = given == "default" ? "off" : given
        guard let acting = actingPages else { return refuse(.refused, "this server has no web page") }
        let queue = self.queue, note = self.note
        let was = acting.pairing
        let fromPage = request.action.map { pageMarks[$0.lowercased()] != nil } ?? false
        DispatchQueue.global(qos: .userInitiated).async {
            let kept = Result { try acting.setPairing(mode: mode, lowersOnly: fromPage) }
            queue.async {
                switch kept {
                case .failure(let error as ActingPages.UnsavedPairing):
                    note("set web_pairing: off here, not saved: \(error.why)")
                    refuse(.refused, error.description)
                case .failure(let error):
                    note("set web_pairing: not changed: \(error)")
                    refuse(.refused, ConfigSeal.inert("\(error)", limit: 2_000))
                case .success(let acts):
                    var result = WireKinds.SetSetting.Result(key: "web_pairing", value: acts.pairing, was: was, scope: "node", project: nil, told: nil)
                    result.say = Self.pairingSaid[acts.pairing] ?? []
                    reply(.init(re: request.id, typed: result))
                }
            }
        }
    }

    /// `set window_app CDHASH|default` (the user's voice, recorded first): the cdhash of the one Mac window app that may pair, kept in the
    /// vault (`ActingPages.setWindowApp`), never a file; `default` removes it, and then no window can pair. A page never sets it
    /// (`pageSetRefusal`: terminal only). On `queue`.
    func setWindowApp(_ request: NodeWire.Request, reply: @escaping (NodeWire.Reply) -> Void) {
        let refuse = { (code: NodeWire.Code, why: String) in reply(.init(re: request.id, error: .init(code, why))) }
        guard request.args?["folder"] == nil else { return refuse(.badArgs, "window_app is the node's: name no folder") }
        guard let given = request.args?["value"]?.string,
              given == "default" || (given.utf8.count == 40 && given.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }) else {
            return refuse(.badArgs, "window_app is the app's cdhash, 40 lower-case hex digits (the Vibe Node app's build prints it), or default for none")
        }
        guard let acting = actingPages else { return refuse(.refused, "this server has no web page") }
        let queue = self.queue, note = self.note
        let was = acting.windowApp ?? ""
        let cdhash = given == "default" ? "" : given
        DispatchQueue.global(qos: .userInitiated).async {
            let kept = Result { try acting.setWindowApp(cdhash: cdhash) }
            queue.async {
                switch kept {
                case .failure(let error):
                    note("set window_app: not changed: \(error)")
                    refuse(.refused, ConfigSeal.inert("\(error)", limit: 2_000))
                case .success(let acts):
                    var result = WireKinds.SetSetting.Result(key: "window_app", value: acts.windowApp ?? "", was: was, scope: "node", project: nil, told: nil)
                    result.say = acts.windowApp == nil
                        ? ["No window app is named: no window can pair."]
                        : ["The Mac window app with this cdhash may now ask to pair (its caller lines still apply, and pairing asks your fingerprint). A rebuilt app has a new cdhash: set it again."]
                    reply(.init(re: request.id, typed: result))
                }
            }
        }
    }

    /// What each pairing mode means, said to the terminal that sets it.
    static let pairingSaid: [String: [String]] = [
        "lasting": [
            "Pages: lasting. A page you confirm from now on (`vibeswitcher web`, its words typed here, once) keeps a key in that browser, and",
            "stays yours there: a reload, a new tab, a browser or node restart, an update or days later, the node's address opens already",
            "paired, with no terminal step, watching the terminals, acting as web_acts allows and typing into them at trust (no --typing on).",
            "Another browser or profile, and any page over the tailnet, still needs its own pairing.",
            "What it trades: anything that can drive that browser profile (its profile's files, or a script on the page's origin) types and",
            "acts as you on this node until revoked. `vibeswitcher web --revoke` or `vibeswitcher set web_pairing off` ends every lasting page at once.",
        ],
        "off": [
            "Pages: lasting off. Every lasting page's key was dropped and every page's pairing ended; a reload, or 12 hours, ends a pairing again.",
            "To watch the terminals or act again, pair a page anew (`vibeswitcher web`, confirmed here by its words).",
        ],
    ]

    /// `set errands off|text` (the user's voice, recorded first): kept in the vault (`LeadVaultV2.Request.setErrands`),
    /// never a file. Refused in plain words while this build's errands aren't reviewed (`ErrandGate.reviewed`). A page
    /// only lowers it (`pageSetRefusal`). While errands are held, raising them is refused in the hold's words: slice 1 has
    /// no re-arm, and a hold ends only when the node's host restarts (the round-four review's item 3, cut). The vault call
    /// goes on the keep's serial queue, behind any distrust or keep write already sent. On `queue`.
    func setErrands(_ request: NodeWire.Request, reply: @escaping (NodeWire.Reply) -> Void) {
        let refuse = { (code: NodeWire.Code, why: String) in reply(.init(re: request.id, error: .init(code, why))) }
        guard request.args?["folder"] == nil else { return refuse(.badArgs, "errands is the node's: name no folder") }
        guard let given = request.args?["value"]?.string, (ErrandGate.Level.allCases.map(\.rawValue) + ["default"]).contains(given) else {
            return refuse(.badArgs, "errands is off or text (default: off)")
        }
        let level = given == "default" ? "off" : given
        guard let errands else { return refuse(.refused, "this server keeps no errands") }
        guard level == "off" || errands.reviewed else { return refuse(.refused, ErrandGate.notReviewed) }
        // A page's request lowers only, judged again here.
        let fromPage = request.action.map { pageMarks[$0.lowercased()] != nil } ?? false
        let was = errands.level.rawValue
        if fromPage, level != "off" { return refuse(.voice, "errands are turned on from a terminal") }
        // Held (the keep untrusted: the slice's review, finding 7): not raised until the host restarts.
        if level != "off", !errands.trusted { return refuse(.refused, Errands.heldWords) }
        guard let client = errands.vaultV2 else { return refuse(.refused, "this server keeps no vault record") }
        let (queue, note) = (self.queue, self.note)
        errands.keep.writes.async {
            let kept = Result { try client.setErrands(level: level) }
            queue.async {
                switch kept {
                case .failure(let error):
                    note("set errands: not changed: \(error)")
                    refuse(.refused, ConfigSeal.inert("\(error)", limit: 2_000))
                case .success(let stored):
                    errands.gateChanged(stored: stored)
                    reply(.init(re: request.id, typed: WireKinds.SetSetting.Result(key: "errands", value: errands.level.rawValue, was: was, scope: "node",
                                                                                   project: nil, told: nil)))
                }
            }
        }
    }

    /// `set show off|text` (the user's voice, recorded first): kept in the vault (`LeadVaultV2.Request.setShows`), never a
    /// file. Refused in plain words while this build's shows aren't reviewed (`ShowGate.reviewed`). A page only lowers it
    /// (`pageSetRefusal`). Lowered, every show is dropped at the turn the vault's answer is applied, and no filing judged
    /// after it is taken. On `queue`.
    func setShows(_ request: NodeWire.Request, reply: @escaping (NodeWire.Reply) -> Void) {
        let refuse = { (code: NodeWire.Code, why: String) in reply(.init(re: request.id, error: .init(code, why))) }
        guard request.args?["folder"] == nil else { return refuse(.badArgs, "show is the node's: name no folder") }
        guard let given = request.args?["value"]?.string, (ShowGate.Level.allCases.map(\.rawValue) + ["default"]).contains(given) else {
            return refuse(.badArgs, "show is off or text (default: off)")
        }
        let level = given == "default" ? "off" : given
        // An unreviewed build attaches no shows (round seven's finding 1): they are off whatever the setting, said so.
        guard let shows else { return refuse(.refused, ShowGate.notReviewed + ": shows are off in it whatever the setting, and nothing is stored") }
        guard level == "off" || shows.reviewed else { return refuse(.refused, ShowGate.notReviewed) }
        // A page's request lowers only, judged again here.
        let fromPage = request.action.map { pageMarks[$0.lowercased()] != nil } ?? false
        if fromPage, level != "off" { return refuse(.voice, "showing sessions' text is turned on from a terminal") }
        let was = shows.level.rawValue
        let note = self.note
        shows.set(level: level) { kept in
            switch kept {
            case .failure(let error):
                note("set show: not changed: \(error)")
                refuse(.refused, ConfigSeal.inert("\(error)", limit: 2_000))
            case .success:
                reply(.init(re: request.id, typed: WireKinds.SetSetting.Result(key: "show", value: shows.level.rawValue, was: was, scope: "node",
                                                                               project: nil, told: nil)))
            }
        }
    }

    /// What each level means, said to the terminal that sets it (the user's decisions of 2026-11-23 and 2026-11-24, and
    /// what `trust` costs).
    static let actingSaid: [String: [String]] = [
        "trust": [
            "Acting from the page: trust. A page on this machine, paired with `vibeswitcher web` and confirmed here by its phrase, may do",
            "what the command line does, as you, with no code typed: answer and approve, accept, send, tell, start and end sessions, settings,",
            "stop. Each act is recorded in the host's vault as yours, marked as the page's. A reload, or 12 hours, ends a page's acting.",
            "What it risks: whatever holds the page's token and its pairing secret while it is open acts as you, a team's own session",
            "included (it could approve its own merge). A page over the tailnet still only reads and drafts. `vibeswitcher set web_acts off` ends it.",
        ],
        "confirm": [
            "Acting from the page: confirm. Each act from a paired page asks for your passkey first: nothing acts without your touch.",
            "What it doesn't stop: where sessions can run Windows programs (WSL), a process holding the page's token and secret can ask",
            "Windows Hello itself for a request of its own. Its prompt says \"localhost\", not the action, so a touch can approve what you",
            "didn't read. confirm means no silent acting, not no acting: for approving, pushing, building and plugins the terminal stays",
            "the stronger voice.",
        ],
        "off": [
            "Acting from the page is off: every page's pairing was dropped and its acting connection closed; pages read and draft.",
            "To watch the terminals or act again, pair a page anew (`vibeswitcher web`, confirmed here by its phrase).",
        ],
    ]
}

extension NodeSettings.Shown {
    /// As the wire carries it (`WireSchema`'s `setting`): every string from the files capped (a session can write
    /// workflow.md), shown as text, never markup.
    public var wire: NodeWire.Value { NodeWire.Value(wire: typed) }

    /// As `settings` gives it (`WireKinds.Settings.Setting`).
    public var typed: WireKinds.Settings.Setting {
        let limits: String? = {
            switch setting.form {
            case .count: return setting.range.map { "\($0.lowerBound) to \($0.upperBound)" }
            case .number: return "above 0" + (setting.ceiling.map { ", at most \(MacLoad.number($0))" } ?? "")
            case .flag: return "on or off"
            case .choice: return setting.choices.joined(separator: ", ")
            case .model: return "a model's name as claude --model takes it"
            case .paths: return "globs, comma-separated; none for no paths"
            case .text: return "at most \(NodeSettings.policyLimit) characters"
            case .folder: return "a full path, or one under ~"
            }
        }()
        return .init(key: setting.key, title: setting.title, about: setting.about, section: setting.section, scope: setting.scope.rawValue,
                     form: setting.form.rawValue, home: setting.home.rawValue, choices: setting.choices, limits: limits,
                     value: Requests.capped(self.value), default: Requests.capped(defaultValue), isDefault: isDefault, where: place,
                     guardRail: setting.guardRail, note: note, page: setting.page.word, pageWhy: setting.page.why)
    }

}
