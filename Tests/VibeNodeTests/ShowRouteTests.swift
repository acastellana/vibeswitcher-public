import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// Where each show kind goes from each principal (the errands design's slice 1a): a page files no show; a dismissal is
/// a page's that drafts, through its own handler, never `Requests.draft`; a page that only reads hides a show in its own
/// view; the socket dismisses nothing; and the design read's second check across every principal at once.
@Suite(.timeLimit(.minutes(5)))
struct ShowRouteTests {
    private let scratch = Scratch()

    @Test func aPageFilesNoShow() {
        for rights: LiveRights in [[], .read, .draft, [.read, .draft], [.read, .draft, .act, .watch, .shows]] {
            #expect(Principal.page(rights, terminals: false).route("show.file") == .refused(.voice, "a page files no show"), "\(rights)")
        }
    }

    @Test func dismissNeverReachesRequestsDraft() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let session = try await world.session()
        _ = try await world.file(world.request(session), by: session)
        let item = try #require(world.held.first)
        // The lead's `draft` with a show's id finds no card and changes nothing.
        let reply = Locked<NodeWire.Reply?>(nil)
        world.queue.async { world.requests.draft(NodeWire.Request(id: "1", kind: "draft", args: ["card": .string(item.id), "version": .int(1), "text": .string("x")],
                                                                  action: UUID().uuidString.lowercased())) { reply.value = $0 } }
        try #require(await eventually(timeout: 30) { reply.value != nil })
        #expect(reply.value?.error?.code == NodeWire.Code.gone.rawValue, "\(String(describing: reply.value))")
        #expect(world.held.count == 1)
        // Through the hub as a page sends it: the show's own handler answers, with the shows stream's seq.
        let live = world.live()
        let screen = WebRequestScreen(live.hub)
        let page = Recorder()
        screen.opened(page, rights: [.read, .draft])
        screen.text(NodeWire.message(NodeWire.Request(id: "d", kind: "show.dismiss", args: ["show": .string(item.id)], action: UUID().uuidString.lowercased())), on: page)
        try #require(await eventually(timeout: 30) { page.messages.contains { $0["re"]?.string == "d" } })
        let dismissed = page.messages.first { $0["re"]?.string == "d" }
        #expect(dismissed?["ok"]?.bool == true && dismissed?["result"]?["applied"]?["shows"]?.int != nil, "\(String(describing: dismissed))")
        #expect(world.held.isEmpty)
    }

    @Test func aReadingPageCantDismiss() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let session = try await world.session()
        _ = try await world.file(world.request(session), by: session)
        let item = try #require(world.held.first)
        let reply = await world.dismiss(item.id, rights: .read)
        #expect(reply?.error?.code == "voice", "\(String(describing: reply))")
        #expect(world.held.count == 1)
    }

    @Test func theSocketCantDismiss() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let session = try await world.session()
        _ = try await world.file(world.request(session), by: session)
        let item = try #require(world.held.first)
        for facts in [ErrandWorld.process, CardWorld.user] {
            let reply = await world.socket("show.dismiss", ["show": .string(item.id)], from: facts)
            #expect(reply?.error?.code == "voice", "\(String(describing: reply))")
        }
        #expect(world.held.count == 1)
    }

    /// E2, the design read's second check: real routing for the socket, the terminal, and a local and a tailnet page with no
    /// read, read only, draft only, and read and draft rights: initial snapshots, deltas, a reconnect and rights lost;
    /// dismissals counted and local hides changing nothing; a session can't voice a list, file as a page, dismiss, read by
    /// id or infer a dismissal from later capacity.
    @Test func everyPrincipalSeesAndChangesOnlyWhatItMay() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let live = world.live()
        let session = try await world.session()
        _ = try await world.file(world.request(session, title: "FIRST"), by: session)
        let first = try #require(world.held.first)
        let local = WebRequestScreen(live.hub)
        local.loopback = true
        let tailnet = WebRequestScreen(live.hub)
        var number = 0
        func send(_ screen: WebRequestScreen, _ page: Recorder, _ kind: String, _ args: [String: NodeWire.Value]) async -> NodeWire.Value? {
            number += 1
            let id = "r\(number)"
            screen.text(NodeWire.message(NodeWire.Request(id: id, kind: kind, args: args, action: UUID().uuidString.lowercased())), on: page)
            _ = await eventually(timeout: 30) { page.messages.contains { $0["re"]?.string == id } }
            return page.messages.first { $0["re"]?.string == id }
        }
        func refusedVoice(_ reply: NodeWire.Value?) -> Bool { reply?["ok"]?.bool == false && reply?["error"]?["code"]?.string == "voice" }

        var readers: [(WebRequestScreen, Recorder)] = []
        for (name, screen) in [("local", local), ("tailnet", tailnet)] {
            for rights: LiveRights in [[], .read, .draft, [.read, .draft]] {
                let page = Recorder()
                screen.opened(page, rights: rights)
                let subscribed = await send(screen, page, "subscribe", ["sub": .string("s"), "collection": .string("shows")])
                let listed = await send(screen, page, "show.list", [:])
                let filed = await send(screen, page, "show.file", ["id": .string(UUID().uuidString)])
                #expect(refusedVoice(filed), "\(name) \(rights): a page files no show: \(String(describing: filed))")
                if rights.contains(.read) {
                    #expect(subscribed?["ok"]?.bool == true, "\(name) \(rights)")
                    try #require(await eventually(timeout: 30) { ShowWorld.text(.array(page.messages)).contains(first.id) }, "\(name) \(rights): the snapshot")
                    #expect(listed?["result"]?["shows"]?.array?.count == 1, "\(name) \(rights)")
                    readers.append((screen, page))
                } else {
                    #expect(refusedVoice(subscribed) && refusedVoice(listed), "\(name) \(rights): \(String(describing: subscribed)) \(String(describing: listed))")
                    #expect(!ShowWorld.text(.array(page.messages)).contains(first.id))
                }
                let dismissNothing = await send(screen, page, "show.dismiss", ["show": .string("local:show:none")])
                // A page dismisses only when it drafts and reads (round seven's finding 4): a draft-only token is refused,
                // and learns no sequence and nothing of what is held.
                #expect(rights.isSuperset(of: [.read, .draft]) ? dismissNothing?["result"]?["dismissed"]?.bool == false : refusedVoice(dismissNothing), "\(name) \(rights)")
                if !rights.contains(.read) { #expect(dismissNothing?["result"] == nil || dismissNothing?["result"] == .null, "\(name) \(rights): \(String(describing: dismissNothing))") }
            }
        }
        // A delta: a second show reaches every reader.
        _ = try await world.file(world.request(session, title: "SECOND"), by: session)
        let second = try #require(world.held.first { $0.title == "SECOND" })
        for (_, page) in readers { try #require(await eventually(timeout: 30) { ShowWorld.text(.array(page.messages)).contains(second.id) }) }
        // A local hide is the page's own: nothing sent, the tray as it was. A dismissal from a drafting page: one item gone for all.
        #expect(world.held.count == 2)
        let drafter = Recorder()
        local.opened(drafter, rights: [.read, .draft])
        let dismissed = await send(local, drafter, "show.dismiss", ["show": .string(first.id)])
        #expect(dismissed?["result"]?["dismissed"]?.bool == true)
        #expect(world.held.map(\.id) == [second.id], "one dismissal, one item gone")
        for (_, page) in readers {
            try #require(await eventually(timeout: 30) { page.messages.contains { ($0["changes"]?.array ?? []).contains { $0["id"]?.string == first.id && $0["value"] == .null } } },
                         "every reader told it went")
        }
        // A reconnect: a fresh snapshot holds what is held now. Rights lost: the same token reconnecting without read sees nothing.
        let again = Recorder()
        tailnet.opened(again, rights: .read)
        _ = await send(tailnet, again, "subscribe", ["sub": .string("s"), "collection": .string("shows")])
        try #require(await eventually(timeout: 30) { ShowWorld.text(.array(again.messages)).contains(second.id) })
        #expect(!ShowWorld.text(.array(again.messages)).contains(first.id))
        let lost = Recorder()
        tailnet.opened(lost, rights: [])
        #expect(refusedVoice(await send(tailnet, lost, "subscribe", ["sub": .string("s"), "collection": .string("shows")])))

        // The socket: a session lists nothing, dismisses nothing, reads nothing by id; the terminal lists.
        let byProcess = await world.socket("show.list", ["show": .string(second.id)], from: ErrandWorld.process)
        #expect(byProcess?.ok != true && !ShowWorld.text(byProcess?.result).contains("SECOND"))
        #expect(await world.socket("show.dismiss", ["show": .string(second.id)], from: ErrandWorld.process)?.error?.code == "voice")
        #expect(await world.socket("show.list", [:], from: CardWorld.user)?.result?["shows"]?.array?.count == 1)
        #expect(world.held.count == 1)
        // A session infers no dismissal from capacity: its two admissions still count, one dismissed or not.
        #expect(await (try world.file(world.request(session), by: session))?.error?.code == "busy")
        withExtendedLifetime(live) {}
    }

    /// A page whose token drafts but doesn't read (the review's finding 4): its `show.dismiss` is refused for its voice,
    /// whether the id is held or not, and the reply carries no sequence and no `dismissed`; the show stays.
    @Test func aDraftOnlyPageLearnsNothingFromADismissal() async throws {
        let world = try await ShowWorld.make(scratch)
        defer { world.stop() }
        let session = try await world.session()
        _ = try await world.file(world.request(session), by: session)
        let item = try #require(world.held.first)
        for id in [item.id, "local:show:none"] {
            let reply = await world.dismiss(id, rights: .draft)
            #expect(reply?.error?.code == "voice" && reply?.result == nil, "\(id): \(String(describing: reply))")
        }
        #expect(world.held.map(\.id) == [item.id])
        #expect(!Principal.page(.draft, terminals: false).kinds.contains("show.dismiss"), "a draft-only page isn't told it may dismiss")
        #expect(Principal.page([.read, .draft], terminals: false).kinds.contains("show.dismiss"))
        // A reading page is told it may list shows (the tray draws only then): the real hello's kinds, not a vector's.
        #expect(Principal.page(.read, terminals: false).kinds.contains("show.list") && Principal.page([.read, .draft], terminals: false).kinds.contains("show.list"))
        #expect(WebAccess.kinds(for: [.read, .draft]).contains("show.list"))
    }
}
