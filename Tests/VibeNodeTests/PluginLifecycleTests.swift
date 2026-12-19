import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// A plugin's requests and its life, on any platform (PR #20's, ported to v2): a live session's request read however many
/// pairs of sessions that ended lie before it, an ended plugin turned on again keeping why it ended until the vault kept
/// it on, and `vs-ask`'s one request to the node's server. Bounds of the reader: PluginReaderTests.
struct PluginLifecycleTests {
    private let scratch = Scratch()

    /// A request filed in `folder` as `<id>.json` for `session`, its stamp beside it as `<id>.seal`: sealed by `book`'s
    /// host, or `forged` (a seal of zeros over its own digest). `bytes`: other bytes than a shell request's.
    static func file(_ id: String, session: String, in folder: URL, book: LeadVault.Book, vaults: URL, forged: Bool = false,
                     bytes given: Data? = nil) throws {
        let bytes = try given ?? ShellRequest(id: id, session: session, cwd: folder.path, command: "echo hi", label: "probe", createdAt: Date()).encoded()
        let digest = WalletStamp.digest(bytes)
        let seal = forged ? String(repeating: "0", count: 64)
            : try book.vault(folder: vaults, as: { .session(session) }, userOpened: true).sealWallet(session: session, digest: digest)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(WalletStamp(session: session, digest: digest, seal: seal)).write(to: folder.appendingPathComponent("\(id).seal"))
        try bytes.write(to: folder.appendingPathComponent("\(id).json"))
    }

    /// The `index`th id of a run that sorts before every random one.
    static func early(_ index: Int) -> String { String(format: "00000000-0000-4000-8000-%012x", index) }
    /// An id that sorts after every other.
    static let last = "ffffffff-ffff-4fff-8fff-ffffffffffff"

    /// More than a look's `readAtMost` pairs of a session that ended, each the host's, sorting before a live session's
    /// request: that request is read at the first look (they were counted against the cap, and never removed, so it
    /// never was).
    @Test func endedSessionsPairsNeverStarveALiveSessionsRequest() throws {
        let book = LeadVault.Book()
        let vaults = scratch.url("vaults")
        let folder = scratch.url("probe-requests")
        let ended = UUID().uuidString.lowercased(), live = UUID().uuidString.lowercased()
        for index in 0..<(PluginDesk.readAtMost + 6) { try Self.file(Self.early(index), session: ended, in: folder, book: book, vaults: vaults) }
        try Self.file(Self.last, session: live, in: folder, book: book, vaults: vaults)
        let found = PluginDesk.read(folder: folder, decode: { try ShellRequest.parse($0) }, trusted: [:], vault: book.vault(folder: vaults, as: { .app }),
                                    opened: [live], now: Date(), plugin: "probe", note: { _ in })
        #expect(found.requests.map(\.ask.id) == [Self.last], "\(found.requests.count) read")
    }

    private struct NoHost: HostDialer {
        func connect(queue: DispatchQueue, patience: TimeInterval) throws -> HostConnection { throw HostLink.Failure("no host here") }
    }

    /// An external plugin whose program ended, turned on again while the vault refuses the write: still ended, still
    /// saying why (it was forgotten before the vault was asked).
    @Test func anEndedPluginTheVaultDidntTurnOnKeepsWhyItEnded() async throws {
        let manifest = try PluginManifest.read(Data(#"{"protocol":1,"id":"demo","version":"1.0","title":"Demo","summary":"A test's.","program":"bin/demo"}"#.utf8),
                                               builtIn: []).get()
        let record = PluginRecord(folder: scratch.url("demo").path, manifest: String(repeating: "a", count: 64), program: String(repeating: "b", count: 64), size: 128)
        let external = ExternalPlugin(manifest: manifest, record: record)
        external.ended = "its hello didn't fit"
        let queue = DispatchQueue(label: "plugin-lifecycle-test")
        let root = scratch.url("node")
        let runtime = PluginRuntime(registry: PluginRegistry([external]), cards: CardStore(), link: HostLink(dialer: NoHost(), root: root, queue: queue),
                                    queue: queue, root: root, clock: nil, bind: nil, note: { _ in })
        let outcome = Locked<Result<NodeWire.Value, LeadEngine.CardFailure>?>(nil)
        queue.async { runtime.set("demo", on: true) { outcome.value = $0 } }
        #expect(await eventually(timeout: 60) { outcome.value != nil })
        #expect((try? outcome.value?.get()) == nil, "the vault isn't there: refused")
        #expect(queue.sync { external.ended } == "its hello didn't fit", "why it ended is kept")
    }

    /// `vs-ask`'s request to the node's server at `path`: sent whole (a request past a socket's buffer, in as many writes
    /// as it takes), its reply read; a server that hangs up instead is a refusal, not the asker's end.
    @Test func askServerSendsTheWholeRequestAndReadsItsReply() async throws {
        let folder = try scratch.shortFolder("pask")
        let path = folder.appendingPathComponent("server.sock").path
        let server = Platform.Sockets.makeSocket(type: Platform.Sockets.stream)
        try #require(server >= 0)
        defer { Sys.close(server) }
        var address = try #require(Platform.Sockets.unixAddress(path))
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(server, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        try #require(bound == 0 && listen(server, 4) == 0)
        let received = Locked<Int>(0)
        // The server: hello, the request read to its newline, its reply; then one that hangs up after its hello.
        Thread.detachNewThread {
            func say(_ client: Int32, _ line: String) {
                let bytes = Array((line + "\n").utf8)
                var sent = 0
                while sent < bytes.count {
                    let wrote = bytes[sent...].withUnsafeBytes { Platform.Sockets.send(client, $0.baseAddress, $0.count) }
                    guard wrote > 0 else { return }
                    sent += wrote
                }
            }
            let client = Platform.Sockets.accept(server)
            guard client >= 0 else { return }
            say(client, #"{"v":1,"kind":"hello"}"#)
            var buffer = Data(), chunk = [UInt8](repeating: 0, count: 64 * 1024)
            while !buffer.contains(UInt8(ascii: "\n")) {
                let count = recv(client, &chunk, chunk.count, 0)
                guard count > 0 else { break }
                buffer.append(contentsOf: chunk[0..<count])
            }
            received.value = buffer.count
            let line = buffer.split(separator: UInt8(ascii: "\n")).first.map { Data($0) } ?? Data()
            let id = ((try? JSONSerialization.jsonObject(with: line)) as? [String: Any])?["id"] as? String ?? ""
            say(client, #"{"v":1,"re":"\#(id)","ok":true,"result":{"filed":"yes"}}"#)
            Sys.close(client)
            let second = Platform.Sockets.accept(server)
            guard second >= 0 else { return }
            say(second, #"{"v":1,"kind":"hello"}"#)
            Sys.close(second)
        }
        let big = String(repeating: "x", count: 512 * 1024)
        let answered = await offPool { PluginAsk.askServer(kind: "plugin.file", ["plugin": "demo", "words": [big]], path: path) }
        #expect((try? answered.get())?["filed"] as? String == "yes", "\(answered)")
        #expect(received.value > big.count, "the request arrived whole: \(received.value) bytes")
        let refused = await offPool { PluginAsk.askServer(kind: "plugin.file", ["plugin": "demo", "words": [big]], path: path) }
        guard case .failure = refused else { Issue.record("a server that hung up answered: \(refused)"); return }
    }
}
