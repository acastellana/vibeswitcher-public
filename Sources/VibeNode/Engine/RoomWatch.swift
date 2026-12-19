import Foundation
import VibeCore

/// The room watch (the engine plan's E7; the app's `watchRoom` and `lookAtRoom`, `LeadController.swift` 1698-1717):
/// a lead whose `start_worker`, audit, merge or `auto_advance` was refused for the machine's room or load (its tool
/// server records the wait under the node's root, `LeadWitness.RoomWaits`) is told once there's room again, as the
/// lead's instructions promise (`LeadWorkflow.swift:1116`): one message a project, as the witness, whichever project's
/// sessions ended to make it. A 60 s client on the engine's clock, the engine plan's one timer besides the refresh and
/// the scan; the waits, the sleep ledger and the memory are read on `reads`, never the engine's queue.
extension LeadEngine: RoomLeads {
    /// Looks once a minute from now on for leads refused for the room or load that have room now. `waits`: the node's
    /// (`<root>/room-waits`, where the leads' tool servers record them) by default. From any thread.
    public func watchRoom() { watchRoom(LeadWitness.RoomWaits(folder: root.appendingPathComponent("room-waits", isDirectory: true))) }

    func watchRoom(_ waits: LeadWitness.RoomWaits) {
        queue.async { [self] in
            room.start(waits)
            room.look(checkWaits: false)
            // The settings' watches look on the same minute (`SettingsWatch.swift`): the policy, then boost, then the room.
            let files = settingsFiles
            policyWatch = LeadWitness.PolicyWatch(read: { WorkingPolicy.load(from: files.policy) }, file: files.policyTold)
            roomTimer = clock?.every(60) { [weak self] in
                guard let engine = self else { return }
                engine.queue.async {
                    engine.lookAtPolicy()
                    engine.lookAtBoost { [weak engine] _ in engine?.lookAtRoom() }
                    engine.lookAtToolchainIfDue()
                }
            }
            // The feature plugins (`Plugins/PluginEngine.swift`): each that is on looks every 15 s.
            pluginRuntime.startLooking()
        }
    }

    /// The machine has room again (`RoomWatch.look`). On `queue`.
    func lookAtRoom(limits given: MacLimits? = nil) { room.look(limits: given) }

    func roomFound(_ text: String, root: String) { deliver(built: { text }, from: .system("witness"), root: root, action: nil) }
}

/// What the room watch needs of the engine: telling a lead there's room.
protocol RoomLeads: AnyObject {
    /// `text` told to `root`'s lead as the witness. On the engine's queue.
    func roomFound(_ text: String, root: String)
}

/// The room watch's state (the waits, the machine's load and memory as it reads them), its own, on the engine's queue;
/// the waits, the sleep ledger and the memory are read on `reads`.
final class RoomWatch {
    private let queue: DispatchQueue
    private let reads: BoardReads
    private let link: HostLink
    private let root: URL
    private(set) var reading: NodeWire.Value?
    /// Who hears there's room: the engine, held weakly.
    weak var leads: RoomLeads?
    /// The leads refused for the machine's room or load (`LeadWitness.RoomWaits`); none until it's started.
    private var waits: LeadWitness.RoomWaits?
    /// The machine's load averages as the room watch reads them, judged as the leads' tools judge them (`MacLoad.room`,
    /// with every project's team sessions and the heavy slots held: main's rule (cI) of 2026-11-27); faked in tests.
    var averages: () -> MacLoad.Averages? = MacLoad.averages
    /// The machine-wide heavy slots the room watch reads the holders of (`TestLock.readHolders`; nil, or a slot that
    /// can't be read: counted as held, so the 5-minute counts too); faked in tests.
    var heavyLock: () -> TestLock? = { TestLock.standard() }
    /// Each look's read of the machine's memory (`MacMemory.read`), on the reads queue; faked in tests.
    var memory: () -> MacMemory? = { MacMemory.read() }

    init(queue: DispatchQueue, reads: BoardReads, link: HostLink, root: URL) {
        self.queue = queue
        self.reads = reads
        self.link = link
        self.root = root
    }

    /// The waits looked at from now on. On the engine's queue.
    func start(_ waits: LeadWitness.RoomWaits) {
        EngineWatch.assertOn(queue)
        self.waits = waits
    }

    /// The machine has room again: one message to each lead that was refused for it, as the witness, against every
    /// project's team sessions the host lists and the limits under the node's root (`mac-limits.json`, `boost.json`,
    /// as the leads' tool servers read them). On the engine's queue.
    func look(limits given: MacLimits? = nil, checkWaits: Bool = true) {
        EngineWatch.assertOn(queue)
        guard let waits else { return }
        let sessions = link.sessions.map { ($0.label, $0.cwd, $0.isLive) }
        let (mac, projects) = Self.census(sessions)
        // Before the host's first welcome, its empty list says nothing of the team sessions: not idle.
        let listed = link.state == .connected
        let (memory, root, averages, lock) = (self.memory, self.root, self.averages, self.heavyLock)
        // The wait files and the sleep ledger (and its lock) are read on `reads`, the slots' files too.
        reads.async({ _ -> (NodeWire.Value, [(root: String, text: String)]) in
            var mac = mac
            // The load start_worker judges: the 1-minute alone while no team session runs and no slot is held.
            let slots = lock()?.readHolders()?.count
            mac.judge(MacLoad.room(averages(), teamSessions: listed ? mac.sessions : nil, slotsHeld: slots))
            mac.memory = memory()
            let normal = MacLimits.load(from: root.appendingPathComponent(MacLimits.fileName))
            let limits = given ?? normal.boosted(by: BoostState.active(from: root.appendingPathComponent("boost.json")))
            let reading = Self.value(mac, projects: listed ? projects : nil, slots: slots, normal: normal, limits: limits,
                                     slotOverride: TestLock.slotsSet())
            // Before the host's first welcome, no session wait is woken: its empty list says nothing (main's 8d7a5d40).
            return (reading, checkWaits ? waits.look(mac: mac, limits: limits, sessionsKnown: listed) : [])
        }) { [weak self] reading, due in
            self?.reading = reading
            guard let leads = self?.leads else { return }
            for (root, text) in due { leads.roomFound(text, root: root) }
        }
    }

    static func census(_ sessions: [(label: String?, cwd: String, live: Bool)]) -> (MacLoad, Int) {
        (MacLoad.count(sessions, load: nil), Set(sessions.compactMap { MacLoad.teamProject($0) }).count)
    }

    static func value(_ mac: MacLoad, projects: Int?, slots: Int?, normal: MacLimits, limits: MacLimits, slotOverride: Int?) -> NodeWire.Value {
        let slotLimit = limits.heavySlotsInForce(slotOverride)
        let minute = mac.room.map { $0.reading == .steady && $0.averages.five > $0.averages.one ? 5 : 1 }
        var holds: [String] = []
        if mac.isBusy(threshold: limits.loadLimit) { holds.append(mac.load == nil ? "loadUnknown" : "load") }
        if projects != nil && mac.isFull(max: limits.maxSessions) { holds.append("sessions") }
        if let pressure = mac.memory?.pressure, let limit = limits.pressureLimit, pressure >= limit { holds.append("pressure") }
        if let rate = mac.memory?.swapOutRate, let limit = limits.swapOutRateLimit, rate > limit { holds.append("swap") }
        if let slots, slots >= slotLimit { holds.append("slots") }

        var raised: [String] = []
        if limits.boost != nil {
            if limits.loadLimit > normal.loadLimit { raised.append("load") }
            if limits.maxSessions > normal.maxSessions { raised.append("sessions") }
            if slotLimit > normal.heavySlotsInForce(slotOverride) { raised.append("slots") }
        }
        func number(_ n: Double?) -> NodeWire.Value { n.map { .string(String($0)) } ?? .null }
        var value: [String: NodeWire.Value] = [
            "load": number(mac.load), "minutes": minute.map(NodeWire.Value.int) ?? .null, "loadLimit": number(limits.loadLimit),
            "sessions": projects == nil ? .null : .int(mac.sessions), "projects": projects.map(NodeWire.Value.int) ?? .null,
            "sessionLimit": .int(limits.maxSessions), "slots": slots.map(NodeWire.Value.int) ?? .null, "slotLimit": .int(slotLimit),
            "pressure": mac.memory?.pressure.map { .string($0.name) } ?? .null, "pressureLimit": limits.pressureLimit.map { .string($0.name) } ?? .null,
            "swap": number(mac.memory?.swapOutRate), "swapLimit": number(limits.swapOutRateLimit),
            "raised": .array(raised.map(NodeWire.Value.string)), "holds": .array(holds.map(NodeWire.Value.string)),
            // How long merge tests wait for the load before they run anyway (merge_load_wait_min; "0": no cap), so the
            // page says what the load holds and for how long (the user's node, 2026-12-05).
            "loadWaitMin": .string(MacLoad.number((limits.mergeLoadWait ?? 0) / 60))
        ]
        // The memory still to be had and all of it, in bytes, when read (the Network page, 2026-11-29): left out otherwise.
        if let available = mac.memory?.available, let total = mac.memory?.total, total > 0 {
            value["memoryFree"] = .int(Int(clamping: min(available, total)))
            value["memoryTotal"] = .int(Int(clamping: total))
        }
        return .object(value)
    }
}
