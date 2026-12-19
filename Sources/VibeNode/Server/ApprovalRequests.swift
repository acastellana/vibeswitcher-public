import Foundation
import VibeCore

/// The Mac's rule on the server (`VoiceRule.Mode.approval`; `ApprovalVoice`): a user's-voice request's caller checked
/// (its uid, the installed command line's code by its audit token, the guard rails), then a state change put to the
/// person at the Mac, Touch ID or the login password, the dialog naming what the server built of the request
/// (`approvalCard`), never the command line's words. Only then does it go on as on Linux (`voiced`: the action id, the
/// card's code, the vault's record, the act).
///
/// - Cheap and silent first: an action id that isn't one, or a card refused (its code, its kind, gone), is answered
///   before any dialog; a request whose caller fails is refused by `ApprovalVoice` before it asks.
/// - Off the server's queue: the dialog waits for a person (up to `ApprovalVoice.System`'s timeout), on `approvals`, a
///   queue of its own; the live sessions and the card are read on `queue` first.
/// - One at a time: while one approval waits at the Mac, another state change is refused, saying so, rather than
///   stacking dialogs (a process that passes the caller checks could otherwise queue them faster than a person reads).
extension Requests {
    static let approvalUnset = "the Mac's rule has no authenticator on this server"
    /// While another request's dialog is open at the Mac: this one isn't asked. Never "answer it": the open one may be
    /// another process's, and its word tells.
    static let approvalBusy = "another request's dialog is open at the Mac right now, so this one wasn't asked: run it again once that "
        + "dialog is gone. That dialog starts with its own word: if your terminal didn't print it, it isn't yours, cancel it"
    /// What settles a held builds folder before a switch, said with this server's own build's command line by its full
    /// path (a switch's target's command line is taken for nothing but the switch): look, accept the card it names, then
    /// the switch (or the new build's `start`) again.
    static func acceptBuildsLines(installRoot: String?, commit: String) -> String {
        let line = installRoot.map { NodeFolders.join(NodeFolders.join($0, commit), "bin/vibeswitcher") } ?? "vibeswitcher"
        return "run `\(line) config held \(HooksRequest.buildsName)`, then `\(line) config accept CARD` with the card it names, "
            + "then run the switch (or the new build's `vibeswitcher start`) again"
    }

    /// How long after a declined, cancelled, timed-out or unavailable dialog no other is shown.
    static let approvalCooldown: TimeInterval = 10

    func approvalVoice(_ request: NodeWire.Request, from facts: PeerFacts, token: Platform.PeerToken?,
                       reply: @escaping (NodeWire.Reply) -> Void) {
        approvalJudgment(request, from: facts, token: token) { [weak self] refused in
            if let refused { return reply(refused) }
            self?.voiced(request, from: facts, reply: reply)
        }
    }

    /// The Mac's voice on `request`: `done` on `queue` with nil when it is the user's (approved at the Mac for a state
    /// change), else the reply to give (a refusal, or a replayed action's first answer). Silent checks first, in this
    /// order, none of them asking: the action id; a card's code; the caller (`ApprovalVoice.callerRefusal`: uid, the
    /// command line's code, the Hardened Runtime, the guard rails); a replayed action id (answered as it was, `replies`,
    /// only to a caller that passed); a read then passes. A state change then: stopping and the host's welcome; the cooldown after a dialog that came
    /// to nothing; one dialog at a time; its text (`approvalCard`: refused when the decisive part can't fit). Only then
    /// is a dialog shown. On `queue`.
    /// `heldAsked`: the held builds folder was asked already for this request (a switch's, below).
    /// `firstCommit`: the plan `lead --init`'s first commit was read as for this request, before its dialog (below).
    func approvalJudgment(_ request: NodeWire.Request, from facts: PeerFacts, token: Platform.PeerToken?, heldAsked: Bool = false,
                          firstCommit: LeadInit.Plan? = nil, done: @escaping (NodeWire.Reply?) -> Void) {
        let refuse = { (why: String) in
            self.refusalNote(facts.pid, kind: request.kind, "refused \(request.kind) from pid \(facts.pid): not the user's voice: \(why)")
            done(.init(re: request.id, error: .init(.voice, "not the user's voice: \(why)")))
        }
        guard let approval else { return refuse(Self.approvalUnset) }
        let action = request.action?.lowercased()
        if Self.recorded.contains(request.kind), action.map({ UUID(uuidString: $0) != nil }) != true {
            return done(.init(re: request.id, error: .init(.badArgs, "\(request.kind) needs an action id (a UUID)")))
        }
        let isWindowPair = request.kind == "window.pair"
        if let why = approval.callerRefusal(kind: request.kind, args: request.args, peer: token, facts: facts, live: live, uid: rule.uid, window: isWindowPair) { return refuse(why) }
        if Self.carded.contains(request.kind), let refusal = cardRefusal(request) { return done(refusal) }
        // A pairing that can't be kept is refused before its dialog; a key whose last dialog came to nothing waits (per key).
        if isWindowPair {
            if let refusal = windowPairRefusal(request) { return done(refusal) }
            if let id = Self.windowKey(request.args)?.id, let wait = windowCooldown.remaining(id, now: approvalNow()) {
                return refuse("a dialog for this window's key came to nothing a moment ago, so none is shown for \(Int(wait.rounded(.up))) s more: pair again then")
            }
        }
        // An errand card's act: its own check (the gate, the card's code and state, a reply that fits or one shaped like a
        // secret not yet confirmed), before any dialog, as `voiced` does before the record;
        // after the caller's checks, so only the command line learns whether a code is a card's.
        if Self.errandActs.contains(request.kind), let refusal = errandRefusal(request) { return done(refusal) }
        // One the committed state says this action id did already (its reply lost, the command line asking again): no
        // second dialog; on to its record, whose retry (`errandRetry`) judges its arguments and caller and does nothing
        // new. (A mute's never: it is judged as a new one, as `errandRefusal` says.)
        if Self.errandActs.contains(request.kind), request.kind != "errand.mute", let action, let card = request.args?["card"]?.string,
           errands?.ledgerAck(kind: request.kind, card: card, act: action) != nil {
            return done(nil)
        }
        // An action this server answered already: its answer again, no dialog (`voiced` would answer it so after one).
        // Only to a caller that passed the checks above: an action id alone gets nothing.
        // One being done now (its first request's dialog was agreed to): said so, no second dialog for one action. Either
        // only with the first's arguments: with others, that it was recorded so, and nothing of it, no dialog either.
        if let action, let again = kept(request, action: action) { return done(again) }
        guard NodeWire.changesState(request.kind) else { return done(nil) }
        // What `voiced` would answer after the dialog, answered before it: no dialog for a request that can't go on (and
        // a `not-yet` the command line asks again would ask the person twice).
        guard !stopping else { return done(.init(re: request.id, error: .init(.stopping, "the node is stopping"))) }
        guard approvalLinkWelcomed?() ?? (link.state == .connected) else {
            return done(.init(re: request.id, error: .init(.notYet, "the server's link to its host isn't welcomed yet: retry")))
        }
        // A switch the held builds folder would refuse after the dialog: refused before it, with the exact lines that
        // settle it (the Mac spec's "S2"; a fresh install changes that folder's listing). Asked off `queue`: the
        // vault's calls go to the host.
        if request.kind == WireKinds.BuildSwitch.kind, !heldAsked {
            let held = switchHeld ?? { [home, vault = link.vault] in
                HeldChange.refusal(SwitchRequest.heldNames, home: home, vault: vault, accept: SwitchRequest.acceptFirst)?.text
            }
            let accept = Self.acceptBuildsLines(installRoot: installRoot, commit: commit)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let why = held()
                self?.queue.async {
                    guard let self else { return }
                    if let why {
                        self.refusalNote(facts.pid, kind: request.kind, "refused \(request.kind) from pid \(facts.pid) before its dialog: \(why)")
                        return done(.init(re: request.id, error: .init(.refused, "\(why). Nothing was asked or switched: \(accept)")))
                    }
                    self.approvalJudgment(request, from: facts, token: token, heldAsked: true, firstCommit: firstCommit, done: done)
                }
            }
            return
        }
        // The Mac's `lead --init`: the folder planned again, off `queue`, and refused before any dialog unless it is the
        // plan the terminal listed (`firstCommitBeforeDialog`); the dialog names that plan.
        if request.kind == WireKinds.Lead.kind, request.args?["firstCommit"] != nil, firstCommit == nil {
            return firstCommitBeforeDialog(request, refuse: { [weak self] refused in
                self?.refusalNote(facts.pid, kind: request.kind, "refused \(request.kind) from pid \(facts.pid) before its dialog: \(refused.error?.message ?? "")")
                done(refused)
            }, go: { [weak self] plan in
                self?.approvalJudgment(request, from: facts, token: token, heldAsked: heldAsked, firstCommit: plan, done: done)
            })
        }
        // A pending switch's follow-up (`build.installed`, `build.switch`, `build.seal` naming `pending`): the user approved
        // it once, at the Mac, for exactly this commit and until its window ends (`PendingSwitches.bound`): no second
        // dialog. The caller's checks above still ran; anything the approval doesn't bind is refused, never asked.
        if PendingSwitches.boundKinds.contains(request.kind), request.args?["pending"] != nil {
            switch pendingSwitches.bound(kind: request.kind, args: request.args) {
            case .bound:
                say(about: request.kind, "\(request.kind) from pid \(facts.pid): taken under the pending switch the user approved at the Mac")
                return done(nil)
            case .refused(let why):
                refusalNote(facts.pid, kind: request.kind, "refused \(request.kind) from pid \(facts.pid): \(why)")
                return done(.init(re: request.id, error: .init(.refused, why)))
            case .unbound: break
            }
        }
        if let until = approvalQuietUntil, approvalNow() < until {
            return refuse("a dialog came to nothing a moment ago (declined, cancelled, timed out or not shown), so none is shown for \(Int(Self.approvalCooldown)) s: run it again then")
        }
        if approvalsPending > 0 { return refuse(Self.approvalBusy) }
        let card: String
        switch approvalCard(request, firstCommit: firstCommit) {
        case .failure(let refusal):
            refusalNote(facts.pid, kind: request.kind, "refused \(request.kind) from pid \(facts.pid): \(refusal.why)")
            return done(.init(re: request.id, error: .init(.refused, refusal.why)))
        case .success(let text): card = text
        }
        let (live, uid, queue) = (self.live, rule.uid, self.queue)
        // The restart a `journal.ack`'s dialog names (`journalAckParts`), as the card was built: only it is acknowledged.
        let ackShows = JournalAck.Approved(restartAt: engine?.hostRestart?.at)
        approvalsPending += 1
        approvals.async { [weak self] in
            let voice = approval.judge(kind: request.kind, card: card, args: request.args, peer: token, facts: facts, live: live, uid: uid, window: isWindowPair)
            queue.async {
                guard let self else { return }
                self.approvalsPending -= 1
                let windowKey = isWindowPair ? Self.windowKey(request.args)?.id : nil
                if case .notUser(let why) = voice {
                    self.approvalQuietUntil = self.approvalNow().addingTimeInterval(Self.approvalCooldown)
                    if let windowKey { self.windowCooldown.cameToNothing(windowKey, now: self.approvalNow()) }
                    return refuse(why)
                }
                if let windowKey { self.windowCooldown.approved(windowKey) }
                self.say(about: request.kind, "\(request.kind) from pid \(facts.pid): approved at the Mac")
                // The first commit approved, by its action: only that action's act makes it (`leadWithFirstCommit`).
                if firstCommit != nil, let action, let digest = request.args?["firstCommit"]?.string { self.approvedFirstCommits[action] = digest }
                // The restart the ack's dialog named, by its action: only that action's act marks it (`journalAck`).
                if request.kind == WireKinds.JournalAck.kind, let action { self.approvedAcks[action] = ackShows }
                done(nil)
            }
        }
    }
}
