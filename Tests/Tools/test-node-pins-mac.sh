#!/bin/bash
# Run the installer as this account in a fresh scratch folder. Only the test copy has a
# different filesystem root, owner and sudo transport. Darwin parses the real tools' argv.
set -eu -o pipefail
source_file=$1
cd "$2"
[[ $(/usr/bin/id -u) != 0 && ! -e Library ]]
umask 022
mkdir -p 'Library/Application Support'
/usr/bin/sed -e 's|/Library/Application Support/|./Library/Application Support/|g' \
    -e 's|then walked=/;|then walked=.;|' -e 's|root_alone /$|root_alone .|' \
    -e 's/^        walked=$/        walked=./' \
    -e 's/\$owner != 0/$owner != $uid/g' -e 's/\$owner == 0/$owner == $uid/g' \
    -e 's|/usr/bin/sudo |/bin/bash ./administrator |' "$source_file" > installer
if grep -Eq '/usr/bin/sudo |"/Library/' installer; then exit 1; fi
cat > administrator <<'SH'
set -eu
[[ $1 == /bin/bash && $2 == -p && $3 == -c ]]
shift 3
printf '%s\n' "$1" > invoked
body=${1//root:wheel/$(id -u):$(id -g)}
shift
{ printf '    set --'; printf ' %q' "${@:2}"; printf '\n'; } > arguments
if [[ -e fail-chmod ]]; then body=${body//\/bin\/chmod/\/usr\/bin\/false}; fi
SUDO_UID=$(id -u) exec /bin/bash -p -c "$body" "$@"
SH
folder='./Library/Application Support/VibeSwitcher-trial'
record="$folder/node-$(id -u).pins"
build=(--record "$record" --build)
for digit in 1 2 3 4; do build+=("$(printf '%040d' 0 | tr 0 "$digit")"); done
run() { /usr/bin/env -i /bin/bash -p installer "$@"; }
run --dry-run "${build[@]}" > preview
[[ ! -e $folder && ! -e invoked ]]
run "${build[@]}"
# The entire conditional program sent to the administrator, including failure paths,
# appears byte for byte in the preview. All external file operands in it are fixed paths.
awk '/^node-pins-mac: --dry-run:/{exit} body{print} /^    set -- /{body=1}' preview > printed
cmp printed invoked
grep -Fqx -f arguments preview
if grep -Eq '(^|[[:space:]])--([[:space:]]|$)' invoked; then exit 1; fi
[[ $(stat -f '%u:%g %Lp' "$folder") == "$(id -u):$(id -g) 755" ]]
[[ $(stat -f '%u:%g %Lp' "$record") == "$(id -u):$(id -g) 644" ]]
sed -n '/^    # VibeSwitcher/,/^    build /s/^    //p' preview > expected
cmp expected "$record"
run --record "$record" --keep 1
cmp expected "$record"

# Fail after mktemp. A prior record survives; a newly created folder is removed.
touch fail-chmod
original_inode=$(stat -f '%i' "$record")
fail_write() {
    if run "${build[@]}" > refusal 2>&1; then return 1; fi
    grep -F "can't set the temporary file's mode" refusal
}
fail_write
cmp expected "$record"
[[ $(stat -f '%i' "$record") == "$original_inode" ]]
[[ $(ls -A "$folder") == "${record##*/}" ]]
mv "$folder" prior
fail_write
[[ ! -e $folder ]]
mkdir "$folder"
fail_write
[[ -d $folder && -z $(ls -A "$folder") ]]

# The trust helper (--helper FILE CDHASH): staged in a root-only folder, verified there under the given cdhash, then
# renamed into place; a copy that doesn't verify publishes nothing and writes no record. FILE here is the build's own
# vibeswitcher-trust ($3), a program of this Mac's architecture alone, as the install's is.
rm fail-chmod
machine=$(/usr/bin/uname -m)
cp "$3" helper
[[ $(/usr/bin/lipo -archs helper) == "$machine" ]]
/usr/bin/codesign --force --options runtime --sign - helper 2> /dev/null
cdhash=$(/usr/bin/codesign -d -a "$machine" --verbose=3 helper 2>&1 | sed -n 's/^CDHash=//p')
[[ $cdhash =~ ^[0-9a-f]{40}$ ]]
published="$folder/vibeswitcher-trust"
refused_helper() {
    if run "${build[@]}" --helper "$1" "$2" > refusal 2>&1; then return 1; fi
    grep -F "$3" refusal
}
# Another cdhash than the staged bytes': nothing published, no record, the staging folder this run made is gone.
refused_helper "$PWD/helper" "$(printf '%040d' 0)" "doesn't verify under the cdhash"
[[ ! -e $published && ! -e $record && ! -e $folder/.staging && -z $(ls -A "$folder") ]]
# Not a path, not a cdhash, not with --keep: refused before anything is asked of the administrator.
rm -f invoked
refused_helper helper "$cdhash" "absolute path"
refused_helper "$PWD/helper" "${cdhash:0:39}" "isn't 40 lowercase hex digits"
refused_helper "$PWD/missing" "$cdhash" "isn't a regular file"
if run --record "$record" --keep 1 --helper "$PWD/helper" "$cdhash" > refusal 2>&1; then exit 1; fi
grep -F -- "--helper goes with --build" refusal
[[ ! -e invoked ]]
# The dry run says what it will publish and writes nothing.
run --dry-run "${build[@]}" --helper "$PWD/helper" "$cdhash" > preview
grep -F "will publish the trust helper $published (root:wheel 0755) from $PWD/helper, only if the copy root stages verifies under the cdhash $cdhash" preview
[[ ! -e $published && ! -e invoked ]]
# The checked copy: published, its bytes the staged ones, the staging folder root's alone and empty, the record written.
run "${build[@]}" --helper "$PWD/helper" "$cdhash" > said
grep -F "node-pins-mac: published $published (cdhash $cdhash)" said
cmp helper "$published"
[[ $(stat -f '%u:%g %Lp' "$published") == "$(id -u):$(id -g) 755" ]]
[[ $(stat -f '%u:%g %Lp' "$folder/.staging") == "$(id -u):$(id -g) 700" && -z $(ls -A "$folder/.staging") ]]
cmp expected "$record"
/usr/bin/codesign --verify --strict -a "$machine" -R "=cdhash H\"$cdhash\"" "$published"
# A copy changed after its cdhash was read (a byte of its code): the published helper stays as it was.
cp helper changed
size=$(stat -f '%z' changed)
printf '\377' | dd of=changed bs=1 seek=$((size / 2)) conv=notrunc 2> /dev/null
refused_helper "$PWD/changed" "$cdhash" "doesn't verify under the cdhash"
rm changed
cmp helper "$published"
[[ -z $(ls -A "$folder/.staging") ]]
# A staging folder others can enter isn't used.
chmod 755 "$folder/.staging"
refused_helper "$PWD/helper" "$cdhash" "is open to others"
cmp helper "$published"
# A universal file whose slice for this Mac is the checked helper's and whose other slice is another program (the
# audit's F3): its slice for this Mac verifies under the cdhash, which is all `codesign -a` reads, and the other slice
# would be published as root's unread. It is refused for what it is; the published helper stays as it was.
chmod 700 "$folder/.staging"
other=x86_64
[[ $machine != x86_64 ]] || other=arm64e
/usr/bin/lipo /bin/ls -thin "$other" -output other-slice
/usr/bin/lipo -create helper other-slice -output universal
[[ $(/usr/bin/lipo -archs universal | wc -w) -eq 2 ]]
/usr/bin/codesign --verify --strict -a "$machine" -R "=cdhash H\"$cdhash\"" universal
refused_helper "$PWD/universal" "$cdhash" "isn't a program of one architecture"
rm universal other-slice
cmp helper "$published"
[[ -z $(ls -A "$folder/.staging") ]]
# A universal file of one slice, and a file that is no program: the same.
/usr/bin/lipo -create helper -output wrapped
refused_helper "$PWD/wrapped" "$cdhash" "isn't a program of one architecture"
rm wrapped
printf 'no program\n' > text
refused_helper "$PWD/text" "$cdhash" "isn't a program of one architecture"
cmp helper "$published"
[[ -z $(ls -A "$folder/.staging") ]]
# Root's list of the build's files (--files; the review of 2026-12-05, I2): every line checked before the password is
# asked (each refusal in a dry run, nothing written or asked), written as root beside the record, and checked again as
# root (the administrator's program run directly with lists the first checks would refuse).
uid=$(id -u)
commit=$(printf '%040d' 0 | tr 0 1)
sha=$(printf '%064d' 0 | tr 0 a)
listed="$folder/node-$uid.files/$commit"
rows="$sha Resources/install-node-mac.sh
$sha bin/vibeswitcher
"
refused_files() {
    rm -f invoked
    if run --dry-run "${build[@]}" --files "$1" > refusal 2>&1; then echo "FAIL: --files $2 went"; return 1; fi
    grep -F -- "$2" refusal || { cat refusal; return 1; }
    [[ ! -e invoked && ! -e $listed ]]
}
refused_files "${sha:0:63} bin/x"$'\n' "isn't a sha256 and a path inside the build"
refused_files "$(printf '%064d' 0 | tr 0 A) bin/x"$'\n' "isn't a sha256 and a path inside the build"
refused_files "$sha /bin/x"$'\n' "isn't a sha256 and a path inside the build"
refused_files "$sha bin/a b"$'\n' "isn't a sha256 and a path inside the build"
refused_files "$sha ../x"$'\n' "is outside the build"
refused_files "$sha Resources/../../x"$'\n' "is outside the build"
refused_files "$sha bin/./x"$'\n' "is outside the build"
refused_files "$sha bin/x"$'\n'"$sha bin/x"$'\n' "is listed twice"
refused_files "$sha bin/x" "doesn't end with a line's end"
long=$(printf '%0255d' 0 | tr 0 p)
many="" big=""
for i in $(seq 1 257); do many+="$sha f$i"$'\n'; done
for i in $(seq 1 190); do big+="$sha ${long:0:250}$i"$'\n'; done
refused_files "$many" "257 files, not 1 to 256"
refused_files "$big" "larger than 60000 bytes"
if run --record "$record" --keep 1 --files "$rows" > refusal 2>&1; then exit 1; fi
grep -F -- "--files goes with --build" refusal
# The dry run says what it will write and writes nothing; then written as root, before the record, its bytes those shown.
rm -f invoked
run --dry-run "${build[@]}" --files "$rows" > preview
grep -F "will write $folder/node-$uid.files/$commit (root:wheel 0644), the list of its 2 files, before the record:" preview
[[ ! -e $listed && ! -e invoked ]]
run "${build[@]}" --files "$rows" > said
grep -F "node-pins-mac: written $listed" said
[[ $(stat -f '%u:%g %Lp' "$folder/node-$uid.files") == "$(id -u):$(id -g) 755" ]]
[[ $(stat -f '%u:%g %Lp' "$listed") == "$(id -u):$(id -g) 644" ]]
sed -n '/^    # VibeSwitcher build files/,/^    [0-9a-f]\{64\} /{s/^    //;p;}' preview | sed -n '1,4p' > list-expected
printf '%s' "$rows" >> list-expected
cmp list-expected "$listed"
cmp expected "$record"
# As root, a list the first checks would refuse: refused, the list there as it was, no temporary file left.
body=$(cat invoked)
content=$(cat expected; printf x)
content=${content%x}
header="# VibeSwitcher build files: written by the install's administrator step (scripts/node-pins-mac.sh); read by the node's checks"
refused_as_root() {
    if /bin/bash ./administrator /bin/bash -p -c "$body" node-pins-root "$uid" "$record" "$1" "$content" "" "" "$2" "$3" > refusal 2>&1; then
        echo "FAIL: as root, $4 went"; return 1
    fi
    grep -F -- "$4" refusal || { cat refusal; return 1; }
    cmp list-expected "$listed"
    [[ -z $(ls -A "$folder/node-$uid.files" | grep -v "^$commit$") ]]
}
good="$header"$'\n'"format 1"$'\n'"uid $uid"$'\n'"commit $commit"$'\n'
refused_as_root 0 "$commit" "$good$sha ../x"$'\n' "names a path outside the build"
refused_as_root 0 "$commit" "$good$sha /x"$'\n' "isn't a sha256 and a path inside the build"
refused_as_root 0 "$commit" "$good${sha:0:63} x"$'\n' "isn't a sha256 and a path inside the build"
refused_as_root 0 "$commit" "$good$sha x"$'\n'"$sha x"$'\n' "names x twice"
refused_as_root 0 "$commit" "# another header"$'\n'"format 1"$'\n'"uid $uid"$'\n'"commit $commit"$'\n'"$sha x"$'\n' "first lines"
refused_as_root 0 "$(printf '%040d' 0 | tr 0 9)" "$good$sha x"$'\n' "goes with the build it pins"
refused_as_root 0 "$commit" "$good$many" "lines"
# The toolchain location is data under a fixed per-commit name. A preview never publishes it.
developer_dir="/opt/Xcode Node.app/Contents/Developer"
run --dry-run "${build[@]}" --files "$rows" --developer-dir "$developer_dir" > preview
[[ ! -e $listed.developer-dir ]]
run "${build[@]}" --files "$rows" --developer-dir "$developer_dir" > said
printf '%s\n' "$developer_dir" > expected-dir
cmp expected-dir "$listed.developer-dir"
[[ $(stat -f '%u:%g %Lp' "$listed.developer-dir") == "$(id -u):$(id -g) 644" ]]
echo 'Mac pins: real tools, preview, keep, failure cleanup, the trust helper and the list of files passed'

