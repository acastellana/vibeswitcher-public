import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode

/// The room watch (the engine plan's E7; the app's `watchRoom` and `lookAtRoom`): a lead refused for the machine's room
/// or load is told once there's room again, as the witness. Its waits and the sleep ledger are read on the engine's
/// reads queue, never its own. On an engine whose link reaches no host (none is needed: the waits are files under the
/// root, and a project with no lead running holds what's told), so the Mac's core job runs it too.
@Suite(.timeLimit(.minutes(2)))
struct RoomWatchTests {
    private let scratch = Scratch()

    /// A link to no host: its dialer never connects, so the link's list is empty.
    private struct NoHost: HostDialer {
        func connect(queue: DispatchQueue, patience: TimeInterval) throws -> HostConnection { throw HostLink.Failure("no host in this test") }
    }

    final class Reads: @unchecked Sendable {
        private let lock = NSLock()
        private var onEngine: [Bool] = []
        func read(onEngine: Bool) -> Bool {
            lock.withLock { self.onEngine.append(onEngine) }
            return true
        }
        var all: [Bool] { lock.withLock { onEngine } }
    }

    /// An engine on its own root and queue, its link reaching no host; `onEngine` says whether the caller runs on its
    /// queue.
    private func engine(_ name: String) throws -> (engine: LeadEngine, root: URL, queue: DispatchQueue, onEngine: () -> Bool) {
        let root = scratch.url(name).appendingPathComponent(".vibeswitcher", isDirectory: true).standardizedFileURL
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let queue = DispatchQueue(label: "room-watch-tests.engine")
        let key = DispatchSpecificKey<Bool>()
        queue.setSpecific(key: key, value: true)
        let link = HostLink(dialer: NoHost(), root: root, queue: queue)
        let engine = LeadEngine(root: root, nodeRoot: nil, link: link, clock: nil)
        return (engine, root, queue, { DispatchQueue.getSpecific(key: key) == true })
    }

    @Test func nodeReadingUsesTheGatesSampleAndEffectiveLimits() async throws {
        let (engine, root, queue, _) = try engine("reading")
        let limits = MacLimits(maxSessions: 12, loadThreshold: 1)
        try limits.save(to: root.appendingPathComponent(MacLimits.fileName))
        let boost = BoostState(on: true, why: "test", limits: BoostLimits(loadThreshold: 3, maxSessions: 2))
        try boost.save(to: root.appendingPathComponent("boost.json"))
        queue.sync {
            engine.room.averages = { .init(one: 1, five: 5.2) }
            engine.room.memory = { nil }
            engine.room.heavyLock = { nil }
        }
        engine.watchRoom()
        #expect(await eventually { queue.sync { engine.room.reading != nil } })
        let requests = Requests(link: engine.link, sessions: nil, rule: VoiceRule(mode: .weaker, scopes: [], uid: getuid(), says: "test"),
                                root: root, hostSocket: "/nonexistent/host.sock", commit: "test", hostPID: 1)
        requests.engine = engine
        let status = queue.sync { requests.statusValue(forPage: true) }
        let value = try #require(NodeStatusStore.value(status: status, web: NodeStatusStore.webOff)["room"])
        #expect(WireSchema.check(value, as: "node.room", strict: true) == nil)
        #expect(value["load"] == .string("5.2"))
        #expect(value["minutes"] == .int(5))
        #expect(value["loadLimit"] == .string("3.0"))
        #expect(value["sessionLimit"] == .int(12))
        #expect(value["raised"]?.array?.contains(.string("load")) == true)
        #expect(value["raised"]?.array?.contains(.string("sessions")) == false)
        #expect(value["holds"] == .array([.string("load")]))
        for field in ["pressure", "swap", "slots", "sessions", "projects"] { #expect(value[field] == .null) }
    }

    @Test func nodeReadingCountsTeamProjectsAndDistinguishesWorkerAndBuildHolds() {
        var (mac, projects) = RoomWatch.census([
            ("Worker: first", "/a/site/.vibeswitcher/worktrees/first", true),
            ("Verifier: first", "/a/site/.vibeswitcher/worktrees/first", true),
            ("Worker: second", "/b/site/.vibeswitcher/worktrees/second", true),
            ("Lead · third", "/c/app", true), ("Worker: ended", "/d/app", false), (nil, "/e/app", true)
        ])
        mac.judge(MacLoad.room(.init(one: 8, five: 6), teamSessions: mac.sessions, slotsHeld: 2))
        mac.memory = MacMemory(pressure: .warning, swapOutRate: 51)
        let limits = MacLimits(maxSessions: 3, loadThreshold: 8, heavySlots: 1)
        let value = RoomWatch.value(mac, projects: projects, slots: 2, normal: limits, limits: limits, slotOverride: 2)
        #expect(value["sessions"] == .int(3))
        #expect(value["projects"] == .int(2))
        #expect(value["minutes"] == .int(1))
        #expect(value["slots"] == .int(2))
        #expect(value["slotLimit"] == .int(2))
        #expect(value["holds"] == .array(["sessions", "pressure", "swap", "slots"].map(NodeWire.Value.string)))
        mac.judge(nil)
        #expect(RoomWatch.value(mac, projects: 2, slots: 0, normal: limits, limits: limits, slotOverride: nil)["holds"]?.array?.first == .string("loadUnknown"))
    }

    /// The memory still to be had and all of it (the Network page, 2026-11-29): in bytes when read, left out when not,
    /// and never more free than there is; no hold comes of it.
    @Test func nodeReadingCarriesTheMemoryFreeAndItsTotalWhenRead() {
        var (mac, _) = RoomWatch.census([])
        mac.judge(MacLoad.room(.init(one: 1, five: 1), teamSessions: 0, slotsHeld: 0))
        let limits = MacLimits(maxSessions: 3, loadThreshold: 8, heavySlots: 1)
        mac.memory = MacMemory(available: 12 * 1_073_741_824, total: 32 * 1_073_741_824)
        let value = RoomWatch.value(mac, projects: 0, slots: 0, normal: limits, limits: limits, slotOverride: nil)
        #expect(WireSchema.check(value, as: "node.room", strict: true) == nil)
        #expect(value["memoryFree"] == .int(12 * 1_073_741_824))
        #expect(value["memoryTotal"] == .int(32 * 1_073_741_824))
        #expect(value["holds"] == .array([]))
        mac.memory = MacMemory(available: 40, total: 32)
        #expect(RoomWatch.value(mac, projects: 0, slots: 0, normal: limits, limits: limits, slotOverride: nil)["memoryFree"] == .int(32))
        mac.memory = MacMemory(pressure: .normal)
        let unread = RoomWatch.value(mac, projects: 0, slots: 0, normal: limits, limits: limits, slotOverride: nil)
        #expect(unread["memoryFree"] == nil && unread["memoryTotal"] == nil)
        #expect(WireSchema.check(unread, as: "node.room", strict: true) == nil)
    }

    /// The app's `RoomWatchTests` case: the sleep ledger is read off the engine's queue, and a pending sleep recovery's
    /// wait outlives the 12-hour expiry while it's held.
    @Test func roomWatchReadsSleepRecoveryOffTheEngineQueueAndKeepsAnExpiredPendingWait() async throws {
        let (engine, root, queue, onEngine) = try engine("room-watch")
        let reads = Reads()
        var waits = LeadWitness.RoomWaits(folder: root.appendingPathComponent("room-waits"))
        waits.pendingSleep = { _ in reads.read(onEngine: onEngine()) }
        waits.record(root: root.deletingLastPathComponent().appendingPathComponent("project").path, what: LeadSleepRecovery.retryWait, need: 0,
                     auto: true, now: Date() - LeadWitness.RoomWaits.expiry - 1)
        queue.sync { engine.room.averages = { MacLoad.Averages(one: 10000, five: 10000) } }
        engine.watchRoom(waits)
        for _ in 0..<2 {
            queue.sync {
                #expect(onEngine())
                engine.lookAtRoom(limits: MacLimits(maxSessions: 6))
            }
        }
        // Waits on the injected reader's calls, not a wall-clock delay.
        #expect(await eventually(timeout: 60) { reads.all.count == 2 })
        #expect(reads.all == [false, false])
        #expect(waits.waits().count == 1, "A pending sleep recovery survives the 12-hour expiry while held")
    }

    /// A lead's start_worker refused for room: nothing while the machine is loaded; once the limits are met, one message
    /// from the witness for the project's lead (held here: no lead runs), naming what was refused; none at the next look.
    @Test func aLeadRefusedForRoomIsToldOnceWhenThereIsRoom() async throws {
        let (engine, root, queue, _) = try engine("room-told")
        let project = root.deletingLastPathComponent().appendingPathComponent("project").path
        let waits = LeadWitness.RoomWaits(folder: root.appendingPathComponent("room-waits"))
        // A merge's wait, which the load holds (main's 8d7a5d40: starts and audits wait on memory and mac_max_sessions,
        // merges alone on the load).
        waits.record(root: project, what: "merge(parser)", need: 0)
        queue.sync {
            engine.room.averages = { MacLoad.Averages(one: 10000, five: 10000) }
            engine.room.memory = { nil }
        }
        engine.watchRoom(waits)
        func held() -> [LeadStore.Held] { queue.sync { engine.leads.held[NodeIds.project(root: project)] ?? [] } }
        func drained() async { await offPool { for _ in 0..<3 { engine.reads.queue.sync {}; queue.sync {} } } }

        // Loaded: no room.
        queue.sync { engine.lookAtRoom(limits: MacLimits(maxSessions: 6)) }
        await drained()
        #expect(held().isEmpty)
        #expect(waits.waits().count == 1)

        // Room: one message, as the witness.
        queue.sync { engine.room.averages = { MacLoad.Averages(one: 0, five: 0) } }
        queue.sync { engine.lookAtRoom(limits: MacLimits(maxSessions: 6)) }
        #expect(await eventually(timeout: 60) { !held().isEmpty })
        let told = held()
        #expect(told.count == 1, "\(told)")
        #expect(told.first?.from == .system("witness"))
        #expect(told.first?.text.contains("room again for what was refused: merge(parser)") == true, "\(told)")
        #expect(waits.waits().isEmpty)

        // The next look tells nothing more.
        queue.sync { engine.lookAtRoom(limits: MacLimits(maxSessions: 6)) }
        await drained()
        #expect(held().count == 1)

        // A start's wait, the memory calm and room for it: still kept while the host hasn't listed its sessions (this
        // link has no host), whose empty list says nothing of the team sessions (`sessionsKnown`, main's 8d7a5d40).
        waits.record(root: project, what: "start_worker(parser)", need: 1)
        queue.sync { engine.room.memory = { MacMemory(pressure: .normal, swapOutRate: 0) } }
        queue.sync { engine.lookAtRoom(limits: MacLimits(maxSessions: 6)) }
        await drained()
        #expect(held().count == 1)
        #expect(waits.waits().count == 1)
    }
}
