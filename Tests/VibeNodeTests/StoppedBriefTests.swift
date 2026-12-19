import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// A project held config stops says so as its state (2026-12-05): on the user's v2 node held cards on the node's own launch
/// files stopped the whole project ("no worker, audit or merge starts") again and again, said only by a card at the bottom
/// of a feed. The briefing's first sentence is the stop and how long it has lasted, whoever wrote the rest.
@Suite struct StoppedBriefTests {
    static let root = "/home/dev/projects/ext"
    let opened = Date(timeIntervalSince1970: 1_796_472_360)

    private func held(_ root: String = StoppedBriefTests.root, every: Bool = false, at: Date) -> CardStore.Card {
        var card = CardStore.Card(root: root, kind: .configHeld, at: at)
        var shown = ConfigHoldStore.Shown(items: [ConfigHoldStore.Item(name: "~/.vibeswitcher/v2/node/lead/run", hash: "9e1d4c70b2a5", change: nil,
                                                                        outside: true, files: [], sinceAccept: "changed")])
        shown.holdsEvery = every ? true : nil
        card.config = shown
        return card
    }

    @Test func theSymptomAHoldThatStopsTheProjectIsTheBriefingsFirstSentence() {
        let now = opened.addingTimeInterval(6 * 60)
        let input = BriefingInput(since: 0, now: now.timeIntervalSince1970, projects: [], waiting: [], waitingCount: 0)
        let extra = NodeBrief.extra(boards: [], cards: [held(at: opened)], roots: [Self.root], now: now)
        #expect(extra.stops == ["Stopped: ext waits for you to accept a change, 6 min."])
        let text = NodeBrief.write(input, extra: extra, generate: nil, now: now.timeIntervalSince1970).text
        #expect(text.hasPrefix("Stopped: ext waits for you to accept a change, 6 min. "), "\(text)")
        // The model's briefing too: the stop goes first, whatever the model wrote.
        let written = NodeBrief.write(input, extra: extra, generate: { _ in "All quiet." }, now: now.timeIntervalSince1970).text
        #expect(written.hasPrefix("Stopped: ext waits for you to accept a change, 6 min."), "\(written)")
    }

    @Test func theHomeFoldersHoldStopsEveryProjectOnceAndAnAcceptedOneNone() {
        let now = opened.addingTimeInterval(65 * 60)
        var accepted = held("/home/dev/projects/other", at: opened)
        accepted.closed = "accepted"
        let stops = NodeBrief.stops(cards: [held(at: opened.addingTimeInterval(60)), held("/home/dev", every: true, at: opened), accepted],
                                    roots: [Self.root, "/home/dev/projects/other"], now: now)
        #expect(stops == ["Stopped: every project waits for you to accept a change, 1 h 5 min.",
                          "Stopped: ext waits for you to accept a change, 1 h 4 min."])
        #expect(NodeBrief.stops(cards: [held("/elsewhere", at: opened)], roots: [Self.root], now: now).isEmpty, "another project's hold")
        // A card with nothing held (rails to record, a first look owed) holds no work up: it stops nothing.
        var nothingHeld = held(at: opened)
        nothingHeld.config?.items = []
        #expect(!nothingHeld.isBlocking)
        #expect(NodeBrief.stops(cards: [nothingHeld], roots: [Self.root], now: now).isEmpty, "nothing held")
    }

    /// The join of build 5 with the hold fix: a hold the vault raises for a launch it reserved and couldn't place (its
    /// "not placed" mark, `LinuxSealList.unplacedPrefix`: an entry the seal had that no walk makes) reaches the card as
    /// the launch folders held, that entry a file removed, and stops the project like any other hold: blocking on the
    /// wire (the page's "Needs you"), and the briefing's first sentence.
    @Test func aLaunchNotPlacedHoldsAsTheStoppedStateAndABlockingCard() throws {
        let marker = LinuxSealList.unplacedPrefix + LeadVault.key(Self.root) + "/launch-" + UUID().uuidString
        let detail = ConfigSeal.heldDetail(name: LinuxSealList.runName, from: ConfigSeal.encode([marker: "0011223344556677 o 0"]),
                                           to: ConfigSeal.encode([:]), sessions: [], known: true)
        let file = try #require(detail.files.first)
        #expect(detail.files.count == 1 && file.path == marker && file.change == .removed, "\(detail.files)")
        var card = CardStore.Card(root: Self.root, kind: .configHeld, at: opened)
        card.config = ConfigHoldStore.Shown(items: [ConfigHoldStore.Item(name: LinuxSealList.runName, hash: "unplaced", outside: true, files: detail.files)])
        #expect(card.isBlocking)
        guard case .object(let fields) = card.value else { Issue.record("not an object"); return }
        #expect(fields["blocking"] == .bool(true))
        let now = opened.addingTimeInterval(3 * 60)
        #expect(NodeBrief.stops(cards: [card], roots: [Self.root], now: now) == ["Stopped: ext waits for you to accept a change, 3 min."])
    }
}
