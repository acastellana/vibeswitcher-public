import Foundation
import VibeCore
import VibeNode

/// `vibeswitcher doctor` (the parity table's first-run row): what the node needs and the steps to get it running, each
/// missing one with the exact command for you to run (`NodeDoctor`). It looks at files only, asks the node nothing but
/// whether it answers, and installs nothing. Exit 0 when nothing needed is missing, 1 otherwise.
///
/// `vibeswitcher doctor --next`: the one next thing to do, a complete line and its reason (`NextStep`): from the node's
/// own `status` while it runs, else from what this command line reads itself. Exit 0 when nothing waits, 1 otherwise.
enum DoctorCommand {
    static let usage = "usage: vibeswitcher doctor [--next]"

    static func run(_ arguments: [String]) -> Int32 {
        if arguments == ["--next"] {
            let step = NextLine.step()
            Say.out(step.line)
            CLIOutcome.needs(step, onFailure: true)
            return step.kind == .nothing ? 0 : 1
        }
        guard arguments.isEmpty else { return Say.usage(usage) }
        let context = NodeContext.current()
        context.sayScratch()
        let probes = NextLine.probes(context)
        let checks = NodeDoctor.checks(probes)
        Say.out(NodeDoctor.lines(checks).joined(separator: "\n"))
        if let missing = checks.first(where: { !$0.ok && $0.level != .advised }) {
            if missing.name == "a build installed" {
                CLIOutcome.needs(missing.says, "vibeswitcher doctor --next", onFailure: true)
            } else if let command = missing.fix {
                CLIOutcome.needs(.init(kind: .prerequisite, command: command, reason: missing.says, values: ["name": missing.name]), onFailure: true)
            } else {
                CLIOutcome.diagnostic(missing.says)
            }
            return 1
        }
        return 0
    }
}

/// The next step as the command line finds it (`NextStep`): the node's server's (`status`'s `next`) while it answers,
/// else the command line's own facts (`NextStep.localFacts`). Reads only.
enum NextLine {
    static func home(_ context: NodeContext) -> String {
        context.isScratch ? (ProcessInfo.processInfo.environment["HOME"] ?? VibePaths.accountHome) : VibePaths.accountHome
    }

    static func probes(_ context: NodeContext, running: Bool? = nil) -> NodeDoctor.Probes {
        NodeDoctor.live(root: context.root, home: home(context), running: {
            if let running { return running }
            if case .success = NodeClient.connect(context) { return true }
            return false
        })
    }

    static func step(_ context: NodeContext = .current()) -> NextStep.Step {
        var connected = false
        if case .success(let client) = NodeClient.connect(context) {
            connected = true
            if case .success(let result, _) = client.read(WireKinds.Status.self, WireNoArgs()), let step = NextStep.Step(result.next) { return step }
        }
        // No node answers (or an older server that doesn't say its next step): what this command line reads itself.
        let probes = probes(context, running: connected)
        return NextStep.now(NextStep.localFacts(probes, system: NodeDoctor.system, executable: Platform.ProcessSelf.executablePath(), running: connected,
                                                macRecordLocked: connected ? nil : MacAgentCommand.recordLocked()))
    }

    /// The line that closes `refusal` when the next step is its remedy (`NextStep.closing`); nil otherwise, and nothing
    /// is asked for a refusal no step remedies.
    static func closing(_ refusal: String) -> NextStep.Step? {
        guard !NextStep.remedies(refusal: refusal).isEmpty else { return nil }
        let next = step()
        return NextStep.remedies(refusal: refusal).contains(next.kind) ? next : nil
    }
}
