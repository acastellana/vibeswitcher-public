import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// A node's socket, faked: it greets with a hello (the build, the starts and the epoch it is told), answers `status`,
/// `approval.pending`, `approval.give` and `window.pair`, and records what it was asked. One request per connection, as the
/// window's own client makes them.
final class FakeNode: @unchecked Sendable {
    struct State {
        var commit = "build-a"
        var serverStarted = "2026-12-08T09:00:00.000Z"
        var epoch = "epoch-1"
        var webOn = true
        var port = 47830
        var cards = 0
        var pending: [ApprovalDescription] = []
        var refusal: String?
    }

    let path: String
    private let lock = NSLock()
    private var state = State()
    private var listener: Int32 = -1
    private(set) var asked: [NodeWire.Request] = []

    init(root: URL) throws {
        try VibePaths.ensurePrivate(root.appendingPathComponent("v2"))
        path = root.appendingPathComponent("v2/server.sock").path
    }

    func update(_ change: (inout State) -> Void) { lock.withLock { change(&state) } }
    var requests: [NodeWire.Request] { lock.withLock { asked } }

    func start() throws {
        let fd = try UnixSocket.listen(path: path)
        lock.withLock { listener = fd }
        Thread.detachNewThread { [self] in
            while lock.withLock({ listener == fd }) {
                // The listener is nonblocking: wait for a client on the descriptor itself (a closed listener ends the wait).
                var watched = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                guard poll(&watched, 1, 100) > 0, watched.revents & Int16(POLLIN) != 0 else { continue }
                let client = Sys.accept(fd, nil, nil)
                guard client >= 0 else { continue }
                serve(Int32(client))
            }
        }
    }

    /// The server goes away: its socket closed and its file removed, as a stopped node's is.
    func stop() {
        let fd = lock.withLock { () -> Int32 in defer { listener = -1 }; return listener }
        guard fd >= 0 else { return }
        // The accept loop sees `listener` change within its poll's 100 ms and leaves; the descriptor closes only after, here.
        unlink(path)
        Sys.close(fd)
    }

    private func write(_ client: Int32, _ data: Data) {
        data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = Sys.write(client, bytes.baseAddress! + sent, bytes.count - sent)
                if count <= 0 { return }
                sent += count
            }
        }
    }

    private func serve(_ client: Int32) {
        defer { Sys.close(client) }
        let current = lock.withLock { state }
        let hello = NodeWire.Hello(node: "local", epoch: current.epoch, server: .init(commit: current.commit, startedAt: current.serverStarted, pid: 7),
                                   host: .init(startedAt: "2026-12-08T08:59:00.000Z", notes: nil), kinds: ["status"], peer: .init(voice: "other", why: "a test"), rule: "approval")
        write(client, NodeWire.line(hello))
        var lines = NodeWire.Lines()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            var watched = pollfd(fd: client, events: Int16(POLLIN), revents: 0)
            guard poll(&watched, 1, 5_000) > 0 else { return }
            let count = Sys.read(client, &chunk, chunk.count)
            if count < 0, errno == EAGAIN || errno == EINTR { continue }
            guard count > 0 else { return }
            guard let first = lines.append(Data(chunk[0..<count])).first, let request = NodeWire.decode(NodeWire.Request.self, first) else { continue }
            lock.withLock { asked.append(request) }
            write(client, NodeWire.line(reply(to: request, current)))
            return
        }
    }

    private func reply(to request: NodeWire.Request, _ current: State) -> NodeWire.Reply {
        if let refusal = current.refusal, request.kind != "status" { return .init(re: request.id, error: .init(.refused, refusal)) }
        switch request.kind {
        case "status":
            let web: NodeWire.Value = .object(["state": .string(current.webOn ? "on" : "off"), "port": current.webOn ? .int(current.port) : .null])
            return .init(re: request.id, result: .object(["web": web, "cards": .object(["questions": .int(current.cards), "approvals": .int(0)])]))
        case "approval.pending":
            let items = current.pending.compactMap { try? JSONDecoder().decode(NodeWire.Value.self, from: ApprovalSignature.canonical($0)) }
            return .init(re: request.id, result: .object(["approvals": .array(items)]))
        case "window.pair":
            return .init(re: request.id, result: .object(["id": .string("k1"), "port": .int(current.port), "store": .string(request.args?["store"]?.string ?? "")]))
        default:
            return .init(re: request.id, result: .object([:]))
        }
    }
}

/// The Mac window's states and what it may load (docs/superpowers/specs/2026-12-08-v2-mac-window.md): the node found from its own
/// answers over its socket, the three states (not running, restarted, switched build) shown and recovered from without the
/// app quitting, and the one origin the web view loads. Runs on both systems (the window's logic is portable; its AppKit
/// shell is the app's).
struct WindowTests {
    private let scratch = Scratch()
    private let expected = 47830

    private func page(_ port: Int = 47830) -> URL { URL(string: "http://127.0.0.1:\(port)/")! }

    // MARK: Finding the node and its three states

    @Test func theNodeIsFoundFromItsOwnAnswersAndShownAsThePage() throws {
        let root = try scratch.shortFolder("win")
        let node = try FakeNode(root: root)
        try node.start()
        defer { node.stop() }
        var model = WindowModel(paired: true, expectedPort: expected)
        let probe = WindowNodeClient.look(socket: node.path, rule: .unchecked)
        guard case .up(let facts) = probe else { Issue.record("\(probe)"); return }
        #expect(facts.commit == "build-a" && facts.port == 47830 && facts.webOn)
        guard case .page(let url, _) = model.screen(for: probe, now: 0) else { Issue.record("not the page"); return }
        #expect(url == page(), "the address is built from the node's answer")
        #expect(node.requests.map(\.kind) == ["status"], "only a read of status: nothing started, nothing changed")
    }

    @Test func notRunningThenRunningThenRestartedThenSwitchedAreShownAndRecoveredWithoutQuitting() throws {
        let root = try scratch.shortFolder("win")
        var model = WindowModel(paired: true, expectedPort: expected)
        let socket = WindowNodeClient.socketPath(root: root)

        // Not running: no socket at all.
        guard case .notRunning(let why) = model.screen(for: WindowNodeClient.look(socket: socket, rule: .unchecked), now: 0) else { Issue.record("not 'not running'"); return }
        #expect(!why.isEmpty)
        #expect(WindowModel.startCommand == "vibeswitcher start")

        // Running: the page.
        let node = try FakeNode(root: root)
        try node.start()
        guard case .page(_, let first) = model.screen(for: WindowNodeClient.look(socket: socket, rule: .unchecked), now: 1) else { Issue.record("not the page"); return }

        // Gone again, and back as the same server (a blip): the same page generation is kept only while it never went down.
        node.stop()
        guard case .notRunning = model.screen(for: WindowNodeClient.look(socket: socket, rule: .unchecked), now: 2) else { Issue.record("not 'not running' after it stopped"); return }

        // Restarted: another start and epoch.
        let again = try FakeNode(root: root)
        again.update { $0.serverStarted = "2026-12-08T10:00:00.000Z"; $0.epoch = "epoch-2" }
        try again.start()
        guard case .page(_, let second) = model.screen(for: WindowNodeClient.look(socket: socket, rule: .unchecked), now: 3) else { Issue.record("not the page after a restart"); return }
        #expect(second != first, "a restart loads the page again")

        // Switched build: the same running server answers with another commit.
        again.update { $0.commit = "build-b"; $0.epoch = "epoch-3" }
        guard case .page(_, let third) = model.screen(for: WindowNodeClient.look(socket: socket, rule: .unchecked), now: 4) else { Issue.record("not the page after a switch"); return }
        #expect(third != second, "a switched build loads the page again")
        // Unchanged: no reload.
        guard case .page(_, let same) = model.screen(for: WindowNodeClient.look(socket: socket, rule: .unchecked), now: 5) else { return }
        #expect(same == third)
        again.stop()
    }

    @Test func theWebBeingOffIsWaitingThenPairingAndAnotherNodesPortIsNoPage() throws {
        var model = WindowModel(paired: true, expectedPort: expected)
        let facts = WindowNodeFacts(commit: "c", serverStarted: "s", hostStarted: "h", epoch: "e", webOn: false, port: nil)
        #expect(model.screen(for: .up(facts), now: 0) == .opening)
        #expect(model.screen(for: .up(facts), now: WindowModel.openingPatience - 1) == .opening)
        guard case .pair = model.screen(for: .up(facts), now: WindowModel.openingPatience) else { Issue.record("no pairing offer after the patience"); return }
        // A process answering status with a port that isn't the user's node's one: no page.
        var other = facts
        other.webOn = true
        other.port = 51000
        var strict = WindowModel(paired: true, expectedPort: expected)
        #expect(strict.screen(for: .up(other), now: 0) == .opening, "the user's node serves its one port")
        #expect(WindowAddress.url(port: 80) == nil && WindowAddress.url(port: 70000) == nil && WindowAddress.url(port: nil) == nil)
        #expect(WindowAddress.url(port: 51000)?.absoluteString == "http://127.0.0.1:51000/", "a scratch node takes any port")
    }

    @Test func anUnpairedWindowOffersPairingAndADeclineIsSaidAndOfferedAgain() {
        var model = WindowModel(paired: false, expectedPort: expected)
        let up = WindowProbe.up(.init(commit: "c", serverStarted: "s", hostStarted: "h", epoch: "e", webOn: true, port: 47830))
        #expect(model.screen(for: up, now: 0) == .pair(why: nil))
        model.pairing(started: true)
        #expect(model.screen(for: up, now: 1) == .pairing)
        model.pairingEnded(.failure(WindowFailure("declined at the Mac")))
        #expect(model.screen(for: up, now: 2) == .pair(why: "declined at the Mac"))
        model.pairing(started: true)
        model.pairingEnded(.success(()))
        guard case .page = model.screen(for: up, now: 3) else { Issue.record("not the page once paired"); return }
        model.keyEnded()
        guard case .pair(let why) = model.screen(for: up, now: 4) else { Issue.record("not the pairing offer after the key ended"); return }
        #expect(why?.contains("no longer keeps") == true)
    }

    @Test func theMenuBarCountComesFromTheNodesOpenCards() throws {
        let root = try scratch.shortFolder("win")
        let node = try FakeNode(root: root)
        node.update { $0.cards = 3 }
        try node.start()
        defer { node.stop() }
        guard case .up(let facts) = WindowNodeClient.look(socket: node.path, rule: .unchecked) else { Issue.record("no node"); return }
        #expect(facts.needs == 3)
    }

    // MARK: What the web view may load

    @Test func onlyTheNodesOwnOriginLoadsAndEveryOtherWebAddressGoesToTheBrowser() {
        let allowed = page()
        func decide(_ text: String?) -> WindowNavigation.Decision { WindowNavigation.decide(text.flatMap(URL.init(string:)), allowed: allowed) }
        #expect(decide("http://127.0.0.1:47830/") == .load)
        #expect(decide("http://127.0.0.1:47830/#/network") == .load)
        #expect(decide("http://127.0.0.1:47830/app.js?x=1") == .load)
        #expect(decide("about:blank") == .load)
        // Every other origin: the browser, never the window.
        for other in ["https://example.com/", "http://example.com:47830/", "http://127.0.0.1:47831/", "http://localhost:47830/", "http://[::1]:47830/",
                      "https://127.0.0.1:47830/", "http://127.0.0.1.evil.test:47830/", "https://mac-mini.tail1234.ts.net:47831/", "mailto:a@b.test"] {
            #expect(decide(other) == .openInBrowser, "\(other)")
        }
        // Not web addresses, and addresses with credentials: cancelled, and nothing opens them.
        for refused in ["file:///etc/passwd", "javascript:alert(1)", "data:text/html,<b>x</b>", "blob:http://127.0.0.1:47830/x", "ftp://example.com/", "about:srcdoc",
                        "http://user:pw@127.0.0.1:47830/", "vibeswitcher://x", "tel:123"] {
            #expect(decide(refused) == .cancel, "\(refused)")
        }
        #expect(decide(nil) == .cancel && WindowNavigation.decide(URL(string: "/relative"), allowed: allowed) == .cancel)
        // With no page allowed (the node isn't running) nothing loads but the blank page; web addresses still go to the browser.
        #expect(WindowNavigation.decide(URL(string: "http://127.0.0.1:47830/"), allowed: nil) == .openInBrowser)
        #expect(WindowNavigation.decideNewWindow(URL(string: "https://example.com/"), allowed: allowed) == .openInBrowser)
    }

    // MARK: Signatures

    @Test func aSecurityFrameworkSignatureBecomesTheRawFormTheNodeChecks() throws {
        let key = P256.Signing.PrivateKey()
        for round in 0..<20 {
            let message = Data("message \(round)".utf8)
            let signature = try key.signature(for: message)
            let raw = try #require(WindowSignature.raw(fromDER: signature.derRepresentation))
            #expect(raw == signature.rawRepresentation, "round \(round)")
            #expect(key.publicKey.isValidSignature(try P256.Signing.ECDSASignature(rawRepresentation: raw), for: message))
        }
        #expect(WindowSignature.raw(fromDER: Data()) == nil && WindowSignature.raw(fromDER: Data([0x30, 0x00])) == nil)
        #expect(WindowSignature.raw(fromDER: Data(repeating: 0x30, count: 80)) == nil)
    }
}
