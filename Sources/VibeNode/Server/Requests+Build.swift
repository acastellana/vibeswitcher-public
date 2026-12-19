import Foundation
import VibeCore

extension Requests {
    // MARK: build.switch

    /// `build.switch` with `commit` (the start plan's S8b): `SwitchRequest`'s plan, handover and outcome, on the
    /// install root's builds, a handover refused while the seal holds a change under the builds folder or the unit's
    /// folder in this server's home (`HeldChange`). The host's notes are asked again after it, so `status` names the
    /// build that runs.
    /// The sessions that refuse a switch now (`SwitchRequest.blockers`), less the workers the engine's last look saw only
    /// waiting on their lead, which the switch parks (`parks`). On `queue`.
    func switchBlockersNow() -> (blockers: [String], parks: [String]) {
        let hinted = engine?.switchParkHint(link.sessions) ?? []
        let parked = Set(hinted.map(\.session))
        let holding = SwitchRequest.holding(link.sessions).filter { !parked.contains($0.id) }
        return (SwitchRequest.blockers(holding, describe: switchDoing), hinted.map(\.named))
    }

    /// What a session that holds a switch is doing and since when, by the node's last scan of it.
    func switchDoing(_ session: HostSession) -> String? {
        let scanned = sessions?.sessions.first { $0.hostID == session.id }
        return SwitchRequest.doing(session, status: scanned?.status, since: scanned?.statusSince, now: Date())
    }

    func buildSwitch(_ request: NodeWire.Request, reply: @escaping (NodeWire.Reply) -> Void) {
        guard let commit = request.args?["commit"]?.string else {
            return reply(.init(re: request.id, error: .init(.badArgs, "build.switch needs commit, 40 lowercase hex digits")))
        }
        guard let installRoot else {
            return reply(.init(re: request.id, error: .init(.refused, "this server has no install root to switch builds in")))
        }
        // A pending switch's (`pending`): taken only while its approval binds exactly this commit.
        if let why = pendingRefusal(request) { return reply(.init(re: request.id, error: .init(.refused, why))) }
        let pending = request.args?["pending"] == nil ? nil : pendingSwitches
        let named = request.args?["pending"]?.string ?? ""
        // A change under the builds folder or the unit's folder nobody accepted refuses the handover (`SwitchRequest`).
        let (home, vault) = (self.home, link.vault)
        let held: @Sendable () -> String? = {
            HeldChange.refusal(SwitchRequest.heldNames, home: home, vault: vault, accept: SwitchRequest.acceptFirst)?.text
        }
        // The workers that only wait on their lead are parked for it (`SwitchPark`): the engine's, on its queue.
        // Under a pending switch's approval, only while the vault holds it open at that instant: else none is parked, and the
        // switch goes no further (its use is refused too).
        let park: SwitchRequest.Park? = engine.map { engine in { [weak self] live, commit, done in
            DispatchQueue.global(qos: .userInitiated).async {
                if pending != nil, let self, let why = self.pendingStep(.prepare, named: named, commit: commit) {
                    self.note("build.switch \(commit): no worker parked: \(why)")
                    return engine.queue.async { done([]) }
                }
                engine.queue.async {
                    engine.parkForSwitch(live, commit: commit) { parked in done(parked.map(\.named)) }
                }
            }
        } }
        let seen = Self.installSeen(request.args)
        // A pending switch's install is recorded by `build.installed` under it, where the vault judges the approval: its
        // switch seals nothing of the builds folder itself.
        if pending != nil, seen != nil {
            return reply(.init(re: request.id, error: .init(.badArgs, "a pending switch's install is recorded by build.installed under its approval, not by its switch: send the switch with commit and pending alone")))
        }
        let run = { [weak self] (sealed: SwitchSealCheck.Sealed?) in
            guard let self else { return }
            // Before the handover is asked (the host ends this server for it), a keystroke's records are on disk.
            let engine = self.engine
            SwitchRequest(link: self.link, installRoot: installRoot, timing: self.switchTiming, held: held, park: park,
                          describe: { [weak self] in self?.switchDoing($0) }, running: self.runningBuild,
                          beforeHandover: { [weak self] in
                              // A pending switch's use: one compare-and-set in the vault, at this instant (open, then recorded as
                              // used): refused or not answered, no handover is asked.
                              if pending != nil {
                                  guard let self else { return "the node's server ended: nothing was handed over" }
                                  if let why = self.pendingStep(.use, named: named, commit: commit) { return why }
                              }
                              pending?.handingOver(commit)
                              engine?.recordsWritten()
                              return nil
                          }, stayed: {
                              // The host surely runs on the build before: the approval's one use is spent, it ends as failed.
                              pending?.handOverEnded(commit)
                          }, note: self.note).run(commit: commit) { [weak self] answer in
                self?.refreshNotes()
                // A handover only unconfirmed stays switching: the new build's start (`started`) or the window's grace
                // (`expireIfDue`) says how it went, never this server's guess.
                if case .done(let result) = answer, result.outcome == "handed-over" || result.outcome == "already" {
                    pending?.started(running: commit)
                }
                switch answer {
                case .done(var result):
                    if let sealed {
                        result.sealed = sealed.sealed
                        result.held = sealed.held
                        result.sealRefusals = sealed.refusals
                    }
                    // A completed handover to exactly `commit`, for `build.seal` (its one seal, its `from`): recorded
                    // under this request's action before the reply goes, from the switch's own outcome.
                    guard let self, let action = request.action?.lowercased(), result.outcome == "handed-over", result.commit == commit,
                          let from = result.from, NodeUnit.isCommit(from) else { return reply(.init(re: request.id, typed: result)) }
                    let (note, queue) = (self.note, self.queue)
                    Self.recordSwitched(action: action, from: from, to: commit, client: self.link.vaultV2, timing: self.switchTiming, note: note) { failure in
                        if let failure {
                            note("build.switch \(commit): the handover's record for build.seal wasn't written (\(failure)): the unit's change stays for `vibeswitcher config accept`")
                        }
                        queue.async { reply(.init(re: request.id, typed: result)) }
                    }
                    return
                case .refused(let code, let why):
                    let said = sealed.map { Self.sealWords($0) } ?? ""
                    reply(.init(re: request.id, error: .init(code, why + said)))
                }
            }
        }
        // `update`'s install: the builds folder sealed first, when the checks pass (`SwitchSealCheck`, a), so the
        // handover isn't refused for it.
        guard let seen, NodeUnit.isCommit(commit) else { return run(nil) }
        let (queue, note) = (self.queue, self.note)
        DispatchQueue.global(qos: .userInitiated).async {
            let sealed = SwitchSealCheck.sealBuilds(prefix: NodeFolders.defaultPrefix(accountHome: home), commit: commit, seen: seen, home: home, vault: vault)
            note("build.switch \(commit): " + (sealed.sealed.isEmpty ? "the builds folder not sealed: " + sealed.refusals.joined(separator: "; ") : "the builds folder sealed as the install left it"))
            queue.async { run(sealed) }
        }
    }

    /// What `update` saw of the builds folder around its install, when a request carries both hashes.
    static func installSeen(_ args: [String: NodeWire.Value]?) -> SwitchSealCheck.InstallSeen? {
        guard let lines = args?["buildsBeforeListing"]?.array, let after = args?["buildsAfter"]?.string else { return nil }
        let listing = lines.compactMap(\.string)
        guard listing.count == lines.count, !listing.isEmpty else { return nil }
        return .init(beforeListing: listing, after: after)
    }

    /// A refusal's tail saying what the seal did.
    static func sealWords(_ sealed: SwitchSealCheck.Sealed) -> String {
        (sealed.sealed.isEmpty ? "" : "; sealed first: " + sealed.sealed.joined(separator: ", "))
            + (sealed.refusals.isEmpty ? "" : "; " + sealed.refusals.joined(separator: "; "))
    }

    /// How long after its switch `build.seal` is taken.
    static let sealWithin: TimeInterval = 15 * 60

    /// The record `build.switch` writes under its action once it handed over (`switchedKind`, subject the build it
    /// switched from), and the record `build.seal` writes once it sealed (`sealedKind`): kinds of the vault's record of
    /// user actions, never requests.
    static let switchedKind = "build.switched"
    static let sealedKind = "build.sealed"
    /// `build.seal`'s check, seal and mark, one request at a time.
    static let sealings = DispatchQueue(label: "vibenode.build-seal", qos: .userInitiated)
    static func switchedDigest(from: String, to: String) -> String { LeadVaultV2.digest("build.switched \(from) \(to)") }

    /// A completed handover's record (`switchedKind`, under its switch's `action`, from `from` to `commit`), which
    /// `build.seal` is taken by, asked of the vault off every queue of the server's. The image that just took over may
    /// give no answer for a while (its one queue held by its own start on a busy machine, its connector's requests
    /// waiting): while the host gives none (`LeadVaultV2Client.Refused.unanswered`) the record is asked again,
    /// `timing.recordEvery` after each ask, until `timing.recordWait` has gone by since the first; the vault keeps one
    /// record however many asks reach it. The host's own refusal is its answer, and is never asked again. `done`, once,
    /// from any thread: nil when the vault has the record, else why it hasn't.
    static func recordSwitched(action: String, from: String, to commit: String, client: LeadVaultV2Client, timing: SwitchRequest.Timing,
                               note: @escaping (String) -> Void = { _ in }, done: @escaping (String?) -> Void) {
        askSwitched(1, until: Platform.Clock.steadyDate().addingTimeInterval(timing.recordWait), action: action, from: from, to: commit,
                    client: client, timing: timing, note: note, done: done)
    }

    private static func askSwitched(_ ask: Int, until deadline: Date, action: String, from: String, to commit: String, client: LeadVaultV2Client,
                                    timing: SwitchRequest.Timing, note: @escaping (String) -> Void, done: @escaping (String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                _ = try client.recordUserAction(action, kind: switchedKind, subject: from, digest: switchedDigest(from: from, to: commit))
                if ask > 1 { note("build.switch \(commit): the handover's record for build.seal is written (asked \(ask) times: the host gave no answer before)") }
                done(nil)
            } catch let refused as LeadVaultV2Client.Refused where refused.unanswered && Platform.Clock.steadyDate() < deadline {
                if ask == 1 { note("build.switch \(commit): the handover's record for build.seal has no answer yet (\(refused)): asked again") }
                SwitchRequest.arm(timing.recordEvery, on: timing.later) {
                    askSwitched(ask + 1, until: deadline, action: action, from: from, to: commit, client: client, timing: timing, note: note, done: done)
                }
            } catch {
                done("\(error)")
            }
        }
    }

    /// Why `build.seal` (its switch's `action`, `commit`, `from`) isn't taken, from the vault's records under that
    /// action: the switch recorded, its completed handover (written by this server after it, never a caller) to exactly
    /// `commit` from exactly `from` (the switch's own record of it, never the caller's word), within `sealWithin`, and
    /// no seal already. Nil: taken. Reads the vault.
    static func sealRefusal(action: String, commit: String, from: String, client: LeadVaultV2Client,
                            now: Double = Date().timeIntervalSince1970) -> String? {
        guard (try? client.userAction(action, kind: WireKinds.BuildSwitch.kind)) != nil else {
            return "build.seal is taken only with the action of a switch to \(commit): nothing was sealed"
        }
        guard let switched = try? client.userAction(action, kind: switchedKind),
              switched.digest == switchedDigest(from: switched.subject ?? "", to: commit), let recorded = switched.subject else {
            return "that switch to \(commit) didn't complete a handover to it (refused, failed, or another commit's): nothing was sealed"
        }
        guard recorded == from else { return "that switch was from \(recorded), not \(from): nothing was sealed" }
        guard now - switched.at <= sealWithin else {
            return "that switch is more than \(Int(sealWithin / 60)) minutes old: nothing was sealed (`vibeswitcher config held`)"
        }
        if (try? client.userAction(action, kind: sealedKind)) != nil { return "that switch's unit was sealed once already: nothing more is sealed" }
        return nil
    }

    /// `build.seal` (`WireKinds.BuildSeal`), naming its switch's action (`switchAction`): taken only as `sealRefusal` lets it, then the unit folder sealed when only
    /// its unit's `ExecStart` moved from the switch's recorded `from` to `commit`'s and the builds folder holds `commit`
    /// sealed (`SwitchSealCheck.sealUnit`); once (`sealedKind`). The vault and the disk are read off `queue`.
    func buildSeal(_ request: NodeWire.Request, reply: @escaping (NodeWire.Reply) -> Void) {
        guard let commit = request.args?["commit"]?.string, let from = request.args?["from"]?.string, NodeUnit.isCommit(commit), NodeUnit.isCommit(from),
              let action = request.args?["switchAction"]?.string?.lowercased(), UUID(uuidString: action) != nil else {
            return reply(.init(re: request.id, error: .init(.badArgs, "build.seal needs commit and from, each 40 lowercase hex digits, and switchAction, the switch's action id")))
        }
        if let why = pendingRefusal(request) { return reply(.init(re: request.id, error: .init(.refused, why))) }
        let (home, vault, client, queue, note) = (self.home, link.vault, link.vaultV2, self.queue, self.note)
        // One at a time (`sealings`): the check that none was sealed for this switch, the seal and its mark, so two
        // requests for one switch never both seal; the mark only once something was sealed, so a refusal (a read that
        // failed, a change since) leaves the switch's seal to a later request.
        let named = request.args?["pending"]?.string
        Self.sealings.async { [weak self] in
            // Under a pending switch's approval: the vault's own check now (its use recorded, ended by nothing but its switch).
            if let named {
                guard let self else { return queue.async { reply(.init(re: request.id, error: .init(.refused, "the node's server ended: nothing was sealed"))) } }
                if let why = self.pendingStep(.seal, named: named, commit: commit) {
                    return queue.async { reply(.init(re: request.id, error: .init(.refused, why))) }
                }
            }
            if let why = Self.sealRefusal(action: action, commit: commit, from: from, client: client) {
                return queue.async { reply(.init(re: request.id, error: .init(.refused, why))) }
            }
            // `current` as the follow-up moved it (c), then the unit's ExecStart (b).
            let before = request.args?["buildsBefore"]?.array.map { $0.compactMap(\.string) }
            let sealed = SwitchSealCheck.sealSwitch(unitFolder: NodeFolders.join(home, ".config/systemd/user"), unitFile: "\(NodeStarter.unitName).service",
                                                    prefix: NodeFolders.defaultPrefix(accountHome: home), from: from, to: commit, buildsBefore: before,
                                                    home: home, vault: vault)
            if !sealed.sealed.isEmpty {
                _ = try? client.recordUserAction(action, kind: Self.sealedKind, subject: commit, digest: Self.switchedDigest(from: from, to: commit))
            }
            note("build.seal \(commit): " + (sealed.sealed.isEmpty ? "nothing sealed: " + (sealed.refusals.isEmpty ? "nothing held" : sealed.refusals.joined(separator: "; "))
                : "sealed " + sealed.sealed.joined(separator: ", ") + (sealed.refusals.isEmpty ? "" : "; " + sealed.refusals.joined(separator: "; "))))
            queue.async { reply(.init(re: request.id, typed: WireKinds.BuildSeal.Result(sealed: sealed.sealed, held: sealed.held, sealRefusals: sealed.refusals))) }
        }
    }

}
