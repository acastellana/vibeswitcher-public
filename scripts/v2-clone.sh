#!/bin/bash
# A v2 task's clone of the join, built from a warm tree instead of from nothing. Every v2 task used to `git clone` the
# join into its worktree (.vibeswitcher/NAME) and compile the whole package there: 6 to 9 minutes and 3.3 GB of .build
# per clone, five or six at a time (docs/process/v2-warm-clones.md has the measurements). A build folder can't be
# copied to another path (SwiftPM writes absolute paths everywhere: a cp -c'd .build fails on its SDK ModuleCache, and
# without that rebuilds everything), and a fresh checkout at the same path recompiles every file (new mtimes). What
# stays warm is a tree that stays where it is: a pool of build slots at fixed paths, <main>/.vibeswitcher/v2-slots/
# slot-K. A worker can't edit there (a path outside its worktree stops on a permission prompt only the user can
# answer), so it edits in its own clone inside its worktree, as before, and builds and tests through this script,
# which copies the clone's working tree (committed or not) into its slot by git and runs the command there.
#
# scripts/v2-clone.sh NAME [BRANCH]   in a task worktree (<main>/.vibeswitcher/worktrees/<slug>): .vibeswitcher/NAME
#     becomes a `git clone --branch BRANCH` of the join (default: the join's current branch; its objects are hard
#     links, so it costs the checkout only), and a free slot is claimed for it: the one whose last build is closest.
#     It says which slot, and how warm: how many build inputs differ from what the slot last built.
# scripts/v2-clone.sh --run NAME -- COMMAND…   copies NAME's working tree into its slot (tracked and untracked files,
#     edits not committed included, ignored files not) and runs COMMAND there, e.g. `bash scripts/test.sh --filter X`.
#     Its output names NAME's files, not the slot's; its status is COMMAND's. Only files that changed since the slot's
#     last run are written, so only those (and what depends on them) compile. One run at a time per slot.
# scripts/v2-clone.sh --release NAME  gives NAME's slot back (NAME stays). Removing the clone does the same.
# scripts/v2-clone.sh --refresh [N]   after the join moves (the lead, after merging into it): checks the join's branch
#     out in up to N free slots (default 1) and builds it there (V2_CLONE_WARM), one at a time.
# scripts/v2-clone.sh --status        each slot: busy (whose clone) or free, clean or why not, what it holds.
#   --pool N   the pool's size (default 4, or V2_CLONE_POOL): slots are made as they're needed, up to N.
#
# A slot is free when no existing clone claims it, nothing runs in it, and it is clean (no change git sees, no ignored
# file under Sources/, Tests/, Keeper/, no merge or rebase under way); a slot that isn't is never taken. With every
# slot busy (or the pool full), NAME gets no slot and --run builds in NAME itself, cold, as before; it never waits.
#
# A task contract says, in place of its `git clone` line:
#   bash scripts/v2-clone.sh NAME [BRANCH]                       # in the worktree; edit and commit in .vibeswitcher/NAME
#   bash scripts/v2-clone.sh --run NAME -- bash scripts/test.sh --filter X   # every build and test, never in NAME itself
#
# The main checkout is V2_CLONE_MAIN (default: the repository's, from git), the join V2_CLONE_JOIN (default
# <main>/.vibeswitcher/worktrees/v2-phase-1-join/.vibeswitcher/v2-join), the pool V2_CLONE_SLOTS, the refresh's build
# V2_CLONE_WARM (default `bash scripts/test.sh --filter FuzzyMatchTests`, in the slot): the tests point them at
# scratch folders. Nothing here deletes a slot, a clone or a branch; what a slot held is
# only ever a copy of a clone's tree or the join's.
set -uo pipefail

self=$0
usage() { sed -n '12,26p' "$self" | sed 's/^# \{0,1\}//'; }
refuse() { echo "v2-clone: $*" >&2; exit 1; }
bad_usage() { echo "v2-clone: $*" >&2; usage >&2; exit 2; }
say() { echo "v2-clone: $*"; }

pool=${V2_CLONE_POOL:-4}
mode=clone
name=""
branch=""
refresh_count=1
internal=""
command=()
while (($#)); do
    case $1 in
        -h | --help) usage; exit 0 ;;
        --pool)
            [[ ${2:-} =~ ^[1-9][0-9]*$ ]] || bad_usage "--pool needs a number of slots (1 or more)"
            pool=$2
            shift 2
            ;;
        --status) mode=status; shift ;;
        --refresh)
            mode=refresh
            shift
            if [[ ${1:-} =~ ^[0-9]+$ ]]; then refresh_count=$1; shift; fi
            ;;
        --release | --run)
            mode=${1#--}
            [[ -n ${2:-} && ${2:-} != -* ]] || bad_usage "$1 needs the NAME of the clone"
            name=$2
            shift 2
            if [[ $mode == run ]]; then
                [[ ${1:-} == -- ]] || bad_usage "--run NAME needs -- and the command to run"
                shift
                (($#)) || bad_usage "--run NAME -- needs a command to run"
                command=("$@")
                set --
            fi
            ;;
        __claim | __take | __sync) internal=${1#__}; shift; break ;;
        -*) bad_usage "unknown option $1" ;;
        *)
            if [[ -z $name ]]; then name=$1
            elif [[ -z $branch ]]; then branch=$1
            else bad_usage "too many arguments: $1"
            fi
            shift
            ;;
    esac
done
[[ $pool =~ ^[1-9][0-9]*$ ]] || bad_usage "the pool's size must be a number of slots (1 or more), not '$pool'"
if [[ -z $internal && ($mode == clone || $mode == run || $mode == release) ]]; then
    [[ -n $name ]] || bad_usage "NAME is needed: scripts/v2-clone.sh NAME [BRANCH]"
    [[ $name =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ && ${#name} -le 64 ]] \
        || bad_usage "NAME must be letters, digits, '.', '_' or '-' (not first), at most 64: '$name'"
fi

if [[ -n ${V2_CLONE_MAIN:-} ]]; then
    main=$(cd "$V2_CLONE_MAIN" && pwd -P) || refuse "no main checkout at $V2_CLONE_MAIN"
else
    common=$(git rev-parse --path-format=absolute --git-common-dir 2> /dev/null) || refuse "not inside a git repository"
    main=$(cd "$(dirname "$common")" && pwd -P) || refuse "can't read the main checkout's folder"
fi
join=${V2_CLONE_JOIN:-$main/.vibeswitcher/worktrees/v2-phase-1-join/.vibeswitcher/v2-join}
slots=${V2_CLONE_SLOTS:-$main/.vibeswitcher/v2-slots}
warm=${V2_CLONE_WARM:-bash scripts/test.sh --filter FuzzyMatchTests}
# The files whose change makes SwiftPM compile: what "how warm" counts.
build_inputs=(Sources Tests Keeper Package.swift Package.resolved)
# git with the snapshot commits' identity, fixed so a clone without git's user settings can make them (and its reflog
# entries). Only the script's own commits and checkouts take it: it is never exported, so COMMAND and the refresh's
# build see the caller's identity (a test that checks a commit's author reads its own fixture's, not v2-clone).
own_git() {
    GIT_AUTHOR_NAME=v2-clone GIT_AUTHOR_EMAIL=v2-clone@localhost GIT_COMMITTER_NAME=v2-clone GIT_COMMITTER_EMAIL=v2-clone@localhost \
        git "$@"
}

real() { (cd "$1" 2> /dev/null && pwd -P); }
[[ -d $slots ]] && slots=$(real "$slots")

# The slot the clone at $1 claims (its .git/v2-slot), if that slot still names the clone as its owner; else nothing.
claimed_slot() {
    local clone=$1 slot
    [[ -f $clone/.git/v2-slot ]] || return 0
    slot=$(cat "$clone/.git/v2-slot")
    [[ -n $slot && -d $slot && -f $slot.owner && $(cat "$slot.owner") == "$clone" ]] && echo "$slot"
    return 0
}

# "busy: …", "dirty: …" or "free" for the slot at $1 (slot-K's folder).
slot_state() {
    local slot=$1 owner pid git_dir status ignored marker
    if [[ -f $slot.owner ]]; then
        owner=$(cat "$slot.owner")
        if [[ -n $owner && $(claimed_slot "$owner") == "$slot" ]]; then
            echo "busy: $owner claims it"
            return
        fi
    fi
    if [[ -f $slot.refresh ]]; then
        pid=$(cat "$slot.refresh")
        if [[ $pid =~ ^[0-9]+$ ]] && kill -0 "$pid" 2> /dev/null; then
            echo "busy: a refresh (pid $pid) builds in it"
            return
        fi
    fi
    # A --run holds the slot's lock from its sync to its command's end, whatever that command's arguments say.
    if [[ -e $slot.lock ]] && ! lockf -k -s -t 0 "$slot.lock" true 2> /dev/null; then
        echo "busy: a run holds its lock"
        return
    fi
    pid=$(pgrep -f "$slot/" | grep -vx "$$" | head -1)
    if [[ -n $pid ]]; then
        echo "busy: process $pid runs in it ($(ps -o comm= -p "$pid" 2> /dev/null | xargs basename 2> /dev/null))"
        return
    fi
    git_dir=$slot/.git
    [[ -d $git_dir ]] || { echo "dirty: not a git clone"; return; }
    for marker in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD rebase-merge rebase-apply BISECT_LOG; do
        [[ -e $git_dir/$marker ]] && { echo "dirty: a ${marker%%_*} is under way"; return; }
    done
    status=$(cd "$slot" && git status --porcelain --untracked-files=all 2>&1) || { echo "dirty: git status failed: $status"; return; }
    if [[ -n $status ]]; then
        echo "dirty: $(printf '%s\n' "$status" | head -3 | tr '\n' ';' | sed 's/;$//')$( (($(printf '%s\n' "$status" | wc -l) > 3)) && echo ' …')"
        return
    fi
    ignored=$(cd "$slot" && git ls-files --others --ignored --exclude-standard -- "${build_inputs[@]}" | grep -v '/\.build/' | head -3)
    if [[ -n $ignored ]]; then
        echo "dirty: ignored files SwiftPM would compile: $(printf '%s\n' "$ignored" | tr '\n' ' ')"
        return
    fi
    echo free
}

# How many build inputs differ between two commits of a repository.
differing() {
    (cd "$1" && git diff --name-only "$2" "$3" -- "${build_inputs[@]}" 2> /dev/null | wc -l | tr -d ' ')
}

# Under the pool's lock (lockf): the free, clean slot whose last build is closest to the commit $2, or a new one while
# the pool has room, claimed for the clone at $1. Prints the slot's path, or nothing when every slot is busy.
claim() {
    local clone=$1 target=$2 k slot state diff missing="" skipped="" best="" best_diff=""
    for ((k = 1; k <= pool; k++)); do
        slot=$slots/slot-$k
        if [[ ! -d $slot ]]; then
            [[ -z $missing ]] && missing=$slot
            continue
        fi
        state=$(slot_state "$slot")
        if [[ $state != free ]]; then
            skipped+="slot-$k ($state); "
            continue
        fi
        (cd "$slot" && git fetch --quiet --no-tags "$clone" "+HEAD:refs/v2-clone/target") 2> /dev/null \
            || { skipped+="slot-$k (can't fetch from the clone); "; continue; }
        diff=$(differing "$slot" HEAD refs/v2-clone/target)
        if [[ -z $best ]] || ((diff < best_diff)); then best=$slot best_diff=$diff; fi
    done
    [[ -n $skipped ]] && echo "v2-clone: not taken: ${skipped%; }" >&2
    if [[ -z $best && -n $missing ]]; then
        git clone --quiet "$join" "$missing" >&2 || return 1
        best=$missing
    fi
    [[ -n $best ]] || return 0
    printf '%s\n' "$clone" > "$best.owner" && printf '%s\n' "$best" > "$clone/.git/v2-slot" || return 1
    echo "$best"
}

# Under the pool's lock: marks the free slot $1 as the refresh's (pid $2); prints "taken" or why not.
take() {
    local state
    state=$(slot_state "$1")
    [[ $state == free ]] || { echo "$state"; return 0; }
    echo "$2" > "$1.refresh" && echo taken
}

# Under the slot's own lock: the clone $1's working tree as a commit (its branch, index and files untouched), made the
# slot $2's checkout, then COMMAND run there with the slot's path in its output read as the clone's.
sync_and_run() {
    local clone=$1 slot=$2 index tree snap previous changed status
    shift 2
    [[ $(cat "$slot.owner" 2> /dev/null) == "$clone" ]] || { echo "v2-clone: $slot is no longer $clone's" >&2; return 1; }
    index=$clone/.git/v2-clone-index
    # A private index, seeded from the clone's own so unchanged files aren't read again; `add -A` takes edits,
    # deletions and new files, as .gitignore says.
    cp "$clone/.git/index" "$index" 2> /dev/null || rm -f "$index"
    tree=$(cd "$clone" && GIT_INDEX_FILE=$index git add -A && GIT_INDEX_FILE=$index git write-tree) \
        || { echo "v2-clone: couldn't read $clone's working tree" >&2; return 1; }
    snap=$(cd "$clone" && own_git commit-tree "$tree" -p HEAD -m "v2-clone: $(basename "$clone")'s working tree") && (cd "$clone" && own_git update-ref refs/v2-clone/sync "$snap") \
        || { echo "v2-clone: couldn't record $clone's working tree" >&2; return 1; }
    previous=$(cd "$slot" && git rev-parse -q --verify HEAD)
    (cd "$slot" && git fetch --quiet --no-tags "$clone" +refs/v2-clone/sync:refs/v2-clone/sync \
        && own_git checkout --quiet --force --detach refs/v2-clone/sync \
        && git clean -ffdq && git clean -ffdxq -- Sources Tests Keeper) \
        || { echo "v2-clone: couldn't copy $clone's tree into $slot" >&2; return 1; }
    changed=$(differing "$slot" "$previous" "$snap")
    echo "v2-clone: $(basename "$slot") holds $(basename "$clone")'s tree (${snap:0:8}): $changed build inputs changed since its last run"
    ignored=$(cd "$clone" && git ls-files --others --ignored --exclude-standard -- "${build_inputs[@]}" | grep -v '^\.build/\|/\.build/' | head -3)
    [[ -n $ignored ]] && echo "v2-clone: not copied, ignored by .gitignore though SwiftPM would compile them: $(printf '%s\n' "$ignored" | tr '\n' ' ')"
    # The slot's path, where no other name goes on from it (slot-1, not slot-12 or slot-1.lock), read as the clone's.
    (cd "$slot" && "$@") 2>&1 | FROM="$slot" TO="$clone" perl -pe 'BEGIN { $| = 1 } s/\Q$ENV{FROM}\E(?![\w.-])/$ENV{TO}/g'
    status=${PIPESTATUS[0]}
    return "$status"
}

case $internal in
claim) claim "$@"; exit ;;
take) take "$@"; exit ;;
sync) sync_and_run "$@"; exit ;;
esac

join_branch() {
    (cd "$join" && git symbolic-ref --short -q HEAD)
}

# The join exists, is a git repository and is clean: no merge or rebase under way, no uncommitted change to a file it
# tracks (someone is working in it; what they're making isn't what a clone gets).
check_join() {
    local git_dir marker status
    [[ -d $join ]] && git_dir=$(cd "$join" && git rev-parse --absolute-git-dir 2> /dev/null) \
        || refuse "the warm source is missing: no join clone at $join (V2_CLONE_JOIN names another)"
    for marker in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD rebase-merge rebase-apply; do
        [[ -e $git_dir/$marker ]] && refuse "the join clone $join is dirty: a ${marker%%_*} is under way; try again when it's done"
    done
    status=$(cd "$join" && git status --porcelain --untracked-files=no) || refuse "can't read the join clone's status ($join)"
    [[ -z $status ]] || refuse "the join clone $join is dirty (uncommitted: $(printf '%s\n' "$status" | head -3 | tr '\n' ' ')); try again when it's committed"
}

# The task worktree this runs in, as a real path, or a refusal.
task_worktree() {
    local top
    top=$(git rev-parse --show-toplevel 2> /dev/null) || refuse "not inside a git repository"
    top=$(real "$top")
    [[ $(dirname "$top") == "$main/.vibeswitcher/worktrees" ]] \
        || refuse "run it inside a task worktree (<main checkout>/.vibeswitcher/worktrees/<slug>), not in $top"
    echo "$top"
}

case $mode in
status)
    say "pool $slots (size $pool), join $join"
    for slot in "$slots"/slot-*; do
        [[ -d $slot ]] || continue
        head=$(cd "$slot" && git log -1 --format='%h %s' 2> /dev/null | cut -c1-70)
        warmth=""
        [[ -f $slot.warm ]] && warmth=", refreshed $(cat "$slot.warm")"
        size=$(du -sh "$slot/.build" 2> /dev/null | cut -f1)
        echo "$(basename "$slot"): $(slot_state "$slot"); at $head; .build ${size:-none}$warmth"
    done
    exit 0
    ;;
release)
    top=$(task_worktree) || exit 1
    clone=$top/.vibeswitcher/$name
    [[ -d $clone/.git ]] || refuse "$clone isn't a clone"
    slot=$(claimed_slot "$clone")
    rm -f "$clone/.git/v2-slot"
    [[ -n $slot ]] || { say "$name had no slot"; exit 0; }
    rm -f "$slot.owner"
    say "gave back $(basename "$slot") ($slot); $name stays"
    exit 0
    ;;
refresh)
    check_join
    on=$(join_branch) || refuse "the join clone $join is on a detached HEAD: no branch to refresh to"
    [[ -d $slots ]] || { say "no slots yet in $slots: nothing to refresh"; exit 0; }
    tip=$(cd "$join" && git rev-parse "refs/heads/$on")
    done_count=0
    for slot in "$slots"/slot-*; do
        ((done_count < refresh_count)) || break
        [[ -d $slot ]] || continue
        if [[ -f $slot.warm && $(cut -d' ' -f1 "$slot.warm") == "$tip" && $(cd "$slot" && git rev-parse HEAD) == "$tip" ]]; then
            say "$(basename "$slot") is already warm at the join's $on (${tip:0:8})"
            continue
        fi
        taken=$(lockf -k -t 600 "$slots/.lock" bash "$self" __take "$slot" "$$")
        if [[ $taken != taken ]]; then
            say "$(basename "$slot") not refreshed: $taken"
            continue
        fi
        say "$(basename "$slot"): checking out the join's $on (${tip:0:8}) and building it: $warm"
        started=$(date +%s)
        if (cd "$slot" && git fetch --quiet --no-tags "$join" "+refs/heads/$on:refs/v2-clone/join" && own_git checkout --quiet --detach refs/v2-clone/join) \
            && (cd "$slot" && bash -c "$warm"); then
            echo "$tip $(date '+%Y-%m-%d %H:%M')" > "$slot.warm"
            say "$(basename "$slot") warm at ${tip:0:8} in $(($(date +%s) - started)) s"
        else
            say "$(basename "$slot"): the refresh's build failed (see above); the slot is free but not warm"
        fi
        rm -f "$slot.refresh"
        done_count=$((done_count + 1))
    done
    exit 0
    ;;
run)
    top=$(task_worktree) || exit 1
    clone=$top/.vibeswitcher/$name
    [[ -d $clone/.git && ! -L $clone ]] || refuse "$clone isn't a clone made by scripts/v2-clone.sh $name"
    slot=$(claimed_slot "$clone")
    if [[ -z $slot && -d $slots ]]; then
        # It had none (every slot was busy), or lost it: one may be free now.
        head=$(cd "$clone" && git rev-parse HEAD)
        slot=$(lockf -k -t 600 "$slots/.lock" bash "$self" --pool "$pool" __claim "$clone" "$head") || slot=""
        [[ -n $slot ]] && say "$name now has $(basename "$slot")"
    fi
    if [[ -z $slot ]]; then
        say "no free slot: running in $name itself, cold (a full build there the first time)"
        cd "$clone" && exec "${command[@]}"
    fi
    exec lockf -k "$slot.lock" bash "$self" __sync "$clone" "$slot" "${command[@]}"
    ;;
esac

# A clone: place, warm source, branch.
top=$(task_worktree) || exit 1
check_join
if [[ -z $branch ]]; then
    branch=$(join_branch) || refuse "the join clone $join is on a detached HEAD: name the BRANCH"
fi
git check-ref-format --branch "$branch" > /dev/null 2>&1 || bad_usage "'$branch' isn't a branch name"
target=$(cd "$join" && git rev-parse --verify -q "refs/heads/$branch^{commit}") \
    || refuse "the join clone $join has no branch $branch"
clone=$top/.vibeswitcher/$name
[[ -e $clone || -L $clone ]] && refuse "$clone is already there"
mkdir -p "$top/.vibeswitcher" "$slots" || refuse "can't make $top/.vibeswitcher or $slots"
slots=$(real "$slots")

git clone --quiet --branch "$branch" "$join" "$clone" || refuse "the clone failed"
say ".vibeswitcher/$name: a clone of $join on $branch at ${target:0:8}; edit and commit there"
slot=$(lockf -k -t 600 "$slots/.lock" bash "$self" --pool "$pool" __claim "$clone" "$target") || slot=""
if [[ -z $slot ]]; then
    say "no slot: every slot of the pool ($pool, $slots) is busy; --run builds in $name itself, cold (it takes a slot when one frees up)"
    exit 0
fi
previous=$(cd "$slot" && git rev-parse -q --verify HEAD 2> /dev/null)
size=$(du -sh "$slot/.build" 2> /dev/null | cut -f1)
if [[ ! -d $slot/.build ]]; then
    say "$(basename "$slot") ($slot): cold, never built: the first --run compiles everything, then it stays warm"
else
    warmth=""
    [[ -f $slot.warm ]] && warmth="; refreshed at $(cut -c1-8 "$slot.warm")"
    say "$(basename "$slot") ($slot): warm, it last built ${previous:0:8}; $(differing "$slot" "$previous" "$target") build inputs differ from it (Sources/, Tests/, Keeper/, Package.*): the first --run compiles those and what depends on them; .build ${size:-?}$warmth"
fi
say "build and test with: bash scripts/v2-clone.sh --run $name -- bash scripts/test.sh --filter …"
exit 0
