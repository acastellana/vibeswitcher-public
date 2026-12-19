import Foundation

/// The project allow-list's text as the host reads it (`ProjectAllowList`, Sources/VibeHost/V2/ProjectAllowList.swift),
/// shared with the node's server, which reads the same file and adds a line to it (`NodeAllowList`): one parser, so a line
/// the node writes reads back in the host as exactly the folder the user reviewed (the review of 2026-11-29, finding 1:
/// a folder name with a line break authorized a second path, and trailing spaces a neighbouring folder).
public enum AllowListText {
    /// The paths `text` names, as the host takes them: split at every line separator, each line trimmed of spaces and
    /// tabs, only absolute ones (blank and `#` lines are skipped so), each resolved by `resolve` (`realpath`), and a line
    /// naming nothing there skipped.
    public static func entries(in text: String, resolve: (String) -> String?) -> [String] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let path = line.trimmingCharacters(in: .whitespaces)
            guard path.hasPrefix("/") else { return nil }
            return resolve(path)
        }
    }

    /// Why `path` (resolved) can't be written as a line the host reads back as exactly it, or nil: a line separator or a
    /// control character in it, a space or tab at either end (the host trims them), a `#` (a line that reads as a
    /// comment to a person), or not absolute; and then, written as `path` and a line end, the host's parser must name
    /// `path` alone (`resolve` taking it to itself).
    public static func lineRefusal(_ path: String, resolve: (String) -> String?) -> String? {
        guard path.hasPrefix("/") else { return "it isn't a full path" }
        if path.unicodeScalars.contains(where: { CharacterSet.newlines.contains($0) || CharacterSet.controlCharacters.contains($0) }) || path.contains(where: \.isNewline) {
            return "its name has a line break or a control character"
        }
        if path != path.trimmingCharacters(in: .whitespacesAndNewlines) { return "its name begins or ends with a space" }
        if path.contains("#") { return "its name has a #" }
        guard entries(in: path + "\n", resolve: resolve) == [path] else { return "the allow-list wouldn't read it back as this folder" }
        return nil
    }
}
