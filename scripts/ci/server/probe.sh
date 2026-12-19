#!/bin/bash
# scripts/ci/server/probe.sh [PORT]: run first in the server check's test container, before any test. Says what
# scripts/ci/server/lib.sh's checks read (`network_isolated`, `unprivileged`, `account_home_usable`, `dumpable_readable`)
# and what the suites' results depend on, one fact a line:
#   interfaces, port PORT: the container's network: with --network=none the only interface is lo and nothing listens
#       on the node's page port (47830); on the host's network the user's live node would answer.
#   uid, Cap*, NoNewPrivs: who the tests run as. GitHub's runner runs them as an ordinary user (uid 1001, no capability):
#       as root (round 1, cb3490b6) every refusal by permissions passed through and the host refused every server
#       child as "dumpable (or can't be told)", so 689 failures waited out their guards for an hour.
#   home: the account's home from the user database (getpwuid: the node's server and HostRole read it, never HOME),
#       whether it exists and this user may write there (asked, not tried).
#   fd owner: the owner of this process's /proc/<pid>/fd as another process reads it, dumpable and then not
#       (prctl PR_SET_DUMPABLE 0, in a python3 child): the host's dumpable check (`System.dumpable`) needs "own uid"
#       then "0"; 65534 (root unmapped in the user namespace) or root's own uid reads as "can't be told".
#   userns: whether this user may make a user namespace (unshare(1)): refused on GitHub's runner (AppArmor), and so
#       in the test container (scripts/ci/server/seccomp-no-userns.py's profile), so the suites skip the same tests.
#   load: the machine's load average (shared with the host: the user's own work counts), at the probe.
#   the rest: what the suites skip or size by, said for the log, checked by nothing here: yama's ptrace scope (the
#       kernel's, shared with the host: GitHub's Ubuntu 24.04 has 1), AppArmor's unprivileged-userns restriction (1
#       on both: the box tests skip, as on GitHub), the descriptor and process limits, cpus, /dev/shm.
port=${1:-47830}
echo "interfaces: $(ls /sys/class/net 2> /dev/null | sort | paste -sd' ' -)"
if (exec 3<> "/dev/tcp/127.0.0.1/$port") 2> /dev/null; then
    echo "port $port: open"
else
    echo "port $port: refused"
fi
uid=$(id -u)
echo "uid: $uid gid: $(id -g) user: $(id -un 2> /dev/null || echo none)"
grep -E '^(SigIgn|CapInh|CapPrm|CapEff|CapBnd|CapAmb|NoNewPrivs):' /proc/self/status 2> /dev/null | tr -d '\t' | sed 's/:/: /'
home=$(getent passwd "$uid" 2> /dev/null | cut -d: -f6)
# Asked (access(2), bash's -w), never written: run outside the container (ServerCheckScriptTests), it's a real home.
if [[ $home == /* && -d $home && -w $home ]]; then
    echo "home: $home writable"
else
    echo "home: ${home:-none} unusable"
fi
# The parent reads its child's /proc/<pid>/fd owner before and after the child makes itself non-dumpable.
if command -v python3 > /dev/null; then
    owners=$(python3 -c '
import ctypes, os, sys
go_r, go_w = os.pipe(); done_r, done_w = os.pipe()
pid = os.fork()
if pid == 0:
    os.close(go_w); os.close(done_r)
    os.read(go_r, 1)
    ctypes.CDLL(None).prctl(4, 0, 0, 0, 0)
    os.write(done_w, b"1")
    os.read(go_r, 1)
    os._exit(0)
os.close(go_r); os.close(done_w)
before = os.stat(f"/proc/{pid}/fd").st_uid
os.write(go_w, b"1"); os.read(done_r, 1)
after = os.stat(f"/proc/{pid}/fd").st_uid
os.write(go_w, b"1"); os.waitpid(pid, 0)
print(before, after)
' 2> /dev/null)
    echo "fd owner: ${owners:-unread} (dumpable, then not)"
else
    echo "fd owner: unread (no python3)"
fi
"$(command -v unshare || echo /usr/bin/unshare)" --user --map-current-user /bin/true > /dev/null 2>&1 && echo "userns: allowed" || echo "userns: refused"
echo "load: $(cut -d' ' -f1-3 /proc/loadavg 2> /dev/null || echo unread)"
echo "locale: ${LANG:-unset}"
echo "ptrace_scope: $(cat /proc/sys/kernel/yama/ptrace_scope 2> /dev/null || echo none)"
echo "apparmor_restrict_unprivileged_userns: $(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns 2> /dev/null || echo none)"
echo "limits: nofile $(ulimit -Sn):$(ulimit -Hn) nproc $(ulimit -Su) pids.max $(cat /sys/fs/cgroup/pids.max 2> /dev/null || echo none) cpu.max $(cat /sys/fs/cgroup/cpu.max 2> /dev/null || echo none) cpus $(nproc)"
echo "shm: $(df -k /dev/shm 2> /dev/null | awk 'NR == 2 { print $2 " KB" }')"
