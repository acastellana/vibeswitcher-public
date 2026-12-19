import Foundation
import Testing
@testable import VibeCore

/// 2026-11-29: a clone's `.build/debug/vibeswitcher` (the Mac app's binary, on this case-insensitive disk) ran on the
/// user's real state. A copy that isn't the installed app runs only on a scratch state folder and home (`DevCopy`), and
/// never puts its hook binary in place of the account's (`HookInstaller.binaryRefusal`). The account's home here is
/// always a scratch stand-in: nothing reads or writes the real one.
struct DevCopyTests {
    let temp = Scratch()

    /// Where the installed app runs from, in every spelling macOS may give it: never a stray, so never refused.
    static let installed = [
        "/Applications/VibeSwitcher.app/Contents/MacOS/VibeSwitcher", "/applications/vibeswitcher.app/contents/macos/vibeswitcher",
        "/Applications//VibeSwitcher.app/Contents/MacOS/VibeSwitcher", "/Users/someone/Applications/VibeSwitcher.app/Contents/MacOS/VibeSwitcher",
        "/private/var/folders/xy/T/AppTranslocation/0A1B/d/VibeSwitcher.app/Contents/MacOS/VibeSwitcher",
        "/Applications/VibeSwitcher.app/Contents/MacOS/vibeswitcher-hook",
    ]

    /// Copies that aren't: a build folder's binary, a worktree's or a clone's, Xcode's, build-app.sh's bundle before
    /// `--install`, a bare program.
    static let strays = [
        "/Users/someone/dev/vibeswitcher/.build/debug/VibeSwitcher", "/Users/someone/dev/vibeswitcher/.build/debug/vibeswitcher",
        "/Users/someone/dev/vibeswitcher/.vibeswitcher/v2-nodeid/.build/debug/vibeswitcher",
        "/Users/someone/dev/vibeswitcher/.vibeswitcher/worktrees/t/.build/arm64-apple-macosx/release/VibeSwitcher",
        "/Users/someone/dev/vibeswitcher/.BUILD/Release/VibeSwitcher",
        "/Users/someone/dev/vibeswitcher/build/VibeSwitcher.app/Contents/MacOS/VibeSwitcher",
        "/Users/someone/dev/vibeswitcher/.vibeswitcher/worktrees/t/build/VibeSwitcher.app/Contents/MacOS/VibeSwitcher",
        "/Users/someone/Library/Developer/Xcode/DerivedData/VS-abc/Build/Products/Debug/VibeSwitcher.app/Contents/MacOS/VibeSwitcher",
        "/Users/someone/.vibeswitcher/bin/VibeSwitcher.app/Contents/MacOS/VibeSwitcher",
        "/usr/local/bin/vibeswitcher", "VibeSwitcher", "/Contents/MacOS/VibeSwitcher", "/.app/Contents/MacOS/VibeSwitcher",
        "/Users/someone/dev/vibeswitcher/.build/debug/vibeswitcher-hook",
    ]

    @Test func theInstalledAppIsNeverAStrayAndABuildAlwaysIs() {
        for path in Self.installed { #expect(!DevCopy.isStray(executable: path), "\(path)") }
        for path in Self.strays { #expect(DevCopy.isStray(executable: path), "\(path)") }
    }

    /// A link is read as what it points at: a link in /Applications to a build is a build, and one from a folder on
    /// PATH to the installed app is the installed app.
    @Test func aLinkIsReadAsWhatItPointsAt() throws {
        let base = temp.url("links")
        let build = base.appendingPathComponent(".build/debug/VibeSwitcher")
        let bundle = base.appendingPathComponent("Apps/Installed.app/Contents/MacOS/Installed")
        for file in [build, bundle] {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
        }
        let toBuild = base.appendingPathComponent("Apps/Fake.app/Contents/MacOS/Fake")
        try FileManager.default.createDirectory(at: toBuild.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: toBuild, withDestinationURL: build)
        let onPath = base.appendingPathComponent("bin/vibeswitcher")
        try FileManager.default.createDirectory(at: onPath.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: onPath, withDestinationURL: bundle)
        #expect(DevCopy.isStray(executable: toBuild.path))
        #expect(!DevCopy.isStray(executable: onPath.path))
    }

    static let build = "/Users/someone/dev/vibeswitcher/.build/debug/vibeswitcher"
    static let app = "/Applications/VibeSwitcher.app/Contents/MacOS/VibeSwitcher"

    /// A stray on the account's own state folder or home is refused, in one line that says what it is and how to run it
    /// in the sandbox; the sandbox's, the tests' and the benches' scratch homes let it run; the installed app always runs.
    @Test func aStrayRunsOnlyOnAScratchStateFolderAndHome() throws {
        let account = temp.url("account").path, scratch = temp.url("sandbox").path
        // The worker's environment on 2026-11-29: the user's HOME, no sandbox variable.
        let incident = ["HOME": account, "PATH": "/usr/bin:/bin"]
        let why = try #require(DevCopy.refusal(executable: Self.build, environment: incident, accountHome: account))
        for words in ["refusing to run \(Self.build)", "development copy, not the installed app", account + "/.vibeswitcher",
                      "bash scripts/sandbox-app.sh run"] {
            #expect(why.contains(words), "\(words): \(why)")
        }
        #expect(!why.contains("\n"))
        // No HOME at all: the account's, from the user database.
        #expect(DevCopy.refusal(executable: Self.build, environment: [:], accountHome: account) != nil)
        // VIBESWITCHER_HOME moved but HOME still the account's: the agents' configs there would be its to edit.
        #expect(DevCopy.refusal(executable: Self.build, environment: ["HOME": account, "VIBESWITCHER_HOME": scratch + "/v"], accountHome: account) != nil)
        // A scratch HOME but VIBESWITCHER_HOME the account's own folder, however spelled.
        #expect(DevCopy.refusal(executable: Self.build, environment: ["HOME": scratch, "VIBESWITCHER_HOME": account + "/x/../.vibeswitcher/"],
                                accountHome: account) != nil)

        // scripts/sandbox-app.sh's: HOME, CFFIXED_USER_HOME and VIBESWITCHER_HOME in its state folder.
        let sandbox = ["HOME": scratch + "/home", "CFFIXED_USER_HOME": scratch + "/home", "VIBESWITCHER_HOME": scratch + "/home/.vibeswitcher"]
        #expect(DevCopy.refusal(executable: Self.build, environment: sandbox, accountHome: account) == nil)
        // The benches': a scratch CFFIXED_USER_HOME alone, HOME still the account's (scripts/chat-bench-perf.sh).
        #expect(DevCopy.refusal(executable: Self.build, environment: ["HOME": account, "CFFIXED_USER_HOME": scratch], accountHome: account) == nil)
        // The installed app, on the account's own state as always.
        #expect(DevCopy.refusal(executable: Self.app, environment: incident, accountHome: account) == nil)
        #expect(DevCopy.refusal(executable: Self.app, environment: [:], accountHome: account) == nil)
    }

    /// The tests' stand-in for the account's home counts as the account's too, and only ever as well as it: it can't
    /// make the account's own state a stray's.
    @Test func aStandInHomeAddsRefusalsAndTakesNoneAway() {
        let account = temp.url("account").path, standIn = temp.url("stand-in").path
        let onStandIn = ["HOME": standIn, "CFFIXED_USER_HOME": standIn, DevCopy.standInVariable: standIn]
        #expect(DevCopy.refusal(executable: Self.build, environment: onStandIn, accountHome: account) != nil)
        #expect(DevCopy.refusal(executable: Self.build, environment: ["HOME": standIn, "CFFIXED_USER_HOME": standIn], accountHome: account) == nil)
        let elsewhere = ["HOME": account, DevCopy.standInVariable: standIn]
        #expect(DevCopy.refusal(executable: Self.build, environment: elsewhere, accountHome: account) != nil)
        #expect(DevCopy.refusal(executable: Self.app, environment: onStandIn, accountHome: account) == nil)
        #expect(DevCopy.accountHomes(environment: [DevCopy.standInVariable: "relative"], accountHome: account) == [account])
    }

    /// The hook binary every session's hooks run is the account's to replace only from an installed app's bundle; a
    /// scratch home's (the sandbox's, a test's) takes any, and the installed app's own always goes in.
    @Test func theAccountsHookIsNeverReplacedFromOutsideAnInstalledBundle() {
        let account = temp.url("account").path, scratch = temp.url("sandbox").path
        let own = URL(fileURLWithPath: account + "/.vibeswitcher/bin/vibeswitcher-hook")
        let fromBuild = URL(fileURLWithPath: "/Users/someone/dev/vibeswitcher/.build/debug/vibeswitcher-hook")
        let fromApp = URL(fileURLWithPath: "/Applications/VibeSwitcher.app/Contents/MacOS/vibeswitcher-hook")
        let why = HookInstaller.binaryRefusal(source: fromBuild, target: own, homes: [account])
        #expect(why == "not replacing \(own.path) with \(fromBuild.path): it isn't the installed app's hook")
        #expect(HookInstaller.binaryRefusal(source: fromBuild, target: URL(fileURLWithPath: account + "/./.vibeswitcher/bin/vibeswitcher-hook"),
                                            homes: [account]) != nil)
        #expect(HookInstaller.binaryRefusal(source: URL(fileURLWithPath: scratch + "/bundled-hook"), target: own, homes: [account]) != nil)
        #expect(HookInstaller.binaryRefusal(source: fromApp, target: own, homes: [account]) == nil)
        #expect(HookInstaller.binaryRefusal(source: fromBuild, target: URL(fileURLWithPath: scratch + "/.vibeswitcher/bin/vibeswitcher-hook"),
                                            homes: [account]) == nil)
    }
}
