import Foundation
import VibeCore

extension LeadEngine {
    /// What a start did: started a lead (its session and the program it runs), showed the one running (its session),
    /// waits for the host's welcome (and goes on then), or refused, saying why.
    public enum StartOutcome: Equatable, Sendable {
        case started(session: UUID, program: String, notes: [String])
        case shown(session: UUID, notes: [String])
        case waiting
        case refused(String)
    }

    /// How the engine is set up beyond its roots: each has the node's value by default, a test's instead.
    public struct Options {
        /// The link `claude` is found by (EN-D13; `NodePreflight.claudeLink(root:)` by default).
        public var claudeLink: String?
        /// The git it runs.
        public var git = Platform.Tools.git
        /// Whether its host's vault holds its first look (stage 2's Task 10e, S7): the user's node's host always does
        /// while fresh, a scratch host only when its test says (`--hold-first-look`). Then `lead` is refused until
        /// `config accept` and `base accept` are done for the project.
        public var firstLook = false
        /// Answers Claude's trust question in a lead it started (the user asked for the lead there).
        public var answersTrust = true
        /// The build this server runs (its commit), recorded for each lead it starts: a lead started on another build is
        /// restarted on this one at its next quiet moment (`BuildRotation.swift`). Nil (a build that isn't known, a test's
        /// engine): no lead is.
        public var build: String?
        /// The node's home: the agents' transcripts (the replaced lead's last turns, what a lead is doing). `VibePaths.home`
        /// by default.
        public var home: String?
        /// The account's home, from the user database (`VibePaths.accountHome` by default): which root is the account's
        /// own (`sessionRoot`). Tests give a scratch one, as the user's node on a Mac would have it.
        public var accountHome: String?
        /// Whether `lead` refuses a project another VibeSwitcher's team works on (`LeadBeside`): the Mac, where the app's
        /// leads run beside the node (`LeadBeside.enabled` by default); and the process table and command lines it reads.
        public var beside: LeadBeside.Look?
        /// The projects' lead claims it takes before a lead starts and holds while it runs (`LeadClaims`): on the Mac
        /// (`beside` on) the account's `~/.vibeswitcher/lead-claims` for the user's node, `<root>/lead-claims` for a
        /// scratch node; none on Linux. Tests give theirs, two engines sharing one folder.
        public var claims: LeadClaims?
        /// The vault's record of the user's actions, which a held `.user` message passes after a restart (EN-D9): the
        /// server gives the vault's (`VaultUserActions`); none by default, so none passes.
        public var userActions: UserActions = NoUserActions()
        /// The vault the cards are built from and the answers recorded in (E6): the link's (`HostLink.vault`) by default.
        public var vault: LeadVault?
        /// The build this node runs (its build folder's `build-info` commit by default): what a held card may say looks
        /// like the user's install or start (`HeldWhat.provenance`).
        public var runningBuild: String?
        /// Ends the role sessions of finished tasks from the vault's roster, in every project (`RoleSweep`, E7): the
        /// server's engine does; off by default, so a test's engine ends nothing it didn't ask for.
        public var sweepsRoles = false
        /// The Mac-wide test and build lock the witness reads its workers' waits from (`TestLock.standard()` for the
        /// user's node, which the server gives); none by default, so a test's engine reads no lock outside its root.
        public var lock: TestLock?
        /// Writes an AI summary's line for a prompt, blocking (`TeamSummaryWatch`): the user's node's server gives
        /// headless Claude on Haiku (`NodeSummaries.headless`); none by default, so a test's engine asks no model but the
        /// fake it gives.
        public var summarize: Summarizer.Generate?
        /// Writes an all-done batch's summary (headline and bullets) for its prompt, blocking (`AllDoneLook`): the user's
        /// node's server gives headless Claude with `BatchSummaryPrompts.system`; none by default (the written fallback).
        public var summarizeBatch: Summarizer.Generate?
        /// Writes a briefing for its prompt, blocking (`Requests.brief`): the user's node's server gives headless Claude
        /// with `BriefingPrompts.system`; none by default (the written template).
        public var summarizeBrief: Summarizer.Generate?
        public var confirmModelRefusal: (@Sendable (String) -> Bool)?
        /// The feature plugins (`PluginRegistry.standard()` by default; a test's own).
        public var plugins: [FeaturePlugin]?
        /// Where a plugin's page for a person's browser gets its listening socket (the wallet's signing page): the
        /// server gives the session host's (`WebBind.forServer`, H1's hold); none: bound in this process (`WebBind.direct`,
        /// a test's).
        public var pluginBind: WebBind?
        /// Who owns what an external plugin's program loads (`PluginProgram.trusted`): the kernel's answer. The server sets
        /// none; a test's engine in a box says what the machine outside has.
        var pluginOwners: Platform.Tools.OwnerReading = Platform.Tools.ownerAsRead
        /// Keeps the machine awake while a team works (`NodeKeepAwake`): the user's node's server gives the system's
        /// power; none by default, so a test's or a scratch node's engine holds no assertion on the Mac it runs on.
        public var keepAwake: NodeKeepAwake?

        /// Whether the node reopens the leads a host restart ended by itself: a test's, in place of `restart_reopens_leads`.
        public var reopensByItself: Bool?
        /// Whether the node counts as unlocked (its host welcomed it): a test's, in place of the link's state.
        public var unlockedForTests: (@Sendable () -> Bool)?
        /// What starts a lead the node reopens by itself: a test's, in place of `startLead` (`reopenEndedLeads`).
        public var reopenStartForTests: ((_ root: String, _ resume: Bool, _ done: @escaping (StartOutcome) -> Void) -> Void)?

        public init() {}
    }

}
