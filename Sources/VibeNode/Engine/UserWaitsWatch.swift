import Foundation
import VibeCore

/// What waits on the user, told to each project's lead (`UserWaits`, 2026-12-05): after each refresh the engine reads
/// the open cards of each root it leads (its own, and the home folder's held config that stops every project) and, when
/// that set changed since the lead was last told, sends an FYI that comes with the lead's next prompt; when one of them
/// first passes the node's threshold (`wait_alert_minutes`), a notice that wakes the lead to re-raise it. Cards are the
/// engine's own (question.post, held config, approvals), never a board's words. On `queue`.
extension LeadEngine {
    /// The waits of `root`'s project, oldest first: its open cards, and held config that holds every project.
    func userWaits(root: String) -> [UserWaits.Wait] {
        cards.list().filter { card in
            card.isOpen && (card.root == root || (card.kind == .configHeld && card.config?.holdsEvery == true))
        }.map { card in
            switch card.kind {
            case .question where card.question?.isToDo == true:
                return .init(id: card.id, kind: .todo, short: card.question?.short, text: card.question?.text ?? "", since: card.at)
            case .question:
                return .init(id: card.id, kind: .question, short: card.question?.short, text: card.question?.text ?? "", since: card.at)
            case .approval:
                return .init(id: card.id, kind: .approval, short: card.question?.short, text: card.question?.text ?? "", since: card.at)
            case .configHeld where !card.isBlocking:
                // Rails to record or a first look owed: it waits on the user, and holds nothing up.
                return .init(id: card.id, kind: .other, text: "config to look at (it holds no work up)", since: card.at)
            case .configHeld:
                // Names a merged commit may choose (plugin ids): shown inert, as the card shows them.
                let names = (card.config?.items.map(\.name) ?? []).map { ConfigSeal.inert($0, limit: 80) }
                let what = card.config?.holdsEvery == true ? "every project waits on it" : (names.prefix(3).joined(separator: ", ") + (names.count > 3 ? ", …" : ""))
                return .init(id: card.id, kind: .held, text: what.isEmpty ? "files changed" : what, since: card.at)
            default:
                return .init(id: card.id, kind: .other, text: card.settle ?? card.kind.rawValue, since: card.at)
            }
        }.sorted { $0.since < $1.since }
    }

    /// Tells each lead what waits on its user when that changed, and wakes it once for each wait gone late.
    func lookAtUserWaits(roots: Set<String>, now: Date) {
        let minutes = waitAlertMinutes
        for root in roots.sorted() where leads.leads[NodeIds.project(root: root)] != nil {
            let waits = userWaits(root: root)
            let ids = Set(waits.map(\.id))
            // A card closed is told no more.
            waitsLateTold[root] = (waitsLateTold[root] ?? []).intersection(ids)
            if ids != (waitsTold[root] ?? []) {
                // A root told nothing yet and with nothing waiting needs no "nothing waits".
                if !(waitsTold[root] == nil && ids.isEmpty) {
                    let text = UserWaits.told(waits, now: now, late: minutes)
                    deliver(built: { text }, from: .system(UserWaits.sender), root: root, action: nil)
                }
                waitsTold[root] = ids
            }
            let late = waits.filter { now.timeIntervalSince($0.since) >= Double(minutes) * 60 && !(waitsLateTold[root] ?? []).contains($0.id) }
            if !late.isEmpty {
                let text = UserWaits.late(late, now: now, minutes: minutes)
                deliver(built: { text }, from: .system(UserWaits.sender), root: root, action: nil)
                waitsLateTold[root, default: []].formUnion(late.map(\.id))
            }
        }
    }
}
