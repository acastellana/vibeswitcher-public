// The command line, installed as `vibeswitcher` (built as `vibeswitcher-cli`: a folder named `vibeswitcher` would be
// the app's `Sources/VibeSwitcher` on the Mac's case-insensitive file system). In stage 1 its commands read and write
// local files, as a probe: `status` and `hooks`. From the engine on, every command goes through the node's server
// (`status --probe` keeps stage 1's local read).
import Foundation
import VibeCore
import VibeNode

if MacRecordKey.isCheckedMacNode, Platform.CodeIdentity.isAvailable,
   ["start", "switch", "rollback", "update"].contains(CommandLine.arguments.dropFirst().first ?? ""),
   !Platform.ChildProof.clearExceptionPorts() {
    // Keep the immediate exit before any command runs.
    signal(SIGPIPE, SIG_IGN)
    let line = "Failed: Could not secure this process before starting the command."
    Platform.Stdio.error(CLIOutcome.headline(line, color: 31) + "\n")
    _exit(71)
}

// Output to a reader that has gone (`vibeswitcher status | head -1`) is an error for the write, not this process's
// end. It starts no program, so nothing inherits the ignore.
signal(SIGPIPE, SIG_IGN)

let usage = """
    usage: vibeswitcher status [--json] [--long] | status --health [--json] | status --probe [--json] | status --check-updates [--json] | status --ack
           vibeswitcher doctor [--next] | logs [--lines N] [--sessions]
           vibeswitcher start [--interop-is-on] [--at-login | --no-at-login] [--node-version vX.Y.Z]   (--no-at-login: the Mac's)
           vibeswitcher stop
           vibeswitcher switch COMMIT [--when-quiet [--within HOURS] | --cancel-pending] | rollback | update [COMMIT | --wait]
                [--within HOURS] [--developer-dir DIR] [--long]   (update: look now, install, switch and accept both, one approval; on a Mac, switched when quiet)
           vibeswitcher lead FOLDER [--goal TEXT | --resume] [--take-head] [--replace] [--init] [--allow] | lead --end FOLDER
                (a project's first lead: `vibeswitcher lead FOLDER --allow`, and `--init` too in a folder with no commits yet)
           vibeswitcher questions [FOLDER] [--all | --wait] [--json]
           vibeswitcher board [FOLDER] [--json]
           vibeswitcher stats [today|week|month] [--json]
           vibeswitcher answer CARD [TEXT] | hold CARD
           vibeswitcher errands [--all | ID] | errand answer ID [--choice N] [--confirmed] | errand decline ID | errand mute ID | shows
           vibeswitcher tell FOLDER TEXT
           vibeswitcher push FOLDER | decline-push FOLDER
           vibeswitcher send SESSION [TEXT] [--image PATH]... [--when step|now|after|interrupt | --now] | reply SESSION CHOICE [TEXT | --shown-menu JSON]
           vibeswitcher new FOLDER [--agent claude|codex|shell | --preset NAME] [--model M] | end SESSION | presets [FOLDER]
           vibeswitcher preset add|edit|remove NAME [--folder FOLDER] [--shell | --claude | --args WORDS] [--env NAME=VALUE]... [--unset NAME]...
                [--keep-shell | --no-keep-shell] [--default] [--rename NEW]   (`vibeswitcher preset` says which each takes)
           vibeswitcher close-shells [FOLDER]
           vibeswitcher reopen [all | SESSION... | --forget] | resume [SESSION]
           vibeswitcher rename SESSION [NAME] | pause SESSION [--hours N | --tomorrow | --off]
           vibeswitcher new-project NAME [--in LOCATION] [--folder NAME] [--goal TEXT] [--allow | --no-lead]
           vibeswitcher mail [FOLDER] [--all] [--json] | brief [FOLDER] [--json] | prompt-audit FOLDER snooze|off|on
           vibeswitcher approve [--only config,base,hooks] [--long]   (one code for eligible held configs, base moves and hooks updates. Each item left out is shown with its own command, such as base accept CARD)
           vibeswitcher plugin list [--json] | plugin on NAME | plugin off NAME | plugin add FOLDER | plugin remove NAME
           vibeswitcher config held [FOLDER] [--diff NAME] [--only NAME] [--long] | config accept CARD | config startup
           vibeswitcher base show FOLDER [--from COMMIT] | base accept CARD | base keep CARD
           vibeswitcher settings [FOLDER] [--find WORDS] [--json] | set [FOLDER] KEY VALUE
           vibeswitcher hooks install|remove [--agent claude|codex]
           vibeswitcher web [--localhost | --tailnet | --revoke | --passkey [--forget ID|all] | --typing on|off]
           vibeswitcher serve-setup [--remove]   (prints the one-time sudo line for reading from your devices; never runs it)
           vibeswitcher readers [close DEVICE | off]   (whether your other devices read this node; stop one, or all)
           vibeswitcher nodes show   (prints this node's pin line for the other node's trust file, and its fingerprint to compare)
           vibeswitcher nodes pin --add LINE | pin --remove ID | pin -- SUDO-LINE | reload | helper-digest | build-commit | setup-line [hub CHECKOUT]
    """

var words = Array(CommandLine.arguments.dropFirst())
// Run by a Linux node's `vs-node` (a role's entry to the node's reads): the read alone, checked against the guard's own
// table (`RefusedGit.NodeCLI.entryRefusal`), else nothing, with the guard's words.
if words.first == RefusedGit.NodeCLI.entryFlag {
    words.removeFirst()
    if let refusal = RefusedGit.NodeCLI.entryRefusal(words) {
        Platform.Stdio.error(refusal.reason + "\n")
        exit(77)
    }
}
let status: Int32
switch words.first {
case "status":
    status = StatusCommand.run(Array(words.dropFirst()))
case "doctor":
    status = DoctorCommand.run(Array(words.dropFirst()))
case "logs":
    status = LogsCommand.run(Array(words.dropFirst()))
case "start":
    status = StartCommand.run(Array(words.dropFirst()))
case "stop":
    status = StopCommand.run(Array(words.dropFirst()))
case "switch":
    status = SwitchCommand.run(Array(words.dropFirst()), rollback: false)
case "rollback":
    status = SwitchCommand.run(Array(words.dropFirst()), rollback: true)
case "update":
    status = UpdateCommand.run(Array(words.dropFirst()))
case "lead":
    status = LeadCommand.run(Array(words.dropFirst()))
case "questions":
    status = QuestionsCommand.run(Array(words.dropFirst()))
case "board":
    status = BoardCommand.run(Array(words.dropFirst()))
case "stats":
    status = StatsCommand.run(Array(words.dropFirst()))
case "answer":
    status = AnswerCommand.run(Array(words.dropFirst()))
case "hold":
    status = HoldCommand.run(Array(words.dropFirst()))
case "errands":
    status = ErrandCommand.list(Array(words.dropFirst()))
case "errand":
    status = ErrandCommand.run(Array(words.dropFirst()))
case "shows":
    status = ShowsCommand.run(Array(words.dropFirst()))
case "tell":
    status = TellCommand.run(Array(words.dropFirst()))
case "push":
    status = PushCommand.run(Array(words.dropFirst()), approve: true)
case "decline-push":
    status = PushCommand.run(Array(words.dropFirst()), approve: false)
case "send":
    status = SendCommand.run(Array(words.dropFirst()))
case "reply":
    status = ReplyCommand.run(Array(words.dropFirst()))
case "new":
    status = NewCommand.run(Array(words.dropFirst()))
case "preset":
    status = PresetEditCommand.run(Array(words.dropFirst()))
case "close-shells":
    status = CloseShellsCommand.run(Array(words.dropFirst()))
case "presets":
    status = PresetsCommand.run(Array(words.dropFirst()))
case "end":
    status = EndCommand.run(Array(words.dropFirst()))
case "rename":
    status = RenameCommand.run(Array(words.dropFirst()))
case "pause":
    status = PauseCommand.run(Array(words.dropFirst()))
case "resume":
    status = ResumeCommand.run(Array(words.dropFirst()))
case "reopen":
    status = ReopenCommand.run(Array(words.dropFirst()))
case "new-project":
    status = NewProjectCommand.run(Array(words.dropFirst()))
case "mail":
    status = MailCommand.run(Array(words.dropFirst()))
case "brief":
    status = BriefCommand.run(Array(words.dropFirst()))
case "prompt-audit":
    status = PromptAuditCommand.run(Array(words.dropFirst()))
case "approve":
    status = ApproveCommand.run(Array(words.dropFirst()))
case "plugin":
    status = PluginCommand.run(Array(words.dropFirst()))
case "config":
    status = ConfigCommand.run(Array(words.dropFirst()))
case "base":
    status = BaseCommand.run(Array(words.dropFirst()))
case "settings":
    status = SettingsCommand.run(Array(words.dropFirst()))
case "set":
    status = SetCommand.run(Array(words.dropFirst()))
case "hooks":
    status = HooksCommand.run(Array(words.dropFirst()))
case "web":
    status = WebCommand.run(Array(words.dropFirst()))
case "serve-setup":
    status = ServeSetupCommand.run(Array(words.dropFirst()))
case "readers":
    status = ReadersCommand.run(Array(words.dropFirst()))
case "nodes":
    status = NodesCommand.run(Array(words.dropFirst()))
case "wire-vectors":
    // Not in the usage text: the web client's validators and vectors are written with it (the live plan's LW-D10).
    // The vectors name times (a usage limit's reset): written in UTC, so they read the same on every machine and CI.
    NSTimeZone.default = TimeZone(identifier: "UTC")!
    exit(WireCommand.run(Array(words.dropFirst())))
case "kinds-doc":
    // Not in the usage text: docs/guide/v2-architecture.md's kinds table is written with it (KindsTable).
    exit(KindsDocCommand.run(Array(words.dropFirst())))
case "agent-plist":
    // Not in the usage text: `scripts/install-node-mac.sh` runs it from the build it has just installed, and writes what
    // it prints for the user to load (the Mac's LaunchAgent, `NodeAgent`); `start` on the Mac stays refused.
    exit(AgentPlistCommand.run(Array(words.dropFirst())))
case "install-record":
    // Not in the usage text: `scripts/install-node.sh` runs it from the build it has just made (the start plan's ST-D13).
    guard let arguments = BuildRecord.Arguments(Array(words.dropFirst())) else {
        Platform.Stdio.error(BuildRecord.Arguments.usage + "\n")
        exit(64)
    }
    switch BuildRecord.write(arguments) {
    case .success:
        Platform.Stdio.output("recorded \(arguments.folder)/\(BuildInfo.fileName)\n")
        exit(0)
    case .failure(let refusal):
        Platform.Stdio.error(refusal.text + "\n")
        exit(refusal.exitCode)
    }
case "help", "-h", "--help":
    Platform.Stdio.output(usage + "\n")
    status = 0
default:
    CLIOutcome.unknown(command: words.first)
    Say.err(usage)
    status = 64
}

CLIOutcome.finish(status)
