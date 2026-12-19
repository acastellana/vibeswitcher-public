import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// `vs-errand` end to end on a scratch host: the filer (`ErrandFiling`, as the tool server's filing mode runs it) asks the
/// host for its session's stamp, writes the pair and sends `errand.file`; the node admits what the host stamped. A lead
/// shows the user its worker's text this way (a worker reaches the user only through its lead), a worker is refused, and
/// the asker reads its own status with a fresh stamp.
@Suite(.timeLimit(.minutes(5)))
struct ErrandFilingTests {
    private let scratch = Scratch()

    /// `vs-errand words…` run as `session`'s process would run it, its requests sent to this world's server.
    /// `reviewed`: the build's review as the filer sees it (on, as the world's server is; false is the source's).
    /// `before`: told each request before it is sent. `reads`: the paths the filer read.
    private func run(_ words: [String], as session: HostSession, in world: ErrandWorld, files: [String: Data] = [:], reviewed: Bool = true,
                     reads: Locked<[String]> = Locked([]), before: @escaping @Sendable (String, [String: Any]) -> Void = { _, _ in })
        async -> (status: Int32, output: String, error: String) {
        let vault = world.vault(for: session)
        let (root, requests, queue) = (world.host.root, world.requests, world.queue)
        return await offPool {
            ErrandFiling.run(words, vault: vault, root: root, now: world.clock.value, reviewed: reviewed,
                             read: { path in reads.mutate { $0.append(path) }; return files[path] }) { kind, args in
                before(kind, args)
                let given = (try? JSONSerialization.data(withJSONObject: args)).flatMap { try? JSONDecoder().decode([String: NodeWire.Value].self, from: $0) } ?? [:]
                let done = DispatchSemaphore(value: 0)
                let reply = Locked<NodeWire.Reply?>(nil)
                queue.async { requests.handle(NodeWire.Request(id: "1", kind: kind, args: given), from: ErrandWorld.process) { reply.value = $0; done.signal() } }
                done.wait()
                guard let answer = reply.value, answer.ok, let result = answer.result,
                      let object = (try? JSONSerialization.jsonObject(with: NodeWire.line(result))) as? [String: Any] else {
                    return .failure(PluginAsk.Refusal(reply.value?.error?.message ?? "no reply"))
                }
                return .success(object)
            }
        }
    }

    @Test func aLeadShowsItsWorkersTextThroughVsErrand() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let lead = try await world.session(label: "Lead · repo")
        try await world.makeLead(lead)
        let output = Data("PASS 12 tests\nthe parser reads every sample".utf8)
        let check = await run(["show", "--question", "Does this output read right?", "--block-file", "/w/out.txt", "--caption", "a-task's tests", "--check"],
                              as: lead, in: world, files: ["/w/out.txt": output])
        #expect(check.status == 0 && check.output.contains("Nothing was filed"), "\(check)")
        #expect(world.queue.sync { world.errands.cards.all.isEmpty })
        let checkFolder = world.errands.folder.appendingPathComponent("check").path
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: checkFolder)) ?? []).isEmpty, "the filer removed its preflight's pair")
        let filed = await run(["show", "--question", "Does this output read right?", "--block-file", "/w/out.txt", "--caption", "a-task's tests"],
                              as: lead, in: world, files: ["/w/out.txt": output])
        #expect(filed.status == 0, "\(filed)")
        let card = try #require(world.queue.sync { world.errands.cards.all.first })
        #expect(card.ask.kind == .uiShow && card.asker.role == .lead && card.ask.blocks.first?.text == String(decoding: output, as: UTF8.self))
        #expect(card.ask.blocks.first?.caption == "a-task's tests")
        let status = await run(["status", card.id], as: lead, in: world)
        #expect(status.status == 0 && status.output.contains("\"pending\""), "\(status)")
        // The same lead asking (not showing) is refused: its own ask_user asks.
        let asked = await run(["ask", "--question", "Merge it?", "--option", "Yes", "--option", "No"], as: lead, in: world)
        #expect(asked.status == 1 && asked.error.contains("ask_user"), "\(asked)")
    }

    @Test func aWorkerIsRefusedThroughVsErrand() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let lead = try await world.session(label: "Lead · repo")
        try await world.makeLead(lead)
        let worker = try await world.session(label: "Worker · a-task")
        try await world.makeWorker(worker, lead: lead)
        for verb in ["ask", "show"] {
            var words = [verb, "--question", "Is this right?"]
            if verb == "show" { words += ["--block-file", "/w/a"] }
            let ran = await run(words, as: worker, in: world, files: ["/w/a": Data("x".utf8)])
            #expect(ran.status == 1 && ran.error.contains("tell your lead"), "\(ran)")
        }
        #expect(world.queue.sync { world.errands.cards.all.isEmpty })
    }

    @Test func theUsersSessionAsksAndHearsBack() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        let filed = await run(["ask", "--question", "Which name?", "--option", "Parser", "--option", "Reader", "--proposal", "1", "--decide-in", "600"], as: asker, in: world)
        #expect(filed.status == 0, "\(filed)")
        let card = try #require(world.queue.sync { world.errands.cards.all.first })
        #expect(card.ask.options == ["Parser", "Reader"] && card.ask.proposal == .option(1) && card.ask.decideIn == 600)
        #expect(await world.answer(card, choice: 0)?.ok == true)
        let status = await run(["status", card.id], as: asker, in: world)
        #expect(status.output.contains("\"answered\"") && status.output.contains("Parser"), "\(status)")
        // An image is no option of the filer (nor a field of the node's version 1).
        #expect(throws: ErrandFiling.Refusal.self) { try ErrandFiling.request(["--question", "q", "--image", "x"], kind: "ui.show", session: "s", now: Date(), read: { _ in nil }) }
    }

    /// Finding 1 of the slice's review: with errands off (the build's review, or the node's setting) the filer reads no
    /// input and writes nothing; and a filing the node refuses without taking its pair (the gate lowered between the
    /// filer's question and its filing) is removed by the filer: nothing of the question is left on disk.
    @Test func nothingOfARefusedQuestionStaysOnDisk() async throws {
        let world = try await ErrandWorld.make(scratch)
        defer { world.stop() }
        let asker = try await world.session()
        let folder = world.errands.folder
        func leftOnDisk() -> [String] {
            let top = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            let check = (try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("check").path)) ?? []
            return top.filter { $0 != "check" } + check
        }
        let words = ["ask", "--question-file", "/w/q.txt", "--text"]
        let files = ["/w/q.txt": Data("The secret plan: which way?".utf8)]
        // The build not reviewed (the source's): refused before anything is read or asked.
        let asked = Locked<[String]>([])
        let reads = Locked<[String]>([])
        let unreviewed = await run(words, as: asker, in: world, files: files, reviewed: false, reads: reads) { kind, _ in asked.mutate { $0.append(kind) } }
        #expect(unreviewed.status == 1 && unreviewed.error.contains("errands are off on this node"), "\(unreviewed)")
        #expect(reads.value.isEmpty && asked.value.isEmpty, "nothing read, nothing asked")
        #expect(leftOnDisk().isEmpty)
        // The node's setting off: its answer to the gate's question, then nothing read or written.
        world.queue.sync { world.errands.gateChanged(stored: "off") }
        for extra in [[], ["--check"]] {
            let off = await run(words + extra, as: asker, in: world, files: files, reads: reads) { kind, args in asked.mutate { $0.append(kind) } }
            #expect(off.status == 1 && off.error.contains("errands are off on this node"), "\(off)")
        }
        #expect(reads.value.isEmpty, "no input read while off")
        #expect(asked.value == ["errand.file", "errand.file"], "only the gate's question: \(asked.value)")
        #expect(leftOnDisk().isEmpty)
        // On at the gate's question, lowered before the filing: the node refuses it without reading the pair, and the
        // filer removes it.
        world.queue.sync { world.errands.gateChanged(stored: "text") }
        for extra in [[], ["--check"]] {
            let raced = await run(words + extra, as: asker, in: world, files: files) { _, args in
                if args["id"] != nil { world.queue.sync { world.errands.gateChanged(stored: "off") } }
            }
            #expect(raced.status == 1 && raced.error.contains("errands are off on this node"), "\(raced)")
            #expect(leftOnDisk().isEmpty, "the filer removed its refused pair: \(leftOnDisk())")
            world.queue.sync { world.errands.gateChanged(stored: "text") }
        }
        // A refusal on its merits (a worker's ask, the node's role rule): nothing stays either.
        let lead = try await world.session(label: "Lead · repo")
        try await world.makeLead(lead)
        let worker = try await world.session(label: "Worker · a-task")
        try await world.makeWorker(worker, lead: lead)
        let refused = await run(words, as: worker, in: world, files: files)
        #expect(refused.status == 1 && refused.error.contains("tell your lead"), "\(refused)")
        #expect(leftOnDisk().isEmpty)
        #expect(world.queue.sync { world.errands.cards.all.isEmpty })
    }

    /// The filer checks the process on the server's socket against the session host's own record of its server before
    /// it sends anything (the slice's review, finding 11): a listener that took the socket's name gets no stamp, and the
    /// check fails closed when the peer can't be read or the host doesn't say.
    @Test func noStampGoesToAListenerThatIsntTheServer() async throws {
        let me = getpid()
        let ticks = try #require(Platform.Processes.link(me)?.startTicks)
        // The check itself.
        #expect(ErrandFiling.serverCheck(pid: nil, identity: { (me, ticks, getppid()) }) != nil, "a peer that can't be read")
        #expect(ErrandFiling.serverCheck(pid: me, identity: { throw LeadVault.Refused("This session host runs no server now.") }) != nil, "no answer")
        #expect(ErrandFiling.serverCheck(pid: me, identity: { (me + 1, ticks, getppid()) }) != nil, "another process")
        #expect(ErrandFiling.serverCheck(pid: me, identity: { (me, ticks &+ 1, getppid()) }) != nil, "that pid, started at another time")
        #expect(ErrandFiling.serverCheck(pid: me, identity: { (me, ticks, getppid() &+ 1) }) != nil, "a process whose parent isn't the host")
        #expect(ErrandFiling.serverCheck(pid: me, identity: { (me, ticks, getppid()) }) == nil, "the server")
        // A listener in this process, on a socket's name: told it is the server (its pid and start), it gets the request;
        // told another process is, it gets nothing, the stamp least of all.
        let folder = try scratch.shortFolder("ef")
        for isServer in [false, true] {
            let path = folder.appendingPathComponent("s\(isServer ? 1 : 0).sock").path
            let fd = Platform.Sockets.makeSocket(type: Platform.Sockets.stream)
            let address = try #require(Platform.Sockets.unixAddress(path))
            try #require(fd >= 0 && Platform.Sockets.bindOwnerOnly(fd, to: address, path: path, mode: 0o600) == nil && listen(fd, 4) == 0)
            defer { Sys.close(fd) }
            let received = Locked<Data?>(nil)
            Thread.detachNewThread {
                let client = accept(fd, nil, nil)
                guard client >= 0 else { return received.value = Data() }
                defer { Sys.close(client) }
                let hello = Data("{\"v\":1,\"kind\":\"hello\"}\n".utf8)
                _ = hello.withUnsafeBytes { send(client, $0.baseAddress!, $0.count, 0) }
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                // Until the filer closes (refused: nothing sent) or its request's line is whole (then answered).
                while true {
                    let count = buffer.withUnsafeMutableBytes { recv(client, $0.baseAddress!, $0.count, 0) }
                    guard count > 0 else { break }
                    data.append(contentsOf: buffer[0..<count])
                    if data.contains(UInt8(ascii: "\n")),
                       let request = try? JSONSerialization.jsonObject(with: data.prefix { $0 != UInt8(ascii: "\n") }) as? [String: Any],
                       let id = request["id"] as? String {
                        let reply = Data("{\"re\":\"\(id)\",\"ok\":true,\"result\":{}}\n".utf8)
                        _ = reply.withUnsafeBytes { send(client, $0.baseAddress!, $0.count, 0) }
                        break
                    }
                }
                received.value = data
            }
            let identity: (pid: Int32, startTicks: UInt64, host: pid_t) = isServer ? (me, ticks, getppid()) : (me &+ 1, ticks, getppid())
            let asked = await offPool {
                PluginAsk.askServer(kind: "errand.status", ["stamp": ["seal": "THE-STAMP"]], path: path,
                                    peer: { ErrandFiling.serverCheck(pid: $0, identity: { identity }) })
            }
            try #require(await eventually(timeout: 30) { received.value != nil })
            let sent = String(decoding: received.value ?? Data(), as: UTF8.self)
            if isServer {
                #expect((try? asked.get()) != nil, "\(asked)")
                #expect(sent.contains("THE-STAMP"), "the server gets the request")
            } else {
                #expect((try? asked.get()) == nil && sent.isEmpty, "nothing sent to a listener that isn't the server: \(sent)")
            }
        }
    }

    /// The server's identity is taken only from a host that is the filer's own ancestor (the second review, F11): a
    /// listener on the host socket's name that isn't (here, this very process) is sent nothing and its answer never read.
    /// Nothing here injects the identity: the check is of the real process tree.
    @Test func noIdentityFromAHostThatIsntAnAncestor() async throws {
        // The real process tree: this process's parent stands in for the host that started its session.
        let parent = { Optional(getppid()) }
        #expect(ErrandFiling.hostCheck(pid: nil, hostPID: parent) != nil, "a peer that can't be read")
        #expect(ErrandFiling.hostCheck(pid: getpid(), hostPID: { getpid() }) != nil, "this process is no ancestor of its own")
        #expect(ErrandFiling.hostCheck(pid: 1, hostPID: { 1 }) != nil, "pid 1 is everyone's, so nobody's host")
        #expect(ErrandFiling.hostCheck(pid: getppid(), hostPID: parent) == nil, "the host it was started by, an ancestor")
        #expect(ErrandFiling.hostCheck(pid: getppid(), hostPID: { nil }) != nil, "a session that doesn't say which host started it")
        #expect(ErrandFiling.ancestors().first == getppid())
        #expect(ErrandFiling.sessionHostPID(["VIBESWITCHER_HOST_PID": "4242"]) == 4242 && ErrandFiling.sessionHostPID([:]) == nil)
        // The chain a session runs in: its shell, the host, the user's service manager (systemd --user, which a process of
        // the user's can make listen on any path by socket activation). Only the host itself passes.
        let chain: [pid_t] = [100, 200, 300]
        #expect(ErrandFiling.hostCheck(pid: 200, hostPID: { 200 }, ancestors: { chain }) == nil, "the host")
        #expect(ErrandFiling.hostCheck(pid: 300, hostPID: { 200 }, ancestors: { chain }) != nil, "the service manager, an ancestor but not the host")
        #expect(ErrandFiling.hostCheck(pid: 100, hostPID: { 200 }, ancestors: { chain }) != nil, "the session's shell")
        #expect(ErrandFiling.hostCheck(pid: 400, hostPID: { 400 }, ancestors: { chain }) != nil, "a host pid that isn't an ancestor")
        // A listener of this process on a host socket's name, answering as a host would.
        let folder = try scratch.shortFolder("eh")
        let path = folder.appendingPathComponent("host.sock").path
        let fd = Platform.Sockets.makeSocket(type: Platform.Sockets.stream)
        let address = try #require(Platform.Sockets.unixAddress(path))
        try #require(fd >= 0 && Platform.Sockets.bindOwnerOnly(fd, to: address, path: path, mode: 0o600) == nil && listen(fd, 4) == 0)
        defer { Sys.close(fd) }
        let received = Locked<Data?>(nil)
        Thread.detachNewThread {
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return received.value = Data() }
            defer { Sys.close(client) }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            // Until the filer closes: whatever it sent.
            while true {
                let count = buffer.withUnsafeMutableBytes { recv(client, $0.baseAddress!, $0.count, 0) }
                guard count > 0 else { break }
                data.append(contentsOf: buffer[0..<count])
            }
            received.value = data
        }
        // Told it is this very process (no ancestor of its own): refused before a byte goes.
        let asked = await offPool { Result { try ErrandFiling.hostsServer(socket: path, hostPID: { getpid() }) } }
        try #require(await eventually(timeout: 30) { received.value != nil })
        guard case .failure(let error) = asked else { Issue.record("an identity was taken from a host that isn't an ancestor: \(asked)"); return }
        #expect("\(error)".contains("isn't the session host this process runs under"), "\(error)")
        #expect(received.value?.isEmpty == true, "nothing sent to it")
    }
}
