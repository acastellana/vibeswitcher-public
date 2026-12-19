#!/bin/bash
# scripts/ci/check-workflows.sh: every workflow under .github/workflows/ runs by hand and for nothing else (a nightly:
# on one schedule and by hand); no push starts one (2026-12-05: the owner's push to v2 is what an install takes, and CI
# runs on demand, docs/process/v2-branch.md). A selected run's workflow (`… selected`) runs its tests only through
# scripts/ci/selected-job.sh; a full run's (`v2 linux`, `v2 macos`, the names whose failed run refuses an install) never
# does, and no other workflow takes those names or a name twice: a selected run
# can't pass for a full one. Each reads the repository and nothing more; uses only the actions named below, by commit; bounds every
# job's time (under 100 minutes); names no secret; holds no expression but those allowed below, each a whole line;
# runs on GitHub's own runners. Its concurrency puts every run on v2 in a group of its own (never cancelled) and lets a
# newer run of any other branch cancel the one before. Its build cache (scripts/ci/build-cache.sh) is restored after
# the checkout and the workflow check, into .build alone, and kept only by core's shard 1; a scheduled run has none.
# The full and selected runs' core job is a matrix of shards 1..N (scripts/ci/shard.sh), each run to its end. One line a failure, exit 1; "no workflows" and exit 1 when there are none. The Ubuntu workflow runs it
# first, so a workflow widened by accident fails its own run. A lint, not a boundary: it lives in the commit it
# checks.
set -uo pipefail
cd "$(dirname "$0")/../.."

allowed_actions=(
    "actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1"        # v7.0.1
    "actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9" # v7.0.2
    "actions/cache/restore@55cc8345863c7cc4c66a329aec7e433d2d1c52a9"   # v6.1.0
    "actions/cache/save@55cc8345863c7cc4c66a329aec7e433d2d1c52a9"      # v6.1.0
)
# The expressions a workflow may hold, each a whole line as written here, none in a run: line (one there would run text
# a commit can choose): the concurrency group (above); the build cache's key and fallbacks, from the step that
# scripts/ci/build-cache.sh writes them in; the core job's shard, from its own matrix, given to its steps as SHARD; and
# a macOS core shard's log's name.
allowed_expressions=(
    '^  group: v2-[a-z]+-\$\{\{ github\.ref == '"'"'refs/heads/v2'"'"' && github\.run_id \|\| github\.ref \}\}$'
    '^          key: \$\{\{ steps\.cache-key\.outputs\.key \}\}$'
    '^          restore-keys: \$\{\{ steps\.cache-key\.outputs\.restore \}\}$'
    '^      SHARD: \$\{\{ matrix\.shard \}\}$'
    '^          name: macos(-selected)?-test-log-core-\$\{\{ matrix\.shard \}\}$'
)

# The lines of job $2 in file $1 (from "  $2:" to the next job), as written.
job_block() {
    awk -v key="  $2:" '
        $0 == key { inside = 1; print; next }
        inside && /^  [A-Za-z0-9_-]+:$/ { exit }
        inside && /^[^ #]/ { exit }
        inside { print }
    ' "$1"
}
# The jobs of file $1, one name a line.
job_names() {
    awk '/^jobs:/ { inside = 1; next } inside && /^[^ #]/ { exit } inside && /^  [A-Za-z0-9_-]+:$/ { sub(/^  /, ""); sub(/:$/, ""); print }' "$1"
}

# The lines of the top-level block that starts at "$2:" in file $1, without indentation, blank lines or comments.
block() {
    awk -v key="$2:" '
        $0 == key { inside = 1; print; next }
        inside && /^[^ #]/ { exit }
        inside { sub(/^ +/, ""); sub(/ +#.*$/, ""); if ($0 != "" && $0 !~ /^#/) print }
    ' "$1"
}

# A workflow's concurrency, exactly: a group of its own (SLUG, its file's, once among them all) a ref, so a new run on a
# branch cancels the one before it, which no one waits for any more; but every run on v2 (a push or by hand) in a
# group of its own, its run's id, so none is ever cancelled or left pending behind another: the installers need each
# v2 commit's runs to finish (GitHub cancels a pending run of a group when a newer one queues, cancel-in-progress or
# not). A job's own concurrency could cancel one of v2's: refused.
concurrency_group='^group: v2-([a-z]+)-\$\{\{ github\.ref == '"'"'refs/heads/v2'"'"' && github\.run_id \|\| github\.ref \}\}$'

status=0
names=()
slugs=()
fail() { echo "$1: $2"; status=1; }

shopt -s nullglob dotglob
files=(.github/workflows/*.yml .github/workflows/*.yaml)
if (( ${#files[@]} == 0 )); then
    echo "no workflows"
    exit 1
fi

for file in "${files[@]}"; do
    # By hand alone; or, a nightly's, a schedule of one cron line and by hand. No push, of any branch: a push starts no
    # CI (2026-12-05).
    on=$(block "$file" on)
    [[ $on == $'on:\nworkflow_dispatch:' || $on =~ ^on:$'\n'schedule:$'\n''- cron: "'[0-9*/,\ -]+'"'$'\n'workflow_dispatch:$ ]] \
        || fail "$file" "on: must be exactly workflow_dispatch, or one schedule cron and workflow_dispatch: no push starts a run"
    grep -vE '^ *#' "$file" | grep -qE "^ *(- *)?[\"']?(push|pull_request|pull_request_target|workflow_run)[\"']? *:" \
        && fail "$file" "a push, pull request or other workflow's run would start it: CI runs by hand"
    # Its name: what the installers read of a run (`v2 linux`, `v2 macos`, by workflow name). A selected run's is
    # `… selected` and its tests go through scripts/ci/selected-job.sh alone; a full run's never selects.
    name=$(sed -n 's/^name: *//p' "$file" | head -1)
    selected=""
    [[ $name == *" selected" ]] && selected=1
    [[ -n $name ]] || fail "$file" "no name:"
    [[ " ${names[*]-} " == *"|$name| "* ]] && fail "$file" "the name $name is another workflow's too"
    names+=("|$name|")
    if [[ -n $selected ]]; then
        grep -vE '^ *#' "$file" | grep -qE 'scripts/test\.sh|scripts/ci/macos-tests\.sh|scripts/ci/full-suite\.sh' \
            && fail "$file" "a selected run runs its tests through scripts/ci/selected-job.sh alone"
        grep -q 'scripts/ci/selected-job\.sh' "$file" || fail "$file" "a selected run with no scripts/ci/selected-job.sh"
    else
        grep -qE 'selected-job\.sh|select-tests\.sh' "$file" && fail "$file" "only a selected run's workflow selects tests"
    fi
    if [[ $name == "v2 linux" || $name == "v2 macos" ]]; then
        [[ $on == $'on:\nworkflow_dispatch:' ]] \
            || fail "$file" "$name is a name the installers read: workflow_dispatch, nothing else"
    fi
    concurrency=$(block "$file" concurrency)
    group=$(sed -n 2p <<< "$concurrency")
    if [[ $(wc -l <<< "$concurrency") -eq 3 && $group =~ $concurrency_group && $(sed -n 3p <<< "$concurrency") == "cancel-in-progress: true" ]]; then
        slug=${BASH_REMATCH[1]}
        [[ " ${slugs[*]-} " == *" $slug "* ]] && fail "$file" "the concurrency group v2-$slug- is another workflow's too: one would cancel the other"
        slugs+=("$slug")
    else
        fail "$file" "concurrency: must be exactly a group v2-SLUG-\${{ github.ref == 'refs/heads/v2' && github.run_id || github.ref }} and cancel-in-progress: true (every run on v2 alone in its group, never cancelled)"
    fi
    (( $(grep -cE "concurrency[\"' ]*:" "$file") == 1 )) || fail "$file" "concurrency: may appear once, at the top"
    [[ $(block "$file" permissions) == $'permissions:\ncontents: read' ]] \
        || fail "$file" "permissions: must be exactly contents: read"
    # A job's own permissions: would override the file's.
    (( $(grep -cE "permissions[\"' ]*:" "$file") == 1 )) || fail "$file" "permissions: may appear once, at the top"
    while IFS= read -r action; do
        found=""
        for allowed in "${allowed_actions[@]}"; do [[ $action == "$allowed" ]] && found=1; done
        [[ -n $found ]] || fail "$file" "uses $action, which isn't one of the pinned actions"
    done < <(grep -E '^ +(- )?uses: ' "$file" | sed -E 's/^ +(- )?uses: +//; s/ +#.*$//')
    # Every uses: is in the one form read above (not quoted, not in a flow mapping, not oddly spaced).
    (( $(grep -cE "uses[\"' ]*:" "$file") == $(grep -cE '^ +(- )?uses: [^ ]+( +#.*)?$' "$file") )) \
        || fail "$file" "uses: in a form this check doesn't read"
    jobs=$(awk '/^jobs:/ { inside = 1; next } inside && /^[^ #]/ { exit } inside && /^  [A-Za-z0-9_-]+:/ { n++ } END { print n + 0 }' "$file")
    timeouts=$(grep -cE '^    timeout-minutes: [0-9]{1,2}$' "$file")
    (( jobs >= 1 && jobs == timeouts )) || fail "$file" "$jobs job(s) and $timeouts timeout-minutes: every job needs one"
    grep -qi 'secrets' "$file" && fail "$file" "names a secret"
    # No expression but the allowed ones (allowed_expressions, above), each a whole line.
    while IFS= read -r line; do
        found=""
        for allowed in "${allowed_expressions[@]}"; do [[ $line =~ $allowed ]] && found=1; done
        [[ -n $found ]] || fail "$file" "an expression this check doesn't allow: $line"
    done < <(grep -F '${{' "$file")
    # The build cache (scripts/ci/build-cache.sh): restored only after the checkout and, where the job has it, the
    # workflow check, from the key its own step wrote, into .build alone; kept only by core's shard 1's keep step. A
    # nightly or other scheduled run builds from nothing.
    if grep -qE '^ +(- )?uses: actions/cache/' "$file"; then
        [[ $on == on:$'\n'schedule:* ]] && fail "$file" "a scheduled run restores or keeps no build cache: it builds from nothing"
        (( $(grep -cE '^ +(- )?uses: actions/cache/(restore|save)@' "$file") == $(grep -cE '^          path: \.build$' "$file") )) \
            || fail "$file" "a build cache's path is .build, nothing else"
        for jobname in $(job_names "$file"); do
            lines=$(job_block "$file" "$jobname")
            restore=$(grep -nE '^ +(- )?uses: actions/cache/restore@' <<< "$lines" | head -1 | cut -d: -f1)
            save=$(grep -nE '^ +(- )?uses: actions/cache/save@' <<< "$lines" | head -1 | cut -d: -f1)
            [[ -n $restore || -n $save ]] || continue
            checkout=$(grep -nE '^ +(- )?uses: actions/checkout@' <<< "$lines" | head -1 | cut -d: -f1)
            check=$(grep -nE '^ +run: bash scripts/ci/check-workflows\.sh$' <<< "$lines" | head -1 | cut -d: -f1)
            keystep=$(grep -nE '^        run: bash scripts/ci/build-cache\.sh key (linux|macos) >> "\$GITHUB_OUTPUT"$' <<< "$lines" | head -1 | cut -d: -f1)
            if [[ -n $restore ]]; then
                [[ -n $checkout ]] && (( checkout < restore )) || fail "$file" "$jobname: the build cache is restored before the checkout"
                [[ -z $check ]] || (( check < restore )) || fail "$file" "$jobname: the build cache is restored before the workflow check"
                [[ -n $keystep ]] && (( keystep < restore )) && grep -qE '^        id: cache-key$' <<< "$lines" \
                    || fail "$file" "$jobname: the build cache's key doesn't come from scripts/ci/build-cache.sh key, in a step before the restore"
            fi
            if [[ -n $save ]]; then
                [[ $jobname == core ]] && grep -qE '^        if: \(success\(\) \|\| failure\(\)\) && steps\.cache-keep\.outputs\.save == '"'"'true'"'"'$' <<< "$lines" \
                    && grep -qE '^        run: bash scripts/ci/build-cache\.sh keep >> "\$GITHUB_OUTPUT"$' <<< "$lines" && [[ -n $restore ]] && (( restore < save )) \
                    || fail "$file" "$jobname: the build cache is kept only by core, after its restore, when scripts/ci/build-cache.sh keep says so"
            fi
        done
    fi
    # The core job's shards (scripts/ci/shard.sh): a matrix 1..N, none stopping the others, each running shard SHARD
    # of N through scripts/ci/core-shard.sh (a full run) or scripts/ci/selected-job.sh (a selected one), N the matrix's.
    if [[ $name == "v2 linux" || $name == "v2 macos" || $name == "v2 linux selected" || $name == "v2 macos selected" ]]; then
        lines=$(job_block "$file" core)
        shards=$(sed -nE 's/^        shard: \[([0-9, ]+)\]$/\1/p' <<< "$lines" | tr -d ' ')
        count=$(tr ',' '\n' <<< "$shards" | grep -c .)
        expected=$(seq 1 "$count" 2> /dev/null | paste -sd, -)
        os=linux
        [[ $name == "v2 macos"* ]] && os=macos
        if [[ -z $lines ]]; then
            fail "$file" "no core job"
        elif [[ -z $shards || $shards != "$expected" ]]; then
            fail "$file" "core: its matrix must be shard: [1, 2, …, N], each once, from 1"
        else
            grep -qE '^      fail-fast: false$' <<< "$lines" || fail "$file" "core: fail-fast: false, so one shard's failure doesn't stop the others"
            grep -qE '^      SHARD: \$\{\{ matrix\.shard \}\}$' <<< "$lines" || fail "$file" "core: SHARD isn't the matrix's shard"
            if [[ $name == *" selected" ]]; then
                want="bash scripts/ci/selected-job.sh $os core \"\$SHARD/$count\""
            else
                want="bash scripts/ci/core-shard.sh $os \"\$SHARD\" $count"
            fi
            grep -qxF "        run: $want" <<< "$lines" || grep -qxF "        run: $want 2>&1 | tee test.log" <<< "$lines" \
                || fail "$file" "core: its tests run as \`$want\` (N the matrix's $count)"
        fi
    fi
    grep -qE '^ *(container|services|runs-on: .*self-hosted)' "$file" && fail "$file" "a container, a service or a self-hosted runner"
done
exit $status
