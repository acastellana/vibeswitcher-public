#!/bin/bash
# scripts/ci/select-tests.sh: what a selected CI run runs, from the paths a push changed and scripts/ci/test-map.txt.
# A selected run is `v2 linux selected` or `v2 macos selected` (a push to any branch but v2); `v2 linux` and `v2 macos`,
# the full runs the installers require, never call this. Fails open: a path the map doesn't hold, a map it can't read,
# or a base it can't diff against selects everything.
#
#   select-tests.sh selectors < PATHS          the selectors the changed paths (one a line) make: `everything` alone,
#                                              or `lints` and the targets and suites, one a line, sorted
#   select-tests.sh job OS JOB < PATHS         for one job of a selected run (OS linux or macos; JOB platform, core,
#                                              pages (linux), host, app (macos)): `skip`, `full`, or the swift test
#                                              options it runs with, one a line
#   select-tests.sh paths BASE HEAD            the paths changed from BASE to HEAD, one a line (renames as a deletion
#                                              and an addition); exit 1 when git can't say
#   select-tests.sh show BASE HEAD             a table: the paths, the selectors, and each job's choice on both runners
#   select-tests.sh base HEAD                  the commit a selected run of HEAD diffs against and why, "BASE<TAB>HOW";
#                                              exit 1 when there is none (the run then runs everything)
#
# The base: the commit recorded in scripts/ci/selection-base.txt (on the join branch: a commit both full runs, `v2 linux`
# and `v2 macos`, passed on, recorded after they did) when it is a commit, an ancestor of HEAD and no older than HEAD's
# merge base with origin/v2, and, in a CI run, GitHub says both full runs' latest runs on it passed; else that merge
# base, as without the file (what the last full runs on v2 covered); else none. The file is read from HEAD's first
# parent, so a commit can't narrow its own selection; a push of two commits can, but only to a commit GitHub says both
# full runs passed on, which is the protection. Passed over, the file is named with why. Outside CI (a dry run, the
# server check) its structure alone counts, and the run says so. A selected run is never what lets a commit be
# installed: the full runs on the exact commit are.
#
# MAP=FILE reads another map, BASE_FILE=PATH another recorded base's path, BASE_RUNS=FILE GitHub's answer about the runs
# on a commit (this script's own tests).
set -uo pipefail
export LC_ALL=C
cd "$(dirname "$0")/../.."
map=${MAP:-scripts/ci/test-map.txt}
base_file=${BASE_FILE:-scripts/ci/selection-base.txt}

# The map's lines as "PATH<TAB>SELECTORS", longest PATH first, a PATH on several lines once with all their selectors.
# Exit 1 on a line it can't read.
entries() {
    [[ -r $map ]] || return 1
    awk '
        /^[[:space:]]*(#|$)/ { next }
        {
            if (!match($0, /^[^[:space:]]+  +[^[:space:]]/)) { bad = 1; exit }
            path = $1; $1 = ""; sub(/^[[:space:]]+/, "")
            if (!(path in value)) order[++n] = path
            value[path] = value[path] (value[path] == "" ? "" : " ") $0
        }
        END {
            if (bad) exit 1
            for (i = 1; i <= n; i++) print length(order[i]) "\t" order[i] "\t" value[order[i]]
        }
    ' "$map" | sort -t$'\t' -k1,1nr | cut -f2-
}

# The selectors for the paths on stdin; `everything` when anything can't be read.
selectors() {
    local table out
    table=$(entries) && [[ -n $table ]] || { echo everything; return; }
    out=$(awk -F'\t' '
        NR == FNR { key[++n] = $1; value[n] = $2; next }
        /^$/ { next }
        {
            hit = ""
            for (i = 1; i <= n; i++) {
                k = key[i]
                if ((substr(k, length(k)) == "/" && index($0, k) == 1) || $0 == k) { hit = value[i]; break }
            }
            if (hit == "") hit = "everything"
            m = split(hit, words, " ")
            for (j = 1; j <= m; j++) chosen[words[j]] = 1
        }
        END {
            if ("everything" in chosen) { print "everything"; exit }
            print "lints"
            for (s in chosen) if (s != "lints") print s
        }
    ' <(printf '%s\n' "$table") -) && [[ -n $out ]] || { echo everything; return; }
    sort -u <<< "$out"
}

# The swift test options of job $2 on $1 for the selectors on stdin; `skip` when it has nothing to run, `full` when it
# runs as a full run's job does.
job() {
    local os=$1 job=$2 chosen filters=() skips=() targets=() target suite
    chosen=$(cat)
    # Nothing read (a selection that failed) is everything too: fail open.
    if [[ -z $chosen ]] || grep -qx everything <<< "$chosen"; then echo full; return; fi
    case $os/$job in
        linux/platform|macos/platform) targets=(VibePlatformTests) ;;
        linux/core|macos/core) targets=(VibeCoreTests VibeNodeTests) ;;
        linux/pages) targets=(VibeNodeTests) ;;
        linux/host|macos/host) targets=(VibeHostTests) ;;
        macos/app) targets=(VibeSwitcherTests) ;;
        *) echo "select-tests.sh: no job $job on $os" >&2; return 2 ;;
    esac
    # Every lint suite, in each runner's core job (one bundle holds every target's tests, so one job reads them all).
    [[ $job == core ]] && filters+=('LintTests')
    for target in "${targets[@]}"; do
        if grep -qx "$target" <<< "$chosen"; then
            if [[ $os/$job == linux/pages ]]; then filters+=('PageCheckTests'); else filters+=("^$target\\."); fi
            continue
        fi
        while IFS= read -r suite; do
            [[ -n $suite ]] || continue
            # The page checks have the pages job of their own on Linux.
            if [[ $os == linux && $suite == *PageCheckTests ]]; then
                [[ $job == pages ]] && filters+=("^$target\\.$suite/")
            elif [[ $os/$job != linux/pages ]]; then
                filters+=("^$target\\.$suite/")
            fi
        done < <(sed -n "s/^$target\\.//p" <<< "$chosen")
    done
    (( ${#filters[@]} )) || { echo skip; return; }
    # As the full run's core job: the page checks are the pages job's.
    [[ $os/$job == linux/core ]] && skips+=(--skip PageCheckTests)
    for filter in "${filters[@]}"; do printf -- '--filter\n%s\n' "$filter"; done
    for skip in ${skips[@]+"${skips[@]}"}; do printf '%s\n' "$skip"; done
}

# The paths changed from $1 to $2.
paths() {
    git rev-parse -q --verify "$1^{commit}" > /dev/null && git rev-parse -q --verify "$2^{commit}" > /dev/null || return 1
    git diff --no-renames --name-only "$1" "$2" || return 1
}

# Whether GitHub says the latest push or by-hand run of both `v2 linux` and `v2 macos` on commit $1 passed, as the
# installers ask it (scripts/install-node-mac.sh's jq); its answer read from BASE_RUNS when set (this script's tests).
# Asked without a token: the repository is public, and a run's token reads the repository and nothing more. No answer,
# a limit hit or a run not passed is a no: the recorded base is passed over.
both_full_runs_passed() {
    local answer workflow latest
    if [[ -n ${BASE_RUNS:-} ]]; then
        answer=$(cat "$BASE_RUNS") || return 1
    else
        [[ ${GITHUB_REPOSITORY:-} =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || return 1
        answer=$(curl -fsS --max-time 30 -H 'Accept: application/vnd.github+json' \
            "https://api.github.com/repos/$GITHUB_REPOSITORY/actions/runs?head_sha=$1&per_page=100") || return 1
    fi
    for workflow in "v2 linux" "v2 macos"; do
        latest=$(printf '%s' "$answer" | jq -r --arg w "$workflow" --arg c "$1" '
            [.workflow_runs[] | select(.name == $w and .head_sha == $c and (.event == "push" or .event == "workflow_dispatch"))]
            | max_by(.id) | if . == null then "no run" else "run \(.id) \(.status)/\(.conclusion)" end' 2> /dev/null) || return 1
        [[ $latest == *" completed/success" ]] || { echo "$workflow's latest run on ${1:0:12} is ${latest:-unreadable}" >&2; return 1; }
    done
}

# The base for HEAD $1, "BASE<TAB>HOW"; exit 1 when there is none. The recorded base is read from HEAD's first parent,
# never HEAD: a commit that changes it doesn't select with its own change (the next commit does). In a CI run
# (GITHUB_ACTIONS=true) it counts only when GitHub says both full runs passed on it (`both_full_runs_passed`).
base() {
    local head=$1 merge recorded why="" said
    head=$(git rev-parse -q --verify "$head^{commit}") || return 1
    merge=$(git merge-base "$head" refs/remotes/origin/v2 2> /dev/null) || merge=""
    if ! said=$(git show "$head^:$base_file" 2> /dev/null); then
        why="no $base_file in HEAD's parent"
    else
        recorded=$(awk '!/^[[:space:]]*(#|$)/ { print $1; exit }' <<< "$said")
        if [[ ! $recorded =~ ^[0-9a-f]{40}$ ]] || ! git cat-file -e "$recorded^{commit}" 2> /dev/null; then
            why="$base_file names no commit here"
        elif ! git merge-base --is-ancestor "$recorded" "$head"; then
            why="$base_file's ${recorded:0:12} isn't an ancestor of HEAD"
        elif [[ -z $merge ]]; then
            why="no merge base with origin/v2 to hold $base_file's ${recorded:0:12} against"
        elif ! git merge-base --is-ancestor "$merge" "$recorded"; then
            why="$base_file's ${recorded:0:12} is older than the merge base with origin/v2"
        elif [[ ${GITHUB_ACTIONS:-} == true ]] && ! both_full_runs_passed "$recorded"; then
            why="GitHub doesn't say both full runs passed on $base_file's ${recorded:0:12}"
        else
            printf '%s\tthe recorded base (%s%s)\n' "$recorded" "$base_file" "$([[ ${GITHUB_ACTIONS:-} == true ]] && echo ", both full runs passed on it" || echo ", not asked of GitHub outside CI")"
            return 0
        fi
    fi
    [[ -n $merge ]] || return 1
    printf '%s\tthe merge base with origin/v2 (%s)\n' "$merge" "$why"
}

case ${1:-} in
    selectors) selectors ;;
    base) [[ $# == 2 ]] || { echo "select-tests.sh base HEAD" >&2; exit 2; }; base "$2" ;;
    job) [[ $# == 3 ]] || { echo "select-tests.sh job OS JOB < PATHS" >&2; exit 2; }; selectors | job "$2" "$3" ;;
    paths) [[ $# == 3 ]] || { echo "select-tests.sh paths BASE HEAD" >&2; exit 2; }; paths "$2" "$3" ;;
    show)
        [[ $# == 3 ]] || { echo "select-tests.sh show BASE HEAD" >&2; exit 2; }
        changed=$(paths "$2" "$3") || { echo "can't diff $2..$3: everything"; exit 0; }
        echo "paths ($(grep -c . <<< "$changed")):"; sed 's/^/  /' <<< "$changed" | head -40
        chosen=$(selectors <<< "$changed")
        echo "selectors: $(tr '\n' ' ' <<< "$chosen")"
        for pair in linux/platform linux/core linux/pages linux/host macos/platform macos/core macos/host macos/app; do
            printf '  %-15s %s\n' "$pair" "$(job "${pair%/*}" "${pair#*/}" <<< "$chosen" | paste -sd' ' -)"
        done
        ;;
    *) sed -n '2,/^set /p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 2 ;;
esac
