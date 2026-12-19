#if os(Linux)
import Foundation

extension Platform.HomeFolders {
    /// `AT_NO_AUTOMOUNT` by its number (0x800, the kernel's own): glibc shows the name only under `_GNU_SOURCE`, which
    /// Swift's Glibc module is built without (CVibePlatform.h says why nothing here may define it).
    public static let entryFlags: Int32 = AT_SYMLINK_NOFOLLOW | 0x800
    public static let sealedNames: [String] = []
}
#endif
