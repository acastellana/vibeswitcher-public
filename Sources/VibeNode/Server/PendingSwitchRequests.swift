import Foundation
import VibeCore

/// `build.pending` and `build.installed` in the server (`PendingSwitches`): the one approval of a switch made at the
/// node's next quiet moment, and the install's change of the builds folder recorded as the node's own act.
///
/// - `build.pending` (the user's voice: the Mac's dialog, Linux's typed code): `commit` approved for `within` seconds
///   (or, with `cancel`, the open one ended). Every lead is told, so it can hold off starting workers.
/// - `build.installed`, under that approval (`pending`): the builds folder sealed as the install left it when it is the
///   install of `commit` alone and the folder before it was the accepted one (`SwitchSealCheck.sealBuilds`): recorded,
///   so the install raises no held-config card and holds no project's work. Anything else stays held as before.
/// - `build.switch` and `build.seal` naming `pending` are taken only while that approval binds them (`bound`), and on
///   the Mac without a second dialog (`approvalJudgment`).
/// - Each end of an approval is recorded in the vault under its action id (`pendingEndedKind`, subject the end:
///   cancelled, replaced, switched, failed, expired), where no session writes: the record a later server reads from the
///   root's file takes its phase from there (`pendingVouch`), so a file rewritten to an open phase reopens nothing.
/// - What is open is the vault's to say, never the file's or a server's memory (the re-review of round 2: a file moved
///   aside and the server child killed before an end left the vault vouching for an approval no server held): the
///   user's cancel and every new approval end each approval the vault holds open (`vaultOpenApprovals`), whether or not
///   a server holds it, before their reply (not recorded, not done); a server's start ends each open one its vouched
///   record doesn't name (`settlePendingSwitch`); and a handover's use is recorded (`pendingUsedKind`) before the
///   handover is asked, so the approval switches nothing again whatever the file says after.
/// - Every step under an approval goes through the vault's own check at the moment it acts, never a check the server made
///   earlier (the re-review of round 3's N1: a cancel answered while a switch under it was in flight, and the switch
///   then handed over): the handover's use is one compare-and-set in the vault (`LeadVaultV2.Pending`: open, then
///   recorded as used, under the vault's lock); the install's record and the seal after the switch are judged there
///   too; and an end (a cancel, a replacement) is refused there once the use was recorded, so the user hears that the
///   switch was asked already, never "cancelled" for a switch that goes on.
extension Requests {
    /// The pending switch's record, in the node's root (the new build's server reads it at its start).
    static func pendingFile(root: URL) -> URL { root.appendingPathComponent(PendingSwitches.fileName) }

    /// Why a bound kind's `pending` isn't taken now, or nil (none named, or bound). On any thread.
    func pendingRefusal(_ request: NodeWire.Request) -> String? {
        if case .refused(let why) = pendingSwitches.bound(kind: request.kind, args: request.args) { return why }
        return nil
    }

    /// The vault's record of an approval's end (under its action id; subject: the end), and what it digests.
    static let pendingEndedKind = LeadVaultV2.Pending.endedKind
    static func pendingEndDigest(_ commit: String) -> String { LeadVaultV2.Pending.endDigest(commit) }
    /// What an end recorded for an approval whose commit this server doesn't know digests (read back as cancelled).
    static let pendingEndUnknownDigest = LeadVaultV2.Pending.endUnknownDigest

    /// The vault's record that an approval's handover was asked (under its action id): recorded in the act of its check.
    static let pendingUsedKind = LeadVaultV2.Pending.usedKind
    static func pendingUsedDigest(_ commit: String) -> String { LeadVaultV2.Pending.usedDigest(commit) }

    /// `pending`'s approval's arguments as its request carried them (the vault's record holds their digest).
    static func pendingArgsLine(_ pending: PendingSwitch) -> String {
        var args: [String: NodeWire.Value] = ["commit": .string(pending.commit)]
        if let within = pending.within { args["within"] = .int(within) }
        return String(decoding: NodeWire.line(args), as: UTF8.self)
    }

    /// `step` under the approval `named` for `commit`, judged by the vault now (a use: recorded as used in the same act):
    /// nil when it goes, else why not. The approval's arguments are this server's record of it, which must be that one.
    /// Off `queue` (a call to the host).
    func pendingStep(_ step: LeadVaultV2.Pending.Step, named: String, commit: String) -> String? {
        guard let current = pendingSwitches?.current, current.action == named.lowercased(), current.commit == commit else {
            return "no pending switch of the node's has that approval now (it was replaced, or never made): nothing was done under it"
        }
        do {
            try actionRecord.pendingStep(current.action, args: Self.pendingArgsLine(current), step: step)
            return nil
        } catch let refused as LeadVaultV2Client.Refused where !refused.unanswered {
            return "the vault holds the approval for \(commit.prefix(12)) no longer open: \(ConfigSeal.inert(refused.description, limit: 300)) Nothing was done under it"
        } catch {
            return "the vault couldn't be asked whether the approval for \(commit.prefix(12)) is open (\(ConfigSeal.inert("\(error)", limit: 200))): nothing was done under it; run it again"
        }
    }

    /// What `endApprovals` did: the first failure's why (the vault not asked, or another refusal), and the approvals whose
    /// handover's use the vault recorded first (`LeadVaultV2.Pending.usedAlready`): those can't end so.
    struct Ended {
        var failed: String?
        var used: [String] = []
    }

    /// The approvals the vault holds open now: each `build.pending` it recorded within the longest window (and ten
    /// minutes), not refused or failed, with no end and no use recorded under its action, but those in `except`. A cancel's
    /// own request is a `build.pending` too: ended with the rest, which ends nothing. Throws while the vault can't be
    /// asked. Off `queue` (a call to the host).
    /// `before`: only those recorded before then (a server's start: one recorded since came to this server).
    func vaultOpenApprovals(except: Set<String>, before: Date? = nil) throws -> [LeadVaultV2.UserAction] {
        let actions = try actionRecord.userActions(since: Date().timeIntervalSince1970 - PendingSwitches.longestWindow - 600)
            .filter { action in before.map { action.at < $0.timeIntervalSince1970 } ?? true }
        let closed = Set(actions.filter { $0.kind == Self.pendingEndedKind || $0.kind == Self.pendingUsedKind }.map { $0.action.lowercased() })
        var seen = Set<String>()
        return actions.filter { action in
            let id = action.action.lowercased()
            guard action.kind == WireKinds.BuildPending.kind, action.outcome?.done != false, !closed.contains(id), !except.contains(id) else { return false }
            return seen.insert(id).inserted
        }
    }

    /// Records `end` in the vault for each of `approvals` (`known`: the one whose commit this server knows), now; the
    /// first failure's why, or nil. Off `queue`.
    func endApprovals(_ approvals: [String], as end: String, known: PendingSwitch?) -> Ended {
        var ended = Ended()
        for approval in approvals {
            let digest = known?.action == approval.lowercased() ? Self.pendingEndDigest(known!.commit) : Self.pendingEndUnknownDigest
            do { _ = try actionRecord.endPending(approval, subject: end, digest: digest) } catch let refused as LeadVaultV2Client.Refused
                where !refused.unanswered && refused.description.hasPrefix(LeadVaultV2.Pending.usedAlready) {
                ended.used.append(approval.lowercased())
            } catch {
                ended.failed = "\(error)"
                return ended
            }
        }
        return ended
    }

    /// Records in the vault that `pending`'s approval ended `as` (off `queue`), asked again every 2 s while the vault
    /// can't be asked, `tries` times; `done` (from any thread): nil once recorded, else why not.
    func recordPendingEnd(_ pending: PendingSwitch, as end: String, tries: Int, done: ((String?) -> Void)? = nil) {
        let (client, note) = (actionRecord, self.note)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                _ = try client.endPending(pending.action, subject: end, digest: Self.pendingEndDigest(pending.commit))
                done?(nil)
            } catch let refused as LeadVaultV2Client.Refused where !refused.unanswered {
                // The vault's own no (its handover's use recorded first): asking again changes nothing.
                note("build.pending \(pending.commit): its end (\(end)) isn't recorded: the vault says \(refused.description)")
                done?(refused.description)
            } catch {
                guard tries > 1 else {
                    note("build.pending \(pending.commit): its end (\(end)) isn't recorded in the vault: \(error)")
                    done?("\(error)")
                    return
                }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) { [weak self] in
                    guard let self else { done?("the server ended"); return }
                    self.recordPendingEnd(pending, as: end, tries: tries - 1, done: done)
                }
            }
        }
    }

    /// `from`: the requesting process, the command line that waits for the quiet moment and switches (an approval's).
    func buildPending(_ request: NodeWire.Request, from waiter: pid_t? = nil, reply: @escaping (NodeWire.Reply) -> Void) {
        // Read now, while the request's process is the one that asked (its pid given again later is another).
        let waiter = waiter.flatMap { Platform.Processes.link($0) }
        guard let commit = request.args?["commit"]?.string, NodeUnit.isCommit(commit) else {
            return reply(.init(re: request.id, error: .init(.badArgs, "build.pending needs commit, 40 lowercase hex digits")))
        }
        if request.args?["cancel"]?.bool == true {
            // Every approval the vault holds open, and this server's own (whatever its phase: the vault judges it), is
            // ended as cancelled in the vault first; this server's record is cancelled only once the vault recorded it.
            // One whose handover's use the vault recorded first isn't cancelled: the switch was asked already, and the
            // user hears so. A cancel asked again records again what wasn't.
            let mine = pendingSwitches.current.flatMap { [.approved, .installed, .switching, .cancelled].contains($0.phase) ? $0 : nil }
            let this = request.action?.lowercased()
            let queue = self.queue
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                func refused(_ why: String) { queue.async { reply(.init(re: request.id, error: .init(.refused, why))) } }
                // The cancel's own request (a `build.pending` too) closed whatever it ends: no later look takes it for an approval.
                defer { if let this { _ = self.endApprovals([this], as: "a cancel", known: nil) } }
                let open: [LeadVaultV2.UserAction]
                do { open = try self.vaultOpenApprovals(except: Set([this].compactMap { $0 })) } catch {
                    return refused("the vault couldn't be asked which approvals are open (\(ConfigSeal.inert("\(error)", limit: 200))): nothing was cancelled; run the cancel again")
                }
                var ending = open.map { $0.action.lowercased() }
                if let mine, !ending.contains(mine.action) { ending.append(mine.action) }
                guard !ending.isEmpty else { return refused("no pending switch to \(commit.prefix(12)) is open to cancel") }
                let ended = self.endApprovals(ending, as: "cancelled", known: mine)
                let mineUsed = mine.map { ended.used.contains($0.action) } ?? false
                let cancelledHere = ended.failed == nil && !mineUsed ? mine.flatMap { self.pendingSwitches.cancel(action: $0.action) } : nil
                let others = ending.count - (mine == nil ? 0 : 1) - ended.used.filter { $0 != mine?.action }.count
                self.note("build.pending \(commit): the user's cancel: \(ending.count - ended.used.count) approval\(ending.count - ended.used.count == 1 ? "" : "s") ended in the vault"
                          + (ended.used.isEmpty ? "" : ", \(ended.used.count) whose switch was asked already not") + (ended.failed.map { "; not all recorded: \($0)" } ?? ""))
                if let failed = ended.failed {
                    return refused("the cancel isn't recorded in the vault (\(ConfigSeal.inert(failed, limit: 200))): \(mine.map { "the switch to \($0.commit.prefix(12)) may still go; " } ?? "")run the cancel again")
                }
                if mineUsed, let mine {
                    return refused("the switch to \(mine.commit.prefix(12)) under its approval was asked already, so it can't be cancelled now: "
                                   + "if it doesn't complete, nothing switches again under it (the page and `vibeswitcher status` say how it ended)")
                }
                if cancelledHere == nil, others > 0 {
                    self.engine?.tellEveryLead("The pending switch was cancelled by the user: nothing switches. Start workers as usual.")
                }
                queue.async {
                    let also = mine == nil ? "" : others > 0 ? "; and \(others) other approval\(others == 1 ? "" : "s") the vault held open ended with it" : ""
                    let named = mine.map { "the pending switch to \($0.commit.prefix(12)) is cancelled" }
                        ?? "\(others) approval\(others == 1 ? "" : "s") the vault held open, with no record here, \(others == 1 ? "is" : "are") cancelled"
                    reply(.init(re: request.id, typed: WireKinds.BuildPending.Result(commit: mine?.commit ?? commit, expires: nil, state: "cancelled", said: named + also)))
                }
            }
            return
        }
        guard let action = request.action?.lowercased() else {
            return reply(.init(re: request.id, error: .init(.badArgs, "build.pending needs an action id (a UUID)")))
        }
        guard installRoot != nil else {
            return reply(.init(re: request.id, error: .init(.refused, "this server has no install root to switch builds in")))
        }
        // What this server would refuse anyway, refused before anything open is ended (the review of round 3's N3).
        let within = request.args?["within"]?.int.map(TimeInterval.init)
        if let refused = PendingSwitches.approvalRefusal(commit: commit, action: action, from: notes?.notes.build, within: within) {
            return reply(.init(re: request.id, error: .init(.refused, refused.text)))
        }
        // Every approval the vault holds open and this server's own (whether or not either holds the other) is recorded as
        // replaced first: not recorded, nothing is approved; one whose switch was asked already (the vault recorded its
        // use first) can't be replaced, and nothing is approved. Then this one's own end, if one asked at the same time
        // recorded one.
        let current = pendingSwitches.current.flatMap { $0.action != action && [.approved, .installed, .switching].contains($0.phase) ? $0 : nil }
        let queue = self.queue
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            func refused(_ why: String) { queue.async { reply(.init(re: request.id, error: .init(.refused, why))) } }
            do {
                var ending = try self.vaultOpenApprovals(except: [action]).map { $0.action.lowercased() }
                if let current, !ending.contains(current.action) { ending.append(current.action) }
                let ended = self.endApprovals(ending, as: "replaced", known: current)
                if let failed = ended.failed {
                    return refused("an open approval couldn't be recorded as replaced in the vault (\(ConfigSeal.inert(failed, limit: 200))): nothing was approved; ask again")
                }
                if !ended.used.isEmpty {
                    let which = current.flatMap { ended.used.contains($0.action) ? "the switch to \($0.commit.prefix(12))" : nil } ?? "a switch"
                    return refused("\(which) under its approval is being handed over now: nothing was approved; ask again once it ends (the page and `vibeswitcher status` say when)")
                }
                if try self.actionRecord.userAction(action, kind: Self.pendingEndedKind) != nil {
                    return refused("another approval asked at the same time replaced this one: nothing was approved; ask again")
                }
            } catch {
                return refused("the vault couldn't be asked which approvals are open (\(ConfigSeal.inert("\(error)", limit: 200))): nothing was approved; ask again")
            }
            queue.async { self.approvePending(request, commit: commit, action: action, waiter: waiter, reply: reply) }
        }
    }

    /// `build.pending`'s approval, once nothing open is left unrecorded. On `queue`.
    private func approvePending(_ request: NodeWire.Request, commit: String, action: String, waiter: Platform.Processes.Link?,
                                reply: @escaping (NodeWire.Reply) -> Void) {
        guard let installRoot else {
            return reply(.init(re: request.id, error: .init(.refused, "this server has no install root to switch builds in")))
        }
        let within = request.args?["within"]?.int.map(TimeInterval.init)
        let from = notes?.notes.build
        switch pendingSwitches.approve(commit: commit, action: action, from: from, within: within, waiter: waiter) {
        case .failure(let refused):
            reply(.init(re: request.id, error: .init(.refused, refused.text)))
        case .success(let pending):
            let installed = FileManager.default.fileExists(atPath: NodeFolders.join(NodeFolders.join(installRoot, commit), "build-info"))
            note("build.pending \(commit): approved until \(NodeWire.dateText(pending.expires))" + (installed ? " (installed already)" : ""))
            if installed { pendingSwitches.installed() }
            reply(.init(re: request.id, typed: WireKinds.BuildPending.Result(
                commit: commit, expires: NodeWire.dateText(pending.expires), state: installed ? "installed" : "approved",
                said: "the node switches to \(commit.prefix(12)) at its first quiet moment, until \(PendingSwitches.clock(pending.expires)); every lead was told")))
        }
    }

    func buildInstalled(_ request: NodeWire.Request, reply: @escaping (NodeWire.Reply) -> Void) {
        guard let commit = request.args?["commit"]?.string, NodeUnit.isCommit(commit), let seen = Self.installSeen(request.args) else {
            return reply(.init(re: request.id, error: .init(.badArgs, "build.installed needs commit, pending, buildsBeforeListing and buildsAfter")))
        }
        switch pendingSwitches.bound(kind: request.kind, args: request.args) {
        case .unbound: return reply(.init(re: request.id, error: .init(.badArgs, "build.installed is taken only under a pending switch's approval (pending)")))
        case .refused(let why): return reply(.init(re: request.id, error: .init(.refused, why)))
        case .bound: break
        }
        let (home, vault, queue, note, pending, buildFiles) = (self.home, link.vault, self.queue, self.note, self.pendingSwitches!, self.buildFiles)
        let prefix = installRoot ?? NodeFolders.defaultPrefix(accountHome: home)
        // Every record that may seal the builds folder: the home's, each lead's project's, each held card's root.
        let roots = Set(link.sessions.filter { $0.isLive && LeadTeams.role(label: $0.label) == .lead }.map(\.cwd)
                        + (engine?.cards.list() ?? []).map(\.root)).sorted()
        let named = request.args?["pending"]?.string ?? ""
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // The vault's own check that the approval is open now (not this server's earlier one): else nothing is sealed.
            guard let self else { return }
            if let why = self.pendingStep(.install, named: named, commit: commit) {
                note("build.installed \(commit): refused: \(why)")
                return queue.async { reply(.init(re: request.id, error: .init(.refused, why))) }
            }
            // Only a build that is exactly root's list of what its install laid out (the review's I2): no list, a file
            // added, missing or changed, and nothing is sealed.
            let sealed = SwitchSealCheck.sealBuildsEverywhere(prefix: prefix, commit: commit, seen: seen, home: home, roots: roots, vault: vault,
                                                              files: { BuildFiles.installRefusal(prefix: prefix, commit: commit, read: buildFiles(commit)) })
            if !sealed.sealed.isEmpty { pending.installed() }
            note("build.installed \(commit): " + (sealed.sealed.isEmpty ? "the builds folder not recorded, it stays held: " + sealed.refusals.joined(separator: "; ")
                : "the node's own install recorded: the builds folder sealed as it left it"))
            queue.async {
                reply(.init(re: request.id, typed: WireKinds.BuildInstalled.Result(sealed: sealed.sealed, held: sealed.held, sealRefusals: sealed.refusals)))
            }
        }
    }

    /// Whether `pending` is an approval the vault vouches for as open (`pendingVouch`); nil while it can't be asked.
    func pendingApproved(_ pending: PendingSwitch) -> Bool? { pendingVouch(pending).map { $0 == .open } }

    /// What the vault says of `pending`, read from the root's file (the user's to write, so a session's too): `.none`
    /// unless it recorded `build.pending` under its action id with the digest of exactly its commit and window, its
    /// window counted from the vault's time; then `.ended` with the end recorded under that action (`pendingEndedKind`),
    /// else `.open`. Nil while the vault can't be asked (either record). Off `queue` (a call to the host).
    func pendingVouch(_ pending: PendingSwitch) -> PendingSwitches.Vouch? {
        let digest = LeadVaultV2.digest(Self.pendingArgsLine(pending))
        let recorded: LeadVaultV2.UserAction?, ended: LeadVaultV2.UserAction?, used: LeadVaultV2.UserAction?
        do {
            recorded = try actionRecord.userAction(pending.action, kind: WireKinds.BuildPending.kind)
            ended = try actionRecord.userAction(pending.action, kind: Self.pendingEndedKind)
            used = try actionRecord.userAction(pending.action, kind: Self.pendingUsedKind)
        } catch { return nil }
        guard let recorded, recorded.digest == digest, recorded.outcome?.done != false else { return PendingSwitches.Vouch.none }
        let window = min(pending.within.map(TimeInterval.init) ?? PendingSwitches.defaultWindow, PendingSwitches.longestWindow)
        guard pending.expires.timeIntervalSince1970 <= recorded.at + window + 120 else { return PendingSwitches.Vouch.none }
        if let ended {
            return .ended(ended.digest == Self.pendingEndDigest(pending.commit) ? PendingSwitches.endPhase(ended.subject) : .cancelled)
        }
        // Its handover asked (and its use recorded before): it switches nothing again, whatever the file says.
        if used != nil { return used?.digest == Self.pendingUsedDigest(pending.commit) ? .used : .ended(.cancelled) }
        return .open
    }

    /// At a server's start, off `queue`: the record read from the root's file checked against the vault
    /// (`verifyLoaded`), then each approval the vault holds open that it doesn't name ended ("dropped": no server holds
    /// it, so nothing shows or follows it; its file moved aside, or a server that ended between the vault's record and
    /// its own) and every lead told. Asked again every 2 s while the vault can't be asked, `tries` times, then every
    /// 30 s for as long as this server runs; meanwhile a record read binds and shows nothing.
    func settlePendingSwitch(tries: Int, started: Date = Date()) {
        guard let pending = pendingSwitches else { return }
        let wait: TimeInterval = tries == 60 ? 0 : tries > 0 ? 2 : 30
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self else { return }
            let again = { [weak self] in
                if tries == 1 { self?.note("the pending switch's record couldn't be checked against the vault yet: it binds nothing; asked again every 30 s") }
                self?.settlePendingSwitch(tries: max(0, tries - 1), started: started)
            }
            guard pending.verifyLoaded() else { return again() }
            // Only those recorded before this server started: one recorded since came to this server, its own to make.
            let stray: [LeadVaultV2.UserAction]
            do { stray = try self.vaultOpenApprovals(except: Set([pending.current?.action].compactMap { $0 }), before: started) } catch { return again() }
            guard !stray.isEmpty else { return }
            if let failed = self.endApprovals(stray.map(\.action), as: "dropped", known: nil).failed {
                self.note("build.pending: \(stray.count) approval\(stray.count == 1 ? "" : "s") the vault held open with no record here couldn't be ended (\(failed))")
                return again()
            }
            self.note("build.pending: \(stray.count) approval\(stray.count == 1 ? "" : "s") the vault held open with no record here ended")
            self.engine?.tellEveryLead("A pending switch's approval ended: the node's server started with no record of it, so nothing switches under it. Start workers as usual.")
        }
    }

    /// The pending switch for `status` and the page: its state and line, absent while there is none to show.
    var pendingSwitchValue: NodeWire.Value? {
        guard let shown = pendingSwitches?.shown() else { return nil }
        return try? NodeWire.Value(wire: shown)
    }
}

extension LeadEngine {
    /// Tells every running lead `text`, from the node (`deliver`, as `SwitchPark` tells its leads): the leads the host
    /// lists live now. From any thread; `done` hears on `queue` the roots told.
    public func tellEveryLead(_ text: String, done: (([String]) -> Void)? = nil) {
        tellEveryLead(text, tries: 30, done: done)
    }

    /// As above; while the link isn't welcomed (a server just started) it looks again every 2 s, `tries` times.
    private func tellEveryLead(_ text: String, tries: Int, done: (([String]) -> Void)?) {
        queue.async { [self] in
            guard link.state == .connected || tries <= 0 else {
                queue.asyncAfter(deadline: .now() + 2) { [weak self] in self?.tellEveryLead(text, tries: tries - 1, done: done) }
                return
            }
            leads.update(sessions: link.sessions, holders: holders)
            let roots = leads.leads.values.map(\.root).sorted()
            for root in roots { deliver(built: { text }, from: .system("vibeswitcher"), root: root, action: nil) }
            note("build: told \(roots.count) lead\(roots.count == 1 ? "" : "s"): \(text.prefix(120))")
            done?(roots)
        }
    }
}
