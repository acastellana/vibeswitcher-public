#if canImport(Darwin)
import Foundation

extension Platform.HomeFolders {
    public static let entryFlags: Int32 = AT_SYMLINK_NOFOLLOW
    public static let sealedNames = ["Library", "Desktop", "Documents", "Downloads", "Pictures", "Music", "Movies"]
}
#endif
