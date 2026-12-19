import Foundation

/// The Mac's part of the two-node setup (docs/superpowers/specs/2026-12-01-v2-two-nodes.md, "T0" and "The root
/// helper"): the lines the user pastes, printed by the pinned CLI and never run by the node. Fixed text, as
/// `EndpointSetup`'s line is: every program a line runs is the system's own, named by absolute path, and **no file of
/// the user's is run as root**.
///
/// **T0, the root-owned Tailscale.** `Tailnet.places` offered only `/Applications/Tailscale.app/Contents/MacOS/Tailscale`
/// on a Mac, and `/Applications` is `root:admin 0775`: any admin-group process could swap the app. The design's option
/// (a) was a root-owned copy of the app's CLI executable alone. Measured on the user's Mac on 2026-12-02 (Tailscale
/// 1.104.7, `io.tailscale.ipn.macsys`, read-only), that can't work: the executable loads
/// `@rpath/Sparkle.framework/Versions/B/Sparkle` (a hard `LC_LOAD_DYLIB`, run paths `@executable_path/../Frameworks`),
/// so a bare copy ends in dyld; and a bare copy fails `codesign --verify` ("invalid Info.plist"), so its signature
/// couldn't be checked as Tailscale's when copied. So the copy is of the **whole bundle** (the lead's ruling,
/// 2026-12-02): `tailscaleCopyLine` copies `/Applications/Tailscale.app` into a staging folder only root can enter,
/// makes the copy root's alone, verifies the **staged** copy against Tailscale's Developer ID requirement
/// (`tailscaleRequirement`), and only then renames it to `tailscaleCopy`. The node runs `tailscaleProgram` and nothing
/// else for a link (`TailnetMacCopy`), and repeats nothing itself: after a Tailscale update the copy's version differs
/// from the daemon's, the node says so and links nothing until the line is run again.
public enum MacNodeSetup {
    /// The folder of root's the copy lives in.
    public static let folder = "/usr/local/libexec/vibeswitcher"
    /// The standalone Tailscale app the copy is made from.
    public static let tailscaleApp = "/Applications/Tailscale.app"
    public static let tailscaleCopy = folder + "/Tailscale.app"
    /// The one `tailscale` a Mac's link reads run through.
    public static let tailscaleProgram = tailscaleCopy + "/Contents/MacOS/Tailscale"
    /// Where the copy is staged: a folder of root's **alone** (0700), made new by the line. Until the copy is root's,
    /// without ACLs and verified, no other account can reach a file of it: not to open one while `ditto` writes it
    /// (`ditto` as root keeps the source's owners and modes, and a descriptor opened then would outlive the `chown`),
    /// and not by an ACL carried over from the source (`--noacl`, and `chmod -N` after).
    static let stage = folder + "/.staging"
    static let staged = stage + "/Tailscale.app"
    static let old = folder + "/.Tailscale.app.old"
    /// Tailscale's standalone app, signed with its Developer ID: Apple's anchor, the app's identifier, a Developer ID
    /// certificate chain, Tailscale's team. Written without quotes, so it sits inside the line's quoted script.
    public static let tailscaleRequirement = "anchor apple generic and identifier io.tailscale.ipn.macsys and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = W5364U7YZB"

    /// The programs the copy's line runs, each the system's, by absolute path. `sh`'s own words are builtins.
    public static let programs = ["/usr/bin/stat", "/bin/ls", "/usr/bin/install", "/usr/bin/ditto", "/usr/sbin/chown", "/bin/chmod", "/usr/bin/codesign", "/bin/rm",
                                  "/bin/mv", "/usr/bin/defaults"]

    /// Each of `folders` owned by root, writable by neither group nor others and carrying no access control list (as
    /// the root helper asks of its own chain, `MacTrustHelper.rootsAlone`), or the line stops. The list: `stat` shows
    /// none, so the folder is listed with it (`ls -lde`: one line when there is none, the list's lines after it
    /// otherwise; the `+` after the mode isn't read, an `@` takes its place); a listing that fails stops the line too.
    /// `$n` is a line's end, made with the shell's own words.
    static func chainCheck(_ folders: [String]) -> String {
        "n=$(printf \"\\nx\"); n=${n%x}; for d in \(folders.joined(separator: " ")); do m=$(/usr/bin/stat -f %u:%Lp $d); case $m in 0:*[2367]?|0:*[2367]) echo \"tailscale-copy: stopped: $d is writable by others than root ($m), so what root writes under it could be replaced\" >&2; exit 1;; 0:*) ;; *) echo \"tailscale-copy: stopped: $d is not owned by root ($m), so what root writes under it could be replaced\" >&2; exit 1;; esac; if ! a=$(/bin/ls -lde $d); then echo \"tailscale-copy: stopped: the access control list of $d cannot be read\" >&2; exit 1; fi; case $a in *\"$n\"*) echo \"tailscale-copy: stopped: $d carries an access control list, so what root writes under it could be replaced\" >&2; exit 1;; esac; done"
    }

    /// A folder of root's made (never through a link) and checked.
    static func madeFolder(_ path: String) -> [String] {
        ["if [ -L \(path) ]; then echo \"tailscale-copy: stopped: \(path) is a link\" >&2; exit 1; fi",
         "/usr/bin/install -d -o root -g wheel -m 0755 \(path)",
         chainCheck([path])]
    }

    /// The script the copy's `sh -c` runs. It takes no argument.
    public static var tailscaleCopyScript: String {
        var steps = [
            "set -eu",
            "u=${SUDO_UID:-}",
            "case $u in \"\"|0|*[!0-9]*) echo \"tailscale-copy: run it with sudo from your own account\" >&2; exit 1;; esac",
            "umask 022",
            chainCheck(["/", "/usr", "/usr/local"]),
        ]
        steps += madeFolder("/usr/local/libexec") + madeFolder(folder)
        steps += [
            "if [ -L \(tailscaleApp) ] || [ ! -d \(tailscaleApp) ]; then echo \"tailscale-copy: stopped: no Tailscale app at \(tailscaleApp) (the standalone build from tailscale.com, not the App Store one)\" >&2; exit 1; fi",
            // The staged copy: made where only root can reach it, without the source's ACLs, then root's alone (no
            // ACL, no set-id bit, nothing group- or world-writable), before anything reads its signature.
            "/bin/rm -rf \(stage) \(old)",
            "/usr/bin/install -d -o root -g wheel -m 0700 \(stage)",
            "/usr/bin/ditto --noqtn --noacl \(tailscaleApp) \(staged)",
            "/usr/sbin/chown -R -h root:wheel \(staged)",
            "/bin/chmod -R -N \(staged)",
            "/bin/chmod -R ug-s,go-w \(staged)",
            // Verified where no other account can change it: every file of the bundle, its nested code too.
            "if ! /usr/bin/codesign --verify --deep --strict -R \"=\(tailscaleRequirement)\" \(staged); then /bin/rm -rf \(stage); echo \"tailscale-copy: stopped, nothing installed: the copy is not Tailscale signed standalone app\" >&2; exit 1; fi",
            "v=$(/usr/bin/defaults read \(staged)/Contents/Info.plist CFBundleShortVersionString) || v=unknown",
            // Published by renames: the copy there, if any, steps aside first and goes last.
            "if [ -e \(tailscaleCopy) ] || [ -L \(tailscaleCopy) ]; then /bin/mv \(tailscaleCopy) \(old); fi",
            "/bin/mv \(staged) \(tailscaleCopy)",
            "/bin/rm -rf \(stage) \(old)",
            "echo \"tailscale-copy: copied Tailscale $v to \(tailscaleCopy), verified as Tailscale own. Next: vibeswitcher nodes show\"",
        ]
        return steps.joined(separator: "; ")
    }

    /// T0's one line, and the same line again after each Tailscale update.
    public static var tailscaleCopyLine: String { "sudo -k /bin/sh -c '\(tailscaleCopyScript)'" }

    // MARK: The root helper's lines

    /// The Mac's root helper, published by the install's administrator step (scripts/node-pins-mac.sh): root's, in the
    /// pins record's folder.
    public static let helperFolder = "/Library/Application Support/VibeSwitcher"
    public static let helper = helperFolder + "/vibeswitcher-trust"

    /// The line that pins `node` (the other node's displayed `node …` line, verbatim) from generation `from`.
    public static func addLine(helper: String = helper, node: String, from generation: UInt64) -> String {
        "sudo -k \(ShellWord.singleQuoted(helper)) --add \(ShellWord.singleQuoted(node)) --from \(generation)"
    }

    /// The line that removes the peer with `stableID`.
    public static func removeLine(helper: String = helper, stableID: String, from generation: UInt64) -> String {
        "sudo -k \(ShellWord.singleQuoted(helper)) --remove \(ShellWord.singleQuoted(stableID)) --from \(generation)"
    }
}

extension EndpointSetup {
    /// What `vibeswitcher nodes helper-digest` prints on the Mac: the five root tools' SHA-256 as this build's commit
    /// holds them (`digests`, compiled in: scripts/endpoint-digests.sh), one line each in `files`' order, written as
    /// `sha256sum` writes a file's (the digest, two spaces, the name) so each line can be held beside the setup line's
    /// own. Nil unless all five are there, each 64 lowercase hex digits: a build that can't vouch for all five prints
    /// none.
    public static var digestLines: String? {
        var lines: [String] = []
        for file in files {
            guard let digest = digests[file.name], TrustFile.isFingerprint(digest) else { return nil }
            lines.append("\(digest)  \(file.name)")
        }
        guard digests.count == files.count else { return nil }
        return lines.joined(separator: "\n") + "\n"
    }
}
