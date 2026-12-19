import Foundation
import VibeCore
import VibeNode

/// `vibeswitcher new-project NAME [--in LOCATION] [--folder NAME] [--goal TEXT] [--no-lead]` (the parity table's New
/// Project… row; the app's sheet, `ProjectCreation`, shared): a folder named for NAME ("My App": my-app) in LOCATION
/// (default: the node's projects folder, `vibeswitcher set projects_folder PATH`, else `~/dev`, as the app's Settings ›
/// General), with a git repository and a first commit of README.md and
/// .gitignore, or nothing left behind; then its lead started (`vibeswitcher lead FOLDER [--goal TEXT]`, the user's voice
/// with its own typed code), unless `--no-lead`. Making the folder is this process's own, as `git init` in a terminal
/// is: nothing of the node's is asked for it. A project made whose lead didn't start says so and how to start it.
///
/// On a node with a project allow-list (the user's node on Linux) the lead starts only in a folder on it, so a project
/// whose folder wouldn't be is refused before anything is made, saying `--allow`; with `--allow` the lead's start adds
/// the line (`lead FOLDER --allow`), a line the node won't add refused before anything is made too. The rule is
/// `project.new`'s (`Requests.newProjectAllowRefusal`), whose refusal names this command.
enum NewProjectCommand {
    static let usage = "usage: vibeswitcher new-project NAME [--in LOCATION] [--folder NAME] [--goal TEXT] [--allow | --no-lead]"

    struct Asked: Equatable {
        var name: String
        /// nil: the node's projects folder.
        var location: String?
        var folder: String?
        var goal: String?
        var lead = true
        /// The lead's start adds the folder to the project allow-list (`lead --allow`).
        var allow = false
    }

    static func parse(_ arguments: [String]) -> Asked? {
        var asked: Asked?
        var words = arguments[...]
        var location: String?, folder: String?, goal: String?, lead = true, allow = false
        while let word = words.popFirst() {
            switch word {
            case "--in":
                guard let value = words.popFirst(), !value.isEmpty else { return nil }
                location = value
            case "--folder":
                guard let value = words.popFirst(), !value.isEmpty else { return nil }
                folder = value
            case "--goal":
                guard let value = words.popFirst(), !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                goal = value
            case "--no-lead": lead = false
            case "--allow": allow = true
            default:
                guard asked == nil, !word.hasPrefix("--") else { return nil }
                asked = Asked(name: word)
            }
        }
        guard var asked, goal == nil || lead, !allow || lead else { return nil }
        if let location { asked.location = location }
        asked.folder = folder
        asked.goal = goal
        asked.lead = lead
        asked.allow = allow
        return asked
    }

    static func run(_ arguments: [String], home: String = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory(),
                    nodeRoot: @autoclosure () -> URL = NodeContext.current().root) -> Int32 {
        guard let asked = parse(arguments) else { return Say.usage(usage) }
        // The node's projects folder is read from its settings file, as the command's own read: a node not running yet
        // still has it, and nothing of the node's is asked.
        let location = asked.location ?? NodeSettings.projectsFolder(files: NodeSettings.Files(root: nodeRoot()))
        let plan: ProjectCreation.Plan
        switch ProjectCreation.plan(name: asked.name, folderName: asked.folder ?? ProjectCreation.folderName(for: asked.name),
                                    location: location, home: home) {
        case .failure(let problem): return Say.refused(problem.message)
        case .success(let made): plan = made
        }
        // Nothing is made for a lead the session host would refuse (a folder off the project allow-list), or for a line
        // the node won't add: judged as `project.new` judges it, the list the node's server reads (`ServerStart`'s: the
        // account's home, not `$HOME`).
        if asked.lead {
            let root = nodeRoot()
            if let why = Requests.newProjectAllowRefusal(folder: plan.folder, name: asked.name, in: asked.location.map { _ in (plan.folder as NSString).deletingLastPathComponent },
                                                         allow: asked.allow, list: NodeAllowList.file(root: root, accountHome: VibePaths.accountHome), home: home,
                                                         scratch: root.appendingPathComponent("scratch", isDirectory: true)) {
                return Say.refused(ConfigSeal.inert(why, limit: .max) + " Nothing was made.")
            }
        }
        if let problem = ProjectCreation.create(plan) { return Say.refused(problem.message) }
        let shown = ConfigSeal.inert(ProjectCreation.tildePath(plan.folder, home: home), limit: 200)
        Say.out("made: \(shown), a git repository with a first commit (README.md, .gitignore)")
        guard asked.lead else {
            Say.out("`vibeswitcher lead \(ShellWord.quote(plan.folder)) --goal TEXT` starts its lead")
            return 0
        }
        let arguments = [plan.folder] + (asked.goal.map { ["--goal", $0] } ?? []) + (asked.allow ? ["--allow"] : [])
        CLIOutcome.continuing(with: ["lead"] + arguments)
        let status = LeadCommand.run(arguments)
        if status != 0 {
            // Keep the lead refusal as the reason in the final receipt.
            Platform.Stdio.error("the project is made, its lead isn't started: `vibeswitcher lead \(ShellWord.quote(plan.folder))"
                + (asked.goal == nil ? "" : " --goal TEXT") + "` starts it once what was refused above is done\n")
        }
        return status
    }
}
