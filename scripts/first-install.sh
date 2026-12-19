#!/usr/bin/env -S -i PATH=/usr/bin:/bin /bin/bash -p
# The node's first install as one short line, and the commit to give it (the user guide's dead ends 1 and 2, 2026-12-04).
#
#   scripts/first-install.sh --newest    prints the newest tip the repository's owner pushed to v2 (a plain push, by
#                                        GitHub's push log) with no failed full CI run (`v2 linux`, `v2 macos`), as
#                                        install-node.sh judges one; it reads GitHub and changes nothing.
#                                        Linux only: there it reads GitHub as install-node.sh does (/usr/bin/gh, the
#                                        token read from gh's own store, then gh with no config of the user's: HOME and
#                                        GH_CONFIG_DIR a folder none of the user's processes can make). On a Mac, whose
#                                        installer reads gh's token from the login keychain itself, it is refused.
#   scripts/first-install.sh COMMIT      runs this checkout's installer for COMMIT exactly as its header says to run it:
#                                        /usr/bin/env -i HOME=<home> PATH=/usr/bin:/bin /bin/bash <its absolute path> COMMIT
#                                        (scripts/install-node.sh on Linux; on a Mac scripts/install-node-mac.sh, with -p)
#
# Run it as a program, from your checkout (`scripts/first-install.sh …`, never `bash scripts/first-install.sh …`): its
# first line starts it with nothing of your shell's environment but PATH=/usr/bin:/bin, under `bash -p` (no exported
# function, no BASH_ENV, no ENV), as the installer's own rule asks. Started any other way (anything else in its
# environment), it refuses and runs nothing. The home is the user database's (getent passwd; on a Mac `id -P`), never
# HOME. Anything but one of the two lines above is refused, and so is a COMMIT that isn't 40 lowercase hex digits.
# The installer checks the commit again (on v2, pushed as a tip by the owner, no failed full CI run): `--newest` only
# saves looking for it, and a wrong
# answer from GitHub or gh makes the install refuse, never install something else.
#
# Exit codes: 64 usage or an environment that isn't clean; 1 GitHub couldn't be read or no commit passed; for COMMIT,
# the installer's own (its header lists them).
#   --newest --gh PATH   (for a test, on any system) ask PATH instead of /usr/bin/gh; still read-only: it changes only
#                        what is printed, which the installer checks again
set -u -o pipefail
IFS=$' \t\n'

fail() { printf 'first-install: %s\n' "$2" >&2; exit "$1"; }

# Only what the first line passes, and what bash itself exports: anything else came from a start that wasn't clean.
for name in $(builtin compgen -e); do
    case $name in
        PATH|PWD|OLDPWD|SHLVL|_) ;;
        *) fail 64 "started with your shell's environment ($name and the rest): run it as scripts/first-install.sh COMMIT, never through bash or env" ;;
    esac
done
[[ $PATH == /usr/bin:/bin ]] || fail 64 "started with PATH=$PATH: run it as scripts/first-install.sh COMMIT, never through bash or env"

here=$(/usr/bin/dirname -- "$0") && here=$(cd -P -- "$here" && builtin pwd -P) || fail 1 "can't tell where this script is"
if [[ $(/usr/bin/uname -s) == Darwin ]]; then
    entry=$(/usr/bin/id -P) || fail 1 "the user database has no entry for this user"
    IFS=: read -r _ _ _ _ _ _ _ _ home _ <<< "$entry"
    installer=$here/install-node-mac.sh
    bash_flags=(-p)
else
    entry=$(/usr/bin/getent passwd "$(/usr/bin/id -u)") || fail 1 "getent passwd has no entry for this user"
    IFS=: read -r _ _ _ _ _ home _ <<< "$entry"
    installer=$here/install-node.sh
    bash_flags=()
fi
[[ $home == /* ]] || fail 1 "the user database gives no home folder"
[[ -f $installer ]] || fail 1 "no installer beside this script ($installer)"

usage="usage: scripts/first-install.sh COMMIT | --newest   (COMMIT: 40 lowercase hex digits; --newest prints the one to give it)"

if [[ ${1:-} == --newest ]]; then
    gh=/usr/bin/gh
    case $# in
        1) [[ $(/usr/bin/uname -s) != Darwin ]] \
               || fail 1 "on a Mac --newest isn't offered (the Mac's installer reads gh's token from the login keychain itself, and this script reads no keychain): run scripts/first-install.sh --newest on your Linux node, or take the newest commit you pushed to v2 (git log origin/v2 after a fetch, or v2's page on GitHub); the installer checks it again"
           [[ -x $gh ]] || fail 1 "no /usr/bin/gh: install it and log in (gh auth login)" ;;
        3) [[ $2 == --gh && $3 == /* ]] || fail 64 "$usage"
           gh=$3 ;;
        *) fail 64 "$usage" ;;
    esac
    # The installers' repository and workflows, read from the installer beside this script (one copy of each).
    repository=$(/usr/bin/sed -n 's/^    local -r repository=\([A-Za-z0-9_.-]*\/[A-Za-z0-9_.-]*\)$/\1/p' "$installer" | /usr/bin/head -n 1)
    [[ -n $repository ]] || fail 1 "$installer names no repository"
    # As install-node.sh: the token read once from gh's own store (a local read), then gh with nothing of the user's
    # (no config.yml, whose http_unix_socket could answer the check).
    token=$(/usr/bin/env -i HOME="$home" PATH=/usr/bin:/bin "$gh" auth token -h github.com 2> /dev/null) || token=""
    [[ -n $token ]] || fail 1 "gh has no token for github.com: gh auth login, then try again"
    gh_read() {
        /usr/bin/env -i HOME=/nonexistent PATH=/usr/bin:/bin GH_CONFIG_DIR=/nonexistent GH_TOKEN="$token" \
            GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 "$gh" "$@"
    }
    pushes=$(gh_read api --paginate "repos/$repository/activity?ref=refs/heads/v2&per_page=100") \
        || fail 1 "gh couldn't read v2's push log (gh auth login, then try again)"
    # The tips the owner pushed to v2 (plain pushes: never a force-push, another actor's or another ref's), newest first.
    tips=$(printf '%s\n' "$pushes" | /usr/bin/env -i PATH=/usr/bin:/bin /usr/bin/jq -s -r --arg owner "${repository%%/*}" '
        if length > 0 and all(type == "array") then add else error("not lists") end
        | [.[] | select(type == "object" and .activity_type == "push" and .ref == "refs/heads/v2" and .actor.login? == $owner
                        and (.after | type == "string" and test("^[0-9a-f]{40}$")))]
        | sort_by(.timestamp) | reverse | map(.after) | reduce .[] as $t ([]; if index([$t]) then . else . + [$t] end) | .[]') \
        || fail 1 "GitHub's push log of v2 couldn't be read"
    # The first of them (20 at most) with no red full run, as install-node.sh's voucher_rule judges one: each tip's own
    # runs on every branch; red when its latest run that decides (finished and not cancelled, skipped or neutral; or a
    # re-run in place that hasn't passed, an earlier attempt unknown) didn't pass: a later run that passes clears it.
    newest=""
    for tip in $(printf '%s\n' "$tips" | /usr/bin/head -n 20); do
        runs=$(gh_read api "repos/$repository/actions/runs?head_sha=$tip&per_page=100") \
            || fail 1 "gh couldn't read the CI runs of $tip (gh auth login, then try again)"
        judged=$(printf '%s\n' "$runs" | /usr/bin/env -i PATH=/usr/bin:/bin /usr/bin/jq -r --arg c "$tip" '
            def red($w): [.workflow_runs[] | select(.name == $w and .head_sha == $c and (.event == "push" or .event == "workflow_dispatch"))
                    | select(((.run_attempt // 1) > 1 and (.status != "completed" or .conclusion != "success"))
                        or (.status == "completed" and ((.conclusion // "none") | IN("cancelled", "skipped", "neutral") | not)))]
                | max_by(.id) | . != null and (.status != "completed" or .conclusion != "success");
            if (.workflow_runs | type) != "array" or (.total_count | type) != "number" or .total_count > (.workflow_runs | length) then error("unreadable")
            elif (. as $a | any("v2 linux", "v2 macos"; . as $w | $a | red($w))) then "red" else "ok" end') \
            || fail 1 "GitHub's CI runs of $tip couldn't be read whole"
        if [[ $judged == ok ]]; then newest=$tip; break; fi
    done
    [[ $newest =~ ^[0-9a-f]{40}$ ]] || fail 1 "no tip you pushed to v2 without a failed full CI run: push one (or start the failed workflow on it again by hand), then ask again"
    printf '%s\n' "$newest"
    exit 0
fi

[[ $# == 1 && $1 =~ ^[0-9a-f]{40}$ ]] || fail 64 "$usage"
exec /usr/bin/env -i HOME="$home" PATH=/usr/bin:/bin /bin/bash ${bash_flags[@]+"${bash_flags[@]}"} "$installer" "$1"
