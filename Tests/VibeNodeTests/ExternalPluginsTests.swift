import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// External plugins (docs/superpowers/specs/2026-11-22-v2-feature-plugins.md, "External plugins"), driven by the test
/// plugin in Tests/Fixtures/plugin-probe (a script speaking protocol v1): added as the user's voice with the SHA-256s
/// shown, run from a sealed copy checked against the vault's record, a request filed with vs-ask (the host stamping it),
/// a card of the plugin's data under the core's checks, an answer, its page served by the core, its settings, and its
/// hostile answers (a wrong id, an answer out of order, a line too long, a hang, a card with an escape): each ends its
/// program or refuses its card, never reaching the node as more than data.
@Suite(NodeTraits.linuxOnly, .timeLimit(.minutes(5)))
struct ExternalPluginsTests {
    private let scratch = Scratch()

    static let probe = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/plugin-probe").path

    /// `kind` with `args` from `facts`, answered (bridged for code that blocks).
    private func blocking(_ world: CardWorld, _ kind: String, _ args: [String: NodeWire.Value], from facts: PeerFacts) -> NodeWire.Reply? {
        let done = DispatchSemaphore(value: 0)
        let reply = Locked<NodeWire.Reply?>(nil)
        world.queue.async {
            world.requests.handle(NodeWire.Request(id: UUID().uuidString, kind: kind, args: args, action: nil), from: facts) { answer in
                reply.value = answer
                done.signal()
            }
        }
        _ = patiently(done, 60)
        return reply.value
    }

    /// The probe added (inspected, then added with what was shown) and, when `on`, turned on.
    private func added(_ world: CardWorld, folder: String = ExternalPluginsTests.probe, on: Bool = true, id: String = "probe") async throws -> NodeWire.Reply {
        let inspected = try #require(await world.ask("plugin.inspect", ["folder": .string(folder)], action: nil))
        try #require(inspected.ok, "\(inspected)")
        let added = try #require(await world.ask("plugin.add", ["folder": .string(folder), "manifest": inspected.result?["manifestSHA"] ?? .null,
                                                               "program": inspected.result?["programSHA"] ?? .null]))
        try #require(added.ok, "\(added)")
        if on {
            let turned = try #require(await world.ask("plugin.on", ["plugin": .string(id)]))
            try #require(turned.ok, "\(turned)")
        }
        return inspected
    }

    /// `vs-ask probe -- WORDS` from a scratch session: the filer as the tool server runs it, the host stamping it.
    private func ask(_ world: CardWorld, _ words: [String], id: String = "probe") async throws -> (asker: HostSession, output: (status: Int32, output: String, error: String)) {
        let asker = try await world.host.spawn("exec /bin/sleep 600", cwd: world.repo, label: "Asker")
        try #require(await eventually(timeout: 60) { world.queue.sync { world.engine.link.sessions.contains { $0.id == asker.id && $0.isLive } } })
        let session = asker.id.uuidString.lowercased()
        let vault = world.host.book.vault(folder: scratch.url("asker-\(UUID().uuidString.prefix(6))"), as: { .session(session) }, userOpened: true)
        let facts = CardWorld.toolServer(of: asker)
        let ran = await offPool {
            PluginAsk.run([id, "--"] + words, cwd: world.repo, vault: vault, root: world.host.root) { args in
                let wire = NodeWire.Value.object(args.mapValues { value -> NodeWire.Value in
                    if let text = value as? String { return .string(text) }
                    return .array((value as? [String] ?? []).map(NodeWire.Value.string))
                })
                guard let reply = self.blocking(world, "plugin.file", wire.object ?? [:], from: facts) else { return .failure(.init("no reply")) }
                guard reply.ok, case .object(let result)? = reply.result else { return .failure(.init(reply.error?.message ?? "refused")) }
                return .success(result.compactMapValues(\.string))
            }
        }
        return (asker, ran)
    }

    private func look(_ world: CardWorld) async {
        let done = Locked(false)
        world.queue.async { world.engine.lookAtPlugins { done.value = true } }
        _ = await eventually(timeout: 60) { done.value }
    }

    /// Looked at until `done` holds (or `timeout` passes), waiting on it between looks: a look already under way (a
    /// program starting) may answer before the request is asked about.
    private func lookUntil(_ world: CardWorld, timeout: TimeInterval = 30, _ done: @escaping () -> Bool) async {
        var until = Patience(timeout)
        while !done(), until.lasts() {
            await look(world)
            _ = await eventually(timeout: 0.5) { done() }
        }
    }

    private func cards(_ world: CardWorld) -> [CardStore.Card] {
        world.queue.sync { world.engine.cards.cards.values.filter { $0.plugin?.plugin == "probe" }.sorted { $0.at < $1.at } }
    }

    private func probe(_ world: CardWorld) -> ExternalPlugin? { world.queue.sync { world.engine.plugins.plugin("probe") as? ExternalPlugin } }

    // MARK: The manifest

    @Test func theManifestIsReadStrictly() throws {
        let good = try Data(contentsOf: URL(fileURLWithPath: Self.probe).appendingPathComponent(PluginManifest.fileName))
        #expect((try? PluginManifest.read(good, builtIn: ["shell"]).get())?.id == "probe")
        #expect((try? PluginManifest.read(good, builtIn: ["probe"]).get()) == nil, "a built-in's id")
        var object = try #require(try JSONSerialization.jsonObject(with: good) as? [String: Any])
        object["extra"] = true
        #expect((try? PluginManifest.read(JSONSerialization.data(withJSONObject: object), builtIn: []).get()) == nil, "a field it doesn't read")
        object["extra"] = nil
        object["program"] = "../escape"
        #expect((try? PluginManifest.read(JSONSerialization.data(withJSONObject: object), builtIn: []).get()) == nil)
        object["program"] = "plugin.py"
        object["life"] = 7 * 86_400
        #expect((try? PluginManifest.read(JSONSerialization.data(withJSONObject: object), builtIn: []).get()) == nil, "past 24 hours")
        object["life"] = 3600
        #expect((try? PluginManifest.read(JSONSerialization.data(withJSONObject: object), builtIn: []).get()) == nil, "past 30 minutes with no reason")
    }

    // MARK: Add, on, a request, an answer, remove

    @Test func addedOnAskedAnsweredRemoved() async throws {
        let world = try await CardWorld.make(scratch, plugins: [ShellPlugin()])
        defer { world.stop() }
        let inspected = try await added(world, on: false)
        #expect(inspected.result?["programSHA"]?.string?.count == 64)
        #expect(try world.world.link.vaultV2.externalPlugins()["probe"]?.contains(inspected.result?["programSHA"]?.string ?? "-") == true)
        let listed = try #require(await world.ask("plugin.list", action: nil))
        #expect(listed.result?["plugins"]?.array?.contains { $0["id"]?.string == "probe" && $0["on"]?.bool == false } == true, "added off")
        // Off: vs-ask files nothing.
        let off = try await ask(world, ["normal"])
        #expect(off.output.status == 1, "\(off.output)")
        _ = try #require(await world.ask("plugin.on", ["plugin": .string("probe")]))
        // Its wrapper beside the node's commands while it is on (the host puts the folder last on sessions' PATH).
        let wrapper = world.host.root.appendingPathComponent("plugins/bin/vs-probe")
        #expect(await eventually(timeout: 30) { (try? String(contentsOf: wrapper, encoding: .utf8))?.contains("exec vs-ask probe -- \"$@\"") == true })

        let filed = try await ask(world, ["normal", "deep"])
        #expect(filed.output.status == 0 && filed.output.output.contains("Filed Probe request"), "\(filed.output)")
        await lookUntil(world) { !self.cards(world).isEmpty }
        let card = try #require(cards(world).first)
        #expect(WireSchema.check(card.value, as: "card", strict: true) == nil, "\(card.value)")
        let lines = CardText.lines(card.value)
        #expect(lines.contains("  the probe plugin says, depth: 1") && lines.contains("  the asking session's folder: \(world.repo)"), "\(lines)")
        #expect(lines.contains("    | normal deep") && lines.contains("  why (the agent's words): \u{201C}a test\u{201D}"), "\(lines)")
        #expect(card.plugin?.session == NodeIds.session(host: filed.asker.id) && card.plugin?.asker == "Asker", "the host's, not the plugin's")
        let ran = try #require(await world.answer(card, "run"))
        #expect(ran.ok && ran.result?["outcome"]?.string == "ran" && ran.result?["say"]?.array?.first?.string == "Ran the probe", "\(ran)")
        let closed = try #require(world.card(card.id))
        #expect(!closed.isOpen && closed.plugin?.state == "ran")

        let removed = try #require(await world.ask("plugin.remove", ["plugin": .string("probe")]))
        #expect(removed.ok, "\(removed)")
        #expect(try world.world.link.vaultV2.externalPlugins()["probe"] == nil)
        #expect(probe(world) == nil)
        #expect(await eventually(timeout: 30) { !FileManager.default.fileExists(atPath: wrapper.path) }, "its wrapper gone with it")
    }

    /// The plugin's page is served by the core: the address only in the answer's reply, the answer handed to the plugin.
    @Test func aPluginsPageIsServedByTheCore() async throws {
        let world = try await CardWorld.make(scratch, plugins: [ShellPlugin()])
        defer { world.stop() }
        _ = try await added(world)
        _ = try await ask(world, ["page"])
        await lookUntil(world) { !self.cards(world).isEmpty }
        let card = try #require(cards(world).first)
        let opened = try #require(await world.answer(card, "run"))
        let address = try #require(opened.result?["say"]?.array?.last?.string?.trimmingCharacters(in: .whitespaces), "\(opened)")
        let url = try #require(URL(string: address))
        let port = try #require(url.port.map(UInt16.init))
        let place = "127.0.0.1:\(port)", path = String(address.dropFirst("http://\(place)".count))
        let client = try WebTestClient(port: port)
        _ = client.send("GET \(path) HTTP/1.1\r\nHost: \(place)\r\n\r\n")
        let page = try #require(client.response())
        #expect(page.head.contains("script-src 'sha256-") && page.body.contains("document.title"), "\(page.head)")
        let cookie = try #require(PluginsTests.cookie(page.head), "\(page.head)")
        let answer = try WebTestClient(port: port)
        try #require(answer.upgrade(path: path + "answer", host: place, origin: "http://" + place, extra: [cookie])?.hasPrefix("HTTP/1.1 101") == true)
        _ = answer.send(WebTestClient.text(#"{"ok":true}"#))
        #expect(answer.message()?.text == "ok")
        #expect(await eventually(timeout: 30) { world.card(card.id)?.plugin?.state == "answered" })
        #expect(world.card(card.id)?.plugin?.outcome == "The page answered (depth 1)", "page.answer gets the plugin's settings")
    }

    /// The page's answer is taken only while its request waits on the page, marked before the plugin hears it: a second
    /// answer in the same turn, or one after the card closed, never reaches the program (automated review 2).
    @Test func aPagesAnswerReachesThePluginOnce() async throws {
        let world = try await CardWorld.make(scratch, plugins: [ShellPlugin()])
        defer { world.stop() }
        _ = try await added(world)
        _ = try await ask(world, ["page"])
        await lookUntil(world) { !self.cards(world).isEmpty }
        let card = try #require(cards(world).first)
        let plugin = try #require(probe(world))
        let take = Locked<((Data, @escaping (Bool) -> Void) -> Void)?>(nil)
        let act = PluginAct(start: { _, _ in }, page: { _, given, _, opened in
            take.value = given
            opened(.success(()))
        })
        let performed = Locked<Result<NodeWire.Value, LeadEngine.CardFailure>?>(nil)
        world.queue.async {
            var marked = card
            marked.plugin?.state = "answering"
            world.engine.cards.put(marked)
            plugin.perform("run", on: marked, desk: world.engine.desk(plugin), act: act) { performed.value = $0 }
        }
        #expect(await eventually(timeout: 30) { performed.value != nil && take.value != nil })
        #expect(world.card(card.id)?.plugin?.state == "page")
        let answered = Locked<[Bool]>([])
        let given = try #require(take.value)
        world.queue.async {
            given(Data(#"{"ok":true}"#.utf8)) { taken in answered.mutate { $0.append(taken) } }
            given(Data(#"{"ok":true}"#.utf8)) { taken in answered.mutate { $0.append(taken) } }
        }
        #expect(await eventually(timeout: 30) { answered.value.count == 2 })
        #expect(answered.value.filter { $0 }.count == 1 && answered.value.count == 2, "\(answered.value)")
        #expect(world.card(card.id)?.plugin?.state == "answered")
        let late = Locked<Bool?>(nil)
        world.queue.async { given(Data(#"{"ok":true}"#.utf8)) { late.value = $0 } }
        #expect(await eventually(timeout: 30) { late.value != nil })
        #expect(late.value == false, "a card answered: no answer taken after it")
    }

    /// Its page stopped (its life's end, say) while an answer was with the plugin, which then refuses it: nothing else will
    /// answer the card, so it ends as the page's end ends one, never left showing the page.
    @Test func aPageStoppedWhileItsAnswerIsWithThePluginClosesItsCard() async throws {
        let world = try await CardWorld.make(scratch, plugins: [ShellPlugin()])
        defer { world.stop() }
        _ = try await added(world)
        _ = try await ask(world, ["page"])
        await lookUntil(world) { !self.cards(world).isEmpty }
        let card = try #require(cards(world).first)
        let plugin = try #require(probe(world))
        let take = Locked<((Data, @escaping (Bool) -> Void) -> Void)?>(nil)
        let ended = Locked<((Bool) -> Void)?>(nil)
        let act = PluginAct(start: { _, _ in }, page: { _, given, end, opened in
            take.value = given
            ended.value = end
            opened(.success(()))
        })
        let performed = Locked<Result<NodeWire.Value, LeadEngine.CardFailure>?>(nil)
        world.queue.async {
            var marked = card
            marked.plugin?.state = "answering"
            world.engine.cards.put(marked)
            plugin.perform("run", on: marked, desk: world.engine.desk(plugin), act: act) { performed.value = $0 }
        }
        #expect(await eventually(timeout: 30) { performed.value != nil && take.value != nil })
        #expect(world.card(card.id)?.plugin?.state == "page")
        let (given, end) = (try #require(take.value), try #require(ended.value))
        let answered = Locked<Bool?>(nil)
        world.queue.async {
            // An answer the probe refuses, and the page's end before its reply.
            given(Data(#"{"ok":false}"#.utf8)) { answered.value = $0 }
            end(false)
        }
        #expect(await eventually(timeout: 30) { answered.value != nil })
        #expect(answered.value == false)
        #expect(await eventually(timeout: 30) { world.card(card.id)?.plugin?.state == "no-answer" }, "\(String(describing: world.card(card.id)?.plugin?.state))")
        #expect(world.card(card.id)?.isOpen == false)
    }

    /// A program that ends while it is greeted (here, at once): a breach, as an ending after its hello is: it is ended,
    /// `plugin list` says why, and nothing starts it again until the user turns it off and on.
    @Test func aProgramThatEndsAtItsHelloIsEndedNotStartedAgain() async throws {
        let folder = try copy("ends-at-hello")
        try writeClosedOnExec("#!/usr/bin/python3 -I\nimport sys\nsys.exit(3)\n", to: folder.appendingPathComponent("plugin.py"))
        let world = try await CardWorld.make(scratch, plugins: [ShellPlugin()])
        defer { world.stop() }
        _ = try await added(world, folder: folder.path)
        let plugin = try #require(probe(world))
        let calls = Locked(0)
        world.queue.sync {
            plugin.launch = { record, manifest, root, note in
                calls.mutate { $0 += 1 }
                return ExternalPlugin.start(record: record, manifest: manifest, root: root, owners: ownersOutsideTheBox, note: note)
            }
        }
        let desk = world.queue.sync { world.engine.desk(plugin) }
        let first = Locked<Result<PluginProcess, PluginRefusal>?>(nil)
        world.queue.async { plugin.startedProcess(desk) { first.value = $0 } }
        #expect(await eventually(timeout: 30) { first.value != nil })
        #expect((try? first.value?.get()) == nil)
        #expect(await eventually(timeout: 30) { self.probe(world)?.ended != nil }, "ended, saying why")
        let again = Locked<Result<PluginProcess, PluginRefusal>?>(nil)
        world.queue.async { plugin.startedProcess(desk) { again.value = $0 } }
        #expect(await eventually(timeout: 30) { again.value != nil })
        #expect((try? again.value?.get()) == nil && calls.value == 1, "not started again: \(calls.value) starts")
    }

    /// Turned off while its program starts (start 1), then asked again (start 2), and start 1 completes: it stops its own
    /// program and leaves start 2 alone: its waiters aren't failed, asking again meanwhile makes no third start, and the
    /// one program left running is start 2's, the plugin's.
    @Test func aStartTurnedOffMidwayStopsItsOwnProgramAndLeavesTheNext() async throws {
        let world = try await CardWorld.make(scratch, plugins: [ShellPlugin()])
        defer { world.stop() }
        _ = try await added(world)
        let plugin = try #require(probe(world))
        let desk = world.queue.sync { world.engine.desk(plugin) }
        let (holding, release, askedAgain) = (DispatchSemaphore(value: 0), DispatchSemaphore(value: 0), DispatchSemaphore(value: 0))
        let calls = Locked(0)
        let launched = Locked<[PluginProcess]>([])
        let (first, second, third) = (Locked<Result<PluginProcess, PluginRefusal>?>(nil), Locked<Result<PluginProcess, PluginRefusal>?>(nil),
                                      Locked<Result<PluginProcess, PluginRefusal>?>(nil))
        world.queue.sync {
            plugin.launch = { record, manifest, root, note in
                calls.mutate { $0 += 1 }
                let call = calls.value
                // Start 1 held until it is superseded; start 2 asked for again once start 1 has completed (the engine's
                // queue runs that completion first), while start 2 is still under way.
                if call == 1 {
                    holding.signal()
                    _ = patiently(release, 60)
                } else if call == 2 {
                    world.queue.async {
                        plugin.startedProcess(desk) { third.value = $0 }
                        askedAgain.signal()
                    }
                    _ = patiently(askedAgain, 60)
                }
                let started = ExternalPlugin.start(record: record, manifest: manifest, root: root, owners: ownersOutsideTheBox, note: note)
                if case .success(let process) = started { launched.mutate { $0.append(process) } }
                return started
            }
        }
        world.queue.async { plugin.startedProcess(desk) { first.value = $0 } }
        #expect(await offPool { patiently(holding, 60) } == .success)
        world.queue.sync { _ = plugin.turnedOff(desk) }
        #expect(first.value.map { (try? $0.get()) == nil } == true, "start 1's waiter told it was turned off")
        world.queue.async { plugin.startedProcess(desk) { second.value = $0 } }
        release.signal()
        #expect(await eventually(timeout: 60) { second.value != nil && third.value != nil })
        let started = try #require(try second.value?.get(), "start 2's waiter: \(String(describing: second.value))")
        #expect((try? third.value?.get()) === started, "asked again during start 2: start 2's program")
        #expect(calls.value == 2, "\(calls.value) starts")
        let programs = launched.value
        try #require(programs.count == 2)
        #expect(programs[1] === started)
        let alive = { (pid: pid_t) -> Bool in
            guard let stat = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8), let close = stat.lastIndex(of: ")") else { return false }
            return !stat[close...].hasPrefix(") Z")
        }
        #expect(await eventually(timeout: 30) { !alive(programs[0].pid) }, "start 1's program stopped")
        #expect(alive(started.pid) && started.ended == nil, "start 2's runs")
        let again = Locked<Result<PluginProcess, PluginRefusal>?>(nil)
        world.queue.async { plugin.startedProcess(desk) { again.value = $0 } }
        #expect(await eventually(timeout: 30) { again.value != nil })
        #expect((try? again.value?.get()) === started && calls.value == 2, "the plugin's program is start 2's")
    }

    /// Hostile answers: a card with an escape is refused (the program runs on); a wrong id, an answer out of order, a line
    /// too long, a hang: each ends the program, its open cards withdrawn, `plugin list` says why.
    @Test func hostileAnswersEndTheProgramOrRefuseTheCard() async throws {
        let notes = Locked<[String]>([])
        let world = try await CardWorld.make(scratch, plugins: [ShellPlugin()], note: { line in notes.mutate { $0.append(line) } })
        defer { world.stop() }
        _ = try await added(world)
        _ = try await ask(world, ["controls"])
        await look(world)
        #expect(cards(world).isEmpty, "a card with an escape isn't drawn")
        #expect(probe(world)?.ended == nil, "a card refused, not a breach")

        for mode in ["wrong-id", "out-of-order", "oversize"] {
            _ = try await ask(world, ["normal"])
            // A look that began as it was turned on may have read the folder before: look until its card is up.
            await lookUntil(world) { self.cards(world).contains(where: \.isOpen) }
            #expect(cards(world).contains { $0.isOpen }, "\(mode): a card open before: \(notes.value.suffix(8))")
            _ = try await ask(world, [mode])
            await lookUntil(world) { self.probe(world)?.ended != nil }
            #expect(await eventually(timeout: 30) { self.probe(world)?.ended != nil }, "\(mode): its program ended: \(notes.value.suffix(12))")
            #expect(cards(world).allSatisfy { !$0.isOpen }, "\(mode): its open cards withdrawn")
            let listed = try #require(await world.ask("plugin.list", action: nil))
            #expect(PluginListText.lines(listed.result?["plugins"]?.array ?? []).contains { $0.contains("its program ended") }, "\(mode)")
            _ = await world.ask("plugin.off", ["plugin": .string("probe")])
            _ = await world.ask("plugin.on", ["plugin": .string("probe")])
            #expect(probe(world)?.ended == nil)
        }
        _ = try await ask(world, ["hang"])
        await lookUntil(world, timeout: 60) { self.probe(world)?.ended != nil }
        #expect(await eventually(timeout: 60) { self.probe(world)?.ended?.contains("didn't answer") == true },
                "a hang ends it after 10 s: \(String(describing: probe(world)?.ended)); \(notes.value.suffix(12))")
    }

    /// A program that broke the protocol stays ended across further requests (nothing starts it again, nothing is filed,
    /// `plugin list` says why) until the user's `plugin off` and `on`; its cards are withdrawn as ended, not turned off
    /// (automated review 2).
    @Test func aBreachStaysEndedUntilOffAndOn() async throws {
        let notes = Locked<[String]>([])
        let world = try await CardWorld.make(scratch, plugins: [ShellPlugin()], note: { line in notes.mutate { $0.append(line) } })
        defer { world.stop() }
        _ = try await added(world)
        _ = try await ask(world, ["normal"])
        await lookUntil(world) { self.cards(world).contains(where: \.isOpen) }
        let open = try #require(cards(world).first { $0.isOpen }, "\(notes.value.suffix(8))")
        _ = try await ask(world, ["wrong-id"])
        await lookUntil(world) { self.probe(world)?.ended != nil }
        #expect(await eventually(timeout: 30) { self.probe(world)?.ended != nil })
        let withdrawn = try #require(world.card(open.id))
        #expect(withdrawn.closed?.contains("program ended") == true, "\(String(describing: withdrawn.closed))")
        for _ in 0..<2 {
            let refused = try await ask(world, ["normal"])
            #expect(refused.output.status != 0, "nothing filed while it is ended: \(refused.output)")
            await look(world)
            #expect(probe(world)?.ended != nil, "still ended")
        }
        // Asked to start directly (a look whose read was in flight at the breach, an answer): refused while ended.
        let plugin = try #require(probe(world))
        let restarted = Locked<Bool?>(nil)
        world.queue.async { plugin.startedProcess(world.engine.desk(plugin)) { restarted.value = (try? $0.get()) != nil } }
        #expect(await eventually(timeout: 30) { restarted.value != nil })
        #expect(restarted.value == false, "not started again while ended")
        let listed = try #require(await world.ask("plugin.list", action: nil))
        #expect(PluginListText.lines(listed.result?["plugins"]?.array ?? []).contains { $0.contains("its program ended") })
        _ = await world.ask("plugin.off", ["plugin": .string("probe")])
        _ = await world.ask("plugin.on", ["plugin": .string("probe")])
        #expect(probe(world)?.ended == nil)
        let filed = try await ask(world, ["normal"])
        #expect(filed.output.status == 0, "\(filed.output)")
        await lookUntil(world) { self.cards(world).contains(where: \.isOpen) }
        #expect(cards(world).contains { $0.isOpen }, "on again: it starts afresh")
    }

    /// A copy of the probe plugin in `name`, its program with `extra` appended (other bytes), under `id`.
    private func copy(_ name: String, extra: String = "", id: String = "probe") throws -> URL {
        let folder = scratch.url(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = URL(fileURLWithPath: Self.probe)
        let manifest = try String(contentsOf: source.appendingPathComponent(PluginManifest.fileName), encoding: .utf8)
        try writeClosedOnExec(manifest.replacingOccurrences(of: #""id": "probe""#, with: #""id": "\#(id)""#),
                              to: folder.appendingPathComponent(PluginManifest.fileName), mode: 0o644)
        let program = try String(contentsOf: source.appendingPathComponent("plugin.py"), encoding: .utf8)
        try writeClosedOnExec(program.replacingOccurrences(of: #""plugin": "probe""#, with: #""plugin": "\#(id)""#) + extra,
                              to: folder.appendingPathComponent("plugin.py"))
        return folder
    }

    /// A plugin's program that breached while a child of its (in a session of its own) holds its pipes open, the
    /// process still held: no reader is left in `read` on a descriptor closed under it, so a pipe that takes its number
    /// afterwards is never read (automated review 1: each reader owns its descriptor and ends at the cancel pipe).
    /// In each confinement: without a cgroup (forced, and a machine with none) the child lives on and writes once the
    /// strangers' pipes hold its old numbers; in a cgroup of its own the child is ended with its cgroup, so nothing is
    /// left to write: the cgroup emptied and removed is the event, and the strangers' pipes are never read either way.
    @Test(arguments: Confinement.allCases)
    func aBreachedProgramsReadersNeverReadAReusedDescriptor(_ confinement: Confinement) async throws {
        let work = scratch.url("linger-work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let copy = try Platform.ProcessSelf.sealedCopy(of: Self.probe + "/plugin.py", name: "plugin-linger").get()
        let made = Locked<PluginCgroup?>(nil)
        let process = PluginProcess(id: "linger", note: { _ in }, cgroup: confinement.maker(made))
        let started = process.start(copy: copy, data: work)
        Sys.close(copy.fd)
        try started.get()
        var strangers: [[Int32]] = []
        defer {
            try? Data().write(to: work.appendingPathComponent("stop"))
            for pair in strangers { pair.forEach { Sys.close($0) } }
            process.stop()
        }
        #expect(confinement != .parentDeathSignal || made.value == nil, "forced: no cgroup")
        let ends = process.readEnds
        try #require(ends.count == 2)
        // Each read end's file ("pipe:[inode]"): closed, or its number another file's now (another test may take it first).
        let file = { (fd: Int32) in try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/fd/\(fd)") }
        let pipes = ends.map(file)
        try #require(pipes.allSatisfy { $0?.hasPrefix("pipe:") == true }, "\(pipes)")
        let ended = Locked<String?>(nil)
        process.onEnd = { ended.value = $0 }
        let payload = Data(#"{"words":["linger"]}"#.utf8).base64EncodedString()
        process.call("card", ["request": "r1", "payload": payload, "settings": [String: String]()]) { _ in }
        #expect(await eventually(timeout: 30) { ended.value != nil }, "the wrong id ended it")
        // Its read ends' numbers let go: pipes made now take the lowest free numbers, theirs among them.
        #expect(await eventually(timeout: 30) { zip(ends, pipes).allSatisfy { file($0) != $1 } }, "its descriptors closed")
        if let cgroup = made.value {
            // The child in a session of its own ended with the program's cgroup, which is removed once empty.
            #expect(await eventually(timeout: 30) { access(cgroup.folder, F_OK) != 0 }, "its cgroup emptied and removed: \(cgroup.folder)")
        }
        for _ in 0..<16 {
            var pair: [Int32] = [-1, -1]
            guard Sys.pipeClosedOnExec(&pair) == 0 else { break }
            _ = fcntl(pair[0], F_SETFL, fcntl(pair[0], F_GETFL) | O_NONBLOCK)
            _ = pair[1].withMarker { write(pair[1], $0, 6) }
            strangers.append(pair)
        }
        try Data().write(to: work.appendingPathComponent("go"))
        if made.value == nil {
            #expect(await eventually(timeout: 30) { FileManager.default.fileExists(atPath: work.appendingPathComponent("wrote").path) })
        }
        let stolen = {
            strangers.contains { pair in
                var buffer = [UInt8](repeating: 0, count: 6)
                let count = read(pair[0], &buffer, 6)
                if count > 0 { _ = pair[1].withMarker { write(pair[1], $0, count) } }
                return count != 6
            }
        }
        #expect(await eventually(timeout: 3) { stolen() } == false, "a reader read a pipe that took its descriptor's number")
        withExtendedLifetime(process) {}
    }

    /// Removed, then another program added under the same id: off, its settings at their defaults, nothing of the
    /// old one inherited (automated review 1). (An id already listed is refused at `plugin add`: removing comes first.)
    @Test func aPluginAddedBackUnderItsIdInheritsNothing() async throws {
        let world = try await CardWorld.make(scratch, plugins: [ShellPlugin()])
        defer { world.stop() }
        let first = try copy("probe-first")
        _ = try await added(world, folder: first.path)
        _ = try await ask(world, ["normal"])
        await lookUntil(world) { self.cards(world).contains(where: \.isOpen) }
        let set = try #require(await world.ask("set", ["key": .string("probe_depth"), "value": .string("3")]))
        try #require(set.ok, "\(set)")
        let vault = world.world.link.vaultV2
        #expect(try vault.pluginSettings()["probe.depth"] == "3")

        let removed = try #require(await world.ask("plugin.remove", ["plugin": .string("probe")]))
        try #require(removed.ok, "\(removed)")
        #expect(try vault.pluginSettings()["probe.depth"] == nil && vault.plugins()["probe"] == nil, "removed: none of its keys left")

        let second = try copy("probe-second", extra: "\n# another program\n")
        _ = try await added(world, folder: second.path, on: false)
        #expect(try vault.plugins()["probe"] == nil && vault.pluginSettings().isEmpty, "added back: off, at its defaults")
        let listed = try #require(await world.ask("plugin.list", action: nil))
        #expect(listed.result?["plugins"]?.array?.contains { $0["id"]?.string == "probe" && $0["on"]?.bool == false } == true, "\(listed)")

    }

    /// Its settings are checked by its program and kept in the vault; a program changed since it was added is held.
    @Test func settingsAreCheckedAndAChangedProgramIsHeld() async throws {
        let world = try await CardWorld.make(scratch, plugins: [ShellPlugin()])
        defer { world.stop() }
        let folder = scratch.url("probe-copy")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = URL(fileURLWithPath: Self.probe)
        try writeClosedOnExec(String(contentsOf: source.appendingPathComponent(PluginManifest.fileName), encoding: .utf8),
                              to: folder.appendingPathComponent(PluginManifest.fileName), mode: 0o644)
        let program = try String(contentsOf: source.appendingPathComponent("plugin.py"), encoding: .utf8)
        try writeClosedOnExec(program, to: folder.appendingPathComponent("plugin.py"))
        _ = try await added(world, folder: folder.path)
        _ = try await ask(world, ["normal"])
        // A look that began as it was turned on may have read the folder before: look until its card is up (its program runs).
        await lookUntil(world) { self.cards(world).contains(where: \.isOpen) }
        let set = try #require(await world.ask("set", ["key": .string("probe_depth"), "value": .string("3")]))
        #expect(set.ok, "\(set)")
        let refused = try #require(await world.ask("set", ["key": .string("probe_depth"), "value": .string("99")]))
        #expect(refused.error?.code == NodeWire.Code.badArgs.rawValue && refused.error?.message.contains("1 to 9") == true, "\(refused)")

        // Changed on disk: off and on again, it isn't run.
        try writeClosedOnExec(program + "\n# changed\n", to: folder.appendingPathComponent("plugin.py"))
        _ = await world.ask("plugin.off", ["plugin": .string("probe")])
        _ = await world.ask("plugin.on", ["plugin": .string("probe")])
        _ = try await ask(world, ["normal"])
        await lookUntil(world) { self.probe(world)?.held != nil }
        #expect(await eventually(timeout: 30) { self.probe(world)?.held?.contains("changed since you added it") == true })
    }
}

// MARK: The independent review of step C (3cbffc3a)

extension ExternalPluginsTests {
    /// A card of the probe's for `mode`, its program running: filed, then looked at until it is up.
    private func probeCard(_ world: CardWorld, _ mode: String) async throws -> CardStore.Card {
        let before = Set(cards(world).map(\.id))
        let filed = try await ask(world, [mode])
        let fresh = { self.cards(world).first { $0.isOpen && !before.contains($0.id) } }
        // Looked at until its card is up: a look already under way (its program starting) may answer before it is.
        var until = Patience(30)
        while fresh() == nil, until.lasts() {
            await look(world)
            _ = await eventually(timeout: 0.5) { fresh() != nil }
        }
        return try #require(fresh(), "a \(mode) card: filed \(filed.output.status) \(filed.output.error.prefix(300)); program \(String(describing: probe(world)?.ended))")
    }

    /// M1: an external plugin's every answer is acting (its expiry holds for decline too), and a page for a word that
    /// doesn't act is a breach.
    @Test func everyExternalAnswerActsAndAPageForDeclineIsABreach() async throws {
        let world = try await CardWorld.make(scratch, plugins: [ShellPlugin()])
        defer { world.stop() }
        _ = try await added(world)
        let late = try await probeCard(world, "normal")
        world.queue.sync { world.engine.pluginRuntime.now = { late.plugin?.expiresAt?.addingTimeInterval(1) ?? Date() } }
        let declined = try #require(await world.answer(late, "decline"))
        #expect(declined.error?.message.contains("expired") == true, "past its expiry, decline is refused too: \(declined)")
        world.queue.sync { world.engine.pluginRuntime.now = Date.init }
        let paged = try await probeCard(world, "pagedecline")
        let answered = try #require(await world.answer(paged, "decline"))
        #expect(!answered.ok, "\(answered)")
        #expect(await eventually(timeout: 30) { self.probe(world)?.ended?.contains("a page answers only an acting word") == true })
    }

    /// M2: the line told to the agent is one line, never starting with "[": a forged "[VibeSwitcher]" line is a breach,
    /// and the core's prefix names the plugin by its id.
    @Test func theAgentsLineIsOneLineWithTheCoresPrefixOnly() async throws {
        for mode in ["forge", "bracket"] {
            let world = try await CardWorld.make(scratch, plugins: [ShellPlugin()])
            defer { world.stop() }
            _ = try await added(world)
            let card = try await probeCard(world, mode)
            _ = await world.answer(card, "run")
            #expect(await eventually(timeout: 30) { self.probe(world)?.ended?.contains("answer didn't fit") == true }, "\(mode)")
        }
    }

    /// L2 and L6: a title naming the node's own is refused; a fact is "the <id> plugin says"; an action that marks its card
    /// waiting is refused (a card that doesn't fit its shape: the card isn't drawn, the program is ended).
    @Test func titlesFactsAndMarksAreTheCoresToWord() async throws {
        let good = try Data(contentsOf: URL(fileURLWithPath: Self.probe).appendingPathComponent(PluginManifest.fileName))
        var object = try #require(try JSONSerialization.jsonObject(with: good) as? [String: Any])
        for title in ["VibeSwitcher wallet", "Node helper", "The session host's tool", "vs-wallet"] {
            object["title"] = title
            #expect((try? PluginManifest.read(JSONSerialization.data(withJSONObject: object), builtIn: []).get()) == nil, "\(title)")
        }
        let world = try await CardWorld.make(scratch, plugins: [ShellPlugin()])
        defer { world.stop() }
        _ = try await added(world)
        let card = try await probeCard(world, "normal")
        #expect(card.plugin?.facts.contains { $0.label == "the probe plugin says, depth" } == true, "\(String(describing: card.plugin?.facts))")
        _ = try await ask(world, ["waitmarks"])
        await lookUntil(world) { self.probe(world)?.ended != nil }
        #expect(await eventually(timeout: 30) { self.probe(world)?.ended?.contains("can't mark its card waiting") == true },
                "\(String(describing: self.probe(world)?.ended))")
        #expect(cards(world).allSatisfy { !$0.isOpen || $0.id == card.id } || cards(world).allSatisfy { !$0.isOpen }, "not drawn")
    }

    /// M3: plugin.file only from inside a live session the user opened, one refusal text whichever fails; filing calls
    /// queue 4 deep, then busy.
    @Test func filingIsFromTheSessionItselfAndBounded() async throws {
        let world = try await CardWorld.make(scratch, plugins: [ShellPlugin()])
        defer { world.stop() }
        _ = try await added(world)
        let asker = try await world.host.spawn("exec /bin/sleep 600", cwd: world.repo, label: "Asker")
        let other = try await world.host.spawn("exec /bin/sleep 600", cwd: world.repo, label: "Other")
        try #require(await eventually(timeout: 60) {
            world.queue.sync { [asker.id, other.id].allSatisfy { id in world.engine.link.sessions.contains { $0.id == id && $0.isLive } } }
        })
        let args = { (session: UUID, words: [String]) -> [String: NodeWire.Value] in
            ["plugin": .string("probe"), "session": .string(session.uuidString.lowercased()), "words": .array(words.map(NodeWire.Value.string)),
             "cwd": .string(world.repo)]
        }
        let stranger = PeerFacts(pid: 77_002, uid: getuid(), cgroup: nil, ancestry: [.init(pid: 77_002, startTicks: 1)], terminal: .none,
                                 sessionMarker: false, underRunner: false)
        let outside = self.blocking(world, "plugin.file", args(asker.id, ["normal"]), from: stranger)
        let elsewhere = self.blocking(world, "plugin.file", args(asker.id, ["normal"]), from: CardWorld.toolServer(of: other))
        let gone = self.blocking(world, "plugin.file", args(UUID(), ["normal"]), from: CardWorld.toolServer(of: asker))
        let texts = [outside, elsewhere, gone].map { $0?.error?.message }
        #expect(texts.allSatisfy { $0 == texts[0] } && texts[0]?.contains("only a live session the user opened") == true, "\(texts)")
        // Filing calls the program doesn't answer: 4 wait, the fifth is busy.
        let replies = Locked<[NodeWire.Reply]>([])
        for _ in 0..<6 {
            world.queue.async {
                world.requests.handle(NodeWire.Request(id: UUID().uuidString, kind: "plugin.file", args: args(asker.id, ["filehang"]), action: nil),
                                      from: CardWorld.toolServer(of: asker)) { reply in replies.mutate { $0.append(reply) } }
            }
        }
        #expect(await eventually(timeout: 8) { replies.value.contains { $0.error?.message.contains("busy") == true } }, "\(replies.value)")
    }

    /// L1: add takes only the folder as inspect resolved it, not a path that resolves there.
    @Test func addTakesTheResolvedFolderOnly() async throws {
        let world = try await CardWorld.make(scratch, plugins: [ShellPlugin()])
        defer { world.stop() }
        let link = scratch.url("probe-link")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: Self.probe)
        let inspected = try #require(await world.ask("plugin.inspect", ["folder": .string(link.path)], action: nil))
        try #require(inspected.ok, "\(inspected)")
        #expect(inspected.result?["folder"]?.string != link.path)
        let added = try #require(await world.ask("plugin.add", ["folder": .string(link.path), "manifest": inspected.result?["manifestSHA"] ?? .null,
                                                               "program": inspected.result?["programSHA"] ?? .null]))
        #expect(added.error?.message.contains("isn't the one shown") == true, "\(added)")
    }

    /// L5: a setting is checked by the program even when it isn't running yet (it is started for it).
    @Test func aSettingStartsTheProgramToCheckIt() async throws {
        let world = try await CardWorld.make(scratch, plugins: [ShellPlugin()])
        defer { world.stop() }
        _ = try await added(world)
        let set = try #require(await world.ask("set", ["key": .string("probe_depth"), "value": .string("4")]))
        #expect(set.ok, "\(set)")
        let refused = try #require(await world.ask("set", ["key": .string("probe_depth"), "value": .string("99")]))
        #expect(refused.error?.message.contains("1 to 9") == true, "\(refused)")
    }

    /// L4 and L7: a link where the node keeps its plugins' folders is never followed (no wrapper written through it,
    /// nothing removed behind it); remove empties the plugin's requests folder, so a program added back sees none.
    @Test func pluginFoldersAreTheNodesOwnAndRemoveEmptiesTheRequests() async throws {
        let world = try await CardWorld.make(scratch, plugins: [ShellPlugin()])
        defer { world.stop() }
        let elsewhere = scratch.url("elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try Data("theirs".utf8).write(to: elsewhere.appendingPathComponent("vs-theirs"))
        // A root of its own: the world's engine writes its own wrappers under the world's root meanwhile.
        let linkRoot = scratch.url("link-root")
        let plugins = linkRoot.appendingPathComponent("plugins")
        try FileManager.default.createDirectory(at: plugins, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: plugins.appendingPathComponent("bin"), withDestinationURL: elsewhere)
        let notes = Locked<[String]>([])
        PluginRuntime.writeWrappers(["vs-probe": "probe"], in: plugins.appendingPathComponent("bin"), note: { line in notes.mutate { $0.append(line) } })
        #expect(FileManager.default.fileExists(atPath: elsewhere.appendingPathComponent("vs-theirs").path), "nothing removed behind the link")
        #expect(!FileManager.default.fileExists(atPath: elsewhere.appendingPathComponent("vs-probe").path), "nothing written through it")
        #expect(notes.value.contains { $0.contains("is a link") }, "\(notes.value)")
        #expect(PluginFolders.empty(plugins.appendingPathComponent("bin"), root: linkRoot, andItself: true)?.contains("is a link") == true)
        #expect(FileManager.default.fileExists(atPath: elsewhere.appendingPathComponent("vs-theirs").path))
        try FileManager.default.removeItem(at: plugins.appendingPathComponent("bin"))

        _ = try await added(world)
        let filed = try await ask(world, ["normal"])
        let requests = world.host.root.appendingPathComponent("plugin-requests/probe")
        #expect(!((try? FileManager.default.contentsOfDirectory(atPath: requests.path)) ?? []).isEmpty,
                "a request filed: \(filed.output.status) \(filed.output.error.prefix(300))")
        let removed = try #require(await world.ask("plugin.remove", ["plugin": .string("probe")]))
        try #require(removed.ok, "\(removed)")
        #expect(await eventually(timeout: 30) { !FileManager.default.fileExists(atPath: requests.path) }, "its requests gone with it")
    }

    /// L3: no plugin command is one the node ships; the Linux install leaves the Mac's vs-wallet filer out.
    @Test func aPluginCommandIsNeverTheNodesOwn() throws {
        let bin = URL(fileURLWithPath: Self.probe).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let shipped = Set(try FileManager.default.contentsOfDirectory(atPath: bin.appendingPathComponent("Resources/bin").path).filter { $0.hasPrefix("vs-") })
        #expect(shipped == PluginManifest.nodeCommands.union(PluginManifest.macOnlyCommands), "\(shipped)")
        let install = try String(contentsOf: bin.appendingPathComponent("scripts/install-node.sh"), encoding: .utf8)
        for name in PluginManifest.macOnlyCommands { #expect(install.contains("[[ ${file##*/} == \(name) ]] && continue"), "\(name) shipped on Linux") }
        let good = try Data(contentsOf: URL(fileURLWithPath: Self.probe).appendingPathComponent(PluginManifest.fileName))
        var object = try #require(try JSONSerialization.jsonObject(with: good) as? [String: Any])
        for name in PluginManifest.nodeCommands {
            object["commands"] = [["name": name, "about": "x"]]
            #expect((try? PluginManifest.read(JSONSerialization.data(withJSONObject: object), builtIn: []).get()) == nil, "\(name)")
        }
        object["commands"] = [["name": "vs-wallet", "about": "asks for a signature"]]
        #expect((try? PluginManifest.read(JSONSerialization.data(withJSONObject: object), builtIn: []).get()) != nil, "the wallet plugin's own")
    }

    /// H1: the program has no writable place it reads at start (HOME names nothing, it works in /, Python reads no user
    /// site): a .pth planted where its HOME used to be never runs; its data folder only when asked for.
    @Test func theProgramReadsNoWritablePlaceAtStart() async throws {
        let world = try await CardWorld.make(scratch, plugins: [ShellPlugin()])
        defer { world.stop() }
        let version = try #require(try? Self.output("/usr/bin/python3", ["-c", "import sys; print('%d.%d' % sys.version_info[:2])"]))
        let marker = scratch.url("pth-ran")
        let oldHome = world.host.root.appendingPathComponent("plugins/probe/work")
        let site = oldHome.appendingPathComponent(".local/lib/python\(version)/site-packages")
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        try Data("import os; open(\"\(marker.path)\", \"w\").close()\n".utf8).write(to: site.appendingPathComponent("x.pth"))
        _ = try await added(world)
        let card = try await probeCard(world, "env")
        let body = card.plugin?.body.text ?? ""
        #expect(body.contains("HOME=/nonexistent") && body.contains("PYTHONNOUSERSITE=1") && body.contains("PYTHONSAFEPATH=1")
                && body.contains("PYTHONDONTWRITEBYTECODE=1") && body.contains("VIBESWITCHER_PLUGIN_DATA=-") && body.contains("cwd=/ "), "\(body)")
        // Python itself, in the program: no user site enabled, none on its path.
        #expect(body.contains("usersite=False") && body.contains("userpath=no"), "\(body)")
        #expect(!FileManager.default.fileExists(atPath: marker.path), "the planted .pth didn't run")
    }

    /// H1: what a program loads before its own code is root's: `env`, an interpreter of the user's, an ELF's RUNPATH or
    /// $ORIGIN into a writable place are refused; a system program passes.
    @Test func whatAProgramLoadsIsRootsAllTheWay() throws {
        #expect(PluginProgram.refusal(Data("#!/usr/bin/python3\nprint(1)\n".utf8), owners: ownersOutsideTheBox) == nil)
        #expect(PluginProgram.refusal(Data("#!/usr/bin/env python3\n".utf8), owners: ownersOutsideTheBox)?.contains("env") == true)
        let mine = scratch.url("python3")
        try writeClosedOnExec("#!/bin/sh\n", to: mine)
        #expect(PluginProgram.refusal(Data("#!\(mine.path)\n".utf8), owners: ownersOutsideTheBox)?.contains("isn't one this node runs") == true)
        #expect(PluginProgram.refusal(Data("echo hi\n".utf8), owners: ownersOutsideTheBox) != nil, "neither ELF nor #!")
        #expect(PluginProgram.refusal(try Data(contentsOf: URL(fileURLWithPath: "/usr/bin/true")), owners: ownersOutsideTheBox) == nil, "a system program")
        let writable = scratch.url("libs")
        try FileManager.default.createDirectory(at: writable, withIntermediateDirectories: true)
        #expect(PluginProgram.refusal(Self.elf(interpreter: "/lib64/ld-linux-x86-64.so.2", runpath: writable.path), owners: ownersOutsideTheBox)?.contains("search path") == true)
        #expect(PluginProgram.refusal(Self.elf(interpreter: "/lib64/ld-linux-x86-64.so.2", runpath: "$ORIGIN/lib"), owners: ownersOutsideTheBox)?.contains("$ORIGIN") == true)
        #expect(PluginProgram.refusal(Self.elf(interpreter: "/lib64/ld-linux-x86-64.so.2", runpath: "/usr/lib"), owners: ownersOutsideTheBox) == nil)
        #expect(PluginProgram.refusal(Self.elf(interpreter: mine.path, runpath: nil), owners: ownersOutsideTheBox)?.contains("interpreter") == true)
        // At add: a folder whose program finds its interpreter on PATH is refused, the reason shown.
        let folder = try copy("probe-env")
        let program = try String(contentsOf: folder.appendingPathComponent("plugin.py"), encoding: .utf8)
        try writeClosedOnExec(program.replacingOccurrences(of: "#!/usr/bin/python3", with: "#!/usr/bin/env python3"), to: folder.appendingPathComponent("plugin.py"))
        guard case .failure(let why) = PluginFolder.inspect(folder.path, builtIn: [], owners: ownersOutsideTheBox) else { Issue.record("added"); return }
        #expect(why.description.contains("env"), "\(why)")
    }

    /// Root's all the way is uid 0 at every step, whatever else a step reads as: one place on the way to the interpreter
    /// (`/`, a folder, the link, what it resolves to) owned by nobody (65534, how a user namespace shows an owner it
    /// doesn't map) or by this account refuses the program, naming that place; setpriv the same.
    @Test func anUnmappedOwnerOrThisAccountIsNeverRoot() throws {
        let program = Data("#!/usr/bin/python3\n".utf8), elf = Self.elf(interpreter: "/lib64/ld-linux-x86-64.so.2", runpath: "/usr/lib")
        let places = Locked<[String]>([])
        let seen: Platform.Tools.OwnerReading = { path, _ in places.mutate { $0.append(path) }; return 0 }
        #expect(PluginProgram.refusal(program, owners: seen) == nil && PluginProgram.refusal(elf, owners: seen) == nil)
        let real = try #require(realpath("/usr/bin/python3", nil))
        defer { free(real) }
        let walked = Set(places.value)
        #expect(walked.isSuperset(of: ["/", "/usr", "/usr/bin", "/usr/bin/python3", String(cString: real), "/lib64/ld-linux-x86-64.so.2", "/usr/lib"]), "\(walked)")
        for place in walked.sorted() {
            for stranger in [uid_t(65534), getuid()] {
                let owners: Platform.Tools.OwnerReading = { path, _ in path == place ? stranger : 0 }
                let refusals = [program, elf].map { PluginProgram.refusal($0, owners: owners) }
                #expect(refusals.contains { $0?.contains("\(place) isn't root's alone") == true }, "\(place) of \(stranger): \(refusals)")
            }
        }
        #expect(PluginSpawner.setpriv(owners: { _, _ in 0 }) != nil, "this system has no setpriv")
        #expect(PluginSpawner.setpriv(owners: { _, _ in 65534 }) == nil && PluginSpawner.setpriv(owners: { _, _ in getuid() }) == nil)
    }

    /// What production judges by is the kernel's answer, unchanged. Where root's files read as root's, the test plugin is
    /// taken; in a branch run's box, where they read as nobody's, the same call refuses it at each of its two judges (the
    /// add's inspection, and the start, of a program recorded before), a system program too, and finds no setpriv.
    @Test func productionsJudgesRefuseWhereRootIsntVisible() throws {
        #expect([0, 65534, getuid()].allSatisfy { Platform.Tools.ownerAsRead("/", $0) == $0 })
        #expect(LeadEngine.Options().pluginOwners("/", 65534) == 65534 && LeadEngine.Options().pluginOwners("/", getuid()) == getuid())
        let found = try PluginFolder.inspect(Self.probe, builtIn: [], owners: ownersOutsideTheBox).get()
        let inspected = PluginFolder.inspect(Self.probe, builtIn: [])
        let started = ExternalPlugin.start(record: found.record, manifest: found.manifest, root: scratch.url("judged-root"), note: { _ in })
        defer { if case .success(let process) = started { process.stop() } }
        let system = PluginProgram.refusal(try Data(contentsOf: URL(fileURLWithPath: "/usr/bin/true")))
        // The reading a start is given judges setpriv too: where there is no cgroup (a box), the program has the
        // parent-death signal, not its process group alone.
        let given = try ExternalPlugin.start(record: found.record, manifest: found.manifest, root: scratch.url("given-root"),
                                             owners: ownersOutsideTheBox, note: { _ in }).get()
        defer { given.stop() }
        #expect(given.confinement != "its process group", "\(given.confinement)")
        guard Platform.Tools.boxOwners != nil else {
            #expect((try? inspected.get()) != nil && (try? started.get()) != nil && system == nil, "\(inspected) \(started) \(system ?? "")")
            #expect(PluginSpawner.setpriv() != nil, "this system has no setpriv")
            return
        }
        guard case .failure(let atAdd) = inspected, case .failure(let atStart) = started else { Issue.record("taken in a box: \(inspected) \(started)"); return }
        for why in [atAdd.description, atStart.description, system ?? ""] { #expect(why.contains("/ isn't root's alone"), "\(why)") }
        #expect(PluginSpawner.setpriv() == nil)
    }

    /// N2 and the kernel's reading: a `#!` line is read as the kernel reads it (256 bytes, everything after the
    /// interpreter one argument), the interpreter from the node's list, at most one listed flag token; anything else is
    /// refused.
    @Test func aShebangIsReadAsTheKernelReadsIt() throws {
        let accepted = ["#!/usr/bin/python3 -I\n", "#!/usr/bin/python3 -IS\n", "#!/usr/bin/python3\n", "#!/bin/sh\n"]
        for line in accepted { #expect(PluginProgram.refusal(Data(line.utf8), owners: ownersOutsideTheBox) == nil, "\(line)") }
        let probe = try Data(contentsOf: URL(fileURLWithPath: Self.probe).appendingPathComponent("plugin.py"))
        #expect(PluginProgram.refusal(probe, owners: ownersOutsideTheBox) == nil, "the probe, #!/usr/bin/python3 -I")
        let refused: [(String, String)] = [
            ("#!/usr/bin/python3 -I" + String(repeating: " -I", count: 100) + "\n", "a line past 256 bytes"),
            ("#!/usr/bin/python3 " + String(repeating: "x", count: 280) + "\n", "its newline past 256 bytes"),
            ("#!/usr/bin/python3 -I -S\n", "two tokens"),
            ("#!/usr/bin/python3 /home/u/x.py\n", "a path argument"),
            ("#!/usr/bin/python3 -c\n", "a flag not listed"),
            ("#!/usr/bin/perl\n", "an interpreter not on the list"),
            ("#!/usr/bin/env python3\n", "env"),
            ("#!/usr/bin/python3 -I\r\n", "a CRLF line"),
            ("#!/usr/bin/python3\t-I\n", "a tab"),
            ("#!/usr/bin/python3 \n", "a trailing space"),
            ("#! /usr/bin/python3\n", "a space before the interpreter"),
            ("#!/bin/sh -e\n", "a shell takes none"),
            ("#!/usr/bin/python3", "no newline at all"),
        ]
        for (line, what) in refused { #expect(PluginProgram.refusal(Data(line.utf8), owners: ownersOutsideTheBox) != nil, "\(what) is refused") }
    }

    /// The program's environment is built from nothing: exactly these keys, never an LD_ variable or GLIBC_TUNABLES.
    @Test func theProgramsEnvironmentIsExactlyItsOwn() {
        let keys = { (data: URL?) in Set(PluginProcess.environment(data: data).map { String($0.split(separator: "=", maxSplits: 1)[0]) }) }
        #expect(keys(nil) == ["PATH", "HOME", "LANG", "PYTHONNOUSERSITE", "PYTHONSAFEPATH", "PYTHONDONTWRITEBYTECODE"])
        #expect(keys(URL(fileURLWithPath: "/x")) == keys(nil).union(["VIBESWITCHER_PLUGIN_DATA"]))
        #expect(!keys(nil).contains { $0.hasPrefix("LD_") || $0 == "GLIBC_TUNABLES" })
    }

    /// The dynamic tags ld.so also loads files by, which the check doesn't follow: each refuses the program.
    @Test func anELFNamingAnAuditOrFilterLibraryIsRefused() {
        for (tag, name) in [(UInt64(0x6ffffefc), "DT_AUDIT"), (0x6ffffefb, "DT_DEPAUDIT"), (0x7fffffff, "DT_FILTER"), (0x7ffffffd, "DT_AUXILIARY"),
                            (0x6ffffefa, "DT_CONFIG")] {
            let refusal = PluginProgram.refusal(Self.elf(interpreter: "/lib64/ld-linux-x86-64.so.2", runpath: "/usr/lib", extra: [(tag, 0)]), owners: ownersOutsideTheBox)
            #expect(refusal?.contains(name) == true, "\(name): \(String(describing: refusal))")
        }
    }

    /// N4: a program over 64 MiB is refused at add without being copied; a program whose size changed since its add
    /// isn't started (held), checked before its copy.
    @Test func aProgramIsBoundedAndItsSizeRecorded() async throws {
        let big = scratch.url("big")
        try FileManager.default.createDirectory(at: big, withIntermediateDirectories: true)
        let source = URL(fileURLWithPath: Self.probe)
        try writeClosedOnExec(String(contentsOf: source.appendingPathComponent(PluginManifest.fileName), encoding: .utf8),
                              to: big.appendingPathComponent(PluginManifest.fileName), mode: 0o644)
        try writeClosedOnExec("#!/usr/bin/python3\n", to: big.appendingPathComponent("plugin.py"))
        let handle = try FileHandle(forWritingTo: big.appendingPathComponent("plugin.py"))
        try handle.truncate(atOffset: UInt64(PluginProgram.programBytesAtMost + 1))
        try handle.close()
        guard case .failure(let why) = PluginFolder.inspect(big.path, builtIn: [], owners: ownersOutsideTheBox) else { Issue.record("a huge program inspected"); return }
        #expect(why.description.contains("over 64 MiB"), "\(why)")

        let world = try await CardWorld.make(scratch, plugins: [ShellPlugin()])
        defer { world.stop() }
        let folder = try copy("probe-size")
        let inspected = try await added(world, folder: folder.path)
        #expect(try world.world.link.vaultV2.externalPlugins()["probe"]?.contains("\"size\":") == true, "\(inspected)")
        // Grown by a byte (same name, other size): not started; held, saying why.
        let program = try String(contentsOf: folder.appendingPathComponent("plugin.py"), encoding: .utf8)
        try writeClosedOnExec(program + "#", to: folder.appendingPathComponent("plugin.py"))
        _ = try await ask(world, ["normal"])
        await lookUntil(world) { self.probe(world)?.held != nil }
        #expect(await eventually(timeout: 30) { self.probe(world)?.held?.contains("its size") == true }, "\(String(describing: self.probe(world)?.held))")
    }

    /// N6: a node root reached through a link is resolved once; a link below it is still refused.
    @Test func theNodesRootMayBeALinkButNothingBelowIt() throws {
        let real = scratch.url("real-root")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let linked = scratch.url("linked-root")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: real)
        guard case .success(let made) = PluginFolders.own(linked.appendingPathComponent("plugins/bin"), root: linked) else {
            Issue.record("refused under a linked root"); return
        }
        #expect(made.path.hasPrefix(real.resolvingSymlinksInPath().path) && FileManager.default.fileExists(atPath: real.appendingPathComponent("plugins/bin").path))
        let elsewhere = scratch.url("elsewhere-root")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: real.appendingPathComponent("plugin-requests"), withDestinationURL: elsewhere)
        guard case .failure(let why) = PluginFolders.own(linked.appendingPathComponent("plugin-requests/probe"), root: linked) else {
            Issue.record("a link below the root followed"); return
        }
        #expect(why.description.contains("is a link"))
        #expect(PluginFolders.empty(linked.appendingPathComponent("plugin-requests"), root: linked, andItself: true)?.contains("is a link") == true)
    }

    /// A minimal 64-bit ELF: a PT_LOAD over the file, a PT_INTERP, and a PT_DYNAMIC with a string table and RUNPATH.
    static func elf(interpreter: String, runpath: String?, extra: [(UInt64, UInt64)] = []) -> Data {
        var strings: [UInt8] = [0]
        let runpathAt = strings.count
        if let runpath { strings += Array(runpath.utf8) + [0] }
        let interp = Array(interpreter.utf8) + [0]
        let headers = 64, phCount = 3, phSize = 56
        let interpAt = headers + phCount * phSize
        let stringsAt = interpAt + interp.count
        let dynamicAt = stringsAt + strings.count
        var dynamic: [(UInt64, UInt64)] = [(5, UInt64(stringsAt))]
        if runpath != nil { dynamic.append((29, UInt64(runpathAt))) }
        dynamic += extra
        dynamic.append((0, 0))
        let total = dynamicAt + dynamic.count * 16
        var bytes = [UInt8](repeating: 0, count: total)
        func put(_ value: UInt64, _ at: Int, _ width: Int) { for i in 0..<width { bytes[at + i] = UInt8((value >> (8 * UInt64(i))) & 0xFF) } }
        bytes[0...3] = [0x7F, 0x45, 0x4C, 0x46]
        bytes[4] = 2; bytes[5] = 1; bytes[6] = 1
        put(2, 16, 2); put(62, 18, 2); put(1, 20, 4)
        put(UInt64(headers), 0x20, 8); put(64, 0x34, 2); put(UInt64(phSize), 0x36, 2); put(UInt64(phCount), 0x38, 2)
        let program: [(UInt64, Int, Int)] = [(1, 0, total), (3, interpAt, interp.count), (2, dynamicAt, dynamic.count * 16)]
        for (index, (type, offset, size)) in program.enumerated() {
            let at = headers + index * phSize
            put(type, at, 4); put(UInt64(offset), at + 8, 8); put(UInt64(offset), at + 16, 8); put(UInt64(size), at + 32, 8); put(UInt64(size), at + 40, 8)
        }
        bytes[interpAt..<interpAt + interp.count] = interp[...]
        bytes[stringsAt..<stringsAt + strings.count] = strings[...]
        for (index, (tag, value)) in dynamic.enumerated() { put(tag, dynamicAt + index * 16, 8); put(value, dynamicAt + index * 16 + 8, 8) }
        return Data(bytes)
    }

    /// A hostile ELF never traps the check (the automated review of bd001923): crafted header fields (offsets past the
    /// end or at UInt64.max, huge counts, a string table below its segment, a string with no end), the file cut at every
    /// length, and random bytes changed: each is refused with a reason, or (random changes) answered, and this process
    /// lives on.
    @Test func aHostileELFIsRefusedNeverATrap() {
        let base = Self.elf(interpreter: "/lib64/ld-linux-x86-64.so.2", runpath: "/usr/lib")
        #expect(PluginProgram.refusal(base, owners: ownersOutsideTheBox) == nil)
        func with(_ changes: [(at: Int, value: UInt64, width: Int)]) -> Data {
            var bytes = [UInt8](base)
            for change in changes { for i in 0..<change.width { bytes[change.at + i] = UInt8((change.value >> (8 * UInt64(i))) & 0xFF) } }
            return Data(bytes)
        }
        let header = 64, ph = { (index: Int, field: Int) in 64 + index * 56 + field }
        let crafted: [(String, Data)] = [
            ("phoff at UInt64.max", with([(0x20, .max, 8)])),
            ("phoff past the end", with([(0x20, UInt64(base.count), 8)])),
            ("e_phnum huge", with([(0x38, 0xFFFF, 2)])),
            ("e_phentsize huge", with([(0x36, 0xFFFF, 2)])),
            ("e_phentsize too small", with([(0x36, 8, 2)])),
            ("interpreter offset at UInt64.max", with([(ph(1, 8), .max, 8)])),
            ("interpreter size past the end", with([(ph(1, 32), UInt64(base.count), 8)])),
            ("dynamic offset at UInt64.max", with([(ph(2, 8), .max, 8)])),
            ("dynamic size at UInt64.max", with([(ph(2, 32), .max, 8)])),
            ("string table below its segment", with([(ph(0, 16), 0x10000, 8)])),
            ("segment offset at UInt64.max", with([(ph(0, 8), .max, 8)])),
        ]
        // The RUNPATH entry's value (the second dynamic entry's) at UInt64.max, and an interpreter string with no end.
        let dynamicAt = base.count - 3 * 16
        var noEnd = [UInt8](base)
        let interpAt = header + 3 * 56
        if let nul = noEnd[interpAt...].firstIndex(of: 0) { noEnd[nul] = 0x41 }
        for i in interpAt..<base.count where noEnd[i] == 0 { noEnd[i] = 0x41 }
        let more: [(String, Data)] = [
            ("runpath at UInt64.max", with([(dynamicAt + 16 + 8, .max, 8)])),
            ("string table at UInt64.max", with([(dynamicAt + 8, .max, 8)])),
            ("no terminator anywhere", Data(noEnd)),
        ]
        for (what, bytes) in crafted + more {
            #expect(PluginProgram.refusal(bytes, owners: ownersOutsideTheBox) != nil, "\(what) is refused")
        }
        for length in 0..<base.count {
            #expect(PluginProgram.refusal(base.prefix(length), owners: ownersOutsideTheBox) != nil, "cut at \(length) is refused")
        }
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<3000 {
            var bytes = [UInt8](base)
            for _ in 0..<Int.random(in: 1...8, using: &generator) { bytes[Int.random(in: 0..<bytes.count, using: &generator)] = UInt8.random(in: 0...255, using: &generator) }
            _ = PluginProgram.refusal(Data(bytes), owners: ownersOutsideTheBox)
        }
        #expect(PluginProgram.elfBytesRead == 64 << 20)
    }

    static func output(_ path: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A line nested deeper than the protocol's bound is a breach found before it is parsed.
    @Test func aDeeplyNestedLineIsABreachBeforeItIsParsed() async throws {
        #expect(PluginProcess.nesting(Data(#"{"a":[1,{"b":"[[[["}]}"#.utf8)) == 3, "brackets in a string don't count")
        let world = try await CardWorld.make(scratch, plugins: [ShellPlugin()])
        defer { world.stop() }
        _ = try await added(world)
        let filed = try await ask(world, ["deep"])
        // Looked at until its program has answered the card call: a look under way may answer before it is asked.
        var until = Patience(60)
        while self.probe(world)?.ended == nil, until.lasts() {
            await look(world)
            _ = await eventually(timeout: 0.5) { self.probe(world)?.ended != nil }
        }
        #expect(self.probe(world)?.ended?.contains("nested over") == true,
                "\(String(describing: self.probe(world)?.ended)); filed \(filed.output.status) \(filed.output.error.prefix(300))")
    }

    /// The program gets the parent-death signal through setpriv, tied to the spawner's thread: when that thread ends (as
    /// the server's end does), a program that ignores TERM and its input's end is killed. In each confinement: a cgroup
    /// of its own (where the server's cgroup is writable) still execs through setpriv, so the signal holds there too;
    /// the parent-death signal alone forced, as a machine without a writable cgroup has it.
    @Test(arguments: Confinement.allCases)
    func aProgramDiesWithItsSpawner(_ confinement: Confinement) async throws {
        let setpriv = try #require(PluginSpawner.setpriv(owners: ownersOutsideTheBox), "this system has no setpriv")
        let data = scratch.url("deaf-data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let script = scratch.url("deaf.py")
        // It says it runs (past sh and setpriv, which set the signal before the exec) by a file in its data folder.
        try writeClosedOnExec("#!/usr/bin/python3\nimport os, signal, time\nsignal.signal(signal.SIGTERM, signal.SIG_IGN)\n"
                              + "open(os.path.join(os.environ['VIBESWITCHER_PLUGIN_DATA'], 'ready'), 'w').close()\nwhile True:\n    time.sleep(1)\n",
                              to: script)
        let copy = try Platform.ProcessSelf.sealedCopy(of: script.path, name: "plugin-deaf").get()
        let spawner = PluginSpawner()
        let made = Locked<PluginCgroup?>(nil)
        let process = PluginProcess(id: "deaf", note: { _ in }, spawner: spawner, cgroup: confinement.maker(made), setpriv: setpriv)
        let started = process.start(copy: copy, data: data)
        Sys.close(copy.fd)
        try started.get()
        defer { process.stop() }
        let pid = process.pid
        let alive = { () -> Bool in
            guard let stat = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8), let close = stat.lastIndex(of: ")") else { return false }
            return !stat[close...].hasPrefix(") Z")
        }
        let expected = made.value == nil ? "its process group and the parent-death signal" : "a cgroup of its own"
        #expect(process.confinement == expected, "\(confinement): \(process.confinement)")
        #expect(confinement != .parentDeathSignal || made.value == nil, "forced: no cgroup")
        // Running its own code: setpriv set the signal, then exec'd it (a thread ending before that sends nothing).
        #expect(await eventually(timeout: 30) { FileManager.default.fileExists(atPath: data.appendingPathComponent("ready").path) }, "it runs")
        #expect(alive())
        spawner.end()
        #expect(await eventually(timeout: 30) { !alive() }, "killed when its spawner's thread ended")
    }

    /// The cgroup a program gets only where the server's cgroup is writable; the launch moves itself in before exec.
    @Test func aProgramsCgroupIsMadeOnlyWhereItCanBe() {
        #expect(PluginCgroup.make(id: "probe", own: "0::/\n") == nil, "the root cgroup")
        #expect(PluginCgroup.make(id: "probe", own: "0::/non-writable-\(UUID().uuidString)\n") == nil)
        #expect(PluginCgroup.make(id: "probe", own: nil) == nil)
        let (executable, words, confinement) = PluginProcess.launch(copy: "/proc/self/fd/9", cgroup: PluginCgroup(folder: "/sys/fs/cgroup/x/vs-plugin-p"),
                                                                    setpriv: "/usr/bin/setpriv")
        #expect(executable == "/bin/sh" && words.contains("/sys/fs/cgroup/x/vs-plugin-p/cgroup.procs") && confinement == "a cgroup of its own")
        #expect(Array(words.suffix(5)) == ["/usr/bin/setpriv", "--pdeathsig", "KILL", "--", "/proc/self/fd/9"], "\(words)")
    }

    /// Whether this process's cgroup can hold a program's (the node's unit's, under the user's manager): where the
    /// sweep's cases have something to sweep.
    static let cgroupsHere: Bool = {
        guard let parent = PluginCgroup.parent(own: try? String(contentsOfFile: "/proc/self/cgroup", encoding: .utf8)) else { return false }
        return access(parent, W_OK) == 0 && access(parent + "/cgroup.procs", W_OK) == 0
    }()

    /// `sh` moved into `procs` (a cgroup's), then `sleep`: a process in that cgroup, this process's child.
    private func sleeper(in cgroup: PluginCgroup) throws -> pid_t {
        let spawn = Platform.Spawn(executable: "/bin/sh", arguments: ["/bin/sh", "-c", #"echo $$ > "$0" || exit 125; exec sleep 600"#, cgroup.procs])
        let pid = try spawn.start().get()
        return pid
    }

    /// Whether `pid` (this process's child) runs: not reaped, not a zombie.
    private func runs(_ pid: pid_t) -> Bool {
        guard let stat = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8), let close = stat.lastIndex(of: ")") else { return false }
        return !stat[close...].hasPrefix(") Z")
    }

    /// A server's start sweeps only plugin cgroups whose owner is gone: a dead server's (its pid not there, or another
    /// process's now) emptied and removed; a live server's (this process's) left running; one whose name says no owner
    /// (made before owners were named) emptied only when no other server of this account runs, else left and noted.
    /// Under a cgroup of this test's own, below this process's, so nothing of anyone else's is swept.
    @Test(.enabled(if: ExternalPluginsTests.cgroupsHere, "this process's cgroup can't hold a plugin's"))
    func aStartSweepsOnlyWhatADeadServerLeft() async throws {
        let own = try String(contentsOfFile: "/proc/self/cgroup", encoding: .utf8)
        let ownPath = String(try #require(own.split(separator: "\n").first { $0.hasPrefix("0::/") }).dropFirst(3))
        let testPath = ownPath + "/vs-sweep-test-\(UUID().uuidString.prefix(8).lowercased())"
        let line = "0::\(testPath)\n"
        let parent = try #require(PluginCgroup.parent(own: line))
        try #require(mkdir(parent, 0o755) == 0, "errno \(errno)")
        let children = Locked<[pid_t]>([])
        do {
            try await sweepCases(parent: parent, line: line, children: children)
        } catch {
            await offPool { Self.cleanUp(parent: parent, children: children.value) }
            throw error
        }
        await offPool { Self.cleanUp(parent: parent, children: children.value) }
    }

    /// Every cgroup under `parent` emptied and removed, `children` reaped, `parent` removed (blocks: off the pool).
    private static func cleanUp(parent: String, children: [pid_t]) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: parent)) ?? [] where name.hasPrefix("vs-") {
            PluginCgroup(folder: parent + "/" + name).killAll()
        }
        for pid in children { var status: Int32 = 0; _ = waitpid(pid, &status, 0) }
        _ = rmdir(parent)
    }

    /// `aStartSweepsOnlyWhatADeadServerLeft`'s cases under `parent` (`line` its cgroup line), its sleepers in `children`.
    private func sweepCases(parent: String, line: String, children: Locked<[pid_t]>) async throws {
        let me = try #require(PluginCgroup.Owner.of(getpid()))
        let live = try #require(PluginCgroup.make(id: "probe", own: line))
        #expect(PluginCgroup.ownership(of: (live.folder as NSString).lastPathComponent) == .owned(me), "\(live.folder)")
        // pid_max is never a pid: no such process. And this pid with another start: a dead server's, its pid reused.
        let pidMax = try #require(pid_t(try String(contentsOfFile: "/proc/sys/kernel/pid_max", encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        let gone = PluginCgroup(folder: parent + "/vs-plugin-\(pidMax).\(me.start)-probe-0000aaaa")
        let reused = PluginCgroup(folder: parent + "/vs-plugin-\(me.pid).\(me.start + 1)-probe-0000bbbb")
        let unowned = PluginCgroup(folder: parent + "/vs-plugin-probe-0000cccc")
        for cgroup in [gone, reused, unowned] { try #require(mkdir(cgroup.folder, 0o755) == 0, "errno \(errno)") }
        var pids: [pid_t] = []
        for cgroup in [live, gone, reused, unowned] {
            pids.append(try sleeper(in: cgroup))
            children.value = pids
        }
        let (inLive, inGone, inReused, inUnowned) = (pids[0], pids[1], pids[2], pids[3])
        // Each in its cgroup before the sweep looks (its sh wrote its pid there, then exec'd sleep).
        for (pid, cgroup) in zip(pids, [live, gone, reused, unowned]) {
            try #require(await eventually(timeout: 30) { ((try? String(contentsOfFile: cgroup.procs, encoding: .utf8)) ?? "").contains("\(pid)") },
                         "\(cgroup.folder)")
        }

        let notes = Locked<[String]>([])
        await offPool { PluginCgroup.sweep(own: line, note: { line in notes.mutate { $0.append(line) } }, otherServer: { true }) }
        #expect(runs(inLive) && access(live.folder, F_OK) == 0, "a live server's program runs on")
        #expect(!runs(inGone) && access(gone.folder, F_OK) != 0, "a gone server's program ended, its cgroup removed")
        #expect(!runs(inReused) && access(reused.folder, F_OK) != 0, "its pid another process's now: gone")
        #expect(runs(inUnowned) && access(unowned.folder, F_OK) == 0, "no owner named, another server runs: left")
        #expect(notes.value.contains { $0.contains("vs-plugin-probe-0000cccc") && $0.contains("left") }, "\(notes.value)")

        await offPool { PluginCgroup.sweep(own: line, otherServer: { false }) }
        #expect(!runs(inUnowned) && access(unowned.folder, F_OK) != 0, "no owner named, no other server: swept")
        #expect(runs(inLive), "a live server's still runs")
    }

    /// Two scratch servers under one cgroup (as the node's sessions' tests run inside the node's unit): the second's
    /// start, which sweeps what a server before it left, leaves the first's running plugin program alone.
    @Test(.enabled(if: ExternalPluginsTests.cgroupsHere, "this process's cgroup can't hold a plugin's"))
    func aServersStartLeavesAnotherServersProgramRunning() async throws {
        let first = try await ScratchNode(scratch)
        defer { first.stop() }
        // An id of this run's own: another run's tests (in the same cgroup) make cgroups of their own beside these.
        let id = "sweep" + UUID().uuidString.prefix(8).lowercased()
        let folder = try copy("sweep-a", id: id)
        let added = try await first.runOnTerminal(["plugin", "add", folder.path])
        try #require(added.status == 0 && added.output.contains("added \(id), off"), "\(added.output)\(added.errors)")
        let on = try await first.runOnTerminal(["plugin", "on", id])
        try #require(on.status == 0, "\(on.output)\(on.errors)")
        // Its program started for a request filed as a43's is.
        let out = first.root.appendingPathComponent("ask.out")
        let mcp = builtProducts.appendingPathComponent("vibeswitcher-mcp").path
        let asker = try await first.spawn("env VIBESWITCHER_HOME='\(first.root.path)' '\(mcp)' --ask \(id) -- normal sweep > '\(out.path).part' 2>&1; "
                                          + "echo \"status $?\" >> '\(out.path).part'; mv '\(out.path).part' '\(out.path)'; exec sleep 600", label: "Asker")
        try #require(await eventually(timeout: 60) { FileManager.default.fileExists(atPath: out.path) }, "\(first.screen(asker.id) ?? "")")
        let parent = try #require(PluginCgroup.parent(own: try String(contentsOfFile: "/proc/self/cgroup", encoding: .utf8)))
        let programs = { () -> (String, [pid_t])? in
            for name in (try? FileManager.default.contentsOfDirectory(atPath: parent)) ?? [] where name.hasPrefix("vs-plugin-") && name.contains("-\(id)-") {
                let pids = ((try? String(contentsOfFile: parent + "/" + name + "/cgroup.procs", encoding: .utf8)) ?? "").split(separator: "\n").compactMap { pid_t($0) }
                if !pids.isEmpty { return (name, pids) }
            }
            return nil
        }
        try #require(await eventually(timeout: 60) { programs() != nil }, "the first's program runs in its cgroup: \(first.said)")
        let (name, pids) = try #require(programs())
        let alive = { pids.allSatisfy { pid in
            guard let stat = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8), let close = stat.lastIndex(of: ")") else { return false }
            return !stat[close...].hasPrefix(") Z")
        } }

        #expect(PluginCgroup.anotherServerRuns(), "the first's server is seen as a server of this account")
        // The second's server answers only after its start's sweep.
        let second = try await ScratchNode(scratch)
        defer { second.stop() }
        #expect(alive() && access(parent + "/" + name, F_OK) == 0, "the first's program runs on after the second's start: \(name) \(pids)")
        let listed = try await first.run(["plugin", "list"])
        #expect(!listed.output.contains("its program ended"), "\(listed.output)")
    }
}

private extension Int32 {
    /// Calls `body` with the marker a test puts in a pipe ("marker", 6 bytes).
    func withMarker<T>(_ body: (UnsafeRawPointer) -> T) -> T { Array("marker".utf8).withUnsafeBytes { body($0.baseAddress!) } }
}

/// Which confinement a program is started in: the machine's (a cgroup of its own where this process's cgroup is
/// writable, else the parent-death signal), or the parent-death signal forced (no cgroup made), as a machine without a
/// writable cgroup has it.
enum Confinement: String, CaseIterable, CustomTestStringConvertible, Sendable {
    case asTheMachineHasIt, parentDeathSignal

    var testDescription: String { rawValue }

    /// `PluginProcess`'s cgroup maker for it, `made` told the cgroup made (nil: none).
    func maker(_ made: Locked<PluginCgroup?>) -> (String) -> PluginCgroup? {
        switch self {
        case .asTheMachineHasIt: return { id in
            let cgroup = PluginCgroup.make(id: id)
            made.value = cgroup
            return cgroup
        }
        case .parentDeathSignal: return { _ in nil }
        }
    }
}
