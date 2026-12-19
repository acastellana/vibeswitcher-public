import Foundation
import VibeCore

/// The errands' desk (the errands design's slice 1): what `errand.file`, `errand.status` and `errand.cancel` do. A filed
/// errand is read as the plugins' one reader reads (`PluginDesk.pair`: bounded regular files, no link followed, the digest
/// of those bytes), its stamp checked as the host's (`LeadVault.verifyErrand`); then decoded closed (`ErrandAsk`), its
/// asker live with the stamp's start, the policy (`ErrandPolicy`), a mute, the counts (`ErrandAdmission`); then the card.
///
/// Every answer to the asker is one of a few fixed ones, the same whoever is watching: nothing about a page, a device, a
/// notice or the counts remaining.
extension Errands {
    /// What the desk answers: a result, or a refusal's code and words.
    public enum Answer: Equatable {
        case result(NodeWire.Value)
        case refused(NodeWire.Code, String)
    }

    /// The fixed words of a refusal the asker gets.
    public static let offWords = "errands are off on this node"
    public static let mutedWords = "the user muted this session's errands for now"
    public static let goneWords = "no such errand of this session"
    public static let checkWords = "would ask the user"
    /// The asker's cancel when another ending was taken first.
    public static let changedWords = "this errand is being settled or has ended: ask its status"
    /// The asker's cancel whose keep couldn't be written.
    public static let cancelNotKeptWords = "the cancel couldn't be kept on this node, so the errand is still open"

    /// A preflight's digest of its request's bytes: never a filing's, so a preflight's stamp can't file anything.
    public static func checkDigest(_ bytes: Data) -> String { WalletStamp.digest(Data("vibeswitcher-errand-check\0".utf8) + bytes) }

    /// A status or cancel stamp's digest: of the operation and the errand it names.
    public static func opDigest(_ op: ErrandStamp.Op, errand: String) -> String { WalletStamp.digest(Data("errand.\(op.rawValue)\0\(errand)".utf8)) }

    /// The most an errand's request file is read: a `ui.show` of 8 blocks of 16 KiB with every field at its limit, in
    /// the characters JSON escapes to six bytes (`\u0001`), is about 850 KiB (`ErrandCardReplyTests`).
    static let requestBytesAtMost = 1024 * 1024

    // MARK: Filing

    /// `errand.file`: the request `<id>` the filer wrote in `folder` (`check`: its preflight in `check/`, which is never
    /// removed or admitted). `then` on `queue`.
    public func file(id: String, check: Bool, then: @escaping (Answer) -> Void) {
        dispatchPrecondition(condition: .onQueue(queue))
        // The vault couldn't be asked at the restore (its level isn't known yet either): not ready, asked again at the sweep.
        guard !restorePending else { return then(.refused(.notYet, Self.notReadyWords)) }
        guard isOn else { return then(.refused(.off, Self.offWords)) }
        guard WalletRequestFormat.isID(id) else { return then(.refused(.badArgs, "id is a filed errand's id (a UUID)")) }
        let id = id.lowercased()
        let from = check ? folder.appendingPathComponent("check", isDirectory: true) : folder
        let (verify, currentFacts) = (verify, currentFacts)
        work.async { [weak self] in
            let read = Self.read(folder: from, id: id, check: check, verify: verify)
            // A filing's pair is consumed whatever comes of it; a preflight's stays its filer's to remove.
            if !check { for name in ["\(id).json", "\(id).seal"] { unlink(from.appendingPathComponent(name).path) } }
            // The host's facts of the asker now, beside the stamp's (asked once the stamp is known to be the host's).
            let now = (try? read.get()).map { _, stamp in Result { try currentFacts(stamp.session) } }
            guard let self else { return }
            self.queue.async {
                switch read {
                case .failure(let refusal): then(.refused(refusal.code, refusal.description))
                case .success(let (ask, stamp)): self.admit(ask, stamp: stamp, now: now, check: check, then: then)
                }
            }
        }
    }

    /// The pair read, its stamp the host's, its errand decoded closed. Blocking: on `work`.
    static func read(folder: URL, id: String, check: Bool, verify: ([ErrandStamp]) throws -> [Bool]) -> Result<(ErrandAsk, ErrandStamp), ErrandAsk.Refusal> {
        let pair: (bytes: Data, stamp: ErrandStamp)
        switch PluginDesk.pair(folder: folder, id: id, as: ErrandStamp.self, limit: requestBytesAtMost,
                               digest: check ? checkDigest : WalletStamp.digest) {
        case .failure(let failure): return .failure(.bad("errand \(id) isn't filed with its stamp (\(failure))"))
        case .success(let read): pair = read
        }
        guard pair.stamp.op == nil else { return .failure(.bad("errand \(id)'s stamp is a status or cancel stamp, not a filing's")) }
        guard (try? verify([pair.stamp])) == [true] else { return .failure(.bad("errand \(id)'s stamp isn't the session host's")) }
        do {
            let ask = try ErrandAsk.decode(pair.bytes)
            // The request is its file's (as `PluginDesk` reads a plugin's): a pair filed under another request's id is
            // nobody's to admit.
            guard ask.id.lowercased() == id.lowercased() else { return .failure(.bad("errand \(id)'s request names another id than its file")) }
            return .success((ask, pair.stamp))
        } catch let refusal as ErrandAsk.Refusal {
            return .failure(refusal)
        } catch {
            return .failure(.bad("errand \(id) doesn't read"))
        }
    }

    /// The decoded errand, judged and (unless `check`) admitted. On `queue`.
    /// `standing`: the host's facts of the asker now (`currentFacts`): unless they are the stamp's (its start, role,
    /// project, and whether the user opened it), it is refused, so a stamp made while a session was the user's own
    /// asks nothing once another process typed into it, or once its role changed (the slice's review, finding 8).
    ///
    /// An admission is the design's T1: taken against `tentative` (the counts, the mutes and the requests filed with
    /// every change already taken; the room for every open card to settle), and answered once its write has landed:
    /// `pending` with its id, whatever the gate says by then (judged at the turn it was taken: round 4). A write the vault
    /// refused refuses it (nothing seen, its count with it); one whose result isn't known is told so, never refused.
    func admit(_ ask: ErrandAsk, stamp: ErrandStamp, now standing: Result<ErrandStamp, Error>?, check: Bool, then: @escaping (Answer) -> Void) {
        switch judge(ask, stamp: stamp, now: standing, check: check) {
        case .answered(let answer): then(answer)
        case .admit(let card):
            take(.admit(card)) { result in
                switch result {
                case .landed: then(.result(.object(["id": .string(card.id), "request": .string(ask.id), "state": .string("pending")])))
                case .failed: then(.refused(.internal, "errand \(ask.id) couldn't be kept on this node, so it isn't asked"))
                case .unknown: then(.refused(.internal, ErrandFiling.unknownWords))
                case .paused: then(.refused(.busy, Self.pausedWords))
                }
            }
        }
    }

    enum Judged {
        case answered(Answer)
        case admit(ErrandCard)
    }

    private func judge(_ ask: ErrandAsk, stamp: ErrandStamp, now standing: Result<ErrandStamp, Error>?, check: Bool) -> Judged {
        let now = now()
        func refused(_ code: NodeWire.Code, _ why: String) -> Judged { .answered(.refused(code, why)) }
        guard isOn else { return refused(.off, Self.offWords) }
        guard trusted else { return refused(.busy, Self.heldWords) }
        guard saving else { return refused(.notYet, Self.notReadyWords) }
        guard !frozen else { return refused(.busy, Self.pausedWords) }
        let tentative = tentative
        guard ask.session == stamp.session.lowercased() else { return refused(.badArgs, "errand \(ask.id) names another session than its stamp") }
        switch standing {
        case .success(let facts)?:
            guard facts.session == stamp.session.lowercased(), abs(facts.startedAt - stamp.startedAt) < 0.001, facts.role == stamp.role,
                  facts.project == stamp.project, facts.isYours == stamp.isYours else {
                return refused(.role, "errand \(ask.id)'s session isn't as it was when it was stamped (its role, its project, or whether you opened it and "
                               + "nobody else typed into it last): file it again")
            }
        case .failure?, nil:
            return refused(.gone, "errand \(ask.id)'s session isn't one the session host runs now, or the host couldn't say")
        }
        guard ask.created.timeIntervalSince(now) <= PluginDesk.aheadAtMost else { return refused(.badArgs, "errand \(ask.id) is dated ahead of this clock") }
        guard let session = sessions().first(where: { $0.id.uuidString.lowercased() == stamp.session.lowercased() && $0.isLive }),
              abs(session.startedAt.timeIntervalSince1970 - stamp.startedAt) < 0.001 else {
            return refused(.gone, "errand \(ask.id)'s session isn't live, or isn't the one that filed it")
        }
        if let why = ErrandPolicy.refusal(ask.kind, stamp: stamp) { return refused(.role, why) }
        if let until = tentative.mutes[stamp.session.lowercased()], until > now { return refused(.muted, Self.mutedWords) }
        guard !tentative.filed.contains(ask.id) else { return refused(.badArgs, "errand \(ask.id) was filed already: file a new one") }
        if let why = tentative.admission.refusal(kind: ask.kind, session: stamp.session.lowercased(), project: stamp.project,
                                                 open: tentative.open, now: now) {
            return refused(.busy, why)
        }
        let id = ErrandCard.newID()
        let place: String = {
            let root = stamp.role == .user ? session.cwd : (projectRoot(stamp.project) ?? session.cwd)
            let name = (root as NSString).lastPathComponent
            return name.isEmpty ? root : name
        }()
        let card = ErrandCard(id: id, code: NodeIds.code(card: id), request: ask.id, ask: ask,
                              asker: .init(session: stamp.session.lowercased(), startedAt: stamp.startedAt, role: stamp.role, project: stamp.project,
                                           name: PluginDesk.asker(session), place: place),
                              admittedAt: now)
        // What the keep can hold with room for every open card to settle (the design read's A5): past its 4 MiB, the node
        // holds too much to keep one more across a restart.
        guard tentative.applying([.admit(card)]).fits else {
            return refused(.busy, "too much is open on this node to keep one more errand: file it again once some are answered")
        }
        if check { return .answered(.result(.object(["would": .string(Self.checkWords)]))) }
        return .admit(card)
    }

    // MARK: The asker's own

    /// `errand.status` or `errand.cancel` with a stamp (`args["stamp"]`): the host's, fresh (a minute, its nonce unseen),
    /// naming its operation, and its session and start the card's asker's. Anything else is `gone`, the same words as for
    /// an id nobody filed. `then` on `queue`.
    public func asker(_ op: ErrandStamp.Op, args: [String: NodeWire.Value]?, then: @escaping (Answer) -> Void) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard isOn else { return then(.refused(.off, Self.offWords)) }
        guard let given = args?["stamp"], let stamp = try? JSONDecoder().decode(ErrandStamp.self, from: NodeWire.line(given)) else {
            return then(.refused(.badArgs, "errand.\(op.rawValue) needs the host's stamp"))
        }
        guard stamp.op == op, let errand = stamp.errand, let nonce = stamp.nonce, ErrandStamp.isNonce(nonce), stamp.at != nil, stamp.awake != nil,
              stamp.digest == Self.opDigest(op, errand: errand) else {
            return then(.refused(.badArgs, "the stamp isn't an errand.\(op.rawValue) stamp"))
        }
        let verify = verify
        work.async { [weak self] in
            let valid = (try? verify([stamp])) == [true]
            guard let self else { return }
            self.queue.async { self.taken(op, stamp: stamp, errand: errand, nonce: nonce, valid: valid, then: then) }
        }
    }

    private func taken(_ op: ErrandStamp.Op, stamp: ErrandStamp, errand: String, nonce: String, valid: Bool, then: @escaping (Answer) -> Void) {
        let gone = Answer.refused(.gone, Self.goneWords)
        // The gate again at this turn (the review's finding 5): lowered while the stamp was checked, nothing is read or
        // cancelled.
        guard isOn else { return then(.refused(.off, Self.offWords)) }
        // Held (the keep untrusted): the fixed `gone`, never stale state.
        guard trusted else { return then(gone) }
        // Fresh on the awake clock (a wall-clock step neither revives nor kills one), and made since this server started
        // (a spent nonce of a predecessor's isn't remembered here).
        let now = awakeNow()
        guard valid, let made = stamp.awake, made >= startedAwake, now - made >= -1, now - made <= Self.stampLife else { return then(gone) }
        guard let card = cards.card(errand), card.asker.session == stamp.session.lowercased(), abs(card.asker.startedAt - stamp.startedAt) < 0.001 else {
            return then(gone)
        }
        // The asker live now, as the same process the stamp names (an ended session's unspent stamp is gone too).
        guard sessions().contains(where: { $0.id.uuidString.lowercased() == card.asker.session && $0.isLive
                                           && abs($0.startedAt.timeIntervalSince1970 - card.asker.startedAt) < 0.001 }) else { return then(gone) }
        guard nonces[card.id]?[nonce] == nil else { return then(gone) }
        nonces[card.id, default: [:]][nonce] = now
        switch op {
        // A show's stamp names no errand's operation (`asker` is asked only for status and cancel).
        case .show:
            then(gone)
        case .status:
            then(.result(ErrandStatus(card).value))
        case .cancel:
            // Its own cancel already landed (sent again with a new stamp after a lost reply): told so. Another ending
            // taken or landed: `changed`, naming nothing of the card. Answered once the write carrying it has landed; a
            // write refused or unknown is an error, never `pending` (the third review's F7).
            guard card.isOpen else { return then(card.state == .cancelled ? .result(ErrandStatus(card).value) : .refused(.changed, Self.changedWords)) }
            answers.settle(id: card.id, version: card.version, outcome: .cancel, by: "the asker", act: "cancel:\(nonce)") { settled in
                switch settled {
                case .success(let closed): then(.result(ErrandStatus(closed).value))
                case .failure(.changed), .failure(.gone): then(.refused(.changed, Self.changedWords))
                case .failure(.unknown): then(.refused(.internal, ErrandFiling.unknownWords))
                case .failure(.paused(let why)): then(.refused(.busy, why))
                case .failure: then(.refused(.internal, Self.cancelNotKeptWords))
                }
            }
        }
    }
}
