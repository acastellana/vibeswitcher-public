import Foundation
import VibeCore
import VibeNode

/// `vibeswitcher readers [close DEVICE | off]` (This node › Reading from your devices, from a terminal: a node with no
/// screen, reached over ssh): with no argument, whether the user's other devices read this node, why not when they
/// don't, who reads and who is closed, in plain words (`readers.state`); `close DEVICE` stops that device (its Tailscale
/// stable id, as the list shows it) reading at once, and `off` turns reads off, closing every reader (`readers.close`,
/// the user's voice: what it does shown, the typed code, then the request). Reopening is root's: the command only shows
/// the sudo line, and never runs it.
enum ReadersCommand {
    static let usage = """
        usage: vibeswitcher readers                 (whether your other devices read this node, and who)
               vibeswitcher readers close DEVICE    (stop that device reading, by the id the list shows)
               vibeswitcher readers off             (turn reading from your other devices off; every reader closed)
        """

    static func run(_ arguments: [String]) -> Int32 {
        let device: String?
        switch arguments.count {
        case 0: device = nil
        case 1 where arguments[0] == "off": device = nil
        case 2 where arguments[0] == "close":
            guard Readers.isStableID(arguments[1]) else {
                Say.err("vibeswitcher: \(ConfigSeal.inert(arguments[1], limit: 60)) isn't a device's id: `vibeswitcher readers` lists each one's (4 to 40 letters and digits)")
                return 64
            }
            device = arguments[1]
        default: return Say.usage(usage)
        }
        let context = NodeContext.current()
        context.sayScratch()
        let client: NodeClient
        switch NodeClient.connect(context) {
        case .failure(let failure): return Say.failed(failure)
        case .success(let connected): client = connected
        }
        let state: WireKinds.ReadersState.Result
        switch client.read(WireKinds.ReadersState.self, .init()) {
        case .failure(let failure): return Say.failed(failure)
        case .refused(let reply): return Say.replyError(reply)
        case .success(let result, _): state = result
        }
        guard !arguments.isEmpty else {
            let lines = said(state)
            lines.forEach { Say.out($0) }
            if let reason = lines.first {
                CLIOutcome.diagnostic(reason)
                if state.state == "needs-update", let line = state.line.flatMap(shown) {
                    CLIOutcome.needs("Update the endpoint " + CLIOutcome.terminal + ".", line, onFailure: true)
                } else if state.state == "custody" {
                    CLIOutcome.needs("Check the endpoint service " + CLIOutcome.terminal + ".", "systemctl status vibeswitcher-endpoint", onFailure: true)
                }
            }
            // A state the node can't vouch for (the endpoint not answering reads as custody, another version as
            // needs-update; or a word this command line doesn't know) exits 1, so a script sees it.
            return ["custody", "needs-update"].contains(state.state) || !WireKinds.ReadersState.states.contains(state.state) ? 1 : 0
        }
        // A Mac node has nothing to close: said before any code is asked.
        if state.state == "mac" {
            Say.err("vibeswitcher: \(Readers.macWords)")
            return 1
        }
        let action = UUID().uuidString.lowercased()
        let typedWord = TypedWord.said(approval: client.approvalRule, action: action, what: what(closing: device, state))
        guard case .success(let typed) = typedWord else { return Say.refused(typedWord.refusal) }
        switch client.change(WireKinds.ReadersClose.self, .init(device: device, all: device == nil ? true : nil), action: action, typed: typed) {
        case .failure(let failure): return Say.failed(failure)
        case .refused(let reply): return Say.replyError(reply)
        case .success:
            Say.out(device.map { "closed: \($0) no longer reads this node" } ?? "off: reading from your other devices is turned off on this node; every reader was closed")
        }
        // The line that reopens, root's: from the state now (its generation), shown, never run.
        if case .success(let after, _) = client.read(WireKinds.ReadersState.self, .init()) {
            // Read again's line only when reads are off now (another state's line, the operator's, reopens nothing).
            let line = device.map { id in after.closed?.first { $0.id == id }?.line } ?? (after.state == "off" ? after.line : nil)
            if let line = line.flatMap(shown) { Say.out("To reopen (root's; run it yourself if you want it back): \(line)") }
        }
        return 0
    }

    /// What a closing does, shown above its code.
    static func what(closing device: String?, _ state: WireKinds.ReadersState.Result) -> String {
        guard let device else {
            let reading = state.readers?.count ?? 0
            return "This turns reading from your other devices off on this node, at once: every device reading now is closed"
                + " (\(reading == 1 ? "1 device reads" : "\(reading) devices read") now). Turning it back on is root's: a sudo line, never run for you."
        }
        let known = (state.readers ?? []).first { $0.id == device }
        return "This stops \(known.map(label) ?? device) reading this node, at once\(known == nil ? " (it isn't reading now; it stays closed)" : "")."
            + " Reopening it is root's: a sudo line, never run for you."
    }

    /// The state in plain words, a line each: what the page's panel says (webapp/js/i18n.js's `rd…`), then who reads,
    /// who is closed, and the one line to run where the change is root's.
    static func said(_ state: WireKinds.ReadersState.Result) -> [String] {
        var lines: [String]
        switch state.state {
        case "on": lines = ["On: your other devices read this node's page with no code."]
        case "not-set-up": lines = ["Not set up: reading from your other devices hasn't been set up on this node."]
        case "off": lines = ["Off: reads are turned off, so none of your other devices reads this node."]
        case "operator":
            let name = state.operator.map { ConfigSeal.inert($0, limit: 64) }.flatMap { $0.isEmpty ? nil : $0 }
            lines = ["Off: an account on this computer can change what Tailscale serves (Tailscale's operator\(name.map { ": \($0)" } ?? " is set")). Clear it if nothing else needs it."]
        case "not-exact": lines = ["Off: Tailscale's serve entry for this node isn't exactly the one the setup made, so nothing is read through it."]
        case "custody":
            lines = ["Off: this node can't be sure its address has always been its own, so nothing is read through it.",
                     "(Also said when the endpoint isn't answering: `systemctl status vibeswitcher-endpoint`.)"]
        case "retired": lines = ["Off for good at this address: it once served something that wasn't this node's."]
        case "needs-update": lines = ["Off: the service that serves your other devices needs updating.", EndpointControl.mismatchWords + "."]
        case "mac": return [Readers.macWords]
        default: return ["Not known: this node said a state this command line doesn't know (\(ConfigSeal.inert(state.state, limit: 40))): take reading as off."]
        }
        let reading = state.state == "on" ? state.readers ?? [] : []
        if state.state == "on" {
            lines.append(reading.isEmpty ? "No device reads it now." : "Reading now (`vibeswitcher readers close DEVICE` stops one; `vibeswitcher readers off` stops all):")
            lines += reading.map { "  \(label($0))" }
        }
        let closed = state.state == "not-set-up" ? [] : state.closed ?? []
        if !closed.isEmpty {
            lines.append("Closed (reopening one is root's):")
            lines += closed.map { "  \(label($0))" + ($0.line.flatMap(shown).map { ": \($0)" } ?? "") }
        }
        if let line = state.line.flatMap(shown) {
            let says: String
            switch state.state {
            case "off": says = "To turn it back on (root's; run it yourself)"
            case "operator": says = "To clear the operator (run it yourself)"
            case "not-set-up", "retired": says = "To set it up (run it yourself)"
            case "needs-update": says = "To update (run it yourself)"
            default: says = "To run yourself"
            }
            lines.append("\(says): \(line)")
        }
        return lines
    }

    /// A device as a line names it: its machine name and id, or its id.
    static func label(_ device: WireKinds.ReadersState.Device) -> String {
        let id = ConfigSeal.inert(device.id, limit: 40)
        // The node gives only MagicDNS names (`Readers.state`); inert all the same.
        guard let name = device.name, let short = name.split(separator: ".").first, !short.isEmpty else { return id }
        return "\(ConfigSeal.inert(String(short), limit: 63)) (\(id))"
    }

    /// A line to paste, as the page shows one: one line of printable ASCII, else nothing.
    static func shown(_ line: String) -> String? {
        (1...2000).contains(line.utf8.count) && line.utf8.allSatisfy({ (0x20...0x7E).contains($0) }) ? line : nil
    }
}
