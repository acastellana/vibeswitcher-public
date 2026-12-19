#if canImport(Darwin)
import Darwin
import Foundation
import Testing
@testable import VibeCore
@testable import VibeHost

/// A child's registered ports (the Mac spec's "Phase 1's steps 10 and 11"): where a checked host puts the port its server
/// child proves to, measured to pass to what a process spawns while it holds them. The child takes the host's port and
/// clears them before anything else (`Platform.ChildProof.takeHostPort`), so its own children get none; it refuses a
/// set that isn't the host's alone; and a checked start clears whatever registered ports it finds (`clearStartPorts`).
/// Run here on this test process's own registered ports (set and cleared by the test), the grandchild a real image.
@Suite(.enabled(if: Platform.ChildProof.isAvailable, "registered ports: the Mac's"), .serialized, hostTestLimit)
struct RegisteredPortsTests {
    let scratch = Scratch()

    func register(_ ports: [mach_port_t]) {
        var ports = ports
        _ = mach_ports_register(mach_task_self_, &ports, mach_msg_type_number_t(ports.count))
    }

    @Test func theTakenPortIsClearedBeforeAnySpawn() throws {
        let folder = scratch.url("vsreg")
        let (impostor, _) = try ProofImpostor.build(in: folder, name: "report", identifier: "dev.vibeswitcher.test.proof.report")
        let port = try #require(Platform.ChildProof.Port.make())
        defer { port.destroy() }
        register([port.name])
        defer { register([]) }
        // Held: a child spawned now gets it (the measured fact the clear is for).
        #expect(try ProofImpostor.run(impostor, ["report", folder.appendingPathComponent("before").path]) == 0)
        #expect(ProofImpostor.said(folder.appendingPathComponent("before").path).contains("slots set null null"))
        #expect(Platform.ChildProof.holdsRegisteredPorts() == true)
        guard case .success(let taken) = Platform.ChildProof.takeHostPort() else { Issue.record("not taken"); return }
        #expect(taken == port.name)
        mach_port_deallocate(mach_task_self_, taken)
        #expect(Platform.ChildProof.holdsRegisteredPorts() == false)
        #expect(try ProofImpostor.run(impostor, ["report", folder.appendingPathComponent("after").path]) == 0)
        #expect(ProofImpostor.said(folder.appendingPathComponent("after").path).contains("slots null null null"),
                "\(ProofImpostor.said(folder.appendingPathComponent("after").path))")
    }

    @Test func aChildGivenOtherThanTheHostsPortAloneRefuses() throws {
        let first = try #require(Platform.ChildProof.Port.make())
        let second = try #require(Platform.ChildProof.Port.make())
        defer { first.destroy(); second.destroy() }
        register([first.name, second.name])
        defer { register([]) }
        guard case .failure(let why) = Platform.ChildProof.takeHostPort() else { Issue.record("taken"); return }
        #expect(why.description.contains("2 registered ports"), "\(why)")
        #expect(Platform.ChildProof.holdsRegisteredPorts() == false, "not cleared")
        guard case .failure(let none) = Platform.ChildProof.takeHostPort() else { Issue.record("taken"); return }
        #expect(none.description.contains("no host port"), "\(none)")
    }

    /// A checked start's clear (`clearStartPorts`, the host's first act after its start is checked): whatever its
    /// registered ports held, launchd's shape (one send right in slot 0; PORTS-1), the copy of its bootstrap port a fork
    /// leaves, or a session's choice (ports in any slots), none is left, so a child spawned after gets none, and the
    /// proving child still gets the one its spawn names (slot 0, the rest null).
    @Test func aCheckedStartClearsWhateverItsRegisteredPortsHeld() async throws {
        let folder = scratch.url("vsclr")
        let (impostor, _) = try await offPool { try ProofImpostor.build(in: folder, name: "report", identifier: "dev.vibeswitcher.test.proof.clear") }
        let first = try #require(Platform.ChildProof.Port.make())
        let second = try #require(Platform.ChildProof.Port.make())
        let third = try #require(Platform.ChildProof.Port.make())
        defer { first.destroy(); second.destroy(); third.destroy() }
        defer { register([]) }
        let shapes: [(String, [mach_port_t])] = [
            ("one port in slot 0 (launchd's)", [first.name]), ("the bootstrap port's copy (a fork's)", [bootstrap_port]),
            ("two", [first.name, second.name]), ("slot 1 alone", [mach_port_t(MACH_PORT_NULL), second.name]),
            ("all three", [first.name, second.name, third.name]),
        ]
        for (index, (shape, ports)) in shapes.enumerated() {
            register(ports)
            #expect(Platform.ChildProof.holdsRegisteredPorts() == true, "\(shape): not set")
            #expect(Platform.ChildProof.clearStartPorts() == nil, "\(shape)")
            #expect(Platform.ChildProof.holdsRegisteredPorts() == false, "\(shape): not cleared")
            let report = folder.appendingPathComponent("plain-\(index)").path
            #expect(try await offPool { try ProofImpostor.run(impostor, ["report", report]) } == 0)
            #expect(ProofImpostor.said(report).contains("slots null null null"), "\(shape): \(ProofImpostor.said(report))")
        }
        // Nothing held: cleared all the same.
        #expect(Platform.ChildProof.clearStartPorts() == nil)
        #expect(Platform.ChildProof.holdsRegisteredPorts() == false)

        // The proving child, after the clear: its spawn's port in slot 0 and nothing else.
        register([second.name, third.name])
        #expect(Platform.ChildProof.clearStartPorts() == nil)
        let proving = folder.appendingPathComponent("proving").path
        var spawn = ProofImpostor.spawn(impostor, ["report", proving], home: folder.path)
        spawn.registeredPort = first.name
        guard case .success(let pid) = spawn.start() else { Issue.record("not spawned"); return }
        var status: Int32 = 0
        #expect(await eventually { waitpid(pid, &status, WNOHANG) == pid }, "the proving child never ended")
        #expect(ProofImpostor.said(proving).contains("slots set null null"), "\(ProofImpostor.said(proving))")
    }
}
#endif
