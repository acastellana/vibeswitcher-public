import Foundation

/// workflow.md's guard rails: its test, regression and setup commands, which run under the lead's tool server when merge tests a
/// branch (whoever writes them runs code as the lead), and the settings a worker could loosen to get its work merged
/// or to start more of itself (the merge policy and what it holds back, the records' folder, the limits on workers,
/// slots and finders, whether finished work moves on by itself, and the remote merge_remote brings commits in from; the Mac-wide limits on sessions and load are Settings', see `MacLimits`). The file is in the project's `.vibeswitcher` folder, which every session of the team can write (Bash
/// isn't held by the roles' deny rules), and a worker edits its worktree's copy freely. So the vault keeps a hash of
/// each as the lead last set it with configure, and merge and start_worker refuse, naming the setting, when the file
/// says something else.
extension LeadVault {
    public static let guardedKeys = ["test_command", "regression_command", "init_command", "done_check_command", "done_check_min", "merge_policy", "sensitive_paths", "strict_paths", "records_dir",
                                     "max_workers", "heavy_slots", "audit_finders", "audit_nit_cap", "codex_verifier", "auto_advance",
                                     "risk_lines", "risk_model", "audit_sample_percent", "small_task_min", "merge_batching", "remote", "security_audit_model",
                                     // The verifier's model by its name (the independent review of 2026-11-29): the floor keeps
                                     // only whether it differs from the workers' (`LeadReviewFloor.verifierDifferent`), so two
                                     // choices hashed alike there; as a rail its change is held, a terminal's to accept.
                                     "verifier_model"]
        // The project's settings for its boxes (SandboxPolicy, the session sandbox plan's SB-D16): read as written.
        + SandboxPolicy.keys

    /// A guard rail as the team reads it (a limit left out is its default, "ask-all" is ask_all); a key this build
    /// doesn't read itself, as written. Empty when it isn't set.
    public static func guardedValue(_ key: String, in workflow: LeadWorkflow) -> String {
        switch key {
        case "test_command": return workflow.testCommand ?? ""
        case "init_command": return workflow.initCommand ?? ""
        case "regression_command": return workflow.regressionCommand ?? ""
        case "done_check_command": return workflow.doneCheckCommand ?? ""
        case "done_check_min": return String(workflow.doneCheckMinutes)
        case "merge_policy": return workflow.mergePolicy?.rawValue ?? ""
        case "sensitive_paths": return workflow.sensitivePaths?.joined(separator: ", ") ?? ""
        case "strict_paths": return workflow.strictPaths?.joined(separator: ", ") ?? ""
        case "max_workers": return String(workflow.maxWorkers)
        case "heavy_slots": return workflow.heavySlots.map(String.init) ?? ""
        case "audit_finders": return String(workflow.auditFinders)
        case "audit_nit_cap": return String(workflow.auditNitCap)
        case "codex_verifier": return workflow.codexVerifier.rawValue
        case "auto_advance": return String(workflow.autoAdvance)
        case "merge_batching": return workflow.mergeBatching.rawValue
        case "risk_lines": return String(workflow.riskLines)
        case "risk_model": return String(workflow.riskModel)
        case "audit_sample_percent": return String(workflow.auditSamplePercent)
        case "small_task_min": return String(workflow.smallTaskMin)
        // Left out: docs/lead; empty (or not a folder in the repository): local, in .vibeswitcher; outside the project:
        // its absolute path, so a worker's edit of it holds the merge as any other guard rail's does.
        case "records_dir": return workflow.recordsDir ?? workflow.recordsOutside ?? ""
        // Left out: origin.
        case "remote": return workflow.remote ?? ""
        // Left out: mythos.
        case "security_audit_model": return workflow.securityAuditModel
        // Left out: audits on another model than the workers' (`LeadWorkflow.auditModel`).
        case "verifier_model": return workflow.verifierModel ?? ""
        default: return workflow.settings[key] ?? ""
        }
    }

    /// The guard rails guarded after records were first kept, which a record that holds rails but not these takes at their
    /// default (`SandboxPolicy.baseline`), never as the file says now: a worker's edit made before the upgrade (a
    /// `sandbox: off`, another verifier) is then a change held for the user's accept, never taken on first sight (the
    /// independent review of 2026-11-29, round 2: an old record took `verifier_model` from the file at the next
    /// settings check). A project that set one of them on purpose is held once after the upgrade, until it is accepted
    /// (`config accept`, or the lead's configure of it).
    public static let laterGuardedKeys: Set<String> = Set(SandboxPolicy.keys + ["verifier_model", "security_audit_model", "done_check_command", "done_check_min"])

    /// The hash a later-guarded key's value has when workflow.md leaves it out.
    public static func defaultHash(_ key: String) -> String { hash(guardedValue(key, in: LeadWorkflow())) }

    /// What configure records: the rails it set (`given`), and each rail the vault has no record of yet as the file had
    /// it before (`before`), but a later-guarded key at its default where rails are recorded (`SandboxPolicy.baseline`):
    /// configuring another key never takes a worker's edit of one of those as the lead's.
    public static func configureHashes(before: LeadWorkflow, given: [String: String], recorded: [String: String]) -> [String: String] {
        SandboxPolicy.baseline(guardedHashes(before).filter { recorded[$0.key] == nil }, recorded: recorded).merging(given) { $1 }
    }

    /// The guard rails' hashes, by key, of what the file says.
    public static func guardedHashes(_ workflow: LeadWorkflow) -> [String: String] {
        Dictionary(uniqueKeysWithValues: guardedKeys.map { ($0, hash(guardedValue($0, in: workflow))) })
    }

    /// What the lead last set the guard rails to, as hashes by key; nil when nothing is recorded yet. Not the agents'
    /// config the vault seals beside them (`guardedRecord`).
    public func guardedSettings(root: String) throws -> [String: String]? {
        try guardedRecord(root: root).map { $0.filter { !ConfigSeal.isVaultKey($0.key) } }
    }

    /// Everything the vault keeps with the guard rails: theirs, and the agents' config's (`ConfigSeal`).
    public func guardedRecord(root: String) throws -> [String: String]? {
        guard case .guarded(let hashes) = try call(.guarded(root: root)) else { throw Self.unexpected }
        return hashes
    }

    /// The project's settings for its boxes (`SandboxPolicy`), from `workflow`'s `sandbox*` keys as the vault holds them
    /// accepted (`acceptedSandbox`), every path judged against `home` and the project's `root`; the first refusal
    /// otherwise, and one when the vault can't be asked. Only read: nothing is recorded (`changedSettings` records what
    /// it has nothing for, which would take a worker's `sandbox: off` on first sight).
    public func sandboxPolicy(_ workflow: LeadWorkflow, root: String, home: String = VibePaths.accountHome) -> Result<SandboxPolicy, SandboxRefusal> {
        // None set: the standard settings, whatever is recorded, and the vault isn't asked (a run is as it always was).
        if SandboxPolicy.keys.allSatisfy({ Self.guardedValue($0, in: workflow).trimmingCharacters(in: .whitespaces).isEmpty }) {
            return .success(.standard)
        }
        let recorded: [String: String]?
        do { recorded = try guardedSettings(root: root) } catch {
            return .failure(SandboxRefusal(value: "the sandbox* keys", reason: "the session host couldn't say what the user accepted of them (\(error))"))
        }
        return SandboxPolicy.read(Self.acceptedSandbox(workflow, recorded: recorded), home: home, root: root)
    }

    /// `workflow` with each `sandbox*` key as the user accepted it: as written where its hash is the one the vault
    /// records, else unset (its default, the tighter one for every key). The vault keeps hashes only, so a value
    /// accepted before an edit can't be told: an edit not accepted, or a key with nothing recorded, never widens a box.
    public static func acceptedSandbox(_ workflow: LeadWorkflow, recorded: [String: String]?) -> LeadWorkflow {
        var accepted = workflow
        for key in SandboxPolicy.keys where recorded?[key] != hash(guardedValue(key, in: workflow)) {
            accepted.settings[key] = nil
        }
        return accepted
    }

    /// These settings are the lead's now (the app, or the repository's lead); the others stay as recorded.
    public func setGuardedSettings(_ hashes: [String: String], root: String) throws {
        _ = try call(.setGuarded(root: root, hashes: hashes))
    }

    /// The guard rails in `workflow` that aren't what the lead last set: each key, and what the file says now (as
    /// written; a line left out, as it reads). One
    /// with nothing recorded yet (a lead that never set it, a vault that began empty, a key guarded since) is
    /// recorded as it is.
    public func changedSettings(_ workflow: LeadWorkflow, root: String) throws -> [(key: String, value: String)] {
        let now = Self.guardedHashes(workflow)
        let recorded = try guardedSettings(root: root) ?? [:]
        let unrecorded = SandboxPolicy.baseline(now.filter { recorded[$0.key] == nil }, recorded: recorded)
        if !unrecorded.isEmpty { try setGuardedSettings(unrecorded, root: root) }
        return Self.guardedKeys.filter { (recorded[$0] ?? unrecorded[$0]) != nil && (recorded[$0] ?? unrecorded[$0]) != now[$0] }.map { ($0, workflow.settings[$0] ?? Self.guardedValue($0, in: workflow)) }
    }
}
