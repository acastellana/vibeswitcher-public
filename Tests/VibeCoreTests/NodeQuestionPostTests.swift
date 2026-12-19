import Foundation
import Testing
@testable import VibeCore

/// The lead's tool server's post of a question to the node's server (`NodeQuestionPost`, the engine plan's EN-D10):
/// nothing without a server socket (the Mac app's leads), and on both systems one line carrying the question and the
/// host's `.lead` seal over the post's digest.
struct NodeQuestionPostTests {
    private let scratch = Scratch()

    /// A vault that counts what it's asked and seals with a fixed word.
    private final class Counting: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [LeadVault.Request] = []
        var requests: [LeadVault.Request] { lock.withLock { asked } }
        func vault(_ folder: URL) -> LeadVault {
            LeadVault(folder: folder) { [self] request in
                lock.withLock { asked.append(request) }
                return .seal("sealed")
            }
        }
    }

    /// A listener at `path` that records each line it reads and answers each request `ok`, until it's stopped. Its
    /// thread closes the socket as it ends, never `stop`: closed under a thread still about to poll it (one started
    /// late on a loaded machine), its number went to the next test's listener, whose post the old thread then took,
    /// answered and recorded in the wrong test (linux CI 43840361847: the post answered, `listener.lines` `[]`).
    private final class Listener: @unchecked Sendable {
        let fd: Int32
        private let lock = NSLock()
        private var got: [String] = []
        private var stopped = false
        var lines: [String] { lock.withLock { got } }

        init(path: String) throws {
            fd = try UnixSocket.listen(path: path)
            let thread = Thread { [self] in serve() }
            thread.start()
        }

        private func serve() {
            defer { Sys.close(fd) }
            while !lock.withLock({ stopped }) {
                // Looks every 50 ms whether it's been stopped (a shut-down listening socket may not wake a poll).
                var watched = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let woke = poll(&watched, 1, 50)
                if woke == 0 || (woke < 0 && errno == EINTR) { continue }
                guard woke > 0, watched.revents & Int16(POLLIN) != 0 else { return }
                let client = accept(fd, nil, nil)
                guard client >= 0 else { if errno == EAGAIN || errno == EINTR { continue } else { return } }
                _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
                _ = "{\"kind\":\"hello\",\"v\":1}\n".withCString { Sys.write(client, $0, strlen($0)) }
                var buffer = [UInt8](repeating: 0, count: 65_536)
                var pending = Data()
                while true {
                    let count = Sys.read(client, &buffer, buffer.count)
                    guard count > 0 else { break }
                    pending.append(contentsOf: buffer[0..<count])
                    while let newline = pending.firstIndex(of: 0x0A) {
                        let line = String(decoding: pending[pending.startIndex..<newline], as: UTF8.self)
                        pending.removeSubrange(pending.startIndex...newline)
                        lock.withLock { got.append(line) }
                        let id = ((try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any])?["id"] as? String ?? ""
                        _ = "{\"v\":1,\"re\":\"\(id)\",\"ok\":true,\"result\":{}}\n".withCString { Sys.write(client, $0, strlen($0)) }
                    }
                }
                Sys.close(client)
            }
        }

        /// Ends its thread, which closes the socket.
        func stop() {
            lock.withLock { stopped = true }
            shutdown(fd, Int32(SHUT_RDWR))
        }
    }

    private var question: LeadQuestion { LeadQuestion(text: "Blue or red?", options: ["Blue", "Red"]) }

    /// A folder short enough for a socket's path (it goes with the test's `Scratch`).
    private func shortFolder() throws -> URL {
        var folder = scratch.url("nqp")
        if folder.path.utf8.count + 8 >= 100 {
            folder = scratch.adopt(URL(fileURLWithPath: "\(Platform.Files.sharedTemporaryRoot)/vs-nqp-\(UUID().uuidString.prefix(8))"))
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test func withNoServerSocketNothingIsSentAndNothingWaits() {
        let counting = Counting()
        let socket = scratch.url("none").appendingPathComponent("server.sock").path
        #expect(!NodeQuestionPost.post(question, op: .post, root: "/r", vault: counting.vault(scratch.url("vault")), socket: socket, enabled: true))
        // Nothing waited on: not even the host was asked for a seal (which the tool's caller would wait on).
        #expect(counting.requests.isEmpty)
    }

    @Test func aPostCarriesTheQuestionAndTheLeadsSeal() throws {
        let folder = try shortFolder()
        let socket = folder.appendingPathComponent("s.sock").path
        let listener = try Listener(path: socket)
        defer { listener.stop() }
        let counting = Counting()
        let question = question
        #expect(NodeQuestionPost.post(question, op: .withdraw, root: "/r/proj", vault: counting.vault(folder), socket: socket, limit: 5))
        let line = try #require(listener.lines.first)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        #expect(object["kind"] as? String == "question.withdraw")
        let args = try #require(object["args"] as? [String: Any])
        #expect(args["root"] as? String == "/r/proj")
        let text = try #require(args["question"] as? String)
        #expect(try JSONDecoder().decode(LeadQuestion.self, from: Data(text.utf8)) == question)
        let seal = try #require(args["seal"] as? [String: Any])
        #expect(seal["seal"] as? String == "sealed" && seal["name"] as? String == "lead of proj")
        // What the vault sealed: a `.lead` line for no agent whose text is the post's digest.
        guard case .seal(let message)? = counting.requests.first else { Issue.record("no seal asked: \(counting.requests)"); return }
        #expect(message.from == .lead("lead of proj") && message.agentPid == 0 && message.id == seal["id"] as? String)
        #expect(message.text == "question post " + NodeQuestionPost.digest(op: .withdraw, root: "/r/proj", question: Data(text.utf8)))
        #expect(String(message.at) == seal["at"] as? String)
    }

    /// The lead's answer to the user (`NodeReplyPost`, 2026-12-05) goes as a question does: one `reply.post` line with the
    /// reply's JSON and the host's `.lead` seal over a digest with its own kind in it, so the same bytes sealed as a
    /// question's post are never a reply's; with no server socket nothing is sent and no seal asked.
    @Test func aReplyPostCarriesTheReplyAndTheLeadsSealOverItsOwnKind() throws {
        let counting = Counting()
        let none = scratch.url("none-reply").appendingPathComponent("server.sock").path
        #expect(!NodeReplyPost.post(.init(text: "The plan: the bench first."), root: "/r", vault: counting.vault(scratch.url("vault-r")), socket: none))
        #expect(counting.requests.isEmpty)

        let folder = try shortFolder()
        let socket = folder.appendingPathComponent("r.sock").path
        let listener = try Listener(path: socket)
        defer { listener.stop() }
        let reply = NodeReplyPost.Reply(id: "reply-1", text: "The plan: the bench first,\nthen three tracks.")
        #expect(NodeReplyPost.post(reply, root: "/r/proj", vault: counting.vault(folder), socket: socket, limit: 5))
        let line = try #require(listener.lines.first)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        #expect(object["kind"] as? String == "reply.post")
        let args = try #require(object["args"] as? [String: Any])
        #expect(args["root"] as? String == "/r/proj" && args["question"] == nil)
        let text = try #require(args["reply"] as? String)
        #expect(try JSONDecoder().decode(NodeReplyPost.Reply.self, from: Data(text.utf8)) == reply)
        let seal = try #require(args["seal"] as? [String: Any])
        #expect(seal["seal"] as? String == "sealed" && seal["name"] as? String == "lead of proj")
        guard case .seal(let message)? = counting.requests.first else { Issue.record("no seal asked: \(counting.requests)"); return }
        #expect(message.from == .lead("lead of proj") && message.agentPid == 0)
        let digest = NodeReplyPost.digest(root: "/r/proj", reply: Data(text.utf8))
        #expect(message.text == "question post " + digest)
        #expect(digest != NodeQuestionPost.digest(op: .post, root: "/r/proj", question: Data(text.utf8)), "another kind, another digest")
    }

    /// The engine sweep's review: a revision's post carries what `revise_question` was given (the text, the options,
    /// nil when unchanged, and the note), never the board's question, which any session can write; posting one as a
    /// question sends nothing.
    @Test func aRevisionCarriesWhatTheLeadGaveAlone() throws {
        let folder = try shortFolder()
        let socket = folder.appendingPathComponent("s.sock").path
        let listener = try Listener(path: socket)
        defer { listener.stop() }
        let counting = Counting()
        #expect(!NodeQuestionPost.post(question, op: .revise, root: "/r/proj", vault: counting.vault(folder), socket: socket, limit: 5))
        #expect(counting.requests.isEmpty)
        #expect(NodeQuestionPost.revise("q1", text: "Blue, red or green?", options: nil, note: "green too", root: "/r/proj",
                                        vault: counting.vault(folder), socket: socket, limit: 5))
        let line = try #require(listener.lines.first)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        #expect(object["kind"] as? String == "question.revise")
        let text = try #require((object["args"] as? [String: Any])?["question"] as? String)
        #expect(try JSONDecoder().decode(NodeQuestionPost.Revision.self, from: Data(text.utf8))
                == NodeQuestionPost.Revision(id: "q1", text: "Blue, red or green?", options: nil, note: "green too"))
        guard case .seal(let message)? = counting.requests.first else { Issue.record("no seal asked: \(counting.requests)"); return }
        #expect(message.text == "question post " + NodeQuestionPost.digest(op: .revise, root: "/r/proj", question: Data(text.utf8)))
    }

    @Test func switchedOffItPostsNothing() throws {
        let folder = try shortFolder()
        let socket = folder.appendingPathComponent("s.sock").path
        let listener = try Listener(path: socket)
        defer { listener.stop() }
        let counting = Counting()
        #expect(!NodeQuestionPost.post(question, op: .post, root: "/r", vault: counting.vault(folder), socket: socket, enabled: false))
        #expect(counting.requests.isEmpty)
        #expect(listener.lines.isEmpty)
    }

    /// The tool server posts on both systems since 2026-12-05 (the Mac's gate dropped: a node's lead on the Mac asked
    /// three questions and the page said "Needs you 0"). It posts where its session's root (`VibePaths.root`) has the
    /// server's socket: a node's lead has the node's root (on the Mac `~/.vibeswitcher/v2/node`, given as
    /// VIBESWITCHER_HOME by the node's host), where the node's server listens, and its question arrives. The Mac app's
    /// leads, untouched: their root is the account's `~/.vibeswitcher` (no VIBESWITCHER_HOME), where no server listens,
    /// so their post sends nothing and asks the vault for no seal, with the node's server listening beside it.
    @Test func aNodesLeadPostsWhereItsServerListensAndAnAppsLeadPostsNothing() throws {
        let home = scratch.adopt(URL(fileURLWithPath: "\(Platform.Files.sharedTemporaryRoot)/vs-nqh-\(UUID().uuidString.prefix(8))"))
        let nodeRoot = URL(fileURLWithPath: Platform.Service.nodeRoot(accountHome: home.path), isDirectory: true)
        // The node's server's socket: `<its root>/v2/server.sock` (`NodeServer`).
        try FileManager.default.createDirectory(at: nodeRoot.appendingPathComponent("v2"), withIntermediateDirectories: true)
        let serverSocket = nodeRoot.appendingPathComponent("v2/server.sock").path
        let listener = try Listener(path: serverSocket)
        defer { listener.stop() }
        let counting = Counting()
        let vault = counting.vault(home.appendingPathComponent("vault"))

        if !Platform.Service.nodeRootIsTheAccountRoot {
            // The Mac: the app's lead's root and the socket its post looks for.
            let appRoot = VibePaths.root(environment: ["HOME": home.path], fallbackHome: home.path)
            #expect(appRoot.standardizedFileURL.path == home.appendingPathComponent(".vibeswitcher").standardizedFileURL.path)
            #expect(NodeQuestionPost.socket(home: appRoot) != serverSocket)
            #expect(!FileManager.default.fileExists(atPath: NodeQuestionPost.socket(home: appRoot)))
            #expect(!NodeQuestionPost.post(question, op: .post, root: "/r", vault: vault, socket: NodeQuestionPost.socket(home: appRoot), limit: 5))
            #expect(counting.requests.isEmpty, "an app's lead asks no seal")
            #expect(listener.lines.isEmpty, "and sends the node's server nothing")
        }

        // The node's lead: its root the node's, its post arriving at the node's server.
        let leadRoot = VibePaths.root(environment: ["HOME": home.path, "VIBESWITCHER_HOME": nodeRoot.path], fallbackHome: home.path)
        #expect(NodeQuestionPost.socket(home: leadRoot) == serverSocket)
        #expect(NodeQuestionPost.post(question, op: .post, root: "/r", vault: vault, socket: NodeQuestionPost.socket(home: leadRoot), limit: 5))
        #expect(listener.lines.count == 1)
        #expect(counting.requests.count == 1)
    }
}

/// The seal the server asks the vault about (`Requests.sealRefusal`, S3), made and checked by the vault the node's host
/// keeps, as on both systems since the Mac's lead posts too (2026-12-05): the host seals a post as the lead's only for the
/// session bound to that project's lead role and under that project's name; it verifies the seal only over the post's
/// exact bytes; and the vault binds the lead role to the lead's session, never a worker's.
struct NodeQuestionPostSealTests: LeadTeamFixture {
    private let scratch = Scratch()
    let vault: LeadVault

    init() { vault = Self.newVault(in: scratch) }

    private func caller(_ session: String) -> LeadVault { book.vault(folder: vault.folder, as: { .session(session) }) }

    private func post(_ question: String, root: String, name: String? = nil) -> SteerMessage {
        var message = NodeQuestionPost.sealed(digest: NodeQuestionPost.digest(op: .post, root: root, question: Data(question.utf8)), root: root,
                                              id: UUID().uuidString.lowercased(), at: 1_000)
        if let name { message.from = .lead(name) }
        return message
    }

    @Test func onlyTheBoundLeadGetsTheSealAndItHoldsOnlyOverThePostsBytes() throws {
        let root = scratch.url("ethpq").path
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        let lead = UUID().uuidString.lowercased()
        let grant = try vault.startLead(root: root, branch: "main")
        try vault.bind(grant, root: root, session: lead)
        #expect(vault.current(.lead, root: root, task: nil)?.session?.lowercased() == lead, "the role bound to the lead's session")

        let question = "{\"text\":\"Which wallet signs the submissions?\"}"
        var message = post(question, root: root)
        message.seal = try caller(lead).seal(message)
        #expect(try vault.verify([message]) == [true])
        // The same seal over other bytes (another question, another project): not the host's.
        var other = post("{\"text\":\"Merge into main?\"}", root: root)
        other.seal = message.seal
        #expect(try vault.verify([other]) == [false])

        // A worker's session, or no session, gets no lead's seal; nor does the lead under another project's name.
        #expect(throws: (any Error).self) { try caller(UUID().uuidString.lowercased()).seal(post(question, root: root)) }
        #expect(throws: (any Error).self) { try book.vault(folder: vault.folder, as: { .unknown }).seal(post(question, root: root)) }
        #expect(throws: (any Error).self) { try caller(lead).seal(post(question, root: root, name: "lead of other")) }
    }
}
