import Foundation
import Testing
@testable import VibeCore
@testable import VibeNode
@testable import vibeswitcher_cli

/// `vibeswitcher web --tailnet` (way A: plain http on the tailnet, with a code) is retired once linuxhost's endpoint
/// publishes its https entry (the seamless design's slice 7; RUNBOOK-two-nodes-live.md, sitting 4). The command says so
/// before its typed code and again when the node refuses it (the host refuses the plain tailnet listener once serve is
/// on, `HostWebListen.refusal`'s `serveOn`), with where the user's devices read instead; the guide says the same.
@Suite struct WebTailnetCommandTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Before the typed code: retired once the endpoint's entry is published, the runbook's sitting, the address the
    /// devices read with nothing typed (the fresh origin's port), and root's line by `serve-setup`.
    @Test func itSaysItIsRetiredOnceTheEndpointsEntryIsPublished() {
        let what = WebCommand.tailnetWhat
        for said in ["`web --tailnet` (way A: plain http on your tailnet, with a code) is retired once this node's endpoint publishes its https entry",
                     "RUNBOOK-two-nodes-live.md, sitting 4",
                     "https://<this machine's MagicDNS name>:<the endpoint's port>/ with nothing typed",
                     "port \(NodeLinks.originPort) unless this machine's Serve history had it",
                     "and this command is refused", "`vibeswitcher serve-setup` prints"] {
            #expect(what.contains(said), "\(said)")
        }
        // The retirement first, then what it does until then: still the code's one-time address and its 8 hours.
        #expect(what.hasPrefix("`web --tailnet` (way A"))
        #expect(what.contains("Until then: this opens the node's web page on your tailnet") && what.contains("8 hours"))
        #expect(!what.contains("localhost") && !what.contains("::1"))
    }

    /// The node's refusal of `web --tailnet` (once serve is on) comes with the same words, ahead of the node's own.
    @Test func theNodesRefusalSaysTheRetirementToo() throws {
        let source = try String(contentsOf: Self.root.appendingPathComponent("Sources/vibeswitcher-cli/Web.swift"), encoding: .utf8)
        let open = try #require(source.range(of: "switch client.change(WireKinds.WebOpen.self"), "web.open's call")
        let refused = try #require(source.range(of: "case .refused(let reply):", range: open.upperBound..<source.endIndex))
        let branch = source[refused.upperBound...].prefix(160)
        #expect(branch.contains("if tailnet { Say.err(tailnetRetired) }") && branch.contains("return Say.replyError(reply)"), "\(branch)")
        #expect(source.contains("static let tailnetWhat = tailnetRetired + \" Until then: "), "the same words before the code")
        // What the host says when it refuses: serve is on, the plain tailnet listener can't share its port.
        #expect(HostWebListen.refusal(.tailnet, address: "100.64.1.2", port: HostWebListen.port, usersHost: true, serveOn: true)?.contains("tailscale serve") == true)
        #expect(HostWebListen.refusal(.tailnet, address: "100.64.1.2", port: HostWebListen.port, usersHost: true, serveOn: false) == nil)
    }

    /// The guide's phone section says it too, and its section on reading from other devices is the endpoint's.
    @Test func theGuideSaysWayAIsRetired() throws {
        let guide = try String(contentsOf: Self.root.appendingPathComponent("docs/guide/v2-try-it.md"), encoding: .utf8)
        let start = try #require(guide.range(of: "### On your phone, over Tailscale\n"))
        let end = try #require(guide.range(of: "### Reading from your other devices (a Linux node): the endpoint\n", range: start.upperBound..<guide.endIndex))
        let phone = guide[start.upperBound..<end.lowerBound]
        #expect(phone.contains("This way (way A: plain http with a code) is **retired** on a Linux node once its endpoint publishes its https entry"))
        #expect(phone.contains("`vibeswitcher web --tailnet` says so and is refused"))
        #expect(guide.contains("`https://<the node's MagicDNS name>:<port>/`") && guide.contains("\(NodeLinks.originPort) unless its recorded Serve history"))
    }
}
