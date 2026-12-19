import Foundation
import VibeCore

/// The one next thing the user should do, from the node's state (the install study's C7 and D4): a complete command line
/// with every value filled in (the real card, the real commit, the real folder) and its reason in one sentence. One
/// function (`now`) over the facts (`Facts`), so `vibeswitcher doctor --next`, `status`'s first line, the end of a refusal
/// with a known remedy and the page's banner say the same step for the same state: the command line computes it from what
/// it reads itself while no node answers (`local`), and the node's server from its own state while it runs (`status`'s
/// `next`, which the page shows). It only reads and says: every step it names still asks its own code.
///
/// The order it checks in: a prerequisite missing; no build installed; the node not running (on the Mac: its job loaded
/// by launchd at login and its record never unlocked); the installer's last refusal that names a step between (a hop) or
/// the runbook's route; held config that holds work (the builds folder's first); a blocking question; a newer build
/// while a team works; a newer build free to install; nothing.
public enum NextStep {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case prerequisite, clone, install, start, unlock, hop, runbook, held, question, offerWaits, offer, nothing
    }

    /// The step: its kind, the line to run (nil only for `nothing`), its reason in one sentence, and the values both are
    /// made of (for the page's words in another language: each a fact, never a placeholder).
    public struct Step: Codable, Sendable, Equatable {
        public var kind: Kind
        public var command: String?
        public var reason: String
        public var values: [String: String]
        public init(kind: Kind, command: String?, reason: String, values: [String: String] = [:]) {
            self.kind = kind
            self.command = command
            self.reason = reason
            self.values = values
        }

        /// As the command line prints it: `next: <command>  (<reason>)`, or `next: nothing to do (<reason>)`; inert as a
        /// whole (`ConfigSeal.inert`), as every line from a server is before a terminal shows it.
        public var line: String {
            guard let command else { return ConfigSeal.inert("next: nothing to do (\(reason))", limit: .max) }
            return ConfigSeal.inert("next: \(command)  (\(reason))", limit: .max)
        }

        public var value: NodeWire.Value { NodeWire.Value(wire: self) }
        public init?(_ value: NodeWire.Value?) {
            guard let value, value != .null, let step = try? value.wire(Step.self) else { return nil }
            self = step
        }
    }

    /// What the step is chosen from. Each is a fact read, never asked of anyone.
    public struct Facts: Sendable, Equatable {
        public enum System: String, Sendable { case linux, macos }
        public var system: System = .linux
        public var home: String
        /// Needed things missing, in `NodeDoctor`'s order: each its name and the command that installs it.
        public var missing: [Missing] = []
        public var installed = true
        /// The checkout the command line runs from, and its HEAD's commit (for the install line when no build is installed).
        public var checkout: String?
        public var checkoutCommit: String?
        public var running = true
        /// The Mac: the node's job is loaded and running, and its host waits for its record to be unlocked: the build's
        /// commit whose `vibeswitcher start` unlocks it.
        public var macRecordLocked: String?
        /// The builds folder (`<prefix>`): the installed builds' folder.
        public var buildsFolder: String?
        /// The build the node runs.
        public var build: String?
        /// The installer's last refusal, as it said it (a hop or the runbook's route, `installerRefusal`).
        public var installerRefusal: String?
        public var held: Held?
        public var question: Question?
        public var offer: Offer?
        /// What a switch waits on now (`switchBlockers`: each session's terminal and label).
        public var teams: [String] = []
        public var checkedAt: String?

        public struct Missing: Sendable, Equatable {
            public var name: String
            public var fix: String
            public init(name: String, fix: String) {
                self.name = name
                self.fix = fix
            }
        }

        public struct Held: Sendable, Equatable {
            public var card: String
            public var folder: String
            /// Whether the builds folder is among what it holds.
            public var builds: Bool
            /// How many held items the card's accept takes.
            public var items: Int
            public init(card: String, folder: String, builds: Bool, items: Int) {
                self.card = card
                self.folder = folder
                self.builds = builds
                self.items = items
            }
        }

        public struct Question: Sendable, Equatable {
            public var card: String
            public var project: String
            /// The project's folder (`questions FOLDER` shows its questions).
            public var root: String
            public var text: String
            public var options: [String]
            /// The answer a page drafted on it (`answer CARD` with no text takes it).
            public var drafted: Bool
            public init(card: String, project: String, root: String, text: String, options: [String], drafted: Bool) {
                self.card = card
                self.project = project
                self.root = root
                self.text = text
                self.options = options
                self.drafted = drafted
            }
        }

        public struct Offer: Sendable, Equatable {
            public var commit: String
            public var aheadBy: Int?
            public init(commit: String, aheadBy: Int?) {
                self.commit = commit
                self.aheadBy = aheadBy
            }
        }

        public init(home: String) { self.home = home }

    }

    // MARK: The step

    public static func now(_ facts: Facts) -> Step {
        let home = facts.home
        let prefix = facts.buildsFolder ?? NodeFolders.defaultPrefix(accountHome: home)
        if let first = facts.missing.first {
            let more = facts.missing.count > 1 ? " (and \(facts.missing.count - 1) more: `vibeswitcher doctor` lists them)" : ""
            return Step(kind: .prerequisite, command: first.fix, reason: "the node needs \(first.name), which isn't installed\(more)",
                        values: ["name": first.name, "more": String(facts.missing.count - 1)])
        }
        if !facts.installed {
            guard let checkout = facts.checkout, let commit = facts.checkoutCommit else {
                let folder = NodeFolders.join(home, "vibeswitcher-v2")
                return Step(kind: .clone, command: "git clone --branch \(UpdateWatch.branch) https://github.com/\(UpdateWatch.repository).git \(ShellWord.quote(folder))",
                            reason: "no build is installed under \(prefix), and this command line doesn't run from a checkout to install one from",
                            values: ["folder": folder, "builds": prefix])
            }
            let script = facts.system == .macos ? "install-node-mac.sh" : "install-node.sh"
            let bash = facts.system == .macos ? "/bin/bash -p" : "/bin/bash"
            let command = "cd \(ShellWord.quote(checkout)) && /usr/bin/env -i HOME=\(ShellWord.quote(home)) PATH=/usr/bin:/bin \(bash) "
                + "\(ShellWord.quote(NodeFolders.join(checkout, "scripts/\(script)"))) \(ShellWord.quote(commit))"
            return Step(kind: .install, command: command,
                        reason: "no build is installed under \(prefix): this installs \(short(commit)), the checkout's commit, after checking that you pushed it to v2 as a tip and no full CI run on it failed",
                        values: ["commit": commit, "folder": checkout, "builds": prefix])
        }
        if let commit = facts.macRecordLocked {
            let program = NodeFolders.join(prefix, "\(commit)/bin/vibeswitcher")
            return Step(kind: .unlock, command: "\(ShellWord.quote(program)) start",
                        reason: "launchd started the node's job at login and its host waits for its record to be unlocked (Touch ID, in Terminal)",
                        values: ["commit": commit])
        }
        if !facts.running {
            let command = facts.system == .macos ? "\(ShellWord.quote(NodeFolders.join(prefix, "current/bin/vibeswitcher"))) start" : "vibeswitcher start"
            return Step(kind: .start, command: command, reason: "the node isn't running", values: [:])
        }
        if let refusal = facts.installerRefusal, let said = installerRefusal(refusal) {
            switch said {
            case .hop(let hop, let target):
                return Step(kind: .hop, command: facts.system == .macos ? macRoute : "vibeswitcher update \(ShellWord.quote(hop))",
                            reason: "the installed build's installer doesn't accept what \(short(target)) links: \(short(hop)) is the step between, then \(short(target))",
                            values: ["hop": hop, "commit": target])
            case .runbook(let target, let section):
                return Step(kind: .runbook, command: document("docs/process/v2-server-runbook.md"),
                            reason: "no commit between the installed build and \(short(target)) can carry the library change: the runbook's section \(section) is the route",
                            values: ["commit": target, "section": section])
            }
        }
        if let held = facts.held {
            let others = held.items - (held.builds ? 1 : 0)
            let reason = held.builds
                ? "the builds folder (\(prefix)) has a change you haven't accepted, so no update or switch runs until you do"
                    + (others > 0 ? "; this card's accept takes \(others) other held item\(others == 1 ? "" : "s") too" : "")
                : "held config in \(held.folder) holds the lead's work until you accept it"
            return Step(kind: .held, command: "vibeswitcher config accept \(ShellWord.quote(held.card))", reason: reason,
                        values: ["card": held.card, "folder": held.builds ? prefix : held.folder, "builds": held.builds ? "1" : "0", "others": String(others)])
        }
        if let question = facts.question {
            let text = ConfigSeal.inert(question.text, limit: 120)
            let command: String
            if question.drafted {
                command = "vibeswitcher answer \(ShellWord.quote(question.card))"
            } else if let option = question.options.first {
                command = "vibeswitcher answer \(ShellWord.quote(question.card)) \(ShellWord.quote(option))"
            } else {
                // The answer is the user's own words, which the node can't fill in: the question shown whole with its card.
                command = "vibeswitcher questions \(ShellWord.quote(question.root))"
            }
            let how = question.drafted ? "the answer drafted on its page is shown before the code"
                : question.options.count > 1 ? "its options: " + question.options.map { ConfigSeal.inert($0, limit: 60) }.joined(separator: " | ") + "; the one you pick goes in its place"
                : question.options.count == 1 ? "its one option is filled in" : "this shows it whole; answer it with `vibeswitcher answer \(ShellWord.quote(question.card))` and your words in quotes, or draft the answer on its page"
            let project = ConfigSeal.inert(question.project, limit: 80)
            return Step(kind: .question, command: command, reason: "\(project)'s lead waits on your answer to \u{201C}\(text)\u{201D} (\(how))",
                        values: ["card": question.card, "project": project, "question": text])
        }
        if let offer = facts.offer, offer.commit != facts.build {
            // The Mac's update is its installer from a checkout, then the new build's own start (`update` refuses there):
            // the switch-on runbook's part 4 says it.
            let command = facts.system == .macos ? macRoute : "vibeswitcher update \(ShellWord.quote(offer.commit))"
            let ahead = offer.aheadBy.map { $0 == 1 ? ", 1 commit ahead" : ", \($0) commits ahead" } ?? ""
            if !facts.teams.isEmpty {
            let teams = facts.teams.map { ConfigSeal.inert($0, limit: 120) }
                return Step(kind: .offerWaits, command: command,
                            reason: "\(short(offer.commit)) is a tip you pushed to v2\(ahead); run it once \(teams.joined(separator: ", ")) \(teams.count == 1 ? "has" : "have") ended: no switch runs while a worker or verifier does",
                            values: ["commit": offer.commit, "teams": teams.joined(separator: ", ")])
            }
            return Step(kind: .offer, command: command,
                        reason: "\(short(offer.commit)) is a tip you pushed to v2\(ahead): "
                            + (facts.system == .macos ? "on the Mac it's installed by install-node-mac.sh from your checkout, then its own start (part 4)"
                                : "this installs it, switches to it and accepts both, one code"),
                        values: ["commit": offer.commit])
        }
        let build = facts.build.map { "build \(short($0)) runs" } ?? "the node runs"
        let checked = facts.checkedAt.map { ", and no newer tip you pushed to v2 is installable (checked \($0))" } ?? ""
        return Step(kind: .nothing, command: nil, reason: "\(build)\(checked); nothing waits on you",
                    values: ["build": facts.build ?? "", "checkedAt": facts.checkedAt ?? ""])
    }

    // MARK: The installer's refusal

    public enum InstallerSaid: Equatable, Sendable {
        /// "install HOP first (`vibeswitcher update HOP`), whose installer accepts it, then TARGET".
        case hop(String, target: String)
        /// "… no commit of v2 between them …: see docs/process/v2-server-runbook.md, 2c".
        case runbook(target: String, section: String)
    }

    /// The installer's refusal of a library-set change, read: the hop it names, or the runbook's section. Nil for any other.
    public static func installerRefusal(_ text: String) -> InstallerSaid? {
        let target = firstCommit(in: text) ?? ""
        if let range = text.range(of: "`vibeswitcher update "), let hop = firstCommit(in: String(text[range.upperBound...])) {
            let after = text[range.upperBound...]
            let then = after.range(of: "then ").flatMap { firstCommit(in: String(after[$0.upperBound...])) } ?? target
            return .hop(hop, target: then)
        }
        if let range = text.range(of: "v2-server-runbook.md, ") {
            let section = text[range.upperBound...].prefix { $0.isLetter || $0.isNumber }
            guard !section.isEmpty, !target.isEmpty else { return nil }
            return .runbook(target: target, section: String(section))
        }
        return nil
    }

    static func firstCommit(in text: String) -> String? {
        let words = text.split(whereSeparator: { !($0.isLetter || $0.isNumber) })
        return words.first { $0.count == 40 && UpdateWatch.isCommit(String($0)) }.map(String.init)
    }

    // MARK: A refusal's closing line

    /// The kinds of step that remedy `refusal` (its text as the command line says it): the step closes the refusal only
    /// when it is one of them, so an unrelated refusal (a usage line, a bad argument) gets none.
    public static func remedies(refusal: String) -> Set<Kind> {
        var kinds: Set<Kind> = []
        if refusal.contains("the builds folder has a change you haven't accepted") || refusal.contains("the builds folder changed while the code was asked") {
            kinds.formUnion([.held])
        }
        if refusal.contains("has not opened for requests") || refusal.contains("to unlock its record") { kinds.formUnion([.unlock]) }
        if refusal.contains("no switch of builds while a worker or verifier runs") { kinds.formUnion([.question, .offerWaits, .held]) }
        // No node: what comes before its start (a prerequisite, a build to install) is the remedy too.
        if refusal.contains("isn't running") || refusal.contains("is not running") { kinds.formUnion([.prerequisite, .clone, .install, .start, .unlock]) }
        if refusal.contains("doesn't accept") && refusal.contains("v2-server-runbook.md") { kinds.formUnion([.hop, .runbook]) }
        return kinds
    }

    /// The line that ends `refusal`, or nil when the step isn't its remedy.
    public static func closing(refusal: String, step: Step) -> String? {
        remedies(refusal: refusal).contains(step.kind) ? step.line : nil
    }

    // MARK: Facts from what is there

    /// The server's own facts: it runs, so a build is installed and start's preflight found what it needs; the open cards
    /// (the first held config that holds work: the builds folder's own card, what a refused `update` shows, then a whole
    /// card that lists it, then any; the first blocking question), the update
    /// watch's offer and what a switch waits on.
    public static func serverFacts(home: String, system: Facts.System, buildsFolder: String?, build: String?, cards: [CardStore.Card],
                                   update: NodeWire.Value?, teams: [String]) -> Facts {
        var facts = Facts(home: home)
        facts.system = system
        facts.buildsFolder = buildsFolder
        facts.build = build
        let open = cards.filter(\.isOpen).sorted { ($0.at, $0.id) < ($1.at, $1.id) }
        let heldCards = open.filter { $0.kind == .configHeld && $0.isBlocking }
        let holdsBuilds: (CardStore.Card) -> Bool = { $0.config?.items.contains { $0.name == SwitchSeal.buildsName } == true }
        let buildsAlone = heldCards.first { $0.config?.only == SwitchSeal.buildsName }
        if let card = buildsAlone ?? heldCards.first(where: holdsBuilds) ?? heldCards.first {
            facts.held = .init(card: card.id, folder: card.root, builds: holdsBuilds(card), items: card.config?.items.count ?? 0)
        }
        if let card = open.first(where: { $0.kind == .question && $0.isBlocking }), let question = card.question {
            facts.question = .init(card: card.id, project: (card.root as NSString).lastPathComponent, root: card.root, text: question.text, options: question.options,
                                   drafted: !(card.draft?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true))
        }
        if let commit = update?["commit"]?.string, UpdateWatch.isCommit(commit) {
            facts.offer = .init(commit: commit, aheadBy: update?["aheadBy"]?.int)
        }
        facts.checkedAt = update?["checkedAt"]?.string
        facts.teams = teams
        return facts
    }

    /// The command line's own facts while no node answers (`running` false), from `NodeDoctor`'s probes: what's
    /// missing, whether a build is installed, and the checkout it runs from with its HEAD (files read, nothing run).
    public static func localFacts(_ probes: NodeDoctor.Probes, system: Facts.System, executable: String?, running: Bool, macRecordLocked: String? = nil) -> Facts {
        var facts = Facts(home: probes.home)
        facts.system = system
        let checks = NodeDoctor.checks(probes, system: system)
        // The Mac's start takes neither swiftly's swift nor nvm's node (its LaunchAgent's environment names neither).
        let notOnTheMac: Set<String> = ["swift", "node"]
        facts.missing = checks.filter { $0.level == .needed && !$0.ok && !(system == .macos && notOnTheMac.contains($0.name)) }.map { Facts.Missing(name: $0.name, fix: $0.fix ?? "vibeswitcher doctor") }
        facts.installed = checks.first { $0.name == "a build installed" }?.ok ?? false
        facts.running = running
        facts.macRecordLocked = macRecordLocked
        if let executable, let checkout = checkoutHolding(executable, exists: probes.exists) {
            facts.checkout = checkout
            facts.checkoutCommit = head(of: checkout, read: probes.read)
        }
        return facts
    }

    /// The checkout `path` is in: the nearest folder above it with a `.git` and `scripts/install-node.sh`.
    static func checkoutHolding(_ path: String, exists: (String) -> Bool) -> String? {
        var folder = (path as NSString).deletingLastPathComponent
        while folder.count > 1 {
            if exists(NodeFolders.join(folder, ".git")), exists(NodeFolders.join(folder, "scripts/install-node.sh")) { return folder }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// The commit a checkout's HEAD names, from its files: a detached HEAD's hash, or its branch's (loose, else packed).
    /// A worktree's `.git` file is followed to its git folder.
    static func head(of checkout: String, read: (String) -> String?) -> String? {
        var git = NodeFolders.join(checkout, ".git")
        if let file = read(git), file.hasPrefix("gitdir: ") {
            let named = file.dropFirst("gitdir: ".count).trimmingCharacters(in: .whitespacesAndNewlines)
            git = named.hasPrefix("/") ? named : NodeFolders.join(checkout, named)
        }
        guard let head = read(NodeFolders.join(git, "HEAD"))?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if UpdateWatch.isCommit(head) { return head }
        guard head.hasPrefix("ref: ") else { return nil }
        let ref = String(head.dropFirst("ref: ".count))
        // A worktree's branch lives in the common folder.
        let common = read(NodeFolders.join(git, "commondir")).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .map { $0.hasPrefix("/") ? $0 : NodeFolders.join(git, $0) } ?? git
        for folder in [git, common] {
            if let loose = read(NodeFolders.join(folder, ref))?.trimmingCharacters(in: .whitespacesAndNewlines), UpdateWatch.isCommit(loose) { return loose }
            for line in (read(NodeFolders.join(folder, "packed-refs")) ?? "").split(separator: "\n") where line.hasSuffix(" " + ref) {
                let commit = String(line.prefix(40))
                if UpdateWatch.isCommit(commit) { return commit }
            }
        }
        return nil
    }

    // MARK: Helpers

    static func short(_ commit: String) -> String { String(commit.prefix(12)) }

    /// A document of v2's on GitHub, whole: the reader needs no checkout to open it.
    static func document(_ path: String) -> String { "https://github.com/\(UpdateWatch.repository)/blob/\(UpdateWatch.branch)/\(path)" }

    /// The Mac's update route (the switch-on runbook's part 4): its installer from a checkout, then the new build's start.
    static var macRoute: String { document("docs/process/v2-mac-switch-on.md") }

}
