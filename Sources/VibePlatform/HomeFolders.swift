import Foundation

extension Platform {
    /// What differs between the systems when the node lists the folders of its home for the page's folder picker
    /// (`FolderLister`, the v2 design's "Browsing the node's folders"); the listing itself is the same code on both.
    /// Each system's are in a file of its own (HomeFolders+Darwin.swift, HomeFolders+Linux.swift), under the same names:
    ///
    /// - `entryFlags: Int32`: `fstatat`'s flags for an entry itself: never what a link names; on Linux, never
    ///   mounting what an automount point would.
    /// - `sealedNames: [String]`: the folders of a home that are never listed nor entered though no dot hides them.
    ///   The Mac's `Library` (where macOS keeps what Linux keeps in hidden folders: keychains, mail, every app's data)
    ///   and, until a keyboard session has measured them, the folders macOS asks its own consent for. None on Linux.
    public enum HomeFolders {}
}
