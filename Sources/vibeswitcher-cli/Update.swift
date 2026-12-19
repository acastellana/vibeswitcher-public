import Foundation
import VibeCore
import VibeNode

/// `vibeswitcher update [COMMIT | --wait]` (2026-11-24, the lead's ask after the user's first switch took some ten commands):
/// one command and one code from the user's terminal for what took an install, two accepts and a switch.
///
/// 1. The target: COMMIT, or, with none, the newest installable build a look now finds (`update.check`: a tip the
///    repository's owner pushed to v2 with no failed full CI run, ahead of the running build; 2026-12-05, the
///    installers' `voucher_rule`), said with a newer tip a failed full run holds back and each workflow's state. `--wait` waits for that one (`UpdateWatch.wait`: a read loop, bounded,
///    stopped with the reason when a workflow fails; Ctrl-C leaves nothing) and then goes on with it. None installable:
///    said, and nothing asked. The command line must run from an installed build on the user's node (as `switch`).
/// 2. What refuses a switch now (a live worker or verifier) refuses it before anything is asked. So does a builds folder
///    that isn't the accepted one: its change is shown alone, a card of its own (`config held --only`) that can be
///    accepted alone, with what the node's own look at GitHub says of the commit, and nothing is run, not even the
///    checks below (the seamless-install report's D1).
/// 2b. The preflight (`UpdateInstall.preflight`: the build's install-node `--check-only`, run as 4 runs it): every
///    refusal that needs no build (on v2 and CI green, the toolchain, the libraries the commit declares against this
///    installer's, the prerequisites, the room) comes in seconds, before the code; each check it passed said.
/// 3. The confirmation (`NodeTexts.update`): from and to, how far, what it runs, what its code accepts beside the
///    switch (the builds folder as this install leaves it, the unit's `ExecStart` naming the target) and what stays
///    held; then ONE typed code.
/// 4. The install: the install-node of the build this command line runs from, proved by its own image, which `current`
///    must name, run only while the builds folder is the accepted one (nothing of it held, unchanged since the vault's
///    look and while the code was asked: `SwitchSealCheck.installScript`), opened once and checked against the
///    listing's line for it (`openScript`), its bytes read once into sealed memory and the file checked again
///    (`sealedScript`), run from that copy with `--self` (`bash /dev/fd/N`; an older install-node, without `--self`,
///    from the checked descriptor), in a transient scope of the
///    user's systemd manager (`systemd-run --user --scope`: what it starts is never the user's voice; no manager, no
///    update), under `env -i HOME=… PATH=/usr/bin:/bin` as its header says, with no controlling terminal and stdin
///    /dev/null, its output on this terminal. The builds folder's listing is read before and after it
///    (`SwitchSeal`): the top-level entries it changed must be the install's alone (`SwitchSealCheck.installChange`). A
///    failed install switches nothing, and a build folder it left that wasn't there before is removed.
/// 5. `build.switch` with the code and both listing hashes: the server seals the builds folder first when its checks
///    pass (`SwitchSealCheck`, a). Then what `switch` does after a handover: the server that stays and a paired page's
///    listener waited for (`SwitchSettle`), the follow-up (the unit and `current`), and, on a node under systemd,
///    `build.seal` with the same action and code: the unit folder sealed when only its unit's `ExecStart` moved (b).
/// 6. What still waits, in one line (`StatusCommand.waitingLine`), and what stays held.
///
/// A scratch node takes `--test-installer PROGRAM` in place of install-node (run as `PROGRAM COMMIT PREFIX`, none of the
/// checks of 4), or `--test-build FOLDER` for the build its command line "runs from" (every check of 4, its script run
/// with `--prefix`) with `--test-scope PROGRAM` standing in for systemd-run (a test never asks the user's manager), and
/// `--test-hold DIR` (`hold`); the user's node refuses each.
///
/// A new build's integrity rests on install-node verifying what it fetches (the commit by its hash, CI's runs, its own
/// bytes against the commit's blob): the layout check after it (`SwitchSealCheck.layoutRefusal`) compares the build
/// with its own `build-info`, so it says the folder is whole, not that it is the commit's.
enum UpdateCommand {
    static let usage = "usage: vibeswitcher update [COMMIT | --wait] [--long]"

    static func run(_ arguments: [String]) -> Int32 {
        // The Mac's user's node (2026-12-05): its own path and its own flags, install-node-mac.sh in this terminal and a
        // switch at the next quiet moment (`MacUpdate`).
        if UpdateRoute.route(manager: Platform.Service.manager) == .mac, !NodeContext.current().isScratch { return MacUpdate.run(arguments) }
        var named: String?
        var installer: String?
        var testBuild: String?
        var testScope: String?
        var testHold: String?
        var serverWait = SwitchSettle.serverWait
        var waits = false
        var waitEvery = UpdateWatch.waitEvery, waitBound = UpdateWatch.waitBound
        var words = Say.takingLong(arguments)[...]
        while let word = words.popFirst() {
            if word == "--test-installer", let program = words.popFirst() { installer = program; continue }
            if word == "--test-build", let folder = words.popFirst() { testBuild = folder; continue }
            if word == "--test-scope", let program = words.popFirst() { testScope = program; continue }
            if word == "--test-hold", let folder = words.popFirst() { testHold = folder; continue }
            if word == "--test-server-wait", let text = words.popFirst(), let seconds = TimeInterval(text) { serverWait = seconds; continue }
            if word == "--wait" { waits = true; continue }
            if word == "--test-wait-every", let text = words.popFirst(), let seconds = TimeInterval(text), seconds > 0 { waitEvery = seconds; continue }
            if word == "--test-wait-bound", let text = words.popFirst(), let seconds = TimeInterval(text), seconds >= 0 { waitBound = seconds; continue }
            guard named == nil, NodeUnit.isCommit(word) else { return Say.usage(usage) }
            named = word
        }
        // --wait is for the build a look names: a COMMIT given is installed or refused as it is.
        if waits, named != nil { return Say.usage(usage) }
        let context = NodeContext.current()
        context.sayScratch()
        if installer != nil || testBuild != nil || testScope != nil || testHold != nil || serverWait != SwitchSettle.serverWait
            || waitEvery != UpdateWatch.waitEvery || waitBound != UpdateWatch.waitBound, !context.isScratch {
            return Say.refused("update: --test-installer, --test-build, --test-scope, --test-hold and --test-wait-* are a scratch node's test flags")
        }
        // The install runs in a scope of the user's systemd manager, never this terminal's (a scratch node's test names
        // a stand-in for systemd-run): no manager, no update.
        let scope: String
        if let testScope {
            scope = testScope
        } else if installer == nil {
            if context.isScratch { return Say.refused("update: a scratch node's --test-build needs --test-scope (a test never asks the user's manager)") }
            if let why = SwitchSealCheck.userManagerRefusal() {
                return Say.refused("update: the install runs only in a scope of its own, and \(why): nothing was asked or run; install by hand (install-node.sh COMMIT, then vibeswitcher switch COMMIT)")
            }
            scope = "/usr/bin/systemd-run"
        } else {
            scope = ""
        }
        let accountHome = VibePaths.accountHome
        // The build this command line runs from, proved by its own image (a scratch node's test names one): its
        // install-node is the one run (`SwitchSealCheck.installScript`).
        var own = testBuild
        if !context.isScratch, !Platform.CodeIdentity.isAvailable {
            switch NodeFolders.installedBuild(executable: "/proc/self/exe", prefix: NodeFolders.defaultPrefix(accountHome: accountHome)) {
            case .failure(let refused): return Say.refused("update: \(refused.text)")
            case .success(let build): own = build.folder
            }
        }
        var client: NodeClient
        switch NodeClient.connect(context) {
        case .failure(let failure): return Say.failed(failure)
        case .success(let connected): client = connected
        }
        var status: WireKinds.Status.Result
        switch client.read(WireKinds.Status.self, WireNoArgs()) {
        case .failure(let failure): return Say.failed(failure)
        case .refused(let reply): return Say.replyError(reply)
        case .success(let result, _): status = result
        }
        guard let running = status.host?.notes?.build, NodeUnit.isCommit(running) else {
            return Say.refused("update: the host's notes name no build it runs: `vibeswitcher status` says what runs")
        }
        // With no COMMIT: a look now (the node asks GitHub), the newest installable build and what a newer one waits on.
        var offered: String?
        var offeredAhead: Int?
        var pendingSeen = false
        if named == nil {
            switch lookNow(client) {
            case .failure(let failure): return Say.failed(failure)
            case .refused(let reply):
                // A server that doesn't look (a scratch node's without its answers): its last answer, as before.
                Say.out("couldn't look now (\(ConfigSeal.inert(reply.error?.message ?? "refused", limit: 200))): the node's last answer")
                offered = status.update?["commit"]?.string.flatMap { NodeUnit.isCommit($0) ? $0 : nil }
                offeredAhead = status.update?["aheadBy"]?.int
            case .success(let checked, _):
                UpdateWatch.offerLines(checked).forEach { Say.out($0) }
                offered = checked.commit.flatMap { NodeUnit.isCommit($0) ? $0 : nil }
                offeredAhead = checked.aheadBy
                // A newer commit whose run still goes on (a record from before the voucher): `--wait` follows it. A red one
                // (a failed full run) isn't waited for: the line above says what clears it.
                pendingSeen = checked.pending.map { !$0.failed } ?? false
                if waits {
                    let started = Platform.Clock.steadyDate()
                    // Each look on a connection of its own: a wait of hours outlives one (a server restart, a dropped socket).
                    let end = UpdateWatch.wait(from: checked, every: waitEvery, bound: waitBound, look: {
                        let asked: NodeClient
                        switch NodeClient.connect(context, warn: false) {
                        case .failure(let failure): return .failure(.init(failure.message))
                        case .success(let connected): asked = connected
                        }
                        switch lookNow(asked) {
                        case .success(let found, _): return .success(found)
                        case .failure(let failure): return .failure(.init(failure.message))
                        case .refused(let reply): return .failure(.init(reply.error?.message ?? "refused"))
                        }
                    }, pause: { Thread.sleep(forTimeInterval: $0) }, elapsed: { Platform.Clock.steadyDate().timeIntervalSince(started) },
                                               say: { Say.out($0) })
                    switch end {
                    case .stopped(let why): return Say.refused("update: \(why)")
                    case .installable(let commit, let aheadBy):
                        guard NodeUnit.isCommit(commit) else { return Say.refused("update: the look named no commit to install") }
                        Say.out("installable now: \(commit)\(UpdateWatch.ahead(aheadBy))")
                        (offered, offeredAhead) = (commit, aheadBy)
                        // A wait of hours may outlive the connection.
                        switch NodeClient.connect(context, warn: false) {
                        case .failure(let failure): return Say.failed(failure)
                        case .success(let connected): client = connected
                        }
                    }
                }
                // Read again: its `update` is the look just made (what the held builds folder's line says of CI), and what
                // runs and what blocks a switch may have changed while it looked or waited.
                switch client.read(WireKinds.Status.self, WireNoArgs()) {
                case .failure(let failure): return Say.failed(failure)
                case .refused(let reply): return Say.replyError(reply)
                case .success(let result, _): status = result
                }
                guard status.host?.notes?.build == running else {
                    return Say.refused("update: the node switched builds while this waited: nothing was asked or run; run `vibeswitcher update` again")
                }
            }
        }
        guard let target = named ?? offered else {
            return Say.refused("update: no newer build is installable: nothing was asked or run"
                               + (pendingSeen && !waits ? "; `vibeswitcher update --wait` waits for the one still in CI" : ""))
        }
        if target == running { Say.out("\(target) runs already: nothing to update"); return 0 }
        let rewrites = SwitchCommand.rewrites(context)
        let prefix: String
        if context.isScratch || Platform.CodeIdentity.isAvailable {
            guard let root = status.builds?.installRoot else { return Say.refused("update: the server names no install root") }
            prefix = root
        } else {
            prefix = NodeFolders.defaultPrefix(accountHome: accountHome)
        }
        let blockers = (status.switchBlockers ?? []).map { ConfigSeal.inert($0, limit: 120) }
        if !blockers.isEmpty {
            return Say.refused("update can't run now: " + SwitchRequest.blockedText(blockers) + ". Nothing was asked, installed or switched.")
        }
        // The install script this build's own, before anything is asked (`UpdateInstall.run` checks it again).
        if installer == nil {
            guard let own else { return Say.refused("update: a scratch node's update needs --test-installer or --test-build") }
            if case .failure(let refused) = SwitchSealCheck.installScript(prefix: prefix, own: own) { return Say.refused(refused.text) }
        }
        // What stays held: the home's held config, as `config held` shows it (the vault's look of now). The builds
        // folder must be the accepted one, nothing of it held, the same before and after that look: so the script run
        // below is the one the user accepted (its file's inode, size and times are in the folder's listing).
        let home = context.isScratch ? VibePaths.home : accountHome
        let looked = SwitchSeal.listingLines(prefix)
        var held: [String]?
        if case .success(let result, _) = client.read(WireKinds.ConfigHeld.self, .init(folder: home, diff: nil), timeout: 60) {
            held = (result.card?["config"]?["items"]?.array ?? []).compactMap { $0["name"]?.string }
        }
        guard let held else { return Say.refused("update: the server couldn't say which changes wait for your accept: nothing was asked or run") }
        if installer == nil, let refused = UpdateInstall.buildsRefusal(heldNames: held, looked: looked, now: SwitchSeal.listingLines(prefix)) {
            // Its change alone (a card of its own, accepted alone), and what the node's own look says of the commit's CI.
            var card: [String] = []
            if held.contains(SwitchSeal.buildsName),
               case .success(let result, _) = client.read(WireKinds.ConfigHeld.self, .init(folder: home, diff: nil, only: SwitchSeal.buildsName), timeout: 60),
               let shown = result.card, shown["open"]?.bool != false, let id = shown["id"]?.string {
                card = CardText.lines(shown, detail: .plain) + ["accept it with: vibeswitcher config accept \(ConfigSeal.inert(id, limit: 80))"]
            }
            // As `Say.refused`, its closing `next:` line after the card and the look: a refusal ends with the next step.
            Say.err("vibeswitcher: refused: \(refused.text)")
            card.forEach(Say.out)
            Say.out(lookSays(status.update, target: target))
            Say.closing(refused.text)
            return 77
        }
        // The preflight: every refusal that needs no build, before the code (an older install-node, without it, checks
        // with the install).
        if installer == nil, let own {
            switch UpdateInstall.preflight(commit: target, prefix: prefix, own: own, scope: scope, looked: looked, home: accountHome, scratch: context.isScratch) {
            case .failure(let refused): return Say.refused(refused.text)
            case .success(.unsupported): Say.out("this build's install-node has no --check-only: its checks run after your code, with the install")
            case .success(.passed(let lines)): lines.forEach { Say.out(ConfigSeal.inert($0, limit: 600)) }
            case .success(.refused(let lines, let exit)):
                lines.forEach { Say.out(ConfigSeal.inert($0, limit: 600)) }
                return Say.refused("update: \(target.prefix(12)) can't be installed now (its checks before the build, exit \(exit)): nothing was asked, installed or switched")
            }
        }
        // Two lines; the whole of it with --long.
        let aheadBy = target == offered ? offeredAhead : nil
        let what = NodeTexts.updatePrompt(from: running, to: target, prefix: prefix, aheadBy: aheadBy, rewrites: rewrites,
                                          held: held, long: Say.long)
        let action = UUID().uuidString.lowercased()
        let sealAction = UUID().uuidString.lowercased()
        let said = TypedWord.said(approval: client.approvalRule, action: action, also: .seal(action: sealAction, commit: target), what: what)
        guard case .success(let typed) = said else { return Say.refused(said.refusal) }

        // The install (`UpdateInstall.run`, the server's `update` kind's too): the builds folder read around it, still as
        // the vault's look found it (the code took a while), install-node opened as listed, its bytes in sealed memory, run
        // in a scope of the user's manager; a failed install switches nothing and leaves no new folder.
        let how: UpdateInstall.Installer = installer.map { .test(program: $0) } ?? .script(own: own ?? "", scope: scope)
        let installed: UpdateInstall.Done
        switch UpdateInstall.run(commit: target, prefix: prefix, installer: how, looked: installer == nil ? looked : nil, home: accountHome,
                                 scratch: context.isScratch, hold: { hold(testHold, $0) }, say: { Say.out($0) }) {
        case .failure(let refused): return Say.refused(refused.text)
        case .success(let done): installed = done
        }
        let seen = installed.seen.map { ($0.beforeListing, $0.after) }

        // The switch, the builds folder sealed first by the server when its checks pass.
        let hostPid = status.host?.pid.map { pid_t($0) }
        let serverBefore = client.hello.server
        let webBefore = SwitchSettle.Web(status.web)
        let args = WireKinds.BuildSwitch.Args(commit: target, buildsBeforeListing: seen?.0, buildsAfter: seen?.1)
        let handedOver: Bool
        switch client.change(WireKinds.BuildSwitch.self, args, action: action, typed: typed, timeout: SwitchRequest.longestWait + 30) {
        case .failure(let failure):
            switch SwitchFollowUp.afterLostReply(failure.message, commit: target, hostPid: hostPid, hostCheck: { SwitchCommand.hostCheck(context) }) {
            case .failure(let refused):
                Say.err("vibeswitcher: \(ConfigSeal.inert(refused.text, limit: .max))")
                return refused.exitCode
            case .success:
                client.journal(WireKinds.BuildSwitch.kind, action: action, typed: typed)
                Say.out("the switch's reply was lost, but the host runs \(target) now, its pid unchanged: handed over")
                handedOver = true
            }
        case .refused(let reply): return Say.replyError(reply)
        case .success(let result, _):
            sayAccepted(sealed: result.sealed, refusals: result.sealRefusals)
            Say.detail(ConfigSeal.inert(result.said ?? "switched", limit: 400))
            guard result.outcome == "handed-over" || result.outcome == "already" else {
                Say.err("vibeswitcher: the server's reply names no outcome: \(ConfigSeal.inert(result.outcome ?? "none", limit: 64))")
                return 1
            }
            handedOver = result.outcome == "handed-over"
        }
        if handedOver {
            // Whatever the wait ends with, the follow-up runs: it checks the host again and says what is owed.
            let due = SwitchSettle.serverDue(installRoot: prefix, running: serverBefore.commit, target: target)
            if let refused = SwitchCommand.settle(context, serverBefore: serverBefore, due: due, web: webBefore, target: target, serverWait: serverWait) {
                Say.err("vibeswitcher: \(ConfigSeal.inert(refused.text, limit: .max))")
                return refused.exitCode
            }
        }
        // The builds folder as the follow-up finds it (`current`, the install's already), for `build.seal`'s (c).
        let buildsBefore = SwitchSeal.listingLines(prefix)
        if let refused = SwitchCommand.followUp(context, prefix: prefix, accountHome: accountHome, commit: target, handedOver: handedOver, hostPid: hostPid) {
            Say.err("vibeswitcher: \(ConfigSeal.inert(refused.text, limit: .max))")
            return refused.exitCode
        }
        // What the follow-up wrote (the unit's ExecStart, `current`), accepted with the same code.
        if handedOver {
            SwitchCommand.sealFollowUp(context, rewrites: rewrites, target: target, from: running, switchAction: action, sealAction: sealAction,
                                       typed: typed, buildsBefore: buildsBefore)
        }
        Say.detail(SwitchCommand.startLine(context, commit: target, hostPid: hostPid))
        // Updated, the page's address, and what still waits (each kind with its command), from the server that stays.
        Say.out("updated to build \(ConfigSeal.inert(String(target.prefix(12)), limit: 64))")
        if case .success(let fresh) = NodeClient.connect(context), case .success(let now, _) = fresh.read(WireKinds.Status.self, WireNoArgs()) {
            Say.out(StatusCommand.shortWebLine(now.web, tailnet: now.webTailnet))
            // Not the stale notice of a newer build (the build just installed is the one it names): the rest is as `status` says it.
            var follow = now
            follow.notices = (now.notices ?? []).filter { !$0.hasPrefix("a newer build is on \(UpdateWatch.branch): ") }
            StatusCommand.noteNext(follow)
            Say.out(StatusCommand.waitingLine(now.cards, pushes: StatusCommand.pushRoots(now), limits: StatusCommand.limitWaits(now), batch: StatusCommand.batchCommand(now)) ?? "nothing else waits on you")
            for notice in (now.notices ?? []) where notice.hasPrefix("the hooks are out of date") { Say.out(ConfigSeal.inert(notice, limit: 600)) }
        }
        return 0
    }

    /// What the node's own look at GitHub (`status`'s `update`: `UpdateWatch`, which runs no installer) says of `target`'s
    /// CI, in a line: said when the builds folder is held and nothing may run.
    static func lookSays(_ update: NodeWire.Value?, target: String) -> String {
        let named = ConfigSeal.inert(String(target.prefix(12)), limit: 64)
        let later = "install-node checks \(named)'s push and CI runs once the builds folder is accepted"
        guard let at = update?["checkedAt"]?.string else {
            return "CI: the node's own look at GitHub has no answer yet (`vibeswitcher status --check-updates` asks); \(later)"
        }
        let when = ConfigSeal.inert(at, limit: 64)
        guard let offer = update?["commit"]?.string, NodeUnit.isCommit(offer) else {
            return "the node's own look (\(when)) found no newer tip you pushed to v2 without a failed full CI run; \(later)"
        }
        if offer == target { return "the node's own look (\(when)) found \(named) is a tip you pushed to v2 with no failed full CI run" }
        return "CI: the node's own look (\(when)) offers \(offer.prefix(12)), not \(named); \(later)"
    }

    /// The node's look now (`update.check`: it asks GitHub, keeps the answer in its watch's record), its own bound.
    static func lookNow(_ client: NodeClient) -> NodeClient.Read<WireKinds.UpdateCheck.Result> {
        client.read(WireKinds.UpdateCheck.self, WireNoArgs(), timeout: Requests.updateCheckPatience)
    }

    /// What this code accepted (with `--long`), and why something wasn't (always), each a line.
    static func sayAccepted(sealed: [String]?, refusals: [String]?,
                            needs: (String, String) -> Void = { CLIOutcome.needs($0, $1) }) {
        (sealed ?? []).forEach { Say.detail("accepted with this code: \(ConfigSeal.inert($0, limit: 200))") }
        if !(refusals ?? []).isEmpty { needs("Review the changes still held after the switch \(CLIOutcome.terminal).", "vibeswitcher approve") }
        (refusals ?? []).forEach { Say.out(ConfigSeal.inert($0, limit: 400)) }
    }

    /// What the server said of a seal: what it sealed, and why not, each a line.
    static func sealLines(sealed: [String]?, refusals: [String]?) -> [String] {
        (sealed ?? []).map { "accepted with this code: \(ConfigSeal.inert($0, limit: 200))" } + (refusals ?? []).map { ConfigSeal.inert($0, limit: 400) }
    }

    /// A scratch node's test hold (`--test-hold DIR`): `DIR/at-POINT` written, then `DIR/go-POINT` waited for (a minute at
    /// most). Nothing without one.
    static func hold(_ folder: String?, _ point: String) {
        guard let folder else { return }
        FileManager.default.createFile(atPath: (folder as NSString).appendingPathComponent("at-" + point), contents: nil)
        let go = (folder as NSString).appendingPathComponent("go-" + point)
        let deadline = Platform.Clock.steadyDate().addingTimeInterval(60)
        while !FileManager.default.fileExists(atPath: go), Platform.Clock.steadyDate() < deadline { usleep(50_000) }
    }
}
