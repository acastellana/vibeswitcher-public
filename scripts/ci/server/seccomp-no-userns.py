# scripts/ci/server/seccomp-no-userns.py DEFAULT OUT: Podman's default seccomp profile (DEFAULT, the server's
# /usr/share/containers/seccomp.json), less one thing: a new user namespace. Written to OUT for the server check's test
# containers (scripts/ci/server/vsci-run.sh, `--security-opt seccomp=OUT`), run with `python3 -I` on the server.
#
# Why: GitHub's runner refuses an unprivileged user namespace (AppArmor, apparmor_restrict_unprivileged_userns 1), and
# the suites skip what needs one there. Inside a rootless container on the server the same sysctl is 1, but a nested
# user namespace was allowed (Podman's profile allows unshare and clone with CLONE_NEWUSER), so on 172e418b
# SandboxPrototypeTests ran the prototype box, which GitHub skips, and the container's masked /proc refused it. With
# this profile `unshare --user` fails in the container as on GitHub, and the suites skip as they do there. The probe
# checks it (lib.sh's `userns_refused`).
#
# How: unshare, clone and clone3 are taken out of every rule of DEFAULT, then put back: unshare and clone allowed only
# when their flags (the first argument, on x86_64 and arm64 both) lack CLONE_NEWUSER; clone3, whose flags are behind a
# pointer seccomp can't read, answers ENOSYS, so glibc falls back to clone (Docker's profile does the same). Anything
# else in DEFAULT is kept as it is. Prints what it changed.
import json
import sys

CLONE_NEWUSER = 0x10000000
ENOSYS = 38
TAKEN = {"unshare", "clone", "clone3"}

if len(sys.argv) != 3:
    sys.exit("usage: seccomp-no-userns.py DEFAULT OUT")
with open(sys.argv[1]) as given:
    profile = json.load(given)
rules = profile.get("syscalls")
if not isinstance(rules, list) or profile.get("defaultAction") in (None, "SCMP_ACT_ALLOW"):
    sys.exit(f"seccomp-no-userns: {sys.argv[1]} isn't an allow-list profile (defaultAction {profile.get('defaultAction')})")
kept, dropped = [], 0
for rule in rules:
    names = rule.get("names") or ([rule["name"]] if "name" in rule else [])
    left = [name for name in names if name not in TAKEN]
    dropped += len(names) - len(left)
    if not left:
        continue
    rule = dict(rule)
    rule.pop("name", None)
    rule["names"] = left
    kept.append(rule)
without_new_user = [{"index": 0, "value": CLONE_NEWUSER, "valueTwo": 0, "op": "SCMP_CMP_MASKED_EQ"}]
kept += [
    {"names": ["unshare", "clone"], "action": "SCMP_ACT_ALLOW", "args": without_new_user},
    {"names": ["clone3"], "action": "SCMP_ACT_ERRNO", "errnoRet": ENOSYS},
]
profile["syscalls"] = kept
with open(sys.argv[2], "w") as out:
    json.dump(profile, out, indent=1)
print(f"seccomp-no-userns: {dropped} entries of unshare, clone and clone3 replaced: no CLONE_NEWUSER, clone3 ENOSYS")
