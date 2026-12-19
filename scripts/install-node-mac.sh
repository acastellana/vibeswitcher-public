#!/bin/bash -p
# The Mac's install of the node's next build (scripts/install-node.sh's guarantees with the Mac's tools; that script is
# Linux's and stays so): COMMIT, fetched by its hash from GitHub into a fresh repository, built with the developer
# folder's Swift, its products checked (Mach-O executables, arm64 or x86_64 slices, nothing loaded from outside the
# system's own folders), each staged copy signed with the Hardened Runtime (lib/mac-sign.sh) before its first hash,
# laid out under the builds folder with its record, `current` naming it; then the LaunchAgent (`vibeswitcher
# agent-plist`) written beside the builds for the user to load: the launchctl lines are printed, never run. `start` on
# the Mac is still refused (`NodeSystem.macUnbuilt`): this is for a real-Mac trial (docs/process/v2-mac-tasks.md).
#
# scripts/install-node-mac.sh COMMIT [--prefix DIR] [--repo DIR] [--developer-dir DIR]
#   COMMIT              40 lowercase hex digits: a commit the repository's owner pushed to v2 as the push's tip (a
#                       plain push, not a force-push, by GitHub's push log of v2), with no failed full CI run (`v2
#                       linux`, `v2 macos`; one not run yet doesn't hold it back): install-node.sh's `voucher_rule`, the
#                       same program. What it doesn't guard: a process holding a token of the owner's account pushes as
#                       the owner, so it can vouch for its own commit; option B (a signature by a key at the user's
#                       keyboard) closes that
#   --prefix DIR        the builds folder (default: <your home from the user database>/.vibeswitcher/v2/builds)
#   --repo DIR          your checkout, only for the courtesy check that it is clean (default: the current folder's)
#   --developer-dir DIR the developer folder whose Swift builds (default: `xcode-select -p`); root's all the way up,
#                       its toolchain and SDK writable by no one else
#   --no-checkout       no courtesy check of a checkout (`vibeswitcher update` runs it so, from no checkout: the build is
#                       fetched by its hash either way)
#   --check-only        every refusal that doesn't need the built products, and nothing else (install-node.sh's): each
#                       check said as it passes; it ends before the build, the administrator step and any Touch ID, and
#                       builds, writes and installs nothing (GitHub's answer still needs gh's token, one keychain read)
# Test-only (the dry run, scripts/ci/macos-install-dry-run.sh), each refused unless --prefix names a scratch folder (not
# the default one, and not inside <home>/.vibeswitcher); with any of them no LaunchAgent is written:
#   --test-origin URL          fetch from URL (file:// allowed) instead of GitHub
#   --test-github DIR          GitHub isn't asked: DIR/activity.json stands for its push log of v2 (one page's list
#                              of entries, or several pages' lists one after another) and DIR/runs.json for its runs of
#                              COMMIT (`actions/runs?head_sha=`: total_count and workflow_runs), judged as GitHub's are;
#                              GitHub's compare isn't asked (git's own check that COMMIT is on v2 still runs)
#   --test-unchecked-toolchain build with --developer-dir without checking who owns it (a hosted runner's Xcode)
#   --test-products DIR        copy DIR's products instead of building; DIR/swift-version stands for `swift --version`
#   --test-builder PROG        with --test-products: PROG runs where the build would (its output and exit status the
#                              build's), the products still DIR's
#
# Exit codes as install-node.sh's: 0 installed (with --check-only: every check passed); 64 usage; 65 your checkout isn't
# clean; 66 provenance; 67 COMMIT isn't on v2, the owner didn't push it as v2's tip, or a full CI run on it failed; 68 the toolchain; 69 the products' check (or their
# signing); 70 a prerequisite or the room the build needs; 1 anything else.
#
# What it trusts: as install-node.sh (its header says why): nothing in --repo or your git configuration, every git under
# `env -i`; GitHub's answers through /usr/bin/curl (root's, sealed by the system) with the token gh keeps in your login
# keychain, never through a gh binary (on the Mac it is Homebrew's, the user's to replace); this script and its
# libraries checked against the expected commit's blobs and sourced from the blob (COMMIT on the first install; then the
# commit current/build-info names, and it runs only as <prefix>/current/Resources/install-node-mac.sh). It runs under
# /bin/bash 3.2: run it as
#   /usr/bin/env -i HOME=<home> PATH=/usr/bin:/bin /bin/bash -p <its absolute path> COMMIT …
#
# Only a real Mac confirms (docs/process/v2-mac-tasks.md): the keychain read of gh's token, GitHub's answers, an App
# Store Xcode passing the toolchain check, launchd taking the written agent, and the installed host starting from it.
#
# The whole script is one function, read whole before it runs.
install_node_mac_main() {
    local name
    for name in $(builtin compgen -A function); do
        case $name in
            install_node_mac_main|install_node_mac_drop_partial|install_node_mac_unlock|install_node_mac_with_auth|install_node_mac_auth_drop) ;;
            *) builtin unset -f -- "$name" ;;
        esac
    done
    builtin unset -v BASH_ENV ENV CDPATH GLOBIGNORE
    IFS=$' \t\n'
    PATH=/usr/bin:/bin
    export PATH
    umask 022
    set -u -o pipefail

    local -r repository=acastellana/vibeswitcher
    local -r owner=${repository%%/*}
    # The voucher: install-node.sh's, byte for byte (VoucherRuleTests), where its comment says what it judges and what it
    # doesn't guard.
    local -r voucher_rule='
        .[0] as $log | .[1] as $runs | ["v2 linux", "v2 macos"] as $workflows
        | ($c[0:12]) as $short
        | if ($log | type) != "array" or ($log | all(type == "object") | not) then
            "unreadable\tGitHub'"'"'s push log of v2 is not a list of entries: nothing is installed without it"
          elif ($runs | type) != "object" or ($runs.workflow_runs | type) != "array" or ($runs.total_count | type) != "number"
              or ($runs.workflow_runs | all(type == "object") | not) then
            "unreadable\tGitHub'"'"'s CI runs of \($c) are not a list of runs: nothing is installed without them"
          elif $runs.total_count > ($runs.workflow_runs | length) then
            "unreadable\tGitHub has \($runs.total_count) CI runs of \($c), more than one page holds: they can'"'"'t all be read, so nothing is installed"
          else
            [$log[] | select(.ref == "refs/heads/v2" and .after == $c)] as $mine
            | [$mine[] | select(.activity_type == "push" and (.actor | type) == "object" and .actor.login == $owner)] as $vouched
            | [$workflows[] as $w
                | [$runs.workflow_runs[] | select(.name == $w and .head_sha == $c and (.event == "push" or .event == "workflow_dispatch"))] as $rs
                | {name: $w, run: ($rs | max_by(.id)),
                   decisive: ([$rs[] | select(((.run_attempt // 1) > 1 and (.status != "completed" or .conclusion != "success"))
                       or (.status == "completed" and ((.conclusion // "none") | IN("cancelled", "skipped", "neutral") | not)))] | max_by(.id))}
              ] as $latest
            | [$latest[] | select(.decisive != null and (.decisive.status != "completed" or .decisive.conclusion != "success"))] as $red
            | if ($vouched | length) == 0 then
                ([$mine[] | select(.activity_type == "force_push")] | first) as $forced
                | ([$mine[] | select(.activity_type == "push")] | first) as $other
                | if $forced != null then
                    "refused\t\($c) was force-pushed to v2 (\($forced.timestamp // "at an unknown time"), by \($forced.actor.login? // "an unnamed actor")), and a force-push vouches for nothing. Install a tip the owner pushed without --force: `vibeswitcher update` names the newest"
                  elif $other != null then
                    "refused\t\($c) was pushed to v2 by \($other.actor.login? // "an unnamed actor"), not by the repository'"'"'s owner (\($owner)): only the owner'"'"'s push vouches for a build. Install a tip the owner pushed: `vibeswitcher update` names the newest"
                  else
                    "refused\t\($c) was never the tip of a push to v2 by the repository'"'"'s owner (\($owner)): a node installs only a commit the owner pushed as v2'"'"'s tip, never one inside a push. Install that push'"'"'s tip: `vibeswitcher update` names the newest"
                  end
              elif ($red | length) > 0 then
                "refused\tCI: \($red | map(if (.decisive.run_attempt // 1) > 1 then "\(.name)'"'"'s run \(.decisive.id) on \($short) is re-run attempt \(.decisive.run_attempt), \(if .decisive.status == "completed" then "ended \(.decisive.conclusion // "with no conclusion")" else .decisive.status end), and an earlier attempt may have failed" else "\(.name)'"'"'s latest finished full run on \($short) (run \(.decisive.id)) ended \(.decisive.conclusion // "with no conclusion")" end) | join("; ")), and a failed full run refuses the build until a later run of that workflow passes (a cancelled or unfinished one doesn'"'"'t clear it). Fix it and push a new tip to v2, or, if the failure isn'"'"'t the build'"'"'s, start that workflow on \($short) again by hand and install once it has passed"
              else
                "ok\t\($vouched | map(.timestamp // "") | min)\t\($latest | map(.name + " " + (if .run == null then "not run yet"
                    elif .run.status == "completed" then "\(.run.conclusion) (run \(.run.id))" else "\(.run.status) (run \(.run.id))" end)) | join(", "))"
              end
          end'
    local -r products="vibeswitcher-host vibeswitcher-server vibeswitcher-cli vibeswitcher-hook vibeswitcher-mcp"
    # The trust file's root helper (the two-node design, "The root helper"): built, signed and checked with the five, but
    # never a file of the build's folder: the administrator step publishes it root-owned beside the node's record.
    local -r helper_product=vibeswitcher-trust
    local -r agent_file=dev.vibeswitcher.node.plist

    local early="" early_ours=0
    fail() {
        printf 'install-node-mac: %s\n' "${2//$'\n'/ }" >&2
        install_node_mac_auth_drop
        if (( early_ours )) && [[ -n $early ]]; then /bin/rm -rf -- "$early"; fi
        # Before on_exit holds it: the lock this run took.
        if (( early_ours )) && [[ ${install_lock_ours:-0} == 1 ]]; then /bin/rm -f -- "$install_lock"; fi
        exit "$1"
    }
    trap 'fail 130 "interrupted"' INT TERM HUP

    # --- 1. Arguments ------------------------------------------------------------------------------------------------
    local commit="" prefix="" prefix_given=0 repo="" developer_dir="" test_origin="" test_github="" test_unchecked=0
    local test_products="" check_only=0 test_builder="" no_checkout=0
    while (( $# )); do
        case $1 in
            --check-only) check_only=1; shift ;;
            --no-checkout) no_checkout=1; shift ;;
            --prefix|--repo|--developer-dir|--test-origin|--test-github|--test-products|--test-builder)
                (( $# >= 2 )) && [[ -n $2 ]] || fail 64 "$1 needs a value"
                case $1 in
                    --prefix) prefix=$2; prefix_given=1 ;;
                    --repo) repo=$2 ;;
                    --developer-dir) developer_dir=$2 ;;
                    --test-origin) test_origin=$2 ;;
                    --test-github) test_github=$2 ;;
                    --test-products) test_products=$2 ;;
                    --test-builder) test_builder=$2 ;;
                esac
                shift 2 ;;
            --test-unchecked-toolchain) test_unchecked=1; shift ;;
            -h|--help) /usr/bin/sed -n '2,46p' "${BASH_SOURCE[0]}" | /usr/bin/sed 's/^# \{0,1\}//'; exit 0 ;;
            -*) fail 64 "unknown option $1" ;;
            *) [[ -z $commit ]] || fail 64 "one COMMIT only (also given: $1)"; commit=$1; shift ;;
        esac
    done
    [[ $commit =~ ^[0-9a-f]{40}$ ]] || fail 64 "usage: install-node-mac.sh COMMIT [--prefix DIR] [--repo DIR] [--developer-dir DIR], COMMIT 40 lowercase hex digits"
    [[ $(/usr/bin/uname -s) == Darwin ]] || fail 64 "this is the Mac's install: on Linux, scripts/install-node.sh"

    # The home from the user database (`id -P`: name:password:uid:gid:class:change:expire:gecos:home:shell), never HOME.
    local entry home
    entry=$(/usr/bin/id -P) || fail 1 "the user database has no entry for this user"
    IFS=: read -r _ _ _ _ _ _ _ _ home _ <<< "$entry"
    [[ $home == /* ]] || fail 1 "the user database gives no home folder"
    local -r default_prefix=$home/.vibeswitcher/v2/builds
    [[ -n $prefix ]] || prefix=$default_prefix
    [[ $prefix == /* ]] || prefix=$PWD/$prefix
    prefix=${prefix%/}

    # resolve PATH: PATH with its links resolved, the part that isn't there yet as written (realpath -m's answer).
    resolve() {
        local path=$1 rest="" up
        while [[ ! -e $path ]]; do
            [[ $path == / || -z $path ]] && { printf '%s' "$1"; return 0; }
            rest=/${path##*/}$rest
            path=${path%/*}
            [[ -n $path ]] || path=/
        done
        up=$(/bin/realpath -- "$path") || return 1
        [[ $up == / ]] && up=""
        printf '%s%s' "$up" "$rest"
    }
    local testing=0
    [[ -z $test_builder || -n $test_products ]] || fail 64 "--test-builder needs --test-products"
    if [[ -n $test_origin || -n $test_github || -n $test_products ]] || (( test_unchecked )); then
        testing=1
        (( prefix_given )) || fail 64 "the test flags need --prefix, a scratch folder"
        local real default_real vibeswitcher_real
        real=$(resolve "$prefix") || fail 64 "can't resolve --prefix $prefix"
        default_real=$(resolve "$default_prefix") || fail 64 "can't resolve $default_prefix"
        vibeswitcher_real=$(resolve "$home/.vibeswitcher") || fail 64 "can't resolve $home/.vibeswitcher"
        [[ $real != "$default_real" ]] || fail 64 "--prefix $prefix is the account's builds folder: the test flags need a scratch one"
        if [[ -e $prefix && -e $default_prefix ]] \
            && [[ $(/usr/bin/stat -L -f '%d:%i' -- "$prefix") == "$(/usr/bin/stat -L -f '%d:%i' -- "$default_prefix")" ]]; then
            fail 64 "--prefix $prefix is the account's builds folder: the test flags need a scratch one"
        fi
        case $real/ in
            "$vibeswitcher_real"/*) fail 64 "--prefix $prefix is inside $home/.vibeswitcher: the test flags need a scratch folder" ;;
        esac
        case $prefix/ in
            "$home/.vibeswitcher"/*) fail 64 "--prefix $prefix is inside $home/.vibeswitcher: the test flags need a scratch folder" ;;
        esac
    fi
    [[ -x /usr/bin/jq ]] || fail 1 "/usr/bin/jq isn't there (macOS 15 or later has it)"

    # --check-only: each check said as it passes, under one line that says nothing is built or changed.
    passed() { (( ! check_only )) || printf '  ok   %s\n' "$1"; }
    (( ! check_only )) || printf 'checking %s against this Mac (nothing is built, written or installed)\n' "$commit"
    # --- 1b. What the install needs beside the toolchain, and the room it needs (install-node.sh's 1b) ---------------
    local -r prerequisites="/usr/bin/git /usr/bin/jq /usr/bin/lipo /usr/bin/otool /usr/bin/codesign /usr/bin/shlock"
    local -r build_need_kb=3145728
    local -r products_need_kb=1048576
    local need missing=""
    for need in $prerequisites; do
        [[ -e $need ]] || missing="$missing${missing:+, }$need"
    done
    [[ -z $missing ]] || fail 70 "missing: $missing (xcode-select --install)"
    passed "the tools it runs are here ($prerequisites)"
    # free_kb PATH: the free space (KiB) of the file system PATH is on, or would be on (its nearest folder that is there).
    free_kb() {
        local path=$1 line
        while [[ ! -e $path ]]; do
            path=${path%/*}
            path=${path:-/}
        done
        line=$(/bin/df -Pk -- "$path" 2> /dev/null | /usr/bin/tail -n 1) || return 1
        read -r _ _ _ line _ <<< "$line"
        [[ $line =~ ^[0-9]+$ ]] || return 1
        printf '%s' "$line"
    }
    local free room
    free=$(free_kb "$prefix") || fail 70 "can't tell how much room $prefix has (df)"
    (( free >= products_need_kb )) \
        || fail 70 "$prefix has $(( free / 1024 )) MB free, and an install needs $(( products_need_kb / 1024 )) MB there for its programs"
    room="$(( free / 1048576 )) GB free for the programs in $prefix"
    if [[ -z $test_products ]]; then
        free=$(free_kb /tmp) || fail 70 "can't tell how much room /tmp has (df)"
        (( free >= build_need_kb )) \
            || fail 70 "/tmp has $(( free / 1024 )) MB free, and the build needs about $(( build_need_kb / 1048576 )) GB there (its scratch folder)"
        room="$room, $(( free / 1048576 )) GB in /tmp for the build"
    fi
    passed "$room"

    local -r git_home=/nonexistent
    local git_test=()
    [[ -z $test_origin ]] || git_test=(-c protocol.file.allow=always)
    git_run() {
        /usr/bin/env -i HOME="$git_home" PATH=/usr/bin:/bin GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
            GIT_NO_REPLACE_OBJECTS=1 GIT_TERMINAL_PROMPT=0 /usr/bin/git -c core.hooksPath=/dev/null \
            -c core.fsmonitor=false -c protocol.allow=never -c protocol.https.allow=always \
            ${git_test[@]+"${git_test[@]}"} "$@"
    }
    jq_run() { /usr/bin/env -i PATH=/usr/bin:/bin /usr/bin/jq "$@"; }
    sha_of() {
        local line
        line=$(/usr/bin/shasum -a 256 -- "$1") || return 1
        printf '%s' "${line%% *}"
    }

    # --- 2. The courtesy check: the checkout is clean (install-node.sh's step 2, the same git folder of its own) -------
    early=$(/usr/bin/mktemp -d /tmp/install-node-mac-early.XXXXXX) || fail 1 "can't make a scratch folder under /tmp"
    early_ours=1
    # --no-checkout (the node's own `vibeswitcher update`): no checkout of the user's is involved (the build is fetched by
    # its hash into a fresh repository below), so there is nothing to be courteous about.
    if (( no_checkout )); then
        passed "no checkout is checked: the node's own update (--no-checkout)"
    else
        local nocheckout top gitdir common head ref line
        if [[ -n $repo ]]; then
            nocheckout="--repo $repo isn't a git checkout with a commit"
        else
            nocheckout="$PWD isn't in a git checkout: give --repo"
        fi
        top=$(/bin/realpath -- "${repo:-$PWD}" 2> /dev/null) || fail 64 "$nocheckout"
        while [[ ! -e $top/.git ]]; do
            [[ $top != / ]] || fail 64 "$nocheckout"
            top=${top%/*}
            top=${top:-/}
        done
        gitdir=$top/.git
        if [[ -f $top/.git ]]; then
            IFS= read -r line < "$top/.git" || fail 64 "$nocheckout"
            [[ $line == "gitdir: "?* ]] || fail 64 "$nocheckout"
            gitdir=${line#gitdir: }
            [[ $gitdir == /* ]] || gitdir=$top/$gitdir
        fi
        [[ -d $gitdir && -f $gitdir/HEAD ]] || fail 64 "$nocheckout"
        common=$gitdir
        if [[ -f $gitdir/commondir ]]; then
            IFS= read -r line < "$gitdir/commondir" || fail 64 "$nocheckout"
            if [[ $line == /* ]]; then common=$line; else common=$gitdir/$line; fi
        fi
        IFS= read -r head < "$gitdir/HEAD" || head=""
        if [[ $head == "ref: refs/"* ]]; then
            ref=${head#ref: }
            head=""
            if [[ $ref == *..* ]]; then
                :
            elif [[ -f $common/$ref ]]; then
                IFS= read -r head < "$common/$ref" || head=""
            elif [[ -f $common/packed-refs ]]; then
                head=$(/usr/bin/awk -v r="$ref" '$2 == r { print $1; exit }' "$common/packed-refs")
            fi
        fi
        [[ $head =~ ^[0-9a-f]{40}$ ]] || fail 64 "$nocheckout (its HEAD names no commit the script can read)"
        local -r check=$early/check
        /bin/mkdir -m 700 -- "$check" "$check/refs" "$check/info" || fail 1 "can't make $check"
        printf '%s\n' "$head" > "$check/HEAD" \
            && printf '[core]\n\trepositoryformatversion = 0\n\tbare = false\n' > "$check/config" \
            || fail 1 "can't write $check"
        local key value
        for key in core.filemode core.symlinks core.ignorecase core.autocrlf core.eol core.checkstat core.trustctime core.precomposeunicode; do
            value=$(git_run -C / config --file "$common/config" --get "$key" 2> /dev/null) || continue
            git_run -C / config --file "$check/config" "$key" "$value" || fail 65 "can't tell whether $top is clean (its $key)"
        done
        if [[ -f $gitdir/index ]]; then
            # With its own time (`-p`): git takes an entry whose stat matches for unchanged only when the index is newer than
            # the entry, else it compares the bytes ("racily clean"). A copy made now was always newer, so a same-size change
            # in the entry's second passed (2026-11-22, InstallTests' aRacilyCleanChangeIsStillFound).
            /bin/cp -p -- "$gitdir/index" "$check/index" || fail 65 "can't tell whether $top is clean (can't copy its index)"
        fi
        for line in "$gitdir"/sharedindex.*; do
            [[ ! -f $line ]] || /bin/cp -- "$line" "$check/" || fail 65 "can't tell whether $top is clean (can't copy $line)"
        done
        if [[ -f $common/info/exclude ]]; then
            /bin/cp -- "$common/info/exclude" "$check/info/exclude" || fail 65 "can't tell whether $top is clean (can't copy its info/exclude)"
        fi
        local user_home=${HOME:-$home} excludes="" config
        [[ $user_home == /* ]] || user_home=$home
        for config in "$user_home/.config/git/config" "$user_home/.gitconfig"; do
            [[ -f $config ]] || continue
            value=$(git_run -C / config --file "$config" --get core.excludesFile 2> /dev/null) && excludes=$value
        done
        case $excludes in
            "") excludes=$user_home/.config/git/ignore ;;
            "~/"*) excludes=$user_home/${excludes#"~/"} ;;
            /*) ;;
            *) excludes="" ;;
        esac
        local check_excludes=()
        if [[ -n $excludes && -f $excludes ]]; then
            /bin/cp -- "$excludes" "$check/excludes" || fail 65 "can't tell whether $top is clean (can't copy $excludes)"
            check_excludes=(-c "core.excludesFile=$check/excludes")
        fi
        check_git() {
            /usr/bin/env -i HOME="$git_home" PATH=/usr/bin:/bin GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
                GIT_NO_REPLACE_OBJECTS=1 GIT_TERMINAL_PROMPT=0 GIT_DIR="$check" GIT_WORK_TREE="$top" \
                GIT_OBJECT_DIRECTORY="$common/objects" /usr/bin/git -c core.hooksPath=/dev/null -c core.fsmonitor=false \
                -c protocol.allow=never ${check_excludes[@]+"${check_excludes[@]}"} -C "$top" "$@"
        }
        check_git rev-parse --verify -q "$head^{commit}" > /dev/null || fail 64 "$nocheckout"
        local changed untracked dirty
        changed=$(check_git diff --name-only --no-ext-diff --no-textconv --ignore-submodules=all HEAD --) \
            || fail 65 "can't tell whether $top is clean (git diff failed)"
        untracked=$(check_git ls-files --others --exclude-standard) \
            || fail 65 "can't tell whether $top is clean (git ls-files failed)"
        /bin/rm -rf -- "$check"
        dirty=$(printf '%s\n%s\n' "$changed" "$untracked" | /usr/bin/sed '/^$/d' | /usr/bin/head -n 5 | /usr/bin/paste -sd ' ' -)
        [[ -z $dirty ]] || fail 65 "$top isn't clean: $dirty (commit or remove, then install)"
    fi

    # --- 3. The toolchain: the developer folder root's all the way up, its toolchain and SDK no one else's to write ----
    root_only() {
        local path=$1 info owner mode
        while :; do
            info=$(/usr/bin/stat -L -f '%u %Lp' -- "$path" 2> /dev/null) || { printf '%s (missing)' "$path"; return 1; }
            owner=${info% *}
            mode=${info#* }
            if [[ $owner != 0 ]] || (( 8#$mode & 8#022 )); then printf '%s (owner uid %s, mode %s)' "$path" "$owner" "$mode"; return 1; fi
            [[ $path == / ]] && return 0
            path=${path%/*}
            [[ -n $path ]] || path=/
        done
    }
    local swift="" toolchain="" sdk=""
    if [[ -z $test_products ]]; then
        [[ -n $developer_dir ]] || developer_dir=$(/usr/bin/xcode-select -p 2> /dev/null) || fail 68 "xcode-select names no developer folder"
        [[ $developer_dir == /* ]] || fail 68 "the developer folder $developer_dir isn't an absolute path"
        developer_dir=${developer_dir%/}
        local resolved writable found
        resolved=$(/bin/realpath -- "$developer_dir" 2> /dev/null) || fail 68 "the developer folder $developer_dir isn't there"
        [[ $resolved == "$developer_dir" ]] || fail 68 "the developer folder $developer_dir goes through a link (to $resolved)"
        toolchain=$developer_dir/Toolchains/XcodeDefault.xctoolchain
        [[ -d $toolchain ]] || toolchain=$developer_dir
        sdk=$developer_dir/Platforms/MacOSX.platform/Developer/SDKs
        [[ -d $sdk ]] || sdk=$developer_dir/SDKs
        swift=$toolchain/usr/bin/swift
        [[ -f $swift && -x $swift ]] || fail 68 "the developer folder $developer_dir has no swift ($swift)"
        if (( ! test_unchecked )); then
            writable=$(root_only "$toolchain") \
                || fail 68 "the user can write the toolchain $toolchain: $writable isn't root's alone"
            for line in "$toolchain" "$sdk"; do
                [[ -d $line ]] || continue
                found=$(/usr/bin/find "$line" \( ! -user root -o \( ! -type l -perm +022 \) \) -print 2>&1 | /usr/bin/head -n 1)
                [[ -z $found ]] || fail 68 "the user can write the developer folder $developer_dir: $found"
            done
        fi
    else
        [[ -f $test_products/swift-version ]] || fail 64 "--test-products $test_products has no swift-version"
        for name in $products $helper_product; do
            [[ -f $test_products/$name && ! -L $test_products/$name ]] \
                || fail 69 "$name: $test_products/$name isn't a regular file"
        done
    fi
    if [[ -n $test_products ]]; then passed "the toolchain isn't checked: --test-products stands for the build"; else passed "the developer folder $developer_dir has a swift"; fi

    # One install at a time on the prefix: shlock's file beside the builds (its pid in it; one whose process has gone is
    # taken over), removed on exit. --check-only writes nothing there: no lock (nothing is installed).
    local -r final=$prefix/$commit
    local -r partial=$final.partial
    if (( ! check_only )); then
    /bin/mkdir -p -- "$prefix" || fail 1 "can't make $prefix"
    install_lock=$prefix/.install.lock
    /usr/bin/shlock -f "$install_lock" -p $$ || fail 1 "another install is running on $prefix: try again once it has ended"
    install_lock_ours=1
    fi
    if [[ -e $final || -L $final ]]; then
        if [[ -e $prefix/current || -L $prefix/current ]] && /usr/bin/grep -q -- "^$commit " "$prefix/installs" 2> /dev/null; then
            fail 1 "$final is there already: $commit is installed"
        fi
        fail 1 "$final is there already, but no install recorded it as current's: remove it, then install"
    fi

    # Once a build is installed, only its copy of this script installs the next.
    local current_commit=""
    if [[ -e $prefix/current || -L $prefix/current ]]; then
        local current_real prefix_real self_real expected_self
        prefix_real=$(/bin/realpath -- "$prefix") || fail 66 "can't resolve $prefix"
        current_real=$(/bin/realpath -- "$prefix/current" 2> /dev/null) || fail 66 "$prefix/current names nothing"
        [[ $current_real =~ ^"$prefix_real"/[0-9a-f]{40}$ ]] || fail 66 "$prefix/current isn't a build folder of $prefix: $current_real"
        current_commit=$(jq_run -r '.commit // empty' "$current_real/build-info" 2> /dev/null) \
            || fail 66 "can't read $prefix/current/build-info"
        [[ $current_commit == "${current_real##*/}" ]] || fail 66 "$prefix/current/build-info names ${current_commit:-no commit}, not its folder's ${current_real##*/}"
        self_real=$(/bin/realpath -- "${BASH_SOURCE[0]}") || fail 66 "can't resolve this script's path"
        expected_self=$(/bin/realpath -- "$prefix/current/Resources/install-node-mac.sh" 2> /dev/null) \
            || fail 66 "$prefix/current/Resources/install-node-mac.sh isn't there: the next install runs the installed build's copy"
        [[ $self_real == "$expected_self" ]] \
            || fail 66 "a build is installed: the next install runs only as $prefix/current/Resources/install-node-mac.sh, not $self_real"
    fi

    # --- 4. A fresh repository, and the fetch ---------------------------------------------------------------------
    local -r fresh=$early/repo
    git_run init -q --template= "$fresh" || fail 1 "git init $fresh failed"
    # The token gh keeps in the login keychain (service gh:github.com; `go-keyring-base64:` and base64, or as is): read
    # only for GitHub, never under --test-github with a file:// origin.
    local token="" auth_count=0
    if [[ -z $test_github || -z $test_origin ]]; then
        token=$(/usr/bin/security find-generic-password -s gh:github.com -w 2> /dev/null) || token=""
        if [[ $token == go-keyring-base64:* ]]; then
            token=$(printf '%s' "${token#go-keyring-base64:}" | /usr/bin/base64 -D 2> /dev/null) || token=""
        fi
        [[ $token =~ ^[A-Za-z0-9_]+$ ]] || fail 1 "the login keychain holds no GitHub token of gh's (gh auth login, keeping it in the keychain)"
        auth_count=1
    fi
    local url
    if [[ -n $test_origin ]]; then url=$test_origin; else url=https://github.com/$repository.git; fi
    # The token reaches git through a private (0600) config file inside $early (0700), never argv or an environment
    # (install_node_mac_with_auth): the fetch's environment names the file, and the file goes however the fetches end.
    fetch_git() {
        /usr/bin/env -i HOME="$git_home" PATH=/usr/bin:/bin GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="${install_node_mac_auth:-/dev/null}" \
            GIT_NO_REPLACE_OBJECTS=1 GIT_TERMINAL_PROMPT=0 /usr/bin/git \
            -c core.hooksPath=/dev/null -c core.fsmonitor=false -c protocol.allow=never -c protocol.https.allow=always \
            -c credential.helper= ${git_test[@]+"${git_test[@]}"} -C "$fresh" fetch -q --no-tags "$url" "$@"
    }
    fetch_all() {
        fetch_git "+refs/heads/v2:refs/remotes/origin/v2" || fail 1 "the fetch of v2 from $url failed"
        fetch_git "$commit" || fail 1 "the fetch of $commit from $url failed"
        [[ $(git_run -C "$fresh" cat-file -t "$commit" 2> /dev/null) == commit ]] || fail 1 "$url gave no commit $commit"
        if [[ -n $current_commit && $current_commit != "$commit" ]]; then
            fetch_git "$current_commit" || fail 1 "the fetch of the installed build's $current_commit from $url failed"
        fi
    }
    if (( auth_count )) && [[ -z $test_origin ]]; then
        install_node_mac_with_auth "$early" "$token" fetch_all || exit
    else
        fetch_all
    fi

    # --- 5. Provenance: this script and its libraries are the expected commit's, byte for byte -----------------------
    local expected=${current_commit:-$commit} self here blob scratch_lib="" sign_lib="" pins_step=""
    self=$(/bin/realpath -- "${BASH_SOURCE[0]}") || fail 66 "can't resolve this script's path"
    here=${self%/*}
    read_blob() {
        blob=$(git_run -C "$fresh" cat-file blob "$expected:$1" 2> /dev/null && printf x) || return 1
        blob=${blob%x}
    }
    read_blob scripts/install-node-mac.sh || fail 66 "$expected has no scripts/install-node-mac.sh"
    /usr/bin/cmp -s -- "$self" <(printf '%s' "$blob") \
        || fail 66 "$self isn't $expected's scripts/install-node-mac.sh: run the copy that commit holds"
    for name in scratch.sh swift-jobs.sh mac-sign.sh; do
        read_blob "scripts/lib/$name" || fail 66 "$expected has no scripts/lib/$name"
        /usr/bin/cmp -s -- "$here/lib/$name" <(printf '%s' "$blob") \
            || fail 66 "$here/lib/$name isn't $expected's scripts/lib/$name: run the copy that commit holds"
        case $name in
            scratch.sh) scratch_lib=$blob ;;
            mac-sign.sh) sign_lib=$blob ;;
        esac
    done
    # The administrator step (node-pins-mac.sh, beside this script): run from the verified blob, never from the file, so
    # what sudo runs isn't a file a session could have edited before the password is typed.
    read_blob scripts/node-pins-mac.sh || fail 66 "$expected has no scripts/node-pins-mac.sh"
    /usr/bin/cmp -s -- "$here/node-pins-mac.sh" <(printf '%s' "$blob") \
        || fail 66 "$here/node-pins-mac.sh isn't $expected's scripts/node-pins-mac.sh: run the copy that commit holds"
    pins_step=$blob
    # The verified blobs, from memory: evaluated, not sourced, since /bin/bash 3.2's `source <(…)` reads nothing from a
    # process substitution (the first dry run, 2026-11-22: neither library's functions were defined).
    eval "$scratch_lib" || fail 1 "can't read $expected's scripts/lib/scratch.sh"
    declare -F scratch_tmpdir > /dev/null || fail 66 "$expected's scripts/lib/scratch.sh defines no scratch_tmpdir"
    eval "$sign_lib" || fail 1 "can't read $expected's scripts/lib/mac-sign.sh"
    declare -F mac_sign_hardened > /dev/null || fail 66 "$expected's scripts/lib/mac-sign.sh defines no mac_sign_hardened"
    on_exit "/bin/rm -rf -- '$early'"
    on_exit install_node_mac_unlock
    early_ours=0
    scratch_tmpdir install-node-mac
    /bin/mkdir -m 700 "$tool_scratch/home" || fail 1 "can't make $tool_scratch/home"
    local tool_env=(HOME="$tool_scratch/home" PATH="${toolchain:+$toolchain/usr/bin:}/usr/bin:/bin")
    [[ -z $developer_dir ]] || tool_env+=(DEVELOPER_DIR="$developer_dir")
    name=TMPDIR
    tool_env+=("$name=${!name}")

    local swift_version_file
    if [[ -z $test_products ]]; then
        local wanted said
        wanted=$(git_run -C "$fresh" cat-file blob "$commit:.swift-version" 2> /dev/null) || fail 68 "$commit has no .swift-version"
        said=$(/usr/bin/env -i "${tool_env[@]}" "$swift" --version 2> /dev/null) || fail 68 "$swift --version failed"
        [[ $said == *"Swift version $wanted "* ]] || fail 68 "the developer folder's Swift isn't $wanted (the commit's .swift-version): $said"
        swift_version_file=$tool_scratch/swift-version
        printf '%s\n' "$said" > "$swift_version_file" || fail 1 "can't write $swift_version_file"
    else
        swift_version_file=$test_products/swift-version
    fi

    # --- 6. On v2, pushed there as its tip by the owner, and no full run failed (`voucher_rule`) -------------------------
    git_run -C "$fresh" merge-base --is-ancestor "$commit" refs/remotes/origin/v2 \
        || fail 67 "$commit isn't on v2 at $url"
    # GitHub's push log of v2, every page, and its runs of COMMIT. A read that fails, or an answer that isn't the shape
    # asked for, refuses: nothing installs on what couldn't be read.
    local push_log="" answer verdict
    if [[ -n $test_github ]]; then
        push_log=$(/bin/cat -- "$test_github/activity.json") || fail 1 "--test-github: $test_github/activity.json can't be read"
        answer=$(/bin/cat -- "$test_github/runs.json") || fail 1 "--test-github: $test_github/runs.json can't be read"
    else
        # api_url URL [CURL OPTION…]: GitHub's answer through /usr/bin/curl, the token in its configuration on stdin (not
        # its arguments).
        api_url() {
            local url=$1
            shift
            printf 'header = "Authorization: Bearer %s"\n' "$token" | /usr/bin/env -i PATH=/usr/bin:/bin /usr/bin/curl -q -sS \
                --fail --proto =https --max-time 60 -K - -H 'Accept: application/vnd.github+json' "$@" "$url"
        }
        api() { api_url "https://api.github.com/$1"; }
        local state
        answer=$(api "repos/$repository/compare/$commit...v2") || fail 1 "GitHub's compare of $commit with v2 failed"
        state=$(printf '%s' "$answer" | jq_run -r '.status // empty') || fail 1 "can't read GitHub's compare of $commit with v2"
        case $state in
            identical|ahead) ;;
            *) fail 67 "GitHub's compare of $commit with v2 says ${state:-nothing}, not identical or ahead: $commit isn't on v2" ;;
        esac
        # Each page, then the next page's address from its Link header (only GitHub's API's), 500 pages at most. curl
        # writes the header after a marker line of its own, so a page with no Link header (the last) keeps every line.
        local page_url="https://api.github.com/repos/$repository/activity?ref=refs/heads/v2&per_page=100" page next pages=0
        local -r marker=$'\n'vibeswitcher-link:
        while [[ -n $page_url ]]; do
            (( pages < 500 )) || fail 1 "GitHub's push log of v2 runs past 500 pages: it can't all be read, so nothing is installed"
            page=$(api_url "$page_url" -w '\nvibeswitcher-link:%header{link}') \
                || fail 1 "can't read GitHub's push log of v2: nothing is installed without it; check the network and that gh's token reads this repository's contents, then run this again"
            [[ $page == *"$marker"* ]] || fail 1 "GitHub's push log of v2 came back without its page links: nothing is installed without it"
            next=${page##*"$marker"}
            page=${page%"$marker"*}
            push_log+=$page$'\n'
            page_url=$(printf '%s' "$next" | /usr/bin/sed -n 's/.*<\(https:\/\/api\.github\.com\/[^>]*\)>; rel="next".*/\1/p')
            pages=$((pages + 1))
        done
        answer=$(api "repos/$repository/actions/runs?head_sha=$commit&per_page=100") \
            || fail 1 "can't read GitHub's CI runs of $commit: nothing is installed without them; gh's token needs Actions: read"
    fi
    push_log=$(printf '%s' "$push_log" | jq_run -c -s 'if length > 0 and all(type == "array") then add else error("not lists") end') \
        || fail 1 "GitHub's push log of v2 isn't a list of entries: nothing is installed without it"
    verdict=$(printf '%s\n%s\n' "$push_log" "$answer" | jq_run -r -s --arg c "$commit" --arg owner "$owner" "$voucher_rule") \
        || fail 1 "can't judge GitHub's answers about $commit"
    case ${verdict%%$'\t'*} in
        ok) ;;
        refused) fail 67 "${verdict#*$'\t'}" ;;
        *) fail 1 "${verdict#*$'\t'}" ;;
    esac
    local pushed_at=${verdict#ok$'\t'}
    local full_ci=${pushed_at#*$'\t'}
    pushed_at=${pushed_at%%$'\t'*}

    # --check-only ends here: what is left needs the build (the products' check and signing, the administrator step).
    if (( check_only )); then
        passed "on v2, and pushed there as its tip by the repository's owner ($owner) on $pushed_at; full CI: $full_ci (a failed full run would refuse it; one not run yet doesn't)"
        printf '%s can be installed by this installer: nothing was built, written or installed\n' "$commit"
        exit 0
    fi

    # --- 7. The checkout, in the fresh repository -----------------------------------------------------------------
    local -r src=$tool_scratch/src
    git_run -C "$fresh" worktree add -q --detach "$src" "$commit" 2> /dev/null || fail 1 "git worktree add of $commit failed"
    local tree
    tree=$(git_run -C "$src" rev-parse "HEAD^{tree}") || fail 1 "can't read the checkout's tree"
    printf 'checked out %s tree %s\n' "$commit" "$tree"

    # --- 8. The build: the fetched commit's vs-heavy, fresh caches, nothing of the caller's environment --------------
    # Its output goes to a log of its own beside the builds folder, made new by this install, written only; the terminal
    # gets one progress line, and a failed build's last 20 lines (install-node.sh's step 8; bash 3.2: the log on fd 9).
    local bin log=""
    if [[ -z $test_products || -n $test_builder ]]; then
        local -r logs=${prefix%/*}/logs
        /bin/mkdir -p -m 700 -- "$logs" || fail 1 "can't make $logs, where the build's log goes"
        log=$logs/install-$(printf '%.12s' "$commit")-$(/bin/date -u +%Y%m%dT%H%M%SZ).log
        ( set -C; : > "$log" ) 2> /dev/null || fail 1 "can't make the build's log $log (one is there already?)"
        exec 9>> "$log" || fail 1 "can't open the build's log $log"
        printf "building %s: the compiler's output goes to %s\n" "$commit" "$log"
    fi
    # quiet_build COMMAND…: COMMAND run, its output into the log, and here one progress line (on a terminal in place,
    # once a second at most; elsewhere a `progress:` line every 10 s at most). Its exit status is COMMAND's.
    quiet_build() {
        local begun=$SECONDS
        { "$@" 2>&1; } | {
            local line step="" shown=$SECONDS tty=0 text
            [[ -t 1 ]] && tty=1
            while IFS= read -r line || [[ -n $line ]]; do
                printf '%s\n' "$line" >&9
                [[ $line =~ ^\[([0-9]+)/([0-9]+)\] ]] && step="${BASH_REMATCH[1]}/${BASH_REMATCH[2]} steps, "
                (( SECONDS > shown && (tty || SECONDS - shown >= 10) )) || continue
                shown=$SECONDS
                text="building $(printf '%.12s' "$commit"): $step$(( (SECONDS - begun) / 60 )) min $(( (SECONDS - begun) % 60 )) s"
                if (( tty )); then printf '\r\033[K%s' "$text"; else printf 'progress: %s\n' "$text"; fi
            done
            if (( tty )); then printf '\r\033[K'; fi
        }
    }
    # build_failed: the log's last 20 lines on stderr, then the refusal.
    build_failed() {
        printf "install-node-mac: the build of %s failed; the last 20 lines of its output (all of it: %s):\n" "$commit" "$log" >&2
        /usr/bin/tail -n 20 -- "$log" | /usr/bin/sed 's/^/  /' >&2
        fail 1 "the build of $commit failed (its output: $log)"
    }
    local build_begun=$SECONDS
    if [[ -z $test_products ]]; then
        local flags=(-c release --build-system native --disable-local-rpath --only-use-versions-from-resolved-file
            --package-path "$src" --scratch-path "$tool_scratch/build" --cache-path "$tool_scratch/cache"
            --config-path "$tool_scratch/config" --security-path "$tool_scratch/security")
        local heavy_env=(PATH=/usr/bin:/bin HOME="$home")
        for name in $(builtin compgen -e); do
            case $name in
                TMPDIR|VIBESWITCHER_TEST_LOCK*|VIBESWITCHER_HEAVY_TIMEOUT) heavy_env+=("$name=${!name}") ;;
            esac
        done
        # The inner shell gets the count of tool_env and swift first: env -i takes those, then `build` and the flags.
        quiet_build /usr/bin/env -i "${heavy_env[@]}" "$src/Resources/bin/vs-heavy" --as scripts/install-node-mac.sh /bin/bash -c '
            cores=${VS_HEAVY_CORES:-}
            n=$1
            shift
            exec /usr/bin/env -i "${@:1:n}" build "${@:n+1}" ${cores:+-j "$cores"}' \
            install-node-mac "$((${#tool_env[@]} + 1))" "${tool_env[@]}" "$swift" "${flags[@]}" \
            || build_failed
        bin=$(/usr/bin/env -i "${tool_env[@]}" "$swift" build --show-bin-path "${flags[@]}" 2> /dev/null | /usr/bin/tail -n 1) \
            || fail 1 "can't find the build's products"
    else
        if [[ -n $test_builder ]]; then
            quiet_build /usr/bin/env -i PATH=/usr/bin:/bin "$test_builder" || build_failed
        fi
        bin=$test_products
    fi
    if [[ -n $log ]]; then
        exec 9>&-
        printf 'built %s in %d min %d s\n' "$commit" $(( (SECONDS - build_begun) / 60 )) $(( (SECONDS - build_begun) % 60 ))
    fi

    # --- 9. The products: each copied once into the staging folder, signed there, then hashed and checked ------------
    [[ ! -e $final && ! -L $final ]] || fail 1 "$final is there already: $commit is installed"
    /bin/rm -rf -- "$partial"
    install_partial=$partial
    on_exit install_node_mac_drop_partial
    /bin/mkdir -m 700 -- "$partial" "$partial/bin" || fail 1 "can't make $partial"
    local machine product file installed archs arch libs rpaths seen i=0 pin_host="" pin_server="" pin_cli="" pin_helper=""
    local product_sha=()
    # The helper's signed copy: in a folder of this install's own scratch (new with it, so made here once), from which
    # the administrator step copies it into root's staging folder and verifies it there under the cdhash read below.
    local -r helper_file=$tool_scratch/helper/$helper_product
    /bin/mkdir -m 700 -- "$tool_scratch/helper" || fail 1 "can't make $tool_scratch/helper"
    machine=$(/usr/bin/uname -m)
    for product in $products $helper_product; do
        installed=$product
        [[ $product == vibeswitcher-cli ]] && installed=vibeswitcher
        [[ -f $bin/$product && ! -L $bin/$product ]] || fail 69 "$product: $bin/$product isn't a regular file"
        file=$partial/bin/$installed
        [[ $product == "$helper_product" ]] && file=$helper_file
        /bin/cp -- "$bin/$product" "$file" || fail 1 "can't copy $product into ${file%/*}"
        [[ -f $file && ! -L $file ]] || fail 69 "$product: its copy $file isn't a regular file"
        # The toolchain's own run paths go before the signature (which they'd break): Swift's back-deploy folder
        # (`<developer dir>/Toolchains/…/usr/lib/swift-6.2/macosx`, the first dry run's, 2026-11-22) is a folder the user
        # can write, and the products load nothing through a run path (the load check below: absolute system paths
        # only). Deleted: every run path under the developer folder, and any other but the system's /usr/lib/swift. The
        # check below still refuses whatever run path is left that isn't /usr/lib/swift. This assumes macOS 26 or later,
        # whose /usr/lib/swift holds the Swift 6.2 runtime (docs/process/v2-mac-tasks.md).
        local rpath
        while IFS= read -r rpath; do
            [[ -n $rpath && $rpath != /usr/lib/swift ]] || continue
            /usr/bin/install_name_tool -delete_rpath "$rpath" "$file" 2> /dev/null \
                || fail 69 "$product: its run path $rpath couldn't be deleted from $file"
        done < <(/usr/bin/otool -l "$file" 2> /dev/null | /usr/bin/grep -A2 -w LC_RPATH | /usr/bin/grep -w path \
                 | /usr/bin/sed -e 's/^ *path //' -e 's/ (offset [0-9]*)$//' | /usr/bin/sort -u)
        # Signed before its first hash: a signature changes the file.
        mac_sign_hardened "$file" 2>&1 | /usr/bin/sed 's/^/install-node-mac: /' >&2
        (( PIPESTATUS[0] == 0 )) || fail 69 "$product: its copy $file couldn't be signed with the Hardened Runtime"
        product_sha[i]=$(sha_of "$file") || fail 1 "$product: can't hash $file"
        # The cdhash the node's record pins (node-pins-mac.sh): this Mac's slice, read from the copy just signed and hashed.
        case $installed in
            vibeswitcher-host|vibeswitcher-server|vibeswitcher|"$helper_product")
                line=$(/usr/bin/codesign -d -a "$machine" --verbose=3 -- "$file" 2>&1 | /usr/bin/sed -n 's/^CDHash=//p')
                [[ $line =~ ^[0-9a-f]{40}$ ]] || fail 69 "$product: codesign gives no cdhash for its $machine slice, in $file"
                case $installed in
                    vibeswitcher-host) pin_host=$line ;;
                    vibeswitcher-server) pin_server=$line ;;
                    vibeswitcher) pin_cli=$line ;;
                    "$helper_product") pin_helper=$line ;;
                esac ;;
        esac
        # Mach-O, each slice arm64 or x86_64, this Mac's among them, each an executable.
        archs=$(/usr/bin/lipo -archs "$file" 2> /dev/null) || fail 69 "$product: $file isn't a Mach-O file"
        seen=0
        for arch in $archs; do
            case $arch in
                arm64|x86_64) ;;
                *) fail 69 "$product: a slice for $arch, not arm64 or x86_64, in $file" ;;
            esac
            [[ $arch == "$machine" ]] && seen=1
            /usr/bin/otool -arch "$arch" -hv "$file" 2> /dev/null | /usr/bin/grep -qw EXECUTE \
                || fail 69 "$product: its $arch slice isn't an executable, in $file"
            # What it loads: by absolute paths in the system's sealed folders only (the shared cache's), no @rpath,
            # @loader_path or @executable_path, nothing of the user's.
            libs=$(/usr/bin/otool -arch "$arch" -L "$file" 2> /dev/null | /usr/bin/tail -n +2) \
                || fail 69 "$product: otool -L can't read its $arch slice, in $file"
            while IFS= read -r line; do
                line=${line#"${line%%[![:space:]]*}"}
                [[ -n $line ]] || continue
                line=${line% (compatibility version*}
                case $line in
                    /usr/lib/*|/System/Library/Frameworks/*.framework/*) ;;
                    *) fail 69 "$product: its $arch slice loads $line, outside /usr/lib and /System/Library/Frameworks (in $file)" ;;
                esac
                [[ $line != *..* ]] || fail 69 "$product: its $arch slice loads $line, which names .. (in $file)"
            done <<< "$libs"
            # Its load commands: no run path but the system's Swift (/usr/lib/swift), no dyld environment.
            rpaths=$(/usr/bin/otool -arch "$arch" -l "$file" 2> /dev/null) || fail 69 "$product: otool -l can't read its $arch slice"
            [[ $rpaths != *LC_DYLD_ENVIRONMENT* ]] || fail 69 "$product: its $arch slice holds LC_DYLD_ENVIRONMENT, in $file"
            while IFS= read -r line; do
                line=${line#*path }
                line=${line% (offset*}
                [[ $line == /usr/lib/swift ]] || fail 69 "$product: its $arch slice holds the run path $line, in $file"
            done < <(printf '%s\n' "$rpaths" | /usr/bin/grep -A2 -w LC_RPATH | /usr/bin/grep -w path)
        done
        (( seen )) || fail 69 "$product: no slice for this Mac's $machine (only $archs), in $file"
        line=$(sha_of "$file") || fail 1 "$product: can't hash $file"
        [[ $line == "${product_sha[i]}" ]] || fail 69 "$product: its copy $file changed during its check (sha256 $line, not ${product_sha[i]})"
        i=$((i + 1))
    done

    # The checkout is still the commit's.
    [[ $(git_run -C "$src" rev-parse HEAD 2> /dev/null) == "$commit" \
        && $(git_run -C "$src" rev-parse "HEAD^{tree}" 2> /dev/null) == "$tree" ]] \
        || fail 1 "the checkout in $src isn't $commit tree $tree any more"
    changed=$(git_run -C "$src" status --porcelain --untracked-files=all --ignored --ignore-submodules=none 2> /dev/null) \
        || fail 1 "can't tell whether the checkout in $src changed"
    [[ -z $changed ]] || fail 1 "the checkout in $src changed since it was checked out: ${changed%%$'\n'*}"

    # --- 10. The layout: <prefix>/<commit>.partial, its record, then the rename (under the lock) -----------------------
    /bin/mkdir -m 755 -- "$partial/Resources" "$partial/Resources/bin" "$partial/Resources/lib" \
        || fail 1 "can't make $partial/Resources"
    for file in "$src"/Resources/bin/vs-*; do
        [[ -f $file && ! -L $file ]] || fail 1 "$commit's ${file#"$src/"} isn't a regular file"
        /bin/cp -- "$file" "$partial/Resources/bin/" && /bin/chmod 0755 "$partial/Resources/bin/${file##*/}" \
            || fail 1 "can't copy ${file#"$src/"} into $partial"
    done
    /bin/cp -- "$src/scripts/install-node-mac.sh" "$partial/Resources/install-node-mac.sh" \
        && /bin/chmod 0755 "$partial/Resources/install-node-mac.sh" \
        && /bin/cp -- "$src/scripts/node-pins-mac.sh" "$partial/Resources/node-pins-mac.sh" \
        && /bin/chmod 0755 "$partial/Resources/node-pins-mac.sh" \
        && /bin/cp -- "$src/scripts/lib/scratch.sh" "$src/scripts/lib/swift-jobs.sh" "$src/scripts/lib/mac-sign.sh" "$partial/Resources/lib/" \
        || fail 1 "can't copy the install script and its libraries into $partial"
    i=0
    for product in $products; do
        installed=$product
        [[ $product == vibeswitcher-cli ]] && installed=vibeswitcher
        file=$partial/bin/$installed
        [[ -f $file && ! -L $file ]] || fail 1 "$file isn't a regular file any more: refused before it runs"
        /bin/chmod 0755 "$file" || fail 1 "can't make $file 0755"
        line=$(sha_of "$file") || fail 1 "can't hash $file"
        [[ $line == "${product_sha[i]}" ]] || fail 1 "$file changed since its check (sha256 $line, not ${product_sha[i]}): refused before it runs"
        i=$((i + 1))
    done
    # It still starts with its run paths gone: the command line's usage, from the system's Swift runtime alone.
    /usr/bin/env -i HOME="$tool_scratch/home" PATH=/usr/bin:/bin "$partial/bin/vibeswitcher" help > /dev/null 2>&1 \
        || fail 69 "vibeswitcher: the installed copy doesn't start (\`vibeswitcher help\` failed): its runtime isn't the system's"
    local recorded
    recorded=$(/usr/bin/env -i HOME="$tool_scratch/home" PATH=/usr/bin:/bin "$partial/bin/vibeswitcher" install-record \
        "$partial" --commit "$commit" --swift-version-output "$swift_version_file" --resolved "$src/Package.resolved" 2>&1) \
        || fail 1 "the build's record wasn't written: ${recorded//$'\n'/ }"
    [[ -f $partial/build-info ]] || fail 1 "install-record wrote no $partial/build-info"
    local count sha
    count=$(jq_run -r '.binaries | length' "$partial/build-info" 2> /dev/null) || fail 1 "can't read $partial/build-info"
    [[ $count == 5 ]] || fail 1 "$partial/build-info records $count programs, not 5"
    i=0
    for product in $products; do
        installed=$product
        [[ $product == vibeswitcher-cli ]] && installed=vibeswitcher
        sha=$(jq_run -r --arg n "$installed" '.binaries[$n] // empty' "$partial/build-info" 2> /dev/null) \
            || fail 1 "can't read $partial/build-info"
        [[ $sha == "${product_sha[i]}" ]] || fail 1 "$partial/build-info records $installed as ${sha:-nothing}, not the checked ${product_sha[i]}"
        i=$((i + 1))
    done
    # Root's list of the build's files (node-pins-mac.sh --files; the node's BuildFiles, the review of 2026-12-05's I2):
    # made here, before the password is asked, from what this install checked, never by listing the folder.
    # install_files_rows PARTIAL SRC ROW…: the ROWs (`<sha256> bin/<name>`, the products' checked hashes), build-info as
    # written, then each script this install copied from SRC (its verified checkout) hashed there, its copy in PARTIAL
    # compared with it; PARTIAL must hold exactly these files and nothing but files and folders. Printed sorted by path.
    install_files_rows() {
        local partial=$1 src=$2 rows="" row origin staged sha count
        shift 2
        for row in "$@"; do rows+="$row"$'\n'; done
        sha=$(sha_of "$partial/build-info") || return 1
        rows+="$sha build-info"$'\n'
        local pairs=("scripts/install-node-mac.sh Resources/install-node-mac.sh" "scripts/node-pins-mac.sh Resources/node-pins-mac.sh"
            "scripts/lib/scratch.sh Resources/lib/scratch.sh" "scripts/lib/swift-jobs.sh Resources/lib/swift-jobs.sh"
            "scripts/lib/mac-sign.sh Resources/lib/mac-sign.sh")
        for row in "$src"/Resources/bin/vs-*; do pairs+=("Resources/bin/${row##*/} Resources/bin/${row##*/}"); done
        for row in "${pairs[@]}"; do
            origin=${row%% *} staged=${row#* }
            sha=$(sha_of "$src/$origin") || return 1
            [[ $(sha_of "$partial/$staged") == "$sha" ]] || { printf '%s changed after its copy from %s\n' "$staged" "$origin" >&2; return 1; }
            rows+="$sha $staged"$'\n'
        done
        [[ -z $(/usr/bin/find "$partial" ! -type f ! -type d) ]] || { printf '%s holds something not a file or a folder\n' "$partial" >&2; return 1; }
        count=$(/usr/bin/find "$partial" -type f | /usr/bin/wc -l)
        (( count == $(printf '%s' "$rows" | /usr/bin/wc -l) )) || { printf '%s holds %d files, not the ones this install laid out\n' "$partial" "$count" >&2; return 1; }
        printf '%s' "$rows" | LC_ALL=C /usr/bin/sort -k 2
    }
    local product_rows=() files_rows
    i=0
    for product in $products; do
        installed=$product
        [[ $product == vibeswitcher-cli ]] && installed=vibeswitcher
        product_rows+=("${product_sha[i]} bin/$installed")
        i=$((i + 1))
    done
    files_rows=$(install_files_rows "$partial" "$src" "${product_rows[@]}") || fail 1 "the list of the build's files for root couldn't be made (above): nothing was installed"
    files_rows+=$'\n'
    # The node's record of its builds: the one administrator step (node-pins-mac.sh, from the verified blob), before the
    # rename, so a step refused or cancelled leaves no build in place (the partial folder goes on exit) and the install runs again whole.
    # It pins this build's cdhashes (read above from the signed copies, never from the builds folder again) and carries the
    # record's rows forward; it asks for the password itself. A test install only prints what it would write.
    [[ -n $pin_host && -n $pin_server && -n $pin_cli && -n $pin_helper ]] || fail 1 "the cdhashes to pin weren't read"
    # The helper's copy is still the one signed and checked above (its hash is the sixth; the step verifies root's
    # staged copy under the cdhash itself, so a copy swapped after this look publishes nothing).
    line=$(sha_of "$helper_file") || fail 1 "$helper_product: can't hash $helper_file"
    [[ $line == "${product_sha[5]}" ]] || fail 69 "$helper_product: its copy $helper_file changed after its check (sha256 $line, not ${product_sha[5]})"
    local pins_args=(--build "$commit" "$pin_host" "$pin_server" "$pin_cli" --helper "$helper_file" "$pin_helper" --files "$files_rows")
    [[ -z $developer_dir ]] || pins_args+=(--developer-dir "$developer_dir")
    (( testing )) && pins_args=(--dry-run "${pins_args[@]}")
    /usr/bin/env -i HOME="$home" PATH=/usr/bin:/bin LC_ALL=C /bin/bash -p -c "$pins_step" node-pins-mac.sh "${pins_args[@]}" \
        || fail 1 "the node's record wasn't written, so nothing was installed: run the install again"
    # BSD mv has no -T: the target is checked absent here, under the lock (a folder there would take the build in).
    [[ ! -e $final && ! -L $final ]] || fail 1 "$final is there already: $commit is installed"
    /bin/chmod 0755 "$partial" "$partial/bin" || fail 1 "can't make $partial 0755"
    /bin/mv -- "$partial" "$final" || fail 1 "can't rename $partial to $final"
    [[ -f $final/build-info && ! -e $final/${partial##*/} ]] || fail 1 "the rename of $partial to $final didn't make $final the build"
    install_partial=""

    # --- 11. installs, then current by a link renamed over it ---------------------------------------------------------
    printf '%s %s\n' "$commit" "$(/bin/date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$prefix/installs" \
        || fail 1 "can't append to $prefix/installs"
    /bin/rm -f -- "$prefix/current.new"
    /bin/ln -s -- "$commit" "$prefix/current.new" && /bin/mv -fh -- "$prefix/current.new" "$prefix/current" \
        || fail 1 "can't point $prefix/current at $commit"
    printf 'installed %s in %s; current names it\n' "$commit" "$final"

    # --- 12. The LaunchAgent, for the user to load (never under the test flags) -------------------------------------
    if (( testing )); then
        printf 'no LaunchAgent written (a test install)\n'
        return 0
    fi
    local agent=$prefix/$agent_file uid
    uid=$(/usr/bin/id -u)
    /usr/bin/env -i HOME="$home" PATH=/usr/bin:/bin "$final/bin/vibeswitcher" agent-plist "$prefix" "$commit" > "$agent.new" \
        || { /bin/rm -f -- "$agent.new"; fail 1 "the LaunchAgent couldn't be made (vibeswitcher agent-plist, above)"; }
    /usr/bin/plutil -lint -s -- "$agent.new" || { /bin/rm -f -- "$agent.new"; fail 1 "the LaunchAgent $agent.new isn't a property list"; }
    /bin/mv -f -- "$agent.new" "$agent" || fail 1 "can't write $agent"
    # What works in the build just installed, as it says itself (`agent-plist --starts`, read only; a build from before
    # it answers nothing, and its start is off): its `start`, or the manual LaunchAgent trial.
    local starts
    starts=$(/usr/bin/env -i HOME="$home" PATH=/usr/bin:/bin "$final/bin/vibeswitcher" agent-plist --starts 2> /dev/null) || starts=off
    printf 'the LaunchAgent is in %s.\n' "$agent"
    if [[ $starts == on ]]; then
        printf 'This build starts the checked Mac node: run this in Terminal after installing or updating:\n'
        printf '  %q start\n' "$final/bin/vibeswitcher"
    else
        printf 'This build refuses `vibeswitcher start` on a Mac (the node is not built for the Mac in it). What works in it is a manual LaunchAgent trial:\n'
        printf '  /bin/cp %s %s/Library/LaunchAgents/%s\n' "$agent" "$home" "$agent_file"
        printf '  /bin/launchctl bootstrap gui/%s %s/Library/LaunchAgents/%s\n' "$uid" "$home" "$agent_file"
        printf '  /bin/launchctl kickstart gui/%s/dev.vibeswitcher.node\n' "$uid"
    fi
    printf 'and to unload it: /bin/launchctl bootout gui/%s/dev.vibeswitcher.node\n' "$uid"
}
# On exit (on_exit): the build folder being made, unless it was renamed into place.
install_node_mac_drop_partial() {
    if [[ -n ${install_partial:-} && -d $install_partial && ! -L $install_partial ]]; then /bin/rm -rf -- "$install_partial"; fi
    return 0
}
# install_node_mac_with_auth FOLDER TOKEN COMMAND…: COMMAND (the fetches) in a subshell, git's GitHub header for TOKEN
# written for it in FOLDER/git-auth.config (0600; FOLDER is the run's own 0700 mktemp folder), named in
# $install_node_mac_auth for GIT_CONFIG_GLOBAL; then the file removed however COMMAND ended (its own exit, fail's,
# set -u's: each ends the subshell alone), and COMMAND's status. Only builtins see the token (functions' arguments,
# printf): no process gets it in its arguments or environment, where ps shows them. INT, TERM and HUP reach this shell's
# trap, whose fail removes it too (install_node_mac_auth_drop). No EXIT trap: scripts/lib/scratch.sh's on_exit owns it,
# and it isn't read yet here.
install_node_mac_auth=""
install_node_mac_with_auth() {
    local folder=$1 token=$2 status
    shift 2
    [[ -d $folder && ! -L $folder ]] || fail 1 "can't write git's GitHub header in $folder"
    install_node_mac_auth=$folder/git-auth.config
    local basic
    basic=$(printf 'x-access-token:%s' "$token" | /usr/bin/base64) && (
        umask 077
        set -o noclobber
        printf '[http "https://github.com/"]\n\textraheader = Authorization: Basic %s\n' "$basic" > "$install_node_mac_auth"
    ) || fail 1 "can't write git's GitHub header in $folder"
    ( "$@" )
    status=$?
    install_node_mac_auth_drop
    return "$status"
}
install_node_mac_auth_drop() {
    if [[ -n $install_node_mac_auth ]]; then
        /bin/rm -f -- "$install_node_mac_auth"
        install_node_mac_auth=""
    fi
    return 0
}
# On exit: the install's lock, when this run took it.
install_node_mac_unlock() {
    if [[ ${install_lock_ours:-0} == 1 && -n ${install_lock:-} ]]; then /bin/rm -f -- "$install_lock"; fi
    return 0
}
install_node_mac_main "$@"; exit $?
