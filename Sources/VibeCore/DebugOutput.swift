import Foundation

/// Where debug aids (`--capture-window`) may write: scratch places only. Any process of the user's can
/// ask the running app for them, so a path elsewhere could overwrite the user's files.
public enum DebugOutput {
    public static func allowed(_ path: String, home: String = VibePaths.home) -> Bool {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { return false }
        // Refuse if the target itself is a symbolic link before standardizingPath (on Linux Foundation,
        // standardizingPath resolves symlinks), preventing /tmp/shot.png -> ~/.zshrc overwrites.
        var rawInfo = stat()
        if lstat(path, &rawInfo) == 0, (rawInfo.st_mode & S_IFMT) == S_IFLNK { return false }
        let standard = (path as NSString).standardizingPath
        var info = stat()
        if lstat(standard, &info) == 0, (info.st_mode & S_IFMT) == S_IFLNK { return false }
        // Through any symlinked folder (and target) to where it really lands.
        let folder = URL(fileURLWithPath: (standard as NSString).deletingLastPathComponent).resolvingSymlinksInPath().path
        let targetParent = URL(fileURLWithPath: standard).resolvingSymlinksInPath().deletingLastPathComponent().path
        let places = ["/tmp", "/private/tmp", "/private/var/folders",
                      URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().path,
                      ((home as NSString).appendingPathComponent(".vibeswitcher") as NSString).appendingPathComponent("debug")]
        let inAllowed = { (dir: String) in places.contains { dir == $0 || dir.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") } }
        return inAllowed(folder) && inAllowed(targetParent)
    }
}
