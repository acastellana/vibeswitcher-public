import Foundation

/// A copy of the app that isn't the installed one: a build folder's binary, a worktree's or a clone's bundle. On
/// 2026-11-29 a worker typed `.build/debug/vibeswitcher …` in a clone; on this Mac's case-insensitive disk that is the
/// Mac app's own binary, which started with the worker's environment (your HOME, no sandbox home), wrote your
/// ~/.vibeswitcher/debug/app.log, replaced ~/.vibeswitcher/bin/vibeswitcher-hook with its own build, tried to hand your
/// session host over to its build, and marked two real shell requests' ends as told (docs/lead/incidents.md).
///
/// What counts as one is read from the executable's own path alone, symlinks resolved, without its case: it's not in an
/// app bundle (`<name>.app/Contents/MacOS/<program>`: a build folder's bare binary), or a folder on its way is `.build`
/// (SwiftPM's), `DerivedData` (Xcode's), `.vibeswitcher` (where the worktrees and clones are, and the state folder: the
/// installed app is never under one), or the bundle sits in a folder named `build` (scripts/build-app.sh's
/// `build/VibeSwitcher.app`, before `--install` copies it to /Applications). The installed app,
/// /Applications/VibeSwitcher.app/Contents/MacOS/VibeSwitcher (scripts/build-app.sh --install, through
/// scripts/lib/install-app.sh, is the only install), has none of these, wherever /Applications is spelled from, and
/// nor does a copy macOS runs from elsewhere (App Translocation's folder, ~/Applications, a moved bundle).
///
/// Not its signature: scripts/build-app.sh signs ad hoc when the local signing identity's keychain isn't there, so the
/// installed app can itself be ad hoc, and a launch check keyed on it could refuse the app you use. Refusing to start
/// for you would be worse than the incident; a path test can't do that to /Applications.
public enum DevCopy {
    /// Folders no installed copy is under, without their case.
    static let strayFolders: Set<String> = [".build", "deriveddata", ".vibeswitcher"]

    /// A variable naming a stand-in for the account's home, for tests: its `.vibeswitcher` counts as the real state
    /// folder too. Only ever in addition to the account's own home (from the user database), so it can add refusals and
    /// never take one away.
    public static let standInVariable = "VIBESWITCHER_STANDIN_ACCOUNT_HOME"

    /// Whether the program at `executable` is a copy that isn't the installed app (see above). Symlinks resolved first,
    /// when it exists.
    public static func isStray(executable: String) -> Bool {
        let path = realPath(executable) ?? (executable as NSString).standardizingPath
        let parts = path.split(separator: "/").map { String($0).folding(options: [.caseInsensitive], locale: nil) }
        if parts.contains(where: strayFolders.contains) { return true }
        // `<name>.app/Contents/MacOS/<program>`, the bundle not in a `build` folder.
        guard parts.count >= 4 else { return true }
        let n = parts.count
        guard parts[n - 2] == "macos", parts[n - 3] == "contents", parts[n - 4].hasSuffix(".app"), parts[n - 4] != ".app" else { return true }
        return n >= 5 && parts[n - 5] == "build"
    }

    /// The homes whose own state counts as the account's: the account's, and a test's stand-in (`standInVariable`).
    public static func accountHomes(environment: [String: String] = ProcessInfo.processInfo.environment,
                                    accountHome: String = VibePaths.accountHome) -> [String] {
        var homes = [accountHome]
        if let standIn = environment[standInVariable], standIn.hasPrefix("/") { homes.append(standIn) }
        return homes
    }

    /// Whether `path` is `home` or its `.vibeswitcher`, for any of `homes`, however it's spelled.
    static func isAccount(home path: String, homes: [String]) -> Bool {
        homes.contains { home in same(path, home) }
    }

    static func same(_ a: String, _ b: String) -> Bool {
        let left = URL(fileURLWithPath: a, isDirectory: true), right = URL(fileURLWithPath: b, isDirectory: true)
        return left.standardizedFileURL.path == right.standardizedFileURL.path
            || left.resolvingSymlinksInPath().path == right.resolvingSymlinksInPath().path
    }

    /// Why the copy at `executable` won't run with this environment, or nil when it may: it's a copy that isn't the
    /// installed app, and the state folder it would use (`VibePaths.root`) or the home whose agents' configs it would
    /// edit (`VibePaths.home`) is the account's own. A sandbox (scripts/sandbox-app.sh: HOME, CFFIXED_USER_HOME and
    /// VIBESWITCHER_HOME in its state folder), the test suite's scratch home (scripts/test.sh) and the benches' (a
    /// scratch CFFIXED_USER_HOME) move both, and run as before. One line, for stderr.
    public static func refusal(executable: String, environment: [String: String] = ProcessInfo.processInfo.environment,
                               accountHome: String = VibePaths.accountHome) -> String? {
        guard isStray(executable: executable) else { return nil }
        let homes = accountHomes(environment: environment, accountHome: accountHome)
        let root = VibePaths.root(environment: environment, fallbackHome: accountHome)
        let home = VibePaths.home(environment: environment, fallbackHome: accountHome)
        let ownRoot = homes.contains { VibePaths.isAccountRoot(root, accountHome: $0) }
        guard ownRoot || isAccount(home: home, homes: homes) else { return nil }
        return "VibeSwitcher: refusing to run \(executable): it is a development copy, not the installed app, and it would "
            + "run on your own state (\(ownRoot ? root.path : home)). Run it in the sandbox: bash scripts/sandbox-app.sh run "
            + "(or give it a scratch HOME, CFFIXED_USER_HOME and VIBESWITCHER_HOME)."
    }

    /// This process's own executable, as it was started (`Platform.ProcessSelf.executablePath`).
    public static func ownExecutable() -> String {
        Platform.ProcessSelf.executablePath() ?? CommandLine.arguments.first ?? ""
    }

    /// The first thing the app does (Sources/VibeSwitcher/main.swift): a copy that isn't the installed app, on the
    /// account's own state, says why on stderr and exits, before it writes anything (its log, the hook, a state file)
    /// or reaches the session host.
    public static func refuseIfStray() {
        guard let why = refusal(executable: ownExecutable()) else { return }
        Platform.Stdio.error(why + "\n")
        exit(78)
    }

    static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
