#!/bin/bash
# Measurement PORTS-1: the registered ports (mach_ports_lookup) a LaunchAgent job of the node's shape starts with, beside
# a plain process started from this terminal (the switch-on blocker of 2026-12-01: the installed host refused its checked
# start, "a checked node start holds registered ports its job never gives it"). The probe (probes/ports.c) prints the
# lookup's kern_return_t, the count, and for each slot its name, rights, counts, and whether it is the very right the
# process holds as its bootstrap port or any other right it holds by a known name (each task special port, the exception
# ports, the thread's, the host's specials, the audit session); at main, after CoreFoundation/Security/getpwuid; then it
# clears them, as a checked host does at its start, reads again, makes the calls a host makes through launchd's services
# (Security, getpwuid, bootstrap_look_up, notify, an XPC request: "Connection interrupted" is the service reached and
# its daemon dropping the empty message; "Connection invalid" would be no service), and spawns a child after the clear.
# Two builds of it, as the node's host is signed and not: ad hoc with the hardened runtime (`codesign --options runtime
# --sign -`, scripts/lib/mac-sign.sh's) and ad hoc by the linker alone. The job: label dev.vibeswitcher.measure.ports.<pid>
# (never the node's), loaded into your login session, started once per build, booted out at the end.
#
# Run in Terminal:  bash scripts/mac-measure/registered-ports.sh        (--dry-run: build and check only, nothing loaded)
# Look for: nothing on screen. The record: each reading's lookup_kr, count and slots, and the calls after the clear.
source "$(dirname "$0")/lib.sh"
mm_arguments "$@"
mm_users_terminal
mm_build
/usr/bin/clang -O1 -Wall -framework CoreFoundation -framework Security -o "$mm_bin/ports" "$mm_root/scripts/mac-measure/probes/ports.c" \
    || mm_stop "ports didn't build"
/bin/cp "$mm_bin/ports" "$mm_bin/ports-hardened"
/usr/bin/codesign --force --options runtime --sign - -- "$mm_bin/ports-hardened" 2> /dev/null || mm_stop "codesign could not sign ports-hardened"
mm_say "ports and ports-hardened built in $mm_bin"
mm_new_label ports

o=$mm_out
"$mm_bin/ports" terminal-plain > "$o/terminal-plain.txt" 2>&1 || mm_stop "the plain probe failed here"
"$mm_bin/ports-hardened" terminal-hardened > "$o/terminal-hardened.txt" 2>&1 || mm_stop "the hardened probe failed here"
mm_say "read from this terminal ($(mm_where)):"
/usr/bin/grep -E 'at main\] (lookup_kr|slot 0|holds)' "$o/terminal-plain.txt" "$o/terminal-hardened.txt" | /usr/bin/sed "s#^$o/##"

mm_write_plist "$mm_bin/ports-hardened" job-hardened
mm_say ""
mm_say "What happens next: job $mm_label is loaded into your login session and runs the probe once per build (hardened,"
mm_say "then plain); each prints its registered ports and ends. Nothing appears on screen. The job is booted out at the end."
mm_go "Ready?"
mm_bootstrap_and_start
mm_wait_for "$o/$mm_label.out" '\] end$' 30
mm_bootout
/bin/mv "$o/$mm_label.out" "$o/job-hardened.txt"
/bin/mv "$o/$mm_label.err" "$o/job-hardened.err" 2> /dev/null || true

mm_write_plist "$mm_bin/ports" job-plain
mm_bootstrap_and_start
mm_wait_for "$o/$mm_label.out" '\] end$' 30
mm_bootout
/bin/mv "$o/$mm_label.out" "$o/job-plain.txt"
/bin/mv "$o/$mm_label.err" "$o/job-plain.err" 2> /dev/null || true

for f in job-hardened job-plain terminal-hardened terminal-plain; do
    {
        echo "== $f"
        cat "$o/$f.txt"
        if [[ -s $o/$f.err ]]; then echo "-- its stderr"; cat "$o/$f.err"; fi
    } > "$o/$f.record"
done
mm_record "$o/job-hardened.record" "$o/job-plain.record" "$o/terminal-hardened.record" "$o/terminal-plain.record"
