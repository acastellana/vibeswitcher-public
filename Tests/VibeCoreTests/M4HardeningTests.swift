import Foundation
import Testing
@testable import VibeCore

struct M4HardeningTests: LeadTeamFixture {
    let temp = Scratch()
    let vault: LeadVault
    init() { vault = Self.newVault(in: temp) }

    @Test func doneCheckCommandRejectsNonIdentifierNamesAndShellQuotes() {
        let hostile = ["'; echo pwned; 'Lint", "GoodLint"]
        let suites = ["$(id)Tests", "GoodTests"]
        let built = LeadDoneCheck.command(task: nil, workflow: nil, test: "bash scripts/test.sh", lints: hostile, suites: suites)
        #expect(built?.command == "bash scripts/test.sh --filter 'GoodLint|GoodTests'", "\(String(describing: built))")
        // Only hostile lint names: returns nil instead of building a command.
        #expect(LeadDoneCheck.command(task: nil, workflow: nil, test: "bash scripts/test.sh", lints: ["'; id; 'Lint"], suites: []) == nil)
    }

    @Test func readOnlyCommandBlocksSymlinkWithDelimiterCharacters() throws {
        let worktree = temp.url("wt")
        let outside = temp.url("outside")
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let secret = outside.appendingPathComponent("secret.txt")
        try "TOPSECRET".write(to: secret, atomically: true, encoding: .utf8)
        for name in ["a:b", "foo=bar", "x,y"] {
            let link = worktree.appendingPathComponent(name)
            try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: secret.path)
            let allowed = ReadOnlyCommand.allows("head \(name)", in: .init(root: worktree.path, cwd: worktree.path))
            #expect(!allowed, "symlink \(name) must not be auto-allowed")
        }
        // Normal regular file inside worktree is still allowed.
        try "hello".write(to: worktree.appendingPathComponent("ok.txt"), atomically: true, encoding: .utf8)
        #expect(ReadOnlyCommand.allows("head ok.txt", in: .init(root: worktree.path, cwd: worktree.path)))
    }

    @Test func keptImagesConfinesWorkerPathsAndBlocksSymlinks() throws {
        let root = temp.url("repo")
        let worktree = temp.url("wt")
        let outside = temp.url("outside")
        for dir in [root, worktree, outside] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        // Minimal 1x1 PNG bytes.
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
                        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
                        0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
                        0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
                        0x42, 0x60, 0x82])
        let outShot = outside.appendingPathComponent("secret.png")
        try png.write(to: outShot)
        let escapeLink = worktree.appendingPathComponent("link.png")
        try FileManager.default.createSymbolicLink(atPath: escapeLink.path, withDestinationPath: outShot.path)
        let kept = KeptImages(folder: root.appendingPathComponent(".vibeswitcher").path)
        #expect(throws: KeptImages.Refusal.self) {
            _ = try kept.keep([outShot.path], as: "evidence/t1/1", relativeTo: worktree.path, confinedTo: [worktree.path])
        }
        #expect(throws: KeptImages.Refusal.self) {
            _ = try kept.keep(["link.png"], as: "evidence/t1/2", relativeTo: worktree.path, confinedTo: [worktree.path])
        }
        #expect(throws: KeptImages.Refusal.self) {
            _ = try kept.keep(["~/Desktop/secret.png"], as: "evidence/t1/3", relativeTo: worktree.path, confinedTo: [worktree.path])
        }
        // Regular image inside worktree succeeds.
        let inShot = worktree.appendingPathComponent("ok.png")
        try png.write(to: inShot)
        let saved = try kept.keep(["ok.png"], as: "evidence/t1/4", relativeTo: worktree.path, confinedTo: [worktree.path])
        #expect(saved.count == 1)
    }

    @Test func remoteGateUsesRightmostNonLoopbackForwardedFor() {
        #expect(RemoteGate.source(login: "me", forwardedFor: "1.2.3.4, 100.64.0.7") == "me|100.64.0.7")
        #expect(RemoteGate.source(login: "me", forwardedFor: "1.2.3.4, 100.64.0.7, 127.0.0.1") == "me|100.64.0.7")
        #expect(RemoteGate.source(login: "me", forwardedFor: "100.64.0.7, 127.0.0.1") == "me|100.64.0.7")
    }

    @Test func debugOutputRejectsSymlinkTargetsAndNonDebugVibeSwitcherPaths() throws {
        let dir = temp.url("debug-dir")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent("target.txt")
        try "# rc".write(to: target, atomically: true, encoding: .utf8)
        let link = dir.appendingPathComponent("shot.png")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: target.path)
        #expect(!DebugOutput.allowed(link.path, home: "/Users/someone"))
        #expect(!DebugOutput.allowed("/Users/someone/.vibeswitcher/vault.sealed", home: "/Users/someone"))
        #expect(!DebugOutput.allowed("/Users/someone/.vibeswitcher/debug/a\0b.png", home: "/Users/someone"))
        #expect(DebugOutput.allowed("/Users/someone/.vibeswitcher/debug/real.png", home: "/Users/someone"))
    }

    @Test func porterForwardsBaseAndRecordsForWorkerPermissionHook() {
        let helper = SessionHelper(role: "worker", root: "/r/main", task: "t1", base: "develop", records: "docs/lead")
        let argv = Porter.command(.init(mode: .permission, args: []), helper: helper, caller: 42)
        #expect(argv.contains("--base") && argv.contains("develop"))
        #expect(argv.contains("--records") && argv.contains("docs/lead"))
    }

    @Test func leadLaunchDeniesGitAddWithFlagsTouchingRecords() {
        let rules = LeadLaunch.deny(.worker, base: "main", records: "docs/lead")
        #expect(rules.contains("Bash(git add * docs/lead*)"))
    }

    @Test func boardStoreAppendRegularRefusesSymlink() throws {
        let dir = temp.url("records")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent("target.txt")
        try "orig".write(to: target, atomically: true, encoding: .utf8)
        let link = dir.appendingPathComponent("progress.md")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: target.path)
        #expect(throws: Error.self) {
            try BoardStore.appendRegular(Data("bad".utf8), to: link.path)
        }
        #expect((try? String(contentsOf: target, encoding: .utf8)) == "orig")
    }
}
