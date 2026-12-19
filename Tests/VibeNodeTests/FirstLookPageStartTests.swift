import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// A page's start that meets the vault's first look, through the real `lead` request (2026-12-06: "Start a fresh one"
/// was told "accept them in a terminal (`vibeswitcher config held … --long`), then start the lead again" while the
/// Accept for those very things was lower on the same page). On a scratch host in the test process (`CardWorld`), an
/// engine whose starts make the first look (`Options.firstLook`), its claude a script that does nothing (no lead ever
/// runs: every start here is refused before one would). The reply comes once the first look's cards are drawn, so a
/// page is told what its cards let it do: where the page may accept every one, its Accept and start and no terminal;
/// where one is a terminal's (a first accept, the base's first head), that card's terminal line.
@Suite(.serialized, .timeLimit(.minutes(5)))
struct FirstLookPageStartTests {
    private let scratch = Scratch()

    private struct Node {
        let world: CardWorld
        let engine: LeadEngine
        let requests: Requests
    }

    private func node() async throws -> Node {
        let world = try await CardWorld.make(scratch, macApp: true)
        let claude = scratch.url("claude")
        try writeClosedOnExec("#!/bin/sh\nexit 0\n", to: claude)
        var options = LeadEngine.Options()
        options.answersTrust = false
        options.home = world.host.home.path
        options.firstLook = true
        options.claudeLink = claude.path
        let engine = LeadEngine(root: world.host.root, nodeRoot: scratch.url("node-root"), link: world.world.link, clock: nil, options: options)
        let requests = Requests(link: world.world.link, sessions: nil, rule: CardWorld.rule, root: world.host.root, hostSocket: world.host.socket,
                                commit: "test", hostPID: 1)
        requests.shutdown = { .error("not in this test") }
        requests.engine = engine
        requests.home = world.host.home.path
        return Node(world: world, engine: engine, requests: requests)
    }

    /// `lead` as a page sends it (its action marked as an acting page's): the act's reply.
    private func pageStart(_ node: Node, folder: String) async throws -> NodeWire.Reply {
        let reply = Locked<NodeWire.Reply?>(nil)
        let action = UUID().uuidString.lowercased()
        let request = NodeWire.Request(id: UUID().uuidString, kind: "lead", args: ["folder": .string(folder)], action: action)
        node.world.queue.async {
            node.requests.pageMarks[action] = "page"
            node.requests.lead(request) { reply.value = $0 }
        }
        _ = await eventually(timeout: 120) { reply.value != nil }
        return try #require(reply.value)
    }

    private func openCards(_ node: Node) -> [CardStore.Card] {
        node.world.queue.sync { node.engine.cards.cards.values.filter { $0.closed == nil && ($0.kind == .configHeld || $0.kind == .baseMove) } }
    }

    /// The user accepts every open card in a terminal (the home's too), once the start's cards are drawn.
    private func acceptAll(_ node: Node) async throws {
        _ = await eventually(timeout: 60) { !openCards(node).isEmpty }
        for _ in 0..<4 {
            let cards = openCards(node)
            if cards.isEmpty { break }
            for card in cards {
                // The accept's own act (what `config accept` and `base accept` run once the vault recorded the user's
                // action; this scratch host keeps no such record).
                let done = Locked<String?>(nil)
                node.world.queue.async {
                    if card.kind == .configHeld {
                        node.engine.configAccept(card: card.id) { done.value = (try? $0.get()) == nil ? "\($0)" : "" }
                    } else {
                        node.engine.baseAccept(card: card.id) { done.value = (try? $0.get()) == nil ? "\($0)" : "" }
                    }
                }
                _ = await eventually(timeout: 120) { done.value != nil }
                #expect(done.value == "", "\(card.kind): \(done.value ?? "no answer")")
            }
        }
        #expect(openCards(node).isEmpty, "\(openCards(node).map { ($0.kind, $0.config?.items.map(\.name) ?? []) })")
    }

    private func change(_ node: Node, _ text: String) throws {
        let settings = (node.world.repo as NSString).appendingPathComponent(".claude/settings.json")
        try FileManager.default.createDirectory(atPath: (settings as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: settings, atomically: true, encoding: .utf8)
    }

    @Test func aPagesStartIsToldItsOwnAcceptAndStartWhereThePageMayAcceptAndATerminalOnlyWhereNot() async throws {
        let node = try await node()
        defer { node.world.stop() }
        let repo = node.world.repo

        // A fresh vault: its first look made, the base's first head owed, which no page accepts: its terminal line.
        let first = try #require(try await pageStart(node, folder: repo).error?.message, "the start went ahead")
        #expect(first.contains("first look waits on you") && first.contains("vibeswitcher base show"), "\(first)")

        // The base's head recorded (`base accept` of its first head, a terminal's), so what the first look owes is the
        // config alone; and something the project watches changed before any accept of its config: a first accept,
        // which only a terminal makes. Its card's terminal line, never Accept and start, and no `config held` command.
        let probes = scratch.url("probes")
        try FileManager.default.createDirectory(at: probes, withIntermediateDirectories: true)
        let ran = LeadInit.git(["rev-parse", "HEAD"], in: repo, home: node.world.host.home.path, scratch: probes)
        try #require(ran.ok, "\(ran)")
        let head = ran.trimmed
        let vault = node.world.world.link.vault
        try await offPool { try vault.setHead(head, root: repo, branch: Worktrees.mainBranch(root: repo)) }
        try change(node, #"{"hooks":{"PostToolUse":[]}}"#)
        let second = try #require(try await pageStart(node, folder: repo).error?.message, "the start went ahead")
        #expect(second.contains("first look waits on you") && !second.contains("where main starts"), "\(second)")
        #expect(second.contains("its terminal line where this page can't accept it") && !second.contains("Accept and start there"), "\(second)")
        #expect(!second.contains("vibeswitcher config held"), "the card itself is on the page: \(second)")
        // The reply came once its cards were drawn.
        #expect(openCards(node).contains { $0.kind == .configHeld })
        try await acceptAll(node)

        // Changed again after that accept: its card a page may accept, so its Accept and start, and no terminal at all.
        try change(node, #"{"hooks":{"PostToolUse":[],"Stop":[]}}"#)
        let third = try #require(try await pageStart(node, folder: repo).error?.message, "the start went ahead")
        #expect(third.contains("its cards are on this page, and Accept and start there accepts them and starts the lead in one click"), "\(third)")
        #expect(!third.contains("terminal") && !third.contains("vibeswitcher config held") && !third.contains("start the lead again"), "\(third)")
        let held = openCards(node).filter { $0.kind == .configHeld }
        #expect(!held.isEmpty && held.allSatisfy { $0.config?.pageMayAccept == true || ($0.config?.items.isEmpty ?? false) },
                "\(held.map { ($0.root, $0.config?.pageMayAccept as Any) })")
    }
}
