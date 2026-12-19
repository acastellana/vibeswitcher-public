import Foundation
import Testing
@testable import VibeCore

/// 2026-11-29: a worker typed `.build/debug/vibeswitcher wire-vectors …` in a clone; on this Mac's case-insensitive disk
/// that is the Mac app's own binary, which ran on the user's real state. No session VibeSwitcher starts (lead, worker,
/// verifier) runs a copy of the app that isn't the installed one: its `PreToolUse` hook refuses the program
/// `vibeswitcher` by its name in any folder and letter case, behind every wrapper the git guard reads, and its deny
/// rules name the usual spellings. The sandbox scripts are the way to run one. Nothing here runs it: the lines are only
/// read.
struct RefusedDevAppTests {
    let temp = Scratch()
    typealias Guard = RefusedGitSpellingsTests.Guard

    static let roles: [LeadLaunch.Role] = [.lead, .worker, .verifier]

    /// Every spelling of a build's app binary the contract names, and the wrappers the guard reads.
    static let refusedSpellings = [
        ".build/debug/vibeswitcher wire-vectors --out x", ".build/debug/vibeswitcher", ".build/release/VibeSwitcher",
        ".build/debug/VibeSwitcher --dump", ".BUILD/DEBUG/VIBESWITCHER", ".Build/Release/vibeSwitcher --toggle",
        ".build/arm64-apple-macosx/debug/vibeswitcher", ".build/arm64-apple-macosx/release/VibeSwitcher x",
        "./.build/debug/vibeswitcher", "./.build/release/VibeSwitcher", "././.build/debug/vibeswitcher",
        "/Users/someone/dev/vibeswitcher/.build/debug/vibeswitcher wire-vectors",
        "/Users/someone/dev/vibeswitcher/.vibeswitcher/v2-nodeid/.build/debug/VibeSwitcher",
        "~/dev/vibeswitcher/.build/release/vibeswitcher", "../.build/debug/vibeswitcher", "x/../.build/debug/vibeswitcher",
        "env .build/debug/vibeswitcher", "/usr/bin/env .build/debug/vibeswitcher", "env -i .build/release/VibeSwitcher",
        "env FOO=1 .build/debug/vibeswitcher", "exec .build/debug/vibeswitcher", "exec ./.build/release/VibeSwitcher x",
        "command .build/debug/vibeswitcher", "nohup .build/debug/vibeswitcher &", "nice -n 5 .build/debug/vibeswitcher",
        "time .build/debug/vibeswitcher", "caffeinate -i .build/debug/vibeswitcher", "vs-heavy .build/debug/vibeswitcher",
        "sudo .build/debug/vibeswitcher", "xcrun .build/debug/vibeswitcher", "arch -arm64 .build/debug/vibeswitcher",
        "noglob .build/debug/vibeswitcher", "FOO=1 .build/debug/vibeswitcher", "HOME=/x .build/debug/vibeswitcher",
        "'.build/debug/vibeswitcher' x", "\".build/debug/VibeSwitcher\" x", "\\.build/debug/vibeswitcher",
        // A build's bundle (scripts/build-app.sh's build/VibeSwitcher.app), or the binary from its own folder.
        "build/VibeSwitcher.app/Contents/MacOS/VibeSwitcher", "./VibeSwitcher", "./vibeswitcher --dump",
        "/Users/someone/.vibeswitcher/worktrees/t/build/VibeSwitcher.app/Contents/MacOS/VibeSwitcher",
    ]

    /// In a compound line, as `RefusedGitSpellingsTests.refusedCompounds` puts git.
    static let refusedCompounds = [
        "cd /x && .build/debug/vibeswitcher wire-vectors", "cd .build/debug && ./VibeSwitcher", "true; .build/debug/vibeswitcher",
        "(.build/debug/vibeswitcher)", "swift build && .build/debug/vibeswitcher", "echo $(.build/debug/vibeswitcher --dump)",
        "{ .build/debug/vibeswitcher; }", "if true; then .build/release/VibeSwitcher; fi", ".build/debug/vibeswitcher & sleep 1",
        "git status\n.build/debug/vibeswitcher", "find .build -name x -exec .build/debug/vibeswitcher \\;",
        "echo x | xargs .build/debug/vibeswitcher", "for f in a; do .build/debug/vibeswitcher; done",
        "if [[ -n x ]] .build/debug/vibeswitcher", "function f { .build/debug/vibeswitcher; }",
    ]

    /// Reading, building and signing-checking a build, and the sandbox scripts: refused by nothing new. The installed
    /// app's own path, and the helpers whose names start the same, aren't the app's copies.
    static let harmless = [
        "ls .build/debug/", "ls -la .build/debug/VibeSwitcher", "file .build/debug/VibeSwitcher", "codesign -dv .build/debug/VibeSwitcher",
        "dyld_info -disassemble .build/debug/VibeSwitcher", "swift build --product VibeSwitcher", "grep -rn vibeswitcher Sources",
        "bash scripts/sandbox-app.sh run", "bash scripts/sandbox-app.sh chat", "scripts/sandbox-app.sh quit",
        "bash scripts/test.sh --filter RefusedDevAppTests", "cat .build/sandbox/app.log", "echo .build/debug/vibeswitcher",
        ".build/debug/vibeswitcher-hook claude", ".build/debug/vibeswitcher-mcp --help", ".build/debug/vibeswitcher-host --version",
        "/Applications/VibeSwitcher.app/Contents/MacOS/VibeSwitcher --dump",
        "~/Applications/VibeSwitcher.app/Contents/MacOS/VibeSwitcher --toggle",
        // The bare name, found on PATH, as the user guide gives the installed app's commands.
        "VibeSwitcher --toggle", "vibeswitcher --dump",
        "ls ~/.vibeswitcher/bin", "shasum -a 256 ~/.vibeswitcher/bin/vibeswitcher-hook",
    ]

    @Test func everyRoleRefusesABuildOfTheAppInEverySpelling() throws {
        for role in Self.roles {
            let roleGuard = try Guard(role, temp: temp)
            for line in Self.refusedSpellings + Self.refusedCompounds {
                #expect(try roleGuard.hookDenies(line, cwd: roleGuard.root), "\(role) hook: \(line)")
            }
            // The deny rules, a first layer that holds even if the hook doesn't run: the forms a rule can name.
            for line in [".build/debug/vibeswitcher wire-vectors", ".build/release/VibeSwitcher", "./.build/debug/vibeswitcher",
                         "./.build/release/VibeSwitcher --dump", "env .build/debug/vibeswitcher", "exec .build/debug/VibeSwitcher"] {
                #expect(LeadGuardRailsTests.denied(line, by: roleGuard.deny), "\(role) rules: \(line)")
            }
        }
    }

    @Test func readingBuildingAndTheSandboxScriptsAreAsBefore() throws {
        for role in Self.roles {
            let roleGuard = try Guard(role, temp: temp)
            for line in Self.harmless {
                #expect(try !roleGuard.hookDenies(line, cwd: roleGuard.root), "\(role) hook: \(line)")
                #expect(!LeadGuardRailsTests.denied(line, by: LeadLaunch.devApp), "\(role) rules: \(line)")
            }
        }
    }

    @Test func itsRefusalSaysWhatItIsAndHowToRunItInTheSandbox() throws {
        let refusal = try #require(RefusedGit.refusal(in: "exec .build/debug/vibeswitcher wire-vectors"))
        #expect(refusal == .devApp(".build/debug/vibeswitcher"))
        for words in ["copy of the VibeSwitcher app", "`.build/debug/vibeswitcher`", "case-insensitive", "real state",
                      "bash scripts/sandbox-app.sh run"] {
            #expect(refusal.reason.contains(words), "\(words): \(refusal.reason)")
        }
        #expect(LeadLaunch.codexUnenforced.contains { $0.rule.contains(".build/*/vibeswitcher") })
    }
}
