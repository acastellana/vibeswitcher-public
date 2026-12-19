#!/bin/bash -p
# The Mac node's install, its one administrator step (docs/superpowers/specs/2026-11-19-v2-node-on-macos.md, "The
# anchor"): writes the node's record of its builds' cdhashes, a file only root can change, which the node's checks read
# (NodePins). It does one thing: write the record, printing first exactly what it will write and where; then one `sudo`,
# whose script is text inside this one, not a file, and which checks again, as root, the path and every line it writes.
#
# scripts/node-pins-mac.sh [--dry-run] [--record PATH] [--fresh] [--helper FILE CDHASH] [--files LIST [--developer-dir DIR]] --build COMMIT HOST SERVER CLI
#   The install's form (install-node-mac.sh runs it from the commit's checked blob, under env -i): the installed build's
#   commit and the cdhashes (40 lowercase hex digits each, this Mac's slice) of its vibeswitcher-host,
#   vibeswitcher-server and vibeswitcher, as the install read them from the copies it signed and checked. The record's
#   rows already there are carried after it, verbatim (never recomputed from the builds folder, which any process of
#   yours can write); --fresh drops them. Never type these values by hand: read from the builds folder they are a
#   session's to choose. A record that is missing or names no running build is mended by installing a newer commit.
#   --helper FILE CDHASH  also publishes the build's trust helper (vibeswitcher-trust, the one program that changes this
#                  Mac's node trust file; the two-node design, "The root helper"): FILE is the copy the install signed
#                  and checked, CDHASH its cdhash for this Mac's slice as the install read it. As root the step copies
#                  FILE into <the record's folder>/.staging (root's, 0700), makes the copy root:wheel 0755, checks that
#                  the staged copy is a program of one architecture (a thin Mach-O: of a universal file only this Mac's
#                  slice would be verified) and that its bytes verify under exactly that cdhash for this Mac (codesign,
#                  as root, on the staged copy), and only then renames it to <the record's folder>/vibeswitcher-trust.
#                  The cdhash is an argument of this step, not a row of the record. A copy that isn't one, or doesn't
#                  verify, publishes nothing and writes no record.
#   --files LIST   also writes root's list of the build's files (the review of 2026-12-05, I2; the node's BuildFiles):
#                  LIST is one line per file the install laid out in <builds>/COMMIT, `<sha256> <relative path>`, as the
#                  install computed them before this step asked for the password (never by listing the folder). As root
#                  the step checks every line again (64 lowercase hex digits; a path of [A-Za-z0-9._+-] parts joined by
#                  `/`, none `.` or `..`, no leading `/`, at most 255 bytes; 1 to 256 files, no path twice, at most 60000
#                  bytes) and writes it, under a header naming the uid and COMMIT, to <the record's folder>/node-<uid>.files/
#                  COMMIT (root:wheel 0644; the folder root:wheel 0755), before the record, by a temporary file renamed
#                  over it. It writes nothing else and takes no other path from LIST.
# scripts/node-pins-mac.sh [--dry-run] [--record PATH] --keep N
#   Takes no values: rewrites the record there, root's alone (checked again as root), keeping its first N rows (1 to
#   16; the installed build is the first). After a security update, --keep 1 leaves no older build a rollback (or a
#   session's re-bootstrap) can run.
#   --record PATH  the node's /Library/Application Support/VibeSwitcher/node-<uid>.pins (the default), or for a trial
#                  only /Library/Application Support/VibeSwitcher-trial/node-<uid>.pins; nothing else, dry or not
#   --dry-run      print what would be written and where, write nothing, ask for no password
#
# The record: `# …` once, `format 1`, `uid <uid>`, then `build <commit> host <cdhash> server <cdhash> cli <cdhash>`, at
# most 16, no commit and no cdhash twice. A commit already in the record with other cdhashes is refused (a build's pins
# never change). As root, the step checks every folder from / down to the record's (each root's, writable by neither
# its group nor others, no link, no ACL), makes the last one when it is missing (root:wheel 0755), writes a temporary
# file in it, makes it root:wheel 0644 and renames it over the record.
#
# Run it as `/usr/bin/env -i /bin/bash -p <its absolute path> …`: bash's privileged mode imports no function from the
# environment (an exported `builtin` would defeat the drop below, then an exported `printf` would print one record and
# hand sudo another), and env -i passes no variable at all.
#
# Exit codes: 0 written (or printed, --dry-run); 64 usage; 65 the record there can't be carried or kept (see --fresh);
# 1 the write failed or was refused (sudo's password not given, a folder not root's alone).
node_pins_main() {
    # As the install does: no function this shell imported (an exported `printf` would print one record and hand sudo
    # another), no startup variables, a fixed locale and PATH.
    local name
    for name in $(builtin compgen -A function); do
        [[ $name == node_pins_main ]] || builtin unset -f -- "$name"
    done
    builtin unset -v BASH_ENV ENV CDPATH GLOBIGNORE
    IFS=$' \t\n'
    PATH=/usr/bin:/bin:/usr/sbin:/sbin
    LC_ALL=C
    export PATH LC_ALL
    set -u -o pipefail
    name=node-pins-mac
    fail() { printf '%s: %s\n' "$name" "$2" >&2; exit "$1"; }
    local usage="usage: node-pins-mac.sh [--dry-run] [--record PATH] [--fresh] [--helper FILE CDHASH] [--files LIST [--developer-dir DIR]] --build COMMIT HOST SERVER CLI | [--dry-run] [--record PATH] --keep N"

    local dry_run=0 fresh=0 record="" commit="" host="" server="" cli="" keep="" helper="" helper_cdhash="" files_rows="" files_given=0 developer_dir=""
    while (( $# )); do
        case $1 in
            --dry-run) dry_run=1; shift ;;
            --fresh) fresh=1; shift ;;
            --record) (( $# >= 2 )) && [[ -n $2 ]] || fail 64 "--record needs a path"; record=$2; shift 2 ;;
            --keep) (( $# >= 2 )) || fail 64 "--keep needs a count"; keep=$2; shift 2 ;;
            --helper)
                (( $# >= 3 )) && [[ -n $2 ]] || fail 64 "--helper needs FILE CDHASH"
                [[ -z $helper ]] || fail 64 "one --helper only"
                helper=$2 helper_cdhash=$3
                shift 3 ;;
            --developer-dir)
                (( $# >= 2 )) && [[ $2 == /* && $2 != *[[:cntrl:]]* ]] || fail 64 "--developer-dir needs an absolute path on one line"
                developer_dir=$2
                shift 2 ;;
            --files)
                (( $# >= 2 )) || fail 64 "--files needs the list of the build's files"
                (( ! files_given )) || fail 64 "one --files only"
                files_given=1 files_rows=$2
                shift 2 ;;
            --build)
                (( $# >= 5 )) || fail 64 "--build needs COMMIT HOST SERVER CLI"
                [[ -z $commit ]] || fail 64 "one --build only"
                commit=$2 host=$3 server=$4 cli=$5
                shift 5 ;;
            *) fail 64 "unknown argument $1 ($usage)" ;;
        esac
    done
    [[ -n $commit || -n $keep ]] || fail 64 "$usage"
    [[ -z $commit || -z $keep ]] || fail 64 "--build or --keep, not both"
    [[ -z $keep ]] || (( ! fresh )) || fail 64 "--fresh goes with --build"
    [[ -z $keep || $keep =~ ^([1-9]|1[0-6])$ ]] || fail 64 "--keep takes 1 to 16"
    [[ -z $helper || -n $commit ]] || fail 64 "--helper goes with --build"
    (( ! files_given )) || [[ -n $commit ]] || fail 64 "--files goes with --build"
    [[ -z $developer_dir ]] || (( files_given )) || fail 64 "--developer-dir goes with --files"
    local hex='^[0-9a-f]{40}$' value
    if [[ -n $commit ]]; then
        for value in "$commit" "$host" "$server" "$cli"; do
            [[ $value =~ $hex ]] || fail 64 "$value isn't 40 lowercase hex digits"
        done
    fi
    if [[ -n $helper ]]; then
        [[ $helper_cdhash =~ $hex ]] || fail 64 "$helper_cdhash isn't 40 lowercase hex digits"
        [[ $helper == /* && $helper != *$'\n'* ]] || fail 64 "--helper names a file by its absolute path"
        [[ -f $helper && ! -L $helper ]] || fail 64 "$helper isn't a regular file"
    fi
    [[ $(/usr/bin/uname -s) == Darwin ]] || fail 64 "this is the Mac's step: Linux keeps no such record"
    local uid
    uid=$(/usr/bin/id -u) || fail 1 "can't read your uid"
    [[ $uid =~ ^[0-9]+$ && $uid != 0 ]] || fail 64 "run it as yourself, not as root: it asks for the password itself"
    local node_record="/Library/Application Support/VibeSwitcher/node-$uid.pins"
    local trial_record="/Library/Application Support/VibeSwitcher-trial/node-$uid.pins"
    [[ -n $record ]] || record=$node_record
    [[ $record == "$node_record" || $record == "$trial_record" ]] \
        || fail 64 "--record names the node's record ($node_record) or a trial's ($trial_record), nothing else"
    local folder=${record%/*}
    # Root's list of the build's files: every line checked here (and again as root), then the list as root writes it.
    local files="" files_count=0 path paths=" "
    local -r files_header="# VibeSwitcher build files: written by the install's administrator step (scripts/node-pins-mac.sh); read by the node's checks"
    if (( files_given )); then
        (( ${#files_rows} <= 60000 )) || fail 64 "--files: the list is larger than 60000 bytes"
        [[ $files_rows == *$'\n' ]] || fail 64 "--files: the list doesn't end with a line's end"
        while IFS= read -r line; do
            [[ $line =~ ^[0-9a-f]{64}\ [A-Za-z0-9._+-]+(/[A-Za-z0-9._+-]+)*$ ]] || fail 64 "--files: \"${line:0:120}\" isn't a sha256 and a path inside the build"
            path=${line:65}
            [[ /$path/ != */./* && /$path/ != */../* ]] && (( ${#path} <= 255 )) || fail 64 "--files: $path is outside the build"
            [[ $paths != *" $path "* ]] || fail 64 "--files: $path is listed twice"
            paths="$paths$path "
            files_count=$((files_count + 1))
        done <<< "${files_rows%$'\n'}"
        (( files_count >= 1 && files_count <= 256 )) || fail 64 "--files: $files_count files, not 1 to 256"
        files="$files_header
format 1
uid $uid
commit $commit
$files_rows"
    fi

    # The rows there: read only from a record root's alone, every folder above it too.
    local there=() line
    if [[ -e $record || -L $record ]] && { (( ! fresh )) || [[ -n $keep ]]; }; then
        local walked="" part why="" facts owner mode
        local parts=()
        IFS=/ read -r -a parts <<< "$record"
        for part in "" "${parts[@]:1}"; do
            if [[ -z $part ]]; then walked=/; else walked=${walked%/}/$part; fi
            if [[ -L $walked ]]; then why="$walked is a symbolic link"; break; fi
            facts=$(/usr/bin/stat -f '%u %Lp' -- "$walked") || { why="$walked can't be read"; break; }
            owner=${facts%% *} mode=${facts##* }
            if [[ $owner != 0 ]]; then why="$walked is owned by uid $owner, not root"; break; fi
            if (( 8#$mode & 8#022 )); then why="$walked is writable by its group or others (mode $mode)"; break; fi
            if [[ -n $(/bin/ls -lde -- "$walked" | /usr/bin/tail -n +2) ]]; then why="$walked carries an access control list"; break; fi
        done
        [[ -z $why ]] || fail 65 "the record there isn't root's alone ($why)${commit:+: pass --fresh to write only the given build}"
        [[ -f $record ]] || fail 65 "$record isn't a regular file${commit:+: pass --fresh to write only the given build}"
        local seen_format=0 seen_uid=0
        while IFS= read -r line || [[ -n $line ]]; do
            case $line in
                '#'*) ;;
                'format 1') (( ! seen_format && ! seen_uid && ${#there[@]} == 0 )) || fail 65 "the record there has its format line out of place"; seen_format=1 ;;
                "uid $uid") (( seen_format && ! seen_uid )) || fail 65 "the record there has its uid line out of place"; seen_uid=1 ;;
                *)
                    [[ $line =~ ^build\ [0-9a-f]{40}\ host\ [0-9a-f]{40}\ server\ [0-9a-f]{40}\ cli\ [0-9a-f]{40}$ ]] && (( seen_uid )) \
                        || fail 65 "the record there has a line this step doesn't write (${line:0:120})"
                    there+=("$line") ;;
            esac
        done < "$record"
        (( seen_uid )) || fail 65 "the record there names no uid $uid"
    fi

    local rows=() dropped=0
    if [[ -n $keep ]]; then
        (( ${#there[@]} > 0 )) || fail 65 "there is no record at $record to keep rows of: install a newer commit (install-node-mac.sh writes it)"
        rows=("${there[@]:0:keep}")
        dropped=$(( ${#there[@]} - ${#rows[@]} ))
    else
        # The given build first, then the carried ones (another row for the same commit only if identical).
        local given="build $commit host $host server $server cli $cli"
        rows=("$given")
        for line in "${there[@]+"${there[@]}"}"; do
            if [[ $line == "build $commit "* ]]; then
                [[ $line == "$given" ]] || fail 65 "the record already pins $commit with other cdhashes (${line#build "$commit" }): a build's pins never change"
                continue
            fi
            if (( ${#rows[@]} >= 16 )); then dropped=$((dropped + 1)); continue; fi
            rows+=("$line")
        done
    fi
    local repeated
    repeated=$(printf '%s\n' "${rows[@]}" | /usr/bin/awk '{ print $4; print $6; print $8 }' | /usr/bin/sort | /usr/bin/uniq -d | /usr/bin/head -n 1)
    [[ -z $repeated ]] || fail 65 "the cdhash $repeated would be pinned twice"
    local content
    content="# VibeSwitcher node pins: written by the install's administrator step (scripts/node-pins-mac.sh); read by the node's checks
format 1
uid $uid
$(printf '%s\n' "${rows[@]}")
"

    printf '%s: will write %s (root:wheel 0644; its folder %s root:wheel 0755, every folder above it root'"'"'s alone):\n' "$name" "$record" "$folder"
    printf '%s' "$content" | /usr/bin/sed 's/^/    /'
    (( dropped == 0 )) || printf '%s: %s older build(s) dropped: a rollback to one is refused until it is installed again\n' "$name" "$dropped"
    if [[ -n $files ]]; then
        printf '%s: will write %s/node-%s.files/%s (root:wheel 0644), the list of its %s files, before the record:\n' "$name" "$folder" "$uid" "$commit" "$files_count"
        [[ -z $developer_dir ]] || printf '%s: developer directory for %s: %s\n' "$name" "$commit" "$developer_dir"
        printf '%s' "$files" | /usr/bin/sed 's/^/    /'
    fi
    [[ -z $helper ]] || printf '%s: will publish the trust helper %s/vibeswitcher-trust (root:wheel 0755) from %s, only if the copy root stages verifies under the cdhash %s\n' \
        "$name" "$folder" "$helper" "$helper_cdhash"

    # As root: this text is the script; the uid, the record's path, the mode and the content are its arguments, and each
    # is checked again here. With --keep the content must be the record there, root's alone, cut to its first N rows.
    local as_root='
        set -u -o pipefail
        export LC_ALL=C PATH=/usr/bin:/bin:/usr/sbin:/sbin
        uid=$1 record=$2 keep=$3 content=$4 helper=$5 helper_cdhash=$6 commit=$7 files=$8 developer_dir=${9:-}
        # What a refusal or a signal takes back: the temporary file, and the folder this run made. No EXIT trap: this
        # program runs as root on its own (it sources nothing of the user'"'"'s), so each way out says it.
        made_folder=""
        temporary=""
        staged=""
        made_staging=""
        files_temporary=""
        cleanup() {
            if [[ -n $files_temporary ]]; then /bin/rm -f "$files_temporary"; fi
            if [[ -n $temporary ]]; then /bin/rm -f "$temporary"; fi
            if [[ -n $staged ]]; then /bin/rm -f "$staged"; fi
            if [[ -n $made_staging ]]; then /bin/rmdir "$made_staging"; fi
            if [[ -n $made_folder ]]; then /bin/rmdir "$made_folder"; fi
        }
        refuse() { cleanup; printf "node-pins-mac (as root): %s\n" "$1" >&2; exit 1; }
        trap '"'"'cleanup; exit 1'"'"' HUP INT TERM
        [[ $uid =~ ^[0-9]+$ && $uid != 0 && $uid == "${SUDO_UID:-}" ]] || refuse "the uid $uid isn'"'"'t the one sudo was asked by"
        [[ $record == "/Library/Application Support/VibeSwitcher/node-$uid.pins" || $record == "/Library/Application Support/VibeSwitcher-trial/node-$uid.pins" ]] \
            || refuse "$record is neither the node'"'"'s record nor a trial'"'"'s"
        [[ $keep =~ ^([0-9]|1[0-6])$ ]] || refuse "--keep $keep"
        # Every line by the record'"'"'s pattern: the comment, the format, this uid, then 1 to 16 builds, no commit twice.
        header="# VibeSwitcher node pins: written by the install'"'"'s administrator step (scripts/node-pins-mac.sh); read by the node'"'"'s checks"
        newline=$'"'"'\n'"'"'
        [[ $content == *"$newline" ]] || refuse "the content doesn'"'"'t end with a line'"'"'s end"
        lines=()
        while IFS= read -r line; do lines+=("$line"); done <<< "${content%"$newline"}"
        (( ${#lines[@]} >= 4 && ${#lines[@]} <= 19 )) || refuse "the content holds ${#lines[@]} lines"
        [[ ${lines[0]} == "$header" && ${lines[1]} == "format 1" && ${lines[2]} == "uid $uid" ]] || refuse "the content'"'"'s first lines aren'"'"'t the record'"'"'s"
        commits=" "
        for line in "${lines[@]:3}"; do
            [[ $line =~ ^build\ [0-9a-f]{40}\ host\ [0-9a-f]{40}\ server\ [0-9a-f]{40}\ cli\ [0-9a-f]{40}$ ]] || refuse "the content holds a line that isn'"'"'t a build'"'"'s"
            c=${line:6:40}
            [[ $commits != *" $c "* ]] || refuse "the content names $c twice"
            commits="$commits$c "
        done
        folder=${record%/*}
        root_alone() {
            [[ -L $1 ]] && refuse "$1 is a symbolic link"
            [[ -e $1 ]] || refuse "$1 is missing"
            facts=$(/usr/bin/stat -f "%u %Lp" "$1") || refuse "$1 can'"'"'t be read"
            owner=${facts%% *}
            mode=${facts##* }
            [[ $owner == 0 ]] || refuse "$1 is owned by uid $owner, not root"
            if (( 8#$mode & 8#022 )); then refuse "$1 is writable by its group or others (mode $mode)"; fi
            acl=$(/bin/ls -lde "$1" | /usr/bin/tail -n +2) || refuse "can'"'"'t read the access control list of $1"
            [[ -z $acl ]] || refuse "$1 carries an access control list"
            return 0
        }
        root_alone /
        walked=
        IFS=/ read -r -a parts <<< "$folder"
        for part in "${parts[@]:1}"; do
            walked=$walked/$part
            if [[ $walked == "$folder" && ! -e $walked && ! -L $walked ]]; then
                /bin/mkdir -m 755 "$walked" || refuse "can'"'"'t create folder $walked"
                made_folder=$walked
                /usr/sbin/chown root:wheel "$walked" || refuse "can'"'"'t set the owner of $walked"
            fi
            root_alone "$walked"
            [[ -d $walked ]] || refuse "$walked is not a folder"
        done
        [[ -d $record && ! -L $record ]] && refuse "$record is a folder"
        if [[ $keep != 0 ]]; then
            [[ -f $record && ! -L $record ]] || refuse "there is no record at $record to keep rows of"
            root_alone "$record"
            kept=()
            while IFS= read -r line; do
                case $line in "build "*) kept+=("$line") ;; esac
            done < "$record"
            want=$keep
            (( want <= ${#kept[@]} )) || want=${#kept[@]}
            (( want >= 1 && ${#lines[@]} == 3 + want )) || refuse "the content isn'"'"'t the record there cut to $keep rows"
            i=0
            for line in "${lines[@]:3}"; do
                [[ $line == "${kept[i]}" ]] || refuse "the content isn'"'"'t the record there cut to $keep rows"
                i=$((i + 1))
            done
        fi
        # The trust helper: copied into a folder only root can enter, the staged bytes verified there under the cdhash
        # the install read, and only then renamed into place. Its cdhash is this step'"'"'s argument, never a row.
        if [[ -n $helper ]]; then
            [[ $keep == 0 ]] || refuse "--helper goes with --build"
            [[ $helper == /* && $helper_cdhash =~ ^[0-9a-f]{40}$ ]] || refuse "the helper'"'"'s path or cdhash isn'"'"'t one"
            published=$folder/vibeswitcher-trust
            [[ -d $published && ! -L $published ]] && refuse "$published is a folder"
            staging=$folder/.staging
            if [[ -e $staging || -L $staging ]]; then
                [[ -d $staging && ! -L $staging ]] || refuse "$staging is not a folder"
                facts=$(/usr/bin/stat -f "%u %Lp" "$staging") || refuse "$staging can'"'"'t be read"
                owner=${facts%% *}
                mode=${facts##* }
                [[ $owner == 0 ]] || refuse "$staging is owned by uid $owner, not root"
                [[ $mode == 700 ]] || refuse "$staging is open to others (mode $mode, not 700)"
            else
                /bin/mkdir -m 700 "$staging" || refuse "can'"'"'t create folder $staging"
                made_staging=$staging
                /usr/sbin/chown root:wheel "$staging" || refuse "can'"'"'t set the owner of $staging"
            fi
            staged=$staging/vibeswitcher-trust
            /bin/rm -f "$staged" || refuse "can'"'"'t clear $staged"
            [[ -f $helper && ! -L $helper ]] || refuse "$helper is not a regular file"
            /usr/bin/perl -MFcntl=:DEFAULT,:mode -MPOSIX=setuid,setgid,EINTR -e '"'"'
                my ($src, $dst, $uid, $limit) = @ARGV;
                sysopen(my $out, $dst, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600) or die "open dst: $!\n";
                if ($> == 0) {
                    my @pw = getpwuid($uid);
                    @pw or die "unknown uid\n";
                    my $gid = $pw[3];
                    $) = "$gid $gid";
                    defined POSIX::setgid($gid) or die "setgid: $!\n";
                    defined POSIX::setuid($uid) or die "setuid: $!\n";
                    ($< == $uid && $> == $uid && $( + 0 == $gid && $) + 0 == $gid) or die "drop failed\n";
                } else {
                    $> == $uid or die "uid mismatch\n";
                }
                sysopen(my $in, $src, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or die "open src: $!\n";
                my @st = stat($in) or die "fstat: $!\n";
                S_ISREG($st[2]) or die "not a regular file\n";
                $st[7] <= $limit or die "larger than $limit bytes\n";
                my $total = 0;
                while (1) {
                    my $n = sysread($in, my $buf, 65536);
                    if (!defined $n) { next if $! == EINTR; die "read: $!\n"; }
                    last if $n == 0;
                    $total += $n;
                    $total <= $limit or die "larger than $limit bytes\n";
                    my $off = 0;
                    while ($off < $n) {
                        my $w = syswrite($out, $buf, $n - $off, $off);
                        if (!defined $w) { next if $! == EINTR; die "write: $!\n"; }
                        $off += $w;
                    }
                }
                close($out) or die "close dst: $!\n";
                close($in);
            '"'"' "$helper" "$staged" "$uid" 67108864 || refuse "can'"'"'t copy the helper into $staging"
            [[ -f $staged && ! -L $staged ]] || refuse "$staged is not a regular file"
            /usr/sbin/chown root:wheel "$staged" || refuse "can'"'"'t set the owner of $staged"
            /bin/chmod 0755 "$staged" || refuse "can'"'"'t set the mode of $staged"
            # A program of one architecture only: codesign below reads this Mac'"'"'s slice alone (-a), so a universal
            # file'"'"'s other slices would be published as root'"'"'s unread. A thin 64-bit Mach-O starts cf fa ed fe; a
            # universal file (ca fe ba be, ca fe ba bf) and anything else is refused. The build'"'"'s helper is thin.
            magic=$(/usr/bin/od -An -tx1 -N4 "$staged" | /usr/bin/tr -d " \n") || refuse "can'"'"'t read the first bytes of $staged"
            [[ $magic == cffaedfe ]] \
                || refuse "the staged helper isn'"'"'t a program of one architecture (it starts ${magic:-with nothing}, not cffaedfe; a universal file'"'"'s other slices would go unverified): nothing published, no record written"
            machine=$(/usr/bin/uname -m) || refuse "can'"'"'t read this Mac'"'"'s architecture"
            /usr/bin/codesign --verify --strict -a "$machine" -R "=cdhash H\"$helper_cdhash\"" "$staged" 2> /dev/null \
                || refuse "the staged helper doesn'"'"'t verify under the cdhash $helper_cdhash: nothing published, no record written"
        fi
        # Root'"'"'s list of the build'"'"'s files (--files): every line checked again here; written only to its own folder,
        # node-<uid>.files beside the record, under the name COMMIT (the first build row'"'"'s), before the record.
        if [[ -n $developer_dir ]]; then
            [[ -n $files && $developer_dir == /* && $developer_dir != *[[:cntrl:]]* ]] || refuse "invalid developer directory for this build"
        fi
        if [[ -n $files ]]; then
            [[ $keep == 0 && $commit =~ ^[0-9a-f]{40}$ && ${lines[3]:6:40} == "$commit" ]] || refuse "the list of files goes with the build it pins"
            (( ${#files} <= 61000 )) || refuse "the list of files is too large"
            [[ $files == *"$newline" ]] || refuse "the list of files doesn'"'"'t end with a line'"'"'s end"
            flines=()
            while IFS= read -r line; do flines+=("$line"); done <<< "${files%"$newline"}"
            (( ${#flines[@]} >= 5 && ${#flines[@]} <= 260 )) || refuse "the list holds ${#flines[@]} lines"
            files_header="# VibeSwitcher build files: written by the install'"'"'s administrator step (scripts/node-pins-mac.sh); read by the node'"'"'s checks"
            [[ ${flines[0]} == "$files_header" && ${flines[1]} == "format 1" && ${flines[2]} == "uid $uid" && ${flines[3]} == "commit $commit" ]] \
                || refuse "the list'"'"'s first lines aren'"'"'t its header, format, uid and commit"
            paths=" "
            for line in "${flines[@]:4}"; do
                [[ $line =~ ^[0-9a-f]{64}\ [A-Za-z0-9._+-]+(/[A-Za-z0-9._+-]+)*$ ]] || refuse "the list holds a line that isn'"'"'t a sha256 and a path inside the build"
                path=${line:65}
                [[ /$path/ != */./* && /$path/ != */../* ]] && (( ${#path} <= 255 )) || refuse "the list names a path outside the build"
                [[ $paths != *" $path "* ]] || refuse "the list names $path twice"
                paths="$paths$path "
            done
            files_folder=$folder/node-$uid.files
            if [[ ! -e $files_folder && ! -L $files_folder ]]; then
                /bin/mkdir -m 755 "$files_folder" || refuse "can'"'"'t create folder $files_folder"
                /usr/sbin/chown root:wheel "$files_folder" || refuse "can'"'"'t set the owner of $files_folder"
            fi
            root_alone "$files_folder"
            [[ -d $files_folder ]] || refuse "$files_folder is not a folder"
            # Both records use a root-created temporary file in the checked directory.
            publish_file() {
                local listed=$1
                [[ -d $listed && ! -L $listed ]] && refuse "$listed is a folder"
                files_temporary=$(/usr/bin/mktemp "$files_folder/.files.XXXXXX") || refuse "can'"'"'t make a temporary file in $files_folder"
                printf "%s" "$2" > "$files_temporary" || refuse "can'"'"'t write the temporary file $files_temporary"
                /usr/sbin/chown root:wheel "$files_temporary" || refuse "can'"'"'t set the owner of $files_temporary"
                /bin/chmod 0644 "$files_temporary" || refuse "can'"'"'t set the list'"'"'s mode to 0644 ($files_temporary)"
                /bin/mv -f -h "$files_temporary" "$listed" || refuse "can'"'"'t rename $files_temporary to $listed"
                files_temporary=""
                printf "node-pins-mac: written %s\n" "$listed"
            }
            publish_file "$files_folder/$commit" "$files"
            if [[ -n $developer_dir ]]; then
                publish_file "$files_folder/$commit.developer-dir" "$developer_dir$newline"
            fi
        fi
        temporary=$(/usr/bin/mktemp "$folder/.node-pins.XXXXXX") || refuse "can'"'"'t make a temporary file in $folder"
        printf "%s" "$content" > "$temporary" || refuse "can'"'"'t write the temporary file $temporary"
        /usr/sbin/chown root:wheel "$temporary" || refuse "can'"'"'t set the owner of $temporary"
        /bin/chmod 0644 "$temporary" || refuse "can'"'"'t set the temporary file'"'"'s mode to 0644 ($temporary)"
        if [[ -n $staged ]]; then
            /bin/mv -f -h "$staged" "$published" || refuse "can'"'"'t rename $staged to $published"
            staged=""
            made_staging=""
            made_folder=""
            printf "node-pins-mac: published %s (cdhash %s)\n" "$published" "$helper_cdhash"
        fi
        /bin/mv -f -h "$temporary" "$record" || refuse "can'"'"'t rename $temporary to $record"
        temporary=""
        made_folder=""
        printf "node-pins-mac: written %s\n" "$record"
    '
    local root_args=("$uid" "$record" "${keep:-0}" "$content" "$helper" "$helper_cdhash" "$commit" "$files" "$developer_dir")
    if (( dry_run )); then
        printf '%s: administrator commands (including checks and cleanup on failure)\n' "$name"
        printf '    set --'
        printf ' %q' "${root_args[@]}"
        printf '\n%s\n' "$as_root"
        printf '%s: --dry-run: nothing written, no password asked\n' "$name"
        return 0
    fi
    printf '%s: asking for an administrator'"'"'s password (sudo) to write it\n' "$name"
    /usr/bin/sudo /bin/bash -p -c "$as_root" node-pins-root "${root_args[@]}" || fail 1 "the record wasn't written (above)"
    # What a reader sees afterwards.
    /bin/ls -lde -- "$folder" "$record"
    [[ -z $helper ]] || /bin/ls -lde -- "$folder/vibeswitcher-trust"
}
node_pins_main "$@"
