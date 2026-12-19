import Foundation
import VibeCore

/// The host's half of the Mac's switch through a keeper (V2/MacHandoverKeeper.swift; the node on the Mac's design,
/// "The checked node start", "A switch").
extension HostServer {
    /// Whether this host's switch to `executable` goes through a keeper, and the code the target's file must be
    /// (`.success`), or why it is refused (`.failure`); nil: neither (Linux's, the Mac app's and every scratch host's
    /// switch, as before). A checked Mac node host's: the target a host the node's record pins (`HandoverTarget.macPinned`),
    /// its file's cdhash. A scratch host's test (`Config.testKeeperHost`): the target's file must have that cdhash.
    /// `pins` and `cdhashOf`: how the record and a file's cdhash are read (tests give them).
    func keeperTarget(_ executable: String, pins: @autoclosure () -> Result<NodePins, NodePins.Refused> = NodePins.read(),
                      cdhashOf: (String) -> Data? = { Platform.CodeIdentity.cdhash(atPath: $0) }) -> Result<Data, MacHandoverKeeper.Refused>? {
        guard Platform.CodeIdentity.isAvailable else { return nil }
        // A checked node host's, from its start on (not only once its server child is set: no window for the old exec).
        if config.checkedNode != nil {
            // v1's sender (`HostServer.handOver` on main): without its vault key it hands over to no build, before
            // anything else: no record read, no keeper started, nothing parked (the Mac spec's "Phase 1's steps 10 and
            // 11"). Until phase 1's B1 gives the node its key, a rebuilt checked host has none and refuses here.
            guard handoverKey != nil else {
                return .failure(MacHandoverKeeper.Refused("this host has no vault key to prove the handover with: no keeper started, nothing parked"))
            }
            // The target's file read once: the cdhash the record is checked against is the one the keeper must run, never
            // a second read of a path a session can rename over (the blind check's item 1).
            var read: Data?
            let record = pins()
            if let why = HandoverTarget.macPinned(executable, pins: record, cdhashOf: { read = cdhashOf($0); return read }) {
                return .failure(MacHandoverKeeper.Refused(why.description))
            }
            guard let read, case .success(let pinned) = record, let row = pinned.build(host: read) else {
                return .failure(MacHandoverKeeper.Refused("\(executable) has no code signature to check it by"))
            }
            // Its build's server, by path, its row's (the review's N4): the new image's own start would find another
            // only after this image is gone, and the sessions with it.
            let folder = ((executable as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
            // The folder is named by its row's commit (the Mac spec's "S2"): a switch approved for build B goes to
            // `<builds>/<B>/bin/…`, and another pinned build's host put under B's name is refused, not run.
            guard (folder as NSString).lastPathComponent == row.commit else {
                return .failure(MacHandoverKeeper.Refused("\(executable) is build \(row.commit)'s host, outside that build's folder"))
            }
            let server = (folder as NSString).appendingPathComponent("bin/" + BuildInfo.server)
            guard cdhashOf(server) == row.server else {
                return .failure(MacHandoverKeeper.Refused("\(server) isn't the server the node's record pins for build \(row.commit)"))
            }
            return .success(read)
        }
        guard let pinned = config.testKeeperHost, config.checkedNode == nil else { return nil }
        guard Platform.CodeIdentity.cdhash(atPath: executable) == pinned else {
            return .failure(MacHandoverKeeper.Refused("\(executable) isn't the host this scratch host's test pins (\(NodePins.hex(pinned)))"))
        }
        return .success(pinned)
    }

    /// What the new image of a switch to `target` is started with, besides the handover's own flags: as this image was,
    /// and for a checked node, the target build's folders in place of this build's (`--node-root <folder>`, `--server
    /// <folder>/bin/vibeswitcher-server`, `target` being `<folder>/bin/vibeswitcher-host`), so its own checked start
    /// finds its row's server; a scratch host's as started.
    static func keeperArguments(started: [String], target: String, checkedNode: Bool) -> [String] {
        guard checkedNode else { return started }
        var kept: [String] = []
        var index = started.startIndex
        while index < started.endIndex {
            if [HostImages.nodeRootFlag, "--server"].contains(started[index]) { index += 2; continue }
            kept.append(started[index])
            index += 1
        }
        let folder = ((target as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
        return kept + [HostImages.nodeRootFlag, folder, "--server", (folder as NSString).appendingPathComponent("bin/" + BuildInfo.server)]
    }

    /// Hands over to `executable` through a keeper proven to run `expected` (`MacHandoverKeeper`): the keeper started
    /// and proven off the queue while the sessions carry on. The checked build confirms its key there. On the
    /// queue, park the state, confirm the checked target again, end the checked child, and exec with the keeper
    /// channel. A refusal abandons the keeper and leaves the host serving.
    func handOverThroughKeeper(to executable: String, expected: Data, reply: @escaping (HostEvent) -> Void) {
        handingOver = true
        let fail: (Error) -> Void = { [weak self] error in
            self?.handingOver = false
            self?.log("handover to \(executable) failed: \(error)")
            reply(.error("Couldn't hand over: \(error)."))
        }
        // A scratch host's test: the target swapped after the path check (never a checked node's).
        if config.checkedNode == nil, let swap = config.testSwapAfterCheck { _ = rename(swap, executable) }
        // A scratch host's test may shorten its keeper's limit; a checked node's keeper has its own.
        let shorter = config.checkedNode == nil ? config.testKeeperLimit : nil
        let keeperLimit = shorter.map { min(max(1, $0), MacHandoverKeeper.limit) } ?? MacHandoverKeeper.limit
        log("handing over to \(executable) through a keeper")
        let checked = config.checkedNode != nil
        let key = checked ? handoverKey : nil
        if checked && key == nil { return fail(MacHandoverKeeper.Refused("no vault key to confirm target readiness")) }
        DispatchQueue.global().async { [weak self] in
            let started = MacHandoverKeeper.start(executable, expected: expected, limit: keeperLimit, key: key)
            self?.queue.async {
                guard let self else { return }
                let keeper: MacHandoverKeeper.Keeper
                switch started {
                case .failure(let why): return fail(why)
                case .success(let proven): keeper = proven
                }
                var secretFD: Int32?
                var parsersStopped = false
                var childEnded = false
                do {
                    if let why = self.serverChild?.handoverRefusal { throw MacHandoverKeeper.Refused(why) }
                    // Preflight ran off this queue. Recheck its receipt with the current sender key before
                    // making the secret channel or ending the child.
                    let proofKey = self.handoverKey
                    if checked {
                        guard self.checkedRecord?.ready == true else {
                            throw MacHandoverKeeper.Refused("the saved record cannot be confirmed; nothing parked")
                        }
                        guard let ready = keeper.ready, let key = proofKey,
                              ready.challenge.accepts(ready.receipt, from: .target, at: .beforeParking, key: key) else {
                            throw MacHandoverKeeper.Refused("the confirmed handover key changed: nothing parked")
                        }
                    }
                    let secrets = self.secretsForHandover?()
                    if let secrets { secretFD = try HostHandover.SecretChannel.make(secrets) }
                    if !checked {
                        self.serverChild?.endForHandover()
                        childEnded = true
                    }
                    self.sessions.values.forEach { $0.finishNow() }
                    let state = self.handoverState(secretFD: secretFD)
                    // A checked Mac child is proved afresh after exec. Its live connector never belongs
                    // to the parcel, so keep it serving until the target's final confirmation.
                    if checked, state.serverChild != nil { throw MacHandoverKeeper.Refused("the parcel includes a server child") }
                    if let bad = state.descriptors.first(where: { !HostHandover.isOpen($0) }) { throw HostHandover.Failure.badDescriptor(bad) }
                    // The state's bytes encoded once: what is parked is what the proof is made over (v1's proof, the
                    // checked node's own: its vault key, these bytes, the secrets' digest, this process and its lock).
                    guard let data = MacHandoverKeeper.encode(state) else { throw MacHandoverKeeper.Refused("the state couldn't be encoded") }
                    var proof: MacHandoverProof.Claim?
                    if let key = proofKey {
                        guard let made = MacHandoverProof.make(vaultKey: key, state: data, secrets: secrets, lockFD: state.lockFD,
                                                               lockPath: self.config.lockPath) else {
                            throw MacHandoverKeeper.Refused("the handover's proof couldn't be made (this process or its lock can't be read)")
                        }
                        proof = made
                    }
                    try MacHandoverKeeper.park(MacHandoverKeeper.Parcel(data: data, proof: proof, descriptors: state.descriptors), with: keeper).get()
                    // A scratch host's test: the target swapped after the keeper's proof, before the exec.
                    if self.config.checkedNode == nil, let swap = self.config.testSwapBeforeExec { _ = rename(swap, executable) }
                    if let ready = keeper.ready {
                        guard let key = self.handoverKey,
                              ready.challenge.accepts(ready.receipt, from: .target, at: .beforeParking, key: key) else {
                            throw MacHandoverKeeper.Refused("the confirmed handover key changed before exec")
                        }
                        _ = try MacHandoverKeeper.confirm(ready.challenge, at: .beforeExec, key: key, over: ready.channel.fileDescriptor)
                        if let why = MacHandoverKeeper.refusal(ready.token, pid: keeper.pid, cdhash: expected, what: "the confirmed target") {
                            throw MacHandoverKeeper.Refused(why)
                        }
                        guard case .success(let pinned)? = self.keeperTarget(executable), pinned == expected else {
                            throw MacHandoverKeeper.Refused("the confirmed target is no longer the pinned build at its path")
                        }
                        guard self.checkedRecord?.ready == true else {
                            throw MacHandoverKeeper.Refused("the node's lock or saved record changed before exec; the running host was kept")
                        }
                        self.serverChild?.endForHandover()
                        childEnded = true
                    }
                    reply(.ok)
                    self.sessions.values.forEach { $0.suspendParser() }
                    parsersStopped = true
                    // No fallback: going back would be an unchecked exec by path. The state is the keeper's.
                    // A checked node's next image takes no state file (its grammar has none): only the keeper's two.
                    let arguments = Self.keeperArguments(started: self.config.arguments, target: executable, checkedNode: self.config.checkedNode != nil)
                        + (self.config.checkedNode == nil ? ["--handover", self.config.handoverPath] : [])
                        + [MacHandoverKeeper.channelFlag, String(keeper.channel), MacHandoverKeeper.pidFlag, String(keeper.pid)]
                    throw HostHandover.exec(executable, arguments: arguments, inherit: [keeper.channel])
                } catch {
                    if parsersStopped { self.sessions.values.forEach { $0.resumeParser() } }
                    if let secretFD { Sys.close(secretFD) }
                    MacHandoverKeeper.abandon(keeper)
                    if childEnded { self.serverChild?.resumeAfterHandover() }
                    fail(error)
                    if case HostHandover.Failure.exec = error { self.clients.values.forEach { $0.close() } }
                }
            }
        }
    }
}
