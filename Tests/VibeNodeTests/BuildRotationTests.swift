import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// After a switch of builds the node restarts each lead started on an older build itself (`BuildRotation.swift`,
/// 2026-12-06: on build 7 every lead was told to ask the user to restart it, a to-do after each unattended switch). The
/// engine's side of it on any platform: an engine with no host (`NoHost`), its running build given (`Options.build`), the
/// lead's recorded build set as a start or a rotation records it, its clock injected, what it tells a lead caught
/// (`rotation.tell`) and what it holds in the vault (`rotation.hold`). The whole rotation through a lead's session: `IdleHandoverTests` (Linux).
@Suite struct BuildRotationTests {
    private let scratch = Scratch()
    static let a = String(repeating: "a", count: 40)
    static let b = String(repeating: "b", count: 40)

    private struct NoHost: HostDialer {
        func connect(queue: DispatchQueue, patience: TimeInterval) throws -> HostConnection { throw HostLink.Failure("no host in this test") }
    }

    final class World: @unchecked Sendable {
        let root: URL
        let queue = DispatchQueue(label: "build-rotation-tests.engine")
        let engine: LeadEngine
        let told = Locked<[(root: String, text: String)]>([])
        /// The vault's holds of a lead's launches: a reason, or nil when lifted.
        let held = Locked<[(session: UUID, reason: String?)]>([])
        let clock = Locked(Date(timeIntervalSince1970: 1_800_000_000))
        let repo = "/scratch/repo"

        /// `root`: the node's root (a new one in `scratch` by default); another engine on the same root is a restarted server.
        init(_ scratch: Scratch, root given: URL? = nil, build: String? = BuildRotationTests.b) {
            root = given ?? scratch.url("engine").appendingPathComponent(".vibeswitcher", isDirectory: true)
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            var options = LeadEngine.Options()
            options.build = build
            engine = LeadEngine(root: root, nodeRoot: nil, link: HostLink(dialer: NoHost(), root: root, queue: queue), clock: nil, options: options)
            let (told, clock, held) = (told, clock, held)
            queue.sync {
                engine.rotation.now = { clock.value }
                engine.rotation.tell = { root, text in told.mutate { $0.append((root, text)) } }
                engine.rotation.hold = { _, session, reason in held.mutate { $0.append((session, reason)) } }
            }
        }

        func reason(_ session: UUID) -> String? { queue.sync { engine.behindReason(root: repo, session: session) } }
        func blocked(_ session: UUID, _ why: String, final: Bool = false) -> Bool {
            queue.sync { engine.behindBlocked(root: repo, session: session, why: why, final: final) }
        }
        func advance(_ seconds: TimeInterval) { clock.mutate { $0 = $0.addingTimeInterval(seconds) } }
    }

    /// A lead started on the build that runs is left alone; one started on the build before, or before builds were
    /// recorded (build 7's leads), is restarted on it: its worker launches refused from the first sighting, with why, and
    /// told once, at a look that waits for its quiet moment, with nothing asked of the user.
    @Test func aLeadStartedOnTheOldBuildIsRestartedAndOneOnTheRunningBuildIsnt() {
        let world = World(scratch)
        let (onB, onA, unrecorded) = (UUID(), UUID(), UUID())
        world.queue.sync {
            world.engine.leadBuilds[onB] = Self.b
            world.engine.leadBuilds[onA] = Self.a
        }
        #expect(world.reason(onB) == nil, "started on the running build: no rotation")
        #expect(world.told.value.isEmpty && world.held.value.allSatisfy { $0.reason == nil }, "nothing held, only lifted")

        let reason = try? #require(world.reason(onA))
        #expect(reason?.contains("the node switched to build \(Self.b.prefix(12))") == true && reason?.contains("build \(Self.a.prefix(12))") == true, "\(reason ?? "")")
        let held = world.held.value.filter { $0.reason != nil }
        #expect(held.count == 1 && held.first?.session == onA, "its launches held at the first sighting")
        #expect(held.first?.reason?.contains("Not started: the node restarts you on build \(Self.b.prefix(12)) first") == true
                && held.first?.reason?.contains("nothing asked of the user") == true, "\(held.first?.reason ?? "")")
        #expect(world.told.value.isEmpty, "told at a look that doesn't fall back at once")
        #expect(!world.blocked(onA, "its turn was still running"))
        #expect(world.told.value.count == 1)
        let told = world.told.value.first?.text ?? ""
        #expect(told.contains("The node restarts you itself at your next quiet moment") && told.contains("start no worker or verifier until then (the node refuses them)")
                && told.contains("Nothing is asked of the user") && !told.contains("ask_user_to_do"), "\(told)")
        #expect(!world.blocked(onA, "its turn was still running"))
        #expect(world.reason(onA) != nil && world.told.value.count == 1 && world.held.value.filter { $0.reason != nil }.count == 1, "told and held once")

        #expect(world.reason(unrecorded)?.contains("an earlier build (before builds were recorded)") == true)
        #expect(World(scratch, build: nil).reason(onA) == nil, "a build that isn't known rotates nothing")
    }

    /// A lead started on the running build stays so across a server restart on that build: its record is in engine.json.
    /// So does one that kept the to-do on it: it isn't told again that the node restarts it, nor held.
    @Test func aServerRestartOnTheSameBuildRestartsNoLead() async throws {
        let first = World(scratch)
        let (lead, kept) = (UUID(), UUID())
        first.queue.sync { first.engine.startedOnThisBuild(lead); first.engine.leadBuilds[kept] = Self.a }
        #expect(first.reason(kept) != nil && first.blocked(kept, "workflow.md's lead_rotation is never", final: true))
        #expect(first.held.value.map(\.reason).last == .some(nil), "the fallback lifts its hold")
        #expect(await eventually(timeout: 60) {
            let state = EngineState.load(root: first.root).state
            return state.leadBuilds?[lead.uuidString] == Self.b && state.leadsKeptToDo == [kept.uuidString: Self.b]
        })
        let second = World(scratch, root: first.root)
        #expect(second.reason(lead) == nil && second.told.value.isEmpty)
        #expect(second.reason(kept) == nil && second.told.value.isEmpty, "kept the to-do: left alone")
        #expect(second.held.value.filter { $0.session == kept }.map(\.reason) == [nil], "its launches lifted, once (a lift lost at the fallback, again)")
        let switched = World(scratch, root: first.root, build: String(repeating: "c", count: 40))
        #expect(switched.reason(lead) != nil, "after a switch to another build, the same record makes it one to restart")
        #expect(switched.reason(kept) != nil, "and one that kept the to-do on the build before")
    }

    /// A lead back on the build it was started on (a rollback or switch back before its rotation) has a hold another
    /// build's server set lifted, once: else its launches stay refused for a restart nobody makes (the blind check's B1).
    @Test func aLeadBackOnItsOwnBuildHasItsLaunchesLifted() {
        let world = World(scratch)
        let lead = UUID()
        world.queue.sync { world.engine.leadBuilds[lead] = Self.b }
        #expect(world.reason(lead) == nil)
        #expect(world.held.value.count == 1 && world.held.value.first.map { $0.session == lead && $0.reason == nil } == true, "\(world.held.value)")
        #expect(world.reason(lead) == nil && world.held.value.count == 1, "lifted once per server start")
        #expect(world.told.value.isEmpty)
    }

    /// A lead that can't be restarted keeps the to-do, saying why: its turn still running past the limit, or at once when
    /// nothing will let it (lead_rotation: never), told only that. Its launches are no longer refused; the node leaves it alone.
    @Test func aLeadThatCantBeRestartedKeepsTheToDoSayingWhy() {
        let world = World(scratch)
        let (busy, never) = (UUID(), UUID())
        world.queue.sync { world.engine.leadBuilds[busy] = Self.a; world.engine.leadBuilds[never] = Self.a }
        #expect(world.reason(busy) != nil)
        #expect(!world.blocked(busy, "its turn was still running"), "within the limit it waits for a quiet moment")
        world.advance(LeadEngine.behindPatience + 1)
        #expect(world.blocked(busy, "its turn was still running"), "past the limit it falls back")
        let fallback = world.told.value.last?.text ?? ""
        #expect(fallback.contains("The node couldn't restart you on build \(Self.b.prefix(12)) itself: its turn was still running.")
                && fallback.contains("ask the user to restart you once (ask_user_to_do)"), "\(fallback)")
        #expect(world.held.value.last.map { $0.session == busy && $0.reason == nil } == true, "its launches no longer refused")
        #expect(world.reason(busy) == nil, "left alone once it keeps the to-do")

        #expect(world.reason(never) != nil)
        let before = world.told.value.count
        #expect(world.blocked(never, "workflow.md's lead_rotation is never, which turns every rotation off", final: true))
        #expect(world.told.value.count == before + 1 && world.told.value.last?.text.contains("lead_rotation is never") == true,
                "told the fallback only, never first that the node restarts it")
    }

    /// The pending switch's line to every lead once the new build runs says the node restarts the leads started before
    /// it, and asks the user nothing (build 7 told each lead to ask the user, a to-do).
    @Test func theSwitchedLineSaysTheNodeRestartsTheLeads() throws {
        let told = Locked<[String]>([])
        let switches = PendingSwitches(file: nil, now: { Date(timeIntervalSince1970: 1_800_000_000) }, tell: { line in told.mutate { $0.append(line) } })
        _ = try switches.approve(commit: Self.b, action: UUID().uuidString, from: Self.a, within: nil).get()
        switches.started(running: Self.b)
        let line = try #require(told.value.last)
        #expect(line.contains("The node switched to build \(Self.b.prefix(12))") && line.contains("the node restarts each such lead itself at its next quiet moment")
                && !line.contains("ask the user to restart you"), "\(line)")
    }
}
