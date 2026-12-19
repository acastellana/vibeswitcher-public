import Foundation

/// The seamless design's one-line setup (slice 5; docs/superpowers/specs/2026-12-01-v2-seamless-tailnet.md, part 1, "The
/// setup line, Linux"), printed by `vibeswitcher serve-setup` and published in the user guide
/// (docs/guide/v2-try-it.md, "Reading from your other devices"), never run by the node. The user runs it once, as
/// `sudo sh -c '…'`, from their own account (its uid is sudo's `SUDO_UID`). It is fixed text: every program it runs is
/// root-owned and named by absolute path with literal arguments, and the files it writes (the two units and the
/// passer program, all root-owned) come from literals in the line. No file of the uid's is run as root; the passer
/// runs as the uid.
///
/// In this order it:
/// 1. stops, changing nothing, when the Tailscale prefs cannot be read or name an operator (the C13 refusal), printing
///    the operator's line;
/// 2. writes the passer program, the socket unit `vibeswitcher-serve-<uid>.socket` (`ListenStream=127.0.0.1:47831`)
///    and its service (`User=<uid>`, handing the held socket to the uid's host over `/run/user/<uid>`), enables and
///    starts them, and checks the socket unit is active: a failed bind stops the line here, before anything is
///    published;
/// 3. only then sets the node's one serve entry, TLS-terminated TCP with PROXY v2 (slice 1's choice):
///    `tailscale serve --bg --yes --tls-terminated-tcp=47830 --proxy-protocol=2 tcp://127.0.0.1:47831`.
///
/// `--remove` (`line(remove: true)`) takes the entry off by its own flags first (never `serve reset`, which would drop
/// what else the machine serves), stops, keeping the unit and so the port held, while Tailscale still serves port 47830
/// or any route to port 47831 (or what it serves can't be read), and only then stops and removes the units.
public enum ServeSetup {
    /// The programs the line runs, each root-owned, by absolute path. `sh`'s own words (`set`, `case`, `printf`,
    /// `echo`, `exit`, `umask`, `[`) are builtins.
    public static let programs = ["/usr/bin/tailscale", "/usr/bin/systemctl", "/usr/bin/install", "/usr/bin/stat", "/usr/bin/grep", "/usr/bin/rm", "/usr/bin/rmdir"]

    /// Where the units go.
    public static let unitFolder = "/etc/systemd/system"
    /// The passer program's folder and file (root-owned, 0755 and 0644).
    public static let passerFolder = "/usr/local/lib/vibeswitcher"
    public static let passerPath = passerFolder + "/serve-pass.py"
    /// The interpreter that runs it, as the uid.
    public static let python = "/usr/bin/python3"

    /// The backend as the line spells it, everywhere: never `localhost`.
    static let backend = "\(ServeBackend.address):\(ServeBackend.port)"

    /// The serve entry the line sets (`--bg` keeps it across reboots).
    public static let entry = "/usr/bin/tailscale serve --bg --yes --tls-terminated-tcp=\(ServeBackend.httpsPort) --proxy-protocol=2 tcp://\(backend)"
    /// How `--remove` turns that entry off: by its own flags.
    public static let entryOff = "/usr/bin/tailscale serve --tls-terminated-tcp=\(ServeBackend.httpsPort) off"

    /// The passer program (Python 3, standard library): run by systemd as the service of the socket unit, with `User=`
    /// the uid, it gets the held listening socket as fd 3 (`LISTEN_FDS`) and hands a copy to each connection on its
    /// socket in the uid's runtime folder (made 0600 under that 0700 folder) by `SCM_RIGHTS`, one byte carrying it.
    /// PID 1 keeps holding the port whatever the passer or the host do. It never exits (it waits for the runtime folder,
    /// which a reboot without linger leaves missing): while it is down, each connection to the held port starts it
    /// again, and a start limit hit would make systemd stop the socket unit and free the port (the blind check of
    /// 2026-12-01); the units turn both limits off too. Its hand-off path is its one argument, from
    /// the unit's literal `ExecStart`. Holds no `'`, `$`, backslash or backquote: the line carries it in double quotes
    /// inside single ones.
    public static let passer: [String] = [
        "# VibeSwitcher serve-pass, written by serve-setup (root-owned; run by systemd as the uid, never as root).",
        "# It hands the held listening socket of the socket unit (fd 3) to the node of the uid over a socket in the runtime folder",
        "# of the uid, by SCM_RIGHTS. PID 1 keeps holding 127.0.0.1:47831 whatever this program does.",
        "import os, socket, sys, time",
        "if os.environ.get(\"LISTEN_PID\") != str(os.getpid()) or os.environ.get(\"LISTEN_FDS\") != \"1\":",
        "    sys.exit(\"serve-pass: no socket from systemd\")",
        "held = socket.socket(fileno=3)",
        "path = sys.argv[1]",
        "folder = os.path.dirname(path)",
        "os.umask(0o077)",
        "print(\"serve-pass: handing %s:%d to uid %d at %s\" % (held.getsockname() + (os.getuid(), path)), flush=True)",
        "# Never exits: while this service is down, a connection to the held port starts it again, and enough failed",
        "# starts would make systemd stop the socket unit and free the port. Waits for the runtime folder instead.",
        "waiting = False",
        "while True:",
        "    server = None",
        "    try:",
        "        if not os.path.isdir(folder):",
        "            if not waiting:",
        "                print(\"serve-pass: waiting for %s\" % folder, flush=True)",
        "                waiting = True",
        "            time.sleep(1)",
        "            continue",
        "        waiting = False",
        "        try:",
        "            os.unlink(path)",
        "        except FileNotFoundError:",
        "            pass",
        "        server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)",
        "        server.bind(path)",
        "        server.listen(8)",
        "        server.settimeout(5)",
        "        while os.path.exists(path):",
        "            try:",
        "                conn, _ = server.accept()",
        "            except socket.timeout:",
        "                continue",
        "            try:",
        "                conn.settimeout(5)",
        "                socket.send_fds(conn, [b\"S\"], [held.fileno()])",
        "            except OSError:",
        "                pass",
        "            finally:",
        "                conn.close()",
        "    except OSError as error:",
        "        print(\"serve-pass: %s\" % error, flush=True)",
        "        time.sleep(1)",
        "    finally:",
        "        if server is not None:",
        "            server.close()",
    ]

    /// The socket unit's lines; `$u` is the uid, expanded by the line's shell.
    static let socketUnit: [String] = [
        "[Unit]",
        "Description=VibeSwitcher: hold \(backend) for uid $u (serve-setup)",
        "",
        "[Socket]",
        "ListenStream=\(backend)",
        "Accept=no",
        // No limit on how often a connection starts the service: a limit hit would stop this unit and free the port.
        "TriggerLimitIntervalSec=0",
        "",
        "[Install]",
        "WantedBy=sockets.target",
    ]

    /// The passer service's lines.
    static let serviceUnit: [String] = [
        "[Unit]",
        "Description=VibeSwitcher: hand \(backend) to the node of uid $u (serve-setup)",
        "Requires=$n.socket",
        "After=$n.socket",
        // Never start-limited: a limit hit on the service stops its socket unit too, freeing the port.
        "StartLimitIntervalSec=0",
        "",
        "[Service]",
        "User=$u",
        "ExecStart=\(python) -I \(passerPath) /run/user/$u/vibeswitcher-serve.sock",
        "Restart=always",
        "RestartSec=5",
        "NoNewPrivileges=yes",
        "",
        "[Install]",
        "WantedBy=multi-user.target",
    ]

    /// The words every form starts with: stop on any failure; the uid from sudo, a number other than root's.
    static let uidCheck = [
        "set -eu",
        "u=${SUDO_UID:-}",
        "case $u in \"\"|0|*[!0-9]*) echo \"serve-setup: run it with sudo from your own account\" >&2; exit 1;; esac",
        "n=vibeswitcher-serve-$u",
    ]

    /// The script the line's `sh -c` runs: setup, or with `remove` the removal.
    public static func script(remove: Bool) -> String {
        var steps = uidCheck
        if remove {
            steps += [
                // The entry first, by its own flags; whether it's gone is read back below.
                "\(entryOff) || true",
                "s=$(/usr/bin/tailscale serve status --json) || { echo \"serve-setup --remove: stopped: what Tailscale serves cannot be read, so the unit stays and keeps \(backend) held\" >&2; exit 1; }",
                "case $s in *:\(ServeBackend.port)*|*\\\"\(ServeBackend.httpsPort)\\\"*) echo \"serve-setup --remove: stopped: Tailscale still serves port \(ServeBackend.httpsPort) or a route to port \(ServeBackend.port), so the unit stays and keeps \(backend) held\" >&2; exit 1;; esac",
                // Then the units.
                "/usr/bin/systemctl disable --now $n.service $n.socket",
                "/usr/bin/rm -f \(unitFolder)/$n.service \(unitFolder)/$n.socket",
                "/usr/bin/systemctl daemon-reload",
                "set -- \(unitFolder)/vibeswitcher-serve-*.socket",
                "if [ ! -e \"$1\" ]; then /usr/bin/rm -f \(passerPath); /usr/bin/rmdir --ignore-fail-on-non-empty \(passerFolder); fi",
                "echo \"serve-setup --remove: the entry is off and the unit is gone; \(backend) is free once the node, which holds its own copy, next stops\"",
            ]
            return steps.joined(separator: "; ")
        }
        steps += [
            // The C13 refusal, before anything changes.
            "p=$(/usr/bin/tailscale debug prefs) || { echo \"serve-setup: stopped, nothing changed: the Tailscale prefs cannot be read\" >&2; exit 1; }",
            "case $p in *OperatorUser*) echo \"serve-setup: stopped, nothing changed: an account on this computer can change what Tailscale serves (its operator, below). If nothing else needs it, clear it with: sudo /usr/bin/tailscale set --operator= and run this line again.\" >&2; printf \"%s\\n\" \"$p\" | /usr/bin/grep -F OperatorUser >&2; exit 1;; esac",
            // The unit, before the entry.
            "umask 022",
            // The folders above first, so nothing changes under a chain another account could write; then the
            // folder itself, refused when it is a link (install -d would follow it), made, and checked too.
            chainCheck(Array(parentChain.dropFirst())),
            "if [ -L \(passerFolder) ]; then echo \"serve-setup: stopped: \(passerFolder) is a link\" >&2; exit 1; fi",
            "/usr/bin/install -d -o root -g root -m 0755 \(passerFolder)",
            chainCheck([passerFolder]),
            write(passer, to: passerPath),
            write(socketUnit, to: "\(unitFolder)/$n.socket"),
            write(serviceUnit, to: "\(unitFolder)/$n.service"),
            "/usr/bin/systemctl daemon-reload",
            "/usr/bin/systemctl enable --now $n.socket",
            "/usr/bin/systemctl is-active --quiet $n.socket",
            "/usr/bin/systemctl enable --now $n.service",
            // Only then the entry.
            entry,
            "echo \"serve-setup: \(backend) is held by $n.socket and published on https port \(ServeBackend.httpsPort)\"",
        ]
        return steps.joined(separator: "; ")
    }

    /// The passer's folder and every folder above it: what root writes there is only as safe as each of them.
    public static let parentChain = [passerFolder, "/usr/local/lib", "/usr/local", "/usr", "/"]

    /// Each folder of `folders` owned by root and writable by neither group nor others (`stat -c %u:%a`: the mode's
    /// last two digits hold no write bit, 2, 3, 6 or 7), or the line stops there, before it writes anything into it
    /// and long before the entry. The shape a later root-owned helper's install follows too: staged in a root-only
    /// folder, checked against a digest in the line, then installed under such a chain.
    static func chainCheck(_ folders: [String]) -> String { "for d in \(folders.joined(separator: " ")); do m=$(/usr/bin/stat -c %u:%a $d); case $m in 0:*[2367]?|0:*[2367]) echo \"serve-setup: stopped: $d is writable by others than root ($m), so what root writes under it could be replaced\" >&2; exit 1;; 0:*) ;; *) echo \"serve-setup: stopped: $d is not owned by root ($m), so what root writes under it could be replaced\" >&2; exit 1;; esac; done" }

    /// The line the user runs: `sudo sh -c '<script>'`.
    public static func line(remove: Bool = false) -> String { "sudo sh -c '\(script(remove: remove))'" }

    /// A `printf` writing `lines` to `path`, each line in double quotes.
    static func write(_ lines: [String], to path: String) -> String {
        "printf \"%s\\n\" " + lines.map { "\"" + quoted($0) + "\"" }.joined(separator: " ") + " > \(path)"
    }

    /// `text` inside double quotes: `"` escaped. `$` stays (the units' `$u` and `$n` are the line's); the passer holds
    /// none.
    static func quoted(_ text: String) -> String { text.replacingOccurrences(of: "\"", with: "\\\"") }
}
