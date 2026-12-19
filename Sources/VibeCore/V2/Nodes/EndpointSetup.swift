import Foundation

/// The setup line of linuxhost's endpoint (the two-nodes design, docs/superpowers/specs/2026-12-01-v2-two-nodes.md,
/// "Updates need `sudo`": the first setup; the second review's "authenticate the guard at first setup"), printed for
/// the user and never run by the node. Fixed text, as `ServeSetup`'s line is: every program it runs is root-owned and
/// named by absolute path, and **no file of the user's is run as root**. It takes the user's checkout as its first
/// argument only as a place to copy five files from:
///
/// 1. the root helper `vibeswitcher-trust`, the updater `vibeswitcher-endpoint-update`, and the guard's script, service
///    and timer (`files`), copied from `<checkout>/scripts/endpoint/` into the root-only `/etc/vibeswitcher/.staging`
///    (0700);
/// 2. each **staged** copy's SHA-256 printed, for the user to compare with what the Mac's pinned CLI prints
///    (`vibeswitcher nodes helper-digest`: all five, compiled into it from the verified commit), and `yes` read from
///    the terminal;
/// 3. only on `yes`, installed **from the staged bytes** (never from the checkout again): the tools root-owned 0755 in
///    `/usr/local/libexec`, the guard's two units in `/etc/systemd/system`, before either guard unit is enabled (the
///    line enables nothing: the updater's setup does, after the build);
/// 4. then the published updater takes over (`--setup <commit> --from <checkout>`): accounts, folders, the build,
///    the guard, the migration from seamless 5 and the publication (scripts/endpoint/vibeswitcher-endpoint-update).
///
/// `script(tools: true)` is the `--tools` form: steps 1 to 3 only, to replace the helper, the updater or the guard.
public enum EndpointSetup {
    /// One of the five files: its name in `scripts/endpoint/`, where it is installed, and its mode there.
    public struct File: Equatable, Sendable {
        public var name: String
        public var folder: String
        public var mode: String
    }

    public static let toolFolder = "/usr/local/libexec"
    public static let unitFolder = "/etc/systemd/system"
    public static let trustFolder = "/etc/vibeswitcher"
    public static let staging = trustFolder + "/.staging"
    public static let updater = toolFolder + "/vibeswitcher-endpoint-update"

    /// The five, in the order their digests are printed (`vibeswitcher nodes helper-digest` prints the same order).
    public static let files: [File] = [
        File(name: "vibeswitcher-trust", folder: toolFolder, mode: "0755"),
        File(name: "vibeswitcher-endpoint-update", folder: toolFolder, mode: "0755"),
        File(name: "vibeswitcher-endpoint-guard", folder: toolFolder, mode: "0755"),
        File(name: "vibeswitcher-endpoint-guard.service", folder: unitFolder, mode: "0644"),
        File(name: "vibeswitcher-endpoint-guard.timer", folder: unitFolder, mode: "0644"),
    ]

    /// The programs the line runs, each root-owned, by absolute path. `sh`'s own words are builtins.
    public static let programs = ["/usr/bin/stat", "/usr/bin/install", "/usr/bin/sha256sum", "/usr/bin/rm", "/usr/bin/mv", "/usr/bin/systemctl", "/usr/bin/python3"]

    /// The folders that must be root's alone before anything is written under them or run from them.
    static let chain = ["/usr/bin", "/usr/local", "/usr", "/etc/systemd/system", "/etc/systemd", "/etc", "/"]

    private static let names = files.map(\.name).joined(separator: " ")

    /// Each of `folders` owned by root and writable by neither group nor others, or the line stops (`ServeSetup.chainCheck`'s rule).
    static func chainCheck(_ folders: [String]) -> String {
        "for d in \(folders.joined(separator: " ")); do m=$(/usr/bin/stat -c %u:%a $d); case $m in 0:*[2367]?|0:*[2367]) echo \"endpoint-setup: stopped: $d is writable by others than root ($m), so what root writes or runs under it could be replaced\" >&2; exit 1;; 0:*) ;; *) echo \"endpoint-setup: stopped: $d is not owned by root ($m), so what root writes or runs under it could be replaced\" >&2; exit 1;; esac; done"
    }

    /// A folder of root's made (never through a link) and checked.
    static func folder(_ path: String) -> [String] {
        ["if [ -L \(path) ]; then echo \"endpoint-setup: stopped: \(path) is a link\" >&2; exit 1; fi",
         "/usr/bin/install -d -o root -g root -m 0755 \(path)",
         chainCheck([path])]
    }

    /// The script the line's `sh -c` runs: `$1` the checkout, `$2` the commit (the setup form).
    public static func script(tools: Bool) -> String {
        var steps = [
            "set -eu",
            "u=${SUDO_UID:-}",
            "case $u in \"\"|0|*[!0-9]*) echo \"endpoint-setup: run it with sudo from your own account\" >&2; exit 1;; esac",
            "c=${1:-}",
            "case $c in /*) ;; *) echo \"endpoint-setup: name your checkout by its full path, after the line\" >&2; exit 1;; esac",
        ]
        if !tools {
            steps += [
                "k=${2:-}",
                "case $k in *[!0-9a-f]*) k=;; esac",
                "if [ ${#k} -ne 40 ]; then echo \"endpoint-setup: name the commit after the checkout: the 40 digits the Mac prints for vibeswitcher nodes build-commit\" >&2; exit 1; fi",
            ]
        }
        steps += [
            "umask 022",
            chainCheck(chain),
            // The interpreter the tools run under: root's, whatever /usr/bin/python3 links to.
            "m=$(/usr/bin/stat -L -c %u:%a /usr/bin/python3); case $m in 0:*[2367]?|0:*[2367]) echo \"endpoint-setup: stopped: /usr/bin/python3 is writable by others than root ($m)\" >&2; exit 1;; 0:*) ;; *) echo \"endpoint-setup: stopped: /usr/bin/python3 is not owned by root ($m)\" >&2; exit 1;; esac",
        ]
        steps += folder(toolFolder) + folder(trustFolder)
        steps += [
            "if [ -L \(staging) ]; then echo \"endpoint-setup: stopped: \(staging) is a link\" >&2; exit 1; fi",
            "/usr/bin/install -d -o root -g root -m 0700 \(staging)",
            "m=$(/usr/bin/stat -c %u:%a \(staging)); if [ \"$m\" != 0:700 ]; then echo \"endpoint-setup: stopped: \(staging) is not root-only ($m)\" >&2; exit 1; fi",
            // 1. The five, staged: the copies root alone can read or change from here on.
            "for f in \(names); do /usr/bin/rm -f \(staging)/$f; if [ -L \"$c/scripts/endpoint/$f\" ] || [ ! -f \"$c/scripts/endpoint/$f\" ]; then echo \"endpoint-setup: stopped, nothing installed: $c/scripts/endpoint/$f is not a regular file\" >&2; exit 1; fi; /usr/bin/install -o root -g root -m 0600 \"$c/scripts/endpoint/$f\" \(staging)/$f; done",
            // 2. Their digests, of the staged bytes; the answer from the terminal.
            "echo \"endpoint-setup: the five files as staged. Compare each SHA-256 with what the Mac prints for: vibeswitcher nodes helper-digest\"",
            "for f in \(names); do /usr/bin/sha256sum \(staging)/$f; done",
            "printf \"Type yes if all five match, to install them: \"",
            "a=; read a < /dev/tty || true",
            "if [ \"$a\" != yes ]; then for f in \(names); do /usr/bin/rm -f \(staging)/$f; done; echo \"endpoint-setup: stopped, nothing installed\" >&2; exit 1; fi",
        ]
        // 3. Installed from the staged bytes, each by a rename.
        for file in files {
            steps += [
                "/usr/bin/install -o root -g root -m \(file.mode) \(staging)/\(file.name) \(file.folder)/.\(file.name).new",
                "/usr/bin/mv -f \(file.folder)/.\(file.name).new \(file.folder)/\(file.name)",
            ]
        }
        steps += [
            "for f in \(names); do /usr/bin/rm -f \(staging)/$f; done",
            "/usr/bin/systemctl daemon-reload",
        ]
        if tools {
            steps.append("echo \"endpoint-setup --tools: the helper, the updater and the guard are replaced by the bytes you compared\"")
        } else {
            // 4. The published updater does the rest.
            steps.append("exec /usr/bin/python3 -I -S \(updater) --setup \"$k\" --from \"$c\"")
        }
        return steps.joined(separator: "; ")
    }

    /// The first setup's line for `checkout` (the user's checkout on linuxhost, a full path) and `commit` (the Mac's
    /// `vibeswitcher nodes build-commit`).
    public static func line(checkout: String, commit: String) -> String {
        "sudo -k sh -c '\(script(tools: false))' endpoint-setup \(ShellWord.singleQuoted(checkout)) \(ShellWord.singleQuoted(commit))"
    }

    /// The `--tools` line: the five files replaced, after the same comparison.
    public static func toolsLine(checkout: String) -> String {
        "sudo -k sh -c '\(script(tools: true))' endpoint-setup \(ShellWord.singleQuoted(checkout))"
    }

    /// An update's line: the root-owned updater, the commit, and where its objects are.
    public static func updateLine(checkout: String, commit: String) -> String {
        "sudo -k \(updater) \(ShellWord.singleQuoted(commit)) --from \(ShellWord.singleQuoted(checkout))"
    }
}
