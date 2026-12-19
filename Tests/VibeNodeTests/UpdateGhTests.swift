import Foundation
import Testing
import VibeCore
@testable import VibeNode

/// The update check's `gh` (2026-12-06: the Mac's check logged "couldn't look (gh isn't installed (/usr/bin/gh))" every 6
/// hours, gh being Homebrew's): looked for at `/usr/bin`, `/opt/homebrew/bin` and `/usr/local/bin`, under the rule every
/// tool the node runs is held to (only root can change it and its folders); none such: updates aren't checked, and
/// `status` says so and why. An injected file table: no real gh is run.
struct UpdateGhTests {
    typealias Status = Platform.Tools.FileStatus
    static let rootFolder: Status = (0, S_IFDIR | 0o755, false)
    static let rootProgram: Status = (0, S_IFREG | 0o755, true)
    static let userFolder: Status = (501, S_IFDIR | 0o755, false)
    static let userProgram: Status = (501, S_IFREG | 0o755, true)

    /// Root's folders down to `/opt/homebrew/bin` and `/usr/local/bin` (as a Mac admin's Homebrew sets it up by
    /// `sudo`), the user's Homebrew (folders the user owns, gh a link), and `/usr/bin` root's.
    static func table(_ rows: [String: Status]) -> (exists: (String) -> Bool, status: (String) -> Status?) {
        let base: [String: Status] = ["/": rootFolder, "/usr": rootFolder, "/usr/bin": rootFolder, "/usr/local": rootFolder, "/usr/local/bin": rootFolder,
                                      "/opt": rootFolder]
        let all = base.merging(rows) { $1 }
        return ({ all[$0]?.isFile == true }, { all[$0] })
    }

    @Test func ghIsFoundWhereAMacInstallsItUnderTheTrustRule() throws {
        // Homebrew's under a root-owned /opt/homebrew (installed so): taken.
        let rootBrew = Self.table(["/opt/homebrew": Self.rootFolder, "/opt/homebrew/bin": Self.rootFolder, "/opt/homebrew/bin/gh": Self.rootProgram])
        #expect(try UpdateWatch.Looker.gh(exists: rootBrew.exists, status: rootBrew.status).get() == "/opt/homebrew/bin/gh")
        // /usr/local/bin's, root's: taken.
        let local = Self.table(["/usr/local/bin/gh": Self.rootProgram])
        #expect(try UpdateWatch.Looker.gh(exists: local.exists, status: local.status).get() == "/usr/local/bin/gh")
        // /usr/bin's first when there are several.
        let both = Self.table(["/usr/bin/gh": Self.rootProgram, "/usr/local/bin/gh": Self.rootProgram])
        #expect(try UpdateWatch.Looker.gh(exists: both.exists, status: both.status).get() == "/usr/bin/gh")
    }

    /// The user's own Homebrew (this Mac's: the folders the user's, gh a link into its Cellar) isn't run with the user's
    /// GitHub token: not checked, naming it; nothing installed: not checked, naming where it looked.
    @Test func aGhTheUserCanChangeOrNoneMeansUpdatesArentChecked() {
        let userBrew = Self.table(["/opt/homebrew": Self.userFolder, "/opt/homebrew/bin": Self.userFolder, "/opt/homebrew/bin/gh": Self.userProgram])
        guard case .failure(let refused) = UpdateWatch.Looker.gh(exists: userBrew.exists, status: userBrew.status) else { Issue.record("the user's gh was taken"); return }
        #expect(refused.description.hasPrefix(UpdateWatch.notChecked) && refused.description.contains("/opt/homebrew/bin/gh"), "\(refused)")
        guard case .failure(let none) = UpdateWatch.Looker.gh(exists: { _ in false }, status: { _ in nil }) else { Issue.record("found a gh in nothing"); return }
        #expect(none.description.contains("gh isn't installed") && none.description.contains("/opt/homebrew/bin/gh, /usr/local/bin/gh"), "\(none)")
    }

    /// `status` says whether updates are being checked: not, and why; or every 6 hours, with the last look's answer.
    @Test func statusSaysWhetherUpdatesAreChecked() {
        let not = UpdateWatch.statusLine(problem: UpdateWatch.notChecked + "gh isn't installed (none at /usr/bin/gh)", checkedAt: "2026-12-06T08:00:00Z")
        #expect(not == "updates: not being checked: gh isn't installed (none at /usr/bin/gh)")
        let failed = UpdateWatch.statusLine(problem: "offline", checkedAt: nil)
        #expect(failed == "updates: checked every 6 hours, and the last check couldn't look at v2 (offline)")
        let fine = UpdateWatch.statusLine(problem: nil, checkedAt: "2026-12-06T08:00:00Z")
        #expect(fine?.hasPrefix("updates: checked every 6 hours; no newer build on v2") == true, "\(String(describing: fine))")
        #expect(UpdateWatch.statusLine(problem: nil, checkedAt: nil) == nil)
        let check = WireKinds.UpdateCheck.Result(checkedAt: nil, commit: nil, aheadBy: nil, install: nil, problem: UpdateWatch.notChecked + "gh isn't installed",
                                                 running: nil, notice: nil)
        #expect(UpdateWatch.lines(check) == ["updates: not being checked: gh isn't installed"], "\(UpdateWatch.lines(check))")
    }
}
