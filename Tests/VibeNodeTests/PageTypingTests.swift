import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// Typing into the watched terminals from this machine's page, phase 1 (the v2 design's section of that name): one
/// switch in the node's memory (`PageTyping`), off at every start, set by a terminal alone, and each frame judged under
/// its lock as it is handed to the link. On the Mac and Linux alike: the real gate (`WebAccess`, `ActingPages` on a
/// vault in memory), the real screen (`WebRequestScreen.types`), the real relay in its watch mode wired as `NodeLive`
/// wires it, and a fake tty for the link's terminal half (`FakeTerminals`): nothing reaches a real session (AGENTS.md's
/// first hard rule). Each refusal is shown on the same rig after a frame typed, with one condition taken away.
@Suite(.timeLimit(.minutes(5)))
struct PageTypingTests {
    private let scratch = Scratch()

    // MARK: The rig

    /// The link's terminal half for one session: a watch is replayed at once, and what is typed is kept (the fake tty).
    final class FakeTerminals: TerminalLink, @unchecked Sendable {
        let queue = DispatchQueue(label: "page-typing-link")
        let changes = Changes<HostSession>()
        let session = HostSession(id: UUID(), tty: "ttyfake9", childPID: 1, cwd: "/nonexistent/fake", command: "sleep 600", label: "Fake",
                                  agent: nil, title: "", startedAt: Date(), cols: 80, rows: 24, exit: nil)
        var sessions: [HostSession] { [session] }
        /// What reached the fake tty, frame by frame.
        let typed = Locked<[Data]>([])
        /// Frames handed to the link after the test's off (or lowering) returned (`offReturned`): always none.
        let afterOff = Locked<Int>(0)
        let offReturned = Locked<Bool>(false)
        private let sink = Locked<HostLink.TerminalSink?>(nil)
        /// The watch stands (as `HostLink`'s terminal phase): down from a resync until its replay is over; a typed frame
        /// meanwhile is refused, as the link refuses it.
        let live = Locked<Bool>(false)

        func attach(_ id: UUID, cols: Int, rows: Int, watch: Bool, sink: HostLink.TerminalSink) {
            self.sink.value = sink
            resync(id)
        }
        func resync(_ id: UUID) {
            guard let sink = sink.value else { return }
            live.value = false
            queue.async {
                sink.restart()
                sink.output(Data("the session's screen\r\n".utf8))
                self.live.value = true
                sink.attached()
            }
        }
        func detach(_ id: UUID) {}
        /// What the link asks before a page's keys go (`HostLink.beforePageTyping`: the engine's Run-card shell tidier).
        let before = Locked<((UUID, @escaping () -> Void) -> Void)?>(nil)
        func beforeTyping(_ id: UUID, then: @escaping () -> Void) {
            guard let hook = before.value else { return then() }
            hook(id, then)
        }
        func input(_ id: UUID, bytes: Data) { Issue.record("a watched terminal's full input was used") }
        func resize(_ id: UUID, cols: Int, rows: Int) { Issue.record("a watched terminal was resized") }
        func typeWatched(_ id: UUID, bytes: Data, done: @escaping (Bool) -> Void) {
            if offReturned.value { afterOff.mutate { $0 += 1 } }
            guard live.value else { return done(false) }
            typed.mutate { $0.append(bytes) }
            done(true)
        }

        var text: String { String(decoding: typed.value.reduce(Data(), +), as: UTF8.self) }
    }

    /// A page's WebSocket as the hub sees it: its text messages and binary frames kept.
    final class FakeSocket: TerminalTransport, @unchecked Sendable {
        let texts = Locked<[Data]>([])
        let frames = Locked<[Data]>([])
        func send(_ message: Data) { texts.mutate { $0.append(message) } }
        func send(binary: Data) -> Bool { frames.mutate { $0.append(binary) }; return true }
        var writable: Bool { true }
        var onWritable: (() -> Void)?
        func close(code: String, reason: String) {}

        /// What the page was last told of its typing (type 6): off (0) until it was told otherwise, as the page starts.
        var told: UInt8 { frames.value.last { $0.first == TerminalRelay.Kind.typing.rawValue }.map { $0[5] } ?? 0 }
        /// Whether it was told anything of its typing.
        var toldAny: Bool { frames.value.contains { $0.first == TerminalRelay.Kind.typing.rawValue } }
    }

    /// What the screen hands on: binary frames to the relay, on its queue (the hub's part).
    final class ToRelay: WebSocketHandler, @unchecked Sendable {
        let relay: TerminalRelay
        init(_ relay: TerminalRelay) { self.relay = relay }
        func opened(_ transport: LiveTransport, rights: LiveRights) {}
        func text(_ message: Data, on transport: LiveTransport) {}
        func binary(_ message: Data, on transport: LiveTransport) { relay.queue.async { self.relay.binary(message, on: transport) } }
        func closed(_ transport: LiveTransport) { relay.queue.async { self.relay.closed(transport) } }
    }

    final class Rig: @unchecked Sendable {
        let vault = MemoryVaultV2()
        let root: URL
        let access: WebAccess
        let acting: ActingPages
        let link = FakeTerminals()
        let relay: TerminalRelay
        let screen: WebRequestScreen
        let typing = PageTyping()
        let admissions = Locked<[ObjectIdentifier: WebAdmission]>([:])
        /// Asked inside each frame's check, after its judgment and before its hand-off, under the switch's lock (a test's
        /// gate); nil, nothing.
        let gate = Locked<(@Sendable () -> Void)?>(nil)
        /// Asked as a published change to the acting pages reaches its barrier (`NodeLive`'s `acting.published`).
        let atBarrier = Locked<(@Sendable () -> Void)?>(nil)
        static let origin = "127.0.0.1:47830"

        /// The loopback page's rig as `NodeLive` wires it; `loopback` false: the tailnet's screen.
        init(_ scratch: Scratch, loopback: Bool = true) throws {
            root = scratch.url("typing-root-\(UUID().uuidString.prefix(8))")
            access = pageGate(vault, root: root)
            acting = try #require(access.acting)
            relay = TerminalRelay(terminals: link, mode: .watch)
            let admissions = admissions
            screen = WebRequestScreen(ToRelay(relay), terminals: true, admissionOf: { admissions.value[ObjectIdentifier($0)] })
            screen.acting = acting
            screen.loopback = loopback
            let access = access, gate = gate
            screen.admitted = { access.holds($0) }
            relay.watching = { [weak screen] in screen?.watching($0) ?? false }
            relay.typing = TerminalRelay.Typing(page: typing, allows: { [weak screen] transport in
                let verdict = screen?.types(transport) ?? false
                gate.value?()
                return verdict
            })
            let typing = typing, atBarrier = atBarrier
            acting.published = {
                atBarrier.value?()
                typing.barrier()
            }
            typing.onChange = { [weak relay] _ in relay?.queue.async { relay?.typingChanged() } }
            _ = try acting.set(level: "trust")
        }

        /// A page paired and confirmed in the terminal, on `origin`, its connection open on the screen.
        func page(origin: String = Rig.origin) throws -> (socket: FakeSocket, token: String, secret: String) {
            let (pairing, code) = try pagePairs(access)
            let secret = try pageConfirmed(access, code)
            var admission = try #require(access.admit(["token": .string(pairing.token), "act": .string(secret), WebAccess.originArg: .string(origin)]))
            admission.origin = origin
            #expect(admission.rights.isSuperset(of: [.watch, .act]), "\(admission.rights)")
            let socket = FakeSocket()
            admissions.mutate { $0[ObjectIdentifier(socket)] = admission }
            screen.opened(socket, rights: admission.rights)
            return (socket, pairing.token, secret)
        }

        /// `socket`'s page watching the session: its stream (the relay's first is 1), live once the replay is over.
        func watch(_ socket: FakeSocket) throws -> UInt32 {
            let rights: LiveRights = [.read, .draft, .watch, .act]
            relay.queue.sync {
                relay.open(NodeWire.Request(id: UUID().uuidString, kind: "term.open",
                                            args: ["session": .string(NodeIds.session(host: link.session.id)), "cols": .int(80), "rows": .int(24)]),
                           on: socket, rights: rights)
            }
            settle()
            let reply = try #require(socket.texts.value.last.flatMap { NodeWire.decode(NodeWire.Reply.self, $0) })
            return try #require(reply.result?["stream"]?.int.flatMap(UInt32.init(exactly:)), "\(reply)")
        }

        /// Keys typed on the page: one input frame, as the screen gets it.
        func type(_ text: String, on stream: UInt32, _ socket: FakeSocket) {
            screen.binary(TerminalRelay.frame(.bytes, stream: stream, Array(text.utf8)[...]), on: socket)
        }

        /// What is queued on the relay's queue done (each step queues at most one more: a replay, a host's answer).
        func settle() { for _ in 0..<32 { relay.queue.sync {} } }
    }

    /// No host: a `Requests` that never connects, for the terminal's two kinds (`webTyping`).
    struct NoHost: HostDialer {
        func connect(queue: DispatchQueue, patience: TimeInterval) throws -> HostConnection { throw CocoaError(.featureUnsupported) }
    }

    private func requests(_ root: URL) -> Requests {
        let link = HostLink(dialer: NoHost(), root: root, queue: DispatchQueue(label: "page-typing-requests"), sweep: { _ in })
        return Requests(link: link, sessions: nil, rule: CardWorld.rule, root: root, hostSocket: root.appendingPathComponent("none").path,
                        commit: "test", hostPID: 1)
    }

    /// The terminal's `kind` answered by `requests` (what `vibeswitcher web --typing on|off` reaches once its voice passed).
    private func terminal(_ requests: Requests, _ kind: String, _ args: [String: NodeWire.Value]? = nil) -> NodeWire.Reply? {
        let reply = Locked<NodeWire.Reply?>(nil)
        requests.queue.sync {
            requests.webTyping(NodeWire.Request(id: UUID().uuidString, kind: kind, args: args, action: UUID().uuidString.lowercased())) { reply.value = $0 }
        }
        return reply.value
    }

    // MARK: Off at start

    /// A paired page at `trust` watching a session: with the switch never set, its keys reach nothing, and its page
    /// stays at off (where a page starts: nothing is said until it may type).
    @Test func offAtStart() throws {
        let rig = try Rig(scratch)
        #expect(!rig.typing.isOn)
        let (socket, _, _) = try rig.page()
        let stream = try rig.watch(socket)
        #expect(!socket.toldAny, "a page starts at off: nothing to say")
        rig.type("hello", on: stream, socket)
        rig.settle()
        #expect(rig.link.typed.value.isEmpty)
        #expect(socket.told == 0)
    }

    /// A new node instance (`NodeLive`, each node start) makes its switch off, whatever an earlier one was set to; its
    /// relay asks it and its `Requests` sets it.
    @Test func aNewNodeInstanceStartsOff() throws {
        let root = scratch.url("node-root")
        let first = requests(root)
        let live = NodeLive(requests: first, sessions: nil, engine: nil, clock: NodeClock(queue: first.queue), port: 0, terminals: .watch)
        #expect(!live.typing.isOn && first.pageTyping === live.typing && live.hub.terminals?.typing != nil && live.acting.published != nil)
        #expect(terminal(first, "web.typing.on")?.ok == true)
        #expect(live.typing.isOn)
        let second = requests(root)
        let again = NodeLive(requests: second, sessions: nil, engine: nil, clock: NodeClock(queue: second.queue), port: 0, terminals: .watch)
        #expect(!again.typing.isOn, "a new instance starts off")
        #expect(live.typing.isOn, "the first is its own process's")
    }

    // MARK: Who turns it on

    /// A page never turns it on, whatever its rights or screen, the tailnet's (the phone's) included: both kinds are
    /// refused at the route, and through the loopback screen of an acting page nothing runs. Only the terminal's kinds
    /// on the socket set it; `off` reads no argument, so an `on` never rides it.
    @Test func aPageOrPhoneCannotTurnItOn() throws {
        let all: [LiveRights] = [[], [.read], [.read, .draft], [.read, .draft, .watch], [.read, .draft, .watch, .act]]
        for rights in all {
            for terminals in [true, false] {
                for kind in ["web.typing.on", "web.typing.off"] {
                    guard case .refused = Principal.page(rights, terminals: terminals).route(kind) else {
                        Issue.record("\(kind) routed for a page with \(rights)")
                        continue
                    }
                }
            }
        }
        #expect(!Principal.page([.read, .draft, .watch, .act], terminals: true).kinds.contains { $0.hasPrefix("web.typing") })

        let rig = try Rig(scratch)
        let (socket, _, _) = try rig.page()
        rig.screen.text(Data(#"{"v":1,"id":"x1","kind":"web.typing.on","action":"6f1d6c4e-6a2b-4b8e-9d55-0f3c1e2a9b10"}"#.utf8), on: socket)
        let reply = try #require(socket.texts.value.last.flatMap { NodeWire.decode(NodeWire.Reply.self, $0) })
        #expect(reply.error?.code == NodeWire.Code.voice.rawValue, "\(reply)")
        #expect(!rig.typing.isOn)

        // The terminal: on takes no argument (refused, nothing set); off with anything still only turns off.
        let requests = requests(scratch.url("terminal-root"))
        requests.pageTyping = rig.typing
        #expect(terminal(requests, "web.typing.on", ["on": .bool(true)])?.error?.code == NodeWire.Code.badArgs.rawValue)
        #expect(!rig.typing.isOn)
        #expect(terminal(requests, "web.typing.on")?.ok == true && rig.typing.isOn)
        #expect(terminal(requests, "web.typing.off", ["on": .bool(true), "value": .string("on")])?.ok == true)
        #expect(!rig.typing.isOn, "off never turns it on")
    }

    /// The one user's state change the vault doesn't record is `web.typing.on`: no other kind became unrecorded, and the
    /// Mac's dialog has its words.
    @Test func theSwitchIsTheOnlyUnrecordedUserChange() {
        let unrecorded = KindSpec.all.filter { $0.sender == .user && $0.changesState && $0.recorded == nil }.map(\.name)
        #expect(unrecorded == ["web.typing.on"])
        #expect(!Requests.recorded.contains("web.typing.on") && !Requests.recorded.contains("web.typing.off"))
        #expect(Requests.approvalArguments["web.typing.on"] == [])
        #expect(Requests.approvalArguments["web.typing.off"] == nil, "off asks no dialog")
        #expect(KindSpec.spec("web.typing.off")?.effect == .read)
    }

    // MARK: On, then off

    /// On by the terminal's kind: the page is told, and its keys reach the fake tty, in order.
    @Test func onByTheTerminalThenAFrameReachesTheFakeTTY() throws {
        let rig = try Rig(scratch)
        let requests = requests(scratch.url("terminal-root"))
        requests.pageTyping = rig.typing
        let (socket, _, _) = try rig.page()
        let stream = try rig.watch(socket)
        #expect(terminal(requests, "web.typing.on")?.ok == true)
        rig.settle()
        #expect(socket.told == 1)
        rig.type("hello ", on: stream, socket)
        rig.type("world", on: stream, socket)
        rig.settle()
        #expect(rig.link.text == "hello world")
    }

    /// Keys typed while the session's replay is asked again (another view opened it) wait for the watch to stand again
    /// and then go, in order: typing doesn't stop on the first view. A mouse report's bytes (not UTF-8) go as they are.
    @Test func keysDuringAReplayWaitAndAnyBytesGo() throws {
        let rig = try Rig(scratch)
        let (socket, _, _) = try rig.page()
        let stream = try rig.watch(socket)
        rig.typing.set(true)
        rig.type("a", on: stream, socket)
        rig.settle()
        let (second, _, _) = try rig.page()
        // The second view's open (the link's replay asked again) and a key of the first's, in one turn of the queue.
        rig.relay.queue.sync {
            rig.relay.open(NodeWire.Request(id: "o2", kind: "term.open",
                                            args: ["session": .string(NodeIds.session(host: rig.link.session.id)), "cols": .int(80), "rows": .int(24)]),
                           on: second, rights: [.read, .draft, .watch, .act])
            rig.relay.binary(TerminalRelay.frame(.bytes, stream: stream, Array("b".utf8)[...]), on: socket)
        }
        rig.settle()
        #expect(rig.link.text == "ab", "\(rig.link.text)")
        #expect(socket.told == 1)
        let mouse: [UInt8] = [0x1b, 0x5b, 0x4d, 0x20, 0xa1, 0xb3]
        rig.screen.binary(TerminalRelay.frame(.bytes, stream: stream, mouse[...]), on: socket)
        rig.settle()
        #expect(rig.link.typed.value.last.map(Array.init) == mouse && socket.told == 1)
    }

    /// Off answers before the gates a state change waits on: with the host link down (never welcomed here) it still
    /// turns the switch off, where on is told to wait.
    @Test func offIsAnsweredWithTheHostLinkDown() throws {
        let requests = requests(scratch.url("terminal-root"))
        let typing = PageTyping()
        requests.pageTyping = typing
        typing.set(true)
        func voiced(_ kind: String) -> NodeWire.Reply? {
            let reply = Locked<NodeWire.Reply?>(nil)
            requests.queue.sync {
                requests.voiced(NodeWire.Request(id: UUID().uuidString, kind: kind, args: nil, action: UUID().uuidString.lowercased()),
                                from: NodeLive.webPeer) { reply.value = $0 }
            }
            return reply.value
        }
        #expect(voiced("web.typing.off")?.ok == true)
        #expect(!typing.isOn)
        #expect(voiced("web.typing.on")?.error?.code == NodeWire.Code.notYet.rawValue)
        #expect(!typing.isOn)
    }

    /// The fake session made a Run card's shell whose command ended, and its tidier on the rig's queue (the engine's),
    /// its record's read and write as the test gives them, asked before each page's key (as `LeadEngine` wires it).
    private func runCardShell(_ rig: Rig, read: (@Sendable (URL) -> Set<UUID>)? = nil,
                              write: (@Sendable (@escaping @Sendable () throws -> Void) throws -> Void)? = nil) -> ShellTidyWatch {
        var shell = rig.link.session
        shell.command = ShellTidy.launchLine
        shell.programStatus = ProgramStatus(state: .done, app: ShellTidy.app, since: Date())
        let tidier = ShellTidyWatch(queue: rig.link.queue, link: HostLink(dialer: NoHost(), root: scratch.url("tidy-link"), queue: rig.link.queue, sweep: { _ in }),
                                    root: scratch.url("tidy-root"), clock: nil, note: { _ in })
        rig.link.queue.sync {
            tidier.sessions = { [shell] }
            if let read { tidier.read = read }
            if let write {
                let real = tidier.write
                tidier.write = { data, file in try write { try real(data, file) } }
            }
        }
        rig.link.before.value = { id, then in tidier.typedThen(id, then) }
        return tidier
    }

    /// Whether `work` finishes within a minute on a thread of its own (a queue or a request that isn't held).
    private func finishes(_ work: @escaping @Sendable () -> Void) async -> Bool {
        let done = DispatchSemaphore(value: 0)
        Thread { work(); done.signal() }.start()
        return await offPool { patiently(done, 60) == .success }
    }

    /// F1: the Run-card shell tidier's record, written slowly (held on the test's gate), holds neither the switch nor the
    /// shared queue: off returns and the queue serves; the keys that waited for the record are judged after the off,
    /// and none goes.
    @Test func aSlowShellRecordHoldsNeitherOffNorTheQueue() async throws {
        let rig = try Rig(scratch)
        let (socket, _, _) = try rig.page()
        let stream = try rig.watch(socket)
        let (other, _, _) = try rig.page()
        let second = try rig.watch(other)
        let writing = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let tidier = runCardShell(rig, write: { real in writing.signal(); release.wait(); try real() })
        rig.typing.set(true)
        rig.type("a", on: stream, socket)
        let held = await offPool { patiently(writing, 60) == .success }
        try #require(held, "the tidier never wrote")
        rig.type("b", on: second, other)
        let queue = rig.relay.queue
        #expect(await finishes { queue.sync {} }, "the shared queue waited on the write")
        #expect(await finishes { rig.typing.set(false) }, "off waited on the write")
        release.signal()
        tidier.written()
        rig.settle()
        #expect(rig.link.typed.value.isEmpty && rig.link.afterOff.value == 0, "\(rig.link.text)")
    }

    /// B2: a page's first key into a finished Run-card shell goes only once the record that the shell is the user's is
    /// written (a handover ends this server at once: a replacement must find it), and a second page's key waits with it.
    @Test func aPagesFirstKeyIntoAFinishedRunCardShellWaitsForItsRecord() async throws {
        let rig = try Rig(scratch)
        let (socket, _, _) = try rig.page()
        let stream = try rig.watch(socket)
        let (other, _, _) = try rig.page()
        let second = try rig.watch(other)
        let writing = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let tidier = runCardShell(rig, write: { real in writing.signal(); release.wait(); try real() })
        rig.typing.set(true)
        rig.type("a", on: stream, socket)
        let held = await offPool { patiently(writing, 60) == .success }
        try #require(held, "the tidier never wrote")
        rig.type("b", on: second, other)
        let queue = rig.relay.queue
        #expect(await finishes { queue.sync {} })
        #expect(rig.link.typed.value.isEmpty, "a key went before the shell's record was written: \(rig.link.text)")
        release.signal()
        tidier.written()
        rig.settle()
        #expect(rig.link.text == "ab", "\(rig.link.text)")
        let record = try JSONDecoder().decode([UUID].self, from: Data(contentsOf: tidier.file))
        #expect(record == [rig.link.session.id])
    }

    /// A keystroke into a finished Run-card shell (the link's `onTyped`) is recorded off the engine's queue; the server's
    /// stop path (`LeadEngine.recordsWritten`: before `stop` asks the host to shut down, before `build.switch` asks its
    /// handover, at an exit on the host's end) waits for that write, held on the test's gate: once it returns the record
    /// is on disk, and the next server's tidier finds the shell the user's. A hung disk holds it no longer than its bound.
    @Test func theStopPathWaitsForAKeystrokesShellRecord() async throws {
        let rig = try Rig(scratch)
        let writing = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let tidier = runCardShell(rig, write: { real in
            writing.signal()
            _ = patiently(release, 60)
            try real()
        })
        defer { release.signal() }
        let id = rig.link.session.id
        rig.link.queue.sync { tidier.typed(id) }
        try #require(await offPool { patiently(writing, 60) == .success }, "the tidier never wrote")
        #expect(await offPool { tidier.flush(within: 0.05) } == false, "the stop path said the record was written while the disk held it")
        // The disk takes the write: the stop path goes on only once the record is there.
        let stopped = Locked<(flushed: Bool, onDisk: Bool)?>(nil)
        let done = DispatchSemaphore(value: 0)
        Thread {
            release.signal()
            let flushed = tidier.flush(within: 60)
            stopped.value = (flushed, tidier.read(tidier.file).contains(id))
            done.signal()
        }.start()
        try #require(await offPool { patiently(done, 60) == .success })
        #expect(stopped.value?.flushed == true && stopped.value?.onDisk == true, "\(String(describing: stopped.value))")
        // The next server, over the same root: the shell is the user's, never the tidier's.
        let next = ShellTidyWatch(queue: rig.link.queue, link: HostLink(dialer: NoHost(), root: scratch.url("tidy-link-2"), queue: rig.link.queue, sweep: { _ in }),
                                  root: tidier.file.deletingLastPathComponent().deletingLastPathComponent(), clock: nil, note: { _ in })
        #expect(rig.link.queue.sync { () -> Bool in
            next.reload()
            return next.used.contains(id)
        })
    }

    /// B1: the record's first read (held on the test's gate) is made off the shared queue: a terminal's
    /// `web --typing off` on that queue is answered meanwhile, and the key that waited for the read goes nowhere.
    @Test func theFirstReadOfTheShellRecordHoldsNeitherTheQueueNorAnOff() async throws {
        let rig = try Rig(scratch)
        let (socket, _, _) = try rig.page()
        let stream = try rig.watch(socket)
        let reading = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let tidier = runCardShell(rig, read: { _ in reading.signal(); release.wait(); return [] })
        let link = HostLink(dialer: NoHost(), root: scratch.url("terminal-link"), queue: rig.link.queue, sweep: { _ in })
        let requests = Requests(link: link, sessions: nil, rule: CardWorld.rule, root: scratch.url("terminal-root"),
                                hostSocket: scratch.url("terminal-root").appendingPathComponent("none").path, commit: "test", hostPID: 1)
        requests.pageTyping = rig.typing
        rig.typing.set(true)
        rig.type("a", on: stream, socket)
        let held = await offPool { patiently(reading, 60) == .success }
        try #require(held, "the tidier never read")
        let answer = Locked<NodeWire.Reply?>(nil)
        #expect(await finishes { answer.value = self.terminal(requests, "web.typing.off") }, "the off request waited on the read")
        #expect(answer.value?.ok == true && !rig.typing.isOn)
        release.signal()
        tidier.written()
        rig.settle()
        #expect(rig.link.typed.value.isEmpty, "\(rig.link.text)")
    }

    /// Off: frames already queued in the node before it (the relay's queue held by the test's gate) are dropped, and the
    /// page is told.
    @Test func offDropsFramesQueuedBeforeIt() throws {
        let rig = try Rig(scratch)
        let (socket, _, _) = try rig.page()
        let stream = try rig.watch(socket)
        rig.typing.set(true)
        rig.type("one", on: stream, socket)
        rig.settle()
        #expect(rig.link.text == "one" && socket.told == 1)
        let held = DispatchSemaphore(value: 0), holding = DispatchSemaphore(value: 0)
        rig.relay.queue.async { holding.signal(); held.wait() }
        holding.wait()
        for word in ["two", "three", "four"] { rig.type(word, on: stream, socket) }
        rig.typing.set(false)
        rig.link.offReturned.value = true
        held.signal()
        rig.settle()
        #expect(rig.link.text == "one", "\(rig.link.text)")
        #expect(rig.link.afterOff.value == 0)
        #expect(socket.told == 0)
    }

    /// Off while a frame is being judged (the test's gate holds the check, under the switch's lock): off waits for that
    /// hand-off to finish, and once it returns not one frame more is handed to the link.
    @Test func offWaitsForAHandOffThenNoneFollows() async throws {
        let rig = try Rig(scratch)
        let (socket, _, _) = try rig.page()
        let stream = try rig.watch(socket)
        rig.typing.set(true)
        rig.settle()
        #expect(socket.told == 1)
        let inside = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let once = Locked<Bool>(false)
        rig.gate.value = {
            guard !once.value else { return }
            once.value = true
            inside.signal()
            release.wait()
        }
        rig.type("first", on: stream, socket)
        rig.type("second", on: stream, socket)
        let judged = await offPool { patiently(inside, 60) == .success }
        try #require(judged, "the first frame was never judged")
        // The relay's queue held again behind the second frame, so the host's answer to the first (queued as the gate
        // lets go) waits for the off: the second frame is judged after it, whichever way the off and the gate meet.
        let after = DispatchSemaphore(value: 0)
        rig.relay.queue.async { after.wait() }
        let off = Task.detached {
            rig.typing.set(false)
            rig.link.offReturned.value = true
        }
        release.signal()
        await off.value
        after.signal()
        rig.settle()
        #expect(rig.link.afterOff.value == 0)
        #expect(rig.link.text == "first", "the frame judged before the off went; none after: \(rig.link.text)")
        #expect(socket.told == 0)
    }

    // MARK: The live check, between two frames

    enum Lapse: CaseIterable, Sendable {
        case pairingDropped, tokenRevoked, tokenEvicted, levelLowered, actingOff, watchEnded, streamClosed
    }

    /// One frame types; then one thing the check asks lapses; the next frame is dropped (and the page told, while its
    /// stream stands). Nothing is kept from the connect.
    @Test(arguments: Lapse.allCases) func aLapseBetweenTwoFramesDropsTheNext(_ lapse: Lapse) throws {
        let rig = try Rig(scratch)
        let (socket, token, secret) = try rig.page()
        let stream = try rig.watch(socket)
        rig.typing.set(true)
        rig.type("a", on: stream, socket)
        rig.settle()
        try #require(rig.link.text == "a")
        #expect(socket.told == 1)
        switch lapse {
        case .pairingDropped:
            rig.acting.dropPairing(key: ActingPages.key(token: token, secret: secret))
        case .tokenRevoked:
            _ = rig.access.revoke()
        case .tokenEvicted:
            for _ in 0..<WebTokens.cap { _ = try rig.access.tokens.issue(now: Date()) }
            #expect(!rig.access.tokens.check(token, now: Date()))
        case .levelLowered:
            // Lowered at once, before the vault answers (a vault that refuses confirm without a passkey changes nothing).
            _ = try? rig.acting.set(level: "confirm")
            #expect(rig.acting.level == "confirm")
        case .actingOff:
            _ = try rig.acting.set(level: "off")
        case .watchEnded:
            rig.screen.endActing(code: "acts-off", reason: "a test", closeOn: DispatchQueue(label: "page-typing-close"))
        case .streamClosed:
            rig.relay.queue.sync { rig.relay.close(NodeWire.Request(id: "c", kind: "term.close", args: ["stream": .int(Int(stream))]), on: socket) }
        }
        rig.acting.settled()
        rig.type("b", on: stream, socket)
        rig.settle()
        #expect(rig.link.text == "a", "\(lapse): \(rig.link.text)")
        if lapse != .streamClosed { #expect(socket.told == 0, "\(lapse)") }
    }

    /// A lowering of the level published while a frame judged at `trust` waits between its judgment and its hand-off
    /// (the test's gate) doesn't go on until that hand-off is done; the frame lands (the one non-promise), and the next is
    /// refused. (Lowered first, the frame is refused: `aLapseBetweenTwoFramesDropsTheNext`.)
    @Test func aLoweringWaitsForAFrameJudgedBeforeItThenRefusesTheNext() async throws {
        let rig = try Rig(scratch)
        let (socket, _, _) = try rig.page()
        let stream = try rig.watch(socket)
        rig.typing.set(true)
        rig.settle()
        #expect(socket.told == 1)
        let inside = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let once = Locked<Bool>(false)
        rig.gate.value = {
            guard !once.value else { return }
            once.value = true
            inside.signal()
            release.wait()
        }
        rig.type("first", on: stream, socket)
        let judged = await offPool { patiently(inside, 60) == .success }
        try #require(judged, "the frame was never judged")
        let entered = DispatchSemaphore(value: 0), lowered = DispatchSemaphore(value: 0)
        rig.atBarrier.value = { entered.signal() }
        Thread {
            _ = try? rig.acting.set(level: "confirm")
            rig.link.offReturned.value = true
            lowered.signal()
        }.start()
        let reached = await offPool { patiently(entered, 60) == .success }
        try #require(reached, "the lowering passed no barrier")
        #expect(rig.acting.level == "confirm")
        #expect(!rig.link.offReturned.value, "the lowering went on while a frame judged before it was being handed off")
        release.signal()
        let answered = await offPool { patiently(lowered, 60) == .success }
        try #require(answered)
        rig.settle()
        #expect(rig.link.text == "first" && rig.link.afterOff.value == 0, "\(rig.link.text)")
        rig.type("second", on: stream, socket)
        rig.settle()
        #expect(rig.link.text == "first" && socket.told == 0, "\(rig.link.text)")
    }

    /// The tailnet's screen (the phone's page), and a connection on a name that isn't loopback, never type, the switch
    /// on and the page paired at `trust` as ever.
    @Test func aNonLoopbackConnectionCannotType() throws {
        let tailnet = try Rig(scratch, loopback: false)
        let (phone, _, _) = try tailnet.page()
        let stream = try tailnet.watch(phone)
        tailnet.typing.set(true)
        tailnet.type("from-the-phone", on: stream, phone)
        tailnet.settle()
        #expect(tailnet.link.typed.value.isEmpty && phone.told == 0)

        let rig = try Rig(scratch)
        let (socket, _, _) = try rig.page(origin: "box.tail1234.ts.net:47830")
        let other = try rig.watch(socket)
        rig.typing.set(true)
        rig.type("from-elsewhere", on: other, socket)
        rig.settle()
        #expect(rig.link.typed.value.isEmpty && socket.told == 0)
    }

    // MARK: Nothing kept

    /// After an on, keys typed and an off, nothing about typing is in the vault's record or any file the node keeps.
    @Test func nothingAboutTypingInTheVaultOrAnyFile() throws {
        let rig = try Rig(scratch)
        let root = scratch.url("terminal-root")
        let requests = requests(root)
        requests.pageTyping = rig.typing
        let (socket, _, _) = try rig.page()
        let stream = try rig.watch(socket)
        #expect(terminal(requests, "web.typing.on")?.ok == true)
        rig.type("zebra-quartz-keys", on: stream, socket)
        rig.settle()
        #expect(rig.link.text == "zebra-quartz-keys")
        #expect(terminal(requests, "web.typing.off")?.ok == true)
        rig.acting.settled()

        let record = String(decoding: try JSONEncoder().encode(rig.vault.record), as: UTF8.self)
        var kept: [(String, String)] = [("the vault's record", record)]
        for folder in [rig.root, root] {
            let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
            for file in files where (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                kept.append((file.path, String(decoding: (try? Data(contentsOf: file)) ?? Data(), as: UTF8.self)))
            }
        }
        #expect(kept.count > 1, "the gate keeps its tokens' file")
        for (name, text) in kept {
            for word in ["zebra-quartz", "typing", "web.typing", "web_typing"] {
                #expect(!text.lowercased().contains(word), "\(name) holds \(word)")
            }
        }
    }
}
