import Foundation
import VibeCore
import VibeNode

/// `vibeswitcher update [COMMIT] [--within HOURS] [--developer-dir DIR]` on the Mac (2026-12-05: it was
/// refused, and installing took a 600-character paste, a held builds folder, a held project and a switch that refused
/// while workers ran). One command, one approval:
///
/// 1. The target: COMMIT, or the newest installable build a look now finds (`update.check`, as on Linux).
/// 2. What macOS will ask for, each named once before anything is asked (`MacInstall.asks`).
/// 3. The builds folder must be the accepted one (`UpdateInstall.buildsRefusal`); the build this command line runs from
///    must be the one `current` names (install-node-mac.sh runs only as `current`'s copy), and its folder exactly root's
///    list of what its install laid out (`BuildFiles.currentCheck`); its checks before the build (`--check-only`) say
///    every refusal that needs no build.
/// 4. The one approval: `build.pending` (the Mac's dialog), bound to exactly COMMIT, until its window ends; every lead
///    is told.
/// 5. The install, in this terminal (`MacInstall.run`): its administrator step asks sudo's password here.
/// 6. `build.installed` under that approval: the builds folder's change recorded as the node's own act (the home's and
///    each project's record), so nothing is held.
/// 7. The wait and the switch, by the new build's own command line (only it can hand its image the node's record key):
///    this process becomes `<prefix>/<COMMIT>/bin/vibeswitcher switch --when-quiet COMMIT` with the approval handed over
///    (`WhenQuiet.handedOverName`).
enum MacUpdate {
    static func join(_ folder: String, _ name: String) -> String { (folder as NSString).appendingPathComponent(name) }

    static let usage = "usage: vibeswitcher update [COMMIT] [--within HOURS] [--developer-dir DIR] [--long]"

    static func run(_ arguments: [String]) -> Int32 {
        var named: String?
        var within: TimeInterval?
        var developerDir: String?
        var words = Say.takingLong(arguments)[...]
        while let word = words.popFirst() {
            if word == "--within", let text = words.popFirst(), let hours = Double(text), hours.isFinite, hours > 0, hours <= 24 * 30 { within = hours * 3600; continue }
            if word == "--developer-dir", let folder = words.popFirst(), folder.hasPrefix("/") { developerDir = folder; continue }
            guard named == nil, NodeUnit.isCommit(word) else { return Say.usage(usage) }
            named = word
        }
        let context = NodeContext.current()
        guard !context.isScratch else { return Say.refused("update: a scratch node's update on the Mac takes the Linux path's test flags") }
        let home = VibePaths.accountHome
        let prefix = NodeFolders.defaultPrefix(accountHome: home)
        // The build this command line runs from: one the node's record pins, the one `current` names.
        let own: (build: NodePins.Build, folder: String)
        switch MacAgent.ownBuild(own: Platform.CodeIdentity.ownCdhash(), pins: NodePins.read(), prefix: prefix) {
        case .failure(let refused): return Say.refused("update: \(refused.text)")
        case .success(let found): own = found
        }
        guard let currentReal = NodeFolders.resolved(join(prefix, "current")), currentReal == NodeFolders.resolved(own.folder) else {
            let command = ([join(prefix, "current/bin/vibeswitcher"), "update"] + arguments).map { ShellWord.quote($0) }.joined(separator: " ")
            CLIOutcome.needs("Run the current build in Terminal.app on this Mac.", command, onFailure: true)
            return Say.refused("update: `current` doesn't name the build this command line runs from (\(ConfigSeal.inert(own.build.commit, limit: 64))), "
                               + "and install-node-mac.sh runs only as current's: run `\(ConfigSeal.inert(join(prefix, "current/bin/vibeswitcher"), limit: .max)) update`")
        }
        let client: NodeClient
        switch NodeClient.connect(context) {
        case .failure(let failure): return Say.failed(failure)
        case .success(let connected): client = connected
        }
        let running: String
        switch MacAgentCommand.runningHost() {
        case .failure(let why): return Say.refused("update: the build the node's host runs can't be verified, so nothing was asked: \(ConfigSeal.inert(why.text, limit: .max))")
        case .success(let host): running = host.commit
        }
        // The target: named, or the look's.
        var target = named
        if target == nil {
            switch UpdateCommand.lookNow(client) {
            case .failure(let failure): return Say.failed(failure)
            case .refused(let reply): return Say.replyError(reply)
            case .success(let checked, _):
                UpdateWatch.offerLines(checked).forEach { Say.out($0) }
                target = checked.commit.flatMap { NodeUnit.isCommit($0) ? $0 : nil }
            }
        }
        guard let target else { return Say.refused("update: no newer build is installable: nothing was asked or run") }
        switch UpdateInstall.macStep(target: target, running: running, own: own.build.commit) {
        case .runsAlready: Say.out("\(target) runs already: nothing to update"); return 0
        case .switchOnly:
            // Installed already (`current`, this command line's own build, checked as root's list of it below for an
            // install's run only): one approval, and this command line waits for the quiet moment and switches.
            Say.out("\(target.prefix(12)) is installed already (this command line's build) and the node runs \(running.prefix(12)): no install; the switch at the first quiet moment")
            return SwitchCommand.run([target, "--when-quiet"] + (within.map { ["--within", String($0 / 3600)] } ?? []) + (Say.long ? ["--long"] : []), rollback: false)
        case .install: break
        }
        let status: WireKinds.Status.Result
        switch client.read(WireKinds.Status.self, WireNoArgs()) {
        case .failure(let failure): return Say.failed(failure)
        case .refused(let reply): return Say.replyError(reply)
        case .success(let result, _): status = result
        }
        let blockers = (status.switchBlockers ?? []).map { ConfigSeal.inert($0, limit: 120) }
        // The builds folder must be the accepted one: the script that runs is the one the user accepted.
        let looked = SwitchSeal.listingLines(prefix)
        var held: [String]?
        if case .success(let result, _) = client.read(WireKinds.ConfigHeld.self, .init(folder: home, diff: nil), timeout: 60) {
            held = (result.card?["config"]?["items"]?.array ?? []).compactMap { $0["name"]?.string }
        }
        guard let held else { return Say.refused("update: the server couldn't say which changes wait for your accept: nothing was asked or run") }
        if let refused = UpdateInstall.buildsRefusal(heldNames: held, looked: looked, now: SwitchSeal.listingLines(prefix)) { return Say.refused(refused.text) }
        // `current`'s folder exactly root's list of what its install laid out (the review's I2), before anything of it
        // runs (its install-node-mac.sh's checks included); one installed before root kept lists runs on the trust above.
        let checked = BuildFiles.currentCheck(folder: own.folder, commit: own.build.commit, read: BuildFiles.read(commit: own.build.commit))
        if let refused = checked.refusal { return Say.refused("update: \(refused): nothing was asked or run") }
        if let note = checked.note { Say.out(note) }
        let install = MacInstall.updateCommand(commit: target, running: running, prefix: prefix, home: home, developerDir: developerDir)
        // What macOS asks, once, up front (the checks below already read gh's token from the keychain).
        Say.out("update to \(target.prefix(12)) (from \(running.prefix(12))): one approval now; then this asks, as macOS requires:")
        MacInstall.asks.forEach { Say.out("  - " + $0) }
        // Every check that needs no build, before the approval is asked.
        let checks = MacInstall.run(commit: target, prefix: prefix, command: install + ["--check-only"], say: { _ in }, home: home,
                                    updateArguments: arguments)
        if case .failure(let refused) = checks {
            return Say.refused("update: \(target.prefix(12)) can't be installed now (its checks before the build): \(refused.text)")
        }
        if !blockers.isEmpty { Say.out("the switch waits for a quiet moment: \(blockers.count) worker\(blockers.count == 1 ? "" : "s") or verifiers run now, and every lead is told to hold off new ones") }
        let what = NodeTexts.updatePrompt(from: running, to: target, prefix: prefix, aheadBy: nil,
                                          rewrites: SwitchCommand.rewrites(context), held: held, long: false)
            + "\n  when: installed now, switched by the node at its first quiet moment (no worker or verifier running)"
        let approved: (action: String, typed: Typed, expires: Date?)
        switch WhenQuiet.approve(client, target: target, within: within, what: what) {
        case .failure(let refused): return Say.refused(refused.text)
        case .success(let given): approved = given
        }
        // The install, in this terminal (sudo asks here).
        let done: UpdateInstall.Done
        switch MacInstall.run(commit: target, prefix: prefix, command: install, say: { Say.out($0) }, home: home) {
        case .failure(let refused): return Say.refused(refused.text)
        case .success(let installed): done = installed
        }
        // The install's change recorded as the node's own act: nothing held, no project's work stopped.
        if let seen = done.seen {
            let args = WireKinds.BuildInstalled.Args(commit: target, pending: approved.action, buildsBeforeListing: seen.beforeListing, buildsAfter: seen.after)
            var fresh = client
            if case .success(let connected) = NodeClient.connect(context, warn: false) { fresh = connected }
            // Its own request id: what vouches for it is the approval it names (`pending`, `TypedVouch.Pending`: the typed
            // code said once for the pending switch covers its install's record and its switch, nothing else).
            let recordAction = UUID().uuidString.lowercased()
            switch fresh.change(WireKinds.BuildInstalled.self, args, action: recordAction, typed: approved.typed, timeout: 90) {
            case .success(let result, _): UpdateCommand.sayAccepted(sealed: result.sealed, refusals: result.sealRefusals)
            case .refused(let reply): Say.out("the install isn't recorded (\(ConfigSeal.inert(reply.error?.message ?? "refused", limit: 400))): `vibeswitcher config held` shows it")
            case .failure(let failure): Say.out("the install isn't recorded (\(ConfigSeal.inert(failure.message, limit: 400))): `vibeswitcher config held` shows it")
            }
        } else {
            Say.out("the builds folder changed beyond the install (\(done.others.joined(separator: "; "))): it stays held for your look (`vibeswitcher config held`)")
        }
        // The new build's own command line waits and switches (only it can hand its image the record key).
        let next = join(join(prefix, target), "bin/vibeswitcher")
        Say.out("the new build's command line takes the switch over: \(next)")
        setenv(WhenQuiet.handedOverName, approved.action, 1)
        var argv: [UnsafeMutablePointer<CChar>?] = [strdup(next), strdup("switch"), strdup(target), strdup("--when-quiet")]
        if Say.long { argv.append(strdup("--long")) }
        argv.append(nil)
        // The target CLI owns the final receipt. Switching to a build older than CLIOutcome
        // ends with that build's own output; exec preserves the approved handover.
        execv(next, argv)
        CLIOutcome.needs("Finish the approved switch in Terminal.app on this Mac.",
                         ShellWord.quote(next) + " switch " + ShellWord.quote(target) + " --when-quiet", onFailure: true)
        return Say.refused("update: \(target.prefix(12)) is installed and approved, but its command line couldn't be started (\(String(cString: strerror(errno)))): run `\(next) switch \(target) --when-quiet`")
    }
}
