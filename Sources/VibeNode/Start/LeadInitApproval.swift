import Foundation
import VibeCore

/// `lead FOLDER --init` where the Mac asks its approval (`NodeClient.approvalRule`; refused there until 2026-12-03). The
/// approval is the server's dialog, shown when `lead` is sent, so the server makes the first commit, not the terminal:
/// the terminal plans (`plan`, touching nothing), lists every file, and sends `lead` with `firstCommit`, the plan's
/// `digest`; the server plans again with this same `LeadInit` and refuses a plan whose digest differs, before asking
/// anything (`Requests.firstCommitPlan`); its dialog names the folder, the file count and the digest's first
/// `shownDigest` characters (`Requests.approvalCard`); once approved it plans a third time, refuses a different digest
/// again, and makes that plan (`make`, which refuses any file not read as planned), then starts the lead.
///
/// Narrower than the terminal's own commit on Linux: a link anywhere in the plan is refused (`linkRefusal`), since the
/// server, not a terminal the user watches, writes it as the user. Linux keeps its path: its terminal commits after the
/// typed code (`.commitHere`).
extension LeadInit {
    /// What the terminal does with `--init`: make the first commit itself after the typed code (Linux, as `git init` in
    /// a terminal is), or send the plan's digest with `lead` for the server to make after its dialog (the Mac).
    public enum TerminalStep: Equatable, Sendable {
        case commitHere(Plan)
        case sendDigest(Plan, digest: String)
    }

    /// The terminal's step for `--init` in `folder` (`approval`: the server is on the Mac's rule), or why none.
    public static func terminalStep(_ folder: String, approval: Bool, home: String, scratch: URL) -> Result<TerminalStep, Refusal> {
        plan(folder, home: home, scratch: scratch).flatMap { plan in
            guard approval else { return .success(.commitHere(plan)) }
            if let refused = linkRefusal(plan) { return .failure(refused) }
            return .success(.sendDigest(plan, digest: digest(plan)))
        }
    }

    /// How many of the digest's hex digits the dialog and the terminal show.
    public static let shownDigest = 12

    /// Whether `text` is a digest as `digest` writes one: 64 lowercase hex digits.
    public static func isDigest(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    /// SHA-256 (lowercase hex) of everything in `plan` that shapes the commit, each field length-prefixed so no two
    /// plans read the same: the folder (its path, device and inode), the branch, the author, each committed path in
    /// order with what it was read as (kind, size, mode, bytes' hash; the .gitignore made by its own bytes), the files
    /// left out, and whether a .gitignore is made.
    public static func digest(_ plan: Plan) -> String {
        var data = Data()
        func field(_ text: String) {
            data.append(contentsOf: Array("\(text.utf8.count):".utf8))
            data.append(contentsOf: Array(text.utf8))
        }
        field("lead-init-plan-1")
        field(plan.folder)
        field(String(plan.device))
        field(String(plan.inode))
        field(plan.branch)
        field(plan.identity.name)
        field(plan.identity.email)
        field(plan.addsGitignore ? "adds .gitignore" : "keeps .gitignore")
        field(String(plan.files.count))
        for path in plan.files {
            field(path)
            if plan.addsGitignore, path == ".gitignore" {
                field("made")
                field(gitignore)
            } else if let print = plan.fingerprints[path] {
                field(print.link ? "link" : print.executable ? "executable" : "file")
                field(String(print.bytes))
                field(print.sha256)
            } else {
                field("unread")
            }
        }
        field(String(plan.leftOut.count))
        for path in plan.leftOut { field(path) }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Why the Mac's server won't commit `plan`: a link in it (where it leads isn't shown in the dialog), or nil.
    public static func linkRefusal(_ plan: Plan) -> Refusal? {
        guard let link = plan.files.first(where: { plan.fingerprints[$0]?.link == true }) else { return nil }
        return Refusal("\(ConfigSeal.inert(link, limit: 200)) is a link: where the Mac asks its approval, --init commits no link; "
                       + "make the first commit yourself (git add, git commit), then start the lead")
    }

    /// What the terminal shows before the Mac's dialog: `words` (every committed name), the plan's digest the dialog
    /// will name, and that the server makes it only after the dialog, refusing any change.
    public static func approvalWords(_ plan: Plan, digest: String) -> String {
        var text = words(plan, ending: false)
        text += "\nPlan \(digest.prefix(shownDigest)) (the Mac's dialog names it): the node makes this commit once you approve, "
            + "and refuses it if anything in the folder was added, changed or removed since this list. Nothing of the folder's runs (no hooks, no filters)."
        return text
    }
}
