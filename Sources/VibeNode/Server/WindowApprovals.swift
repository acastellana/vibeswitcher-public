import Foundation
import VibeCore

/// The signed approvals the Mac window gives (docs/superpowers/specs/2026-12-08-v2-mac-window.md, Rules 1 and 2). A tier (b) act
/// a page the window's key proved makes is **held** here with the description the node built of it from its own state; the
/// window reads the descriptions (`approval.pending`) over its own socket, never through the page, shows a native sheet, and
/// gives the owner's signature over exactly that description (`approval.give`). The node recomputes the description from the
/// act it holds, verifies the signature against the owner's key and the nonce once, and only then lets the act go on.
public final class WindowApprovals: @unchecked Sendable {
    struct Held {
        var description: ApprovalDescription
        var request: NodeWire.Request
        var key: String
        var done: @Sendable (NodeWire.Failure?) -> Void
        var wrong = 0
    }

    /// The most held at once, and per key: a page that asks again and again fills its own share, not the owner's.
    public static let most = 16
    public static let perKey = 4
    /// Wrong signatures one description takes before it is dropped (a session guessing burns the owner's request, once).
    public static let wrongAtMost = 5

    private let lock = NSLock()
    private var held: [String: Held] = [:]

    public init() {}

    func add(_ entry: Held) -> Bool {
        lock.withLock {
            guard held.count < Self.most, held.values.filter({ $0.key == entry.key }).count < Self.perKey else { return false }
            held[entry.description.nonce] = entry
            return true
        }
    }

    /// The live descriptions, oldest first.
    public func descriptions(now: Date) -> [ApprovalDescription] {
        let ms = Int((now.timeIntervalSince1970 * 1000).rounded())
        return lock.withLock { held.values.map(\.description).filter { $0.expires > ms }.sorted { ($0.expires, $0.nonce) < ($1.expires, $1.nonce) } }
    }

    func entry(_ nonce: String) -> Held? { lock.withLock { held[nonce] } }

    /// The key id each live description was asked by, by nonce.
    func owners(now: Date) -> [String: String] {
        let ms = Int((now.timeIntervalSince1970 * 1000).rounded())
        return lock.withLock { held.filter { $0.value.description.expires > ms }.mapValues(\.key) }
    }

    /// Removes and returns the entry: an approval is taken once.
    func take(_ nonce: String) -> Held? { lock.withLock { held.removeValue(forKey: nonce) } }

    /// A wrong signature: counted; true when the entry is now dropped.
    func wrongSignature(_ nonce: String) -> Held? {
        lock.withLock {
            guard var entry = held[nonce] else { return nil }
            entry.wrong += 1
            if entry.wrong >= Self.wrongAtMost { return held.removeValue(forKey: nonce) }
            held[nonce] = entry
            return nil
        }
    }

    /// Every entry past its time, removed.
    func expired(now: Date) -> [Held] {
        let ms = Int((now.timeIntervalSince1970 * 1000).rounded())
        return lock.withLock {
            let late = held.filter { $0.value.description.expires <= ms }
            for nonce in late.keys { held[nonce] = nil }
            return Array(late.values)
        }
    }

    /// Every entry of `key` removed (the key was revoked).
    func drop(key: String) -> [Held] {
        lock.withLock {
            let mine = held.filter { $0.value.key == key }
            for nonce in mine.keys { held[nonce] = nil }
            return Array(mine.values)
        }
    }
}

extension Requests {
    /// The description of `request` as this node would act on it: from its own judgment of the kind and arguments, never from
    /// a page's words. `nonce` and `expires` are the description's own.
    func windowDescribe(_ request: NodeWire.Request, nonce: String, expires: Int) -> Result<ApprovalDescription, ApprovalTextRefusal> {
        let args = request.args ?? [:]
        // The Touch ID dialog's own gate: a stray argument or a decisive part that doesn't fit whole is refused, never cut.
        let parts: (decisive: String, context: String?)
        switch approvalGate(request) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let made): parts = made
        }
        func fit(_ text: String) -> (String, Bool) {
            let clean = ConfigSeal.inert(text.trimmingCharacters(in: .whitespacesAndNewlines), limit: ApprovalDescription.cardRoom + 1)
            return clean.count > ApprovalDescription.cardRoom ? (String(clean.prefix(ApprovalDescription.cardRoom - 1)) + "…", true) : (clean, false)
        }
        let (card, decisiveCut) = fit(parts.decisive)
        guard !decisiveCut else { return .failure(.init(why: "what \(request.kind) does is too long to show whole: nothing was asked")) }
        let (context, cut2) = fit(parts.context ?? "")
        // The project as this node resolves it (the repository root it will act on), never the argument's own words.
        let project = (args["folder"]?.string ?? args["root"]?.string).map { ConfigSeal.inert(repositoryOf($0), limit: 200) }
        let content: ApprovalContent?
        switch windowContent(request) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let bound): content = bound
        }
        let item = ApprovalItem(kind: request.kind, params: ApprovalSignature.paramsDigest(args), phrase: ApprovalVoice.action(request.kind), card: card,
                                context: context, loosens: ApprovalTiers.loosens(request.kind, args), agentText: [], content: content)
        return .success(ApprovalDescription(node: NodeIds.node, machine: NodeMachine.current?.name ?? "this machine", project: project, items: [item],
                                            summarised: cut2, nonce: nonce, expires: expires))
    }

    /// The SHA-256 of the content `request` takes, computed here from this node's own state (never from an argument's say-so), for an act in
    /// `ApprovalTiers.bound`; nil for any other. Computed again by `approvalGive` from the act it holds: content that moved since the sheet
    /// is another description and its signature fails. An act whose content this node can't read whole is not described: nothing is asked.
    ///
    /// - build kinds (installed): `files` over root's list of the build's files (`BuildFiles`), each with its SHA-256 as the install computed it.
    /// - `update` (not installed yet): `tree` over the commit's whole tree read from `contentRepository`'s copy of it; the built programs are
    ///   then checked against `build-info` as the install always did.
    /// - `config.accept`: `files` over the hashes the accept would seal (the held items', the guard rails', the base branch and the floor).
    /// - `push`: `range` over each commit of remote-tip..pushed-commit and its tree.
    /// - `hooks.install`: not yet bound to the programs' bytes here (a page may not send it: `terminalOnly`); not described.
    func windowContent(_ request: NodeWire.Request) -> Result<ApprovalContent?, ApprovalTextRefusal> {
        guard ApprovalTiers.bound.contains(request.kind) else { return .success(nil) }
        let args = request.args ?? [:]
        func none(_ why: String) -> Result<ApprovalContent?, ApprovalTextRefusal> { .failure(.init(why: "\(why): nothing was asked")) }
        switch request.kind {
        case "build.pending" where args["cancel"]?.bool == true:
            return .success(nil)
        case "update", "build.pending", "build.switch", "build.seal", "build.installed":
            guard let commit = args["commit"]?.string, UpdateWatch.isCommit(commit) else { return none("\(request.kind) names no commit") }
            if request.kind == "update", args["rollback"]?.bool != true {
                guard let repo = contentRepository(commit), let digest = ContentGit.tree(commit, in: repo) else {
                    return none("this node has no copy of build \(commit.prefix(12)) to read its content before it is installed")
                }
                return .success(.init(kind: "tree", sha256: digest, commit: commit))
            }
            switch buildFileList(commit) {
            case .list(let list): return .success(.init(kind: "files", sha256: ContentDigest.files(list), commit: commit))
            case .absent: return none("root kept no list of build \(commit.prefix(12))'s files")
            case .refused(let why): return none(ConfigSeal.inert(why, limit: 200))
            }
        case "approve":
            // A batch of held cards: one entry per item (its card's `seen`, or the SHA-256 of what was listed), and for a held config the hashes it
            // would seal, so a batch that accepts config carries the same digests a single accept does.
            guard let id = args["batch"]?.string, let batch = approveBatches.first(where: { $0.id == id }) else { return none("approve names no batch this node listed") }
            var entries: [String: String] = [:]
            for (index, item) in batch.items.enumerated() {
                entries["item:\(index):" + item.kind] = ContentDigest.sha256(Data(item.seen.utf8))
                if let card = item.card?["id"]?.string, let config = engine?.cards.resolve(card)?.config {
                    for (name, hash) in Self.configEntries(config) { entries["item:\(index):" + name] = hash }
                }
            }
            return .success(.init(kind: "files", sha256: ContentDigest.files(entries), commit: nil))
        case "config.accept":
            guard let wanted = args["card"]?.string, let config = engine?.cards.resolve(wanted)?.config else { return none("no held config on that card") }
            return .success(.init(kind: "files", sha256: ContentDigest.files(Self.configEntries(config))))
        case "push":
            guard let folder = args["folder"]?.string else { return none("push names no folder") }
            let root = repositoryOf(folder)
            guard let pending = engine?.leads.leads.values.first(where: { $0.root == root })?.push else { return none("no push is waiting for that project") }
            let tracking = Git.run(["rev-parse", "--verify", "--quiet", LeadRemote.trackingRef(remote: pending.remote, branch: pending.branch) + "^{commit}"], in: root)
            let base = tracking.ok ? tracking.output.trimmingCharacters(in: .whitespacesAndNewlines) : nil
            guard let range = ContentGit.range(base: base?.isEmpty == true ? nil : base, tip: pending.commit, in: root) else {
                return none("the commits of that push couldn't be read whole")
            }
            return .success(.init(kind: "range", sha256: range.sha256, commit: pending.commit, base: base))
        default:
            return none("this node can't yet bind \(request.kind) to the content it takes")
        }
    }

    /// What a config accept would seal, as named SHA-256 digests: the held items' and guard rails' hashes the card shows, its base branch, the floor
    /// and the rails' values (each encoded canonically and hashed).
    static func configEntries(_ config: ConfigHoldStore.Shown) -> [String: String] {
        var entries: [String: String] = [:]
        for (name, hash) in config.hashes { entries["hold:" + name] = hash }
        for (name, hash) in config.rails { entries["rail:" + name] = hash }
        entries["base"] = ContentDigest.sha256(Data((config.baseBranch ?? "").utf8))
        entries["floor"] = ContentDigest.sha256(config.floor.map { ApprovalSignature.canonical($0) } ?? Data())
        entries["guarded"] = ContentDigest.sha256(ApprovalSignature.canonical(config.guarded))
        return entries
    }

    /// Holds a tier (b) act of a window's page for the owner's signed approval. On `queue`.
    func windowSigned(_ request: NodeWire.Request, key: String, done: @escaping @Sendable (NodeWire.Failure?) -> Void) {
        let now = approvalNow()
        // A key whose last approval came to nothing (declined, cancelled, ran out) waits, as it does for the node's own dialog: no new sheet at once.
        if let wait = windowCooldown.remaining(key, now: now) {
            return done(.init(.voice, "an approval for this window came to nothing a moment ago, so none is held for \(Int(wait.rounded(.up))) s more: click again then"))
        }
        let expires = Int((now.timeIntervalSince1970 * 1000).rounded()) + ApprovalDescription.life
        let nonce = WebTokens.randomText(bytes: 16)
        let description: ApprovalDescription
        switch windowDescribe(request, nonce: nonce, expires: expires) {
        case .failure(let refusal): return done(.init(.refused, "this act can't be described to you whole, so nothing was asked: \(refusal.why)"))
        case .success(let made): description = made
        }
        guard windowApprovals.add(.init(description: description, request: request, key: key, done: done)) else {
            return done(.init(.voice, "too many approvals are waiting for this window: answer them in the window, or let them run out"))
        }
        queue.asyncAfter(deadline: .now() + .milliseconds(ApprovalDescription.life + 500)) { [weak self] in self?.windowApprovalsSweep() }
    }

    /// Every held approval past its time ended, with its words. On `queue`.
    func windowApprovalsSweep() {
        for entry in windowApprovals.expired(now: approvalNow()) {
            // An approval nobody answered counts as one that came to nothing: the next one for this key waits, and its queued ones go.
            entry.done(.init(.voice, "no approval came in \(ApprovalDescription.life / 1000) s: the window's sheet wasn't answered. Click again."))
            windowCameToNothing(entry.key)
        }
    }

    /// A window key's approval came to nothing (a sheet declined or run out, the node's own Touch ID declined or not shown): the key's
    /// quiet time starts and its other held approvals go with it, so the owner's no (or silence) is never followed at once by the next
    /// sheet a page queued. On `queue`.
    func windowCameToNothing(_ key: String) {
        windowCooldown.cameToNothing(key, now: approvalNow())
        for other in windowApprovals.drop(key: key) {
            other.done(.init(.voice, "another approval for this window came to nothing, so this one was dropped: click again when you want it"))
        }
    }

    /// `approval.pending` (a read): the descriptions the window's sheet shows, the node's own words. Anyone may read them (they
    /// hold what the owner's own pages asked, as the board does); none can be answered without the owner's key.
    func approvalPending(_ request: NodeWire.Request, reply: @escaping (NodeWire.Reply) -> Void) {
        let list = windowApprovals.descriptions(now: approvalNow())
        let items: [NodeWire.Value] = list.compactMap { try? JSONDecoder().decode(NodeWire.Value.self, from: ApprovalSignature.canonical($0)) }
        // Whose each is (the key id that asked): the app shows only the descriptions its own key's page asked, never another's.
        let owners = windowApprovals.owners(now: approvalNow())
        reply(.init(re: request.id, result: .object(["approvals": .array(items), "owners": .object(owners.mapValues(NodeWire.Value.string)), "tier": .string("Touch ID")])))
    }

    /// `approval.give {nonce, signature?}`: the owner's signature over the description held under `nonce` (raw, 64 bytes, base64url),
    /// or, with no signature, a decline. The act goes on only when the signature verifies against the key of the page that asked
    /// and the description recomputed from the held act equals the one signed. On `queue`.
    func approvalGive(_ request: NodeWire.Request, from facts: PeerFacts? = nil, token: Platform.PeerToken? = nil, reply: @escaping (NodeWire.Reply) -> Void) {
        let refuse = { (code: NodeWire.Code, why: String) in reply(.init(re: request.id, error: .init(code, why))) }
        guard let nonce = request.args?["nonce"]?.string, nonce.utf8.count <= 64, let held = windowApprovals.entry(nonce) else {
            return refuse(.refused, "no approval is waiting under that nonce: it was answered, ran out or never was")
        }
        guard let signatureText = request.args?["signature"]?.string else {
            // Require the verified window caller for unsigned declines under approval mode so arbitrary local
            // processes cannot silently cancel pending approvals or trigger WindowCooldown.
            if rule.mode == .approval, let approval, let facts,
               let why = approval.callerRefusal(kind: request.kind, args: request.args, peer: token, facts: facts, live: live, uid: rule.uid, window: true) {
                refusalNote(facts.pid, kind: request.kind, "refused unsigned approval.give decline from pid \(facts.pid): \(why)")
                return refuse(.voice, "not the Vibe Node window: \(why)")
            }
            if let taken = windowApprovals.take(nonce) {
                taken.done(.init(.voice, "declined in the window; no sheet for this window for \(Int(WindowCooldown.first)) s"))
                // The key's other held approvals go with it: a decline is the owner's no, not the next sheet's cue (a page may have queued several).
                windowCameToNothing(taken.key)
            }
            return reply(.init(re: request.id, result: .object(["declined": .bool(true)])))
        }
        // A key in its quiet time approves nothing: no fingerprint is taken for an act that couldn't go on (`windowCameToNothing` drops what was
        // held, so this is only ever a race's leftover).
        if let wait = windowCooldown.remaining(held.key, now: approvalNow()) {
            if let taken = windowApprovals.take(nonce) { taken.done(.init(.voice, "an approval for this window came to nothing a moment ago: click again then")) }
            return refuse(.voice, "an approval for this window came to nothing a moment ago, so none is taken for \(Int(wait.rounded(.up))) s more")
        }
        guard let acting = actingPages, let record = acting.windowKeyRecord(id: held.key) else {
            if let taken = windowApprovals.take(nonce) { taken.done(.init(.voice, "the window's key is no longer kept: pair the window again")) }
            return refuse(.refused, "the window's key is no longer kept")
        }
        let approval = windowApprovalKey(record)
        let ms = Int((approvalNow().timeIntervalSince1970 * 1000).rounded())
        guard held.description.expires > ms, let signature = LeadVaultV2.base64urlBytes(signatureText), signature.count == 64 else {
            return refuse(.refused, "that approval ran out, or the signature isn't 64 bytes: ask again")
        }
        // The signature first, against the description held: only the holder of the window's key can make this node read the act's content
        // again (the recompute below can run git); a wrong one is counted, and five drop the approval.
        guard ApprovalSignature.verify(publicKey: approval.key, signature: signature, expected: held.description) else {
            if let dropped = windowApprovals.wrongSignature(nonce) { dropped.done(.init(.voice, "too many wrong signatures: the approval was dropped")) }
            return refuse(.voice, "that signature isn't this window's over what was shown")
        }
        // What this node would say of the act it holds, now: a card changed since the owner looked is another message.
        guard case .success(let expected) = windowDescribe(held.request, nonce: held.description.nonce, expires: held.description.expires), expected == held.description else {
            if let taken = windowApprovals.take(nonce) { taken.done(.init(.refused, "the act changed after the sheet was shown: nothing was done; click again")) }
            return refuse(.refused, "the act changed after the sheet was shown: nothing was done")
        }
        guard let taken = windowApprovals.take(nonce) else { return refuse(.refused, "that approval was already taken") }
        reply(.init(re: request.id, result: .object(["accepted": .bool(true), "presence": .string(approval.enclave ? "secure-enclave" : "node")])))
        if approval.enclave {
            // Only where a key's store is attested (never yet): the Enclave saw the owner's finger for this digest.
            say(about: taken.request.kind, "\(taken.request.kind) from the window: signed with the Secure Enclave key (presence for that digest)")
            taken.done(nil)
        } else {
            // No Enclave key (or none this node can believe): the node's own Touch ID follows, whatever the window signed.
            windowTouch(taken.request, key: taken.key, done: taken.done)
        }
    }

    /// The key an approval is verified against, and whether its presence is the Enclave's: the approval key a `secure-enclave` window
    /// paired, else the window's own key (a software key: the node asks its own Touch ID after).
    /// `enclave` is true only where this node can believe the claim: `enclaveAttested` (nothing attests a key's store yet, so false), and
    /// then the node's own Touch ID follows every signed act whatever the key says of itself.
    func windowApprovalKey(_ record: LeadVaultV2.LastingKey) -> (key: Data, enclave: Bool) {
        if let text = record.approvalKey, let bytes = LeadVaultV2.base64urlBytes(text) { return (bytes, enclaveAttested && record.store == "secure-enclave") }
        return (LeadVaultV2.base64urlBytes(record.publicKey) ?? Data(), false)
    }
}
