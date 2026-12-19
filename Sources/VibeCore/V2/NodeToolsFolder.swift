import Foundation

/// The helper commands' folder a Linux node's sessions find by name (`vs-heavy`, `vs-show`, `vs-ask`, `vs-shell`,
/// `vs-errand`, `vs-wallet`): `<prefix>/current/Resources/bin`, through the builds folder's `current` link, never the
/// folder of the build the host started from.
///
/// A session's PATH is fixed when it starts, and a node's sessions outlive its builds: `vibeswitcher update` and
/// `vs switch` hand the host over to another build in the same process, and every session started before keeps its
/// environment. With the started build's own `<prefix>/<commit>/Resources/bin` on its PATH a session ran the old
/// build's tools until it was restarted, and found none the old build lacked (linuxhost, 2026-11-30: `vs-show: command
/// not found` in a lead started on 50ba647d after the node was updated to 2371e282). Through `current` it finds the
/// tools of the build `current` names now: the switch's follow-up moves it (`SwitchFollowUp.moveCurrent`), as an
/// install does, back and forth, a relative link renamed over the old one.
///
/// **Who can write it.** `current` is an entry of the builds folder (`~/.vibeswitcher/v2/builds`), the account's: the
/// installer and the switch write it, and so could any process of the account, as it can already write every build's
/// `Resources/bin` (which `build-info` doesn't hash). What stands in its way:
/// - A session in a box sees the builds folder read-only (`SandboxPlanner`: the whole folder, at its own path, so the
///   link follows a switch inside too): rename onto `current` is EROFS there.
/// - Outside a box, the builds folder is a `.listing` row of the config seal (`LinuxSealList`): a `current` moved by
///   anything but a sealed switch or install (`SwitchSealCheck`) is a held change, which holds every new worker,
///   verifier and merge until the user accepts it. A detector, not a lock: a session running then already finds what
///   the moved link names.
/// - The folder stays last on a session's PATH (`HostImages.sessionEnvironment`): only the `vs-*` names are found there,
///   never a `git`, `sh` or `node` ahead of root's.
///
/// Taken only when `current` is what the installer and the follow-up write: a link (no further link: its parent is the
/// prefix, by `realpath`) whose text is a commit's folder name in the prefix, whose `Resources/bin` holds `vs-heavy`.
/// Anything else (no `current`, an absolute link, a link to elsewhere, a build without the tools) gives nil, and the
/// host keeps the started build's own folder, as before.
public enum NodeToolsFolder {
    /// The builds folder's link to the build `vs` runs (`SwitchFollowUp.currentLink`).
    public static let currentLink = "current"
    /// The tools' folder in a build.
    public static let relative = "Resources/bin"

    /// `<prefix>/current/Resources/bin`, by spelling alone.
    public static func entry(prefix: String) -> String {
        prefix + "/" + currentLink + "/" + relative
    }

    /// The entry for the installed build at `nodeRoot` (the host's `--node-root`, `<prefix>/<commit>`), its prefix by
    /// `realpath`, when the build's folder is named for a commit and `current` is as the type's comment says; nil
    /// otherwise.
    public static func following(nodeRoot: String) -> String? {
        guard let build = realPath(nodeRoot) else { return nil }
        let prefix = (build as NSString).deletingLastPathComponent
        guard isCommit((build as NSString).lastPathComponent), prefix != "/" else { return nil }
        return checked(prefix: prefix)
    }

    /// `entry(prefix:)` when `<prefix>/current` is a link whose text is a commit, naming that folder of the prefix (by
    /// `realpath`, so no other link is on the way), and its `Resources/bin` holds an executable `vs-heavy`; nil otherwise.
    public static func checked(prefix: String) -> String? {
        let link = prefix + "/" + currentLink
        var info = stat()
        guard lstat(link, &info) == 0, info.st_mode & S_IFMT == S_IFLNK,
              let text = try? FileManager.default.destinationOfSymbolicLink(atPath: link), isCommit(text),
              let target = realPath(link), target == prefix + "/" + text else { return nil }
        let folder = entry(prefix: prefix)
        return FileManager.default.isExecutableFile(atPath: folder + "/" + TestLock.command) ? folder : nil
    }

    /// 40 lowercase hex digits (`NodeUnit.isCommit`).
    static func isCommit(_ name: String) -> Bool {
        name.utf8.count == 40 && name.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    static func realPath(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }
}
