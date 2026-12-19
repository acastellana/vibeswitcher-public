#!/bin/bash
# test-install-files-rows.sh SCRIPT SCRATCH: install-node-mac.sh's install_files_rows (and its sha_of), taken from SCRIPT
# as they are, on a laid-out build in SCRATCH: the list root keeps (the review of 2026-12-05, I2) is the products' given
# rows, build-info and each copied script hashed in the checkout, sorted by path; a script changed after its copy, a file
# the install didn't lay out, and a link each make it fail. Exit 0 when every case holds; else 1, each failure said.
set -u
if [ $# -ne 2 ] || [ ! -f "$1" ] || [ ! -d "$2" ]; then
    echo "usage: test-install-files-rows.sh SCRIPT SCRATCH (scripts/install-node-mac.sh, and a scratch folder it may write in)" >&2
    exit 64
fi
script=$1 scratch=$2
failures=0
failed() { echo "FAIL: $*"; failures=$((failures + 1)); }
defs=$scratch/defs.sh
{
    /usr/bin/sed -n '/^    sha_of() {$/,/^    }$/p' "$script"
    /usr/bin/sed -n '/^    install_files_rows() {$/,/^    }$/p' "$script"
} > "$defs"
/usr/bin/grep -q '^    install_files_rows() {' "$defs" && /usr/bin/grep -q '^    sha_of() {' "$defs" \
    || { echo "FAIL: $script's install_files_rows or sha_of weren't found"; exit 1; }
source "$defs"
src=$scratch/src partial=$scratch/partial
/bin/mkdir -p "$src/scripts/lib" "$src/Resources/bin" "$partial/bin" "$partial/Resources/bin" "$partial/Resources/lib"
for name in install-node-mac.sh node-pins-mac.sh; do printf '%s\n' "$name" > "$src/scripts/$name"; /bin/cp "$src/scripts/$name" "$partial/Resources/$name"; done
for name in scratch.sh swift-jobs.sh mac-sign.sh; do printf '%s\n' "$name" > "$src/scripts/lib/$name"; /bin/cp "$src/scripts/lib/$name" "$partial/Resources/lib/$name"; done
for name in vs-one vs-two; do printf '%s\n' "$name" > "$src/Resources/bin/$name"; /bin/cp "$src/Resources/bin/$name" "$partial/Resources/bin/$name"; done
printf 'program\n' > "$partial/bin/vibeswitcher"
printf '{}\n' > "$partial/build-info"
sha() { /usr/bin/shasum -a 256 "$1" | /usr/bin/cut -d' ' -f1; }
product="$(sha "$partial/bin/vibeswitcher") bin/vibeswitcher"
expected=$( {
    printf '%s\n' "$product" "$(sha "$partial/build-info") build-info"
    for path in Resources/install-node-mac.sh Resources/node-pins-mac.sh Resources/lib/scratch.sh Resources/lib/swift-jobs.sh \
        Resources/lib/mac-sign.sh Resources/bin/vs-one Resources/bin/vs-two; do printf '%s %s\n' "$(sha "$partial/$path")" "$path"; done
} | LC_ALL=C /usr/bin/sort -k 2)
said=$(install_files_rows "$partial" "$src" "$product" 2> "$scratch/err") || failed "the laid-out build: $(cat "$scratch/err")"
[[ $said == "$expected" ]] || failed "the list: $said"
# A script changed after its copy: refused, naming it.
printf 'edited\n' >> "$partial/Resources/node-pins-mac.sh"
if install_files_rows "$partial" "$src" "$product" > /dev/null 2> "$scratch/err"; then failed "a changed copy went"; fi
/usr/bin/grep -q "Resources/node-pins-mac.sh changed after its copy" "$scratch/err" || failed "a changed copy: $(cat "$scratch/err")"
/bin/cp "$src/scripts/node-pins-mac.sh" "$partial/Resources/node-pins-mac.sh"
# A file the install didn't lay out: refused.
printf 'x\n' > "$partial/Resources/bin/vs-planted.sh"
if install_files_rows "$partial" "$src" "$product" > /dev/null 2> "$scratch/err"; then failed "a planted file went"; fi
/usr/bin/grep -q "not the ones this install laid out" "$scratch/err" || failed "a planted file: $(cat "$scratch/err")"
/bin/rm "$partial/Resources/bin/vs-planted.sh"
# A link: refused.
/bin/ln -s /etc/hosts "$partial/Resources/lib/link"
if install_files_rows "$partial" "$src" "$product" > /dev/null 2> "$scratch/err"; then failed "a link went"; fi
/usr/bin/grep -q "not a file or a folder" "$scratch/err" || failed "a link: $(cat "$scratch/err")"
(( failures == 0 )) || exit 1
echo 'install_files_rows: the list, a changed copy, a planted file and a link passed'
