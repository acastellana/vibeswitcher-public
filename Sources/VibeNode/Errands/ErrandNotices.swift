import Foundation
import VibeCore

/// The errands' notices (the errands design's slice 1): a private limit of their own, at most one each 15 minutes for the
/// node, coalescing every card admitted meanwhile; their text the node's alone ("A session on NAME asks you something:
/// open VibeSwitcher to see it"), no word of the asker's, no project, no count. A notice is the `notice` entry of the
/// `errandCards` collection, which a page raises its local notification from. Whether a notice was raised, coalesced,
/// shown or seen changes no count and no reply: nothing here is read by admission or by `ErrandStatus`.
public final class ErrandNotices: @unchecked Sendable {
    /// The `errandCards` collection's `notice` entry, under its id `notice`.
    public let changes = Changes<NodeWire.Value>()
    public static let entry = "notice"
    public static let every: TimeInterval = 15 * 60

    /// The node's name in its line.
    let name: String
    private var lastRaised: Date?
    /// Cards admitted since the last notice, waiting for the limit to let the next one out.
    private var waiting = false
    private var serial = 0

    public init(name: String) { self.name = name }

    /// The node's line: the same for every card.
    public static func line(node: String) -> String { "A session on \(node) asks you something: open VibeSwitcher to see it" }

    /// A card was admitted at `now`: a notice now, or one coalesced into the next once the limit lets it.
    func admitted(now: Date) {
        if let last = lastRaised, now.timeIntervalSince(last) < Self.every {
            waiting = true
            return
        }
        raise(now)
    }

    /// The limit's window passed with cards waiting: their one notice.
    func sweep(now: Date) {
        guard waiting, let last = lastRaised, now.timeIntervalSince(last) >= Self.every else { return }
        raise(now)
    }

    private func raise(_ now: Date) {
        waiting = false
        lastRaised = now
        serial += 1
        changes.send(Self.entry, .object(["kind": .string("notice"), "notice": .string(Self.line(node: name)), "at": .date(now), "serial": .int(serial)]))
    }

    /// The gate turned off: no entry remains.
    func clear() {
        waiting = false
        changes.send(Self.entry, nil)
    }
}
