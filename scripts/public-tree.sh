#!/bin/bash
# The public tree of a commit: the commit's files with what scripts/public-tree.table lists removed or replaced, as a
# new repository whose one commit (a root) is authored and committed by the noreply address given. Nothing here pushes,
# and nothing changes the repository read from: it is only archived.
#
# scripts/public-tree.sh [--repo DIR] [--table FILE] [--author 'NAME <EMAIL>'] [--message TEXT] [--after CMD] COMMIT OUT
#     OUT must not exist or be empty. The same commit and table give the same tree (the script prints its hash), and
#     scrubbing a public tree again changes nothing. --after CMD runs CMD (bash) in the scrubbed tree before its commit,
#     for files generated from scrubbed ones (v2's pinned digests: `bash scripts/endpoint-digests.sh && bash
#     scripts/endpoint-web-build.sh`); the tree is linted again after it.
# scripts/public-tree.sh --lint DIR [--table FILE]
#     lists each listed fact in the files at DIR, "path:line (kind)" (line 0: the file itself or its name); exit 1 when
#     it lists any.
#
# The tool is compiled once into .build/public-tree/ from Sources/VibeCore/PublicTree.swift and
# scripts/public-tree/main.swift (the engine PublicTreeLintTests uses), and again when either changes.
set -euo pipefail

here=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=lib/scratch.sh
source "$here/scripts/lib/scratch.sh"
# swiftc's scratch and the tree being made: removed on exit.
scratch_tmpdir public-tree
repo=$here
table=$here/scripts/public-tree.table
author=${PUBLIC_TREE_AUTHOR:-}
message="VibeSwitcher"
after=""
lint=""
positional=()
while (($#)); do
    case $1 in
        --repo) repo=$(cd "$2" && pwd); shift 2 ;;
        --table) table=$(cd "$(dirname "$2")" && pwd)/$(basename "$2"); shift 2 ;;
        --author) author=$2; shift 2 ;;
        --message) message=$2; shift 2 ;;
        --after) after=$2; shift 2 ;;
        --lint) lint=$2; shift 2 ;;
        -h | --help) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) positional+=("$1"); shift ;;
    esac
done

tool=$here/.build/public-tree/public-tree
sources=("$here/Sources/VibeCore/PublicTree.swift" "$here/scripts/public-tree/main.swift")
if [[ ! -x $tool || ${sources[0]} -nt $tool || ${sources[1]} -nt $tool ]]; then
    mkdir -p "$(dirname "$tool")"
    swiftc -O -module-name PublicTreeTool -o "$tool.new.$$" "${sources[@]}" >&2
    mv "$tool.new.$$" "$tool"
fi

if [[ -n $lint ]]; then
    status=0
    "$tool" lint "$lint" "$table" || status=$?
    exit "$status"
fi

((${#positional[@]} == 2)) || { echo "public-tree: COMMIT OUT (see --help)" >&2; exit 2; }
commit=${positional[0]}
out=${positional[1]}
[[ $author =~ ^(.+)\ \<(.+@users\.noreply\.github\.com)\>$ ]] ||
    { echo "public-tree: --author 'NAME <ID+LOGIN@users.noreply.github.com>' (or PUBLIC_TREE_AUTHOR): a noreply address" >&2; exit 2; }
name=${BASH_REMATCH[1]}
email=${BASH_REMATCH[2]}
if [[ -e $out ]] && [[ -n $(ls -A "$out") ]]; then
    echo "public-tree: $out isn't empty" >&2
    exit 2
fi
mkdir -p "$(dirname "$out")"
out=$(cd "$(dirname "$out")" && pwd)/$(basename "$out")

# The commit's files with their modes (an executable script, a link) as git has them; no .git, nothing untracked. The
# tree is made in the scratch folder and moved to OUT as a repository of its own, so no worktree ever holds its
# AGENTS.md or CLAUDE.md loose (AgentExportLintTests).
tree=$tool_scratch/tree
mkdir "$tree"
(cd "$repo" && git archive --format=tar "$commit") | tar -x -C "$tool_scratch/tree"
when=$(cd "$repo" && git show -s --format=%cI "$commit")

status=0
"$tool" scrub "$tree" "$table" || status=$?
if ((status != 0)); then
    echo "public-tree: the tree above holds facts the table can't replace (status $status): fix the table or drop the file" >&2
    exit "$status"
fi

if [[ -n $after ]]; then
    (cd "$tree" && bash -c "$after") >&2 || { echo "public-tree: --after failed" >&2; exit 1; }
    left=$("$tool" lint "$tree" "$table" || true)
    [[ -z $left ]] || { printf '%s\n' "$left" >&2; echo "public-tree: --after left the facts above" >&2; exit 1; }
fi

cd "$tree"
git init -q -b main
git add -A
GIT_AUTHOR_NAME=$name GIT_AUTHOR_EMAIL=$email GIT_AUTHOR_DATE=$when \
    GIT_COMMITTER_NAME=$name GIT_COMMITTER_EMAIL=$email GIT_COMMITTER_DATE=$when \
    git -c commit.gpgsign=false commit -q -m "$message"
cd "$here"
[[ -d $out ]] && rmdir "$out"
mv "$tree" "$out"
cd "$out"
echo "public-tree: $out: tree $(git rev-parse 'HEAD^{tree}'), commit $(git rev-parse HEAD) by $email"
