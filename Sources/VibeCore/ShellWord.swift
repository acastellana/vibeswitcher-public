import Foundation

/// The one way VibeSwitcher writes text as a shell word (ShellQuotingLint refuses a hand-rolled apostrophe replace
/// anywhere else). By Unicode scalars throughout, never as Swift compares or Foundation searches strings (by grapheme):
/// a `'` followed by a combining mark is one grapheme that isn't `'`, so `replacingOccurrences(of: "'", …)` skipped it
/// and the apostrophe closed the word (the blind check of v2's first-visible branch, 2026-11-30: `x'\u{301}$(touch
/// ran)'\u{301}` ran `touch` under bash and zsh; on main the same replace sat in seven places, one of them the line
/// every session's `cd … &&` is built with). For the same reason a "plain" test is by scalar, never by `Character`: a
/// Prepend letter (U+111C2) and a following `;` are one grapheme that `isLetter` passes.
///
/// Two forms, sharing `singleQuoted`'s escape: `singleQuoted` for a command a shell runs (POSIX, every byte but NUL
/// read back as it is, by sh, bash, zsh and fish alike, and byte for byte what the replace wrote for any text it got
/// right, so a command already written into a config still matches); `quote` for a word shown to a reader (one
/// printable line: a newline, a control or a bidirectional override is written as its escape), v2's function with its
/// vectors (Tests/Fixtures/shell-words.json), which the page's `shellWord` (WebApp/js/actions.js) writes too, byte for
/// byte. Every hint that puts a folder into a `vibeswitcher …` command builds it with `quote` (HintQuotingLint keeps it
/// so). v2 is promoted: this is the one file (the merge of 2026-12-01).
public enum ShellWord {
    /// Characters a word may hold as they are.
    private static let plain = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789@%+=:,./_-".unicodeScalars)

    /// `text` in single quotes, each `'` as `'\''`: always quoted, even when plain.
    public static func singleQuoted(_ text: String) -> String {
        var word = String.UnicodeScalarView(["'"])
        for scalar in text.unicodeScalars {
            if scalar == "'" { word.append(contentsOf: "'\\''".unicodeScalars) } else { word.append(scalar) }
        }
        word.append("'")
        return String(word)
    }

    /// The text `word` names when it's exactly what `singleQuoted` writes for one; nil otherwise. By scalar, as it's
    /// written (a string replace of `'\''` misses one before a combining mark).
    public static func unquoted(_ word: String) -> String? {
        let scalars = Array(word.unicodeScalars), escape = Array("'\\''".unicodeScalars)
        guard scalars.count >= 2, scalars.first == "'", scalars.last == "'" else { return nil }
        var text = String.UnicodeScalarView()
        var index = 1
        while index < scalars.count - 1 {
            if scalars[index] == "'" {
                guard scalars[index...].starts(with: escape), index + escape.count < scalars.count else { return nil }
                text.append("'")
                index += escape.count
            } else {
                text.append(scalars[index])
                index += 1
            }
        }
        return index == scalars.count - 1 ? String(text) : nil
    }

    /// Whether every scalar of `text` is in `characters` (and there is one): a word a shell reads as it is.
    public static func isPlain(_ text: String, within characters: Set<Unicode.Scalar>? = nil) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy((characters ?? plain).contains)
    }

    /// `text` as one shell word: as it is when every character is plain (and it doesn't start with `=`); in single quotes (each `'` as `'\''`) when it
    /// holds only printable characters; else ANSI-C quoted (`$'…'`), each character that isn't printable (a newline, a
    /// control, a format or separator character such as a bidirectional override) written as its escape (its UTF-8
    /// bytes), so the command is one printable line that still names exactly `text`. `home`: a path under it is written
    /// `~/…` (the tilde left unquoted, so the shell expands it), the home itself `~`.
    public static func quote(_ text: String, home: String? = nil) -> String {
        let scalars = Array(text.unicodeScalars)
        if let home, !home.isEmpty, home != "/" {
            let prefix = Array((home + "/").unicodeScalars)
            if scalars == Array(home.unicodeScalars) { return "~" }
            if scalars.count > prefix.count, scalars.starts(with: prefix) {
                var rest = String.UnicodeScalarView()
                rest.append(contentsOf: scalars[prefix.count...])
                return "~/" + quote(String(rest))
            }
        }
        // A leading `=` is zsh's (EQUALS: `=ls` is ls's path), so such a word is quoted though its characters are plain.
        if isPlain(text), text.unicodeScalars.first != "=" { return text }
        guard scalars.contains(where: needsEscape) else { return singleQuoted(text) }
        var word = "$'"
        for scalar in scalars {
            switch scalar {
            case "\\": word += "\\\\"
            case "'": word += "\\'"
            case "!": word += "\\x21"
            case "\n": word += "\\n"
            case "\t": word += "\\t"
            case "\r": word += "\\r"
            default:
                guard needsEscape(scalar) else {
                    word.unicodeScalars.append(scalar)
                    continue
                }
                // Its UTF-8 bytes, each `\xHH`: read alike by bash 3.2 (the Mac's, no `\u`) and zsh in any locale.
                for byte in String(scalar).utf8 {
                    let hex = String(byte, radix: 16, uppercase: true)
                    word += "\\x" + (hex.count == 1 ? "0" : "") + hex
                }
            }
        }
        return word + "'"
    }

    /// Whether `scalar` is written as an escape: anything a terminal or a message's display wouldn't show as itself.
    private static func needsEscape(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate: return true
        default: return false
        }
    }
}
