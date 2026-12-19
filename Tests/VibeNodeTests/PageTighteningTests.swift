import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// What a page could already do on the join's base, tightened (the independent review of 2026-11-29, round 2): each
/// test here asks the node as a page asks it, with the page's mark (`Requests.voiced` with `via`, as `pageVoiced`
/// passes it), and as the terminal does. On the Mac too: a scratch host in this process (`NodeTestHost`, `macApp`)
/// welcomes the link, as in `PageRerunTests`.
@Suite(.timeLimit(.minutes(5)))
struct PageTighteningTests {
    private let scratch = Scratch()
    static let mark = "page 0123456789ab from http://localhost:8765"

    private final class World: @unchecked Sendable {
        let host: NodeTestHost
        let requests: Requests
        let memory = MemoryVaultV2()

        init(_ scratch: Scratch) async throws {
            host = try NodeTestHost(scratch, macApp: true)
            let root = scratch.url("node-root")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let link = HostLink(dialer: host.dialer, root: root, queue: DispatchQueue(label: "page-tightening"), sweep: { _ in })
            link.start()
            try #require(await eventually(timeout: 60) { link.queue.sync { link.state == .connected } }, "the link was never welcomed")
            requests = Requests(link: link, sessions: nil, rule: CardWorld.rule, root: root, hostSocket: host.socket, commit: "test", hostPID: 1)
            requests.actionRecord = memory.client
        }

        func stop() { host.stop() }

        /// `request` done as a user's voiced request (`via`: the page's mark; nil: the terminal's), its reply.
        func voiced(_ request: NodeWire.Request, via: String?) async -> NodeWire.Reply? {
            let reply = Locked<NodeWire.Reply?>(nil)
            let requests = requests
            requests.queue.async { requests.voiced(request, from: NodeLive.webPeer, via: via) { reply.value = $0 } }
            _ = await eventually(timeout: 60) { reply.value != nil }
            return reply.value
        }
    }

    /// The review's finding: the page's wire took the command line's `initialized`, and the start recorded the
    /// repository's hooks baseline empty before anything else, so an acting page could replace a listed repository's
    /// accepted hook copies (even with a start refused after). From a page it is refused before the engine is asked;
    /// from the terminal it goes on to the engine as before (this server has none, so that's what it says).
    @Test func aPagesStartNeverSaysInitialized() async throws {
        let world = try await World(scratch)
        defer { world.stop() }
        let folder = scratch.url("home/projects/x").path
        func lead(_ args: [String: NodeWire.Value]) -> NodeWire.Request {
            NodeWire.Request(id: "l", kind: "lead", args: args, action: UUID().uuidString.lowercased())
        }
        for value in [true, false] {
            let page = try #require(await world.voiced(lead(["folder": .string(folder), "initialized": .bool(value)]), via: Self.mark))
            #expect(page.error?.code == NodeWire.Code.refused.rawValue && page.error?.message.contains("a page never sends it") == true, "\(page)")
        }
        let terminal = try #require(await world.voiced(lead(["folder": .string(folder), "initialized": .bool(true)]), via: nil))
        #expect(terminal.error?.message.contains("starts no leads") == true, "the terminal's reaches the engine: \(terminal)")
        // Nor the terminal's `--allow` (a page's add returns with the passkey): refused, naming the command.
        let allowed = try #require(await world.voiced(lead(["folder": .string(folder), "allow": .bool(true)]), via: Self.mark))
        #expect(allowed.error?.message.contains("in a terminal") == true && allowed.error?.message.contains("--allow") == true, "\(allowed)")
        // A page's start without either is the start it always was.
        let plain = try #require(await world.voiced(lead(["folder": .string(folder)]), via: Self.mark))
        #expect(plain.error?.message.contains("starts no leads") == true, "\(plain)")
    }

    /// The review's attribution defect: after a page's config accept the lead heard "the user accepted … at the command
    /// line". The engine's message names where it was made, as the vault records the act.
    @Test func aPagesAcceptIsSaidAsThePagesToTheLead() {
        #expect(LeadEngine.acceptPlace(fromPage: true) == "on a paired page")
        #expect(LeadEngine.acceptPlace(fromPage: false) == "at the command line")
    }

    /// The blind check of 2026-11-29: a page's batch (This node › Approve) names only each card's folder, so it can't
    /// say what it leaves unshown: a held-config card goes in it only when every item is shown whole, the rest counted
    /// as the terminal's (its own card's Accept says what it shows). And a first head (no head recorded: a first look's
    /// base card) is never a page's, alone or in a batch: a page's accept of a first look returns with the passkey.
    @Test func aPagesBatchTakesOnlyWhatItShowsWholeAndNoFirstHead() {
        var shown = ConfigHoldStore.Shown(items: [.init(name: "~/.claude/skills", hash: "a"), .init(name: "~/.claude/settings.json", hash: "b")])
        shown.items[0].shown = .whole
        shown.items[1].shown = .none
        #expect(!ConfigHoldStore.shownWhole(shown))
        shown.items[1].shown = .partial
        #expect(!ConfigHoldStore.shownWhole(shown))
        shown.items[1].shown = nil
        #expect(!ConfigHoldStore.shownWhole(shown), "a card from before the field: not whole")
        shown.items[1].shown = .whole
        #expect(ConfigHoldStore.shownWhole(shown))
        #expect(ConfigHoldStore.shownWhole(.init()), "nothing held: nothing unshown")
        func base(_ from: BaseMoveStore.Shown.From) -> CardStore.Card {
            var card = CardStore.Card(root: "/home/u/x", kind: .baseMove)
            card.base = BaseMoveStore.Shown(branch: "main", from: from == .none ? nil : "abc", fromIs: from, to: "def", commits: [])
            return card
        }
        #expect(!Requests.pageMayAcceptBase(base(.none)), "a first head is the terminal's")
        #expect(Requests.pageMayAcceptBase(base(.recorded)), "a move from the head the vault recorded")
        // A start the reader gave, or the unsealed restart snapshot's, establishes no head in the vault (the review of
        // the first-visible branch): the terminal's, alone or in a batch.
        for from in [BaseMoveStore.Shown.From.given, .unverified] { #expect(!Requests.pageMayAcceptBase(base(from)), "\(from)") }
        #expect(!Requests.pageMayAcceptBase(CardStore.Card(root: "/r", kind: .configHeld)))
    }

    /// The review of the first-visible branch: a card keeps its id while what it can show changes (a kept copy gone, a
    /// file changed again), so a page's batch asks again, as the disk reads now, when each item acts
    /// (`ConfigHoldStore.stillShownWhole`, `LeadEngine.configAccept` with `fromPage` and `inBatch`). A card drawn "whole"
    /// whose skill file has no kept copy now is no longer whole; a card with nothing held stays so.
    @Test func aPagesBatchAsksAgainWhetherItIsShownWhole() {
        let home = scratch.url("home").path
        var shown = ConfigHoldStore.Shown(items: [.init(name: ConfigSeal.copiedFolder, hash: "a",
                                                        files: [.init(path: "s/SKILL.md", change: .changed, kind: "f", before: "1", after: "2")])])
        shown.items[0].shown = .whole
        #expect(ConfigHoldStore.shownWhole(shown), "as drawn")
        #expect(!ConfigHoldStore.stillShownWhole(shown, home: home), "no copy kept now: not whole")
        #expect(ConfigHoldStore.stillShownWhole(.init(), home: home))
    }

    /// The review of the first-visible branch, its first finding: once the terminal accepted the base branch the vault
    /// can still lack its head, and a base card whose start the reader gave (`--from`) or the unsealed restart snapshot
    /// supplied passed the page's gate; accepting it wrote a first head. A page's base accept now needs the card's start
    /// to be the head the vault records, read again in the turn that records the move: a given or unverified start is
    /// refused naming the terminal's command, and so is a recorded start the vault no longer holds (it moved since the
    /// card was drawn). Nothing is written then. A move from the live recorded head is the page's as before, and the
    /// terminal still takes a given start.
    @Test func aPagesBaseAcceptNeedsTheLiveRecordedHead() async throws {
        // The cards' vault: main accepted as the base branch (as the terminal's `config accept` records it), heads kept
        // here, the rest the scratch host's. The state the review names: no head recorded for the base.
        let heads = Locked<[String: String]>([:])
        let world = try await CardWorld.make(scratch) { host in
            let socket = host.socket
            return LeadVault(folder: host.root.appendingPathComponent("cards-vault", isDirectory: true)) { request in
                switch request {
                case .guarded: return .guarded([ConfigHoldStore.baseBranchKey: LeadVault.hash("")])
                case .head(_, let branch): return .head(heads.value[branch])
                case .setHead(_, let branch, let commit):
                    heads.mutate { $0[branch] = commit }
                    return .ok
                default: return try HostCall.vault(request, socket: socket)
                }
            }
        }
        defer { world.stop() }
        let memory = MemoryVaultV2()
        world.queue.sync { world.requests.actionRecord = memory.client }
        let (repo, vault) = (world.repo, world.engine.cardVault)
        let first = try await scratchGit(repo, ["rev-parse", "main"])
        try await scratchGit(repo, ["merge", "-q", "--ff-only", try await taskBranch(repo, task: "one")])
        let second = try await scratchGit(repo, ["rev-parse", "main"])
        func head() async throws -> String? { try await offPool { try vault.head(root: repo, branch: "main") } }
        func show(from: String? = nil) async throws -> CardStore.Card {
            let reply = try #require(await world.ask("base.show", from.map { ["folder": .string(repo), "from": .string($0)] } ?? ["folder": .string(repo)]))
            let id = try #require(reply.result?["card"]?["id"]?.string, "\(reply)")
            return try #require(world.card(id))
        }
        func pageAccept(_ card: CardStore.Card) async -> NodeWire.Reply? {
            let reply = Locked<NodeWire.Reply?>(nil)
            let request = NodeWire.Request(id: "b", kind: "base.accept", args: ["card": .string(card.id), "code": .string(card.code)],
                                           action: UUID().uuidString.lowercased())
            world.queue.async { world.requests.voiced(request, from: NodeLive.webPeer, via: Self.mark) { reply.value = $0 } }
            _ = await eventually(timeout: 60) { reply.value != nil }
            return reply.value
        }
        func refusedToTheTerminal(_ reply: NodeWire.Reply?) -> Bool {
            reply?.ok == false && reply?.error?.message.contains("vibeswitcher base show") == true
        }
        #expect(try await head() == nil, "no head recorded yet")
        // A start the reader gave.
        let given = try await show(from: first)
        #expect(given.base?.fromIs == .given)
        let refusedGiven = await pageAccept(given)
        #expect(refusedToTheTerminal(refusedGiven), "\(String(describing: refusedGiven))")
        #expect(try await head() == nil, "a page wrote no first head")
        // The snapshot's start (after a host restart), unverified.
        try await offPool { LeadEngine.snapshotHead(first, branch: "main", root: repo, node: world.engine.root) }
        let unverified = try await show()
        #expect(unverified.base?.fromIs == .unverified, "\(String(describing: unverified.base))")
        let refusedUnverified = await pageAccept(unverified)
        #expect(refusedToTheTerminal(refusedUnverified), "\(String(describing: refusedUnverified))")
        #expect(try await head() == nil, "a page wrote no first head")
        // A recorded start that moved since the card was drawn: the live head is read again.
        try await offPool { try vault.setHead(first, root: repo, branch: "main") }
        let recorded = try await show()
        #expect(recorded.base?.fromIs == .recorded && recorded.base?.from == first, "\(String(describing: recorded.base))")
        try await offPool { try vault.setHead(second, root: repo, branch: "main") }
        let refusedStale = await pageAccept(recorded)
        #expect(refusedToTheTerminal(refusedStale), "\(String(describing: refusedStale))")
        #expect(try await head() == second, "nothing written")
        // A move from the live recorded head: the page's.
        try await scratchGit(repo, ["merge", "-q", "--ff-only", try await taskBranch(repo, task: "two", file: "b.txt")])
        let third = try await scratchGit(repo, ["rev-parse", "main"])
        let live = try await show()
        #expect(live.base?.fromIs == .recorded && live.base?.from == second, "\(String(describing: live.base))")
        let accepted = await pageAccept(live)
        #expect(accepted?.ok == true, "\(String(describing: accepted))")
        #expect(try await head() == third)
        // A look's card (a move the base look drew, from the head the vault recorded): the page's while the vault's head
        // is still where the move starts, read where the move is written; refused once it moved, nothing written.
        try await scratchGit(repo, ["merge", "-q", "--ff-only", try await taskBranch(repo, task: "three", file: "c.txt")])
        let fourth = try await scratchGit(repo, ["rev-parse", "main"])
        let move = try JSONDecoder().decode(LeadVault.BaseMove.self, from: Data(
            #"{"branch":"main","from":"\#(third)","to":"\#(fourth)","accepted":false,"commits":[],"sessions":[]}"#.utf8))
        var looked = CardStore.Card(root: repo, kind: .baseMove)
        looked.base = BaseMoveStore.Shown(move)
        world.queue.sync { world.engine.cards.put(looked) }
        #expect(looked.base?.fromIs == .recorded)
        try await offPool { try vault.setHead(second, root: repo, branch: "main") }
        let refusedLook = await pageAccept(looked)
        #expect(refusedToTheTerminal(refusedLook), "\(String(describing: refusedLook))")
        #expect(try await head() == second, "nothing written")
        try await offPool { try vault.setHead(third, root: repo, branch: "main") }
        let acceptedLook = await pageAccept(looked)
        #expect(acceptedLook?.ok == true, "\(String(describing: acceptedLook))")
        #expect(try await head() == fourth)
        // The terminal takes a given start as before.
        let terminalGiven = try await show(from: first)
        let terminal = try #require(await world.ask("base.accept", ["card": .string(terminalGiven.id), "code": .string(terminalGiven.code)]))
        #expect(terminal.ok, "\(terminal)")
    }
}
