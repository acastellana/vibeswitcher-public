import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode
@testable import vibeswitcher_cli

/// `vibeswitcher readers [close DEVICE | off]` through a scratch node whose readers are a stand-in endpoint's control
/// socket (`--test-readers=`, `FakeEndpointControl`): the state in plain words, a closing in the user's voice (the
/// typed code; a session's run refused), a Mac node's "not available yet", and an endpoint that doesn't answer said so
/// with a status that isn't 0. Linux only (a scratch node).
@Suite(NodeTraits.linuxOnly, .timeLimit(.minutes(10)))
struct ReadersCommandTests {
    private let scratch = Scratch()

    static let mac = EndpointControl.ReadersReport.Device(id: "nMac2222CNTRL", name: "studio-mac.tail1234.ts.net")
    static let phone = EndpointControl.ReadersReport.Device(id: "nPhone33CNTRL", name: "phone.tail1234.ts.net")

    private func node(readers: String?) async throws -> ScratchNode {
        try await ScratchNode(scratch, hostArguments: readers.map { ["--server-arg", ServerArguments.testReadersFlag + $0] } ?? [])
    }

    private func said(_ ran: CommandRun) -> String { ran.output + ran.errors }

    @Test func eachStateIsSaidInPlainWords() async throws {
        let endpoint = try FakeEndpointControl(scratch, report: .init(reads: .on, generation: 4, reading: [Self.mac, .init(id: Self.phone.id)], closed: ["nOld44CNTRL"]))
        defer { endpoint.stop() }
        let node = try await node(readers: endpoint.path)
        defer { node.stop() }

        let on = try await node.run(["readers"])
        #expect(on.status == 0, "\(said(on))\n\(node.said)")
        #expect(on.output.contains("On: your other devices read this node's page with no code."), "\(on.output)")
        #expect(on.output.contains("  studio-mac (\(Self.mac.id))") && on.output.contains("  \(Self.phone.id)\n"), "\(on.output)")
        #expect(on.output.contains("  nOld44CNTRL: \(Readers.unblock("nOld44CNTRL", from: 4)!)"), "\(on.output)")

        let cases: [(EndpointControl.ReadersReport, String, String?)] = [
            (.init(reads: .notSetUp, generation: 0), "Not set up: reading from your other devices hasn't been set up on this node.", nil),
            (.init(reads: .off, generation: 4), "Off: reads are turned off, so none of your other devices reads this node.", Readers.readAgain(from: 4)),
            (.init(reads: .operatorSet, operatorName: "someone", generation: 4), "(Tailscale's operator: someone)", Readers.clearOperator),
            (.init(reads: .operatorSet, generation: 4), "(Tailscale's operator is set)", Readers.clearOperator),
            (.init(reads: .notExact, generation: 4), "Off: Tailscale's serve entry for this node isn't exactly the one the setup made", nil),
            (.init(reads: .custody, generation: 4), "Off: this node can't be sure its address has always been its own", nil),
            (.init(reads: .retired, generation: 4), "Off for good at this address", nil),
        ]
        for (report, words, line) in cases {
            endpoint.current = report
            let ran = try await node.run(["readers"])
            // A state the node can't vouch for exits 1.
            #expect(ran.status == (report.reads == .custody ? 1 : 0) && ran.output.contains(words), "\(report.reads): \(said(ran))")
            if let line { #expect(ran.output.contains(": \(line)\n"), "\(report.reads): \(ran.output)") }
            #expect(!ran.output.hasPrefix("On"), "\(report.reads)")
            // The receipt of the real command: a custody state is a failure that sends the person to the endpoint's
            // service, in this terminal; every other state here is "Done".
            let last = ran.errors.split(separator: "\n").suffix(2).map(String.init)
            if report.reads == .custody {
                #expect(last == ["Needs you: Check the endpoint service " + CLIOutcome.terminal + ".", "systemctl status vibeswitcher-endpoint"], "\(ran.errors)")
            } else {
                #expect(last.last == "Done: readers completed.", "\(report.reads): \(ran.errors)")
            }
        }
        endpoint.greeting = .mismatch
        let update = try await node.run(["readers"])
        #expect(update.status == 1 && update.output.contains("Off: the service that serves your other devices needs updating.")
                    && update.output.contains("vibeswitcher-endpoint-update"), "\(said(update))")
        // No line crosses with this stand-in's mismatch (the node shows a helper line only when the endpoint gave one), so the
        // receipt is the failure itself, naming the service; with a line it is "Needs you: Update the endpoint ..." (ReadersCommand).
        #expect(update.errors.split(separator: "\n").last == "Failed: Off: the service that serves your other devices needs updating.", "\(update.errors)")
        #expect(endpoint.closings.isEmpty)
    }

    @Test func aClosingIsTheUsersVoice() async throws {
        let endpoint = try FakeEndpointControl(scratch, report: .init(reads: .on, generation: 4, reading: [Self.mac, Self.phone]))
        defer { endpoint.stop() }
        let node = try await node(readers: endpoint.path)
        defer { node.stop() }
        // A session's run is refused, the state and the closing alike, and nothing reaches the endpoint.
        let session = node.environment([PeerFacts.sessionMarkerName: UUID().uuidString])
        for arguments in [["readers"], ["readers", "off"], ["readers", "close", Self.phone.id]] {
            let ran = try await ScratchNodes.onTerminal(commandLine.path, arguments, environment: session, answer: { $0 })
            #expect(ran.status == 77, "\(arguments): \(said(ran))")
        }
        // No terminal: no code can be typed, so nothing is sent.
        let detached = try await node.run(["readers", "off"])
        #expect(detached.status == 77, "\(said(detached))")
        #expect(endpoint.closings.isEmpty)
        // A wrong code stops it.
        let wrong = try await node.runOnTerminal(["readers", "off"], answer: { _ in "NOPE" })
        #expect(wrong.status == 77 && endpoint.closings.isEmpty, "\(said(wrong))")

        let one = try await node.runOnTerminal(["readers", "close", Self.phone.id])
        #expect(one.status == 0, "\(said(one))\n\(node.said)")
        #expect(one.output.contains("This stops phone (\(Self.phone.id)) reading this node, at once."), "\(one.output)")
        #expect(one.output.contains("closed: \(Self.phone.id) no longer reads this node"), "\(one.output)")
        #expect(one.output.contains("To reopen (root's; run it yourself if you want it back): \(Readers.unblock(Self.phone.id, from: 4)!)"), "\(one.output)")
        #expect(endpoint.closings == [Self.phone.id])

        let off = try await node.runOnTerminal(["readers", "off"])
        #expect(off.status == 0, "\(said(off))")
        #expect(off.output.contains("This turns reading from your other devices off on this node, at once"), "\(off.output)")
        #expect(off.output.contains("off: reading from your other devices is turned off on this node; every reader was closed"), "\(off.output)")
        #expect(off.output.contains("To reopen (root's; run it yourself if you want it back): \(Readers.readAgain(from: 4))"), "\(off.output)")
        #expect(endpoint.closings == [Self.phone.id, nil])
        // Recorded as the user's.
        let status = try #require(WireClient.reply(try WireClient(node).request("status", action: nil))?.result)
        #expect((status["accepted"]?.array ?? []).compactMap { $0["kind"]?.string }.filter { $0 == "readers.close" }.count == 2, "\(status)")

        let bad = try await node.run(["readers", "close", "not an id"])
        #expect(bad.status == 64 && endpoint.closings.count == 2, "\(said(bad))")
    }

    @Test func aMacNodeSaysItIsntAvailableYet() async throws {
        let node = try await node(readers: "mac")
        defer { node.stop() }
        let state = try await node.run(["readers"])
        #expect(state.status == 0 && state.output == Readers.macWords + "\n", "\(said(state))")
        let off = try await node.runOnTerminal(["readers", "off"])
        #expect(off.status == 1 && off.output.contains(Readers.macWords) && !off.output.contains("Type "), "\(said(off))")
    }

    @Test func anEndpointThatDoesntAnswerIsSaid() async throws {
        let missing = try scratch.shortFolder("gone").appendingPathComponent("control.sock").path
        let node = try await node(readers: missing)
        defer { node.stop() }
        let state = try await node.run(["readers"])
        #expect(state.status == 1 && state.output.contains("Off: this node can't be sure") && state.output.contains("isn't answering"), "\(said(state))")
        for arguments in [["readers", "off"], ["readers", "close", Self.phone.id]] {
            let ran = try await node.runOnTerminal(arguments)
            #expect(ran.status != 0 && ran.output.contains(EndpointReaders.notAnsweringWords), "\(arguments): \(said(ran))")
            #expect(!ran.output.contains("closed:") && !ran.output.contains("off: reading"), "\(arguments): \(ran.output)")
        }
    }

    /// With this build's switch off (a scratch server without `--test-readers`, as the user's node), the state is "not
    /// set up" and a closing is refused, nothing asked.
    @Test func withTheSwitchOffItIsNotSetUp() async throws {
        #expect(!SeamlessReads.usersNode)
        let node = try await node(readers: nil)
        defer { node.stop() }
        let state = try await node.run(["readers"])
        #expect(state.status == 0 && state.output.hasPrefix("Not set up: "), "\(said(state))")
        let off = try await node.runOnTerminal(["readers", "off"])
        #expect(off.status != 0 && off.output.contains(Readers.offWords), "\(said(off))")
    }
}
